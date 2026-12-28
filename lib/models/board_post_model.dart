import 'package:cloud_firestore/cloud_firestore.dart';

// ── Simple link ────────────────────────────────────────────────────────────────

class BoardLink {
  final String url;
  final String? label;

  const BoardLink({required this.url, this.label});

  factory BoardLink.fromMap(Map<String, dynamic> m) => BoardLink(
        url: m['url'] as String? ?? '',
        label: m['label'] as String?,
      );

  Map<String, dynamic> toMap() => {'url': url, 'label': label};
}

// ── Structured table (LLM-extracted or manually authored) ──────────────────────

class BoardTable {
  final String? title;
  final List<String> headers;
  final List<List<String>> rows;

  const BoardTable({
    this.title,
    this.headers = const [],
    this.rows = const [],
  });

  bool get isEmpty =>
      headers.every((h) => h.trim().isEmpty) &&
      rows.every((r) => r.every((c) => c.trim().isEmpty));

  static BoardTable? fromDynamic(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final rawTitle = m['title']?.toString().trim();
    final title = (rawTitle == null ||
            rawTitle.isEmpty ||
            rawTitle.toLowerCase() == 'null')
        ? null
        : rawTitle;

    final rawHeaders = m['headers'] ?? m['columns'];
    var headers = <String>[];
    if (rawHeaders is List) {
      headers = rawHeaders.map((e) => (e ?? '').toString().trim()).toList();
    }

    final rows = <List<String>>[];
    final rawRows = m['rows'];
    if (rawRows is List) {
      for (final row in rawRows) {
        if (row is List) {
          rows.add(row.map((c) => (c ?? '').toString().trim()).toList());
        } else if (row is Map) {
          final rm = Map<String, dynamic>.from(row);
          final cells = rm['cells'];
          if (cells is List) {
            rows.add(cells.map((c) => (c ?? '').toString().trim()).toList());
          } else if (headers.isNotEmpty) {
            rows.add(headers.map((h) => (rm[h] ?? '').toString().trim()).toList());
          } else {
            headers = rm.keys.map((k) => k.toString().trim()).toList();
            rows.add(headers.map((h) => (rm[h] ?? '').toString().trim()).toList());
          }
        }
      }
    }

    int colCount = headers.length;
    for (final r in rows) {
      if (r.length > colCount) colCount = r.length;
    }
    if (colCount == 0) return null;

    if (headers.isEmpty) {
      headers = List.generate(colCount, (i) => 'Col ${i + 1}');
    } else if (headers.length < colCount) {
      headers = [
        ...headers,
        ...List.generate(
            colCount - headers.length, (i) => 'Col ${headers.length + i + 1}'),
      ];
    }

    final normalizedRows = rows
        .map((r) => r.length >= colCount
            ? r.sublist(0, colCount)
            : [...r, ...List.filled(colCount - r.length, '')])
        .where((r) => r.any((c) => c.trim().isNotEmpty))
        .toList();

    final table = BoardTable(
      title: title,
      headers: headers,
      rows: normalizedRows,
    );
    return table.isEmpty ? null : table;
  }

  static List<BoardTable> parseList(dynamic raw) {
    if (raw == null) return const [];
    if (raw is Map) {
      final single = fromDynamic(raw);
      return single != null ? [single] : const [];
    }
    if (raw is! List) return const [];
    final out = <BoardTable>[];
    for (final item in raw) {
      final parsed = fromDynamic(item);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  /// Firestore does not support nested arrays (`List<List<String>>`), so rows
  /// are serialized as a list of cell-map objects.
  Map<String, dynamic> toMap() => {
        if (title != null && title!.trim().isNotEmpty) 'title': title!.trim(),
        'headers': headers,
        'rows': rows.map((r) => {'cells': r}).toList(),
      };

  /// Standard JSON representation matching the LLM schema.
  Map<String, dynamic> toJson() => {
        if (title != null && title!.trim().isNotEmpty) 'title': title!.trim(),
        'headers': headers,
        'rows': rows,
      };
}

// ── Poll element (manually created while posting) ─────────────────────────────

class BoardPoll {
  final String question;
  final List<String> options;

  const BoardPoll({
    required this.question,
    required this.options,
  });

  static BoardPoll? fromDynamic(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final q = (m['question'] ?? '').toString().trim();
    final opts = (m['options'] is List)
        ? (m['options'] as List)
            .map((e) => (e ?? '').toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : <String>[];
    if (q.isEmpty || opts.length < 2) return null;
    return BoardPoll(question: q, options: opts);
  }

  Map<String, dynamic> toMap() => {
        'question': question,
        'options': options,
      };
}

// ── Attachment ─────────────────────────────────────────────────────────────────

class BoardAttachment {
  final String name;
  final String url;
  final String type; // 'image' | 'pdf' | 'word' | 'other'
  final int sizeKb;

  const BoardAttachment({
    required this.name,
    required this.url,
    required this.type,
    required this.sizeKb,
  });

  factory BoardAttachment.fromMap(Map<String, dynamic> m) => BoardAttachment(
        name: m['name'] as String? ?? '',
        url: m['url'] as String? ?? '',
        type: m['type'] as String? ?? 'other',
        sizeKb: (m['sizeKb'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toMap() =>
      {'name': name, 'url': url, 'type': type, 'sizeKb': sizeKb};
}

// ── Post update entry (latest packed on top) ──────────────────────────────────

class BoardPostUpdate {
  final String content;
  final String postedBy;
  final String postedByName;
  final DateTime postedAt;

  const BoardPostUpdate({
    required this.content,
    required this.postedBy,
    required this.postedByName,
    required this.postedAt,
  });

  factory BoardPostUpdate.fromMap(Map<String, dynamic> m) {
    final rawAt = m['postedAt'];
    DateTime at = DateTime.now();
    if (rawAt is Timestamp) {
      at = rawAt.toDate();
    } else if (rawAt is String) {
      at = DateTime.tryParse(rawAt) ?? at;
    }
    return BoardPostUpdate(
      content: m['content'] as String? ?? '',
      postedBy: m['postedBy'] as String? ?? '',
      postedByName: m['postedByName'] as String? ?? '',
      postedAt: at,
    );
  }

  Map<String, dynamic> toMap() => {
        'content': content,
        'postedBy': postedBy,
        'postedByName': postedByName,
        'postedAt': Timestamp.fromDate(postedAt),
      };
}

// ── Main post model (flat) ─────────────────────────────────────────────────────

class BoardPostModel {
  final String id;
  final String campusId;

  // Core fields
  final String category;
  final String urgencyLevel; // low | medium | high | critical
  final bool isImportant;
  final String title;

  // AI-extracted content
  final String summary;
  final String details;
  final String rawContent;

  // Dates & times
  final DateTime? eventDate;
  final String? eventTime;
  final DateTime? deadlineAt;
  final String? deadlineTime;

  // Location
  final String? venue;

  // Contact
  final String? contactName;
  final String? contactPhone;
  final String? contactEmail;

  // Links & attachments
  final List<BoardLink> links;
  final List<BoardTable> tables;
  final BoardPoll? poll;
  final Map<String, int> pollVotes;
  final List<BoardAttachment> attachments;
  final String? imageUrl;

  // Tags
  final List<String> tags;

  // Audience targeting (empty = visible to everyone on campus)
  final List<String> targetPrograms;
  final List<String> targetDepartments;
  final List<String> targetYears;

  // Poster info
  final String postedBy;
  final String postedByName;
  final String? postedByPhotoUrl;
  final String? postedByRole;
  final String? postedByProgram;
  final String? postedByDepartment;
  final String? postedByYear;
  final DateTime? postedAt;
  final DateTime? editedAt;

  final bool isActive;
  final bool manualExpired;
  final int commentsCount;
  final List<BoardPostUpdate> updates;
  final DateTime? pinnedAt;
  final DateTime? pinnedUntil;
  final String? pinnedBy;

  const BoardPostModel({
    this.id = '',
    required this.campusId,
    this.category = 'general',
    this.urgencyLevel = 'low',
    this.isImportant = false,
    required this.title,
    this.summary = '',
    this.details = '',
    required this.rawContent,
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
    this.poll,
    this.pollVotes = const {},
    this.attachments = const [],
    this.imageUrl,
    this.tags = const [],
    this.targetPrograms = const [],
    this.targetDepartments = const [],
    this.targetYears = const [],
    required this.postedBy,
    required this.postedByName,
    this.postedByPhotoUrl,
    this.postedByRole,
    this.postedByProgram,
    this.postedByDepartment,
    this.postedByYear,
    this.postedAt,
    this.editedAt,
    this.isActive = true,
    this.manualExpired = false,
    this.commentsCount = 0,
    this.updates = const [],
    this.pinnedAt,
    this.pinnedUntil,
    this.pinnedBy,
  });

  /// Whether this post is currently boosted & pinned to top (1-day duration).
  bool get isPinned =>
      !manualExpired &&
      pinnedUntil != null &&
      pinnedUntil!.isAfter(DateTime.now());

  /// The soonest upcoming deadline/date.
  DateTime? get nearestDeadline => deadlineAt ?? eventDate;

  bool get hasTargetAudience =>
      targetPrograms.isNotEmpty ||
      targetDepartments.isNotEmpty ||
      targetYears.isNotEmpty;

  String get audienceSummary {
    final parts = <String>[
      if (targetPrograms.isNotEmpty) targetPrograms.join(', '),
      if (targetDepartments.isNotEmpty) targetDepartments.join(', '),
      if (targetYears.isNotEmpty) targetYears.join(', '),
    ];
    return parts.join(' • ');
  }

  /// Returns true if a student with ([program], [department], [year]) should
  /// see this post.
  bool matchesAudience({
    String? program,
    String? department,
    String? year,
  }) {
    if (!hasTargetAudience) return true;

    bool matches(List<String> targets, String? actual) {
      if (targets.isEmpty) return true;
      final a = actual?.trim().toLowerCase() ?? '';
      if (a.isEmpty) return false;
      return targets.any((t) => t.trim().toLowerCase() == a);
    }

    return matches(targetPrograms, program) &&
        matches(targetDepartments, department) &&
        matches(targetYears, year);
  }

  /// True once marked expired manually or deadline/event date has passed.
  bool get isExpired {
    if (manualExpired) return true;
    final cutoff = deadlineAt ?? eventDate;
    if (cutoff == null) return false;
    final hasExplicitTime = (deadlineAt != null &&
            ((deadlineTime != null && deadlineTime!.isNotEmpty) ||
                cutoff.hour != 0 ||
                cutoff.minute != 0)) ||
        (deadlineAt == null &&
            ((eventTime != null && eventTime!.isNotEmpty) ||
                cutoff.hour != 0 ||
                cutoff.minute != 0));
    final effectiveCutoff = hasExplicitTime
        ? cutoff
        : DateTime(cutoff.year, cutoff.month, cutoff.day, 23, 59, 59);
    return DateTime.now().isAfter(effectiveCutoff);
  }

  factory BoardPostModel.fromFirestore(DocumentSnapshot doc) {
    final d = doc.data() as Map<String, dynamic>;

    DateTime? _ts(String key) =>
        d[key] != null ? (d[key] as Timestamp).toDate() : null;

    List<T> _list<T>(String key, T Function(Map<String, dynamic>) fn) {
      final raw = d[key];
      if (raw == null) return [];
      return List<Map<String, dynamic>>.from(raw).map(fn).toList();
    }

    String? parseVenue(dynamic raw) {
      if (raw is String) return raw;
      if (raw is Map) {
        final parts = [
          raw['name'],
          raw['block'],
          raw['floor'],
          raw['room'],
          raw['campusArea'],
        ].whereType<String>().where((p) => p.isNotEmpty).join(', ');
        return parts.isEmpty ? null : parts;
      }
      return null;
    }

    // Fallback for old v3 nested contacts list if flat fields are absent
    final rawContacts = d['contacts'];
    final firstContact = (rawContacts is List && rawContacts.isNotEmpty && rawContacts.first is Map)
        ? Map<String, dynamic>.from(rawContacts.first as Map)
        : null;

    return BoardPostModel(
      id: doc.id,
      campusId: d['campusId'] ?? '',
      category: d['category'] ?? 'general',
      urgencyLevel: d['urgencyLevel'] ?? 'low',
      isImportant: d['isImportant'] ?? false,
      title: d['title'] ?? '',
      summary: d['summary'] ?? '',
      details: d['details'] ?? '',
      rawContent: d['rawContent'] ?? '',
      eventDate: _ts('eventDate'),
      eventTime: d['eventTime'] as String?,
      deadlineAt: _ts('deadlineAt'),
      deadlineTime: d['deadlineTime'] as String?,
      venue: parseVenue(d['venue']),
      contactName: (d['contactName'] as String?) ?? (firstContact?['name'] as String?),
      contactPhone: (d['contactPhone'] as String?) ??
          (firstContact?['phone'] as String?) ??
          (firstContact?['whatsapp'] as String?),
      contactEmail: (d['contactEmail'] as String?) ?? (firstContact?['email'] as String?),
      links: _list('links', BoardLink.fromMap),
      tables: BoardTable.parseList(d['tables'] ?? d['table']),
      poll: BoardPoll.fromDynamic(d['poll']),
      pollVotes: () {
        final rawVotes = d['pollVotes'];
        final out = <String, int>{};
        if (rawVotes is Map) {
          rawVotes.forEach((k, v) {
            final idx = (v as num?)?.toInt();
            if (k != null && idx != null) {
              out[k.toString()] = idx;
            }
          });
        }
        return out;
      }(),
      attachments: _list('attachments', BoardAttachment.fromMap),
      imageUrl: d['imageUrl'] as String?,
      tags: List<String>.from(d['tags'] ?? []),
      targetPrograms: List<String>.from(d['targetPrograms'] ?? []),
      targetDepartments: List<String>.from(d['targetDepartments'] ?? []),
      targetYears: List<String>.from(d['targetYears'] ?? []),
      postedBy: d['postedBy'] ?? '',
      postedByName: d['postedByName'] ?? '',
      postedByPhotoUrl: d['postedByPhotoUrl'] as String?,
      postedByRole: d['postedByRole'] as String?,
      postedByProgram: d['postedByProgram'] as String?,
      postedByDepartment: d['postedByDepartment'] as String?,
      postedByYear: d['postedByYear'] as String?,
      postedAt: _ts('postedAt'),
      editedAt: _ts('editedAt'),
      isActive: d['isActive'] ?? true,
      manualExpired: d['manualExpired'] ?? false,
      commentsCount: (d['commentsCount'] as num?)?.toInt() ?? 0,
      updates: _list('updates', BoardPostUpdate.fromMap)
        ..sort((a, b) => b.postedAt.compareTo(a.postedAt)),
      pinnedAt: _ts('pinnedAt'),
      pinnedUntil: _ts('pinnedUntil'),
      pinnedBy: d['pinnedBy'] as String?,
    );
  }

  int get totalPollVotes => pollVotes.length;

  int votesForPollOption(int index) =>
      pollVotes.values.where((v) => v == index).length;

  int? userPollVote(String uid) => uid.isEmpty ? null : pollVotes[uid];

  Map<String, dynamic> toMap() => {
        'campusId': campusId,
        'category': category,
        'urgencyLevel': urgencyLevel,
        'isImportant': isImportant,
        'title': title,
        'summary': summary,
        'details': details,
        'rawContent': rawContent,
        'eventDate': eventDate != null ? Timestamp.fromDate(eventDate!) : null,
        'eventTime': eventTime,
        'deadlineAt':
            deadlineAt != null ? Timestamp.fromDate(deadlineAt!) : null,
        'deadlineTime': deadlineTime,
        'venue': venue,
        'contactName': contactName,
        'contactPhone': contactPhone,
        'contactEmail': contactEmail,
        'links': links.map((l) => l.toMap()).toList(),
        'tables': tables.map((t) => t.toMap()).toList(),
        'poll': poll?.toMap(),
        'pollVotes': pollVotes,
        'attachments': attachments.map((a) => a.toMap()).toList(),
        'imageUrl': imageUrl,
        'tags': tags,
        'targetPrograms': targetPrograms,
        'targetDepartments': targetDepartments,
        'targetYears': targetYears,
        'postedBy': postedBy,
        'postedByName': postedByName,
        'postedByPhotoUrl': postedByPhotoUrl,
        'postedByRole': postedByRole,
        'postedByProgram': postedByProgram,
        'postedByDepartment': postedByDepartment,
        'postedByYear': postedByYear,
        'postedAt': FieldValue.serverTimestamp(),
        'editedAt': editedAt != null ? Timestamp.fromDate(editedAt!) : null,
        'isActive': isActive,
        'manualExpired': manualExpired,
        'commentsCount': commentsCount,
        'updates': updates.map((u) => u.toMap()).toList(),
        'pinnedAt': pinnedAt != null ? Timestamp.fromDate(pinnedAt!) : null,
        'pinnedUntil':
            pinnedUntil != null ? Timestamp.fromDate(pinnedUntil!) : null,
        'pinnedBy': pinnedBy,
      };

  /// Plain JSON map (ISO8601 strings) suitable for export/inspection.
  Map<String, dynamic> toJson() => {
        'id': id,
        'campusId': campusId,
        'category': category,
        'urgencyLevel': urgencyLevel,
        'isImportant': isImportant,
        'title': title,
        'summary': summary,
        'details': details,
        'rawContent': rawContent,
        'eventDate': eventDate?.toIso8601String(),
        'eventTime': eventTime,
        'deadline': deadlineAt?.toIso8601String(),
        'deadlineTime': deadlineTime,
        'venue': venue,
        'contactName': contactName,
        'contactPhone': contactPhone,
        'contactEmail': contactEmail,
        'links': links.map((l) => l.toMap()).toList(),
        'tables': tables.map((t) => t.toJson()).toList(),
        'poll': poll?.toMap(),
        'attachments': attachments.map((a) => a.toMap()).toList(),
        'imageUrl': imageUrl,
        'tags': tags,
        'targetPrograms': targetPrograms,
        'targetDepartments': targetDepartments,
        'targetYears': targetYears,
        'postedBy': postedBy,
        'postedByName': postedByName,
        'postedByProgram': postedByProgram,
        'postedByDepartment': postedByDepartment,
        'postedByYear': postedByYear,
        'isActive': isActive,
      };

  BoardPostModel copyWith({
    String? id,
    String? campusId,
    String? category,
    String? urgencyLevel,
    bool? isImportant,
    String? title,
    String? summary,
    String? details,
    String? rawContent,
    DateTime? eventDate,
    String? eventTime,
    DateTime? deadlineAt,
    String? deadlineTime,
    String? venue,
    String? contactName,
    String? contactPhone,
    String? contactEmail,
    List<BoardLink>? links,
    List<BoardTable>? tables,
    BoardPoll? poll,
    Map<String, int>? pollVotes,
    List<BoardAttachment>? attachments,
    String? imageUrl,
    List<String>? tags,
    List<String>? targetPrograms,
    List<String>? targetDepartments,
    List<String>? targetYears,
    String? postedBy,
    String? postedByName,
    String? postedByPhotoUrl,
    String? postedByRole,
    String? postedByProgram,
    String? postedByDepartment,
    String? postedByYear,
    DateTime? postedAt,
    DateTime? editedAt,
    bool? isActive,
    bool? manualExpired,
    int? commentsCount,
    List<BoardPostUpdate>? updates,
    DateTime? pinnedAt,
    DateTime? pinnedUntil,
    String? pinnedBy,
    bool clearPin = false,
  }) {
    return BoardPostModel(
      id: id ?? this.id,
      campusId: campusId ?? this.campusId,
      category: category ?? this.category,
      urgencyLevel: urgencyLevel ?? this.urgencyLevel,
      isImportant: isImportant ?? this.isImportant,
      title: title ?? this.title,
      summary: summary ?? this.summary,
      details: details ?? this.details,
      rawContent: rawContent ?? this.rawContent,
      eventDate: eventDate ?? this.eventDate,
      eventTime: eventTime ?? this.eventTime,
      deadlineAt: deadlineAt ?? this.deadlineAt,
      deadlineTime: deadlineTime ?? this.deadlineTime,
      venue: venue ?? this.venue,
      contactName: contactName ?? this.contactName,
      contactPhone: contactPhone ?? this.contactPhone,
      contactEmail: contactEmail ?? this.contactEmail,
      links: links ?? this.links,
      tables: tables ?? this.tables,
      poll: poll ?? this.poll,
      pollVotes: pollVotes ?? this.pollVotes,
      attachments: attachments ?? this.attachments,
      imageUrl: imageUrl ?? this.imageUrl,
      tags: tags ?? this.tags,
      targetPrograms: targetPrograms ?? this.targetPrograms,
      targetDepartments: targetDepartments ?? this.targetDepartments,
      targetYears: targetYears ?? this.targetYears,
      postedBy: postedBy ?? this.postedBy,
      postedByName: postedByName ?? this.postedByName,
      postedByPhotoUrl: postedByPhotoUrl ?? this.postedByPhotoUrl,
      postedByRole: postedByRole ?? this.postedByRole,
      postedByProgram: postedByProgram ?? this.postedByProgram,
      postedByDepartment: postedByDepartment ?? this.postedByDepartment,
      postedByYear: postedByYear ?? this.postedByYear,
      postedAt: postedAt ?? this.postedAt,
      editedAt: editedAt ?? this.editedAt,
      isActive: isActive ?? this.isActive,
      manualExpired: manualExpired ?? this.manualExpired,
      commentsCount: commentsCount ?? this.commentsCount,
      updates: updates ?? this.updates,
      pinnedAt: clearPin ? null : (pinnedAt ?? this.pinnedAt),
      pinnedUntil: clearPin ? null : (pinnedUntil ?? this.pinnedUntil),
      pinnedBy: clearPin ? null : (pinnedBy ?? this.pinnedBy),
    );
  }
}
