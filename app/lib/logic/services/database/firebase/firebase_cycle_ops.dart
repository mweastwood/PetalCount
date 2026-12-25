part of '../firebase_database_service.dart';

mixin _FirebaseCycleOps on _FirebaseDatabaseServiceBase, _FirebaseCryptoOps {
  Future<Cycle> _decodeCycleDoc({
    required String chartId,
    required String docId,
    required Map<String, dynamic> data,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(data)) {
      return Cycle.fromMap(data);
    }

    final envelope = EncryptedEnvelope.fromMap(data);
    final plaintext = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _FirebaseCryptoOps._cycleDocAad(chartId, docId),
      preResolvedCrypto: preResolvedCrypto,
    );
    final cycle = Cycle.fromMap(plaintext);
    return cycle.id == docId ? cycle : cycle.copyWith(id: docId);
  }

  Future<Map<String, dynamic>> _encodeCycleForStorage({
    required String chartId,
    required Cycle cycle,
    required _ChartCryptoState crypto,
  }) async {
    if (!crypto.isEncrypted) {
      return cycle.toMap();
    }
    final envelope = await PetalCrypto.encryptJsonMap(
      plaintext: cycle.toMap(),
      key: crypto.chartKey,
      keyId: crypto.keyId,
      aad: _FirebaseCryptoOps._cycleDocAad(chartId, cycle.id),
    );
    return envelope.toMap();
  }

  void _storeCyclesInCache({
    required String chartId,
    required List<Cycle> cycles,
    required int generation,
    required String? uid,
  }) {
    if (generation != _cacheGeneration || _currentUserIdOrNull != uid) return;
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
    if (generation != _cacheGeneration || _currentUserIdOrNull != uid) return;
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
    if (generation != _cacheGeneration || _currentUserIdOrNull != uid) return;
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
    var active = false;

    void release() {
      if (!active) return;
      active = false;
      final remaining = (_activeCycleStreamCounts[chartId] ?? 1) - 1;
      if (remaining <= 0) {
        _activeCycleStreamCounts.remove(chartId);
      } else {
        _activeCycleStreamCounts[chartId] = remaining;
      }
    }

    controller = StreamController<List<Cycle>>(
      onListen: () {
        active = true;
        _activeCycleStreamCounts[chartId] =
            (_activeCycleStreamCounts[chartId] ?? 0) + 1;
        sub = source.listen(
          controller.add,
          onError: controller.addError,
          onDone: () {
            release();
            controller.close();
          },
        );
      },
      onCancel: () {
        release();
        return sub?.cancel();
      },
    );

    return controller.stream;
  }

  Future<List<Cycle>> _loadCycles(
    String chartId, {
    _ChartCryptoState? crypto,
  }) async {
    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final cyclesSnapshot = await _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles')
        .get();

    final hasEncrypted = cyclesSnapshot.docs.any(
      (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
    );
    final effectiveCrypto =
        crypto ??
        (hasEncrypted
            ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
            : null);

    final cycles = <Cycle>[];
    for (final doc in cyclesSnapshot.docs) {
      cycles.add(
        await _decodeCycleDoc(
          chartId: chartId,
          docId: doc.id,
          data: doc.data(),
          preResolvedCrypto: effectiveCrypto,
        ),
      );
    }
    cycles.sort((a, b) => b.startDate.compareTo(a.startDate));
    _storeCyclesInCache(
      chartId: chartId,
      cycles: cycles,
      generation: generation,
      uid: uid,
    );
    return cycles;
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
              final hasEncrypted = snap.docs.any(
                (doc) => EncryptedEnvelope.isEncryptedDocument(doc.data()),
              );
              final crypto = hasEncrypted
                  ? await _resolveChartCrypto(chartId, allowMigratingKey: true)
                  : null;
              final cycles = <Cycle>[];
              for (final doc in snap.docs) {
                cycles.add(
                  await _decodeCycleDoc(
                    chartId: chartId,
                    docId: doc.id,
                    data: doc.data(),
                    preResolvedCrypto: crypto,
                  ),
                );
              }
              cycles.sort((a, b) => b.startDate.compareTo(a.startDate));
              _storeCyclesInCache(
                chartId: chartId,
                cycles: cycles,
                generation: generation,
                uid: uid,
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
    final effectiveCrypto = crypto ?? await _resolveChartCrypto(chartId);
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
    final crypto = await _resolveChartCrypto(chartId);
    final cycles = await _loadCycles(chartId, crypto: crypto);
    if (cycles.isEmpty) return;

    final updatedCycles = CreightonLogic.reallocateAndRecalculateCycles(cycles);
    await _applyCycleMutationPlan(
      chartId,
      CycleMutationPlan(cyclesToUpsert: updatedCycles),
      crypto: crypto,
    );
  }

  Future<String> _startNewCycleAndReturnId(
    String chartId,
    DateTime startDate,
    List<String> bipCodes,
    _ChartCryptoState crypto,
  ) async {
    final existingCycles = await _loadCycles(chartId, crypto: crypto);
    final normalizedStartKey = startDate.toNormalizedDate().dateKey;

    final mutationPlan = CycleCoordinator.planStartNewCycle(
      existingCycles: existingCycles,
      startDate: startDate,
      basicInfertilePatternCodes: bipCodes,
      cycleIdBuilder: crypto.isEncrypted
          ? (_) => PetalCrypto.generateOpaqueDocId()
          : null,
    );

    await _applyCycleMutationPlan(chartId, mutationPlan, crypto: crypto);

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

    final crypto = await _resolveChartCrypto(chartId);
    await _startNewCycleAndReturnId(chartId, startDate, bipCodes, crypto);
  }

  @override
  Future<void> deleteCycle(String cycleId) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    final crypto = await _resolveChartCrypto(chartId);
    final existingCycles = await _loadCycles(chartId, crypto: crypto);

    final mutationPlan = CycleCoordinator.planDeleteCycle(
      existingCycles: existingCycles,
      cycleIdentifier: cycleId,
    );

    await _applyCycleMutationPlan(chartId, mutationPlan, crypto: crypto);
  }

  @override
  Future<void> updateCycleStartDate(
    String cycleId,
    DateTime newStartDate,
  ) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    final crypto = await _resolveChartCrypto(chartId);
    final existingCycles = await _loadCycles(chartId, crypto: crypto);

    final mutationPlan = CycleCoordinator.planUpdateCycleStartDate(
      existingCycles: existingCycles,
      cycleIdentifier: cycleId,
      newStartDate: newStartDate,
      preserveCycleIdentifier: crypto.isEncrypted,
    );
    if (mutationPlan.cyclesToUpsert.isEmpty &&
        mutationPlan.cycleIdentifiersToDelete.isEmpty) {
      return;
    }

    await _applyCycleMutationPlan(chartId, mutationPlan, crypto: crypto);
  }

  @override
  Future<void> mergeCycleWithPrevious(String cycleId) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    final crypto = await _resolveChartCrypto(chartId);
    final existingCycles = await _loadCycles(chartId, crypto: crypto);

    final mutationPlan = CycleCoordinator.planMergeCycleWithPrevious(
      existingCycles: existingCycles,
      cycleIdentifier: cycleId,
    );
    if (mutationPlan.cyclesToUpsert.isEmpty &&
        mutationPlan.cycleIdentifiersToDelete.isEmpty) {
      return;
    }

    await _applyCycleMutationPlan(chartId, mutationPlan, crypto: crypto);
  }

  Future<_ChartCryptoState> _resolveWriteCryptoForExistingDoc({
    required String chartId,
    required Map<String, dynamic> existingData,
    required _ChartCryptoState initialCrypto,
  }) async {
    if (!EncryptedEnvelope.isEncryptedDocument(existingData) ||
        initialCrypto.isEncrypted) {
      return initialCrypto;
    }
    final refreshed = await _resolveChartCrypto(
      chartId,
      forceRefresh: true,
      allowMigratingKey: true,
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

    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final crypto = await _resolveChartCrypto(chartId);
    final cycleRef = _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles')
        .doc(cycleId);

    Cycle? savedCycle;
    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(cycleRef);
      if (!doc.exists || doc.data() == null) return;

      final existingData = doc.data()!;
      final writeCrypto = await _resolveWriteCryptoForExistingDoc(
        chartId: chartId,
        existingData: existingData,
        initialCrypto: crypto,
      );
      final cycle = await _decodeCycleDoc(
        chartId: chartId,
        docId: cycleId,
        data: existingData,
        preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
      );
      final updatedCycle =
          CycleCoordinator.recalculateCycleWithBasicInfertilePattern(
            targetCycle: cycle,
            basicInfertilePatternCodes: bipCodes,
          );
      final payload = await _encodeCycleForStorage(
        chartId: chartId,
        cycle: updatedCycle,
        crypto: writeCrypto,
      );
      savedCycle = updatedCycle;
      transaction.set(cycleRef, payload);
    });

    if (savedCycle != null) {
      _upsertCycleInCache(
        chartId: chartId,
        cycle: savedCycle!,
        generation: generation,
        uid: uid,
      );
    }
  }

  @override
  Future<void> updateManualPeakDate(String cycleId, DateTime? peakDate) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final crypto = await _resolveChartCrypto(chartId);
    final cycleRef = _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles')
        .doc(cycleId);

    Cycle? savedCycle;
    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(cycleRef);
      if (!doc.exists || doc.data() == null) return;

      final existingData = doc.data()!;
      final writeCrypto = await _resolveWriteCryptoForExistingDoc(
        chartId: chartId,
        existingData: existingData,
        initialCrypto: crypto,
      );
      final cycle = await _decodeCycleDoc(
        chartId: chartId,
        docId: cycleId,
        data: existingData,
        preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
      );
      final updatedCycle = CycleCoordinator.recalculateCycleWithManualPeakDate(
        targetCycle: cycle,
        manualPeakDate: peakDate,
      );
      final payload = await _encodeCycleForStorage(
        chartId: chartId,
        cycle: updatedCycle,
        crypto: writeCrypto,
      );
      savedCycle = updatedCycle;
      transaction.set(cycleRef, payload);
    });

    if (savedCycle != null) {
      _upsertCycleInCache(
        chartId: chartId,
        cycle: savedCycle!,
        generation: generation,
        uid: uid,
      );
    }
  }

  Future<String> _resolveEncryptedTargetCycleId({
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

    final hasLiveCache =
        (_activeCycleStreamCounts[chartId] ?? 0) > 0 &&
        _cachedCyclesByChart.containsKey(chartId);
    final allCycles = hasLiveCache
        ? _cachedCyclesByChart[chartId]!
        : await _loadCycles(chartId, crypto: crypto);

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
        return _startNewCycleAndReturnId(
          chartId,
          normalizedDate,
          inheritedBipCodes,
          crypto,
        );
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
        crypto: crypto,
      );
      await cyclesCollection.doc(newCycleId).set(payload);
      _storeCyclesInCache(
        chartId: chartId,
        cycles: [newCycle],
        generation: generation,
        uid: uid,
      );
      return newCycleId;
    }

    final latest = eligibleCycles.first;
    if (isHeavyOrModerateRed) {
      final autoStart = CreightonLogic.evaluateAutoCycleStart(latest, date);
      if (autoStart != null) {
        final autoStartKey = autoStart.dateKey;
        for (final cycle in allCycles) {
          if (cycle.startDate.dateKey == autoStartKey) {
            return cycle.id;
          }
        }
        return _startNewCycleAndReturnId(
          chartId,
          autoStart,
          latest.bipCodes,
          crypto,
        );
      }
    }
    return latest.id;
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

    try {
      final generation = _cacheGeneration;
      final crypto = await _resolveChartCrypto(chartId);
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
        targetCycleId = await _resolveEncryptedTargetCycleId(
          chartId: chartId,
          date: date,
          isHeavyOrModerateRed: isHeavyOrModerateRed,
          crypto: crypto,
        );
      } else {
        final eligibleCyclesSnapshot = await cyclesCollection
            .where('startDate', isLessThanOrEqualTo: dateString)
            .orderBy('startDate', descending: true)
            .limit(1)
            .get();

        if (eligibleCyclesSnapshot.docs.isEmpty) {
          final anyCycleSnapshot = await cyclesCollection
              .orderBy('startDate')
              .limit(1)
              .get();
          final earliestCycle = anyCycleSnapshot.docs.isNotEmpty
              ? Cycle.fromMap(anyCycleSnapshot.docs.first.data())
              : null;
          final inheritedBipCodes =
              (earliestCycle != null && earliestCycle.bipCodes.isNotEmpty)
              ? earliestCycle.bipCodes
              : const <String>['6C'];
          if (anyCycleSnapshot.docs.isNotEmpty) {
            await startNewCycle(date, inheritedBipCodes);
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
                await startNewCycle(autoStart, latest.bipCodes);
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
      late ObservationSaveResult saveResult;

      await _db.runTransaction((transaction) async {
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
          currentCycle = await _decodeCycleDoc(
            chartId: chartId,
            docId: targetCycleId,
            data: existingData,
            preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
          );
        } else {
          currentCycle = Cycle(
            id: targetCycleId,
            startDate: date,
            bipCodes: const ['6C'],
            dailyEntries: const {},
          );
        }

        saveResult = CycleCoordinator.applyObservationToCycle(
          targetCycle: currentCycle,
          observation: createdObservation,
        );

        final payload = await _encodeCycleForStorage(
          chartId: chartId,
          cycle: saveResult.updatedCycle,
          crypto: writeCrypto,
        );
        transaction.set(cycleRef, payload);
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
  }

  @override
  Future<void> deleteObservation({
    required String cycleId,
    required DateTime date,
    required String observationId,
  }) async {
    final chartId = currentChartId;
    if (chartId == null) return;

    final generation = _cacheGeneration;
    final uid = _currentUserIdOrNull;
    final crypto = await _resolveChartCrypto(chartId);
    final cycleRef = _db
        .collection('charts')
        .doc(chartId)
        .collection('cycles')
        .doc(cycleId);

    Cycle? savedCycle;
    await _db.runTransaction((transaction) async {
      final doc = await transaction.get(cycleRef);
      if (!doc.exists || doc.data() == null) return;

      final existingData = doc.data()!;
      final writeCrypto = await _resolveWriteCryptoForExistingDoc(
        chartId: chartId,
        existingData: existingData,
        initialCrypto: crypto,
      );
      final cycle = await _decodeCycleDoc(
        chartId: chartId,
        docId: cycleId,
        data: existingData,
        preResolvedCrypto: writeCrypto.isEncrypted ? writeCrypto : null,
      );
      final updatedCycle = CycleCoordinator.removeObservationFromCycle(
        targetCycle: cycle,
        date: date,
        observationIdentifier: observationId,
      );
      if (updatedCycle == null) return;

      final payload = await _encodeCycleForStorage(
        chartId: chartId,
        cycle: updatedCycle,
        crypto: writeCrypto,
      );
      savedCycle = updatedCycle;
      transaction.set(cycleRef, payload);
    });

    if (savedCycle != null) {
      _upsertCycleInCache(
        chartId: chartId,
        cycle: savedCycle!,
        generation: generation,
        uid: uid,
      );
    }
  }
}
