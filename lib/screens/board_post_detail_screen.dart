import 'dart:async';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:open_filex/open_filex.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:timeago/timeago.dart' as timeago;
import 'package:cached_network_image/cached_network_image.dart';
import '../constants/board_constants.dart';
import '../models/board_post_model.dart';
import '../services/board_service.dart';
import '../services/admin_service.dart';
import '../services/groq_service.dart';
import '../services/reminder_service.dart';
import '../services/share_service.dart';
import '../services/user_service.dart';
import '../utils/cloudinary_url.dart';
import '../widgets/comments_bottom_sheet.dart';
import '../widgets/user_avatar_with_badge.dart';
import 'create_board_post_screen.dart';

class BoardPostDetailScreen extends StatefulWidget {
  final BoardPostModel post;
  const BoardPostDetailScreen({super.key, required this.post});

  @override
  State<BoardPostDetailScreen> createState() =>
      _BoardPostDetailScreenState();
}

class _BoardPostDetailScreenState extends State<BoardPostDetailScreen> {
  late BoardPostModel _post;
  final _boardService = BoardService();
  final _currentUid = FirebaseAuth.instance.currentUser?.uid ?? '';
  final Map<String, bool> _downloadingFile = {};
  bool _isWatching = false;
  bool _openingUpdateDialog = false;
  StreamSubscription<DocumentSnapshot>? _postSub;
  VoidCallback? _userDataListener;

  bool get _isOwner => _post.postedBy == _currentUid;
  bool get _isAdmin => AdminService.isAdmin(_currentUid);
  bool get _canEdit => _isOwner || _isAdmin;
  bool get _canDelete => _isAdmin || _isOwner;

  @override
  void initState() {
    super.initState();
    _post = widget.post;
    AdminService.rolesNotifier.addListener(_onRolesChanged);
    AdminService.loadAdmins();
    if (_post.id.isNotEmpty) {
      _postSub = FirebaseFirestore.instance
          .collection('board_posts')
          .doc(_post.id)
          .snapshots()
          .listen((snap) {
        if (snap.exists && mounted) {
          setState(() => _post = BoardPostModel.fromFirestore(snap));
        }
      });
    }
    if (_currentUid.isNotEmpty) {
      final initialWatched =
          UserService().currentUserData?['watchedBoardPosts'];
      _isWatching =
          initialWatched is List && initialWatched.contains(_post.id);
      _userDataListener = () {
        final watched =
            UserService().currentUserDataNotifier.value?['watchedBoardPosts'];
        final isW = watched is List && watched.contains(_post.id);
        if (mounted && isW != _isWatching) {
          setState(() => _isWatching = isW);
        }
      };
      UserService().currentUserDataNotifier.addListener(_userDataListener!);
    }
  }

  @override
  void dispose() {
    _postSub?.cancel();
    if (_userDataListener != null) {
      UserService().currentUserDataNotifier.removeListener(_userDataListener!);
    }
    AdminService.rolesNotifier.removeListener(_onRolesChanged);
    super.dispose();
  }

  Future<void> _toggleWatch() async {
    if (_currentUid.isEmpty) return;
    final next = !_isWatching;
    setState(() => _isWatching = next);
    try {
      await _boardService.toggleWatchPost(
        uid: _currentUid,
        postId: _post.id,
        watch: next,
      );
      _snack(next
          ? 'You will be notified about updates on this post'
          : 'Stopped notifications for this post');
    } catch (e) {
      if (mounted) setState(() => _isWatching = !next);
      _snack('Could not update watch state: $e');
    }
  }

  Future<void> _addUpdateDialog() async {
    if (_openingUpdateDialog || !mounted) return;
    _openingUpdateDialog = true;
    String? content;
    try {
      content = await showDialog<String>(
        context: context,
        useRootNavigator: true,
        builder: (_) => const _PostUpdateDialog(),
      );
    } finally {
      _openingUpdateDialog = false;
    }
    if (content == null || content.isEmpty || !mounted) return;
    try {
      String authorName =
          FirebaseAuth.instance.currentUser?.displayName ?? 'Poster';
      try {
        final d = await UserService().getCurrentUserDataOnce(_currentUid);
        final n = (d?['name'] as String?)?.trim() ?? '';
        if (n.isNotEmpty) authorName = n;
      } catch (_) {}
      await _boardService.addPostUpdate(
        post: _post,
        content: content,
        uid: _currentUid,
        authorName: authorName,
      );
      _snack('Update added and followers notified!');
    } catch (e) {
      _snack('Update failed: $e');
    }
  }

  String _formatPinRemaining(DateTime until) {
    final diff = until.difference(DateTime.now());
    if (diff.isNegative) return 'expired';
    if (diff.inHours >= 1) {
      final mins = diff.inMinutes % 60;
      return mins > 0 ? '${diff.inHours}h ${mins}m left' : '${diff.inHours}h left';
    }
    if (diff.inMinutes >= 1) return '${diff.inMinutes}m left';
    return '< 1m left';
  }

  Future<void> _handlePinAction() async {
    if (!_isAdmin || _post.id.isEmpty) return;
    final currentlyPinned = _post.isPinned;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Row(
          children: [
            Icon(
              currentlyPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              color: Colors.deepOrange.shade700,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                currentlyPinned ? 'Pinned to Top' : 'Boost & Pin Post?',
                style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text(
          currentlyPinned
              ? 'This notice is currently boosted & pinned to the top of the Campus Board (${_formatPinRemaining(_post.pinnedUntil!)}).\n\nIt automatically unpins after 1 day.'
              : 'Boost this post to the top of the Campus Board with a pin icon for 1 day (24 hours).\n\nAfter 1 day it automatically returns to its normal position.',
          style: const TextStyle(fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          if (currentlyPinned)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'unpin'),
              style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
              child: const Text('Unpin Now'),
            ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, 'pin'),
            icon: const Icon(Icons.push_pin_rounded, size: 16),
            label: Text(currentlyPinned ? 'Re-boost 1 Day' : 'Boost & Pin'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepOrange.shade700,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;

    try {
      final pin = action == 'pin';
      final res = await _boardService.setPostPinned(
        postId: _post.id,
        pinned: pin,
        adminUid: _currentUid,
      );
      if (!mounted) return;
      setState(() {
        _post = pin
            ? _post.copyWith(
                pinnedAt: res.pinnedAt,
                pinnedUntil: res.pinnedUntil,
                pinnedBy: _currentUid,
              )
            : _post.copyWith(clearPin: true);
      });
      _snack(pin
          ? 'Post boosted & pinned to top for 1 day!'
          : 'Post unpinned.');
    } catch (e) {
      _snack('Could not update pin status: $e');
    }
  }

  Future<void> _toggleManualExpired() async {
    final nextExpired = !_post.manualExpired;
    try {
      await _boardService.setManualExpired(
        postId: _post.id,
        expired: nextExpired,
      );
      _snack(nextExpired
          ? 'Post marked as expired'
          : 'Post marked as active again');
    } catch (e) {
      _snack('Could not update status: $e');
    }
  }

  Future<void> _votePoll(int optionIndex) async {
    if (_currentUid.isEmpty || _post.poll == null) return;
    if (_post.userPollVote(_currentUid) == optionIndex) return;
    final previous = _post;
    final nextVotes = Map<String, int>.from(_post.pollVotes)
      ..[_currentUid] = optionIndex;
    setState(() => _post = _post.copyWith(pollVotes: nextVotes));
    try {
      await _boardService.votePoll(
        postId: _post.id,
        uid: _currentUid,
        optionIndex: optionIndex,
      );
    } catch (e) {
      if (mounted) setState(() => _post = previous);
      _snack('Could not submit vote: $e');
    }
  }

  void _onRolesChanged() {
    if (mounted) setState(() {});
  }

  // ── URL launchers ──────────────────────────────────────────────────────────

  Future<void> _launch(String url) async {
    var target = url.trim();
    if (!target.startsWith('http://') && !target.startsWith('https://')) {
      target = 'https://$target';
    }
    final uri = Uri.parse(target);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Could not open: $url');
    }
  }

  Future<void> _call(String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'[\s\-\(\)]'), '');
    final uri = Uri.parse('tel:$cleaned');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('Could not open dialer');
    }
  }

  Future<void> _whatsapp(String phone) async {
    String cleaned = phone.replaceAll(RegExp(r'[\s\-\(\)]'), '');
    if (!cleaned.startsWith('+')) cleaned = '+91$cleaned';
    final uri = Uri.parse('https://wa.me/$cleaned');
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _snack('WhatsApp not installed');
    }
  }

  Future<void> _mail(String email) async {
    final uri = Uri.parse('mailto:$email');
    if (!await launchUrl(uri)) {
      _snack('Could not open email app');
    }
  }

  Future<void> _downloadAndOpen(BoardAttachment att) async {
    setState(() => _downloadingFile[att.name] = true);
    try {
      final res = await http
          .get(Uri.parse(att.url))
          .timeout(const Duration(seconds: 30));

      if (res.statusCode != 200) {
        if (res.statusCode == 401 || res.statusCode == 403) {
          _snack(
              'Attachment blocked by storage (${res.statusCode}). Opening in browser…');
        } else {
          _snack('Download failed (HTTP ${res.statusCode}). Trying browser…');
        }
        await launchUrl(Uri.parse(att.url),
            mode: LaunchMode.externalApplication);
        return;
      }

      if (res.bodyBytes.isEmpty) {
        _snack('Downloaded file is empty.');
        return;
      }

      // Check for unexpected HTML/JSON error body when expecting PDF
      if (att.type == 'pdf' && res.bodyBytes.length >= 5) {
        final header = String.fromCharCodes(res.bodyBytes.take(15)).trimLeft();
        if (header.startsWith('<') || header.startsWith('{')) {
          _snack('Invalid PDF response from server. Opening link in browser…');
          await launchUrl(Uri.parse(att.url),
              mode: LaunchMode.externalApplication);
          return;
        }
      }

      final dir = await getTemporaryDirectory();
      var safeName =
      att.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_').trim();
      if (safeName.isEmpty) safeName = 'attachment';

      String? mimeType;
      if (att.type == 'pdf' || safeName.toLowerCase().endsWith('.pdf')) {
        mimeType = 'application/pdf';
        if (!safeName.toLowerCase().endsWith('.pdf')) {
          safeName = '$safeName.pdf';
        }
      } else if (safeName.toLowerCase().endsWith('.docx')) {
        mimeType =
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      } else if (att.type == 'word' ||
          safeName.toLowerCase().endsWith('.doc')) {
        mimeType = 'application/msword';
        if (!safeName.toLowerCase().endsWith('.doc') &&
            !safeName.toLowerCase().endsWith('.docx')) {
          safeName = '$safeName.doc';
        }
      }

      final file = File('${dir.path}/$safeName');
      await file.writeAsBytes(res.bodyBytes, flush: true);

      final openRes = await OpenFilex.open(file.path, type: mimeType);
      if (openRes.type != ResultType.done) {
        // Fallback: open in external browser or Google Docs PDF viewer
        final fallbackUri = att.type == 'pdf'
            ? Uri.parse(
            'https://docs.google.com/gview?embedded=true&url=${Uri.encodeComponent(att.url)}')
            : Uri.parse(att.url);
        final launched = await launchUrl(fallbackUri,
            mode: LaunchMode.externalApplication);
        if (!launched) {
          _snack(
              'Could not open file (${openRes.message}). Try installing a PDF reader.');
        }
      }
    } catch (e) {
      _snack('Could not open file: $e');
    } finally {
      if (mounted) setState(() => _downloadingFile[att.name] = false);
    }
  }

  // ── Admin / owner actions ─────────────────────────────────────────────────

  Future<void> _editPost() async {
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CreateBoardPostScreen(
          campusId: _post.campusId,
          existingPost: _post,
        ),
      ),
    );
    if (result == true && mounted) Navigator.pop(context);
  }

  Future<void> _deletePost() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Delete Post'),
        content:
        const Text('This will permanently delete the post. Are you sure?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      if (_isAdmin) {
        await _boardService.deletePost(_post.id);
      } else {
        await _boardService.deactivatePost(_post.id);
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      _snack('Delete failed: $e');
    }
  }

  Future<void> _reportPost() async {
    final reasons = [
      'Spam',
      'Misinformation',
      'Inappropriate content',
      'Duplicate post',
      'Other',
    ];
    String? selected;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, setS) {
        return AlertDialog(
          title: const Text('Report Post'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: reasons
                .map((r) => RadioListTile<String>(
              title: Text(r),
              value: r,
              groupValue: selected,
              onChanged: (v) => setS(() => selected = v),
            ))
                .toList(),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
              onPressed: selected == null ? null : () => Navigator.pop(ctx, true),
              child: const Text('Report'),
            ),
          ],
        );
      }),
    );
    if (confirm != true || selected == null || !mounted) return;
    try {
      await _boardService.reportPost(
        postId: _post.id,
        reportedBy: _currentUid,
        reason: selected!,
      );
      _snack('Post reported. Thank you.');
    } catch (e) {
      _snack('Report failed: $e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3)),
    );
  }

  Widget _audienceChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  /// Icon-only action button used in the single action row
  /// (Keep Notify, Comments, Post Update, Mark Expired).
  /// Same shape / padding as the original Post Update & Mark Expired buttons.
  Widget _actionIconButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
    required Color color,
    Color? borderColor,
    Color? backgroundColor,
    bool filled = false,
  }) {
    final shape =
    RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
    const padding = EdgeInsets.symmetric(vertical: 11);

    return Expanded(
      child: Semantics(
        label: tooltip,
        button: true,
        child: filled
            ? ElevatedButton(
                onPressed: onPressed,
                style: ElevatedButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: Colors.white,
                  padding: padding,
                  shape: shape,
                ),
                child: Icon(icon, size: 20),
              )
            : OutlinedButton(
                onPressed: onPressed,
                style: OutlinedButton.styleFrom(
                  foregroundColor: color,
                  backgroundColor: backgroundColor ?? Colors.white,
                  side: BorderSide(color: borderColor ?? color),
                  padding: padding,
                  shape: shape,
                ),
                child: Icon(icon, size: 20),
              ),
      ),
    );
  }

  Widget _buildActionRow() {
    final showOwnerActions = _canEdit || _canDelete;

    final buttons = <Widget>[
      // Keep Notify (watch)
      _actionIconButton(
        tooltip: _isWatching ? 'Notifications On' : 'Keep Notify',
        icon: _isWatching ? Icons.visibility : Icons.visibility_outlined,
        onPressed: _toggleWatch,
        color: _isWatching ? Colors.amber.shade800 : Colors.black54,
        backgroundColor: _isWatching ? Colors.amber.shade50 : Colors.white,
        borderColor:
        _isWatching ? Colors.amber.shade600 : Colors.grey.shade300,
      ),

      // Comments
      _actionIconButton(
        tooltip: 'Comments (${_post.commentsCount})',
        icon: Icons.chat_bubble_outline_rounded,
        onPressed: () => CommentsBottomSheet.show(context, _post),
        color: Colors.deepPurple,
        borderColor: Colors.deepPurple.withOpacity(0.35),
      ),

      if (showOwnerActions) ...[
        // Post Update
        _actionIconButton(
          tooltip: 'Post Update',
          icon: Icons.add_alert_outlined,
          onPressed: _addUpdateDialog,
          color: Colors.deepPurple,
          filled: true,
        ),

        // Mark Expired / Reactivate
        _actionIconButton(
          tooltip: _post.manualExpired ? 'Reactivate' : 'Mark Expired',
          icon: _post.manualExpired
              ? Icons.refresh_rounded
              : Icons.event_busy_outlined,
          onPressed: _toggleManualExpired,
          color: _post.manualExpired ? Colors.teal : Colors.red.shade700,
          borderColor:
          _post.manualExpired ? Colors.teal : Colors.red.shade300,
        ),
      ],

      if (_isAdmin)
        _actionIconButton(
          tooltip: _post.isPinned
              ? 'Pinned (${_formatPinRemaining(_post.pinnedUntil!)})'
              : 'Boost & Pin (1 Day)',
          icon: _post.isPinned
              ? Icons.push_pin_rounded
              : Icons.push_pin_outlined,
          onPressed: _handlePinAction,
          color: _post.isPinned ? Colors.deepOrange.shade700 : Colors.indigo,
          filled: _post.isPinned,
          borderColor: _post.isPinned
              ? Colors.deepOrange.shade700
              : Colors.indigo.shade300,
        ),
    ];

    return Row(
      children: [
        for (int i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          buttons[i],
        ],
      ],
    );
  }

  String _fmtDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  String _fmtDateWithTime(DateTime d, String? explicitTime) {
    final dateStr = _fmtDate(d);
    if (explicitTime != null && explicitTime.isNotEmpty) {
      return '$dateStr • $explicitTime';
    }
    if (d.hour != 0 || d.minute != 0) {
      final period = d.hour >= 12 ? 'PM' : 'AM';
      final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
      final m = d.minute.toString().padLeft(2, '0');
      return '$dateStr • $h12:$m $period';
    }
    return dateStr;
  }

  String _deadlineRemaining(DateTime dl) {
    if (_post.isExpired) return 'Expired';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dlDay = DateTime(dl.year, dl.month, dl.day);
    final days = dlDay.difference(today).inDays;
    if (days < 0) return 'Overdue (${days.abs()}d ago)';
    if (days == 0) {
      final hasTime = (_post.deadlineTime ?? '').isNotEmpty ||
          dl.hour != 0 ||
          dl.minute != 0;
      if (hasTime) {
        final diffHours = dl.difference(now).inHours;
        if (diffHours > 0) return '${diffHours}h left';
      }
      return 'Due Today';
    }
    if (days == 1) return '1 day left';
    return '$days days left';
  }

  String _eventRemaining(DateTime ev) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final evDay = DateTime(ev.year, ev.month, ev.day);
    final days = evDay.difference(today).inDays;
    if (days < 0) return '${days.abs()}d ago';
    if (days == 0) {
      final hasTime =
          (_post.eventTime ?? '').isNotEmpty || ev.hour != 0 || ev.minute != 0;
      if (hasTime) {
        final diffHours = ev.difference(now).inHours;
        if (diffHours > 0) return 'In ${diffHours}h';
      }
      return 'Today';
    }
    if (days == 1) return 'In 1 day';
    return 'In $days days';
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final (_, catLabel) =
        kBoardCategories[_post.category] ?? ('📋', 'General');
    final catIcon =
        kBoardCategoryIcons[_post.category] ?? Icons.article_outlined;
    final (urgencyColor, urgencyLabel) =
        kUrgencyLevels[_post.urgencyLevel] ?? (Colors.grey, 'Low');
    final nonImageAttachments =
    _post.attachments.where((a) => a.type != 'image').toList();

    final isExpired = _post.isExpired;

    final body = Scaffold(
      backgroundColor: const Color(0xFFF2F2F2),
      body: CustomScrollView(
        slivers: [
          // ── App bar with lower-res thumbnail (tap to load HD) ────────
          SliverAppBar(
            expandedHeight: 220,
            pinned: true,
            backgroundColor: Colors.deepPurple,
            foregroundColor: Colors.white,
            actions: [
              IconButton(
                  tooltip: 'Share Post',
                  icon: const Icon(Icons.share_outlined),
                  onPressed: () => ShareService.shareBoardPost(_post)),
              if (_canEdit)
                IconButton(
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: _editPost),
              IconButton(
                  icon: const Icon(Icons.flag_outlined),
                  onPressed: _reportPost),
              if (_canDelete)
                IconButton(
                    icon: const Icon(Icons.delete_outlined,
                        color: Colors.redAccent),
                    onPressed: _deletePost),
            ],
            flexibleSpace: FlexibleSpaceBar(
              background: _PostHeroImage(post: _post),
            ),
          ),

          // ── Separate tiles for every field ───────────────────────────
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 1. Title tile
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _post.title,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

                  // 1b. Single icon-only action row:
                  //     Keep Notify | Comments | Post Update | Mark Expired
                  //     (Post Update + Mark Expired only for owner / admin)
                  _buildActionRow(),
                  const SizedBox(height: 8),

                  // 2 & 3. Category tile + Urgency tile
                  Row(
                    children: [
                      Expanded(
                        child: _FieldTile(
                          icon: catIcon,
                          title: 'Category',
                          color: kCategoryIconColor,
                          child: Text(
                            catLabel,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _FieldTile(
                          icon: Icons.priority_high_rounded,
                          title: 'Urgency',
                          color: urgencyColor,
                          child: Text(
                            urgencyLabel,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: urgencyColor,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),

                  // 2b. Audience / Received By (explicitly lists departments/programmes/years)
                  if (_post.hasTargetAudience) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.groups_outlined,
                      title: 'Audience (Received By)',
                      color: Colors.deepPurple,
                      borderColor: Colors.deepPurple.withOpacity(0.25),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_post.targetDepartments.isNotEmpty) ...[
                            Text(
                              'Received by Department${_post.targetDepartments.length > 1 ? "s" : ""}: ${_post.targetDepartments.join(", ")}',
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.teal,
                              ),
                            ),
                            const SizedBox(height: 6),
                          ],
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              ..._post.targetDepartments.map(
                                    (d) => _audienceChip('Dept: $d', Colors.teal),
                              ),
                              ..._post.targetPrograms.map(
                                    (p) => _audienceChip(
                                    'Prog: $p', Colors.deepPurple),
                              ),
                              ..._post.targetYears.map(
                                    (y) => _audienceChip(y, Colors.indigo),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],

                  // 4. Event Date & Time (separate tile — tap to set reminder)
                  if (_post.eventDate != null ||
                      (_post.eventTime != null &&
                          _post.eventTime!.isNotEmpty)) ...[
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: _post.eventDate == null
                          ? null
                          : () => ReminderService.openPhoneReminder(
                        context,
                        post: _post,
                        date: _post.eventDate!,
                        explicitTime: _post.eventTime,
                      ),
                      child: _FieldTile(
                        icon: Icons.event_outlined,
                        title: _post.eventDate != null
                            ? 'Event Date & Time'
                            : 'Event Time',
                        color: kEventColor,
                        borderColor: kEventColor.withOpacity(0.25),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                _post.eventDate != null
                                    ? _fmtDateWithTime(
                                    _post.eventDate!, _post.eventTime)
                                    : _post.eventTime!,
                                style: const TextStyle(
                                  color: kEventColor,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            if (_post.eventDate != null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.notification_add_outlined,
                                      size: 15, color: kEventColor),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: kEventColor.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      _eventRemaining(_post.eventDate!),
                                      style: const TextStyle(
                                        color: kEventColor,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],

                  // 5. Deadline (separate tile — tap to set reminder)
                  if (_post.deadlineAt != null) ...[
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: () => ReminderService.openPhoneReminder(
                        context,
                        post: _post,
                        date: _post.deadlineAt!,
                        explicitTime: _post.deadlineTime,
                        prefix: 'Deadline: ',
                      ),
                      child: _FieldTile(
                        icon: Icons.alarm_outlined,
                        title: 'Deadline',
                        color: kDeadlineColor,
                        borderColor: kDeadlineColor.withOpacity(0.3),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                _fmtDateWithTime(
                                    _post.deadlineAt!, _post.deadlineTime),
                                style: const TextStyle(
                                  color: kDeadlineColor,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.notification_add_outlined,
                                    size: 15, color: kDeadlineColor),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: kDeadlineColor.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    _deadlineRemaining(_post.deadlineAt!),
                                    style: const TextStyle(
                                      color: kDeadlineColor,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],

                  // 6. Venue (separate tile)
                  if (_post.venue != null && _post.venue!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.place_outlined,
                      title: 'Venue',
                      color: kVenueColor,
                      borderColor: kVenueColor.withOpacity(0.25),
                      child: Text(
                        _post.venue!,
                        style: const TextStyle(
                          color: kVenueColor,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ],

                  // 6b. Updates (packed latest-on-top above Summary/Details)
                  if (_post.updates.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.update_rounded,
                      title: 'Updates',
                      color: Colors.deepPurple,
                      borderColor: Colors.deepPurple.withOpacity(0.25),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (int i = 0; i < _post.updates.length; i++) ...[
                            if (i > 0)
                              Divider(height: 14, color: Colors.grey.shade200),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: i == 0
                                        ? Colors.deepPurple.withOpacity(0.12)
                                        : Colors.grey.shade100,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    _fmtDateWithTime(
                                        _post.updates[i].postedAt, null),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: i == 0
                                          ? Colors.deepPurple
                                          : Colors.grey.shade700,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                if (_post.updates[i].postedByName.isNotEmpty)
                                  Text(
                                    _post.updates[i].postedByName,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              _post.updates[i].content,
                              style: const TextStyle(fontSize: 14, height: 1.45),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],

                  // 7. Summary (separate tile)
                  if (_post.summary.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.summarize_outlined,
                      title: 'Summary',
                      color: Colors.indigo,
                      child: Text(
                        _post.summary,
                        style: const TextStyle(fontSize: 14, height: 1.5),
                      ),
                    ),
                  ],

                  // 8. Details (separate tile)
                  if (_post.details.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.info_outline,
                      title: 'Details',
                      color: Colors.blueGrey,
                      child: Text(
                        _post.details,
                        style: const TextStyle(fontSize: 14, height: 1.5),
                      ),
                    ),
                  ],

                  // Fallback rawContent if both summary & details empty
                  if (_post.summary.isEmpty &&
                      _post.details.isEmpty &&
                      _post.rawContent.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.article_outlined,
                      title: 'Details',
                      color: Colors.blueGrey,
                      child: Text(
                        _post.rawContent,
                        style: const TextStyle(fontSize: 14, height: 1.5),
                      ),
                    ),
                  ],

                  // 8b. Tables (AI-extracted or manually created)
                  if (_post.tables.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _TablesTile(tables: _post.tables),
                  ],

                  // 8c. Poll (interactive voting)
                  if (_post.poll != null) ...[
                    const SizedBox(height: 8),
                    _PollTile(
                      post: _post,
                      currentUid: _currentUid,
                      onVote: _votePoll,
                    ),
                  ],

                  // 9. Contact (separate tile)
                  if (_post.contactName != null &&
                      _post.contactName!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _FieldTile(
                      icon: Icons.person_outline,
                      title: 'Contact',
                      color: kOrgColor,
                      child: Text(
                        _post.contactName!,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],

                  // 10. Phone & WhatsApp (separate tile)
                  if (_post.contactPhone != null &&
                      _post.contactPhone!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _PhoneTile(
                      phone: _post.contactPhone!,
                      onCall: _call,
                      onWhatsApp: _whatsapp,
                    ),
                  ],

                  // 11. Email (separate tile)
                  if (_post.contactEmail != null &&
                      _post.contactEmail!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _EmailTile(email: _post.contactEmail!, onMail: _mail),
                  ],

                  // 12. Links (separate tile)
                  if (_post.links.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _LinksTile(links: _post.links, onLaunch: _launch),
                  ],

                  // 13. Non-image Attachments (PDF / Word download only)
                  if (nonImageAttachments.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _AttachmentsTile(
                      attachments: nonImageAttachments,
                      downloadingFile: _downloadingFile,
                      onDownload: _downloadAndOpen,
                    ),
                  ],

                  // 14. Poster info card
                  const SizedBox(height: 10),
                  _PosterCard(post: _post),

                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    if (!isExpired) return body;
    return ColorFiltered(
      colorFilter: kGreyscaleColorFilter,
      child: body,
    );
  }
}

// ── Hero image (shows lower-res Cloudinary thumb, opens high-res on tap) ──────

class _PostHeroImage extends StatelessWidget {
  final BoardPostModel post;
  const _PostHeroImage({required this.post});

  @override
  Widget build(BuildContext context) {
    final catIcon =
        kBoardCategoryIcons[post.category] ?? Icons.article_outlined;

    if (post.imageUrl != null && post.imageUrl!.isNotEmpty) {
      return GestureDetector(
        onTap: () => _openHighRes(context, post.imageUrl!),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CachedNetworkImage(
              imageUrl: CloudinaryUrl.thumb(post.imageUrl!),
              fit: BoxFit.cover,
              width: double.infinity,
              placeholder: (_, __) => Container(color: const Color(0xFFEDE7F6)),
              errorWidget: (_, __, ___) => _fallback(catIcon),
            ),
            Positioned(
              bottom: 10,
              right: 10,
              child: Container(
                padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.zoom_out_map, color: Colors.white, size: 14),
                    SizedBox(width: 4),
                    Text(
                      'Tap for full image',
                      style: TextStyle(color: Colors.white, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final assetPath = pickCategoryThumbnail(post.category, seed: post.id);
    if (assetPath != null) {
      return Image.asset(
        assetPath,
        fit: BoxFit.cover,
        width: double.infinity,
        errorBuilder: (_, __, ___) => _fallback(catIcon),
      );
    }

    return _fallback(catIcon);
  }

  Widget _fallback(IconData icon) => Container(
    color: const Color(0xFFEDE7F6),
    child: Center(
      child: Icon(icon, size: 64, color: kCategoryIconColor),
    ),
  );

  void _openHighRes(BuildContext context, String imageUrl) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _FullScreenImage(
          imageUrl: CloudinaryUrl.large(imageUrl),
          thumbUrl: CloudinaryUrl.thumb(imageUrl),
        ),
      ),
    );
  }
}

// ── Full screen image viewer (no download button) ─────────────────────────────

class _FullScreenImage extends StatelessWidget {
  final String imageUrl;
  final String thumbUrl;
  const _FullScreenImage({
    required this.imageUrl,
    required this.thumbUrl,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Center(
        child: InteractiveViewer(
          child: CachedNetworkImage(
            imageUrl: imageUrl,
            fit: BoxFit.contain,
            placeholder: (_, __) => CachedNetworkImage(
              imageUrl: thumbUrl,
              fit: BoxFit.contain,
              fadeInDuration: Duration.zero,
              placeholder: (_, __) =>
              const Center(child: CircularProgressIndicator()),
              errorWidget: (_, __, ___) =>
              const Center(child: CircularProgressIndicator()),
            ),
            errorWidget: (_, __, ___) => const Icon(
              Icons.broken_image,
              color: Colors.white,
              size: 60,
            ),
          ),
        ),
      ),
    );
  }
}

// ── Poster card ───────────────────────────────────────────────────────────────

class _PosterCard extends StatelessWidget {
  final BoardPostModel post;
  const _PosterCard({required this.post});

  @override
  Widget build(BuildContext context) {
    final sub = [
      post.postedByProgram,
      post.postedByDepartment,
      post.postedByYear,
    ].where((s) => s != null && s.isNotEmpty).join(' • ');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F5FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.deepPurple.withOpacity(0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'POSTED BY',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.bold,
              color: Colors.deepPurple,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              UserAvatarWithBadge(
                uid: post.postedBy,
                photoUrl: post.postedByPhotoUrl,
                explicitRole: post.postedByRole,
                fallbackName: post.postedByName,
                radius: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      post.postedByName,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    if (sub.isNotEmpty)
                      Text(
                        sub,
                        style: const TextStyle(
                            fontSize: 12, color: Colors.black54),
                      ),
                    if (post.postedAt != null)
                      Text(
                        timeago.format(post.postedAt!),
                        style: const TextStyle(
                            fontSize: 11, color: Colors.black38),
                      ),
                  ],
                ),
              ),
              if (post.editedAt != null)
                Text('edited',
                    style:
                    TextStyle(fontSize: 10, color: Colors.grey.shade400)),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Generic field tile ────────────────────────────────────────────────────────

class _FieldTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color color;
  final Color? borderColor;
  final Widget child;

  const _FieldTile({
    required this.icon,
    required this.title,
    required this.color,
    this.borderColor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.bold,
              color: color,
              letterSpacing: 0.5,
            ),
          ),
        ]),
        const SizedBox(height: 6),
        child,
      ]),
    );
  }
}

// ── Phone & WhatsApp tile ─────────────────────────────────────────────────────

class _PhoneTile extends StatelessWidget {
  final String phone;
  final Future<void> Function(String) onCall;
  final Future<void> Function(String) onWhatsApp;

  const _PhoneTile({
    required this.phone,
    required this.onCall,
    required this.onWhatsApp,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kPhoneColor.withOpacity(0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(Icons.phone_outlined, color: kPhoneColor, size: 15),
            SizedBox(width: 6),
            Text(
              'PHONE & WHATSAPP',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: kPhoneColor,
                letterSpacing: 0.5,
              ),
            ),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: Text(
                phone,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14.5,
                  color: kPhoneColor,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => onCall(phone),
              icon: const Icon(Icons.call, size: 16, color: kPhoneColor),
              label: const Text('Call',
                  style: TextStyle(color: kPhoneColor, fontSize: 13)),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
            ),
            const SizedBox(width: 4),
            TextButton.icon(
              onPressed: () => onWhatsApp(phone),
              icon: const Icon(Icons.chat_outlined,
                  size: 16, color: Color(0xFF25D366)),
              label: const Text('WhatsApp',
                  style: TextStyle(color: Color(0xFF25D366), fontSize: 13)),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
            ),
          ]),
        ],
      ),
    );
  }
}

// ── Email tile ────────────────────────────────────────────────────────────────

class _EmailTile extends StatelessWidget {
  final String email;
  final Future<void> Function(String) onMail;
  const _EmailTile({required this.email, required this.onMail});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => onMail(email),
      onLongPress: () {
        Clipboard.setData(ClipboardData(text: email));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Email copied'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 2),
          ),
        );
      },
      child: _FieldTile(
        icon: Icons.email_outlined,
        title: 'Email',
        color: kEmailColor,
        borderColor: kEmailColor.withOpacity(0.25),
        child: Text(
          email,
          style: const TextStyle(
            color: kEmailColor,
            fontWeight: FontWeight.w600,
            fontSize: 14,
            decoration: TextDecoration.underline,
          ),
        ),
      ),
    );
  }
}

// ── Links tile ────────────────────────────────────────────────────────────────

class _LinksTile extends StatelessWidget {
  final List<BoardLink> links;
  final Future<void> Function(String) onLaunch;
  const _LinksTile({required this.links, required this.onLaunch});

  @override
  Widget build(BuildContext context) {
    return _FieldTile(
      icon: Icons.link,
      title: 'Links',
      color: kLinkColor,
      borderColor: kLinkColor.withOpacity(0.25),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: links
            .map((l) => GestureDetector(
          onTap: () => onLaunch(l.url),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              const Icon(Icons.open_in_new,
                  size: 14, color: kLinkColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  (l.label != null && l.label!.isNotEmpty)
                      ? l.label!
                      : l.url,
                  style: const TextStyle(
                    color: kLinkColor,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ]),
          ),
        ))
            .toList(),
      ),
    );
  }
}

// ── Attachments tile (non-image documents only) ───────────────────────────────

class _AttachmentsTile extends StatelessWidget {
  final List<BoardAttachment> attachments;
  final Map<String, bool> downloadingFile;
  final Future<void> Function(BoardAttachment) onDownload;

  const _AttachmentsTile({
    required this.attachments,
    required this.downloadingFile,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    return _FieldTile(
      icon: Icons.attach_file,
      title: 'Attachments',
      color: kFileColor,
      child: Column(
        children: attachments.map((att) {
          final loading = downloadingFile[att.name] ?? false;
          final isPdf = att.type == 'pdf';
          final icon = isPdf ? Icons.picture_as_pdf : Icons.description;
          final iconColor =
          isPdf ? Colors.red.shade700 : Colors.blue.shade700;
          return ListTile(
            contentPadding: EdgeInsets.zero,
            onTap: loading ? null : () => onDownload(att),
            leading: Icon(icon, color: iconColor),
            title: Text(att.name, style: const TextStyle(fontSize: 13)),
            subtitle: Text('${att.sizeKb} KB',
                style: const TextStyle(fontSize: 11)),
            trailing: loading
                ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(
              icon: const Icon(Icons.download_outlined,
                  color: Colors.deepPurple),
              onPressed: () => onDownload(att),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ── Tables tile (AI-extracted or manually created tables) ─────────────────────

class _TablesTile extends StatelessWidget {
  final List<BoardTable> tables;
  const _TablesTile({required this.tables});

  @override
  Widget build(BuildContext context) {
    final singleTitle = tables.length == 1 ? tables.first.title : null;
    final tileTitle = (singleTitle != null && singleTitle.isNotEmpty)
        ? singleTitle
        : (tables.length > 1 ? 'Tables' : 'Table');

    return _FieldTile(
      icon: Icons.table_chart_outlined,
      title: tileTitle,
      color: Colors.deepPurple,
      borderColor: Colors.deepPurple.withOpacity(0.25),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int tIdx = 0; tIdx < tables.length; tIdx++) ...[
            if (tIdx > 0) const SizedBox(height: 14),
            if (tables.length > 1 &&
                tables[tIdx].title != null &&
                tables[tIdx].title!.isNotEmpty) ...[
              Text(
                tables[tIdx].title!,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.deepPurple,
                ),
              ),
              const SizedBox(height: 6),
            ],
            _buildTableCard(tables[tIdx]),
          ],
        ],
      ),
    );
  }

  Widget _buildTableCard(BoardTable table) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            border: TableBorder.symmetric(
              inside: BorderSide(color: Colors.grey.shade200),
            ),
            children: [
              if (table.headers.isNotEmpty)
                TableRow(
                  decoration: const BoxDecoration(color: Color(0xFFEDE7F6)),
                  children: table.headers
                      .map(
                        (h) => Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 9),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                                minWidth: 64, maxWidth: 220),
                            child: Text(
                              h,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF4527A0),
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              for (int r = 0; r < table.rows.length; r++)
                TableRow(
                  decoration: BoxDecoration(
                    color: r.isEven ? Colors.white : const Color(0xFFFAF9FE),
                  ),
                  children: table.rows[r]
                      .map(
                        (cell) => Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                                minWidth: 64, maxWidth: 220),
                            child: Text(
                              cell,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: Colors.black87,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Interactive Poll Tile ─────────────────────────────────────────────────────

class _PollTile extends StatelessWidget {
  final BoardPostModel post;
  final String currentUid;
  final ValueChanged<int> onVote;

  const _PollTile({
    required this.post,
    required this.currentUid,
    required this.onVote,
  });

  @override
  Widget build(BuildContext context) {
    final poll = post.poll;
    if (poll == null) return const SizedBox.shrink();

    final totalVotes = post.totalPollVotes;
    final myVote = post.userPollVote(currentUid);

    return _FieldTile(
      icon: Icons.poll_outlined,
      title: 'Poll',
      color: Colors.deepPurple,
      borderColor: Colors.deepPurple.withOpacity(0.25),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            poll.question,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Colors.black87,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < poll.options.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildOptionBar(
              index: i,
              label: poll.options[i],
              votes: post.votesForPollOption(i),
              totalVotes: totalVotes,
              isSelected: myVote == i,
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '$totalVotes ${totalVotes == 1 ? 'vote' : 'votes'}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade600,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                myVote != null
                    ? '• Tap another option to change vote'
                    : '• Tap an option to vote',
                style: TextStyle(
                  fontSize: 11.5,
                  color: Colors.grey.shade500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOptionBar({
    required int index,
    required String label,
    required int votes,
    required int totalVotes,
    required bool isSelected,
  }) {
    final fraction = totalVotes > 0 ? votes / totalVotes : 0.0;
    final pct = (fraction * 100).round();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onVote(index),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFFF8F7FC),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected
                  ? Colors.deepPurple
                  : Colors.deepPurple.withOpacity(0.18),
              width: isSelected ? 1.5 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: fraction.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: Container(
                        color: isSelected
                            ? Colors.deepPurple.withOpacity(0.18)
                            : Colors.deepPurple.withOpacity(0.08),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  child: Row(
                    children: [
                      Icon(
                        isSelected
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 18,
                        color: isSelected
                            ? Colors.deepPurple
                            : Colors.grey.shade500,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                isSelected ? FontWeight.w700 : FontWeight.w500,
                            color: Colors.black87,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        totalVotes > 0 ? '$pct% ($votes)' : '0',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: isSelected
                              ? Colors.deepPurple
                              : Colors.grey.shade700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PostUpdateDialog extends StatefulWidget {
  const _PostUpdateDialog();

  @override
  State<_PostUpdateDialog> createState() => _PostUpdateDialogState();
}

class _PostUpdateDialogState extends State<_PostUpdateDialog> {
  final TextEditingController _ctrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _isRefining = false;
  String? _inlineError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focusNode.canRequestFocus) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _runInlineAI() async {
    if (_isRefining) return;
    final draft = _ctrl.text.trim();
    if (draft.isEmpty) {
      setState(() => _inlineError = 'Write a quick draft update first.');
      return;
    }
    setState(() {
      _isRefining = true;
      _inlineError = null;
    });
    final res = await GroqService().refineUpdateText(draft);
    if (!mounted) return;
    setState(() {
      _isRefining = false;
      if (res.text != null && res.text!.trim().isNotEmpty) {
        _ctrl.text = res.text!.trim();
        _ctrl.selection = TextSelection.collapsed(
          offset: _ctrl.text.length,
        );
      } else {
        _inlineError = res.error ?? 'Could not refine update.';
      }
    });
  }

  void _submit() {
    if (_isRefining) return;
    final v = _ctrl.text.trim();
    if (v.isEmpty) {
      setState(() => _inlineError = 'Please write an update first.');
      return;
    }
    Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.campaign_outlined,
                        color: Colors.deepPurple, size: 22),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Post an Update',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      onPressed:
                          _isRefining ? null : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded,
                          size: 20, color: Colors.black54),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFFF9F8FD),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.deepPurple.withOpacity(0.24),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: _ctrl,
                        focusNode: _focusNode,
                        maxLines: 5,
                        minLines: 3,
                        enabled: !_isRefining,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        textCapitalization: TextCapitalization.sentences,
                        onChanged: (_) {
                          if (_inlineError != null) {
                            setState(() => _inlineError = null);
                          }
                        },
                        style: const TextStyle(fontSize: 14, height: 1.4),
                        decoration: const InputDecoration(
                          hintText:
                              'Type your update draft… tap AI below right to polish it.',
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.fromLTRB(12, 12, 12, 4),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: _isRefining ? null : _runInlineAI,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.deepPurple.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color:
                                        Colors.deepPurple.withOpacity(0.28),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_isRefining)
                                      const SizedBox(
                                        width: 13,
                                        height: 13,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.deepPurple,
                                        ),
                                      )
                                    else
                                      const Icon(
                                        Icons.auto_awesome,
                                        size: 14,
                                        color: Colors.deepPurple,
                                      ),
                                    const SizedBox(width: 4),
                                    Text(
                                      _isRefining ? 'Analysing…' : 'AI',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.deepPurple,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (_inlineError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _inlineError!,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: ElevatedButton.icon(
                    onPressed: _isRefining ? null : _submit,
                    icon: const Icon(Icons.send_rounded, size: 16),
                    label: const Text('Post'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 9,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}