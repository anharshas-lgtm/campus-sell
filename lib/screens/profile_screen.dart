import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import '../constants/board_constants.dart';
import '../models/campus_model.dart';
import '../models/user_model.dart';
import '../services/user_service.dart';
import '../services/auth_service.dart';
import '../services/campus_lock_service.dart';
import '../services/campus_service.dart';
import '../services/department_service.dart';
import '../services/rating_service.dart';
import '../services/share_service.dart';
import '../services/utility_service.dart';
import '../utils/cloudinary_url.dart';
import '../widgets/admin_request_sheet.dart';
import '../widgets/user_avatar_with_badge.dart';
import 'utils/my_campus_screen.dart';
import 'utils/report_problem_screen.dart';
import 'utils/my_ads_screen.dart';
import 'utils/my_board_posts_screen.dart';
import 'utils/contact_us_screen.dart';
import 'utils/notification_preferences_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

// ── Shared input decoration ──────────────────────────────────────────────
InputDecoration _inputDecoration({
  required String hint,
  required IconData icon,
}) {
  return InputDecoration(
    hintText: hint,
    hintStyle: const TextStyle(
      color: Color(0xFFAAAAAA),
      fontSize: 14,
      fontWeight: FontWeight.w400,
    ),
    prefixIcon: Icon(icon, color: Colors.deepPurple, size: 20),
    filled: true,
    fillColor: const Color(0xFFF8F8F8),
    contentPadding:
    const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide.none),
    focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Colors.deepPurple)),
    floatingLabelBehavior: FloatingLabelBehavior.never,
  );
}

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final UserService _userService = UserService();
  final AuthService _authService = AuthService();
  final CampusService _campusService = CampusService();
  final DepartmentService _departmentService = DepartmentService();
  final ImagePicker _picker = ImagePicker();

  final _nameController = TextEditingController();
  final _divisionController = TextEditingController();

  String _editingCampusId = '';

  List<String> _programOptions = List.from(CampusModel.defaultPrograms);
  List<String> _departmentOptions = [];

  String? _selectedProgram;
  String? _selectedDepartment;
  String? _selectedYear;

  bool _isEditing = false;
  bool _isSaving = false;
  bool _isUploadingPhoto = false;

  File? _localPreviewPhoto;

  String? _campusStreamId;
  Stream<CampusModel?>? _campusStream;

  final user = FirebaseAuth.instance.currentUser;

  @override
  void initState() {
    super.initState();

    if (user != null && _userService.boundUid != user!.uid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _userService.bindCurrentUser(user!.uid);
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _divisionController.dispose();
    super.dispose();
  }

  void _ensureCampusStream(String campusId) {
    if (campusId.isEmpty || campusId == _campusStreamId) return;

    _campusStreamId = campusId;
    _campusStream = _campusService.streamCampus(campusId);
  }

  void _startEditing(UserModel profile) {
    _nameController.text = profile.name;
    _divisionController.text = profile.division;

    _editingCampusId = profile.campusId;

    final currentProg = profile.program.trim();

    _programOptions = List.from(CampusModel.defaultPrograms);

    if (currentProg.isNotEmpty &&
        !_programOptions.contains(currentProg)) {
      _programOptions.add(currentProg);
    }

    _selectedProgram = currentProg.isNotEmpty ? currentProg : null;

    final currentDept = profile.department.trim();

    _departmentOptions =
    currentDept.isNotEmpty ? [currentDept] : [];

    _selectedDepartment =
    currentDept.isNotEmpty ? currentDept : null;

    _selectedYear =
    kYears.contains(profile.year) ? profile.year : null;

    setState(() => _isEditing = true);

    if (profile.campusId.isNotEmpty) {
      Future.wait([
        _campusService.fetchCampusPrograms(
          profile.campusId,
          extraInclude: [
            if (currentProg.isNotEmpty) currentProg
          ],
        ),
        _departmentService.fetchDepartments(profile.campusId),
      ]).then((results) {
        if (!mounted) return;

        final progs = results[0];
        final fetchedDepts = List<String>.from(results[1]);

        final deptNow =
        (_selectedDepartment ?? currentDept).trim();

        String? resolvedDept = _selectedDepartment;

        if (deptNow.isNotEmpty) {
          final matchIdx = fetchedDepts.indexWhere(
                (d) => d.toLowerCase() == deptNow.toLowerCase(),
          );

          if (matchIdx != -1) {
            resolvedDept = fetchedDepts[matchIdx];
          } else {
            fetchedDepts.add(deptNow);

            fetchedDepts.sort(
                  (a, b) => a.toLowerCase().compareTo(b.toLowerCase()),
            );

            resolvedDept = deptNow;
          }
        }

        setState(() {
          _programOptions = progs;
          _departmentOptions = fetchedDepts;
          _selectedDepartment = resolvedDept;
        });
      });
    }
  }

  Future<String?> _showAddCustomOptionDialog({
    required String title,
    required String hint,
  }) async {
    final ctrl = TextEditingController();

    return showDialog<String>(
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
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(ctx, v);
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
  }

  Future<void> _addCustomProgramDialog() async {
    final added = await _showAddCustomOptionDialog(
      title: 'Add Custom Programme',
      hint: 'e.g. BTech, MSc, MBA',
    );

    if (added == null || added.isEmpty || !mounted) return;

    setState(() {
      if (!_programOptions.any(
              (p) => p.toLowerCase() == added.toLowerCase())) {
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
      if (!_departmentOptions.any(
              (d) => d.toLowerCase() == clean.toLowerCase())) {
        _departmentOptions = [..._departmentOptions, clean]
          ..sort(
                (a, b) => a.toLowerCase().compareTo(b.toLowerCase()),
          );
      }

      _selectedDepartment = _departmentOptions.firstWhere(
            (d) => d.toLowerCase() == clean.toLowerCase(),
        orElse: () => clean,
      );
    });
  }

  Future<void> _saveProfile() async {
    if (_nameController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Name cannot be empty')),
      );
      return;
    }

    setState(() => _isSaving = true);

    try {
      final deptRaw = (_selectedDepartment ?? '').trim();

      final canonicalDept =
      _editingCampusId.isNotEmpty && deptRaw.isNotEmpty
          ? await _departmentService.ensureDepartmentSaved(
        campusId: _editingCampusId,
        rawName: deptRaw,
      )
          : deptRaw;

      final divTrimmed =
      _divisionController.text.trim().toUpperCase();

      if (_editingCampusId.isNotEmpty &&
          (_selectedProgram ?? '').isNotEmpty) {
        await _campusService.ensureProgramSaved(
          campusId: _editingCampusId,
          program: _selectedProgram!,
        );
      }

      if (_editingCampusId.isNotEmpty &&
          divTrimmed.isNotEmpty) {
        await _campusService.ensureDivisionSaved(
          campusId: _editingCampusId,
          division: divTrimmed,
        );
      }

      await _userService.updateUserProfile(
        userId: user!.uid,
        name: _nameController.text,
        program: _selectedProgram ?? '',
        department: canonicalDept,
        year: _selectedYear ?? '',
        division: divTrimmed,
      );

      if (mounted) {
        setState(() => _isEditing = false);

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Profile updated!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ── Update Profile Photo ──────────────────────────────────────────────
  Future<void> _updateProfilePhoto() async {
    final XFile? picked = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 80,
    );

    if (picked == null) return;

    final file = File(picked.path);

    setState(() {
      _isUploadingPhoto = true;
      _localPreviewPhoto = file;
    });

    try {
      final url =
      await _userService.uploadProfilePhoto(file, user!.uid);

      await _userService.updateProfilePhoto(
        userId: user!.uid,
        photoUrl: url,
      );

      if (mounted) {
        try {
          await precacheImage(
            CachedNetworkImageProvider(CloudinaryUrl.avatar(url)),
            context,
          );
        } catch (_) {}
      }

      if (mounted) {
        setState(() => _localPreviewPhoto = null);

        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Profile photo updated!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _localPreviewPhoto = null);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _isUploadingPhoto = false);
    }
  }

  // ── Delete Account ────────────────────────────────────────────────────
  Future<void> _deleteAccount() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        title: const Text('Delete Account'),
        content: const Text(
          'This will permanently delete your account, '
              'all your ads, and all your data. '
              'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
            ),
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    if (mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(
          child: CircularProgressIndicator(
            color: Colors.deepPurple,
          ),
        ),
      );
    }

    try {
      final userId = user!.uid;
      final firestore = FirebaseFirestore.instance;

      // Step 0: Record campus lock and decrement campus count.
      try {
        final userDocSnap =
        await firestore.collection('users').doc(userId).get();

        final ud = userDocSnap.data();

        if (ud != null) {
          final cid = (ud['campusId'] ?? '').toString().trim();
          final cname = (ud['campus'] ?? '').toString().trim();
          final dist = (ud['district'] ?? '').toString().trim();
          final st = (ud['state'] ?? '').toString().trim();

          final authEmail =
          (user?.email ?? ud['email'] ?? '').toString();

          final authPhone =
          (user?.phoneNumber ?? ud['phone'] ?? '').toString();

          if (cid.isNotEmpty && cname.isNotEmpty) {
            await CampusLockService.recordDeletedAccountCampus(
              uid: userId,
              email: authEmail,
              phone: authPhone,
              campusId: cid,
              campus: cname,
              district: dist,
              state: st,
            );

            await _campusService.decrementStudentCountOnDelete(cid);
          }
        }
      } catch (_) {}

      // Step 1: Delete ads.
      final adsSnapshot = await firestore
          .collection('ads')
          .where('postedBy', isEqualTo: userId)
          .get();

      for (final doc in adsSnapshot.docs) {
        await doc.reference.delete();
      }

      // Step 2: Delete campus requests.
      final requestsSnapshot = await firestore
          .collection('campus_requests')
          .where('requestedBy', isEqualTo: userId)
          .get();

      for (final doc in requestsSnapshot.docs) {
        await doc.reference.delete();
      }

      // Step 3: Delete reports.
      try {
        final reportsSnapshot = await firestore
            .collection('reports')
            .where('userId', isEqualTo: userId)
            .get();

        for (final doc in reportsSnapshot.docs) {
          await doc.reference.delete();
        }
      } catch (_) {}

      // Step 4: Delete ad reports.
      try {
        final adReportsSnapshot = await firestore
            .collection('ad_reports')
            .where('reportedBy', isEqualTo: userId)
            .get();

        for (final doc in adReportsSnapshot.docs) {
          await doc.reference.delete();
        }
      } catch (_) {}

      // Step 5: Delete user document.
      await firestore.collection('users').doc(userId).delete();

      // Step 6: Delete Firebase Auth account.
      await FirebaseAuth.instance.currentUser?.delete();

      // Step 7: Sign out.
      await _authService.signOut();

      if (mounted) Navigator.of(context).pop();

    } on FirebaseAuthException catch (e) {
      if (mounted) Navigator.of(context).pop();

      if (e.code == 'requires-recent-login') {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'For security, please sign out and sign back in, '
                    'then try deleting your account again.',
              ),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 5),
            ),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error: ${e.message}'),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) Navigator.of(context).pop();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Delete failed: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    super.build(context);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Profile',
          style: TextStyle(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async => await _authService.signOut(),
            child: const Text(
              'Sign Out',
              style: TextStyle(color: Colors.red, fontSize: 14),
            ),
          ),
        ],
      ),
      body: ValueListenableBuilder<UserModel?>(
        valueListenable: _userService.currentUserNotifier,
        builder: (context, profile, _) {
          if (profile == null) {
            return const Center(
              child: CircularProgressIndicator(),
            );
          }

          _ensureCampusStream(profile.campusId);

          return StreamBuilder<CampusModel?>(
            stream: _campusStream,
            builder: (context, campusSnap) {
              final campusModel = campusSnap.data;

              return SingleChildScrollView(
                child: Column(
                  children: [
                    _buildProfileCard(profile, campusModel),
                    const SizedBox(height: 12),
                    _buildSettingsSection(profile, campusModel),
                    const SizedBox(height: 24),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  // ── Profile Card ──────────────────────────────────────────────────────
  Widget _buildProfileCard(
      UserModel profile, CampusModel? campus) {
    final photoUrl = profile.photoUrl.isNotEmpty
        ? profile.photoUrl
        : (user?.photoURL ?? '');

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              UserAvatarWithBadge(
                uid: profile.id,
                photoUrl: photoUrl,
                fallbackName: profile.name,
                radius: 44,
                localOverrideImage: _localPreviewPhoto != null
                    ? FileImage(_localPreviewPhoto!)
                    : null,
              ),
              if (_isUploadingPhoto)
                const Positioned.fill(
                  child: CircleAvatar(
                    radius: 44,
                    backgroundColor: Colors.black45,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  ),
                ),
              Positioned(
                bottom: 0,
                right: 0,
                child: GestureDetector(
                  onTap:
                  _isUploadingPhoto ? null : _updateProfilePhoto,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white,
                        width: 2,
                      ),
                    ),
                    child: const Icon(
                      Icons.camera_alt,
                      color: Colors.white,
                      size: 14,
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),

          if (_isEditing) ...[
            _textField(
              controller: _nameController,
              hint: 'Your Name',
              icon: Icons.person_outline,
            ),

            const SizedBox(height: 12),

            _dropdownField(
              hint: 'Select Programme',
              icon: Icons.school_outlined,
              value: _programOptions.contains(_selectedProgram)
                  ? _selectedProgram
                  : null,
              items: _programOptions,
              onChanged: (v) =>
                  setState(() => _selectedProgram = v),
            ),

            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _addCustomProgramDialog,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '+ Add Custom Programme',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.deepPurple,
                  ),
                ),
              ),
            ),

            const SizedBox(height: 12),

            _dropdownField(
              hint: 'Select Department',
              icon: Icons.category_outlined,
              value: _departmentOptions.contains(_selectedDepartment)
                  ? _selectedDepartment
                  : null,
              items: _departmentOptions,
              onChanged: (v) =>
                  setState(() => _selectedDepartment = v),
            ),

            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _addCustomDepartmentDialog,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '+ Add Custom Department',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.deepPurple,
                  ),
                ),
              ),
            ),

            const SizedBox(height: 12),

            _dropdownField(
              hint: 'Select Year',
              icon: Icons.calendar_today_outlined,
              value: _selectedYear,
              items: kYears,
              onChanged: (v) =>
                  setState(() => _selectedYear = v),
            ),

            const SizedBox(height: 12),

            _textField(
              controller: _divisionController,
              hint: 'Division / Section (e.g. A, B)',
              icon: Icons.groups_outlined,
            ),

            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () =>
                        setState(() => _isEditing = false),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text('Cancel'),
                  ),
                ),

                const SizedBox(width: 12),

                Expanded(
                  child: ElevatedButton(
                    onPressed: _isSaving ? null : _saveProfile,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: _isSaving
                        ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                        : const Text(
                      'Save',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ],
            ),
          ] else ...[
            // ── View Mode ─────────────────────────────────────────

            Text(
              profile.name,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),

            const SizedBox(height: 4),

            if (profile.email.isNotEmpty)
              Text(
                profile.email,
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade500,
                ),
              ),

            if (profile.phone.isNotEmpty)
              Text(
                profile.phone,
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey.shade500,
                ),
              ),

            const SizedBox(height: 12),

            if (!profile.isComplete)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.orange.shade200,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.warning_amber_outlined,
                      color: Colors.orange.shade700,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Complete your profile to post ads.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ],
                ),
              ),

            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (profile.campus.isNotEmpty)
                  _badge(
                    Icons.location_city_outlined,
                    profile.campus,
                  ),

                if (profile.program.isNotEmpty)
                  _badge(
                    Icons.school_outlined,
                    profile.program,
                  ),

                if (profile.department.isNotEmpty)
                  _badge(
                    Icons.category_outlined,
                    profile.department,
                  ),

                if (profile.year.isNotEmpty)
                  _badge(
                    Icons.calendar_today_outlined,
                    profile.year,
                  ),

                if (profile.division.isNotEmpty)
                  _badge(
                    Icons.groups_outlined,
                    'Div ${profile.division}',
                  ),
              ],
            ),

            if (profile.district.isNotEmpty ||
                profile.state.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                [profile.district, profile.state]
                    .where((s) => s.isNotEmpty)
                    .join(', '),
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey.shade400,
                ),
              ),
            ],

            const SizedBox(height: 16),

            // ── Edit Profile Button ───────────────────────────────
            OutlinedButton.icon(
              onPressed: () => _startEditing(profile),
              icon: const Icon(
                Icons.edit_outlined,
                size: 16,
                color: Colors.deepPurple,
              ),
              label: const Text(
                'Edit Profile',
                style: TextStyle(color: Colors.deepPurple),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(
                  color: Colors.deepPurple,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            // ── Unverified Campus Box (Moved Here) ────────────────
            if (campus != null && !campus.verified) ...[
              const SizedBox(height: 16),

              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.orange.shade200,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          color: Colors.orange.shade800,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Unverified Campus',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.orange.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 6),

                    Text(
                      'This campus stays in Unverified status until '
                          'an authorized student representative '
                          '(such as Students\' Union, Class Representative, '
                          'or Faculty) contacts us and receives '
                          'Campus Admin authorization.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: Colors.orange.shade900,
                      ),
                    ),

                    const SizedBox(height: 12),

                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () => AdminRequestSheet.show(
                          context,
                          profile: profile,
                          campusVerified: false,
                        ),
                        icon: const Icon(
                          Icons.admin_panel_settings_outlined,
                          size: 17,
                        ),
                        label: const Text(
                          'Apply for Admin Authorization',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orange.shade700,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  // ── Settings Section ──────────────────────────────────────────────────
  Widget _buildSettingsSection(
      UserModel profile, CampusModel? campus) {
    final isVerifiedCampus = campus?.verified ?? true;

    return Container(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── My Activity ─────────────────────────────────────────
          _sectionLabel('My Activity'),

          _tile(
            Icons.campaign_outlined,
            'My Board Posts',
            Colors.deepPurple,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const MyBoardPostsScreen(),
              ),
            ),
          ),

          _tile(
            Icons.sell_outlined,
            'My Ads',
            Colors.deepPurple,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const MyAdsScreen(),
              ),
            ),
          ),

          _tile(
            Icons.location_city_outlined,
            'My Campus',
            Colors.indigo,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => MyCampusScreen(profile: profile),
              ),
            ),
          ),

          if (profile.campusId.isNotEmpty) ...[
            _tile(
              Icons.group_add_outlined,
              'Invite to Campus',
              Colors.teal,
                  () => ShareService.shareCampusInvite(
                campusId: profile.campusId,
                campusName: profile.campus,
                district: profile.district,
                state: profile.state,
              ),
            ),

            _tile(
              Icons.admin_panel_settings_outlined,
              isVerifiedCampus
                  ? 'Campus Admin Authorization'
                  : 'Verify Campus & Get Admin Tag',
              Colors.deepPurple,
                  () => AdminRequestSheet.show(
                context,
                profile: profile,
                campusVerified: isVerifiedCampus,
              ),
            ),
          ],

          _tile(
            Icons.notifications_outlined,
            'Notification Preferences',
            Colors.amber.shade800,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => NotificationPreferencesScreen(
                  campusId: profile.campusId,
                ),
              ),
            ),
          ),

          // ── Support ─────────────────────────────────────────────
          _sectionLabel('Support'),

          _tile(
            Icons.flag_outlined,
            'Report a Problem',
            Colors.red,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const ReportProblemScreen(),
              ),
            ),
          ),

          _tile(
            Icons.star_outline_rounded,
            'Rate CampuSova',
            Colors.amber.shade700,
                () => RatingService.openPlayStoreReview(fromUserTap: true),
          ),

          _tile(
            Icons.mail_outline,
            'Contact Us',
            Colors.teal,
                () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const ContactUsScreen(),
              ),
            ),
          ),

          // ── Info ────────────────────────────────────────────────
          _sectionLabel('Info'),

          _tile(
            Icons.help_outline,
            'Help & FAQ',
            Colors.orange,
                () => UtilityService.openPage(
              context: context,
              documentId: 'help_faq',
              pageName: 'Help & FAQ',
            ),
          ),

          _tile(
            Icons.info_outline,
            'About CampuSova',
            Colors.deepPurple,
                () => UtilityService.openPage(
              context: context,
              documentId: 'about_us',
              pageName: 'About CampuSova',
            ),
          ),

          _tile(
            Icons.description_outlined,
            'Terms & Conditions',
            Colors.blueGrey,
                () => UtilityService.openPage(
              context: context,
              documentId: 'terms_conditions',
              pageName: 'Terms & Conditions',
            ),
          ),

          _tile(
            Icons.privacy_tip_outlined,
            'Privacy Policy',
            Colors.blueGrey,
                () => UtilityService.openPage(
              context: context,
              documentId: 'privacy_policy',
              pageName: 'Privacy Policy',
            ),
          ),

          _tile(
            Icons.health_and_safety_outlined,
            'Child Safety',
            Colors.blueGrey,
                () => UtilityService.openPage(
              context: context,
              documentId: 'child_safety',
              pageName: 'Child Safety',
            ),
          ),

          // ── Account ─────────────────────────────────────────────
          _sectionLabel('Account'),

          _tile(
            Icons.delete_forever_outlined,
            'Delete Account',
            Colors.red,
            _deleteAccount,
          ),

          const SizedBox(height: 8),
        ],
      ),
    );
  }

  // ── Section Label ─────────────────────────────────────────────────────
  Widget _sectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Colors.grey,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  // ── Settings Tile ─────────────────────────────────────────────────────
  Widget _tile(
      IconData icon,
      String title,
      Color color,
      VoidCallback onTap,
      ) {
    return ListTile(
      onTap: onTap,
      dense: true,
      leading: Container(
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, color: color, size: 18),
      ),
      title: Text(
        title,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
      trailing: const Icon(
        Icons.chevron_right,
        color: Colors.grey,
        size: 18,
      ),
    );
  }

  // ── Profile Badge ─────────────────────────────────────────────────────
  Widget _badge(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFFF0EDFF),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 13,
            color: Colors.deepPurple,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: Colors.deepPurple,
            ),
          ),
        ],
      ),
    );
  }

  // ── Shared Text Field ─────────────────────────────────────────────────
  Widget _textField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
  }) {
    return TextField(
      controller: controller,
      style: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        color: Colors.black87,
      ),
      decoration: _inputDecoration(
        hint: hint,
        icon: icon,
      ),
    );
  }

  // ── Shared Dropdown ───────────────────────────────────────────────────
  Widget _dropdownField({
    required String hint,
    required IconData icon,
    required String? value,
    required List<String> items,
    required void Function(String?) onChanged,
  }) {
    return DropdownButtonFormField<String>(
      isExpanded: true,
      value: value,
      style: const TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        color: Colors.black87,
      ),
      decoration: _inputDecoration(
        hint: hint,
        icon: icon,
      ),
      hint: Text(
        hint,
        style: const TextStyle(
          color: Color(0xFFAAAAAA),
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
      ),
      items: items
          .map(
            (i) => DropdownMenuItem(
          value: i,
          child: Text(
            i,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      )
          .toList(),
      onChanged: onChanged,
    );
  }
}