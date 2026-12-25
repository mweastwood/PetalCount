part of '../firebase_database_service.dart';

mixin _FirebaseCycleOps on _FirebaseDatabaseServiceBase, _FirebaseCryptoOps {
  Future<({Cycle cycle, _ChartCryptoState? crypto})> _decodeCycleDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return (cycle: Cycle.fromMap(data), crypto: null);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final decrypted = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._cycleDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );
    final cycle = Cycle.fromMap(decrypted.plaintext);
    final normalized = cycle.id == docId ? cycle : cycle.copyWith(id: docId);
    return (cycle: normalized, crypto: decrypted.crypto);
  }

  Future<Map<String, dynamic>> _encodeCycleForStorage({
    required String chartId,
    required Cycle cycle,
    required _ChartCryptoState crypto,
    Map<String, dynamic>? extraEncryptedMetadata,
  }) async {
    if (!crypto.isEncrypted) {
      return cycle.toMap();
    }
    final plaintext = <String, dynamic>{
      ...cycle.toMap(),
      ...?extraEncryptedMetadata,
    };
    final envelope = await PetalCrypto.encryptJsonMap(
      plaintext: plaintext,
      key: crypto.chartKey,
      keyId: crypto.keyId,
      aad: _FirebaseCryptoOps._cycleDocAad(chartId, cycle.id),
    );
    return envelope.toMap();
  }

  bool _isCycleChartLevelKeyError(Object error) {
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

  void _storeCyclesInCache({
    required String chartId,
    required List<Cycle> cycles,
    required int generation,
    required String? uid,
    int? expectedCacheVersion,
  }) {
    if (!_canCacheForUser(uid, generation)) return;
    if (expectedCacheVersion != null &&
        (_cycleCacheVersions[chartId] ?? 0) != expectedCacheVersion) {
      return;
    }
    final sorted = List<Cycle>.from(cycles)
      ..sort((a, b) => b.startDate.compareTo(a.startDate));
    _cachedCyclesByChart[chartId] = List.unmodifiable(sorted);
  }

  void _upsertCycleInCache({
    required String chartId,
    required Cycle cycle,
    required int generation,
    required String? uid,
  }) {
    if (!_canCacheForUser(uid, generation)) return;
    _bumpCycleCacheVersion(chartId);
    final existing = _cachedCyclesByChart[chartId];
    if (existing == null) return;
    final updated = existing.where((c) => c.id != cycle.id).toList()
      ..add(cycle);
    _storeCyclesInCache(
      chartId: chartId,
      cycles: updated,
      generation: generation,
      uid: uid,
    );
  }

  void _applyMutationPlanToCache({
    required String chartId,
    required CycleMutationPlan mutationPlan,
    required int generation,
    required String? uid,
  }) {
    if (!_canCacheForUser(uid, generation)) return;
    _bumpCycleCacheVersion(chartId);
    final existing = _cachedCyclesByChart[chartId];
    if (existing == null) return;
    final deletedIds = mutationPlan.cycleIdentifiersToDelete.toSet();
    final upsertedById = {
      for (final cycle in mutationPlan.cyclesToUpsert) cycle.id: cycle,
    };
    final merged = <Cycle>[
      for (final cycle in existing)
        if (!deletedIds.contains(cycle.id) &&
            !upsertedById.containsKey(cycle.id))
          cycle,
      ...upsertedById.values,
    ];
    _storeCyclesInCache(
      chartId: chartId,
      cycles: merged,
      generation: generation,
      uid: uid,
    );
  }

  Stream<List<Cycle>> _trackActiveCycleStream(
    String chartId,
    Stream<List<Cycle>> source,
  ) {
    StreamSubscription<List<Cycle>>? sub;
    late StreamController<List<Cycle>> controller;

    controller = StreamController<List<Cycle>>(
      onListen: () {
        sub = source.listen(
          controller.add,
          onError: (Object error, StackTrace stackTrace) {
            _bumpCycleCacheVersion(chartId);
            _cachedCyclesByChart.remove(chartId);
            controller.addError(error, stackTrace);
          },
          onDone: controller.close,
        );
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () => sub?.cancel(),
    );

    return controller.stream;
  }

  Future<({List<Cycle> cycles, _ChartCryptoState? resolvedCrypto})> _loadCycles(
    String chartId, {
    _ChartCryptoState? crypto,
    bool failOnEncryptedWhenPlaintext = false,
  }) async {
    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final startCacheVersion = _cycleCacheVersions[chartId] ?? 0;
    final cyclesSnapshot = await _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles')
        .get();

    final hasEncrypted = cyclesSnapshot.docs.any(
      (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
    );
    if (hasEncrypted &&
        failOnEncryptedWhenPlaintext &&
        crypto != null &&
        !crypto.isEncrypted) {
      throw const ChartEncryptionException(
        'Refusing plaintext cycle write: encrypted cycle documents exist on '
        'this chart.',
      );
    }

    var effectiveCrypto =
        crypto ??
        (hasEncrypted
            ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
            : null);

    final cycles = <Cycle>[];
    for (final doc in cyclesSnapshot.docs) {
      final decoded = await _decodeCycleDoc(
        chartId: chartId,
        docId: doc.id,
        data: doc.data(),
        preResolvedCrypto: effectiveCrypto,
      );
      if (decoded.crypto != null) {
        effectiveCrypto = decoded.crypto;
      }
      cycles.add(decoded.cycle);
    }
    cycles.sort((a, b) => b.startDate.compareTo(a.startDate));
    _storeCyclesInCache(
      chartId: chartId,
      cycles: cycles,
      generation: generation,
      uid: uid,
      expectedCacheVersion: startCacheVersion,
    );
    return (cycles: cycles, resolvedCrypto: effectiveCrypto);
  }

  @override
  Stream<List<Cycle>> streamCycles() {
    return _buildAuthGatedStream<List<Cycle>>(
      emptyValue: const [],
      debugLabel: 'cycles',
      subscribe: (chartId) {
        final rawStream = _db
            .collection('charts')
            .doc(chartId)
            .collection('cycles')
            .snapshots()
            .asyncMap((snap) async {
              final generation = _cacheGeneration;
              final uid = _currentUserIdOrNull;
              final startCacheVersion = _cycleCacheVersions[chartId] ?? 0;
              final hasEncrypted = snap.docs.any(
                (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
              );
              var crypto = hasEncrypted
                  ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                  : null;
              final cycles = <Cycle>[];
              for (final doc in snap.docs) {
                try {
                  final decoded = await _decodeCycleDoc(
                    chartId: chartId,
                    docId: doc.id,
                    data: doc.data(),
                    preResolvedCrypto: crypto,
                  );
                  if (decoded.crypto != null) {
                    crypto = decoded.crypto;
                  }
                  cycles.add(decoded.cycle);
                } catch (e) {
                  if (_isCycleChartLevelKeyError(e)) rethrow;
                  Services.logger.error(
                    'Skipping undecryptable cycle document',
                    category: 'security',
                    metadata: {'chartId': chartId, 'docId': doc.id},
                    error: e,
                  );
                }
              }
              cycles.sort((a, b) => b.startDate.compareTo(a.startDate));
              _storeCyclesInCache(
                chartId: chartId,
                cycles: cycles,
                generation: generation,
                uid: uid,
                expectedCacheVersion: startCacheVersion,
              );
              return cycles;
            });
        return _trackActiveCycleStream(chartId, rawStream);
      },
    );
  }

  Future<void> _applyCycleMutationPlan(
    String chartId,
    CycleMutationPlan mutationPlan, {
    _ChartCryptoState? crypto,
  }) async {
    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final effectiveCrypto =
        crypto ?? await _resolveChartCrypto(chartId, forWrite: true);
    final cyclesCollection = _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles');

    final operations = <void Function(WriteBatch batch)>[];

    for (final cycleIdentifier in mutationPlan.cycleIdentifiersToDelete) {
      final cycleReference = cyclesCollection.doc(cycleIdentifier);
      if (!effectiveCrypto.isEncrypted) {
        final legacyDailySnapshot = await cycleReference
            .collection('dailyEntries')
            .get();
        for (final legacyDailyDocument in legacyDailySnapshot.docs) {
          operations.add(
            (batch) => batch.delete(legacyDailyDocument.reference),
          );
        }
      }
      operations.add((batch) => batch.delete(cycleReference));
    }

    for (final cycle in mutationPlan.cyclesToUpsert) {
      final cycleReference = cyclesCollection.doc(cycle.id);
      if (!effectiveCrypto.isEncrypted) {
        final legacyDailySnapshot = await cycleReference
            .collection('dailyEntries')
            .get();
        for (final legacyDailyDocument in legacyDailySnapshot.docs) {
          operations.add(
            (batch) => batch.delete(legacyDailyDocument.reference),
          );
        }
      }
      final payload = await _encodeCycleForStorage(
        chartId: chartId,
        cycle: cycle,
        crypto: effectiveCrypto,
      );
      operations.add((batch) {
        batch.set(cycleReference, payload);
      });
    }

    await _commitBatchedWrites(operations);
    _applyMutationPlanToCache(
      chartId: chartId,
      mutationPlan: mutationPlan,
      generation: generation,
      uid: uid,
    );
  }

  Future<void> _reallocateAndRecalculate(String chartId) async {
    final crypto = await _resolveChartCrypto(chartId, forWrite: true);
    final loaded = await _loadCycles(
      chartId,
      crypto: crypto,
      failOnEncryptedWhenPlaintext: true,
    );
    if (loaded.cycles.isEmpty) return;

    final writeCrypto = loaded.resolvedCrypto ?? crypto;
    final updatedCycles = CreightonLogic.reallocateAndRecalculateCycles(
      loaded.cycles,
    );
    await _applyCycleMutationPlan(
      chartId,
      CycleMutationPlan(cyclesToUpsert: updatedCycles),
      crypto: writeCrypto,
    );
  }

  Future<String> _startNewCycleAndReturnId(
    String chartId,
    DateTime startDate,
    List<String> bipCodes,
    _ChartCryptoState crypto,
  ) async {
    final loaded = await _loadCycles(
      chartId,
      crypto: crypto,
      failOnEncryptedWhenPlaintext: true,
    );
    final writeCrypto = loaded.resolvedCrypto ?? crypto;
    final normalizedStartKey = startDate.toNormalizedDate().dateKey;

    final mutationPlan = CycleCoordinator.planStartNewCycle(
      existingCycles: loaded.cycles,
      startDate: startDate,
      basicInfertilePatternCodes: bipCodes,
      cycleIdBuilder: writeCrypto.isEncrypted
          ? (_) => PetalCrypto.generateOpaqueDocId()
          : null,
    );

    await _applyCycleMutationPlan(chartId, mutationPlan, crypto: writeCrypto);

    final created = mutationPlan.cyclesToUpsert.firstWhere(
      (cycle) => cycle.startDate.dateKey == normalizedStartKey,
      orElse: () => mutationPlan.cyclesToUpsert.first,
    );
    return created.id;
  }

  @override
  Future<void> startNewCycle(DateTime startDate, List<String> bipCodes) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      await _startNewCycleAndReturnId(chartId, startDate, bipCodes, crypto);
    });
  }

  @override
  Future<void> deleteCycle(String cycleId) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final loaded = await _loadCycles(
        chartId,
        crypto: crypto,
        failOnEncryptedWhenPlaintext: true,
      );
      final writeCrypto = loaded.resolvedCrypto ?? crypto;

      final mutationPlan = CycleCoordinator.planDeleteCycle(
        existingCycles: loaded.cycles,
        cycleIdentifier: cycleId,
      );

      await _applyCycleMutationPlan(chartId, mutationPlan, crypto: writeCrypto);
    });
  }

  @override
  Future<void> updateCycleStartDate(
    String cycleId,
    DateTime newStartDate,
  ) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final loaded = await _loadCycles(
        chartId,
        crypto: crypto,
        failOnEncryptedWhenPlaintext: true,
      );
      final writeCrypto = loaded.resolvedCrypto ?? crypto;

      final mutationPlan = CycleCoordinator.planUpdateCycleStartDate(
        existingCycles: loaded.cycles,
        cycleIdentifier: cycleId,
        newStartDate: newStartDate,
        preserveCycleIdentifier: writeCrypto.isEncrypted,
      );
      if (mutationPlan.cyclesToUpsert.isEmpty &&
          mutationPlan.cycleIdentifiersToDelete.isEmpty) {
        return;
      }

      await _applyCycleMutationPlan(chartId, mutationPlan, crypto: writeCrypto);
    });
  }

  @override
  Future<void> mergeCycleWithPrevious(String cycleId) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final loaded = await _loadCycles(
        chartId,
        crypto: crypto,
        failOnEncryptedWhenPlaintext: true,
      );
      final writeCrypto = loaded.resolvedCrypto ?? crypto;

      final mutationPlan = CycleCoordinator.planMergeCycleWithPrevious(
        existingCycles: loaded.cycles,
        cycleIdentifier: cycleId,
      );
      if (mutationPlan.cyclesToUpsert.isEmpty &&
          mutationPlan.cycleIdentifiersToDelete.isEmpty) {
        return;
      }

      await _applyCycleMutationPlan(chartId, mutationPlan, crypto: writeCrypto);
    });
  }

  Future<_ChartCryptoState> _resolveWriteCryptoForExistingDoc({
    required String chartId,
    required Map<String, dynamic> existingData,
    required _ChartCryptoState initialCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(existingData)) {
      return initialCrypto;
    }
    if (initialCrypto.isEncrypted &&
        existingData['keyId'] == initialCrypto.keyId) {
      return initialCrypto;
    }
    final refreshed = await _resolveChartCrypto(
      chartId,
      forceRefresh: true,
      forWrite: true,
    );
    if (!refreshed.isEncrypted) {
      throw const ChartEncryptionException(
        'Cannot overwrite an encrypted cycle document without chart keys.',
      );
    }
    return refreshed;
  }

  @override
  Future<void> updateBipCodes(String cycleId, List<String> bipCodes) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final generation = _cacheGeneration;
      final uid = _currentUserIdOrNull;
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final cycleRef = _db
          .collection('charts')
          .doc(chartId)
          .collection('cycles')
          .doc(cycleId);

      final savedCycle = await _db.runTransaction<Cycle?>((transaction) async {
        final doc = await transaction.get(cycleRef);
        if (!doc.exists || doc.data() == null) return null;

        final existingData = doc.data()!;
        var writeCrypto = await _resolveWriteCryptoForExistingDoc(
          chartId: chartId,
          existingData: existingData,
          initialCrypto: crypto,
        );
        final decoded = await _decodeCycleDoc(
          chartId: chartId,
          docId: cycleId,
          data: existingData,
          preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
        );
        if (decoded.crypto != null) {
          writeCrypto = decoded.crypto!;
        }
        final updatedCycle =
            CycleCoordinator.recalculateCycleWithBasicInfertilePattern(
              targetCycle: decoded.cycle,
              basicInfertilePatternCodes: bipCodes,
            );
        final payload = await _encodeCycleForStorage(
          chartId: chartId,
          cycle: updatedCycle,
          crypto: writeCrypto,
        );
        transaction.set(cycleRef, payload);
        return updatedCycle;
      });

      if (savedCycle != null) {
        _upsertCycleInCache(
          chartId: chartId,
          cycle: savedCycle,
          generation: generation,
          uid: uid,
        );
      }
    });
  }

  @override
  Future<void> updateManualPeakDate(String cycleId, DateTime? peakDate) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final generation = _cacheGeneration;
      final uid = _currentUserIdOrNull;
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final cycleRef = _db
          .collection('charts')
          .doc(chartId)
          .collection('cycles')
          .doc(cycleId);

      final savedCycle = await _db.runTransaction<Cycle?>((transaction) async {
        final doc = await transaction.get(cycleRef);
        if (!doc.exists || doc.data() == null) return null;

        final existingData = doc.data()!;
        var writeCrypto = await _resolveWriteCryptoForExistingDoc(
          chartId: chartId,
          existingData: existingData,
          initialCrypto: crypto,
        );
        final decoded = await _decodeCycleDoc(
          chartId: chartId,
          docId: cycleId,
          data: existingData,
          preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
        );
        if (decoded.crypto != null) {
          writeCrypto = decoded.crypto!;
        }
        final updatedCycle =
            CycleCoordinator.recalculateCycleWithManualPeakDate(
              targetCycle: decoded.cycle,
              manualPeakDate: peakDate,
            );
        final payload = await _encodeCycleForStorage(
          chartId: chartId,
          cycle: updatedCycle,
          crypto: writeCrypto,
        );
        transaction.set(cycleRef, payload);
        return updatedCycle;
      });

      if (savedCycle != null) {
        _upsertCycleInCache(
          chartId: chartId,
          cycle: savedCycle,
          generation: generation,
          uid: uid,
        );
      }
    });
  }

  Future<({String targetCycleId, _ChartCryptoState crypto})>
  _resolveEncryptedTargetCycleId({
    required String chartId,
    required DateTime date,
    required bool isHeavyOrModerateRed,
    required _ChartCryptoState crypto,
  }) async {
    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final normalizedDate = date.toNormalizedDate();
    final dateString = normalizedDate.dateKey;
    final cyclesCollection = _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles');

    // Always load authoritative cycles so partner deletions/merges or newly
    // started cycles can never be missed or resurrected from stale cache.
    final loaded = await _loadCycles(chartId, crypto: crypto);
    final effectiveCrypto = loaded.resolvedCrypto ?? crypto;
    final allCycles = loaded.cycles;

    final eligibleCycles =
        allCycles
            .where((c) => c.startDate.dateKey.compareTo(dateString) <= 0)
            .toList()
          ..sort((a, b) => b.startDate.compareTo(a.startDate));

    if (eligibleCycles.isEmpty) {
      if (allCycles.isNotEmpty) {
        final sortedAsc = List<Cycle>.from(allCycles)
          ..sort((a, b) => a.startDate.compareTo(b.startDate));
        final earliestCycle = sortedAsc.first;
        final inheritedBipCodes = earliestCycle.bipCodes.isNotEmpty
            ? earliestCycle.bipCodes
            : const <String>['6C'];
        final newId = await _startNewCycleAndReturnId(
          chartId,
          normalizedDate,
          inheritedBipCodes,
          effectiveCrypto,
        );
        return (targetCycleId: newId, crypto: effectiveCrypto);
      }

      final newCycleId = PetalCrypto.generateOpaqueDocId();
      final newCycle = Cycle(
        id: newCycleId,
        startDate: normalizedDate,
        bipCodes: const <String>['6C'],
        dailyEntries: const {},
      );
      final payload = await _encodeCycleForStorage(
        chartId: chartId,
        cycle: newCycle,
        crypto: effectiveCrypto,
      );
      await cyclesCollection.doc(newCycleId).set(payload);
      _bumpCycleCacheVersion(chartId);
      _storeCyclesInCache(
        chartId: chartId,
        cycles: [newCycle],
        generation: generation,
        uid: uid,
      );
      return (targetCycleId: newCycleId, crypto: effectiveCrypto);
    }

    final latest = eligibleCycles.first;
    if (isHeavyOrModerateRed) {
      final autoStart = CreightonLogic.evaluateAutoCycleStart(latest, date);
      if (autoStart != null) {
        final autoStartKey = autoStart.dateKey;
        for (final cycle in allCycles) {
          if (cycle.startDate.dateKey == autoStartKey) {
            return (targetCycleId: cycle.id, crypto: effectiveCrypto);
          }
        }
        final newId = await _startNewCycleAndReturnId(
          chartId,
          autoStart,
          latest.bipCodes,
          effectiveCrypto,
        );
        return (targetCycleId: newId, crypto: effectiveCrypto);
      }
    }
    return (targetCycleId: latest.id, crypto: effectiveCrypto);
  }

  @override
  Future<void> saveObservation({
    String? cycleId,
    required DateTime date,
    bool hasTime = true,
    required Sensation sensation,
    required Stretch stretch,
    required List<MucusColor> colors,
    required List<Consistency> consistencies,
    required Bleeding bleeding,
    required String bleedingColor,
    Frequency frequency = Frequency.none,
    bool intercourse = false,
    required double painLevel,
    required List<String> painTypes,
    required String comment,
    bool? isVdrsExplicit,
  }) async {
    final chartId = currentChartId;
    final user = currentUser;
    if (chartId == null || user == null) {
      Services.logger.warning(
        'saveObservation invoked without active user or chart',
        category: 'observation',
        metadata: {'chartId': chartId, 'userId': user?.uid},
      );
      return;
    }

    Services.logger.info(
      'Attempting to save observation',
      category: 'observation',
      metadata: {'chartId': chartId, 'userId': user.uid},
    );

    await _withChartWriteLock(chartId, () async {
      try {
        final generation = _cacheGeneration;
        var crypto = await _resolveChartCrypto(chartId, forWrite: true);
        final dateString = date.dateKey;
        final cyclesCollection = _db
            .collection('charts')
            .doc(chartId)
            .collection('cycles');

        final isHeavyOrModerateRed =
            (bleeding == Bleeding.heavy || bleeding == Bleeding.moderate) &&
            (bleedingColor.isEmpty || bleedingColor == Bleeding.red.code);

        String targetCycleId;

        if (crypto.isEncrypted) {
          final resolved = await _resolveEncryptedTargetCycleId(
            chartId: chartId,
            date: date,
            isHeavyOrModerateRed: isHeavyOrModerateRed,
            crypto: crypto,
          );
          targetCycleId = resolved.targetCycleId;
          crypto = resolved.crypto;
        } else {
          final eligibleCyclesSnapshot = await cyclesCollection
              .where('startDate', isLessThanOrEqualTo: dateString)
              .orderBy('startDate', descending: true)
              .limit(1)
              .get();

          if (eligibleCyclesSnapshot.docs.isEmpty) {
            final allCyclesSnap = await cyclesCollection.get();
            if (allCyclesSnap.docs.any(
              (d) => EncryptedEnvelope.isEncryptedDocument(d.data()),
            )) {
              throw const ChartEncryptionException(
                'Refusing plaintext observation write: encrypted cycle '
                'documents exist on this chart.',
              );
            }
            Cycle? earliestCycle;
            for (final doc in allCyclesSnap.docs) {
              final parsed = Cycle.fromMap(doc.data());
              if (earliestCycle == null ||
                  parsed.startDate.isBefore(earliestCycle.startDate)) {
                earliestCycle = parsed;
              }
            }
            final inheritedBipCodes =
                (earliestCycle != null && earliestCycle.bipCodes.isNotEmpty)
                ? earliestCycle.bipCodes
                : const <String>['6C'];
            if (allCyclesSnap.docs.isNotEmpty) {
              await _startNewCycleAndReturnId(
                chartId,
                date,
                inheritedBipCodes,
                crypto,
              );
            } else {
              final newCycle = Cycle(
                id: dateString,
                startDate: date,
                bipCodes: inheritedBipCodes,
                dailyEntries: const {},
              );
              await cyclesCollection.doc(dateString).set(newCycle.toMap());
            }
            targetCycleId = dateString;
          } else {
            final latest = Cycle.fromMap(
              eligibleCyclesSnapshot.docs.first.data(),
            );
            if (isHeavyOrModerateRed) {
              final autoStart = CreightonLogic.evaluateAutoCycleStart(
                latest,
                date,
              );
              if (autoStart != null) {
                final autoStartKey = autoStart.dateKey;
                final existingDoc = await cyclesCollection
                    .doc(autoStartKey)
                    .get();
                if (!existingDoc.exists) {
                  await _startNewCycleAndReturnId(
                    chartId,
                    autoStart,
                    latest.bipCodes,
                    crypto,
                  );
                }
                targetCycleId = autoStartKey;
              } else {
                targetCycleId = latest.id;
              }
            } else {
              targetCycleId = latest.id;
            }
          }
        }

        final roleContext = await DatabaseHelpers.resolveObservationRole(
          uid: user.uid,
          cachedRole: _cachedRole,
          getUserData: (uid) async {
            final userDoc = await _db.collection('users').doc(uid).get();
            return userDoc.data();
          },
        );
        final userRole = roleContext.userRole;
        if (roleContext.roleToCache != null) {
          _cachedRole = roleContext.roleToCache;
        }

        final createdObservation = Observation(
          id: CycleCoordinator.generateObservationIdentifier(),
          timestamp: date,
          hasTime: hasTime,
          sensation: sensation,
          stretch: stretch,
          colors: colors,
          consistencies: consistencies,
          bleeding: bleeding,
          bleedingColor: bleedingColor,
          frequency: frequency,
          intercourse: intercourse,
          painLevel: painLevel,
          painTypes: painTypes,
          comment: comment,
          userId: user.uid,
          userRole: userRole.code,
          isVdrsExplicit: isVdrsExplicit,
        );

        final cycleRef = cyclesCollection.doc(targetCycleId);

        final saveResult = await _db.runTransaction<ObservationSaveResult>((
          transaction,
        ) async {
          final cycleSnapshot = await transaction.get(cycleRef);
          final Cycle currentCycle;
          var writeCrypto = crypto;
          if (cycleSnapshot.exists && cycleSnapshot.data() != null) {
            final existingData = cycleSnapshot.data()!;
            writeCrypto = await _resolveWriteCryptoForExistingDoc(
              chartId: chartId,
              existingData: existingData,
              initialCrypto: crypto,
            );
            final decoded = await _decodeCycleDoc(
              chartId: chartId,
              docId: targetCycleId,
              data: existingData,
              preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
            );
            currentCycle = decoded.cycle;
            if (decoded.crypto != null) {
              writeCrypto = decoded.crypto!;
            }
          } else {
            currentCycle = Cycle(
              id: targetCycleId,
              startDate: date,
              bipCodes: const ['6C'],
              dailyEntries: const {},
            );
          }

          final result = CycleCoordinator.applyObservationToCycle(
            targetCycle: currentCycle,
            observation: createdObservation,
          );

          final updateEventId = writeCrypto.isEncrypted
              ? PetalCrypto.generateOpaqueDocId()
              : null;
          final payload = await _encodeCycleForStorage(
            chartId: chartId,
            cycle: result.updatedCycle,
            crypto: writeCrypto,
            extraEncryptedMetadata: updateEventId != null
                ? {
                    EncryptedPushNotificationHandler.lastObservationEventField:
                        {
                          'eventId': updateEventId,
                          'dateKey': dateString,
                          'observationId': createdObservation.id,
                        },
                  }
                : null,
          );
          if (writeCrypto.isEncrypted && updateEventId != null) {
            payload['lastUpdatedByUid'] = user.uid;
            payload['updateEventId'] = updateEventId;
          }
          transaction.set(cycleRef, payload);
          return result;
        });

        _upsertCycleInCache(
          chartId: chartId,
          cycle: saveResult.updatedCycle,
          generation: generation,
          uid: user.uid,
        );

        final resolvedDaily = saveResult.resolvedDailyEntry;

        try {
          final context = await DatabaseHelpers.resolveNotificationContext(
            uid: user.uid,
            chartId: chartId,
            cachedRole: _cachedRole ?? userRole.code,
            cachedPreferences: _cachedPreferencesByChart[chartId],
            getUserData: (uid) async {
              final doc = await _db.collection('users').doc(uid).get();
              return doc.data();
            },
            getChartData: (cId) async {
              final doc = await _db.collection('charts').doc(cId).get();
              return doc.data();
            },
          );

          if (roleContext.roleToCache != null && context.roleToCache != null) {
            _cachedRole = context.roleToCache;
          }
          _cachedPreferencesByChart[chartId] = context.preferencesToCache;

          await DatabaseHelpers.dispatchLocalObservationNotifications(
            resolvedDaily: resolvedDaily,
            bipCodes: saveResult.updatedCycle.bipCodes,
            userRole: context.userRole,
            preferences: context.preferences,
          );

          final now = DateTime.now();
          if (date.dateKey == now.dateKey) {
            await Services.notifications.syncReminderSchedule(
              chartId: chartId,
              reminderEnabled: context.preferences.dailyLoggingReminder,
              isTodayLogged: true,
              now: now,
              role: context.userRole,
            );
          }
        } catch (notificationError) {
          Services.logger.warning(
            'Notification dispatch error',
            category: 'notification',
            error: notificationError,
          );
        }

        Services.logger.info(
          'Observation saved successfully',
          category: 'observation',
          metadata: {'chartId': chartId},
        );
      } catch (error, stackTrace) {
        Services.logger.error(
          'Failed to save observation to Firestore',
          category: 'observation',
          metadata: {'chartId': chartId, 'userId': user.uid},
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    });
  }

  @override
  Future<void> deleteObservation({
    required String cycleId,
    required DateTime date,
    required String observationId,
  }) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    await _withChartWriteLock(chartId, () async {
      final generation = _cacheGeneration;
      final uid = _currentUserIdOrNull;
      final crypto = await _resolveChartCrypto(chartId, forWrite: true);
      final cycleRef = _db
          .collection('charts')
          .doc(chartId)
          .collection('cycles')
          .doc(cycleId);

      final savedCycle = await _db.runTransaction<Cycle?>((transaction) async {
        final doc = await transaction.get(cycleRef);
        if (!doc.exists || doc.data() == null) return null;

        final existingData = doc.data()!;
        var writeCrypto = await _resolveWriteCryptoForExistingDoc(
          chartId: chartId,
          existingData: existingData,
          initialCrypto: crypto,
        );
        final decoded = await _decodeCycleDoc(
          chartId: chartId,
          docId: cycleId,
          data: existingData,
          preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
        );
        if (decoded.crypto != null) {
          writeCrypto = decoded.crypto!;
        }
        final updatedCycle = CycleCoordinator.removeObservationFromCycle(
          targetCycle: decoded.cycle,
          date: date,
          observationIdentifier: observationId,
        );
        if (updatedCycle == null) return null;

        final payload = await _encodeCycleForStorage(
          chartId: chartId,
          cycle: updatedCycle,
          crypto: writeCrypto,
        );
        transaction.set(cycleRef, payload);
        return updatedCycle;
      });

      if (savedCycle != null) {
        _upsertCycleInCache(
          chartId: chartId,
          cycle: savedCycle,
          generation: generation,
          uid: uid,
        );

        final now = DateTime.now();
        if (uid != null && date.dateKey == now.dateKey) {
          try {
            final todayKey = now.dateKey;
            final cachedCycles = _cachedCyclesByChart[chartId];
            final isTodayLogged = cachedCycles != null
                ? cachedCycles.any(
                    (c) =>
                        c.dailyEntries[todayKey]?.observations.isNotEmpty ==
                        true,
                  )
                : savedCycle.dailyEntries[todayKey]?.observations.isNotEmpty ==
                      true;
            final context = await DatabaseHelpers.resolveNotificationContext(
              uid: uid,
              chartId: chartId,
              cachedRole: _cachedRole,
              cachedPreferences: _cachedPreferencesByChart[chartId],
              getUserData: (u) async {
                final doc = await _db.collection('users').doc(u).get();
                return doc.data();
              },
              getChartData: (cId) async {
                final doc = await _db.collection('charts').doc(cId).get();
                return doc.data();
              },
            );
            _cachedPreferencesByChart[chartId] = context.preferencesToCache;
            await Services.notifications.syncReminderSchedule(
              chartId: chartId,
              reminderEnabled: context.preferences.dailyLoggingReminder,
              isTodayLogged: isTodayLogged,
              now: now,
              role: context.userRole,
            );
          } catch (notificationError) {
            Services.logger.warning(
              'Reminder resync after deleteObservation failed',
              category: 'notification',
              error: notificationError,
            );
          }
        }
      }
    });
  }
}
