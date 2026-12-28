import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/confession_model.dart';

class ConfessionService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  // ── Confessions stream ────────────────────────────────────────────────────
  // Fetches newest batch and reverses to chronological order (oldest → newest)
  // so scrolling down advances to newer posts and the most newest stays last.
  Stream<List<ConfessionModel>> fetchConfessions(String campusId) {
    return _db
        .collection('confessions')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .limit(200)
        .snapshots()
        .map((snap) =>
            snap.docs.map(ConfessionModel.fromFirestore).toList().reversed.toList());
  }

  // ── Post confession ───────────────────────────────────────────────────────
  Future<String> postConfession({
    required String campusId,
    required String uid,
    required String text,
    String? translatedText,
    String? language,
  }) async {
    final ref = await _db.collection('confessions').add({
      'campusId': campusId,
      'uid': uid,
      'text': text.trim(),
      if (translatedText != null && translatedText.isNotEmpty)
        'translatedText': translatedText,
      if (language != null) 'language': language,
      'postedAt': FieldValue.serverTimestamp(),
      'isActive': true,
      'reportCount': 0,
      'commentsCount': 0,
    });
    return ref.id;
  }

  // ── Report confession ─────────────────────────────────────────────────────
  Future<void> reportConfession({
    required String confessionId,
    required String reportedBy,
    required String reason,
  }) async {
    final batch = _db.batch();
    final reportRef = _db
        .collection('confessions')
        .doc(confessionId)
        .collection('reports')
        .doc(reportedBy);
    batch.set(reportRef, {
      'reason': reason,
      'reportedBy': reportedBy,
      'reportedAt': FieldValue.serverTimestamp(),
    });
    batch.update(
      _db.collection('confessions').doc(confessionId),
      {'reportCount': FieldValue.increment(1)},
    );
    await batch.commit();
  }

  // ── Delete (admin) ────────────────────────────────────────────────────────
  Future<void> deleteConfession(String id) async {
    await _db.collection('confessions').doc(id).update({'isActive': false});
  }

  // ── Comments ──────────────────────────────────────────────────────────────
  Stream<QuerySnapshot> streamComments(String confessionId) {
    return _db
        .collection('confessions')
        .doc(confessionId)
        .collection('comments')
        .orderBy('postedAt', descending: false)
        .snapshots();
  }

  Future<void> addComment({
    required String confessionId,
    required String text,
    required String uid,
  }) async {
    final batch = _db.batch();
    final ref = _db
        .collection('confessions')
        .doc(confessionId)
        .collection('comments')
        .doc();
    batch.set(ref, {
      'text': text.trim(),
      'uid': uid,
      'postedAt': FieldValue.serverTimestamp(),
    });
    batch.update(
      _db.collection('confessions').doc(confessionId),
      {'commentsCount': FieldValue.increment(1)},
    );
    await batch.commit();
  }

  Future<void> deleteComment({
    required String confessionId,
    required String commentId,
  }) async {
    final batch = _db.batch();
    batch.delete(_db
        .collection('confessions')
        .doc(confessionId)
        .collection('comments')
        .doc(commentId));
    batch.update(
      _db.collection('confessions').doc(confessionId),
      {'commentsCount': FieldValue.increment(-1)},
    );
    await batch.commit();
  }

  Future<void> reportComment({
    required String confessionId,
    required String commentId,
    required String reportedBy,
    required String reason,
  }) async {
    final commentRef = _db
        .collection('confessions')
        .doc(confessionId)
        .collection('comments')
        .doc(commentId);
    final batch = _db.batch();
    batch.set(commentRef.collection('reports').doc(reportedBy), {
      'reason': reason,
      'reportedBy': reportedBy,
      'reportedAt': FieldValue.serverTimestamp(),
    });
    batch.update(commentRef, {'reportCount': FieldValue.increment(1)});
    await batch.commit();
  }

  // ── T&C acceptance ────────────────────────────────────────────────────────
  Future<bool> hasAcceptedTerms(String uid) async {
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .get();
    return doc.data()?['confessionTermsAccepted'] == true;
  }

  Future<void> acceptTerms(String uid) async {
    await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .update({'confessionTermsAccepted': true});
  }
}
