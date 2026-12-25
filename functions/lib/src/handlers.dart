import 'interop/firebase_admin.dart';
import 'interop/firebase_functions.dart';
import 'interop/node_interop.dart';
import 'reminders.dart';
import 'webauthn/webauthn_rp.dart';

typedef ProcessDailyRemindersFn = Future<DailyRemindersResult> Function(
  FirestoreDatabase db,
  MessagingService messaging, {
  DateTime? now,
  int? targetHour,
  String? forceChartId,
});

typedef ProcessCollaboratorFertilityNotificationFn
    = Future<CollaboratorNotificationResult> Function(
  FirestoreDatabase database,
  MessagingService messaging,
  String chartIdentifier,
  Map<String, dynamic>? previousCycleData,
  Map<String, dynamic>? currentCycleData, {
  String? cycleIdentifier,
});

/// Handler for the `checkDailyObservationsAndNotify` scheduled Cloud Function.
Future<void> handleCheckDailyObservationsAndNotify({
  FirestoreDatabase? db,
  MessagingService? messaging,
  ProcessDailyRemindersFn remindersRunner = processDailyReminders,
}) async {
  logInfo('Executing checkDailyObservationsAndNotify scheduled cron job...');
  try {
    final effectiveDb = db ?? getFirebaseAdminDb();
    final effectiveMessaging = messaging ?? getFirebaseAdminMessaging();
    final result = await remindersRunner(effectiveDb, effectiveMessaging);
    logInfo(
      'Completed daily reminder run: ${result.chartsChecked} charts checked, ${result.remindersSent} reminders dispatched, ${result.tokensNotified} devices notified.',
    );
  } catch (error) {
    logError('Error executing checkDailyObservationsAndNotify:', error);
  }
}

/// Handler for the `triggerDailyRemindersManually` HTTP Cloud Function.
Future<void> handleTriggerDailyRemindersManually(
  HttpRequest request,
  HttpResponse response, {
  FirestoreDatabase? db,
  MessagingService? messaging,
  AuthService? auth,
  ProcessDailyRemindersFn remindersRunner = processDailyReminders,
}) async {
  final isTestOrEmulator =
      getEnv('NODE_ENV') == 'test' || getEnv('FUNCTIONS_EMULATOR') == 'true';

  if (!isTestOrEmulator) {
    final rawAuthHeader =
        request.headers['authorization'] ?? request.headers['Authorization'];
    final authorizationHeader = rawAuthHeader is String ? rawAuthHeader : '';

    final rawSecretHeader =
        request.headers['x-admin-secret'] ?? request.headers['X-Admin-Secret'];
    final adminSecretHeader = rawSecretHeader is String ? rawSecretHeader : '';

    final configuredSecret = getEnv('REMINDER_TRIGGER_SECRET') ?? '';

    var isAuthorized =
        configuredSecret.isNotEmpty && adminSecretHeader == configuredSecret;

    if (!isAuthorized && authorizationHeader.startsWith('Bearer ')) {
      final idToken = authorizationHeader.substring('Bearer '.length).trim();
      try {
        final effectiveAuth = auth ?? getFirebaseAdminAuth();
        await effectiveAuth.verifyIdToken(idToken);
        isAuthorized = true;
      } catch (_) {
        isAuthorized = false;
      }
    }

    if (!isAuthorized) {
      response.status(401).json({
        'success': false,
        'error': 'Unauthorized request',
      });
      return;
    }
  }

  final rawChartId = request.query['chartId'];
  final chartId = rawChartId is String ? rawChartId : null;
  final rawTargetHour = request.query['targetHour'];
  final parsedTargetHour =
      rawTargetHour != null ? int.tryParse(rawTargetHour.toString()) : null;

  try {
    final effectiveDb = db ?? getFirebaseAdminDb();
    final effectiveMessaging = messaging ?? getFirebaseAdminMessaging();
    final result = await remindersRunner(
      effectiveDb,
      effectiveMessaging,
      forceChartId: chartId,
      targetHour: parsedTargetHour,
    );
    response.status(200).json({
      'success': true,
      ...result.toJson(),
    });
  } catch (error) {
    String errorMessage;
    if (error is Exception) {
      final raw = error.toString();
      errorMessage = raw.startsWith('Exception: ')
          ? raw.substring('Exception: '.length)
          : raw;
    } else if (error is Error) {
      errorMessage = error.toString();
    } else {
      // Check if JS Error object with .message or fallback to String
      errorMessage = _extractErrorMessage(error);
    }
    logError('Error triggering reminders manually:', error);
    response.status(500).json({
      'success': false,
      'error': errorMessage,
    });
  }
}

String _extractErrorMessage(dynamic error) {
  if (error == null) return 'Unknown error';
  final str = error.toString();
  if (str.startsWith('Error: ')) {
    return str.substring('Error: '.length);
  }
  return str;
}

/// Handler for the `onCycleWriteNotifyCollaborators` Firestore trigger.
Future<void> handleOnCycleWriteNotifyCollaborators(
  FirestoreEvent event, {
  FirestoreDatabase? db,
  MessagingService? messaging,
  ProcessCollaboratorFertilityNotificationFn collaboratorRunner =
      processCollaboratorFertilityNotification,
}) async {
  final chartId = event.params['chartId'];
  final cycleId = event.params['cycleId'];
  final change = event.data;
  if (chartId == null || chartId.isEmpty || change == null) {
    return;
  }

  final previousCycleData = change.before.exists ? change.before.data() : null;
  final currentCycleData = change.after.exists ? change.after.data() : null;

  try {
    final effectiveDb = db ?? getFirebaseAdminDb();
    final effectiveMessaging = messaging ?? getFirebaseAdminMessaging();
    await collaboratorRunner(
      effectiveDb,
      effectiveMessaging,
      chartId,
      previousCycleData,
      currentCycleData,
      cycleIdentifier: cycleId,
    );
  } catch (error) {
    logError('Error in onCycleWriteNotifyCollaborators:', error);
  }
}

Future<void> _executeWebAuthnEndpoint({
  required HttpRequest request,
  required HttpResponse response,
  required Future<Map<String, dynamic>> Function(
    DecodedIdToken user,
    Map<String, dynamic> body,
    WebAuthnRpService rpService,
  ) action,
  FirestoreDatabase? db,
  AuthService? auth,
  WebAuthnRpService? rpService,
  WebAuthnRpConfig? config,
}) async {
  if (request.method.toUpperCase() != 'POST') {
    response.status(405).json({
      'success': false,
      'code': 'method_not_allowed',
      'error': 'Only POST requests are supported.',
    });
    return;
  }

  final rawAuthHeader =
      request.headers['authorization'] ?? request.headers['Authorization'];
  final authHeader = rawAuthHeader is String ? rawAuthHeader.trim() : '';
  if (!authHeader.startsWith('Bearer ')) {
    response.status(401).json({
      'success': false,
      'code': 'unauthenticated',
      'error': 'Missing Bearer Firebase ID token.',
    });
    return;
  }

  final idToken = authHeader.substring('Bearer '.length).trim();
  if (idToken.isEmpty) {
    response.status(401).json({
      'success': false,
      'code': 'unauthenticated',
      'error': 'Empty Bearer Firebase ID token.',
    });
    return;
  }

  final DecodedIdToken decodedUser;
  try {
    final effectiveAuth = auth ?? getFirebaseAdminAuth();
    decodedUser = await effectiveAuth.verifyIdToken(idToken);
    if (decodedUser.uid.trim().isEmpty) {
      throw const FirebaseAuthException(
        code: 'auth/invalid-id-token',
        message: 'Decoded token is missing uid.',
      );
    }
  } catch (_) {
    response.status(401).json({
      'success': false,
      'code': 'unauthenticated',
      'error': 'Invalid or expired Firebase ID token.',
    });
    return;
  }

  final rawBody = request.body;
  if (rawBody is! Map) {
    response.status(400).json({
      'success': false,
      'code': 'invalid_body',
      'error': 'Request body must be a JSON object.',
    });
    return;
  }
  final body = Map<String, dynamic>.from(rawBody);

  try {
    final effectiveRp = rpService ??
        WebAuthnRpService(
          db: db ?? getFirebaseAdminDb(),
          config: config,
        );
    final payload = await action(decodedUser, body, effectiveRp);
    response.status(200).json({
      'success': true,
      ...payload,
    });
  } on WebAuthnRpException catch (e) {
    response.status(e.statusCode).json({
      'success': false,
      'code': e.code,
      'error': e.message,
    });
  } catch (error) {
    logError('Unexpected error in WebAuthn RP handler:', error);
    response.status(500).json({
      'success': false,
      'code': 'internal_error',
      'error': 'Internal server error.',
    });
  }
}

/// Handler for the `webAuthnRegisterOptions` HTTP Cloud Function.
Future<void> handleWebAuthnRegisterOptions(
  HttpRequest request,
  HttpResponse response, {
  FirestoreDatabase? db,
  AuthService? auth,
  WebAuthnRpService? rpService,
  WebAuthnRpConfig? config,
}) {
  return _executeWebAuthnEndpoint(
    request: request,
    response: response,
    db: db,
    auth: auth,
    rpService: rpService,
    config: config,
    action: (user, body, rp) {
      final rawRpId = body['rpId'];
      if (rawRpId is! String || rawRpId.trim().isEmpty) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_rp_id',
          message: 'Missing required string field "rpId".',
        );
      }
      final rawDisplayName = body['displayName'];
      if (rawDisplayName != null &&
          (rawDisplayName is! String || rawDisplayName.trim().length > 128)) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message:
              'Optional field "displayName" must be a string <= 128 chars.',
        );
      }
      final rawReplaceCredId = body['replaceCredentialId'];
      if (rawReplaceCredId != null && rawReplaceCredId is! String) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Optional field "replaceCredentialId" must be a string.',
        );
      }
      final rawAllowReplace = body['allowReplace'];
      if (rawAllowReplace != null && rawAllowReplace is! bool) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Optional field "allowReplace" must be a boolean.',
        );
      }
      return rp.createRegistrationOptions(
        user: user,
        rpId: rawRpId,
        displayName: rawDisplayName as String?,
        replaceCredentialId: rawReplaceCredId as String?,
        allowReplace: rawAllowReplace == true,
      );
    },
  );
}

/// Handler for the `webAuthnRegisterVerify` HTTP Cloud Function.
Future<void> handleWebAuthnRegisterVerify(
  HttpRequest request,
  HttpResponse response, {
  FirestoreDatabase? db,
  AuthService? auth,
  WebAuthnRpService? rpService,
  WebAuthnRpConfig? config,
}) {
  return _executeWebAuthnEndpoint(
    request: request,
    response: response,
    db: db,
    auth: auth,
    rpService: rpService,
    config: config,
    action: (user, body, rp) {
      final challengeId = body['challengeId'];
      final credential = body['credential'];
      final prfEnabled = body['prfEnabled'] == true;
      if (challengeId is! String || challengeId.trim().isEmpty) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Missing required string field "challengeId".',
        );
      }
      if (credential is! Map) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Missing required object field "credential".',
        );
      }
      return rp.verifyRegistration(
        user: user,
        challengeId: challengeId,
        credential: Map<String, dynamic>.from(credential),
        prfEnabled: prfEnabled,
      );
    },
  );
}

/// Handler for the `webAuthnAuthOptions` HTTP Cloud Function.
Future<void> handleWebAuthnAuthOptions(
  HttpRequest request,
  HttpResponse response, {
  FirestoreDatabase? db,
  AuthService? auth,
  WebAuthnRpService? rpService,
  WebAuthnRpConfig? config,
}) {
  return _executeWebAuthnEndpoint(
    request: request,
    response: response,
    db: db,
    auth: auth,
    rpService: rpService,
    config: config,
    action: (user, body, rp) {
      final rawRpId = body['rpId'];
      if (rawRpId is! String || rawRpId.trim().isEmpty) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_rp_id',
          message: 'Missing required string field "rpId".',
        );
      }
      final rawCredentialId = body['credentialId'];
      if (rawCredentialId != null && rawCredentialId is! String) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Optional field "credentialId" must be a string.',
        );
      }
      return rp.createAuthenticationOptions(
        user: user,
        rpId: rawRpId,
        credentialId: rawCredentialId as String?,
      );
    },
  );
}

/// Handler for the `webAuthnAuthVerify` HTTP Cloud Function.
Future<void> handleWebAuthnAuthVerify(
  HttpRequest request,
  HttpResponse response, {
  FirestoreDatabase? db,
  AuthService? auth,
  WebAuthnRpService? rpService,
  WebAuthnRpConfig? config,
}) {
  return _executeWebAuthnEndpoint(
    request: request,
    response: response,
    db: db,
    auth: auth,
    rpService: rpService,
    config: config,
    action: (user, body, rp) {
      final challengeId = body['challengeId'];
      final credential = body['credential'];
      if (challengeId is! String || challengeId.trim().isEmpty) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Missing required string field "challengeId".',
        );
      }
      if (credential is! Map) {
        throw const WebAuthnRpException(
          statusCode: 400,
          code: 'invalid_parameter',
          message: 'Missing required object field "credential".',
        );
      }
      return rp.verifyAuthentication(
        user: user,
        challengeId: challengeId,
        credential: Map<String, dynamic>.from(credential),
      );
    },
  );
}
