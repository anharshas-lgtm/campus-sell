import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../models/ad_model.dart';
import '../config/cloudinary_config.dart';

/// Thrown when an ad image upload fails. [retryable] marks transient failures
/// (server errors, rate limiting) that are worth another attempt.
class AdUploadException implements Exception {
  final String message;
  final bool retryable;

  const AdUploadException(this.message, {this.retryable = false});

  @override
  String toString() => message;
}

class AdService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // ── Image compression settings (light compression) ──────────────────────
  // The compress package treats these as target/minimum dimensions, so the
  // shorter side ends up around this value. Raise it for sharper images.
  static const int _targetSize = 1280;
  static const int _quality = 85;
  // Images already smaller than this are uploaded as they are.
  static const int _skipBelowBytes = 300 * 1024;
  static const int _maxImages = 3;

  // ── Upload settings ─────────────────────────────────────────────────────
  // Generous on purpose (slow mobile data), but a dead connection should fail
  // instead of leaving the post button spinning forever.
  static const Duration _uploadTimeout = Duration(minutes: 2);
  // One automatic retry for transient failures (timeouts, dropped
  // connections, 5xx / 429 responses).
  static const int _uploadAttempts = 2;

  Stream<List<AdModel>> fetchCampusAds(String campusId) {
    // Needs a composite index: campusId + isActive + postedAt (descending).
    return _firestore
        .collection('ads')
        .where('campusId', isEqualTo: campusId)
        .where('isActive', isEqualTo: true)
        .orderBy('postedAt', descending: true)
        .snapshots()
        .map(_parseAds);
  }

  Stream<List<AdModel>> fetchUserAds(String userId) {
    return _firestore
        .collection('ads')
        .where('postedBy', isEqualTo: userId)
        .snapshots()
        .map((snapshot) {
      final ads = _parseAds(snapshot);
      // postedAt is null while the server timestamp of a just-posted ad is
      // still pending. Treat that as "newest", otherwise a new ad would sink
      // to the bottom of the list until the server confirms it.
      final now = DateTime.now();
      ads.sort((a, b) => (b.postedAt ?? now).compareTo(a.postedAt ?? now));
      return ads;
    });
  }

  /// Parses ad documents, skipping any that are malformed so a single bad
  /// document can't break the whole list.
  List<AdModel> _parseAds(QuerySnapshot<Map<String, dynamic>> snapshot) {
    final ads = <AdModel>[];
    for (final doc in snapshot.docs) {
      try {
        ads.add(AdModel.fromFirestore(doc));
      } catch (e) {
        debugPrint('Skipping malformed ad ${doc.id}: $e');
      }
    }
    return ads;
  }

  /// Returns compressed JPEG bytes, or null when compression is skipped or
  /// fails (the caller then uploads the original file, so posting never breaks).
  Future<Uint8List?> _compressImage(File file) async {
    try {
      final originalSize = await file.length();
      if (originalSize < _skipBelowBytes) return null;

      final bytes = await FlutterImageCompress.compressWithFile(
        file.absolute.path,
        minWidth: _targetSize,
        minHeight: _targetSize,
        quality: _quality,
        format: CompressFormat.jpeg,
      );

      // Keep the original if compression somehow made it bigger.
      if (bytes == null || bytes.length >= originalSize) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<String> _uploadSingleImage(File imageFile) async {
    final compressed = await _compressImage(imageFile);

    for (var attempt = 1;; attempt++) {
      try {
        return await _sendUpload(imageFile, compressed);
      } catch (e) {
        final transient = e is TimeoutException ||
            e is SocketException ||
            e is http.ClientException ||
            (e is AdUploadException && e.retryable);
        if (!transient || attempt >= _uploadAttempts) rethrow;
        await Future.delayed(Duration(seconds: 2 * attempt));
      }
    }
  }

  Future<String> _sendUpload(File imageFile, Uint8List? compressed) async {
    // A MultipartRequest can only be sent once, so build a fresh one per try.
    final request = http.MultipartRequest(
      'POST',
      Uri.parse(CloudinaryConfig.uploadUrl),
    )..fields['upload_preset'] = CloudinaryConfig.uploadPreset;

    if (compressed != null) {
      request.files.add(http.MultipartFile.fromBytes(
        'file',
        compressed,
        filename: 'ad_${DateTime.now().microsecondsSinceEpoch}.jpg',
      ));
    } else {
      request.files
          .add(await http.MultipartFile.fromPath('file', imageFile.path));
    }

    // Own the client so it is always closed - even after a timeout or an error
    // response - instead of leaking the connection.
    final client = http.Client();
    try {
      final streamed = await client.send(request).timeout(_uploadTimeout);
      // Always read the body: it carries Cloudinary's error message on failure.
      final response =
      await http.Response.fromStream(streamed).timeout(_uploadTimeout);

      if (response.statusCode == 200) {
        final data = json.decode(utf8.decode(response.bodyBytes));
        final url = data is Map ? data['secure_url'] : null;
        if (url is String && url.isNotEmpty) return url;
        throw const AdUploadException('Image upload failed: no URL returned');
      }

      final code = response.statusCode;
      throw AdUploadException(
        'Image upload failed ($code): ${_errorDetail(response.bodyBytes)}',
        retryable: code >= 500 || code == 429 || code == 408,
      );
    } finally {
      client.close();
    }
  }

  /// Pulls Cloudinary's error message out of a failed response, if there is one.
  String _errorDetail(List<int> bodyBytes) {
    try {
      final data = json.decode(utf8.decode(bodyBytes, allowMalformed: true));
      final error = data is Map ? data['error'] : null;
      final message = error is Map ? error['message'] : null;
      if (message is String && message.isNotEmpty) return message;
    } catch (_) {
      // Not JSON - fall through.
    }
    return 'no details';
  }

  /// Uploads all images in parallel; the returned URLs keep the input order.
  Future<List<String>> uploadAdImages(List<File> images) {
    return Future.wait(images.map(_uploadSingleImage));
  }

  Future<void> postAd({
    required String title,
    required String description,
    required double price,
    required String contactNumber,
    required List<File> imageFiles,
    required String campusId,
    required String campusName,
    required String userId,
    required String userName,
    String postedByPhotoUrl = '',
    required String program,
    required String department,
    required String year,
    String adType = 'sell',
    String adSubType = '',
  }) async {
    try {
      // Same cap as editAd, so extra files are never uploaded and stored.
      final files = imageFiles.take(_maxImages).toList();
      List<String> imageUrls = [];
      if (files.isNotEmpty) {
        imageUrls = await uploadAdImages(files);
      }
      await _firestore.collection('ads').add({
        'title': title.trim(),
        'description': description.trim(),
        'price': price,
        'contactNumber': contactNumber.trim(),
        'images': imageUrls,
        'campusId': campusId,
        'campusName': campusName,
        'postedBy': userId,
        'postedByName': userName,
        'postedByPhotoUrl': postedByPhotoUrl,
        'postedByProgram': program,
        'postedByDepartment': department,
        'postedByYear': year,
        'postedAt': FieldValue.serverTimestamp(),
        'isActive': true,
        'adType': adType,
        'adSubType': adSubType,
      });
    } catch (e, st) {
      Error.throwWithStackTrace(Exception('Failed to post ad: $e'), st);
    }
  }

  /// Note: [userId] is not checked here. Make sure your Firestore rules only
  /// allow the owner (postedBy == request.auth.uid) to update an ad.
  Future<void> editAd({
    required String adId,
    required String title,
    required String description,
    required double price,
    required String contactNumber,
    required List<File> newImageFiles,
    required List<String> existingImageUrls,
    required String userId,
    String? adType,
    String? adSubType,
  }) async {
    try {
      final finalImageUrls = List<String>.from(existingImageUrls);

      // Only upload as many new images as will actually fit (max 3 total),
      // instead of uploading extras and then discarding them.
      final slotsLeft = _maxImages - finalImageUrls.length;
      if (newImageFiles.isNotEmpty && slotsLeft > 0) {
        final newUrls =
        await uploadAdImages(newImageFiles.take(slotsLeft).toList());
        finalImageUrls.addAll(newUrls);
      }

      await _firestore.collection('ads').doc(adId).update({
        'title': title.trim(),
        'description': description.trim(),
        'price': price,
        'contactNumber': contactNumber.trim(),
        'images': finalImageUrls,
        if (adType != null) 'adType': adType,
        if (adSubType != null) 'adSubType': adSubType,
      });
    } catch (e, st) {
      Error.throwWithStackTrace(Exception('Failed to edit ad: $e'), st);
    }
  }

  Future<void> deleteAd(AdModel ad) async {
    try {
      await _firestore.collection('ads').doc(ad.id).delete();
    } catch (e, st) {
      Error.throwWithStackTrace(Exception('Failed to delete ad: $e'), st);
    }
  }
}