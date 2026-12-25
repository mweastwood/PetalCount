enum AppEnvironment { dev, prod }

class AppConfig {
  static AppEnvironment environment = AppEnvironment.dev;

  static const String _webAuthnRpIdOverride = String.fromEnvironment(
    'WEBAUTHN_RP_ID',
  );

  static String get googleServerClientId => switch (environment) {
    AppEnvironment.prod =>
      '847947122489-kbpqd3e7m8b3aehd3ah9714rgsd10es3.apps.googleusercontent.com',
    AppEnvironment.dev =>
      '688587508865-fhe9rghlo1f909rn8t7vqjvld7km36sl.apps.googleusercontent.com',
  };

  /// Relying Party ID (domain) used for WebAuthn Passkey PRF operations.
  ///
  /// Override at build time with `--dart-define=WEBAUTHN_RP_ID=example.com`
  /// when deploying with a custom domain.
  static String get webAuthnRpId => resolveWebAuthnRpId(
    environment: environment,
    override: _webAuthnRpIdOverride,
  );

  /// Resolves the WebAuthn Relying Party ID from an optional build-time
  /// [override] and active [environment], normalizing case and whitespace.
  static String resolveWebAuthnRpId({
    required AppEnvironment environment,
    String override = '',
  }) {
    final trimmed = override.trim().toLowerCase();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
    return switch (environment) {
      AppEnvironment.prod => 'petal-count-prod.web.app',
      AppEnvironment.dev => 'petal-count-dev.web.app',
    };
  }
}
