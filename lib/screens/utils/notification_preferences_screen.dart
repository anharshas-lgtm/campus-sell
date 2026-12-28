import 'dart:ui';
import 'package:app_settings/app_settings.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../../constants/board_constants.dart';
import '../../services/notification_service.dart';
import '../../services/user_service.dart';

/// Lets students choose which Campus Board categories and ad alerts trigger
/// push notifications on their device. All categories default to enabled.
class NotificationPreferencesScreen extends StatefulWidget {
  final String campusId;
  const NotificationPreferencesScreen({super.key, required this.campusId});

  @override
  State<NotificationPreferencesScreen> createState() =>
      _NotificationPreferencesScreenState();
}

class _NotificationPreferencesScreenState
    extends State<NotificationPreferencesScreen> with WidgetsBindingObserver {
  final _notif = NotificationService();
  bool _loading = true;
  bool _saving = false;
  bool _systemEnabled = true;
  bool _adsEnabled = true;
  bool _confessionsEnabled = true;
  Map<String, bool> _categories = NotificationService.defaultCategoryPrefs();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadPrefs();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshSystemPermission();
    }
  }

  Future<void> _refreshSystemPermission() async {
    final ok = await _notif.isSystemPermissionGranted();
    if (mounted && ok != _systemEnabled) {
      setState(() => _systemEnabled = ok);
    }
  }

  Future<void> _loadPrefs() async {
    final permFuture = _notif.isSystemPermissionGranted();
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null) {
        final data = await UserService().getCurrentUserDataOnce(uid);
        if (data != null && mounted) {
          setState(() {
            if (data['adNotificationsEnabled'] is bool) {
              _adsEnabled = data['adNotificationsEnabled'] as bool;
            }
            if (data['confessionNotificationsEnabled'] is bool) {
              _confessionsEnabled =
                  data['confessionNotificationsEnabled'] as bool;
            }
            _categories = NotificationService.resolveCategoryPrefs(
              data['notificationCategories'],
            );
          });
        }
      }
    } catch (_) {
      // Keep default ON state on transient error.
    }
    final ok = await permFuture;
    if (mounted) {
      setState(() {
        _systemEnabled = ok;
        _loading = false;
      });
    }
  }

  Future<void> _enableNotifications() async {
    final granted = await _notif.requestSystemPermission();
    if (!mounted) return;
    if (granted) {
      setState(() => _systemEnabled = true);
      if (widget.campusId.isNotEmpty) {
        _notif.subscribeToCampus(widget.campusId, force: true);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Notifications enabled!'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    // System prompt could not grant (permanently denied / disabled in settings).
    await AppSettings.openAppSettings(type: AppSettingsType.notification);
  }

  Future<void> _persist({
    bool? adsEnabled,
    bool? confessionsEnabled,
    Map<String, bool>? categories,
  }) async {
    final nextAds = adsEnabled ?? _adsEnabled;
    final nextConfessions = confessionsEnabled ?? _confessionsEnabled;
    final nextCats = categories ?? Map<String, bool>.from(_categories);

    setState(() {
      _adsEnabled = nextAds;
      _confessionsEnabled = nextConfessions;
      _categories = nextCats;
      _saving = true;
    });

    try {
      await _notif.updatePreferences(
        campusId: widget.campusId,
        adsEnabled: nextAds,
        confessionsEnabled: nextConfessions,
        categoryPrefs: nextCats,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save preferences: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _setAllCategories(bool value) {
    final updated = {
      for (final k in kBoardCategories.keys) k: value,
    };
    _persist(categories: updated);
  }

  @override
  Widget build(BuildContext context) {
    final enabledCount = _categories.values.where((v) => v).length;
    final totalCount = _categories.length;

    return Scaffold(
      backgroundColor: const Color(0xFFF4F5F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0.5,
        title: const Text(
          'Notification Preferences',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        actions: [
          if (_saving)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_systemEnabled)
            TextButton(
              onPressed: () => _setAllCategories(enabledCount < totalCount),
              child: Text(
                enabledCount < totalCount ? 'Enable All' : 'Mute Board',
                style: const TextStyle(
                  color: Colors.deepPurple,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                AbsorbPointer(
                  absorbing: !_systemEnabled,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: _systemEnabled ? 0 : 4.5,
                      sigmaY: _systemEnabled ? 0 : 4.5,
                    ),
                    child: Opacity(
                      opacity: _systemEnabled ? 1.0 : 0.45,
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                        children: [
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.deepPurple.withOpacity(0.07),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                  color: Colors.deepPurple.withOpacity(0.18)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                    Icons.notifications_active_outlined,
                                    color: Colors.deepPurple,
                                    size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'All categories are on by default. Turn off any Campus Board category below to stop alerts for it. Audience-targeted posts only notify matching students who keep that category enabled.',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.grey.shade800,
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Padding(
                            padding: EdgeInsets.only(left: 4, bottom: 6),
                            child: Text(
                              'MARKETPLACE',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: SwitchListTile(
                              secondary: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: Colors.deepPurple.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.storefront_outlined,
                                    color: Colors.deepPurple, size: 20),
                              ),
                              title: const Text(
                                'CampuSova Mart Alerts',
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14.5),
                              ),
                              subtitle: const Text(
                                'New items listed on your campus',
                                style: TextStyle(fontSize: 12),
                              ),
                              activeThumbColor: Colors.deepPurple,
                              value: _adsEnabled,
                              onChanged: (v) => _persist(adsEnabled: v),
                            ),
                          ),
                          const SizedBox(height: 18),
                          const Padding(
                            padding: EdgeInsets.only(left: 4, bottom: 6),
                            child: Text(
                              'ANONYMOUS CONFESSIONS',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: SwitchListTile(
                              secondary: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF880E4F)
                                      .withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.masks_outlined,
                                    color: Color(0xFF880E4F), size: 20),
                              ),
                              title: const Text(
                                'Confession Alerts',
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14.5),
                              ),
                              subtitle: const Text(
                                'Notify when someone shares a confession (content hidden)',
                                style: TextStyle(fontSize: 12),
                              ),
                              activeThumbColor: Colors.deepPurple,
                              value: _confessionsEnabled,
                              onChanged: (v) =>
                                  _persist(confessionsEnabled: v),
                            ),
                          ),
                          const SizedBox(height: 18),
                          Padding(
                            padding: const EdgeInsets.only(
                                left: 4, right: 4, bottom: 6),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'CAMPUS BOARD CATEGORIES',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.grey,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                                Text(
                                  '$enabledCount / $totalCount active',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.deepPurple.shade400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Column(
                              children: [
                                for (int i = 0;
                                    i < kBoardCategories.length;
                                    i++) ...[
                                  _buildCategoryTile(
                                      kBoardCategories.entries.elementAt(i)),
                                  if (i < kBoardCategories.length - 1)
                                    Divider(
                                      height: 1,
                                      indent: 60,
                                      color: Colors.grey.shade100,
                                    ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (!_systemEnabled)
                  Positioned.fill(
                    child: Container(
                      color: Colors.black.withOpacity(0.18),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.14),
                              blurRadius: 18,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: Colors.deepPurple.withOpacity(0.1),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.notifications_off_outlined,
                                color: Colors.deepPurple,
                                size: 34,
                              ),
                            ),
                            const SizedBox(height: 14),
                            const Text(
                              'Notifications are Disabled',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: Colors.black87,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Allow notifications for CampuSova to receive Campus Board notices, deadlines, and replies.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade600,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 18),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: _enableNotifications,
                                icon: const Icon(Icons.notifications_active),
                                label: const Text(
                                  'Enable Notifications',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.deepPurple,
                                  foregroundColor: Colors.white,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 13),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildCategoryTile(MapEntry<String, (String, String)> entry) {
    final key = entry.key;
    final (emoji, label) = entry.value;
    final icon = kBoardCategoryIcons[key] ?? Icons.label_outline;
    final color = kBoardCategoryColors[key] ?? Colors.deepPurple;
    final enabled = _categories[key] ?? true;

    return SwitchListTile(
      secondary: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
      ),
      activeThumbColor: Colors.deepPurple,
      value: enabled,
      onChanged: (v) {
        final next = Map<String, bool>.from(_categories)..[key] = v;
        _persist(categories: next);
      },
    );
  }
}
