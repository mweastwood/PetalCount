import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../widgets/chart_pairing_dialog.dart';
import '../chart_selection_screen.dart';

/// Full-screen pairing / spouse-recovery prompt shown automatically when the
/// active encrypted chart lacks a usable `wrappedKeys[uid]` entry.
class ChartPairingPendingScreen extends StatelessWidget {
  final String chartId;
  final bool isRecovery;
  final QrCodeScannerCallback? qrScanner;
  final VoidCallback? onPaired;

  const ChartPairingPendingScreen({
    super.key,
    required this.chartId,
    this.isRecovery = false,
    this.qrScanner,
    this.onPaired,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isRecovery ? 'Recover Chart Access' : 'Pair Encrypted Chart',
        ),
        automaticallyImplyLeading: canPop,
        actions: [
          if (!canPop) ...[
            TextButton.icon(
              key: const Key('pairing_switch_chart_button'),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ChartSelectionScreen(),
                  ),
                );
              },
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Charts'),
            ),
            IconButton(
              key: const Key('pairing_sign_out_button'),
              tooltip: 'Sign Out',
              icon: const Icon(Icons.logout),
              onPressed: () => Services.signOut(),
            ),
          ],
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      isRecovery ? Icons.lock_reset : Icons.vpn_key_outlined,
                      size: 52,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      isRecovery
                          ? 'Restore Access from Your Partner'
                          : 'Waiting for Partner Pairing',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      isRecovery
                          ? 'Your encryption key could not unwrap this chart '
                                '(for example, after resetting your key or a '
                                'chart key rotation). Ask your partner to open '
                                'Settings → Share / Re-pair Partner and share '
                                'a fresh QR code, pairing code, or #pair= link.'
                          : 'This chart is end-to-end encrypted. Ask your '
                                'partner to open Settings → Share / Re-pair '
                                'Partner, then scan their QR code, paste the '
                                'pairing code, or open their private #pair= link.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Chart ID: $chartId',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    ChartPairingReceiverPanel(
                      expectedChartId: chartId,
                      qrScanner: qrScanner,
                      onPaired: () {
                        if (onPaired != null) {
                          onPaired!();
                          return;
                        }
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Chart paired and unlocked successfully!',
                              ),
                            ),
                          );
                          if (Navigator.of(context).canPop()) {
                            Navigator.of(context).pop(true);
                          }
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
