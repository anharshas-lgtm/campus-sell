import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../constants/board_constants.dart';
import '../models/ad_model.dart';
import '../models/board_post_model.dart';

class ShareService {
  static const String webBaseUrl = 'https://app.campusova.in';
  static const String playStoreUrl =
      'https://play.google.com/store/apps/details?id=com.company.campusmart';

  static String adLink(String adId) => '$webBaseUrl/ad/$adId';
  static String boardLink(String postId) => '$webBaseUrl/board/$postId';
  static String campusInviteLink(String campusId) =>
      '$webBaseUrl/campus/$campusId';
  static String campusPlayStoreReferralUrl(String campusId) =>
      '$playStoreUrl&referrer=${Uri.encodeComponent('campusId=$campusId')}';

  /// Shares an invite link for [campusName].
  /// - Installed users open directly into the same campus (skipping selection).
  /// - Uninstalled users are directed to the Play Store with campus referrer.
  static Future<void> shareCampusInvite({
    required String campusId,
    required String campusName,
    String? district,
    String? state,
  }) async {
    final loc = [
      if (district != null && district.trim().isNotEmpty) district.trim(),
      if (state != null && state.trim().isNotEmpty) state.trim(),
    ].join(', ');

    final lines = <String>[
      '🎓 Join *$campusName*${loc.isNotEmpty ? " ($loc)" : ""} on *CampuSova*!',
      'Stay updated with Campus Board notices, events, Campus Mart listings & anonymous confessions.',
      '\n🔗 Open / Join Campus: ${campusInviteLink(campusId)}',
      '📲 Install on Google Play: ${campusPlayStoreReferralUrl(campusId)}',
    ];

    await Share.share(
      lines.join('\n'),
      subject: 'Join $campusName on CampuSova',
    );
  }

  static String _fmtDateTime(DateTime? d, String? explicitTime) {
    if (d == null) return explicitTime ?? '';
    const m = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final dateStr = '${d.day} ${m[d.month - 1]} ${d.year}';
    if (explicitTime != null && explicitTime.isNotEmpty) {
      return '$dateStr at $explicitTime';
    }
    if (d.hour != 0 || d.minute != 0) {
      final period = d.hour >= 12 ? 'PM' : 'AM';
      final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
      final min = d.minute.toString().padLeft(2, '0');
      return '$dateStr at $h12:$min $period';
    }
    return dateStr;
  }

  /// Downloads [imageUrl] briefly to attach to rich share sheets; returns null on failure.
  static Future<XFile?> _fetchShareImage(String? imageUrl, String prefix) async {
    if (imageUrl == null || imageUrl.trim().isEmpty) return null;
    try {
      final res = await http
          .get(Uri.parse(imageUrl))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/share_$prefix.jpg');
      await file.writeAsBytes(res.bodyBytes, flush: true);
      return XFile(file.path);
    } catch (_) {
      return null;
    }
  }

  /// Shares rich Ad details + deep link (with Play Store fallback) + optional image.
  static Future<void> shareAd(AdModel ad) async {
    final lines = <String>[
      '🛍️ *${ad.displayTitle}* [${ad.displayTypeLabel}] — ${ad.displayPrice}',
      if (ad.campusName.isNotEmpty) '🏫 Campus: ${ad.campusName}',
      if (ad.postedByName.isNotEmpty)
        '👤 Posted by: ${ad.postedByName}${ad.postedByDepartment.isNotEmpty ? " (${ad.postedByDepartment})" : ""}',
      if (ad.description.trim().isNotEmpty) '\n${ad.description.trim()}',
      if (ad.contactNumber.trim().isNotEmpty)
        '📞 Contact: ${ad.contactNumber.trim()}',
      '\n🔗 Open in CampuSova: ${adLink(ad.id)}',
      '📲 Play Store: $playStoreUrl',
    ];

    final text = lines.join('\n');
    final image = await _fetchShareImage(
      ad.images.isNotEmpty ? ad.images.first : null,
      'ad_${ad.id}',
    );
    if (image != null) {
      await Share.shareXFiles([image], text: text, subject: ad.displayTitle);
    } else {
      await Share.share(text, subject: ad.displayTitle);
    }
  }

  /// Shares rich Campus Board post details + deep link (with Play Store fallback) + optional image.
  static Future<void> shareBoardPost(BoardPostModel post) async {
    final (_, catLabel) =
        kBoardCategories[post.category] ?? ('📋', 'General');

    final eventStr = _fmtDateTime(post.eventDate, post.eventTime);
    final deadlineStr = _fmtDateTime(post.deadlineAt, post.deadlineTime);

    final lines = <String>[
      '📢 [$catLabel] *${post.title}*',
      if (post.summary.trim().isNotEmpty) '\n${post.summary.trim()}',
      if (post.details.trim().isNotEmpty &&
          post.details.trim() != post.summary.trim())
        '\n${post.details.trim()}',
      if (eventStr.isNotEmpty) '📅 Event: $eventStr',
      if (deadlineStr.isNotEmpty) '⏰ Deadline: $deadlineStr',
      if (post.venue != null && post.venue!.trim().isNotEmpty)
        '📍 Venue: ${post.venue!.trim()}',
      if (post.contactName != null && post.contactName!.trim().isNotEmpty)
        '👤 Contact: ${post.contactName!.trim()}',
      if (post.contactPhone != null && post.contactPhone!.trim().isNotEmpty)
        '📞 Phone: ${post.contactPhone!.trim()}',
      if (post.contactEmail != null && post.contactEmail!.trim().isNotEmpty)
        '✉️ Email: ${post.contactEmail!.trim()}',
      if (post.links.isNotEmpty)
        '🌐 Link: ${post.links.first.url}',
      '\n🔗 Open in CampuSova: ${boardLink(post.id)}',
      '📲 Play Store: $playStoreUrl',
    ];

    final text = lines.join('\n');
    final image = await _fetchShareImage(post.imageUrl, 'board_${post.id}');
    if (image != null) {
      await Share.shareXFiles([image], text: text, subject: post.title);
    } else {
      await Share.share(text, subject: post.title);
    }
  }

  // ── Shared quick-action launchers (used on Board Tile & Detail Screen) ────

  static Future<void> openWhatsApp(BuildContext context, String phone) async {
    final messenger = ScaffoldMessenger.of(context);
    String cleaned = phone.replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (!cleaned.startsWith('+')) cleaned = '+91$cleaned';
    final uri = Uri.parse('https://wa.me/$cleaned');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _showSnack(messenger, 'WhatsApp is not installed');
    }
  }

  static Future<void> makeCall(BuildContext context, String phone) async {
    final messenger = ScaffoldMessenger.of(context);
    final cleaned = phone.replaceAll(RegExp(r'[\s\-\(\)]'), '');
    final uri = Uri.parse('tel:$cleaned');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _showSnack(messenger, 'Could not open dialer');
    }
  }

  static Future<void> openExternalUrl(BuildContext context, String url) async {
    final messenger = ScaffoldMessenger.of(context);
    var target = url.trim();
    if (!target.startsWith('http://') && !target.startsWith('https://')) {
      target = 'https://$target';
    }
    final uri = Uri.parse(target);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _showSnack(messenger, 'Could not open: $url');
    }
  }

  static void _showSnack(ScaffoldMessengerState messenger, String msg) {
    messenger.showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }
}
