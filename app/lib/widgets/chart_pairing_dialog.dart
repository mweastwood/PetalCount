import 'dart:async';

import 'package:barcode/barcode.dart' as bc;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../logic/logic.dart';

/// Callback that launches a QR scanner and returns the scanned string, or
/// `null` if cancelled. Injectable for deterministic widget tests.
typedef QrCodeScannerCallback = Future<String?> Function(BuildContext context);

/// Out-of-band spouse pairing dialog supporting both:
/// - **Sharer view** ([ChartPairingDialog.showShare]): QR code, copyable
///   `petalpair1:...` pairing code, and copyable `#pair=...` fragment link.
/// - **Receiver view** ([ChartPairingDialog.showReceive]): Mobile QR scanner,
///   pasteable code/link input, and automatic `#pair=` pre-population.
class ChartPairingDialog {
  const ChartPairingDialog._();

  static Future<void> showShare(
    BuildContext context, {
    required String chartId,
    PairingPayload? payloadOverride,
  }) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => _SharePairingDialog(
        chartId: chartId,
        payloadOverride: payloadOverride,
      ),
    );
  }

  static Future<bool?> showReceive(
    BuildContext context, {
    String? expectedChartId,
    String? initialInput,
    QrCodeScannerCallback? qrScanner,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Pair Encrypted Chart'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: ChartPairingReceiverPanel(
              expectedChartId: expectedChartId,
              initialInput: initialInput,
              qrScanner: qrScanner,
              onPaired: () {
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop(true);
                }
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  static bool get supportsCameraScanner =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<String?> defaultScanQrCode(BuildContext context) {
    return Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const _PairingQrScannerPage(),
      ),
    );
  }
}

class _SharePairingDialog extends StatefulWidget {
  final String chartId;
  final PairingPayload? payloadOverride;

  const _SharePairingDialog({required this.chartId, this.payloadOverride});

  @override
  State<_SharePairingDialog> createState() => _SharePairingDialogState();
}

class _SharePairingDialogState extends State<_SharePairingDialog> {
  PairingPayload? _payload;
  String? _encodedCode;
  String? _fragmentLink;
  String? _qrSvg;
  String? _errorMessage;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadPayload();
  }

  Future<void> _loadPayload() async {
    try {
      final payload =
          widget.payloadOverride ??
          await Services.db.createChartPairingPayload(widget.chartId);
      final encodedCode = PairingPayloadCodec.encode(payload);
      final baseUri = Uri.https(AppConfig.webAuthnRpId, '/');
      final fragmentUrl = PairingPayloadCodec.toFragmentUrl(
        baseUri: baseUri,
        payload: payload,
      ).toString();
      final qrSvg = bc.Barcode.qrCode().toSvg(
        encodedCode,
        width: 200,
        height: 200,
        drawText: false,
      );
      if (!mounted) return;
      setState(() {
        _payload = payload;
        _encodedCode = encodedCode;
        _fragmentLink = fragmentUrl;
        _qrSvg = qrSvg;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString().replaceFirst(
          'ChartEncryptionException: ',
          '',
        );
        _isLoading = false;
      });
    }
  }

  Future<void> _copyToClipboard(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label copied to clipboard.'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('Share / Re-pair Partner'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: _isLoading
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                )
              : _errorMessage != null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 40,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _errorMessage!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Have your partner scan this QR code, paste the pairing '
                      'code, or open the private link after accepting your '
                      'invitation. You can also use this to restore access if '
                      'your partner reset their encryption key.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Center(
                      child: Container(
                        key: const Key('pairing_qr_code'),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: theme.colorScheme.outlineVariant,
                          ),
                        ),
                        child: SvgPicture.string(
                          _qrSvg!,
                          width: 200,
                          height: 200,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: SelectableText(
                        _encodedCode!,
                        key: const Key('pairing_code_display'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('copy_pairing_code_button'),
                            onPressed: () =>
                                _copyToClipboard(_encodedCode!, 'Pairing code'),
                            icon: const Icon(Icons.copy, size: 18),
                            label: const Text('Copy Code'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            key: const Key('copy_pairing_link_button'),
                            onPressed: () => _copyToClipboard(
                              _fragmentLink!,
                              'Pairing link',
                            ),
                            icon: const Icon(Icons.link, size: 18),
                            label: const Text('Copy Link'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Security note: The chart key is embedded only in the '
                      '#pair= URL fragment so it is never sent to PetalCount '
                      'servers. Only share it directly with your partner.',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (_payload != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Chart ID: ${_payload!.chartId}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Reusable receiver form used by both [ChartPairingDialog.showReceive] and
/// `ChartPairingPendingScreen`.
class ChartPairingReceiverPanel extends StatefulWidget {
  final String? expectedChartId;
  final String? initialInput;
  final QrCodeScannerCallback? qrScanner;
  final VoidCallback? onPaired;

  const ChartPairingReceiverPanel({
    super.key,
    this.expectedChartId,
    this.initialInput,
    this.qrScanner,
    this.onPaired,
  });

  @override
  State<ChartPairingReceiverPanel> createState() =>
      _ChartPairingReceiverPanelState();
}

class _ChartPairingReceiverPanelState extends State<ChartPairingReceiverPanel> {
  final TextEditingController _codeController = TextEditingController();
  bool _isSubmitting = false;
  String? _errorMessage;
  bool _prefilledFromLink = false;

  @override
  void initState() {
    super.initState();
    _applyInitialInputSync();
    AppRouteManager.pendingPairingPayload.addListener(_onPendingLinkChanged);
  }

  @override
  void dispose() {
    AppRouteManager.pendingPairingPayload.removeListener(_onPendingLinkChanged);
    _codeController.clear();
    _codeController.dispose();
    super.dispose();
  }

  void _applyInitialInputSync() {
    if (widget.initialInput != null && widget.initialInput!.trim().isNotEmpty) {
      _codeController.text = widget.initialInput!.trim();
      return;
    }
    final pending = AppRouteManager.pendingPairingPayload.value;
    if (pending == null) return;
    if (widget.expectedChartId != null &&
        pending.chartId != widget.expectedChartId) {
      return;
    }
    _codeController.text = PairingPayloadCodec.encode(pending);
    _prefilledFromLink = true;
  }

  void _onPendingLinkChanged() {
    if (!mounted || _isSubmitting) return;
    final pending = AppRouteManager.pendingPairingPayload.value;
    if (pending == null) return;
    if (widget.expectedChartId != null &&
        pending.chartId != widget.expectedChartId) {
      return;
    }
    // Do not overwrite text the user is actively typing.
    if (_codeController.text.trim().isNotEmpty && !_prefilledFromLink) {
      return;
    }
    setState(() {
      _codeController.text = PairingPayloadCodec.encode(pending);
      _prefilledFromLink = true;
      _errorMessage = null;
    });
  }

  Future<void> _scanQrCode() async {
    setState(() => _errorMessage = null);
    final scanner = widget.qrScanner ?? ChartPairingDialog.defaultScanQrCode;
    try {
      final scanned = await scanner(context);
      if (!mounted || scanned == null || scanned.trim().isEmpty) return;
      setState(() {
        _codeController.text = scanned.trim();
        _prefilledFromLink = false;
      });
      await _submit();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            'Could not scan QR code. Please paste the code instead.';
      });
    }
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final raw = _codeController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _errorMessage = 'Please scan a QR code or paste a pairing code / link.';
      });
      return;
    }

    final PairingPayload payload;
    try {
      payload = PairingPayloadCodec.decode(raw);
    } on FormatException catch (e) {
      setState(() => _errorMessage = e.message);
      return;
    }

    if (widget.expectedChartId != null &&
        payload.chartId != widget.expectedChartId) {
      setState(() {
        _errorMessage =
            'This pairing code is for a different chart (${payload.chartId}).';
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      await Services.db.acceptChartPairingPayload(payload);
      final pending = AppRouteManager.pendingPairingPayload.value;
      if (pending != null && pending.chartId == payload.chartId) {
        AppRouteManager.clearPendingPairingPayload();
      }
      // Check `mounted` before touching `_codeController` because the real
      // Firestore snapshot listener in `_ActiveChartPairingGate` may already
      // have swapped out `ChartPairingPendingScreen` and disposed this panel.
      if (!mounted) return;
      _codeController.clear();
      widget.onPaired?.call();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e
            .toString()
            .replaceFirst('ChartEncryptionException: ', '')
            .replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showScannerButton =
        widget.qrScanner != null || ChartPairingDialog.supportsCameraScanner;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_prefilledFromLink) ...[
          Container(
            key: const Key('pairing_link_detected_banner'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.link,
                  size: 18,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Pairing link detected and loaded. Tap "Unlock Chart" to verify and complete pairing.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (showScannerButton) ...[
          OutlinedButton.icon(
            key: const Key('scan_pairing_qr_button'),
            onPressed: _isSubmitting ? null : _scanQrCode,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan Partner\'s QR Code'),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          key: const Key('pairing_code_input'),
          controller: _codeController,
          enabled: !_isSubmitting,
          maxLines: 3,
          minLines: 1,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: 'Pairing Code or #pair= Link',
            hintText: 'petalpair1:... or https://.../#pair=...',
            border: OutlineInputBorder(),
          ),
        ),
        if (_errorMessage != null) ...[
          const SizedBox(height: 10),
          Text(
            _errorMessage!,
            key: const Key('pairing_error_text'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('submit_pairing_code_button'),
          onPressed: _isSubmitting ? null : _submit,
          icon: _isSubmitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.vpn_key),
          label: Text(
            _isSubmitting ? 'Verifying & Pairing...' : 'Unlock Chart',
          ),
        ),
      ],
    );
  }
}

class _PairingQrScannerPage extends StatefulWidget {
  const _PairingQrScannerPage();

  @override
  State<_PairingQrScannerPage> createState() => _PairingQrScannerPageState();
}

class _PairingQrScannerPageState extends State<_PairingQrScannerPage>
    with WidgetsBindingObserver {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _hasPopped = false;
  String? _statusHint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_controller.value.hasCameraPermission) return;
    switch (state) {
      case AppLifecycleState.resumed:
        unawaited(_controller.start());
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
        unawaited(_controller.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_hasPopped || !mounted) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;
      try {
        PairingPayloadCodec.decode(raw);
      } on FormatException {
        if (mounted && _statusHint == null) {
          setState(() {
            _statusHint =
                'Not a PetalCount pairing QR code. Point at your partner\'s pairing QR code.';
          });
        }
        continue;
      }
      _hasPopped = true;
      unawaited(_controller.stop());
      Navigator.of(context).pop(raw);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Scan Pairing QR Code')),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.videocam_off_outlined,
                      size: 48,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Camera unavailable',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      error.errorCode == MobileScannerErrorCode.permissionDenied
                          ? 'Camera permission was denied. Enable camera access in settings or paste the pairing code instead.'
                          : 'Could not start the camera scanner. Close this screen and paste the pairing code instead.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_statusHint != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: Material(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _statusHint!,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
