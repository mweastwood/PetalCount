import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';

/// Wraps [MaterialApp] so its [WidgetsBindingObserver] registers **before**
/// `WidgetsApp`'s own observer. Because Flutter dispatches `didPopRoute` in
/// observer registration order, this reliably intercepts the Android Back
/// button while [isLocked] is `true` before the offstage `Navigator` can pop
/// routes behind the lock overlay.
class AppLockBackButtonGuard extends StatefulWidget {
  final ValueListenable<bool> isLocked;
  final Widget child;

  const AppLockBackButtonGuard({
    super.key,
    required this.isLocked,
    required this.child,
  });

  @override
  State<AppLockBackButtonGuard> createState() => _AppLockBackButtonGuardState();
}

class _AppLockBackButtonGuardState extends State<AppLockBackButtonGuard>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  Future<bool> didPopRoute() async {
    return widget.isLocked.value;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Root security wrapper that protects private fertility chart screens behind
/// Biometric / Device PIN authentication whenever App Lock is enabled.
///
/// Observes [AppLifecycleState] to obscure sensitive screens in the OS app
/// switcher and re-lock when returning from the background, while keeping
/// [child] mounted offstage (unfocused and with tickers paused) so active
/// forms and navigation state are preserved.
class AppLockGate extends StatefulWidget {
  final Widget child;
  final KeyStoreService? keyStore;
  final AppLockService? appLockService;
  final ValueChanged<bool>? onShieldChanged;

  const AppLockGate({
    super.key,
    required this.child,
    this.keyStore,
    this.appLockService,
    this.onShieldChanged,
  });

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late KeyStoreService _keyStore;
  late AppLockService _appLock;
  StreamSubscription<bool>? _prefSub;

  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool _appLockEnabled = false;
  bool _isLocked = false;
  bool _isResolvingInitialState = false;
  bool _isObscuredInSwitcher = false;
  bool _isAuthenticating = false;
  bool _lastAttemptFailed = false;
  bool _autoPromptOnResume = false;
  String? _statusMessage;
  int _loadGeneration = 0;
  bool _lastReportedShield = false;

  bool get _showShield => _isLocked || _isObscuredInSwitcher;

  void _syncShieldCallback() {
    final current = _showShield;
    if (current != _lastReportedShield) {
      _lastReportedShield = current;
      widget.onShieldChanged?.call(current);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bindServices(isInitialBind: true);
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyStore != widget.keyStore ||
        oldWidget.appLockService != widget.appLockService) {
      _prefSub?.cancel();
      _bindServices(isInitialBind: false);
    }
    if (oldWidget.onShieldChanged != widget.onShieldChanged) {
      widget.onShieldChanged?.call(_showShield);
    }
  }

  void _dismissKeyboardFocus() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _bindServices({required bool isInitialBind}) {
    _keyStore = widget.keyStore ?? Services.keyStore;
    _appLock = widget.appLockService ?? Services.appLock;

    final cached = _keyStore.cachedAppLockEnabled;
    if (isInitialBind) {
      if (cached != null) {
        _appLockEnabled = cached;
        _isLocked = cached;
        _isResolvingInitialState = false;
        if (_isLocked) {
          _dismissKeyboardFocus();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _promptUnlock();
          });
        }
      } else {
        // Fail closed until the persisted preference finishes loading.
        _isResolvingInitialState = true;
        _isLocked = true;
        _dismissKeyboardFocus();
        _loadInitialLockState();
      }
      _syncShieldCallback();
    } else if (cached != null) {
      // Preserve unlocked state on service rebind; only unlock immediately if
      // App Lock is now disabled.
      _appLockEnabled = cached;
      if (!cached) {
        _isLocked = false;
        _isObscuredInSwitcher = false;
        _lastAttemptFailed = false;
        _autoPromptOnResume = false;
        _statusMessage = null;
      }
      _syncShieldCallback();
    }

    _prefSub = _keyStore.appLockEnabledChanges.listen((enabled) {
      if (!mounted) return;
      _loadGeneration++;
      setState(() {
        _appLockEnabled = enabled;
        if (!enabled) {
          _isLocked = false;
          _isObscuredInSwitcher = false;
          _lastAttemptFailed = false;
          _autoPromptOnResume = false;
          _statusMessage = null;
        }
      });
      _syncShieldCallback();
    });
  }

  Future<void> _loadInitialLockState() async {
    final generation = ++_loadGeneration;
    try {
      final enabled = await _keyStore.isAppLockEnabled();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _appLockEnabled = enabled;
        _isResolvingInitialState = false;
        _isLocked = enabled;
        _statusMessage = null;
      });
      _syncShieldCallback();
      if (enabled) {
        _dismissKeyboardFocus();
        await _promptUnlock();
      }
    } catch (e, st) {
      Services.logger.error(
        'Failed to read App Lock preference on startup; failing closed',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _appLockEnabled = true;
        _isResolvingInitialState = false;
        _isLocked = true;
        _lastAttemptFailed = true;
        _statusMessage =
            'Unable to verify lock settings. Tap Unlock to continue.';
      });
      _syncShieldCallback();
    }
  }

  @override
  Future<bool> didPopRoute() async {
    // Fallback intercept when AppLockGate is used directly without
    // AppLockBackButtonGuard.
    if (_showShield) {
      return true;
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    if (!_appLockEnabled) return;

    final authInProgress = _isAuthenticating || _appLock.isAuthenticating;

    switch (state) {
      case AppLifecycleState.inactive:
        if (!authInProgress && !_isLocked) {
          _dismissKeyboardFocus();
          setState(() => _isObscuredInSwitcher = true);
          _syncShieldCallback();
        }
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (!authInProgress) {
          _dismissKeyboardFocus();
          setState(() {
            _isLocked = true;
            _isObscuredInSwitcher = true;
            _lastAttemptFailed = false;
            _statusMessage = null;
            _autoPromptOnResume = true;
          });
          _syncShieldCallback();
        }
      case AppLifecycleState.resumed:
        if (_isObscuredInSwitcher && !_isLocked) {
          setState(() => _isObscuredInSwitcher = false);
          _syncShieldCallback();
        }
        if (_isLocked && _autoPromptOnResume && !authInProgress) {
          _autoPromptOnResume = false;
          _promptUnlock();
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _autoDisableLock() async {
    Services.logger.warning(
      'Device no longer has screen lock or biometrics enrolled; disabling App Lock to prevent lockout',
      category: 'security',
    );
    try {
      await _keyStore.setAppLockEnabled(false);
    } catch (e, st) {
      Services.logger.error(
        'Failed to persist App Lock auto-disable',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    }
    if (!mounted) return;
    setState(() {
      _appLockEnabled = false;
      _isLocked = false;
      _isObscuredInSwitcher = false;
      _lastAttemptFailed = false;
      _statusMessage = null;
    });
    _syncShieldCallback();
  }

  Future<void> _promptUnlock() async {
    if (_isAuthenticating || !_isLocked || _isResolvingInitialState) return;
    _dismissKeyboardFocus();
    setState(() {
      _isAuthenticating = true;
      _lastAttemptFailed = false;
      _statusMessage = null;
    });

    try {
      final availability = await _appLock.checkAvailability();
      if (!mounted) return;

      if (availability == AppLockAvailability.unavailable) {
        await _autoDisableLock();
        return;
      }
      if (availability == AppLockAvailability.error) {
        // Fail closed on transient OS/hardware errors — never bypass App Lock.
        setState(() {
          _lastAttemptFailed = true;
          _statusMessage =
              'Authentication is temporarily unavailable. Tap Unlock to retry.';
        });
        return;
      }

      final outcome = await _appLock.authenticateWithOutcome(
        reason: 'Unlock PetalCount to view your private fertility chart',
      );
      if (!mounted) return;

      switch (outcome) {
        case AppLockAuthOutcome.authenticated:
          // If the app was backgrounded while the prompt was finishing, remain
          // locked until the user actively returns to the foreground.
          final isBackgrounded =
              _lifecycleState == AppLifecycleState.paused ||
              _lifecycleState == AppLifecycleState.hidden;
          if (isBackgrounded) {
            setState(() {
              _isLocked = true;
              _isObscuredInSwitcher = true;
              _autoPromptOnResume = true;
            });
          } else {
            setState(() {
              _isLocked = false;
              _isObscuredInSwitcher = false;
              _lastAttemptFailed = false;
              _statusMessage = null;
            });
          }
          _syncShieldCallback();
        case AppLockAuthOutcome.noCredentialsSet:
          await _autoDisableLock();
        case AppLockAuthOutcome.canceledOrFailed:
          setState(() {
            _lastAttemptFailed = true;
            _statusMessage =
                'Authentication was cancelled. Tap Unlock to try again.';
          });
        case AppLockAuthOutcome.transientError:
          setState(() {
            _lastAttemptFailed = true;
            _statusMessage =
                'Authentication failed temporarily. Tap Unlock to retry.';
          });
      }
    } catch (e, st) {
      Services.logger.error(
        'Unexpected error during App Lock unlock prompt',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (mounted) {
        setState(() {
          _lastAttemptFailed = true;
          _statusMessage = 'Authentication failed. Tap Unlock to try again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isAuthenticating = false);
      }
    }
  }

  @override
  void dispose() {
    _prefSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showShield = _showShield;

    return Stack(
      children: [
        TickerMode(
          enabled: !showShield,
          child: ExcludeFocus(
            excluding: showShield,
            child: Offstage(offstage: showShield, child: widget.child),
          ),
        ),
        if (showShield) _buildLockOverlay(context),
      ],
    );
  }

  Widget _buildLockOverlay(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      key: const Key('app_lock_overlay'),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      Icons.lock_outline,
                      size: 64,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'PetalCount Locked',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  if (_isResolvingInitialState)
                    const Padding(
                      padding: EdgeInsets.only(top: 16),
                      child: CircularProgressIndicator(
                        semanticsLabel: 'Checking App Lock status',
                      ),
                    )
                  else if (_isLocked) ...[
                    Text(
                      _statusMessage ??
                          (_lastAttemptFailed
                              ? 'Authentication was cancelled. Tap Unlock to try again.'
                              : 'Authenticate with biometrics or your device PIN to continue.'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      key: const Key('app_lock_unlock_button'),
                      onPressed: _isAuthenticating ? null : _promptUnlock,
                      icon: _isAuthenticating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                semanticsLabel: 'Unlocking',
                              ),
                            )
                          : const Icon(Icons.fingerprint),
                      label: Text(
                        _isAuthenticating ? 'Unlocking...' : 'Unlock',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
