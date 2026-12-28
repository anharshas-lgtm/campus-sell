import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/board_constants.dart';
import 'user_service.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FirebaseMessaging _messaging = FirebaseMessaging.instance;

  static const AndroidNotificationChannel _channel = AndroidNotificationChannel(
    'high_importance_channel',
    'CampuSova Listings',
    description: 'Notifications for new ads on your campus',
    importance: Importance.high,
    playSound: true,
    enableVibration: true,
  );

  static const AndroidNotificationChannel _boardChannel =
      AndroidNotificationChannel(
    'campus_board_channel',
    'CampuSova Board',
    description: 'Notifications for new Campus Board posts',
    importance: Importance.high,
    playSound: true,
    enableVibration: true,
  );

  static const AndroidNotificationChannel _confessionChannel =
      AndroidNotificationChannel(
    'confession_channel',
    'CampuSova Confessions',
    description: 'Notifications for new anonymous confessions',
    importance: Importance.high,
    playSound: true,
    enableVibration: true,
  );

  static final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  final StreamController<Map<String, dynamic>> _tapController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// Fires whenever the user taps an FCM or local notification.
  Stream<Map<String, dynamic>> get onNotificationTap => _tapController.stream;

  Map<String, dynamic>? _pendingInitialData;

  bool _initialized = false;
  bool _isBoardSupported = true;
  String _appVersion = '2.0.0';
  String? _subscribedCampusId;
  Future<void>? _inFlightSubscribe;

  /// Whether the running app version (>= 2.0.0) should receive Campus Board
  /// push notifications.
  bool get isBoardNotificationsSupported => _isBoardSupported;

  String get appVersion => _appVersion;

  /// Returns true if [version] (e.g. "2.0.0" or "2.0.0+16") is >= [major].[minor].[patch].
  static bool isVersionAtLeast(
    String version, {
    int major = 2,
    int minor = 0,
    int patch = 0,
  }) {
    final clean = version.split('+').first.split('-').first.trim();
    final parts = clean.split('.');
    final vMajor = parts.isNotEmpty ? int.tryParse(parts[0]) ?? 0 : 0;
    final vMinor = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    final vPatch = parts.length > 2 ? int.tryParse(parts[2]) ?? 0 : 0;

    if (vMajor != major) return vMajor > major;
    if (vMinor != minor) return vMinor > minor;
    return vPatch >= patch;
  }

  /// Consume any notification tap that launched the app from terminated state.
  Map<String, dynamic>? consumePendingTap() {
    final d = _pendingInitialData;
    _pendingInitialData = null;
    return d;
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        _appVersion = info.version.trim();
        _isBoardSupported =
            isVersionAtLeast(_appVersion, major: 2, minor: 0, patch: 0);
      }
      if (kDebugMode) {
        print(
            '📦 App version: $_appVersion (board notifications: $_isBoardSupported)');
      }
    } catch (e) {
      // Keep default true on v2.0.0+ builds if PackageInfo fails temporarily.
      if (kDebugMode) print('⚠️ Could not read app version: $e');
    }

    if (kIsWeb) {
      debugPrint('FCM initialization skipped on Web');
      return;
    }

    // ── Init local notifications FIRST before creating channels ─────────────
    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    await _localNotifications.initialize(
      const InitializationSettings(android: androidSettings),
      onDidReceiveNotificationResponse: (NotificationResponse details) {
        final raw = details.payload;
        if (raw == null || raw.isEmpty) return;
        try {
          final parsed = jsonDecode(raw);
          if (parsed is Map) {
            _tapController.add(Map<String, dynamic>.from(parsed));
          }
        } catch (_) {}
      },
    );

    // ── Create Android notification channels ────────────────────────────────
    final androidPlugin =
        _localNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(_channel);
    await androidPlugin?.createNotificationChannel(_boardChannel);
    await androidPlugin?.createNotificationChannel(_confessionChannel);

    // ── Request notification permission (FCM + Android 13+ POST_NOTIFICATIONS)
    await requestPermissionIfNeeded();

    await _messaging.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    // ── Handle foreground notifications ─────────────────────────────────────
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      final notification = message.notification;
      final title =
          notification?.title ?? message.data['title']?.toString() ?? '';
      final body =
          notification?.body ?? message.data['body']?.toString() ?? '';
      if (title.isEmpty && body.isEmpty) return;

      if (kDebugMode) {
        print('📩 Foreground message (${message.data['type']}): $title');
      }

      final payloadData = <String, dynamic>{
        ...message.data,
        if (title.isNotEmpty && !message.data.containsKey('title'))
          'title': title,
        if (body.isNotEmpty && !message.data.containsKey('body'))
          'body': body,
      };

      final msgType = message.data['type'];
      final chan = msgType == 'board_post'
          ? _boardChannel
          : msgType == 'confession'
              ? _confessionChannel
              : _channel;

      _localNotifications.show(
        message.messageId?.hashCode ??
            DateTime.now().millisecondsSinceEpoch.remainder(100000),
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            chan.id,
            chan.name,
            channelDescription: chan.description,
            importance: Importance.high,
            priority: Priority.high,
            icon: '@mipmap/ic_launcher',
            playSound: true,
            enableVibration: true,
          ),
        ),
        payload: payloadData.isNotEmpty ? jsonEncode(payloadData) : null,
      );
    });

    // ── Handle background / terminated notification taps ────────────────────
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      final merged = _mergeMessagePayload(message);
      if (merged.isNotEmpty) {
        _tapController.add(merged);
      }
    });

    final initialMsg = await _messaging.getInitialMessage();
    if (initialMsg != null) {
      final merged = _mergeMessagePayload(initialMsg);
      if (merged.isNotEmpty) {
        _pendingInitialData = merged;
      }
    }

    // ── Re-subscribe & sync token whenever FCM refreshes its token ──────────
    _messaging.onTokenRefresh.listen((newToken) async {
      if (kDebugMode) print('🔄 FCM Token refreshed');
      await _syncUserToken(newToken);
      final campusId = _subscribedCampusId;
      if (campusId != null && campusId.isNotEmpty) {
        await subscribeToCampus(campusId, force: true);
      }
    });

    // ── Print FCM token for debugging ───────────────────────────────────────
    if (kDebugMode) {
      final token = await _messaging.getToken();
      print('📱 FCM Token: $token');
    }
  }

  /// Requests Android 13+ / iOS notification permission when an Activity is active.
  Future<void> requestPermissionIfNeeded() async {
    if (kIsWeb) return;
    try {
      final settings = await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      final androidPlugin =
          _localNotifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.requestNotificationsPermission();

      if (kDebugMode) {
        print('🔔 FCM Permission: ${settings.authorizationStatus}');
      }
    } catch (e) {
      if (kDebugMode) print('⚠️ Permission request skipped: $e');
    }
  }

  /// Returns whether OS-level notifications are currently enabled for this app.
  Future<bool> isSystemPermissionGranted() async {
    if (kIsWeb) return true;
    try {
      final settings = await _messaging.getNotificationSettings();
      final fcmOk =
          settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional;
      if (!fcmOk) return false;
      final androidPlugin =
          _localNotifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      final androidOk = await androidPlugin?.areNotificationsEnabled();
      return androidOk ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Prompts the inbuilt notification permission dialog and returns resulting state.
  Future<bool> requestSystemPermission() async {
    await requestPermissionIfNeeded();
    return isSystemPermissionGranted();
  }

  Map<String, dynamic> _mergeMessagePayload(RemoteMessage message) {
    final merged = Map<String, dynamic>.from(message.data);
    final n = message.notification;
    if (n != null) {
      if ((n.title ?? '').isNotEmpty && !merged.containsKey('title')) {
        merged['title'] = n.title;
      }
      if ((n.body ?? '').isNotEmpty && !merged.containsKey('body')) {
        merged['body'] = n.body;
      }
    }
    return merged;
  }

  String _campusTopic(String campusId) =>
      'campus_${campusId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';

  /// Legacy monolithic board topic (kept unsubscribed now that categories are granular).
  String _boardTopic(String campusId) => '${_campusTopic(campusId)}_board_v2';

  String _categoryTopic(String campusId, String category) {
    final cleanCat = category.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    return '${_campusTopic(campusId)}_cat_${cleanCat}_v2';
  }

  String _confessionTopic(String campusId) =>
      '${_campusTopic(campusId)}_confessions_v2';

  static Map<String, bool> defaultCategoryPrefs() => {
        for (final key in kBoardCategories.keys) key: true,
      };

  static Map<String, bool> resolveCategoryPrefs(dynamic raw) {
    final prefs = defaultCategoryPrefs();
    if (raw is Map) {
      for (final key in kBoardCategories.keys) {
        if (raw.containsKey(key) && raw[key] is bool) {
          prefs[key] = raw[key] as bool;
        }
      }
    }
    return prefs;
  }

  Future<void> _syncUserToken(String token) async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;
      final prefs = await SharedPreferences.getInstance();
      final tokenKey = 'synced_fcm_token_${user.uid}';
      final versionKey = 'synced_app_version_${user.uid}';
      final boardKey = 'synced_board_notif_${user.uid}';

      if (prefs.getString(tokenKey) == token &&
          prefs.getString(versionKey) == _appVersion &&
          prefs.getBool(boardKey) == _isBoardSupported) {
        return;
      }

      final cachedData = UserService().currentUserData;
      if (cachedData != null &&
          cachedData['fcmToken'] == token &&
          cachedData['appVersion'] == _appVersion &&
          cachedData['boardNotificationsEnabled'] == _isBoardSupported) {
        await prefs.setString(tokenKey, token);
        await prefs.setString(versionKey, _appVersion);
        await prefs.setBool(boardKey, _isBoardSupported);
        return;
      }

      await FirebaseFirestore.instance.collection('users').doc(user.uid).update({
        'fcmToken': token,
        'appVersion': _appVersion,
        'boardNotificationsEnabled': _isBoardSupported,
      });
      await prefs.setString(tokenKey, token);
      await prefs.setString(versionKey, _appVersion);
      await prefs.setBool(boardKey, _isBoardSupported);
    } catch (_) {}
  }

  // ── Subscribe to campus + category topics ─────────────────────────────────
  Future<void> subscribeToCampus(
    String campusId, {
    bool force = false,
  }) async {
    if (campusId.isEmpty || kIsWeb) return;
    if (!force && _subscribedCampusId == campusId) return;
    if (_inFlightSubscribe != null) {
      await _inFlightSubscribe;
      if (!force && _subscribedCampusId == campusId) return;
    }

    _inFlightSubscribe = _doSubscribeToCampus(campusId);
    try {
      await _inFlightSubscribe;
    } finally {
      _inFlightSubscribe = null;
    }
  }

  Future<void> _doSubscribeToCampus(String campusId) async {
    try {
      // Ensure FCM token exists before topic subscription (retry once if cold)
      String? token = await _messaging.getToken();
      if (token == null) {
        await Future.delayed(const Duration(seconds: 2));
        token = await _messaging.getToken();
      }
      if (token == null) {
        if (kDebugMode) print('⚠️ No FCM token yet — cannot subscribe');
        return;
      }

      unawaited(_syncUserToken(token));

      // Load saved notification preferences (defaults to all ON)
      var adsEnabled = true;
      var confessionsEnabled = true;
      var categoryPrefs = defaultCategoryPrefs();
      final user = FirebaseAuth.instance.currentUser;
      if (user != null) {
        try {
          final data = await UserService().getCurrentUserDataOnce(user.uid);
          if (data != null) {
            if (data['adNotificationsEnabled'] is bool) {
              adsEnabled = data['adNotificationsEnabled'] as bool;
            }
            if (data['confessionNotificationsEnabled'] is bool) {
              confessionsEnabled =
                  data['confessionNotificationsEnabled'] as bool;
            }
            categoryPrefs = resolveCategoryPrefs(data['notificationCategories']);
          }
        } catch (_) {}
      }

      await _applyTopicSubscriptions(
        campusId: campusId,
        adsEnabled: adsEnabled,
        confessionsEnabled: confessionsEnabled,
        categoryPrefs: categoryPrefs,
      );

      _subscribedCampusId = campusId;
    } catch (e) {
      _subscribedCampusId = null;
      if (kDebugMode) print('❌ Subscribe error: $e');
    }
  }

  Future<void> _applyTopicSubscriptions({
    required String campusId,
    required bool adsEnabled,
    required bool confessionsEnabled,
    required Map<String, bool> categoryPrefs,
  }) async {
    if (campusId.isEmpty || kIsWeb) return;

    await _messaging.subscribeToTopic('all_users');

    final adTopic = _campusTopic(campusId);
    if (adsEnabled) {
      await _messaging.subscribeToTopic(adTopic);
    } else {
      await _messaging.unsubscribeFromTopic(adTopic);
    }

    final confTopic = _confessionTopic(campusId);
    if (confessionsEnabled) {
      await _messaging.subscribeToTopic(confTopic);
    } else {
      await _messaging.unsubscribeFromTopic(confTopic);
    }

    // Unsubscribe legacy monolithic topic so disabled categories never leak through
    await _messaging.unsubscribeFromTopic(_boardTopic(campusId));

    for (final cat in kBoardCategories.keys) {
      final catTopic = _categoryTopic(campusId, cat);
      final enabled = categoryPrefs[cat] ?? true;
      if (_isBoardSupported && enabled) {
        await _messaging.subscribeToTopic(catTopic);
      } else {
        await _messaging.unsubscribeFromTopic(catTopic);
      }
    }
    if (kDebugMode) {
      print(
          '🔔 Topics synced for $campusId (ads=$adsEnabled confessions=$confessionsEnabled $categoryPrefs)');
    }
  }

  /// Persists category, ad & confession notification preferences and updates FCM topics.
  Future<void> updatePreferences({
    required String campusId,
    required bool adsEnabled,
    required bool confessionsEnabled,
    required Map<String, bool> categoryPrefs,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      await FirebaseFirestore.instance.collection('users').doc(user.uid).update({
        'adNotificationsEnabled': adsEnabled,
        'confessionNotificationsEnabled': confessionsEnabled,
        'notificationCategories': categoryPrefs,
      });
    }
    await _applyTopicSubscriptions(
      campusId: campusId,
      adsEnabled: adsEnabled,
      confessionsEnabled: confessionsEnabled,
      categoryPrefs: categoryPrefs,
    );
  }

  // ── Unsubscribe ───────────────────────────────────────────────────────────
  Future<void> unsubscribeFromCampus(String campusId) async {
    if (campusId.isEmpty || kIsWeb) return;
    try {
      _subscribedCampusId = null;
      await _messaging.unsubscribeFromTopic(_campusTopic(campusId));
      await _messaging.unsubscribeFromTopic(_confessionTopic(campusId));
      await _messaging.unsubscribeFromTopic(_boardTopic(campusId));
      for (final cat in kBoardCategories.keys) {
        await _messaging.unsubscribeFromTopic(_categoryTopic(campusId, cat));
      }
    } catch (e) {
      if (kDebugMode) print('❌ Unsubscribe error: $e');
    }
  }
}
