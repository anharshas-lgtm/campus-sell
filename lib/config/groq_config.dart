import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import '../constants/board_constants.dart';

/// Fetches the Groq API key (and optional vision model ID) from Firebase Remote Config.
/// The key is set in Firebase Console → Remote Config → groq_api_key.
/// Never hardcode the key in source code.
class GroqConfig {
  GroqConfig._();

  static String _key = '';
  static String _visionModel = kGroqVisionModel;

  static Future<void> init() async {
    try {
      final rc = FirebaseRemoteConfig.instance;
      _key = rc.getString('groq_api_key');
      final remoteVision = rc.getString('groq_vision_model').trim();
      if (_key.isEmpty) {
        await rc.fetchAndActivate();
        _key = rc.getString('groq_api_key');
      }
      final activatedVision = rc.getString('groq_vision_model').trim();
      final candidate = activatedVision.isNotEmpty ? activatedVision : remoteVision;
      if (candidate.isNotEmpty) {
        _visionModel = candidate;
      }
      if (kDebugMode) {
        debugPrint(_key.isNotEmpty
            ? '✅ Groq key loaded from Remote Config'
            : '⚠️ Groq key empty — did you publish it in Remote Config?');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ GroqConfig init error: $e');
      // App still runs — posts will use fallback if key is empty.
    }
  }

  static String get apiKey => _key;
  static String get visionModel =>
      _visionModel.trim().isNotEmpty ? _visionModel.trim() : kGroqVisionModel;
  static bool get isConfigured => _key.isNotEmpty;
}
