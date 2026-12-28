import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const Color _brand = Color(0xFF602B91);
const Color _soft = Color(0xCCFFFFFF); // white at ~80%

/// Wraps the whole app (see MaterialApp.builder in main.dart) so the install
/// banner sits above every screen instead of being added page by page.
///
/// Shown only in Android browsers. It pushes the app down rather than
/// covering it, so it never hides app bars or bottom navigation.
class AppInstallBanner extends StatefulWidget {
  final Widget child;

  const AppInstallBanner({super.key, required this.child});

  @override
  State<AppInstallBanner> createState() => _AppInstallBannerState();
}

class _AppInstallBannerState extends State<AppInstallBanner> {
  static const String _playStoreUrl =
      'https://play.google.com/store/apps/details?id=com.company.campusmart';

  static const String _dismissedAtKey =
      'campusova_install_banner_dismissed_at';

  /// After a dismiss, the banner stays hidden for this long.
  static const Duration _snooze = Duration(days: 7);

  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (!kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    var show = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final at = prefs.getInt(_dismissedAtKey);
      if (at != null) {
        final since = DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(at));
        show = since >= _snooze;
      }
    } catch (e) {
      debugPrint('Install banner prefs error: $e');
    }

    if (mounted && show) setState(() => _visible = true);
  }

  Future<void> _install() async {
    try {
      final opened = await launchUrl(
        Uri.parse(_playStoreUrl),
        mode: LaunchMode.externalApplication,
      );
      if (opened) _dismiss();
    } catch (e) {
      debugPrint('Could not open Play Store: $e');
    }
  }

  Future<void> _dismiss() async {
    if (mounted) setState(() => _visible = false);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        _dismissedAtKey,
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      debugPrint('Could not save banner preference: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _visible
              ? _InstallBar(onInstall: _install, onClose: _dismiss)
              : const SizedBox(width: double.infinity),
        ),
        Expanded(child: widget.child),
      ],
    );
  }
}

class _InstallBar extends StatelessWidget {
  final VoidCallback onInstall;
  final VoidCallback onClose;

  const _InstallBar({required this.onInstall, required this.onClose});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _brand,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.school_rounded,
                  color: _brand,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Get the CampuSova app',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Faster, and you never miss campus updates.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: _soft,
                        fontSize: 12,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: onInstall,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: _brand,
                  elevation: 0,
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: const StadiumBorder(),
                ),
                child: const Text(
                  'Install',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: 'Dismiss install banner',
                child: IconButton(
                  onPressed: onClose,
                  icon: const Icon(
                    Icons.close_rounded,
                    color: _soft,
                    size: 20,
                  ),
                  constraints:
                  const BoxConstraints(minWidth: 40, minHeight: 40),
                  padding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}