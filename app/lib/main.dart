import 'package:material_ui/material_ui.dart';
import 'package:dynamic_color/dynamic_color.dart';

import 'logic/logic.dart';
import 'screens/login_screen.dart';
import 'screens/chart_selection_screen.dart';
import 'screens/dashboard_screen.dart';
import 'widgets/app_lock_gate.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Services.init();
  mainCommon();
}

void mainCommon() {
  runApp(const PetalCountApp());
}

class PetalCountApp extends StatefulWidget {
  final DateTime? todayOverride;
  const PetalCountApp({super.key, this.todayOverride});

  @override
  State<PetalCountApp> createState() => _PetalCountAppState();
}

class _PetalCountAppState extends State<PetalCountApp> {
  final ValueNotifier<bool> _lockShieldActive = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _lockShieldActive.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppLockBackButtonGuard(
      isLocked: _lockShieldActive,
      child: DynamicColorBuilder(
        builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
          ColorScheme lightScheme;
          ColorScheme darkScheme;

          if (lightDynamic != null && darkDynamic != null) {
            lightScheme = lightDynamic;
            darkScheme = darkDynamic;
          } else {
            lightScheme = ColorScheme.fromSeed(
              seedColor: Colors.pink,
              primary: const Color(0xFFD81B60),
              secondary: const Color(0xFF8E24AA),
              brightness: Brightness.light,
            );
            darkScheme = ColorScheme.fromSeed(
              seedColor: Colors.pink,
              primary: const Color(0xFFF48FB1),
              secondary: const Color(0xFFCE93D8),
              brightness: Brightness.dark,
            );
          }

          return MaterialApp(
            title: 'Petal Count',
            theme: ThemeData(colorScheme: lightScheme, useMaterial3: true),
            darkTheme: ThemeData(colorScheme: darkScheme, useMaterial3: true),
            home: AuthGate(todayOverride: widget.todayOverride),
            builder: (context, child) {
              if (child == null) return const SizedBox.shrink();
              return AppLockGate(
                onShieldChanged: (active) => _lockShieldActive.value = active,
                child: child,
              );
            },
            debugShowCheckedModeBanner: false,
          );
        },
      ),
    );
  }
}

class AuthGate extends StatefulWidget {
  final DateTime? todayOverride;
  const AuthGate({super.key, this.todayOverride});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  String? _lastSignedInUid;

  void _clearCloudKeysOnAuthDrop() {
    Services.keyStore.clearCloudKeys().catchError((Object e, StackTrace st) {
      Services.logger.error(
        'Failed to clear cached cloud keys after auth state drop',
        category: 'security',
        error: e,
        stackTrace: st,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: Services.db.authStateChanges,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final user = snapshot.data;
        if (user == null) {
          if (_lastSignedInUid != null) {
            _lastSignedInUid = null;
            _clearCloudKeysOnAuthDrop();
          }
          return const LoginScreen();
        }
        _lastSignedInUid = user.uid;

        final chartId = Services.db.currentChartId;
        if (chartId == null) {
          return const ChartSelectionScreen();
        }

        return DashboardScreen(todayOverride: widget.todayOverride);
      },
    );
  }
}
