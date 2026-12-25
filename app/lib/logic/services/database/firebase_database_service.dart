import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:core/core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../app_config.dart';
import '../../app_route_manager.dart';
import '../notification/encrypted_push_handler.dart';
import '../security/key_manager_service.dart';
import '../security/key_store_service.dart';
import '../services.dart';
import 'database_helpers.dart';
import 'database_service_interface.dart';
import 'firebase_database_helpers.dart';

export 'database_helpers.dart'
    show NotificationDispatchContext, ObservationRoleContext;

part 'firebase/firebase_auth_user_ops.dart';
part 'firebase/firebase_chart_ops.dart';
part 'firebase/firebase_crypto_ops.dart';
part 'firebase/firebase_cycle_ops.dart';
part 'firebase/firebase_supplement_ops.dart';

abstract class _FirebaseDatabaseServiceBase implements DatabaseService {
  final FirebaseAuth? _authInstance;
  final FirebaseFirestore? _dbInstance;
  final GoogleSignIn? _googleSignInInstance;
  KeyManagerService? _keyManagerInstance;
  final KeyStoreService? _keyStoreInstance;
  KeyManagerService? _listenedKeyManager;
  bool _googleSignInInitialized = false;

  FirebaseAuth get _auth => _authInstance ?? FirebaseAuth.instance;
  FirebaseFirestore get _db => _dbInstance ?? FirebaseFirestore.instance;
  FirebaseFirestore get firestore => _db;
  GoogleSignIn get _googleSignIn =>
      _googleSignInInstance ?? GoogleSignIn.instance;
  KeyManagerService get _keyManager =>
      _keyManagerInstance ?? Services.keyManager;
  KeyStoreService get _keyStore => _keyStoreInstance ?? Services.keyStore;

  String? _cachedChartId;
  String? _cachedRole;
  String? _lastAuthUid;
  int _cacheGeneration = 0;
  int _authEventGeneration = 0;
  final Map<String, NotificationPreferences> _cachedPreferencesByChart = {};
  final Map<String, StoredChartKey> _cachedChartKeys = {};
  final Map<String, int?> _cachedChartEncryptionVersions = {};
  final Map<String, List<Cycle>> _cachedCyclesByChart = {};
  final Map<String, int> _cycleCacheVersions = {};
  final Map<String, Future<void>> _chartWriteQueues = {};
  final StreamController<User?> _authController =
      StreamController<User?>.broadcast();

  _FirebaseDatabaseServiceBase({
    FirebaseAuth? auth,
    FirebaseFirestore? db,
    GoogleSignIn? googleSignIn,
    KeyManagerService? keyManager,
    KeyStoreService? keyStore,
  }) : _authInstance = auth,
       _dbInstance = db,
       _googleSignInInstance = googleSignIn,
       _keyManagerInstance = keyManager,
       _keyStoreInstance = keyStore {
    if (keyManager != null) {
      attachKeyManager(keyManager);
    }
  }

  /// Attaches [keyManager] so locking or switching users proactively clears
  /// in-memory chart encryption keys and decrypted cycle caches immediately.
  void attachKeyManager(KeyManagerService keyManager) {
    if (identical(_listenedKeyManager, keyManager)) {
      _keyManagerInstance = keyManager;
      return;
    }
    _listenedKeyManager?.removeListener(_onKeyManagerChanged);
    _keyManagerInstance = keyManager;
    _listenedKeyManager = keyManager;
    keyManager.addListener(_onKeyManagerChanged);
  }

  void _onKeyManagerChanged() {
    final km = _listenedKeyManager;
    if (km == null) return;
    if (km.isEnforced &&
        (km.status != UserKeyStatus.unlocked ||
            km.cachedUserMasterKey == null)) {
      clearEncryptionCaches();
    }
  }

  /// Serializes write operations targeting the same [chartId] so concurrent
  /// mutations (e.g. rapid `saveObservation` taps or key rotation) cannot race.
  Future<T> _withChartWriteLock<T>(
    String chartId,
    Future<T> Function() action,
  ) {
    final previous = _chartWriteQueues[chartId] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = previous.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    late final Future<void> entry;
    entry = next.whenComplete(() {
      if (identical(_chartWriteQueues[chartId], entry)) {
        _chartWriteQueues.remove(chartId);
      }
    });
    _chartWriteQueues[chartId] = entry;
    return completer.future;
  }

  int _bumpCycleCacheVersion(String chartId) {
    final next = (_cycleCacheVersions[chartId] ?? 0) + 1;
    _cycleCacheVersions[chartId] = next;
    return next;
  }

  /// Clears all in-memory chart encryption keys and decrypted cycle caches and
  /// advances the cache generation so in-flight async operations cannot
  /// repopulate stale state after sign-out or key lock.
  void clearEncryptionCaches() {
    _cacheGeneration++;
    _cachedChartKeys.clear();
    _cachedChartEncryptionVersions.clear();
    _cachedCyclesByChart.clear();
    for (final chartId in _cycleCacheVersions.keys.toList()) {
      _cycleCacheVersions[chartId] = (_cycleCacheVersions[chartId] ?? 0) + 1;
    }
  }

  /// Evicts all in-memory and device-persisted caches for a single [chartId]
  /// (e.g. on chart deletion, leaving a chart, or losing chart access).
  void _evictChartCaches(String chartId) {
    _cacheGeneration++;
    _bumpCycleCacheVersion(chartId);
    _cachedPreferencesByChart.remove(chartId);
    _cachedChartKeys.remove(chartId);
    _cachedChartEncryptionVersions.remove(chartId);
    _cachedCyclesByChart.remove(chartId);
    unawaited(
      _keyStore.deleteChartKey(chartId).catchError((Object e) {
        Services.logger.warning(
          'Failed to delete cached chart key on chart eviction',
          category: 'security',
          error: e,
        );
      }),
    );
  }

  void dispose() {
    _listenedKeyManager?.removeListener(_onKeyManagerChanged);
    _listenedKeyManager = null;
  }

  Future<void> _handleChartAccessLost(String chartId) async {
    final user = currentUser;
    _evictChartCaches(chartId);
    if (user != null && _cachedChartId == chartId) {
      _cachedChartId = null;
      try {
        await _db.collection('users').doc(user.uid).set({
          'chartId': null,
        }, SetOptions(merge: true));
      } catch (e) {
        Services.logger.warning(
          'Error clearing chartId on access lost',
          category: 'database',
          error: e,
        );
      }
      _authController.add(user);
    }
  }

  Future<void> _cleanupStaleChartReference(String uid, String chartId) async {
    if (_cachedChartId == chartId) {
      _cachedChartId = null;
    }
    _evictChartCaches(chartId);
    try {
      await _db.collection('users').doc(uid).set({
        'chartId': null,
      }, SetOptions(merge: true));
    } catch (e) {
      Services.logger.error(
        'Error clearing stale chartId in Firestore',
        category: 'database',
        error: e,
      );
    }
  }

  Future<String?> _fetchChartId(String uid) async {
    try {
      final doc = await _db.collection('users').doc(uid).get();
      if (!doc.exists) {
        return null;
      }
      final chartId = doc.data()?['chartId'] as String?;
      if (chartId == null || chartId.isEmpty) {
        return null;
      }

      try {
        final chartDoc = await _db.collection('charts').doc(chartId).get();
        if (!chartDoc.exists) {
          await _cleanupStaleChartReference(uid, chartId);
          return null;
        }

        final userIds = (chartDoc.data()?['userIds'] as List?)?.cast<dynamic>();
        if (userIds == null || !userIds.contains(uid)) {
          await _cleanupStaleChartReference(uid, chartId);
          return null;
        }

        return chartId;
      } catch (e) {
        Services.logger.error(
          'Error verifying chart $chartId for user $uid',
          category: 'database',
          error: e,
        );
        if (FirebaseDatabaseHelpers.isAccessLostError(e)) {
          await _cleanupStaleChartReference(uid, chartId);
          return null;
        }
        // For transient/network errors, preserve the user's chartId in Firestore
        return chartId;
      }
    } catch (e) {
      Services.logger.error(
        'Error fetching chartId',
        category: 'database',
        error: e,
      );
    }
    return null;
  }

  Future<void> _commitBatchedWrites(
    List<void Function(WriteBatch batch)> operations, {
    int batchLimit = 450,
  }) async {
    return FirebaseDatabaseHelpers.commitBatchedOperations<WriteBatch>(
      operations: operations,
      batchFactory: () => _db.batch(),
      commitBatch: (batch) => batch.commit(),
      batchLimit: batchLimit,
    );
  }

  Future<void> _deleteDocumentsInBatches(
    List<DocumentReference> docRefs,
  ) async {
    if (docRefs.isEmpty) return;
    final operations = docRefs
        .map(
          (ref) =>
              (WriteBatch batch) => batch.delete(ref),
        )
        .toList();
    await _commitBatchedWrites(operations);
  }

  Stream<T> _buildUserGatedStream<T>({
    required T emptyValue,
    required Stream<T> Function(String uid) subscribe,
    String? debugLabel,
  }) {
    return FirebaseDatabaseHelpers.buildUserGatedStreamHelper<T>(
      getCurrentUserId: () => currentUser?.uid,
      authStateChanges: authStateChanges,
      emptyValue: emptyValue,
      subscribe: subscribe,
      debugLabel: debugLabel,
    );
  }

  Stream<T> _buildAuthGatedStream<T>({
    required T emptyValue,
    required Stream<T> Function(String chartId) subscribe,
    String? debugLabel,
  }) {
    return FirebaseDatabaseHelpers.buildAuthGatedStreamHelper<T>(
      getCurrentChartId: () => currentChartId,
      authStateChanges: authStateChanges,
      emptyValue: emptyValue,
      subscribe: subscribe,
      debugLabel: debugLabel,
      onAccessLost: _handleChartAccessLost,
    );
  }
}

class FirebaseDatabaseService extends _FirebaseDatabaseServiceBase
    with
        _FirebaseCryptoOps,
        _FirebaseAuthUserOps,
        _FirebaseChartOps,
        _FirebaseCycleOps,
        _FirebaseSupplementOps {
  FirebaseDatabaseService({
    super.auth,
    super.db,
    super.googleSignIn,
    super.keyManager,
    super.keyStore,
  }) {
    try {
      _lastAuthUid = _auth.currentUser?.uid;
      _auth.authStateChanges().listen((user) async {
        final authGen = ++_authEventGeneration;
        final previousUid = _lastAuthUid;
        _lastAuthUid = user?.uid;
        if (user != null) {
          if (previousUid != null && previousUid != user.uid) {
            AppRouteManager.clearPendingPairingPayload();
            _cachedRole = null;
            _cachedPreferencesByChart.clear();
            clearEncryptionCaches();
          }
          final fetchedChartId = await _fetchChartId(user.uid);
          if (authGen != _authEventGeneration ||
              _currentUserIdOrNull != user.uid) {
            return;
          }
          _cachedChartId = fetchedChartId;
        } else {
          if (previousUid != null) {
            AppRouteManager.clearPendingPairingPayload();
          }
          _cachedChartId = null;
          _cachedRole = null;
          _cachedPreferencesByChart.clear();
          clearEncryptionCaches();
        }
        _authController.add(user);
      });
    } catch (_) {}
  }

  @visibleForTesting
  set cachedChartId(String? id) => _cachedChartId = id;

  @visibleForTesting
  String? get cachedRole => _cachedRole;

  @visibleForTesting
  set cachedRole(String? role) => _cachedRole = role;

  @visibleForTesting
  Map<String, List<Cycle>> get cachedCyclesByChart =>
      Map.unmodifiable(_cachedCyclesByChart);

  @visibleForTesting
  bool hasCachedChartKey(String chartId) =>
      _cachedChartKeys.containsKey(chartId);

  @visibleForTesting
  Future<void> reallocateAndRecalculate(String chartId) =>
      _reallocateAndRecalculate(chartId);

  @visibleForTesting
  Future<String?> fetchChartId(String uid) => _fetchChartId(uid);

  @visibleForTesting
  Future<void> handleChartAccessLost(String chartId) =>
      _handleChartAccessLost(chartId);

  @visibleForTesting
  static bool isAccessLostError(dynamic e) =>
      FirebaseDatabaseHelpers.isAccessLostError(e);

  @visibleForTesting
  static Future<void> commitBatchedOperations<T>({
    required List<void Function(T batch)> operations,
    required T Function() batchFactory,
    required Future<void> Function(T batch) commitBatch,
    int batchLimit = 450,
  }) => FirebaseDatabaseHelpers.commitBatchedOperations<T>(
    operations: operations,
    batchFactory: batchFactory,
    commitBatch: commitBatch,
    batchLimit: batchLimit,
  );

  @visibleForTesting
  static Stream<T> buildGatedStreamHelper<T>({
    required String? Function() getKey,
    required Stream<dynamic> authStateChanges,
    required T emptyValue,
    required Stream<T> Function(String key) subscribe,
    String? debugLabel,
    Future<void> Function(String key)? onAccessLost,
  }) => FirebaseDatabaseHelpers.buildGatedStreamHelper<T>(
    getKey: getKey,
    authStateChanges: authStateChanges,
    emptyValue: emptyValue,
    subscribe: subscribe,
    debugLabel: debugLabel,
    onAccessLost: onAccessLost,
  );

  @visibleForTesting
  static Stream<T> buildUserGatedStreamHelper<T>({
    required String? Function() getCurrentUserId,
    required Stream<dynamic> authStateChanges,
    required T emptyValue,
    required Stream<T> Function(String uid) subscribe,
    String? debugLabel,
    Future<void> Function(String uid)? onAccessLost,
  }) => FirebaseDatabaseHelpers.buildUserGatedStreamHelper<T>(
    getCurrentUserId: getCurrentUserId,
    authStateChanges: authStateChanges,
    emptyValue: emptyValue,
    subscribe: subscribe,
    debugLabel: debugLabel,
    onAccessLost: onAccessLost,
  );

  @visibleForTesting
  static Stream<T> buildAuthGatedStreamHelper<T>({
    required String? Function() getCurrentChartId,
    required Stream<dynamic> authStateChanges,
    required T emptyValue,
    required Stream<T> Function(String chartId) subscribe,
    String? debugLabel,
    Future<void> Function(String chartId)? onAccessLost,
  }) => FirebaseDatabaseHelpers.buildAuthGatedStreamHelper<T>(
    getCurrentChartId: getCurrentChartId,
    authStateChanges: authStateChanges,
    emptyValue: emptyValue,
    subscribe: subscribe,
    debugLabel: debugLabel,
    onAccessLost: onAccessLost,
  );

  @visibleForTesting
  static Future<NotificationDispatchContext> resolveNotificationContext({
    required String uid,
    required String chartId,
    required String? cachedRole,
    required NotificationPreferences? cachedPreferences,
    required Future<Map<String, dynamic>?> Function(String uid) getUserData,
    required Future<Map<String, dynamic>?> Function(String chartId)
    getChartData,
  }) => DatabaseHelpers.resolveNotificationContext(
    uid: uid,
    chartId: chartId,
    cachedRole: cachedRole,
    cachedPreferences: cachedPreferences,
    getUserData: getUserData,
    getChartData: getChartData,
  );

  @visibleForTesting
  static Future<ObservationRoleContext> resolveObservationRole({
    required String uid,
    required String? cachedRole,
    required Future<Map<String, dynamic>?> Function(String uid) getUserData,
  }) => DatabaseHelpers.resolveObservationRole(
    uid: uid,
    cachedRole: cachedRole,
    getUserData: getUserData,
  );
}
