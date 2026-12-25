part of '../firebase_database_service.dart';

/// Thrown when an encrypted chart or document cannot be read or written
/// because the user's encryption keys are locked, missing, corrupt, or awaiting
/// spouse pairing.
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

  const _ChartCryptoState.plaintext()
    : encryptionVersion = null,
      storedChartKey = null;

  const _ChartCryptoState.encrypted({
    required int this.encryptionVersion,
    required StoredChartKey this.storedChartKey,
  });

  bool get isEncrypted => encryptionVersion != null;
  String get keyId => storedChartKey!.keyId;
  SecretKey get chartKey => storedChartKey!.key;
}

mixin _FirebaseCryptoOps on _FirebaseDatabaseServiceBase {
  static const String _umkWrappingKeyId = 'umk:v1';

  /// Canonical key-wrap AAD context binding a wrapped Chart Key to its chart,
  /// recipient user, and rotation [keyId].
  static String chartKeyWrapContext({
    required String chartId,
    required String userId,
    required String keyId,
  }) => 'ck:$chartId:$userId:$keyId';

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
        (activeUid != null && activeUid != userId)) {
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

  /// Resolves the encryption state (and unwrapped [SecretKey] if encrypted) for
  /// [chartId].
  ///
  /// - Returns [_ChartCryptoState.plaintext] when the chart document has no
  ///   `encryptionVersion` (unless [allowMigratingKey] is `true` and the chart
  ///   is actively in `encryptionState == 'migrating'` with a valid `keyId` and
  ///   `wrappedKeys` map).
  /// - Fails closed with [ChartEncryptionException] if the chart is encrypted
  ///   but the user's UMK is locked, the encryption version is unsupported, or
  ///   `wrappedKeys[uid]` is missing (`needsPairing: true`).
  Future<_ChartCryptoState> _resolveChartCrypto(
    String chartId, {
    bool forceRefresh = false,
    bool allowMigratingKey = false,
    Map<String, dynamic>? chartData,
  }) async {
    final uid = _currentUserIdOrNull;

    // Enforce lock state: if keyManager is enforced and locked/switched, never
    // serve previously cached chart keys.
    if (_keyManager.isEnforced &&
        (uid == null ||
            _keyManager.status != UserKeyStatus.unlocked ||
            _keyManager.cachedUserMasterKey == null ||
            (_keyManager.activeUserId != null &&
                _keyManager.activeUserId != uid))) {
      clearEncryptionCaches();
    }

    if (!forceRefresh && chartData == null) {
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
    final isMigrating =
        allowMigratingKey &&
        effectiveChartData?['encryptionState'] == 'migrating' &&
        effectiveChartData?['keyId'] is String &&
        effectiveChartData?['wrappedKeys'] is Map;

    if (rawVersion == null && !isMigrating) {
      if (generation == _cacheGeneration) {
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
        if (generation == _cacheGeneration) {
          _cachedChartEncryptionVersions[chartId] = effectiveVersion;
        }
        return _ChartCryptoState.encrypted(
          encryptionVersion: effectiveVersion,
          storedChartKey: cachedKey,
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
    if (generation == _cacheGeneration && currentUser?.uid == uid) {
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
    );
  }

  /// Decrypts an [EncryptedEnvelope] belonging to [chartId], automatically
  /// refreshing the chart key once if [envelope.keyId] differs from the cached
  /// key (e.g., after a partner rotated the chart key).
  Future<Map<String, dynamic>> _decryptEnvelopeForChart({
    required String chartId,
    required EncryptedEnvelope envelope,
    required List<int> aad,
    _ChartCryptoState? preResolvedCrypto,
  }) async {
    var crypto =
        preResolvedCrypto ??
        await _resolveChartCrypto(chartId, allowMigratingKey: true);

    if (!crypto.isEncrypted || crypto.keyId != envelope.keyId) {
      crypto = await _resolveChartCrypto(
        chartId,
        forceRefresh: true,
        allowMigratingKey: true,
      );
    }

    if (!crypto.isEncrypted) {
      throw const ChartEncryptionException(
        'Encountered encrypted document on a chart without encryption keys.',
      );
    }

    try {
      return await PetalCrypto.decryptJsonMap(
        envelope: envelope,
        key: crypto.chartKey,
        aad: aad,
      );
    } on PetalCryptoException {
      // If key rotation occurred concurrently without keyId change or stale
      // cache, force one refresh and retry before failing closed.
      if (preResolvedCrypto != null) {
        final refreshed = await _resolveChartCrypto(
          chartId,
          forceRefresh: true,
          allowMigratingKey: true,
        );
        if (refreshed.isEncrypted) {
          return PetalCrypto.decryptJsonMap(
            envelope: envelope,
            key: refreshed.chartKey,
            aad: aad,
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
      if (generation != _cacheGeneration || currentUser?.uid != uid) {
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
    final plaintext = await _decryptEnvelopeForChart(
      chartId: chartId,
      envelope: envelope,
      aad: _chartMetadataAad(chartId),
      preResolvedCrypto: crypto,
    );
    return ChartMetadata.fromMap(plaintext);
  }
}
