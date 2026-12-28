import 'dart:async';
import 'dart:convert';
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/campus_model.dart';

/// Captures incoming App Links (`/campus/<id>`, `/ad/<id>`, `/board/<id>`) and
/// Play Store install referrer attribution (`campusId=<id>`) across the entire
/// app lifecycle—including when the user is still logged out or onboarding.
class DeepLinkService {
  DeepLinkService._();
  static final DeepLinkService _instance = DeepLinkService._();
  factory DeepLinkService() => _instance;

  static const _referrerChannel =
      MethodChannel('com.company.campusmart/referrer');
  static const _prefsPendingCampusKey = 'pending_invite_campus_id';
  static const _prefsCheckedReferrerKey = 'checked_play_install_referrer_v1';
  static const _prefsCreatedCampusInviteKey = 'pending_created_campus_invite_v1';

  final AppLinks _appLinks = AppLinks();
  final ValueNotifier<String?> pendingCampusIdNotifier = ValueNotifier(null);
  final StreamController<Map<String, dynamic>> _contentLinkController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get onContentLink =>
      _contentLinkController.stream;

  Map<String, dynamic>? _pendingContentLink;
  StreamSubscription<Uri>? _linkSub;
  String? _lastUri;
  bool _initialized = false;

  Map<String, dynamic>? consumePendingContentLink() {
    final d = _pendingContentLink;
    _pendingContentLink = null;
    return d;
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    // 1. Restore any persisted pending invite campus ID
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefsPendingCampusKey)?.trim();
      if (saved != null && saved.isNotEmpty) {
        pendingCampusIdNotifier.value = saved;
      }
    } catch (_) {}

    // 2. Listen for foreground/background app links
    _linkSub = _appLinks.uriLinkStream.listen(_handleUri);
    try {
      final initial = await _appLinks.getInitialLink();
      if (initial != null) {
        await _handleUri(initial);
      }
    } catch (_) {}

    // 3. On Android, read Google Play Install Referrer once if no campus invite captured yet
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await _checkPlayInstallReferrerOnce();
    }
  }

  Future<void> _checkPlayInstallReferrerOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_prefsCheckedReferrerKey) == true) return;
      await prefs.setBool(_prefsCheckedReferrerKey, true);

      final raw =
          await _referrerChannel.invokeMethod<String>('getInstallReferrer');
      if (raw == null || raw.trim().isEmpty) return;

      final decoded = Uri.decodeComponent(raw.trim());
      final fakeQuery =
          Uri.tryParse('https://app.campusova.in/?$decoded');
      final campusId = (fakeQuery?.queryParameters['campusId'] ??
              fakeQuery?.queryParameters['campus'] ??
              '')
          .trim();
      if (campusId.isNotEmpty) {
        await setPendingCampusInvite(campusId);
      }
    } catch (_) {
      // Non-fatal on emulators / non-Play installs.
    }
  }

  Future<void> _handleUri(Uri uri) async {
    final key = uri.toString();
    if (key == _lastUri) return;
    _lastUri = key;

    // Supports:
    // - https://app.campusova.in/(board|ad|campus)/<id>
    // - https://campusmart-a9735.web.app/(board|ad|campus)/<id>
    // - campussell://(board|ad|campus)/<id>
    String? kind;
    String? id;
    if (uri.scheme == 'campussell') {
      kind = uri.host;
      if (uri.pathSegments.isNotEmpty) id = uri.pathSegments.first;
    } else if (uri.pathSegments.length >= 2) {
      kind = uri.pathSegments[0];
      id = uri.pathSegments[1];
    } else {
      final qCampus = uri.queryParameters['campusId']?.trim();
      if (qCampus != null && qCampus.isNotEmpty) {
        kind = 'campus';
        id = qCampus;
      }
    }

    if (id == null || id.trim().isEmpty) return;
    final cleanId = id.trim();

    if (kind == 'campus') {
      await setPendingCampusInvite(cleanId);
    } else if (kind == 'board') {
      final payload = {'type': 'board_post', 'postId': cleanId};
      _pendingContentLink = payload;
      _contentLinkController.add(payload);
    } else if (kind == 'ad') {
      final payload = {'adId': cleanId};
      _pendingContentLink = payload;
      _contentLinkController.add(payload);
    }
  }

  Future<void> setPendingCampusInvite(String campusId) async {
    final clean = campusId.trim();
    if (clean.isEmpty) return;
    pendingCampusIdNotifier.value = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsPendingCampusKey, clean);
    } catch (_) {}
  }

  Future<void> clearPendingCampusInvite() async {
    pendingCampusIdNotifier.value = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsPendingCampusKey);
    } catch (_) {}
  }

  /// Stores a newly created campus so MainScreen shows the invite popup
  /// right after the creator completes their profile setup.
  Future<void> setPendingCreatedCampusInvite(CampusModel campus) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsCreatedCampusInviteKey,
        jsonEncode({
          'id': campus.id,
          'name': campus.name,
          'district': campus.district,
          'state': campus.state,
          'pincode': campus.pincode,
        }),
      );
    } catch (_) {}
  }

  Future<CampusModel?> consumePendingCreatedCampusInvite() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsCreatedCampusInviteKey);
      if (raw == null || raw.trim().isEmpty) return null;
      await prefs.remove(_prefsCreatedCampusInviteKey);
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final id = (map['id'] ?? '').toString().trim();
      final name = (map['name'] ?? '').toString().trim();
      if (id.isEmpty || name.isEmpty) return null;
      return CampusModel.fromMap(id, map);
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _linkSub?.cancel();
  }
}
