import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../screens/chart_selection_screen.dart';
import '../screens/settings_screen.dart';
import 'services/services.dart';
import 'services/web_url_fragment_helper.dart';

enum ViewMode { observations, chart, supplements }

class AppRouteManager {
  final Uri? mockUri;
  final VoidCallback? _clearFragmentCallback;

  /// In-memory holder for an out-of-band `#pair=...` payload captured from the
  /// initial URL fragment. Cleared on completion, dismissal, or sign-out.
  static final ValueNotifier<PairingPayload?> pendingPairingPayload =
      ValueNotifier<PairingPayload?>(null);

  AppRouteManager({this.mockUri, VoidCallback? onFragmentCleared})
    : _clearFragmentCallback = onFragmentCleared;

  /// Detects a `#pair=<encodedPayload>` fragment in [uri] (defaults to
  /// [Uri.base]), extracts the [PairingPayload] into [pendingPairingPayload],
  /// and immediately scrubs the fragment from browser history (`replaceState`)
  /// so raw chart keys never linger in the URL bar or session history.
  static PairingPayload? capturePendingPairingFromUri({
    Uri? uri,
    VoidCallback? onFragmentCleared,
  }) {
    final effectiveUri = uri ?? Uri.base;
    if (effectiveUri.fragment.isEmpty) return null;

    final hasPairParam = effectiveUri.fragment
        .split('&')
        .any((part) => part.startsWith('${PairingPayloadCodec.fragmentKey}='));
    if (!hasPairParam) return null;

    try {
      final payload = PairingPayloadCodec.tryDecodeFromUri(effectiveUri);
      if (payload != null) {
        pendingPairingPayload.value = payload;
      }
      return payload;
    } on FormatException catch (e) {
      Services.logger.warning(
        'Ignored malformed #pair= URL fragment',
        category: 'security',
        metadata: {'reason': e.message},
      );
      return null;
    } finally {
      if (onFragmentCleared != null) {
        onFragmentCleared();
      } else if (kIsWeb) {
        try {
          clearWebUrlFragment();
        } catch (_) {}
        final cleanPath = effectiveUri.path.isEmpty ? '/' : effectiveUri.path;
        SystemNavigator.routeInformationUpdated(
          uri: Uri(
            path: cleanPath,
            query: effectiveUri.query.isEmpty ? null : effectiveUri.query,
          ),
          replace: true,
        );
      }
    }
  }

  /// Clears any pending in-memory `#pair=` payload (e.g. after pairing
  /// succeeds, is dismissed, or on sign-out).
  static void clearPendingPairingPayload() {
    pendingPairingPayload.value = null;
  }

  /// Updates the web URL path matching the current ViewMode (/observations, /chart, or /supplements)
  void updateUrlPath(ViewMode viewMode) {
    if (!kIsWeb) return;
    String path;
    switch (viewMode) {
      case ViewMode.observations:
        path = '/observations';
        break;
      case ViewMode.chart:
        path = '/chart';
        break;
      case ViewMode.supplements:
        path = '/supplements';
        break;
    }
    SystemNavigator.routeInformationUpdated(
      uri: Uri.parse(path),
      replace: true,
    );
  }

  /// Updates the web URL path matching an explicit route string
  void updateUrlPathRaw(String path) {
    if (!kIsWeb) return;
    SystemNavigator.routeInformationUpdated(
      uri: Uri.parse(path),
      replace: true,
    );
  }

  /// Parses initial web URL parameters/paths to restore screen route on app load
  void handleUrlParameters({
    required BuildContext context,
    required ValueChanged<ViewMode> onViewModeChanged,
    required ViewMode currentViewMode,
    Cycle? activeCycle,
  }) {
    final uri = mockUri ?? Uri.base;
    capturePendingPairingFromUri(
      uri: uri,
      onFragmentCleared: _clearFragmentCallback,
    );

    String path = uri.path;
    if (path.startsWith('/')) {
      path = path.substring(1);
    }
    if (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }

    final routes = <String, VoidCallback>{
      'observations': () {
        onViewModeChanged(ViewMode.observations);
        updateUrlPath(ViewMode.observations);
      },
      'chart': () {
        onViewModeChanged(ViewMode.chart);
        updateUrlPath(ViewMode.chart);
      },
      'supplements': () {
        onViewModeChanged(ViewMode.supplements);
        updateUrlPath(ViewMode.supplements);
      },
      'settings': () {
        onViewModeChanged(ViewMode.observations);
        updateUrlPathRaw('/settings');
        Navigator.push(
          context,
          MaterialPageRoute(
            settings: const RouteSettings(name: '/settings'),
            builder: (context) => SettingsScreen(activeCycle: activeCycle),
          ),
        ).then((_) {
          if (!context.mounted) return;
          updateUrlPath(currentViewMode);
        });
      },
      'charts': () {
        onViewModeChanged(ViewMode.observations);
        updateUrlPathRaw('/charts');
        Navigator.push(
          context,
          MaterialPageRoute(
            settings: const RouteSettings(name: '/charts'),
            builder: (context) => const ChartSelectionScreen(),
          ),
        ).then((_) {
          if (!context.mounted) return;
          updateUrlPath(currentViewMode);
        });
      },
    };

    final handler = routes[path];
    if (handler != null) {
      handler();
    }
  }
}
