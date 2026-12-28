import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Modal dialog for Firebase in-app messages and notification links.
/// Users can open the target/update URL or forward the message + link to other apps.
class InAppMessageDialog extends StatelessWidget {
  final String title;
  final String body;
  final String? link;
  final String? actionLabel;
  final String type; // 'update' | 'announcement' | 'info'
  final bool dismissible;
  final VoidCallback? onDismiss;

  const InAppMessageDialog({
    super.key,
    required this.title,
    required this.body,
    this.link,
    this.actionLabel,
    this.type = 'info',
    this.dismissible = true,
    this.onDismiss,
  });

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String body,
    String? link,
    String? actionLabel,
    String type = 'info',
    bool dismissible = true,
    VoidCallback? onDismiss,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: dismissible,
      builder: (ctx) => InAppMessageDialog(
        title: title,
        body: body,
        link: link,
        actionLabel: actionLabel,
        type: type,
        dismissible: dismissible,
        onDismiss: () {
          Navigator.of(ctx).pop();
          onDismiss?.call();
        },
      ),
    );
  }

  Future<void> _openLink(BuildContext context) async {
    final raw = link?.trim() ?? '';
    if (raw.isEmpty) return;
    final target = (raw.startsWith('http://') || raw.startsWith('https://'))
        ? raw
        : 'https://$raw';
    final uri = Uri.tryParse(target);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $target')),
      );
    }
  }

  void _forwardMessage() {
    final buffer = StringBuffer();
    if (title.isNotEmpty) buffer.writeln(title);
    if (body.isNotEmpty) buffer.writeln('\n$body');
    if (link != null && link!.trim().isNotEmpty) {
      buffer.writeln('\n${link!.trim()}');
    }
    Share.share(buffer.toString().trim());
  }

  @override
  Widget build(BuildContext context) {
    final isUpdate = type == 'update';
    final accent = isUpdate ? Colors.deepPurple : Colors.teal.shade700;
    final hasLink = link != null && link!.trim().isNotEmpty;
    final ctaLabel = (actionLabel != null && actionLabel!.trim().isNotEmpty)
        ? actionLabel!.trim()
        : (isUpdate ? 'Update Now' : 'Open Link');

    return PopScope(
      canPop: dismissible,
      child: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: accent.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      isUpdate
                          ? Icons.system_update_outlined
                          : Icons.campaign_outlined,
                      color: accent,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title.isNotEmpty ? title : 'Notice',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade800,
                    height: 1.45,
                  ),
                ),
              ],
              if (hasLink) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.link_rounded, size: 16, color: accent),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          link!.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.blue.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (dismissible)
                    TextButton(
                      onPressed:
                          onDismiss ?? () => Navigator.of(context).pop(),
                      child: const Text('Close'),
                    ),
                  TextButton.icon(
                    onPressed: _forwardMessage,
                    icon: const Icon(Icons.forward_to_inbox_outlined, size: 17),
                    label: const Text('Forward'),
                  ),
                  if (hasLink) ...[
                    const SizedBox(width: 6),
                    ElevatedButton.icon(
                      onPressed: () => _openLink(context),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: Icon(
                        isUpdate
                            ? Icons.download_rounded
                            : Icons.open_in_new_rounded,
                        size: 16,
                      ),
                      label: Text(ctaLabel),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
