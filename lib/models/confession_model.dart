import 'package:cloud_firestore/cloud_firestore.dart';

class ConfessionModel {
  final String id;
  final String campusId;
  final String uid; // poster UID — stored but never shown to other users
  final String text;
  final String? translatedText;
  final String? language;
  final DateTime postedAt;
  final bool isActive;
  final int reportCount;
  final int commentsCount;

  const ConfessionModel({
    required this.id,
    required this.campusId,
    required this.uid,
    required this.text,
    this.translatedText,
    this.language,
    required this.postedAt,
    this.isActive = true,
    this.reportCount = 0,
    this.commentsCount = 0,
  });

  factory ConfessionModel.fromFirestore(DocumentSnapshot doc) {
    final d = doc.data() as Map<String, dynamic>;
    return ConfessionModel(
      id: doc.id,
      campusId: d['campusId']?.toString() ?? '',
      uid: d['uid']?.toString() ?? '',
      text: d['text']?.toString() ?? '',
      translatedText: d['translatedText']?.toString(),
      language: d['language']?.toString(),
      postedAt: (d['postedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      isActive: d['isActive'] as bool? ?? true,
      reportCount: (d['reportCount'] as num?)?.toInt() ?? 0,
      commentsCount: (d['commentsCount'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'campusId': campusId,
      'uid': uid,
      'text': text,
      if (translatedText != null) 'translatedText': translatedText,
      if (language != null) 'language': language,
      'postedAt': FieldValue.serverTimestamp(),
      'isActive': isActive,
      'reportCount': reportCount,
      'commentsCount': commentsCount,
    };
  }
}
