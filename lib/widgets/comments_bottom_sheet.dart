import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:timeago/timeago.dart' as timeago;
import '../models/board_post_model.dart';
import '../services/admin_service.dart';
import '../services/board_service.dart';
import '../services/user_service.dart';
import 'user_avatar_with_badge.dart';

/// Popup bottom sheet for reading and posting comments on a Campus Board post.
/// Always presented as a popup modal (no dedicated screen).
class CommentsBottomSheet extends StatefulWidget {
  final BoardPostModel post;
  const CommentsBottomSheet({super.key, required this.post});

  static Future<void> show(BuildContext context, BoardPostModel post) {
    return showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CommentsBottomSheet(post: post),
    );
  }

  @override
  State<CommentsBottomSheet> createState() => _CommentsBottomSheetState();
}

class _CommentsBottomSheetState extends State<CommentsBottomSheet> {
  final _boardService = BoardService();
  final _ctrl = TextEditingController();
  bool _sending = false;
  final String _currentUid = FirebaseAuth.instance.currentUser?.uid ?? '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    setState(() => _sending = true);
    try {
      String name = user.displayName ?? 'Student';
      String? photoUrl = user.photoURL;
      String? program, dept, year;
      try {
        final d = await UserService().getCurrentUserDataOnce(user.uid);
        if (d != null) {
          final storedName = (d['name'] as String?)?.trim() ?? '';
          if (storedName.isNotEmpty) name = storedName;
          final storedPhoto = (d['photoUrl'] as String?)?.trim() ?? '';
          if (storedPhoto.isNotEmpty) photoUrl = storedPhoto;
          program = d['program'] as String?;
          dept = d['department'] as String?;
          year = d['year'] as String?;
        }
      } catch (_) {}

      await _boardService.addComment(
        post: widget.post,
        text: text,
        uid: user.uid,
        authorName: name,
        authorPhotoUrl: photoUrl,
        authorRole: AdminService.getRole(user.uid),
        authorProgram: program,
        authorDepartment: dept,
        authorYear: year,
      );
      _ctrl.clear();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not post comment: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;
    final maxH = MediaQuery.of(context).size.height * 0.78;
    final isAdmin = AdminService.isAdmin(_currentUid);

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      padding: EdgeInsets.only(bottom: viewInsets),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag handle
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 6),
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
            child: Row(
              children: [
                const Icon(Icons.chat_bubble_outline_rounded,
                    color: Colors.deepPurple, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Comments',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Colors.black87,
                        ),
                      ),
                      Text(
                        widget.post.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade500,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: Colors.black54),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Comments stream
          Flexible(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _boardService.streamComments(widget.post.id),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final docs = snapshot.data?.docs ?? [];
                if (docs.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                        vertical: 36, horizontal: 20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.forum_outlined,
                            size: 42, color: Colors.grey.shade300),
                        const SizedBox(height: 10),
                        Text(
                          'No comments yet. Be the first to reply!',
                          style: TextStyle(
                            fontSize: 13.5,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  itemCount: docs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final doc = docs[i];
                    final d = doc.data();
                    final uid = d['uid'] as String? ?? '';
                    final name = d['authorName'] as String? ?? 'Student';
                    final photoUrl = d['authorPhotoUrl'] as String?;
                    final role =
                        AdminService.getRole(uid) ?? d['authorRole'] as String?;
                    final program = d['authorProgram'] as String? ?? '';
                    final dept = d['authorDepartment'] as String? ?? '';
                    final year = d['authorYear'] as String? ?? '';
                    final text = d['text'] as String? ?? '';
                    final rawTs = d['postedAt'];
                    final postedAt =
                        rawTs is Timestamp ? rawTs.toDate() : null;
                    final canDelete = uid == _currentUid || isAdmin;

                    final meta = [program, dept, year]
                        .where((s) => s.trim().isNotEmpty)
                        .join(' • ');

                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        UserAvatarWithBadge(
                          uid: uid,
                          fallbackName: name,
                          photoUrl: photoUrl,
                          explicitRole: role,
                          radius: 17,
                          backgroundColor: const Color(0xFFEDE7F6),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 11, vertical: 8),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF6F6FA),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                          color: Colors.black87,
                                        ),
                                      ),
                                    ),
                                    if (postedAt != null)
                                      Text(
                                        timeago.format(postedAt,
                                            locale: 'en_short'),
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.grey.shade500,
                                        ),
                                      ),
                                    if (canDelete) ...[
                                      const SizedBox(width: 4),
                                      GestureDetector(
                                        onTap: () =>
                                            _boardService.deleteComment(
                                          postId: widget.post.id,
                                          commentId: doc.id,
                                        ),
                                        child: Icon(
                                          Icons.delete_outline,
                                          size: 14,
                                          color: Colors.red.shade400,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                if (meta.isNotEmpty)
                                  Text(
                                    meta,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                Text(
                                  text,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: Colors.black87,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),

          // Input bar
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      minLines: 1,
                      maxLines: 3,
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Write a comment...',
                        hintStyle: TextStyle(
                            color: Colors.grey.shade400, fontSize: 14),
                        filled: true,
                        fillColor: const Color(0xFFF3F3F8),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded,
                            color: Colors.deepPurple),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
