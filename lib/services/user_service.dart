import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/user_model.dart';
import '../config/cloudinary_config.dart';
import '../widgets/user_avatar_with_badge.dart';

class UserService {
  static final UserService _instance = UserService._internal();
  factory UserService() => _instance;
  UserService._internal();

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  /// Single shared live subscription to the signed-in user's `users/{uid}` doc.
  /// All screens/services read from these notifiers instead of opening extra
  /// `.snapshots()` streams or firing redundant `.get()` reads.
  final ValueNotifier<UserModel?> currentUserNotifier = ValueNotifier(null);
  final ValueNotifier<Map<String, dynamic>?> currentUserDataNotifier =
      ValueNotifier(null);
  final ValueNotifier<bool> hasResolvedInitialSnapshot = ValueNotifier(false);

  String? _boundUid;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _selfSub;

  String? get boundUid => _boundUid;
  UserModel? get currentUser => currentUserNotifier.value;
  Map<String, dynamic>? get currentUserData => currentUserDataNotifier.value;

  void bindCurrentUser(String uid) {
    final clean = uid.trim();
    if (clean.isEmpty) {
      clearSession();
      return;
    }
    if (_boundUid == clean && _selfSub != null) return;

    _selfSub?.cancel();
    _boundUid = clean;
    hasResolvedInitialSnapshot.value = false;
    currentUserNotifier.value = null;
    currentUserDataNotifier.value = null;

    _selfSub = _firestore
        .collection('users')
        .doc(clean)
        .snapshots()
        .listen((snap) {
      if (snap.exists && snap.data() != null) {
        currentUserDataNotifier.value = snap.data();
        currentUserNotifier.value = UserModel.fromFirestore(snap);
      } else {
        currentUserDataNotifier.value = null;
        currentUserNotifier.value = null;
      }
      hasResolvedInitialSnapshot.value = true;
    }, onError: (_) {
      hasResolvedInitialSnapshot.value = true;
    });
  }

  void clearSession() {
    _selfSub?.cancel();
    _selfSub = null;
    _boundUid = null;
    currentUserNotifier.value = null;
    currentUserDataNotifier.value = null;
    hasResolvedInitialSnapshot.value = false;
  }

  /// Returns the cached raw user map for [uid] if already loaded by [bindCurrentUser],
  /// otherwise performs a single `.doc(uid).get()` fallback.
  Future<Map<String, dynamic>?> getCurrentUserDataOnce(String uid) async {
    final clean = uid.trim();
    if (clean.isEmpty) return null;
    if (_boundUid == clean && currentUserDataNotifier.value != null) {
      return currentUserDataNotifier.value;
    }
    try {
      final snap = await _firestore.collection('users').doc(clean).get();
      if (!snap.exists) return null;
      final data = snap.data();
      if (_boundUid == clean && data != null) {
        currentUserDataNotifier.value = data;
        currentUserNotifier.value = UserModel.fromFirestore(snap);
        hasResolvedInitialSnapshot.value = true;
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  Stream<UserModel?> streamUserProfile(String userId) {
    return _firestore
        .collection('users')
        .doc(userId)
        .snapshots()
        .map((doc) => doc.exists ? UserModel.fromFirestore(doc) : null);
  }

  Future<UserModel?> getUserProfile(String userId) async {
    try {
      final doc =
      await _firestore.collection('users').doc(userId).get();
      if (!doc.exists) return null;
      return UserModel.fromFirestore(doc);
    } catch (e) {
      throw Exception('Failed to fetch profile: $e');
    }
  }

  Future<void> updateUserProfile({
    required String userId,
    required String name,
    required String program,
    required String department,
    required String year,
    String division = '',
  }) async {
    try {
      await _firestore.collection('users').doc(userId).update({
        'name': name.trim(),
        'program': program.trim(),
        'department': department.trim(),
        'year': year.trim(),
        'division': division.trim(),
      });
    } catch (e) {
      throw Exception('Failed to update profile: $e');
    }
  }

  // ── Check if profile is complete ─────────────────────────────────────────
  bool isProfileComplete(UserModel profile) {
    return profile.name.isNotEmpty &&
        profile.program.isNotEmpty &&
        profile.department.isNotEmpty &&
        profile.year.isNotEmpty;
  }

  // ── Upload heavily compressed profile picture to Cloudinary ───────────────
  Future<String> uploadProfilePhoto(File imageFile, String userId) async {
    Uint8List? compressed;
    String ext = 'webp';
    try {
      compressed = await FlutterImageCompress.compressWithFile(
        imageFile.absolute.path,
        minWidth: 128,
        minHeight: 128,
        quality: 35,
        keepExif: false,
        format: CompressFormat.webp,
      );
    } catch (_) {
      compressed = null;
    }

    if (compressed == null) {
      ext = 'jpg';
      try {
        compressed = await FlutterImageCompress.compressWithFile(
          imageFile.absolute.path,
          minWidth: 128,
          minHeight: 128,
          quality: 35,
          keepExif: false,
          format: CompressFormat.jpeg,
        );
      } catch (_) {
        compressed = null;
      }
    }

    final bytes = compressed ?? await imageFile.readAsBytes();
    final uri = Uri.parse(CloudinaryConfig.uploadUrl);
    final uniquePublicId =
        'profile_${userId}_${DateTime.now().millisecondsSinceEpoch}';

    final request = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = CloudinaryConfig.uploadPreset
      ..fields['public_id'] = uniquePublicId
      ..files.add(http.MultipartFile.fromBytes(
        'file',
        bytes,
        filename: '$uniquePublicId.$ext',
      ));

    final response = await request.send();

    if (response.statusCode == 200) {
      final responseData = await response.stream.toBytes();
      final jsonData = json.decode(utf8.decode(responseData));
      return jsonData['secure_url'] as String;
    } else {
      throw Exception('Photo upload failed: ${response.statusCode}');
    }
  }

  // ── Save photo URL to Firestore ───────────────────────────────────────────
  Future<void> updateProfilePhoto({
    required String userId,
    required String photoUrl,
  }) async {
    try {
      await _firestore.collection('users').doc(userId).update({
        'photoUrl': photoUrl,
      });
      await UserAvatarWithBadge.updateLivePhoto(userId, photoUrl);
    } catch (e) {
      throw Exception('Failed to update photo: $e');
    }
  }
}