import 'package:flutter/material.dart';
import '../constants/board_constants.dart';
import '../models/campus_model.dart';
import '../services/auth_service.dart';
import '../services/campus_service.dart';
import '../services/department_service.dart';
import '../services/user_service.dart';

/// Mandatory onboarding screen shown after login & campus selection whenever
/// required profile details (name, program, department, year) are missing.
class CompleteProfileScreen extends StatefulWidget {
  final String userId;
  final String campusId;
  final String campusName;
  final String initialName;
  final String initialProgram;
  final String initialDepartment;
  final String initialYear;
  final String initialDivision;

  const CompleteProfileScreen({
    super.key,
    required this.userId,
    required this.campusId,
    required this.campusName,
    this.initialName = '',
    this.initialProgram = '',
    this.initialDepartment = '',
    this.initialYear = '',
    this.initialDivision = '',
  });

  @override
  State<CompleteProfileScreen> createState() => _CompleteProfileScreenState();
}

class _CompleteProfileScreenState extends State<CompleteProfileScreen> {
  final _userService = UserService();
  final _deptService = DepartmentService();
  final _campusService = CampusService();
  final _authService = AuthService();

  late final TextEditingController _nameController;
  late final TextEditingController _divisionController;
  List<String> _programOptions = List.from(CampusModel.defaultPrograms);
  List<String> _departmentOptions = [];
  List<String> _divisionOptions = ['A', 'B', 'C', 'N/A'];
  String? _selectedProgram;
  String? _selectedDepartment;
  String? _selectedYear;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
    _divisionController = TextEditingController(text: widget.initialDivision);
    if (widget.initialProgram.trim().isNotEmpty &&
        !_programOptions.contains(widget.initialProgram.trim())) {
      _programOptions.add(widget.initialProgram.trim());
    }
    _selectedProgram = widget.initialProgram.trim().isNotEmpty
        ? widget.initialProgram.trim()
        : null;
    final initialDept = widget.initialDepartment.trim();
    if (initialDept.isNotEmpty) {
      _departmentOptions = [initialDept];
      _selectedDepartment = initialDept;
    }
    _selectedYear =
        kYears.contains(widget.initialYear) ? widget.initialYear : null;
    _loadCampusAcademicOptions();
  }

  Future<void> _loadCampusAcademicOptions() async {
    final results = await Future.wait([
      _campusService.fetchCampusPrograms(
        widget.campusId,
        extraInclude: [
          if (widget.initialProgram.trim().isNotEmpty)
            widget.initialProgram.trim(),
        ],
      ),
      _deptService.fetchDepartments(widget.campusId),
      _campusService.fetchCampusDivisions(widget.campusId),
    ]);
    final progs = results[0];
    final fetchedDepts = List<String>.from(results[1]);
    final divs = results[2];

    final currentDept = (_selectedDepartment ?? widget.initialDepartment).trim();
    String? resolvedDept = _selectedDepartment;
    if (currentDept.isNotEmpty) {
      final existingIdx = fetchedDepts.indexWhere(
        (d) => d.toLowerCase() == currentDept.toLowerCase(),
      );
      if (existingIdx != -1) {
        resolvedDept = fetchedDepts[existingIdx];
      } else {
        fetchedDepts.add(currentDept);
        fetchedDepts.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        resolvedDept = currentDept;
      }
    }

    if (!mounted) return;
    setState(() {
      _programOptions = progs;
      _departmentOptions = fetchedDepts;
      _selectedDepartment = resolvedDept;
      _divisionOptions = divs;
    });
  }

  Future<String?> _showAddCustomOptionDialog({
    required String title,
    required String hint,
  }) async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final val = ctrl.text.trim();
              if (val.isEmpty) return;
              Navigator.pop(ctx, val);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
              foregroundColor: Colors.white,
            ),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    return result;
  }

  Future<void> _addCustomProgramDialog() async {
    final added = await _showAddCustomOptionDialog(
      title: 'Add Custom Programme',
      hint: 'e.g. BTech, MSc, MBA',
    );
    if (added == null || added.isEmpty || !mounted) return;
    setState(() {
      if (!_programOptions
          .any((p) => p.toLowerCase() == added.toLowerCase())) {
        _programOptions = [..._programOptions, added];
      }
      _selectedProgram = _programOptions.firstWhere(
        (p) => p.toLowerCase() == added.toLowerCase(),
        orElse: () => added,
      );
    });
  }

  Future<void> _addCustomDepartmentDialog() async {
    final added = await _showAddCustomOptionDialog(
      title: 'Add Custom Department',
      hint: 'e.g. Computer Science, Mechanical Engg',
    );
    if (added == null || added.isEmpty || !mounted) return;
    final clean = DepartmentService.normalizeLabel(added);
    if (clean.isEmpty) return;
    setState(() {
      if (!_departmentOptions
          .any((d) => d.toLowerCase() == clean.toLowerCase())) {
        _departmentOptions = [..._departmentOptions, clean]
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      }
      _selectedDepartment = _departmentOptions.firstWhere(
        (d) => d.toLowerCase() == clean.toLowerCase(),
        orElse: () => clean,
      );
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _divisionController.dispose();
    super.dispose();
  }

  InputDecoration _decoration(String hint, IconData icon) {
    return InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(
        color: Color(0xFFAAAAAA),
        fontSize: 14,
        fontWeight: FontWeight.w400,
      ),
      prefixIcon: Icon(icon, color: Colors.deepPurple, size: 20),
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.deepPurple, width: 1.5),
      ),
    );
  }

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: Colors.red,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _submit() async {
    final name = _nameController.text.trim();
    final deptRaw = (_selectedDepartment ?? '').trim();
    final division = _divisionController.text.trim();

    if (name.isEmpty) {
      _showError('Please enter your full name.');
      return;
    }
    if (_selectedProgram == null || _selectedProgram!.isEmpty) {
      _showError('Please select your programme.');
      return;
    }
    if (deptRaw.isEmpty) {
      _showError('Please select or add your department.');
      return;
    }
    if (_selectedYear == null || _selectedYear!.isEmpty) {
      _showError('Please select your academic year.');
      return;
    }

    setState(() => _isSaving = true);
    try {
      final canonicalDept = await _deptService.ensureDepartmentSaved(
        campusId: widget.campusId,
        rawName: deptRaw,
      );
      await _campusService.ensureProgramSaved(
        campusId: widget.campusId,
        program: _selectedProgram!,
      );
      if (division.isNotEmpty) {
        await _campusService.ensureDivisionSaved(
          campusId: widget.campusId,
          division: division,
        );
      }
      await _userService.updateUserProfile(
        userId: widget.userId,
        name: name,
        program: _selectedProgram!,
        department: canonicalDept,
        year: _selectedYear!,
        division: division.isNotEmpty ? division.toUpperCase() : '',
      );
      // AuthWrapper stream automatically switches to MainScreen once saved.
    } catch (e) {
      _showError('Could not save profile: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F4FA),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0.5,
        title: const Text(
          'Complete Your Profile',
          style: TextStyle(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isSaving ? null : () async => _authService.signOut(),
            child: const Text('Sign Out', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.deepPurple.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.deepPurple.withOpacity(0.2),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.school_outlined, color: Colors.deepPurple),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.campusName,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: Colors.deepPurple,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Fill in your academic details to continue into CampuSova.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Text('Full Name *',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54)),
            const SizedBox(height: 6),
            TextField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              decoration: _decoration('Enter your name', Icons.person_outline),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Programme *',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.black54)),
                GestureDetector(
                  onTap: _addCustomProgramDialog,
                  child: const Text(
                    '+ Custom Programme',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.deepPurple,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              isExpanded: true,
              value: _programOptions.contains(_selectedProgram)
                  ? _selectedProgram
                  : null,
              decoration: _decoration('Select Programme', Icons.school_outlined),
              items: _programOptions
                  .map((p) => DropdownMenuItem(
                        value: p,
                        child: Text(p, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _selectedProgram = v),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Department *',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.black54)),
                GestureDetector(
                  onTap: _addCustomDepartmentDialog,
                  child: const Text(
                    '+ Custom Department',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.deepPurple,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              isExpanded: true,
              value: _departmentOptions.contains(_selectedDepartment)
                  ? _selectedDepartment
                  : null,
              decoration:
                  _decoration('Select Department', Icons.category_outlined),
              items: _departmentOptions
                  .map((d) => DropdownMenuItem(
                        value: d,
                        child: Text(d, overflow: TextOverflow.ellipsis),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _selectedDepartment = v),
            ),
            const SizedBox(height: 14),
            const Text('Year *',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              initialValue: _selectedYear,
              decoration:
                  _decoration('Select Year', Icons.calendar_today_outlined),
              items: kYears
                  .map((y) => DropdownMenuItem(value: y, child: Text(y)))
                  .toList(),
              onChanged: (v) => setState(() => _selectedYear = v),
            ),
            const SizedBox(height: 14),
            const Text('Division / Section (optional)',
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54)),
            const SizedBox(height: 6),
            TextField(
              controller: _divisionController,
              textCapitalization: TextCapitalization.characters,
              decoration: _decoration(
                  'e.g. A, B, Batch 1', Icons.groups_outlined),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: _divisionOptions.map((div) {
                return ActionChip(
                  label: Text(div, style: const TextStyle(fontSize: 12)),
                  onPressed: () {
                    setState(() => _divisionController.text = div);
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: _isSaving ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _isSaving
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2.5),
                      )
                    : const Text(
                        'Save & Continue',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.bold),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
