import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../config/groq_config.dart';
import '../constants/board_constants.dart';
import '../models/board_post_model.dart';

/// Calls the Groq LLM to extract structured data from raw post text.
/// Returns a valid [GroqResult] always — never throws to caller.
/// On any failure (timeout, parse error, empty key), returns a fallback
/// with [GroqResult.fallbackReason] populated.
class GroqService {
  static const _endpoint =
      'https://api.groq.com/openai/v1/chat/completions';

  static const _systemPrompt = '''
You are a smart information extractor for a college campus notice board app.
Analyse this and return ONLY a valid JSON object. No markdown, no explanation.
Return null for any field not found in the text.

REQUIRED JSON SCHEMA:
{
  "title": "string — required, 5-10 words, capture the main subject",
  "category": "one of: general|announcements|academics|events|placements|administration|research|sports|culturals|exams|lost_found — required",
  "urgencyLevel": "low|medium|high|critical",
  "eventDate": "ISO8601 date string (YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS) or null",
  "eventTime": "event start time e.g. '10:30 AM' or '14:30' or null",
  "deadline": "ISO8601 date string (YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS) if today,tomorrow converted to respective dates in this format or null",
  "deadlineTime": "deadline time e.g. '5:00 PM' or null",
  "venue": "plain location string or null",
  "summary": "2-3 sentence summary or null",
  "details": "Detailed points formatted line-by-line with '\\n' and bullet prefix ('• '), each sentence or point on its own line, or null",
  "contactName": "person name presesnt in sentance or null",
  "contactPhone": "phone number present in sentance(only one) string or null",
  "contactEmail": "email address or null",
  "links": [{"url": "string", "label": "what is the url for or null"}],
  "tables": [
    {
      "title": "optional table heading or null",
      "headers": ["Column 1", "Column 2"],
      "rows": [["Row 1 Value 1", "Row 1 Value 2"]]
    }
  ]
}

Rule for "details": Break multi-point or multi-sentence details into separate lines separated by "\n", starting each distinct point/sentence with "• " (bullet points) rather than one clustered paragraph.
Rule for "tables": when the data can be represented better by table''';

  Future<http.Response> _sendRequest({
    required String rawText,
    required bool useJsonMode,
  }) async {
    final payload = <String, dynamic>{
      'model': kGroqModel,
      'temperature': 0.2,
      'max_tokens': 2048,
      'reasoning_effort': 'low',
      'messages': [
        {'role': 'system', 'content': _systemPrompt},
        {
          'role': 'user',
          'content': 'POST TEXT:\n"""\n$rawText\n"""',
        },
      ],
    };
    if (useJsonMode) {
      payload['reasoning_format'] = 'parsed';
      payload['response_format'] = {'type': 'json_object'};
    }

    final client = http.Client();
    try {
      return await client
          .post(
            Uri.parse(_endpoint),
            headers: {
              'Authorization': 'Bearer ${GroqConfig.apiKey}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: kGroqTimeout));
    } finally {
      client.close();
    }
  }

  Future<GroqResult> analysePost({
    required String rawText,
    String? userCategory,
  }) async {
    if (!GroqConfig.isConfigured) {
      if (kDebugMode) debugPrint('⚠️ Groq key not set — using fallback');
      return GroqResult.fallback(
        rawText,
        userCategory,
        reason: 'Groq API key is empty in Remote Config',
      );
    }

    try {
      var response = await _sendRequest(rawText: rawText, useJsonMode: true);

      // Retry without JSON/reasoning params if the model rejects them
      if (response.statusCode == 400 &&
          (response.body.toLowerCase().contains('response_format') ||
              response.body.toLowerCase().contains('reasoning_format'))) {
        response = await _sendRequest(rawText: rawText, useJsonMode: false);
      }

      if (response.statusCode != 200) {
        if (kDebugMode) {
          debugPrint('⚠️ Groq HTTP ${response.statusCode}: ${response.body}');
        }
        String errDetail = 'HTTP ${response.statusCode}';
        try {
          final errJson = jsonDecode(response.body) as Map<String, dynamic>;
          final msg = errJson['error']?['message'] as String?;
          if (msg != null && msg.isNotEmpty) errDetail = msg;
        } catch (_) {}
        return GroqResult.fallback(
          rawText,
          userCategory,
          reason: errDetail,
        );
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final content =
          body['choices']?[0]?['message']?['content'] as String?;
      if (content == null || content.trim().isEmpty) {
        return GroqResult.fallback(
          rawText,
          userCategory,
          reason: 'Empty response from model',
        );
      }

      // Strip markdown fences and isolate the outermost JSON object
      var cleaned = content
          .replaceAll(RegExp(r'^```json\s*', multiLine: true), '')
          .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
          .trim();

      final start = cleaned.indexOf('{');
      final end = cleaned.lastIndexOf('}');
      if (start != -1 && end > start) {
        cleaned = cleaned.substring(start, end + 1);
      }

      final decoded = jsonDecode(cleaned);
      if (decoded is! Map<String, dynamic>) {
        return GroqResult.fallback(
          rawText,
          userCategory,
          reason: 'Model output was not a JSON object',
        );
      }

      return GroqResult.fromJson(decoded, rawText, userCategory);
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ Groq error: $e');
      return GroqResult.fallback(
        rawText,
        userCategory,
        reason: e.toString(),
      );
    }
  }

  // ── Confession moderation ─────────────────────────────────────────────────
  /// Returns a [ConfessionModerationResult] by asking the LLM to flag
  /// offensive/harmful content and optionally translate the text.
  /// Never throws — on error returns a permissive result so posting is not
  /// accidentally blocked by a network hiccup.
  Future<ConfessionModerationResult> moderateConfession(String text) async {
    const prompt = '''
You are a content moderation assistant for a college campus anonymous confession app.
Analyse the following confession text and return ONLY valid JSON (no markdown).

REQUIRED JSON SCHEMA:
{
  "english_translation": null,
  "is_offensive": false,
  "is_sexual_harassment": false,
  "contains_threats": false,
  "is_spam": false,
  "postable": true,
  "language": "en"
}

Rules:
- Set is_offensive=true for extreme hate speech, slurs, or deeply offensive content.
- Set is_sexual_harassment=true for explicit sexual harassment.
- Set contains_threats=true for direct threats of physical harm.
- Set is_spam=true for pure advertising or repeated gibberish.
- Set postable=false if any of the above flags are true or the confession violates campus community safety; otherwise true.
- If the text is NOT in English, set "language" to the detected ISO 639-1 code and provide an English translation in "english_translation". Otherwise set "english_translation" to null.
''';

    try {
      final payload = <String, dynamic>{
        'model': kGroqModel,
        'temperature': 0.1,
        'max_tokens': 512,
        'reasoning_effort': 'low',
        'response_format': {'type': 'json_object'},
        'messages': [
          {'role': 'system', 'content': prompt},
          {'role': 'user', 'content': 'CONFESSION TEXT:\n"""\n$text\n"""'},
        ],
      };

      final client = http.Client();
      try {
        final response = await client
            .post(
              Uri.parse(_endpoint),
              headers: {
                'Authorization': 'Bearer ${GroqConfig.apiKey}',
                'Content-Type': 'application/json',
              },
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 20));

        if (response.statusCode == 200) {
          final body = jsonDecode(response.body) as Map<String, dynamic>;
          final content = (body['choices'] as List?)
                  ?.firstOrNull?['message']?['content']
                  ?.toString() ??
              '{}';
          final j = jsonDecode(content) as Map<String, dynamic>;
          return ConfessionModerationResult(
            isOffensive: j['is_offensive'] as bool? ?? false,
            isSexualHarassment: j['is_sexual_harassment'] as bool? ?? false,
            containsThreats: j['contains_threats'] as bool? ?? false,
            isSpam: j['is_spam'] as bool? ?? false,
            postable: j['postable'] as bool? ?? true,
            language: j['language']?.toString() ?? 'en',
            englishTranslation: j['english_translation']?.toString(),
          );
        }
      } finally {
        client.close();
      }
    } catch (e) {
      debugPrint('GroqService.moderateConfession error: $e');
    }
    // Permissive fallback on error
    return const ConfessionModerationResult();
  }

  static String _stripThinkingBlocks(String text) {
    return text
        .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
        .trim();
  }

  /// Extracts readable notice text (including dates, links, contacts, and
  /// tables) from up to 3 JPEG images (typically 1 notice image + 2 PDF pages).
  Future<({String? text, String? error})> extractTextFromMediaImages(
    List<Uint8List> jpegImages,
  ) async {
    if (!GroqConfig.isConfigured) {
      return (text: null, error: 'Groq API key is not configured.');
    }
    if (jpegImages.isEmpty) {
      return (text: null, error: 'No image or PDF page provided.');
    }

    final limitedImages = jpegImages.take(3).toList();
    final contentParts = <Map<String, dynamic>>[
      {
        'type': 'text',
        'text':
            'Extract all text and important campus notice information from '
            'these attached image(s) / PDF page(s). Include headings, event '
            'dates and times, deadlines, venue, eligibility, fee, registration '
            'links, contact details, and any tables (format tables clearly line '
            'by line with column values). Keep each key point on a clean '
            'separate line. Return plain text only.',
      },
      for (final bytes in limitedImages)
        {
          'type': 'image_url',
          'image_url': {
            'url': 'data:image/jpeg;base64,${base64Encode(bytes)}',
          },
        },
    ];

    Future<http.Response> sendVisionRequest(
      http.Client client, {
      required bool includeReasoning,
    }) {
      final payload = <String, dynamic>{
        'model': GroqConfig.visionModel,
        'temperature': 0.1,
        'max_tokens': 1600,
        if (includeReasoning) 'reasoning_effort': 'low',
        'messages': [
          {
            'role': 'system',
            'content':
                'You transcribe campus notices, posters, and PDF pages into '
                'accurate, complete plain text. Preserve exact numbers, dates, '
                'URLs, phone numbers, email addresses, and table rows. Do not '
                'invent details that are not visible.',
          },
          {
            'role': 'user',
            'content': contentParts,
          },
        ],
      };
      return client
          .post(
            Uri.parse(_endpoint),
            headers: {
              'Authorization': 'Bearer ${GroqConfig.apiKey}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 45));
    }

    final client = http.Client();
    try {
      var response = await sendVisionRequest(client, includeReasoning: true);
      if (response.statusCode == 400 &&
          response.body.toLowerCase().contains('reasoning')) {
        response = await sendVisionRequest(client, includeReasoning: false);
      }

      if (response.statusCode != 200) {
        String errDetail = 'AI request failed (${response.statusCode}).';
        try {
          final errJson = jsonDecode(response.body) as Map<String, dynamic>;
          final msg = errJson['error']?['message'] as String?;
          if (msg != null && msg.isNotEmpty) errDetail = msg;
        } catch (_) {}
        return (text: null, error: errDetail);
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final rawContent =
          body['choices']?[0]?['message']?['content']?.toString() ?? '';
      final cleaned = _stripThinkingBlocks(rawContent);
      if (cleaned.isEmpty) {
        return (
          text: null,
          error: 'No readable text could be extracted from the attached media.',
        );
      }
      return (text: cleaned, error: null);
    } catch (e) {
      debugPrint('GroqService.extractTextFromMediaImages error: $e');
      return (
        text: null,
        error: 'Could not reach AI service. Please check your internet.',
      );
    } finally {
      client.close();
    }
  }

  /// Polishes a campus notice update draft inline while preserving every fact.
  Future<({String? text, String? error})> refineUpdateText(
    String rawText,
  ) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return (text: null, error: 'Write a quick draft update first.');
    }
    if (!GroqConfig.isConfigured) {
      return (text: null, error: 'Groq API key is not configured.');
    }

    const systemPrompt = '''
You polish short update announcements for a college campus notice board post.
Rewrite the user's draft so it is clear, concise, well-formatted, and ready to publish.
Rules:
- Keep EVERY exact fact, date, time, venue, link, and phone number untouched. Never invent facts.
- If there are multiple sentences or distinct updates, put each on its own line starting with "• ".
- If it is a single short update, keep it as 1-2 crisp sentences.
- Return ONLY the polished update text—no quotes, no markdown headings, no preamble.
''';

    Future<http.Response> sendRefineRequest(
      http.Client client, {
      required bool includeReasoning,
    }) {
      final payload = <String, dynamic>{
        'model': kGroqModel,
        'temperature': 0.2,
        'max_tokens': 450,
        if (includeReasoning) 'reasoning_effort': 'low',
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': trimmed},
        ],
      };
      return client
          .post(
            Uri.parse(_endpoint),
            headers: {
              'Authorization': 'Bearer ${GroqConfig.apiKey}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 25));
    }

    final client = http.Client();
    try {
      var response = await sendRefineRequest(client, includeReasoning: true);
      if (response.statusCode == 400 &&
          response.body.toLowerCase().contains('reasoning')) {
        response = await sendRefineRequest(client, includeReasoning: false);
      }
      if (response.statusCode != 200) {
        String errDetail = 'AI request failed (${response.statusCode}).';
        try {
          final errJson = jsonDecode(response.body) as Map<String, dynamic>;
          final msg = errJson['error']?['message'] as String?;
          if (msg != null && msg.isNotEmpty) errDetail = msg;
        } catch (_) {}
        return (text: null, error: errDetail);
      }

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final rawContent =
          body['choices']?[0]?['message']?['content']?.toString() ?? '';
      var cleaned = _stripThinkingBlocks(rawContent)
          .replaceAll(RegExp(r'^```[a-zA-Z]*\s*', multiLine: true), '')
          .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
          .trim();
      if (cleaned.length >= 2 &&
          ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
              (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
        cleaned = cleaned.substring(1, cleaned.length - 1).trim();
      }
      if (cleaned.isEmpty) {
        return (text: null, error: 'AI returned an empty update.');
      }
      return (text: cleaned, error: null);
    } catch (e) {
      debugPrint('GroqService.refineUpdateText error: $e');
      return (
        text: null,
        error: 'Could not reach AI service. Please check your internet.',
      );
    } finally {
      client.close();
    }
  }
}

// ── Result ─────────────────────────────────────────────────────────────────────

class GroqResult {
  final String title;
  final String summary;
  final String details;
  final String category;
  final String urgencyLevel;
  final bool isImportant;
  final DateTime? eventDate;
  final String? eventTime;
  final DateTime? deadlineAt;
  final String? deadlineTime;
  final String? venue;
  final String? contactName;
  final String? contactPhone;
  final String? contactEmail;
  final List<BoardLink> links;
  final List<BoardTable> tables;
  final List<String> tags;
  final bool usedFallback;
  final String? fallbackReason;

  const GroqResult({
    required this.title,
    this.summary = '',
    this.details = '',
    required this.category,
    this.urgencyLevel = 'low',
    this.isImportant = false,
    this.eventDate,
    this.eventTime,
    this.deadlineAt,
    this.deadlineTime,
    this.venue,
    this.contactName,
    this.contactPhone,
    this.contactEmail,
    this.links = const [],
    this.tables = const [],
    this.tags = const [],
    this.usedFallback = false,
    this.fallbackReason,
  });

  factory GroqResult.fromJson(
      Map<String, dynamic> j, String rawText, String? userCategory) {
    String? str(dynamic v) {
      if (v == null) return null;
      if (v is String) {
        final t = v.trim();
        return (t.isEmpty || t.toLowerCase() == 'null') ? null : t;
      }
      if (v is num || v is bool) return v.toString();
      if (v is Map) {
        final joined = v.values
            .where((x) => x != null && x.toString().trim().isNotEmpty)
            .map((x) => x.toString().trim())
            .join(', ');
        return joined.isEmpty ? null : joined;
      }
      if (v is List) {
        final joined = v
            .where((x) => x != null && x.toString().trim().isNotEmpty)
            .map((x) => x.toString().trim())
            .join(', ');
        return joined.isEmpty ? null : joined;
      }
      return v.toString();
    }

    DateTime? parseDate(dynamic v) {
      final s = str(v);
      if (s == null) return null;
      try {
        return DateTime.parse(s);
      } catch (_) {
        return null;
      }
    }

    List<BoardLink> parseLinks(dynamic raw) {
      if (raw is! List) return const [];
      final out = <BoardLink>[];
      for (final item in raw) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final url = str(m['url']);
          if (url != null) {
            out.add(BoardLink(url: url, label: str(m['label'])));
          }
        } else if (item is String && item.trim().isNotEmpty) {
          out.add(BoardLink(url: item.trim()));
        }
      }
      return out;
    }

    String resolveCategory(dynamic rawCat) {
      if (userCategory != null && userCategory.isNotEmpty) {
        return userCategory;
      }
      final norm = (str(rawCat) ?? 'general')
          .toLowerCase()
          .replaceAll('&', '_')
          .replaceAll(' ', '_');
      if (kBoardCategories.containsKey(norm)) return norm;
      if (norm.contains('lost') || norm.contains('found')) return 'lost_found';
      return 'general';
    }

    String resolveUrgency(dynamic rawUrg) {
      final u = (str(rawUrg) ?? 'low').toLowerCase();
      return kUrgencyLevels.containsKey(u) ? u : 'low';
    }

    final resolvedCategory = resolveCategory(j['category']);
    final urgency = resolveUrgency(j['urgencyLevel']);
    final isImportant = urgency == 'high' || urgency == 'critical';

    final rawEventDate = parseDate(j['eventDate']);
    final rawDeadline = parseDate(j['deadline']) ?? parseDate(j['deadlineAt']);

    final eventTimeStr = _resolveTimeString(
      str(j['eventTime']) ?? str(j['time']),
      rawEventDate,
    );
    final deadlineTimeStr = _resolveTimeString(
      str(j['deadlineTime']),
      rawDeadline,
    );

    return GroqResult(
      title: str(j['title']) ?? _fallbackTitle(rawText),
      summary: str(j['summary']) ?? '',
      details: _formatDetailsLineByLine(j['details']),
      category: resolvedCategory,
      urgencyLevel: urgency,
      isImportant: isImportant,
      eventDate: _mergeDateAndTime(rawEventDate, eventTimeStr),
      eventTime: eventTimeStr,
      deadlineAt: _mergeDateAndTime(rawDeadline, deadlineTimeStr),
      deadlineTime: deadlineTimeStr,
      venue: str(j['venue']),
      contactName: str(j['contactName']),
      contactPhone: str(j['contactPhone']),
      contactEmail: str(j['contactEmail']),
      links: parseLinks(j['links']),
      tables: BoardTable.parseList(j['tables'] ?? j['table']),
      usedFallback: false,
    );
  }

  static String _formatDetailsLineByLine(dynamic raw) {
    if (raw == null) return '';

    final segments = <String>[];
    if (raw is List) {
      for (final item in raw) {
        final s = (item ?? '').toString().trim();
        if (s.isNotEmpty && s.toLowerCase() != 'null') {
          segments.addAll(_splitClusteredText(s));
        }
      }
    } else {
      final text = raw.toString().replaceAll('\r\n', '\n').trim();
      if (text.isEmpty || text.toLowerCase() == 'null') return '';
      for (final line in text.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) {
          segments.addAll(_splitClusteredText(trimmed));
        }
      }
    }

    final cleanSegments =
        segments.map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (cleanSegments.isEmpty) return '';
    if (cleanSegments.length == 1) return cleanSegments.first;

    return cleanSegments.map((line) {
      if (line.startsWith('• ')) return line;
      if (line.startsWith('•')) return '• ${line.substring(1).trimLeft()}';
      if (RegExp(r'^[-*]\s+').hasMatch(line)) {
        return '• ${line.replaceFirst(RegExp(r'^[-*]\s+'), '')}';
      }
      if (RegExp(r'^\d+[\.)]\s+').hasMatch(line) || line.endsWith(':')) {
        return line;
      }
      return '• $line';
    }).join('\n');
  }

  static List<String> _splitClusteredText(String input) {
    // Handle inline bullet separators like "Point A • Point B" first.
    final normalizedInline = input.replaceAll(RegExp(r'\s+•\s+'), '\n• ');
    if (normalizedInline.contains('\n')) {
      final out = <String>[];
      for (final part in normalizedInline.split('\n')) {
        final t = part.trim();
        if (t.isNotEmpty) out.addAll(_splitSentencesSafely(t));
      }
      return out;
    }
    return _splitSentencesSafely(normalizedInline);
  }

  static List<String> _splitSentencesSafely(String text) {
    const abbrevs = <String>{
      'dr', 'mr', 'mrs', 'ms', 'prof', 'sr', 'jr', 'st', 'rs', 'no', 'nos',
      'dept', 'vs', 'etc', 'eg', 'e.g', 'ie', 'i.e', 'fig', 'approx', 'min',
      'max', 'hr', 'hrs', 'sec', 'vol', 'ch', 'p', 'pp', 'b.tech', 'm.tech',
      'b.sc', 'm.sc', 'b.a', 'm.a', 'ph.d',
    };

    final parts = <String>[];
    var start = 0;

    for (var i = 0; i < text.length - 2; i++) {
      final ch = text[i];
      if (ch != '.' && ch != '!' && ch != '?') continue;

      final next = text[i + 1];
      if (next != ' ' && next != '\t') continue;

      var nextNonSpaceIdx = i + 1;
      while (nextNonSpaceIdx < text.length &&
          (text[nextNonSpaceIdx] == ' ' || text[nextNonSpaceIdx] == '\t')) {
        nextNonSpaceIdx++;
      }
      if (nextNonSpaceIdx >= text.length) continue;

      final nextChar = text[nextNonSpaceIdx];
      if (!RegExp(r'''[A-Z0-9"'\(•\-]''').hasMatch(nextChar)) continue;

      final slice = text.substring(start, i + 1).trim();
      if (slice.length < 10) continue;

      if (ch == '.') {
        final beforeSpace = text.lastIndexOf(RegExp(r'\s'), i);
        final lastToken =
            text.substring(beforeSpace + 1, i).trim().toLowerCase();
        if (lastToken.isEmpty) continue;
        if (RegExp(r'^\d+$').hasMatch(lastToken)) continue;
        if (lastToken.length == 1 && RegExp(r'[a-z]').hasMatch(lastToken)) {
          continue;
        }
        if (lastToken.contains('://') ||
            lastToken.contains('@') ||
            lastToken.startsWith('www.')) {
          continue;
        }
        if (abbrevs.contains(lastToken)) continue;
      }

      parts.add(slice);
      start = nextNonSpaceIdx;
    }

    final tail = text.substring(start).trim();
    if (tail.isNotEmpty) parts.add(tail);
    return parts.isEmpty ? [text] : parts;
  }

  /// Formats 24h hour & minute to readable 12-hour string like "10:30 AM".
  static String formatTime12h(int hour, int minute) {
    final period = hour >= 12 ? 'PM' : 'AM';
    final h12 = hour % 12 == 0 ? 12 : hour % 12;
    final mStr = minute.toString().padLeft(2, '0');
    return '$h12:$mStr $period';
  }

  /// Parses time text like "10:30 AM", "2 PM", "14:30" into (hour, minute).
  static (int, int)? parseTimeString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final m = RegExp(
      r'^\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s*$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (m == null) return null;
    var h = int.tryParse(m.group(1)!) ?? 0;
    final min = int.tryParse(m.group(2) ?? '0') ?? 0;
    final mer = m.group(3)?.toLowerCase();
    if (min < 0 || min > 59) return null;
    if (mer != null) {
      if (h < 1 || h > 12) return null;
      if (mer == 'pm' && h != 12) h += 12;
      if (mer == 'am' && h == 12) h = 0;
    } else if (h < 0 || h > 23) {
      return null;
    }
    return (h, min);
  }

  static String? _resolveTimeString(String? explicitTime, DateTime? dt) {
    final parsed = parseTimeString(explicitTime);
    if (parsed != null) return formatTime12h(parsed.$1, parsed.$2);
    if (explicitTime != null && explicitTime.isNotEmpty) return explicitTime;
    if (dt != null && (dt.hour != 0 || dt.minute != 0)) {
      return formatTime12h(dt.hour, dt.minute);
    }
    return null;
  }

  static DateTime? _mergeDateAndTime(DateTime? dt, String? timeStr) {
    if (dt == null) return null;
    if (dt.hour != 0 || dt.minute != 0) return dt;
    final parsed = parseTimeString(timeStr);
    if (parsed == null) return dt;
    return DateTime(dt.year, dt.month, dt.day, parsed.$1, parsed.$2);
  }

  /// Serializes this structured result (from AI or manual entry) as JSON.
  Map<String, dynamic> toJson() => {
        'title': title,
        'category': category,
        'urgencyLevel': urgencyLevel,
        'eventDate': eventDate?.toIso8601String(),
        'eventTime': eventTime,
        'deadline': deadlineAt?.toIso8601String(),
        'deadlineTime': deadlineTime,
        'venue': venue,
        'summary': summary,
        'details': details,
        'contactName': contactName,
        'contactPhone': contactPhone,
        'contactEmail': contactEmail,
        'links': links.map((l) => l.toMap()).toList(),
        'tables': tables.map((t) => t.toJson()).toList(),
      };

  factory GroqResult.fallback(
    String rawText,
    String? userCategory, {
    String? reason,
  }) =>
      GroqResult(
        title: _fallbackTitle(rawText),
        summary: _fallbackSummary(rawText),
        category: userCategory ?? 'general',
        usedFallback: true,
        fallbackReason: reason,
      );

  static String _fallbackTitle(String text) {
    final t = text.trim();
    if (t.length <= 60) return t;
    final firstLine = t.split('\n').first.trim();
    return firstLine.length <= 60
        ? firstLine
        : '${firstLine.substring(0, 57)}...';
  }

  static String _fallbackSummary(String text) {
    final t = text.trim();
    return t.length <= 150 ? t : '${t.substring(0, 147)}...';
  }
}

// ── Confession moderation result ──────────────────────────────────────────────
class ConfessionModerationResult {
  final bool isOffensive;
  final bool isSexualHarassment;
  final bool containsThreats;
  final bool isSpam;
  final bool postable;
  final String language;
  final String? englishTranslation;

  const ConfessionModerationResult({
    this.isOffensive = false,
    this.isSexualHarassment = false,
    this.containsThreats = false,
    this.isSpam = false,
    this.postable = true,
    this.language = 'en',
    this.englishTranslation,
  });

  bool get isPostable =>
      postable &&
      !isOffensive &&
      !isSexualHarassment &&
      !containsThreats &&
      !isSpam;

  String get rejectionReason {
    if (isSexualHarassment) return 'Sexual harassment content is not allowed.';
    if (containsThreats) return 'Threatening content is not allowed.';
    if (isOffensive) return 'Offensive or hateful content is not allowed.';
    if (isSpam) return 'Spam content is not allowed.';
    return 'Your confession could not be posted.';
  }
}
