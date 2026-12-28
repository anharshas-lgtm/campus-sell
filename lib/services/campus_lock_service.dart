import 'package:cloud_firestore/cloud_firestore.dart';

class LockedCampusInfo {
  final String campusId;
  final String campus;
  final String district;
  final String state;

  const LockedCampusInfo({
    required this.campusId,
    required this.campus,
    required this.district,
    required this.state,
  });
}

/// Persists deleted user's campus binding keyed by normalized email and phone
/// so re-creating/re-logging into an account cannot switch campuses.
class CampusLockService {
  CampusLockService._();

  static final FirebaseFirestore _db = FirebaseFirestore.instance;

  static String? _emailDocId(String? email) {
    final clean = (email ?? '').trim().toLowerCase();
    if (clean.isEmpty) return null;
    final encoded = Uri.encodeComponent(clean).replaceAll('.', '%2E');
    return 'email_$encoded';
  }

  static String? _phoneDocId(String? phone) {
    final clean = (phone ?? '').trim().replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (clean.isEmpty) return null;
    final encoded = Uri.encodeComponent(clean).replaceAll('.', '%2E');
    return 'phone_$encoded';
  }

  static Future<void> recordDeletedAccountCampus({
    required String uid,
    required String? email,
    required String? phone,
    required String campusId,
    required String campus,
    required String district,
    required String state,
  }) async {
    if (campusId.trim().isEmpty || campus.trim().isEmpty) return;

    final cleanEmail = (email ?? '').trim().toLowerCase();
    final cleanPhone = (phone ?? '').trim().replaceAll(RegExp(r'[\s\-\(\)]'), '');

    final data = <String, dynamic>{
      'uid': uid,
      'email': cleanEmail,
      'phone': cleanPhone,
      'campusId': campusId.trim(),
      'campus': campus.trim(),
      'district': district.trim(),
      'state': state.trim(),
      'deletedAt': FieldValue.serverTimestamp(),
    };

    final docIds = <String>{
      if (_emailDocId(cleanEmail) != null) _emailDocId(cleanEmail)!,
      if (_phoneDocId(cleanPhone) != null) _phoneDocId(cleanPhone)!,
      if (cleanEmail.isEmpty && cleanPhone.isEmpty) 'uid_$uid',
    };

    for (final docId in docIds) {
      try {
        await _db
            .collection('campus_locks')
            .doc(docId)
            .set(data, SetOptions(merge: true));
      } catch (_) {}
    }
  }

  static Future<LockedCampusInfo?> findLockedCampus({
    String? email,
    String? phone,
  }) async {
    final candidates = <String>[
      if (_emailDocId(email) != null) _emailDocId(email)!,
      if (_phoneDocId(phone) != null) _phoneDocId(phone)!,
    ];
    for (final docId in candidates) {
      try {
        final doc = await _db.collection('campus_locks').doc(docId).get();
        if (!doc.exists) continue;
        final d = doc.data();
        if (d == null) continue;
        final cid = (d['campusId'] ?? '').toString().trim();
        final cname = (d['campus'] ?? '').toString().trim();
        if (cid.isEmpty || cname.isEmpty) continue;
        return LockedCampusInfo(
          campusId: cid,
          campus: cname,
          district: (d['district'] ?? '').toString().trim(),
          state: (d['state'] ?? '').toString().trim(),
        );
      } catch (_) {}
    }
    return null;
  }
}
