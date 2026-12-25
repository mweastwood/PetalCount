enum AppEnvironment { dev, prod }

class AppConfig {
  static AppEnvironment environment = AppEnvironment.dev;

  static const String _webAuthnRpIdOverride = String.fromEnvironment(
    'WEBAUTHN_RP_ID',
  );
  static const String _cloudFunctionsBaseUrlOverride = String.fromEnvironment(
    'CLOUD_FUNCTIONS_BASE_URL',
  );

  static String get googleServerClientId => switch (environment) {
    AppEnvironment.prod =>
      '847947122489-kbpqd3e7m8b3aehd3ah9714rgsd10es3.apps.googleusercontent.com',
    AppEnvironment.dev =>
      '688587508865-fhe9rghlo1f909rn8t7vqjvld7km36sl.apps.googleusercontent.com',
  };

  /// Base URL for PetalCount HTTPS Cloud Functions (e.g., WebAuthn RP).
  ///
  /// Override at build time with
  /// `--dart-define=CLOUD_FUNCTIONS_BASE_URL=https://...` (or local emulator
  /// URL in [AppEnvironment.dev]).
  static String get cloudFunctionsBaseUrl => resolveCloudFunctionsBaseUrl(
    environment: environment,
    override: _cloudFunctionsBaseUrlOverride,
  );

  /// Relying Party ID (domain) used for WebAuthn Passkey PRF operations.
  ///
  /// Override at build time with `--dart-define=WEBAUTHN_RP_ID=example.com`
  /// when deploying with a custom domain.
  static String get webAuthnRpId => resolveWebAuthnRpId(
    environment: environment,
    override: _webAuthnRpIdOverride,
  );

  static final RegExp _hostnameLabelRegex = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$',
  );
  static final RegExp _allDigitsRegex = RegExp(r'^[0-9]+$');

  /// Resolves and validates the Cloud Functions HTTPS base URL from an optional
  /// build-time [override] and active [environment], stripping trailing slashes.
  ///
  /// Requires `https` in all environments except `http://localhost` /
  /// `http://127.0.0.1` in [AppEnvironment.dev].
  static String resolveCloudFunctionsBaseUrl({
    required AppEnvironment environment,
    String override = '',
  }) {
    final rawTrimmed = override.trim();
    if (rawTrimmed.isEmpty) {
      return switch (environment) {
        AppEnvironment.prod =>
          'https://us-central1-petal-count-prod.cloudfunctions.net',
        AppEnvironment.dev =>
          'https://us-central1-petal-count-dev.cloudfunctions.net',
      };
    }
    final trimmed = rawTrimmed.replaceFirst(RegExp(r'/+$'), '');

    final uri = Uri.tryParse(trimmed);
    final isHttps = uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
    final isDevLoopbackHttp =
        environment == AppEnvironment.dev &&
        uri != null &&
        uri.scheme == 'http' &&
        (uri.host == 'localhost' || uri.host == '127.0.0.1');
    if (uri == null ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        (!isHttps && !isDevLoopbackHttp)) {
      throw ArgumentError.value(
        override,
        'CLOUD_FUNCTIONS_BASE_URL',
        'Must be a valid https:// base URL without query or fragment '
            '(http://localhost is allowed in dev).',
      );
    }
    return trimmed;
  }

  /// Resolves and validates the WebAuthn Relying Party ID from an optional
  /// build-time [override] and active [environment], normalizing case and
  /// trimming surrounding whitespace.
  ///
  /// Throws an [ArgumentError] if a non-empty [override] is not a valid W3C
  /// WebAuthn RP ID hostname (e.g. contains a scheme, path, port, whitespace,
  /// or IP literal). `localhost` is permitted only in [AppEnvironment.dev].
  static String resolveWebAuthnRpId({
    required AppEnvironment environment,
    String override = '',
  }) {
    final trimmed = override.trim().toLowerCase();
    if (trimmed.isEmpty) {
      return switch (environment) {
        AppEnvironment.prod => 'petal-count-prod.web.app',
        AppEnvironment.dev => 'petal-count-dev.web.app',
      };
    }

    if (!_isValidWebAuthnRpId(trimmed, environment: environment)) {
      throw ArgumentError.value(
        override,
        'WEBAUTHN_RP_ID',
        'Must be a bare domain name without scheme, path, port, or spaces '
            '(e.g. "petalcount.app").',
      );
    }
    return trimmed;
  }

  static bool _isValidWebAuthnRpId(
    String value, {
    required AppEnvironment environment,
  }) {
    if (value.isEmpty || value.length > 253) return false;
    if (value == 'localhost') {
      return environment == AppEnvironment.dev;
    }
    if (value.startsWith('.') || value.endsWith('.')) return false;

    final labels = value.split('.');
    if (labels.length < 2) return false;
    for (final label in labels) {
      if (!_hostnameLabelRegex.hasMatch(label)) return false;
    }
    // Reject IPv4 literals (all-numeric TLD is also disallowed by RFC 1123/ICANN).
    if (_allDigitsRegex.hasMatch(labels.last)) return false;
    return true;
  }
}
