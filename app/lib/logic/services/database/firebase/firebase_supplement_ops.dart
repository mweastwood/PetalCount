part of '../firebase_database_service.dart';

mixin _FirebaseSupplementOps
    on _FirebaseDatabaseServiceBase, _FirebaseCryptoOps {
  Future<SupplementItem> _decodeSupplementDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return SupplementItem.fromMap(data);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final plaintext = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._supplementDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );
    final item = SupplementItem.fromMap(plaintext);
    return item.id.isEmpty ? item.copyWith(id: docId) : item;
  }

  Future<DailySupplementLog> _decodeSupplementLogDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return DailySupplementLog.fromMap(data);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final plaintext = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._supplementLogDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );
    return DailySupplementLog.fromMap(plaintext);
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
            final crypto = hasEncrypted
                ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                : null;
            final items = <SupplementItem>[];
            for (final doc in snap.docs) {
              items.add(
                await _decodeSupplementDoc(
                  chartId: chartId,
                  docId: doc.id,
                  data: doc.data(),
                  preResolvedCrypto: crypto,
                ),
              );
            }
            return items;
          }),
    );
  }

  @override
  Future<void> saveSupplement(SupplementItem item) async {
    final chartId = _cachedChartId;
    if (chartId == null) return;

    final crypto = await _resolveChartCrypto(chartId);
    final effectiveItem = item.id.trim().isEmpty
        ? item.copyWith(id: PetalCrypto.generateOpaqueDocId())
        : item;

    final docRef = _db
        .collection('charts')
        .doc(chartId)
        .collection('supplements')
        .doc(effectiveItem.id);

    if (crypto.isEncrypted) {
      final envelope = await PetalCrypto.encryptJsonMap(
        plaintext: effectiveItem.toMap(),
        key: crypto.chartKey,
        keyId: crypto.keyId,
        aad: _FirebaseCryptoOps._supplementDocAad(chartId, effectiveItem.id),
      );
      await docRef.set(envelope.toMap());
    } else {
      await docRef.set(effectiveItem.toMap(), SetOptions(merge: true));
    }
  }

  @override
  Future<void> deleteSupplement(String supplementId) async {
    final chartId = _cachedChartId;
    if (chartId == null) return;

    await _db
        .collection('charts')
        .doc(chartId)
        .collection('supplements')
        .doc(supplementId)
        .delete();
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
            final crypto = hasEncrypted
                ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                : null;
            final map = <String, DailySupplementLog>{};
            final encryptedDateKeys = <String>{};
            for (final doc in snap.docs) {
              final data = doc.data();
              final isEncryptedDoc = EncryptedEnvelope.isEncryptedDocument(
                data,
              );
              final log = await _decodeSupplementLogDoc(
                chartId: chartId,
                docId: doc.id,
                data: data,
                preResolvedCrypto: crypto,
              );
              if (isEncryptedDoc) {
                final dateKey = log.date.dateKey;
                map[dateKey] = log;
                encryptedDateKeys.add(dateKey);
              } else if (!encryptedDateKeys.contains(doc.id)) {
                map[doc.id] = log;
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

    final crypto = await _resolveChartCrypto(chartId);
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
        if (existingIsEncrypted && !writeCrypto.isEncrypted) {
          writeCrypto = await _resolveChartCrypto(
            chartId,
            forceRefresh: true,
            allowMigratingKey: true,
          );
          if (!writeCrypto.isEncrypted) {
            throw const ChartEncryptionException(
              'Cannot overwrite an encrypted supplement log without chart keys.',
            );
          }
        }
        log = await _decodeSupplementLogDoc(
          chartId: chartId,
          docId: docId,
          data: existingData,
          preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
        );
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
  }
}
