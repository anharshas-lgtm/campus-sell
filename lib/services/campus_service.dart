import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/campus_model.dart';
import '../config/algolia_config.dart';
import 'user_service.dart';

class DuplicateCampusException implements Exception {
  final CampusModel existingCampus;
  DuplicateCampusException(this.existingCampus);

  @override
  String toString() =>
      '${existingCampus.name} (${existingCampus.district}) already exists.';
}

class CampusService {
  static const Duration _campusCacheTtl = Duration(minutes: 10);
  static final Map<String, ({CampusModel campus, DateTime fetchedAt})>
      _campusCache = {};

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  static void clearCache() => _campusCache.clear();

  // ── Fetch all campuses from Firestore ─────────────────────────────────────
  Future<List<CampusModel>> fetchCampuses() async {
    try {
      final QuerySnapshot snapshot = await _firestore
          .collection('campuses')
          .orderBy('name')
          .get();
      return snapshot.docs
          .map((doc) => CampusModel.fromFirestore(doc))
          .toList();
    } catch (e) {
      throw Exception('Failed to fetch campuses: $e');
    }
  }

  Future<CampusModel?> getCampusById(
    String campusId, {
    bool forceRefresh = false,
  }) async {
    final clean = campusId.trim();
    if (clean.isEmpty) return null;
    if (!forceRefresh) {
      final cached = _campusCache[clean];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) < _campusCacheTtl) {
        return cached.campus;
      }
    }
    try {
      final doc = await _firestore.collection('campuses').doc(clean).get();
      if (!doc.exists) return null;
      final model = CampusModel.fromFirestore(doc);
      _campusCache[clean] = (campus: model, fetchedAt: DateTime.now());
      return model;
    } catch (_) {
      return null;
    }
  }

  Stream<CampusModel?> streamCampus(String campusId) {
    final clean = campusId.trim();
    if (clean.isEmpty) return Stream.value(null);
    return _firestore
        .collection('campuses')
        .doc(clean)
        .snapshots()
        .map((doc) => doc.exists ? CampusModel.fromFirestore(doc) : null);
  }

  /// Queries live count from `users` for campuses whose cached `studentCount` is 0.
  Future<int> fetchLiveStudentCount(String campusId) async {
    if (campusId.trim().isEmpty) return 0;
    try {
      final agg = await _firestore
          .collection('users')
          .where('campusId', isEqualTo: campusId)
          .count()
          .get();
      return agg.count ?? 0;
    } catch (_) {
      return 0;
    }
  }

  // ── Search via Algolia REST API ───────────────────────────────────────────
  Future<List<CampusModel>> searchCampusesAlgolia(String query) async {
    if (query.trim().isEmpty) return [];

    if (kDebugMode) {
      print('🔍 Algolia query: $query');
    }

    try {
      final response = await http.post(
        Uri.parse(AlgoliaConfig.searchUrl),
        headers: {
          'X-Algolia-Application-Id': AlgoliaConfig.appId,
          'X-Algolia-API-Key': AlgoliaConfig.searchKey,
          'Content-Type': 'application/json',
        },
        body: json.encode({
          'query': query.trim(),
          'hitsPerPage': 20,
        }),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final List hits = data['hits'] ?? [];
        return hits.map((hit) {
          return CampusModel.fromMap(
            hit['objectID'] ?? '',
            Map<String, dynamic>.from(hit),
          );
        }).toList();
      } else {
        throw Exception('Algolia ${response.statusCode}');
      }
    } catch (e) {
      if (kDebugMode) print('❌ Algolia exception: $e');
      throw Exception('Search failed: $e');
    }
  }

  // ── Local filter — matches name, district, state, pincode, colleges ───────
  List<CampusModel> filterLocally(List<CampusModel> campuses, String query) {
    if (query.trim().isEmpty) return campuses;
    final lower = query.toLowerCase();
    return campuses.where((c) {
      if (c.name.toLowerCase().contains(lower)) return true;
      if (c.district.toLowerCase().contains(lower)) return true;
      if (c.state.toLowerCase().contains(lower)) return true;
      if (c.pincode.toLowerCase().contains(lower)) return true;
      if (c.colleges.any((college) => college.toLowerCase().contains(lower))) {
        return true;
      }
      return false;
    }).toList();
  }

  // ── Direct Campus Creation ────────────────────────────────────────────────
  Future<CampusModel> createCampus({
    required String name,
    required List<String> colleges,
    required String district,
    required String state,
    required String pincode,
    required String userId,
  }) async {
    final cleanName = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    final cleanDistrict = district.trim().replaceAll(RegExp(r'\s+'), ' ');
    final cleanState = state.trim().replaceAll(RegExp(r'\s+'), ' ');
    final cleanPin = pincode.trim();
    final cleanColleges = colleges
        .map((c) => c.trim().replaceAll(RegExp(r'\s+'), ' '))
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList();

    // Prevent accidental duplicates in the same district
    final existingSnap = await _firestore
        .collection('campuses')
        .where('district', isEqualTo: cleanDistrict)
        .get();
    for (final doc in existingSnap.docs) {
      final candidate = CampusModel.fromFirestore(doc);
      if (candidate.name.trim().toLowerCase() == cleanName.toLowerCase()) {
        throw DuplicateCampusException(candidate);
      }
    }

    final payload = {
      'name': cleanName,
      'colleges': cleanColleges,
      'district': cleanDistrict,
      'state': cleanState,
      'pincode': cleanPin,
      'verified': false,
      'studentCount': 0,
      'programs': CampusModel.defaultPrograms,
      'divisions': <String>[],
      'createdBy': userId,
      'portalUrl': CampusModel.defaultPortalUrl,
      'portalButtonColor': 'default',
      'portalButtonText': '',
      'createdAt': FieldValue.serverTimestamp(),
    };

    final ref = await _firestore.collection('campuses').add(payload);
    return CampusModel(
      id: ref.id,
      name: cleanName,
      district: cleanDistrict,
      state: cleanState,
      pincode: cleanPin,
      colleges: cleanColleges,
      verified: false,
      studentCount: 0,
      programs: CampusModel.defaultPrograms,
      divisions: const [],
      createdBy: userId,
      portalUrl: CampusModel.defaultPortalUrl,
      portalButtonColor: 'default',
      portalButtonText: '',
    );
  }

  // ── Per-campus Programmes & Divisions ─────────────────────────────────────
  /// Starts with UG, PG, PhD, Diploma, Other and merges any custom/legacy
  /// programmes saved on the campus doc or used by campus users.
  Future<List<String>> fetchCampusPrograms(
    String campusId, {
    List<String> extraInclude = const [],
  }) async {
    final byLower = <String, String>{};
    void addItem(String raw) {
      final clean = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (clean.isNotEmpty) {
        byLower.putIfAbsent(clean.toLowerCase(), () => clean);
      }
    }

    for (final d in CampusModel.defaultPrograms) {
      addItem(d);
    }

    if (campusId.trim().isNotEmpty) {
      try {
        final campus = await getCampusById(campusId);
        if (campus != null) {
          for (final p in campus.programs) {
            addItem(p);
          }
        }
      } catch (_) {}
    }

    for (final p in extraInclude) {
      addItem(p);
    }

    // Keep defaults in their natural order first, then any additional entries sorted.
    final defaultsLower =
        CampusModel.defaultPrograms.map((e) => e.toLowerCase()).toSet();
    final head = <String>[
      for (final d in CampusModel.defaultPrograms)
        if (byLower.containsKey(d.toLowerCase())) byLower[d.toLowerCase()]!,
    ];
    final tail = byLower.entries
        .where((e) => !defaultsLower.contains(e.key))
        .map((e) => e.value)
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [...head, ...tail];
  }

  Future<void> ensureProgramSaved({
    required String campusId,
    required String program,
  }) async {
    final clean = program.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty || campusId.trim().isEmpty) return;
    try {
      await _firestore.collection('campuses').doc(campusId).update({
        'programs': FieldValue.arrayUnion([clean]),
      });
      _campusCache.remove(campusId.trim());
    } catch (_) {}
  }

  Future<List<String>> fetchCampusDivisions(String campusId) async {
    final byLower = <String, String>{};
    void addItem(String raw) {
      final clean = raw.trim().toUpperCase();
      if (clean.isNotEmpty) {
        byLower.putIfAbsent(clean.toLowerCase(), () => clean);
      }
    }

    final cleanCampus = campusId.trim();
    if (cleanCampus.isNotEmpty) {
      try {
        final campus = await getCampusById(cleanCampus);
        if (campus != null) {
          for (final d in campus.divisions) {
            addItem(d);
          }
        }
      } catch (_) {}
      // Include current user's already-cached division (0 Firestore reads)
      final selfUser = UserService().currentUser;
      if (selfUser != null && selfUser.campusId == cleanCampus) {
        addItem(selfUser.division);
      }
    }

    if (byLower.isEmpty) {
      return ['A', 'B', 'C', 'N/A'];
    }
    return byLower.values.toList()..sort();
  }

  Future<void> ensureDivisionSaved({
    required String campusId,
    required String division,
  }) async {
    final clean = division.trim().toUpperCase();
    if (clean.isEmpty || campusId.trim().isEmpty) return;
    try {
      await _firestore.collection('campuses').doc(campusId).update({
        'divisions': FieldValue.arrayUnion([clean]),
      });
      _campusCache.remove(campusId.trim());
    } catch (_) {}
  }

  // ── Admin Verification Request ────────────────────────────────────────────
  Future<void> submitAdminRequest({
    required String uid,
    required String campusId,
    required String campusName,
    required String applicantName,
    required String requestedRole,
    required String department,
    required String phone,
    required String email,
    required String notes,
  }) async {
    await _firestore.collection('admin_requests').add({
      'uid': uid,
      'campusId': campusId,
      'campusName': campusName,
      'applicantName': applicantName.trim(),
      'requestedRole': requestedRole.trim(),
      'department': department.trim(),
      'phone': phone.trim(),
      'email': email.trim(),
      'notes': notes.trim(),
      'status': 'pending',
      'requestedAt': FieldValue.serverTimestamp(),
    });
  }

  // ── Reconcile studentCount with the exact count inside My Campus ──────────
  Future<void> reconcileCampusStudentCount(
    String campusId,
    int exactCount,
  ) async {
    final clean = campusId.trim();
    if (clean.isEmpty) return;
    try {
      final safe = exactCount < 0 ? 0 : exactCount;
      await _firestore.collection('campuses').doc(clean).update({
        'studentCount': safe,
      });
      _campusCache.remove(clean);
    } catch (_) {}
  }

  Future<void> syncCampusCountFromLiveUsers(String campusId) async {
    final clean = campusId.trim();
    if (clean.isEmpty) return;
    try {
      final agg = await _firestore
          .collection('users')
          .where('campusId', isEqualTo: clean)
          .count()
          .get();
      await reconcileCampusStudentCount(clean, agg.count ?? 0);
    } catch (_) {}
  }

  Future<void> decrementStudentCountOnDelete(String campusId) async {
    final clean = campusId.trim();
    if (clean.isEmpty) return;
    try {
      // Count via aggregation index query while this user doc still exists,
      // avoiding downloading every user document in the campus.
      final agg = await _firestore
          .collection('users')
          .where('campusId', isEqualTo: clean)
          .count()
          .get();
      final next = ((agg.count ?? 1) - 1).clamp(0, 100000000);
      await reconcileCampusStudentCount(clean, next);
      return;
    } catch (_) {}
    try {
      await _firestore.collection('campuses').doc(clean).update({
        'studentCount': FieldValue.increment(-1),
      });
      _campusCache.remove(clean);
    } catch (_) {}
  }

  // ── Assign User Campus ────────────────────────────────────────────────────
  Future<void> updateUserCampus({
    required String userId,
    required CampusModel campus,
  }) async {
    try {
      final userRef = _firestore.collection('users').doc(userId);
      final userSnap = await userRef.get();
      final prevCampusId =
          userSnap.data()?['campusId']?.toString().trim() ?? '';

      await userRef.update({
        'campus': campus.name,
        'campusId': campus.id,
        'district': campus.district,
        'state': campus.state,
      });

      if (prevCampusId.isNotEmpty && prevCampusId != campus.id) {
        try {
          await _firestore.collection('campuses').doc(prevCampusId).update({
            'studentCount': FieldValue.increment(-1),
          });
        } catch (_) {}
      }

      // Now that users/{userId}.campusId == campus.id, same-campus read passes
      // rules and writes the exact member count shown inside My Campus.
      await syncCampusCountFromLiveUsers(campus.id);
    } catch (e) {
      throw Exception('Failed to update campus: $e');
    }
  }
}
