import 'package:core/core.dart';
import 'package:material_ui/material_ui.dart';

import '../logic/services/services.dart';

class CycleOptionsDialog extends StatelessWidget {
  final Cycle cycle;
  final List<Cycle> cycles;
  final DateTime? targetDate;
  final DateTime? todayOverride;

  const CycleOptionsDialog({
    super.key,
    required this.cycle,
    required this.cycles,
    this.targetDate,
    this.todayOverride,
  });

  static Future<void> show(
    BuildContext context, {
    required Cycle cycle,
    required List<Cycle> cycles,
    DateTime? targetDate,
    DateTime? todayOverride,
  }) {
    return showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => CycleOptionsDialog(
        cycle: cycle,
        cycles: cycles,
        targetDate: targetDate,
        todayOverride: todayOverride,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sortedCycles = List<Cycle>.from(cycles)
      ..sort((a, b) => a.startDate.compareTo(b.startDate));

    final isFirstCycle =
        sortedCycles.isNotEmpty && sortedCycles.first.id == cycle.id;
    final formattedDate = AppDateFormats.monthDayYear.format(cycle.startDate);

    final cycleIndex = sortedCycles.indexWhere((c) => c.id == cycle.id);
    final inferredEndDate =
        cycle.endDate ??
        (cycleIndex != -1 && cycleIndex < sortedCycles.length - 1
            ? sortedCycles[cycleIndex + 1].startDate.subtractCalendarDays(1)
            : null);

    final today = (todayOverride ?? DateTime.now()).toNormalizedDate();
    final firstPeakDate = cycle.startDate.toNormalizedDate();
    final normalizedEndDate = inferredEndDate?.toNormalizedDate();
    final DateTime lastPeakDate;
    if (normalizedEndDate != null &&
        !normalizedEndDate.isBefore(firstPeakDate)) {
      lastPeakDate = normalizedEndDate;
    } else {
      DateTime openCycleCap = today.isAfter(firstPeakDate)
          ? today
          : firstPeakDate;
      for (final candidate in <DateTime?>[
        cycle.maxEntryDate?.toNormalizedDate(),
        cycle.manualPeakDate?.toNormalizedDate(),
        targetDate?.toNormalizedDate(),
      ]) {
        if (candidate != null && candidate.isAfter(openCycleCap)) {
          openCycleCap = candidate;
        }
      }
      lastPeakDate = openCycleCap;
    }
    DateTime initialPeakDate =
        (cycle.manualPeakDate ?? targetDate ?? cycle.effectivePeakDate ?? today)
            .toNormalizedDate();
    if (initialPeakDate.isBefore(firstPeakDate)) {
      initialPeakDate = firstPeakDate;
    } else if (initialPeakDate.isAfter(lastPeakDate)) {
      initialPeakDate = lastPeakDate;
    }

    final manualPeakDate = cycle.manualPeakDate;
    final effectivePeakDate = cycle.effectivePeakDate;
    final String peakSubtitle;
    if (manualPeakDate != null) {
      peakSubtitle =
          'Manual Peak: ${AppDateFormats.shortMonthDayYear.format(manualPeakDate)} — tap to change';
    } else if (effectivePeakDate != null) {
      peakSubtitle =
          'Auto-detected: ${AppDateFormats.shortMonthDayYear.format(effectivePeakDate)} — tap to override';
    } else {
      peakSubtitle = 'Override automatic Peak Day detection for this cycle';
    }

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.settings_suggest,
                    color: theme.colorScheme.primary,
                    size: 24,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Cycle Options',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Current cycle start: $formattedDate',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
              const Divider(height: 24),
              if (targetDate != null &&
                  targetDate!.dateKey != cycle.startDate.dateKey) ...[
                ListTile(
                  leading: Icon(
                    Icons.add_circle_outline,
                    color: theme.colorScheme.primary,
                  ),
                  title: Text(
                    'Start New Cycle on ${AppDateFormats.shortMonthDayYear.format(targetDate!)}',
                  ),
                  subtitle: const Text(
                    'Splits cycle and starts a new cycle boundary on this date',
                  ),
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    Navigator.pop(context);
                    await Services.db.startNewCycle(
                      targetDate!,
                      cycle.bipCodes,
                    );
                    if (!messenger.mounted) return;
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          'New cycle started on ${AppDateFormats.shortMonthDayYear.format(targetDate!)}',
                        ),
                      ),
                    );
                  },
                ),
                const Divider(),
              ],
              ListTile(
                leading: Icon(
                  Icons.flag_outlined,
                  color: theme.colorScheme.primary,
                ),
                title: Text(
                  manualPeakDate != null
                      ? 'Change Manual Peak Day'
                      : 'Set Manual Peak Day',
                ),
                subtitle: Text(peakSubtitle),
                onTap: () async {
                  final navigator = Navigator.of(context);
                  final messenger = ScaffoldMessenger.of(context);
                  navigator.pop();
                  if (!navigator.mounted) return;
                  final picked = await showDatePicker(
                    context: navigator.context,
                    initialDate: initialPeakDate,
                    firstDate: firstPeakDate,
                    lastDate: lastPeakDate,
                    helpText: 'Select Peak Day',
                  );
                  if (picked != null) {
                    try {
                      await Services.db.updateManualPeakDate(cycle.id, picked);
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text(
                            'Peak Day set to ${AppDateFormats.shortMonthDayYear.format(picked)}',
                          ),
                        ),
                      );
                    } on ArgumentError {
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text(
                            "Selected Peak Day is outside this cycle's date range.",
                          ),
                        ),
                      );
                    } catch (_) {
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Failed to update Peak Day. Please try again.',
                          ),
                        ),
                      );
                    }
                  }
                },
              ),
              if (manualPeakDate != null)
                ListTile(
                  leading: Icon(
                    Icons.restart_alt,
                    color: theme.colorScheme.secondary,
                  ),
                  title: const Text('Clear Manual Peak Day'),
                  subtitle: const Text(
                    'Revert to automatic Creighton Peak Day detection',
                  ),
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    Navigator.pop(context);
                    try {
                      await Services.db.updateManualPeakDate(cycle.id, null);
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Manual Peak Day cleared; reverted to automatic detection',
                          ),
                        ),
                      );
                    } catch (_) {
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Failed to clear Peak Day. Please try again.',
                          ),
                        ),
                      );
                    }
                  },
                ),
              ListTile(
                leading: Icon(
                  Icons.edit_calendar,
                  color: theme.colorScheme.primary,
                ),
                title: const Text('Adjust Cycle Start Date'),
                subtitle: const Text('Change the start date for this cycle'),
                onTap: () async {
                  final navigator = Navigator.of(context);
                  final messenger = ScaffoldMessenger.of(context);
                  navigator.pop();
                  if (!navigator.mounted) return;
                  final picked = await showDatePicker(
                    context: navigator.context,
                    initialDate: cycle.startDate,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) {
                    await Services.db.updateCycleStartDate(cycle.id, picked);
                    if (!messenger.mounted) return;
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          'Cycle start date updated to ${AppDateFormats.shortMonthDayYear.format(picked)}',
                        ),
                      ),
                    );
                  }
                },
              ),
              if (!isFirstCycle) ...[
                ListTile(
                  leading: Icon(
                    Icons.merge_type,
                    color: theme.colorScheme.error,
                  ),
                  title: Text(
                    'Delete Cycle Boundary',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  subtitle: const Text(
                    'Merges observations from this cycle into the previous cycle',
                  ),
                  onTap: () async {
                    final navigator = Navigator.of(context);
                    final messenger = ScaffoldMessenger.of(context);
                    navigator.pop();
                    if (!navigator.mounted) return;
                    final confirm = await showDialog<bool>(
                      context: navigator.context,
                      builder: (dialogCtx) => AlertDialog(
                        title: const Text('Delete Cycle Boundary?'),
                        content: Text(
                          'This will merge the cycle starting on $formattedDate into the previous cycle. All observations will be preserved.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogCtx, false),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialogCtx, true),
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.error,
                            ),
                            child: const Text('Delete Boundary'),
                          ),
                        ],
                      ),
                    );

                    if (confirm == true) {
                      await Services.db.mergeCycleWithPrevious(cycle.id);
                      if (!messenger.mounted) return;
                      messenger.showSnackBar(
                        const SnackBar(
                          content: Text('Cycle merged into previous cycle'),
                        ),
                      );
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
