import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/ad_service.dart';
import '../services/admob_service.dart';
import '../services/user_service.dart';
import '../models/ad_model.dart';
import '../models/user_model.dart';
import '../widgets/user_avatar_with_badge.dart';
import 'main_screen.dart';

InputDecoration _fieldDecoration({
  required String hint,
  required IconData icon,
  String? helperText,
}) {
  return InputDecoration(
    hintText: hint,
    hintStyle: const TextStyle(
        color: Color(0xFFAAAAAA),
        fontSize: 14,
        fontWeight: FontWeight.w400),
    helperText: helperText,
    helperStyle: TextStyle(
        fontSize: 11,
        color: Colors.grey.shade500,
        fontStyle: FontStyle.italic),
    prefixIcon: Icon(icon, color: Colors.deepPurple, size: 20),
    filled: true,
    fillColor: Colors.white,
    contentPadding:
    const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200)),
    enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200)),
    focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide:
        const BorderSide(color: Colors.deepPurple, width: 1.5)),
    errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Colors.red, width: 1.5)),
    floatingLabelBehavior: FloatingLabelBehavior.never,
  );
}

class PostAdScreen extends StatefulWidget {
  final AdModel? editAd;
  final VoidCallback? onBack;
  const PostAdScreen({super.key, this.editAd, this.onBack});

  @override
  State<PostAdScreen> createState() => _PostAdScreenState();
}

class _PostAdScreenState extends State<PostAdScreen> {
  final _formKey = GlobalKey<FormState>();
  final AdService _adService = AdService();
  final ImagePicker _picker = ImagePicker();

  final _titleController = TextEditingController();
  final _descController = TextEditingController();
  final _priceController = TextEditingController();
  final _contactController = TextEditingController();

  List<File> _newImageFiles = [];
  List<String> _existingImageUrls = [];
  bool _isPosting = false;

  // Ad type: 'sell' | 'donate' | 'wanted'
  String _adType = 'sell';
  // Sub-type for sell & wanted: 'product' | 'service'
  String _adSubType = 'product';

  bool get _isEditMode => widget.editAd != null;
  int get _totalImages =>
      _existingImageUrls.length + _newImageFiles.length;

  @override
  void initState() {
    super.initState();
    if (_isEditMode) {
      final ad = widget.editAd!;
      _titleController.text = ad.title;
      _descController.text = ad.description;
      _priceController.text = ad.price > 0 ? ad.price.toStringAsFixed(0) : '';
      _contactController.text = ad.contactNumber;
      _existingImageUrls = List.from(ad.images);
      _adType = ad.adType;
      _adSubType = ad.adSubType.isNotEmpty ? ad.adSubType : 'product';
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descController.dispose();
    _priceController.dispose();
    _contactController.dispose();
    super.dispose();
  }

  // ── No permission request needed — Photo Picker handles it ───────
  Future<void> _pickImage() async {
    if (_totalImages >= 3) return;

    final XFile? picked = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 75,
      // ── This tells image_picker to use Photo Picker on Android 13+ ──
    );

    if (picked != null) {
      setState(() => _newImageFiles.add(File(picked.path)));
    }
  }

  Future<void> _submitAd(UserModel profile) async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isPosting = true);

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) throw Exception('Not logged in');

      final effectiveSubType = _adType == 'donate' ? '' : _adSubType;
      if (_isEditMode) {
        await _adService.editAd(
          adId: widget.editAd!.id,
          title: _titleController.text,
          description: _descController.text,
          price: _adType == 'donate'
              ? 0
              : (double.tryParse(_priceController.text.trim()) ?? 0),
          contactNumber: _contactController.text,
          newImageFiles: _newImageFiles,
          existingImageUrls: _existingImageUrls,
          userId: user.uid,
          adType: _adType,
          adSubType: effectiveSubType,
        );
      } else {
        await _adService.postAd(
          title: _titleController.text,
          description: _descController.text,
          price: _adType == 'donate'
              ? 0
              : (double.tryParse(_priceController.text.trim()) ?? 0),
          contactNumber: _contactController.text,
          imageFiles: _newImageFiles,
          campusId: profile.campusId,
          campusName: profile.campus,
          userId: user.uid,
          userName: profile.name,
          postedByPhotoUrl: profile.photoUrl,
          program: profile.program,
          department: profile.department,
          year: profile.year,
          adType: _adType,
          adSubType: effectiveSubType,
        );
      }

      if (mounted) {
        if (!_isEditMode) {
          _formKey.currentState!.reset();
          setState(() {
            _newImageFiles = [];
            _existingImageUrls = [];
            _titleController.clear();
            _descController.clear();
            _priceController.clear();
            _contactController.clear();
          });
          await AdMobService().showPostSuccessWithInterstitial(
            context,
            title: 'Ad Posted Successfully!',
            message: 'Your listing is now live on Campus Mart.',
          );
          if (!mounted) return;
          // Switch to Mart tab after posting & interstitial closes
          MainScreen.tabNotifier.value = MainScreen.tabMart;
        } else {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('✅ Ad updated successfully!'),
            backgroundColor: Colors.green,
          ));
          Navigator.of(context).pop();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.toString()),
            backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        leading: widget.onBack != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: widget.onBack,
              )
            : null,
        title: Text(
          _isEditMode ? 'Edit Ad' : 'Post an Ad',
          style: const TextStyle(
              color: Colors.black87, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.black87),
      ),

      // ── Uses shared UserService cache instead of opening a duplicate stream ─
      body: ListenableBuilder(
        listenable: Listenable.merge([
          UserService().hasResolvedInitialSnapshot,
          UserService().currentUserNotifier,
        ]),
        builder: (context, _) {
          // Loading
          if (user != null &&
              !UserService().hasResolvedInitialSnapshot.value &&
              UserService().currentUser == null) {
            return const Center(child: CircularProgressIndicator());
          }

          final UserModel? profile =
              user == null ? null : UserService().currentUser;

          // Profile incomplete check from live data
          final profileIncomplete =
              profile == null || !profile.isComplete;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [

                  // ── Profile incomplete banner ──────────────────────
                  if (profileIncomplete) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border:
                        Border.all(color: Colors.orange.shade200),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Icon(Icons.warning_amber_outlined,
                                  color: Colors.orange.shade700,
                                  size: 22),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Complete your profile to post ads.',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.orange.shade900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 44,
                            child: ElevatedButton.icon(
                              onPressed: () {
                                // Switch to Profile tab instantly
                                MainScreen.tabNotifier.value = 4;
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                Colors.orange.shade700,
                                shape: RoundedRectangleBorder(
                                    borderRadius:
                                    BorderRadius.circular(10)),
                              ),
                              icon: const Icon(Icons.person_outline,
                                  color: Colors.white, size: 18),
                              label: const Text(
                                'Go to Profile',
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],

                  // ── Ad form (locked if profile incomplete) ─────────
                  Opacity(
                    opacity: profileIncomplete ? 0.35 : 1.0,
                    child: AbsorbPointer(
                      absorbing: profileIncomplete,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (profile != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                    color:
                                        Colors.deepPurple.withOpacity(0.12)),
                              ),
                              child: Row(
                                children: [
                                  UserAvatarWithBadge(
                                    uid: profile.id,
                                    photoUrl: profile.photoUrl,
                                    fallbackName: profile.name,
                                    radius: 20,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Posting as ${profile.name}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color: Colors.black87,
                                          ),
                                        ),
                                        if (profile.department.isNotEmpty)
                                          Text(
                                            [
                                              profile.program,
                                              profile.department,
                                              profile.year,
                                            ]
                                                .where((s) => s.isNotEmpty)
                                                .join(' • '),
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
                            ),
                            const SizedBox(height: 16),
                          ],
                          _buildAdTypeSelector(),
                          const SizedBox(height: 20),
                          _buildImageSection(),
                          const SizedBox(height: 24),
                          _formField(
                            controller: _titleController,
                            hint: 'Title (Optional — e.g. Physics Textbook)',
                            icon: Icons.title,
                          ),
                          _formField(
                            controller: _descController,
                            hint: _adType == 'wanted'
                                ? 'What are you looking for? (Optional)'
                                : 'Describe the item or service... (Optional)',
                            icon: Icons.description_outlined,
                            maxLines: 4,
                          ),
                          if (_adType != 'donate')
                            _formField(
                              controller: _priceController,
                              hint: _adType == 'wanted'
                                  ? 'Budget / Offer Price (₹) *'
                                  : 'Price (₹) *',
                              icon: Icons.currency_rupee,
                              keyboardType: TextInputType.number,
                              validator: (v) {
                                if (v == null || v.trim().isEmpty) {
                                  return 'Price is required';
                                }
                                if (double.tryParse(v.trim()) == null) {
                                  return 'Enter valid price';
                                }
                                return null;
                              },
                            ),
                          _formField(
                            controller: _contactController,
                            hint: 'WhatsApp / Contact Number *',
                            icon: Icons.phone_outlined,
                            keyboardType: TextInputType.phone,
                            helperText:
                            'Required — used by campus members to contact you.',
                            validator: (v) {
                              if (v == null || v.trim().isEmpty)
                                return 'Contact number is required';
                              if (v.trim().length < 10)
                                return 'Enter valid number';
                              return null;
                            },
                          ),
                          const SizedBox(height: 24),
                          SizedBox(
                            width: double.infinity,
                            height: 54,
                            child: ElevatedButton(
                              onPressed: _isPosting
                                  ? null
                                  : () => _submitAd(profile!),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.deepPurple,
                                shape: RoundedRectangleBorder(
                                    borderRadius:
                                    BorderRadius.circular(14)),
                              ),
                              child: _isPosting
                                  ? const SizedBox(
                                  height: 22,
                                  width: 22,
                                  child: CircularProgressIndicator(
                                      color: Colors.white,
                                      strokeWidth: 2.5))
                                  : Text(
                                  _isEditMode
                                      ? 'Update Ad'
                                      : 'Post Ad',
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white)),
                            ),
                          ),
                          const SizedBox(height: 30),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildAdTypeSelector() {
    final types = [
      ('sell', 'Sell', Icons.sell_outlined, Colors.deepPurple),
      ('donate', 'Donate', Icons.volunteer_activism_outlined, Colors.green),
      ('wanted', 'Wanted', Icons.search, Colors.orange),
    ];
    final activeColor = _adType == 'donate'
        ? Colors.green
        : _adType == 'wanted'
            ? Colors.orange
            : Colors.deepPurple;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Post Type',
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Row(
            children: types.asMap().entries.map((entry) {
              final idx = entry.key;
              final t = entry.value;
              final isSelected = _adType == t.$1;
              return Expanded(
                child: GestureDetector(
                  onTap: () => setState(() => _adType = t.$1),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    margin: EdgeInsets.only(right: idx < types.length - 1 ? 8 : 0),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: isSelected ? t.$4 : const Color(0xFFF7F7FA),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected ? t.$4 : Colors.grey.shade300,
                        width: isSelected ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      children: [
                        Icon(t.$3,
                            size: 20,
                            color: isSelected ? Colors.white : t.$4),
                        const SizedBox(height: 4),
                        Text(
                          t.$2,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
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
          if (_adType == 'sell' || _adType == 'wanted') ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _subTypeChip(
                    value: 'product',
                    label: 'Product',
                    icon: Icons.inventory_2_outlined,
                    activeColor: activeColor,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _subTypeChip(
                    value: 'service',
                    label: 'Service',
                    icon: Icons.handyman_outlined,
                    activeColor: activeColor,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _subTypeChip({
    required String value,
    required String label,
    required IconData icon,
    required Color activeColor,
  }) {
    final selected = _adSubType == value;
    return GestureDetector(
      onTap: () => setState(() => _adSubType = value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? activeColor.withOpacity(0.12) : const Color(0xFFF7F7FA),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? activeColor : Colors.grey.shade300,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: selected ? activeColor : Colors.grey.shade600),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? activeColor : Colors.black87,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageSection() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Text('Photos',
                style: TextStyle(
                    fontSize: 13.5, fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            Text('(Optional · $_totalImages/3)',
                style: TextStyle(
                    fontSize: 12.5, color: Colors.grey.shade500)),
          ]),
          const SizedBox(height: 10),
          SizedBox(
            height: 104,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                ..._existingImageUrls.asMap().entries.map((e) =>
                    _imageTile(
                        child:
                        Image.network(e.value, fit: BoxFit.cover),
                        onRemove: () => setState(() =>
                            _existingImageUrls.removeAt(e.key)))),
                ..._newImageFiles.asMap().entries.map((e) => _imageTile(
                    child: Image.file(e.value, fit: BoxFit.cover),
                    onRemove: () =>
                        setState(() => _newImageFiles.removeAt(e.key)))),
                if (_totalImages < 3) _addPhotoButton(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _imageTile(
      {required Widget child, required VoidCallback onRemove}) {
    return Container(
      width: 100,
      height: 100,
      margin: const EdgeInsets.only(right: 10),
      child: Stack(children: [
        ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(width: 100, height: 100, child: child)),
        Positioned(
            top: 4,
            right: 4,
            child: GestureDetector(
                onTap: onRemove,
                child: Container(
                    decoration: const BoxDecoration(
                        color: Colors.red, shape: BoxShape.circle),
                    padding: const EdgeInsets.all(4),
                    child: const Icon(Icons.close,
                        size: 14, color: Colors.white)))),
      ]),
    );
  }

  Widget _addPhotoButton() {
    return GestureDetector(
      onTap: _pickImage,
      child: Container(
        width: 100,
        height: 100,
        margin: const EdgeInsets.only(right: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF0EDFF),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: Colors.deepPurple.withOpacity(0.3)),
        ),
        child: const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_a_photo_outlined,
                  color: Colors.deepPurple, size: 28),
              SizedBox(height: 6),
              Text('Add Photo',
                  style: TextStyle(
                      fontSize: 11, color: Colors.deepPurple)),
            ]),
      ),
    );
  }

  Widget _formField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    int maxLines = 1,
    TextInputType keyboardType = TextInputType.text,
    String? helperText,
    String? Function(String?)? validator,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        maxLines: maxLines,
        keyboardType: keyboardType,
        validator: validator,
        style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w400,
            color: Colors.black87),
        decoration:
        _fieldDecoration(hint: hint, icon: icon, helperText: helperText),
      ),
    );
  }
}