import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../models/campus_model.dart';

/// Native-feeling full-screen WebView for a campus's custom portal page.
class CampusWebViewScreen extends StatefulWidget {
  final String initialUrl;

  const CampusWebViewScreen({
    super.key,
    required this.initialUrl,
  });

  /// Opens the campus portal using the standard screen transition inside the tab.
  static Future<void> open(
      BuildContext context, {
        required String url,
      }) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CampusWebViewScreen(initialUrl: url),
      ),
    );
  }

  @override
  State<CampusWebViewScreen> createState() => _CampusWebViewScreenState();
}

class _CampusWebViewScreenState extends State<CampusWebViewScreen> {
  static const Color _kSurfaceBg = Color(0xFFF3EFFA);

  late final WebViewController _controller;
  late String _targetUrl;
  late String _lastMainFrameUrl;

  double _progress = 0.0;
  bool _hasFirstPageFinished = false;
  bool _splashRemoved = false;
  bool _hasError = false;
  bool _errorInCurrentLoad = false;
  bool _pickingFiles = false;
  bool _disposed = false;
  double _swipeDragDeltaX = 0.0;

  @override
  void initState() {
    super.initState();
    _targetUrl = _normalizeInitialUrl(widget.initialUrl);
    _lastMainFrameUrl = _targetUrl;
    _initController();
  }

  /// Accepts https URLs, upgrades http to https (Android blocks cleartext
  /// traffic), adds https:// to bare domains, and otherwise falls back to the
  /// default portal (the hosted advertisement page).
  String _normalizeInitialUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return CampusModel.defaultPortalUrl;
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.scheme == 'https' && parsed.host.isNotEmpty) {
      return trimmed;
    }
    if (parsed != null && parsed.scheme == 'http' && parsed.host.isNotEmpty) {
      return trimmed.replaceFirst(RegExp(r'^http://', caseSensitive: false), 'https://');
    }
    if (parsed != null && !parsed.hasScheme && trimmed.contains('.')) {
      return 'https://$trimmed';
    }
    return CampusModel.defaultPortalUrl;
  }

  void _initController() {
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..enableZoom(false)
      ..setBackgroundColor(_kSurfaceBg)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (int progress) {
            if (!mounted || _disposed) return;
            setState(() {
              _progress = (progress / 100.0).clamp(0.0, 1.0);
            });
          },
          onPageStarted: (String url) {
            if (!mounted || _disposed) return;
            if (url.startsWith('data:') || url == 'about:blank') return;
            setState(() {
              _lastMainFrameUrl = url;
              _targetUrl = url;
              _errorInCurrentLoad = false;
              _hasError = false;
              _progress = 0.08;
            });
          },
          onPageFinished: (String url) {
            if (!mounted || _disposed) return;
            if (url.startsWith('data:') || url == 'about:blank') return;
            unawaited(_applyNativeInteractionRules());
            if (_errorInCurrentLoad || _hasError) return;
            setState(() {
              _progress = 1.0;
              _hasFirstPageFinished = true;
            });
          },
          onWebResourceError: (WebResourceError error) {
            if (!mounted || _disposed) return;
            final isMain = error.isForMainFrame ?? true;
            if (!isMain) return;
            // Ignore benign navigation cancellations (e.g. external app handoff).
            if (error.errorCode == -999) return;
            setState(() {
              _errorInCurrentLoad = true;
              _hasError = true;
            });
          },
          onHttpError: (HttpResponseError error) {
            if (!mounted || _disposed) return;
            final status = error.response?.statusCode ?? 0;
            if (status < 400) return;
            final reqUri = error.request?.uri;
            final matchesMain = reqUri == null ||
                _urlsMatch(reqUri.toString(), _lastMainFrameUrl);
            if (!matchesMain) return;
            setState(() {
              _errorInCurrentLoad = true;
              _hasError = true;
            });
          },
          onNavigationRequest: _handleNavigationRequest,
        ),
      );

    final platformController = _controller.platform;
    if (platformController is AndroidWebViewController) {
      platformController.setOnShowFileSelector(_handleAndroidFileSelector);
    }

    _controller.loadRequest(Uri.parse(_targetUrl));
  }

  FutureOr<NavigationDecision> _handleNavigationRequest(
      NavigationRequest request,
      ) {
    final rawUrl = request.url.trim();
    final uri = Uri.tryParse(rawUrl);
    final scheme = (uri?.scheme ?? '').toLowerCase();
    final host = (uri?.host ?? '').toLowerCase();

    if (scheme == 'javascript' || scheme == 'file') {
      return NavigationDecision.prevent;
    }

    if (scheme == 'about') {
      return request.isMainFrame
          ? NavigationDecision.prevent
          : NavigationDecision.navigate;
    }

    final isWhatsAppWeb = (scheme == 'https' || scheme == 'http') &&
        (host == 'wa.me' ||
            host.endsWith('.wa.me') ||
            host == 'api.whatsapp.com');

    if (isWhatsAppWeb ||
        (scheme.isNotEmpty && scheme != 'https' && scheme != 'http')) {
      if (uri != null) {
        unawaited(_launchExternalUri(uri));
      }
      return NavigationDecision.prevent;
    }

    if (scheme == 'https' || scheme == 'http') {
      if (request.isMainFrame) {
        _lastMainFrameUrl = rawUrl;
      }
      return NavigationDecision.navigate;
    }

    return NavigationDecision.prevent;
  }

  Future<void> _launchExternalUri(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Best-effort fallback if an Android intent:// URI carries a browser fallback URL.
      if (uri.scheme.toLowerCase() == 'intent') {
        final match =
        RegExp(r'S\.browser_fallback_url=([^;]+)').firstMatch(uri.toString());
        final encoded = match?.group(1);
        if (encoded != null && encoded.isNotEmpty) {
          final fallbackUri = Uri.tryParse(Uri.decodeComponent(encoded));
          if (fallbackUri != null &&
              (fallbackUri.scheme == 'https' || fallbackUri.scheme == 'http')) {
            try {
              await launchUrl(
                fallbackUri,
                mode: LaunchMode.externalApplication,
              );
            } catch (_) {}
          }
        }
      }
    }
  }

  bool _urlsMatch(String a, String b) {
    final ua = Uri.tryParse(a.trim());
    final ub = Uri.tryParse(b.trim());
    if (ua == null || ub == null) return a.trim() == b.trim();
    String normPath(String p) =>
        p.endsWith('/') && p.length > 1 ? p.substring(0, p.length - 1) : p;
    return ua.scheme == ub.scheme &&
        ua.host == ub.host &&
        normPath(ua.path) == normPath(ub.path) &&
        ua.query == ub.query;
  }

  Future<void> _applyNativeInteractionRules() async {
    if (_disposed || !mounted) return;
    const js = r'''
      (function() {
        try {
          var id = 'campusova-native-webview-style';
          if (!document.getElementById(id)) {
            var style = document.createElement('style');
            style.id = id;
            style.textContent =
              'body, body *:not(input):not(textarea):not(select):not([contenteditable="true"]) {' +
              '  -webkit-touch-callout: none;' +
              '  -webkit-user-select: none;' +
              '  user-select: none;' +
              '  -webkit-tap-highlight-color: transparent;' +
              '}' +
              'input, textarea, select, [contenteditable="true"] {' +
              '  -webkit-user-select: text !important;' +
              '  user-select: text !important;' +
              '}';
            (document.head || document.documentElement).appendChild(style);
          }
          if (!window.__campusovaCtxGuard) {
            window.__campusovaCtxGuard = true;
            document.addEventListener('contextmenu', function(e) {
              var t = e.target;
              if (t && t.closest && t.closest('input, textarea, select, [contenteditable="true"]')) {
                return;
              }
              e.preventDefault();
            }, false);
          }
        } catch (_) {}
      })();
    ''';
    try {
      await _controller.runJavaScript(js);
    } catch (_) {}
  }

  Future<List<String>> _handleAndroidFileSelector(
      FileSelectorParams params,
      ) async {
    if (_pickingFiles || _disposed) return const <String>[];
    _pickingFiles = true;
    try {
      final allowMultiple = params.mode == FileSelectorMode.openMultiple;
      final selection = _resolveFilePickerConfig(params.acceptTypes);
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: allowMultiple,
        type: selection.$1,
        allowedExtensions: selection.$2,
        withData: false,
      );
      if (result == null) return const <String>[];
      return result.paths
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .map((p) => Uri.file(p).toString())
          .toList();
    } catch (_) {
      return const <String>[];
    } finally {
      _pickingFiles = false;
    }
  }

  (FileType, List<String>?) _resolveFilePickerConfig(
      List<String> rawAcceptTypes,
      ) {
    final cleaned = rawAcceptTypes
        .expand((item) => item.split(','))
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();

    if (cleaned.isEmpty || cleaned.contains('*/*')) {
      return (FileType.any, null);
    }

    const imageExtSet = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'heic', 'bmp'};
    final onlyImages = cleaned.every((item) =>
    item == 'image/*' ||
        item.startsWith('image/') ||
        (item.startsWith('.') && imageExtSet.contains(item.substring(1))));
    if (onlyImages) {
      return (FileType.image, null);
    }

    const mimeToExt = {
      'application/pdf': 'pdf',
      'application/msword': 'doc',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      'docx',
      'application/vnd.ms-excel': 'xls',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet':
      'xlsx',
      'text/plain': 'txt',
      'text/csv': 'csv',
      'image/jpeg': 'jpg',
      'image/jpg': 'jpg',
      'image/png': 'png',
      'image/webp': 'webp',
    };

    final extensions = <String>{};
    for (final item in cleaned) {
      if (item.endsWith('/*')) {
        return (FileType.any, null);
      }
      if (item.startsWith('.') && item.length > 1) {
        extensions.add(item.substring(1));
      } else if (mimeToExt.containsKey(item)) {
        extensions.add(mimeToExt[item]!);
      } else {
        return (FileType.any, null);
      }
    }

    if (extensions.isEmpty) {
      return (FileType.any, null);
    }
    return (FileType.custom, extensions.toList());
  }

  void _retry() {
    if (!mounted || _disposed) return;
    setState(() {
      _errorInCurrentLoad = false;
      _hasError = false;
      _progress = 0.08;
    });
    _controller.loadRequest(Uri.parse(_targetUrl));
  }

  /// Goes back through the page history first (also when an error screen is
  /// showing), and closes the screen only when there is no history left.
  Future<void> _handleBackNavigation() async {
    try {
      if (await _controller.canGoBack()) {
        await _controller.goBack();
        return;
      }
    } catch (_) {}
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _disposed = true;
    final platformController = _controller.platform;
    if (platformController is AndroidWebViewController) {
      platformController.setOnShowFileSelector(null);
    }
    unawaited(_controller.loadHtmlString('<html></html>').catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showTopProgress = !_hasError && _hasFirstPageFinished && _progress < 1.0;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_handleBackNavigation());
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
        ),
        child: Scaffold(
          backgroundColor: _kSurfaceBg,
          body: Column(
            children: [
              // Native white top bar: back button plus the "Personalised" pill.
              Container(
                color: Colors.white,
                child: SafeArea(
                  bottom: false,
                  child: SizedBox(
                    height: 48,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Back',
                          onPressed: () => unawaited(_handleBackNavigation()),
                          icon: const Icon(
                            Icons.arrow_back,
                            color: Colors.black87,
                          ),
                        ),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF3E8FF),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 15,
                                    color: Color(0xFF5B2D8E),
                                  ),
                                  SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      'Personalised for your campus',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF43206B),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 2.5,
                child: showTopProgress || (!_hasError && !_hasFirstPageFinished)
                    ? LinearProgressIndicator(
                  value: _progress >= 0.08 && _progress < 1.0
                      ? _progress
                      : null,
                  minHeight: 2.5,
                  backgroundColor: const Color(0xFFE5DCF5),
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    Colors.deepPurple,
                  ),
                )
                    : const ColoredBox(color: Color(0xFFECEAF2)),
              ),
              Expanded(
                child: Stack(
                  children: [
                    WebViewWidget(controller: _controller),

                    // Branded purple splash hiding WebView until first load completes.
                    if (!_splashRemoved && !_hasError)
                      Positioned.fill(
                        child: IgnorePointer(
                          ignoring: _hasFirstPageFinished,
                          child: AnimatedOpacity(
                            opacity: _hasFirstPageFinished ? 0.0 : 1.0,
                            duration: const Duration(milliseconds: 280),
                            curve: Curves.easeOut,
                            onEnd: () {
                              if (_hasFirstPageFinished && mounted) {
                                setState(() => _splashRemoved = true);
                              }
                            },
                            child: _buildBrandedSplash(),
                          ),
                        ),
                      ),

                    // Full-screen friendly error state (never exposes Chrome error page).
                    if (_hasError) Positioned.fill(child: _buildErrorState()),

                    // iOS left-edge swipe back gesture -> navigates WebView history or returns.
                    if (defaultTargetPlatform == TargetPlatform.iOS)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: 24,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragStart: (_) => _swipeDragDeltaX = 0.0,
                          onHorizontalDragUpdate: (d) =>
                          _swipeDragDeltaX += d.delta.dx,
                          onHorizontalDragEnd: (d) {
                            if (_swipeDragDeltaX > 40 ||
                                (d.primaryVelocity ?? 0) > 300) {
                              unawaited(_handleBackNavigation());
                            }
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBrandedSplash() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.deepPurple.shade600,
            Colors.deepPurple.shade800,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 82,
              height: 82,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.22),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.asset(
                  'assets/icon/icon.png',
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Icon(
                    Icons.school_rounded,
                    color: Colors.deepPurple,
                    size: 42,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 22),
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.6,
                valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Container(
      color: _kSurfaceBg,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: Colors.deepPurple.withValues(alpha: 0.10),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                size: 36,
                color: Colors.deepPurple,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              "Couldn't load this section",
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Color(0xFF2D1B69),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Please check your internet connection and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                color: Colors.grey.shade600,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.deepPurple,
                    side: BorderSide(
                      color: Colors.deepPurple.withValues(alpha: 0.35),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 11,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Back',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 12),
                ElevatedButton.icon(
                  onPressed: _retry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text(
                    'Retry',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 11,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}