import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../constants/board_constants.dart';
import '../models/board_post_model.dart';
import '../models/campus_model.dart';
import '../services/admin_service.dart';
import '../services/admob_service.dart';
import '../services/board_service.dart';
import '../services/campus_service.dart';
import '../services/reminder_service.dart';
import '../services/share_service.dart';
import '../services/user_service.dart';
import '../utils/cloudinary_url.dart';
import '../widgets/comments_bottom_sheet.dart';
import 'board_post_detail_screen.dart';
import 'campus_webview_screen.dart';

// ── Sort options ───────────────────────────────────────────────────────────────
enum _SortMode { time, deadline, priority }

// Only one of these can be open at a time; the others are hidden.
enum _ExpandedFilterBar { none, category, audience, sort, search }

class CampusBoardScreen extends StatefulWidget {
  const CampusBoardScreen({super.key});

  @override
  State<CampusBoardScreen> createState() => _CampusBoardScreenState();
}

class _CampusBoardScreenState extends State<CampusBoardScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final _boardService = BoardService();
  String? _selectedCategory;
  _ExpandedFilterBar _expandedBar = _ExpandedFilterBar.none;
  // Audience filter in top bar:
  // 'for_me' (default), 'watching', 'all_groups', 'for_others', or 'dept:<Name>'
  String _selectedAudienceFilter = 'for_me';
  _SortMode _sortMode = _SortMode.time;
  final _user = FirebaseAuth.instance.currentUser;

  // Cache campusId so navigating tabs/filtering never triggers reload
  String? _cachedCampusId;
  String? _userProgram;
  String? _userDepartment;
  String? _userYear;
  Set<String> _watchedPostIds = {};
  VoidCallback? _userDataListener;
  bool _loadingCampus = true;

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _listenUserProfile();
  }

  @override
  void dispose() {
    if (_userDataListener != null) {
      UserService().currentUserDataNotifier.removeListener(_userDataListener!);
      UserService()
          .hasResolvedInitialSnapshot
          .removeListener(_userDataListener!);
    }
    _searchController.dispose();
    super.dispose();
  }

  void _applyUserProfileData(Map<String, dynamic>? d, {required bool notify}) {
    final cid = d?['campusId'] as String? ?? '';
    final program = d?['program'] as String?;
    final department = d?['department'] as String?;
    final year = d?['year'] as String?;
    final rawWatched = d?['watchedBoardPosts'];
    final watched = rawWatched is List
        ? rawWatched.map((e) => e.toString()).toSet()
        : <String>{};
    final ready = UserService().hasResolvedInitialSnapshot.value || d != null;

    void assign() {
      _userProgram = program;
      _userDepartment = department;
      _userYear = year;
      _watchedPostIds = watched;
      if (cid != _cachedCampusId) {
        _cachedCampusId = cid;
      }
      if (ready) {
        _loadingCampus = false;
      }
    }

    if (!notify) {
      assign();
    } else if (mounted) {
      setState(assign);
    }
  }

  void _listenUserProfile() {
    final user = _user;
    if (user == null) {
      _loadingCampus = false;
      return;
    }
    if (UserService().boundUid != user.uid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        UserService().bindCurrentUser(user.uid);
      });
    }
    _applyUserProfileData(UserService().currentUserData, notify: false);
    _userDataListener = () {
      _applyUserProfileData(
        UserService().currentUserDataNotifier.value,
        notify: true,
      );
    };
    UserService().currentUserDataNotifier.addListener(_userDataListener!);
    UserService().hasResolvedInitialSnapshot.addListener(_userDataListener!);
  }

  Future<void> _toggleWatch(BoardPostModel post) async {
    final uid = _user?.uid;
    if (uid == null) return;
    final nextWatch = !_watchedPostIds.contains(post.id);
    setState(() {
      if (nextWatch) {
        _watchedPostIds = {..._watchedPostIds, post.id};
      } else {
        _watchedPostIds = Set<String>.from(_watchedPostIds)..remove(post.id);
      }
    });
    try {
      await _boardService.toggleWatchPost(
        uid: uid,
        postId: post.id,
        watch: nextWatch,
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: const Color(0xFFF2F2F2),
        body: _loadingCampus
            ? const Center(child: CircularProgressIndicator())
            : (_cachedCampusId == null || _cachedCampusId!.isEmpty)
            ? const Center(child: Text('No campus found.'))
            : _BoardBody(
          campusId: _cachedCampusId!,
          boardService: _boardService,
          currentUid: _user?.uid ?? '',
          userProgram: _userProgram,
          userDepartment: _userDepartment,
          userYear: _userYear,
          watchedPostIds: _watchedPostIds,
          selectedCategory: _selectedCategory,
          expandedBar: _expandedBar,
          selectedAudienceFilter: _selectedAudienceFilter,
          sortMode: _sortMode,
          searchQuery: _searchQuery,
          searchController: _searchController,
          onSearchChanged: (val) => setState(
                  () => _searchQuery = val.toLowerCase().trim()),
          onToggleWatch: _toggleWatch,
          onExpandedBarChanged: (bar) => setState(() {
            _expandedBar = bar;
            // Leaving the search bar clears the search.
            if (bar != _ExpandedFilterBar.search) {
              _searchController.clear();
              _searchQuery = '';
            }
          }),
          onCategoryChanged: (cat) => setState(() {
            _selectedCategory = cat;
            _expandedBar = _ExpandedFilterBar.none;
          }),
          onAudienceFilterChanged: (f) => setState(() {
            _selectedAudienceFilter = f;
            _expandedBar = _ExpandedFilterBar.none;
          }),
          onSortChanged: (s) => setState(() {
            _sortMode = s;
            _expandedBar = _ExpandedFilterBar.none;
          }),
        ),
      ),
    );
  }
}

// ── Board body ─────────────────────────────────────────────────────────────────

class _BoardBody extends StatefulWidget {
  final String campusId;
  final BoardService boardService;
  final String currentUid;
  final String? userProgram;
  final String? userDepartment;
  final String? userYear;
  final Set<String> watchedPostIds;
  final String? selectedCategory;
  final _ExpandedFilterBar expandedBar;
  final String selectedAudienceFilter;
  final _SortMode sortMode;
  final String searchQuery;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<BoardPostModel> onToggleWatch;
  final ValueChanged<_ExpandedFilterBar> onExpandedBarChanged;
  final ValueChanged<String?> onCategoryChanged;
  final ValueChanged<String> onAudienceFilterChanged;
  final ValueChanged<_SortMode> onSortChanged;

  const _BoardBody({
    required this.campusId,
    required this.boardService,
    required this.currentUid,
    this.userProgram,
    this.userDepartment,
    this.userYear,
    required this.watchedPostIds,
    required this.selectedCategory,
    required this.expandedBar,
    required this.selectedAudienceFilter,
    required this.sortMode,
    this.searchQuery = '',
    required this.searchController,
    required this.onSearchChanged,
    required this.onToggleWatch,
    required this.onExpandedBarChanged,
    required this.onCategoryChanged,
    required this.onAudienceFilterChanged,
    required this.onSortChanged,
  });

  @override
  State<_BoardBody> createState() => _BoardBodyState();
}

class _BoardFilteredData {
  final List<String> targetedDepts;
  final Map<String, int> counts;
  final List<BoardPostModel> sorted;

  const _BoardFilteredData({
    required this.targetedDepts,
    required this.counts,
    required this.sorted,
  });
}

class _BoardListEntry {
  final BoardPostModel? post;
  final int postOrdinal;
  final int? adSlotIndex;
  final NativeAd? ad;

  const _BoardListEntry.post(this.post, this.postOrdinal)
      : adSlotIndex = null,
        ad = null;

  const _BoardListEntry.ad(this.adSlotIndex, this.ad)
      : post = null,
        postOrdinal = -1;
}

/// Stable id for a list entry. It doubles as the tile's ValueKey, and the
/// ListView uses it (findChildIndexCallback) to keep every tile attached to its
/// own element when entries shift position, e.g. when an ad for an earlier slot
/// finishes loading after a later one. Without that, the same NativeAd can end
/// up in two AdWidgets for a moment, which the ads plugin rejects.
String _entryId(_BoardListEntry e) => e.ad != null
    ? 'board_native_ad_${e.adSlotIndex}'
    : 'board_post_${e.post!.id}';

class _BoardBodyState extends State<_BoardBody> with WidgetsBindingObserver {
  static const int _pageSize = 10;
  static const int _maxAutoFilterFetches = 2;
  static const double _loadMoreTriggerExtent = 420.0;

  // Native ads expire after about an hour, so refresh them a little earlier.
  static const Duration _adMaxAge = Duration(minutes: 50);
  // Stop requesting a slot after this many failures (reset on campus change).
  static const int _maxAdFailures = 3;

  final ScrollController _scrollController = ScrollController();
  final CampusService _campusService = CampusService();
  late Stream<CampusModel?> _campusStream;
  bool _openingPortal = false;

  List<BoardPostModel> _posts = [];
  DocumentSnapshot? _lastDoc;
  bool _initialLoading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _loadError;
  int _autoFilterFetchCount = 0;
  int _requestGeneration = 0;

  final Map<int, NativeAd> _loadedAds = {};
  final Map<int, DateTime> _adLoadedAt = {};
  final Map<int, int> _adFailures = {};
  final Map<int, DateTime> _adRetryAt = {}; // backoff gate for failed slots
  final Set<int> _loadingAdSlots = {}; // in-flight requests only
  int _adGeneration = 0; // bumped to invalidate in-flight ad requests
  Timer? _adPrefetchTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    BoardService.boardRevision.addListener(_onBoardRevision);
    _campusStream = _campusService.streamCampus(widget.campusId);
    _loadFirstPage();
  }

  @override
  void didUpdateWidget(covariant _BoardBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.campusId != widget.campusId) {
      _campusStream = _campusService.streamCampus(widget.campusId);
      _resetAdsForCampusChange();
      _posts = [];
      _lastDoc = null;
      _hasMore = true;
      _autoFilterFetchCount = 0;
      _loadFirstPage();
      return;
    }

    if (oldWidget.selectedCategory != widget.selectedCategory ||
        oldWidget.selectedAudienceFilter != widget.selectedAudienceFilter ||
        oldWidget.searchQuery != widget.searchQuery) {
      _autoFilterFetchCount = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadMoreForSparseFilter();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _adPrefetchTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    BoardService.boardRevision.removeListener(_onBoardRevision);
    for (final ad in _loadedAds.values) {
      ad.dispose();
    }
    _loadedAds.clear();
    super.dispose();
  }

  void _resetAdsForCampusChange() {
    // Requests that are still in flight belong to the old campus; their
    // callbacks compare against this and throw their ad away.
    _adGeneration++;
    _adPrefetchTimer?.cancel();
    _loadingAdSlots.clear();
    _adLoadedAt.clear();
    _adFailures.clear();
    _adRetryAt.clear();
    if (_loadedAds.isEmpty) return;
    final staleAds = _loadedAds.values.toList();
    _loadedAds.clear();
    // Dispose after Flutter unmounts any active AdWidgets on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final ad in staleAds) {
        ad.dispose();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // Swap out expired ads on resume, but only near the top of the list:
    // removing tiles above the viewport would make the content jump.
    final nearTop = _scrollController.hasClients &&
        _scrollController.position.pixels < 400;
    if (nearTop && _adLoadedAt.keys.any(_isAdStale)) {
      setState(_dropStaleAds);
    }
  }

  void _onBoardRevision() {
    if (!mounted) return;
    final preserveCount = _posts.length > _pageSize
        ? _posts.length.clamp(_pageSize, 30)
        : _pageSize;
    _loadFirstPage(silent: true, limitOverride: preserveCount);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < _loadMoreTriggerExtent &&
        !_initialLoading &&
        !_loadingMore &&
        _hasMore) {
      _loadNextPage();
    }
  }

  Future<void> _loadFirstPage({
    bool silent = false,
    int limitOverride = _pageSize,
  }) async {
    final gen = ++_requestGeneration;
    if (!silent && mounted) {
      setState(() {
        _initialLoading = true;
        _loadError = null;
        _hasMore = true;
      });
    }

    try {
      final page = await widget.boardService.fetchBoardPostsPage(
        campusId: widget.campusId,
        limit: limitOverride,
      );
      if (!mounted || gen != _requestGeneration) return;
      setState(() {
        _posts = page.posts;
        _lastDoc = page.lastDoc;
        _hasMore = page.hasMore;
        _initialLoading = false;
        _loadingMore = false;
        _loadError = null;
        _autoFilterFetchCount = 0;
      });
      _scheduleInitialAdPrefetch();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadMoreForSparseFilter();
      });
    } catch (_) {
      if (!mounted || gen != _requestGeneration) return;
      setState(() {
        _initialLoading = false;
        _loadingMore = false;
        if (_posts.isEmpty) {
          _loadError = 'Could not load board posts.';
        }
      });
    }
  }

  Future<void> _loadNextPage() async {
    if (_loadingMore || !_hasMore || _lastDoc == null) return;
    final gen = _requestGeneration;
    setState(() => _loadingMore = true);

    try {
      final page = await widget.boardService.fetchBoardPostsPage(
        campusId: widget.campusId,
        limit: _pageSize,
        startAfter: _lastDoc,
      );
      if (!mounted || gen != _requestGeneration) return;

      final existingIds = _posts.map((p) => p.id).toSet();
      final fresh =
      page.posts.where((p) => !existingIds.contains(p.id)).toList();

      setState(() {
        _posts = [..._posts, ...fresh];
        if (page.lastDoc != null) {
          _lastDoc = page.lastDoc;
        }
        _hasMore = page.hasMore;
        _loadingMore = false;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadMoreForSparseFilter();
      });
    } catch (_) {
      if (!mounted || gen != _requestGeneration) return;
      setState(() => _loadingMore = false);
    }
  }

  void _maybeLoadMoreForSparseFilter() {
    if (!mounted ||
        _initialLoading ||
        _loadingMore ||
        !_hasMore ||
        _autoFilterFetchCount >= _maxAutoFilterFetches) {
      return;
    }
    final filtered = _computeFilteredData();
    if (filtered.sorted.length < 5) {
      _autoFilterFetchCount++;
      _loadNextPage();
    }
  }

  void _scheduleInitialAdPrefetch() {
    if (!AdMobService.isSupported) return;
    _adPrefetchTimer?.cancel();
    _adPrefetchTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final filtered = _computeFilteredData();
      if (filtered.sorted.length >= 5) {
        _preloadAdSlot(0);
      }
    });
  }

  // ── Native ad slots ──────────────────────────────────────────────────────

  /// True when a request for [slot] may be started right now: nothing loaded
  /// or in flight, not given up on, and any failure backoff has elapsed.
  bool _canRequestAdSlot(int slot) {
    if (_loadedAds.containsKey(slot) || _loadingAdSlots.contains(slot)) {
      return false;
    }
    if ((_adFailures[slot] ?? 0) >= _maxAdFailures) return false;
    final retryAt = _adRetryAt[slot];
    return retryAt == null || !DateTime.now().isBefore(retryAt);
  }

  /// True when the ad in [slot] was loaded long enough ago that it is close to
  /// expiring (expired ads may not count impressions).
  bool _isAdStale(int slot) {
    final loadedAt = _adLoadedAt[slot];
    return loadedAt != null && DateTime.now().difference(loadedAt) > _adMaxAge;
  }

  /// Removes the loaded ad from [slot] and disposes it after the next frame,
  /// once its AdWidget has been unmounted. Call inside setState().
  void _retireAd(int slot) {
    final ad = _loadedAds.remove(slot);
    _adLoadedAt.remove(slot);
    _adFailures.remove(slot);
    _adRetryAt.remove(slot);
    if (ad == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ad.dispose();
    });
  }

  /// Retires every ad that is close to expiring so its slot requests a fresh
  /// one the next time the user scrolls towards it. Call inside setState().
  void _dropStaleAds() {
    for (final slot in _adLoadedAt.keys.where(_isAdStale).toList()) {
      _retireAd(slot);
    }
  }

  /// Called from itemBuilder for every visible post. Starts loading the ad for
  /// [slot], or swaps in a fresh one if the loaded ad is about to expire.
  /// The actual work is deferred until after the current frame.
  void _scheduleAdWarmUp(int slot, int postCount) {
    // A slot's ad sits after post (slot * 5 + 4), so that post must exist.
    if (postCount < (slot + 1) * 5) return;
    if (!_isAdStale(slot) && !_canRequestAdSlot(slot)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_isAdStale(slot)) setState(() => _retireAd(slot));
      _preloadAdSlot(slot);
    });
  }

  void _preloadAdSlot(int slotIndex) {
    if (!AdMobService.isSupported || !mounted) return;
    if (slotIndex < 0 || !_canRequestAdSlot(slotIndex)) return;

    _loadingAdSlots.add(slotIndex);
    final generation = _adGeneration;

    late final NativeAd ad;
    ad = NativeAd(
      adUnitId: AdMobService.boardNativeAdUnitId,
      factoryId: 'boardNativeAd',
      request: const AdRequest(),
      nativeAdOptions: NativeAdOptions(
        adChoicesPlacement: AdChoicesPlacement.topRightCorner,
        mediaAspectRatio: MediaAspectRatio.landscape,
        videoOptions: VideoOptions(
          startMuted: true,
          customControlsRequested: false,
        ),
      ),
      listener: NativeAdListener(
        onAdLoaded: (_) {
          // The screen is gone, or the campus changed while this request was
          // in flight: this ad no longer belongs to any slot.
          if (!mounted || generation != _adGeneration) {
            ad.dispose();
            return;
          }
          _loadingAdSlots.remove(slotIndex);
          setState(() {
            _loadedAds[slotIndex] = ad;
            _adLoadedAt[slotIndex] = DateTime.now();
            _adFailures.remove(slotIndex);
            _adRetryAt.remove(slotIndex);
          });
        },
        onAdFailedToLoad: (failed, error) {
          failed.dispose();
          debugPrint(
            'Board native ad (slot $slotIndex) failed to load: '
                '${error.code} ${error.message}',
          );
          if (!mounted || generation != _adGeneration) return;
          _loadingAdSlots.remove(slotIndex);
          final failures = (_adFailures[slotIndex] ?? 0) + 1;
          _adFailures[slotIndex] = failures;
          // Back off before the next attempt: 30s, 60s, 90s...
          _adRetryAt[slotIndex] =
              DateTime.now().add(Duration(seconds: 30 * failures));
        },
      ),
    );
    ad.load();
  }

  _BoardFilteredData _computeFilteredData() {
    final isAdmin = AdminService.isAdmin(widget.currentUid);

    // Discover targeted departments across loaded campus posts
    final Map<String, String> deptByLower = {};
    for (final p in _posts) {
      for (final d in p.targetDepartments) {
        final clean = d.trim();
        if (clean.isNotEmpty) {
          deptByLower.putIfAbsent(clean.toLowerCase(), () => clean);
        }
      }
    }
    final targetedDepts = deptByLower.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final allPosts = _posts.where((p) {
      if (widget.selectedAudienceFilter == 'watching') {
        return widget.watchedPostIds.contains(p.id);
      }
      if (widget.selectedAudienceFilter == 'all_groups') {
        return true;
      }
      if (widget.selectedAudienceFilter == 'for_others') {
        return p.hasTargetAudience &&
            !p.matchesAudience(
              program: widget.userProgram,
              department: widget.userDepartment,
              year: widget.userYear,
            );
      }
      if (widget.selectedAudienceFilter.startsWith('dept:')) {
        final target =
        widget.selectedAudienceFilter.substring(5).toLowerCase();
        return p.targetDepartments
            .any((d) => d.trim().toLowerCase() == target);
      }
      // Default: 'for_me' (general posts + posts targeting my profile)
      if (!p.hasTargetAudience) return true;
      if (p.postedBy == widget.currentUid || isAdmin) return true;
      return p.matchesAudience(
        program: widget.userProgram,
        department: widget.userDepartment,
        year: widget.userYear,
      );
    }).toList();

    // Count per category
    final counts = <String, int>{};
    for (final p in allPosts) {
      counts[p.category] = (counts[p.category] ?? 0) + 1;
    }

    // Filter by category and search query
    final byCategory = widget.selectedCategory == null
        ? allPosts
        : allPosts
        .where((p) => p.category == widget.selectedCategory)
        .toList();

    final filtered = widget.searchQuery.isEmpty
        ? byCategory
        : byCategory.where((p) {
      final q = widget.searchQuery;
      final (_, catLabel) =
          kBoardCategories[p.category] ?? ('', 'general');
      return p.title.toLowerCase().contains(q) ||
          p.summary.toLowerCase().contains(q) ||
          p.details.toLowerCase().contains(q) ||
          p.postedByName.toLowerCase().contains(q) ||
          (p.venue ?? '').toLowerCase().contains(q) ||
          catLabel.toLowerCase().contains(q) ||
          p.targetDepartments.any((d) => d.toLowerCase().contains(q));
    }).toList();

    // Sort (active 1-day pinned posts always stay boosted on top)
    final sorted = List<BoardPostModel>.from(filtered);
    int comparePinPriority(BoardPostModel a, BoardPostModel b) {
      final aPin = a.isPinned;
      final bPin = b.isPinned;
      if (aPin != bPin) return aPin ? -1 : 1;
      if (aPin && bPin) {
        return (b.pinnedAt ?? DateTime(2000))
            .compareTo(a.pinnedAt ?? DateTime(2000));
      }
      return 0;
    }

    switch (widget.sortMode) {
      case _SortMode.time:
        sorted.sort((a, b) {
          final pinCmp = comparePinPriority(a, b);
          if (pinCmp != 0) return pinCmp;
          final at = a.postedAt ?? DateTime(2000);
          final bt = b.postedAt ?? DateTime(2000);
          return bt.compareTo(at);
        });
        break;
      case _SortMode.deadline:
        sorted.sort((a, b) {
          final pinCmp = comparePinPriority(a, b);
          if (pinCmp != 0) return pinCmp;
          // Expired posts always go last.
          final aExp = a.isExpired;
          final bExp = b.isExpired;
          if (aExp != bExp) return aExp ? 1 : -1;

          final ad = a.nearestDeadline;
          final bd = b.nearestDeadline;
          if (ad == null && bd == null) {
            return (b.postedAt ?? DateTime(2000))
                .compareTo(a.postedAt ?? DateTime(2000));
          }
          if (ad == null) return 1;
          if (bd == null) return -1;
          // Upcoming: soonest first; Expired: most recently expired first.
          return aExp ? bd.compareTo(ad) : ad.compareTo(bd);
        });
        break;
      case _SortMode.priority:
        const order = {'critical': 0, 'high': 1, 'medium': 2, 'low': 3};
        sorted.sort((a, b) {
          final pinCmp = comparePinPriority(a, b);
          if (pinCmp != 0) return pinCmp;
          return (order[a.urgencyLevel] ?? 3)
              .compareTo(order[b.urgencyLevel] ?? 3);
        });
        break;
    }

    return _BoardFilteredData(
      targetedDepts: targetedDepts,
      counts: counts,
      sorted: sorted,
    );
  }

  List<_BoardListEntry> _buildEntries(List<BoardPostModel> sorted) {
    final entries = <_BoardListEntry>[];
    for (int idx = 0; idx < sorted.length; idx++) {
      entries.add(_BoardListEntry.post(sorted[idx], idx));
      if (AdMobService.isSupported && (idx + 1) % 5 == 0) {
        final slotIndex = idx ~/ 5;
        final ad = _loadedAds[slotIndex];
        if (ad != null) {
          entries.add(_BoardListEntry.ad(slotIndex, ad));
        }
      }
    }
    return entries;
  }

  Future<void> _openCampusPortal(CampusModel? streamedCampus) async {
    if (_openingPortal) return;
    setState(() => _openingPortal = true);
    String url =
        streamedCampus?.effectivePortalUrl ?? CampusModel.defaultPortalUrl;
    try {
      final fresh = await _campusService
          .getCampusById(widget.campusId, forceRefresh: true)
          .timeout(const Duration(seconds: 3));
      if (fresh != null) {
        url = fresh.effectivePortalUrl;
      }
    } catch (_) {
      // Fall back cleanly to already-streamed campus URL or default URL.
    } finally {
      if (mounted) setState(() => _openingPortal = false);
    }
    if (!mounted) return;
    await CampusWebViewScreen.open(context, url: url);
  }

  @override
  Widget build(BuildContext context) {
    final data = _computeFilteredData();
    final sorted = data.sorted;
    final entries = _buildEntries(sorted);
    // Lets the ListView keep each tile attached to its own element when
    // entries shift position (see _entryId).
    final indexById = <String, int>{
      for (var i = 0; i < entries.length; i++) _entryId(entries[i]): i,
    };
    final showFooter = _loadingMore || _hasMore;

    return Column(
      children: [
        _CategoryChipRow(
          counts: data.counts,
          selected: widget.selectedCategory,
          expandedBar: widget.expandedBar,
          onExpandedBarChanged: widget.onExpandedBarChanged,
          onChanged: widget.onCategoryChanged,
          sortMode: widget.sortMode,
          onSortChanged: widget.onSortChanged,
          selectedAudienceFilter: widget.selectedAudienceFilter,
          targetedDepts: data.targetedDepts,
          totalRawCount: _posts.length,
          watchingCount: widget.watchedPostIds.length,
          onAudienceFilterChanged: widget.onAudienceFilterChanged,
          searchController: widget.searchController,
          onSearchChanged: widget.onSearchChanged,
        ),
        Expanded(
          child: Stack(
            children: [
              _initialLoading && _posts.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : _loadError != null && _posts.isEmpty
                  ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _loadError!,
                      style: TextStyle(color: Colors.grey.shade600),
                    ),
                    const SizedBox(height: 8),
                    ElevatedButton(
                      onPressed: _loadFirstPage,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              )
                  : RefreshIndicator(
                onRefresh: () async {
                  // Pulling to refresh happens at the top of the list, so swapping
                  // out expired ads here can't make the content jump.
                  setState(_dropStaleAds);
                  await _loadFirstPage(silent: true);
                },
                child: sorted.isEmpty
                    ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    SizedBox(
                      height:
                      MediaQuery.of(context).size.height * 0.55,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _EmptyState(
                            category: widget.selectedCategory,
                          ),
                          if (_loadingMore) ...[
                            const SizedBox(height: 14),
                            const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2),
                            ),
                          ] else if (_hasMore) ...[
                            const SizedBox(height: 10),
                            TextButton(
                              onPressed: _loadNextPage,
                              child:
                              const Text('Load older posts'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                )
                    : LayoutBuilder(
                  builder: (context, constraints) {
                    // Scale tiles so 3 fit comfortably on screen at once
                    final tileHeight =
                    ((constraints.maxHeight - 38) / 3)
                        .clamp(168.0, 240.0);
                    final adTileHeight =
                    (tileHeight + 28).clamp(200.0, 248.0);
                    return ListView.builder(
                      controller: _scrollController,
                      findChildIndexCallback: (key) =>
                      key is ValueKey<String> ? indexById[key.value] : null,
                      physics:
                      const AlwaysScrollableScrollPhysics(),
                      cacheExtent: 300,
                      padding:
                      const EdgeInsets.fromLTRB(12, 12, 12, 76),
                      itemCount:
                      entries.length + (showFooter ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (i == entries.length) {
                          if (_loadingMore) {
                            return const Padding(
                              padding: EdgeInsets.symmetric(
                                  vertical: 18),
                              child: Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                              ),
                            );
                          }
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: 6),
                            child: Center(
                              child: TextButton(
                                onPressed: _loadNextPage,
                                child:
                                const Text('Load older posts'),
                              ),
                            ),
                          );
                        }

                        final entry = entries[i];
                        if (entry.ad != null) {
                          return _BoardNativeAdTile(
                            key: ValueKey(_entryId(entry)),
                            ad: entry.ad!,
                            tileHeight: adTileHeight,
                          );
                        }

                        final post = entry.post!;
                        // Warm up ad slots 4-8 posts ahead of what is on screen,
                        // so a slow ad doesn't arrive after the user scrolled past.
                        if (AdMobService.isSupported) {
                          _scheduleAdWarmUp(
                              (entry.postOrdinal + 4) ~/ 5, sorted.length);
                        }

                        return RepaintBoundary(
                          key: ValueKey(_entryId(entry)),
                          child: _PostTile(
                            post: post,
                            tileHeight: tileHeight,
                            isWatching: widget.watchedPostIds
                                .contains(post.id),
                            onToggleWatch: () =>
                                widget.onToggleWatch(post),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              Positioned(
                right: 0,
                bottom: 14,
                child: StreamBuilder<CampusModel?>(
                  stream: _campusStream,
                  builder: (context, snapshot) {
                    final campus = snapshot.data;
                    return _CampusPortalEdgeButton(
                      colorMode: campus?.portalButtonColor ?? 'default',
                      text: campus?.portalButtonText ?? '',
                      loading: _openingPortal,
                      onTap: () => _openCampusPortal(campus),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Single-line horizontal filter bar (Category / Audience / Sort / Search) ───

class _CategoryChipRow extends StatelessWidget {
  final Map<String, int> counts;
  final String? selected;
  final _ExpandedFilterBar expandedBar;
  final ValueChanged<_ExpandedFilterBar> onExpandedBarChanged;
  final ValueChanged<String?> onChanged;
  final _SortMode sortMode;
  final ValueChanged<_SortMode> onSortChanged;
  final String selectedAudienceFilter;
  final List<String> targetedDepts;
  final int totalRawCount;
  final int watchingCount;
  final ValueChanged<String> onAudienceFilterChanged;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;

  const _CategoryChipRow({
    required this.counts,
    required this.selected,
    required this.expandedBar,
    required this.onExpandedBarChanged,
    required this.onChanged,
    required this.sortMode,
    required this.onSortChanged,
    required this.selectedAudienceFilter,
    required this.targetedDepts,
    required this.totalRawCount,
    required this.watchingCount,
    required this.onAudienceFilterChanged,
    required this.searchController,
    required this.onSearchChanged,
  });

  @override
  Widget build(BuildContext context) {
    final total = counts.values.fold(0, (a, b) => a + b);
    final entries = kBoardCategories.entries.toList()
      ..sort((a, b) => (counts[b.key] ?? 0).compareTo(counts[a.key] ?? 0));

    // No AppBar any more, so this bar sits at the very top and handles the
    // status-bar inset itself.
    final topInset = MediaQuery.of(context).padding.top;

    return Container(
      color: Colors.white,
      padding: EdgeInsets.only(top: topInset + 8, bottom: 8),
      child: switch (expandedBar) {
        _ExpandedFilterBar.category => _buildExpandedCategoryBar(total, entries),
        _ExpandedFilterBar.audience => _buildExpandedAudienceBar(),
        _ExpandedFilterBar.sort => _buildExpandedSortBar(),
        _ExpandedFilterBar.search => _buildExpandedSearchBar(),
        _ExpandedFilterBar.none => _buildCollapsedBar(total),
      },
    );
  }

  Widget _buildCollapsedBar(int total) {
    final selectedMeta =
    selected != null ? kBoardCategories[selected!] : null;
    final catLabel = selectedMeta?.$2 ?? 'All';
    final catIcon = selected != null
        ? (kBoardCategoryIcons[selected!] ?? Icons.label_outline)
        : Icons.apps_rounded;
    final catCount = selected != null ? (counts[selected!] ?? 0) : total;
    final hasCategoryFilter = selected != null;
    final hasAudienceFilter = selectedAudienceFilter != 'for_me';
    final hasSortFilter = sortMode != _SortMode.time;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: (constraints.maxWidth - 24).clamp(0, double.infinity),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _Chip(
                  icon: catIcon,
                  label: catLabel,
                  count: catCount,
                  iconColor: Colors.deepPurple,
                  selected: hasCategoryFilter,
                  trailingChevron: Icons.expand_more,
                  onTap: () =>
                      onExpandedBarChanged(_ExpandedFilterBar.category),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(width: 8),
                    _PillButton(
                      icon: _audienceIcon(selectedAudienceFilter),
                      label: _audienceLabel(selectedAudienceFilter),
                      color: Colors.green,
                      selected: hasAudienceFilter,
                      trailingChevron: Icons.expand_more,
                      maxLabelWidth: 90,
                      onTap: () =>
                          onExpandedBarChanged(_ExpandedFilterBar.audience),
                    ),
                    const SizedBox(width: 6),
                    _PillButton(
                      icon: Icons.sort_rounded,
                      label: _sortLabel(sortMode),
                      color: Colors.orange,
                      selected: hasSortFilter,
                      trailingChevron: Icons.expand_more,
                      onTap: () =>
                          onExpandedBarChanged(_ExpandedFilterBar.sort),
                    ),
                    const SizedBox(width: 6),
                    _SearchPill(
                      color: Colors.deepPurple,
                      onTap: () =>
                          onExpandedBarChanged(_ExpandedFilterBar.search),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildExpandedCategoryBar(
      int total,
      List<MapEntry<String, (String, String)>> entries,
      ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _CollapsePill(
            color: Colors.deepPurple,
            onTap: () => onExpandedBarChanged(_ExpandedFilterBar.none),
          ),
          const SizedBox(width: 6),
          _Chip(
            icon: Icons.apps_rounded,
            label: 'All',
            count: total,
            iconColor: Colors.deepPurple,
            selected: selected == null,
            onTap: () => onChanged(null),
          ),
          const SizedBox(width: 6),
          ...entries.map((e) {
            final key = e.key;
            final (_, label) = e.value;
            final icon = kBoardCategoryIcons[key] ?? Icons.label_outline;
            final cnt = counts[key] ?? 0;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _Chip(
                icon: icon,
                label: label,
                count: cnt,
                iconColor: Colors.deepPurple,
                selected: selected == key,
                onTap: () => onChanged(selected == key ? null : key),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildExpandedAudienceBar() {
    final options = <(String, String, IconData)>[
      ('for_me', 'For Me', Icons.person_outline),
      ('watching', 'Notify ($watchingCount)', Icons.visibility_outlined),
      ('all_groups', 'All Groups ($totalRawCount)', Icons.public_outlined),
      ('for_others', 'For Others', Icons.groups_outlined),
      ...targetedDepts
          .map((d) => ('dept:$d', d, Icons.apartment_outlined)),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _CollapsePill(
            color: Colors.green,
            onTap: () => onExpandedBarChanged(_ExpandedFilterBar.none),
          ),
          const SizedBox(width: 6),
          ...options.map((opt) {
            final (val, label, icon) = opt;
            final isSel = selectedAudienceFilter == val;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _PillButton(
                icon: icon,
                label: label,
                color: Colors.green,
                selected: isSel,
                onTap: () => onAudienceFilterChanged(val),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildExpandedSortBar() {
    const options = <(_SortMode, String, IconData)>[
      (_SortMode.time, 'Time', Icons.schedule_rounded),
      (_SortMode.deadline, 'Deadline', Icons.event_available_rounded),
      (_SortMode.priority, 'Priority', Icons.priority_high_rounded),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _CollapsePill(
            color: Colors.orange,
            onTap: () => onExpandedBarChanged(_ExpandedFilterBar.none),
          ),
          const SizedBox(width: 6),
          ...options.map((opt) {
            final (mode, label, icon) = opt;
            final isSel = sortMode == mode;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _PillButton(
                icon: icon,
                label: label,
                color: Colors.orange,
                selected: isSel,
                onTap: () => onSortChanged(mode),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildExpandedSearchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          _CollapsePill(
            color: Colors.deepPurple,
            onTap: () => onExpandedBarChanged(_ExpandedFilterBar.none),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: Colors.deepPurple.withOpacity(0.06),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.deepPurple.withOpacity(0.26)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.search_rounded,
                    size: 16,
                    color: Colors.deepPurple,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: searchController,
                      autofocus: true,
                      onChanged: onSearchChanged,
                      textInputAction: TextInputAction.search,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: Colors.black87,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        hintText: 'Search notices, events, depts...',
                        hintStyle: TextStyle(
                          color: Colors.grey.shade500,
                          fontSize: 13.5,
                        ),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _audienceIcon(String key) {
    if (key == 'watching') return Icons.visibility_outlined;
    if (key == 'all_groups') return Icons.public_outlined;
    if (key == 'for_others') return Icons.groups_outlined;
    if (key.startsWith('dept:')) return Icons.apartment_outlined;
    return Icons.person_outline;
  }

  String _audienceLabel(String key) {
    if (key == 'watching') return 'Notify';
    if (key == 'all_groups') return 'All Groups';
    if (key == 'for_others') return 'For Others';
    if (key.startsWith('dept:')) return key.substring(5);
    return 'For Me';
  }

  String _sortLabel(_SortMode m) {
    switch (m) {
      case _SortMode.time:
        return 'Time';
      case _SortMode.deadline:
        return 'Deadline';
      case _SortMode.priority:
        return 'Priority';
    }
  }
}

class _CollapsePill extends StatelessWidget {
  final Color color;
  final VoidCallback onTap;
  const _CollapsePill({required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          shape: BoxShape.circle,
          border: Border.all(color: color.withOpacity(0.28)),
        ),
        child: Icon(Icons.chevron_left_rounded, size: 16, color: color),
      ),
    );
  }
}

// Icon-only search button shown at the right end of the collapsed bar.
class _SearchPill extends StatelessWidget {
  final Color color;
  final VoidCallback onTap;
  const _SearchPill({required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: color.withOpacity(0.08),
          shape: BoxShape.circle,
          border: Border.all(color: color.withOpacity(0.26)),
        ),
        child: Icon(Icons.search_rounded, size: 16, color: color),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool selected;
  final IconData? trailingChevron;
  final double? maxLabelWidth;
  final VoidCallback onTap;

  const _PillButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.selected,
    this.trailingChevron,
    this.maxLabelWidth,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final labelWidget = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: selected ? Colors.white : Colors.black87,
      ),
    );

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? color : Colors.grey.shade200,
          ),
          boxShadow: selected
              ? [
            BoxShadow(
              color: color.withValues(alpha: 0.25),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ]
              : [],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: selected ? Colors.white : color),
          const SizedBox(width: 4),
          if (maxLabelWidth != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxLabelWidth!),
              child: labelWidget,
            )
          else
            labelWidget,
          if (trailingChevron != null) ...[
            const SizedBox(width: 2),
            Icon(
              trailingChevron,
              size: 15,
              color: selected ? Colors.white : Colors.black54,
            ),
          ],
        ]),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final Color iconColor;
  final bool selected;
  final IconData? trailingChevron;
  final VoidCallback onTap;

  const _Chip({
    required this.icon,
    required this.label,
    required this.count,
    this.iconColor = Colors.deepPurple,
    required this.selected,
    this.trailingChevron,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.deepPurple : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? Colors.deepPurple : Colors.grey.shade200,
          ),
          boxShadow: selected
              ? [
            BoxShadow(
              color: Colors.deepPurple.withValues(alpha: 0.25),
              blurRadius: 6,
              offset: const Offset(0, 2),
            )
          ]
              : [],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(
            icon,
            size: 15,
            color: selected ? Colors.white : iconColor,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.black87,
            ),
          ),
          if (count > 0) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: selected
                    ? Colors.white.withOpacity(0.3)
                    : Colors.grey.shade200,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: selected ? Colors.white : Colors.black54,
                ),
              ),
            ),
          ],
          if (trailingChevron != null) ...[
            const SizedBox(width: 2),
            Icon(
              trailingChevron,
              size: 15,
              color: selected ? Colors.white : Colors.black54,
            ),
          ],
        ]),
      ),
    );
  }
}

// ── Home screen tile ──────────────────────────────────────────────────────────

class _PostTile extends StatelessWidget {
  final BoardPostModel post;
  final double tileHeight;
  final bool isWatching;
  final VoidCallback onToggleWatch;

  const _PostTile({
    required this.post,
    required this.tileHeight,
    required this.isWatching,
    required this.onToggleWatch,
  });

  @override
  Widget build(BuildContext context) {
    final (_, catLabel) =
        kBoardCategories[post.category] ?? ('📋', 'General');
    final catColor =
        kBoardCategoryColors[post.category] ?? const Color(0xFF3949AB);
    final (urgencyColor, urgencyLabel) =
        kUrgencyLevels[post.urgencyLevel] ?? (Colors.grey, 'Low');
    final summaryText =
    post.summary.isNotEmpty ? post.summary : post.rawContent;

    final tile = GestureDetector(
      onTap: () => Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(builder: (_) => BoardPostDetailScreen(post: post)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              height: tileHeight,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: post.isPinned
                    ? Border.all(
                        color: Colors.deepOrange.shade200,
                        width: 1.2,
                      )
                    : null,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.06),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Thumbnail with the action bar overlaid at the bottom
              SizedBox(
                width: 122,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _Thumbnail(post: post),
                    Positioned(
                      top: 7,
                      left: 7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: catColor.withOpacity(0.94),
                          borderRadius: BorderRadius.circular(6),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.2),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Text(
                          catLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _ImageActionBar(
                        post: post,
                        isWatching: isWatching,
                        onToggleWatch: onToggleWatch,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(11, 9, 9, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              post.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.black87,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (post.deadlineAt != null ||
                              post.eventDate != null) ...[
                            const SizedBox(width: 5),
                            _DateCountdownChips(post: post),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Expanded(
                        child: summaryText.isEmpty
                            ? const SizedBox.shrink()
                            : LayoutBuilder(
                          builder: (context, constraints) {
                            const fontSize = 12.2;
                            const lineHeight = 1.32;
                            final maxLines =
                            (constraints.maxHeight /
                                (fontSize * lineHeight))
                                .floor();
                            if (maxLines < 1) {
                              return const SizedBox.shrink();
                            }
                            return Text(
                              summaryText,
                              maxLines: maxLines,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: fontSize,
                                height: lineHeight,
                                color: Colors.grey.shade600,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: _MetaPills(
                              post: post,
                              urgencyColor: urgencyColor,
                              urgencyLabel: urgencyLabel,
                            ),
                          ),
                          if (post.postedAt != null)
                            Padding(
                              padding: const EdgeInsets.only(left: 5),
                              child: Text(
                                timeago.format(
                                  post.postedAt!,
                                  locale: 'en_short',
                                ),
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey.shade400,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
            if (post.isPinned)
              Positioned(
                left: 122 - 13,
                top: -6,
                child: Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: Colors.deepOrange.shade600,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.24),
                        blurRadius: 5,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Center(
                    child: Transform.rotate(
                      angle: 0.35,
                      child: const Icon(
                        Icons.push_pin_rounded,
                        size: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (!post.isExpired) return tile;
    return ColorFiltered(
      colorFilter: kGreyscaleColorFilter,
      child: tile,
    );
  }
}

// ── Compact date countdown chips ─────────────────────────────────────────────

class _DateCountdownChips extends StatelessWidget {
  final BoardPostModel post;
  const _DateCountdownChips({required this.post});

  @override
  Widget build(BuildContext context) {
    final chips = <Widget>[];
    if (post.deadlineAt != null) {
      chips.add(_buildChip(
        icon: Icons.alarm_rounded,
        text: _deadlineText(post.deadlineAt!),
        color: post.isExpired ? Colors.grey.shade700 : Colors.deepOrange,
      ));
    }
    if (post.eventDate != null) {
      chips.add(_buildChip(
        icon: Icons.event_rounded,
        text: _eventText(post.eventDate!),
        color: Colors.indigo,
      ));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: chips,
    );
  }

  String _deadlineText(DateTime date) {
    if (post.isExpired) return 'Expired';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final days = target.difference(today).inDays;
    if (days < 0) return 'Overdue';
    if (days == 0) {
      final hasTime = (post.deadlineTime ?? '').isNotEmpty ||
          date.hour != 0 ||
          date.minute != 0;
      final hours = hasTime ? date.difference(now).inHours : 0;
      return hours > 0 ? '${hours}h left' : 'Today';
    }
    return days == 1 ? '1d left' : '${days}d left';
  }

  String _eventText(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final days = target.difference(today).inDays;
    if (days < 0) return '${days.abs()}d ago';
    if (days == 0) {
      final hasTime = (post.eventTime ?? '').isNotEmpty ||
          date.hour != 0 ||
          date.minute != 0;
      final hours = hasTime ? date.difference(now).inHours : 0;
      return hours > 0 ? 'In ${hours}h' : 'Today';
    }
    return days == 1 ? 'In 1d' : 'In ${days}d';
  }

  Widget _buildChip({
    required IconData icon,
    required String text,
    required Color color,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 3),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 9, color: color),
          const SizedBox(width: 2),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 9,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

Color _darken(Color color, [double amount = 0.2]) {
  final hsl = HSLColor.fromColor(color);
  return hsl.withLightness((hsl.lightness - amount).clamp(0.0, 1.0)).toColor();
}

// ── Image action bar (icon-only, semi-transparent overlay) ───────────────────

class _ImageActionBar extends StatelessWidget {
  final BoardPostModel post;
  final bool isWatching;
  final VoidCallback onToggleWatch;

  const _ImageActionBar({
    required this.post,
    required this.isWatching,
    required this.onToggleWatch,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 38,
      // Semi-transparent so the image behind stays slightly visible
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withOpacity(0.18),
            Colors.black.withOpacity(0.42),
          ],
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _BarButton(
              icon: Icons.share_outlined,
              tooltip: 'Share',
              onTap: () => ShareService.shareBoardPost(post),
            ),
          ),
          Expanded(
            child: _BarButton(
              icon: isWatching
                  ? Icons.visibility
                  : Icons.visibility_outlined,
              tooltip: isWatching ? 'Watching' : 'Notify',
              active: isWatching,
              onTap: onToggleWatch,
            ),
          ),
          Expanded(
            child: _BarButton(
              icon: Icons.chat_bubble_outline_rounded,
              tooltip: 'Comments',
              count: post.commentsCount,
              onTap: () => CommentsBottomSheet.show(context, post),
            ),
          ),
        ],
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final int count;

  const _BarButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.count = 0,
  });

  @override
  Widget build(BuildContext context) {
    final color = active
        ? Colors.amber.shade300
        : Colors.white.withOpacity(0.92);

    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: color),
              if (count > 0) ...[
                const SizedBox(width: 2),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 10,
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ── Thumbnail ─────────────────────────────────────────────────────────────────

class _Thumbnail extends StatelessWidget {
  final BoardPostModel post;
  const _Thumbnail({required this.post});

  @override
  Widget build(BuildContext context) {
    final catIcon =
        kBoardCategoryIcons[post.category] ?? Icons.article_outlined;

    final hasPdf = post.attachments.any((a) => a.type == 'pdf');
    final hasWord = post.attachments.any((a) => a.type == 'word');

    final Widget baseLayer;
    if (post.imageUrl != null && post.imageUrl!.isNotEmpty) {
      baseLayer = CachedNetworkImage(
        imageUrl: CloudinaryUrl.thumb(post.imageUrl!),
        fit: BoxFit.cover,
        memCacheWidth: 450,
        fadeInDuration: const Duration(milliseconds: 150),
        placeholder: (_, __) => Container(color: const Color(0xFFF0EDFF)),
        errorWidget: (_, __, ___) => _stockOrCategoryFallback(catIcon),
      );
    } else {
      baseLayer = _stockOrCategoryFallback(catIcon);
    }

    if (!hasPdf && !hasWord) return baseLayer;

    return Stack(
      fit: StackFit.expand,
      children: [
        baseLayer,
        // Subtle scrim so document icon overlay stays crisp over any image.
        Container(color: Colors.black.withValues(alpha: 0.14)),
        Positioned.fill(
          top: 26,
          bottom: 38,
          child: Center(
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: (hasPdf && hasWord) ? 9 : 10,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.90),
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.22),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasPdf)
                    Icon(
                      Icons.picture_as_pdf,
                      size: (hasPdf && hasWord) ? 24 : 30,
                      color: Colors.red.shade700,
                    ),
                  if (hasPdf && hasWord) const SizedBox(width: 6),
                  if (hasWord)
                    Icon(
                      Icons.description,
                      size: (hasPdf && hasWord) ? 24 : 30,
                      color: Colors.blue.shade700,
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _stockOrCategoryFallback(IconData catIcon) {
    final assetPath = pickCategoryThumbnail(post.category, seed: post.id);
    if (assetPath != null) {
      return Image.asset(
        assetPath,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _iconThumb(catIcon),
      );
    }
    return _iconThumb(catIcon);
  }

  Widget _iconThumb(IconData icon, {Color? iconColor}) {
    return Container(
      color: const Color(0xFFF0EDFF),
      child: Center(
        child: Icon(
          icon,
          size: 40,
          color: iconColor ?? kCategoryIconColor,
        ),
      ),
    );
  }
}

// ── Edge-merged bottom-right Campus Portal floating button ────────────────────

class _CampusPortalEdgeButton extends StatelessWidget {
  final String colorMode;
  final String text;
  final bool loading;
  final VoidCallback onTap;

  const _CampusPortalEdgeButton({
    required this.colorMode,
    required this.text,
    required this.loading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final normalized = colorMode.trim().toLowerCase();
    final isPurple = normalized == 'purple';
    final isGreen = normalized == 'green';
    final isDefault = !isPurple && !isGreen;

    final label = isDefault ? '' : text.trim();
    const borderRadius = BorderRadius.only(
      topLeft: Radius.circular(24),
      bottomLeft: Radius.circular(24),
    );

    final iconWidget = loading
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
            ),
          )
        : Icon(
            Icons.space_dashboard_rounded,
            size: label.isEmpty ? 21 : 19,
            color: Colors.white,
          );

    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        label.isEmpty ? 13 : 14,
        10,
        label.isEmpty ? 10 : 12,
        10,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          iconWidget,
          if (label.isNotEmpty) ...[
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );

    if (isDefault) {
      return GestureDetector(
        onTap: loading ? null : onTap,
        child: ClipRRect(
          borderRadius: borderRadius,
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                borderRadius: borderRadius,
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                  left: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                  bottom:
                      BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 8,
                    offset: const Offset(-2, 2),
                  ),
                ],
              ),
              child: content,
            ),
          ),
        ),
      );
    }

    final solidColors = isPurple
        ? [Colors.deepPurple.shade500, Colors.deepPurple.shade700]
        : [const Color(0xFF43A047), const Color(0xFF2E7D32)];
    final glowColor =
        isPurple ? Colors.deepPurple : const Color(0xFF2E7D32);

    return GestureDetector(
      onTap: loading ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: solidColors,
          ),
          borderRadius: borderRadius,
          boxShadow: [
            BoxShadow(
              color: glowColor.withValues(alpha: 0.35),
              blurRadius: 10,
              offset: const Offset(-2, 3),
            ),
          ],
        ),
        child: content,
      ),
    );
  }
}

// ── Meta pills (essential fields only, consistent fixed colours) ──────────────

class _MetaPills extends StatelessWidget {
  final BoardPostModel post;
  final Color urgencyColor;
  final String urgencyLabel;

  const _MetaPills({
    required this.post,
    required this.urgencyColor,
    required this.urgencyLabel,
  });

  @override
  Widget build(BuildContext context) {
    final pills = <Widget>[];

    // Urgency pill
    pills.add(_pill(
      icon: Icons.priority_high_rounded,
      label: urgencyLabel,
      color: urgencyColor,
    ));

    // Venue pill (consistent teal)
    if (post.venue != null && post.venue!.isNotEmpty) {
      pills.add(_pill(
        icon: Icons.place_outlined,
        label: post.venue!,
        color: kVenueColor,
      ));
    }

    // Event Date & Time pill (consistent blue — tap to set reminder)
    if (post.eventDate != null ||
        (post.eventTime != null && post.eventTime!.isNotEmpty)) {
      final datePart =
      post.eventDate != null ? _fmtDate(post.eventDate!) : '';
      final timePart = _fmtTime(post.eventDate, post.eventTime);
      final label = [datePart, if (timePart != null) timePart]
          .where((s) => s.isNotEmpty)
          .join(' • ');
      pills.add(_pill(
        icon: Icons.event_outlined,
        label: label,
        color: kEventColor,
        onTap: post.eventDate == null
            ? null
            : () => ReminderService.openPhoneReminder(
          context,
          post: post,
          date: post.eventDate!,
          explicitTime: post.eventTime,
        ),
      ));
    }

    // Deadline pill (consistent amber — tap to set reminder)
    if (post.deadlineAt != null) {
      final dlTime = _fmtTime(post.deadlineAt, post.deadlineTime);
      final dlLabel = dlTime != null
          ? 'Due ${_fmtDate(post.deadlineAt!)} • $dlTime'
          : 'Due ${_fmtDate(post.deadlineAt!)}';
      pills.add(_pill(
        icon: Icons.alarm_outlined,
        label: dlLabel,
        color: kDeadlineColor,
        onTap: () => ReminderService.openPhoneReminder(
          context,
          post: post,
          date: post.deadlineAt!,
          explicitTime: post.deadlineTime,
          prefix: 'Deadline: ',
        ),
      ));
    }

    // Audience badge if post is targeted to specific groups
    if (post.hasTargetAudience) {
      pills.add(_pill(
        icon: Icons.filter_alt_outlined,
        label: post.audienceSummary,
        color: Colors.deepPurple,
      ));
    }

    return Wrap(
      spacing: 5,
      runSpacing: 4,
      children: pills,
    );
  }

  Widget _pill({
    required IconData icon,
    required String label,
    required Color color,
    VoidCallback? onTap,
  }) {
    final badge = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 165),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 10.5, color: color),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return badge;
    return GestureDetector(onTap: onTap, child: badge);
  }

  String _fmtDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${d.day} ${months[d.month - 1]}';
  }

  String? _fmtTime(DateTime? d, String? explicitTime) {
    if (explicitTime != null && explicitTime.isNotEmpty) return explicitTime;
    if (d != null && (d.hour != 0 || d.minute != 0)) {
      final period = d.hour >= 12 ? 'PM' : 'AM';
      final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
      final m = d.minute.toString().padLeft(2, '0');
      return '$h12:$m $period';
    }
    return null;
  }
}

// ── Left-edge semitransparent quick actions overlay ──────────────────────────

class _LeftEdgeActions extends StatelessWidget {
  final BoardPostModel post;
  const _LeftEdgeActions({required this.post});

  @override
  Widget build(BuildContext context) {
    final hasPhone =
        post.contactPhone != null && post.contactPhone!.trim().isNotEmpty;
    final hasLinks = post.links.isNotEmpty;

    final buttons = <Widget>[
      if (hasPhone)
        _actionDot(
          icon: Icons.chat_rounded,
          tooltip: 'WhatsApp',
          tint: const Color(0xFF25D366),
          onTap: () => ShareService.openWhatsApp(context, post.contactPhone!),
        ),
      if (hasPhone)
        _actionDot(
          icon: Icons.call_rounded,
          tooltip: 'Call',
          onTap: () => ShareService.makeCall(context, post.contactPhone!),
        ),
      if (hasLinks)
        _actionDot(
          icon: Icons.link_rounded,
          tooltip: 'Open Link',
          onTap: () {
            if (post.links.length == 1) {
              ShareService.openExternalUrl(context, post.links.first.url);
            } else {
              _showLinkPicker(context);
            }
          },
        ),
      _actionDot(
        icon: Icons.share_rounded,
        tooltip: 'Share',
        onTap: () => ShareService.shareBoardPost(post),
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          buttons[i],
        ],
      ],
    );
  }

  Widget _actionDot({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color tint = Colors.white,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.55),
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withOpacity(0.32),
              width: 0.8,
            ),
          ),
          child: Icon(icon, size: 14, color: tint),
        ),
      ),
    );
  }

  void _showLinkPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'Open Link',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
            ),
            ...post.links.map(
                  (l) => ListTile(
                leading: const Icon(Icons.open_in_new, color: kLinkColor),
                title: Text(
                  (l.label != null && l.label!.isNotEmpty) ? l.label! : l.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: (l.label != null && l.label!.isNotEmpty)
                    ? Text(l.url, maxLines: 1, overflow: TextOverflow.ellipsis)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  ShareService.openExternalUrl(context, l.url);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Bottom-right image overlay: Notify icon (above) + Comments popup (below) ──

class _RightBottomImageActions extends StatelessWidget {
  final BoardPostModel post;
  final bool isWatching;
  final VoidCallback onToggleWatch;

  const _RightBottomImageActions({
    required this.post,
    required this.isWatching,
    required this.onToggleWatch,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Notify — icon only, no text
        Tooltip(
          message: isWatching
              ? 'Watching — you will be notified of updates'
              : 'Tap to get notified about updates',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onToggleWatch,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: isWatching
                    ? Colors.amber.shade700.withOpacity(0.92)
                    : Colors.black.withOpacity(0.58),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withOpacity(0.35),
                  width: 0.8,
                ),
              ),
              child: Icon(
                isWatching ? Icons.visibility : Icons.visibility_outlined,
                size: 14,
                color: Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 5),
        Tooltip(
          message: 'Comments (${post.commentsCount})',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => CommentsBottomSheet.show(context, post),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.58),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.white.withOpacity(0.35),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.chat_bubble_outline_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
                  if (post.commentsCount > 0) ...[
                    const SizedBox(width: 4),
                    Text(
                      '${post.commentsCount}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ── Empty state ───────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  final String? category;
  const _EmptyState({this.category});

  @override
  Widget build(BuildContext context) {
    final (_, label) = category != null
        ? kBoardCategories[category] ?? ('📋', 'this category')
        : ('📋', 'campus');
    final icon = category != null
        ? kBoardCategoryIcons[category] ?? Icons.campaign_outlined
        : Icons.campaign_outlined;

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 56, color: kCategoryIconColor.withOpacity(0.45)),
          const SizedBox(height: 16),
          Text(
            'No posts in $label yet',
            style: TextStyle(fontSize: 15, color: Colors.grey.shade500),
          ),
          const SizedBox(height: 6),
          Text(
            'Be the first to post!',
            style: TextStyle(fontSize: 13, color: Colors.grey.shade400),
          ),
        ],
      ),
    );
  }
}

// ── Native Ad Tile (occupies entire tile after every 5 board posts) ───────────

class _BoardNativeAdTile extends StatelessWidget {
  final NativeAd ad;
  final double tileHeight;

  const _BoardNativeAdTile({
    super.key,
    required this.ad,
    required this.tileHeight,
  });

  @override
  Widget build(BuildContext context) {
    // Native BoardNativeAdFactory applies Android ViewOutlineProvider rounding
    // cleanly so Flutter does not wrap PlatformView in an expensive ClipRRect layer.
    return RepaintBoundary(
      child: Container(
        height: tileHeight,
        margin: const EdgeInsets.only(bottom: 10),
        child: AdWidget(ad: ad),
      ),
    );
  }
}