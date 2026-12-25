import 'dart:async';
import 'package:material_ui/material_ui.dart';

import '../logic/logic.dart';
import '../widgets/add_observation_dialog.dart';
import '../widgets/chart_pairing_dialog.dart';
import '../widgets/daily_detail_sheet.dart';
import '../widgets/wizard/wizard.dart';
import 'chart_screen.dart';
import 'chart_selection_screen.dart';
import 'dashboard/dashboard.dart';
import 'observations_screen.dart';
import 'settings_screen.dart';
import 'supplement_screen.dart';

class DashboardScreen extends StatefulWidget {
  final Uri? mockUri;
  final DateTime? todayOverride;
  const DashboardScreen({super.key, this.mockUri, this.todayOverride});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  late final Stream<List<Cycle>> _cyclesStream;
  StreamSubscription<List<Cycle>>? _cyclesSubscription;
  late final AppRouteManager _routeManager;
  ViewMode _viewMode = ViewMode.observations;
  bool _isSpeedDialOpen = false;
  String? _notificationPreferencesChartId;
  Stream<NotificationPreferences>? _notificationPreferencesStream;
  String? _userRoleStreamUid;
  StreamSubscription<String?>? _userRoleSubscription;
  Completer<UserRole>? _userRoleCompleter;
  UserRole? _cachedUserRole;
  int _reminderSyncGeneration = 0;

  Stream<NotificationPreferences> _getNotificationPreferencesStream(
    String chartId,
  ) {
    if (_notificationPreferencesStream == null ||
        _notificationPreferencesChartId != chartId) {
      _notificationPreferencesChartId = chartId;
      _notificationPreferencesStream = Services.db
          .streamNotificationPreferences(chartId);
    }
    return _notificationPreferencesStream!;
  }

  void _ensureUserRoleSubscription() {
    final uid = Services.db.currentUser?.uid;
    if (_userRoleSubscription != null && _userRoleStreamUid == uid) {
      return;
    }
    _userRoleSubscription?.cancel();
    final previousCompleter = _userRoleCompleter;
    if (previousCompleter != null && !previousCompleter.isCompleted) {
      previousCompleter.complete(_cachedUserRole ?? UserRole.wife);
    }
    _userRoleStreamUid = uid;
    _cachedUserRole = null;
    final completer = Completer<UserRole>();
    _userRoleCompleter = completer;

    _userRoleSubscription = Services.db.streamUserRole().listen(
      (roleStr) {
        final resolved = UserRole.fromString(roleStr);
        if (mounted && _userRoleStreamUid == uid) {
          _cachedUserRole = resolved;
        }
        if (!completer.isCompleted) {
          completer.complete(resolved);
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete(UserRole.wife);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(_cachedUserRole ?? UserRole.wife);
        }
      },
    );
  }

  Future<UserRole> _resolveUserRole() async {
    _ensureUserRoleSubscription();
    final uid = Services.db.currentUser?.uid;
    if (_cachedUserRole != null && _userRoleStreamUid == uid) {
      return _cachedUserRole!;
    }
    return _userRoleCompleter?.future ?? Future.value(UserRole.wife);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Services.notifications.setupFcmPushNotifications();
    _ensureUserRoleSubscription();
    _cyclesStream = Services.db.streamCycles();
    _cyclesSubscription = _cyclesStream.listen((cycles) {
      _syncReminderStatus(cycles);
    }, onError: (_) {});
    _routeManager = AppRouteManager(mockUri: widget.mockUri);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _routeManager.handleUrlParameters(
        context: context,
        onViewModeChanged: (mode) {
          if (!mounted) return;
          setState(() {
            _viewMode = mode;
          });
        },
        currentViewMode: _viewMode,
      );
    });
  }

  @override
  void dispose() {
    _reminderSyncGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    _cyclesSubscription?.cancel();
    _userRoleSubscription?.cancel();
    final pendingCompleter = _userRoleCompleter;
    if (pendingCompleter != null && !pendingCompleter.isCompleted) {
      pendingCompleter.complete(_cachedUserRole ?? UserRole.wife);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshAndSyncReminders();
    }
  }

  Cycle? _findLatestCycle(List<Cycle> cycles) {
    if (cycles.isEmpty) return null;
    return cycles.reduce((a, b) => a.startDate.isAfter(b.startDate) ? a : b);
  }

  void _syncReminderStatus(List<Cycle> cycles) {
    final chartId = Services.db.currentChartId;
    if (chartId == null) return;
    final now = widget.todayOverride ?? DateTime.now();
    final todayKey = now.dateKey;
    final isTodayLogged = cycles.any(
      (cycle) => cycle.dailyEntries[todayKey]?.observations.isNotEmpty == true,
    );
    _syncDailyLoggingReminder(chartId, isTodayLogged, now);
    final latestCycle = _findLatestCycle(cycles);
    _maybeNotifyBreastSelfExam(chartId, latestCycle, now);
  }

  Future<void> _syncDailyLoggingReminder(
    String chartId,
    bool isTodayLogged,
    DateTime now,
  ) async {
    final syncGen = ++_reminderSyncGeneration;
    try {
      final cached = Services.db.getLatestNotificationPreferences(chartId);
      final enabled =
          cached?.dailyLoggingReminder ??
          (await _getNotificationPreferencesStream(
            chartId,
          ).first).dailyLoggingReminder;
      final role = await _resolveUserRole();

      if (!mounted ||
          syncGen != _reminderSyncGeneration ||
          Services.db.currentUser == null ||
          Services.db.currentChartId != chartId) {
        return;
      }

      await Services.notifications.syncReminderSchedule(
        chartId: chartId,
        reminderEnabled: enabled,
        isTodayLogged: isTodayLogged,
        now: widget.todayOverride,
        role: role,
      );
    } catch (e) {
      Services.logger.warning(
        'Error syncing daily logging reminder',
        category: 'notification',
        error: e,
      );
    }
  }

  Future<void> _maybeNotifyBreastSelfExam(
    String chartId,
    Cycle? latestCycle,
    DateTime now,
  ) async {
    if (latestCycle == null) return;
    final today = DateTime(now.year, now.month, now.day);
    final currentDay = calendarDaysBetween(latestCycle.startDate, today) + 1;
    if (currentDay != 7) return;

    try {
      final prefs =
          Services.db.getLatestNotificationPreferences(chartId) ??
          await _getNotificationPreferencesStream(chartId).first;
      if (!prefs.breastSelfExamReminder) return;

      final role = await _resolveUserRole();
      if (!mounted ||
          Services.db.currentUser == null ||
          Services.db.currentChartId != chartId) {
        return;
      }
      await Services.notifications.notifyBreastSelfExam(role: role, now: now);
    } catch (e) {
      Services.logger.warning(
        'Error dispatching breast self-exam notification',
        category: 'notification',
        error: e,
      );
    }
  }

  Future<void> _refreshAndSyncReminders() async {
    try {
      final cycles = await Services.db.streamCycles().first;
      _syncReminderStatus(cycles);
    } catch (e) {
      Services.logger.warning(
        'Error refreshing and syncing reminders',
        category: 'notification',
        error: e,
      );
    }
  }

  void _toggleSpeedDial() {
    setState(() {
      _isSpeedDialOpen = !_isSpeedDialOpen;
    });
  }

  void _closeSpeedDial() {
    if (_isSpeedDialOpen) {
      setState(() {
        _isSpeedDialOpen = false;
      });
    }
  }

  void _showAddObservationDialogCategory(
    BuildContext context,
    Cycle? cycle,
    ObservationCategory category, {
    DateTime? targetDate,
    bool? initialHasTime,
  }) {
    _closeSpeedDial();
    final now = widget.todayOverride ?? DateTime.now();
    final resolvedDate = targetDate ?? now;
    final resolvedHasTime = initialHasTime ?? true;
    showDialog(
      context: context,
      builder: (context) => AddObservationDialog(
        cycle: cycle,
        defaultDate: resolvedDate,
        initialHasTime: resolvedHasTime,
        category: category,
      ),
    );
  }

  Future<void> _showAddObservationDialog(
    BuildContext context,
    Cycle? cycle,
  ) async {
    _closeSpeedDial();
    final now = widget.todayOverride ?? DateTime.now();
    final selectedCategory = await ObservationCategoryPickerSheet.show(
      context,
      targetDate: now,
    );
    if (selectedCategory == null || !context.mounted) return;
    _showAddObservationDialogCategory(
      context,
      cycle,
      selectedCategory,
      targetDate: now,
      initialHasTime: true,
    );
  }

  Future<void> _showAddObservationDialogForDate(
    BuildContext context,
    Cycle? cycle,
    DateTime date,
  ) async {
    _closeSpeedDial();
    final selectedCategory = await ObservationCategoryPickerSheet.show(
      context,
      targetDate: date,
    );
    if (selectedCategory == null || !context.mounted) return;
    final now = widget.todayOverride ?? DateTime.now();
    final isToday = date.dateKey == now.dateKey;
    final targetDateTime = isToday
        ? DateTime(date.year, date.month, date.day, now.hour, now.minute)
        : DateTime(date.year, date.month, date.day);
    _showAddObservationDialogCategory(
      context,
      cycle,
      selectedCategory,
      targetDate: targetDateTime,
      initialHasTime: isToday,
    );
  }

  void _showDailyDetailSheet(
    BuildContext context,
    DailyEntry entry,
    Cycle cycle,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => DailyDetailSheet(
        entry: entry,
        cycle: cycle,
        todayOverride: widget.todayOverride,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Cycle>>(
      stream: _cyclesStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final cycles = snapshot.data ?? [];
        final latestCycle = _findLatestCycle(cycles);
        final now = widget.todayOverride ?? DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final bool isDay7 =
            latestCycle != null &&
            calendarDaysBetween(latestCycle.startDate, today) + 1 == 7;

        final chartId = Services.db.currentChartId;
        final isWide = isWideScreen(context);
        final content = Column(
          children: [
            if (isDay7 && chartId != null && _viewMode != ViewMode.supplements)
              StreamBuilder<NotificationPreferences>(
                stream: _getNotificationPreferencesStream(chartId),
                initialData: Services.db.getLatestNotificationPreferences(
                  chartId,
                ),
                builder: (context, prefSnap) {
                  final prefs =
                      prefSnap.data ?? const NotificationPreferences();
                  if (!prefs.breastSelfExamReminder) {
                    return const SizedBox.shrink();
                  }
                  return const Day7BseBanner();
                },
              ),
            Expanded(
              child: _viewMode == ViewMode.observations
                  ? ObservationsScreen(
                      cycles: cycles,
                      onSelectEntry: (entry, cycle) =>
                          _showDailyDetailSheet(context, entry, cycle),
                      onAddForDate: (cycle, date) =>
                          _showAddObservationDialogForDate(
                            context,
                            cycle,
                            date,
                          ),
                      todayOverride: widget.todayOverride,
                    )
                  : _viewMode == ViewMode.chart
                  ? ChartScreen(
                      cycles: cycles,
                      onSelectEntry: (entry, cycle) =>
                          _showDailyDetailSheet(context, entry, cycle),
                      onAddForDate: (cycle, date) =>
                          _showAddObservationDialogForDate(
                            context,
                            cycle,
                            date,
                          ),
                    )
                  : SupplementScreen(
                      initialDate: widget.todayOverride,
                      activeCycle: latestCycle,
                    ),
            ),
          ],
        );

        return Scaffold(
          appBar: AppBar(
            title: const Text('Petal Count'),
            actions: [
              IconButton(
                icon: const Icon(Icons.picture_as_pdf),
                tooltip: 'Export Chart to PDF',
                onPressed: cycles.isNotEmpty
                    ? () => PdfExportService.exportCyclesToPdf(cycles)
                    : null,
              ),
              IconButton(
                icon: const Icon(Icons.settings),
                tooltip: 'Settings',
                onPressed: () {
                  _routeManager.updateUrlPathRaw('/settings');
                  Navigator.of(context)
                      .push(
                        MaterialPageRoute(
                          settings: const RouteSettings(name: '/settings'),
                          builder: (context) =>
                              SettingsScreen(activeCycle: latestCycle),
                        ),
                      )
                      .then((_) {
                        if (!mounted) return;
                        _routeManager.updateUrlPath(_viewMode);
                      });
                },
              ),
            ],
          ),
          drawer: DashboardDrawer(
            onNavigateToCharts: () {
              Navigator.pop(context); // Close drawer
              _routeManager.updateUrlPathRaw('/charts');
              Navigator.of(context)
                  .push(
                    MaterialPageRoute(
                      settings: const RouteSettings(name: '/charts'),
                      builder: (context) => const ChartSelectionScreen(),
                    ),
                  )
                  .then((_) {
                    if (!mounted) return;
                    _routeManager.updateUrlPath(_viewMode);
                  });
            },
            onSelectSupplements: () {
              Navigator.pop(context); // Close drawer
              setState(() {
                _viewMode = ViewMode.supplements;
              });
              _routeManager.updateUrlPath(ViewMode.supplements);
            },
            onNavigateToSettings: () {
              Navigator.pop(context); // Close drawer
              _routeManager.updateUrlPathRaw('/settings');
              Navigator.of(context)
                  .push(
                    MaterialPageRoute(
                      settings: const RouteSettings(name: '/settings'),
                      builder: (context) =>
                          SettingsScreen(activeCycle: latestCycle),
                    ),
                  )
                  .then((_) {
                    if (!mounted) return;
                    _routeManager.updateUrlPath(_viewMode);
                  });
            },
            onSignOut: () async {
              await Services.signOut();
            },
          ),
          body: GestureDetector(
            onTap: _isSpeedDialOpen ? _closeSpeedDial : null,
            behavior: HitTestBehavior.opaque,
            child: ValueListenableBuilder<PairingPayload?>(
              valueListenable: AppRouteManager.pendingPairingPayload,
              builder: (context, pendingPayload, mainBody) {
                if (pendingPayload == null) {
                  return mainBody!;
                }
                final theme = Theme.of(context);
                return Column(
                  children: [
                    Material(
                      key: const Key('dashboard_pending_pairing_banner'),
                      color: theme.colorScheme.primaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.vpn_key,
                              size: 20,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Partner pairing link ready for chart ${pendingPayload.chartId}.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            TextButton(
                              key: const Key(
                                'dashboard_dismiss_pairing_button',
                              ),
                              onPressed:
                                  AppRouteManager.clearPendingPairingPayload,
                              child: const Text('Dismiss'),
                            ),
                            const SizedBox(width: 4),
                            FilledButton(
                              key: const Key('dashboard_open_pairing_button'),
                              onPressed: () {
                                ChartPairingDialog.showReceive(context);
                              },
                              child: const Text('Pair'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(child: mainBody!),
                  ],
                );
              },
              child: (cycles.isEmpty && _viewMode != ViewMode.supplements)
                  ? EmptyDashboardView(
                      onLogFirstObservation: () =>
                          _showAddObservationDialog(context, null),
                    )
                  : (isWide
                        ? Row(
                            children: [
                              NavigationRail(
                                selectedIndex: _viewMode.index,
                                onDestinationSelected: (index) {
                                  final newMode = ViewMode.values[index];
                                  setState(() {
                                    _viewMode = newMode;
                                  });
                                  _routeManager.updateUrlPath(newMode);
                                },
                                labelType: NavigationRailLabelType.all,
                                destinations: const [
                                  NavigationRailDestination(
                                    icon: Icon(Icons.list_alt_outlined),
                                    selectedIcon: Icon(Icons.list_alt),
                                    label: Text('Observations'),
                                  ),
                                  NavigationRailDestination(
                                    icon: Icon(Icons.grid_on_outlined),
                                    selectedIcon: Icon(Icons.grid_on),
                                    label: Text('Chart'),
                                  ),
                                  NavigationRailDestination(
                                    icon: Icon(Icons.medication_outlined),
                                    selectedIcon: Icon(Icons.medication),
                                    label: Text('Supplements'),
                                  ),
                                ],
                              ),
                              const VerticalDivider(thickness: 1, width: 1),
                              Expanded(child: content),
                            ],
                          )
                        : content),
            ),
          ),
          bottomNavigationBar:
              (isWide || (cycles.isEmpty && _viewMode != ViewMode.supplements))
              ? null
              : NavigationBar(
                  selectedIndex: _viewMode.index,
                  onDestinationSelected: (index) {
                    final newMode = ViewMode.values[index];
                    setState(() {
                      _viewMode = newMode;
                    });
                    _routeManager.updateUrlPath(newMode);
                  },
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.list_alt_outlined),
                      selectedIcon: Icon(Icons.list_alt),
                      label: 'Observations',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.grid_on_outlined),
                      selectedIcon: Icon(Icons.grid_on),
                      label: 'Chart',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.medication_outlined),
                      selectedIcon: Icon(Icons.medication),
                      label: 'Supplements',
                    ),
                  ],
                ),
          floatingActionButton: _viewMode == ViewMode.supplements
              ? null
              : ObservationSpeedDialFab(
                  isOpen: _isSpeedDialOpen,
                  onToggle: _toggleSpeedDial,
                  onSelectCategory: (category) =>
                      _showAddObservationDialogCategory(
                        context,
                        latestCycle,
                        category,
                      ),
                ),
        );
      },
    );
  }
}
