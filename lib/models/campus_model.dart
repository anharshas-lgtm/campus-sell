import 'package:cloud_firestore/cloud_firestore.dart';

class CampusModel {
  static const String defaultPortalUrl = 'https://campusova.in/campus.html';

  static const List<String> defaultPrograms = [
    'UG',
    'PG',
    'PhD',
    'Diploma',
    'Other',
  ];

  static String normalizeButtonColor(dynamic raw) {
    final v = (raw ?? '').toString().trim().toLowerCase();
    if (v == 'purple' || v == 'green') return v;
    return 'default';
  }

  final String id;
  final String name;
  final String district;
  final String state;
  final String pincode;
  final List<String> colleges;
  final bool verified;
  final int studentCount;
  final List<String> programs;
  final List<String> divisions;
  final String createdBy;
  final String portalUrl;
  final String portalButtonColor;
  final String portalButtonText;

  CampusModel({
    required this.id,
    required this.name,
    required this.district,
    required this.state,
    this.pincode = '',
    this.colleges = const [],
    this.verified = true,
    this.studentCount = 0,
    this.programs = defaultPrograms,
    this.divisions = const [],
    this.createdBy = '',
    this.portalUrl = defaultPortalUrl,
    this.portalButtonColor = 'default',
    this.portalButtonText = '',
  });

  String get effectivePortalUrl =>
      portalUrl.trim().isNotEmpty ? portalUrl.trim() : defaultPortalUrl;

  factory CampusModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>;
    return CampusModel.fromMap(doc.id, data);
  }

  /// Supports both Firestore documents and Algolia hits.
  factory CampusModel.fromMap(String id, Map<String, dynamic> data) {
    final rawPrograms = List<String>.from(data['programs'] ?? const []);
    final rawPortalUrl = (data['portalUrl'] ?? '').toString().trim();
    return CampusModel(
      id: id,
      name: (data['name'] ?? '').toString(),
      district: (data['district'] ?? '').toString(),
      state: (data['state'] ?? '').toString(),
      pincode: (data['pincode'] ?? '').toString(),
      colleges: List<String>.from(data['colleges'] ?? const []),
      // Legacy pre-seeded campuses without `verified` field remain verified.
      verified: data['verified'] is bool ? data['verified'] as bool : true,
      studentCount: (data['studentCount'] as num?)?.toInt() ?? 0,
      programs: rawPrograms.isEmpty ? defaultPrograms : rawPrograms,
      divisions: List<String>.from(data['divisions'] ?? const []),
      createdBy: (data['createdBy'] ?? '').toString(),
      portalUrl: rawPortalUrl.isNotEmpty ? rawPortalUrl : defaultPortalUrl,
      portalButtonColor: normalizeButtonColor(data['portalButtonColor']),
      portalButtonText: (data['portalButtonText'] ?? '').toString().trim(),
    );
  }

  CampusModel copyWith({
    String? id,
    String? name,
    String? district,
    String? state,
    String? pincode,
    List<String>? colleges,
    bool? verified,
    int? studentCount,
    List<String>? programs,
    List<String>? divisions,
    String? createdBy,
    String? portalUrl,
    String? portalButtonColor,
    String? portalButtonText,
  }) {
    return CampusModel(
      id: id ?? this.id,
      name: name ?? this.name,
      district: district ?? this.district,
      state: state ?? this.state,
      pincode: pincode ?? this.pincode,
      colleges: colleges ?? this.colleges,
      verified: verified ?? this.verified,
      studentCount: studentCount ?? this.studentCount,
      programs: programs ?? this.programs,
      divisions: divisions ?? this.divisions,
      createdBy: createdBy ?? this.createdBy,
      portalUrl: portalUrl ?? this.portalUrl,
      portalButtonColor: portalButtonColor ?? this.portalButtonColor,
      portalButtonText: portalButtonText ?? this.portalButtonText,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'name': name,
      'district': district,
      'state': state,
      'pincode': pincode,
      'colleges': colleges,
      'verified': verified,
      'studentCount': studentCount,
      'programs': programs,
      'divisions': divisions,
      'createdBy': createdBy,
      'portalUrl': portalUrl,
      'portalButtonColor': portalButtonColor,
      'portalButtonText': portalButtonText,
    };
  }
}
