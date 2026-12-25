import 'dart:convert';
import 'dart:typed_data';

import 'package:core/core.dart';

import '../interop/firebase_admin.dart';
import '../interop/node_interop.dart';
import 'cbor_and_cose.dart';

/// Signature verification callback (defaults to Node `crypto.verify` in JS and
/// pure-Dart Ed25519 in VM, injectable for deterministic unit tests).
typedef WebAuthnSignatureVerifier = Future<bool> Function({
  required Map<String, dynamic> jwk,
  required int coseAlg,
  required List<int> signedData,
  required List<int> signature,
});

/// Structured error returned by [WebAuthnRpService] with an HTTP status code
/// and machine-readable [code].
class WebAuthnRpException implements Exception {
  final int statusCode;
  final String code;
  final String message;

  const WebAuthnRpException({
    required this.statusCode,
    required this.code,
    required this.message,
  });

  @override
  String toString() => 'WebAuthnRpException($statusCode, $code): $message';
}

/// Configuration for allowed WebAuthn Relying Party IDs, Android APK signing
/// certificate hashes, and challenge lifetime.
class WebAuthnRpConfig {
  final Set<String> allowedRpIds;
  final Set<String> allowedAndroidApkKeyHashes;
  final Duration challengeTtl;
  final String rpName;

  const WebAuthnRpConfig({
    required this.allowedRpIds,
    this.allowedAndroidApkKeyHashes = const {},
    this.challengeTtl = const Duration(minutes: 5),
    this.rpName = 'PetalCount',
  });

  /// Builds configuration from Cloud Functions environment variables:
  /// - `WEBAUTHN_ALLOWED_RP_IDS`: comma-separated bare domains (merged with
  ///   default dev/prod Firebase Hosting domains).
  /// - `WEBAUTHN_ANDROID_APK_KEY_HASHES`: comma-separated base64url SHA-256
  ///   signing cert hashes (with or without `android:apk-key-hash:` prefix).
  /// - `WEBAUTHN_ALLOW_LOCALHOST`: `'true'` to allow `localhost` outside
  ///   emulator/test environments.
  factory WebAuthnRpConfig.fromEnv() {
    final rpIds = <String>{
      'petal-count-dev.web.app',
      'petal-count-prod.web.app',
    };

    final allowLocalhost = getEnv('NODE_ENV') == 'test' ||
        getEnv('FUNCTIONS_EMULATOR') == 'true' ||
        getEnv('WEBAUTHN_ALLOW_LOCALHOST') == 'true';
    if (allowLocalhost) {
      rpIds.add('localhost');
    }

    final extraRpIds = getEnv('WEBAUTHN_ALLOWED_RP_IDS');
    if (extraRpIds != null && extraRpIds.trim().isNotEmpty) {
      for (final raw in extraRpIds.split(',')) {
        final normalized = raw.trim().toLowerCase();
        if (normalized.isNotEmpty) {
          rpIds.add(normalized);
        }
      }
    }

    final androidHashes = <String>{};
    final rawAndroidHashes = getEnv('WEBAUTHN_ANDROID_APK_KEY_HASHES');
    if (rawAndroidHashes != null && rawAndroidHashes.trim().isNotEmpty) {
      for (final raw in rawAndroidHashes.split(',')) {
        var normalized = raw.trim();
        const prefix = 'android:apk-key-hash:';
        if (normalized.startsWith(prefix)) {
          normalized = normalized.substring(prefix.length);
        }
        if (normalized.isNotEmpty) {
          androidHashes.add(normalized);
        }
      }
    }

    return WebAuthnRpConfig(
      allowedRpIds: Set.unmodifiable(rpIds),
      allowedAndroidApkKeyHashes: Set.unmodifiable(androidHashes),
    );
  }
}

/// Server-side WebAuthn Relying Party service for PetalCount Passkey PRF
/// registration and assertion verification.
///
/// Stores ONLY non-sensitive public credential metadata (`credentialId`,
/// `publicKeyJwk`, `coseAlg`, `prfSalt`, `rpId`, `signCount`) under
/// `users/{uid}/passkeys/{credentialId}` and single-use short-TTL challenges
/// under `users/{uid}/webauthnChallenges/{challengeId}`. Never receives or
/// stores PRF output secrets or encryption keys.
class WebAuthnRpService {
  static final RegExp _base64UrlIdRegex = RegExp(r'^[A-Za-z0-9_-]{1,1024}$');
  static final RegExp _challengeIdRegex = RegExp(r'^[A-Za-z0-9_-]{16,128}$');
  static final RegExp _localhostOriginRegex = RegExp(
    r'^http://localhost(?::([1-9][0-9]{0,4}))?$',
  );

  final FirestoreDatabase db;
  final WebAuthnRpConfig config;
  final DateTime Function() now;
  final Uint8List Function(int length) randomBytes;
  final WebAuthnSignatureVerifier signatureVerifier;

  WebAuthnRpService({
    required this.db,
    WebAuthnRpConfig? config,
    DateTime Function()? now,
    Uint8List Function(int length)? randomBytes,
    WebAuthnSignatureVerifier? signatureVerifier,
  })  : config = config ?? WebAuthnRpConfig.fromEnv(),
        now = now ?? (() => DateTime.now().toUtc()),
        randomBytes = randomBytes ?? randomSecureBytes,
        signatureVerifier = signatureVerifier ?? verifyWebAuthnSignature;

  /// Generates WebAuthn registration options (`PublicKeyCredentialCreationOptions`)
  /// including a per-credential 32-byte random `prfSalt` and persists a
  /// single-use challenge under `users/{uid}/webauthnChallenges/{challengeId}`.
  Future<Map<String, dynamic>> createRegistrationOptions({
    required DecodedIdToken user,
    required String rpId,
    String? displayName,
  }) async {
    final normalizedRpId = _validateAllowedRpId(rpId);
    final existingSnap =
        await db.collection('users').doc(user.uid).collection('passkeys').get();

    final excludeCredentials = <Map<String, dynamic>>[];
    for (final doc in existingSnap.docs) {
      final data = doc.data();
      if (data == null) continue;
      if (data['rpId'] != normalizedRpId) continue;
      final credId = data['credentialId'];
      if (credId is String && _base64UrlIdRegex.hasMatch(credId)) {
        final rawTransports = data['transports'];
        final transports = rawTransports is List
            ? rawTransports.whereType<String>().toList()
            : const <String>[];
        excludeCredentials.add({
          'type': 'public-key',
          'id': credId,
          if (transports.isNotEmpty) 'transports': transports,
        });
      }
    }

    final challengeId = PetalCrypto.encodeBase64Url(randomBytes(24));
    final challenge = PetalCrypto.encodeBase64Url(randomBytes(32));
    final prfSalt = PetalCrypto.encodeBase64Url(randomBytes(32));
    final nowMs = now().millisecondsSinceEpoch;
    final expiresAtMs = nowMs + config.challengeTtl.inMilliseconds;

    await db
        .collection('users')
        .doc(user.uid)
        .collection('webauthnChallenges')
        .doc(challengeId)
        .set({
      'type': 'registration',
      'challenge': challenge,
      'prfSalt': prfSalt,
      'rpId': normalizedRpId,
      'createdAtMs': nowMs,
      'expiresAtMs': expiresAtMs,
    });

    final userName = (user.email != null && user.email!.trim().isNotEmpty)
        ? user.email!.trim()
        : user.uid;
    final effectiveDisplayName =
        (displayName != null && displayName.trim().isNotEmpty)
            ? displayName.trim()
            : userName;

    return {
      'challengeId': challengeId,
      'prfSalt': prfSalt,
      'rpId': normalizedRpId,
      'options': {
        'challenge': challenge,
        'rp': {
          'id': normalizedRpId,
          'name': config.rpName,
        },
        'user': {
          'id': PetalCrypto.encodeBase64Url(utf8.encode(user.uid)),
          'name': userName,
          'displayName': effectiveDisplayName,
        },
        'pubKeyCredParams': [
          {'type': 'public-key', 'alg': -7},
          {'type': 'public-key', 'alg': -257},
          {'type': 'public-key', 'alg': -8},
        ],
        'authenticatorSelection': {
          'residentKey': 'required',
          'requireResidentKey': true,
          'userVerification': 'required',
        },
        'excludeCredentials': excludeCredentials,
        'timeout': 60000,
        'attestation': 'none',
        'extensions': {
          'prf': {
            'eval': {'first': prfSalt},
          },
        },
      },
    };
  }

  /// Verifies a WebAuthn registration response against the atomically consumed
  /// single-use challenge and stores the verified public credential under
  /// `users/{uid}/passkeys/{credentialId}`.
  Future<Map<String, dynamic>> verifyRegistration({
    required DecodedIdToken user,
    required String challengeId,
    required Map<String, dynamic> credential,
    bool prfEnabled = false,
  }) async {
    final challengeData = await _consumeChallenge(
      uid: user.uid,
      challengeId: challengeId,
      expectedType: 'registration',
    );
    final expectedChallenge = challengeData['challenge'] as String;
    final expectedRpId = challengeData['rpId'] as String;
    final prfSalt = challengeData['prfSalt'] as String;

    final rawId = _requireBase64UrlId(
      credential['rawId'] ?? credential['id'],
      'credential.id',
    );
    final response = _requireMap(credential['response'], 'credential.response');
    final clientDataB64 =
        _requireNonEmptyString(response['clientDataJSON'], 'clientDataJSON');
    final attestationB64 = _requireNonEmptyString(
      response['attestationObject'],
      'attestationObject',
    );

    final clientDataBytes = _decodeBase64UrlStrict(
      clientDataB64,
      'clientDataJSON',
    );
    _verifyClientData(
      clientDataBytes: clientDataBytes,
      expectedType: 'webauthn.create',
      expectedChallenge: expectedChallenge,
      expectedRpId: expectedRpId,
    );

    final attestationBytes = _decodeBase64UrlStrict(
      attestationB64,
      'attestationObject',
    );
    final ParsedAttestationObject attestation;
    try {
      attestation = parseAttestationObject(attestationBytes);
    } on WebAuthnFormatException catch (e) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_attestation',
        message: e.message,
      );
    }

    final authData = attestation.authData;
    await _verifyRpIdHashAndFlags(
      authData: authData,
      expectedRpId: expectedRpId,
    );

    final credIdBytes = authData.credentialId!;
    final encodedAuthDataCredId = PetalCrypto.encodeBase64Url(credIdBytes);
    if (encodedAuthDataCredId != rawId) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'credential_id_mismatch',
        message: 'Credential ID does not match attested credential data.',
      );
    }
    if (!_base64UrlIdRegex.hasMatch(encodedAuthDataCredId)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_credential_id',
        message: 'Attested credential ID contains illegal characters.',
      );
    }

    final publicKey = authData.publicKey!;
    final rawTransports = response['transports'];
    final transports = rawTransports is List
        ? rawTransports
            .whereType<String>()
            .where((t) => t.trim().isNotEmpty && t.length <= 32)
            .take(8)
            .toList()
        : const <String>[];

    final nowMs = now().millisecondsSinceEpoch;
    final passkeyRef = db
        .collection('users')
        .doc(user.uid)
        .collection('passkeys')
        .doc(encodedAuthDataCredId);

    final existingCred = await passkeyRef.get();
    if (existingCred.exists && existingCred.data() != null) {
      throw const WebAuthnRpException(
        statusCode: 409,
        code: 'credential_already_registered',
        message: 'This passkey credential is already registered.',
      );
    }

    await passkeyRef.set({
      'credentialId': encodedAuthDataCredId,
      'rpId': expectedRpId,
      'prfSalt': prfSalt,
      'prfEnabled': prfEnabled,
      'coseAlg': publicKey.coseAlg,
      'publicKeyJwk': publicKey.jwk,
      'signCount': authData.signCount,
      'transports': transports,
      'createdAtMs': nowMs,
      'lastUsedAtMs': nowMs,
    });

    return {
      'verified': true,
      'credentialId': encodedAuthDataCredId,
      'prfSalt': prfSalt,
      'prfEnabled': prfEnabled,
      'rpId': expectedRpId,
    };
  }

  /// Generates WebAuthn assertion options (`PublicKeyCredentialRequestOptions`)
  /// for registered passkeys matching [rpId] (and optional [credentialId]).
  Future<Map<String, dynamic>> createAuthenticationOptions({
    required DecodedIdToken user,
    required String rpId,
    String? credentialId,
  }) async {
    final normalizedRpId = _validateAllowedRpId(rpId);
    final passkeysCol =
        db.collection('users').doc(user.uid).collection('passkeys');

    final matchingCreds = <Map<String, dynamic>>[];
    if (credentialId != null && credentialId.trim().isNotEmpty) {
      final validatedId = _requireBase64UrlId(credentialId, 'credentialId');
      final snap = await passkeysCol.doc(validatedId).get();
      final data = snap.exists ? snap.data() : null;
      if (data != null && data['rpId'] == normalizedRpId) {
        matchingCreds.add(data);
      }
    } else {
      final snap = await passkeysCol.get();
      for (final doc in snap.docs) {
        final data = doc.data();
        if (data == null) continue;
        if (data['rpId'] != normalizedRpId) continue;
        matchingCreds.add(data);
      }
    }

    if (matchingCreds.isEmpty) {
      throw const WebAuthnRpException(
        statusCode: 404,
        code: 'no_passkeys_registered',
        message: 'No registered passkeys found for this account and domain.',
      );
    }

    final allowCredentials = <Map<String, dynamic>>[];
    final prfSaltsByCredentialId = <String, String>{};
    String? primaryPrfSalt;

    for (final cred in matchingCreds) {
      final credId = cred['credentialId'];
      final salt = cred['prfSalt'];
      if (credId is! String ||
          !_base64UrlIdRegex.hasMatch(credId) ||
          salt is! String ||
          salt.isEmpty) {
        continue;
      }
      primaryPrfSalt ??= salt;
      prfSaltsByCredentialId[credId] = salt;
      final rawTransports = cred['transports'];
      final transports = rawTransports is List
          ? rawTransports.whereType<String>().toList()
          : const <String>[];
      allowCredentials.add({
        'type': 'public-key',
        'id': credId,
        if (transports.isNotEmpty) 'transports': transports,
      });
    }

    if (allowCredentials.isEmpty || primaryPrfSalt == null) {
      throw const WebAuthnRpException(
        statusCode: 404,
        code: 'no_passkeys_registered',
        message: 'No valid passkeys found for this account.',
      );
    }

    final challengeId = PetalCrypto.encodeBase64Url(randomBytes(24));
    final challenge = PetalCrypto.encodeBase64Url(randomBytes(32));
    final nowMs = now().millisecondsSinceEpoch;
    final expiresAtMs = nowMs + config.challengeTtl.inMilliseconds;

    await db
        .collection('users')
        .doc(user.uid)
        .collection('webauthnChallenges')
        .doc(challengeId)
        .set({
      'type': 'authentication',
      'challenge': challenge,
      'rpId': normalizedRpId,
      'allowedCredentialIds': allowCredentials.map((c) => c['id']).toList(),
      'createdAtMs': nowMs,
      'expiresAtMs': expiresAtMs,
    });

    return {
      'challengeId': challengeId,
      'rpId': normalizedRpId,
      'prfSalt': primaryPrfSalt,
      'prfSaltsByCredentialId': prfSaltsByCredentialId,
      'options': {
        'challenge': challenge,
        'rpId': normalizedRpId,
        'timeout': 60000,
        'userVerification': 'required',
        'allowCredentials': allowCredentials,
        'extensions': {
          'prf': {
            'eval': {'first': primaryPrfSalt},
          },
        },
      },
    };
  }

  /// Verifies a WebAuthn assertion response (`clientDataJSON`,
  /// `authenticatorData`, and cryptographic `signature` against the stored
  /// COSE public key) and updates `signCount` + `lastUsedAtMs`.
  Future<Map<String, dynamic>> verifyAuthentication({
    required DecodedIdToken user,
    required String challengeId,
    required Map<String, dynamic> credential,
  }) async {
    final challengeData = await _consumeChallenge(
      uid: user.uid,
      challengeId: challengeId,
      expectedType: 'authentication',
    );
    final expectedChallenge = challengeData['challenge'] as String;
    final expectedRpId = challengeData['rpId'] as String;
    final allowedIds = (challengeData['allowedCredentialIds'] as List?)
        ?.whereType<String>()
        .toSet();

    final credentialId = _requireBase64UrlId(
      credential['rawId'] ?? credential['id'],
      'credential.id',
    );
    if (allowedIds != null &&
        allowedIds.isNotEmpty &&
        !allowedIds.contains(credentialId)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'credential_not_allowed',
        message: 'Returned credential was not in allowCredentials.',
      );
    }

    final passkeyRef = db
        .collection('users')
        .doc(user.uid)
        .collection('passkeys')
        .doc(credentialId);
    final passkeySnap = await passkeyRef.get();
    final passkeyData = passkeySnap.exists ? passkeySnap.data() : null;
    if (passkeyData == null || passkeyData['rpId'] != expectedRpId) {
      throw const WebAuthnRpException(
        statusCode: 404,
        code: 'unknown_credential',
        message: 'Passkey credential is not registered for this account.',
      );
    }

    final response = _requireMap(credential['response'], 'credential.response');
    final clientDataB64 =
        _requireNonEmptyString(response['clientDataJSON'], 'clientDataJSON');
    final authDataB64 = _requireNonEmptyString(
      response['authenticatorData'],
      'authenticatorData',
    );
    final signatureB64 =
        _requireNonEmptyString(response['signature'], 'signature');

    final clientDataBytes = _decodeBase64UrlStrict(
      clientDataB64,
      'clientDataJSON',
    );
    _verifyClientData(
      clientDataBytes: clientDataBytes,
      expectedType: 'webauthn.get',
      expectedChallenge: expectedChallenge,
      expectedRpId: expectedRpId,
    );

    final authDataBytes = _decodeBase64UrlStrict(
      authDataB64,
      'authenticatorData',
    );
    final ParsedAuthenticatorData authData;
    try {
      authData = parseAuthenticatorData(
        authDataBytes,
        requireAttestedCredentialData: false,
      );
    } on WebAuthnFormatException catch (e) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_authenticator_data',
        message: e.message,
      );
    }

    await _verifyRpIdHashAndFlags(
      authData: authData,
      expectedRpId: expectedRpId,
    );

    final storedSignCount = (passkeyData['signCount'] as num?)?.toInt() ?? 0;
    if (storedSignCount > 0 &&
        authData.signCount > 0 &&
        authData.signCount <= storedSignCount) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'sign_count_regression',
        message: 'Authenticator signature counter did not advance.',
      );
    }

    final rawJwk = passkeyData['publicKeyJwk'];
    final coseAlg = (passkeyData['coseAlg'] as num?)?.toInt();
    if (rawJwk is! Map || coseAlg == null) {
      throw const WebAuthnRpException(
        statusCode: 500,
        code: 'corrupt_credential',
        message: 'Stored passkey public key metadata is malformed.',
      );
    }

    final signatureBytes = _decodeBase64UrlStrict(signatureB64, 'signature');
    final clientDataHash = await sha256Bytes(clientDataBytes);
    final signedData = Uint8List(authDataBytes.length + clientDataHash.length);
    signedData.setAll(0, authDataBytes);
    signedData.setAll(authDataBytes.length, clientDataHash);

    final verified = await signatureVerifier(
      jwk: Map<String, dynamic>.from(rawJwk),
      coseAlg: coseAlg,
      signedData: signedData,
      signature: signatureBytes,
    );
    if (!verified) {
      throw const WebAuthnRpException(
        statusCode: 401,
        code: 'invalid_signature',
        message: 'WebAuthn assertion signature verification failed.',
      );
    }

    final nowMs = now().millisecondsSinceEpoch;
    await passkeyRef.update({
      'signCount': authData.signCount > storedSignCount
          ? authData.signCount
          : storedSignCount,
      'lastUsedAtMs': nowMs,
    });

    return {
      'verified': true,
      'credentialId': credentialId,
      'prfSalt': passkeyData['prfSalt'],
      'rpId': expectedRpId,
    };
  }

  String _validateAllowedRpId(String rawRpId) {
    final normalized = rawRpId.trim().toLowerCase();
    if (normalized.isEmpty || !config.allowedRpIds.contains(normalized)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_rp_id',
        message: 'Relying Party ID is not allowed for this server.',
      );
    }
    return normalized;
  }

  Future<Map<String, dynamic>> _consumeChallenge({
    required String uid,
    required String challengeId,
    required String expectedType,
  }) async {
    final trimmed = challengeId.trim();
    if (!_challengeIdRegex.hasMatch(trimmed)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_challenge_id',
        message: 'Invalid challengeId format.',
      );
    }
    final ref = db
        .collection('users')
        .doc(uid)
        .collection('webauthnChallenges')
        .doc(trimmed);
    final snap = await db.consumeDocument(ref);
    final data = snap != null && snap.exists ? snap.data() : null;
    if (data == null) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'challenge_not_found',
        message: 'Challenge not found or already used.',
      );
    }
    if (data['type'] != expectedType) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'challenge_type_mismatch',
        message: 'Challenge type does not match endpoint.',
      );
    }
    final expiresAtMs = (data['expiresAtMs'] as num?)?.toInt() ?? 0;
    if (now().millisecondsSinceEpoch > expiresAtMs) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'challenge_expired',
        message: 'WebAuthn challenge has expired. Please retry.',
      );
    }
    final challenge = data['challenge'];
    final rpId = data['rpId'];
    if (challenge is! String ||
        challenge.isEmpty ||
        rpId is! String ||
        rpId.isEmpty) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'challenge_malformed',
        message: 'Stored challenge is malformed.',
      );
    }
    if (expectedType == 'registration') {
      final prfSalt = data['prfSalt'];
      if (prfSalt is! String || prfSalt.isEmpty) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'challenge_malformed',
          message: 'Stored registration challenge is missing prfSalt.',
        );
      }
    }
    return data;
  }

  void _verifyClientData({
    required Uint8List clientDataBytes,
    required String expectedType,
    required String expectedChallenge,
    required String expectedRpId,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(clientDataBytes));
    } catch (_) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_client_data',
        message: 'clientDataJSON is not valid UTF-8 JSON.',
      );
    }
    if (decoded is! Map) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_client_data',
        message: 'clientDataJSON must be a JSON object.',
      );
    }

    if (decoded['type'] != expectedType) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_client_data_type',
        message: 'clientDataJSON.type does not match expected ceremony.',
      );
    }

    final receivedChallenge = decoded['challenge'];
    if (receivedChallenge is! String ||
        !_constantTimeEquals(
          utf8.encode(receivedChallenge),
          utf8.encode(expectedChallenge),
        )) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'challenge_mismatch',
        message: 'clientDataJSON.challenge does not match.',
      );
    }

    final origin = decoded['origin'];
    if (origin is! String || !_isAllowedOrigin(origin, expectedRpId)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_origin',
        message: 'clientDataJSON.origin is not allowed for this RP ID.',
      );
    }

    final crossOrigin = decoded['crossOrigin'];
    if (crossOrigin == true) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'cross_origin_disallowed',
        message: 'Cross-origin WebAuthn ceremonies are not permitted.',
      );
    }
  }

  bool _isAllowedOrigin(String origin, String rpId) {
    if (origin == 'https://$rpId') {
      return true;
    }
    if (rpId == 'localhost') {
      final match = _localhostOriginRegex.firstMatch(origin);
      if (match != null) {
        final portStr = match.group(1);
        if (portStr == null) return true;
        final port = int.tryParse(portStr);
        return port != null && port >= 1 && port <= 65535;
      }
    }
    const androidPrefix = 'android:apk-key-hash:';
    if (origin.startsWith(androidPrefix)) {
      final hash = origin.substring(androidPrefix.length);
      return hash.isNotEmpty &&
          config.allowedAndroidApkKeyHashes.contains(hash);
    }
    return false;
  }

  Future<void> _verifyRpIdHashAndFlags({
    required ParsedAuthenticatorData authData,
    required String expectedRpId,
  }) async {
    final expectedHash = await sha256Bytes(utf8.encode(expectedRpId));
    if (!_constantTimeEquals(authData.rpIdHash, expectedHash)) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'rp_id_hash_mismatch',
        message: 'authenticatorData.rpIdHash does not match expected RP ID.',
      );
    }
    if (!authData.userPresent) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'user_not_present',
        message: 'Authenticator did not assert User Present (UP).',
      );
    }
    if (!authData.userVerified) {
      throw const WebAuthnRpException(
        statusCode: 400,
        code: 'user_not_verified',
        message: 'Authenticator did not assert User Verified (UV).',
      );
    }
  }

  String _requireBase64UrlId(Object? raw, String field) {
    if (raw is! String || !_base64UrlIdRegex.hasMatch(raw.trim())) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_parameter',
        message: 'Invalid or missing $field.',
      );
    }
    return raw.trim();
  }

  String _requireNonEmptyString(Object? raw, String field) {
    if (raw is! String || raw.trim().isEmpty) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_parameter',
        message: 'Missing required string field "$field".',
      );
    }
    return raw.trim();
  }

  Map<String, dynamic> _requireMap(Object? raw, String field) {
    if (raw is! Map) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_parameter',
        message: 'Missing required object field "$field".',
      );
    }
    return Map<String, dynamic>.from(raw);
  }

  Uint8List _decodeBase64UrlStrict(String value, String field) {
    try {
      return PetalCrypto.decodeBase64Url(value);
    } catch (_) {
      throw WebAuthnRpException(
        statusCode: 400,
        code: 'invalid_base64url',
        message: 'Field "$field" is not valid Base64URL.',
      );
    }
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
