import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Reads Firebase Remote Config for mandatory app update settings and other
/// admin-controlled flags.
///
/// Remote Config parameter keys:
/// - `mandatory_update_enabled` (bool, default false)
/// - `min_required_version`     (string, e.g. "2.0.5", default "")
/// - `update_url`               (string, Play Store or APK link)
/// - `update_title`             (string, optional dialog/screen title)
/// - `update_message`           (string, optional custom message)
class RemoteConfigService {
  RemoteConfigService._();

  static const String _defaultPlayStoreUrl =
      'https://play.google.com/store/apps/details?id=com.company.campusmart';

  static String _currentVersion = '2.0.0';
  static bool _mandatoryUpdateEnabled = false;
  static String _minRequiredVersion = '';
  static String _updateUrl = _defaultPlayStoreUrl;
  static String _updateTitle = 'Update Required';
  static String _updateMessage =
      'A new version of CampuSova is available with important improvements. Please update to continue.';

  static String get currentVersion => _currentVersion;
  static bool get mandatoryUpdateEnabled => _mandatoryUpdateEnabled;
  static String get minRequiredVersion => _minRequiredVersion;
  static String get updateUrl =>
      _updateUrl.trim().isNotEmpty ? _updateUrl.trim() : _defaultPlayStoreUrl;
  static String get updateTitle =>
      _updateTitle.trim().isNotEmpty ? _updateTitle.trim() : 'Update Required';
  static String get updateMessage => _updateMessage.trim().isNotEmpty
      ? _updateMessage.trim()
      : 'A new version of CampuSova is available. Please update to continue.';

  /// Returns true when the admin enabled mandatory updates AND either no
  /// minimum version was specified or the installed version is older.
  static bool get isUpdateRequired {
    if (!_mandatoryUpdateEnabled) return false;
    final minVer = _minRequiredVersion.trim();
    if (minVer.isEmpty) return true;
    return _compareVersions(_currentVersion, minVer) < 0;
  }

  /// Fetches and activates Remote Config values. Safe on network failure.
  static Future<void> init() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.trim().isNotEmpty) {
        _currentVersion = info.version.trim();
      }
    } catch (_) {}

    await refresh();
  }

  static Future<void> refresh() async {
    try {
      final rc = FirebaseRemoteConfig.instance;
      await rc.setDefaults(const {
        'mandatory_update_enabled': false,
        'min_required_version': '',
        'update_url': _defaultPlayStoreUrl,
        'update_title': 'Update Required',
        'update_message':
            'A new version of CampuSova is available with important improvements. Please update to continue.',
      });
      await rc.setConfigSettings(RemoteConfigSettings(
        fetchTimeout: const Duration(seconds: 10),
        minimumFetchInterval:
            kDebugMode ? Duration.zero : const Duration(minutes: 5),
      ));
      await rc.fetchAndActivate();

      _mandatoryUpdateEnabled = rc.getBool('mandatory_update_enabled');
      _minRequiredVersion = rc.getString('min_required_version');
      final url = rc.getString('update_url');
      if (url.trim().isNotEmpty) _updateUrl = url.trim();
      final title = rc.getString('update_title');
      if (title.trim().isNotEmpty) _updateTitle = title.trim();
      final msg = rc.getString('update_message');
      if (msg.trim().isNotEmpty) _updateMessage = msg.trim();
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ RemoteConfigService refresh error: $e');
    }
  }

  /// Compares semantic versions like "2.0.1" vs "2.1.0".
  static int _compareVersions(String a, String b) {
    List<int> parse(String v) {
      final clean = v.split('+').first.split('-').first.trim();
      return clean.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    }

    final pa = parse(a);
    final pb = parse(b);
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }
}
