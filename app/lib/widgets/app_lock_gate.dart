import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';

/// Root security wrapper that protects private fertility chart screens behind
/// Biometric / Device PIN authentication whenever App Lock is enabled.
///
/// Observes [AppLifecycleState] to obscure sensitive screens in the OS app
/// switcher and re-lock when returning from the background, while keeping
/// [child] mounted offstage so active forms and navigation state are preserved.
class AppLockGate extends StatefulWidget {
  final Widget child;
  final KeyStoreService? keyStore;
  final AppLockService? appLockService;

  const AppLockGate({
    super.key,
    required this.child,
    this.keyStore,
    this.appLockService,
  });

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  late KeyStoreService _keyStore;
  late AppLockService _appLock;
  StreamSubscription<bool>? _prefSub;

  bool _appLockEnabled = false;
  bool _isLocked = false;
  bool _isResolvingInitialState = false;
  bool _isObscuredInSwitcher = false;
  bool _isAuthenticating = false;
  bool _lastAttemptFailed = false;
  bool _autoPromptOnResume = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bindServices();
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyStore != widget.keyStore ||
        oldWidget.appLockService != widget.appLockService) {
      _prefSub?.cancel();
      _bindServices();
    }
  }

  void _bindServices() {
    _keyStore = widget.keyStore ?? Services.keyStore;
    _appLock = widget.appLockService ?? Services.appLock;

    final cached = _keyStore.cachedAppLockEnabled;
    if (cached != null) {
      _appLockEnabled = cached;
      _isLocked = cached;
      _isResolvingInitialState = false;
      if (_isLocked) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _promptUnlock();
        });
      }
    } else {
      // Fail closed until the persisted preference finishes loading.
      _isResolvingInitialState = true;
      _isLocked = true;
      _loadInitialLockState();
    }

    _prefSub = _keyStore.appLockEnabledChanges.listen((enabled) {
      if (!mounted) return;
      setState(() {
        _appLockEnabled = enabled;
        if (!enabled) {
          _isLocked = false;
          _isObscuredInSwitcher = false;
          _lastAttemptFailed = false;
          _autoPromptOnResume = false;
        }
      });
    });
  }

  Future<void> _loadInitialLockState() async {
    final enabled = await _keyStore.isAppLockEnabled();
    if (!mounted) return;
    setState(() {
      _appLockEnabled = enabled;
      _isResolvingInitialState = false;
      _isLocked = enabled;
    });
    if (enabled) {
      await _promptUnlock();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_appLockEnabled) return;

    switch (state) {
      case AppLifecycleState.inactive:
        if (!_isAuthenticating && !_isLocked) {
          setState(() => _isObscuredInSwitcher = true);
        }
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (!_isAuthenticating) {
          setState(() {
            _isLocked = true;
            _isObscuredInSwitcher = true;
            _lastAttemptFailed = false;
            _autoPromptOnResume = true;
          });
        }
      case AppLifecycleState.resumed:
        if (_isObscuredInSwitcher && !_isLocked) {
          setState(() => _isObscuredInSwitcher = false);
        }
        if (_isLocked && _autoPromptOnResume && !_isAuthenticating) {
          _autoPromptOnResume = false;
          _promptUnlock();
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _promptUnlock() async {
    if (_isAuthenticating || !_isLocked || _isResolvingInitialState) return;
    setState(() {
      _isAuthenticating = true;
      _lastAttemptFailed = false;
    });

    final supported = await _appLock.isSupported();
    if (!mounted) return;
    if (!supported) {
      // Prevent permanent self-lockout if the user removed their OS passcode
      // or biometrics after enabling App Lock.
      Services.logger.warning(
        'Device no longer supports local auth; disabling App Lock to prevent lockout',
        category: 'security',
      );
      await _keyStore.setAppLockEnabled(false);
      if (!mounted) return;
      setState(() {
        _appLockEnabled = false;
        _isLocked = false;
        _isObscuredInSwitcher = false;
        _isAuthenticating = false;
      });
      return;
    }

    final authenticated = await _appLock.authenticate(
      reason: 'Unlock PetalCount to view your private fertility chart',
    );
    if (!mounted) return;

    setState(() {
      _isAuthenticating = false;
      if (authenticated) {
        _isLocked = false;
        _isObscuredInSwitcher = false;
        _lastAttemptFailed = false;
      } else {
        _lastAttemptFailed = true;
      }
    });
  }

  @override
  void dispose() {
    _prefSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showShield = _isLocked || _isObscuredInSwitcher;

    return Stack(
      children: [
        Offstage(offstage: showShield, child: widget.child),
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
                  Icon(
                    Icons.lock_outline,
                    size: 64,
                    color: theme.colorScheme.primary,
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
                      child: CircularProgressIndicator(),
                    )
                  else if (_isLocked) ...[
                    Text(
                      _lastAttemptFailed
                          ? 'Authentication was cancelled. Tap Unlock to try again.'
                          : 'Authenticate with biometrics or your device PIN to continue.',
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
                              child: CircularProgressIndicator(strokeWidth: 2),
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
