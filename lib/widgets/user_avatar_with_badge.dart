import 'dart:convert';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/admin_service.dart';
import '../services/user_service.dart';
import '../utils/cloudinary_url.dart';

/// Displays a circular user avatar with cached/live photo lookup and an overlaid
/// role title tag when the user is authorized in `AdminService`.
///
/// Only queries `users/{uid}` when [photoUrl] is empty and not cached within
/// the 24-hour local cache.
class UserAvatarWithBadge extends StatefulWidget {
  final String? uid;
  final String? photoUrl;
  final String fallbackName;
  final String? explicitRole;
  final double radius;
  final Color? backgroundColor;
  final ImageProvider? localOverrideImage;

  const UserAvatarWithBadge({
    super.key,
    this.uid,
    this.photoUrl,
    required this.fallbackName,
    this.explicitRole,
    this.radius = 22,
    this.backgroundColor,
    this.localOverrideImage,
  });

  static const String _prefsCacheKey = 'avatar_url_cache_v1';
  static const int _cacheTtlMs = 24 * 60 * 60 * 1000;
  static const int _maxDiskEntries = 200;

  /// Live map of uid -> photoUrl across the entire app session.
  static final ValueNotifier<Map<String, String>> livePhotosNotifier =
      ValueNotifier<Map<String, String>>({});

  static final Set<String> _fetchedUids = {};
  static final Map<String, Future<String?>> _inFlight = {};
  static bool _diskCacheLoaded = false;
  static Future<void>? _diskLoadFuture;

  static Future<void> _ensureDiskCacheLoaded() async {
    if (_diskCacheLoaded) return;
    _diskLoadFuture ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_prefsCacheKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            final now = DateTime.now().millisecondsSinceEpoch;
            final restored = <String, String>{};
            decoded.forEach((uid, entry) {
              if (entry is Map) {
                final ts = (entry['ts'] as num?)?.toInt() ?? 0;
                final url = (entry['url'] ?? '').toString().trim();
                if (now - ts < _cacheTtlMs) {
                  _fetchedUids.add(uid);
                  if (url.isNotEmpty) restored[uid] = url;
                }
              }
            });
            if (restored.isNotEmpty) {
              livePhotosNotifier.value = {
                ...restored,
                ...livePhotosNotifier.value,
              };
            }
          }
        }
      } catch (_) {}
      _diskCacheLoaded = true;
    }();
    await _diskLoadFuture;
  }

  static Future<void> _saveToDisk(String uid, String url) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsCacheKey);
      final map = raw != null && raw.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
          : <String, dynamic>{};
      map[uid] = {
        'url': url,
        'ts': DateTime.now().millisecondsSinceEpoch,
      };
      if (map.length > _maxDiskEntries) {
        final sortedKeys = map.keys.toList()
          ..sort((a, b) => (((map[a] as Map?)?['ts'] as num?)?.toInt() ?? 0)
              .compareTo(((map[b] as Map?)?['ts'] as num?)?.toInt() ?? 0));
        for (final k in sortedKeys.take(map.length - _maxDiskEntries)) {
          map.remove(k);
        }
      }
      await prefs.setString(_prefsCacheKey, jsonEncode(map));
    } catch (_) {}
  }

  static void seedCache(String uid, String photoUrl) {
    final cleanUid = uid.trim();
    final cleanUrl = photoUrl.trim();
    if (cleanUid.isEmpty) return;
    _fetchedUids.add(cleanUid);
    if (cleanUrl.isEmpty) return;
    if (livePhotosNotifier.value[cleanUid] == cleanUrl) return;
    livePhotosNotifier.value = {
      ...livePhotosNotifier.value,
      cleanUid: cleanUrl,
    };
  }

  /// Pre-seeds cache for a batch (e.g. loaded My Campus roster) without reads.
  static void seedBatch(Iterable<({String uid, String photoUrl})> items) {
    final updates = <String, String>{};
    for (final item in items) {
      final cleanUid = item.uid.trim();
      final cleanUrl = item.photoUrl.trim();
      if (cleanUid.isEmpty) continue;
      _fetchedUids.add(cleanUid);
      if (cleanUrl.isNotEmpty && livePhotosNotifier.value[cleanUid] != cleanUrl) {
        updates[cleanUid] = cleanUrl;
      }
    }
    if (updates.isNotEmpty) {
      livePhotosNotifier.value = {
        ...livePhotosNotifier.value,
        ...updates,
      };
    }
  }

  /// Updates the live photo for [uid], evicting any stale cached image entries
  /// and notifying all mounted [UserAvatarWithBadge] widgets immediately.
  static Future<void> updateLivePhoto(String uid, String newPhotoUrl) async {
    final cleanUid = uid.trim();
    final cleanUrl = newPhotoUrl.trim();
    if (cleanUid.isEmpty || cleanUrl.isEmpty) return;

    final oldUrl = livePhotosNotifier.value[cleanUid];
    if (oldUrl != null && oldUrl.isNotEmpty) {
      await CachedNetworkImage.evictFromCache(oldUrl);
      await CachedNetworkImage.evictFromCache(CloudinaryUrl.avatar(oldUrl));
    }

    _fetchedUids.add(cleanUid);
    livePhotosNotifier.value = {
      ...livePhotosNotifier.value,
      cleanUid: cleanUrl,
    };
    await _saveToDisk(cleanUid, cleanUrl);
  }

  static Future<String?> fetchPhotoUrl(String uid, {bool force = false}) async {
    final clean = uid.trim();
    if (clean.isEmpty) return null;

    // Zero-read shortcut if this is the signed-in user already cached in memory
    final selfUser = UserService().currentUser;
    if (!force && selfUser != null && selfUser.id == clean) {
      _fetchedUids.add(clean);
      if (selfUser.photoUrl.isNotEmpty) {
        seedCache(clean, selfUser.photoUrl);
      }
      return selfUser.photoUrl;
    }

    await _ensureDiskCacheLoaded();
    if (!force && _fetchedUids.contains(clean)) {
      return livePhotosNotifier.value[clean];
    }

    return _inFlight[clean] ??= FirebaseFirestore.instance
        .collection('users')
        .doc(clean)
        .get()
        .then<String?>((snap) async {
      final url = snap.data()?['photoUrl']?.toString().trim() ?? '';
      _fetchedUids.add(clean);
      _inFlight.remove(clean);
      if (url.isNotEmpty) {
        livePhotosNotifier.value = {
          ...livePhotosNotifier.value,
          clean: url,
        };
      }
      await _saveToDisk(clean, url);
      return url;
    }).catchError((_) {
      _inFlight.remove(clean);
      return null;
    });
  }

  @override
  State<UserAvatarWithBadge> createState() => _UserAvatarWithBadgeState();
}

class _UserAvatarWithBadgeState extends State<UserAvatarWithBadge> {
  String? _failedUrl;

  @override
  void initState() {
    super.initState();
    _ensureLivePhoto();
  }

  @override
  void didUpdateWidget(covariant UserAvatarWithBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uid != widget.uid || oldWidget.photoUrl != widget.photoUrl) {
      _failedUrl = null;
      _ensureLivePhoto();
    }
  }

  void _ensureLivePhoto() {
    final uid = widget.uid?.trim() ?? '';
    final direct = widget.photoUrl?.trim() ?? '';
    if (uid.isEmpty) return;

    if (direct.isNotEmpty) {
      // Photo is already stored on the post/ad/comment; use it directly without
      // hitting Firestore per tile.
      UserAvatarWithBadge.seedCache(uid, direct);
      return;
    }

    if (!UserAvatarWithBadge._fetchedUids.contains(uid)) {
      UserAvatarWithBadge.fetchPhotoUrl(uid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = widget.uid?.trim() ?? '';
    final initial = widget.fallbackName.trim().isNotEmpty
        ? widget.fallbackName.trim()[0].toUpperCase()
        : '?';

    return ValueListenableBuilder<Map<String, String>>(
      valueListenable: UserAvatarWithBadge.livePhotosNotifier,
      builder: (_, livePhotos, __) {
        final liveUrl = uid.isNotEmpty ? (livePhotos[uid]?.trim() ?? '') : '';
        final directUrl = widget.photoUrl?.trim() ?? '';
        final url = liveUrl.isNotEmpty ? liveUrl : directUrl;
        final hasLocal = widget.localOverrideImage != null;
        final showRemote = !hasLocal && url.isNotEmpty && _failedUrl != url;

        final ImageProvider? avatarImage = hasLocal
            ? widget.localOverrideImage
            : (showRemote
                ? CachedNetworkImageProvider(CloudinaryUrl.avatar(url))
                : null);

        return ValueListenableBuilder<Map<String, String>>(
          valueListenable: AdminService.rolesNotifier,
          builder: (_, roles, __) {
            final role = (uid.isNotEmpty ? roles[uid] : null)?.trim() ??
                widget.explicitRole?.trim() ??
                '';
            final hasRole = role.isNotEmpty;

            return Padding(
              padding: EdgeInsets.only(bottom: hasRole ? 6 : 0),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.bottomCenter,
                children: [
                  CircleAvatar(
                    radius: widget.radius,
                    backgroundColor:
                        widget.backgroundColor ?? Colors.deepPurple.shade100,
                    backgroundImage: avatarImage,
                    onBackgroundImageError: showRemote
                        ? (_, __) {
                            if (mounted && _failedUrl != url) {
                              setState(() => _failedUrl = url);
                            }
                          }
                        : null,
                    child: avatarImage == null
                        ? Text(
                            initial,
                            style: TextStyle(
                              color: Colors.deepPurple,
                              fontWeight: FontWeight.bold,
                              fontSize: widget.radius * 0.8,
                            ),
                          )
                        : null,
                  ),
                  if (hasRole)
                    Positioned(
                      bottom: -6,
                      child: Container(
                        constraints:
                            BoxConstraints(maxWidth: widget.radius * 2 + 18),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF512DA8), Color(0xFF7B1FA2)],
                          ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white, width: 1.5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.18),
                              blurRadius: 3,
                              offset: const Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Text(
                          role,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.2,
                          ),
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
  }
}
