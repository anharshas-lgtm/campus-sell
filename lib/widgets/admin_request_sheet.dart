import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/user_model.dart';
import '../services/campus_service.dart';

/// Shared bottom sheet for Students' Union / Campus Representatives / Faculty to
/// request Admin Authorization (which also verifies newly created campuses).
class AdminRequestSheet extends StatefulWidget {
  final UserModel profile;
  final bool campusVerified;

  const AdminRequestSheet({
    super.key,
    required this.profile,
    required this.campusVerified,
  });

  static Future<void> show(
    BuildContext context, {
    required UserModel profile,
    required bool campusVerified,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => AdminRequestSheet(
        profile: profile,
        campusVerified: campusVerified,
      ),
    );
  }

  @override
  State<AdminRequestSheet> createState() => _AdminRequestSheetState();
}

class _AdminRequestSheetState extends State<AdminRequestSheet> {
  final _formKey = GlobalKey<FormState>();
  final _campusService = CampusService();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _deptCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _emailCtrl;
  final TextEditingController _notesCtrl = TextEditingController();

  String _selectedRole = "Students' Union";
  bool _submitting = false;

  static const _roles = [
    "Students' Union",
    'Class Representative (CR)',
    'Club / Association Lead',
    'Faculty / Staff',
    'Other Authorized Rep',
  ];

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.profile.name);
    _deptCtrl = TextEditingController(text: widget.profile.department);
    _phoneCtrl = TextEditingController(text: widget.profile.phone);
    _emailCtrl = TextEditingController(text: widget.profile.email);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _deptCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);
    try {
      await _campusService.submitAdminRequest(
        uid: widget.profile.id,
        campusId: widget.profile.campusId,
        campusName: widget.profile.campus,
        applicantName: _nameCtrl.text,
        requestedRole: _selectedRole,
        department: _deptCtrl.text,
        phone: _phoneCtrl.text,
        email: _emailCtrl.text,
        notes: _notesCtrl.text,
      );
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Admin authorization request submitted! We will verify and grant access shortly.',
          ),
          backgroundColor: Colors.green,
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not submit request: $e'),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _contactViaWhatsApp() async {
    final msg = Uri.encodeComponent(
      'Hi CampuSova Team, I would like admin authorization for "${widget.profile.campus}" '
      '(Campus ID: ${widget.profile.campusId}).\n'
      'Name: ${_nameCtrl.text.trim()}\n'
      'Role: $_selectedRole\n'
      'UID: ${widget.profile.id}',
    );
    final uri = Uri.parse('https://wa.me/918157993096?text=$msg');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  InputDecoration _deco(String label, String hint, IconData icon) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(icon, size: 19, color: Colors.deepPurple),
      filled: true,
      fillColor: const Color(0xFFF5F4FA),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.deepPurple, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        left: 20,
        right: 20,
        top: 20,
      ),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Admin Authorization & Campus Verification',
                      style:
                          TextStyle(fontSize: 17.5, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, color: Colors.grey),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: widget.campusVerified
                      ? const Color(0xFFF3F0FF)
                      : Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: widget.campusVerified
                        ? Colors.deepPurple.withOpacity(0.2)
                        : Colors.orange.shade200,
                  ),
                ),
                child: Text(
                  widget.campusVerified
                      ? 'Apply here if you are from the Students\' Union, a Class Representative, or Faculty to get an official role badge & Campus Board moderation access.'
                      : 'New campuses carry an Unverified tag until an authorized student representative (such as Students\' Union) contacts us and gets verified as campus admin.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: widget.campusVerified
                        ? Colors.deepPurple.shade900
                        : Colors.orange.shade900,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                value: _selectedRole,
                decoration:
                    _deco('Role / Designation', 'Select role', Icons.badge_outlined),
                items: _roles
                    .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _selectedRole = v);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _nameCtrl,
                decoration:
                    _deco('Full Name *', 'Your name', Icons.person_outline),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? 'Name is required' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _deptCtrl,
                decoration:
                    _deco('Department', 'e.g. Computer Science', Icons.category_outlined),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: _deco(
                    'Contact Phone / WhatsApp *',
                    '10-digit phone number',
                    Icons.phone_outlined),
                validator: (v) {
                  final clean = v?.trim() ?? '';
                  if (clean.isEmpty) return 'Phone number is required';
                  if (clean.length < 10) return 'Enter a valid phone number';
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration:
                    _deco('Email', 'Your email address', Icons.email_outlined),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesCtrl,
                maxLines: 2,
                decoration: _deco(
                  'Verification Details',
                  'Position, college ID note or official link (optional)',
                  Icons.verified_user_outlined,
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _submitting ? null : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepPurple,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded, size: 18),
                  label: Text(
                    _submitting
                        ? 'Submitting Request…'
                        : 'Request Admin Authorization',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _contactViaWhatsApp,
                  icon: const Icon(Icons.chat_outlined,
                      size: 18, color: Color(0xFF1E8E3E)),
                  label: const Text(
                    'Contact Support Directly on WhatsApp',
                    style: TextStyle(color: Color(0xFF1E8E3E)),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFF1E8E3E)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
