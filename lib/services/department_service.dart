import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'user_service.dart';

/// Shared dynamic department registry per campus.
/// Reads from the dedicated `departments` collection with an in-memory TTL
/// cache so opening profile/post screens avoids full-campus `users` scans.
class DepartmentService {
  static final DepartmentService _instance = DepartmentService._internal();
  factory DepartmentService() => _instance;
  DepartmentService._internal();

  static const Duration _cacheTtl = Duration(minutes: 10);
  static final Map<String, ({List<String> list, DateTime fetchedAt})> _cache =
      {};

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static void clearCache() => _cache.clear();

  static String normalizeLabel(String raw) =>
      raw.trim().replaceAll(RegExp(r'\s+'), ' ');

  static String _slug(String value) =>
      normalizeLabel(value).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');

  void _addName(Map<String, String> byLower, dynamic raw) {
    if (raw is! String) return;
    final name = normalizeLabel(raw);
    if (name.isNotEmpty) {
      byLower.putIfAbsent(name.toLowerCase(), () => name);
    }
  }

  /// Fetches sorted unique departments for [campusId] from `departments`
  /// (cached for [_cacheTtl]).
  Future<List<String>> fetchDepartments(
    String campusId, {
    bool forceRefresh = false,
  }) async {
    final cleanCampus = campusId.trim();
    if (cleanCampus.isEmpty) return [];

    if (!forceRefresh) {
      final cached = _cache[cleanCampus];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) < _cacheTtl) {
        return List<String>.from(cached.list);
      }
    }

    final Map<String, String> byLower = {};

    // 1. Primary shared departments collection
    try {
      final deptSnap = await _db
          .collection('departments')
          .where('campusId', isEqualTo: cleanCampus)
          .get();
      for (final doc in deptSnap.docs) {
        _addName(byLower, doc.data()['name']);
      }
    } catch (_) {}

    // 2. Include current user's already-cached department (0 Firestore reads)
    final selfUser = UserService().currentUser;
    if (selfUser != null && selfUser.campusId == cleanCampus) {
      _addName(byLower, selfUser.department);
    }

    // 3. One-time lightweight fallback for legacy campuses with no `departments` docs
    if (byLower.isEmpty) {
      try {
        final postsSnap = await _db
            .collection('board_posts')
            .where('campusId', isEqualTo: cleanCampus)
            .limit(30)
            .get();
        for (final doc in postsSnap.docs) {
          final d = doc.data();
          _addName(byLower, d['postedByDepartment']);
          final targets = d['targetDepartments'];
          if (targets is List) {
            for (final t in targets) {
              _addName(byLower, t);
            }
          }
        }
      } catch (_) {}

      try {
        final adsSnap = await _db
            .collection('ads')
            .where('campusId', isEqualTo: cleanCampus)
            .limit(30)
            .get();
        for (final doc in adsSnap.docs) {
          _addName(byLower, doc.data()['postedByDepartment']);
        }
      } catch (_) {}
    }

    final list = byLower.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    _cache[cleanCampus] = (list: list, fetchedAt: DateTime.now());
    return List<String>.from(list);
  }

  /// Ensures [rawName] is stored in `departments` (reusing existing case if
  /// a case-insensitive match already exists) and returns the canonical label.
  Future<String> ensureDepartmentSaved({
    required String campusId,
    required String rawName,
  }) async {
    final clean = normalizeLabel(rawName);
    final cleanCampus = campusId.trim();
    if (clean.isEmpty || cleanCampus.isEmpty) return clean;

    final existing = await fetchDepartments(cleanCampus);
    final match = existing.where(
      (d) => d.toLowerCase() == clean.toLowerCase(),
    );
    if (match.isNotEmpty) {
      return match.first;
    }

    try {
      final docId = '${_slug(cleanCampus)}__${_slug(clean)}';
      await _db.collection('departments').doc(docId).set({
        'campusId': cleanCampus,
        'name': clean,
        'nameLower': clean.toLowerCase(),
        'createdBy': FirebaseAuth.instance.currentUser?.uid ?? '',
        'createdAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {
      // Non-fatal if Firestore rule for `departments` is still pending
    }

    final updated = [...existing, clean]
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    _cache[cleanCampus] = (list: updated, fetchedAt: DateTime.now());
    return clean;
  }
}
