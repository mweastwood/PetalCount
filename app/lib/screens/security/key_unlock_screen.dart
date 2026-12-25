import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';

/// Unlock screen shown to returning cloud users whose UMK is not yet cached on
/// this device. Offers 1-tap Passkey PRF unlock (when configured) and always
/// provides a Recovery Key fallback.
class KeyUnlockScreen extends StatefulWidget {
  final String userId;
  final String? userEmail;
  final KeyManagerService? keyManager;
  final Future<String?> Function()? idTokenProvider;
  final Future<void> Function()? onSignOut;

  const KeyUnlockScreen({
    super.key,
    required this.userId,
    this.userEmail,
    this.keyManager,
    this.idTokenProvider,
    this.onSignOut,
  });

  @override
  State<KeyUnlockScreen> createState() => _KeyUnlockScreenState();
}

class _KeyUnlockScreenState extends State<KeyUnlockScreen> {
  late KeyManagerService _keyManager;
  final TextEditingController _recoveryController = TextEditingController();

  bool _showRecoveryFallback = false;
  bool _isUnlocking = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _keyManager = widget.keyManager ?? Services.keyManager;
    final hasPasskey = _keyManager.activeProfile?.hasPasskeyWrap ?? false;
    _showRecoveryFallback = !hasPasskey;
  }

  @override
  void dispose() {
    _recoveryController.clear();
    _recoveryController.dispose();
    super.dispose();
  }

  Future<void> _onUnlockWithPasskey() async {
    if (_isUnlocking) return;
    setState(() {
      _isUnlocking = true;
      _errorMessage = null;
    });
    try {
      final idToken = widget.idTokenProvider != null
          ? await widget.idTokenProvider!()
          : await Services.db.currentUser?.getIdToken();
      if (!mounted) return;
      if (idToken == null || idToken.trim().isEmpty) {
        setState(() {
          _errorMessage =
              'Could not refresh your sign-in session. Please sign out and '
              'sign back in, or use your Recovery Key.';
        });
        return;
      }

      final outcome = await _keyManager.unlockWithPasskey(
        userId: widget.userId,
        idToken: idToken,
      );
      if (!mounted) return;
      if (!outcome.isSucceeded) {
        setState(() {
          _errorMessage =
              outcome.errorMessage ??
              'Passkey unlock did not succeed. Try again or use your Recovery '
                  'Key.';
          if (outcome.status == PasskeyPrfStatus.prfUnsupported ||
              outcome.status == PasskeyPrfStatus.passkeysUnavailable) {
            _showRecoveryFallback = true;
          }
        });
      }
    } catch (e, st) {
      Services.logger.error(
        'Unexpected error unlocking with Passkey',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'Passkey unlock failed. Try again or use your Recovery Key.';
      });
    } finally {
      if (mounted) {
        setState(() => _isUnlocking = false);
      }
    }
  }

  Future<void> _onUnlockWithRecoveryKey() async {
    if (_isUnlocking) return;
    final raw = _recoveryController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter your 56-character Recovery Key.';
      });
      return;
    }

    setState(() {
      _isUnlocking = true;
      _errorMessage = null;
    });
    try {
      await _keyManager.unlockWithRecoveryKey(
        userId: widget.userId,
        rawRecoveryKey: raw,
      );
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
      });
    } on PetalCryptoException {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'That Recovery Key does not match this account. Please double-'
            'check you are signed into the right Google account.';
      });
    } catch (e, st) {
      Services.logger.error(
        'Unexpected error unlocking with Recovery Key',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Could not unlock with that key. Please try again.';
      });
    } finally {
      if (mounted) {
        setState(() => _isUnlocking = false);
      }
    }
  }

  Future<void> _onSignOutPressed() async {
    if (widget.onSignOut != null) {
      await widget.onSignOut!();
    } else {
      await Services.signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasPasskey = _keyManager.activeProfile?.hasPasskeyWrap ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Unlock Your Data'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton.icon(
            key: const Key('key_unlock_sign_out_button'),
            onPressed: _isUnlocking ? null : _onSignOutPressed,
            icon: const Icon(Icons.logout, size: 18),
            label: const Text('Sign Out'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    _showRecoveryFallback
                        ? Icons.vpn_key_outlined
                        : Icons.fingerprint,
                    size: 64,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Unlock Encrypted Charts',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (widget.userEmail != null &&
                      widget.userEmail!.trim().isNotEmpty)
                    Text(
                      widget.userEmail!.trim(),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    _showRecoveryFallback
                        ? 'Enter your 56-character Recovery Key to decrypt '
                              'your account on this device.'
                        : 'Use your synced Passkey to unlock your encrypted '
                              'charts with one tap.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (!_showRecoveryFallback && hasPasskey) ...[
                    FilledButton.icon(
                      key: const Key('unlock_with_passkey_button'),
                      onPressed: _isUnlocking ? null : _onUnlockWithPasskey,
                      icon: _isUnlocking
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.key),
                      label: Text(
                        _isUnlocking ? 'Unlocking...' : 'Unlock with Passkey',
                      ),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      key: const Key('use_recovery_key_instead_button'),
                      onPressed: _isUnlocking
                          ? null
                          : () => setState(() {
                              _showRecoveryFallback = true;
                              _errorMessage = null;
                            }),
                      child: const Text('Use Recovery Key instead'),
                    ),
                  ] else ...[
                    TextField(
                      key: const Key('recovery_key_input'),
                      controller: _recoveryController,
                      enabled: !_isUnlocking,
                      autocorrect: false,
                      enableSuggestions: false,
                      minLines: 2,
                      maxLines: 4,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _onUnlockWithRecoveryKey(),
                      textCapitalization: TextCapitalization.characters,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        letterSpacing: 0.6,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Recovery Key',
                        hintText: 'XXXX-XXXX-XXXX-XXXX-...',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const Key('unlock_with_recovery_key_button'),
                      onPressed: _isUnlocking ? null : _onUnlockWithRecoveryKey,
                      icon: _isUnlocking
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.lock_open),
                      label: Text(
                        _isUnlocking
                            ? 'Unlocking...'
                            : 'Unlock with Recovery Key',
                      ),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                    ),
                    if (hasPasskey) ...[
                      const SizedBox(height: 12),
                      TextButton(
                        key: const Key('use_passkey_instead_button'),
                        onPressed: _isUnlocking
                            ? null
                            : () => setState(() {
                                _showRecoveryFallback = false;
                                _errorMessage = null;
                              }),
                        child: const Text('Back to Passkey unlock'),
                      ),
                    ],
                  ],
                  if (_errorMessage != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      key: const Key('key_unlock_error_text'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.errorContainer.withValues(
                          alpha: 0.6,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _errorMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onErrorContainer,
                        ),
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
