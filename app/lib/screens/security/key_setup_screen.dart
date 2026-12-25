import 'dart:async';

import 'package:barcode/barcode.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';

/// Onboarding screen that establishes a user's zero-knowledge User Master Key
/// (UMK), optionally registers a WebAuthn Passkey PRF wrap, and requires
/// explicit backup confirmation of the 56-character Recovery Key.
class KeySetupScreen extends StatefulWidget {
  final String userId;
  final String? userEmail;
  final KeyManagerService? keyManager;
  final Future<String?> Function()? idTokenProvider;
  final Future<void> Function()? onSignOut;
  final Future<void> Function(String recoveryKey)? onDownloadText;
  final Future<void> Function(String recoveryKey)? onPrintPdf;

  const KeySetupScreen({
    super.key,
    required this.userId,
    this.userEmail,
    this.keyManager,
    this.idTokenProvider,
    this.onSignOut,
    this.onDownloadText,
    this.onPrintPdf,
  });

  @override
  State<KeySetupScreen> createState() => _KeySetupScreenState();
}

class _KeySetupScreenState extends State<KeySetupScreen> {
  late KeyManagerService _keyManager;

  KeySetupDraft? _draft;
  String? _qrSvg;
  bool _isInitializing = true;
  bool _passkeySupported = false;
  bool _passkeySkipped = false;
  bool _isRegisteringPasskey = false;
  bool _isExporting = false;
  PasskeyPrfRegistrationOutcome? _passkeyOutcome;
  bool _hasConfirmedBackup = false;
  bool _isCompleting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _keyManager = widget.keyManager ?? Services.keyManager;
    unawaited(_initializeSetup(resetUi: false));
  }

  Future<void> _initializeSetup({bool resetUi = true}) async {
    if (resetUi) {
      setState(() {
        _isInitializing = true;
        _errorMessage = null;
      });
    }
    try {
      final results = await Future.wait<Object>([
        _keyManager.createSetupDraft(widget.userId),
        _keyManager.passkeyPrf.isPasskeySupported(),
      ]);
      if (!mounted) return;
      final draft = results[0] as KeySetupDraft;
      final supported = results[1] as bool;
      final svg = Barcode.qrCode().toSvg(
        draft.formattedRecoveryKey,
        width: 180,
        height: 180,
        drawText: false,
      );
      setState(() {
        _draft = draft;
        _qrSvg = svg;
        _passkeySupported = supported;
        _isInitializing = false;
      });
    } catch (e, st) {
      Services.logger.error(
        'Failed to initialize E2EE key setup draft',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _isInitializing = false;
        _errorMessage =
            'Unable to generate your encryption keys. Please try again.';
      });
    }
  }

  void _showSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool get _hasPendingPasskeyVerification {
    final outcome = _passkeyOutcome;
    return outcome != null &&
        !outcome.isSucceeded &&
        outcome.status != PasskeyPrfStatus.prfUnsupported &&
        outcome.status != PasskeyPrfStatus.passkeysUnavailable &&
        outcome.credentialId != null &&
        outcome.prfSalt != null &&
        outcome.rpId != null;
  }

  Future<void> _onRegisterPasskey() async {
    if (_isRegisteringPasskey || _isCompleting) return;
    setState(() {
      _isRegisteringPasskey = true;
      _passkeySkipped = false;
      _errorMessage = null;
    });
    try {
      final idToken = widget.idTokenProvider != null
          ? await widget.idTokenProvider!()
          : await Services.db.currentUser?.getIdToken();
      if (!mounted) return;
      if (idToken == null || idToken.trim().isEmpty) {
        setState(() {
          _passkeyOutcome = const PasskeyPrfRegistrationOutcome(
            status: PasskeyPrfStatus.failed,
            errorMessage:
                'Unable to verify your sign-in session. Please sign in again '
                'or skip Passkey for now.',
          );
        });
        return;
      }

      // If step 1 already registered the credential and only step 2
      // (authenticate for PRF output) failed or was cancelled, resume step 2
      // directly without re-creating the credential.
      if (_hasPendingPasskeyVerification) {
        final pending = _passkeyOutcome!;
        final authOutcome = await _keyManager.passkeyPrf
            .authenticateAndDeriveWrappingKey(
              userId: widget.userId,
              idToken: idToken,
              rpId: pending.rpId,
              credentialId: pending.credentialId,
              expectedPrfSalt: pending.prfSalt,
            );
        if (!mounted) return;
        setState(() {
          _passkeyOutcome = PasskeyPrfRegistrationOutcome(
            status: authOutcome.status,
            credentialId: pending.credentialId,
            prfSalt: pending.prfSalt,
            rpId: pending.rpId,
            wrappingKey: authOutcome.wrappingKey,
            errorMessage: authOutcome.errorMessage,
          );
        });
        return;
      }

      final outcome = await _keyManager.passkeyPrf.registerAndDeriveWrappingKey(
        userId: widget.userId,
        idToken: idToken,
        displayName: widget.userEmail,
        allowReplace: true,
      );
      if (!mounted) return;
      setState(() {
        _passkeyOutcome = outcome;
      });
    } catch (e, st) {
      Services.logger.warning(
        'Passkey registration failed during setup',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _passkeyOutcome = const PasskeyPrfRegistrationOutcome(
          status: PasskeyPrfStatus.failed,
          errorMessage:
              'Passkey setup did not complete. You can continue using your '
              'Recovery Key.',
        );
      });
    } finally {
      if (mounted) {
        setState(() => _isRegisteringPasskey = false);
      }
    }
  }

  Future<void> _onCopyRecoveryKey() async {
    final draft = _draft;
    if (draft == null) return;
    await Clipboard.setData(ClipboardData(text: draft.formattedRecoveryKey));
    if (!mounted) return;
    _showSnackBar(
      'Recovery Key copied — paste it into your password manager now.',
    );
  }

  Future<void> _onDownloadText() async {
    final draft = _draft;
    if (draft == null || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      if (widget.onDownloadText != null) {
        await widget.onDownloadText!(draft.formattedRecoveryKey);
      } else {
        await RecoveryKitExportService.exportPlainTextKit(
          formattedRecoveryKey: draft.formattedRecoveryKey,
          accountEmail: widget.userEmail,
        );
      }
      if (!mounted) return;
      _showSnackBar('Recovery Key file ready.');
    } catch (e, st) {
      Services.logger.error(
        'Failed to export text recovery kit',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      _showSnackBar('Could not export Recovery Key file. Try Copy instead.');
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<void> _onPrintPdf() async {
    final draft = _draft;
    if (draft == null || _isExporting) return;
    setState(() => _isExporting = true);
    try {
      if (widget.onPrintPdf != null) {
        await widget.onPrintPdf!(draft.formattedRecoveryKey);
      } else {
        await RecoveryKitExportService.exportPdfKit(
          formattedRecoveryKey: draft.formattedRecoveryKey,
          accountEmail: widget.userEmail,
        );
      }
      if (!mounted) return;
      _showSnackBar('Printable Recovery Key PDF ready.');
    } catch (e, st) {
      Services.logger.error(
        'Failed to export PDF recovery kit',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      _showSnackBar('Could not create printable PDF. Try Copy instead.');
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  Future<void> _onCompleteSetup() async {
    final draft = _draft;
    if (draft == null ||
        !_hasConfirmedBackup ||
        _isCompleting ||
        _isRegisteringPasskey) {
      return;
    }

    setState(() {
      _isCompleting = true;
      _errorMessage = null;
    });
    try {
      await _keyManager.completeSetup(
        draft: draft,
        passkeyOutcome: _passkeyOutcome,
      );
    } on E2eeAlreadyInitializedException {
      // Another device finished onboarding first — sync so AuthGate transitions
      // cleanly to KeyUnlockScreen instead of overwriting existing wraps.
      if (!mounted) return;
      await _keyManager.syncForUser(widget.userId);
    } catch (e, st) {
      Services.logger.error(
        'Failed to save E2EE setup wraps',
        category: 'security',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'Could not save your encryption setup. Please check your '
            'connection and try again.';
      });
    } finally {
      if (mounted) {
        setState(() => _isCompleting = false);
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

    return Scaffold(
      appBar: AppBar(
        title: const Text('Set Up Encryption'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton.icon(
            key: const Key('key_setup_sign_out_button'),
            onPressed: _isCompleting ? null : _onSignOutPressed,
            icon: const Icon(Icons.logout, size: 18),
            label: const Text('Sign Out'),
          ),
        ],
      ),
      body: SafeArea(
        child: _isInitializing
            ? const Center(child: CircularProgressIndicator())
            : _draft == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline,
                        size: 48,
                        color: colorScheme.error,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _errorMessage ?? 'Unable to initialize key setup.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _initializeSetup,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              )
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: SingleChildScrollView(
                    key: const Key('key_setup_scroll_view'),
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Protect Your Fertility Data',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'PetalCount encrypts your charts on your device before '
                          'syncing so only you (and a partner you pair with) can '
                          'read them — never the server or app admin.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        _buildPasskeyCard(theme),
                        const SizedBox(height: 16),
                        _buildRecoveryKeyCard(theme),
                        if (_errorMessage != null) ...[
                          const SizedBox(height: 16),
                          Text(
                            _errorMessage!,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.error,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          key: const Key('complete_key_setup_button'),
                          onPressed:
                              (_hasConfirmedBackup &&
                                  !_isCompleting &&
                                  !_isRegisteringPasskey)
                              ? _onCompleteSetup
                              : null,
                          icon: _isCompleting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.lock_outline),
                          label: Text(
                            _isCompleting
                                ? 'Finishing Setup...'
                                : 'Complete Setup & Continue',
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildPasskeyCard(ThemeData theme) {
    final colorScheme = theme.colorScheme;
    final outcome = _passkeyOutcome;
    final passkeyDone = outcome != null && outcome.isSucceeded;
    final passkeyUnavailable =
        !_passkeySupported ||
        outcome?.status == PasskeyPrfStatus.prfUnsupported ||
        outcome?.status == PasskeyPrfStatus.passkeysUnavailable;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  passkeyDone ? Icons.verified_user : Icons.key_outlined,
                  color: passkeyDone
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '1. Passkey for 1-Tap Unlock (Recommended)',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (passkeyDone)
              Text(
                'Passkey registered! You can unlock new devices with Face ID, '
                'Touch ID, or your device screen lock.',
                key: const Key('passkey_setup_success_text'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              )
            else if (passkeyUnavailable)
              Text(
                outcome?.errorMessage ??
                    'This device or browser does not support Passkey '
                        'encryption yet. You can continue with your Recovery '
                        'Key below and add a Passkey later in Settings.',
                key: const Key('passkey_unavailable_text'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              )
            else if (_passkeySkipped) ...[
              Text(
                'Passkey skipped for now. You will unlock new devices using '
                'your Recovery Key, and you can add a Passkey anytime in '
                'Settings.',
                key: const Key('passkey_skipped_text'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _isRegisteringPasskey ? null : _onRegisterPasskey,
                icon: const Icon(Icons.key),
                label: const Text('Set Up Passkey Instead'),
              ),
            ] else ...[
              Text(
                'Register a Passkey synced with your Apple, Google, or '
                'password-manager account so signing into another device takes '
                'one tap.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              if (outcome != null && outcome.errorMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  outcome.errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const Key('setup_passkey_button'),
                    onPressed: _isRegisteringPasskey
                        ? null
                        : _onRegisterPasskey,
                    icon: _isRegisteringPasskey
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fingerprint),
                    label: Text(
                      _isRegisteringPasskey
                          ? 'Registering Passkey...'
                          : _hasPendingPasskeyVerification
                          ? 'Finish Passkey Setup'
                          : 'Set Up Passkey',
                    ),
                  ),
                  TextButton(
                    key: const Key('skip_passkey_button'),
                    onPressed: _isRegisteringPasskey
                        ? null
                        : () => setState(() => _passkeySkipped = true),
                    child: const Text('Skip for now'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRecoveryKeyCard(ThemeData theme) {
    final colorScheme = theme.colorScheme;
    final draft = _draft!;

    return Card(
      elevation: 0,
      color: colorScheme.secondaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.shield_outlined, color: colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '2. Save Your Recovery Key (Required)',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 20,
                    color: colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Store this key in a password manager or printed safe '
                      'place. If you lose both your Passkey and this Recovery '
                      'Key, your data is permanently unrecoverable.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: SelectableText(
                draft.formattedRecoveryKey,
                key: const Key('recovery_key_text'),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                  height: 1.5,
                ),
              ),
            ),
            if (_qrSvg != null) ...[
              const SizedBox(height: 16),
              Center(
                child: Container(
                  key: const Key('recovery_key_qr'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colorScheme.outlineVariant),
                  ),
                  child: SvgPicture.string(_qrSvg!, width: 164, height: 164),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('copy_recovery_key_button'),
                  onPressed: _onCopyRecoveryKey,
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy'),
                ),
                OutlinedButton.icon(
                  key: const Key('download_recovery_key_button'),
                  onPressed: _isExporting ? null : _onDownloadText,
                  icon: const Icon(Icons.download, size: 18),
                  label: const Text('Download'),
                ),
                OutlinedButton.icon(
                  key: const Key('print_recovery_key_button'),
                  onPressed: _isExporting ? null : _onPrintPdf,
                  icon: const Icon(Icons.print_outlined, size: 18),
                  label: const Text('Print / PDF'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              key: const Key('recovery_key_saved_checkbox'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _hasConfirmedBackup,
              onChanged: _isCompleting
                  ? null
                  : (checked) =>
                        setState(() => _hasConfirmedBackup = checked == true),
              title: const Text(
                'I have saved my Recovery Key in a safe place and understand '
                'PetalCount cannot recover my data without it.',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
