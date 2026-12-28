import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/campus_model.dart';
import '../services/campus_service.dart';
import '../services/deep_link_service.dart';
import '../services/notification_service.dart';

class CampusSelectionScreen extends StatefulWidget {
  const CampusSelectionScreen({super.key});

  @override
  State<CampusSelectionScreen> createState() => _CampusSelectionScreenState();
}

class _CampusSelectionScreenState extends State<CampusSelectionScreen> {
  final CampusService _campusService = CampusService();
  final TextEditingController _searchController = TextEditingController();

  // ── State ──────────────────────────────────────────────────────────────────
  List<CampusModel> _allCampuses = [];
  List<CampusModel> _searchResults = [];
  Map<String, int> _liveCountFallbacks = {};
  CampusModel? _selectedCampus;

  bool _isLoading = true;
  bool _isSearching = false;
  bool _isConfirming = false;
  String? _errorMessage;

  // ── Debounce timer ─────────────────────────────────────────────────────────
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _loadCampuses();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  // ── Load initial campus list from Firestore ────────────────────────────────
  Future<void> _loadCampuses() async {
    try {
      final campuses = await _campusService.fetchCampuses();
      if (!mounted) return;
      setState(() {
        _allCampuses = campuses;
        _searchResults = campuses;
        _isLoading = false;
      });
      _hydrateMissingCounts(campuses);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString();
        _isLoading = false;
      });
    }
  }

  /// For legacy campuses that do not have `studentCount` populated yet,
  /// queries `.count()` in small batches so tiles show accurate counts.
  Future<void> _hydrateMissingCounts(List<CampusModel> campuses) async {
    final missing = campuses
        .where((c) => c.studentCount == 0 && !_liveCountFallbacks.containsKey(c.id))
        .take(25)
        .toList();
    if (missing.isEmpty) return;

    final entries = await Future.wait(
      missing.map((c) async {
        final cnt = await _campusService.fetchLiveStudentCount(c.id);
        return MapEntry(c.id, cnt);
      }),
    );
    if (!mounted) return;
    setState(() {
      _liveCountFallbacks = {
        ..._liveCountFallbacks,
        for (final e in entries) e.key: e.value,
      };
    });
  }

  int _displayCountFor(CampusModel c) {
    final live = _liveCountFallbacks[c.id] ?? 0;
    return c.studentCount > 0 ? c.studentCount : live;
  }

  // ── Merge Algolia results with fresh Firestore campus metadata + newly created local ones
  List<CampusModel> _mergeSearchResults(
      List<CampusModel> algoliaHits,
      String query,
      ) {
    final byId = {for (final c in _allCampuses) c.id: c};
    final localMatches = _campusService.filterLocally(_allCampuses, query);
    final merged = <String, CampusModel>{};

    for (final hit in algoliaHits) {
      final fresh = byId[hit.id];
      merged[hit.id] = fresh ?? hit;
    }
    for (final local in localMatches) {
      merged.putIfAbsent(local.id, () => local);
    }
    final list = merged.values.toList();
    _hydrateMissingCounts(list);
    return list;
  }

  // ── Debounced search using Algolia + local merge ───────────────────────────
  void _onSearchChanged() {
    final query = _searchController.text.trim();

    _debounce?.cancel();

    if (query.isEmpty) {
      setState(() {
        _searchResults = _allCampuses;
        _isSearching = false;
        _selectedCampus = null;
      });
      return;
    }

    setState(() => _isSearching = true);

    _debounce = Timer(const Duration(milliseconds: 350), () async {
      try {
        final results = await _campusService.searchCampusesAlgolia(query);
        if (mounted) {
          setState(() {
            _searchResults = _mergeSearchResults(results, query);
            _isSearching = false;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _searchResults = _campusService.filterLocally(_allCampuses, query);
            _isSearching = false;
          });
        }
      }
    });
  }

  // ── Confirm campus selection ──────────────────────────────────────────────
  Future<void> _confirmSelection({CampusModel? overrideCampus}) async {
    final campus = overrideCampus ?? _selectedCampus;
    if (campus == null) return;
    setState(() => _isConfirming = true);

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw Exception('User not logged in');

      await _campusService.updateUserCampus(
        userId: user.uid,
        campus: campus,
      );
      await NotificationService().subscribeToCampus(
        campus.id,
        force: true,
      );

      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: ${e.toString()}')),
        );
      }
    } finally {
      if (mounted) setState(() => _isConfirming = false);
    }
  }

  // ── Open direct create campus sheet ────────────────────────────────────────
  Future<void> _openCreateCampusSheet() async {
    FocusScope.of(context).unfocus();
    final created = await showModalBottomSheet<CampusModel>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _CreateCampusSheet(
        initialQuery: _searchController.text.trim(),
      ),
    );
    if (created == null || !mounted) return;

    setState(() {
      _allCampuses = [created, ..._allCampuses.where((c) => c.id != created.id)];
      _searchResults = _allCampuses;
      _selectedCampus = created;
      _liveCountFallbacks[created.id] = 1;
    });

    // Defer invite popup until the creator finishes filling profile details
    // and enters MainScreen.
    await DeepLinkService().setPendingCreatedCampusInvite(created);
    if (mounted) {
      await _confirmSelection(overrideCampus: created);
    }
  }

  // ── Campus tile ───────────────────────────────────────────────────────────
  Widget _buildCampusTile(CampusModel campus) {
    final isSelected = _selectedCampus?.id == campus.id;
    final studentCount = _displayCountFor(campus);

    final query = _searchController.text.toLowerCase().trim();
    final matchingColleges = query.isEmpty
        ? campus.colleges
        : campus.colleges
        .where((c) => c.toLowerCase().contains(query))
        .toList();

    return GestureDetector(
      onTap: () => setState(() => _selectedCampus = campus),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.deepPurple.withValues(alpha: 0.08)
              : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? Colors.deepPurple : Colors.grey.shade200,
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            campus.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: isSelected
                                  ? Colors.deepPurple
                                  : Colors.black87,
                            ),
                          ),
                          if (!campus.verified)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.orange.shade50,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                    color: Colors.orange.shade300, width: 0.7),
                              ),
                              child: Text(
                                'Unverified',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.orange.shade800,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        [
                          if (campus.district.isNotEmpty) campus.district,
                          if (campus.state.isNotEmpty) campus.state,
                          if (campus.pincode.isNotEmpty) campus.pincode,
                        ].join(', '),
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade500),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // Right side: student count badge + selection checkmark
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.teal.withValues(alpha: 0.09),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                            color: Colors.teal.withValues(alpha: 0.25), width: 0.7),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.people_outline_rounded,
                              size: 13, color: Colors.teal.shade700),
                          const SizedBox(width: 4),
                          Text(
                            '$studentCount',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.teal.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isSelected) ...[
                      const SizedBox(width: 6),
                      const Icon(Icons.check_circle,
                          color: Colors.deepPurple, size: 22),
                    ],
                  ],
                ),
              ],
            ),

            // ── Colleges list underneath ──────────────────────────────
            if (campus.colleges.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Divider(height: 1, color: Color(0xFFEEEEEE)),
              const SizedBox(height: 8),
              ...(matchingColleges.isEmpty ? campus.colleges : matchingColleges)
                  .map(
                    (college) => Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 5, right: 8),
                        child: Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: isSelected
                                ? Colors.deepPurple.shade300
                                : Colors.grey.shade400,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      Expanded(
                        child: _buildHighlightedText(
                          college,
                          query,
                          isSelected,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHighlightedText(String text, String query, bool isSelected) {
    if (query.isEmpty) {
      return Text(
        text,
        style: TextStyle(
          fontSize: 13,
          color: isSelected ? Colors.deepPurple.shade700 : Colors.grey.shade700,
        ),
      );
    }

    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final matchIndex = lowerText.indexOf(lowerQuery);

    if (matchIndex == -1) {
      return Text(
        text,
        style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
      );
    }

    final before = text.substring(0, matchIndex);
    final match = text.substring(matchIndex, matchIndex + query.length);
    final after = text.substring(matchIndex + query.length);

    return RichText(
      text: TextSpan(
        style: TextStyle(
          fontSize: 13,
          color: isSelected ? Colors.deepPurple.shade700 : Colors.grey.shade700,
        ),
        children: [
          TextSpan(text: before),
          TextSpan(
            text: match,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.deepPurple,
              backgroundColor: Colors.deepPurple.withValues(alpha: 0.1),
            ),
          ),
          TextSpan(text: after),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8F8F8),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Select Your Campus',
          style: TextStyle(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
            fontSize: 20,
          ),
        ),
        centerTitle: true,
      ),
      body: Column(
        children: [
          // ── Search bar ──────────────────────────────────────────────
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: TextField(
              controller: _searchController,
              cursorColor: Colors.deepPurple,
              style: const TextStyle(color: Colors.black87, fontSize: 15),
              decoration: InputDecoration(
                hintText: 'Search by campus, college, district or state...',
                hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
                prefixIcon: Icon(Icons.search, color: Colors.grey.shade400),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  onPressed: () {
                    _searchController.clear();
                    setState(() {});
                  },
                )
                    : Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Image.asset(
                    'assets/algolia_logo.png',
                    height: 16,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
                filled: true,
                fillColor: const Color(0xFFF3F3F3),
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),

          if (_searchController.text.isNotEmpty && !_isSearching)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_searchResults.length} result${_searchResults.length == 1 ? '' : 's'} found',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                ),
              ),
            ),

          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                ? Center(
                child: Text(_errorMessage!,
                    style: const TextStyle(color: Colors.red)))
                : _isSearching
                ? const Center(
                child: CircularProgressIndicator(
                    color: Colors.deepPurple))
                : _searchResults.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
              padding:
              const EdgeInsets.only(top: 8, bottom: 20),
              itemCount: _searchResults.length,
              itemBuilder: (_, index) =>
                  _buildCampusTile(_searchResults[index]),
            ),
          ),

          _buildBottomSection(),
        ],
      ),
    );
  }

  // Empty state is informational only — the single "Create New Campus"
  // button lives in the bottom section.
  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.school_outlined, size: 60, color: Colors.grey.shade300),
            const SizedBox(height: 16),
            Text('No campuses found',
                style: TextStyle(
                    fontSize: 16,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(
              'Can\'t see your university or college? Tap "Create New Campus" below and invite your classmates.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
            ),
          ],
        ),
      ),
    );
  }

  // Single-line "Create New Campus" CTA, same height/radius as the Confirm
  // button so the two stack neatly.
  Widget _buildCreateCampusButton() {
    return SizedBox(
      width: double.infinity,
      height: 50,
      child: OutlinedButton.icon(
        onPressed: _openCreateCampusSheet,
        icon: const Icon(Icons.add_business_rounded, size: 20),
        label: const Text(
          'Create New Campus',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.deepPurple,
          backgroundColor: const Color(0xFFF6F2FF),
          side: BorderSide(
            color: Colors.deepPurple.withValues(alpha: 0.45),
            width: 1.3,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
    );
  }

  Widget _buildBottomSection() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, 16 + MediaQuery.of(context).viewPadding.bottom),
      child: Column(
        children: [
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton(
              onPressed:
              _selectedCampus == null || _isConfirming ? null : _confirmSelection,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.deepPurple,
                disabledBackgroundColor: Colors.grey.shade200,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: _isConfirming
                  ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                      color: Colors.white, strokeWidth: 2))
                  : Text(
                _selectedCampus == null
                    ? 'Select a Campus'
                    : 'Confirm — ${_selectedCampus!.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: _selectedCampus == null
                      ? Colors.grey
                      : Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _buildCreateCampusButton(),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// Create New Campus Bottom Sheet
// ═════════════════════════════════════════════════════════════════════════════
class _CreateCampusSheet extends StatefulWidget {
  final String initialQuery;
  const _CreateCampusSheet({this.initialQuery = ''});

  @override
  State<_CreateCampusSheet> createState() => _CreateCampusSheetState();
}

class _CreateCampusSheetState extends State<_CreateCampusSheet> {
  final CampusService _campusService = CampusService();
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  final TextEditingController _collegeController = TextEditingController();
  final TextEditingController _districtController = TextEditingController();
  final TextEditingController _stateController = TextEditingController();
  final TextEditingController _pincodeController = TextEditingController();

  final FocusNode _collegeFocus = FocusNode();

  final List<String> _colleges = [];
  bool _isSubmitting = false;

  // Explicit, theme-independent text style so typed text is ALWAYS visible
  // (fixes white-on-white text when the app theme is dark / uses light text).
  static const TextStyle _inputTextStyle = TextStyle(
    color: Color(0xFF1F1F1F),
    fontSize: 15,
    fontWeight: FontWeight.w500,
  );

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialQuery);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _collegeController.dispose();
    _districtController.dispose();
    _stateController.dispose();
    _pincodeController.dispose();
    _collegeFocus.dispose();
    super.dispose();
  }

  void _addCollege() {
    final text = _collegeController.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isEmpty) return;
    if (!_colleges.any((c) => c.toLowerCase() == text.toLowerCase())) {
      setState(() {
        _colleges.add(text);
        _collegeController.clear();
      });
    } else {
      _collegeController.clear();
      setState(() {});
    }
    // Keep keyboard open so the user can add several colleges quickly.
    _collegeFocus.requestFocus();
  }

  Future<void> _submitCreate() async {
    if (!_formKey.currentState!.validate()) return;
    // Include any typed college not yet added via "Add"
    _addCollege();

    setState(() => _isSubmitting = true);
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw Exception('User not logged in');

      final campus = await _campusService.createCampus(
        name: _nameController.text,
        colleges: _colleges,
        district: _districtController.text,
        state: _stateController.text,
        pincode: _pincodeController.text,
        userId: user.uid,
      );

      if (mounted) {
        Navigator.of(context).pop(campus);
      }
    } on DuplicateCampusException catch (dup) {
      if (mounted) {
        final useExisting = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            title: const Text(
              'Campus Already Exists',
              style: TextStyle(
                  color: Colors.black87,
                  fontWeight: FontWeight.bold,
                  fontSize: 18),
            ),
            content: Text(
              '${dup.existingCampus.name} (${dup.existingCampus.district}) is already on CampuSova. Would you like to join it?',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 14),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white),
                child: const Text('Join Existing'),
              ),
            ],
          ),
        );
        if (useExisting == true && mounted) {
          Navigator.of(context).pop(dup.existingCampus);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceAll('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  // ── Shared input decoration ───────────────────────────────────────────────
  InputDecoration _decoration({
    required String label,
    required String hint,
    required IconData icon,
    Widget? suffix,
  }) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: color, width: width),
    );

    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: Colors.grey.shade600, fontSize: 14),
      floatingLabelStyle: const TextStyle(
          color: Colors.deepPurple, fontWeight: FontWeight.w600),
      hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
      errorStyle: const TextStyle(fontSize: 11.5),
      prefixIcon: Icon(icon, color: Colors.deepPurple, size: 20),
      suffixIcon: suffix,
      filled: true,
      fillColor: const Color(0xFFF7F5FC),
      contentPadding:
      const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      enabledBorder: border(Colors.grey.shade200, 1),
      focusedBorder: border(Colors.deepPurple, 1.6),
      errorBorder: border(Colors.red.shade300, 1),
      focusedErrorBorder: border(Colors.red.shade400, 1.6),
      border: border(Colors.grey.shade200, 1),
    );
  }

  Widget _buildField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? formatters,
    String? Function(String?)? validator,
    TextInputAction action = TextInputAction.next,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      inputFormatters: formatters,
      textInputAction: action,
      textCapitalization: TextCapitalization.words,
      style: _inputTextStyle,
      cursorColor: Colors.deepPurple,
      decoration: _decoration(label: label, hint: hint, icon: icon),
      validator: validator ??
              (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Required';
            }
            return null;
          },
    );
  }

  Widget _sectionTitle(String text, {IconData? icon}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: Colors.deepPurple),
            const SizedBox(width: 6),
          ],
          Text(
            text,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.deepPurple,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCollegeChips() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFF0EDFF),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: _colleges
            .map(
              (c) => Chip(
            label: Text(
              c,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.deepPurple.shade700,
              ),
            ),
            backgroundColor: Colors.white,
            side: BorderSide(color: Colors.deepPurple.withValues(alpha: 0.25)),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            deleteIcon: Icon(Icons.close_rounded,
                size: 16, color: Colors.deepPurple.shade400),
            onDeleted: () => setState(() => _colleges.remove(c)),
          ),
        )
            .toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.92,
        ),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Drag handle
                Center(
                  child: Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // Header
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.deepPurple.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.add_business_rounded,
                          color: Colors.deepPurple, size: 24),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Create New Campus',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.bold,
                              color: Colors.black87,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Add your university and invite classmates',
                            style: TextStyle(
                                fontSize: 12.5, color: Color(0xFF757575)),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded,
                          color: Colors.grey.shade500),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // Info banner
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF6F2FF),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: Colors.deepPurple.withValues(alpha: 0.15)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded,
                          size: 16, color: Colors.deepPurple.shade400),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Please check if your campus already exists before creating a new one, as duplicate entries can split students from the same campus into separate communities.',
                          style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              color: Colors.grey.shade700),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                // ── Campus details ──
                _sectionTitle('CAMPUS DETAILS', icon: Icons.school_outlined),
                _buildField(
                  controller: _nameController,
                  label: 'University / Campus Name *',
                  hint: 'e.g. University of Calicut',
                  icon: Icons.school_outlined,
                ),
                const SizedBox(height: 14),

                // ── Colleges ──
                TextFormField(
                  controller: _collegeController,
                  focusNode: _collegeFocus,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  style: _inputTextStyle,
                  cursorColor: Colors.deepPurple,
                  onFieldSubmitted: (_) => _addCollege(),
                  decoration: _decoration(
                    label: 'Colleges in Same Campus',
                    hint: 'Type college name, then tap +',
                    icon: Icons.account_balance_outlined,
                    suffix: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Material(
                        color: Colors.deepPurple,
                        borderRadius: BorderRadius.circular(10),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: _addCollege,
                          child: const SizedBox(
                            width: 40,
                            child: Icon(Icons.add_rounded,
                                color: Colors.white, size: 22),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (_colleges.isNotEmpty) _buildCollegeChips(),
                const SizedBox(height: 22),

                // ── Location ──
                _sectionTitle('LOCATION', icon: Icons.place_outlined),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildField(
                        controller: _districtController,
                        label: 'District *',
                        hint: 'e.g. Malappuram',
                        icon: Icons.location_city_outlined,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _buildField(
                        controller: _stateController,
                        label: 'State *',
                        hint: 'e.g. Kerala',
                        icon: Icons.map_outlined,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _buildField(
                  controller: _pincodeController,
                  label: 'PIN Code *',
                  hint: 'e.g. 673635',
                  icon: Icons.pin_drop_outlined,
                  keyboardType: TextInputType.number,
                  action: TextInputAction.done,
                  formatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  validator: (v) {
                    final clean = v?.trim() ?? '';
                    if (clean.isEmpty) return 'Required';
                    if (clean.length != 6) return 'Enter 6-digit PIN code';
                    return null;
                  },
                ),
                const SizedBox(height: 24),

                // Submit
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _isSubmitting ? null : _submitCreate,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor:
                      Colors.deepPurple.withValues(alpha: 0.5),
                      disabledForegroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: _isSubmitting
                        ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2),
                    )
                        : const Icon(Icons.check_circle_outline, size: 20),
                    label: Text(
                      _isSubmitting
                          ? 'Creating Campus…'
                          : 'Create & Join Campus',
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600),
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