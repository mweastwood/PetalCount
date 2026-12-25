part of '../firebase_database_service.dart';

mixin _FirebaseSupplementOps
    on _FirebaseDatabaseServiceBase, _FirebaseCryptoOps {
  Future<({SupplementItem item, _ChartCryptoState? crypto})>
  _decodeSupplementDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return (item: SupplementItem.fromMap(data), crypto: null);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final decrypted = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._supplementDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );
    final item = SupplementItem.fromMap(decrypted.plaintext);
    final normalized = item.id == docId ? item : item.copyWith(id: docId);
    return (item: normalized, crypto: decrypted.crypto);
  }

  static const int _activeLogKeyPriority = 1 << 30;

  Future<({DailySupplementLog log, _ChartCryptoState? crypto, int priority})>
  _decodeSupplementLogDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return (log: DailySupplementLog.fromMap(data), crypto: null, priority: 0);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final decrypted = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._supplementLogDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );

    final rawDate = decrypted.plaintext['date'];
    if (rawDate is! String || rawDate.trim().isEmpty) {
      throw const ChartEncryptionException(
        'Encrypted supplement log is missing a valid date.',
      );
    }

    final log = DailySupplementLog.fromMap(decrypted.plaintext);
    final expectedDocId = await PetalCrypto.deriveOpaqueLogId(
      chartKey: decrypted.decryptionCrypto.chartKey,
      dateKey: log.date.dateKey,
    );
    if (docId != expectedDocId) {
      throw const ChartEncryptionException(
        'Encrypted supplement log ID does not match its decrypted date.',
      );
    }
    final priority = decrypted.usedRotationFallbackKey
        ? decrypted.rotationFallbackSeq
        : _activeLogKeyPriority;
    return (log: log, crypto: decrypted.crypto, priority: priority);
  }

  bool _isChartLevelKeyError(Object error) {
    if (error is! ChartEncryptionException) return false;
    if (error.needsPairing) return true;
    final uid = _currentUserIdOrNull;
    if (uid == null) return true;
    if (_keyManager.isEnforced &&
        (_keyManager.status != UserKeyStatus.unlocked ||
            _keyManager.cachedUserMasterKey == null ||
            _keyManager.activeUserId != uid)) {
      return true;
    }
    return false;
  }

  @override
  Stream<List<SupplementItem>> streamSupplements() {
    return _buildAuthGatedStream<List<SupplementItem>>(
      emptyValue: const [],
      debugLabel: 'supplements',
      subscribe: (chartId) => _db
          .collection('charts')
          .doc(chartId)
          .collection('supplements')
          .snapshots()
          .asyncMap((snap) async {
            final hasEncrypted = snap.docs.any(
              (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
            );
            var crypto = hasEncrypted
                ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                : null;
            final items = <SupplementItem>[];
            for (final doc in snap.docs) {
              try {
                final decoded = await _decodeSupplementDoc(
                  chartId: chartId,
                  docId: doc.id,
                  data: doc.data(),
                  preResolvedCrypto: crypto,
                );
                if (decoded.crypto != null) {
                  crypto = decoded.crypto;
                }
                items.add(decoded.item);
              } catch (e) {
                if (_isChartLevelKeyError(e)) rethrow;
                Services.logger.error(
                  'Skipping undecryptable supplement document',
                  category: 'security',
                  metadata: {'chartId': chartId, 'docId': doc.id},
                  error: e,
                );
              }
            }
            return items;
          }),
    );
  }

  @override
  Future<void> saveSupplement(SupplementItem item) async {
    final chartId = _cachedChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final initialCrypto = await _resolveChartCrypto(chartId, forWrite: true);
      final effectiveItem = item.id.trim().isEmpty
          ? item.copyWith(id: PetalCrypto.generateOpaqueDocId())
          : item;

      final docRef = _db
          .collection('charts')
          .doc(chartId)
          .collection('supplements')
          .doc(effectiveItem.id);

      await _db.runTransaction((transaction) async {
        final existingSnap = await transaction.get(docRef);
        var writeCrypto = initialCrypto;

        if (existingSnap.exists && existingSnap.data() != null) {
          final existingData = existingSnap.data()!;
          if (EncryptedEnvelope.isEncryptedDocument(existingData)) {
            if (!writeCrypto.isEncrypted ||
                existingData['keyId'] != writeCrypto.keyId) {
              writeCrypto = await _resolveChartCrypto(
                chartId,
                forceRefresh: true,
                forWrite: true,
              );
              if (!writeCrypto.isEncrypted) {
                throw const ChartEncryptionException(
                  'Cannot overwrite an encrypted supplement without chart keys.',
                );
              }
            }
          }
        }

        if (writeCrypto.isEncrypted) {
          final envelope = await PetalCrypto.encryptJsonMap(
            plaintext: effectiveItem.toMap(),
            key: writeCrypto.chartKey,
            keyId: writeCrypto.keyId,
            aad: _FirebaseCryptoOps._supplementDocAad(
              chartId,
              effectiveItem.id,
            ),
          );
          transaction.set(docRef, envelope.toMap());
        } else {
          transaction.set(
            docRef,
            effectiveItem.toMap(),
            SetOptions(merge: true),
          );
        }
      });
    });
  }

  @override
  Future<void> deleteSupplement(String supplementId) async {
    final chartId = _cachedChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      await _db
          .collection('charts')
          .doc(chartId)
          .collection('supplements')
          .doc(supplementId)
          .delete();
    });
  }

  @override
  Stream<Map<String, DailySupplementLog>> streamDailySupplementLogs() {
    return _buildAuthGatedStream<Map<String, DailySupplementLog>>(
      emptyValue: const {},
      debugLabel: 'daily supplement logs',
      subscribe: (chartId) => _db
          .collection('charts')
          .doc(chartId)
          .collection('supplementLogs')
          .snapshots()
          .asyncMap((snap) async {
            final hasEncrypted = snap.docs.any(
              (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
            );
            var crypto = hasEncrypted
                ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                : null;
            final map = <String, DailySupplementLog>{};
            final priorityByDateKey = <String, int>{};
            for (final doc in snap.docs) {
              final data = doc.data();
              final isEncryptedDoc = EncryptedEnvelope.isEncryptedDocument(
                data,
              );
              try {
                final decoded = await _decodeSupplementLogDoc(
                  chartId: chartId,
                  docId: doc.id,
                  data: data,
                  preResolvedCrypto: crypto,
                );
                if (decoded.crypto != null) {
                  crypto = decoded.crypto;
                }
                final dateKey = isEncryptedDoc
                    ? decoded.log.date.dateKey
                    : doc.id;
                final existingPriority = priorityByDateKey[dateKey] ?? -1;
                if (decoded.priority >= existingPriority) {
                  map[dateKey] = decoded.log;
                  priorityByDateKey[dateKey] = decoded.priority;
                }
              } catch (e) {
                if (_isChartLevelKeyError(e)) rethrow;
                Services.logger.error(
                  'Skipping undecryptable supplement log document',
                  category: 'security',
                  metadata: {'chartId': chartId, 'docId': doc.id},
                  error: e,
                );
              }
            }
            return map;
          }),
    );
  }

  @override
  Future<void> logSupplementDose({
    required DateTime date,
    required String supplementId,
    required SupplementTimeOfDay timeOfDay,
    required bool taken,
  }) async {
    final chartId = _cachedChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final dateKey = date.dateKey;
      final docId = crypto.isEncrypted
          ? await PetalCrypto.deriveOpaqueLogId(
              chartKey: crypto.chartKey,
              dateKey: dateKey,
            )
          : dateKey;

      final logRef = _db
          .collection('charts')
          .doc(chartId)
          .collection('supplementLogs')
          .doc(docId);

      await _db.runTransaction((transaction) async {
        final doc = await transaction.get(logRef);
        DailySupplementLog log;
        var writeCrypto = crypto;
        if (doc.exists && doc.data() != null) {
          final existingData = doc.data()!;
          final existingIsEncrypted = EncryptedEnvelope.isEncryptedDocument(
            existingData,
          );
          if (existingIsEncrypted &&
              (!writeCrypto.isEncrypted ||
                  existingData['keyId'] != writeCrypto.keyId)) {
            writeCrypto = await _resolveChartCrypto(
              chartId,
              forceRefresh: true,
              forWrite: true,
            );
            if (!writeCrypto.isEncrypted) {
              throw const ChartEncryptionException(
                'Cannot overwrite an encrypted supplement log without chart keys.',
              );
            }
          }
          final decoded = await _decodeSupplementLogDoc(
            chartId: chartId,
            docId: docId,
            data: existingData,
            preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
          );
          log = decoded.log;
          if (decoded.crypto != null) {
            writeCrypto = decoded.crypto!;
          }
        } else {
          log = DailySupplementLog(date: date, takenDoses: {});
        }

        final updatedLog = log.withToggled(supplementId, timeOfDay, taken);
        if (writeCrypto.isEncrypted) {
          final envelope = await PetalCrypto.encryptJsonMap(
            plaintext: updatedLog.toMap(),
            key: writeCrypto.chartKey,
            keyId: writeCrypto.keyId,
            aad: _FirebaseCryptoOps._supplementLogDocAad(chartId, docId),
          );
          transaction.set(logRef, envelope.toMap());
        } else {
          transaction.set(logRef, updatedLog.toMap());
        }
      });
    });
  }
}
