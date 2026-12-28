import 'dart:io';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import '../config/cloudinary_config.dart';
import '../constants/board_constants.dart';
import '../models/board_post_model.dart';
import 'groq_service.dart';

/// Result of a single paginated board posts query.
class BoardPostsPage {
  final List<BoardPostModel> posts;
  final DocumentSnapshot? lastDoc;
  final bool hasMore;

  const BoardPostsPage({
    required this.posts,
    required this.lastDoc,
    required this.hasMore,
  });
}

class BoardService {
  static final ValueNotifier<int> boardRevision = ValueNotifier<int>(0);
  static const _pdfCompressChannel =
      MethodChannel('com.company.campusmart/pdf_compress');
  final _db = FirebaseFirestore.instance;

  /// Compresses a PDF via native Android PDF re-encoding when it yields a
  /// smaller file; returns the original [file] unchanged if unsupported or if
  /// compression does not reduce size. Never re-compresses `cmp_pdf_*.pdf`.
  static Future<File> compressPdf(File file) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return file;
    }
    final name = file.path.split('/').last;
    if (name.startsWith('cmp_pdf_')) return file;
    try {
      final outPath = await _pdfCompressChannel.invokeMethod<String>(
        'compressPdf',
        {'path': file.path},
      );
      if (outPath != null && outPath.isNotEmpty) {
        final outFile = File(outPath);
        if (await outFile.exists() &&
            await outFile.length() < await file.length()) {
          return outFile;
        }
      }
    } catch (_) {}
    return file;
  }

  /// Renders up to [maxPages] pages of [file] into temporary JPEG files on
  /// Android via `PdfRenderer` and returns `(pageCount, paths)`.
  static Future<({int pageCount, List<String> paths})> renderPdfPages(
    File file, {
    int maxPages = 2,
    int maxLongEdge = 1500,
    int quality = 82,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return (pageCount: 0, paths: const <String>[]);
    }
    try {
      final res = await _pdfCompressChannel.invokeMapMethod<String, dynamic>(
        'renderPdfPages',
        {
          'path': file.path,
          'maxPages': maxPages,
          'maxLongEdge': maxLongEdge,
          'quality': quality,
        },
      );
      if (res == null) {
        return (pageCount: 0, paths: const <String>[]);
      }
      final pageCount = (res['pageCount'] as num?)?.toInt() ?? 0;
      final paths = (res['paths'] as List?)
              ?.map((e) => e.toString())
              .where((p) => p.isNotEmpty)
              .toList() ??
          const <String>[];
      return (pageCount: pageCount, paths: paths);
    } catch (e) {
      debugPrint('renderPdfPages error: $e');
      return (pageCount: 0, paths: const <String>[]);
    }
  }

  /// Extracts text locally on-device from image paths using Android ML Kit OCR.
  static Future<String> extractTextOcr(List<String> imagePaths) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return '';
    }
    final validPaths = imagePaths.where((p) => p.isNotEmpty).toList();
    if (validPaths.isEmpty) return '';
    try {
      final res = await _pdfCompressChannel.invokeMethod<String>(
        'recognizeTextOcr',
        {'paths': validPaths},
      );
      return res?.trim() ?? '';
    } catch (e) {
      debugPrint('extractTextOcr error: $e');
      return '';
    }
  }

  // ── Cloudinary raw-upload endpoint (for non-image files) ──────────────────
  static String get _rawUploadUrl =>
      'https://api.cloudinary.com/v1_1/${CloudinaryConfig.cloudName}/raw/upload';

  // ── Image compression ─────────────────────────────────────────────────────
  static const int _targetSize  = 1280;
  static const int _quality     = 82;
  static const int _skipBelowKb = 200;

  // ── Streams ───────────────────────────────────────────────────────────────

  /// All active posts for a campus, newest first.
  Stream<List<BoardPostModel>> fetchBoardPosts(String campusId) {
    return _db
        .collection('board_posts')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .snapshots()
        .map((s) => s.docs.map(BoardPostModel.fromFirestore).toList());
  }

  /// Fetches a single cursor-paginated batch of active campus board posts.
  /// Requests `limit + 1` documents so [hasMore] is known without an extra read.
  Future<BoardPostsPage> fetchBoardPostsPage({
    required String campusId,
    int limit = 10,
    DocumentSnapshot? startAfter,
  }) async {
    Query<Map<String, dynamic>> query = _db
        .collection('board_posts')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true);

    if (startAfter != null) {
      query = query.startAfterDocument(startAfter);
    }

    final snapshotFuture = query.limit(limit + 1).get();
    final pinnedFuture = startAfter == null
        ? fetchActivePinnedPosts(campusId)
        : Future.value(const <BoardPostModel>[]);

    final results = await Future.wait([snapshotFuture, pinnedFuture]);
    final snapshot = results[0] as QuerySnapshot<Map<String, dynamic>>;
    final pinned = results[1] as List<BoardPostModel>;

    final docs = snapshot.docs;
    final hasMore = docs.length > limit;
    final pageDocs = hasMore ? docs.sublist(0, limit) : docs;
    final pagePosts = pageDocs.map(BoardPostModel.fromFirestore).toList();

    final mergedPosts = pinned.isEmpty
        ? pagePosts
        : <BoardPostModel>[
            ...pinned,
            ...pagePosts.where((p) => !pinned.any((pin) => pin.id == p.id)),
          ];

    return BoardPostsPage(
      posts: mergedPosts,
      lastDoc: pageDocs.isNotEmpty ? pageDocs.last : null,
      hasMore: hasMore,
    );
  }

  /// Queries all currently active (non-expired) boosted/pinned posts using
  /// Firestore's single-field index on `pinnedUntil`, filtered client-side by campus.
  Future<List<BoardPostModel>> fetchActivePinnedPosts(String campusId) async {
    try {
      final snap = await _db
          .collection('board_posts')
          .where('pinnedUntil', isGreaterThan: Timestamp.now())
          .limit(20)
          .get();
      final now = DateTime.now();
      final posts = snap.docs
          .map(BoardPostModel.fromFirestore)
          .where((p) =>
              p.campusId == campusId &&
              p.isActive &&
              !p.manualExpired &&
              p.pinnedUntil != null &&
              p.pinnedUntil!.isAfter(now))
          .toList();
      posts.sort(
        (a, b) => (b.pinnedAt ?? DateTime(2000))
            .compareTo(a.pinnedAt ?? DateTime(2000)),
      );
      return posts;
    } catch (e) {
      debugPrint('fetchActivePinnedPosts error: $e');
      return const [];
    }
  }

  /// Posts by the current user.
  Stream<List<BoardPostModel>> fetchUserPosts(String userId) {
    return _db
        .collection('board_posts')
        .where('postedBy', isEqualTo: userId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .snapshots()
        .map((s) => s.docs.map(BoardPostModel.fromFirestore).toList());
  }

  // ── CRUD ──────────────────────────────────────────────────────────────────

  Future<String> createPost(BoardPostModel post) async {
    final ref = await _db.collection('board_posts').add(post.toMap());
    boardRevision.value++;
    return ref.id;
  }

  Future<void> updatePost(String postId, Map<String, dynamic> data) async {
    data['editedAt'] = FieldValue.serverTimestamp();
    await _db.collection('board_posts').doc(postId).update(data);
    boardRevision.value++;
  }

  /// Soft delete — sets isActive = false (owner action).
  Future<void> deactivatePost(String postId) async {
    await _db
        .collection('board_posts')
        .doc(postId)
        .update({'isActive': false});
    boardRevision.value++;
  }

  /// Hard delete (admin only).
  Future<void> deletePost(String postId) async {
    await _db.collection('board_posts').doc(postId).delete();
    boardRevision.value++;
  }

  Future<void> reportPost({
    required String postId,
    required String reportedBy,
    required String reason,
  }) async {
    await _db.collection('board_reports').add({
      'postId': postId,
      'reportedBy': reportedBy,
      'reason': reason,
      'reportedAt': FieldValue.serverTimestamp(),
    });
  }

  // ── File validation ───────────────────────────────────────────────────────

  static String? validateFiles(List<PlatformFile> files) {
    if (files.length > kMaxFileCount) {
      return 'Maximum $kMaxFileCount files allowed.';
    }
    for (final f in files) {
      if (f.size > kMaxFileSizeBytes) {
        return '${f.name} exceeds the 5 MB limit.';
      }
    }
    return null;
  }

  // ── Cloudinary upload helpers ─────────────────────────────────────────────

  Future<String> _uploadImage(File file) async {
    final sizeKb = await file.length() ~/ 1024;
    Uint8List bytes;

    if (sizeKb > _skipBelowKb) {
      final compressed = await FlutterImageCompress.compressWithFile(
        file.absolute.path,
        minWidth: _targetSize,
        minHeight: _targetSize,
        quality: _quality,
        keepExif: false,
      );
      bytes = compressed ?? await file.readAsBytes();
    } else {
      bytes = await file.readAsBytes();
    }

    final uri = Uri.parse(
        'https://api.cloudinary.com/v1_1/${CloudinaryConfig.cloudName}/image/upload');
    final req = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = CloudinaryConfig.uploadPreset
      ..files.add(http.MultipartFile.fromBytes('file', bytes,
          filename: file.path.split('/').last));
    final res = await req.send();
    if (res.statusCode == 200) {
      final data = jsonDecode(utf8.decode(await res.stream.toBytes()));
      return data['secure_url'] as String;
    }
    throw Exception('Image upload failed: ${res.statusCode}');
  }

  Future<String> _uploadRawFile(File file, String filename) async {
    final uri = Uri.parse(_rawUploadUrl);
    final req = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = CloudinaryConfig.uploadPreset
      ..files.add(await http.MultipartFile.fromPath('file', file.path,
          filename: filename));
    final res = await req.send();
    if (res.statusCode == 200) {
      final data = jsonDecode(utf8.decode(await res.stream.toBytes()));
      return data['secure_url'] as String;
    }
    final errBody = utf8.decode(await res.stream.toBytes());
    throw Exception('File upload failed (${res.statusCode}): $errBody');
  }

  Future<({List<BoardAttachment> attachments, String? imageUrl})> uploadFiles(
      List<PlatformFile> files) async {
    final attachments = <BoardAttachment>[];
    String? imageUrl;

    for (final f in files) {
      if (f.path == null) continue;
      final file = File(f.path!);
      final ext = f.extension?.toLowerCase() ?? '';
      final isImage = ['jpg', 'jpeg', 'png', 'webp', 'gif'].contains(ext);
      final isPdf   = ext == 'pdf';
      final isWord  = ['doc', 'docx'].contains(ext);

      var uploadFile = file;
      String type;
      String url;
      if (isImage) {
        type = 'image';
        url = await _uploadImage(file);
        imageUrl ??= url;
      } else if (isPdf) {
        type = 'pdf';
        uploadFile = await compressPdf(file);
        url = await _uploadRawFile(uploadFile, f.name);
      } else if (isWord) {
        type = 'word';
        url = await _uploadRawFile(uploadFile, f.name);
      } else {
        type = 'other';
        url = await _uploadRawFile(uploadFile, f.name);
      }

      final uploadedSizeBytes = await uploadFile.length();
      attachments.add(BoardAttachment(
        name: f.name,
        url: url,
        type: type,
        sizeKb: (uploadedSizeBytes / 1024).round(),
      ));
    }
    return (attachments: attachments, imageUrl: imageUrl);
  }

  // ── Full post submission ──────────────────────────────────────────────────

  Future<String> submitPost({
    required String rawContent,
    required String campusId,
    required String postedBy,
    required String postedByName,
    String? postedByPhotoUrl,
    String? postedByRole,
    String? postedByProgram,
    String? postedByDepartment,
    String? postedByYear,
    required String? userSelectedCategory,
    required List<PlatformFile> files,
    BoardPostModel? existingPost, // non-null = edit mode
    bool replaceExistingAttachments = false,
    List<BoardAttachment>? retainedAttachments,
    String? retainedImageUrl,
    // Manual mode fields (skip AI if provided)
    GroqResult? manualData,
    BoardPoll? poll,
    List<String> targetPrograms = const [],
    List<String> targetDepartments = const [],
    List<String> targetYears = const [],
  }) async {
    // 1. Upload files
    final uploaded = files.isNotEmpty
        ? await uploadFiles(files)
        : (attachments: <BoardAttachment>[], imageUrl: null as String?);

    final String? cleanRetainedImage =
        (retainedImageUrl != null && retainedImageUrl.trim().isNotEmpty)
            ? retainedImageUrl.trim()
            : null;
    final finalImageUrl = replaceExistingAttachments
        ? (uploaded.imageUrl ?? cleanRetainedImage)
        : (uploaded.imageUrl ?? existingPost?.imageUrl);
    final allAttachments = [
      ...(replaceExistingAttachments
          ? (retainedAttachments ?? const <BoardAttachment>[])
          : (existingPost?.attachments ?? const <BoardAttachment>[])),
      ...uploaded.attachments,
    ];

    // 2. AI analysis (or use pre-built manual data)
    final groq = manualData ??
        await GroqService().analysePost(
          rawText: rawContent,
          userCategory: userSelectedCategory,
        );

    if (kDebugMode) {
      debugPrint(groq.usedFallback
          ? '⚠️ Using fallback post data'
          : '✅ AI analysis succeeded');
    }

    final preservedVotes = (poll != null &&
            existingPost?.poll != null &&
            existingPost!.poll!.options.length == poll.options.length)
        ? existingPost.pollVotes
        : const <String, int>{};

    // 3. Build flat model
    final post = BoardPostModel(
      id: existingPost?.id ?? '',
      campusId: campusId,
      category: groq.category,
      urgencyLevel: groq.urgencyLevel,
      isImportant: groq.isImportant,
      title: groq.title,
      summary: groq.summary,
      details: groq.details,
      rawContent: rawContent,
      eventDate: groq.eventDate,
      eventTime: groq.eventTime,
      deadlineAt: groq.deadlineAt,
      deadlineTime: groq.deadlineTime,
      venue: groq.venue,
      contactName: groq.contactName,
      contactPhone: groq.contactPhone,
      contactEmail: groq.contactEmail,
      links: groq.links,
      tables: groq.tables,
      poll: poll,
      pollVotes: preservedVotes,
      attachments: allAttachments,
      imageUrl: finalImageUrl,
      tags: groq.tags,
      targetPrograms: targetPrograms,
      targetDepartments: targetDepartments,
      targetYears: targetYears,
      postedBy: postedBy,
      postedByName: postedByName,
      postedByPhotoUrl: postedByPhotoUrl ?? existingPost?.postedByPhotoUrl,
      postedByRole: postedByRole ?? existingPost?.postedByRole,
      postedByProgram: postedByProgram,
      postedByDepartment: postedByDepartment,
      postedByYear: postedByYear,
      manualExpired: existingPost?.manualExpired ?? false,
      commentsCount: existingPost?.commentsCount ?? 0,
      updates: existingPost?.updates ?? const [],
      pinnedAt: existingPost?.pinnedAt,
      pinnedUntil: existingPost?.pinnedUntil,
      pinnedBy: existingPost?.pinnedBy,
    );

    // 4. Write to Firestore
    if (existingPost != null) {
      final map = post.toMap()..remove('postedAt');
      await updatePost(existingPost.id, map);
      return existingPost.id;
    } else {
      return createPost(post);
    }
  }

  /// Records or updates a student's vote for [optionIndex] on a board poll.
  Future<void> votePoll({
    required String postId,
    required String uid,
    required int optionIndex,
  }) async {
    await _db.collection('board_posts').doc(postId).update({
      'pollVotes.$uid': optionIndex,
    });
    boardRevision.value++;
  }

  // ── Watch / Keep-Notified ─────────────────────────────────────────────────

  Future<void> toggleWatchPost({
    required String uid,
    required String postId,
    required bool watch,
  }) async {
    await _db.collection('users').doc(uid).set({
      'watchedBoardPosts': watch
          ? FieldValue.arrayUnion([postId])
          : FieldValue.arrayRemove([postId]),
    }, SetOptions(merge: true));
  }

  // ── Post Updates & Manual Expiry ──────────────────────────────────────────

  Future<({DateTime? pinnedAt, DateTime? pinnedUntil})> setPostPinned({
    required String postId,
    required bool pinned,
    required String adminUid,
    Duration duration = const Duration(days: 1),
  }) async {
    if (pinned) {
      final now = DateTime.now();
      final until = now.add(duration);
      await _db.collection('board_posts').doc(postId).update({
        'pinnedAt': Timestamp.fromDate(now),
        'pinnedUntil': Timestamp.fromDate(until),
        'pinnedBy': adminUid,
        'editedAt': FieldValue.serverTimestamp(),
      });
      boardRevision.value++;
      return (pinnedAt: now, pinnedUntil: until);
    } else {
      await _db.collection('board_posts').doc(postId).update({
        'pinnedAt': null,
        'pinnedUntil': null,
        'pinnedBy': null,
        'editedAt': FieldValue.serverTimestamp(),
      });
      boardRevision.value++;
      return (pinnedAt: null, pinnedUntil: null);
    }
  }

  Future<void> setManualExpired({
    required String postId,
    required bool expired,
  }) async {
    await _db.collection('board_posts').doc(postId).update({
      'manualExpired': expired,
      'editedAt': FieldValue.serverTimestamp(),
    });
    boardRevision.value++;
  }

  Future<void> addPostUpdate({
    required BoardPostModel post,
    required String content,
    required String uid,
    required String authorName,
  }) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty) return;

    final entry = BoardPostUpdate(
      content: trimmed,
      postedBy: uid,
      postedByName: authorName,
      postedAt: DateTime.now(),
    );

    final updatedList = [entry, ...post.updates];
    await _db.collection('board_posts').doc(post.id).update({
      'updates': updatedList.map((u) => u.toMap()).toList(),
      'editedAt': FieldValue.serverTimestamp(),
    });
    boardRevision.value++;

    // Write notification event doc (best-effort) so Cloud Function notifies watchers.
    try {
      await _db
          .collection('board_posts')
          .doc(post.id)
          .collection('updates')
          .add({
        'postId': post.id,
        'postTitle': post.title,
        'campusId': post.campusId,
        'category': post.category,
        'content': trimmed,
        'postedBy': uid,
        'postedByName': authorName,
        'postedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {}
  }

  // ── Comments (Popup Sheet) ────────────────────────────────────────────────

  Stream<QuerySnapshot<Map<String, dynamic>>> streamComments(String postId) {
    return _db
        .collection('board_posts')
        .doc(postId)
        .collection('comments')
        .orderBy('postedAt', descending: false)
        .snapshots();
  }

  Future<void> addComment({
    required BoardPostModel post,
    required String text,
    required String uid,
    required String authorName,
    String? authorPhotoUrl,
    String? authorRole,
    String? authorProgram,
    String? authorDepartment,
    String? authorYear,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    await _db
        .collection('board_posts')
        .doc(post.id)
        .collection('comments')
        .add({
      'postId': post.id,
      'postTitle': post.title,
      'postOwnerUid': post.postedBy,
      'campusId': post.campusId,
      'category': post.category,
      'text': trimmed,
      'uid': uid,
      'authorName': authorName,
      'authorPhotoUrl': authorPhotoUrl,
      'authorRole': authorRole,
      'authorProgram': authorProgram,
      'authorDepartment': authorDepartment,
      'authorYear': authorYear,
      'postedAt': FieldValue.serverTimestamp(),
    });

    try {
      await _db.collection('board_posts').doc(post.id).update({
        'commentsCount': FieldValue.increment(1),
      });
    } catch (_) {}
  }

  Future<void> deleteComment({
    required String postId,
    required String commentId,
  }) async {
    await _db
        .collection('board_posts')
        .doc(postId)
        .collection('comments')
        .doc(commentId)
        .delete();
    try {
      await _db.collection('board_posts').doc(postId).update({
        'commentsCount': FieldValue.increment(-1),
      });
    } catch (_) {}
  }
}
