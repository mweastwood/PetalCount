import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dynamic_color/dynamic_color.dart';

import 'logic/logic.dart';
import 'screens/login_screen.dart';
import 'screens/chart_selection_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/security/chart_pairing_pending_screen.dart';
import 'screens/security/key_setup_screen.dart';
import 'screens/security/key_unlock_screen.dart';
import 'widgets/app_lock_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppRouteManager.capturePendingPairingFromUri();
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      Firebase.apps.isNotEmpty) {
    FirebaseMessaging.onBackgroundMessage(
      petalCountFirebaseMessagingBackgroundHandler,
    );
  }
  await Services.init();
  mainCommon();
}

void mainCommon() {
  AppRouteManager.capturePendingPairingFromUri();
  runApp(const PetalCountApp());
}

class PetalCountApp extends StatefulWidget {
  final DateTime? todayOverride;
  const PetalCountApp({super.key, this.todayOverride});

  @override
  State<PetalCountApp> createState() => _PetalCountAppState();
}

class _PetalCountAppState extends State<PetalCountApp> {
  final ValueNotifier<bool> _lockShieldActive = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _lockShieldActive.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppLockBackButtonGuard(
      isLocked: _lockShieldActive,
      child: DynamicColorBuilder(
        builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
          ColorScheme lightScheme;
          ColorScheme darkScheme;

          if (lightDynamic != null && darkDynamic != null) {
            lightScheme = lightDynamic;
            darkScheme = darkDynamic;
          } else {
            lightScheme = ColorScheme.fromSeed(
              seedColor: Colors.pink,
              primary: const Color(0xFFD81B60),
              secondary: const Color(0xFF8E24AA),
              brightness: Brightness.light,
            );
            darkScheme = ColorScheme.fromSeed(
              seedColor: Colors.pink,
              primary: const Color(0xFFF48FB1),
              secondary: const Color(0xFFCE93D8),
              brightness: Brightness.dark,
            );
          }

          return MaterialApp(
            title: 'Petal Count',
            theme: ThemeData(colorScheme: lightScheme, useMaterial3: true),
            darkTheme: ThemeData(colorScheme: darkScheme, useMaterial3: true),
            home: AuthGate(todayOverride: widget.todayOverride),
            builder: (context, child) {
              if (child == null) return const SizedBox.shrink();
              return AppLockGate(
                onShieldChanged: (active) => _lockShieldActive.value = active,
                child: child,
              );
            },
            debugShowCheckedModeBanner: false,
          );
        },
      ),
    );
  }
}

class AuthGate extends StatefulWidget {
  final DateTime? todayOverride;
  final KeyManagerService? keyManager;
  const AuthGate({super.key, this.todayOverride, this.keyManager});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  String? _lastSignedInUid;
  String? _inFlightSyncUid;

  KeyManagerService get _keyManager => widget.keyManager ?? Services.keyManager;

  void _scheduleClearPendingPairingPayload() {
    final stale = AppRouteManager.pendingPairingPayload.value;
    if (stale == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(AppRouteManager.pendingPairingPayload.value, stale)) {
        AppRouteManager.clearPendingPairingPayload();
      }
    });
  }

  void _clearCloudKeysOnAuthDrop({bool lockKeyManager = true}) {
    _scheduleClearPendingPairingPayload();
    if (Services.db is FirebaseDatabaseService) {
      (Services.db as FirebaseDatabaseService).clearEncryptionCaches();
    }
    if (lockKeyManager && _keyManager.isEnforced) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastSignedInUid != null) return;
        _keyManager.lock();
      });
    }
    unawaited(Services.clearCloudKeysTracked());
    unawaited(Services.notifications.cancelDailyReminder().catchError((_) {}));
    unawaited(
      Services.notifications.teardownFcmPushNotifications().catchError((_) {}),
    );
  }

  void _scheduleKeySync(String uid, {bool clearPreviousCloudKeys = false}) {
    _inFlightSyncUid = uid;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!mounted || _inFlightSyncUid != uid) return;
        if (clearPreviousCloudKeys) {
          await Services.clearCloudKeysTracked();
        } else {
          await Services.awaitPendingCloudKeyClear();
        }
        if (!mounted || _inFlightSyncUid != uid) return;
        await _keyManager.syncForUser(uid);
      } finally {
        if (_inFlightSyncUid == uid) {
          _inFlightSyncUid = null;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final keyManager = _keyManager;

    return StreamBuilder(
      stream: Services.db.authStateChanges,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final user = snapshot.data;
        if (user == null) {
          if (_lastSignedInUid != null) {
            _lastSignedInUid = null;
            _inFlightSyncUid = null;
            _clearCloudKeysOnAuthDrop();
          }
          return const LoginScreen();
        }

        final switchedAccount =
            _lastSignedInUid != null && _lastSignedInUid != user.uid;
        _lastSignedInUid = user.uid;
        if (switchedAccount) {
          _scheduleClearPendingPairingPayload();
        }

        if (keyManager.isEnforced) {
          if (switchedAccount ||
              (_inFlightSyncUid != user.uid &&
                  keyManager.activeUserId != user.uid)) {
            _scheduleKeySync(user.uid, clearPreviousCloudKeys: switchedAccount);
          }

          return ListenableBuilder(
            listenable: keyManager,
            builder: (context, _) {
              // If keyManager was locked (e.g. db.signOut() failed after lock()),
              // re-trigger sync instead of wedging on an infinite spinner.
              if (keyManager.activeUserId != user.uid &&
                  _inFlightSyncUid != user.uid) {
                _scheduleKeySync(user.uid);
              }
              if (keyManager.activeUserId != user.uid ||
                  keyManager.status == UserKeyStatus.loading) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }

              switch (keyManager.status) {
                case UserKeyStatus.needsSetup:
                  return KeySetupScreen(
                    key: ValueKey('key_setup_${user.uid}'),
                    userId: user.uid,
                    userEmail: user.email,
                    keyManager: keyManager,
                  );
                case UserKeyStatus.needsUnlock:
                  return KeyUnlockScreen(
                    key: ValueKey('key_unlock_${user.uid}'),
                    userId: user.uid,
                    userEmail: user.email,
                    keyManager: keyManager,
                  );
                case UserKeyStatus.error:
                  return _KeySyncErrorScreen(
                    message:
                        keyManager.lastErrorMessage ??
                        'Could not verify your encryption keys.',
                    onRetry: () => keyManager.syncForUser(user.uid),
                    onSignOut: Services.signOut,
                  );
                case UserKeyStatus.unlocked:
                case UserKeyStatus.notRequired:
                  break;
                case UserKeyStatus.loading:
                  return const Scaffold(
                    body: Center(child: CircularProgressIndicator()),
                  );
              }

              return _buildSignedInDestination(
                userId: user.uid,
                enforcePairingGate: true,
              );
            },
          );
        }

        return _buildSignedInDestination(
          userId: user.uid,
          enforcePairingGate: false,
        );
      },
    );
  }

  Widget _buildSignedInDestination({
    required String userId,
    required bool enforcePairingGate,
  }) {
    final chartId = Services.db.currentChartId;
    if (chartId == null) {
      return const ChartSelectionScreen();
    }

    if (enforcePairingGate) {
      return _ActiveChartPairingGate(
        key: ValueKey('active_chart_gate_${userId}_$chartId'),
        chartId: chartId,
        todayOverride: widget.todayOverride,
      );
    }

    return DashboardScreen(todayOverride: widget.todayOverride);
  }
}

class _ActiveChartPairingGate extends StatefulWidget {
  final String chartId;
  final DateTime? todayOverride;

  const _ActiveChartPairingGate({
    super.key,
    required this.chartId,
    this.todayOverride,
  });

  @override
  State<_ActiveChartPairingGate> createState() =>
      _ActiveChartPairingGateState();
}

class _ActiveChartPairingGateState extends State<_ActiveChartPairingGate> {
  late Stream<List<Map<String, dynamic>>> _chartsStream;

  @override
  void initState() {
    super.initState();
    _chartsStream = Services.db.streamAvailableCharts();
  }

  void _retryStream() {
    setState(() {
      _chartsStream = Services.db.streamAvailableCharts();
    });
  }

  Widget _buildFailClosedState({
    required Key screenKey,
    required String message,
  }) {
    final theme = Theme.of(context);
    return Scaffold(
      key: screenKey,
      appBar: AppBar(
        title: const Text('Chart Access'),
        automaticallyImplyLeading: false,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 56,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 16),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  key: const Key('active_chart_gate_retry_button'),
                  onPressed: _retryStream,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('active_chart_gate_charts_button'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const ChartSelectionScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('Select Chart'),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  key: const Key('active_chart_gate_sign_out_button'),
                  onPressed: Services.signOut,
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign Out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _chartsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData &&
            !snapshot.hasError) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.hasError) {
          return _buildFailClosedState(
            screenKey: const Key('active_chart_gate_error_screen'),
            message:
                'Could not verify encryption status for your active chart. '
                'Please retry or select another chart.',
          );
        }

        final charts = snapshot.data ?? const [];
        Map<String, dynamic>? activeChart;
        for (final chart in charts) {
          if (chart['id'] == widget.chartId) {
            activeChart = chart;
            break;
          }
        }

        if (activeChart == null) {
          return _buildFailClosedState(
            screenKey: const Key('active_chart_gate_missing_screen'),
            message:
                'Your active chart could not be verified or is no longer '
                'accessible. Retry or select another chart.',
          );
        }

        final isEncrypted =
            activeChart['isEncrypted'] == true ||
            activeChart['encryptionVersion'] != null;
        final needsPairing = isEncrypted && activeChart['needsPairing'] == true;
        final hasDecryptionError =
            isEncrypted && activeChart['decryptionError'] == true;

        if (needsPairing || hasDecryptionError) {
          return ChartPairingPendingScreen(
            key: ValueKey('chart_pairing_pending_${widget.chartId}'),
            chartId: widget.chartId,
            isRecovery: !needsPairing && hasDecryptionError,
          );
        }

        return DashboardScreen(todayOverride: widget.todayOverride);
      },
    );
  }
}

class _KeySyncErrorScreen extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final Future<void> Function() onSignOut;

  const _KeySyncErrorScreen({
    required this.message,
    required this.onRetry,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Encryption Status'),
        automaticallyImplyLeading: false,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_off_outlined,
                  size: 56,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 16),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  key: const Key('key_sync_retry_button'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
                const SizedBox(height: 12),
                TextButton.icon(
                  key: const Key('key_sync_sign_out_button'),
                  onPressed: onSignOut,
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign Out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
