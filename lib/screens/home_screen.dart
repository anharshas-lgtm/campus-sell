import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:timeago/timeago.dart' as timeago;
import '../models/ad_model.dart';
import '../services/ad_service.dart';
import '../services/share_service.dart';
import '../services/user_service.dart';
import '../utils/cloudinary_url.dart';
import 'ad_detail_screen.dart';

// Ad type colours + labels shared across widgets
const _kAdTypeData = {
  'sell': (Colors.deepPurple, 'Sell'),
  'donate': (Colors.green, 'Donate'),
  'wanted': (Colors.orange, 'Wanted'),
};

// Type chips in the top bar: (adType, label, icon, colour).
// Tapping an active chip toggles it off so all ads are shown again.
const List<(String, String, IconData, Color)> _kTypeFilters = [
  ('sell', 'Sell', Icons.storefront_outlined, Colors.deepPurple),
  ('donate', 'Donate', Icons.volunteer_activism_outlined, Colors.green),
  ('wanted', 'Wanted', Icons.manage_search_rounded, Colors.orange),
];

// The chip row is shown by default; opening search swaps it for the search field.
enum _ExpandedFilterBar { none, search }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  _ExpandedFilterBar _expandedBar = _ExpandedFilterBar.none;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  // null = show all, else filter by type
  String? _filterType;

  String? _cachedCampusId;
  VoidCallback? _userDataListener;
  Stream<List<AdModel>>? _adsStream;
  bool _loadingCampus = true;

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

  void _applyUserData(Map<String, dynamic>? data, {required bool notify}) {
    final campusId = data?['campusId']?.toString().trim() ?? '';
    final ready =
        UserService().hasResolvedInitialSnapshot.value || data != null;

    void assign() {
      if (campusId != _cachedCampusId) {
        _cachedCampusId = campusId;
        _adsStream =
            campusId.isNotEmpty ? AdService().fetchCampusAds(campusId) : null;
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
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _loadingCampus = false;
      return;
    }
    if (UserService().boundUid != user.uid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        UserService().bindCurrentUser(user.uid);
      });
    }
    _applyUserData(UserService().currentUserData, notify: false);
    _userDataListener = () {
      _applyUserData(
        UserService().currentUserDataNotifier.value,
        notify: true,
      );
    };
    UserService().currentUserDataNotifier.addListener(_userDataListener!);
    UserService().hasResolvedInitialSnapshot.addListener(_userDataListener!);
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
            : (_cachedCampusId == null ||
            _cachedCampusId!.isEmpty ||
            _adsStream == null)
            ? const Center(child: Text('No campus found.'))
            : _MarketBody(
          adsStream: _adsStream!,
          filterType: _filterType,
          expandedBar: _expandedBar,
          searchQuery: _searchQuery,
          searchController: _searchController,
          onSearchChanged: (val) =>
              setState(() => _searchQuery = val.toLowerCase().trim()),
          onExpandedBarChanged: (bar) => setState(() {
            _expandedBar = bar;
            // Leaving the search bar clears the search.
            if (bar != _ExpandedFilterBar.search) {
              _searchController.clear();
              _searchQuery = '';
            }
          }),
          onTypeChanged: (t) => setState(() {
            _filterType = (_filterType == t) ? null : t;
            _expandedBar = _ExpandedFilterBar.none;
          }),
        ),
      ),
    );
  }
}

// ── Market body (top bar + ads grid) ─────────────────────────────────────────

class _MarketBody extends StatelessWidget {
  final Stream<List<AdModel>> adsStream;
  final String? filterType;
  final _ExpandedFilterBar expandedBar;
  final String searchQuery;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<_ExpandedFilterBar> onExpandedBarChanged;
  final ValueChanged<String?> onTypeChanged;

  const _MarketBody({
    required this.adsStream,
    required this.filterType,
    required this.expandedBar,
    required this.searchQuery,
    required this.searchController,
    required this.onSearchChanged,
    required this.onExpandedBarChanged,
    required this.onTypeChanged,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<AdModel>>(
      stream: adsStream,
      builder: (context, snapshot) {
        final allAds = snapshot.data ?? <AdModel>[];

        var ads = allAds;
        if (filterType != null) {
          ads = ads.where((a) => a.adType == filterType).toList();
        }
        if (searchQuery.isNotEmpty) {
          ads = ads.where((ad) {
            return ad.title.toLowerCase().contains(searchQuery) ||
                ad.description.toLowerCase().contains(searchQuery) ||
                ad.displayTypeLabel.toLowerCase().contains(searchQuery) ||
                ad.price.toString().contains(searchQuery);
          }).toList();
        }

        return Column(
          children: [
            _TopBar(
              selected: filterType,
              expandedBar: expandedBar,
              onExpandedBarChanged: onExpandedBarChanged,
              onChanged: onTypeChanged,
              searchController: searchController,
              onSearchChanged: onSearchChanged,
            ),
            Expanded(child: _buildContent(snapshot, allAds, ads)),
          ],
        );
      },
    );
  }

  Widget _buildContent(
      AsyncSnapshot<List<AdModel>> snapshot,
      List<AdModel> allAds,
      List<AdModel> ads,
      ) {
    if (snapshot.hasError) {
      return Center(child: Text('Error: ${snapshot.error}'));
    }
    if (snapshot.connectionState == ConnectionState.waiting &&
        allAds.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (allAds.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.storefront_outlined,
                size: 64, color: Colors.grey.shade300),
            const SizedBox(height: 14),
            Text('No ads yet',
                style: TextStyle(
                    fontSize: 17,
                    color: Colors.grey.shade500,
                    fontWeight: FontWeight.w500)),
            const SizedBox(height: 6),
            Text('Be the first to post something!',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade400)),
          ],
        ),
      );
    }

    if (ads.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.search_off, size: 56, color: Colors.grey.shade300),
            const SizedBox(height: 14),
            Text(
                searchQuery.isNotEmpty
                    ? 'No results for "$searchQuery"'
                    : 'No ${filterType ?? ''} ads yet',
                style: TextStyle(fontSize: 15, color: Colors.grey.shade500)),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: Colors.deepPurple,
      onRefresh: () async {},
      child: GridView.builder(
        padding: const EdgeInsets.all(10),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 0.72,
        ),
        itemCount: ads.length,
        itemBuilder: (context, index) => _AdCard(ad: ads[index]),
      ),
    );
  }
}

// ── Single-line top bar (Sell / Donate / Wanted chips + Search) ──────────────
// Campus Board styling: white bar, rounded chips without counts, circular
// search pill at the right end.

class _TopBar extends StatelessWidget {
  final String? selected;
  final _ExpandedFilterBar expandedBar;
  final ValueChanged<_ExpandedFilterBar> onExpandedBarChanged;
  final ValueChanged<String?> onChanged;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;

  const _TopBar({
    required this.selected,
    required this.expandedBar,
    required this.onExpandedBarChanged,
    required this.onChanged,
    required this.searchController,
    required this.onSearchChanged,
  });

  @override
  Widget build(BuildContext context) {
    // No AppBar, so this bar sits at the very top and handles the
    // status-bar inset itself.
    final topInset = MediaQuery.of(context).padding.top;

    return Container(
      color: Colors.white,
      padding: EdgeInsets.only(top: topInset + 8, bottom: 8),
      child: switch (expandedBar) {
        _ExpandedFilterBar.search => _buildExpandedSearchBar(),
        _ExpandedFilterBar.none => _buildChipsBar(),
      },
    );
  }

  Widget _buildChipsBar() {
    return Row(
      children: [
        // Chips scroll if the screen is narrow; the search pill stays pinned.
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: _kTypeFilters.map((opt) {
                final (type, label, icon, color) = opt;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _Chip(
                    icon: icon,
                    label: label,
                    color: color,
                    selected: selected == type,
                    onTap: () => onChanged(type),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: _SearchPill(
            color: Colors.deepPurple,
            onTap: () => onExpandedBarChanged(_ExpandedFilterBar.search),
          ),
        ),
      ],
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
                        hintText: 'Search ads...',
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

class _Chip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  const _Chip({
    required this.icon,
    required this.label,
    required this.color,
    required this.selected,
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
            )
          ]
              : [],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(
            icon,
            size: 15,
            color: selected ? Colors.white : color,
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
        ]),
      ),
    );
  }
}

// ── Ad card (unchanged) ──────────────────────────────────────────────────────

class _AdCard extends StatelessWidget {
  final AdModel ad;
  const _AdCard({required this.ad});

  @override
  Widget build(BuildContext context) {
    final typeInfo = _kAdTypeData[ad.adType] ?? (Colors.deepPurple, 'Sell');
    final typeColor = typeInfo.$1;
    final typeLabel = ad.displayTypeLabel;

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => AdDetailScreen(ad: ad)),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: typeColor.withOpacity(0.18),
            width: 0.9,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final totalHeight = constraints.maxHeight;
              final imageHeight = totalHeight * 0.59;
              final textHeight = totalHeight * 0.41;

              return Column(
                children: [
                  // ── Image section ─────────────────────────────────
                  SizedBox(
                    height: imageHeight,
                    width: double.infinity,
                    child: Stack(
                      children: [
                        // Image
                        Positioned.fill(
                          child: ad.images.isNotEmpty
                              ? CachedNetworkImage(
                            imageUrl:
                            CloudinaryUrl.thumb(ad.images.first),
                            fit: BoxFit.cover,
                            memCacheWidth: 500,
                            fadeInDuration:
                            const Duration(milliseconds: 150),
                            placeholder: (_, __) => Container(
                                color: typeColor.withOpacity(0.07)),
                            errorWidget: (_, __, ___) =>
                                _placeholder(typeColor),
                          )
                              : _placeholder(typeColor),
                        ),

                        // Dark gradient at bottom of image for readability
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          height: imageHeight * 0.42,
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  Colors.black.withOpacity(0.55),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),

                        // ── Ad type badge — top left ───────────────
                        Positioned(
                          top: 7,
                          left: 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: typeColor,
                              borderRadius: BorderRadius.circular(6),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.18),
                                  blurRadius: 4,
                                  offset: const Offset(0, 1),
                                ),
                              ],
                            ),
                            child: Text(
                              typeLabel,
                              style: const TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                                letterSpacing: 0.15,
                              ),
                            ),
                          ),
                        ),

                        // ── Share button — top right ───────────────
                        Positioned(
                          top: 6,
                          right: 6,
                          child: GestureDetector(
                            onTap: () => ShareService.shareAd(ad),
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.45),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white.withOpacity(0.3),
                                  width: 0.7,
                                ),
                              ),
                              child: const Icon(
                                Icons.share_outlined,
                                color: Colors.white,
                                size: 14,
                              ),
                            ),
                          ),
                        ),

                        // ── Price badge — bottom left ──────────────
                        Positioned(
                          bottom: 7,
                          left: 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.55),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              ad.compactPrice,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ── Text section ──────────────────────────────────
                  SizedBox(
                    height: textHeight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Title
                          Expanded(
                            child: Text(
                              ad.displayTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.black87,
                                height: 1.25,
                              ),
                            ),
                          ),
                          if (ad.description.trim().isNotEmpty) ...[
                            Text(
                              ad.description.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade500,
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],

                          // Poster info row
                          Row(
                            children: [
                              if (ad.postedByPhotoUrl.isNotEmpty)
                                ClipOval(
                                  child: CachedNetworkImage(
                                    imageUrl: CloudinaryUrl.avatar(
                                        ad.postedByPhotoUrl),
                                    width: 18,
                                    height: 18,
                                    fit: BoxFit.cover,
                                    errorWidget: (_, __, ___) =>
                                        _avatarFallback(ad.postedByName),
                                  ),
                                )
                              else
                                _avatarFallback(ad.postedByName),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  ad.postedByName.isNotEmpty
                                      ? ad.postedByName
                                      : 'Campus Member',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ),
                              Text(
                                ad.postedAt != null
                                    ? timeago.format(ad.postedAt!,
                                    locale: 'en_short')
                                    : '',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  color: Colors.grey.shade400,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _placeholder(Color typeColor) {
    final icon = ad.adType == 'donate'
        ? Icons.volunteer_activism_outlined
        : ad.adType == 'wanted'
        ? Icons.manage_search_rounded
        : ad.adSubType == 'service'
        ? Icons.handyman_outlined
        : Icons.storefront_outlined;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            typeColor.withOpacity(0.08),
            typeColor.withOpacity(0.18),
          ],
        ),
      ),
      child: Center(
        child: Icon(icon, size: 38, color: typeColor.withOpacity(0.75)),
      ),
    );
  }

  Widget _avatarFallback(String name) {
    return CircleAvatar(
      radius: 9,
      backgroundColor: Colors.deepPurple.withOpacity(0.15),
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: const TextStyle(fontSize: 9, color: Colors.deepPurple),
      ),
    );
  }
}