import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../models/campus_model.dart';
import '../../models/user_model.dart';
import '../../services/admin_service.dart';
import '../../services/campus_service.dart';
import '../../services/share_service.dart';
import '../../widgets/admin_request_sheet.dart';
import '../../widgets/user_avatar_with_badge.dart';

class MyCampusScreen extends StatefulWidget {
  final UserModel profile;
  const MyCampusScreen({super.key, required this.profile});

  static const Duration _cacheTtl = Duration(minutes: 10);
  static final Map<String, ({List<UserModel> students, DateTime fetchedAt})>
      _rosterCache = {};

  static void clearCache() => _rosterCache.clear();

  @override
  State<MyCampusScreen> createState() => _MyCampusScreenState();
}

enum _GroupView { department, year, division }

class _MyCampusScreenState extends State<MyCampusScreen> {
  final TextEditingController _searchController = TextEditingController();
  late Future<int> _adCountFuture;
  late Future<int> _boardCountFuture;
  late Future<List<UserModel>> _studentsFuture;
  late final Stream<CampusModel?> _campusStream;

  _GroupView? _groupView;
  String? _selectedDepartment;
  String? _selectedYear;
  String? _selectedDivision;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    AdminService.loadAdmins();
    _adCountFuture = _fetchAdCount();
    _boardCountFuture = _fetchBoardPostCount();
    _studentsFuture = _fetchCampusStudents();
    _campusStream = CampusService().streamCampus(widget.profile.campusId);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<int> _fetchAdCount() async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection('ads')
          .where('campusId', isEqualTo: widget.profile.campusId)
          .where('isActive', isEqualTo: true)
          .get();
      return snap.docs.length;
    } catch (_) {
      return 0;
    }
  }

  Future<int> _fetchBoardPostCount() async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection('board_posts')
          .where('campusId', isEqualTo: widget.profile.campusId)
          .where('isActive', isEqualTo: true)
          .get();
      return snap.docs.length;
    } catch (_) {
      return 0;
    }
  }

  static String displayStudentName(UserModel s) {
    final n = s.name.trim();
    if (n.isNotEmpty) return n;
    final mail = s.email.trim();
    if (mail.contains('@')) return mail.split('@').first;
    if (mail.isNotEmpty) return mail;
    if (s.phone.trim().isNotEmpty) return s.phone.trim();
    return 'Student';
  }

  Future<void> _refreshCampus() async {
    final studentsFuture = _fetchCampusStudents(forceRefresh: true);
    final adCountFuture = _fetchAdCount();
    final boardCountFuture = _fetchBoardPostCount();
    setState(() {
      _studentsFuture = studentsFuture;
      _adCountFuture = adCountFuture;
      _boardCountFuture = boardCountFuture;
    });
    await Future.wait([studentsFuture, adCountFuture, boardCountFuture]);
  }

  Future<List<UserModel>> _fetchCampusStudents({
    bool forceRefresh = false,
  }) async {
    final campusId = widget.profile.campusId.trim();
    if (campusId.isEmpty) return [];

    final cached = MyCampusScreen._rosterCache[campusId];
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            MyCampusScreen._cacheTtl) {
      UserAvatarWithBadge.seedBatch(
        cached.students.map((s) => (uid: s.id, photoUrl: s.photoUrl)),
      );
      return cached.students;
    }

    final snap = await FirebaseFirestore.instance
        .collection('users')
        .where('campusId', isEqualTo: campusId)
        .get();

    final students = snap.docs.map(UserModel.fromFirestore).toList()
      ..sort((a, b) => displayStudentName(a)
          .toLowerCase()
          .compareTo(displayStudentName(b).toLowerCase()));
    MyCampusScreen._rosterCache[campusId] = (
      students: students,
      fetchedAt: DateTime.now(),
    );
    UserAvatarWithBadge.seedBatch(
      students.map((s) => (uid: s.id, photoUrl: s.photoUrl)),
    );
    CampusService().reconcileCampusStudentCount(
      campusId,
      students.length,
    );
    return students;
  }

  Map<String, int> _countBy(
    List<UserModel> students,
    String Function(UserModel) keyFn,
  ) {
    final counts = <String, int>{};
    for (final s in students) {
      final raw = keyFn(s).trim();
      final key = raw.isEmpty ? 'Unspecified' : raw;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        title: const Text('My Campus'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
        actions: [
          if (widget.profile.campusId.isNotEmpty)
            IconButton(
              tooltip: 'Invite to Campus',
              icon: const Icon(Icons.share_outlined, color: Colors.deepPurple),
              onPressed: () => ShareService.shareCampusInvite(
                campusId: widget.profile.campusId,
                campusName: widget.profile.campus,
                district: widget.profile.district,
                state: widget.profile.state,
              ),
            ),
        ],
      ),
      body: ValueListenableBuilder<Map<String, String>>(
        valueListenable: AdminService.rolesNotifier,
        builder: (context, rolesMap, _) {
          return StreamBuilder<CampusModel?>(
            stream: _campusStream,
            builder: (context, campusSnap) {
              final campusModel = campusSnap.data;
              return FutureBuilder<List<UserModel>>(
                future: _studentsFuture,
                builder: (context, snapshot) {
                  final students = snapshot.data ?? [];
                  final loadingStudents =
                      snapshot.connectionState == ConnectionState.waiting;

                  final deptCounts = _countBy(students, (s) => s.department);
                  final yearCounts = _countBy(students, (s) => s.year);
                  final divCounts = _countBy(students, (s) => s.division);

                  final filtered = students.where((s) {
                    if (_selectedDepartment != null) {
                      final d = s.department.trim().isEmpty
                          ? 'Unspecified'
                          : s.department.trim();
                      if (d != _selectedDepartment) return false;
                    }
                    if (_selectedYear != null) {
                      final y =
                          s.year.trim().isEmpty ? 'Unspecified' : s.year.trim();
                      if (y != _selectedYear) return false;
                    }
                    if (_selectedDivision != null) {
                      final div = s.division.trim().isEmpty
                          ? 'Unspecified'
                          : s.division.trim();
                      if (div != _selectedDivision) return false;
                    }
                    if (_searchQuery.isNotEmpty) {
                      final q = _searchQuery;
                      final role = (rolesMap[s.id] ?? '').toLowerCase();
                      return displayStudentName(s).toLowerCase().contains(q) ||
                          s.email.toLowerCase().contains(q) ||
                          s.department.toLowerCase().contains(q) ||
                          s.year.toLowerCase().contains(q) ||
                          s.division.toLowerCase().contains(q) ||
                          s.program.toLowerCase().contains(q) ||
                          role.contains(q);
                    }
                    return true;
                  }).toList();

                  // Separate Admin Authorized users FIRST (with board admin role tags)
                  final adminStudents = filtered
                      .where((s) => AdminService.isAdmin(s.id))
                      .toList();
                  final regularStudents = filtered
                      .where((s) => !AdminService.isAdmin(s.id))
                      .toList();

                  final activeCounts = switch (_groupView) {
                    _GroupView.department => deptCounts,
                    _GroupView.year => yearCounts,
                    _GroupView.division => divCounts,
                    null => <String, int>{},
                  };

                  final activeSelected = switch (_groupView) {
                    _GroupView.department => _selectedDepartment,
                    _GroupView.year => _selectedYear,
                    _GroupView.division => _selectedDivision,
                    null => null,
                  };

                  final isVerified = campusModel?.verified ?? true;

                  return RefreshIndicator(
                    onRefresh: _refreshCampus,
                    child: CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.all(16),
                        sliver: SliverList(
                          delegate: SliverChildListDelegate([
                            // ── Campus info card ────────────────────────────
                            _buildCampusHeaderCard(campusModel),
                            const SizedBox(height: 12),

                            if (!isVerified) ...[
                              _buildUnverifiedBanner(isVerified),
                              const SizedBox(height: 12),
                            ],

                            // ── Total Students, Board Posts & Active Ads ───
                            Row(
                              children: [
                                Expanded(
                                  child: _StatCard(
                                    icon: Icons.groups_outlined,
                                    label: 'Students',
                                    color: Colors.teal.shade700,
                                    count: loadingStudents
                                        ? null
                                        : students.length,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: FutureBuilder<int>(
                                    future: _boardCountFuture,
                                    builder: (context, boardSnap) => _StatCard(
                                      icon: Icons.campaign_outlined,
                                      label: 'Board Posts',
                                      color: Colors.indigo,
                                      count: boardSnap.connectionState ==
                                              ConnectionState.waiting
                                          ? null
                                          : (boardSnap.data ?? 0),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: FutureBuilder<int>(
                                    future: _adCountFuture,
                                    builder: (context, adSnap) => _StatCard(
                                      icon: Icons.sell_outlined,
                                      label: 'Active Ads',
                                      color: Colors.deepPurple,
                                      count: adSnap.connectionState ==
                                              ConnectionState.waiting
                                          ? null
                                          : (adSnap.data ?? 0),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // ── Student breakdown & directory header ────────
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text(
                                        'Campus Directory',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.black87,
                                        ),
                                      ),
                                      Text(
                                        'Showing ${filtered.length} of ${students.length}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),

                                  TextField(
                                    controller: _searchController,
                                    onChanged: (v) => setState(() =>
                                        _searchQuery = v.trim().toLowerCase()),
                                    decoration: InputDecoration(
                                      hintText:
                                          'Search name, admin role, dept, year, div…',
                                      hintStyle: const TextStyle(fontSize: 13),
                                      prefixIcon:
                                          const Icon(Icons.search, size: 19),
                                      suffixIcon: _searchQuery.isNotEmpty
                                          ? IconButton(
                                              icon: const Icon(Icons.close,
                                                  size: 18),
                                              onPressed: () {
                                                _searchController.clear();
                                                setState(
                                                    () => _searchQuery = '');
                                              },
                                            )
                                          : null,
                                      filled: true,
                                      fillColor: const Color(0xFFF6F6FA),
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        borderSide: BorderSide.none,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),

                                  Row(
                                    children: [
                                      _groupTab(
                                        _GroupView.department,
                                        'Dept (${deptCounts.length})',
                                      ),
                                      const SizedBox(width: 6),
                                      _groupTab(
                                        _GroupView.year,
                                        'Year (${yearCounts.length})',
                                      ),
                                      const SizedBox(width: 6),
                                      _groupTab(
                                        _GroupView.division,
                                        'Division (${divCounts.length})',
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),

                                  if (loadingStudents)
                                    const Padding(
                                      padding:
                                          EdgeInsets.symmetric(vertical: 12),
                                      child: Center(
                                          child: CircularProgressIndicator()),
                                    )
                                  else if (activeCounts.isNotEmpty)
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: (activeCounts.entries.toList()
                                            ..sort((a, b) =>
                                                b.value.compareTo(a.value)))
                                          .map((entry) {
                                        final selected =
                                            activeSelected == entry.key;
                                        return GestureDetector(
                                          onTap: () => setState(() {
                                            switch (_groupView) {
                                              case _GroupView.department:
                                                _selectedDepartment = selected
                                                    ? null
                                                    : entry.key;
                                                break;
                                              case _GroupView.year:
                                                _selectedYear = selected
                                                    ? null
                                                    : entry.key;
                                                break;
                                              case _GroupView.division:
                                                _selectedDivision = selected
                                                    ? null
                                                    : entry.key;
                                                break;
                                              case null:
                                                break;
                                            }
                                          }),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 6),
                                            decoration: BoxDecoration(
                                              color: selected
                                                  ? Colors.deepPurple
                                                  : const Color(0xFFF3F0FF),
                                              borderRadius:
                                                  BorderRadius.circular(18),
                                              border: Border.all(
                                                color: selected
                                                    ? Colors.deepPurple
                                                    : Colors.deepPurple
                                                        .withOpacity(0.2),
                                              ),
                                            ),
                                            child: Text(
                                              '${entry.key} (${entry.value})',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: selected
                                                    ? Colors.white
                                                    : Colors.deepPurple,
                                              ),
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                    ),

                                  if (_selectedDepartment != null ||
                                      _selectedYear != null ||
                                      _selectedDivision != null) ...[
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        onPressed: () => setState(() {
                                          _selectedDepartment = null;
                                          _selectedYear = null;
                                          _selectedDivision = null;
                                        }),
                                        child: const Text('Clear filters',
                                            style: TextStyle(fontSize: 12)),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),
                          ]),
                        ),
                      ),

                      if (snapshot.hasError)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(Icons.lock_outline,
                                          color: Colors.red.shade700, size: 20),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Student directory access restricted',
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: Colors.red.shade900,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    snapshot.error
                                            .toString()
                                            .contains('permission-denied')
                                        ? 'Firestore Security Rules on the `users` collection currently restrict reading other students. Allow authenticated same-campus users to read `users` in Firebase Console → Firestore Rules to unlock the full student directory.'
                                        : 'Could not load student directory: ${snapshot.error}',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.red.shade900,
                                      height: 1.45,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else if (!loadingStudents && filtered.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Center(
                              child: Text(
                                students.isEmpty
                                    ? 'No students in this campus directory yet.'
                                    : 'No students match the selected filters.',
                                style: TextStyle(color: Colors.grey.shade500),
                              ),
                            ),
                          ),
                        )
                      else ...[
                        // ── Category 1: Admin Authorized (Board Admin tag holders) ──
                        if (adminStudents.isNotEmpty) ...[
                          SliverToBoxAdapter(
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 4, 16, 8),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.deepPurple.withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Icon(
                                        Icons.verified_user_rounded,
                                        size: 15,
                                        color: Colors.deepPurple),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'Admin Authorized (${adminStudents.length})',
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.deepPurple,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            sliver: SliverList.builder(
                              itemCount: adminStudents.length,
                              itemBuilder: (context, index) => _StudentCard(
                                student: adminStudents[index],
                                adminRole:
                                    AdminService.getRole(adminStudents[index].id),
                              ),
                            ),
                          ),
                        ],

                        // ── Category 2: Other Campus Students ─────────────
                        if (regularStudents.isNotEmpty) ...[
                          SliverToBoxAdapter(
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 2, 16, 8),
                              child: Row(
                                children: [
                                  Icon(Icons.groups_outlined,
                                      size: 17, color: Colors.grey.shade700),
                                  const SizedBox(width: 8),
                                  Text(
                                    adminStudents.isNotEmpty
                                        ? 'Campus Students (${regularStudents.length})'
                                        : 'Students (${regularStudents.length})',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.grey.shade800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            sliver: SliverList.builder(
                              itemCount: regularStudents.length,
                              itemBuilder: (context, index) => _StudentCard(
                                student: regularStudents[index],
                              ),
                            ),
                          ),
                        ],
                      ],

                      // Bottom actions & info note
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                          child: Column(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Colors.deepPurple.shade50,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                      color: Colors.deepPurple.shade100),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Icon(
                                        Icons.admin_panel_settings_outlined,
                                        color: Colors.deepPurple,
                                        size: 20),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Text(
                                            'Students\' Union / Campus Admin Access',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold,
                                              color: Colors.deepPurple,
                                            ),
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            'Authorized student reps or faculty can apply to verify this campus and receive an official admin role tag.',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: Colors.deepPurple.shade900,
                                              height: 1.4,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          OutlinedButton.icon(
                                            onPressed: () =>
                                                AdminRequestSheet.show(
                                              context,
                                              profile: widget.profile,
                                              campusVerified: isVerified,
                                            ),
                                            icon: const Icon(
                                                Icons.verified_user_outlined,
                                                size: 16),
                                            label: const Text(
                                              'Request Admin Authorization',
                                              style: TextStyle(fontSize: 12),
                                            ),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor:
                                                  Colors.deepPurple,
                                              side: const BorderSide(
                                                  color: Colors.deepPurple),
                                              visualDensity:
                                                  VisualDensity.compact,
                                              shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          10)),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
                },
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildUnverifiedBanner(bool isVerified) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: Colors.orange.shade800, size: 19),
              const SizedBox(width: 8),
              Text(
                'Unverified Campus',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.orange.shade900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'This newly added campus carries an Unverified tag until an authorized student body representative (such as Students\' Union) contacts us and is granted admin authorization.',
            style: TextStyle(
              fontSize: 12.5,
              color: Colors.orange.shade900,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () => AdminRequestSheet.show(
                context,
                profile: widget.profile,
                campusVerified: isVerified,
              ),
              icon: const Icon(Icons.verified_user_outlined, size: 17),
              label: const Text(
                'Get Admin Authorization',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCampusHeaderCard(CampusModel? campus) {
    final isVerified = campus?.verified ?? true;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Colors.deepPurple.shade600,
            Colors.deepPurple.shade400,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.school, color: Colors.white70, size: 28),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: isVerified
                      ? Colors.green.withOpacity(0.28)
                      : Colors.orange.withOpacity(0.32),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: Colors.white.withOpacity(0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isVerified
                          ? Icons.verified_rounded
                          : Icons.hourglass_top_rounded,
                      size: 13,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isVerified ? 'Verified' : 'Unverified',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            widget.profile.campus,
            style: const TextStyle(
                fontSize: 19, fontWeight: FontWeight.bold, color: Colors.white),
          ),
          const SizedBox(height: 6),
          if (widget.profile.district.isNotEmpty)
            _infoRow(Icons.location_city_outlined, widget.profile.district),
          if (widget.profile.state.isNotEmpty)
            _infoRow(Icons.map_outlined, widget.profile.state),
          if (campus != null && campus.pincode.isNotEmpty)
            _infoRow(Icons.pin_drop_outlined, campus.pincode),
          const SizedBox(height: 12),
          if (widget.profile.campusId.isNotEmpty)
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () => ShareService.shareCampusInvite(
                  campusId: widget.profile.campusId,
                  campusName: widget.profile.campus,
                  district: widget.profile.district,
                  state: widget.profile.state,
                ),
                icon: const Icon(Icons.group_add_outlined, size: 17),
                label: const Text(
                  'Invite Classmates to Campus',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.deepPurple,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _groupTab(_GroupView view, String label) {
    final selected = _groupView == view;
    return Expanded(
      child: GestureDetector(
        onTap: () =>
            setState(() => _groupView = _groupView == view ? null : view),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? Colors.deepPurple : Colors.grey.shade100,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.black87,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        Icon(icon, size: 14, color: Colors.white60),
        const SizedBox(width: 6),
        Text(text,
            style: const TextStyle(fontSize: 13.5, color: Colors.white70)),
      ]),
    );
  }
}

class _StatCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final int? count;

  const _StatCard({
    required this.icon,
    required this.label,
    required this.color,
    required this.count,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.2), width: 0.8),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 6,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(height: 8),
          count == null
              ? SizedBox(
                  height: 20,
                  width: 20,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: color))
              : Text(
                  '$count',
                  style: TextStyle(
                      fontSize: 20, fontWeight: FontWeight.bold, color: color),
                ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
                fontSize: 11,
                color: Colors.grey.shade600,
                fontWeight: FontWeight.w500),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _StudentCard extends StatelessWidget {
  final UserModel student;
  final String? adminRole;
  const _StudentCard({required this.student, this.adminRole});

  @override
  Widget build(BuildContext context) {
    final name = _MyCampusScreenState.displayStudentName(student);
    final isAuthorized = adminRole != null && adminRole!.trim().isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isAuthorized ? const Color(0xFFFAF7FF) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: isAuthorized
            ? Border.all(color: Colors.deepPurple.withOpacity(0.25), width: 1)
            : null,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        children: [
          UserAvatarWithBadge(
            uid: student.id,
            photoUrl: student.photoUrl,
            explicitRole: adminRole,
            fallbackName: name,
            radius: 22,
            backgroundColor: Colors.deepPurple.shade50,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                    if (isAuthorized)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.deepPurple,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          adminRole!,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (student.department.isNotEmpty)
                      _metaTag(student.department, Colors.teal.shade700),
                    if (student.year.isNotEmpty)
                      _metaTag(student.year, Colors.indigo.shade700),
                    if (student.division.isNotEmpty)
                      _metaTag('Div ${student.division}',
                          Colors.deepOrange.shade700),
                    if (student.program.isNotEmpty)
                      _metaTag(student.program, Colors.deepPurple),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaTag(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.09),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
