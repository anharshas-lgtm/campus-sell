import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/remote_config_service.dart';

/// Full-screen blocking gate shown at startup when Firebase Remote Config
/// requires a mandatory app update.
class UpdateRequiredScreen extends StatefulWidget {
  final VoidCallback onCheckPassed;

  const UpdateRequiredScreen({super.key, required this.onCheckPassed});

  @override
  State<UpdateRequiredScreen> createState() => _UpdateRequiredScreenState();
}

class _UpdateRequiredScreenState extends State<UpdateRequiredScreen> {
  bool _checking = false;

  Future<void> _openUpdateLink() async {
    final uri = Uri.tryParse(RemoteConfigService.updateUrl);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open update link.')),
      );
    }
  }

  Future<void> _recheck() async {
    setState(() => _checking = true);
    await RemoteConfigService.refresh();
    if (!mounted) return;
    setState(() => _checking = false);
    if (!RemoteConfigService.isUpdateRequired) {
      widget.onCheckPassed();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Update is still required to continue.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final minVer = RemoteConfigService.minRequiredVersion.trim();
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(22),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.shade50,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.system_update_rounded,
                      size: 56,
                      color: Colors.deepPurple,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    RemoteConfigService.updateTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    RemoteConfigService.updateMessage,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14.5,
                      color: Colors.grey.shade700,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      minVer.isNotEmpty
                          ? 'Installed: v${RemoteConfigService.currentVersion}  •  Required: v$minVer'
                          : 'Installed: v${RemoteConfigService.currentVersion}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _openUpdateLink,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.download_rounded),
                      label: const Text(
                        'Update Now',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton.icon(
                        onPressed: () => Share.share(
                          '${RemoteConfigService.updateTitle}\n\n'
                          '${RemoteConfigService.updateMessage}\n\n'
                          'Update link: ${RemoteConfigService.updateUrl}',
                        ),
                        icon: const Icon(Icons.share_outlined, size: 17),
                        label: const Text('Forward Link'),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: _checking ? null : _recheck,
                        icon: _checking
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Check Again'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
