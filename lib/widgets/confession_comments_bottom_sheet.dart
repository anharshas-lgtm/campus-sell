import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../services/confession_service.dart';

/// Anonymous comments popup for a confession.
/// Commenter names are shown as "Anonymous" — no real names, no avatars.
class ConfessionCommentsBottomSheet extends StatefulWidget {
  final String confessionId;
  final String campusId;
  final bool isAdmin;

  const ConfessionCommentsBottomSheet({
    super.key,
    required this.confessionId,
    required this.campusId,
    required this.isAdmin,
  });

  static Future<void> show(
    BuildContext context, {
    required String confessionId,
    required String campusId,
    required bool isAdmin,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ConfessionCommentsBottomSheet(
        confessionId: confessionId,
        campusId: campusId,
        isAdmin: isAdmin,
      ),
    );
  }

  @override
  State<ConfessionCommentsBottomSheet> createState() =>
      _ConfessionCommentsBottomSheetState();
}

class _ConfessionCommentsBottomSheetState
    extends State<ConfessionCommentsBottomSheet> {
  final _ctrl = TextEditingController();
  final _service = ConfessionService();
  bool _sending = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    setState(() => _sending = true);
    try {
      await _service.addComment(
        confessionId: widget.confessionId,
        text: text,
        uid: uid,
      );
      _ctrl.clear();
    } catch (_) {
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _delete(String commentId) async {
    await _service.deleteComment(
      confessionId: widget.confessionId,
      commentId: commentId,
    );
  }

  Future<void> _reportComment(String commentId) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    const reasons = [
      'Offensive / Hateful',
      'Harassment',
      'Threat / Violence',
      'Spam',
      'Privacy Violation',
    ];
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Report Comment',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        children: reasons
            .map((r) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, r),
                  child: Text(r, style: const TextStyle(fontSize: 14)),
                ))
            .toList(),
      ),
    );
    if (selected == null) return;
    await _service.reportComment(
      confessionId: widget.confessionId,
      commentId: commentId,
      reportedBy: uid,
      reason: selected,
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Comment reported. Thank you.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      expand: false,
      builder: (ctx, scrollCtrl) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: Column(
          children: [
            // Handle
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 4),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2)),
            ),
            // Header
            Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.chat_bubble_outline,
                      color: Colors.deepPurple, size: 20),
                  const SizedBox(width: 8),
                  const Text(
                    'Anonymous Comments',
                    style: TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            // Comments list
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
                stream: _service.streamComments(widget.confessionId),
                builder: (ctx, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(
                        child: CircularProgressIndicator());
                  }
                  final docs = snap.data?.docs ?? [];
                  if (docs.isEmpty) {
                    return Center(
                      child: Text(
                        'No comments yet.\nBe the first to comment anonymously!',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Colors.grey.shade500, fontSize: 14),
                      ),
                    );
                  }
                  return ListView.builder(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    itemCount: docs.length,
                    itemBuilder: (ctx, i) {
                      final d =
                          docs[i].data() as Map<String, dynamic>;
                      final commentId = docs[i].id;
                      final text = d['text']?.toString() ?? '';
                      final postedAt =
                          (d['postedAt'] as Timestamp?)?.toDate();
                      final timeStr = postedAt != null
                          ? _formatTime(postedAt)
                          : '';

                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8F8F8),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                // Anonymous icon
                                CircleAvatar(
                                  radius: 13,
                                  backgroundColor: Colors.deepPurple
                                      .withOpacity(0.12),
                                  child: const Text('🕵️',
                                      style: TextStyle(fontSize: 13)),
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'Anonymous',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.deepPurple,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  timeStr,
                                  style: TextStyle(
                                      fontSize: 10.5,
                                      color: Colors.grey.shade500),
                                ),
                                const SizedBox(width: 8),
                                GestureDetector(
                                  onTap: () => _reportComment(commentId),
                                  child: Icon(
                                    Icons.flag_outlined,
                                    size: 16,
                                    color: Colors.grey.shade500,
                                  ),
                                ),
                                if (widget.isAdmin) ...[
                                  const SizedBox(width: 6),
                                  GestureDetector(
                                    onTap: () => _delete(commentId),
                                    child: const Icon(
                                        Icons.delete_outline,
                                        size: 16,
                                        color: Colors.red),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(text,
                                style: const TextStyle(
                                    fontSize: 14, height: 1.4)),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            // Input
            Padding(
              padding: EdgeInsets.only(
                  left: 12, right: 12, bottom: bottom + 16, top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      maxLines: 1,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: 'Comment anonymously…',
                        hintStyle: TextStyle(
                            color: Colors.grey.shade400, fontSize: 14),
                        filled: true,
                        fillColor: const Color(0xFFF3F3F3),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _sending
                      ? const SizedBox(
                          width: 36,
                          height: 36,
                          child: CircularProgressIndicator(strokeWidth: 2.5))
                      : IconButton(
                          onPressed: _send,
                          icon: const Icon(Icons.send_rounded,
                              color: Colors.deepPurple),
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    return '${diff.inDays}d';
  }
}
