import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';

/// Settings card for device-local privacy and security preferences, including
/// the optional Biometric / Device PIN App Lock toggle.
class SecuritySettingsCard extends StatefulWidget {
  final KeyStoreService? keyStore;
  final AppLockService? appLockService;

  const SecuritySettingsCard({super.key, this.keyStore, this.appLockService});

  @override
  State<SecuritySettingsCard> createState() => _SecuritySettingsCardState();
}

class _SecuritySettingsCardState extends State<SecuritySettingsCard> {
  late KeyStoreService _keyStore;
  late AppLockService _appLock;
  StreamSubscription<bool>? _prefSub;

  bool _isSupported = false;
  bool _isEnabled = false;
  bool _isLoading = true;
  bool _isUpdating = false;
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
        oldWidget.appLockService != widget.appLockService) {
      _prefSub?.cancel();
      _bindServices();
    }
  }

  void _bindServices() {
    _keyStore = widget.keyStore ?? Services.keyStore;
    _appLock = widget.appLockService ?? Services.appLock;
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
          ],
        ),
      ),
    );
  }
}
