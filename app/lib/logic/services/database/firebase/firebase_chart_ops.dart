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

    final chartRef = _db.collection('charts').doc(chartId);

    final shouldDeleteAll = await _db.runTransaction<bool>((transaction) async {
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

      userIds.remove(user.uid);

      if (userIds.isEmpty) {
        transaction.delete(chartRef);
        return true;
      }

      if (isEncryptedOrMigrating) {
        final updates = <String, dynamic>{'userIds': userIds};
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
                metadata: metadata.copyWith(collaboratorLabels: updatedLabels),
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
