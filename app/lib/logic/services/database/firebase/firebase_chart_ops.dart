part of '../firebase_database_service.dart';

mixin _FirebaseChartOps on _FirebaseDatabaseServiceBase, _FirebaseCryptoOps {
  @override
  Future<void> createChart() async {
    final user = currentUser;
    if (user == null) return;

    final umk = _requireUnlockedUmk(user.uid);
    final generation = _cacheGeneration;

    final chartRef = _db.collection('charts').doc();
    final chartId = chartRef.id;

    String? userTimezone;
    try {
      final userDoc = await _db.collection('users').doc(user.uid).get();
      if (userDoc.exists) {
        userTimezone = userDoc.data()?['timezone'] as String?;
      }
    } catch (e) {
      Services.logger.warning(
        'Error fetching user timezone on createChart',
        category: 'chart',
        error: e,
      );
    }

    final chartKey = await PetalCrypto.generateRandomKey();
    final keyId = PetalCrypto.generateOpaqueDocId();
    final storedChartKey = StoredChartKey(keyId: keyId, key: chartKey);

    final wrappedKey = await PetalCrypto.wrapKey(
      keyToWrap: chartKey,
      wrappingKey: umk,
      wrappingKeyId: _FirebaseCryptoOps._umkWrappingKeyId,
      context: _FirebaseCryptoOps.chartKeyWrapContext(
        chartId: chartId,
        userId: user.uid,
        keyId: keyId,
      ),
    );

    final normalizedEmail = user.email?.trim() ?? '';
    final metadata = ChartMetadata(
      collaboratorLabels: {
        if (normalizedEmail.isNotEmpty) user.uid: normalizedEmail,
      },
    );
    final metadataEnvelope = await _encryptChartMetadata(
      chartId: chartId,
      metadata: metadata,
      storedChartKey: storedChartKey,
    );

    await chartRef.set({
      'id': chartId,
      'userIds': [user.uid],
      'encryptionVersion': EncryptedEnvelope.currentVersion,
      'encryptionState': 'active',
      'keyId': keyId,
      'wrappedKeys': {user.uid: wrappedKey.toMap()},
      'metadataCiphertext': metadataEnvelope.toMap(),
      'reminderEnabled': true,
      if (userTimezone != null && userTimezone.isNotEmpty)
        'timezone': userTimezone,
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (_canCacheForUser(user.uid, generation)) {
      _cachedChartKeys[chartId] = storedChartKey;
      _cachedChartEncryptionVersions[chartId] =
          EncryptedEnvelope.currentVersion;
      await _persistChartKeyBestEffort(
        chartId: chartId,
        keyId: keyId,
        key: chartKey,
        generation: generation,
        uid: user.uid,
      );
    }

    await _db.collection('users').doc(user.uid).set({
      'chartId': chartId,
      'uid': user.uid,
      'email': user.email ?? '',
    }, SetOptions(merge: true));

    if (_canCacheForUser(user.uid, generation)) {
      _cachedChartId = chartId;
      _authController.add(user);
    }
  }

  @override
  Future<void> invitePartner(String partnerEmail) async {
    final user = currentUser;
    final chartId = currentChartId;
    if (user == null || chartId == null) {
      throw Exception("No active session or chart found.");
    }

    // Fail closed if reading the chart document fails so we never omit
    // chartEncryptionVersion and risk leaking plaintext emails on acceptance.
    final chartSnap = await _db.collection('charts').doc(chartId).get();
    final chartData = chartSnap.exists ? chartSnap.data() : null;
    final hasEncryptionArtifacts =
        _FirebaseCryptoOps._hasChartEncryptionArtifacts(chartData);
    final Object? chartEncryptionVersion = hasEncryptionArtifacts
        ? (chartData?['encryptionVersion'] ?? EncryptedEnvelope.currentVersion)
        : null;

    final cleanEmail = partnerEmail.trim().toLowerCase();

    // Create an invitation in the invitations collection
    await _db.collection('invitations').doc(cleanEmail).set({
      'invitationId': cleanEmail,
      'senderUid': user.uid,
      'senderEmail': user.email,
      'chartId': chartId,
      'chartEncryptionVersion': ?chartEncryptionVersion,
      'status': 'pending',
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingInvitations() async {
    final user = currentUser;
    if (user == null || user.email == null) return [];

    final cleanEmail = user.email!.trim().toLowerCase();
    final snap = await _db
        .collection('invitations')
        .where('invitationId', isEqualTo: cleanEmail)
        .where('status', isEqualTo: 'pending')
        .get();

    return snap.docs.map((doc) => doc.data()).toList();
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> _resolvePendingInvitation(
    String invitationId,
    User user,
  ) async {
    DocumentSnapshot<Map<String, dynamic>>? doc;
    final docRef = _db.collection('invitations').doc(invitationId);

    try {
      final snap = await docRef.get();
      if (snap.exists) {
        doc = snap;
      }
    } catch (e) {
      Services.logger.debug(
        'Direct invitation doc lookup failed, falling back to email query',
        category: 'chart',
        metadata: {'error': e.toString()},
      );
    }

    if (doc == null) {
      final cleanEmail = user.email?.trim().toLowerCase() ?? '';
      final snap = await _db
          .collection('invitations')
          .where('invitationId', isEqualTo: cleanEmail)
          .where('status', isEqualTo: 'pending')
          .get();
      if (snap.docs.isNotEmpty) {
        doc = snap.docs.first;
      }
    }

    if (doc == null) {
      Services.logger.warning(
        'Invitation not found or already processed',
        category: 'chart',
        metadata: {'uid': user.uid},
      );
      return null;
    }

    return doc;
  }

  @override
  Future<void> acceptInvitation(String invitationId) async {
    final user = currentUser;
    if (user == null) return;

    final doc = await _resolvePendingInvitation(invitationId, user);
    if (doc == null) {
      throw Exception("Invitation not found");
    }

    final data = doc.data()!;
    final chartId = data['chartId'] as String;
    final isEncryptedChart = data['chartEncryptionVersion'] != null;

    // Join the chart without leaking plaintext emails onto encrypted charts.
    final chartRef = _db.collection('charts').doc(chartId);
    final updates = <String, dynamic>{
      'userIds': FieldValue.arrayUnion([user.uid]),
    };
    final includeEmail =
        !isEncryptedChart && user.email != null && user.email!.isNotEmpty;
    if (includeEmail) {
      updates['emails'] = FieldValue.arrayUnion([user.email]);
    }
    try {
      await chartRef.update(updates);
    } catch (e) {
      // If a pre-migration invitation targets a chart that has since upgraded
      // to E2EE, Firestore rules reject writing `emails`. Retry with `userIds`
      // only so the collaborator joins cleanly without leaking email PII.
      if (includeEmail && FirebaseDatabaseHelpers.isAccessLostError(e)) {
        await chartRef.update({
          'userIds': FieldValue.arrayUnion([user.uid]),
        });
      } else {
        rethrow;
      }
    }

    // Update user profile
    await _db.collection('users').doc(user.uid).set({
      'chartId': chartId,
      'uid': user.uid,
      'email': user.email ?? '',
    }, SetOptions(merge: true));

    // Update invitation status
    await doc.reference.update({'status': 'accepted'});

    _cachedChartId = chartId;
    _authController.add(user);
  }

  @override
  Future<void> declineInvitation(String invitationId) async {
    final user = currentUser;
    if (user == null) return;

    final doc = await _resolvePendingInvitation(invitationId, user);
    if (doc == null) {
      return;
    }

    await doc.reference.update({'status': 'declined'});
  }

  @override
  Future<void> unlinkChart() async {
    final user = currentUser;
    if (user == null) return;
    await _db.collection('users').doc(user.uid).set({
      'chartId': null,
    }, SetOptions(merge: true));
    _cachedChartId = null;
    _authController.add(user);
  }

  Future<Map<String, dynamic>> _hydrateAvailableChartDoc(
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    final raw = Map<String, dynamic>.from(doc.data());
    final chartId = (raw['id'] as String?) ?? doc.id;
    raw['id'] = chartId;

    if (raw['encryptionVersion'] == null) {
      return raw;
    }

    raw['isEncrypted'] = true;

    try {
      final crypto = await _resolveChartCrypto(chartId, chartData: raw);
      final metadata = await _decryptChartMetadata(
        chartId: chartId,
        rawMetadataCiphertext: raw['metadataCiphertext'],
        crypto: crypto,
      );
      raw['needsPairing'] = false;
      raw['decryptionError'] = false;
      raw['chartName'] = metadata.chartName;
      raw['collaboratorLabels'] = metadata.collaboratorLabels;
    } on ChartEncryptionException catch (e) {
      if (e.needsPairing) {
        raw['needsPairing'] = true;
        raw['decryptionError'] = false;
        raw['displayTitle'] = 'Encrypted Chart (Pairing Needed)';
        raw['collaboratorLabels'] = const <String, String>{};
      } else {
        Services.logger.warning(
          'Unable to unlock encrypted chart metadata',
          category: 'security',
          metadata: {'chartId': chartId},
        );
        raw['needsPairing'] = false;
        raw['decryptionError'] = true;
        raw['displayTitle'] = 'Encrypted Chart (Locked)';
        raw['collaboratorLabels'] = const <String, String>{};
      }
    } catch (e) {
      Services.logger.warning(
        'Failed to decrypt chart metadata',
        category: 'security',
        metadata: {'chartId': chartId},
        error: e,
      );
      raw['needsPairing'] = false;
      raw['decryptionError'] = true;
      raw['displayTitle'] = 'Encrypted Chart (Locked)';
      raw['collaboratorLabels'] = const <String, String>{};
    }

    return raw;
  }

  @override
  Stream<List<Map<String, dynamic>>> streamAvailableCharts() {
    return _buildUserGatedStream<List<Map<String, dynamic>>>(
      emptyValue: const [],
      debugLabel: 'availableCharts',
      subscribe: (uid) => _db
          .collection('charts')
          .where('userIds', arrayContains: uid)
          .snapshots()
          .asyncMap((snapshot) async {
            final hydrated = <Map<String, dynamic>>[];
            for (final doc in snapshot.docs) {
              hydrated.add(await _hydrateAvailableChartDoc(doc));
            }
            return hydrated;
          }),
    );
  }

  @override
  Future<void> setActiveChart(String chartId) async {
    final user = currentUser;
    if (user == null) return;
    await _db.collection('users').doc(user.uid).set({
      'chartId': chartId,
    }, SetOptions(merge: true));
    _cachedChartId = chartId;
    _authController.add(user);
  }

  Future<List<DocumentReference>> _collectChartSubcollectionRefs(
    DocumentReference chartRef,
  ) async {
    final results = await Future.wait([
      chartRef.collection('cycles').get(),
      chartRef.collection('supplements').get(),
      chartRef.collection('supplementLogs').get(),
    ]);

    final cyclesSnapshot = results[0];
    final supplementsSnapshot = results[1];
    final supplementLogsSnapshot = results[2];

    final List<DocumentReference> toDelete = [];

    for (final doc in cyclesSnapshot.docs) {
      final dailySnapshot = await doc.reference
          .collection('dailyEntries')
          .get();
      for (final dailyDoc in dailySnapshot.docs) {
        toDelete.add(dailyDoc.reference);
      }
      toDelete.add(doc.reference);
    }

    for (final doc in supplementsSnapshot.docs) {
      toDelete.add(doc.reference);
    }

    for (final doc in supplementLogsSnapshot.docs) {
      toDelete.add(doc.reference);
    }

    return toDelete;
  }

  @override
  Future<void> deleteChart(String chartId) async {
    final user = currentUser;
    if (user == null) return;

    final chartRef = _db.collection('charts').doc(chartId);
    final toDelete = await _collectChartSubcollectionRefs(chartRef);
    toDelete.add(chartRef);

    await _deleteDocumentsInBatches(toDelete);
    _evictChartCaches(chartId);

    if (_cachedChartId == chartId) {
      await _db.collection('users').doc(user.uid).set({
        'chartId': null,
      }, SetOptions(merge: true));
      _cachedChartId = null;
      _authController.add(user);
    }
  }

  @override
  Future<void> leaveChart(String chartId) async {
    final user = currentUser;
    if (user == null) return;

    await _withChartWriteLock(chartId, () async {
      final chartRef = _db.collection('charts').doc(chartId);

      final shouldDeleteAll = await _db.runTransaction<bool>((
        transaction,
      ) async {
        final chartSnap = await transaction.get(chartRef);
        if (!chartSnap.exists) return false;

        final chartData = chartSnap.data();
        final userIds = List<String>.from(chartData?['userIds'] ?? []);
        final isEncryptedOrMigrating =
            _FirebaseCryptoOps._hasChartEncryptionArtifacts(chartData);

        if (userIds.length <= 1) {
          throw Exception(
            "Cannot leave a chart when you are the sole collaborator. Please delete the chart instead.",
          );
        }

        userIds.removeWhere((id) => id == user.uid);

        if (userIds.isEmpty) {
          transaction.delete(chartRef);
          return true;
        }

        if (isEncryptedOrMigrating) {
          final updates = <String, dynamic>{
            'userIds': userIds,
            'keyRotationPending': true,
          };
          final rawWrappedKeys = chartData?['wrappedKeys'];
          if (rawWrappedKeys is Map) {
            final updatedWrappedKeys = Map<String, dynamic>.from(rawWrappedKeys)
              ..remove(user.uid);
            updates['wrappedKeys'] = updatedWrappedKeys;
          }
          // Best-effort removal of departing user's label from encrypted metadata
          // (skipped gracefully if the departing collaborator was never paired).
          if (chartData?['metadataCiphertext'] is Map &&
              chartData?['encryptionVersion'] != null) {
            try {
              final crypto = await _resolveChartCrypto(
                chartId,
                chartData: chartData,
              );
              final metadata = await _decryptChartMetadata(
                chartId: chartId,
                rawMetadataCiphertext: chartData!['metadataCiphertext'],
                crypto: crypto,
              );
              if (metadata.collaboratorLabels.containsKey(user.uid)) {
                final updatedLabels = Map<String, String>.from(
                  metadata.collaboratorLabels,
                )..remove(user.uid);
                final updatedEnvelope = await _encryptChartMetadata(
                  chartId: chartId,
                  metadata: metadata.copyWith(
                    collaboratorLabels: updatedLabels,
                  ),
                  storedChartKey: crypto.storedChartKey!,
                );
                updates['metadataCiphertext'] = updatedEnvelope.toMap();
              }
            } catch (e) {
              Services.logger.warning(
                'Skipping encrypted collaborator label cleanup on leaveChart',
                category: 'chart',
                metadata: {'chartId': chartId},
                error: e,
              );
            }
          }
          transaction.update(chartRef, updates);
        } else {
          final emails = DatabaseHelpers.parseChartEmails(chartData?['emails']);
          final normalizedUserEmail = (user.email ?? '').trim().toLowerCase();
          if (normalizedUserEmail.isNotEmpty) {
            emails.removeWhere(
              (emailEntry) =>
                  emailEntry.trim().toLowerCase() == normalizedUserEmail,
            );
          }
          transaction.update(chartRef, {'userIds': userIds, 'emails': emails});
        }

        return false;
      });

      if (shouldDeleteAll) {
        final toDelete = await _collectChartSubcollectionRefs(chartRef);
        await _deleteDocumentsInBatches(toDelete);
      }

      _evictChartCaches(chartId);

      if (_cachedChartId == chartId) {
        await _db.collection('users').doc(user.uid).set({
          'chartId': null,
        }, SetOptions(merge: true));
        _cachedChartId = null;
        _authController.add(user);
      }
    });
  }

  @override
  Future<PairingPayload> createChartPairingPayload(String chartId) async {
    final user = currentUser;
    if (user == null) {
      throw const ChartEncryptionException(
        'Sign in is required to share a chart pairing code.',
      );
    }

    final chartSnap = await _db.collection('charts').doc(chartId).get();
    final chartData = chartSnap.exists ? chartSnap.data() : null;
    if (chartData != null) {
      final rawPrev = chartData['rotationPreviousKeys'];
      if (rawPrev is Map && rawPrev.isNotEmpty) {
        throw const ChartEncryptionException(
          'A chart key rotation is still in progress. Finish rotating the '
          'chart key before sharing a pairing code.',
        );
      }
    }

    final crypto = await _resolveChartCrypto(
      chartId,
      forWrite: true,
      chartData: chartData,
    );
    if (!crypto.isEncrypted) {
      throw const ChartEncryptionException(
        'Only end-to-end encrypted charts support pairing codes.',
      );
    }

    final keyBytes = Uint8List.fromList(await crypto.chartKey.extractBytes());
    try {
      return PairingPayload(
        chartId: chartId,
        keyId: crypto.keyId,
        chartKeyBytes: keyBytes,
      );
    } finally {
      keyBytes.fillRange(0, keyBytes.length, 0);
    }
  }

  @override
  Future<void> acceptChartPairingPayload(PairingPayload payload) async {
    final user = currentUser;
    if (user == null) {
      throw const ChartEncryptionException(
        'Sign in is required to pair an encrypted chart.',
      );
    }

    if (!PairingPayload.isValidIdentifierSegment(payload.chartId) ||
        !PairingPayload.isValidIdentifierSegment(payload.keyId)) {
      throw const ChartEncryptionException(
        'Invalid pairing payload identifier.',
      );
    }

    final umk = _requireUnlockedUmk(user.uid);
    final generation = _cacheGeneration;
    final chartId = payload.chartId;
    final chartRef = _db.collection('charts').doc(chartId);
    final payloadKey = payload.toSecretKey();
    final storedKey = StoredChartKey(keyId: payload.keyId, key: payloadKey);

    final wrappedForReceiver = await PetalCrypto.wrapKey(
      keyToWrap: payloadKey,
      wrappingKey: umk,
      wrappingKeyId: _FirebaseCryptoOps._umkWrappingKeyId,
      context: _FirebaseCryptoOps.chartKeyWrapContext(
        chartId: chartId,
        userId: user.uid,
        keyId: payload.keyId,
      ),
    );

    // Verify and persist inside a transaction so concurrent membership/key
    // changes cannot be clobbered or bypassed.
    await _db.runTransaction((transaction) async {
      final chartSnap = await transaction.get(chartRef);
      if (!chartSnap.exists || chartSnap.data() == null) {
        throw const ChartEncryptionException(
          'Chart not found. Make sure you accepted your partner\'s invitation first.',
        );
      }

      final chartData = chartSnap.data()!;
      final userIds = List<String>.from(chartData['userIds'] ?? const []);
      if (!userIds.contains(user.uid)) {
        throw const ChartEncryptionException(
          'You are not a member of this chart yet. Accept your partner\'s '
          'invitation first, then enter the pairing code.',
        );
      }

      if (chartData['encryptionState'] == 'migrating') {
        throw const ChartEncryptionException(
          'This chart is currently upgrading to end-to-end encryption. '
          'Please wait for the upgrade to finish and try again.',
        );
      }

      final version = chartData['encryptionVersion'];
      if (version != EncryptedEnvelope.currentVersion) {
        throw ChartEncryptionException(
          'Unsupported or unencrypted chart version ($version).',
        );
      }

      final remoteKeyId = (chartData['keyId'] as String?)?.trim() ?? '';
      if (remoteKeyId.isEmpty || remoteKeyId != payload.keyId) {
        throw const ChartEncryptionException(
          'This pairing code is outdated because the chart key was rotated. '
          'Ask your partner for a new pairing code.',
        );
      }

      final rawMeta = chartData['metadataCiphertext'];
      if (rawMeta is! Map) {
        throw const ChartEncryptionException(
          'Chart is missing encrypted metadata required to verify the pairing key.',
        );
      }

      final ChartMetadata existingMetadata;
      try {
        final metaEnvelope = EncryptedEnvelope.fromMap(
          Map<String, dynamic>.from(rawMeta),
        );
        if (metaEnvelope.keyId != payload.keyId) {
          throw const ChartEncryptionException(
            'Chart metadata keyId does not match this pairing code.',
          );
        }
        final decryptedMeta = await PetalCrypto.decryptJsonMap(
          envelope: metaEnvelope,
          key: payloadKey,
          aad: _FirebaseCryptoOps._chartMetadataAad(chartId),
        );
        existingMetadata = ChartMetadata.fromMap(decryptedMeta);
      } on ChartEncryptionException {
        rethrow;
      } catch (_) {
        throw const ChartEncryptionException(
          'Invalid pairing code: key could not decrypt this chart.',
        );
      }

      final existingWrappedKeys = chartData['wrappedKeys'] is Map
          ? Map<String, dynamic>.from(chartData['wrappedKeys'] as Map)
          : <String, dynamic>{};
      existingWrappedKeys[user.uid] = wrappedForReceiver.toMap();

      final updates = <String, dynamic>{'wrappedKeys': existingWrappedKeys};

      final normalizedEmail = user.email?.trim() ?? '';
      if (normalizedEmail.isNotEmpty &&
          existingMetadata.collaboratorLabels[user.uid] != normalizedEmail) {
        final updatedLabels = Map<String, String>.from(
          existingMetadata.collaboratorLabels,
        )..[user.uid] = normalizedEmail;
        final updatedMetaEnvelope = await _encryptChartMetadata(
          chartId: chartId,
          metadata: existingMetadata.copyWith(
            collaboratorLabels: updatedLabels,
          ),
          storedChartKey: storedKey,
        );
        updates['metadataCiphertext'] = updatedMetaEnvelope.toMap();
      }

      transaction.update(chartRef, updates);
    });

    if (!_canCacheForUser(user.uid, generation)) {
      return;
    }

    _cachedChartKeys[chartId] = storedKey;
    _cachedChartEncryptionVersions[chartId] = EncryptedEnvelope.currentVersion;
    await _persistChartKeyBestEffort(
      chartId: chartId,
      keyId: payload.keyId,
      key: payloadKey,
      generation: generation,
      uid: user.uid,
    );

    if (!_canCacheForUser(user.uid, generation)) {
      return;
    }

    await _db.collection('users').doc(user.uid).set({
      'chartId': chartId,
    }, SetOptions(merge: true));

    if (_canCacheForUser(user.uid, generation)) {
      _cachedChartId = chartId;
      _authController.add(user);
    }
  }

  Future<Map<String, dynamic>> _decryptDocWithCandidateKeys({
    required EncryptedEnvelope envelope,
    required List<int> aad,
    required List<_ChartCryptoState> candidateKeys,
  }) async {
    for (final candidate in candidateKeys) {
      if (candidate.keyId == envelope.keyId) {
        return PetalCrypto.decryptJsonMap(
          envelope: envelope,
          key: candidate.chartKey,
          aad: aad,
        );
      }
    }
    throw ChartEncryptionException(
      'Unable to decrypt document encrypted under unknown keyId ${envelope.keyId}.',
    );
  }

  static const int _rotationActiveLogPriority = 1 << 30;

  @override
  Future<void> rotateChartKey(String chartId) async {
    final user = currentUser;
    if (user == null) {
      throw const ChartEncryptionException(
        'Sign in is required to rotate chart encryption keys.',
      );
    }

    await _withChartWriteLock(chartId, () async {
      final umk = _requireUnlockedUmk(user.uid);
      final generation = _cacheGeneration;
      final chartRef = _db.collection('charts').doc(chartId);

      final chartSnap = await chartRef.get();
      if (!chartSnap.exists || chartSnap.data() == null) {
        throw const ChartEncryptionException('Chart not found.');
      }

      final chartData = chartSnap.data()!;
      final userIds = List<String>.from(chartData['userIds'] ?? const []);
      if (!userIds.contains(user.uid)) {
        throw const ChartEncryptionException(
          'Only chart members can rotate the chart encryption key.',
        );
      }

      final oldCrypto = await _resolveChartCrypto(
        chartId,
        forceRefresh: true,
        forWrite: true,
        chartData: chartData,
      );
      if (!oldCrypto.isEncrypted) {
        throw const ChartEncryptionException(
          'Cannot rotate keys on an unencrypted chart.',
        );
      }

      final candidateKeys = <_ChartCryptoState>[oldCrypto];
      final keyPriorityByKeyId = <String, int>{
        oldCrypto.keyId: _rotationActiveLogPriority,
      };
      var maxStagedSeq = 0;
      final previousEntries = await _unwrapRotationPreviousKeys(
        chartId: chartId,
        chartData: chartData,
      );
      for (final entry in previousEntries) {
        if (entry.stagedSeq > maxStagedSeq) {
          maxStagedSeq = entry.stagedSeq;
        }
        if (!keyPriorityByKeyId.containsKey(entry.crypto.keyId)) {
          candidateKeys.add(entry.crypto);
          keyPriorityByKeyId[entry.crypto.keyId] = entry.stagedSeq;
        }
      }

      // 1. Fetch and decrypt all existing chart data in memory before mutating
      //    anything in Firestore (fail closed if any document cannot decrypt).
      final results = await Future.wait([
        chartRef.collection('cycles').get(),
        chartRef.collection('supplements').get(),
        chartRef.collection('supplementLogs').get(),
      ]);
      final cyclesSnap = results[0];
      final supplementsSnap = results[1];
      final logsSnap = results[2];

      final rawMeta = chartData['metadataCiphertext'];
      ChartMetadata existingMetadata = const ChartMetadata();
      if (rawMeta is Map) {
        final metaEnv = EncryptedEnvelope.fromMap(
          Map<String, dynamic>.from(rawMeta),
        );
        final decryptedMeta = await _decryptDocWithCandidateKeys(
          envelope: metaEnv,
          aad: _FirebaseCryptoOps._chartMetadataAad(chartId),
          candidateKeys: candidateKeys,
        );
        existingMetadata = ChartMetadata.fromMap(decryptedMeta);
      } else if (rawMeta != null) {
        throw const ChartEncryptionException(
          'Chart metadataCiphertext is malformed.',
        );
      }

      // Prune collaborator labels for any user who is no longer in userIds.
      final memberSet = userIds.toSet();
      final prunedLabels = <String, String>{
        for (final entry in existingMetadata.collaboratorLabels.entries)
          if (memberSet.contains(entry.key)) entry.key: entry.value,
      };
      final normalizedEmail = user.email?.trim() ?? '';
      if (normalizedEmail.isNotEmpty && !prunedLabels.containsKey(user.uid)) {
        prunedLabels[user.uid] = normalizedEmail;
      }
      final updatedMetadata = existingMetadata.copyWith(
        collaboratorLabels: prunedLabels,
      );

      final decryptedCycles = <Cycle>[];
      for (final doc in cyclesSnap.docs) {
        final data = doc.data();
        if (EncryptedEnvelope.isEncryptedDocument(data)) {
          final env = EncryptedEnvelope.fromMap(data);
          final plaintext = await _decryptDocWithCandidateKeys(
            envelope: env,
            aad: _FirebaseCryptoOps._cycleDocAad(chartId, doc.id),
            candidateKeys: candidateKeys,
          );
          final cycle = Cycle.fromMap(plaintext);
          decryptedCycles.add(
            cycle.id == doc.id ? cycle : cycle.copyWith(id: doc.id),
          );
        } else {
          final cycle = Cycle.fromMap(data);
          decryptedCycles.add(
            cycle.id == doc.id ? cycle : cycle.copyWith(id: doc.id),
          );
        }
      }

      final decryptedSupplements = <SupplementItem>[];
      for (final doc in supplementsSnap.docs) {
        final data = doc.data();
        if (EncryptedEnvelope.isEncryptedDocument(data)) {
          final env = EncryptedEnvelope.fromMap(data);
          final plaintext = await _decryptDocWithCandidateKeys(
            envelope: env,
            aad: _FirebaseCryptoOps._supplementDocAad(chartId, doc.id),
            candidateKeys: candidateKeys,
          );
          final item = SupplementItem.fromMap(plaintext);
          decryptedSupplements.add(
            item.id == doc.id ? item : item.copyWith(id: doc.id),
          );
        } else {
          final item = SupplementItem.fromMap(data);
          decryptedSupplements.add(
            item.id == doc.id ? item : item.copyWith(id: doc.id),
          );
        }
      }

      // Track precedence per dateKey so if an interrupted rotation left both an
      // older key's log doc and a newer active key's log doc for the same date,
      // the highest-precedence key always wins (active > latest stagedSeq > legacy).
      final decryptedLogsByDateKey = <String, DailySupplementLog>{};
      final decryptedLogPriority = <String, int>{};
      final oldLogDocIds = <String>[];
      for (final doc in logsSnap.docs) {
        final data = doc.data();
        oldLogDocIds.add(doc.id);
        if (EncryptedEnvelope.isEncryptedDocument(data)) {
          final env = EncryptedEnvelope.fromMap(data);
          final matchingKey = candidateKeys.firstWhere(
            (k) => k.keyId == env.keyId,
            orElse: () => throw ChartEncryptionException(
              'Unable to decrypt supplement log under unknown keyId ${env.keyId}.',
            ),
          );
          final plaintext = await PetalCrypto.decryptJsonMap(
            envelope: env,
            key: matchingKey.chartKey,
            aad: _FirebaseCryptoOps._supplementLogDocAad(chartId, doc.id),
          );
          final rawDate = plaintext['date'];
          if (rawDate is! String || rawDate.trim().isEmpty) {
            throw const ChartEncryptionException(
              'Encrypted supplement log is missing a valid date.',
            );
          }
          final log = DailySupplementLog.fromMap(plaintext);
          final expectedId = await PetalCrypto.deriveOpaqueLogId(
            chartKey: matchingKey.chartKey,
            dateKey: log.date.dateKey,
          );
          if (doc.id != expectedId) {
            throw const ChartEncryptionException(
              'Encrypted supplement log ID does not match its decrypted date.',
            );
          }
          final dateKey = log.date.dateKey;
          final priority = keyPriorityByKeyId[matchingKey.keyId] ?? 1;
          if (priority >= (decryptedLogPriority[dateKey] ?? -1)) {
            decryptedLogsByDateKey[dateKey] = log;
            decryptedLogPriority[dateKey] = priority;
          }
        } else {
          final log = DailySupplementLog.fromMap(data);
          final dateKey = log.date.dateKey;
          if (0 >= (decryptedLogPriority[dateKey] ?? -1)) {
            decryptedLogsByDateKey[dateKey] = log;
            decryptedLogPriority[dateKey] = 0;
          }
        }
      }

      // 2. Generate a fresh 256-bit ChartKey + keyId and wrap under caller's UMK.
      final newChartKey = await PetalCrypto.generateRandomKey();
      final newKeyId = PetalCrypto.generateOpaqueDocId();
      final newStoredKey = StoredChartKey(keyId: newKeyId, key: newChartKey);
      final newWrappedKey = await PetalCrypto.wrapKey(
        keyToWrap: newChartKey,
        wrappingKey: umk,
        wrappingKeyId: _FirebaseCryptoOps._umkWrappingKeyId,
        context: _FirebaseCryptoOps.chartKeyWrapContext(
          chartId: chartId,
          userId: user.uid,
          keyId: newKeyId,
        ),
      );

      // 3. Re-encrypt everything in memory and verify local roundtrip before
      //    mutating Firestore.
      final newMetadataEnvelope = await _encryptChartMetadata(
        chartId: chartId,
        metadata: updatedMetadata,
        storedChartKey: newStoredKey,
      );
      await PetalCrypto.decryptJsonMap(
        envelope: newMetadataEnvelope,
        key: newChartKey,
        aad: _FirebaseCryptoOps._chartMetadataAad(chartId),
      );

      final subcollectionMutations =
          <({DocumentReference ref, Map<String, dynamic>? setPayload})>[];

      for (final cycle in decryptedCycles) {
        final aad = _FirebaseCryptoOps._cycleDocAad(chartId, cycle.id);
        final env = await PetalCrypto.encryptJsonMap(
          plaintext: cycle.toMap(),
          key: newChartKey,
          keyId: newKeyId,
          aad: aad,
        );
        await PetalCrypto.decryptJsonMap(
          envelope: env,
          key: newChartKey,
          aad: aad,
        );
        subcollectionMutations.add((
          ref: chartRef.collection('cycles').doc(cycle.id),
          setPayload: env.toMap(),
        ));
      }

      for (final item in decryptedSupplements) {
        final aad = _FirebaseCryptoOps._supplementDocAad(chartId, item.id);
        final env = await PetalCrypto.encryptJsonMap(
          plaintext: item.toMap(),
          key: newChartKey,
          keyId: newKeyId,
          aad: aad,
        );
        await PetalCrypto.decryptJsonMap(
          envelope: env,
          key: newChartKey,
          aad: aad,
        );
        subcollectionMutations.add((
          ref: chartRef.collection('supplements').doc(item.id),
          setPayload: env.toMap(),
        ));
      }

      final newLogDocIds = <String>{};
      for (final entry in decryptedLogsByDateKey.entries) {
        final dateKey = entry.key;
        final log = entry.value;
        final newDocId = await PetalCrypto.deriveOpaqueLogId(
          chartKey: newChartKey,
          dateKey: dateKey,
        );
        newLogDocIds.add(newDocId);
        final aad = _FirebaseCryptoOps._supplementLogDocAad(chartId, newDocId);
        final env = await PetalCrypto.encryptJsonMap(
          plaintext: log.toMap(),
          key: newChartKey,
          keyId: newKeyId,
          aad: aad,
        );
        await PetalCrypto.decryptJsonMap(
          envelope: env,
          key: newChartKey,
          aad: aad,
        );
        subcollectionMutations.add((
          ref: chartRef.collection('supplementLogs').doc(newDocId),
          setPayload: env.toMap(),
        ));
      }

      for (final oldDocId in oldLogDocIds) {
        if (!newLogDocIds.contains(oldDocId)) {
          subcollectionMutations.add((
            ref: chartRef.collection('supplementLogs').doc(oldDocId),
            setPayload: null,
          ));
        }
      }

      // 4. Commit atomically with transactional CAS on `keyId` when <= 450 ops;
      //    otherwise stage `rotationPreviousKeys` + `keyRotationPending: true`
      //    under a CAS transaction, commit subcollection batches, and finalize
      //    via a second CAS transaction so concurrent rotations/leaves cannot
      //    interleave or clobber state.
      var finalized = true;
      if (subcollectionMutations.length + 1 <= 450) {
        await _db.runTransaction((transaction) async {
          final latestSnap = await transaction.get(chartRef);
          if (!latestSnap.exists || latestSnap.data() == null) {
            throw const ChartEncryptionException('Chart not found.');
          }
          final latestData = latestSnap.data()!;
          final latestUserIds = List<String>.from(
            latestData['userIds'] ?? const [],
          );
          if (!latestUserIds.contains(user.uid)) {
            throw const ChartEncryptionException(
              'Only chart members can rotate the chart encryption key.',
            );
          }
          if (latestData['encryptionState'] == 'migrating') {
            throw const ChartEncryptionException(
              'Cannot rotate chart key while encryption migration is in progress.',
            );
          }
          final latestKeyId = (latestData['keyId'] as String?)?.trim() ?? '';
          if (latestKeyId != oldCrypto.keyId) {
            throw const ChartEncryptionException(
              'Chart key changed concurrently. Please retry key rotation.',
            );
          }
          final latestMemberSet = latestUserIds.toSet();
          final collaboratorLeftConcurrently = !latestMemberSet.containsAll(
            memberSet,
          );

          for (final mutation in subcollectionMutations) {
            if (mutation.setPayload != null) {
              transaction.set(mutation.ref, mutation.setPayload!);
            } else {
              transaction.delete(mutation.ref);
            }
          }
          transaction.update(chartRef, {
            'keyId': newKeyId,
            'wrappedKeys': {user.uid: newWrappedKey.toMap()},
            'metadataCiphertext': newMetadataEnvelope.toMap(),
            'keyRotationPending': collaboratorLeftConcurrently,
            'rotationPreviousKeys': null,
          });
        });
      } else {
        final oldWrappedKeys = chartData['wrappedKeys'] is Map
            ? Map<String, dynamic>.from(chartData['wrappedKeys'] as Map)
            : <String, dynamic>{};
        final existingOldWrap = oldWrappedKeys[user.uid];
        final Map<String, dynamic> oldWrapMap;
        if (existingOldWrap is Map) {
          oldWrapMap = Map<String, dynamic>.from(existingOldWrap);
        } else {
          final rewrappedOld = await PetalCrypto.wrapKey(
            keyToWrap: oldCrypto.chartKey,
            wrappingKey: umk,
            wrappingKeyId: _FirebaseCryptoOps._umkWrappingKeyId,
            context: _FirebaseCryptoOps.chartKeyWrapContext(
              chartId: chartId,
              userId: user.uid,
              keyId: oldCrypto.keyId,
            ),
          );
          oldWrapMap = rewrappedOld.toMap();
        }

        await _db.runTransaction((transaction) async {
          final latestSnap = await transaction.get(chartRef);
          if (!latestSnap.exists || latestSnap.data() == null) {
            throw const ChartEncryptionException('Chart not found.');
          }
          final latestData = latestSnap.data()!;
          final latestUserIds = List<String>.from(
            latestData['userIds'] ?? const [],
          );
          if (!latestUserIds.contains(user.uid)) {
            throw const ChartEncryptionException(
              'Only chart members can rotate the chart encryption key.',
            );
          }
          if (latestData['encryptionState'] == 'migrating') {
            throw const ChartEncryptionException(
              'Cannot rotate chart key while encryption migration is in progress.',
            );
          }
          final latestKeyId = (latestData['keyId'] as String?)?.trim() ?? '';
          if (latestKeyId != oldCrypto.keyId) {
            throw const ChartEncryptionException(
              'Chart key changed concurrently. Please retry key rotation.',
            );
          }

          final stagedPreviousKeys = <String, dynamic>{};
          var latestMaxSeq = maxStagedSeq;
          if (latestData['rotationPreviousKeys'] is Map) {
            final existingPrev = Map<String, dynamic>.from(
              latestData['rotationPreviousKeys'] as Map,
            );
            for (final entry in existingPrev.entries) {
              stagedPreviousKeys[entry.key] = entry.value;
              if (entry.value is Map && entry.value['stagedSeq'] is int) {
                final seq = entry.value['stagedSeq'] as int;
                if (seq > latestMaxSeq) latestMaxSeq = seq;
              }
            }
          }
          stagedPreviousKeys[oldCrypto.keyId] = {
            'wrappedKey': oldWrapMap,
            'ownerUid': user.uid,
            'stagedSeq': latestMaxSeq + 1,
          };

          transaction.update(chartRef, {
            'keyId': newKeyId,
            'wrappedKeys': {user.uid: newWrappedKey.toMap()},
            'metadataCiphertext': newMetadataEnvelope.toMap(),
            'keyRotationPending': true,
            'rotationPreviousKeys': stagedPreviousKeys,
          });
        });

        final subcollectionOps = <void Function(WriteBatch batch)>[
          for (final mutation in subcollectionMutations)
            if (mutation.setPayload != null)
              (batch) => batch.set(mutation.ref, mutation.setPayload!)
            else
              (batch) => batch.delete(mutation.ref),
        ];
        await _commitBatchedWrites(subcollectionOps);

        finalized = await _db.runTransaction<bool>((transaction) async {
          final latestSnap = await transaction.get(chartRef);
          if (!latestSnap.exists || latestSnap.data() == null) return false;
          final latestData = latestSnap.data()!;
          final latestKeyId = (latestData['keyId'] as String?)?.trim() ?? '';
          if (latestKeyId != newKeyId) {
            // Another rotation already superseded this one; do not clobber it.
            return false;
          }
          final latestUserIds = List<String>.from(
            latestData['userIds'] ?? const [],
          );
          final latestMemberSet = latestUserIds.toSet();
          final collaboratorLeftConcurrently = !latestMemberSet.containsAll(
            memberSet,
          );
          transaction.update(chartRef, {
            'keyRotationPending': collaboratorLeftConcurrently,
            'rotationPreviousKeys': null,
          });
          return true;
        });
      }

      if (finalized && _canCacheForUser(user.uid, generation)) {
        _cachedChartKeys[chartId] = newStoredKey;
        _cachedChartEncryptionVersions[chartId] =
            EncryptedEnvelope.currentVersion;
        _bumpCycleCacheVersion(chartId);
        final sortedCycles = List<Cycle>.from(decryptedCycles)
          ..sort((a, b) => b.startDate.compareTo(a.startDate));
        _cachedCyclesByChart[chartId] = List.unmodifiable(sortedCycles);
        await _persistChartKeyBestEffort(
          chartId: chartId,
          keyId: newKeyId,
          key: newChartKey,
          generation: generation,
          uid: user.uid,
        );
      } else if (!finalized) {
        _evictChartKeyOnly(chartId);
      }
    });
  }

  @override
  Future<void> updateChartReminderSettings(String chartId, bool enabled) async {
    final cached = _cachedPreferencesByChart[chartId];
    if (cached != null) {
      _cachedPreferencesByChart[chartId] = cached.copyWith(
        dailyLoggingReminder: enabled,
      );
    }
    await _db.collection('charts').doc(chartId).set({
      'reminderEnabled': enabled,
      'notificationPreferences': {'dailyLoggingReminder': enabled},
    }, SetOptions(merge: true));
  }

  @override
  Stream<bool> streamChartReminderEnabled(String chartId) {
    return _db
        .collection('charts')
        .doc(chartId)
        .snapshots()
        .map((doc) => (doc.data()?['reminderEnabled'] as bool?) ?? true)
        .transform(
          StreamTransformer<bool, bool>.fromHandlers(
            handleError: (e, stackTrace, sink) {
              Services.logger.error(
                'Error streaming chart reminder enabled for $chartId',
                category: 'chart',
                error: e,
                stackTrace: stackTrace,
              );
              if (FirebaseDatabaseHelpers.isAccessLostError(e)) {
                _handleChartAccessLost(chartId);
              }
              sink.add(true);
            },
          ),
        );
  }

  @override
  Future<void> updateNotificationPreferences(
    String chartId,
    NotificationPreferences preferences,
  ) async {
    _cachedPreferencesByChart[chartId] = preferences;
    await _db.collection('charts').doc(chartId).set({
      'reminderEnabled': preferences.dailyLoggingReminder,
      'notificationPreferences': preferences.toMap(),
    }, SetOptions(merge: true));
  }

  @override
  Stream<NotificationPreferences> streamNotificationPreferences(
    String chartId,
  ) {
    return _db
        .collection('charts')
        .doc(chartId)
        .snapshots()
        .map((doc) {
          final prefs = DatabaseHelpers.parseChartNotificationPreferences(
            doc.data(),
          );
          _cachedPreferencesByChart[chartId] = prefs;
          return prefs;
        })
        .transform(
          StreamTransformer<
            NotificationPreferences,
            NotificationPreferences
          >.fromHandlers(
            handleError: (e, stackTrace, sink) {
              Services.logger.error(
                'Error streaming notification preferences for $chartId',
                category: 'chart',
                error: e,
                stackTrace: stackTrace,
              );
              if (FirebaseDatabaseHelpers.isAccessLostError(e)) {
                _handleChartAccessLost(chartId);
              }
              sink.add(const NotificationPreferences());
            },
          ),
        );
  }

  @override
  NotificationPreferences? getLatestNotificationPreferences(String chartId) {
    return _cachedPreferencesByChart[chartId];
  }

  @override
  NotificationPreferences? get latestNotificationPreferences =>
      _cachedChartId != null
      ? getLatestNotificationPreferences(_cachedChartId!)
      : null;
}
