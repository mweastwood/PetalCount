part of '../firebase_database_service.dart';

/// Thrown when an encrypted chart or document cannot be read or written
/// because the user's encryption keys are locked, missing, corrupt, rotating,
/// migrating, or awaiting spouse pairing.
class ChartEncryptionException implements Exception {
  final String message;
  final bool needsPairing;

  const ChartEncryptionException(this.message, {this.needsPairing = false});

  @override
  String toString() => 'ChartEncryptionException: $message';
}

/// Resolved encryption state for a Firestore chart.
class _ChartCryptoState {
  final int? encryptionVersion;
  final StoredChartKey? storedChartKey;
  final bool isMigrating;

  const _ChartCryptoState.plaintext()
    : encryptionVersion = null,
      storedChartKey = null,
      isMigrating = false;

  const _ChartCryptoState.encrypted({
    required int this.encryptionVersion,
    required StoredChartKey this.storedChartKey,
    this.isMigrating = false,
  });

  bool get isEncrypted => storedChartKey != null;
  String get keyId => storedChartKey!.keyId;
  SecretKey get chartKey => storedChartKey!.key;
}

/// Result of decrypting an [EncryptedEnvelope].
///
/// [crypto] is ALWAYS the chart's current active [_ChartCryptoState] (safe for
/// subsequent writes/re-encryption). When decryption fell back to an entry in
/// `rotationPreviousKeys` during an interrupted multi-batch rotation,
/// [decryptionCrypto] holds the previous key that decrypted the envelope,
/// [usedRotationFallbackKey] is `true`, and [rotationFallbackSeq] carries its
/// monotonic staging sequence number.
class _DecryptedEnvelopeResult {
  final Map<String, dynamic> plaintext;
  final _ChartCryptoState crypto;
  final _ChartCryptoState decryptionCrypto;
  final bool usedRotationFallbackKey;
  final int rotationFallbackSeq;

  const _DecryptedEnvelopeResult({
    required this.plaintext,
    required this.crypto,
    _ChartCryptoState? decryptionCrypto,
    this.usedRotationFallbackKey = false,
    this.rotationFallbackSeq = 0,
  }) : decryptionCrypto = decryptionCrypto ?? crypto;
}

mixin _FirebaseCryptoOps on _FirebaseDatabaseServiceBase {
  static const String _umkWrappingKeyId = 'umk:v1';
  static final RegExp _invalidContextChars = RegExp(r'[\s\x00-\x1F\x7F:/]');

  static void _validateWrapContextSegment(String value, String name) {
    if (value.isEmpty ||
        value != value.trim() ||
        _invalidContextChars.hasMatch(value)) {
      throw ArgumentError.value(
        value,
        name,
        '$name must be non-empty without whitespace, control chars, ":" or "/".',
      );
    }
  }

  /// Canonical key-wrap AAD context binding a wrapped Chart Key to its chart,
  /// recipient user, and rotation [keyId].
  static String chartKeyWrapContext({
    required String chartId,
    required String userId,
    required String keyId,
  }) {
    _validateWrapContextSegment(chartId, 'chartId');
    _validateWrapContextSegment(userId, 'userId');
    _validateWrapContextSegment(keyId, 'keyId');
    return 'ck:$chartId:$userId:$keyId';
  }

  static bool _hasChartEncryptionArtifacts(Map<String, dynamic>? chartData) {
    if (chartData == null) return false;
    return chartData['encryptionVersion'] != null ||
        chartData['encryptionState'] != null ||
        chartData['keyId'] != null ||
        chartData['wrappedKeys'] != null ||
        chartData['metadataCiphertext'] != null;
  }

  static List<int> _chartMetadataAad(String chartId) =>
      PetalCrypto.buildDocumentAad(
        chartId: chartId,
        collection: 'charts',
        docId: chartId,
      );

  static List<int> _cycleDocAad(String chartId, String cycleId) =>
      PetalCrypto.buildDocumentAad(
        chartId: chartId,
        collection: 'cycles',
        docId: cycleId,
      );

  static List<int> _supplementDocAad(String chartId, String supplementId) =>
      PetalCrypto.buildDocumentAad(
        chartId: chartId,
        collection: 'supplements',
        docId: supplementId,
      );

  static List<int> _supplementLogDocAad(String chartId, String docId) =>
      PetalCrypto.buildDocumentAad(
        chartId: chartId,
        collection: 'supplementLogs',
        docId: docId,
      );

  /// Requires an unlocked User Master Key for [userId] from [_keyManager],
  /// failing closed if encryption keys are locked or belong to a different user.
  SecretKey _requireUnlockedUmk(String userId) {
    final keyManager = _keyManager;
    final umk = keyManager.cachedUserMasterKey;
    final activeUid = keyManager.activeUserId;
    if (umk == null ||
        keyManager.status != UserKeyStatus.unlocked ||
        activeUid == null ||
        activeUid != userId) {
      clearEncryptionCaches();
      throw const ChartEncryptionException(
        'Encryption keys are locked. Please unlock your account first.',
      );
    }
    return umk;
  }

  String? get _currentUserIdOrNull {
    try {
      return currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  bool _canCacheForUser(String? uid, int generation) {
    if (generation != _cacheGeneration) return false;
    if (_currentUserIdOrNull != uid) return false;
    if (_keyManager.isEnforced &&
        (uid == null ||
            _keyManager.status != UserKeyStatus.unlocked ||
            _keyManager.cachedUserMasterKey == null ||
            _keyManager.activeUserId != uid)) {
      return false;
    }
    return true;
  }

  /// Resolves the encryption state (and unwrapped [SecretKey] if encrypted) for
  /// [chartId].
  ///
  /// - When [forWrite] is `true`, always reads `charts/{chartId}` to detect
  ///   key rotation, migration transitions, or stripped encryption metadata
  ///   before writing (still reusing the cached [SecretKey] when `keyId` and
  ///   `wrappedKeys[uid]` match).
  /// - When `encryptionState == 'migrating'` and [allowMigratingKey] is `false`
  ///   (e.g. write paths), fails closed with [ChartEncryptionException] so
  ///   writes can never race with migration or overwrite ciphertext with
  ///   plaintext.
  /// - When `encryptionVersion` is absent yet other encryption artifacts
  ///   (`keyId`, `wrappedKeys`, `metadataCiphertext`, `encryptionState`) exist
  ///   on the chart document, fails closed on writes instead of falling back to
  ///   plaintext.
  Future<_ChartCryptoState> _resolveChartCrypto(
    String chartId, {
    bool forceRefresh = false,
    bool forWrite = false,
    bool allowMigratingKey = false,
    Map<String, dynamic>? chartData,
  }) async {
    final uid = _currentUserIdOrNull;

    // Enforce lock / account-switch invariants: never serve stale cached chart
    // keys if no user is signed in, the account changed, or KeyManager locked.
    if (uid == null ||
        (_lastAuthUid != null && _lastAuthUid != uid) ||
        (_keyManager.isEnforced &&
            (_keyManager.status != UserKeyStatus.unlocked ||
                _keyManager.cachedUserMasterKey == null ||
                _keyManager.activeUserId != uid))) {
      clearEncryptionCaches();
    }

    if (!forceRefresh && !forWrite && chartData == null) {
      final cachedKey = _cachedChartKeys[chartId];
      final cachedVersion = _cachedChartEncryptionVersions[chartId];
      if (cachedKey != null && cachedVersion != null) {
        return _ChartCryptoState.encrypted(
          encryptionVersion: cachedVersion,
          storedChartKey: cachedKey,
        );
      }
    }

    final generation = _cacheGeneration;

    Map<String, dynamic>? effectiveChartData = chartData;
    if (effectiveChartData == null) {
      final snap = await _db.collection('charts').doc(chartId).get();
      effectiveChartData = snap.exists ? snap.data() : null;
    }

    final rawVersion = effectiveChartData?['encryptionVersion'];
    final encryptionState = effectiveChartData?['encryptionState'];
    final isMigratingState = encryptionState == 'migrating';

    if (isMigratingState && !allowMigratingKey) {
      throw const ChartEncryptionException(
        'This chart is currently upgrading to end-to-end encryption. '
        'Please wait for the upgrade to finish before making changes.',
      );
    }

    final canUseMigratingKey =
        allowMigratingKey &&
        isMigratingState &&
        effectiveChartData?['keyId'] is String &&
        effectiveChartData?['wrappedKeys'] is Map;

    if (rawVersion == null && !canUseMigratingKey) {
      if (_hasChartEncryptionArtifacts(effectiveChartData)) {
        throw const ChartEncryptionException(
          'Chart encryption metadata is incomplete or migrating. Refusing '
          'plaintext access.',
        );
      }
      if (_canCacheForUser(uid, generation)) {
        _cachedChartEncryptionVersions[chartId] = null;
      }
      return const _ChartCryptoState.plaintext();
    }

    final int effectiveVersion;
    if (rawVersion != null) {
      if (rawVersion is! int ||
          rawVersion != EncryptedEnvelope.currentVersion) {
        throw ChartEncryptionException(
          'Unsupported chart encryption version: $rawVersion. '
          'Please update PetalCount.',
        );
      }
      effectiveVersion = rawVersion;
    } else {
      effectiveVersion = EncryptedEnvelope.currentVersion;
    }

    if (uid == null) {
      throw const ChartEncryptionException(
        'Sign in is required to access an encrypted chart.',
      );
    }

    final rawKeyId = effectiveChartData!['keyId'];
    if (rawKeyId is! String || rawKeyId.trim().isEmpty) {
      throw const ChartEncryptionException(
        'Encrypted chart is missing keyId metadata.',
      );
    }
    final keyId = rawKeyId.trim();

    final wrappedKeys = effectiveChartData['wrappedKeys'];
    final rawWrap = wrappedKeys is Map ? wrappedKeys[uid] : null;
    if (rawWrap is! Map) {
      _evictChartKeyOnly(chartId);
      throw const ChartEncryptionException(
        'This chart is encrypted and requires pairing with your partner.',
        needsPairing: true,
      );
    }

    if (!forceRefresh) {
      final cachedKey = _cachedChartKeys[chartId];
      if (cachedKey != null && cachedKey.keyId == keyId) {
        // Verify UMK is still unlocked before reusing cached key.
        _requireUnlockedUmk(uid);
        if (rawVersion != null && _canCacheForUser(uid, generation)) {
          _cachedChartEncryptionVersions[chartId] = effectiveVersion;
        }
        return _ChartCryptoState.encrypted(
          encryptionVersion: effectiveVersion,
          storedChartKey: cachedKey,
          isMigrating: isMigratingState,
        );
      }
    }

    final EncryptedEnvelope wrappedEnvelope;
    try {
      wrappedEnvelope = EncryptedEnvelope.fromMap(
        Map<String, dynamic>.from(rawWrap),
      );
    } on FormatException {
      throw const ChartEncryptionException(
        'Encrypted chart key wrap is malformed.',
      );
    }

    final umk = _requireUnlockedUmk(uid);
    final SecretKey chartKey;
    try {
      chartKey = await PetalCrypto.unwrapKey(
        wrapped: wrappedEnvelope,
        wrappingKey: umk,
        context: chartKeyWrapContext(
          chartId: chartId,
          userId: uid,
          keyId: keyId,
        ),
      );
    } on PetalCryptoException {
      throw const ChartEncryptionException(
        'Could not unwrap chart key with your encryption key.',
      );
    }

    final stored = StoredChartKey(keyId: keyId, key: chartKey);
    // Only populate the active chart-key fast-path cache when the chart has
    // finalized `encryptionVersion` (never confuse a migrating chart with an
    // active encrypted chart on non-migrating code paths).
    if (rawVersion != null && _canCacheForUser(uid, generation)) {
      _cachedChartKeys[chartId] = stored;
      _cachedChartEncryptionVersions[chartId] = effectiveVersion;
      await _persistChartKeyBestEffort(
        chartId: chartId,
        keyId: keyId,
        key: chartKey,
        generation: generation,
        uid: uid,
      );
    }

    return _ChartCryptoState.encrypted(
      encryptionVersion: effectiveVersion,
      storedChartKey: stored,
      isMigrating: isMigratingState,
    );
  }

  /// Unwraps any temporary `rotationPreviousKeys` stored on `charts/{chartId}`
  /// during an interrupted multi-batch (>450 ops) key rotation.
  ///
  /// Storing a map keyed by `keyId` with monotonic `stagedSeq` ensures even
  /// consecutive mid-batch crashes never drop an earlier key while documents
  /// encrypted under it remain, and breaks duplicate-date ties deterministically.
  Future<List<({_ChartCryptoState crypto, int stagedSeq})>>
  _unwrapRotationPreviousKeys({
    required String chartId,
    required Map<String, dynamic>? chartData,
    String? requiredKeyId,
  }) async {
    if (chartData == null) return const [];
    final uid = _currentUserIdOrNull;
    if (uid == null) return const [];

    final rawPrevious = chartData['rotationPreviousKeys'];
    if (rawPrevious is! Map || rawPrevious.isEmpty) {
      return const [];
    }

    final umk = _requireUnlockedUmk(uid);
    final unwrapped = <({_ChartCryptoState crypto, int stagedSeq})>[];
    for (final entry in rawPrevious.entries) {
      final rawKeyId = entry.key;
      if (rawKeyId is! String || rawKeyId.trim().isEmpty) continue;
      final normalizedPrevKeyId = rawKeyId.trim();
      if (requiredKeyId != null && normalizedPrevKeyId != requiredKeyId) {
        continue;
      }

      final value = entry.value;
      if (value is! Map) continue;
      if (value['ownerUid'] != uid) continue;
      final rawPrevWrap = value['wrappedKey'];
      if (rawPrevWrap is! Map) continue;
      final rawSeq = value['stagedSeq'];
      final stagedSeq = rawSeq is int && rawSeq > 0 ? rawSeq : 1;

      final EncryptedEnvelope wrappedEnvelope;
      try {
        wrappedEnvelope = EncryptedEnvelope.fromMap(
          Map<String, dynamic>.from(rawPrevWrap),
        );
      } on FormatException {
        continue;
      }

      try {
        final prevKey = await PetalCrypto.unwrapKey(
          wrapped: wrappedEnvelope,
          wrappingKey: umk,
          context: chartKeyWrapContext(
            chartId: chartId,
            userId: uid,
            keyId: normalizedPrevKeyId,
          ),
        );
        unwrapped.add((
          crypto: _ChartCryptoState.encrypted(
            encryptionVersion: EncryptedEnvelope.currentVersion,
            storedChartKey: StoredChartKey(
              keyId: normalizedPrevKeyId,
              key: prevKey,
            ),
          ),
          stagedSeq: stagedSeq,
        ));
      } on PetalCryptoException {
        continue;
      } on ArgumentError {
        continue;
      }
    }
    return unwrapped;
  }

  /// Decrypts an [EncryptedEnvelope] belonging to [chartId], automatically
  /// refreshing the chart key at most once if [envelope.keyId] differs from
  /// the cached key (e.g., after a partner rotated the chart key).
  ///
  /// The returned [_DecryptedEnvelopeResult.crypto] is ALWAYS the chart's
  /// active key — never a revoked `rotationPreviousKeys` fallback key — so
  /// write callers cannot accidentally re-encrypt data under an old key.
  Future<_DecryptedEnvelopeResult> _decryptEnvelopeForChart({
    required String chartId,
    required EncryptedEnvelope envelope,
    required List<int> aad,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    var didForceRefresh = false;
    Map<String, dynamic>? fetchedChartData;
    var crypto =
        preResolvedCrypto ??
        await _resolveChartCrypto(chartId, allowMigratingKey: true);

    if (!crypto.isEncrypted || crypto.keyId != envelope.keyId) {
      didForceRefresh = true;
      final snap = await _db.collection('charts').doc(chartId).get();
      fetchedChartData = snap.exists ? snap.data() : null;
      crypto = await _resolveChartCrypto(
        chartId,
        forceRefresh: true,
        allowMigratingKey: true,
        chartData: fetchedChartData,
      );
    }

    if (!crypto.isEncrypted) {
      throw const ChartEncryptionException(
        'Encountered encrypted document on a chart without encryption keys.',
      );
    }

    if (crypto.keyId != envelope.keyId) {
      final chartDataForFallback =
          fetchedChartData ??
          (await _db.collection('charts').doc(chartId).get()).data();
      final fallbackEntries = await _unwrapRotationPreviousKeys(
        chartId: chartId,
        chartData: chartDataForFallback,
        requiredKeyId: envelope.keyId,
      );
      if (fallbackEntries.isNotEmpty) {
        final fallback = fallbackEntries.first;
        final plaintext = await PetalCrypto.decryptJsonMap(
          envelope: envelope,
          key: fallback.crypto.chartKey,
          aad: aad,
        );
        return _DecryptedEnvelopeResult(
          plaintext: plaintext,
          crypto: crypto,
          decryptionCrypto: fallback.crypto,
          usedRotationFallbackKey: true,
          rotationFallbackSeq: fallback.stagedSeq,
        );
      }
    }

    try {
      final plaintext = await PetalCrypto.decryptJsonMap(
        envelope: envelope,
        key: crypto.chartKey,
        aad: aad,
      );
      return _DecryptedEnvelopeResult(plaintext: plaintext, crypto: crypto);
    } on PetalCryptoException {
      if (!didForceRefresh && preResolvedCrypto != null) {
        final refreshed = await _resolveChartCrypto(
          chartId,
          forceRefresh: true,
          allowMigratingKey: true,
        );
        if (refreshed.isEncrypted) {
          final plaintext = await PetalCrypto.decryptJsonMap(
            envelope: envelope,
            key: refreshed.chartKey,
            aad: aad,
          );
          return _DecryptedEnvelopeResult(
            plaintext: plaintext,
            crypto: refreshed,
          );
        }
      }
      rethrow;
    }
  }

  Future<void> _persistChartKeyBestEffort({
    required String chartId,
    required String keyId,
    required SecretKey key,
    required int generation,
    required String uid,
  }) async {
    try {
      await _keyStore.saveChartKey(chartId: chartId, keyId: keyId, key: key);
      if (!_canCacheForUser(uid, generation)) {
        await _keyStore.deleteChartKey(chartId);
      }
    } catch (e) {
      Services.logger.warning(
        'Failed to persist cached chart key to KeyStoreService',
        category: 'security',
        error: e,
      );
    }
  }

  void _evictChartKeyOnly(String chartId) {
    _cachedChartKeys.remove(chartId);
    unawaited(
      _keyStore.deleteChartKey(chartId).catchError((Object e) {
        Services.logger.warning(
          'Failed to delete cached chart key from KeyStoreService',
          category: 'security',
          error: e,
        );
      }),
    );
  }

  /// Encrypts [metadata] for `charts/{chartId}.metadataCiphertext`.
  Future<EncryptedEnvelope> _encryptChartMetadata({
    required String chartId,
    required ChartMetadata metadata,
    required StoredChartKey storedChartKey,
  }) {
    return PetalCrypto.encryptJsonMap(
      plaintext: metadata.toMap(),
      key: storedChartKey.key,
      keyId: storedChartKey.keyId,
      aad: _chartMetadataAad(chartId),
    );
  }

  /// Decrypts `charts/{chartId}.metadataCiphertext` into [ChartMetadata].
  Future<ChartMetadata> _decryptChartMetadata({
    required String chartId,
    required Object? rawMetadataCiphertext,
    required _ChartCryptoState crypto,
  }) async {
    if (rawMetadataCiphertext == null) {
      return const ChartMetadata();
    }
    if (rawMetadataCiphertext is! Map) {
      throw const FormatException('metadataCiphertext must be a map.');
    }
    final envelopeMap = Map<String, dynamic>.from(rawMetadataCiphertext);
    final envelope = EncryptedEnvelope.fromMap(envelopeMap);
    final result = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _chartMetadataAad(chartId),
      preResolvedCrypto: crypto,
    );
    return ChartMetadata.fromMap(result.plaintext);
  }
}
