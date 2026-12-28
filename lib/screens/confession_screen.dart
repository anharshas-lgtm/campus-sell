import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/confession_model.dart';
import '../services/admin_service.dart';
import '../services/admob_service.dart';
import '../services/confession_service.dart';
import '../services/share_service.dart';
import '../services/user_service.dart';
import '../widgets/confession_comments_bottom_sheet.dart';

// Soft light background used for the whole screen
const Color _kScreenBg = Color(0xFFF7F5FF);
const Color _kInk = Color(0xFF2D1B69);

// Bright, colourful gradient palettes for the Reels-style confession tiles
const List<List<Color>> _kTileGradients = [
  [Color(0xFF8E2DE2), Color(0xFFE0409A)], // violet → pink
  [Color(0xFF0093E9), Color(0xFF6C5CE7)], // blue → indigo
  [Color(0xFF00A88F), Color(0xFF2D9CDB)], // teal → blue
  [Color(0xFFFF512F), Color(0xFFDD2476)], // orange → magenta
  [Color(0xFF7F53AC), Color(0xFF647DEE)], // purple → periwinkle
  [Color(0xFFFF7A18), Color(0xFFE8346E)], // orange → rose
  [Color(0xFF11A579), Color(0xFF1E88E5)], // green → blue
  [Color(0xFFEC407A), Color(0xFF7E57C2)], // pink → purple
];

List<Color> _tileGradient(String id) =>
    _kTileGradients[id.hashCode.abs() % _kTileGradients.length];

// Typography for the confession text. Change the font in ONE place here.
// To use a custom font with the google_fonts package, replace `TextStyle(`
// with e.g. `GoogleFonts.poppins(` (same named arguments work).
TextStyle _confessionTextStyle(double size) => TextStyle(
  fontSize: size,
  height: 1.5,
  letterSpacing: 0.2,
  fontWeight: FontWeight.w600,
  color: Colors.white,
  shadows: const [
    Shadow(
      color: Color(0x2E000000),
      blurRadius: 8,
      offset: Offset(0, 2),
    ),
  ],
);

const _kTermsText = '''
Welcome to CampuSova Campus Confessions.

Before entering, please agree to these community rules:

1. Protect Privacy — Never share personal details, phone numbers, or information that identifies someone.
2. Respect Everyone — Hate speech, harassment, bullying, sexual harassment, and threats are strictly prohibited.
3. No Spam — Advertisements and repetitive or irrelevant posts are not allowed.
4. Report & Moderation — Anyone can report inappropriate confessions or comments. Admins may review and remove violating content, though removal may take time.
5. User-Generated Content — Confessions are submitted by users. Despite moderation, offensive or inappropriate content may occasionally appear. CampuSova does not endorse user-submitted content.
6. Anonymity Limitation — Posts are displayed anonymously, and identifying the original poster may not be possible. Reports can help with content removal but may not lead to identifying the person responsible.
7. Agreement — By using this feature, you acknowledge these limitations and agree to follow the community guidelines.
''';

class ConfessionScreen extends StatefulWidget {
  const ConfessionScreen({super.key});

  /// Holds a confession clicked from a push notification so the reels feed
  /// opens directly to that post.
  static final ValueNotifier<ConfessionModel?> pendingTargetNotifier =
      ValueNotifier<ConfessionModel?>(null);

  static void openConfession(ConfessionModel confession) {
    pendingTargetNotifier.value = confession;
  }

  @override
  State<ConfessionScreen> createState() => _ConfessionScreenState();
}

class _ConfessionScreenState extends State<ConfessionScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final _service = ConfessionService();
  final _pageController = PageController();
  String? _campusId;
  String _campusName = '';
  bool _isAdmin = false;
  bool _loading = true;
  bool _termsAccepted = false;
  bool _savingTerms = false;
  VoidCallback? _userDataListener;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    if (_userDataListener != null) {
      UserService().currentUserDataNotifier.removeListener(_userDataListener!);
      UserService()
          .hasResolvedInitialSnapshot
          .removeListener(_userDataListener!);
    }
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (UserService().boundUid != user.uid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        UserService().bindCurrentUser(user.uid);
      });
    }

    Future<void> apply(Map<String, dynamic>? d) async {
      final resolved =
          UserService().hasResolvedInitialSnapshot.value || d != null;
      if (!resolved) return;
      final campusId = d?['campusId']?.toString().trim() ?? '';
      final campusName = d?['campus']?.toString().trim() ?? 'Your Campus';
      final accepted = d?['confessionTermsAccepted'] == true;
      await AdminService.loadAdmins();
      final isAdmin = AdminService.isAdmin(user.uid);
      if (!mounted) return;
      setState(() {
        _campusId = campusId.isEmpty ? null : campusId;
        _campusName = campusName;
        _termsAccepted = accepted;
        _isAdmin = isAdmin;
        _loading = false;
      });
    }

    _userDataListener = () {
      unawaited(apply(UserService().currentUserDataNotifier.value));
    };
    UserService().currentUserDataNotifier.addListener(_userDataListener!);
    UserService().hasResolvedInitialSnapshot.addListener(_userDataListener!);
    await apply(UserService().currentUserDataNotifier.value);
  }

  Future<void> _acceptTerms() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    setState(() => _savingTerms = true);
    try {
      await _service.acceptTerms(uid);
      if (mounted) setState(() => _termsAccepted = true);
    } finally {
      if (mounted) setState(() => _savingTerms = false);
    }
  }

  Future<void> _report(ConfessionModel c) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    const reasons = [
      'Offensive / Hateful',
      'Sexual Harassment',
      'Threat / Violence',
      'Spam',
      'Privacy Violation',
      'Other',
    ];
    String? selected;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, ss) => SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
              20, 12, 20, 24 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.black12,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Report Confession',
                  style: TextStyle(
                      fontSize: 17, fontWeight: FontWeight.bold, color: _kInk)),
              const SizedBox(height: 14),
              ...reasons.map((r) => GestureDetector(
                onTap: () => ss(() => selected = r),
                child: Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: selected == r
                        ? const Color(0xFFF0EDFF)
                        : const Color(0xFFF8F8F8),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: selected == r
                            ? Colors.deepPurple
                            : Colors.transparent),
                  ),
                  child: Text(r,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected == r
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected == r
                            ? Colors.deepPurple
                            : Colors.black87,
                      )),
                ),
              )),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton(
                  onPressed: selected == null
                      ? null
                      : () async {
                    Navigator.pop(ctx);
                    await _service.reportConfession(
                      confessionId: c.id,
                      reportedBy: user.uid,
                      reason: selected!,
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Reported. Thank you.'),
                            behavior: SnackBarBehavior.floating),
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    disabledBackgroundColor: Colors.deepPurple.withOpacity(0.25),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Submit Report',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    // No AppBar or progress bar: endless vertical reels feed.
    return Scaffold(
      backgroundColor: _kScreenBg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: SafeArea(
          bottom: false,
          child: _loading
              ? const Center(
              child: CircularProgressIndicator(color: Colors.deepPurple))
              : _campusId == null
              ? const Center(
            child: Text(
              'No campus found on your profile.',
              style: TextStyle(color: Colors.black54),
            ),
          )
              : !_termsAccepted
              ? _buildTermsConsentView()
              : _ConfessionReelsView(
            campusId: _campusId!,
            campusName: _campusName,
            isAdmin: _isAdmin,
            service: _service,
            pageController: _pageController,
            onReport: _report,
          ),
        ),
      ),
    );
  }

  Widget _buildTermsConsentView() {
    return Container(
      color: _kScreenBg,
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      child: Center(
        child: SingleChildScrollView(
          child: Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.deepPurple.withOpacity(0.12)),
              boxShadow: [
                BoxShadow(
                  color: Colors.deepPurple.withOpacity(0.10),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [Color(0xFF8E2DE2), Color(0xFFE0409A)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: const Center(
                    child: Icon(Icons.visibility_off_rounded,
                        color: Colors.white, size: 30),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Community Terms & Safety',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: _kInk,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  _kTermsText,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: Colors.black87,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton.icon(
                    onPressed: _savingTerms ? null : _acceptTerms,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: _savingTerms
                        ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                        : const Icon(Icons.check_circle_outline),
                    label: const Text(
                      'I Agree & Continue',
                      style:
                      TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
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

// ── Reels feed: endless vertical PageView with a native ad every few pages ────

/// One page of the feed. Pages are appended once and never change afterwards,
/// so an ad that finishes loading late can never shift what the user is
/// looking at.
class _ReelItem {
  /// Virtual confession index; the real confession is list[postIndex % length].
  /// For an ad page this is the confession shown instead if the ad is gone.
  final int postIndex;

  /// Non-null for an ad page: the slot of its ad in [_placedAds].
  final int? adSlot;

  const _ReelItem.post(this.postIndex) : adSlot = null;
  const _ReelItem.ad(this.adSlot, this.postIndex);
}

/// A native ad that has finished loading but is not part of the feed yet.
class _PooledAd {
  final NativeAd ad;
  final DateTime loadedAt;
  const _PooledAd(this.ad, this.loadedAt);
}

class _ConfessionReelsView extends StatefulWidget {
  final String campusId;
  final String campusName;
  final bool isAdmin;
  final ConfessionService service;
  final PageController pageController;
  final void Function(ConfessionModel) onReport;

  const _ConfessionReelsView({
    required this.campusId,
    required this.campusName,
    required this.isAdmin,
    required this.service,
    required this.pageController,
    required this.onReport,
  });

  @override
  State<_ConfessionReelsView> createState() => _ConfessionReelsViewState();
}

class _ConfessionReelsViewState extends State<_ConfessionReelsView> {
  // One ad after this many confession pages. It counts pages scrolled, not
  // unique confessions, so ads keep coming while a small feed loops.
  static const int _postsPerAd = 3;
  // Ads kept loaded (or loading) ahead of the user.
  static const int _adPoolSize = 2;
  // Ads further than this many pages behind the user are disposed.
  static const int _keepPagesBehind = 12;
  // Native ads expire after about an hour; never show one older than this.
  static const Duration _adMaxAge = Duration(minutes: 50);

  // Created once (not in build) so ad loads and profile updates don't
  // resubscribe the feed and flash the loading spinner.
  late Stream<List<ConfessionModel>> _stream;
  List<ConfessionModel> _latestList = const [];
  ConfessionModel? _retainedTarget;
  bool _pendingJumpScheduled = false;

  // ── Feed layout (append-only) ─────────────────────────────────────────────
  final List<_ReelItem> _items = [];
  final List<int> _adPageBySlot = []; // ad slot -> index in _items
  int _nextPostIndex = 0;
  int _postsSinceAd = 0;
  int _firstLiveSlot = 0; // ad slots below this have been disposed
  int _currentPage = 0;

  // ── Native ads ────────────────────────────────────────────────────────────
  final List<_PooledAd> _readyAds = []; // loaded, not in the feed yet
  final Map<int, NativeAd> _placedAds = {}; // ad slot -> ad shown in the feed
  int _adsLoading = 0;
  int _adFailures = 0; // consecutive failures, reset on success
  DateTime? _adRetryAt;
  int _adGeneration = 0; // bumped to invalidate in-flight requests

  @override
  void initState() {
    super.initState();
    _stream = widget.service.fetchConfessions(widget.campusId);
    ConfessionScreen.pendingTargetNotifier.addListener(_onPendingTargetChanged);
  }

  void _onPendingTargetChanged() {
    if (!mounted) return;
    setState(() {});
    _schedulePendingJump(_latestList);
  }

  @override
  void didUpdateWidget(covariant _ConfessionReelsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.campusId != widget.campusId) {
      _resetFeed();
      _stream = widget.service.fetchConfessions(widget.campusId);
      // Start the new campus's feed from its first page.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.pageController.hasClients) {
          widget.pageController.jumpToPage(0);
        }
      });
    }
  }

  @override
  void dispose() {
    ConfessionScreen.pendingTargetNotifier
        .removeListener(_onPendingTargetChanged);
    _adGeneration++;
    for (final ad in _placedAds.values) {
      ad.dispose();
    }
    for (final pooled in _readyAds) {
      pooled.ad.dispose();
    }
    _placedAds.clear();
    _readyAds.clear();
    super.dispose();
  }

  // ── Feed layout ───────────────────────────────────────────────────────────

  /// Makes sure page [index] exists. Pages are only ever appended, and the
  /// "ad or confession?" decision is made once, when a page is first needed:
  /// after [_postsPerAd] confession pages an ad is inserted as soon as one is
  /// loaded. If none is ready yet, confessions continue and the ad takes the
  /// first page after it arrives.
  void _ensureItems(int index, int confessionCount) {
    while (_items.length <= index) {
      final ad = _postsSinceAd >= _postsPerAd ? _claimReadyAd() : null;
      if (ad != null) {
        final slot = _adPageBySlot.length;
        _adPageBySlot.add(_items.length);
        _placedAds[slot] = ad;
        // If this ad is disposed later (user scrolled far back), the page falls
        // back to a confession about half a loop away from its neighbours.
        final step = confessionCount > 1 ? confessionCount ~/ 2 : 1;
        _items.add(_ReelItem.ad(slot, _nextPostIndex - 1 + step));
        _postsSinceAd = 0;
        _scheduleAdTopUp();
      } else {
        _items.add(_ReelItem.post(_nextPostIndex++));
        _postsSinceAd++;
      }
    }
  }

  void _onPageChanged(int page) {
    _currentPage = page;
    _topUpAdPool();
    _retireOldAds();
  }

  /// Forgets the whole feed (used when the campus changes).
  void _resetFeed() {
    _adGeneration++; // in-flight ad requests belong to the old feed
    _retainedTarget = null;
    _items.clear();
    _adPageBySlot.clear();
    _nextPostIndex = 0;
    _postsSinceAd = 0;
    _firstLiveSlot = 0;
    _currentPage = 0;
    _adsLoading = 0;
    _adFailures = 0;
    _adRetryAt = null;
    _disposeAfterFrame([
      ..._placedAds.values,
      for (final pooled in _readyAds) pooled.ad,
    ]);
    _placedAds.clear();
    _readyAds.clear();
  }

  // ── Native ads ────────────────────────────────────────────────────────────

  void _scheduleAdTopUp() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _topUpAdPool();
    });
  }

  /// Starts loading ads until [_adPoolSize] are loaded or loading. Every ad
  /// page gets its own freshly loaded ad.
  void _topUpAdPool() {
    if (!AdMobService.isSupported || !mounted) return;
    final retryAt = _adRetryAt;
    if (retryAt != null && DateTime.now().isBefore(retryAt)) return;
    while (_readyAds.length + _adsLoading < _adPoolSize) {
      _requestAd();
    }
  }

  void _requestAd() {
    _adsLoading++;
    final generation = _adGeneration;

    late final NativeAd ad;
    ad = NativeAd(
      adUnitId: AdMobService.confessionReelNativeAdUnitId,
      request: const AdRequest(),
      // Google's built-in layout: no custom Kotlin or XML needed.
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.medium,
        mainBackgroundColor: Colors.white,
        cornerRadius: 12,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: Colors.white,
          backgroundColor: Colors.deepPurple,
          style: NativeTemplateFontStyle.bold,
          size: 16,
        ),
        primaryTextStyle: NativeTemplateTextStyle(
          textColor: _kInk,
          style: NativeTemplateFontStyle.bold,
          size: 16,
        ),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: Colors.black87,
          size: 14,
        ),
        tertiaryTextStyle: NativeTemplateTextStyle(
          textColor: Colors.black54,
          size: 13,
        ),
      ),
      nativeAdOptions: NativeAdOptions(
        adChoicesPlacement: AdChoicesPlacement.topRightCorner,
        videoOptions: VideoOptions(
          startMuted: true,
          customControlsRequested: false,
        ),
      ),
      listener: NativeAdListener(
        onAdLoaded: (_) {
          // The screen is gone, or the feed was reset while this was loading.
          if (!mounted || generation != _adGeneration) {
            ad.dispose();
            return;
          }
          _adsLoading--;
          _adFailures = 0;
          _adRetryAt = null;
          // No setState needed: the ad joins the feed when the next page is
          // created (see _ensureItems).
          _readyAds.add(_PooledAd(ad, DateTime.now()));
        },
        onAdFailedToLoad: (failed, error) {
          failed.dispose();
          debugPrint(
            'Confession reel native ad failed to load: '
                '${error.code} ${error.message}',
          );
          if (!mounted || generation != _adGeneration) return;
          _adsLoading--;
          _adFailures++;
          // Back off before the next attempt: 30s, 1m, 2m, 4m, then every 5m.
          const backoffSeconds = [30, 60, 120, 240, 300];
          final step = _adFailures > backoffSeconds.length
              ? backoffSeconds.length - 1
              : _adFailures - 1;
          _adRetryAt =
              DateTime.now().add(Duration(seconds: backoffSeconds[step]));
        },
      ),
    );
    ad.load();
  }

  /// Takes the oldest fresh ad out of the pool, discarding any that waited
  /// long enough to be close to expiring.
  NativeAd? _claimReadyAd() {
    final now = DateTime.now();
    while (_readyAds.isNotEmpty) {
      final pooled = _readyAds.removeAt(0);
      if (now.difference(pooled.loadedAt) <= _adMaxAge) return pooled.ad;
      pooled.ad.dispose(); // never shown, so it is safe to dispose right away
    }
    return null;
  }

  /// Disposes ads that are far behind the user. If the user ever scrolls back
  /// that far, those pages show a confession instead.
  void _retireOldAds() {
    final cutoff = _currentPage - _keepPagesBehind;
    while (_firstLiveSlot < _adPageBySlot.length &&
        _adPageBySlot[_firstLiveSlot] < cutoff) {
      final ad = _placedAds.remove(_firstLiveSlot);
      _firstLiveSlot++;
      if (ad != null) _disposeAfterFrame([ad]);
    }
  }

  /// Disposes after the next frame, once any AdWidget showing the ad has been
  /// unmounted.
  void _disposeAfterFrame(List<NativeAd> ads) {
    if (ads.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final ad in ads) {
        ad.dispose();
      }
    });
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  Widget _buildEmpty() {
    return Container(
      color: _kScreenBg,
      width: double.infinity,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: [Color(0xFF8E2DE2), Color(0xFFE0409A)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: const Icon(Icons.edit_note_rounded,
                size: 44, color: Colors.white),
          ),
          const SizedBox(height: 18),
          const Text(
            'No confessions yet',
            style: TextStyle(
                fontSize: 18, color: _kInk, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          const Text(
            'Be the first to confess anonymously!',
            style: TextStyle(fontSize: 13.5, color: Colors.black54),
          ),
        ],
      ),
    );
  }

  Widget _buildTile(int page, ConfessionModel c) {
    return _ConfessionReelTile(
      key: ValueKey('confession_${page}_${c.id}'),
      confession: c,
      campusName: widget.campusName,
      isAdmin: widget.isAdmin,
      service: widget.service,
      onReport: () => widget.onReport(c),
    );
  }

  void _schedulePendingJump(List<ConfessionModel> list) {
    final target = ConfessionScreen.pendingTargetNotifier.value;
    if (target == null || list.isEmpty || _pendingJumpScheduled) return;
    final targetIndex = list.indexWhere((c) => c.id == target.id);
    if (targetIndex == -1) return;

    _pendingJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingJumpScheduled = false;
      if (!mounted) return;
      final activeTarget = ConfessionScreen.pendingTargetNotifier.value;
      if (activeTarget == null || activeTarget.id != target.id) return;
      if (!widget.pageController.hasClients) {
        // Retry once after PageView attaches.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _schedulePendingJump(_latestList);
        });
        return;
      }

      final count = list.length;
      if (count <= 1) {
        widget.pageController.jumpToPage(0);
        ConfessionScreen.pendingTargetNotifier.value = null;
        return;
      }

      final start = _currentPage == 0 ? 0 : _currentPage;
      final maxPage = start + count * 2 + 12;
      int? targetPage;
      for (int p = start; p <= maxPage; p++) {
        _ensureItems(p, count);
        final item = _items[p];
        if (item.adSlot == null && (item.postIndex % count) == targetIndex) {
          targetPage = p;
          break;
        }
      }
      if (targetPage != null) {
        _currentPage = targetPage;
        widget.pageController.jumpToPage(targetPage);
        ConfessionScreen.pendingTargetNotifier.value = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ConfessionModel>>(
      stream: _stream,
      builder: (ctx, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(
              child: CircularProgressIndicator(color: Colors.deepPurple));
        }
        final streamList = snap.data ?? [];
        final pending = ConfessionScreen.pendingTargetNotifier.value;
        if (pending != null && pending.campusId == widget.campusId) {
          _retainedTarget = pending;
        } else if (_retainedTarget != null &&
            (_retainedTarget!.campusId != widget.campusId ||
                streamList.any((c) => c.id == _retainedTarget!.id))) {
          _retainedTarget = null;
        }
        final fallback = _retainedTarget;
        final list = (fallback != null &&
                !streamList.any((c) => c.id == fallback.id))
            ? [...streamList, fallback]
            : streamList;
        _latestList = list;
        if (list.isEmpty) return _buildEmpty();

        _schedulePendingJump(list);

        final count = list.length;
        // A single confession is shown once instead of looping.
        final endless = count > 1;
        if (endless) _scheduleAdTopUp();

        // Endless vertical reels: scrolling down keeps cycling through the
        // confessions, with an ad after every few pages (see _ensureItems).
        return PageView.builder(
          controller: widget.pageController,
          scrollDirection: Axis.vertical,
          itemCount: endless ? null : count,
          onPageChanged: _onPageChanged,
          itemBuilder: (ctx, i) {
            if (!endless) return _buildTile(i, list[i]);

            _ensureItems(i, count);
            final item = _items[i];
            final slot = item.adSlot;
            final ad = slot == null ? null : _placedAds[slot];
            if (ad != null) {
              return _ConfessionReelAdSlide(
                key: ValueKey('confession_ad_${i}_$slot'),
                ad: ad,
              );
            }
            return _buildTile(i, list[item.postIndex % count]);
          },
        );
      },
    );
  }
}

class _ConfessionReelAdSlide extends StatelessWidget {
  final NativeAd ad;

  const _ConfessionReelAdSlide({super.key, required this.ad});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: Colors.deepPurple.withOpacity(0.12),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Stack(
          children: [
            // Sponsored label — aligned with the Anonymous label
            // on confession cards.
            Positioned(
              top: 22,
              left: 24,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3CD),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: const Color(0xFFE0A800),
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.campaign_rounded,
                      size: 15,
                      color: Color(0xFF6B4E00),
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Sponsored',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF6B4E00),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Native ad is placed below the Sponsored label.
            // Side padding is kept small on purpose: on a 360dp-wide phone the
            // card is 332dp wide, and the medium template wants at least 320dp.
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.only(
                  top: 65,
                  left: 4,
                  right: 4,
                  bottom: 12,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 320,
                      minHeight: 320,
                      maxWidth: 400,
                      maxHeight: 400,
                    ),
                    child: AdWidget(ad: ad),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Single Reels Confession Tile ──────────────────────────────────────────────
class _ConfessionReelTile extends StatefulWidget {
  final ConfessionModel confession;
  final String campusName;
  final bool isAdmin;
  final ConfessionService service;
  final VoidCallback onReport;

  const _ConfessionReelTile({
    super.key,
    required this.confession,
    required this.campusName,
    required this.isAdmin,
    required this.service,
    required this.onReport,
  });

  @override
  State<_ConfessionReelTile> createState() => _ConfessionReelTileState();
}

class _ConfessionReelTileState extends State<_ConfessionReelTile> {
  final _repaintKey = GlobalKey();
  bool _showTranslation = false;
  bool _capturing = false;

  Future<void> _shareAsImage() async {
    if (_capturing) return;
    setState(() => _capturing = true);
    try {
      // Wait for a frame so the card re-renders in "capture" mode
      // (square corners, full-width text) before taking the image.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final boundary = _repaintKey.currentContext?.findRenderObject()
      as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;

      final dir = await getTemporaryDirectory();
      final file = File(
        '${dir.path}/confession_${widget.confession.id}.png',
      );
      await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);

      await Share.shareXFiles(
        [XFile(file.path)],
        text:
        'Anonymous confession on CampuSova (${widget.campusName})\n📲 Download app: ${ShareService.playStoreUrl}',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not share confession: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text('Delete confession?',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        content: const Text('You Have admin authorizatoin so you can delete any post.This will remove the post for everyone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete',
                style: TextStyle(
                    color: Colors.red.shade600, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.service.deleteConfession(widget.confession.id);
    }
  }

  double _fontSizeFor(String text) {
    final n = text.length;
    if (n <= 80) return 28;
    if (n <= 180) return 24;
    if (n <= 320) return 20;
    return 17;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.confession;
    final colors = _tileGradient(c.id);
    final hasTranslation =
        c.translatedText != null && c.translatedText!.trim().isNotEmpty;
    final displayText =
    _showTranslation && hasTranslation ? c.translatedText! : c.text;
    final timeStr = _formatTime(c.postedAt);
    final radius = _capturing ? 0.0 : 28.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
      child: Stack(
        children: [
          // ── Card (this is what gets captured when sharing) ────────────────
          Positioned.fill(
            child: RepaintBoundary(
              key: _repaintKey,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: colors,
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(radius),
                  boxShadow: _capturing
                      ? const []
                      : [
                    BoxShadow(
                      color: colors.last.withOpacity(0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: Stack(
                    children: [
                      // Decorative soft bubbles
                      const Positioned(
                        top: -50,
                        right: -40,
                        child: _Bubble(size: 190, opacity: 0.13),
                      ),
                      const Positioned(
                        top: 170,
                        left: -36,
                        child: _Bubble(size: 96, opacity: 0.09),
                      ),
                      const Positioned(
                        bottom: -80,
                        left: -50,
                        child: _Bubble(size: 240, opacity: 0.10),
                      ),

                      // Content
                      Positioned.fill(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Top row: Anonymous pill + time
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 11, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: Colors.white.withOpacity(0.35),
                                      ),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.person_outline_rounded,
                                            size: 15, color: Colors.white),
                                        SizedBox(width: 5),
                                        Text(
                                          'Anonymous',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    timeStr,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white.withOpacity(0.85),
                                    ),
                                  ),
                                ],
                              ),
                              if (widget.campusName.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.school_outlined,
                                        size: 13,
                                        color: Colors.white.withOpacity(0.8)),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        widget.campusName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Colors.white.withOpacity(0.8),
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],

                              // Centered confession quote text
                              Expanded(
                                child: Padding(
                                  // keep text clear of the side rail
                                  padding: EdgeInsets.only(
                                      right: _capturing ? 0 : 54),
                                  child: Center(
                                    child: SingleChildScrollView(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            displayText,
                                            style: _confessionTextStyle(
                                                _fontSizeFor(displayText)),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // ── Right-side Reels-style action rail ────────────────────────────
          Positioned(
            right: 10,
            top: 14,
            bottom: 14,
            width: 58,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Anonymous comments
                  _ReelActionButton(
                    icon: Icons.chat_bubble_outline_rounded,
                    label: '${c.commentsCount}',
                    onTap: () => ConfessionCommentsBottomSheet.show(
                      context,
                      confessionId: c.id,
                      campusId: c.campusId,
                      isAdmin: widget.isAdmin,
                    ),
                  ),

                  // Translate (only when a translation exists)
                  if (hasTranslation) ...[
                    const SizedBox(height: 16),
                    _ReelActionButton(
                      icon: Icons.translate_rounded,
                      label: _showTranslation ? 'Original' : 'English',
                      active: _showTranslation,
                      accent: colors.first,
                      onTap: () => setState(
                              () => _showTranslation = !_showTranslation),
                    ),
                  ],
                  const SizedBox(height: 16),

                  // Share as image
                  _ReelActionButton(
                    icon: Icons.share_rounded,
                    label: 'Share',
                    loading: _capturing,
                    onTap: _shareAsImage,
                  ),
                  const SizedBox(height: 16),

                  // Report
                  _ReelActionButton(
                    icon: Icons.flag_outlined,
                    label: 'Report',
                    onTap: widget.onReport,
                  ),

                  if (widget.isAdmin) ...[
                    const SizedBox(height: 16),
                    _ReelActionButton(
                      icon: Icons.delete_outline_rounded,
                      label: 'Delete',
                      active: true,
                      accent: Colors.red.shade600,
                      onTap: _confirmDelete,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dt.day}/${dt.month}/${dt.year}';
  }
}

// ── Decorative translucent circle ─────────────────────────────────────────────
class _Bubble extends StatelessWidget {
  final double size;
  final double opacity;

  const _Bubble({required this.size, required this.opacity});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withOpacity(opacity),
      ),
    );
  }
}

// ── Side rail button ──────────────────────────────────────────────────────────
class _ReelActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active; // filled white circle with coloured icon
  final bool loading;
  final Color accent; // icon colour when [active]

  const _ReelActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.loading = false,
    this.accent = Colors.deepPurple,
  });

  @override
  Widget build(BuildContext context) {
    final bg = active ? Colors.white : Colors.white.withOpacity(0.22);
    final fg = active ? accent : Colors.white;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: loading ? null : onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: bg,
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withOpacity(active ? 0 : 0.35),
              ),
            ),
            child: Center(
              child: loading
                  ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: fg,
                ),
              )
                  : Icon(icon, color: fg, size: 22),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 10.5,
              color: Colors.white,
              fontWeight: FontWeight.w600,
              shadows: [
                Shadow(
                  color: Color(0x33000000),
                  blurRadius: 4,
                  offset: Offset(0, 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}