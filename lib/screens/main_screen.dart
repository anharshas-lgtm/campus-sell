import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/ad_model.dart';
import '../models/board_post_model.dart';
import '../models/confession_model.dart';
import '../services/deep_link_service.dart';
import '../services/department_service.dart';
import '../services/notification_service.dart';
import '../services/rating_service.dart';
import '../services/share_service.dart';
import '../services/user_service.dart';
import '../widgets/in_app_message_dialog.dart';
import 'ad_detail_screen.dart';
import 'board_post_detail_screen.dart';
import 'campus_board_screen.dart';
import 'confession_screen.dart';
import 'create_board_post_screen.dart';
import 'create_confession_screen.dart';
import 'home_screen.dart';
import 'post_ad_screen.dart';
import 'profile_screen.dart';

enum _PostComposerKind { ad, board, confession }

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  static const int tabBoard = 0;
  static const int tabMart = 1;
  static const int tabPost = 2;
  static const int tabConfession = 3;
  static const int tabProfile = 4;

  static final ValueNotifier<int> tabNotifier = ValueNotifier(0);

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final GlobalKey<NavigatorState> _boardNavKey = GlobalKey<NavigatorState>();
  int _currentIndex = 0;
  int _tabBeforePost = MainScreen.tabBoard;
  _PostComposerKind _activeComposer = _PostComposerKind.ad;
  String _composerCampusId = '';
  String _composerCampusName = '';
  int _boardComposerKey = 0;
  int _confessionComposerKey = 0;
  DateTime? _lastBackPressed;
  StreamSubscription<Map<String, dynamic>>? _notifSub;
  StreamSubscription<Map<String, dynamic>>? _linkSub;
  StreamSubscription<QuerySnapshot>? _appMsgSub;
  VoidCallback? _userDataListener;
  StreamSubscription<QuerySnapshot>? _confessionBadgeSub;
  StreamSubscription<QuerySnapshot>? _adBadgeSub;
  final Set<String> _shownMessageIds = {};
  bool _showingInAppDialog = false;

  // Bottom bar red notification indicator state for Mart (ads) & Confess tabs.
  // Board (index 0) is the landing tab so it does not show an unseen indicator.
  String _badgeCampusId = '';
  bool _hasUnseenConfessions = false;
  String _latestConfessionId = '';
  int _latestConfessionMs = 0;
  String _seenConfessionId = '';
  int _seenConfessionMs = 0;

  bool _hasUnseenAds = false;
  String _latestAdId = '';
  int _latestAdMs = 0;
  String _seenAdId = '';
  int _seenAdMs = 0;

  @override
  void initState() {
    super.initState();

    MainScreen.tabNotifier.addListener(_onTabChange);

    _notifSub =
        NotificationService().onNotificationTap.listen(_handleNotificationData);

    _linkSub =
        DeepLinkService().onContentLink.listen(_handleNotificationData);

    _initFeedUnseenListeners();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await NotificationService().requestPermissionIfNeeded();

      final pending = NotificationService().consumePendingTap();
      if (pending != null) {
        await _handleNotificationData(pending);
      }

      final pendingContentLink =
      DeepLinkService().consumePendingContentLink();

      if (pendingContentLink != null) {
        await _handleNotificationData(pendingContentLink);
      }

      unawaited(_syncUserDepartmentIfNeeded());

      await _maybeShowNewlyCreatedCampusInviteDialog();

      _listenInAppMessages();

      Future.delayed(const Duration(seconds: 4), () {
        if (mounted && !_showingInAppDialog) {
          RatingService.maybePromptForRating(context);
        }
      });
    });
  }

  @override
  void dispose() {
    _notifSub?.cancel();
    _linkSub?.cancel();
    _appMsgSub?.cancel();
    if (_userDataListener != null) {
      UserService().currentUserDataNotifier.removeListener(_userDataListener!);
    }
    _confessionBadgeSub?.cancel();
    _adBadgeSub?.cancel();

    MainScreen.tabNotifier.removeListener(_onTabChange);

    super.dispose();
  }

  // ── Newly Created Campus Invite Dialog ──────────────────────────────────

  Future<void> _maybeShowNewlyCreatedCampusInviteDialog() async {
    final campus =
    await DeepLinkService().consumePendingCreatedCampusInvite();

    if (campus == null || !mounted) return;

    await Future.delayed(const Duration(milliseconds: 350));

    if (!mounted) return;

    _showingInAppDialog = true;

    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Dismiss',
        barrierColor: Colors.black54,
        transitionDuration: const Duration(milliseconds: 320),
        pageBuilder: (ctx, _, __) => _CampusCreatedDialog(
          campusId: campus.id,
          campusName: campus.name,
          district: campus.district,
          state: campus.state,
          pincode: campus.pincode,
        ),
        transitionBuilder: (ctx, anim, _, child) {
          final scale = Tween<double>(begin: 0.88, end: 1).animate(
            CurvedAnimation(
              parent: anim,
              curve: Curves.easeOutBack,
            ),
          );

          return FadeTransition(
            opacity: CurvedAnimation(
              parent: anim,
              curve: Curves.easeOut,
            ),
            child: ScaleTransition(
              scale: scale,
              child: child,
            ),
          );
        },
      );
    } finally {
      _showingInAppDialog = false;
    }
  }

  // ── Department Sync ─────────────────────────────────────────────────────

  Future<void> _syncUserDepartmentIfNeeded() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      final d = await UserService().getCurrentUserDataOnce(user.uid);

      final cid = d?['campusId']?.toString().trim() ?? '';
      final dept = d?['department']?.toString().trim() ?? '';

      if (cid.isNotEmpty && dept.isNotEmpty) {
        await DepartmentService().ensureDepartmentSaved(
          campusId: cid,
          rawName: dept,
        );
      }
    } catch (_) {}
  }

  // ── In-App Messages ─────────────────────────────────────────────────────

  Future<void> _listenInAppMessages() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    String userCampusId = '';
    Set<String> dismissed = {};

    try {
      final ud = await UserService().getCurrentUserDataOnce(user.uid);

      userCampusId = ud?['campusId']?.toString().trim() ?? '';

      if (ud?['dismissedMessages'] is List) {
        dismissed = Set<String>.from(ud!['dismissedMessages']);
      }
    } catch (_) {}

    _appMsgSub = FirebaseFirestore.instance
        .collection('app_messages')
        .where('isActive', isEqualTo: true)
        .snapshots()
        .listen((snap) async {
      if (!mounted || _showingInAppDialog) return;

      for (final doc in snap.docs) {
        if (dismissed.contains(doc.id) ||
            _shownMessageIds.contains(doc.id)) {
          continue;
        }

        final d = doc.data();

        final targetCampus =
            d['campusId']?.toString().trim() ?? '';

        if (targetCampus.isNotEmpty &&
            targetCampus != userCampusId) {
          continue;
        }

        final title = d['title']?.toString().trim() ?? '';
        final body = d['body']?.toString().trim() ?? '';

        if (title.isEmpty && body.isEmpty) continue;

        final link =
        (d['link'] ?? d['url'] ?? d['updateUrl'])?.toString();

        final actionLabel = d['actionLabel']?.toString();
        final msgType = d['type']?.toString() ?? 'info';
        final dismissible = d['dismissible'] != false;

        _shownMessageIds.add(doc.id);
        _showingInAppDialog = true;

        await InAppMessageDialog.show(
          context,
          title: title,
          body: body,
          link: link,
          actionLabel: actionLabel,
          type: msgType,
          dismissible: dismissible,
          onDismiss: () {
            dismissed.add(doc.id);

            FirebaseFirestore.instance
                .collection('users')
                .doc(user.uid)
                .update({
              'dismissedMessages': FieldValue.arrayUnion([doc.id]),
            }).catchError((_) {});
          },
        );

        _showingInAppDialog = false;
        break;
      }
    }, onError: (_) {});
  }

  // ── Notification Handling ───────────────────────────────────────────────

  Future<void> _handleNotificationData(
      Map<String, dynamic> data) async {
    if (!mounted) return;

    final type = data['type']?.toString();
    final postId = data['postId']?.toString();
    final adId = data['adId']?.toString();
    final confessionId = data['confessionId']?.toString();

    if (type == 'confession' &&
        confessionId != null &&
        confessionId.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('confessions')
            .doc(confessionId)
            .get();

        if (!mounted) return;
        if (!doc.exists || (doc.data()?['isActive'] == false)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('This confession is no longer available.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
          return;
        }

        final confession = ConfessionModel.fromFirestore(doc);
        ConfessionScreen.openConfession(confession);
        Navigator.of(context).popUntil((route) => route.isFirst);
        _selectTab(MainScreen.tabConfession);
      } catch (_) {}

      return;
    }

    if (type == 'board_post' &&
        postId != null &&
        postId.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('board_posts')
            .doc(postId)
            .get();

        if (!doc.exists || !mounted) return;

        final post = BoardPostModel.fromFirestore(doc);

        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => BoardPostDetailScreen(post: post),
          ),
        );
      } catch (_) {}

      return;
    }

    if (adId != null && adId.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('ads')
            .doc(adId)
            .get();

        if (!doc.exists || !mounted) return;

        final ad = AdModel.fromFirestore(doc);

        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => AdDetailScreen(ad: ad),
          ),
        );
      } catch (_) {}

      return;
    }

    final link = (data['link'] ??
        data['url'] ??
        data['actionUrl'] ??
        data['updateUrl'])
        ?.toString()
        .trim();

    final title = data['title']?.toString().trim() ?? '';
    final body = data['body']?.toString().trim() ?? '';

    if ((link != null && link.isNotEmpty) ||
        title.isNotEmpty ||
        body.isNotEmpty) {
      await InAppMessageDialog.show(
        context,
        title: title.isNotEmpty ? title : 'Update & Link',
        body: body,
        link: link,
        actionLabel: data['actionLabel']?.toString(),
        type: type ??
            ((link != null && link.isNotEmpty) ? 'update' : 'info'),
      );
    }
  }

  // ── Unseen Feed Indicators (Confess & Mart Ads) ─────────────────────────

  String _seenKey(String uid, String campusId, String field) =>
      'nav_badge_${field}_${uid}_$campusId';

  void _initFeedUnseenListeners() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    void applyUserData(Map<String, dynamic>? d) {
      final cid = d?['campusId']?.toString().trim() ?? '';
      if (cid == _badgeCampusId) return;
      _badgeCampusId = cid;
      unawaited(_attachCampusFeedListeners(uid: user.uid, campusId: cid));
    }

    if (_userDataListener != null) {
      UserService().currentUserDataNotifier.removeListener(_userDataListener!);
    }
    _userDataListener = () {
      if (!mounted) return;
      applyUserData(UserService().currentUserDataNotifier.value);
    };
    UserService().currentUserDataNotifier.addListener(_userDataListener!);
    applyUserData(UserService().currentUserDataNotifier.value);
  }

  Future<void> _attachCampusFeedListeners({
    required String uid,
    required String campusId,
  }) async {
    await _confessionBadgeSub?.cancel();
    await _adBadgeSub?.cancel();
    _confessionBadgeSub = null;
    _adBadgeSub = null;

    if (!mounted) return;
    setState(() {
      _hasUnseenConfessions = false;
      _hasUnseenAds = false;
      _latestConfessionId = '';
      _latestConfessionMs = 0;
      _latestAdId = '';
      _latestAdMs = 0;
    });

    if (campusId.isEmpty) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      _seenConfessionId =
          prefs.getString(_seenKey(uid, campusId, 'conf_id')) ?? '';
      _seenConfessionMs =
          prefs.getInt(_seenKey(uid, campusId, 'conf_ms')) ?? 0;
      _seenAdId = prefs.getString(_seenKey(uid, campusId, 'ad_id')) ?? '';
      _seenAdMs = prefs.getInt(_seenKey(uid, campusId, 'ad_ms')) ?? 0;
    } catch (_) {
      _seenConfessionId = '';
      _seenConfessionMs = 0;
      _seenAdId = '';
      _seenAdMs = 0;
    }

    if (!mounted || _badgeCampusId != campusId) return;

    _confessionBadgeSub = FirebaseFirestore.instance
        .collection('confessions')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .limit(1)
        .snapshots()
        .listen((snap) {
      _handleLatestFeedDoc(
        snap: snap,
        authorField: 'uid',
        targetTab: MainScreen.tabConfession,
        currentUid: uid,
        seenId: () => _seenConfessionId,
        seenMs: () => _seenConfessionMs,
        applyState: (id, ms, unseen) {
          _latestConfessionId = id;
          _latestConfessionMs = ms;
          if (_hasUnseenConfessions != unseen && mounted) {
            setState(() => _hasUnseenConfessions = unseen);
          }
        },
      );
    }, onError: (_) {});

    _adBadgeSub = FirebaseFirestore.instance
        .collection('ads')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .limit(1)
        .snapshots()
        .listen((snap) {
      _handleLatestFeedDoc(
        snap: snap,
        authorField: 'postedBy',
        targetTab: MainScreen.tabMart,
        currentUid: uid,
        seenId: () => _seenAdId,
        seenMs: () => _seenAdMs,
        applyState: (id, ms, unseen) {
          _latestAdId = id;
          _latestAdMs = ms;
          if (_hasUnseenAds != unseen && mounted) {
            setState(() => _hasUnseenAds = unseen);
          }
        },
      );
    }, onError: (_) {});
  }

  void _handleLatestFeedDoc({
    required QuerySnapshot snap,
    required String authorField,
    required int targetTab,
    required String currentUid,
    required String Function() seenId,
    required int Function() seenMs,
    required void Function(String id, int ms, bool unseen) applyState,
  }) {
    if (!mounted) return;
    if (snap.docs.isEmpty) {
      applyState('', 0, false);
      return;
    }

    final doc = snap.docs.first;
    final data = doc.data() as Map<String, dynamic>? ?? const {};
    final ts = data['postedAt'];
    if (ts is! Timestamp) return;

    final id = doc.id;
    final ms = ts.millisecondsSinceEpoch;
    final authorUid = data[authorField]?.toString() ?? '';

    if (_currentIndex == targetTab || authorUid == currentUid) {
      applyState(id, ms, false);
      if (_currentIndex == targetTab) {
        unawaited(_persistTabSeen(targetTab, id, ms));
      }
      return;
    }

    final prevId = seenId();
    final prevMs = seenMs();
    final unseen = id != prevId && (prevMs == 0 || ms > prevMs);
    applyState(id, ms, unseen);
  }

  Future<void> _persistTabSeen(int tabIndex, String id, int ms) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || _badgeCampusId.isEmpty || id.isEmpty || ms <= 0) return;

    if (tabIndex == MainScreen.tabConfession) {
      if (_seenConfessionId == id && _seenConfessionMs >= ms) return;
      _seenConfessionId = id;
      _seenConfessionMs = ms;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            _seenKey(user.uid, _badgeCampusId, 'conf_id'), id);
        await prefs.setInt(
            _seenKey(user.uid, _badgeCampusId, 'conf_ms'), ms);
      } catch (_) {}
    } else if (tabIndex == MainScreen.tabMart) {
      if (_seenAdId == id && _seenAdMs >= ms) return;
      _seenAdId = id;
      _seenAdMs = ms;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            _seenKey(user.uid, _badgeCampusId, 'ad_id'), id);
        await prefs.setInt(_seenKey(user.uid, _badgeCampusId, 'ad_ms'), ms);
      } catch (_) {}
    }
  }

  void _markTabSeen(int tabIndex) {
    if (tabIndex == MainScreen.tabConfession) {
      if (_hasUnseenConfessions && mounted) {
        setState(() => _hasUnseenConfessions = false);
      }
      if (_latestConfessionId.isNotEmpty && _latestConfessionMs > 0) {
        unawaited(_persistTabSeen(
            MainScreen.tabConfession, _latestConfessionId, _latestConfessionMs));
      }
    } else if (tabIndex == MainScreen.tabMart) {
      if (_hasUnseenAds && mounted) {
        setState(() => _hasUnseenAds = false);
      }
      if (_latestAdId.isNotEmpty && _latestAdMs > 0) {
        unawaited(_persistTabSeen(
            MainScreen.tabMart, _latestAdId, _latestAdMs));
      }
    }
  }

  void _selectTab(int index) {
    if (index == MainScreen.tabBoard && _currentIndex == MainScreen.tabBoard) {
      _boardNavKey.currentState?.popUntil((route) => route.isFirst);
    }
    if (_currentIndex != index) {
      setState(() => _currentIndex = index);
    }
    MainScreen.tabNotifier.value = index;
    _markTabSeen(index);
  }

  // ── Tab Handling ────────────────────────────────────────────────────────

  void _onTabChange() {
    final next = MainScreen.tabNotifier.value;
    if (_currentIndex != next) {
      setState(() => _currentIndex = next);
    }
    _markTabSeen(next);
  }

  // ── Back Button ─────────────────────────────────────────────────────────

  void _exitComposerTab() {
    final target =
        _tabBeforePost == MainScreen.tabPost ? MainScreen.tabBoard : _tabBeforePost;
    _selectTab(target);
  }

  Future<bool> _onWillPop() async {
    final route = ModalRoute.of(context);

    if (route != null && !route.isCurrent) {
      return false;
    }

    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return false;
    }

    if (_currentIndex == MainScreen.tabBoard &&
        (_boardNavKey.currentState?.canPop() ?? false)) {
      await _boardNavKey.currentState!.maybePop();
      return false;
    }

    if (_currentIndex == MainScreen.tabPost) {
      _exitComposerTab();
      return false;
    }

    if (_currentIndex != 0) {
      setState(() => _currentIndex = 0);
      MainScreen.tabNotifier.value = 0;
      return false;
    }

    final now = DateTime.now();

    if (_lastBackPressed == null ||
        now.difference(_lastBackPressed!) >
            const Duration(seconds: 2)) {
      _lastBackPressed = now;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Press back again to exit'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ),
      );

      return false;
    }

    SystemNavigator.pop();
    return true;
  }

  // ── Post Choice Dialog ──────────────────────────────────────────────────

  Future<void> _showPostChoiceDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.only(
            bottom: 78,
            left: 24,
            right: 24,
          ),
          child: Material(
            color: Colors.white,
            elevation: 10,
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'What would you like to post?',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 12),

                  Row(
                    children: [
                      Expanded(
                        child: _PostOptionCard(
                          icon: Icons.storefront_outlined,
                          label: 'Post Ad',
                          color: Colors.deepPurple,
                          onTap: () {
                            Navigator.pop(ctx);

                            setState(() {
                              if (_currentIndex != MainScreen.tabPost) {
                                _tabBeforePost = _currentIndex;
                              }
                              _activeComposer = _PostComposerKind.ad;
                              _currentIndex = MainScreen.tabPost;
                            });

                            MainScreen.tabNotifier.value =
                                MainScreen.tabPost;
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _PostOptionCard(
                          icon: Icons.campaign_outlined,
                          label: 'Campus Board',
                          color: const Color(0xFF2E7D32),
                          onTap: () async {
                            Navigator.pop(ctx);
                            await _openBoardComposer();
                          },
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  SizedBox(
                    width: double.infinity,
                    child: _PostOptionCard(
                      icon: Icons.masks_outlined,
                      label: 'Post Anonymous Confession',
                      color: const Color(0xFF880E4F),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await _openConfessionComposer();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Open Confession Composer ────────────────────────────────────────────

  Future<void> _openConfessionComposer() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      final d = await UserService().getCurrentUserDataOnce(user.uid);

      final campusId = d?['campusId'] as String? ?? '';
      final campusName = d?['campus'] as String? ?? '';

      if (!mounted) return;

      if (campusId.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No campus found on your profile.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      setState(() {
        if (_currentIndex != MainScreen.tabPost) {
          _tabBeforePost = _currentIndex;
        }
        _composerCampusId = campusId;
        _composerCampusName = campusName;
        _confessionComposerKey++;
        _activeComposer = _PostComposerKind.confession;
        _currentIndex = MainScreen.tabPost;
      });
      MainScreen.tabNotifier.value = MainScreen.tabPost;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open confession composer: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  // ── Open Board Composer ─────────────────────────────────────────────────

  Future<void> _openBoardComposer() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      final d = await UserService().getCurrentUserDataOnce(user.uid);

      final campusId = d?['campusId'] as String? ?? '';

      if (!mounted) return;

      if (campusId.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No campus found on your profile.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      setState(() {
        if (_currentIndex != MainScreen.tabPost) {
          _tabBeforePost = _currentIndex;
        }
        _composerCampusId = campusId;
        _boardComposerKey++;
        _activeComposer = _PostComposerKind.board;
        _currentIndex = MainScreen.tabPost;
      });
      MainScreen.tabNotifier.value = MainScreen.tabPost;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open composer: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  // ── Main Screens ────────────────────────────────────────────────────────

  late final Widget _boardTab = Navigator(
    key: _boardNavKey,
    onGenerateRoute: (_) => MaterialPageRoute<void>(
      builder: (_) => const CampusBoardScreen(),
    ),
  );
  late final Widget _martTab = const HomeScreen();
  late final Widget _confessionTab = const ConfessionScreen();
  late final Widget _profileTab = const ProfileScreen();

  Widget _buildComposerTab() {
    switch (_activeComposer) {
      case _PostComposerKind.ad:
        return PostAdScreen(
          key: const ValueKey('composer-ad'),
          onBack: _exitComposerTab,
        );
      case _PostComposerKind.board:
        return CreateBoardPostScreen(
          key: ValueKey('composer-board-$_boardComposerKey'),
          campusId: _composerCampusId,
          onBack: _exitComposerTab,
          onPosted: () => _selectTab(MainScreen.tabBoard),
        );
      case _PostComposerKind.confession:
        return CreateConfessionScreen(
          key: ValueKey('composer-confession-$_confessionComposerKey'),
          campusId: _composerCampusId,
          campusName: _composerCampusName,
          onBack: _exitComposerTab,
          onPosted: () => _selectTab(MainScreen.tabConfession),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _onWillPop();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _currentIndex,
          children: [
            _boardTab,
            _martTab,
            _buildComposerTab(),
            _confessionTab,
            _profileTab,
          ],
        ),
        bottomNavigationBar: Container(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.08),
                blurRadius: 12,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: BottomNavigationBar(
            currentIndex: _currentIndex,
            onTap: (index) {
              if (index == 2) {
                _showPostChoiceDialog();
                return;
              }

              _selectTab(index);
            },
            backgroundColor: Colors.white,
            selectedItemColor: Colors.deepPurple,
            unselectedItemColor: Colors.grey.shade400,
            selectedLabelStyle: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
            type: BottomNavigationBarType.fixed,
            items: [
              const BottomNavigationBarItem(
                icon: Icon(Icons.campaign_outlined),
                activeIcon: Icon(Icons.campaign),
                label: 'Board',
              ),
              BottomNavigationBarItem(
                icon: _BadgedNavIcon(
                  icon: Icons.home_outlined,
                  showBadge: _hasUnseenAds,
                ),
                activeIcon: const Icon(Icons.home),
                label: 'Mart',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.add_circle_outline, size: 30),
                activeIcon: Icon(Icons.add_circle, size: 30),
                label: 'Post',
              ),
              BottomNavigationBarItem(
                icon: _BadgedNavIcon(
                  icon: Icons.masks_outlined,
                  showBadge: _hasUnseenConfessions,
                ),
                activeIcon: const Icon(Icons.masks),
                label: 'Confess',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.person_outline),
                activeIcon: Icon(Icons.person),
                label: 'Profile',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Campus Created Dialog
// ═══════════════════════════════════════════════════════════════════════════

class _CampusCreatedDialog extends StatelessWidget {
  final String campusId;
  final String campusName;
  final String district;
  final String state;
  final String pincode;

  const _CampusCreatedDialog({
    required this.campusId,
    required this.campusName,
    required this.district,
    required this.state,
    required this.pincode,
  });

  @override
  Widget build(BuildContext context) {
    final location =
    [district, state, pincode].where((e) => e.isNotEmpty).join(' • ');

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: 28,
        vertical: 24,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: Colors.deepPurple.withOpacity(0.25),
                blurRadius: 30,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Header ──────────────────────────────────────────────

                Container(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Colors.deepPurple.shade400,
                        Colors.deepPurple.shade700,
                      ],
                    ),
                  ),
                  child: Column(
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: InkWell(
                          onTap: () => Navigator.pop(context),
                          borderRadius: BorderRadius.circular(20),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: Colors.white.withOpacity(0.8),
                            ),
                          ),
                        ),
                      ),

                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withOpacity(0.18),
                        ),
                        child: Container(
                          width: 62,
                          height: 62,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white,
                          ),
                          child: const Icon(
                            Icons.check_rounded,
                            size: 38,
                            color: Color(0xFF2E7D32),
                          ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      const Text(
                        'Campus Created!',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: -0.3,
                        ),
                      ),

                      const SizedBox(height: 4),

                      Text(
                        'Your campus is ready to go',
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withOpacity(0.85),
                        ),
                      ),
                    ],
                  ),
                ),

                // ── Body ────────────────────────────────────────────────

                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Campus card

                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.deepPurple.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.deepPurple.withOpacity(0.15),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.deepPurple.withOpacity(0.12),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.school_rounded,
                                size: 22,
                                color: Colors.deepPurple,
                              ),
                            ),

                            const SizedBox(width: 12),

                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    campusName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF2D1B69),
                                      height: 1.25,
                                    ),
                                  ),

                                  if (location.isNotEmpty) ...[
                                    const SizedBox(height: 4),

                                    Row(
                                      crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                      children: [
                                        Padding(
                                          padding:
                                          const EdgeInsets.only(top: 1),
                                          child: Icon(
                                            Icons.location_on_outlined,
                                            size: 13,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),

                                        const SizedBox(width: 3),

                                        Expanded(
                                          child: Text(
                                            location,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Colors.grey.shade600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 10),

                      // Unverified note

                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.orange.shade200,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.verified_user_outlined,
                              size: 16,
                              color: Colors.orange.shade800,
                            ),

                            const SizedBox(width: 8),

                            Expanded(
                              child: Text(
                                "Unverified badge until a Students' Union or authorized representative verifies Campus.",
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.orange.shade900,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 20),

                      // Invite copy


                      // Primary action

                      SizedBox(
                        height: 50,
                        child: ElevatedButton.icon(
                          onPressed: () => ShareService.shareCampusInvite(
                            campusId: campusId,
                            campusName: campusName,
                            district: district,
                            state: state,
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.deepPurple,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(
                            Icons.share_rounded,
                            size: 18,
                          ),
                          label: const Text(
                            'Invite to Campus',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 2),

                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.grey.shade600,
                        ),
                        child: const Text('Maybe Later'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Post Option Card
// ═══════════════════════════════════════════════════════════════════════════

class _PostOptionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _PostOptionCard({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(
          vertical: 14,
          horizontal: 10,
        ),
        decoration: BoxDecoration(
          color: color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: color.withOpacity(0.25),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 28, color: color),

            const SizedBox(height: 6),

            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),

            const SizedBox(height: 2),


          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Bottom Nav Icon with Unseen Red Dot Indicator
// ═══════════════════════════════════════════════════════════════════════════

class _BadgedNavIcon extends StatelessWidget {
  final IconData icon;
  final bool showBadge;

  const _BadgedNavIcon({
    required this.icon,
    required this.showBadge,
  });

  @override
  Widget build(BuildContext context) {
    if (!showBadge) return Icon(icon);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        Positioned(
          right: -4,
          top: -2,
          child: Container(
            width: 9.5,
            height: 9.5,
            decoration: BoxDecoration(
              color: Colors.red.shade600,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}