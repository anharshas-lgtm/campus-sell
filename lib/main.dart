import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'firebase_options.dart';
import 'screens/login_screen.dart';
import 'screens/campus_selection_screen.dart';
import 'screens/complete_profile_screen.dart';
import 'screens/main_screen.dart';
import 'screens/update_required_screen.dart';
import 'screens/utils/my_campus_screen.dart';
import 'services/auth_service.dart';
import 'services/admob_service.dart';
import 'services/campus_lock_service.dart';
import 'services/campus_service.dart';
import 'services/deep_link_service.dart';
import 'services/department_service.dart';
import 'services/notification_service.dart';
import 'services/admin_service.dart';
import 'services/remote_config_service.dart';
import 'services/user_service.dart';
import 'config/groq_config.dart';
import 'widgets/app_install_banner.dart'; // adjust path to where the file lives

// ── MUST be top-level function — handles background messages ──────────────────
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(
    RemoteMessage message) async {
  await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform);
  if (message.notification != null) {
    debugPrint(
        '🔔 Background message: ${message.notification!.title}');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // ── Register background message handler ──────────────────────────────────
  FirebaseMessaging.onBackgroundMessage(
      firebaseMessagingBackgroundHandler);

  // ── Initialize notification & deep-link services ──────────────────────────
  await NotificationService().init();
  await DeepLinkService().init();
  await AdMobService().init();

  // ── Initialize Remote Config (update gate + Groq key) & Admin roles ─────
  await RemoteConfigService.init();
  await Future.wait([
    GroqConfig.init(),
    AdminService.init(),
  ]);

  runApp(const MyApp());
}

// ── MyApp with lifecycle observer ─────────────────────────────────────────────
class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // ── Re-subscribe & check update gate when app comes back to foreground ─────
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.resumed) {
      await _checkMandatoryUpdateOnResume();
      await _resubscribeIfNeeded();
    }
  }

  Future<void> _checkMandatoryUpdateOnResume() async {
    final wasRequired = RemoteConfigService.isUpdateRequired;
    await RemoteConfigService.refresh();
    if (mounted && RemoteConfigService.isUpdateRequired != wasRequired) {
      setState(() {});
    }
  }

  Future<void> _resubscribeIfNeeded() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      final data = await UserService().getCurrentUserDataOnce(user.uid);
      if (data == null) return;

      final campusId = data['campusId']?.toString().trim() ?? '';

      if (campusId.isNotEmpty) {
        await NotificationService().subscribeToCampus(campusId);
      }
    } catch (e) {
      debugPrint('❌ Resubscribe error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CampuSova',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      // ── Install banner above every screen (Android web only) ─────────────
      builder: (context, child) =>
          AppInstallBanner(child: child ?? const SizedBox.shrink()),
      home: RemoteConfigService.isUpdateRequired
          ? UpdateRequiredScreen(
        onCheckPassed: () {
          if (mounted) setState(() {});
        },
      )
          : const AuthWrapper(),
    );
  }
}

// ── AuthWrapper: login → campus → profile → main ─────────────────────────────
class AuthWrapper extends StatelessWidget {
  const AuthWrapper({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: AuthService().authStateChanges,
      builder: (context, authSnapshot) {
        if (authSnapshot.connectionState == ConnectionState.waiting) {
          return const _LoadingScreen();
        }

        if (!authSnapshot.hasData || authSnapshot.data == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (FirebaseAuth.instance.currentUser == null) {
              UserService().clearSession();
              DepartmentService.clearCache();
              CampusService.clearCache();
              MyCampusScreen.clearCache();
            }
          });
          return const LoginScreen();
        }

        final signedInUser = authSnapshot.data!;
        final uid = signedInUser.uid;
        if (UserService().boundUid != uid) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (FirebaseAuth.instance.currentUser?.uid == uid) {
              UserService().bindCurrentUser(uid);
            }
          });
        }

        return ValueListenableBuilder<bool>(
          valueListenable: UserService().hasResolvedInitialSnapshot,
          builder: (context, resolved, _) {
            if (!resolved || UserService().boundUid != uid) {
              return const _LoadingScreen();
            }

            return ValueListenableBuilder<Map<String, dynamic>?>(
              valueListenable: UserService().currentUserDataNotifier,
              builder: (context, data, _) {
                if (data == null) {
                  return const _LoadingScreen();
                }

                final campus = data['campus']?.toString().trim() ?? '';
                final campusId = data['campusId']?.toString().trim() ?? '';

                if (campus.isEmpty) {
                  return ValueListenableBuilder<String?>(
                    valueListenable: DeepLinkService().pendingCampusIdNotifier,
                    builder: (context, invitedCampusId, _) {
                      return _CampusAutoResolver(
                        user: signedInUser,
                        invitedCampusId: invitedCampusId,
                      );
                    },
                  );
                }

                // Clear any leftover invite id once the user already has a campus.
                if (DeepLinkService().pendingCampusIdNotifier.value != null) {
                  DeepLinkService().clearPendingCampusInvite();
                }

                // ── Subscribe to FCM topics (deduplicated inside NotificationService) ──
                if (campusId.isNotEmpty) {
                  NotificationService().subscribeToCampus(campusId);
                }

                final name = data['name']?.toString().trim() ?? '';
                final program = data['program']?.toString().trim() ?? '';
                final department = data['department']?.toString().trim() ?? '';
                final year = data['year']?.toString().trim() ?? '';
                final division = data['division']?.toString().trim() ?? '';

                if (name.isEmpty ||
                    program.isEmpty ||
                    department.isEmpty ||
                    year.isEmpty) {
                  return CompleteProfileScreen(
                    userId: uid,
                    campusId: campusId,
                    campusName: campus,
                    initialName: name.isNotEmpty
                        ? name
                        : (signedInUser.displayName ?? ''),
                    initialProgram: program,
                    initialDepartment: department,
                    initialYear: year,
                    initialDivision: division,
                  );
                }

                return const MainScreen();
              },
            );
          },
        );
      },
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(child: CircularProgressIndicator()),
    );
  }
}

/// Checks anti-scam deleted-account campus locks first, then pending invite
/// deep links/Play Store referral links; otherwise shows CampusSelectionScreen.
class _CampusAutoResolver extends StatefulWidget {
  final User user;
  final String? invitedCampusId;

  const _CampusAutoResolver({
    required this.user,
    required this.invitedCampusId,
  });

  @override
  State<_CampusAutoResolver> createState() => _CampusAutoResolverState();
}

class _CampusAutoResolverState extends State<_CampusAutoResolver> {
  bool _checking = true;
  String? _resolvedInviteId;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _CampusAutoResolver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.invitedCampusId != widget.invitedCampusId && !_checking) {
      _resolve();
    }
  }

  Future<void> _resolve() async {
    setState(() => _checking = true);
    try {
      // Priority 1: Restore deleted account's original campus (stops campus-hopping)
      final lock = await CampusLockService.findLockedCampus(
        email: widget.user.email,
        phone: widget.user.phoneNumber,
      );
      if (lock != null && lock.campusId.isNotEmpty) {
        final campus = await CampusService().getCampusById(lock.campusId);
        if (campus != null) {
          await CampusService().updateUserCampus(
            userId: widget.user.uid,
            campus: campus,
          );
          await NotificationService().subscribeToCampus(campus.id, force: true);
          await DeepLinkService().clearPendingCampusInvite();
          return;
        }
      }

      // Priority 2: Deep link / Play Store referral invite campus
      final inviteId = widget.invitedCampusId?.trim() ?? '';
      if (inviteId.isNotEmpty) {
        _resolvedInviteId = inviteId;
        final campus = await CampusService().getCampusById(inviteId);
        if (campus != null) {
          await CampusService().updateUserCampus(
            userId: widget.user.uid,
            campus: campus,
          );
          await NotificationService().subscribeToCampus(campus.id, force: true);
          await DeepLinkService().clearPendingCampusInvite();
          return;
        }
        await DeepLinkService().clearPendingCampusInvite();
      }
    } catch (_) {}

    if (mounted) {
      setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Colors.deepPurple),
              const SizedBox(height: 14),
              Text(
                _resolvedInviteId != null
                    ? 'Joining invited campus…'
                    : 'Checking campus account…',
                style: const TextStyle(fontSize: 14, color: Colors.black54),
              ),
            ],
          ),
        ),
      );
    }
    return const CampusSelectionScreen();
  }
}