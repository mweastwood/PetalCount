import 'package:core/core.dart';
import 'package:material_ui/material_ui.dart';

import 'wizard_controller.dart';

/// Quick 4-category picker modal shown when adding an observation from an empty
/// timeline/chart day, the daily detail sheet, or the empty dashboard CTA.
class ObservationCategoryPickerSheet extends StatelessWidget {
  final DateTime? targetDate;

  const ObservationCategoryPickerSheet({super.key, this.targetDate});

  /// Presents the picker bottom sheet and returns the selected
  /// [ObservationCategory], or `null` if dismissed.
  static Future<ObservationCategory?> show(
    BuildContext context, {
    DateTime? targetDate,
  }) {
    return showModalBottomSheet<ObservationCategory>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) =>
          ObservationCategoryPickerSheet(targetDate: targetDate),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = targetDate != null
        ? AppDateFormats.weekdayMonthDay.format(targetDate!)
        : 'Choose what you would like to record';

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Log Observation',
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _CategoryTile(
                label: 'Log mucus',
                subtitle: 'Sensation, lubrication, stretch & color',
                icon: Icons.bubble_chart,
                color: Colors.teal.shade600,
                onTap: () =>
                    Navigator.of(context).pop(ObservationCategory.mucus),
              ),
              const SizedBox(height: 8),
              _CategoryTile(
                label: 'Log bleeding',
                subtitle: 'Flow intensity & blood color',
                icon: Icons.water_drop,
                color: Colors.red.shade600,
                onTap: () =>
                    Navigator.of(context).pop(ObservationCategory.bleeding),
              ),
              const SizedBox(height: 8),
              _CategoryTile(
                label: 'Log pain',
                subtitle: 'Pain type & intensity',
                icon: Icons.healing,
                color: Colors.orange.shade700,
                onTap: () =>
                    Navigator.of(context).pop(ObservationCategory.pain),
              ),
              const SizedBox(height: 8),
              _CategoryTile(
                label: 'Log intercourse',
                subtitle: 'Record intercourse & optional note',
                icon: Icons.favorite,
                color: Colors.pink.shade400,
                onTap: () =>
                    Navigator.of(context).pop(ObservationCategory.intercourse),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  final String label;
  final String subtitle;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _CategoryTile({
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: color,
                foregroundColor: Colors.white,
                child: Icon(icon, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
