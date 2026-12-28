import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/admob_service.dart';
import '../services/confession_service.dart';
import '../services/groq_service.dart';

// Shared background across all composer tabs
const Color _kScreenBg = Color(0xFFF5F5F5);
const Color _kInk = Color(0xFF2D1B69);

const LinearGradient _kBrandGradient = LinearGradient(
  colors: [Color(0xFF8E2DE2), Color(0xFFE0409A)],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

// ── What can be posted ────────────────────────────────────────────────────────
class _Topic {
  final IconData icon;
  final String label;
  const _Topic(this.icon, this.label);
}

const List<_Topic> _kTopics = [
  _Topic(Icons.help_outline_rounded, 'Questions for Everyone'),
  _Topic(Icons.lightbulb_outline_rounded, 'Random Thoughts'),
  _Topic(Icons.sentiment_dissatisfied_outlined, 'Regrets & Mistakes'),
  _Topic(Icons.school_outlined, 'College Life Experiences'),
  _Topic(Icons.favorite_border_rounded, 'Crush & Love'),
  _Topic(Icons.lock_outline_rounded, 'Secret Confessions'),
  _Topic(Icons.menu_book_outlined, 'Academic Pressure'),
  _Topic(Icons.class_outlined, 'Professor & Classroom Experiences'),
  _Topic(Icons.tips_and_updates_outlined, 'Life Advice & Lessons'),
  _Topic(Icons.flag_outlined, 'Red Flags & Green Flags'),
  _Topic(Icons.more_horiz_rounded, 'And much more…'),
];

const List<Color> _kTopicColors = [
  Color(0xFF6A1B9A),
  Color(0xFF0277BD),
  Color(0xFF00796B),
  Color(0xFFD81B60),
  Color(0xFFE65100),
  Color(0xFF4527A0),
  Color(0xFF2E7D32),
  Color(0xFFC2185B),
];

// ── What must NOT be posted ───────────────────────────────────────────────────
const List<String> _kDontRules = [
  'Hate speech, bullying, or harassment of any kind',
  'Sexual, explicit, or sexually harassing content',
  'Threats, violence, or anything that encourages harm',
  'Names, phone numbers, or details that identify someone',
  'Spam, advertisements, or repeated junk',
];

class CreateConfessionScreen extends StatefulWidget {
  final String campusId;
  final String campusName;
  final VoidCallback? onBack;
  final VoidCallback? onPosted;

  const CreateConfessionScreen({
    super.key,
    required this.campusId,
    required this.campusName,
    this.onBack,
    this.onPosted,
  });

  static const int maxChars = 350;

  @override
  State<CreateConfessionScreen> createState() =>
      _CreateConfessionScreenState();
}

class _CreateConfessionScreenState extends State<CreateConfessionScreen> {
  final _ctrl = TextEditingController();
  final _service = ConfessionService();
  final _groq = GroqService();

  bool _submitting = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<bool> _ensureTermsAccepted(String uid) async {
    final accepted = await _service.hasAcceptedTerms(uid);
    if (accepted || !mounted) return accepted;

    final agreed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        title: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: _kBrandGradient,
              ),
              child: const Icon(
                Icons.visibility_off_rounded,
                color: Colors.white,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Anonymous Confessions Terms',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: _kInk,
                ),
              ),
            ),
          ],
        ),
        content: const SingleChildScrollView(
          child: Text(
            'By posting on CampuSova Campus Confessions, you agree to:\n\n'
                '1. Keep confessions anonymous — do not reveal or target private identities.\n'
                '2. No hate speech, harassment, sexual harassment, threats, or spam.\n'
                '3. Respect your campus community guidelines.\n\n'
                'Confessions are reviewed before they are posted.',
            style: TextStyle(fontSize: 13.5, height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.grey),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('I Agree'),
          ),
        ],
      ),
    ) ??
        false;

    if (agreed) {
      await _service.acceptTerms(uid);
    }

    return agreed;
  }

  Future<void> _submit() async {
    final text = _ctrl.text.trim();

    if (text.length < 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please write a longer confession.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final termsOk = await _ensureTermsAccepted(user.uid);
    if (!termsOk || !mounted) return;

    setState(() => _submitting = true);

    try {
      final moderation = await _groq.moderateConfession(text);

      if (!mounted) return;

      if (!moderation.isPostable) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: const Row(
              children: [
                Icon(Icons.shield_outlined, color: Colors.red),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Confession Not Posted',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: _kInk,
                    ),
                  ),
                ),
              ],
            ),
            content: Text(
              '${moderation.rejectionReason}\n\n'
                  'Please edit your message to follow campus community guidelines.',
              style: const TextStyle(
                fontSize: 14,
                height: 1.45,
              ),
            ),
            actions: [
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Edit'),
              ),
            ],
          ),
        );

        return;
      }

      await _service.postConfession(
        campusId: widget.campusId,
        uid: user.uid,
        text: text,
        translatedText: moderation.englishTranslation,
        language: moderation.language,
      );

      if (!mounted) return;

      await AdMobService().showPostSuccessWithInterstitial(
        context,
        title: 'Confession Posted!',
        message: 'Your anonymous confession is now live on campus.',
      );
      if (!mounted) return;
      if (widget.onPosted != null) {
        widget.onPosted!.call();
      } else {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not post confession: $e'),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        backgroundColor: _kScreenBg,
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black87,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          systemOverlayStyle: SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: Colors.transparent,
          ),
          iconTheme: const IconThemeData(color: Colors.black87),
          leading: widget.onBack != null
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: widget.onBack,
                )
              : null,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Post Anonymous',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
              if (widget.campusName.isNotEmpty)
                Text(
                  widget.campusName,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.black54,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildAnonymityBanner(),
              const SizedBox(height: 12),

              // Confession input
              _buildInputCard(),
              const SizedBox(height: 14),

              // Post button immediately after text input
              _buildSubmitButton(),
              const SizedBox(height: 14),

              // Topic suggestions (compact area)
              _buildTopicsSection(),
              const SizedBox(height: 14),

              // Community guidelines
              _buildRulesNotice(),
            ],
          ),
        ),
      ),
    );
  }

  // ── Anonymity banner ───────────────────────────────────────────────────────
  Widget _buildAnonymityBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.deepPurple.withOpacity(0.12),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: _kBrandGradient,
            ),
            child: const Icon(
              Icons.visibility_off_rounded,
              color: Colors.white,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Anonymous Posting',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: _kInk,
                  ),
                ),
                Text(
                  'No one can see who posted this confession',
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
  }

  // ── Colourful input card ───────────────────────────────────────────────────
  Widget _buildInputCard() {
    return Container(
      decoration: BoxDecoration(
        gradient: _kBrandGradient,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFE0409A).withOpacity(0.30),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          children: [
            const Positioned(
              top: -44,
              right: -34,
              child: _Bubble(size: 160, opacity: 0.13),
            ),
            const Positioned(
              bottom: -64,
              left: -44,
              child: _Bubble(size: 190, opacity: 0.10),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withOpacity(0.35),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.person_outline_rounded,
                          size: 15,
                          color: Colors.white,
                        ),
                        SizedBox(width: 5),
                        Text(
                          'Anonymous',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _ctrl,
                    maxLines: 6,
                    minLines: 4,
                    maxLength: CreateConfessionScreen.maxChars,
                    cursorColor: Colors.white,
                    style: const TextStyle(
                      fontSize: 19,
                      color: Colors.white,
                      height: 1.5,
                      letterSpacing: 0.2,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Share your anonymous campus confession…',
                      hintStyle: TextStyle(
                        color: Colors.white.withOpacity(0.7),
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                      ),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      counterStyle: TextStyle(
                        color: Colors.white.withOpacity(0.85),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── What can you post? ─────────────────────────────────────────────────────
  Widget _buildTopicsSection() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.interests_rounded,
                size: 17,
                color: Colors.deepPurple,
              ),
              const SizedBox(width: 6),
              const Text(
                'What can you post?',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: _kInk,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '• Ideas to start',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Colors.grey.shade600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (int i = 0; i < _kTopics.length; i++)
                _TopicChip(
                  topic: _kTopics[i],
                  color: _kTopicColors[i % _kTopicColors.length],
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Community guidelines ───────────────────────────────────────────────────
  Widget _buildRulesNotice() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF1F2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.red.withOpacity(0.22),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.block_rounded,
                size: 20,
                color: Colors.red.shade600,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Please don't post offensive content",
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.red.shade700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Keep it respectful. The following is strictly not allowed:',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: Colors.grey.shade800,
            ),
          ),
          const SizedBox(height: 10),
          for (final rule in _kDontRules)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: Colors.red.shade600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      rule,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 3),
          Text(
            'Anyone can report a post, and admins can remove it at any time.',
            style: TextStyle(
              fontSize: 12,
              height: 1.4,
              color: Colors.grey.shade700,
            ),
          ),
        ],
      ),
    );
  }

  // ── Post button ────────────────────────────────────────────────────────────
  Widget _buildSubmitButton() {
    return Opacity(
      opacity: _submitting ? 0.75 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: _kBrandGradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFE0409A).withOpacity(0.30),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: SizedBox(
          width: double.infinity,
          height: 54,
          child: ElevatedButton.icon(
            onPressed: _submitting ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white,
              shadowColor: Colors.transparent,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            icon: _submitting
                ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                color: Colors.white,
                strokeWidth: 2.4,
              ),
            )
                : const Icon(Icons.send_rounded),
            label: Text(
              _submitting ? 'Posting…' : 'Post Anonymously',
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Topic chip ────────────────────────────────────────────────────────────────
class _TopicChip extends StatelessWidget {
  final _Topic topic;
  final Color color;

  const _TopicChip({
    required this.topic,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 9,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: color.withOpacity(0.28),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(topic.icon, size: 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              topic.label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Decorative translucent circle ─────────────────────────────────────────────
class _Bubble extends StatelessWidget {
  final double size;
  final double opacity;

  const _Bubble({
    required this.size,
    required this.opacity,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withOpacity(opacity),
      ),
    );
  }
}