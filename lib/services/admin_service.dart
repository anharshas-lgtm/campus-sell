import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Manages authorized user UIDs and their role title tags loaded from
/// Firestore `board_admins/authorized`.
///
/// Supported schemas in `board_admins/authorized`:
/// - `roles`: Map<uid, roleTitle> (e.g. `{"uid123": "Faculty", "uid456": "CR"}`)
/// - `uids`: List<String> (legacy format; defaults to `"Admin"` if no role set)
/// - `members`: List<{uid, role}> (optional array format)
class AdminService {
  AdminService._();

  static final ValueNotifier<Map<String, String>> rolesNotifier =
      ValueNotifier<Map<String, String>>({});

  static StreamSubscription<User?>? _authSub;
  static StreamSubscription<DocumentSnapshot>? _docSub;
  static bool _initialized = false;

  /// Call once in main() after Firebase.initializeApp().
  static Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    await loadAdmins();

    _authSub ??=
        FirebaseAuth.instance.authStateChanges().listen((user) async {
      if (user != null) {
        _listenAuthorizedDoc();
      } else {
        await _docSub?.cancel();
        _docSub = null;
      }
    });

    if (FirebaseAuth.instance.currentUser != null) {
      _listenAuthorizedDoc();
    }
  }

  static void _listenAuthorizedDoc() {
    if (_docSub != null) return;
    _docSub = FirebaseFirestore.instance
        .collection('board_admins')
        .doc('authorized')
        .snapshots()
        .listen(
      (snap) => _applySnapshot(snap),
      onError: (e) {
        if (kDebugMode) debugPrint('⚠️ AdminService stream error: $e');
      },
    );
  }

  static Future<void> loadAdmins() async {
    try {
      final snap = await FirebaseFirestore.instance
          .collection('board_admins')
          .doc('authorized')
          .get();
      _applySnapshot(snap);
      if (kDebugMode) {
        debugPrint(
            '✅ Authorized UIDs loaded: ${rolesNotifier.value.length}');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ AdminService load warning: $e');
    }
  }

  static void _applySnapshot(DocumentSnapshot snap) {
    final parsed = <String, String>{};
    if (snap.exists) {
      final data = snap.data() as Map<String, dynamic>?;
      if (data != null) {
        // 1. Legacy `uids` array -> default label "Admin" (overridden by `roles` if given)
        final rawUids = data['uids'];
        if (rawUids is List) {
          for (final item in rawUids) {
            final uid = item?.toString().trim() ?? '';
            if (uid.isNotEmpty) parsed[uid] = 'Admin';
          }
        }

        // 2. `roles` map: { uid: "Faculty" / "CR" / ... }
        final rawRoles = data['roles'];
        if (rawRoles is Map) {
          rawRoles.forEach((k, v) {
            final uid = k?.toString().trim() ?? '';
            final role = v?.toString().trim() ?? '';
            if (uid.isNotEmpty) {
              parsed[uid] = role.isNotEmpty ? role : 'Admin';
            }
          });
        }

        // 3. Optional `members` list of { uid, role/title }
        final rawMembers = data['members'];
        if (rawMembers is List) {
          for (final m in rawMembers) {
            if (m is Map) {
              final uid = (m['uid'] ?? m['id'])?.toString().trim() ?? '';
              final role = (m['role'] ?? m['title'])?.toString().trim() ?? '';
              if (uid.isNotEmpty) {
                parsed[uid] = role.isNotEmpty ? role : 'Admin';
              }
            }
          }
        }
      }
    }
    rolesNotifier.value = Map.unmodifiable(parsed);
  }

  /// Returns true if [uid] is authorized (listed in `uids`, `roles`, or `members`).
  static bool isAdmin(String uid) {
    final clean = uid.trim();
    if (clean.isEmpty) return false;
    return rolesNotifier.value.containsKey(clean);
  }

  /// Returns the role tag title for [uid], or null if not authorized.
  static String? getRole(String uid) {
    final clean = uid.trim();
    if (clean.isEmpty) return null;
    final role = rolesNotifier.value[clean];
    if (role == null || role.trim().isEmpty) return null;
    return role.trim();
  }

  /// Force reload on demand.
  static Future<void> reload() => loadAdmins();
}
