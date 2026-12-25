import 'package:material_ui/material_ui.dart';

import '../../logic/logic.dart';
import '../../widgets/chart_pairing_dialog.dart';

/// Settings card shown for encrypted charts to share/re-pair a spouse out-of-band
/// or rotate the chart's symmetric encryption key (especially after a
/// collaborator leaves).
class PartnerPairingCard extends StatefulWidget {
  final String chartId;
  final bool hasOtherCollaborators;
  final bool keyRotationPending;

  const PartnerPairingCard({
    super.key,
    required this.chartId,
    required this.hasOtherCollaborators,
    required this.keyRotationPending,
  });

  @override
  State<PartnerPairingCard> createState() => _PartnerPairingCardState();
}

class _PartnerPairingCardState extends State<PartnerPairingCard> {
  bool _isRotating = false;

  Future<void> _confirmAndRotateKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rotate Chart Encryption Key?'),
        content: Text(
          widget.hasOtherCollaborators
              ? 'This generates a fresh encryption key and re-encrypts all '
                    'cycles, supplements, and logs in this chart. Remaining '
                    'collaborators will need to scan or enter a new pairing '
                    'code from you afterward.'
              : 'This generates a fresh encryption key and re-encrypts all '
                    'cycles, supplements, and logs in this chart so former '
                    'collaborators can no longer decrypt future or past data.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_rotate_chart_key_button'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Rotate Key'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isRotating = true);
    try {
      await Services.db.rotateChartKey(widget.chartId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Chart encryption key rotated successfully.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Error rotating chart key: '
            '${e.toString().replaceFirst('ChartEncryptionException: ', '').replaceFirst('Exception: ', '')}',
          ),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isRotating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      key: const Key('partner_pairing_card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.verified_user, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Encrypted Partner Pairing & Key Control',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'After your partner accepts your invite, share a one-time QR '
              'code, pairing code, or private #pair= link so their device can '
              'decrypt this chart. Also use this to recover a locked-out spouse.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (widget.keyRotationPending) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('key_rotation_pending_banner'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.key_outlined,
                      size: 20,
                      color: theme.colorScheme.onTertiaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'A collaborator recently left this chart. Rotate the '
                        'chart encryption key now to re-encrypt all records '
                        'under a fresh key.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onTertiaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('share_partner_pairing_button'),
              onPressed: _isRotating
                  ? null
                  : () => ChartPairingDialog.showShare(
                      context,
                      chartId: widget.chartId,
                    ),
              icon: const Icon(Icons.qr_code_2),
              label: const Text('Share / Re-pair Partner'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('enter_partner_pairing_button'),
              onPressed: _isRotating
                  ? null
                  : () => ChartPairingDialog.showReceive(context),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Enter Partner Pairing Code'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('rotate_chart_key_button'),
              onPressed: _isRotating ? null : _confirmAndRotateKey,
              icon: _isRotating
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.autorenew),
              label: Text(
                _isRotating
                    ? 'Rotating Encryption Key...'
                    : 'Rotate Chart Encryption Key',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
