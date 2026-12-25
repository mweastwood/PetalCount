import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import 'security/chart_pairing_pending_screen.dart';

class ChartSelectionScreen extends StatefulWidget {
  const ChartSelectionScreen({super.key});

  @override
  State<ChartSelectionScreen> createState() => _ChartSelectionScreenState();
}

class _ChartSelectionScreenState extends State<ChartSelectionScreen> {
  late final Stream<List<Map<String, dynamic>>> _chartsStream;
  bool _isLoading = false;
  List<Map<String, dynamic>> _pendingInvites = [];

  @override
  void initState() {
    super.initState();
    _chartsStream = Services.db.streamAvailableCharts();
    _loadInvitations();
  }

  Future<void> _loadInvitations() async {
    final invites = await Services.db.getPendingInvitations();
    if (mounted) {
      setState(() {
        _pendingInvites = invites;
      });
    }
  }

  Future<void> _createChart() async {
    setState(() => _isLoading = true);
    try {
      await Services.db.createChart();
    } catch (e) {
      Services.logger.error(
        'Error creating chart',
        category: 'chart',
        error: e,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SelectableText('Error creating chart: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 20),
            action: SnackBarAction(
              label: 'Dismiss',
              textColor: Colors.white,
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
              },
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _acceptInvite(String invitationId) async {
    setState(() => _isLoading = true);
    try {
      await Services.db.acceptInvitation(invitationId);
      await _loadInvitations();
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      Services.logger.error(
        'Error accepting invitation',
        category: 'chart',
        error: e,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SelectableText('Error accepting invitation: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 20),
            action: SnackBarAction(
              label: 'Dismiss',
              textColor: Colors.white,
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
              },
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _declineInvite(String invitationId) async {
    setState(() => _isLoading = true);
    try {
      await Services.db.declineInvitation(invitationId);
      await _loadInvitations();
    } catch (e) {
      Services.logger.error(
        'Error declining invitation',
        category: 'chart',
        error: e,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: SelectableText('Error declining invitation: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 20),
            action: SnackBarAction(
              label: 'Dismiss',
              textColor: Colors.white,
              onPressed: () {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
              },
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  String _resolveChartTitle({
    required Map<String, dynamic> chart,
    required String currentUserUid,
    required String currentUserEmail,
  }) {
    final isEncrypted =
        chart['isEncrypted'] == true || chart['encryptionVersion'] != null;
    if (isEncrypted) {
      if (chart['needsPairing'] == true) {
        return (chart['displayTitle'] as String?) ??
            'Encrypted Chart (Pairing Needed)';
      }
      if (chart['decryptionError'] == true) {
        return (chart['displayTitle'] as String?) ?? 'Encrypted Chart (Locked)';
      }

      final metadata = ChartMetadata.fromMap({
        'chartName': chart['chartName'],
        'collaboratorLabels': chart['collaboratorLabels'],
      });
      final partners = metadata.partnerLabelsFor(
        currentUserId: currentUserUid,
        currentUserEmail: currentUserEmail,
      );
      if (metadata.chartName != null && metadata.chartName!.isNotEmpty) {
        return partners.isEmpty
            ? metadata.chartName!
            : '${metadata.chartName!} (${partners.join(", ")})';
      }
      return partners.isEmpty
          ? 'My Solo Chart'
          : 'Shared with: ${partners.join(", ")}';
    }

    final emails = DatabaseHelpers.parseChartEmails(chart['emails']);
    final partners = emails.where((e) => e != currentUserEmail).toList();
    return partners.isEmpty
        ? 'My Solo Chart'
        : 'Shared with: ${partners.join(", ")}';
  }

  Widget _buildEncryptionStatusBadge({
    required ThemeData theme,
    required String chartId,
    required bool needsPairing,
    required bool hasDecryptionError,
  }) {
    final IconData icon;
    final String label;
    final Color backgroundColor;
    final Color foregroundColor;
    final Key badgeKey;

    if (needsPairing) {
      icon = Icons.vpn_key_outlined;
      label = 'Needs pairing';
      backgroundColor = theme.colorScheme.tertiaryContainer;
      foregroundColor = theme.colorScheme.onTertiaryContainer;
      badgeKey = Key('chart_needs_pairing_badge_$chartId');
    } else if (hasDecryptionError) {
      icon = Icons.lock_outline;
      label = 'Locked';
      backgroundColor = theme.colorScheme.errorContainer;
      foregroundColor = theme.colorScheme.onErrorContainer;
      badgeKey = Key('chart_locked_badge_$chartId');
    } else {
      icon = Icons.lock;
      label = 'End-to-end encrypted';
      backgroundColor = theme.colorScheme.primaryContainer;
      foregroundColor = theme.colorScheme.onPrimaryContainer;
      badgeKey = Key('chart_encrypted_badge_$chartId');
    }

    return Container(
      key: badgeKey,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: foregroundColor),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: foregroundColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUserUid = Services.db.currentUser?.uid ?? '';
    final currentUserEmail = Services.db.currentUser?.email ?? '';
    final currentChartId = Services.db.currentChartId;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Select Chart'),
        leading: currentChartId != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(context).pop(),
              )
            : null,
        actions: [
          if (currentChartId == null)
            IconButton(
              icon: const Icon(Icons.logout),
              onPressed: () => Services.signOut(),
            ),
        ],
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _chartsStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final charts = snapshot.data ?? [];

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ValueListenableBuilder<PairingPayload?>(
                  valueListenable: AppRouteManager.pendingPairingPayload,
                  builder: (context, pendingPayload, _) {
                    if (pendingPayload == null) {
                      return const SizedBox.shrink();
                    }
                    Map<String, dynamic>? matchingChart;
                    for (final chart in charts) {
                      if (chart['id'] == pendingPayload.chartId) {
                        matchingChart = chart;
                        break;
                      }
                    }
                    final isRecovery =
                        matchingChart != null &&
                        matchingChart['needsPairing'] != true &&
                        matchingChart['decryptionError'] == true;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 16.0),
                      child: Card(
                        key: const Key('pending_pairing_link_card'),
                        color: theme.colorScheme.primaryContainer,
                        child: ListTile(
                          leading: Icon(
                            Icons.vpn_key,
                            color: theme.colorScheme.onPrimaryContainer,
                          ),
                          title: Text(
                            'Partner Pairing Link Ready',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                          subtitle: Text(
                            'Chart ID: ${pendingPayload.chartId}',
                            style: TextStyle(
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton(
                                key: const Key(
                                  'dismiss_pending_pairing_button',
                                ),
                                onPressed:
                                    AppRouteManager.clearPendingPairingPayload,
                                child: const Text('Dismiss'),
                              ),
                              const SizedBox(width: 4),
                              FilledButton(
                                key: const Key('open_pending_pairing_button'),
                                onPressed: () async {
                                  final paired = await Navigator.of(context)
                                      .push<bool>(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              ChartPairingPendingScreen(
                                                chartId: pendingPayload.chartId,
                                                isRecovery: isRecovery,
                                              ),
                                        ),
                                      );
                                  if (paired == true &&
                                      context.mounted &&
                                      Navigator.of(context).canPop()) {
                                    Navigator.of(context).pop();
                                  }
                                },
                                child: const Text('Unlock'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
                if (charts.isNotEmpty) ...[
                  Text(
                    'Your Charts',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Select an active chart to view and log observations:',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: charts.length,
                    itemBuilder: (context, index) {
                      final chart = charts[index];
                      final chartId = chart['id'] as String;
                      final isActive = currentChartId == chartId;
                      final isEncrypted =
                          chart['isEncrypted'] == true ||
                          chart['encryptionVersion'] != null;
                      final needsPairing = chart['needsPairing'] == true;
                      final hasDecryptionError =
                          chart['decryptionError'] == true;

                      final titleText = _resolveChartTitle(
                        chart: chart,
                        currentUserUid: currentUserUid,
                        currentUserEmail: currentUserEmail,
                      );

                      return Card(
                        margin: const EdgeInsets.only(bottom: 8.0),
                        shape: isActive
                            ? RoundedRectangleBorder(
                                side: BorderSide(
                                  color: theme.colorScheme.primary,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(12),
                              )
                            : null,
                        child: ListTile(
                          title: Text(
                            titleText,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: isEncrypted
                              ? Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text('Chart ID: $chartId'),
                                    const SizedBox(height: 4),
                                    _buildEncryptionStatusBadge(
                                      theme: theme,
                                      chartId: chartId,
                                      needsPairing: needsPairing,
                                      hasDecryptionError: hasDecryptionError,
                                    ),
                                  ],
                                )
                              : Text('Chart ID: $chartId'),
                          trailing: isActive
                              ? Icon(
                                  Icons.check_circle,
                                  color: theme.colorScheme.primary,
                                )
                              : const Icon(Icons.chevron_right),
                          onTap: () async {
                            if (isEncrypted &&
                                (needsPairing || hasDecryptionError)) {
                              final paired = await Navigator.of(context)
                                  .push<bool>(
                                    MaterialPageRoute(
                                      builder: (_) => ChartPairingPendingScreen(
                                        chartId: chartId,
                                        isRecovery:
                                            !needsPairing && hasDecryptionError,
                                      ),
                                    ),
                                  );
                              if (paired == true &&
                                  context.mounted &&
                                  Navigator.of(context).canPop()) {
                                Navigator.of(context).pop();
                              }
                              return;
                            }
                            await Services.db.setActiveChart(chartId);
                            if (context.mounted &&
                                Navigator.of(context).canPop()) {
                              Navigator.of(context).pop();
                            }
                          },
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 24),
                ] else ...[
                  Text(
                    'Welcome to PetalCount!',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.primary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Create your first chart to start tracking cycles, or accept a partner\'s invitation.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 32),
                ],

                // Pending invitations list
                if (_pendingInvites.isNotEmpty) ...[
                  Card(
                    color: theme.colorScheme.secondaryContainer.withValues(
                      alpha: 0.5,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.mail,
                                color: theme.colorScheme.secondary,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Pending Chart Invitations',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          ListView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: _pendingInvites.length,
                            itemBuilder: (context, index) {
                              final invite = _pendingInvites[index];
                              final invitationId =
                                  (invite['invitationId'] ??
                                          invite['id'] ??
                                          invite['chartId'])
                                      as String;
                              final chartId = invite['chartId'] as String;
                              final senderEmail =
                                  (invite['senderEmail'] as String?) ??
                                  'Unknown';

                              return Card(
                                child: ListTile(
                                  title: Text('Chart from $senderEmail'),
                                  subtitle: Text('ID: $chartId'),
                                  trailing: _isLoading
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            OutlinedButton(
                                              onPressed: () =>
                                                  _declineInvite(invitationId),
                                              child: const Text('Decline'),
                                            ),
                                            const SizedBox(width: 8),
                                            FilledButton(
                                              onPressed: () =>
                                                  _acceptInvite(invitationId),
                                              child: const Text('Accept'),
                                            ),
                                          ],
                                        ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                // Create Chart action
                _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : FilledButton.icon(
                        onPressed: _createChart,
                        icon: const Icon(Icons.add_chart),
                        label: Text(
                          charts.isEmpty
                              ? 'Create First Chart'
                              : 'Create New Chart',
                        ),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                        ),
                      ),
              ],
            ),
          );
        },
      ),
    );
  }
}
