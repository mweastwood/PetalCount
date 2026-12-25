import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';

/// Settings card for device-local privacy and security preferences, including
/// the optional Biometric / Device PIN App Lock toggle.
class SecuritySettingsCard extends StatefulWidget {
  final KeyStoreService? keyStore;
  final AppLockService? appLockService;
  final KeyManagerService? keyManager;
  final Future<String?> Function()? idTokenProvider;

  const SecuritySettingsCard({
    super.key,
    this.keyStore,
    this.appLockService,
    this.keyManager,
    this.idTokenProvider,
  });

  @override
  State<SecuritySettingsCard> createState() => _SecuritySettingsCardState();
}

class _SecuritySettingsCardState extends State<SecuritySettingsCard> {
  late KeyStoreService _keyStore;
  late AppLockService _appLock;
  late KeyManagerService _keyManager;
  StreamSubscription<bool>? _prefSub;

  bool _isSupported = false;
  bool _isEnabled = false;
  bool _isLoading = true;
  bool _isUpdating = false;
  bool _isEnrollingPasskey = false;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _bindServices();
  }

  @override
  void didUpdateWidget(covariant SecuritySettingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyStore != widget.keyStore ||
        oldWidget.appLockService != widget.appLockService ||
        oldWidget.keyManager != widget.keyManager) {
      _prefSub?.cancel();
      _bindServices();
    }
  }

  void _bindServices() {
    _keyStore = widget.keyStore ?? Services.keyStore;
    _appLock = widget.appLockService ?? Services.appLock;
    _keyManager = widget.keyManager ?? Services.keyManager;
    _isEnabled = _keyStore.cachedAppLockEnabled ?? false;
    _isLoading = true;

    _prefSub = _keyStore.appLockEnabledChanges.listen((enabled) {
      if (!mounted) return;
      _loadGeneration++;
      setState(() => _isEnabled = enabled);
    });

    _loadState();
  }

  Future<void> _loadState() async {
    final generation = ++_loadGeneration;
    try {
      final results = await Future.wait<bool>([
        _appLock.isSupported(),
        _keyStore.isAppLockEnabled(),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isSupported = results[0];
        _isEnabled = results[1];
        _isLoading = false;
      });
    } catch (e, st) {
      Services.logger.warning(
        'Failed to load App Lock settings state',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _isSupported = false;
        _isLoading = false;
      });
    }
  }

  void _showStatusSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _onToggleAppLock(bool desiredEnabled) async {
    if (_isUpdating || !_isSupported) return;
    setState(() => _isUpdating = true);

    try {
      final reason = desiredEnabled
          ? 'Confirm your identity to enable App Lock'
          : 'Confirm your identity to disable App Lock';
      final authenticated = await _appLock.authenticate(reason: reason);
      if (!mounted) return;

      if (!authenticated) {
        _showStatusSnackBar(
          'Authentication failed. App Lock setting unchanged.',
        );
        return;
      }

      await _keyStore.setAppLockEnabled(desiredEnabled);
      if (!mounted) return;
      setState(() => _isEnabled = desiredEnabled);
    } catch (e, st) {
      Services.logger.error(
        'Failed to update App Lock preference',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (mounted) {
        _showStatusSnackBar('Unable to update App Lock setting. Please retry.');
      }
    } finally {
      if (mounted) {
        setState(() => _isUpdating = false);
      }
    }
  }

  Future<void> _onEnrollPasskey({required bool isReplacing}) async {
    if (_isEnrollingPasskey) return;
    if (isReplacing) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace Encryption Passkey?'),
          content: const Text(
            'Registering a new Passkey will replace your current Passkey '
            'encryption wrap. Other devices will need to use the new synced '
            'Passkey or your Recovery Key the next time they unlock.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('confirm_replace_passkey_button'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Replace Passkey'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _isEnrollingPasskey = true);
    try {
      final idToken = widget.idTokenProvider != null
          ? await widget.idTokenProvider!()
          : await Services.db.currentUser?.getIdToken();
      if (!mounted) return;
      if (idToken == null || idToken.trim().isEmpty) {
        _showStatusSnackBar(
          'Unable to verify your sign-in session. Please retry.',
        );
        return;
      }

      final outcome = await _keyManager.enrollPasskeyForUnlockedUser(
        idToken: idToken,
        displayName: Services.db.currentUser?.email,
      );
      if (!mounted) return;
      if (outcome.isSucceeded) {
        _showStatusSnackBar('Passkey registered for 1-tap encryption unlock.');
      } else {
        _showStatusSnackBar(
          outcome.errorMessage ?? 'Passkey setup did not complete.',
        );
      }
    } catch (e, st) {
      Services.logger.error(
        'Failed to enroll Passkey from Settings',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (mounted) {
        _showStatusSnackBar('Unable to set up Passkey right now.');
      }
    } finally {
      if (mounted) {
        setState(() => _isEnrollingPasskey = false);
      }
    }
  }

  @override
  void dispose() {
    _prefSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final String subtitle;
    if (_isLoading) {
      subtitle = 'Checking device authentication support...';
    } else if (!_isSupported) {
      subtitle =
          'Biometric or device PIN lock is not available on this device.';
    } else if (_isEnabled) {
      subtitle = 'Requires biometrics or device PIN when returning to the app.';
    } else {
      subtitle =
          'Require biometrics or your device PIN to open PetalCount on this device.';
    }

    return Card(
      elevation: 0,
      color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.shield_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Security & Privacy',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const Key('app_lock_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('App Lock (Biometrics / PIN)'),
              subtitle: Text(subtitle),
              value: _isEnabled,
              onChanged: (!_isLoading && _isSupported && !_isUpdating)
                  ? _onToggleAppLock
                  : null,
            ),
            if (_keyManager.isEnforced)
              ListenableBuilder(
                listenable: _keyManager,
                builder: (context, _) {
                  if (_keyManager.status != UserKeyStatus.unlocked) {
                    return const SizedBox.shrink();
                  }
                  final hasPasskey =
                      _keyManager.activeProfile?.hasPasskeyWrap ?? false;
                  return Column(
                    children: [
                      const Divider(height: 16),
                      ListTile(
                        key: const Key('passkey_settings_tile'),
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          hasPasskey
                              ? Icons.verified_user_outlined
                              : Icons.key_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        title: const Text('Encryption Passkey'),
                        subtitle: Text(
                          hasPasskey
                              ? 'Enabled for 1-tap unlock on new devices.'
                              : 'Not set up yet. Add a Passkey to unlock new '
                                    'devices without typing your Recovery Key.',
                        ),
                        trailing: FilledButton.tonal(
                          key: const Key('enroll_passkey_settings_button'),
                          onPressed: _isEnrollingPasskey
                              ? null
                              : () => _onEnrollPasskey(isReplacing: hasPasskey),
                          child: Text(
                            _isEnrollingPasskey
                                ? 'Setting up...'
                                : hasPasskey
                                ? 'Replace'
                                : 'Add',
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
