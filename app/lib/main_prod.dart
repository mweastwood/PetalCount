import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'firebase_options_prod.dart';
import 'main.dart';
import 'logic/logic.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppRouteManager.capturePendingPairingFromUri();
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    FirebaseMessaging.onBackgroundMessage(
      petalCountFirebaseMessagingBackgroundHandler,
    );
  }
  AppConfig.environment = AppEnvironment.prod;
  await Services.init();
  mainCommon();
}
