import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../constants/board_constants.dart';
import '../models/board_post_model.dart';
import '../models/campus_model.dart';
import '../services/admin_service.dart';
import '../services/admob_service.dart';
import '../services/board_service.dart';
import '../services/campus_service.dart';
import '../services/department_service.dart';
import '../services/groq_service.dart';
import '../services/user_service.dart';
import '../widgets/user_avatar_with_badge.dart';

class CreateBoardPostScreen extends StatefulWidget {
  final String campusId;
  final BoardPostModel? existingPost; // non-null = edit mode
  final VoidCallback? onBack;
  final VoidCallback? onPosted;

  const CreateBoardPostScreen({
    super.key,
    required this.campusId,
    this.existingPost,
    this.onBack,
    this.onPosted,
  });

  @override
  State<CreateBoardPostScreen> createState() =>
      _CreateBoardPostScreenState();
}

enum _PostMode { ai, manual }

class _CreateBoardPostScreenState extends State<CreateBoardPostScreen> {
  final _boardService = BoardService();
  _PostMode _mode = _PostMode.ai;
  bool _isPosting = false;
  String _statusMessage = '';

  // AI mode
  final _aiTextController = TextEditingController();
  final GlobalKey _aiPreviewKey = GlobalKey();
  bool _isAiTextCollapsed = false;
  GroqResult? _aiResult;

  // Manual mode fields
  final _manTitleCtrl = TextEditingController();
  final _manSummaryCtrl = TextEditingController();
  final _manDetailsCtrl = TextEditingController();
  final _manVenueCtrl = TextEditingController();
  final _manContactNameCtrl = TextEditingController();
  final _manPhoneCtrl = TextEditingController();
  final _manEmailCtrl = TextEditingController();
  String? _manCategory;
  String _manUrgency = 'low';
  DateTime? _manEventDate;
  TimeOfDay? _manEventTime;
  DateTime? _manDeadline;
  TimeOfDay? _manDeadlineTime;
  final List<_LinkEntry> _manLinks = [];
  final List<_TableEntry> _manTables = [];

  // AI preview editable fields
  final _prevTitleCtrl = TextEditingController();
  final _prevSummaryCtrl = TextEditingController();
  final _prevDetailsCtrl = TextEditingController();
  final _prevVenueCtrl = TextEditingController();
  final _prevContactNameCtrl = TextEditingController();
  final _prevPhoneCtrl = TextEditingController();
  final _prevEmailCtrl = TextEditingController();
  String _prevCategory = 'general';
  String _prevUrgency = 'low';
  DateTime? _prevEventDate;
  TimeOfDay? _prevEventTime;
  DateTime? _prevDeadline;
  TimeOfDay? _prevDeadlineTime;
  final List<_LinkEntry> _prevLinks = [];
  final List<_TableEntry> _prevTables = [];
  _PollEntry? _pollEntry;

  // Shared attachments
  List<PlatformFile> _files = [];
  List<BoardAttachment> _existingAttachments = [];
  String? _existingImageUrl;
  final Map<String, String?> _pdfThumbPaths = {};
  final Set<String> _pdfThumbLoading = {};
  // AI media (image / PDF) gating
  bool _aiMediaUnlocked = false; // ad watched, not yet used for a conversion
  String? _extractedMediaSignature; // image|pdf already converted into text
  String _lastExtractedText = '';
  final Set<String> _extraAttachmentPaths = {}; // files added below without AI ads

  static bool _isImageExt(String ext) =>
      ['jpg', 'jpeg', 'png', 'webp', 'gif'].contains(ext.toLowerCase());

  int get _tileNewFileIndex => _files.indexWhere(
        (f) => f.path != null && _isImageExt(f.extension ?? ''),
  );

  bool get _legacyImageIsTile =>
      _tileNewFileIndex == -1 && _hasLegacyCoverImage;

  int get _tileExistingAttachmentIndex {
    if (_tileNewFileIndex != -1 || _hasLegacyCoverImage) return -1;
    if (_existingImageUrl != null && _existingImageUrl!.isNotEmpty) {
      return _existingAttachments.indexWhere(
            (a) => a.type == 'image' && a.url == _existingImageUrl,
      );
    }
    return -1;
  }

  List<PlatformFile> get _mediaImageCandidates => _files
      .where((f) =>
          f.path != null &&
          !_extraAttachmentPaths.contains(f.path) &&
          _isImageExt(f.extension ?? ''))
      .toList();

  List<PlatformFile> get _mediaPdfCandidates => _files
      .where((f) =>
          f.path != null &&
          !_extraAttachmentPaths.contains(f.path) &&
          (f.extension?.toLowerCase() ?? '') == 'pdf')
      .toList();

  bool get _isEditMode => widget.existingPost != null;
  bool get _hasLegacyCoverImage =>
      _existingImageUrl != null &&
          !_existingAttachments.any(
                (a) => a.type == 'image' && a.url == _existingImageUrl,
          );
  int get _totalAttachmentCount =>
      _existingAttachments.length + (_hasLegacyCoverImage ? 1 : 0) + _files.length;

  // Advanced target audience filters (empty = everyone on campus)
  final Set<String> _targetPrograms = {};
  final Set<String> _targetDepartments = {};
  final Set<String> _targetYears = {};
  List<String> _campusPrograms = List.from(CampusModel.defaultPrograms);
  List<String> _campusDepartments = [];
  bool _loadingDepartments = true;

  TimeOfDay? _extractTime(DateTime? dt, String? timeStr) {
    final parsed = GroqResult.parseTimeString(timeStr);
    if (parsed != null) return TimeOfDay(hour: parsed.$1, minute: parsed.$2);
    if (dt != null && (dt.hour != 0 || dt.minute != 0)) {
      return TimeOfDay(hour: dt.hour, minute: dt.minute);
    }
    return null;
  }

  DateTime? _combineDateTime(DateTime? date, TimeOfDay? time) {
    if (date == null) return null;
    if (time == null) return DateTime(date.year, date.month, date.day);
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  String? _formatTimeOfDay(TimeOfDay? time) {
    if (time == null) return null;
    return GroqResult.formatTime12h(time.hour, time.minute);
  }

  @override
  void initState() {
    super.initState();
    _loadCampusDepartments();
    if (AdminService.rolesNotifier.value.isEmpty) {
      AdminService.loadAdmins();
    }
    if (!_isEditMode) {
      final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
      if (!AdminService.isAdmin(uid)) {
        AdMobService().preloadRewardedMediaAd();
      }
    }
    if (_isEditMode) {
      final p = widget.existingPost!;
      _mode = _PostMode.manual;
      _manTitleCtrl.text = p.title;
      _manSummaryCtrl.text = p.summary;
      _manDetailsCtrl.text = p.details;
      _manVenueCtrl.text = p.venue ?? '';
      _manContactNameCtrl.text = p.contactName ?? '';
      _manPhoneCtrl.text = p.contactPhone ?? '';
      _manEmailCtrl.text = p.contactEmail ?? '';
      _manCategory = p.category;
      _manUrgency = p.urgencyLevel;
      _manEventDate = p.eventDate;
      _manEventTime = _extractTime(p.eventDate, p.eventTime);
      _manDeadline = p.deadlineAt;
      _manDeadlineTime = _extractTime(p.deadlineAt, p.deadlineTime);
      _targetPrograms.addAll(p.targetPrograms);
      _targetDepartments.addAll(p.targetDepartments);
      _targetYears.addAll(p.targetYears);
      _aiTextController.text = p.rawContent;
      for (final l in p.links) {
        _manLinks.add(_LinkEntry(url: l.url, label: l.label ?? ''));
      }
      for (final t in p.tables) {
        _manTables.add(_TableEntry.fromBoardTable(t));
      }
      if (p.poll != null) {
        _pollEntry = _PollEntry.fromBoardPoll(p.poll!);
      }
      _existingAttachments = List<BoardAttachment>.from(p.attachments);
      final trimmedImg = (p.imageUrl ?? '').trim();
      _existingImageUrl = trimmedImg.isEmpty ? null : trimmedImg;
      for (final att in _existingAttachments) {
        if (att.type == 'pdf' && att.url.isNotEmpty) {
          _ensureRemotePdfThumbnail(att.url);
        }
      }
    }
  }

  Future<void> _loadCampusDepartments() async {
    final results = await Future.wait([
      DepartmentService().fetchDepartments(widget.campusId),
      CampusService().fetchCampusPrograms(
        widget.campusId,
        extraInclude: _targetPrograms.toList(),
      ),
    ]);
    if (mounted) {
      setState(() {
        _campusDepartments = results[0];
        _campusPrograms = results[1];
        _loadingDepartments = false;
      });
    }
  }

  @override
  void dispose() {
    _aiTextController.dispose();
    _manTitleCtrl.dispose();
    _manSummaryCtrl.dispose();
    _manDetailsCtrl.dispose();
    _manVenueCtrl.dispose();
    _manContactNameCtrl.dispose();
    _manPhoneCtrl.dispose();
    _manEmailCtrl.dispose();
    _prevTitleCtrl.dispose();
    _prevSummaryCtrl.dispose();
    _prevDetailsCtrl.dispose();
    _prevVenueCtrl.dispose();
    _prevContactNameCtrl.dispose();
    _prevPhoneCtrl.dispose();
    _prevEmailCtrl.dispose();
    _pollEntry?.dispose();
    for (final l in _manLinks) {
      l.dispose();
    }
    for (final l in _prevLinks) {
      l.dispose();
    }
    for (final t in _manTables) {
      t.dispose();
    }
    for (final t in _prevTables) {
      t.dispose();
    }
    super.dispose();
  }

  // ── File picking ───────────────────────────────────────────────────────────

  Future<void> _pickImage() async {
    final remaining = kMaxFileCount - _totalAttachmentCount;
    if (remaining <= 0) {
      _showError('Maximum $kMaxFileCount files allowed.');
      return;
    }
    // Use image_picker so Android 13+ uses the system Photo Picker without READ_MEDIA_* permissions
    final picker = ImagePicker();
    final List<XFile> picked;
    if (remaining == 1) {
      final one = await picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
      );
      picked = one != null ? [one] : [];
    } else {
      picked = await picker.pickMultiImage(
        imageQuality: 85,
        limit: remaining,
      );
    }
    if (picked.isEmpty) return;
    final platformFiles = await Future.wait(
      picked.map((xFile) async {
        final size = await File(xFile.path).length();
        return PlatformFile(
          name: xFile.name,
          path: xFile.path,
          size: size,
        );
      }),
    );
    _addFiles(platformFiles, markAsExtraAttachment: _mode == _PostMode.ai);
  }

  Future<void> _pickDocument() async {
    if (_totalAttachmentCount >= kMaxFileCount) {
      _showError('Maximum $kMaxFileCount files allowed.');
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'doc', 'docx'],
      allowMultiple: true,
      withData: false,
    );
    if (result == null) return;

    final processed = <PlatformFile>[];
    final hasPdf = result.files.any(
          (f) => (f.extension?.toLowerCase() ?? '') == 'pdf' && f.path != null,
    );
    if (hasPdf && mounted) {
      setState(() {
        _isPosting = true;
        _statusMessage = 'Compressing PDF…';
      });
    }
    try {
      for (final f in result.files) {
        final ext = f.extension?.toLowerCase() ?? '';
        if (ext == 'pdf' && f.path != null) {
          final compressedFile = await BoardService.compressPdf(File(f.path!));
          final compressedSize = await compressedFile.length();
          processed.add(PlatformFile(
            name: f.name,
            path: compressedFile.path,
            size: compressedSize,
          ));
        } else {
          processed.add(f);
        }
      }
    } finally {
      if (hasPdf && mounted) {
        setState(() {
          _isPosting = false;
          _statusMessage = '';
        });
      }
    }
    _addFiles(processed, markAsExtraAttachment: _mode == _PostMode.ai);
  }

  void _addFiles(
    List<PlatformFile> picked, {
    bool markAsExtraAttachment = false,
  }) {
    final existingSlots =
        _existingAttachments.length + (_hasLegacyCoverImage ? 1 : 0);
    if (existingSlots + _files.length + picked.length > kMaxFileCount) {
      _showError('Maximum $kMaxFileCount files allowed.');
      return;
    }
    final combined = [..._files, ...picked];
    final error = BoardService.validateFiles(combined);
    if (error != null) {
      _showError(error);
      return;
    }
    setState(() {
      _files = combined;
      if (markAsExtraAttachment) {
        for (final f in picked) {
          if (f.path != null) _extraAttachmentPaths.add(f.path!);
        }
      }
    });
    for (final f in picked) {
      if ((f.extension?.toLowerCase() ?? '') == 'pdf' && f.path != null) {
        _ensureLocalPdfThumbnail(f.path!);
      }
    }
  }

  Future<void> _ensureLocalPdfThumbnail(String path) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_pdfThumbPaths.containsKey(path) || _pdfThumbLoading.contains(path)) {
      return;
    }
    _pdfThumbLoading.add(path);
    try {
      final res = await BoardService.renderPdfPages(
        File(path),
        maxPages: 1,
        maxLongEdge: 420,
        quality: 75,
      );
      if (mounted) {
        setState(() {
          _pdfThumbPaths[path] = res.paths.isNotEmpty ? res.paths.first : null;
        });
      }
    } finally {
      _pdfThumbLoading.remove(path);
      if (mounted) setState(() {});
    }
  }

  Future<void> _ensureRemotePdfThumbnail(String url) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (_pdfThumbPaths.containsKey(url) || _pdfThumbLoading.contains(url)) {
      return;
    }
    _pdfThumbLoading.add(url);
    try {
      final tmpDir = await getTemporaryDirectory();
      final tmpFile = File('${tmpDir.path}/pdf_prev_${url.hashCode}.pdf');
      if (!await tmpFile.exists()) {
        final resp = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 15));
        if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
          if (mounted) setState(() => _pdfThumbPaths[url] = null);
          return;
        }
        await tmpFile.writeAsBytes(resp.bodyBytes, flush: true);
      }
      final res = await BoardService.renderPdfPages(
        tmpFile,
        maxPages: 1,
        maxLongEdge: 420,
        quality: 75,
      );
      if (mounted) {
        setState(() {
          _pdfThumbPaths[url] = res.paths.isNotEmpty ? res.paths.first : null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _pdfThumbPaths[url] = null);
    } finally {
      _pdfThumbLoading.remove(url);
      if (mounted) setState(() {});
    }
  }

  void _removeFile(int index) {
    setState(() {
      final removed = _files.removeAt(index);
      if (removed.path != null) {
        final wasExtra = _extraAttachmentPaths.remove(removed.path);
        if (!wasExtra) {
          _extractedMediaSignature = null;
        }
      }
    });
  }

  void _removeExistingAttachment(int index) {
    setState(() {
      final removed = _existingAttachments.removeAt(index);
      if (removed.type == 'image' && _existingImageUrl == removed.url) {
        final nextImg = _existingAttachments
            .where((a) => a.type == 'image' && a.url.isNotEmpty)
            .firstOrNull;
        _existingImageUrl = nextImg?.url;
      }
    });
  }

  void _removeLegacyCoverImage() => setState(() {
    final nextImg = _existingAttachments
        .where((a) => a.type == 'image' && a.url.isNotEmpty)
        .firstOrNull;
    _existingImageUrl = nextImg?.url;
  });

  // ── AI analysis ───────────────────────────────────────────────────────────

  void _populateAiPreview(GroqResult result) {
    _prevTitleCtrl.text = result.title;
    _prevSummaryCtrl.text = result.summary;
    _prevDetailsCtrl.text = result.details;
    _prevVenueCtrl.text = result.venue ?? '';
    _prevContactNameCtrl.text = result.contactName ?? '';
    _prevPhoneCtrl.text = result.contactPhone ?? '';
    _prevEmailCtrl.text = result.contactEmail ?? '';
    _prevCategory = result.category;
    _prevUrgency = result.urgencyLevel;
    _prevEventDate = result.eventDate;
    _prevEventTime = _extractTime(result.eventDate, result.eventTime);
    _prevDeadline = result.deadlineAt;
    _prevDeadlineTime = _extractTime(result.deadlineAt, result.deadlineTime);

    for (final l in _prevLinks) {
      l.dispose();
    }
    _prevLinks.clear();
    for (final l in result.links) {
      _prevLinks.add(_LinkEntry(url: l.url, label: l.label ?? ''));
    }

    for (final t in _prevTables) {
      t.dispose();
    }
    _prevTables.clear();
    for (final t in result.tables) {
      _prevTables.add(_TableEntry.fromBoardTable(t));
    }
  }

  void _scrollToAiPreview() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _aiPreviewKey.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          alignment: 0.02,
        );
      }
    });
  }

  Future<void> _runAI() async {
    final text = _aiTextController.text.trim();
    if (text.isEmpty) {
      _showError('Please write your post content or attach an image / PDF first.');
      return;
    }
    setState(() {
      _isPosting = true;
      _statusMessage = 'Analysing with AI…';
      _aiResult = null;
    });

    final result = await GroqService().analysePost(rawText: text);
    _populateAiPreview(result);

    if (!mounted) return;
    setState(() {
      _isPosting = false;
      _statusMessage = '';
      _aiResult = result;
      if (_extractedMediaSignature != null || text.length > 220) {
        _isAiTextCollapsed = true;
      }
    });
    _scrollToAiPreview();
  }

  // ── AI image / PDF (ad is shown when the user taps Image / PDF) ───────────

  String _mediaSignature(PlatformFile? img, PlatformFile? pdf) =>
      '${img?.path ?? ''}|${pdf?.path ?? ''}';

  /// Admins are free. Everyone else watches one rewarded ad before picking
  /// media for AI. The unlock stays until the media has been converted into
  /// text, so swapping the image/PDF before analysing costs no extra ad.
  Future<bool> _ensureAiMediaUnlocked() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (AdminService.isAdmin(uid) || _aiMediaUnlocked) return true;

    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        title: const Row(
          children: [
            Icon(Icons.auto_awesome, color: Colors.deepPurple),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'AI File Analysis',
                style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: const Text(
          'Watch Ad To Unlock Image and pdf analysis with AI',
          style: TextStyle(fontSize: 13.5, height: 1.45),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
            label: const Text('Watch Ad & Continue'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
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
    if (proceed != true || !mounted) return false;

    setState(() {
      _isPosting = true;
      _statusMessage = 'Loading rewarded video ad…';
    });
    final adRes = await AdMobService().showRewardedMediaAnalysisAd();
    if (!mounted) return false;
    setState(() {
      _isPosting = false;
      _statusMessage = '';
    });

    if (adRes.failedToLoad) {
      _showError(
          'Video ad is not ready right now. Please try again in a few seconds.');
      return false;
    }
    if (!adRes.rewardEarned) {
      _showError('Watch the full video ad to unlock AI image & PDF analysis.');
      return false;
    }
    setState(() => _aiMediaUnlocked = true);
    return true;
  }

  Future<void> _pickAiImage() async {
    if (_isPosting) return;
    if (!await _ensureAiMediaUnlocked() || !mounted) return;

    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;
    final size = await File(picked.path).length();
    if (!mounted) return;
    _setAiMediaFile(
      PlatformFile(name: picked.name, path: picked.path, size: size),
      isPdf: false,
    );
  }

  Future<void> _pickAiPdf() async {
    if (_isPosting) return;
    if (!await _ensureAiMediaUnlocked() || !mounted) return;

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
      allowMultiple: false,
      withData: false,
    );
    final picked = result?.files.firstOrNull;
    if (picked == null || picked.path == null || !mounted) return;

    setState(() {
      _isPosting = true;
      _statusMessage = 'Compressing PDF…';
    });
    try {
      final compressed = await BoardService.compressPdf(File(picked.path!));
      final size = await compressed.length();
      if (!mounted) return;
      _setAiMediaFile(
        PlatformFile(name: picked.name, path: compressed.path, size: size),
        isPdf: true,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isPosting = false;
          _statusMessage = '';
        });
      }
    }
  }

  /// AI mode holds one image slot and one PDF slot: a new pick replaces the old.
  void _setAiMediaFile(PlatformFile file, {required bool isPdf}) {
    final next = [..._files];
    final oldIdx = next.indexWhere((f) {
      if (f.path == null || _extraAttachmentPaths.contains(f.path)) {
        return false;
      }
      final ext = f.extension?.toLowerCase() ?? '';
      return isPdf ? ext == 'pdf' : _isImageExt(ext);
    });
    if (oldIdx != -1) next.removeAt(oldIdx);
    next.add(file);

    if (next.length > kMaxFileCount) {
      _showError('Maximum $kMaxFileCount files allowed.');
      return;
    }
    final error = BoardService.validateFiles(next);
    if (error != null) {
      _showError(error);
      return;
    }
    setState(() {
      if (file.path != null) _extraAttachmentPaths.remove(file.path);
      _files = next;
    });
    if (isPdf && file.path != null) _ensureLocalPdfThumbnail(file.path!);
  }

  /// Adds extracted text below whatever the user typed, replacing any text
  /// from a previous extraction so re-analysing doesn't duplicate it.
  String _mergeExtractedText(String extracted) {
    var typed = _aiTextController.text;
    if (_lastExtractedText.isNotEmpty) {
      typed = typed.replaceFirst(_lastExtractedText, '');
    }
    typed = typed.trim();
    _lastExtractedText = extracted;
    return typed.isEmpty ? extracted : '$typed\n\n$extracted';
  }

  /// Single "Analyse with AI" entry point.
  /// - New/changed image or PDF  -> extract text from media, then analyse
  /// - Otherwise                 -> analyse the text box
  Future<void> _runAnalyse() async {
    final img = _mediaImageCandidates.firstOrNull;
    final pdf = _mediaPdfCandidates.firstOrNull;
    final hasMedia = img != null || pdf != null;
    final signature = _mediaSignature(img, pdf);

    if (hasMedia && _extractedMediaSignature != signature) {
      // Safety net: media that reached here without an ad (e.g. added in
      // manual mode) still has to be unlocked.
      if (!await _ensureAiMediaUnlocked() || !mounted) return;
      await _extractAndAnalyseMedia(img, pdf, signature);
      return;
    }
    await _runAI();
  }

  Future<void> _extractAndAnalyseMedia(
      PlatformFile? firstImg,
      PlatformFile? firstPdf,
      String signature,
      ) async {
    setState(() {
      _isPosting = true;
      _statusMessage = 'Preparing image & PDF pages…';
      _aiResult = null;
    });

    try {
      final ocrPaths = <String>[];
      final renderedPdfPaths = <String>[];
      var pdfPageCount = 0;

      if (firstImg?.path != null) {
        ocrPaths.add(firstImg!.path!);
      }

      if (firstPdf?.path != null) {
        final rendered = await BoardService.renderPdfPages(
          File(firstPdf!.path!),
          maxPages: 2,
          maxLongEdge: 1500,
          quality: 82,
        );
        pdfPageCount = rendered.pageCount;
        for (final p in rendered.paths) {
          if (p.isNotEmpty) {
            ocrPaths.add(p);
            renderedPdfPaths.add(p);
          }
        }
      }

      if (ocrPaths.isEmpty) {
        if (mounted) {
          setState(() {
            _isPosting = false;
            _statusMessage = '';
          });
          _showError('Could not read the selected image or PDF pages.');
        }
        return;
      }

      // 1. Try fast on-device OCR first before spending a Vision AI call.
      if (mounted) {
        setState(() => _statusMessage = 'Extracting text with OCR…');
      }
      final ocrText = await BoardService.extractTextOcr(ocrPaths);
      final hasUsableOcrText = RegExp(r'[A-Za-z0-9]{2,}').hasMatch(ocrText);

      String extractedMediaText;
      if (hasUsableOcrText) {
        extractedMediaText = ocrText;
      } else {
        // 2. Fall back to Vision AI only when OCR could not detect readable text.
        final jpegPayloads = <Uint8List>[];
        if (firstImg?.path != null) {
          final compressed = await FlutterImageCompress.compressWithFile(
            firstImg!.path!,
            minWidth: 1600,
            minHeight: 1600,
            quality: 84,
            keepExif: false,
          );
          jpegPayloads
              .add(compressed ?? await File(firstImg.path!).readAsBytes());
        }
        for (final p in renderedPdfPaths) {
          final bytes = await File(p).readAsBytes();
          if (bytes.isNotEmpty) jpegPayloads.add(bytes);
        }

        if (jpegPayloads.isEmpty) {
          if (mounted) {
            setState(() {
              _isPosting = false;
              _statusMessage = '';
            });
            _showError('Could not read the selected image or PDF pages.');
          }
          return;
        }

        if (mounted) {
          setState(() => _statusMessage = 'Analysing image & PDF with AI…');
        }
        final visionRes =
            await GroqService().extractTextFromMediaImages(jpegPayloads);

        if (!mounted) return;
        if (visionRes.text == null || visionRes.text!.trim().isEmpty) {
          setState(() {
            _isPosting = false;
            _statusMessage = '';
          });
          _showError(visionRes.error ?? 'Could not extract text from media.');
          return;
        }
        extractedMediaText = visionRes.text!.trim();
      }

      // Extraction succeeded: consume the ad unlock and combine with typed text.
      _aiMediaUnlocked = false;
      _extractedMediaSignature = signature;
      _aiTextController.text = _mergeExtractedText(extractedMediaText);

      setState(() => _statusMessage = 'Structuring notice details…');
      final result =
          await GroqService().analysePost(rawText: _aiTextController.text.trim());
      _populateAiPreview(result);

      if (!mounted) return;
      setState(() {
        _isPosting = false;
        _statusMessage = '';
        _aiResult = result;
        _isAiTextCollapsed = true;
      });
      _scrollToAiPreview();

      final truncatedMedia = _mediaImageCandidates.length > 1 ||
          _mediaPdfCandidates.length > 1 ||
          pdfPageCount > 2;
      if (truncatedMedia) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              pdfPageCount > 2
                  ? 'Analysed 1 image & first 2 pages of PDF (out of $pdfPageCount pages).'
                  : 'Analysed the first image and first PDF into text & preview.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isPosting = false;
          _statusMessage = '';
        });
        _showError('Media AI failed: $e');
      }
    }
  }

  // ── Submit ────────────────────────────────────────────────────────────────

  GroqResult? _buildStructuredPostData() {
    if (_mode == _PostMode.manual || _isEditMode) {
      return GroqResult(
        title: _manTitleCtrl.text.trim(),
        summary: _manSummaryCtrl.text.trim(),
        details: _manDetailsCtrl.text.trim(),
        category: _manCategory ?? 'general',
        urgencyLevel: _manUrgency,
        isImportant: _manUrgency == 'high' || _manUrgency == 'critical',
        eventDate: _combineDateTime(_manEventDate, _manEventTime),
        eventTime: _formatTimeOfDay(_manEventTime),
        deadlineAt: _combineDateTime(_manDeadline, _manDeadlineTime),
        deadlineTime: _formatTimeOfDay(_manDeadlineTime),
        venue: _manVenueCtrl.text.trim().isNotEmpty
            ? _manVenueCtrl.text.trim()
            : null,
        contactName: _manContactNameCtrl.text.trim().isNotEmpty
            ? _manContactNameCtrl.text.trim()
            : null,
        contactPhone: _manPhoneCtrl.text.trim().isNotEmpty
            ? _manPhoneCtrl.text.trim()
            : null,
        contactEmail: _manEmailCtrl.text.trim().isNotEmpty
            ? _manEmailCtrl.text.trim()
            : null,
        links: _manLinks
            .where((l) => l.urlCtrl.text.trim().isNotEmpty)
            .map((l) => BoardLink(
          url: l.urlCtrl.text.trim(),
          label: l.labelCtrl.text.trim().isNotEmpty
              ? l.labelCtrl.text.trim()
              : null,
        ))
            .toList(),
        tables: _manTables
            .map((t) => t.toBoardTable())
            .whereType<BoardTable>()
            .toList(),
      );
    }
    if (_aiResult != null) {
      return GroqResult(
        title: _prevTitleCtrl.text.trim().isNotEmpty
            ? _prevTitleCtrl.text.trim()
            : _aiResult!.title,
        summary: _prevSummaryCtrl.text.trim(),
        details: _prevDetailsCtrl.text.trim(),
        category: _prevCategory,
        urgencyLevel: _prevUrgency,
        isImportant: _prevUrgency == 'high' || _prevUrgency == 'critical',
        eventDate: _combineDateTime(_prevEventDate, _prevEventTime),
        eventTime: _formatTimeOfDay(_prevEventTime),
        deadlineAt: _combineDateTime(_prevDeadline, _prevDeadlineTime),
        deadlineTime: _formatTimeOfDay(_prevDeadlineTime),
        venue: _prevVenueCtrl.text.trim().isNotEmpty
            ? _prevVenueCtrl.text.trim()
            : null,
        contactName: _prevContactNameCtrl.text.trim().isNotEmpty
            ? _prevContactNameCtrl.text.trim()
            : null,
        contactPhone: _prevPhoneCtrl.text.trim().isNotEmpty
            ? _prevPhoneCtrl.text.trim()
            : null,
        contactEmail: _prevEmailCtrl.text.trim().isNotEmpty
            ? _prevEmailCtrl.text.trim()
            : null,
        links: _prevLinks
            .where((l) => l.urlCtrl.text.trim().isNotEmpty)
            .map((l) => BoardLink(
          url: l.urlCtrl.text.trim(),
          label: l.labelCtrl.text.trim().isNotEmpty
              ? l.labelCtrl.text.trim()
              : null,
        ))
            .toList(),
        tables: _prevTables
            .map((t) => t.toBoardTable())
            .whereType<BoardTable>()
            .toList(),
      );
    }
    return null;
  }

  Future<void> _submit() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _showError('You must be logged in to post.');
      return;
    }

    if ((_mode == _PostMode.manual || _isEditMode) &&
        _manTitleCtrl.text.trim().isEmpty) {
      _showError('Please enter a title.');
      return;
    }

    BoardPoll? poll;
    if (_pollEntry != null) {
      final err = _pollEntry!.validateError();
      if (err != null) {
        _showError(err);
        return;
      }
      poll = _pollEntry!.toBoardPoll();
    }

    String userName = user.displayName ?? 'User';
    String? photoUrl = user.photoURL;
    String? program, department, year;
    try {
      final d = await UserService().getCurrentUserDataOnce(user.uid);
      if (d != null) {
        userName = (d['name'] as String?)?.isNotEmpty == true
            ? d['name'] as String
            : userName;
        final storedPhoto = (d['photoUrl'] as String?)?.trim() ?? '';
        if (storedPhoto.isNotEmpty) photoUrl = storedPhoto;
        program = d['program'] as String?;
        department = d['department'] as String?;
        year = d['year'] as String?;
      }
    } catch (_) {}

    final role = AdminService.getRole(user.uid);

    setState(() {
      _isPosting = true;
      _statusMessage =
      _files.isNotEmpty ? 'Uploading files…' : 'Saving post…';
    });

    try {
      final postData = _buildStructuredPostData();

      await _boardService.submitPost(
        rawContent: _aiTextController.text.trim().isNotEmpty
            ? _aiTextController.text.trim()
            : _manTitleCtrl.text.trim(),
        campusId: widget.campusId,
        postedBy: user.uid,
        postedByName: userName,
        postedByPhotoUrl: photoUrl,
        postedByRole: role,
        postedByProgram: program,
        postedByDepartment: department,
        postedByYear: year,
        userSelectedCategory: null,
        files: _files,
        existingPost: widget.existingPost,
        replaceExistingAttachments: _isEditMode,
        retainedAttachments: _existingAttachments,
        retainedImageUrl: _existingImageUrl,
        manualData: postData,
        poll: poll,
        targetPrograms: _targetPrograms.toList(),
        targetDepartments: _targetDepartments.toList(),
        targetYears: _targetYears.toList(),
      );

      if (!mounted) return;
      if (_isEditMode) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Post updated!'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        await AdMobService().showPostSuccessWithInterstitial(
          context,
          title: 'Posted to Campus Board!',
          message: 'Your notice is now live for your campus.',
        );
      }
      if (!mounted) return;
      if (widget.onPosted != null) {
        widget.onPosted!.call();
      } else {
        Navigator.pop(context, true);
      }
    } catch (e) {
      _showError('Failed: $e');
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: Colors.red,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: widget.onBack != null
            ? IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: widget.onBack,
        )
            : null,
        title: Text(
          _isEditMode ? 'Edit Board Post' : 'Post on Board',
          style: const TextStyle(
              fontWeight: FontWeight.bold, color: Colors.black87),
        ),
      ),
      body: Stack(
        children: [
          SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildPostingAsBanner(),
                if (!_isEditMode) ...[
                  const SizedBox(height: 12),
                  _buildModeToggle(),
                ],
                const SizedBox(height: 14),

                if (_mode == _PostMode.ai && !_isEditMode)
                  ..._buildAIMode()
                else ...[
                  ..._buildManualMode(),
                  const SizedBox(height: 14),
                  _buildAttachmentSection(),
                ],
                const SizedBox(height: 14),

                if (_mode == _PostMode.manual ||
                    _isEditMode ||
                    _aiResult != null) ...[
                  if (_mode == _PostMode.ai && !_isEditMode) ...[
                    _buildAttachmentSection(),
                    const SizedBox(height: 14),
                  ],
                  _buildPollEditor(),
                  const SizedBox(height: 14),
                  _buildAudienceSelectorCard(),
                  const SizedBox(height: 14),
                  _buildPostButton(),
                ],

                const SizedBox(height: 40),
              ],
            ),
          ),
          if (_isPosting)
            Container(
              color: Colors.black38,
              child: Center(
                child: Card(
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 14),
                      Text(_statusMessage,
                          style: const TextStyle(fontWeight: FontWeight.w500)),
                    ]),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Posting as banner (shows photo + role tag) ───────────────────────────

  Widget _buildPostingAsBanner() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return const SizedBox.shrink();
    return ValueListenableBuilder<Map<String, dynamic>?>(
      valueListenable: UserService().currentUserDataNotifier,
      builder: (context, d, _) {
        final name = (d?['name'] as String?)?.trim().isNotEmpty == true
            ? (d!['name'] as String).trim()
            : (user.displayName ?? 'Student');
        final photoUrl = (d?['photoUrl'] as String?)?.trim() ?? '';
        final meta = [
          d?['program']?.toString().trim() ?? '',
          d?['department']?.toString().trim() ?? '',
          d?['year']?.toString().trim() ?? '',
        ].where((e) => e.isNotEmpty).join(' • ');

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              UserAvatarWithBadge(
                uid: user.uid,
                photoUrl: photoUrl,
                fallbackName: name,
                radius: 21,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Posting as $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                    if (meta.isNotEmpty)
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey.shade600,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── Mode toggle ───────────────────────────────────────────────────────────

  Widget _buildModeToggle() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          Expanded(
              child:
              _modeBtn(_PostMode.ai, 'Post with AI', Icons.auto_awesome)),
          Expanded(
              child: _modeBtn(_PostMode.manual, 'Manual', Icons.edit_note)),
        ],
      ),
    );
  }

  Widget _modeBtn(_PostMode m, String label, IconData icon) {
    final selected = _mode == m;
    return GestureDetector(
      onTap: () => setState(() {
        _mode = m;
        _aiResult = null;
      }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? Colors.deepPurple : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 16, color: selected ? Colors.white : Colors.grey),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.grey,
            ),
          ),
        ]),
      ),
    );
  }

  // ── AI mode ───────────────────────────────────────────────────────────────

  List<Widget> _buildAIMode() {
    return [
      _buildAiInputCard(),
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        height: 48,
        child: ElevatedButton.icon(
          onPressed: _isPosting ? null : _runAnalyse,
          icon: const Icon(Icons.auto_awesome, size: 18),
          label: Text(
            _aiResult == null ? 'Analyse with AI' : 'Re-analyse with AI',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.deepPurple,
            foregroundColor: Colors.white,
            shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ),
      if (_aiResult != null) ...[
        const SizedBox(height: 12),
        ..._buildAIPreview(),
      ],
    ];
  }

  /// Text box with the AI image / PDF pickers attached to its bottom edge,
  /// so it's obvious that anything added here is read by the AI.
  Widget _buildAiInputCard() {
    final tileNewIdx = _tileNewFileIndex;
    final aiBoxCards = _buildNewFileCards(
      tileNewIdx: tileNewIdx,
      showTopTagRow: tileNewIdx != -1,
      excludePaths: _extraAttachmentPaths,
    );
    final rawText = _aiTextController.text.trim();
    final showCollapseOption = _aiResult != null && rawText.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showCollapseOption && _isAiTextCollapsed)
            InkWell(
              onTap: () => setState(() => _isAiTextCollapsed = false),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.notes_rounded,
                          size: 16,
                          color: Colors.deepPurple,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Analysed / Source Text (${rawText.length} chars)',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.deepPurple.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'View / Edit',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.deepPurple,
                                ),
                              ),
                              SizedBox(width: 2),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 15,
                                color: Colors.deepPurple,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      rawText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            if (showCollapseOption)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 0),
                child: Row(
                  children: [
                    const Icon(
                      Icons.notes_rounded,
                      size: 15,
                      color: Colors.deepPurple,
                    ),
                    const SizedBox(width: 5),
                    const Expanded(
                      child: Text(
                        'Analysed / Source Text',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.black54,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () =>
                          setState(() => _isAiTextCollapsed = true),
                      icon: const Icon(Icons.keyboard_arrow_up_rounded,
                          size: 16),
                      label: const Text('Hide', style: TextStyle(fontSize: 11.5)),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.deepPurple,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                    ),
                  ],
                ),
              ),
            TextField(
              controller: _aiTextController,
              minLines: 6,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(fontSize: 15, height: 1.5),
              decoration: InputDecoration(
                hintText:
                    'Paste or type your announcement here…\n\nAI will extract title, venue, dates, contacts, and links for you to review.',
                hintStyle: TextStyle(
                    color: Colors.grey.shade400, fontSize: 14, height: 1.5),
                border: InputBorder.none,
                contentPadding: EdgeInsets.fromLTRB(
                  16,
                  showCollapseOption ? 6 : 16,
                  16,
                  16,
                ),
              ),
            ),
            if (aiBoxCards.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: aiBoxCards,
                ),
              ),
          ],
          Divider(height: 1, color: Colors.grey.shade200),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: Colors.deepPurple.withOpacity(0.04),
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(12)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _attachBtn(
                      icon: Icons.image_outlined,
                      label: 'Image',
                      color: Colors.deepPurple,
                      showAiIcon: true,
                      disabled: _isPosting,
                      onTap: _pickAiImage,
                    ),
                    const SizedBox(width: 10),
                    _attachBtn(
                      icon: Icons.picture_as_pdf_outlined,
                      label: 'PDF',
                      color: Colors.indigo,
                      showAiIcon: true,
                      disabled: _isPosting,
                      onTap: _pickAiPdf,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Text|Image|PDF : analysed with AI to Frame Post.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildAIPreview() {
    return [
      Container(
        key: _aiPreviewKey,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.deepPurple.withOpacity(0.04),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.deepPurple.withOpacity(0.2)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.auto_awesome, color: Colors.deepPurple, size: 16),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _aiResult!.usedFallback
                    ? 'AI unavailable (${_aiResult!.fallbackReason ?? "unknown"}) — review & edit fields below'
                    : 'AI Generated — Edit any field before posting',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: _aiResult!.usedFallback
                      ? Colors.orange.shade800
                      : Colors.deepPurple,
                  fontSize: 13,
                ),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          _previewField('Title', _prevTitleCtrl),
          const SizedBox(height: 8),
          _previewField('Summary', _prevSummaryCtrl, maxLines: 3),
          const SizedBox(height: 8),
          _previewField('Details', _prevDetailsCtrl, maxLines: 4),
          const SizedBox(height: 8),
          _previewField('Venue', _prevVenueCtrl),
          const SizedBox(height: 8),
          _previewField('Contact Name', _prevContactNameCtrl),
          const SizedBox(height: 8),
          _previewField('Phone', _prevPhoneCtrl,
              inputType: TextInputType.phone),
          const SizedBox(height: 8),
          _previewField('Email', _prevEmailCtrl,
              inputType: TextInputType.emailAddress),
          const SizedBox(height: 10),
          _buildCategoryRow(
            selected: _prevCategory,
            onChanged: (c) {
              if (c != null) setState(() => _prevCategory = c);
            },
            label: 'Category (tap to change)',
          ),
          const SizedBox(height: 10),
          _buildUrgencyRow(
            value: _prevUrgency,
            onChanged: (u) => setState(() => _prevUrgency = u),
          ),
          const SizedBox(height: 10),
          _buildDateRow(
            eventDate: _prevEventDate,
            eventTime: _prevEventTime,
            deadline: _prevDeadline,
            deadlineTime: _prevDeadlineTime,
            onEventDate: (d) => setState(() => _prevEventDate = d),
            onEventTime: (t) => setState(() => _prevEventTime = t),
            onDeadline: (d) => setState(() => _prevDeadline = d),
            onDeadlineTime: (t) => setState(() => _prevDeadlineTime = t),
          ),
          const SizedBox(height: 10),
          _buildLinksEditor(_prevLinks),
          const SizedBox(height: 10),
          _buildTablesEditor(_prevTables),
        ]),
      ),
    ];
  }

  Widget _previewField(
      String label,
      TextEditingController ctrl, {
        int maxLines = 1,
        TextInputType inputType = TextInputType.text,
      }) {
    final isMultiline = maxLines > 1;
    return TextField(
      controller: ctrl,
      minLines: isMultiline ? maxLines : null,
      maxLines: isMultiline ? null : 1,
      keyboardType: isMultiline && inputType == TextInputType.text
          ? TextInputType.multiline
          : inputType,
      textInputAction:
      isMultiline ? TextInputAction.newline : TextInputAction.next,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 13),
        isDense: true,
        filled: true,
        fillColor: Colors.white,
        contentPadding:
        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
      ),
    );
  }

  // ── Manual mode ───────────────────────────────────────────────────────────

  List<Widget> _buildManualMode() {
    return [
      if (_isEditMode)
        _buildReadOnlyCategoryBadge(_manCategory ?? 'general')
      else
        _buildCategoryRow(
          selected: _manCategory,
          onChanged: (c) => setState(() => _manCategory = c),
        ),
      const SizedBox(height: 10),
      _manField('Title *', _manTitleCtrl),
      const SizedBox(height: 8),
      _manField('Summary', _manSummaryCtrl, maxLines: 3),
      const SizedBox(height: 8),
      _manField('Details', _manDetailsCtrl, maxLines: 5),
      const SizedBox(height: 8),
      _manField('Venue / Location', _manVenueCtrl),
      const SizedBox(height: 8),
      _manField('Contact Name', _manContactNameCtrl),
      const SizedBox(height: 8),
      _manField('Phone Number', _manPhoneCtrl,
          inputType: TextInputType.phone),
      const SizedBox(height: 8),
      _manField('Email', _manEmailCtrl,
          inputType: TextInputType.emailAddress),
      const SizedBox(height: 10),
      _buildUrgencyRow(
        value: _manUrgency,
        onChanged: (u) => setState(() => _manUrgency = u),
      ),
      const SizedBox(height: 10),
      _buildDateRow(
        eventDate: _manEventDate,
        eventTime: _manEventTime,
        deadline: _manDeadline,
        deadlineTime: _manDeadlineTime,
        onEventDate: (d) => setState(() => _manEventDate = d),
        onEventTime: (t) => setState(() => _manEventTime = t),
        onDeadline: (d) => setState(() => _manDeadline = d),
        onDeadlineTime: (t) => setState(() => _manDeadlineTime = t),
      ),
      const SizedBox(height: 10),
      _buildLinksEditor(_manLinks),
      const SizedBox(height: 10),
      _buildTablesEditor(_manTables),
    ];
  }

  Widget _manField(
      String label,
      TextEditingController ctrl, {
        int maxLines = 1,
        TextInputType inputType = TextInputType.text,
      }) {
    final isMultiline = maxLines > 1;
    return TextField(
      controller: ctrl,
      minLines: isMultiline ? maxLines : null,
      maxLines: isMultiline ? null : 1,
      keyboardType: isMultiline && inputType == TextInputType.text
          ? TextInputType.multiline
          : inputType,
      textInputAction:
      isMultiline ? TextInputAction.newline : TextInputAction.next,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 13),
        filled: true,
        fillColor: Colors.white,
        contentPadding:
        const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200),
        ),
      ),
    );
  }

  // ── Read-only category badge (AI-assigned) ────────────────────────────────

  Widget _buildReadOnlyCategoryBadge(String category) {
    final (_, lbl) = kBoardCategories[category] ?? ('📋', 'General');
    final icon = kBoardCategoryIcons[category] ?? Icons.label_outline;
    final color = kBoardCategoryColors[category] ?? const Color(0xFF3949AB);
    return Row(
      children: [
        const Text('Category: ',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.black54)),
        const SizedBox(width: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withOpacity(0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withOpacity(0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 5),
              Text(
                lbl,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Category row (green icons, manual new post only) ──────────────────────

  Widget _buildCategoryRow({
    required String? selected,
    required ValueChanged<String?> onChanged,
    String label = 'Category',
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.black54)),
      const SizedBox(height: 6),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: kBoardCategories.entries.map((e) {
            final key = e.key;
            final (_, lbl) = e.value;
            final icon = kBoardCategoryIcons[key] ?? Icons.label_outline;
            final isSelected = selected == key;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GestureDetector(
                onTap: () => onChanged(isSelected ? null : key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: isSelected ? Colors.deepPurple : Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color:
                      isSelected ? Colors.deepPurple : Colors.grey.shade300,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: isSelected ? Colors.white : kCategoryIconColor,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        lbl,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: isSelected ? Colors.white : Colors.black87,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    ]);
  }

  // ── Urgency row ───────────────────────────────────────────────────────────

  Widget _buildUrgencyRow({
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Urgency',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.black54)),
      const SizedBox(height: 6),
      Row(
        children: kUrgencyLevels.entries.map((e) {
          final key = e.key;
          final (color, lbl) = e.value;
          final selected = value == key;
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: GestureDetector(
              onTap: () => onChanged(key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: selected ? color : color.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                      color: selected ? color : color.withOpacity(0.3)),
                ),
                child: Text(
                  lbl,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : color,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    ]);
  }

  // ── Date & time rows ──────────────────────────────────────────────────────

  Widget _buildDateRow({
    required DateTime? eventDate,
    required TimeOfDay? eventTime,
    required DateTime? deadline,
    required TimeOfDay? deadlineTime,
    required ValueChanged<DateTime?> onEventDate,
    required ValueChanged<TimeOfDay?> onEventTime,
    required ValueChanged<DateTime?> onDeadline,
    required ValueChanged<TimeOfDay?> onDeadlineTime,
  }) {
    return Column(
      children: [
        Row(children: [
          Expanded(
            flex: 3,
            child: _DatePickerBtn(
              label: 'Event Date',
              date: eventDate,
              color: kEventColor,
              onPicked: onEventDate,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: _TimePickerBtn(
              label: 'Event Time',
              time: eventTime,
              color: kEventColor,
              onPicked: onEventTime,
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            flex: 3,
            child: _DatePickerBtn(
              label: 'Deadline Date',
              date: deadline,
              color: kDeadlineColor,
              onPicked: onDeadline,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: _TimePickerBtn(
              label: 'Cutoff Time',
              time: deadlineTime,
              color: kDeadlineColor,
              onPicked: onDeadlineTime,
            ),
          ),
        ]),
      ],
    );
  }

  // ── Links editor (shared between manual mode & AI preview) ────────────────

  Widget _buildLinksEditor(List<_LinkEntry> links) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        const Text('Links',
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.black54)),
        TextButton.icon(
          onPressed: () => setState(() => links.add(_LinkEntry())),
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add Link', style: TextStyle(fontSize: 12)),
          style: TextButton.styleFrom(
              foregroundColor: kLinkColor, padding: EdgeInsets.zero),
        ),
      ]),
      ...links.asMap().entries.map((en) {
        final i = en.key;
        final l = en.value;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: l.urlCtrl,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'URL',
                  filled: true,
                  fillColor: Colors.white,
                  isDense: true,
                  contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.grey.shade200)),
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.grey.shade200)),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              flex: 2,
              child: TextField(
                controller: l.labelCtrl,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'Label',
                  filled: true,
                  fillColor: Colors.white,
                  isDense: true,
                  contentPadding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.grey.shade200)),
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: Colors.grey.shade200)),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18, color: Colors.red),
              onPressed: () {
                setState(() {
                  links[i].dispose();
                  links.removeAt(i);
                });
              },
            ),
          ]),
        );
      }),
    ]);
  }

  // ── Tables editor (shared between manual mode & AI preview) ───────────────

  Widget _buildTablesEditor(List<_TableEntry> tables) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Tables (optional)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.black54,
              ),
            ),
            TextButton.icon(
              onPressed: () => setState(() => tables.add(_TableEntry())),
              icon: const Icon(Icons.table_chart_outlined, size: 16),
              label: const Text('Add Table', style: TextStyle(fontSize: 12)),
              style: TextButton.styleFrom(
                foregroundColor: Colors.deepPurple,
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
        ...tables.asMap().entries.map((entry) {
          final tIdx = entry.key;
          final table = entry.value;
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.deepPurple.withOpacity(0.22)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: table.titleCtrl,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Table title (optional)',
                          isDense: true,
                          filled: true,
                          fillColor: const Color(0xFFF7F5FC),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(color: Colors.grey.shade200),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide(color: Colors.grey.shade200),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove table',
                      icon: const Icon(Icons.delete_outline,
                          size: 19, color: Colors.red),
                      onPressed: () {
                        setState(() {
                          tables[tIdx].dispose();
                          tables.removeAt(tIdx);
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header row + icon-only Add/Remove Column buttons
                      Row(
                        children: [
                          for (int c = 0; c < table.headerCtrls.length; c++)
                            Container(
                              width: 112,
                              margin: const EdgeInsets.only(right: 6),
                              child: TextField(
                                controller: table.headerCtrls[c],
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF4527A0),
                                ),
                                decoration: InputDecoration(
                                  hintText: 'Header ${c + 1}',
                                  isDense: true,
                                  filled: true,
                                  fillColor: const Color(0xFFEDE7F6),
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 7),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(6),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                            ),
                          _tableIconBtn(
                            icon: Icons.add_circle_outline,
                            color: Colors.deepPurple,
                            tooltip: 'Add column',
                            onTap: () => setState(() => table.addColumn()),
                          ),
                          if (table.headerCtrls.length > 1) ...[
                            const SizedBox(width: 4),
                            _tableIconBtn(
                              icon: Icons.remove_circle_outline,
                              color: Colors.red.shade600,
                              tooltip: 'Remove column',
                              onTap: () =>
                                  setState(() => table.removeLastColumn()),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      // Data rows + icon-only Remove Row button per row
                      for (int r = 0; r < table.rowCtrls.length; r++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              for (int c = 0;
                              c < table.headerCtrls.length;
                              c++)
                                Container(
                                  width: 112,
                                  margin: const EdgeInsets.only(right: 6),
                                  child: TextField(
                                    controller: table.rowCtrls[r][c],
                                    style: const TextStyle(fontSize: 12),
                                    decoration: InputDecoration(
                                      hintText: 'Value',
                                      isDense: true,
                                      filled: true,
                                      fillColor: const Color(0xFFFAF9FE),
                                      contentPadding:
                                      const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 7),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(6),
                                        borderSide: BorderSide(
                                            color: Colors.grey.shade200),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(6),
                                        borderSide: BorderSide(
                                            color: Colors.grey.shade200),
                                      ),
                                    ),
                                  ),
                                ),
                              _tableIconBtn(
                                icon: Icons.remove_circle_outline,
                                color: table.rowCtrls.length > 1
                                    ? Colors.red.shade600
                                    : Colors.grey.shade300,
                                tooltip: 'Remove row',
                                onTap: table.rowCtrls.length > 1
                                    ? () => setState(() => table.removeRow(r))
                                    : null,
                              ),
                            ],
                          ),
                        ),
                      // Bottom icon-only Add Row button
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: _tableIconBtn(
                          icon: Icons.add_circle_outline,
                          color: Colors.deepPurple,
                          tooltip: 'Add row',
                          onTap: () => setState(() => table.addRow()),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _tableIconBtn({
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: onTap != null
                ? color.withOpacity(0.10)
                : Colors.grey.withOpacity(0.06),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 17, color: color),
        ),
      ),
    );
  }

  // ── Attachments ───────────────────────────────────────────────────────────

  Widget _buildAttachmentSection() {
    final tileNewIdx = _tileNewFileIndex;
    final legacyIsTile = _legacyImageIsTile;
    final tileExistingIdx = _tileExistingAttachmentIndex;
    final showTopTagRow =
        tileNewIdx != -1 || legacyIsTile || tileExistingIdx != -1;

    final cards = <Widget>[
      if (_isEditMode && _hasLegacyCoverImage)
        _buildAttachmentThumbCard(
          label: 'Post Image',
          isTileImage: legacyIsTile,
          showTopTagRow: showTopTagRow,
          onRemove: _removeLegacyCoverImage,
          preview: CachedNetworkImage(
            imageUrl: _existingImageUrl!,
            fit: BoxFit.cover,
            placeholder: (_, __) => Container(color: Colors.grey.shade100),
            errorWidget: (_, __, ___) => const Center(
              child: Icon(Icons.broken_image_outlined,
                  color: Colors.grey, size: 28),
            ),
          ),
        ),
      if (_isEditMode)
        ...List.generate(_existingAttachments.length, (i) {
          final att = _existingAttachments[i];
          final isImage = att.type == 'image';
          final isPdf = att.type == 'pdf';
          final isTile = i == tileExistingIdx;
          final sizePart = att.sizeKb > 0 ? ' • ${att.sizeKb}KB' : '';
          final displayName = att.name.trim().isNotEmpty
              ? att.name
              : (isImage
              ? 'Image'
              : isPdf
              ? 'PDF'
              : 'Document');

          if (isPdf &&
              att.url.isNotEmpty &&
              !_pdfThumbPaths.containsKey(att.url) &&
              !_pdfThumbLoading.contains(att.url)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _ensureRemotePdfThumbnail(att.url);
            });
          }

          return _buildAttachmentThumbCard(
            label: '$displayName$sizePart',
            isTileImage: isTile,
            showTopTagRow: showTopTagRow,
            onRemove: () => _removeExistingAttachment(i),
            preview: isImage
                ? CachedNetworkImage(
              imageUrl: att.url,
              fit: BoxFit.cover,
              placeholder: (_, __) =>
                  Container(color: Colors.grey.shade100),
              errorWidget: (_, __, ___) => const Center(
                child: Icon(Icons.image_outlined,
                    color: Colors.deepPurple, size: 30),
              ),
            )
                : isPdf
                ? _buildPdfThumbnailPreview(
              cacheKey: att.url,
              fallbackSizeKb: att.sizeKb,
            )
                : _buildDocThumbnailPreview(
              color: Colors.blue.shade700,
              icon: Icons.description,
              badge: 'DOC',
              sizeKb: att.sizeKb,
            ),
          );
        }),
      ..._buildNewFileCards(
        tileNewIdx: tileNewIdx,
        showTopTagRow: showTopTagRow,
      ),
    ];

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(
        children: [
          Text(
            'Attachments ($_totalAttachmentCount/$kMaxFileCount)',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.black54,
            ),
          ),
          if (_mode == _PostMode.ai && !_isEditMode) ...[
            const SizedBox(width: 6),
            Text(
              '• add extra files without ads',
              style: TextStyle(
                fontSize: 11,
                color: Colors.grey.shade600,
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: 6),
      Row(children: [
        _attachBtn(
          icon: Icons.image_outlined,
          label: 'Image',
          color: Colors.deepPurple,
          onTap: _pickImage,
        ),
        const SizedBox(width: 10),
        _attachBtn(
          icon: Icons.picture_as_pdf_outlined,
          label: 'PDF / Doc',
          color: Colors.indigo,
          onTap: _pickDocument,
        ),
      ]),
      if (cards.isNotEmpty) ...[
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: cards,
        ),
      ],
    ]);
  }

  List<Widget> _buildNewFileCards({
    required int tileNewIdx,
    required bool showTopTagRow,
    Set<String>? excludePaths,
  }) {
    final widgets = <Widget>[];
    for (int i = 0; i < _files.length; i++) {
      final f = _files[i];
      if (excludePaths != null &&
          f.path != null &&
          excludePaths.contains(f.path)) {
        continue;
      }
      final ext = f.extension?.toLowerCase() ?? '';
      final isImage = _isImageExt(ext);
      final isPdf = ext == 'pdf';
      final isTile = i == tileNewIdx;
      final sizeKb = (f.size / 1024).round();
      final path = f.path ?? '';

      if (isPdf &&
          path.isNotEmpty &&
          !_pdfThumbPaths.containsKey(path) &&
          !_pdfThumbLoading.contains(path)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _ensureLocalPdfThumbnail(path);
        });
      }

      final isAiAnalysed = _mode == _PostMode.ai &&
          !_isEditMode &&
          path.isNotEmpty &&
          !_extraAttachmentPaths.contains(path);

      widgets.add(_buildAttachmentThumbCard(
        label: f.name,
        isTileImage: isTile,
        isAiAnalysed: isAiAnalysed,
        showTopTagRow: showTopTagRow,
        onRemove: () => _removeFile(i),
        preview: isImage && path.isNotEmpty
            ? Image.file(
          File(path),
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Center(
            child: Icon(Icons.image_outlined,
                color: Colors.deepPurple, size: 30),
          ),
        )
            : isPdf
            ? _buildPdfThumbnailPreview(
          cacheKey: path,
          fallbackSizeKb: sizeKb,
        )
            : _buildDocThumbnailPreview(
          color: Colors.blue.shade700,
          icon: Icons.description,
          badge: ext.isNotEmpty ? ext.toUpperCase() : 'DOC',
          sizeKb: sizeKb,
        ),
      ));
    }
    return widgets;
  }

  Widget _buildPdfThumbnailPreview({
    required String cacheKey,
    required int fallbackSizeKb,
  }) {
    final thumbPath = _pdfThumbPaths[cacheKey];
    final isLoading = _pdfThumbLoading.contains(cacheKey);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (thumbPath != null && thumbPath.isNotEmpty)
          Image.file(
            File(thumbPath),
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _buildDocThumbnailPreview(
              color: Colors.red.shade700,
              icon: Icons.picture_as_pdf,
              badge: 'PDF',
              sizeKb: fallbackSizeKb,
            ),
          )
        else if (isLoading)
          Container(
            color: Colors.red.shade50,
            child: const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.redAccent,
                ),
              ),
            ),
          )
        else
          _buildDocThumbnailPreview(
            color: Colors.red.shade700,
            icon: Icons.picture_as_pdf,
            badge: 'PDF',
            sizeKb: fallbackSizeKb,
          ),
        Positioned(
          left: 5,
          bottom: 5,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.red.shade700.withOpacity(0.9),
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Text(
              'PDF • P1',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDocThumbnailPreview({
    required Color color,
    required IconData icon,
    required String badge,
    required int sizeKb,
  }) {
    return Container(
      color: color.withOpacity(0.08),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 30, color: color),
          const SizedBox(height: 4),
          Text(
            sizeKb > 0 ? '$badge • ${sizeKb}KB' : badge,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentThumbCard({
    required String label,
    required bool isTileImage,
    bool isAiAnalysed = false,
    required bool showTopTagRow,
    required VoidCallback onRemove,
    required Widget preview,
  }) {
    const double cardSize = 94;
    return SizedBox(
      width: cardSize,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showTopTagRow) ...[
            SizedBox(
              height: 20,
              child: isTileImage
                  ? Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.deepPurple,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.photo_size_select_actual_rounded,
                        size: 10, color: Colors.white),
                    SizedBox(width: 3),
                    Text(
                      'Tile Image',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: 4),
          ],
          Container(
            width: cardSize,
            height: cardSize,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color:
                isTileImage ? Colors.deepPurple : Colors.grey.shade300,
                width: isTileImage ? 2 : 1,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              fit: StackFit.expand,
              children: [
                preview,
                if (isAiAnalysed)
                  Positioned(
                    top: 4,
                    left: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.deepPurple.withOpacity(0.9),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.65),
                          width: 0.8,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome,
                            size: 10,
                            color: Colors.white,
                          ),
                          SizedBox(width: 2),
                          Text(
                            'AI',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: GestureDetector(
                    onTap: onRemove,
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.68),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10.5,
              color: Colors.grey.shade700,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _attachBtn({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool showAiIcon = false,
    bool? disabled,
  }) {
    final isDisabled = disabled ?? (_totalAttachmentCount >= kMaxFileCount);
    final activeColor = isDisabled ? Colors.grey : color;
    return Expanded(
      child: GestureDetector(
        onTap: isDisabled ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: isDisabled ? Colors.grey.shade100 : color.withOpacity(0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isDisabled
                  ? Colors.grey.shade200
                  : color.withOpacity(0.3),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(icon, size: 18, color: activeColor),
                  if (showAiIcon)
                    Positioned(
                      right: -6,
                      top: -4,
                      child: Container(
                        padding: const EdgeInsets.all(1.5),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.12),
                              blurRadius: 2,
                            ),
                          ],
                        ),
                        child: Icon(
                          Icons.auto_awesome,
                          size: 10,
                          color: isDisabled ? Colors.grey : Colors.deepPurple,
                        ),
                      ),
                    ),
                ],
              ),
              SizedBox(width: showAiIcon ? 10 : 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: activeColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Poll editor (optional — manual element for starting a poll) ───────────

  Widget _buildPollEditor() {
    if (_pollEntry == null) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: ListTile(
          onTap: () => setState(() => _pollEntry = _PollEntry()),
          contentPadding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          leading: const Icon(Icons.poll_outlined,
              color: Colors.deepPurple, size: 21),
          title: const Text(
            'Add a Poll (optional)',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            'Let students vote directly inside this post',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade500),
          ),
          trailing: const Icon(Icons.add_circle_outline,
              color: Colors.deepPurple, size: 20),
        ),
      );
    }

    final poll = _pollEntry!;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.deepPurple.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.poll_outlined,
                  color: Colors.deepPurple, size: 19),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Poll',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Colors.deepPurple,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Remove poll',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline,
                    size: 19, color: Colors.red),
                onPressed: () {
                  setState(() {
                    _pollEntry?.dispose();
                    _pollEntry = null;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: poll.questionCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              hintText: 'Poll question…',
              filled: true,
              fillColor: const Color(0xFFF8F7FC),
              isDense: true,
              contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
            ),
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < poll.optionCtrls.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: poll.optionCtrls[i],
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Option ${i + 1}',
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 9),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: BorderSide(color: Colors.grey.shade300),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(9),
                          borderSide: BorderSide(color: Colors.grey.shade300),
                        ),
                      ),
                    ),
                  ),
                  if (poll.optionCtrls.length > 2) ...[
                    const SizedBox(width: 6),
                    _tableIconBtn(
                      icon: Icons.remove_circle_outline,
                      color: Colors.red.shade600,
                      tooltip: 'Remove option',
                      onTap: () => setState(() => poll.removeOption(i)),
                    ),
                  ],
                ],
              ),
            ),
          if (poll.optionCtrls.length < 8)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => poll.addOption()),
                icon: const Icon(Icons.add_circle_outline, size: 16),
                label: const Text('Add Option', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.deepPurple,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Advanced: Target specific audience ────────────────────────────────────

  Widget _buildAudienceSelectorCard() {
    final totalSelected = _targetPrograms.length +
        _targetDepartments.length +
        _targetYears.length;
    final hasAny = totalSelected > 0;
    final summaryParts = [
      if (_targetPrograms.isNotEmpty) _targetPrograms.join(', '),
      if (_targetDepartments.isNotEmpty) _targetDepartments.join(', '),
      if (_targetYears.isNotEmpty) _targetYears.join(', '),
    ];

    final allDepartments = <String>{
      ..._campusDepartments,
      ..._targetDepartments,
    }.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasAny
              ? Colors.deepPurple.withOpacity(0.45)
              : Colors.grey.shade200,
        ),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          leading: Icon(
            hasAny ? Icons.filter_alt : Icons.groups_outlined,
            color: Colors.deepPurple,
            size: 20,
          ),
          title: Row(
            children: [
              const Expanded(
                child: Text(
                  'Target Specific Audience',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
              ),
              Container(
                padding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: BoxDecoration(
                  color: hasAny
                      ? Colors.deepPurple.withOpacity(0.12)
                      : Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  hasAny ? '$totalSelected selected' : 'All',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: hasAny ? Colors.deepPurple : Colors.grey.shade600,
                  ),
                ),
              ),
            ],
          ),
          subtitle: Text(
            hasAny ? summaryParts.join(' • ') : 'Everyone on campus (default)',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: hasAny ? Colors.deepPurple : Colors.grey.shade500,
            ),
          ),
          children: [
            if (hasAny)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => setState(() {
                      _targetPrograms.clear();
                      _targetDepartments.clear();
                      _targetYears.clear();
                    }),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.clear_all, size: 15),
                    label: const Text('Reset to Everyone',
                        style: TextStyle(fontSize: 12)),
                  ),
                ),
              ),
            _audienceGroup(
              title: 'Programme',
              icon: Icons.school_outlined,
              options: _campusPrograms,
              selected: _targetPrograms,
            ),
            const SizedBox(height: 10),
            _audienceGroup(
              title: 'Department',
              icon: Icons.category_outlined,
              options: allDepartments,
              selected: _targetDepartments,
              loading: _loadingDepartments,
              emptyHint: 'No departments found for this campus yet.',
            ),
            const SizedBox(height: 10),
            _audienceGroup(
              title: 'Academic Year',
              icon: Icons.calendar_today_outlined,
              options: kYears,
              selected: _targetYears,
            ),
          ],
        ),
      ),
    );
  }

  Widget _audienceGroup({
    required String title,
    required IconData icon,
    required List<String> options,
    required Set<String> selected,
    bool loading = false,
    String? emptyHint,
  }) {
    final count = selected.length;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF9F8FD),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: count > 0
              ? Colors.deepPurple.withOpacity(0.28)
              : Colors.grey.shade200,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: Colors.deepPurple),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.black87,
                  ),
                ),
              ),
              Text(
                count == 0 ? 'All' : '$count selected',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: count > 0 ? Colors.deepPurple : Colors.grey.shade500,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (loading)
            const LinearProgressIndicator(minHeight: 2)
          else if (options.isEmpty)
            Text(
              emptyHint ?? 'No options available',
              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade500),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: options.map((opt) {
                final isSelected = selected.contains(opt);
                return FilterChip(
                  label: Text(
                    opt,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight:
                      isSelected ? FontWeight.w600 : FontWeight.w400,
                      color: isSelected ? Colors.white : Colors.black87,
                    ),
                  ),
                  selected: isSelected,
                  selectedColor: Colors.deepPurple,
                  checkmarkColor: Colors.white,
                  backgroundColor: Colors.white,
                  side: BorderSide(
                    color: isSelected
                        ? Colors.deepPurple
                        : Colors.grey.shade300,
                  ),
                  padding:
                  const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (val) {
                    setState(() {
                      if (val) {
                        selected.add(opt);
                      } else {
                        selected.remove(opt);
                      }
                    });
                  },
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  // ── Post button ───────────────────────────────────────────────────────────

  Widget _buildPostButton() {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: ElevatedButton.icon(
        onPressed: _isPosting ? null : _submit,
        icon: const Icon(Icons.send_rounded, size: 18),
        label: Text(
          _isEditMode ? 'Update Post' : 'Post',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.deepPurple,
          foregroundColor: Colors.white,
          shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 2,
        ),
      ),
    );
  }
}

// ── Date picker button ────────────────────────────────────────────────────────

class _DatePickerBtn extends StatelessWidget {
  final String label;
  final DateTime? date;
  final Color color;
  final ValueChanged<DateTime?> onPicked;

  const _DatePickerBtn({
    required this.label,
    required this.date,
    required this.color,
    required this.onPicked,
  });

  String _fmt(DateTime d) {
    const m = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${d.day} ${m[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () async {
        final picked = await showDatePicker(
          context: context,
          initialDate: date ?? DateTime.now(),
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        );
        if (picked != null) onPicked(picked);
      },
      onLongPress: () => onPicked(null),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: date != null ? color.withOpacity(0.1) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color:
              date != null ? color.withOpacity(0.4) : Colors.grey.shade300),
        ),
        child: Row(children: [
          Icon(Icons.calendar_today_outlined,
              size: 14, color: date != null ? color : Colors.grey),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              date != null ? _fmt(date!) : label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: date != null ? color : Colors.grey,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (date != null)
            GestureDetector(
              onTap: () => onPicked(null),
              child: Icon(Icons.close, size: 14, color: color),
            ),
        ]),
      ),
    );
  }
}

// ── Time picker button ────────────────────────────────────────────────────────

class _TimePickerBtn extends StatelessWidget {
  final String label;
  final TimeOfDay? time;
  final Color color;
  final ValueChanged<TimeOfDay?> onPicked;

  const _TimePickerBtn({
    required this.label,
    required this.time,
    required this.color,
    required this.onPicked,
  });

  @override
  Widget build(BuildContext context) {
    final display =
    time != null ? GroqResult.formatTime12h(time!.hour, time!.minute) : label;
    return GestureDetector(
      onTap: () async {
        final picked = await showTimePicker(
          context: context,
          initialTime: time ?? const TimeOfDay(hour: 10, minute: 0),
        );
        if (picked != null) onPicked(picked);
      },
      onLongPress: () => onPicked(null),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: time != null ? color.withOpacity(0.1) : Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: time != null ? color.withOpacity(0.4) : Colors.grey.shade300,
          ),
        ),
        child: Row(children: [
          Icon(Icons.access_time_outlined,
              size: 14, color: time != null ? color : Colors.grey),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              display,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: time != null ? color : Colors.grey,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (time != null)
            GestureDetector(
              onTap: () => onPicked(null),
              child: Icon(Icons.close, size: 14, color: color),
            ),
        ]),
      ),
    );
  }
}

// ── Link entry with controllers ───────────────────────────────────────────────

class _LinkEntry {
  final TextEditingController urlCtrl;
  final TextEditingController labelCtrl;

  _LinkEntry({String url = '', String label = ''})
      : urlCtrl = TextEditingController(text: url),
        labelCtrl = TextEditingController(text: label);

  void dispose() {
    urlCtrl.dispose();
    labelCtrl.dispose();
  }
}

// ── Table entry with controllers ──────────────────────────────────────────────

class _TableEntry {
  final TextEditingController titleCtrl;
  final List<TextEditingController> headerCtrls;
  final List<List<TextEditingController>> rowCtrls;

  _TableEntry({
    String title = '',
    List<String>? headers,
    List<List<String>>? rows,
  })  : titleCtrl = TextEditingController(text: title),
        headerCtrls = (headers != null && headers.isNotEmpty
            ? headers
            : ['Column 1', 'Column 2'])
            .map((h) => TextEditingController(text: h))
            .toList(),
        rowCtrls = (rows != null && rows.isNotEmpty
            ? rows
            : [
          ['', ''],
          ['', ''],
        ])
            .map((r) => r.map((c) => TextEditingController(text: c)).toList())
            .toList();

  factory _TableEntry.fromBoardTable(BoardTable table) {
    final colCount = table.headers.isNotEmpty
        ? table.headers.length
        : (table.rows.isNotEmpty ? table.rows.first.length : 2);
    final headers = table.headers.isNotEmpty
        ? List<String>.from(table.headers)
        : List.generate(colCount, (i) => 'Column ${i + 1}');
    final rows = table.rows.isNotEmpty
        ? table.rows
        .map((r) => r.length >= headers.length
        ? r.sublist(0, headers.length)
        : [...r, ...List.filled(headers.length - r.length, '')])
        .toList()
        : [List.filled(headers.length, '')];

    return _TableEntry(
      title: table.title ?? '',
      headers: headers,
      rows: rows,
    );
  }

  void addColumn() {
    final nextIdx = headerCtrls.length + 1;
    headerCtrls.add(TextEditingController(text: 'Column $nextIdx'));
    for (final row in rowCtrls) {
      row.add(TextEditingController());
    }
  }

  void removeLastColumn() {
    if (headerCtrls.length <= 1) return;
    headerCtrls.removeLast().dispose();
    for (final row in rowCtrls) {
      if (row.isNotEmpty) {
        row.removeLast().dispose();
      }
    }
  }

  void addRow() {
    rowCtrls.add(
      List.generate(headerCtrls.length, (_) => TextEditingController()),
    );
  }

  void removeRow(int index) {
    if (rowCtrls.length <= 1 || index < 0 || index >= rowCtrls.length) return;
    final removed = rowCtrls.removeAt(index);
    for (final c in removed) {
      c.dispose();
    }
  }

  BoardTable? toBoardTable() {
    final cleanTitle = titleCtrl.text.trim();
    final headers = headerCtrls.map((c) => c.text.trim()).toList();
    final rows = rowCtrls
        .map((r) => r.map((c) => c.text.trim()).toList())
        .where((r) => r.any((cell) => cell.isNotEmpty))
        .toList();

    if (rows.isEmpty && headers.every((h) => h.isEmpty)) return null;
    if (rows.isEmpty) return null;

    return BoardTable(
      title: cleanTitle.isEmpty ? null : cleanTitle,
      headers: headers,
      rows: rows,
    );
  }

  void dispose() {
    titleCtrl.dispose();
    for (final c in headerCtrls) {
      c.dispose();
    }
    for (final row in rowCtrls) {
      for (final c in row) {
        c.dispose();
      }
    }
  }
}

// ── Poll entry with controllers ───────────────────────────────────────────────

class _PollEntry {
  final TextEditingController questionCtrl;
  final List<TextEditingController> optionCtrls;

  _PollEntry({
    String question = '',
    List<String>? options,
  })  : questionCtrl = TextEditingController(text: question),
        optionCtrls = (options != null && options.length >= 2
            ? options
            : ['', ''])
            .map((o) => TextEditingController(text: o))
            .toList();

  factory _PollEntry.fromBoardPoll(BoardPoll poll) => _PollEntry(
    question: poll.question,
    options: poll.options,
  );

  void addOption() {
    if (optionCtrls.length >= 8) return;
    optionCtrls.add(TextEditingController());
  }

  void removeOption(int index) {
    if (optionCtrls.length <= 2 || index < 0 || index >= optionCtrls.length) {
      return;
    }
    optionCtrls.removeAt(index).dispose();
  }

  String? validateError() {
    if (questionCtrl.text.trim().isEmpty) {
      return 'Please enter a poll question (or remove the poll).';
    }
    final validOpts = optionCtrls
        .map((c) => c.text.trim())
        .where((o) => o.isNotEmpty)
        .length;
    if (validOpts < 2) {
      return 'Please enter at least 2 poll options.';
    }
    return null;
  }

  BoardPoll? toBoardPoll() {
    final q = questionCtrl.text.trim();
    final opts = optionCtrls
        .map((c) => c.text.trim())
        .where((o) => o.isNotEmpty)
        .toList();
    if (q.isEmpty || opts.length < 2) return null;
    return BoardPoll(question: q, options: opts);
  }

  void dispose() {
    questionCtrl.dispose();
    for (final c in optionCtrls) {
      c.dispose();
    }
  }
}