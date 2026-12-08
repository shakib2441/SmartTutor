import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:printing/printing.dart';

import 'config/api_config.dart';
import 'models/in_app_notification.dart';
import 'models/tutor_comment.dart';
import 'screens/notifications_screen.dart';
import 'services/notification_service.dart';
import 'services/tutor_realtime_service.dart';
import 'tutor_recommendation_ml.dart';
import 'widgets/animated_button_interaction.dart';

export 'models/tutor_comment.dart';

// ───────── app/theme.dart ─────────
class C {
  static const harbor = Color(0xFF12324A);
  static const sea = Color(0xFF1F8A8A);
  static const marigold = Color(0xFFF2A33A);
  static const mist = Color(0xFFF3F7F8);
  static const ink = Color(0xFF1B2530);
  static const muted = Color(0xFF5F6F7C);
  static const line = Color(0xFFDDE5E9);
  static const danger = Color(0xFFB3261E);
  static const success = Color(0xFF2E7D32);
}

extension ColorSoft on Color {
  /// Same as withOpacity, without the deprecated API.
  Color soft(double opacity) => withAlpha((opacity * 255).round());
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: C.sea,
    primary: C.harbor,
    secondary: C.marigold,
  );
  OutlineInputBorder border(Color color, [double w = 1]) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: color, width: w),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: C.mist,
    appBarTheme: const AppBarTheme(
      backgroundColor: C.mist,
      foregroundColor: C.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: border(C.line),
      enabledBorder: border(C.line),
      focusedBorder: border(C.sea, 1.6),
      errorBorder: border(C.danger),
      focusedErrorBorder: border(C.danger, 1.6),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: C.harbor,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(50),
        foregroundColor: C.harbor,
        side: const BorderSide(color: C.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );
}

PageRouteBuilder<T> smoothPageRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  final reduceMotion = MediaQuery.of(context).disableAnimations;
  final transitionDuration = reduceMotion
      ? Duration.zero
      : const Duration(milliseconds: 260);

  return PageRouteBuilder<T>(
    transitionDuration: transitionDuration,
    reverseTransitionDuration: transitionDuration,
    pageBuilder: (routeContext, _, _) => builder(routeContext),
    transitionsBuilder: (_, animation, _, child) {
      if (reduceMotion) return child;
      final curvedAnimation = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      final slideAnimation = Tween<Offset>(
        begin: const Offset(0.035, 0),
        end: Offset.zero,
      ).animate(curvedAnimation);

      return FadeTransition(
        opacity: curvedAnimation,
        child: SlideTransition(position: slideAnimation, child: child),
      );
    },
  );
}

// ───────── models/tutor.dart ─────────
/// A tutor shown in the app.
///
/// Real data from the SmartTutor API: [id], [name], [subjects] (the API's single
/// `subject`), [classLevel], [area] (the API's `location`), [monthlyFee],
/// [rating] and [isAvailable].
///
/// Fields under "Not provided by the API" exist only for the built-in demo
/// tutors. They are null/empty for real tutors and the UI hides them then.
class Tutor {
  final int id;
  final String name, area;
  final List<String> subjects;
  final int monthlyFee; // Bangladeshi taka per month
  final double rating;
  final bool isAvailable;
  final String? classLevel;
  final String? profileImageKey;
  final String? cloudProfileImageUrl;

  // ── Optional tutor details ──
  final String? mode, education, bio, introVideoUrl;
  final int? experienceYears, reviewCount, sampleMatch;
  final double? distanceKm;
  final double? latitude, longitude;
  final bool verified; // sample badge in demo data only

  /// DateTime.weekday (1 = Mon ... 7 = Sun) -> time slots.
  final Map<int, List<String>> availability;

  /// True for built-in demo tutors, false for tutors from the server.
  final bool isSample;

  const Tutor({
    required this.id,
    required this.name,
    required this.area,
    required this.subjects,
    required this.monthlyFee,
    required this.rating,
    this.isAvailable = true,
    this.classLevel,
    this.profileImageKey,
    this.cloudProfileImageUrl,
    this.mode,
    this.education,
    this.bio,
    this.introVideoUrl,
    this.experienceYears,
    this.reviewCount,
    this.sampleMatch,
    this.distanceKm,
    this.latitude,
    this.longitude,
    this.verified = false,
    this.availability = const {},
    this.isSample = false,
  });

  /// Parses one entry of the `tutors` array from `GET /api/tutors`.
  /// Throws [FormatException] if the entry is unusable.
  factory Tutor.fromJson(Map<String, dynamic> json) {
    final id = _asInt(json['id']);
    if (id == null) {
      throw const FormatException('Tutor entry has no valid "id".');
    }
    final subject = _asText(json['subject']);
    final fee = _asDouble(json['monthly_fee']); // API sends "3500.00"
    final rating = _asDouble(json['rating']); // API sends "4.8"
    return Tutor(
      id: id,
      name: _asText(json['name']) ?? 'Unnamed tutor',
      area: _asText(json['location']) ?? '',
      subjects: [subject ?? 'Not specified'],
      monthlyFee: (fee ?? 0).round(),
      rating: (rating ?? 0).clamp(0, 5).toDouble(),
      reviewCount: _asInt(json['review_count']) ?? 0,
      isAvailable: _asBool(json['is_available']),
      classLevel: _asText(json['class_level']),
      profileImageKey: _asText(json['profile_image_key']),
      cloudProfileImageUrl: _asText(json['profile_image_url']),
      mode: _asText(json['teaching_mode']),
      education: _asText(json['education']),
      bio: _asText(json['bio']),
      introVideoUrl: _asText(json['intro_video_url']),
      experienceYears: _asInt(json['experience_years']),
      latitude: _asDouble(json['latitude']),
      longitude: _asDouble(json['longitude']),
    );
  }

  String? get profileImageUrl =>
      cloudProfileImageUrl ?? tutorProfileImageUrl(profileImageKey);
}

class TutorProfileUpdate {
  final String subject;
  final String classLevel;
  final String location;
  final int monthlyFee;
  final String teachingMode;
  final String? education;
  final int? experienceYears;
  final String? bio;
  final String? introVideoUrl;
  final bool isAvailable;

  const TutorProfileUpdate({
    required this.subject,
    required this.classLevel,
    required this.location,
    required this.monthlyFee,
    required this.teachingMode,
    required this.education,
    required this.experienceYears,
    required this.bio,
    required this.introVideoUrl,
    required this.isAvailable,
  });

  Map<String, dynamic> toJson() => {
    'subject': subject,
    'class_level': classLevel,
    'location': location,
    'monthly_fee': monthlyFee,
    'teaching_mode': teachingMode,
    'education': education,
    'experience_years': experienceYears,
    'bio': bio,
    'intro_video_url': introVideoUrl,
    'is_available': isAvailable,
  };
}

class TutorRecommendation {
  final Tutor tutor;
  final double score;
  final List<String> reasons;

  const TutorRecommendation({
    required this.tutor,
    required this.score,
    required this.reasons,
  });
}

String? tutorProfileImageUrl(String? key) {
  final cleanKey = key?.trim();
  if (cleanKey == null || cleanKey.isEmpty) return null;
  return ApiConfig.uri(
    '/api/tutor-profile-images/${Uri.encodeComponent(cleanKey)}',
  ).toString();
}

class TutorProfileImage {
  final String key;
  final String url;
  final bool cleanupWarning;

  const TutorProfileImage({
    required this.key,
    required this.url,
    this.cleanupWarning = false,
  });

  factory TutorProfileImage.fromJson(Map<String, dynamic> json) {
    final key = _asText(json['profile_image_key']);
    final rawUrl = _asText(json['image_url']);
    if (key == null || rawUrl == null) {
      throw const FormatException('Profile image response is incomplete.');
    }

    final parsedUrl = Uri.tryParse(rawUrl);
    if (parsedUrl == null) {
      throw const FormatException('Profile image URL is invalid.');
    }
    if (parsedUrl.hasScheme) {
      if (!['http', 'https'].contains(parsedUrl.scheme)) {
        throw const FormatException('Profile image URL is invalid.');
      }
      return TutorProfileImage(
        key: key,
        url: parsedUrl.toString(),
        cleanupWarning: json['cleanup_warning'] == true,
      );
    }
    if (parsedUrl.hasAuthority || parsedUrl.path.isEmpty) {
      throw const FormatException('Profile image URL is invalid.');
    }

    final path = parsedUrl.path.startsWith('/')
        ? parsedUrl.path
        : '/${parsedUrl.path}';
    return TutorProfileImage(
      key: key,
      url: ApiConfig.uri(path).toString(),
      cleanupWarning: json['cleanup_warning'] == true,
    );
  }
}

String? _asText(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

double? _asDouble(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

bool _asBool(Object? v) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    return s == 'true' || s == 't' || s == '1';
  }
  return false;
}

// ───────── models/comment.dart ─────────
class TutorRatingSummary {
  final double averageRating;
  final int totalRatings;
  final Map<int, int> breakdown;
  final int? myRating;

  const TutorRatingSummary({
    required this.averageRating,
    required this.totalRatings,
    required this.breakdown,
    this.myRating,
  });

  factory TutorRatingSummary.fromJson(Map<String, dynamic> json) {
    final rawBreakdown = json['ratingBreakdown'];
    final counts = <int, int>{};

    for (var star = 1; star <= 5; star++) {
      final value = rawBreakdown is Map ? rawBreakdown[star.toString()] : null;

      counts[star] = _asInt(value) ?? 0;
    }

    final rawAverage = json['averageRating'];
    final rawMyRating = json['myRating'];

    return TutorRatingSummary(
      averageRating: rawAverage is num
          ? rawAverage.toDouble()
          : double.tryParse(rawAverage?.toString() ?? '') ?? 0,
      totalRatings: _asInt(json['totalRatings']) ?? 0,
      breakdown: counts,
      myRating: rawMyRating == null ? null : _asInt(rawMyRating),
    );
  }
}

List<TutorComment> mergeTutorCommentsForTutor({
  required int requestedTutorId,
  required int displayedTutorId,
  required List<TutorComment> current,
  required List<TutorComment> fetched,
}) {
  if (requestedTutorId != displayedTutorId) return current;

  final byId = <String, TutorComment>{
    for (final comment in current) comment.id: comment,
    for (final comment in fetched) comment.id: comment,
  };
  return byId.values.toList();
}

List<TutorComment>? applyTutorReactionUpdate({
  required int displayedTutorId,
  required List<TutorComment>? comments,
  required TutorReactionUpdate update,
}) {
  if (comments == null || update.tutorId != displayedTutorId) return comments;
  final index = comments.indexWhere(
    (comment) => comment.id == update.commentId,
  );
  if (index < 0) return comments;

  final nextComments = List<TutorComment>.of(comments);
  nextComments[index] = comments[index].withReactionCounts(
    likes: update.likes,
    dislikes: update.dislikes,
  );
  return nextComments;
}

// ───────── models/booking.dart ─────────
enum BookingStatus { pending, accepted, rejected, completed, cancelled }

class Booking {
  final String id, subject, slot;
  final String? note;
  final String? tutorResponse, studentName;
  final int? tutorId;
  final Tutor tutor;
  final DateTime date;
  BookingStatus status;

  Booking({
    required this.id,
    required this.tutor,
    required this.subject,
    required this.date,
    required this.slot,
    this.note,
    this.tutorResponse,
    this.studentName,
    this.tutorId,
    this.status = BookingStatus.pending,
  });

  bool get isUpcoming {
    final today = DateTime.now();
    final d0 = DateTime(today.year, today.month, today.day);
    return (status == BookingStatus.pending ||
            status == BookingStatus.accepted) &&
        !date.isBefore(d0);
  }

  factory Booking.fromJson(Map<String, dynamic> json) {
    final status = switch (json['status']) {
      'accepted' => BookingStatus.accepted,
      'rejected' => BookingStatus.rejected,
      'cancelled' => BookingStatus.cancelled,
      'completed' => BookingStatus.completed,
      _ => BookingStatus.pending,
    };
    final dateValue = json['requested_date']?.toString();
    final date = DateTime.tryParse(dateValue ?? '');
    final id = _asInt(json['id']);
    final tutorId = _asInt(json['tutor_id']);
    final fee = _asDouble(json['monthly_fee']);
    if (date == null || id == null || tutorId == null) {
      throw const FormatException('Invalid booking response.');
    }
    return Booking(
      id: '$id',
      tutorId: tutorId,
      tutor: Tutor(
        id: tutorId,
        name: json['tutor_name']?.toString() ?? 'Tutor',
        area: json['location']?.toString() ?? '',
        subjects: [json['subject']?.toString() ?? 'Not specified'],
        monthlyFee: (fee ?? 0).round(),
        rating: 0,
        profileImageKey: json['profile_image_key']?.toString(),
        cloudProfileImageUrl: json['profile_image_url']?.toString(),
      ),
      subject: json['subject']?.toString() ?? 'Not specified',
      date: date,
      slot: json['requested_time']?.toString() ?? '',
      note: json['message']?.toString(),
      status: status,
      tutorResponse: json['tutor_response']?.toString(),
      studentName: json['student_name']?.toString(),
    );
  }
}

// ───────── models/chat_message.dart ─────────
class ChatMessage {
  final bool fromUser;
  final String text;
  final List<Tutor> tutors;
  const ChatMessage({
    required this.fromUser,
    required this.text,
    this.tutors = const [],
  });
}

// ───────── models/tutor_query.dart ─────────
enum SortOption { bestMatch, rating, feeLow, feeHigh, newest, distance }

const sortLabels = {
  SortOption.bestMatch: 'Default',
  SortOption.rating: 'Highest Rating',
  SortOption.feeLow: 'Lowest Fee',
  SortOption.feeHigh: 'Highest Fee',
  SortOption.newest: 'Newest Tutors',
  SortOption.distance: 'Nearest first',
};

class TutorQuery {
  static const feeFloor = 1000;
  static const feeCeil = 10000;
  static const distanceAny = 10.0;

  String keyword;
  String? subject, area, mode, classLevel;
  int feeMin, feeMax;
  double minRating;
  double? maxDistanceKm;
  bool verifiedOnly;
  bool availableOnly;
  SortOption sort;
  int page;
  final int pageSize;

  TutorQuery({
    this.keyword = '',
    this.subject,
    this.area,
    this.mode,
    this.classLevel,
    this.feeMin = feeFloor,
    this.feeMax = feeCeil,
    this.minRating = 0,
    this.maxDistanceKm,
    this.verifiedOnly = false,
    this.availableOnly = true,
    this.sort = SortOption.bestMatch,
    this.page = 1,
    this.pageSize = 6,
  });

  TutorQuery copy() => TutorQuery(
    keyword: keyword,
    subject: subject,
    area: area,
    mode: mode,
    classLevel: classLevel,
    feeMin: feeMin,
    feeMax: feeMax,
    minRating: minRating,
    maxDistanceKm: maxDistanceKm,
    verifiedOnly: verifiedOnly,
    availableOnly: availableOnly,
    sort: sort,
    page: page,
    pageSize: pageSize,
  );

  bool get hasFee => feeMin != feeFloor || feeMax != feeCeil;

  /// Identifies the request this query sends to the API (used to skip duplicates).
  String get requestKey =>
      '${classLevel ?? ''}|${subject ?? ''}|${area ?? ''}|$mode|$feeMin|$feeMax|$minRating|$availableOnly|$sort|$page|$pageSize';

  /// Filters set in the filter sheet (subject, keyword and sort are separate controls).
  int get activeFilterCount =>
      (area != null ? 1 : 0) +
      (classLevel != null ? 1 : 0) +
      (mode != null ? 1 : 0) +
      (hasFee ? 1 : 0) +
      (minRating > 0 ? 1 : 0) +
      (!availableOnly ? 1 : 0) +
      (maxDistanceKm != null ? 1 : 0) +
      (verifiedOnly ? 1 : 0);
}

class PagedResult<T> {
  final List<T> items;
  final int total, page, pageSize;
  const PagedResult({
    required this.items,
    required this.total,
    required this.page,
    required this.pageSize,
  });

  int get totalPages => total == 0 ? 1 : (total / pageSize).ceil();
}

// ───────── models/user_profile.dart ─────────
class UserProfile {
  final String fullName, username, email, phone, area, grade;
  final String role;
  final String? teachingMode;
  final String? profileImageKey, profileImageUrl;
  const UserProfile({
    required this.fullName,
    required this.username,
    required this.email,
    required this.phone,
    required this.area,
    required this.grade,
    this.role = 'student',
    this.teachingMode,
    this.profileImageKey,
    this.profileImageUrl,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    String readValue(String key, {String fallback = ''}) {
      final value = json[key]?.toString().trim();
      return value == null || value.isEmpty ? fallback : value;
    }

    return UserProfile(
      fullName: readValue('full_name', fallback: 'User'),
      username: readValue('username'),
      email: readValue('email'),
      phone: readValue('phone'),
      area: readValue('area', fallback: 'Not specified'),
      grade: readValue('grade', fallback: 'Not specified'),
      role: readValue('role'),
      teachingMode: _profileTeachingMode(json['teaching_mode']),
      profileImageKey: _asText(json['profile_image_key']),
      profileImageUrl: _asText(json['profile_image_url']),
    );
  }

  String get normalizedRole => role.trim().toLowerCase();
  bool get isTutor => normalizedRole == 'tutor';
  bool get isStudent => normalizedRole == 'student';

  UserProfile copyWith({
    String? fullName,
    String? username,
    String? email,
    String? phone,
    String? area,
    String? grade,
    String? role,
    String? teachingMode,
    String? profileImageKey,
    String? profileImageUrl,
  }) => UserProfile(
    fullName: fullName ?? this.fullName,
    username: username ?? this.username,
    email: email ?? this.email,
    phone: phone ?? this.phone,
    area: area ?? this.area,
    grade: grade ?? this.grade,
    role: role ?? this.role,
    teachingMode: teachingMode ?? this.teachingMode,
    profileImageKey: profileImageKey ?? this.profileImageKey,
    profileImageUrl: profileImageUrl ?? this.profileImageUrl,
  );
}

class AppSettings {
  final bool notifications, emailUpdates;
  final String language;
  const AppSettings({
    this.notifications = true,
    this.emailUpdates = false,
    this.language = 'English',
  });

  AppSettings copyWith({
    bool? notifications,
    bool? emailUpdates,
    String? language,
  }) => AppSettings(
    notifications: notifications ?? this.notifications,
    emailUpdates: emailUpdates ?? this.emailUpdates,
    language: language ?? this.language,
  );
}

// ───────── data/mock_data.dart ─────────
// All sample data lives here. Nothing in this file talks to a server.

const areas = [
  'GEC Circle',
  'Agrabad',
  'Khulshi',
  'Nasirabad',
  'Halishahar',
  'Pahartali',
  'Chawkbazar',
  'Muradpur',
];
const subjects = [
  'Mathematics',
  'Physics',
  'Chemistry',
  'Biology',
  'English',
  'ICT',
  'Accounting',
  'Bangla',
];
const grades = ['Class 6-8', 'SSC', 'HSC', 'O Level', 'A Level', 'University'];
const teachingModes = ['Home', 'Online', 'Both'];
const teachingModeFilterOptions = {
  'Online': 'online',
  'Offline': 'offline',
  'Both': 'both',
};

/// Class levels offered in the filter sheet. These are sent to the API as-is,
/// so they must match the `class_level` values stored in PostgreSQL
/// (the verified example is "Class 9"). Edit this list to match your data.
const classLevels = ['Class 6', 'Class 7', 'Class 8', 'Class 9', 'Class 10'];
const reservedUsernames = {'admin', 'tutor', 'rafiq', 'student01', 'nusrat'};

const demoErrorPassword = 'wrongpass';

const _slots = ['4:00 PM', '5:00 PM', '6:00 PM', '7:00 PM', '8:00 PM'];
const _names = [
  'Rafiq Ahmed',
  'Nusrat Jahan',
  'Tanvir Hasan',
  'Farhana Akter',
  'Imran Hossain',
  'Sadia Rahman',
  'Mahmud Chowdhury',
  'Tasnim Sultana',
  'Arif Uddin',
  'Mitu Barua',
  'Sajid Karim',
  'Rima Das',
];
const _education = [
  'BSc, CUET',
  'MSc, University of Chittagong',
  'BBA, University of Chittagong',
  'MBBS, Chattogram Medical College',
  'BSc, CUET',
  'MA, University of Chittagong',
];

final List<Tutor> mockTutors = List.generate(34, _buildTutor);

Tutor _buildTutor(int i) {
  final s1 = subjects[i % subjects.length];
  final s2 = subjects[(i + 3) % subjects.length];
  final availability = <int, List<String>>{};
  for (var weekday = 1; weekday <= 7; weekday++) {
    if ((weekday + i) % 3 == 0) continue;
    final count = 2 + (weekday + i) % 3;
    final start = (weekday + i) % 2;
    final end = start + count > _slots.length ? _slots.length : start + count;
    availability[weekday] = _slots.sublist(start, end);
  }
  return Tutor(
    id: i,
    name: _names[i % _names.length],
    area: areas[i % areas.length],
    classLevel: classLevels[i % classLevels.length],
    mode: teachingModes[i % 3],
    education: _education[i % _education.length],
    bio:
        'Teaches $s1 and $s2 with a focus on concept clarity and exam practice. '
        'Shares a short progress note with guardians every week.',
    subjects: [s1, s2],
    monthlyFee: (300 + (i * 70) % 900) * 8,
    experienceYears: 1 + i % 9,
    reviewCount: 8 + (i * 7) % 90,
    sampleMatch: 70 + (i * 11) % 29,
    rating: (36 + (i * 3) % 14) / 10,
    distanceKm: (6 + (i * 7) % 90) / 10,
    verified: i % 4 != 3,
    availability: availability,
    isSample: true,
  );
}

List<TutorComment> seedComments(int tutorId) {
  final now = DateTime.now();
  return [
    TutorComment(
      id: 'c${tutorId}_1',
      author: 'Sadman',
      text: 'Explains hard chapters very clearly. My results improved in two months.',
      createdAt: now.subtract(const Duration(days: 3)),
      likes: 12,
      dislikes: 1,
    ),
    TutorComment(
      id: 'c${tutorId}_2',
      author: 'Ishrat',
      text: 'Always on time and shares practice sheets after every class.',
      createdAt: now.subtract(const Duration(days: 9)),
      likes: 8,
    ),
  ];
}

UserProfile seedProfile() => const UserProfile(
  fullName: 'Student User',
  username: 'student01',
  email: 'student@example.com',
  phone: '1712345678',
  area: 'Khulshi',
  grade: 'HSC',
  role: 'student',
);

// ───────── services/service_interfaces.dart ─────────
// Contracts the UI depends on. To connect a real backend later, write a class
// that implements each interface (e.g. RestAuthService) and swap it in
// lib/services/services.dart. No screen needs to change.

/// Error with a message that is safe to show to the user.
class ServiceException implements Exception {
  final String message;
  final int? statusCode;
  final int? retryAfterSeconds;
  const ServiceException(
    this.message, {
    this.statusCode,
    this.retryAfterSeconds,
  });
  @override
  String toString() => message;
}

enum OtpChannel { email, phone }

class RegistrationData {
  final String role, fullName, username, email, phone, password, area;
  final String? firebasePhoneIdToken;
  final String? grade, teachingMode, tutorSubjects, tutorClassLevels;
  final int? monthlyFee;
  const RegistrationData({
    required this.role,
    required this.fullName,
    required this.username,
    required this.email,
    required this.phone,
    required this.password,
    required this.area,
    this.firebasePhoneIdToken,
    this.grade,
    this.teachingMode,
    this.tutorSubjects,
    this.tutorClassLevels,
    this.monthlyFee,
  });
}

abstract class AuthService {
  Future<void> login({required String identifier, required String password});
  Future<void> register(RegistrationData data);
  Future<void> logout();
  Future<bool> isUsernameAvailable(String username);
  Future<void> requestOtp({
    required OtpChannel channel,
    required String target,
  });
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  });
  Future<String?> phoneVerificationIdToken({required String target}) async =>
      null;
  Stream<String> get phoneVerificationUpdates => const Stream<String>.empty();
}

abstract class TutorService {
  Future<List<Tutor>> topRated({int limit = 4});
  Future<List<TutorRecommendation>> recommendations({
    String? subject,
    int? maxFee,
  });
  Future<PagedResult<Tutor>> search(TutorQuery query);
  Future<Tutor?> myTutorProfile();
  Future<Tutor> updateMyTutorProfile(TutorProfileUpdate profile);
  Future<TutorProfileImage> uploadMyProfileImage({
    required Uint8List bytes,
    required String filename,
    bool isTutor = true,
  });
  Future<bool> deleteMyProfileImage({bool isTutor = true});
  Future<List<TutorComment>> comments(int tutorId);
  Future<TutorComment> addComment(int tutorId, String text);
  Future<TutorComment> react(int tutorId, String commentId, Reaction reaction);
  Future<int?> myRating(int tutorId);
  Future<TutorRatingSummary> ratingSummary(int tutorId);
  Future<void> rate(int tutorId, int stars);

  // Update the logged-in tutor's map location.
  Future<void> updateMyLocation({
    required double latitude,
    required double longitude,
  });
}

abstract class BookingService {
  /// Increments whenever bookings change, so lists can refresh.
  ValueListenable<int> get revision;
  Future<List<Booking>> list();
  Future<Booking> create({
    required Tutor tutor,
    required String subject,
    required DateTime date,
    required String slot,
    String? note,
  });
  Future<void> cancel(String bookingId);
  Future<void> respond(
    String bookingId,
    BookingStatus status, {
    String? message,
  });
}

abstract class ChatService {
  String get welcome;
  Future<ChatMessage> reply(String text);
}

abstract class ProfileService {
  Future<UserProfile> getProfile();
  Future<UserProfile> updateProfile(UserProfile profile);
  Future<AppSettings> getSettings();
  Future<void> saveSettings(AppSettings settings);
}

enum ReportKind {
  tutors(
    'Tutor Report',
    'Tutor profile details and availability.',
    '/api/reports/tutors.pdf',
    'smarttutor-tutors.pdf',
  ),
  student(
    'Student Report',
    'Your account and registration information.',
    '/api/reports/students/me.pdf',
    'smarttutor-student.pdf',
  ),
  bookings(
    'Booking Report',
    'Booking details visible to your account.',
    '/api/reports/bookings.pdf',
    'smarttutor-bookings.pdf',
  ),
  monthlyBookings(
    'Monthly Booking Summary',
    'Your booking totals by month and status.',
    '/api/reports/bookings/monthly-summary.pdf',
    'smarttutor-monthly-bookings.pdf',
  );

  const ReportKind(this.title, this.description, this.endpoint, this.filename);

  final String title;
  final String description;
  final String endpoint;
  final String filename;
}

class ReportPdf {
  final String filename;
  final Uint8List bytes;

  const ReportPdf({required this.filename, required this.bytes});
}

abstract class ReportsService {
  Future<ReportPdf> generate(ReportKind kind);
}

String? _profileTeachingMode(Object? value) =>
    switch (value?.toString().trim().toLowerCase()) {
      'home' || 'offline' => 'Home',
      'online' => 'Online',
      'both' => 'Both',
      _ => null,
    };

// ───────── services/mock_services.dart ─────────
// In-memory demo implementations. No network, no real accounts.

Future<void> _delay([int ms = 500]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

class RestAuthService implements AuthService {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  FirebaseAuth get _auth => FirebaseAuth.instance;
  final StreamController<String> _phoneVerificationUpdates =
      StreamController<String>.broadcast();

  String? token;
  String? _phoneVerificationId;
  String? _phoneVerificationTarget;
  String? _verifiedFirebasePhone;
  String? _verifiedFirebaseIdToken;
  int? _firebaseResendToken;

  @override
  Stream<String> get phoneVerificationUpdates =>
      _phoneVerificationUpdates.stream;

  Future<void> restoreToken() async {
    token = await _storage.read(key: 'auth_token');
  }

  Future<Map<String, dynamic>> getCurrentUser() async {
    if (token == null || token!.isEmpty) {
      await restoreToken();
    }

    final currentToken = token;

    if (currentToken == null || currentToken.isEmpty) {
      throw const ServiceException('Please log in to view your profile.');
    }

    try {
      final response = await http
          .get(
            ApiConfig.uri('/api/auth/me'),
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer $currentToken',
            },
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid response received from server.');
      }

      if (response.statusCode == 401) {
        await _storage.delete(key: 'auth_token');
        token = null;

        throw const ServiceException(
          'Your session has expired. Please log in again.',
        );
      }

      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          decoded['success'] == true) {
        final user = decoded['user'];

        if (user is Map<String, dynamic>) {
          return user;
        }

        throw const ServiceException(
          'User profile was missing from the server response.',
        );
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Failed to load your profile.',
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'Server response timed out. Please try again.',
      );
    } on FormatException {
      throw const ServiceException(
        'Invalid server response. Please check the backend.',
      );
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  Future<Map<String, dynamic>> updateCurrentUser(UserProfile profile) async {
    if (token == null) {
      await restoreToken();
    }

    final currentToken = token;

    if (currentToken == null || currentToken.isEmpty) {
      throw const ServiceException(
        'Please log in again to update your profile.',
      );
    }

    try {
      final response = await http
          .put(
            ApiConfig.uri('/api/auth/me'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $currentToken',
            },
            body: jsonEncode({
              'full_name': profile.fullName.trim(),
              'username': profile.username.trim(),
              'email': profile.email.trim(),
              'phone': profile.phone.trim(),
              'area': profile.area.trim(),
              if (profile.isStudent) 'grade': profile.grade.trim(),
              if (profile.isTutor && profile.teachingMode != null)
                'teaching_mode': profile.teachingMode!.toLowerCase(),
            }),
          )
          .timeout(const Duration(seconds: 15));

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException(
          'Invalid response received from the server.',
        );
      }

      if (response.statusCode == 401) {
        await _storage.delete(key: 'auth_token');
        token = null;

        throw const ServiceException(
          'Your session has expired. Please log in again.',
        );
      }

      if (response.statusCode != 200 || decoded['success'] != true) {
        throw ServiceException(
          decoded['message']?.toString() ?? 'Failed to update profile.',
        );
      }

      final user = decoded['user'];

      if (user is! Map<String, dynamic>) {
        throw const ServiceException(
          'The updated profile was not returned by the server.',
        );
      }

      return Map<String, dynamic>.from(user);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on FormatException {
      throw const ServiceException('The server returned an invalid response.');
    }
  }

  Future<Map<String, dynamic>> getCurrentSettings() async {
    if (token == null || token!.isEmpty) {
      await restoreToken();
    }

    final currentToken = token;

    if (currentToken == null || currentToken.isEmpty) {
      throw const ServiceException('Please log in to view your settings.');
    }

    try {
      final response = await http
          .get(
            ApiConfig.uri('/api/settings'),
            headers: {
              'Accept': 'application/json',
              'Authorization': 'Bearer $currentToken',
            },
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid settings response from server.');
      }

      if (response.statusCode == 401) {
        await _storage.delete(key: 'auth_token');
        token = null;
        throw const ServiceException(
          'Your session has expired. Please log in again.',
        );
      }

      if (response.statusCode == 200 && decoded['success'] == true) {
        final settings = decoded['settings'];

        if (settings is Map<String, dynamic>) {
          return Map<String, dynamic>.from(settings);
        }

        throw const ServiceException('Settings are missing from the response.');
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Failed to load settings.',
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException('Server timed out while loading settings.');
    } on FormatException {
      throw const ServiceException('The server returned an invalid response.');
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  Future<void> saveCurrentSettings(AppSettings settings) async {
    if (token == null || token!.isEmpty) {
      await restoreToken();
    }

    final currentToken = token;

    if (currentToken == null || currentToken.isEmpty) {
      throw const ServiceException('Please log in to save your settings.');
    }

    try {
      final response = await http
          .put(
            ApiConfig.uri('/api/settings'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $currentToken',
            },
            body: jsonEncode({
              'notifications': settings.notifications,
              'emailUpdates': settings.emailUpdates,
              'language': settings.language,
            }),
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid settings response from server.');
      }

      if (response.statusCode == 401) {
        await _storage.delete(key: 'auth_token');
        token = null;
        throw const ServiceException(
          'Your session has expired. Please log in again.',
        );
      }

      if (response.statusCode == 200 && decoded['success'] == true) {
        return;
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Failed to save settings.',
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException('Server timed out while saving settings.');
    } on FormatException {
      throw const ServiceException('The server returned an invalid response.');
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = await http
          .post(
            ApiConfig.uri(path),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid response received from server.');
      }

      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          decoded['success'] == true) {
        return decoded;
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Request failed. Please try again.',
        statusCode: response.statusCode,
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'Server response timed out. Please try again.',
      );
    } on FormatException {
      throw const ServiceException(
        'Invalid server response. Please check the backend.',
      );
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  @override
  Future<void> register(RegistrationData data) async {
    final result = await _post('/api/auth/register', {
      'full_name': data.fullName,
      'username': data.username,
      'email': data.email,
      'phone': data.phone,
      'firebase_phone_id_token': data.firebasePhoneIdToken,
      'password': data.password,
      'role': data.role,
      'area': data.area,
      'grade': data.grade,
      'teachingMode': data.teachingMode,
      'tutor_subjects': data.tutorSubjects,
      'tutor_class_levels': data.tutorClassLevels,
      'monthly_fee': data.monthlyFee,
    });

    final receivedToken = result['token']?.toString();

    if (receivedToken == null || receivedToken.isEmpty) {
      throw const ServiceException(
        'Registration succeeded, but the server did not return a login token.',
      );
    }

    token = receivedToken;

    await _storage.write(key: 'auth_token', value: receivedToken);
  }

  @override
  Future<void> login({
    required String identifier,
    required String password,
  }) async {
    final result = await _post('/api/auth/login', {
      'email': identifier.trim(),
      'password': password,
    });

    token = result['token']?.toString();

    if (token == null || token!.isEmpty) {
      throw const ServiceException(
        'Login succeeded, but the server did not return a token.',
      );
    }

    await _storage.write(key: 'auth_token', value: token);
  }

  @override
  Future<void> logout() async {
    await _storage.delete(key: 'auth_token');
    token = null;
  }

  @override
  Future<bool> isUsernameAvailable(String username) async {
    final normalizedUsername = username.trim();

    if (Validators.username(normalizedUsername) != null) {
      return false;
    }

    try {
      final uri = ApiConfig.uri('/api/auth/check-username')
          .replace(queryParameters: {'username': normalizedUsername});

      final response = await http
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (response.statusCode == 200 &&
          decoded is Map<String, dynamic> &&
          decoded['success'] == true &&
          decoded['available'] is bool) {
        return decoded['available'] as bool;
      }

      throw const ServiceException(
        'Unable to verify username. Please try again.',
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'Username check timed out. Please try again.',
      );
    } on FormatException {
      throw const ServiceException('Invalid response while checking username.');
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server to check username.',
      );
    }
  }

  @override
  Future<void> requestOtp({
    required OtpChannel channel,
    required String target,
  }) async {
    if (channel == OtpChannel.phone) {
      await _requestFirebasePhoneOtp(target);
      return;
    }

    final normalizedTarget = target.trim().toLowerCase();

    try {
      final response = await http
          .post(
            ApiConfig.uri('/api/auth/request-email-otp'),
            headers: {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'email': normalizedTarget}),
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid response received from server.');
      }

      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          decoded['success'] == true) {
        return;
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Could not send verification code.',
        statusCode: response.statusCode,
        retryAfterSeconds: decoded['retry_after_seconds'] is num
            ? (decoded['retry_after_seconds'] as num).toInt()
            : null,
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException('Request timed out. Please try again.');
    } on FormatException {
      throw const ServiceException('Invalid response from server.');
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  @override
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  }) async {
    if (channel == OtpChannel.phone) {
      return _confirmFirebasePhoneOtp(target, code);
    }

    final normalizedTarget = target.trim().toLowerCase();

    try {
      final response = await http
          .post(
            ApiConfig.uri('/api/auth/verify-email-otp'),
            headers: {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'email': normalizedTarget, 'code': code.trim()}),
          )
          .timeout(ApiConfig.requestTimeout);

      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException('Invalid response received from server.');
      }

      if (response.statusCode >= 200 &&
          response.statusCode < 300 &&
          decoded['success'] == true) {
        return true;
      }

      throw ServiceException(
        decoded['message']?.toString() ?? 'Invalid or expired OTP.',
        statusCode: response.statusCode,
      );
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException('Verification timed out. Please try again.');
    } on FormatException {
      throw const ServiceException('Invalid response from server.');
    } catch (_) {
      throw const ServiceException(
        'Cannot connect to server. Check your connection and backend.',
      );
    }
  }

  @override
  Future<String?> phoneVerificationIdToken({required String target}) async {
    final normalized = Validators.phoneE164(target);
    if (normalized == null || normalized != _verifiedFirebasePhone) return null;
    return _verifiedFirebaseIdToken;
  }

  Future<void> _requestFirebasePhoneOtp(String target) async {
    final phoneNumber = Validators.phoneE164(target);
    if (phoneNumber == null) {
      throw const ServiceException(
        'Enter a valid Bangladesh mobile number, like 17XXXXXXXX.',
      );
    }

    if (_phoneVerificationTarget != phoneNumber) {
      _firebaseResendToken = null;
    }
    _phoneVerificationTarget = phoneNumber;
    _phoneVerificationId = null;
    _verifiedFirebasePhone = null;
    _verifiedFirebaseIdToken = null;
    final callback = Completer<void>();

    try {
      await _auth.verifyPhoneNumber(
        phoneNumber: phoneNumber,
        timeout: const Duration(seconds: 60),
        forceResendingToken: _firebaseResendToken,
        verificationCompleted: (credential) async {
          try {
            await _completeFirebasePhoneCredential(credential, phoneNumber);
            if (!callback.isCompleted) callback.complete();
          } on ServiceException catch (error) {
            if (!callback.isCompleted) callback.completeError(error);
          } on FirebaseAuthException catch (error) {
            if (!callback.isCompleted) {
              callback.completeError(_firebasePhoneError(error));
            }
          } catch (_) {
            if (!callback.isCompleted) {
              callback.completeError(
                const ServiceException(
                  'Could not complete Firebase phone verification.',
                ),
              );
            }
          }
        },
        verificationFailed: (error) {
          if (!callback.isCompleted) {
            callback.completeError(_firebasePhoneError(error));
          }
        },
        codeSent: (verificationId, resendToken) {
          _phoneVerificationId = verificationId;
          _firebaseResendToken = resendToken;
          if (!callback.isCompleted) callback.complete();
        },
        codeAutoRetrievalTimeout: (verificationId) {
          _phoneVerificationId = verificationId;
          if (!callback.isCompleted) callback.complete();
        },
      );
      await callback.future;
    } on ServiceException {
      rethrow;
    } on FirebaseAuthException catch (error) {
      throw _firebasePhoneError(error);
    } catch (_) {
      throw const ServiceException(
        'Could not send the SMS code. Check your connection and try again.',
      );
    }
  }

  Future<bool> _confirmFirebasePhoneOtp(String target, String code) async {
    final phoneNumber = Validators.phoneE164(target);
    if (phoneNumber == null || phoneNumber != _phoneVerificationTarget) {
      throw const ServiceException(
        'Phone number changed. Request a new verification code.',
      );
    }
    if (_verifiedFirebaseIdToken != null &&
        _verifiedFirebasePhone == phoneNumber) {
      return true;
    }
    final verificationId = _phoneVerificationId;
    if (verificationId == null) {
      throw const ServiceException(
        'The verification session expired. Request a new code.',
      );
    }

    try {
      final credential = PhoneAuthProvider.credential(
        verificationId: verificationId,
        smsCode: code.trim(),
      );
      await _completeFirebasePhoneCredential(credential, phoneNumber);
      return true;
    } on ServiceException {
      rethrow;
    } on FirebaseAuthException catch (error) {
      throw _firebasePhoneError(error);
    } catch (_) {
      throw const ServiceException(
        'Could not verify the code. Check your connection and try again.',
      );
    }
  }

  Future<void> _completeFirebasePhoneCredential(
    PhoneAuthCredential credential,
    String expectedPhone,
  ) async {
    final result = await _auth.signInWithCredential(credential);
    final user = result.user;
    late final String idToken;
    try {
      final verifiedPhone = Validators.phoneE164(user?.phoneNumber);
      if (user == null || verifiedPhone != expectedPhone) {
        throw const ServiceException(
          'Firebase verified a different phone number. Start verification again.',
        );
      }
      final receivedToken = await user.getIdToken(true);
      if (receivedToken == null || receivedToken.isEmpty) {
        throw const ServiceException(
          'Could not obtain the Firebase phone verification token.',
        );
      }
      idToken = receivedToken;
    } finally {
      await _auth.signOut();
    }
    _verifiedFirebasePhone = expectedPhone;
    _verifiedFirebaseIdToken = idToken;
    _phoneVerificationId = null;
    _phoneVerificationUpdates.add(expectedPhone);
    await _auth.signOut();
  }

  ServiceException _firebasePhoneError(FirebaseAuthException error) {
    debugPrint(
      'Firebase phone auth error: code=${error.code}, message=${error.message}, projectId=${Firebase.app().options.projectId}',
    );
    final message = switch (error.code) {
      'invalid-phone-number' =>
        'Firebase rejected this phone number. Check the number and try again.',
      'invalid-verification-code' =>
        'The SMS code is incorrect. Check it and try again.',
      'session-expired' =>
        'The SMS code expired. Request a new verification code.',
      'too-many-requests' || 'quota-exceeded' =>
        'SMS quota or rate limit exceeded. Please try again later.',
      'network-request-failed' =>
        'Network error while contacting Firebase. Check your connection.',
      'operation-not-allowed' =>
        'Phone Authentication is not enabled for this Firebase project.',
      'captcha-check-failed' || 'missing-client-identifier' => 'Firebase could not verify this app. Check the Firebase Android configuration.',
      _ => 'Firebase phone verification failed. Please try again.',
    };
    return ServiceException(message);
  }
}

class MockAuthService implements AuthService {
  @override
  Future<void> login({
    required String identifier,
    required String password,
  }) async {
    await _delay(900);
    if (password == demoErrorPassword) {
      throw const ServiceException(
        'Unable to sign in with those details. Please try again.',
      );
    }
  }

  @override
  Future<void> register(RegistrationData data) => _delay(1000);

  @override
  Future<void> logout() => _delay(300);

  @override
  Future<bool> isUsernameAvailable(String username) async {
    await _delay(600);
    return !reservedUsernames.contains(username.trim().toLowerCase());
  }

  @override
  Future<void> requestOtp({
    required OtpChannel channel,
    required String target,
  }) async {
    throw const ServiceException(
      'Verification code delivery is unavailable in offline mode.',
    );
  }

  @override
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  }) async {
    throw const ServiceException(
      'Verification is unavailable in offline mode.',
    );
  }

  @override
  Future<String?> phoneVerificationIdToken({required String target}) async =>
      null;

  @override
  Stream<String> get phoneVerificationUpdates => const Stream<String>.empty();
}

class MockTutorService implements TutorService {
  final Map<int, List<TutorComment>> _comments = {};
  final Map<int, int> _ratings = {};
  @override
  Future<void> updateMyLocation({
    required double latitude,
    required double longitude,
  }) async {
    await _delay(300);
  }

  List<TutorComment> _commentsFor(int id) =>
      _comments.putIfAbsent(id, () => seedComments(id));

  @override
  Future<List<Tutor>> topRated({int limit = 4}) async {
    await _delay(500);
    final list = [...mockTutors]..sort((a, b) => b.rating.compareTo(a.rating));
    return list.take(limit).toList();
  }

  @override
  Future<List<TutorRecommendation>> recommendations({
    String? subject,
    int? maxFee,
  }) async => [];

  @override
  Future<Tutor?> myTutorProfile() async => null;

  @override
  Future<Tutor> updateMyTutorProfile(TutorProfileUpdate profile) async =>
      throw const ServiceException(
        'Tutor profile updates are available only with a connected account.',
      );

  @override
  Future<TutorProfileImage> uploadMyProfileImage({
    required Uint8List bytes,
    required String filename,
    bool isTutor = true,
  }) async => throw const ServiceException(
    'Profile image upload is available only with a connected account.',
  );

  @override
  Future<bool> deleteMyProfileImage({bool isTutor = true}) async =>
      throw const ServiceException(
        'Profile image removal is available only with a connected account.',
      );

  @override
  Future<PagedResult<Tutor>> search(TutorQuery q) async {
    await _delay(450);
    final kw = q.keyword.trim().toLowerCase();
    if (kw == 'error') {
      throw const ServiceException(
        'Unable to load tutors right now. Please try again.',
      );
    }
    final list = mockTutors.where((t) {
      if (kw.isNotEmpty &&
          !('${t.name} ${t.subjects.join(' ')} ${t.area} ${t.education ?? ''}')
              .toLowerCase()
              .contains(kw)) {
        return false;
      }
      if (q.subject != null && !t.subjects.contains(q.subject)) return false;
      if (q.area != null && t.area != q.area) return false;
      if (q.classLevel != null && t.classLevel != q.classLevel) return false;
      if (q.mode != null) {
        final tutorMode = t.mode?.trim().toLowerCase();
        final matchesMode = switch (q.mode) {
          'online' => tutorMode == 'online' || tutorMode == 'both',
          'offline' =>
            tutorMode == 'home' ||
                tutorMode == 'offline' ||
                tutorMode == 'both',
          'both' =>
            tutorMode == 'online' ||
                tutorMode == 'home' ||
                tutorMode == 'offline' ||
                tutorMode == 'both',
          _ => false,
        };
        if (!matchesMode) return false;
      }
      if (q.availableOnly && !t.isAvailable) return false;
      if (t.monthlyFee < q.feeMin || t.monthlyFee > q.feeMax) return false;
      if (t.rating < q.minRating) return false;
      if (q.maxDistanceKm != null && (t.distanceKm ?? 0) > q.maxDistanceKm!) {
        return false;
      }
      if (q.verifiedOnly && !t.verified) return false;
      return true;
    }).toList();

    switch (q.sort) {
      case SortOption.bestMatch:
        list.sort((a, b) => (b.sampleMatch ?? 0).compareTo(a.sampleMatch ?? 0));
      case SortOption.rating:
        list.sort((a, b) => b.rating.compareTo(a.rating));
      case SortOption.feeLow:
        list.sort((a, b) => a.monthlyFee.compareTo(b.monthlyFee));
      case SortOption.feeHigh:
        list.sort((a, b) => b.monthlyFee.compareTo(a.monthlyFee));
      case SortOption.newest:
        list.sort((a, b) => b.id.compareTo(a.id));
      case SortOption.distance:
        list.sort((a, b) => (a.distanceKm ?? 0).compareTo(b.distanceKm ?? 0));
    }

    final start = (q.page - 1) * q.pageSize;
    final items = start >= list.length
        ? <Tutor>[]
        : list.sublist(start, min(start + q.pageSize, list.length));
    return PagedResult(
      items: items,
      total: list.length,
      page: q.page,
      pageSize: q.pageSize,
    );
  }

  @override
  Future<List<TutorComment>> comments(int tutorId) async {
    await _delay(450);
    return List.of(_commentsFor(tutorId));
  }

  @override
  Future<TutorComment> addComment(int tutorId, String text) async {
    await _delay(400);
    final c = TutorComment(
      id: 'local_${DateTime.now().microsecondsSinceEpoch}',
      author: 'You',
      text: text,
      createdAt: DateTime.now(),
    );
    _commentsFor(tutorId).insert(0, c);
    return c;
  }

  @override
  Future<TutorComment> react(
    int tutorId,
    String commentId,
    Reaction reaction,
  ) async {
    await _delay(200);
    final c = _commentsFor(tutorId).firstWhere((c) => c.id == commentId);
    if (c.mine == Reaction.like) c.likes--;
    if (c.mine == Reaction.dislike) c.dislikes--;
    if (c.mine == reaction) {
      c.mine = null;
    } else {
      c.mine = reaction;
      if (reaction == Reaction.like) {
        c.likes++;
      } else {
        c.dislikes++;
      }
    }
    return c;
  }

  @override
  Future<int?> myRating(int tutorId) async => _ratings[tutorId];
  @override
  Future<TutorRatingSummary> ratingSummary(int tutorId) async {
    await _delay(300);

    final rating = _ratings[tutorId];
    final breakdown = <int, int>{for (var star = 1; star <= 5; star++) star: 0};

    if (rating != null) {
      breakdown[rating] = 1;
    }

    return TutorRatingSummary(
      averageRating: rating?.toDouble() ?? 0,
      totalRatings: rating == null ? 0 : 1,
      breakdown: breakdown,
      myRating: rating,
    );
  }

  @override
  Future<void> rate(int tutorId, int stars) async {
    await _delay(400);
    _ratings[tutorId] = stars;
  }
}

class MockBookingService implements BookingService {
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  late final List<Booking> _items = _seed();

  List<Booking> _seed() {
    final now = DateTime.now();
    DateTime day(int offset) =>
        DateTime(now.year, now.month, now.day).add(Duration(days: offset));
    return [
      Booking(
        id: 'b1',
        tutor: mockTutors[0],
        subject: mockTutors[0].subjects.first,
        date: day(3),
        slot: '5:00 PM',
        status: BookingStatus.accepted,
      ),
      Booking(
        id: 'b2',
        tutor: mockTutors[4],
        subject: mockTutors[4].subjects.first,
        date: day(5),
        slot: '6:00 PM',
      ),
      Booking(
        id: 'b3',
        tutor: mockTutors[7],
        subject: mockTutors[7].subjects.first,
        date: day(-7),
        slot: '4:00 PM',
        status: BookingStatus.completed,
      ),
    ];
  }

  @override
  ValueListenable<int> get revision => _revision;

  @override
  Future<List<Booking>> list() async {
    await _delay(450);
    return List.of(_items);
  }

  @override
  Future<Booking> create({
    required Tutor tutor,
    required String subject,
    required DateTime date,
    required String slot,
    String? note,
  }) async {
    await _delay(800);
    final b = Booking(
      id: 'b_${DateTime.now().microsecondsSinceEpoch}',
      tutor: tutor,
      subject: subject,
      date: date,
      slot: slot,
      note: note,
    );
    _items.insert(0, b);
    _revision.value++;
    return b;
  }

  @override
  Future<void> cancel(String bookingId) async {
    await _delay(500);
    _items.firstWhere((b) => b.id == bookingId).status =
        BookingStatus.cancelled;
    _revision.value++;
  }

  @override
  Future<void> respond(
    String bookingId,
    BookingStatus status, {
    String? message,
  }) async {
    await _delay(300);
    final booking = _items.firstWhere((item) => item.id == bookingId);
    booking.status = status;
    _revision.value++;
  }
}

class RestBookingService implements BookingService {
  RestBookingService({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  @override
  ValueListenable<int> get revision => _revision;

  Future<Map<String, String>> _headers({bool json = false}) async {
    final auth = Services.auth;
    if (auth is! RestAuthService)
      throw const ServiceException('Please log in to continue.');
    if (auth.token == null || auth.token!.isEmpty) await auth.restoreToken();
    final token = auth.token;
    if (token == null || token.isEmpty)
      throw const ServiceException(
        'Your session has expired. Please log in again.',
      );
    return {
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    try {
      final uri = ApiConfig.uri(path);
      final headers = await _headers(json: body != null);
      final response = switch (method) {
        'POST' =>
          await _client
              .post(uri, headers: headers, body: jsonEncode(body))
              .timeout(ApiConfig.requestTimeout),
        'PATCH' =>
          await _client
              .patch(uri, headers: headers, body: jsonEncode(body))
              .timeout(ApiConfig.requestTimeout),
        _ =>
          await _client
              .get(uri, headers: headers)
              .timeout(ApiConfig.requestTimeout),
      };
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>)
        throw const ServiceException(
          'The server sent an unexpected booking response.',
        );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        if (decoded['code'] == 'TUTOR_PROFILE_UNOWNED') {
          throw const ServiceException(
            'Booking is temporarily unavailable for this tutor. Please choose another tutor.',
          );
        }
        final message = decoded['message'];
        throw ServiceException(
          message is String
              ? message
              : 'Booking request failed (HTTP ${response.statusCode}).',
        );
      }
      return decoded;
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on FormatException {
      throw const ServiceException(
        'The server sent an unreadable booking response.',
      );
    } on ServiceException {
      rethrow;
    } catch (_) {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  Booking _parseBooking(Map<String, dynamic> json) {
    try {
      return Booking.fromJson(json);
    } on FormatException {
      throw const ServiceException(
        'Invalid booking data received from server.',
      );
    }
  }

  @override
  Future<List<Booking>> list() async {
    final result = await _request('GET', '/api/bookings/my');
    final items = result['bookings'];
    if (result['success'] != true || items is! List)
      throw const ServiceException('Invalid bookings response from server.');
    return items
        .map((item) => _parseBooking(Map<String, dynamic>.from(item as Map)))
        .toList();
  }

  @override
  Future<Booking> create({
    required Tutor tutor,
    required String subject,
    required DateTime date,
    required String slot,
    String? note,
  }) async {
    final result = await _request(
      'POST',
      '/api/bookings',
      body: {
        'tutor_id': tutor.id,
        'subject': subject,
        'requested_date':
            '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
        'requested_time': slot,
        'message': note,
      },
    );
    final booking = result['booking'];
    if (result['success'] != true || booking is! Map)
      throw const ServiceException('Invalid booking response from server.');
    _revision.value++;
    return _parseBooking(Map<String, dynamic>.from(booking));
  }

  @override
  Future<void> cancel(String bookingId) async {
    await _request('PATCH', '/api/bookings/$bookingId/cancel', body: const {});
    _revision.value++;
  }

  @override
  Future<void> respond(
    String bookingId,
    BookingStatus status, {
    String? message,
  }) async {
    if (status != BookingStatus.accepted && status != BookingStatus.rejected) {
      throw const ServiceException('Choose accept or reject for this request.');
    }
    await _request(
      'PATCH',
      '/api/bookings/$bookingId/respond',
      body: {'status': status.name, 'tutor_response': message},
    );
    _revision.value++;
  }
}

class RestChatService implements ChatService {
  RestChatService({http.Client? client}) : _client = client ?? http.Client();

  static const int maxMessageLength = 1200;
  static const Duration _requestTimeout = Duration(seconds: 150);

  final http.Client _client;

  @override
  String get welcome =>
      'Hi! I can explain SmartTutor and help find tutors by class, subject, '
      'location, and monthly budget. You can ask in English or Bangla.';

  @override
  Future<ChatMessage> reply(String text) async {
    final message = text.trim();
    if (message.isEmpty) {
      throw const ServiceException('Enter a message for the assistant.');
    }
    if (message.runes.length > maxMessageLength) {
      throw const ServiceException(
        'Your message is too long. Please keep it to 1,200 characters or fewer.',
      );
    }

    try {
      final auth = Services.auth;
      if (auth is! RestAuthService) {
        throw const ServiceException('Please log in to use the assistant.');
      }
      if (auth.token == null || auth.token!.isEmpty) {
        await auth.restoreToken();
      }
      final token = auth.token;
      if (token == null || token.isEmpty) {
        throw const ServiceException(
          'Your session has expired. Please log in again.',
        );
      }

      final response = await _client
          .post(
            ApiConfig.uri('/api/assistant/chat'),
            headers: {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({'message': message}),
          )
          .timeout(_requestTimeout);
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const ServiceException(
          'The assistant returned an unexpected response.',
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final code = decoded['code'];
        if (code == 'ASSISTANT_UNAVAILABLE') {
          throw const ServiceException(
            'SmartTutor Assistant is temporarily unavailable. Please try again later.',
          );
        }
        if (code == 'TUTOR_SEARCH_UNAVAILABLE') {
          throw const ServiceException(
            'Tutor listings are temporarily unavailable. Please try again later.',
          );
        }
        if (response.statusCode == 401) {
          throw const ServiceException(
            'Your session has expired. Please log in again.',
          );
        }
        throw ServiceException(
          decoded['message'] is String
              ? decoded['message'] as String
              : 'The assistant could not complete your request.',
        );
      }

      final answer = decoded['answer'];
      final tutorData = decoded['tutors'];
      if (decoded['success'] != true ||
          answer is! String ||
          tutorData is! List) {
        throw const ServiceException(
          'The assistant returned an incomplete response.',
        );
      }

      final tutors = <Tutor>[];
      for (final item in tutorData) {
        if (item is! Map) {
          throw const ServiceException(
            'The assistant returned invalid tutor data.',
          );
        }
        try {
          tutors.add(Tutor.fromJson(Map<String, dynamic>.from(item)));
        } on FormatException {
          throw const ServiceException(
            'The assistant returned invalid tutor data.',
          );
        }
      }
      return ChatMessage(fromUser: false, text: answer, tutors: tutors);
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'The assistant took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw const ServiceException(
        'Could not reach SmartTutor Assistant. Check your connection and try again.',
      );
    } on FormatException {
      throw const ServiceException(
        'The assistant returned an unreadable response.',
      );
    } catch (_) {
      throw const ServiceException(
        'SmartTutor Assistant could not complete your request.',
      );
    }
  }
}

class MockProfileService implements ProfileService {
  UserProfile _profile = seedProfile();
  AppSettings _settings = const AppSettings();

  @override
  Future<UserProfile> getProfile() async {
    await _delay(300);
    return _profile;
  }

  @override
  Future<UserProfile> updateProfile(UserProfile profile) async {
    await _delay(800);
    _profile = profile;
    return _profile;
  }

  @override
  Future<AppSettings> getSettings() async {
    await _delay(200);
    return _settings;
  }

  @override
  Future<void> saveSettings(AppSettings settings) async {
    await _delay(300);
    _settings = settings;
  }
}

// ───────── services/tutor_api_service.dart ─────────

/// Loads and updates the signed-in user's profile and settings through the backend.
class RestProfileService implements ProfileService {
  @override
  Future<UserProfile> getProfile() async {
    final auth = Services.auth;

    if (auth is! RestAuthService) {
      throw const ServiceException(
        'Profile service is not configured correctly.',
      );
    }

    final data = await auth.getCurrentUser();

    return UserProfile.fromJson(data);
  }

  @override
  Future<UserProfile> updateProfile(UserProfile profile) async {
    final auth = Services.auth;

    if (auth is! RestAuthService) {
      throw const ServiceException(
        'Profile service is not configured correctly.',
      );
    }

    final data = await auth.updateCurrentUser(profile);

    final updated = UserProfile.fromJson(data);
    return updated.copyWith(
      role: updated.role.isEmpty ? profile.role : updated.role,
      teachingMode: updated.teachingMode ?? profile.teachingMode,
    );
  }

  @override
  Future<AppSettings> getSettings() async {
    final auth = Services.auth;

    if (auth is! RestAuthService) {
      throw const ServiceException(
        'Settings service is not configured correctly.',
      );
    }

    final data = await auth.getCurrentSettings();

    bool readBool(String key, bool fallback) {
      final value = data[key];
      return value is bool ? value : fallback;
    }

    final rawLanguage = data['language']?.toString();

    return AppSettings(
      notifications: readBool('notifications', true),
      emailUpdates: readBool('emailUpdates', false),
      language: rawLanguage == 'English' ? rawLanguage! : 'English',
    );
  }

  @override
  Future<void> saveSettings(AppSettings settings) async {
    final auth = Services.auth;

    if (auth is! RestAuthService) {
      throw const ServiceException(
        'Settings service is not configured correctly.',
      );
    }

    await auth.saveCurrentSettings(settings);
  }
}

/// Real backend for tutor data (Node.js + Express + PostgreSQL).
///
/// Tutor discovery, comments, reactions, and ratings use the SmartTutor API.
/// All failures are reported as [ServiceException] with a message that is
/// safe to show to the user.
class ApiTutorService implements TutorService {
  ApiTutorService({http.Client? client, TutorMlScorer? mlScorer})
    : _client = client ?? http.Client(),
      _mlScorer = mlScorer ?? TfliteTutorMlScorer();

  final http.Client _client;
  final TutorMlScorer _mlScorer;

  /// Fetch a bounded set for the top-rated section.
  static const _topRatedPool = 20;

  @override
  Future<PagedResult<Tutor>> search(TutorQuery q) => _fetchPage(
    classLevel: q.classLevel,
    subject: q.subject,
    location: q.area,
    mode: q.mode,
    minFee: q.feeMin,
    maxFee: q.feeMax,
    minRating: q.minRating > 0 ? q.minRating : null,
    availableOnly: q.availableOnly,
    sort: switch (q.sort) {
      SortOption.feeLow => 'fee_asc',
      SortOption.feeHigh => 'fee_desc',
      SortOption.newest => 'newest',
      SortOption.bestMatch ||
      SortOption.rating ||
      SortOption.distance => 'rating_desc',
    },
    page: q.page,
    limit: q.pageSize,
  );

  @override
  Future<List<Tutor>> topRated({int limit = 4}) async {
    final r = await _fetchPage(page: 1, limit: _topRatedPool);
    final list = [...r.items]..sort((a, b) => b.rating.compareTo(a.rating));
    return list.take(limit).toList();
  }

  @override
  Future<List<TutorRecommendation>> recommendations({
    String? subject,
    int? maxFee,
  }) async {
    final cleanSubject = _clean(subject, 'subject');
    if (maxFee != null && (maxFee < 0 || maxFee > 1000000000)) {
      throw const ServiceException('The maximum monthly fee is invalid.');
    }
    final uri = ApiConfig.uri('/api/tutors/recommendations', {
      'subject': ?cleanSubject,
      'max_fee': ?maxFee?.toString(),
    });
    final response = await _authenticatedGet(uri);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _httpError(response);
    }
    final body = _decode(response.bodyBytes);
    if (body is! Map<String, dynamic> ||
        body['success'] != true ||
        body['recommendations'] is! List) {
      throw const ServiceException(
        'Invalid tutor recommendations response from server.',
      );
    }

    final recommendations = <TutorRecommendation>[];
    for (final item in body['recommendations'] as List) {
      final score = item is Map<String, dynamic>
          ? _asDouble(item['score'])
          : null;
      if (item is! Map<String, dynamic> ||
          item['tutor'] is! Map<String, dynamic> ||
          score == null ||
          score < 0 ||
          score > 100 ||
          item['reasons'] is! List ||
          (item['reasons'] as List).any((reason) => reason is! String)) {
        throw const ServiceException(
          'Invalid tutor recommendations response from server.',
        );
      }
      try {
        recommendations.add(
          TutorRecommendation(
            tutor: Tutor.fromJson(item['tutor'] as Map<String, dynamic>),
            score: score,
            reasons: List<String>.unmodifiable(
              (item['reasons'] as List).cast<String>(),
            ),
          ),
        );
      } on FormatException {
        throw const ServiceException(
          'Invalid tutor recommendations response from server.',
        );
      }
    }
    final preferences = body['preferences'];
    if (recommendations.isEmpty || preferences is! Map<String, dynamic>) {
      return recommendations;
    }
    try {
      final predictions = await _mlScorer.score(
        preferences,
        recommendations
            .map((recommendation) {
              final tutor = recommendation.tutor;
              return <String, dynamic>{
                'subject': tutor.subjects.join(', '),
                'class_level': tutor.classLevel,
                'location': tutor.area,
                'monthly_fee': tutor.monthlyFee,
                'teaching_mode': tutor.mode,
                'rating': tutor.rating,
                'is_available': tutor.isAvailable,
                'experience_years': tutor.experienceYears,
                'review_count': tutor.reviewCount,
              };
            })
            .toList(growable: false),
      );
      if (predictions.length != recommendations.length ||
          predictions.any(
            (score) => !score.isFinite || score < 0 || score > 1,
          )) {
        throw const FormatException('Invalid tutor model score batch.');
      }
      final ranked = [
        for (var index = 0; index < recommendations.length; index++)
          TutorRecommendation(
            tutor: recommendations[index].tutor,
            score: predictions[index] * 100,
            reasons: recommendations[index].reasons,
          ),
      ];
      ranked.sort((a, b) {
        final scoreOrder = b.score.compareTo(a.score);
        if (scoreOrder != 0) return scoreOrder;
        final ratingOrder = b.tutor.rating.compareTo(a.tutor.rating);
        if (ratingOrder != 0) return ratingOrder;
        final reviewOrder = (b.tutor.reviewCount ?? 0).compareTo(
          a.tutor.reviewCount ?? 0,
        );
        if (reviewOrder != 0) return reviewOrder;
        return a.tutor.id.compareTo(b.tutor.id);
      });
      return ranked;
    } catch (error, stackTrace) {
      debugPrint(
        'Local tutor recommendation inference failed; using weighted scores: $error',
      );
      debugPrintStack(stackTrace: stackTrace);
      return recommendations;
    }
  }

  @override
  Future<Tutor?> myTutorProfile() async {
    final response = await _authenticatedGet(ApiConfig.uri('/api/tutors/me'));
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw await _profileImageHttpError(response);
    }

    final body = _decode(response.bodyBytes);
    if (body is! Map<String, dynamic> ||
        body['success'] != true ||
        body['tutor'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid tutor profile response.');
    }
    try {
      return Tutor.fromJson(body['tutor'] as Map<String, dynamic>);
    } on FormatException {
      throw const ServiceException('Invalid tutor profile response.');
    }
  }

  static const int maxProfileImageBytes = 5 * 1024 * 1024;

  static bool _isSupportedProfileImage(Uint8List bytes, String filename) {
    final extension = filename.split('.').last.toLowerCase();
    if (extension == 'jpg' || extension == 'jpeg') {
      return bytes.length >= 3 &&
          bytes[0] == 0xff &&
          bytes[1] == 0xd8 &&
          bytes[2] == 0xff;
    }
    if (extension == 'png') {
      const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
      return bytes.length >= signature.length &&
          Iterable<int>.generate(signature.length)
              .every((index) => bytes[index] == signature[index]);
    }
    if (extension == 'webp') {
      return bytes.length >= 12 &&
          String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP';
    }
    return false;
  }

  @override
  Future<Tutor> updateMyTutorProfile(TutorProfileUpdate profile) async {
    final response = await _authenticatedPut(
      ApiConfig.uri('/api/tutors/me'),
      profile.toJson(),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _httpError(response);
    }

    final body = _decode(response.bodyBytes);
    if (body is! Map<String, dynamic> ||
        body['success'] != true ||
        body['tutor'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid tutor profile update response.');
    }
    try {
      return Tutor.fromJson(body['tutor'] as Map<String, dynamic>);
    } on FormatException {
      throw const ServiceException('Invalid tutor profile update response.');
    }
  }

  @override
  Future<TutorProfileImage> uploadMyProfileImage({
    required Uint8List bytes,
    required String filename,
    bool isTutor = true,
  }) async {
    if (bytes.isEmpty) {
      throw const ServiceException('Choose an image before uploading.');
    }
    if (bytes.length > maxProfileImageBytes) {
      throw const ServiceException('Choose an image that is 5 MB or smaller.');
    }
    final selectedName = filename.split(RegExp(r'[/\\]')).last;
    if (!_isSupportedProfileImage(bytes, selectedName)) {
      throw const ServiceException('Choose a valid JPEG, PNG, or WebP image.');
    }

    final authHeaders = await _authHeaders();
    final request = http.MultipartRequest(
      'POST',
      ApiConfig.uri(
        isTutor
            ? '/api/tutors/me/profile-image'
            : '/api/students/me/profile-image',
      ),
    )..headers.addAll(authHeaders);
    final safeName = selectedName.replaceAll(RegExp(r'[\r\n"]'), '_').trim();
    request.files.add(
      http.MultipartFile.fromBytes(
        'image',
        bytes,
        filename: safeName.isEmpty ? 'profile-image' : safeName,
      ),
    );

    try {
      final streamed = await _client
          .send(request)
          .timeout(ApiConfig.requestTimeout);
      final response = await http.Response.fromStream(streamed);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw await _profileImageHttpError(response);
      }

      final body = _decode(response.bodyBytes);
      if (body is! Map<String, dynamic> || body['success'] != true) {
        throw const ServiceException('Invalid profile image response.');
      }
      try {
        return TutorProfileImage.fromJson(body);
      } on FormatException {
        throw const ServiceException('Invalid profile image response.');
      }
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'The upload took too long. Check your connection and try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}. Check your connection.',
      );
    } catch (_) {
      throw const ServiceException(
        'Could not upload the image. Check your connection and try again.',
      );
    }
  }

  @override
  Future<bool> deleteMyProfileImage({bool isTutor = true}) async {
    try {
      final response = await _client
          .delete(
            ApiConfig.uri(
              isTutor
                  ? '/api/tutors/me/profile-image'
                  : '/api/students/me/profile-image',
            ),
            headers: await _authHeaders(),
          )
          .timeout(ApiConfig.requestTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw await _profileImageHttpError(response);
      }
      final body = _decode(response.bodyBytes);
      if (body is! Map<String, dynamic> || body['success'] != true) {
        throw const ServiceException('Invalid image removal response.');
      }
      return body['cleanup_warning'] == true;
    } on ServiceException {
      rethrow;
    } on TimeoutException {
      throw const ServiceException(
        'The request took too long. Check your connection and try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}. Check your connection.',
      );
    } catch (_) {
      throw const ServiceException(
        'Could not remove the image. Check your connection and try again.',
      );
    }
  }

  Future<ServiceException> _profileImageHttpError(
    http.Response response,
  ) async {
    if (response.statusCode == 401) {
      final auth = Services.auth;
      if (auth is RestAuthService) await auth.logout();
      return const ServiceException(
        'Your session has expired. Please log in again.',
      );
    }
    if (response.statusCode == 413) {
      return const ServiceException('Choose an image that is 5 MB or smaller.');
    }
    if (response.statusCode == 503) {
      return const ServiceException(
        'Profile image storage is not configured. Please contact support.',
      );
    }
    if (response.statusCode >= 500) {
      return const ServiceException(
        'The server could not complete the image request. Please try again.',
      );
    }

    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map && body['message'] is String) {
        final message = (body['message'] as String).trim();
        if (message.isNotEmpty && message.length <= 200) {
          return ServiceException(message);
        }
      }
    } catch (_) {
      // Use the safe status-based message below.
    }
    return ServiceException(
      'The image request was rejected (HTTP ${response.statusCode}).',
    );
  }

  // Real backend: fetch tutor comments.
  @override
  Future<List<TutorComment>> comments(int tutorId) async {
    final uri = ApiConfig.uri('/api/tutors/$tutorId/comments');
    final res = await _authenticatedGet(uri);

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);
    if (body is! Map<String, dynamic> || body['comments'] is! List) {
      throw const ServiceException('Invalid comments response from server.');
    }

    return (body['comments'] as List)
        .whereType<Map<String, dynamic>>()
        .map(_parseComment)
        .toList();
  }

  // Real backend: add a comment.
  @override
  Future<TutorComment> addComment(int tutorId, String text) async {
    final uri = ApiConfig.uri('/api/tutors/$tutorId/comments');
    final res = await _authenticatedPost(uri, {'text': text.trim()});

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);
    if (body is! Map<String, dynamic> ||
        body['comment'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid comment response from server.');
    }

    return _parseComment(body['comment'] as Map<String, dynamic>);
  }

  // Real backend: toggle like/dislike.
  @override
  Future<TutorComment> react(
    int tutorId,
    String commentId,
    Reaction reaction,
  ) async {
    final uri = ApiConfig.uri('/api/comments/$commentId/reaction');
    final res = await _authenticatedPost(uri, {'reaction': reaction.name});

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);
    if (body is! Map<String, dynamic> ||
        body['comment'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid reaction response from server.');
    }

    return _parseComment(body['comment'] as Map<String, dynamic>);
  }

  @override
  Future<TutorRatingSummary> ratingSummary(int tutorId) async {
    final uri = ApiConfig.uri('/api/tutors/$tutorId/rating');
    final res = await _authenticatedGet(uri);

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);

    if (body is! Map<String, dynamic> ||
        body['rating'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid rating response from server.');
    }

    final ratingData = body['rating'] as Map<String, dynamic>;

    return TutorRatingSummary.fromJson(ratingData);
  }

  @override
  Future<int?> myRating(int tutorId) async {
    final uri = ApiConfig.uri('/api/tutors/$tutorId/rating');
    final res = await _authenticatedGet(uri);

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);

    if (body is! Map<String, dynamic> ||
        body['rating'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid rating response from server.');
    }

    final ratingData = body['rating'] as Map<String, dynamic>;
    final value = ratingData['myRating'];

    if (value == null) return null;

    if (value is num) return value.toInt();

    throw const ServiceException('Invalid user rating received from server.');
  }

  @override
  Future<void> rate(int tutorId, int stars) async {
    if (stars < 1 || stars > 5) {
      throw const ServiceException('Rating must be between 1 and 5 stars.');
    }

    final uri = ApiConfig.uri('/api/tutors/$tutorId/rating');
    final res = await _authenticatedPost(uri, {'rating': stars});

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res);
    }

    final body = _decode(res.bodyBytes);

    if (body is! Map<String, dynamic> ||
        body['rating'] is! Map<String, dynamic>) {
      throw const ServiceException('Invalid rating response from server.');
    }
  }

  // Update the logged-in tutor's map location.
  @override
  Future<void> updateMyLocation({
    required double latitude,
    required double longitude,
  }) async {
    if (latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const ServiceException('Invalid map coordinates.');
    }

    final uri = ApiConfig.uri('/api/tutors/me/location');

    try {
      final res = await _client
          .put(
            uri,
            headers: await _authHeaders(json: true),
            body: jsonEncode({'latitude': latitude, 'longitude': longitude}),
          )
          .timeout(ApiConfig.requestTimeout);

      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw _httpError(res);
      }

      final body = _decode(res.bodyBytes);

      if (body is! Map<String, dynamic> || body['success'] != true) {
        throw const ServiceException(
          'Invalid location update response from server.',
        );
      }
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on ServiceException {
      rethrow;
    } catch (_) {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  // ── internals ──

  Future<PagedResult<Tutor>> _fetchPage({
    String? classLevel,
    String? subject,
    String? location,
    String? mode,
    int minFee = TutorQuery.feeFloor,
    int maxFee = TutorQuery.feeCeil,
    double? minRating,
    bool availableOnly = true,
    String sort = 'rating_desc',
    required int page,
    required int limit,
  }) async {
    final cl = _clean(classLevel, 'class level');
    final sub = _clean(subject, 'subject');
    final loc = _clean(location, 'location');
    final rating = minRating?.toString();
    if (page < 1) {
      throw const ServiceException('Page number must be 1 or more.');
    }
    if (limit < 1 || limit > ApiConfig.maxPageSize) {
      throw ServiceException(
        'Page size must be between 1 and ${ApiConfig.maxPageSize}.',
      );
    }

    final uri = ApiConfig.uri('/api/tutors', {
      'class_level': ?cl,
      'subject': ?sub,
      'location': ?loc,
      'mode': ?mode,
      'min_fee': '$minFee',
      'max_fee': '$maxFee',
      'min_rating': ?rating,
      'available_only': '$availableOnly',
      'sort': sort,
      'page': '$page',
      'limit': '$limit',
    });

    final res = await _get(uri);
    if (res.statusCode < 200 || res.statusCode >= 300) throw _httpError(res);
    return _parse(res, page: page, limit: limit);
  }

  String? _clean(String? v, String label) {
    final s = v?.trim();
    if (s == null || s.isEmpty) return null;
    if (s.length > 60) throw ServiceException('The $label is too long.');
    return s;
  }

  // Restore and retrieve the current user's JWT token.
  Future<Map<String, String>> _authHeaders({bool json = false}) async {
    final auth = Services.auth;

    if (auth is! RestAuthService) {
      throw const ServiceException('Please log in to continue.');
    }

    if (auth.token == null || auth.token!.isEmpty) {
      await auth.restoreToken();
    }

    final token = auth.token;

    if (token == null || token.isEmpty) {
      throw const ServiceException(
        'Your session has expired. Please log in again.',
      );
    }

    return {
      'Accept': 'application/json',
      if (json) 'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  // Authenticated GET request.
  Future<http.Response> _authenticatedGet(Uri uri) async {
    try {
      return await _client
          .get(uri, headers: await _authHeaders())
          .timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on ServiceException {
      rethrow;
    } catch (_) {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  // Authenticated POST request.
  Future<http.Response> _authenticatedPost(
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    try {
      return await _client
          .post(
            uri,
            headers: await _authHeaders(json: true),
            body: jsonEncode(body),
          )
          .timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on ServiceException {
      rethrow;
    } catch (_) {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  Future<http.Response> _authenticatedPut(
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    try {
      return await _client
          .put(
            uri,
            headers: await _authHeaders(json: true),
            body: jsonEncode(body),
          )
          .timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on ServiceException {
      rethrow;
    } catch (_) {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  // Convert backend JSON into TutorComment.
  TutorComment _parseComment(Map<String, dynamic> json) {
    return TutorComment.tryParse(json) ??
        (throw const ServiceException('Invalid comment response from server.'));
  }

  Future<http.Response> _get(Uri uri) async {
    try {
      return await _client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to respond. Check your connection and try again.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}. Make sure your phone is on the same network as the backend, the backend is running, and the address is correct.',
      );
    } on Exception {
      throw const ServiceException(
        'A network error occurred. Please try again.',
      );
    }
  }

  Object? _decode(List<int> bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const ServiceException(
        'The server sent a response the app could not read.',
      );
    }
  }

  ServiceException _httpError(http.Response res) {
    final code = res.statusCode;
    if (code == 404) {
      return const ServiceException(
        'The tutor search service was not found on the server (HTTP 404). Check the API address.',
      );
    }
    if (code >= 500) {
      return ServiceException(
        'The server had a problem (HTTP $code). Please try again in a moment.',
      );
    }
    String? message;
    try {
      final d = jsonDecode(utf8.decode(res.bodyBytes));
      if (d is Map) {
        final m = d['message'] ?? d['error'];
        if (m is String && m.trim().isNotEmpty && m.length <= 200) {
          message = m.trim();
        }
      }
    } catch (_) {
      // Body was not JSON; fall back to the generic message below.
    }
    return ServiceException(
      message ?? 'The request was rejected (HTTP $code).',
    );
  }

  PagedResult<Tutor> _parse(
    http.Response res, {
    required int page,
    required int limit,
  }) {
    const unexpected = ServiceException(
      'The server sent an unexpected response.',
    );
    final body = _decode(res.bodyBytes);
    if (body is! Map<String, dynamic>) throw unexpected;
    if (body['success'] == false) {
      final m = body['message'];
      throw ServiceException(
        m is String && m.trim().isNotEmpty
            ? m.trim()
            : 'The server could not complete the search.',
      );
    }
    final raw = body['tutors'];
    if (raw is! List) throw unexpected;

    final items = <Tutor>[];
    for (final entry in raw) {
      if (entry is! Map<String, dynamic>) {
        debugPrint('Skipped a tutor entry that is not an object.');
        continue;
      }
      try {
        items.add(Tutor.fromJson(entry));
      } on FormatException catch (e) {
        debugPrint('Skipped a malformed tutor entry: ${e.message}');
      }
    }

    final p = body['pagination'];
    final pm = p is Map<String, dynamic> ? p : const <String, dynamic>{};
    final total = _asInt(pm['total']) ?? items.length;
    final resPage = _asInt(pm['page']) ?? page;
    final resLimit = _asInt(pm['limit']) ?? limit;
    return PagedResult<Tutor>(
      items: items,
      total: total < 0 ? 0 : total,
      page: resPage < 1 ? page : resPage,
      pageSize: resLimit < 1 ? limit : resLimit,
    );
  }
}

class ApiReportsService implements ReportsService {
  static const _reportTimeout = Duration(minutes: 2);

  ApiReportsService({http.Client? client, this.tokenProvider})
    : _client = client ?? http.Client();

  final http.Client _client;
  final Future<String?> Function()? tokenProvider;

  Future<String> _accessToken() async {
    final token = tokenProvider == null
        ? await _storedAccessToken()
        : await tokenProvider!();
    if (token == null || token.isEmpty) {
      throw const ServiceException(
        'Your session has expired. Please log in again.',
      );
    }
    return token;
  }

  Future<String?> _storedAccessToken() async {
    final auth = Services.auth;
    if (auth is! RestAuthService) {
      throw const ServiceException('Please log in to continue.');
    }
    if (auth.token == null || auth.token!.isEmpty) {
      await auth.restoreToken();
    }
    return auth.token;
  }

  @override
  Future<ReportPdf> generate(ReportKind kind) async {
    final token = await _accessToken();
    late final http.Response response;
    try {
      response = await _client
          .get(
            ApiConfig.uri(kind.endpoint),
            headers: {
              'Accept': 'application/pdf',
              'Authorization': 'Bearer $token',
            },
          )
          .timeout(_reportTimeout);
    } on TimeoutException {
      throw const ServiceException(
        'The server took too long to generate this report.',
      );
    } on http.ClientException {
      throw ServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ServiceException(
        _reportErrorMessage(response),
        statusCode: response.statusCode,
      );
    }
    final contentType = response.headers['content-type']?.toLowerCase() ?? '';
    if (!contentType.contains('application/pdf') ||
        response.bodyBytes.length < 5 ||
        String.fromCharCodes(response.bodyBytes.take(5)) != '%PDF-') {
      throw const ServiceException(
        'The server returned an invalid PDF report.',
      );
    }
    return ReportPdf(filename: kind.filename, bytes: response.bodyBytes);
  }

  String _reportErrorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic> &&
          decoded['message'] is String &&
          (decoded['message'] as String).trim().isNotEmpty) {
        return (decoded['message'] as String).trim();
      }
    } on FormatException {
      // Fall through to the safe status-based message.
    }
    if (response.statusCode == 401) {
      return 'Your session has expired. Please log in again.';
    }
    if (response.statusCode == 403) {
      return 'You are not authorized to access this report.';
    }
    return 'Could not generate the requested report.';
  }
}

// ───────── services/services.dart ─────────
/// Single place that decides which implementation the app uses.
/// Later: `static AuthService auth = RestAuthService(baseUrl: ...);`
class Services {
  Services._();

  static AuthService auth = RestAuthService();
  static TutorService tutors = ApiTutorService(mlScorer: TfliteTutorMlScorer());
  static BookingService bookings = RestBookingService();
  static ChatService chat = RestChatService();
  static ProfileService profile = RestProfileService();
  static ReportsService reports = ApiReportsService();
}

// ───────── utils/validators.dart ─────────
class Validators {
  Validators._();

  static String? fullName(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return 'Enter your full name';
    if (s.length < 3) return 'Name must be at least 3 characters';
    if (!RegExp(r"^[\p{L} .'-]+$", unicode: true).hasMatch(s)) {
      return 'Use letters, spaces, . \' or - only';
    }
    return null;
  }

  static String? username(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return 'Choose a username';
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{3,19}$').hasMatch(s)) {
      return '4-20 characters. Start with a letter; use letters, numbers or _';
    }
    return null;
  }

  static String? email(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return 'Enter your email';
    if (s.length > 255 ||
        !RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$').hasMatch(s)) {
      return 'Enter a valid email, like name@example.com';
    }
    return null;
  }

  /// Bangladesh mobile number without country code, e.g. 1712345678 or 01712345678.
  static String? phone(String? v) {
    var d = (v ?? '').trim();
    if (d.isEmpty) return 'Enter your phone number';
    if (!RegExp(r'^[+\d\s-]+$').hasMatch(d)) {
      return 'Use digits, spaces, hyphens, and an optional + country code';
    }
    d = d.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('00880')) {
      d = d.substring(5);
    } else if (d.startsWith('880')) {
      d = d.substring(3);
    }
    if (d.startsWith('0')) d = d.substring(1);
    if (!RegExp(r'^1[3-9]\d{8}$').hasMatch(d)) {
      return 'Enter a valid mobile number, like 17XXXXXXXX';
    }
    return null;
  }

  static String? phoneE164(String? value) {
    if (phone(value) != null) return null;
    var digits = value!.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00880')) {
      digits = digits.substring(5);
    } else if (digits.startsWith('880')) {
      digits = digits.substring(3);
    }
    if (digits.startsWith('0')) digits = digits.substring(1);
    return '+880$digits';
  }

  static String? password(String? v) {
    final s = v ?? '';
    if (s.isEmpty) return 'Create a password';
    if (s.length < 8) return 'Use at least 8 characters';
    if (!RegExp(r'[a-z]').hasMatch(s)) return 'Add a lowercase letter';
    if (!RegExp(r'[A-Z]').hasMatch(s)) return 'Add an uppercase letter';
    if (!RegExp(r'\d').hasMatch(s)) return 'Add a number';
    return null;
  }

  static String? Function(String?) confirmPassword(
    String Function() original,
  ) => (v) {
    if ((v ?? '').isEmpty) return 'Re-enter your password';
    if (v != original()) return 'Passwords do not match';
    return null;
  };

  static String? loginIdentifier(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return 'Enter your email or username';
    if (s.contains('@')) return email(s);
    if (s.length < 4) return 'Username must be at least 4 characters';
    return null;
  }

  static String? loginPassword(String? v) {
    if (v == null || v.isEmpty) return 'Enter your password';
    if (v.length < 6) return 'Password must be at least 6 characters';
    return null;
  }

  static String? Function(String?) required(String label) =>
      (v) => (v == null || v.trim().isEmpty) ? 'Select $label' : null;

  static String? tutorSubject(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter a subject';
    if (text.length > 100) return 'Subject must be 100 characters or fewer';
    return null;
  }

  static String? tutorClassLevel(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter a class level';
    if (text.length > 30) return 'Class level must be 30 characters or fewer';
    return null;
  }

  static String? tutorLocation(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter a location';
    if (text.length > 100) return 'Location must be 100 characters or fewer';
    return null;
  }

  static String? tutorMonthlyFee(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter a monthly fee';
    if (!RegExp(r'^\d+$').hasMatch(text)) {
      return 'Enter a whole number for the monthly fee';
    }
    final fee = int.tryParse(text);
    if (fee == null || fee > 1000000000) {
      return 'Monthly fee must be between 0 and 1000000000';
    }
    return null;
  }

  static String? tutorEducation(String? value) {
    if ((value?.trim().length ?? 0) > 150) {
      return 'Education must be 150 characters or fewer';
    }
    return null;
  }

  static String? tutorExperienceYears(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return null;
    if (!RegExp(r'^\d+$').hasMatch(text)) {
      return 'Enter whole years of experience';
    }
    final years = int.tryParse(text);
    if (years == null || years > 60) {
      return 'Experience must be between 0 and 60 years';
    }
    return null;
  }

  static String? tutorBio(String? value) {
    if ((value?.trim().length ?? 0) > 1000) {
      return 'Introduction must be 1000 characters or fewer';
    }
    return null;
  }

  static String? youtubeVideoUrl(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return null;
    if (text.length > 500) return 'Video URL must be 500 characters or fewer';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !uri.hasScheme ||
        !['http', 'https'].contains(uri.scheme.toLowerCase()) ||
        uri.userInfo.isNotEmpty) {
      return 'Enter a valid YouTube video URL';
    }

    const hosts = {
      'youtube.com',
      'www.youtube.com',
      'm.youtube.com',
      'youtube-nocookie.com',
      'www.youtube-nocookie.com',
      'youtu.be',
    };
    if (!hosts.contains(uri.host.toLowerCase())) {
      return 'Enter a valid YouTube video URL';
    }
    final videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');
    final host = uri.host.toLowerCase();
    final validVideo = host == 'youtu.be'
        ? uri.pathSegments.isNotEmpty &&
              videoIdPattern.hasMatch(uri.pathSegments.first)
        : uri.path == '/watch'
        ? videoIdPattern.hasMatch(uri.queryParameters['v'] ?? '')
        : uri.pathSegments.length == 2 &&
              const {
                'embed',
                'shorts',
                'live',
              }.contains(uri.pathSegments.first) &&
              videoIdPattern.hasMatch(uri.pathSegments.last);
    return validVideo ? null : 'Enter a valid YouTube video URL';
  }

  /// 0 (empty) to 4 (strong).
  static int passwordStrength(String s) {
    if (s.isEmpty) return 0;
    var score = 0;
    if (s.length >= 8) score++;
    if (RegExp(r'[a-z]').hasMatch(s) && RegExp(r'[A-Z]').hasMatch(s)) score++;
    if (RegExp(r'\d').hasMatch(s)) score++;
    if (RegExp(r'[^A-Za-z0-9]').hasMatch(s) || s.length >= 12) score++;
    return score;
  }
}

// ───────── utils/feedback.dart ─────────
void showSuccess(BuildContext context, String message) =>
    _show(context, message, Icons.check_circle_outline, C.success);
void showError(BuildContext context, String message) =>
    _show(context, message, Icons.error_outline, C.danger);
void showInfo(BuildContext context, String message) =>
    _show(context, message, Icons.info_outline, C.harbor);

void _show(BuildContext context, String message, IconData icon, Color color) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: color,
        content: Row(
          children: [
            Icon(icon, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
}

// ───────── utils/format.dart ─────────
const weekdayShort = {
  1: 'Mon',
  2: 'Tue',
  3: 'Wed',
  4: 'Thu',
  5: 'Fri',
  6: 'Sat',
  7: 'Sun',
};
const weekdayLong = {
  1: 'Monday',
  2: 'Tuesday',
  3: 'Wednesday',
  4: 'Thursday',
  5: 'Friday',
  6: 'Saturday',
  7: 'Sunday',
};
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Bangladesh week order: Saturday first.
const weekOrder = [6, 7, 1, 2, 3, 4, 5];

String formatDate(DateTime d) =>
    '${weekdayShort[d.weekday]}, ${d.day} ${_months[d.month - 1]} ${d.year}';

/// Formats taka with Bangladeshi digit grouping, e.g. 4000 -> ৳4,000 and
/// 150000 -> ৳1,50,000.
String formatTaka(int amount) {
  final s = amount.abs().toString();
  var grouped = s;
  if (s.length > 3) {
    final last3 = s.substring(s.length - 3);
    var rest = s.substring(0, s.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    grouped = '${parts.join(',')},$last3';
  }
  return '${amount < 0 ? '-' : ''}৳$grouped';
}

/// Next calendar date (starting tomorrow) that falls on [weekday].
DateTime nextDateFor(int weekday) {
  final now = DateTime.now();
  var d = DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
  while (d.weekday != weekday) {
    d = d.add(const Duration(days: 1));
  }
  return d;
}

String timeAgo(DateTime t) {
  final diff = DateTime.now().difference(t);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inHours < 1) return '${diff.inMinutes} min ago';
  if (diff.inDays < 1) return '${diff.inHours} h ago';
  if (diff.inDays < 30) return '${diff.inDays} d ago';
  return formatDate(t);
}

// ───────── widgets/state_views.dart ─────────
class DemoBanner extends StatelessWidget {
  final String text;
  const DemoBanner(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: C.marigold.soft(.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: C.marigold.soft(.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.science_outlined,
            size: 20,
            color: Color(0xFF8A5A0B),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13,
                height: 1.35,
                color: Color(0xFF5E3D07),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LoadingView extends StatelessWidget {
  final String? label;
  const LoadingView({super.key, this.label});

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          if (label != null) ...[
            const SizedBox(height: 14),
            Text(label!, style: const TextStyle(color: C.muted)),
          ],
        ],
      ),
    ),
  );
}

class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title, message;
  final String? actionLabel;
  final VoidCallback? onAction;
  const EmptyView({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 52, color: C.muted),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: C.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: C.muted, height: 1.4),
          ),
          if (actionLabel != null) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(160, 46)),
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    ),
  );
}

class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) => EmptyView(
    icon: Icons.cloud_off_outlined,
    title: 'Something went wrong',
    message: message,
    actionLabel: 'Try again',
    onAction: onRetry,
  );
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontSize: 18,
      fontWeight: FontWeight.w800,
      color: C.ink,
    ),
  );
}

/// Keeps content readable on wide screens (tablets, landscape).
class ResponsiveCenter extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const ResponsiveCenter({super.key, required this.child, this.maxWidth = 640});

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

// ───────── widgets/avatar.dart ─────────
class Avatar extends StatelessWidget {
  final String name;
  final double size;
  final String? imageUrl;
  final Uint8List? imageBytes;
  const Avatar(
    this.name, {
    super.key,
    this.size = 56,
    this.imageUrl,
    this.imageBytes,
  });

  @override
  Widget build(BuildContext context) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    final initialsText = parts.take(2).map((e) => e[0].toUpperCase()).join();
    final shade = [
      C.sea,
      C.harbor,
      const Color(0xFF3F6C8F),
      const Color(0xFF2C7A6B),
    ][name.length % 4];
    Widget initialsFallback() => Text(
      initialsText,
      style: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
        fontSize: size * 0.34,
      ),
    );

    final image = imageBytes != null
        ? Image.memory(
            imageBytes!,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => initialsFallback(),
          )
        : imageUrl != null && imageUrl!.trim().isNotEmpty
        ? Image.network(
            imageUrl!,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => initialsFallback(),
            loadingBuilder: (context, child, progress) => progress == null
                ? child
                : SizedBox(
                    width: size,
                    height: size,
                    child: Center(
                      child: SizedBox(
                        width: size * 0.28,
                        height: size * 0.28,
                        child: const CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
          )
        : null;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: shade,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      clipBehavior: Clip.antiAlias,
      child: image == null
          ? Center(child: initialsFallback())
          : ClipRRect(
              borderRadius: BorderRadius.circular(size * 0.3),
              child: image,
            ),
    );
  }
}

// ───────── widgets/rating_chip.dart ─────────
class RatingChip extends StatelessWidget {
  final double rating;
  final int? count;
  const RatingChip(this.rating, {super.key, this.count});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.star_rounded, size: 18, color: C.marigold),
      const SizedBox(width: 2),
      Text(
        rating.toStringAsFixed(1),
        style: const TextStyle(fontWeight: FontWeight.w700, color: C.ink),
      ),
      if (count != null)
        Text(' ($count)', style: const TextStyle(color: C.muted, fontSize: 13)),
    ],
  );
}

// ───────── widgets/tutor_card.dart ─────────
class AvailabilityBadge extends StatelessWidget {
  final bool available;
  const AvailabilityBadge(this.available, {super.key});

  @override
  Widget build(BuildContext context) {
    final color = available ? C.success : C.muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          available ? Icons.check_circle : Icons.pause_circle_outline,
          size: 16,
          color: color,
        ),
        const SizedBox(width: 3),
        Text(
          available ? 'Available' : 'Not available',
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class TutorCard extends StatelessWidget {
  final Tutor tutor;
  final String? badge;
  const TutorCard(this.tutor, {super.key, this.badge});

  @override
  Widget build(BuildContext context) {
    final t = tutor;
    final detail = [
      t.subjects.join(', '),
      if (t.classLevel != null) t.classLevel!,
    ].join(' · ');
    final place = [
      if (t.area.isNotEmpty) t.area,
      if (t.distanceKm != null) '${t.distanceKm!.toStringAsFixed(1)} km',
    ].join(' · ');
    return Semantics(
      button: true,
      label:
          '${t.name}, $detail, ${t.area}, rating ${t.rating.toStringAsFixed(1)}, ${formatTaka(t.monthlyFee)} per month, ${t.isAvailable ? 'available' : 'not available'}',
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => Navigator.push(
          context,
          smoothPageRoute<void>(context, builder: (_) => TutorProfileScreen(t)),
        ),
        child: Ink(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: C.line),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Avatar(t.name, imageUrl: t.profileImageUrl),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            t.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: C.ink,
                            ),
                          ),
                        ),
                        if (t.verified)
                          const Padding(
                            padding: EdgeInsets.only(left: 4),
                            child: Icon(Icons.verified, size: 17, color: C.sea),
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: C.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        RatingChip(t.rating, count: t.reviewCount),
                        AvailabilityBadge(t.isAvailable),
                        if (place.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.place_outlined,
                                size: 16,
                                color: C.muted,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                place,
                                style: const TextStyle(
                                  color: C.muted,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatTaka(t.monthlyFee),
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: C.harbor,
                    ),
                  ),
                  const Text(
                    'per month',
                    style: TextStyle(fontSize: 11, color: C.muted),
                  ),
                  if (badge != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: C.marigold.soft(.18),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        badge!,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF8A5A0B),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TutorCardEntrance extends StatefulWidget {
  final bool animate;
  final bool disableAnimations;
  final Widget child;

  const _TutorCardEntrance({
    super.key,
    required this.animate,
    required this.disableAnimations,
    required this.child,
  });

  @override
  State<_TutorCardEntrance> createState() => _TutorCardEntranceState();
}

class _TutorCardEntranceState extends State<_TutorCardEntrance> {
  late final bool _shouldAnimate = widget.animate;
  bool _finished = false;

  @override
  void didUpdateWidget(covariant _TutorCardEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.disableAnimations) _finished = true;
  }

  @override
  Widget build(BuildContext context) {
    if (!_shouldAnimate || _finished || widget.disableAnimations) {
      return widget.child;
    }

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      onEnd: () {
        if (mounted) setState(() => _finished = true);
      },
      builder: (context, progress, child) => Opacity(
        opacity: progress,
        alwaysIncludeSemantics: true,
        child: FractionalTranslation(
          translation: Offset(0, (1 - progress) * 0.025),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

// ───────── widgets/password_field.dart ─────────
class PasswordField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final String? Function(String?)? validator;
  final TextInputAction action;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool enabled;

  const PasswordField({
    super.key,
    required this.controller,
    required this.validator,
    this.label = 'Password',
    this.action = TextInputAction.next,
    this.onChanged,
    this.onSubmitted,
    this.enabled = true,
  });

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _hidden = true;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: widget.controller,
      enabled: widget.enabled,
      obscureText: _hidden,
      textInputAction: widget.action,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      onChanged: widget.onChanged,
      onFieldSubmitted: widget.onSubmitted,
      validator: widget.validator,
      decoration: InputDecoration(
        labelText: widget.label,
        prefixIcon: const Icon(Icons.lock_outline),
        suffixIcon: IconButton(
          tooltip: _hidden ? 'Show password' : 'Hide password',
          icon: Icon(
            _hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
          onPressed: () => setState(() => _hidden = !_hidden),
        ),
      ),
    );
  }
}

class PasswordStrengthBar extends StatelessWidget {
  final String password;
  const PasswordStrengthBar(this.password, {super.key});

  @override
  Widget build(BuildContext context) {
    final score = Validators.passwordStrength(password);
    const labels = ['', 'Weak', 'Fair', 'Good', 'Strong'];
    final colors = [C.line, C.danger, C.marigold, C.sea, C.success];
    if (password.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          for (var i = 1; i <= 4; i++)
            Expanded(
              child: Container(
                height: 5,
                margin: const EdgeInsets.only(right: 4),
                decoration: BoxDecoration(
                  color: i <= score ? colors[score] : C.line,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          const SizedBox(width: 6),
          Text(
            labels[score],
            style: TextStyle(
              fontSize: 12,
              color: colors[score],
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

// ───────── widgets/pager.dart ─────────
class Pager extends StatelessWidget {
  final int page, pages;
  final ValueChanged<int> onChange;
  const Pager({
    super.key,
    required this.page,
    required this.pages,
    required this.onChange,
  });

  /// Page numbers to show; null marks a gap ("...").
  List<int?> _items() {
    final set = <int>{
      1,
      pages,
      page - 1,
      page,
      page + 1,
    }.where((p) => p >= 1 && p <= pages).toList()..sort();
    final out = <int?>[];
    for (var i = 0; i < set.length; i++) {
      if (i > 0 && set[i] - set[i - 1] > 1) out.add(null);
      out.add(set[i]);
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: C.line)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: 'Previous page',
              onPressed: page > 1 ? () => onChange(page - 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Flexible(
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final p in _items())
                    if (p == null)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child: Text('…', style: TextStyle(color: C.muted)),
                      )
                    else
                      Semantics(
                        button: true,
                        selected: p == page,
                        label: 'Page $p',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => onChange(p),
                          child: Container(
                            width: 40,
                            height: 40,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: p == page ? C.harbor : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$p',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: p == page ? Colors.white : C.muted,
                              ),
                            ),
                          ),
                        ),
                      ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Next page',
              onPressed: page < pages ? () => onChange(page + 1) : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────── widgets/map_preview.dart ─────────
/// Layout stand-in for the OpenStreetMap view (flutter_map) added in the location step.

class MapPreview extends StatefulWidget {
  final List<Tutor> tutors;

  const MapPreview(this.tutors, {super.key});

  @override
  State<MapPreview> createState() => _MapPreviewState();
}

class _MapPreviewState extends State<MapPreview> {
  final MapController _mapController = MapController();

  Position? _currentPosition;
  bool _loadingLocation = true;
  bool _mapReady = false;
  String? _locationMessage;

  // Initial map center: Chattogram.
  // This is only the starting map view, not a tutor's exact location.
  static const LatLng _initialCenter = LatLng(22.3569, 91.7832);

  @override
  void initState() {
    super.initState();
    _determinePosition();
  }

  Future<void> _determinePosition() async {
    if (mounted) {
      setState(() {
        _loadingLocation = true;
        _locationMessage = null;
      });
    }

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        throw Exception('Location service is disabled. Please turn on GPS.');
      }

      LocationPermission permission = await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied) {
        throw Exception('Location permission was denied.');
      }

      if (permission == LocationPermission.deniedForever) {
        throw Exception(
          'Location permission is permanently denied. '
          'Enable it from app settings.',
        );
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );

      if (!mounted) return;

      setState(() {
        _currentPosition = position;
        _loadingLocation = false;
        _locationMessage = 'Your current location';
      });

      if (_mapReady) {
        _moveToCurrentLocation();
      }
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _loadingLocation = false;
        _locationMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _moveToCurrentLocation() {
    final position = _currentPosition;
    if (position == null) return;

    _mapController.move(LatLng(position.latitude, position.longitude), 16);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      height: 440,
      decoration: BoxDecoration(
        color: const Color(0xFFDCEBEC),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: C.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _initialCenter,
                initialZoom: 12,
                onMapReady: () {
                  _mapReady = true;
                  if (_currentPosition != null) {
                    _moveToCurrentLocation();
                  }
                },
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.mobile_app',
                  maxZoom: 19,
                ),

                MarkerLayer(
                  markers: [
                    // Current user's GPS location
                    if (_currentPosition != null)
                      Marker(
                        point: LatLng(
                          _currentPosition!.latitude,
                          _currentPosition!.longitude,
                        ),
                        width: 50,
                        height: 50,
                        child: const Icon(
                          Icons.my_location,
                          color: C.sea,
                          size: 38,
                        ),
                      ),

                    // Tutors who have saved their map coordinates
                    ...widget.tutors
                        .where(
                          (tutor) =>
                              tutor.latitude != null && tutor.longitude != null,
                        )
                        .map(
                          (tutor) => Marker(
                            point: LatLng(tutor.latitude!, tutor.longitude!),
                            width: 130,
                            height: 75,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.location_pin,
                                  color: Colors.red,
                                  size: 38,
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(6),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black12,
                                        blurRadius: 4,
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    tutor.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: C.ink,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                ),

                RichAttributionWidget(
                  attributions: [
                    TextSourceAttribution('© OpenStreetMap contributors'),
                  ],
                ),
              ],
            ),

            // Location status
            Positioned(
              top: 12,
              left: 12,
              right: 64,
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(235),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      _currentPosition != null
                          ? Icons.location_on
                          : Icons.location_searching,
                      color: C.sea,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _loadingLocation
                            ? 'Getting your location...'
                            : _locationMessage ?? 'Location unavailable',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: C.ink,
                        ),
                      ),
                    ),
                    if (_loadingLocation)
                      const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
              ),
            ),

            // Recenter button
            Positioned(
              right: 12,
              bottom: 24,
              child: FloatingActionButton.small(
                heroTag: 'map_current_location',
                backgroundColor: Colors.white,
                foregroundColor: C.harbor,
                onPressed: _loadingLocation
                    ? null
                    : () {
                        if (_currentPosition == null) {
                          _determinePosition();
                        } else {
                          _moveToCurrentLocation();
                        }
                      },
                child: const Icon(Icons.my_location),
              ),
            ),

            if (!_loadingLocation && _currentPosition == null)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Material(
                  color: Colors.white.withAlpha(240),
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      _locationMessage ?? 'Could not get your location.',
                      style: const TextStyle(color: C.danger, fontSize: 11),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class TutorLocationPickerScreen extends StatefulWidget {
  const TutorLocationPickerScreen({super.key});

  @override
  State<TutorLocationPickerScreen> createState() =>
      _TutorLocationPickerScreenState();
}

class _TutorLocationPickerScreenState extends State<TutorLocationPickerScreen> {
  final MapController _mapController = MapController();

  static const LatLng _initialCenter = LatLng(22.3569, 91.7832);

  LatLng? _selectedPoint;
  bool _mapReady = false;
  bool _gettingLocation = false;
  bool _saving = false;

  Future<void> _useCurrentLocation() async {
    setState(() => _gettingLocation = true);

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        throw Exception('Please turn on your phone GPS.');
      }

      LocationPermission permission = await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        throw Exception('Location permission is not available.');
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );

      if (!mounted) return;

      final point = LatLng(position.latitude, position.longitude);

      setState(() => _selectedPoint = point);

      if (_mapReady) {
        _mapController.move(point, 16);
      }
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) {
        setState(() => _gettingLocation = false);
      }
    }
  }

  Future<void> _saveLocation() async {
    final point = _selectedPoint;

    if (point == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select a location on the map first.'),
        ),
      );
      return;
    }

    setState(() => _saving = true);

    try {
      await Services.tutors.updateMyLocation(
        latitude: point.latitude,
        longitude: point.longitude,
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tutor location saved successfully.')),
      );

      Navigator.pop(context);
    } on ServiceException catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save location. Please try again.'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final point = _selectedPoint;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Set Tutor Location'),
        backgroundColor: C.harbor,
        foregroundColor: Colors.white,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Select your teaching location',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: C.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Tap anywhere on the map to place your location pin, '
                    'or use your current GPS location.',
                    style: TextStyle(color: C.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _gettingLocation || _saving
                          ? null
                          : _useCurrentLocation,
                      icon: _gettingLocation
                          ? const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.my_location),
                      label: Text(
                        _gettingLocation
                            ? 'Getting location...'
                            : 'Use my current location',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: _initialCenter,
                  initialZoom: 12,
                  onMapReady: () {
                    _mapReady = true;
                  },
                  onTap: (tapPosition, latLng) {
                    setState(() => _selectedPoint = latLng);
                  },
                ),
                children: [
                  TileLayer(
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.example.mobile_app',
                    maxZoom: 19,
                  ),
                  if (point != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: point,
                          width: 55,
                          height: 55,
                          child: const Icon(
                            Icons.location_pin,
                            color: Colors.red,
                            size: 48,
                          ),
                        ),
                      ],
                    ),
                  RichAttributionWidget(
                    attributions: [
                      TextSourceAttribution('© OpenStreetMap contributors'),
                    ],
                  ),
                ],
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: C.line)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (point == null)
                    const Text(
                      'No location selected. Tap on the map.',
                      style: TextStyle(color: C.muted),
                    )
                  else
                    Text(
                      'Latitude: ${point.latitude.toStringAsFixed(6)}\n'
                      'Longitude: ${point.longitude.toStringAsFixed(6)}',
                      style: const TextStyle(
                        color: C.ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _saving || point == null
                          ? null
                          : _saveLocation,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_outlined),
                      label: Text(_saving ? 'Saving...' : 'Save Location'),
                      style: FilledButton.styleFrom(
                        backgroundColor: C.harbor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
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
}

// ───────── widgets/comment_tile.dart ─────────
class CommentTile extends StatelessWidget {
  final TutorComment comment;
  final void Function(Reaction) onReact;
  const CommentTile({super.key, required this.comment, required this.onReact});

  @override
  Widget build(BuildContext context) {
    final c = comment;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: C.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                c.author,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 8),
              Text(
                timeAgo(c.createdAt),
                style: const TextStyle(color: C.muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(c.text, style: const TextStyle(height: 1.4)),
          const SizedBox(height: 4),
          Row(
            children: [
              _ReactButton(
                Icons.thumb_up_alt_outlined,
                Icons.thumb_up_alt,
                c.likes,
                c.mine == Reaction.like,
                'Like',
                () => onReact(Reaction.like),
              ),
              const SizedBox(width: 8),
              _ReactButton(
                Icons.thumb_down_alt_outlined,
                Icons.thumb_down_alt,
                c.dislikes,
                c.mine == Reaction.dislike,
                'Dislike',
                () => onReact(Reaction.dislike),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReactButton extends StatelessWidget {
  final IconData off, on;
  final int count;
  final bool active;
  final String label;
  final VoidCallback onTap;
  const _ReactButton(
    this.off,
    this.on,
    this.count,
    this.active,
    this.label,
    this.onTap,
  );

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: active,
    label: '$label, $count',
    child: AnimatedButtonInteraction(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              Icon(
                active ? on : off,
                size: 20,
                color: active ? C.sea : C.muted,
              ),
              const SizedBox(width: 4),
              Text(
                '$count',
                style: TextStyle(
                  color: active ? C.sea : C.muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// ───────── screens/splash_screen.dart ─────────
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..forward();
  Timer? _timer;

  @override
  void initState() {
    super.initState();

    _timer = Timer(const Duration(milliseconds: 2000), () async {
      Widget destination = const LoginScreen();

      try {
        final auth = Services.auth;

        if (auth is RestAuthService) {
          await auth.restoreToken();

          final savedToken = auth.token;

          if (savedToken != null && savedToken.isNotEmpty) {
            await auth.getCurrentUser();
            destination = const MainShell();
          }
        }
      } catch (e) {
        destination = const LoginScreen();
      }

      if (!mounted) return;

      Navigator.pushReplacement(
        context,
        smoothPageRoute<void>(context, builder: (_) => destination),
      );
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: C.harbor,
      body: Center(
        child: FadeTransition(
          opacity: CurvedAnimation(parent: _c, curve: Curves.easeOut),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: C.marigold,
                  borderRadius: BorderRadius.circular(26),
                ),
                child: const Icon(
                  Icons.school_rounded,
                  size: 48,
                  color: C.harbor,
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'SmartTutor',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 32,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .5,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Find the right tutor in Chattogram',
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 18),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────── screens/login_screen.dart ─────────
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _form = GlobalKey<FormState>();
  final _id = TextEditingController();
  final _pw = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _pw.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await Services.auth.login(
        identifier: _id.text.trim(),
        password: _pw.text,
      );
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        smoothPageRoute<void>(context, builder: (_) => const MainShell()),
      );
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  void _forgot() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset password'),
        content: const Text('Password reset is not available in the app yet.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ResponsiveCenter(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Avatar('Smart Tutor', size: 52),
                  const SizedBox(height: 24),
                  const Text(
                    'Welcome back',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      color: C.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Log in to book tutors and continue your chats.',
                    style: TextStyle(color: C.muted),
                  ),
                  const SizedBox(height: 18),
                  const SizedBox(height: 22),
                  TextFormField(
                    controller: _id,
                    enabled: !_loading,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(
                      labelText: 'Email or username',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                    validator: Validators.loginIdentifier,
                  ),
                  const SizedBox(height: 16),
                  PasswordField(
                    controller: _pw,
                    enabled: !_loading,
                    action: TextInputAction.done,
                    validator: Validators.loginPassword,
                    onSubmitted: (_) => _submit(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: C.danger.soft(.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: C.danger,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(color: C.danger),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _loading ? null : _forgot,
                      child: const Text('Forgot password?'),
                    ),
                  ),
                  const SizedBox(height: 4),
                  AnimatedButtonInteraction(
                    enabled: !_loading,
                    child: FilledButton(
                      onPressed: _loading ? null : _submit,
                      child: _loading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Log in'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'New to SmartTutor?',
                        style: TextStyle(color: C.muted),
                      ),
                      TextButton(
                        onPressed: _loading
                            ? null
                            : () => Navigator.push(
                                context,
                                smoothPageRoute<void>(
                                  context,
                                  builder: (_) => const RegisterScreen(),
                                ),
                              ),
                        child: const Text('Create account'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────── screens/register_screen.dart ─────────
enum _NameCheck { idle, checking, available, taken, error }

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _pw = TextEditingController();
  final _pw2 = TextEditingController();
  final _emailOtp = TextEditingController();
  final _phoneOtp = TextEditingController();
  final _tutorSubjects = TextEditingController();
  final _tutorClassLevels = TextEditingController();
  final _monthlyFee = TextEditingController();

  String _role = 'student';
  String? _area, _grade, _mode;
  bool _agree = false, _agreeError = false, _submitting = false;
  bool _emailVerified = false, _phoneVerified = false;
  bool _emailCodeSent = false, _phoneCodeSent = false;
  bool _emailSending = false, _phoneSending = false;
  bool _emailVerifying = false, _phoneVerifying = false;
  String? _emailOtpError, _phoneOtpError;
  DateTime? _emailResendAt, _phoneResendAt;
  int _emailRequestVersion = 0, _phoneRequestVersion = 0;
  Timer? _otpCooldownTimer;
  late final StreamSubscription<String> _phoneVerificationSubscription;

  _NameCheck _nameCheck = _NameCheck.idle;
  Timer? _debounce;
  int _token = 0;

  @override
  void initState() {
    super.initState();
    _phoneVerificationSubscription = Services.auth.phoneVerificationUpdates
        .listen((verifiedPhone) {
          if (!mounted || Validators.phoneE164(_phone.text) != verifiedPhone) {
            return;
          }
          setState(() {
            _phoneVerified = true;
            _phoneCodeSent = false;
            _phoneSending = false;
            _phoneVerifying = false;
            _phoneOtpError = null;
          });
        });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _otpCooldownTimer?.cancel();
    _phoneVerificationSubscription.cancel();
    for (final c in [
      _name,
      _user,
      _email,
      _phone,
      _pw,
      _pw2,
      _tutorSubjects,
      _tutorClassLevels,
      _monthlyFee,
    ]) {
      c.dispose();
    }
    _emailOtp.dispose();
    _phoneOtp.dispose();
    super.dispose();
  }

  void _onUsernameChanged(String v) {
    _debounce?.cancel();
    final token = ++_token;
    if (Validators.username(v) != null) {
      setState(() => _nameCheck = _NameCheck.idle);
      return;
    }
    setState(() => _nameCheck = _NameCheck.checking);
    _debounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final free = await Services.auth.isUsernameAvailable(v.trim());
        if (!mounted || token != _token) return;
        setState(
          () => _nameCheck = free ? _NameCheck.available : _NameCheck.taken,
        );
      } on ServiceException {
        if (!mounted || token != _token) return;
        setState(() => _nameCheck = _NameCheck.error);
      }
    });
  }

  int _cooldownSeconds(OtpChannel channel) {
    final isEmail = channel == OtpChannel.email;
    final resendAt = isEmail ? _emailResendAt : _phoneResendAt;
    if (resendAt == null) return 0;
    final remaining = resendAt.difference(DateTime.now()).inSeconds;
    return remaining > 0 ? remaining : 0;
  }

  void _startCooldownTicker() {
    _otpCooldownTimer ??= Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return;
      setState(() {});
      if (_cooldownSeconds(OtpChannel.email) == 0 &&
          _cooldownSeconds(OtpChannel.phone) == 0) {
        timer.cancel();
        _otpCooldownTimer = null;
      }
    });
  }

  void _onEmailChanged(String _) {
    _emailRequestVersion++;
    setState(() {
      _emailVerified = false;
      _emailCodeSent = false;
      _emailSending = false;
      _emailVerifying = false;
      _emailOtpError = null;
      _emailResendAt = null;
      _emailOtp.clear();
    });
  }

  void _onPhoneChanged(String _) {
    _phoneRequestVersion++;
    setState(() {
      _phoneVerified = false;
      _phoneCodeSent = false;
      _phoneSending = false;
      _phoneVerifying = false;
      _phoneOtpError = null;
      _phoneResendAt = null;
      _phoneOtp.clear();
    });
  }

  Future<void> _requestOtp(OtpChannel channel) async {
    final isEmail = channel == OtpChannel.email;
    if (isEmail
        ? (_emailSending || _emailVerified)
        : (_phoneSending || _phoneVerified)) {
      return;
    }
    final target = isEmail ? _email.text.trim() : _phone.text.trim();
    final err = isEmail ? Validators.email(target) : Validators.phone(target);
    if (err != null) {
      showError(context, err);
      return;
    }
    final remaining = _cooldownSeconds(channel);
    if (remaining > 0) {
      showInfo(
        context,
        'Please wait $remaining seconds before requesting another code.',
      );
      return;
    }

    final requestVersion = isEmail
        ? ++_emailRequestVersion
        : ++_phoneRequestVersion;
    setState(() {
      if (isEmail) {
        _emailSending = true;
        _emailCodeSent = false;
        _emailOtp.clear();
        _emailOtpError = null;
      } else {
        _phoneSending = true;
        _phoneCodeSent = false;
        _phoneOtp.clear();
        _phoneOtpError = null;
      }
    });

    try {
      await Services.auth.requestOtp(channel: channel, target: target);
      final phoneToken = isEmail
          ? null
          : await Services.auth.phoneVerificationIdToken(target: target);
      if (!mounted ||
          requestVersion !=
              (isEmail ? _emailRequestVersion : _phoneRequestVersion)) {
        return;
      }
      setState(() {
        if (isEmail) {
          _emailSending = false;
          _emailCodeSent = true;
          _emailResendAt = DateTime.now().add(const Duration(seconds: 60));
        } else {
          _phoneSending = false;
          _phoneVerified = phoneToken != null;
          _phoneCodeSent = phoneToken == null;
          _phoneResendAt = DateTime.now().add(const Duration(seconds: 60));
        }
      });
      _startCooldownTicker();
    } on ServiceException catch (e) {
      if (!mounted ||
          requestVersion !=
              (isEmail ? _emailRequestVersion : _phoneRequestVersion)) {
        return;
      }
      final retryAfterSeconds = e.retryAfterSeconds;
      setState(() {
        if (isEmail) {
          _emailSending = false;
          _emailOtpError = e.message;
          if (retryAfterSeconds != null && retryAfterSeconds > 0) {
            _emailResendAt = DateTime.now().add(
              Duration(seconds: retryAfterSeconds),
            );
          }
        } else {
          _phoneSending = false;
          _phoneOtpError = e.message;
          if (retryAfterSeconds != null && retryAfterSeconds > 0) {
            _phoneResendAt = DateTime.now().add(
              Duration(seconds: retryAfterSeconds),
            );
          }
        }
      });
      if (retryAfterSeconds != null && retryAfterSeconds > 0) {
        _startCooldownTicker();
      }
    }
  }

  Future<void> _verifyOtp(OtpChannel channel) async {
    final isEmail = channel == OtpChannel.email;
    if (isEmail
        ? (_emailSending || _emailVerifying || _emailVerified)
        : (_phoneSending || _phoneVerifying || _phoneVerified)) {
      return;
    }
    final target = isEmail ? _email.text.trim() : _phone.text.trim();
    final code = (isEmail ? _emailOtp.text : _phoneOtp.text).trim();
    final codeSent = isEmail ? _emailCodeSent : _phoneCodeSent;
    if (!codeSent) {
      setState(() {
        if (isEmail) {
          _emailOtpError = 'Request an email code first.';
        } else {
          _phoneOtpError = 'Request a phone code first.';
        }
      });
      return;
    }
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() {
        if (isEmail) {
          _emailOtpError = 'Enter the 6-digit email code.';
        } else {
          _phoneOtpError = 'Enter the 6-digit phone code.';
        }
      });
      return;
    }

    final requestVersion = isEmail
        ? _emailRequestVersion
        : _phoneRequestVersion;
    setState(() {
      if (isEmail) {
        _emailVerifying = true;
        _emailOtpError = null;
      } else {
        _phoneVerifying = true;
        _phoneOtpError = null;
      }
    });
    try {
      final verified = await Services.auth.confirmOtp(
        channel: channel,
        target: target,
        code: code,
      );
      if (!mounted ||
          requestVersion !=
              (isEmail ? _emailRequestVersion : _phoneRequestVersion)) {
        return;
      }
      setState(() {
        if (isEmail) {
          _emailVerifying = false;
          _emailVerified = verified;
          if (!verified) {
            _emailOtpError = 'The email code is invalid or expired.';
          }
        } else {
          _phoneVerifying = false;
          _phoneVerified = verified;
          if (verified) {
            _phoneOtp.clear();
          }
          if (!verified) {
            _phoneOtpError = 'The phone code is invalid or expired.';
          }
        }
      });
    } on ServiceException catch (e) {
      if (!mounted ||
          requestVersion !=
              (isEmail ? _emailRequestVersion : _phoneRequestVersion)) {
        return;
      }
      setState(() {
        if (isEmail) {
          _emailVerifying = false;
          _emailOtpError = e.message;
        } else {
          _phoneVerifying = false;
          _phoneOtpError = e.message;
        }
      });
    }
  }

  Widget _otpStatus(OtpChannel channel) {
    final isEmail = channel == OtpChannel.email;
    final verified = isEmail ? _emailVerified : _phoneVerified;
    final error = isEmail ? _emailOtpError : _phoneOtpError;
    final sent = isEmail ? _emailCodeSent : _phoneCodeSent;
    if (verified) {
      return const Text(
        'Verified.',
        style: TextStyle(fontSize: 12, color: C.success),
      );
    }
    if (error != null) {
      return Text(error, style: const TextStyle(fontSize: 12, color: C.danger));
    }
    if (sent) {
      return const Text(
        'Code sent. It expires in 5 minutes.',
        style: TextStyle(fontSize: 12, color: C.muted),
      );
    }
    return const Text(
      'Not requested. Request a code to verify.',
      style: TextStyle(fontSize: 12, color: C.muted),
    );
  }

  Widget _otpCodeField(OtpChannel channel, bool busy) {
    final isEmail = channel == OtpChannel.email;
    final verified = isEmail ? _emailVerified : _phoneVerified;
    final sent = isEmail ? _emailCodeSent : _phoneCodeSent;
    final sending = isEmail ? _emailSending : _phoneSending;
    final verifying = isEmail ? _emailVerifying : _phoneVerifying;
    return TextFormField(
      controller: isEmail ? _emailOtp : _phoneOtp,
      enabled: !busy && !sending && !verified,
      keyboardType: TextInputType.number,
      maxLength: 6,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        labelText: isEmail
            ? 'Email verification code'
            : 'Phone verification code',
        counterText: '',
        suffixIcon: verified
            ? const Icon(Icons.check_circle, color: C.success)
            : TextButton(
                onPressed: busy || verifying || !sent
                    ? null
                    : () => _verifyOtp(channel),
                child: Text(verifying ? 'Verifying…' : 'Verify'),
              ),
      ),
      onChanged: (_) {
        if (isEmail && _emailOtpError != null) {
          setState(() => _emailOtpError = null);
        } else if (!isEmail && _phoneOtpError != null) {
          setState(() => _phoneOtpError = null);
        }
      },
    );
  }

  String _sendCodeLabel(OtpChannel channel) {
    final isEmail = channel == OtpChannel.email;
    if (isEmail ? _emailVerified : _phoneVerified) return 'Verified';
    final remaining = _cooldownSeconds(channel);
    if (remaining > 0) return 'Resend in ${remaining}s';
    return (isEmail ? _emailCodeSent : _phoneCodeSent)
        ? 'Resend code'
        : 'Send code';
  }

  String? _validateTutorList(String? value, int maxLength, String label) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter at least one $label.';
    final entries = text.split(',').map((entry) => entry.trim());
    if (entries.any((entry) => entry.isEmpty)) {
      return 'Separate each $label with a comma.';
    }
    if (entries.join(', ').length > maxLength) {
      return 'Keep $label within $maxLength characters.';
    }
    return null;
  }

  String? _validateTutorFee(String? value) {
    final fee = int.tryParse(value?.trim() ?? '');
    if (fee == null || fee < 0 || fee > 9007199254740991) {
      return 'Enter a non-negative whole-number monthly fee.';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    FocusScope.of(context).unfocus();
    final valid = _form.currentState!.validate();
    setState(() => _agreeError = !_agree);
    if (!valid || !_agree) {
      showError(context, 'Please fix the highlighted fields.');
      return;
    }
    if (_nameCheck != _NameCheck.available) {
      switch (_nameCheck) {
        case _NameCheck.checking:
          showInfo(context, 'Wait for the username check to finish.');
        case _NameCheck.taken:
          showError(context, 'This username is already in use. Try another.');
        case _NameCheck.error:
          showError(context, 'Unable to verify username. Try again.');
        case _NameCheck.idle:
          showInfo(context, 'Check username availability before continuing.');
        case _NameCheck.available:
          break;
      }
      return;
    }
    if (!_emailVerified) {
      showError(
        context,
        'Verify your email address before creating an account.',
      );
      return;
    }
    if (!_phoneVerified) {
      showError(
        context,
        'Verify your phone number before creating an account.',
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final firebasePhoneIdToken = await Services.auth.phoneVerificationIdToken(
        target: _phone.text.trim(),
      );
      if (firebasePhoneIdToken == null) {
        throw const ServiceException(
          'Phone verification expired. Verify your phone number again.',
        );
      }
      await Services.auth.register(
        RegistrationData(
          role: _role,
          fullName: _name.text.trim(),
          username: _user.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
          firebasePhoneIdToken: firebasePhoneIdToken,
          password: _pw.text,
          area: _area!,
          grade: _grade,
          teachingMode: _mode,
          tutorSubjects: _role == 'tutor' ? _tutorSubjects.text.trim() : null,
          tutorClassLevels: _role == 'tutor'
              ? _tutorClassLevels.text.trim()
              : null,
          monthlyFee: _role == 'tutor'
              ? int.parse(_monthlyFee.text.trim())
              : null,
        ),
      );
      if (!mounted) return;
      showSuccess(
        context,
        'Your account has been created. Please log in to continue.',
      );
      Navigator.pop(context);
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        if (e.statusCode == 403) {
          _emailVerified = false;
          _emailCodeSent = false;
          _emailOtpError = e.message;
          _emailOtp.clear();
        }
        if (e.statusCode == 401 ||
            e.message.contains('verified phone number')) {
          _phoneVerified = false;
          _phoneCodeSent = false;
          _phoneOtpError = e.message;
          _phoneOtp.clear();
        }
        if (e.statusCode == 409 &&
            e.message ==
                'This username is already in use. Please choose another.') {
          _nameCheck = _NameCheck.taken;
        }
      });
      showError(context, e.message);
    }
  }

  Widget? _usernameSuffix() {
    switch (_nameCheck) {
      case _NameCheck.checking:
        return const Padding(
          padding: EdgeInsets.all(14),
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      case _NameCheck.available:
        return const Icon(Icons.check_circle, color: C.success);
      case _NameCheck.taken:
        return const Icon(Icons.cancel, color: C.danger);
      case _NameCheck.error:
        return IconButton(
          tooltip: 'Retry username check',
          onPressed: () => _onUsernameChanged(_user.text),
          icon: const Icon(Icons.error_outline, color: C.danger),
        );
      case _NameCheck.idle:
        return null;
    }
  }

  String? get _usernameHelper => switch (_nameCheck) {
    _NameCheck.checking => 'Checking username availability…',
    _NameCheck.available => 'Username is available.',
    _NameCheck.taken => 'This username is already in use. Try another.',
    _NameCheck.error =>
      'Unable to verify username. Check your connection and try again.',
    _NameCheck.idle => 'Use 4–20 characters, start with a letter, and use letters, numbers, or underscores.',
  };

  @override
  Widget build(BuildContext context) {
    final busy = _submitting;
    return Scaffold(
      appBar: AppBar(title: const Text('Create account')),
      body: SafeArea(
        child: ResponsiveCenter(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 18),
                  const Text(
                    'I am a',
                    style: TextStyle(fontWeight: FontWeight.w600, color: C.ink),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'student',
                        label: Text('Student'),
                        icon: Icon(Icons.menu_book_outlined),
                      ),
                      ButtonSegment(
                        value: 'tutor',
                        label: Text('Tutor'),
                        icon: Icon(Icons.cast_for_education_outlined),
                      ),
                    ],
                    selected: {_role},
                    onSelectionChanged: busy
                        ? null
                        : (s) => setState(() => _role = s.first),
                  ),
                  const SizedBox(height: 20),
                  TextFormField(
                    controller: _name,
                    enabled: !busy,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(labelText: 'Full name'),
                    validator: Validators.fullName,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _user,
                    enabled: !busy,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    onChanged: _onUsernameChanged,
                    decoration: InputDecoration(
                      labelText: 'Username',
                      helperText: _usernameHelper,
                      helperMaxLines: 2,
                      suffixIcon: _usernameSuffix(),
                    ),
                    validator: (v) =>
                        Validators.username(v) ??
                        switch (_nameCheck) {
                          _NameCheck.checking =>
                            'Wait for the username check to finish.',
                          _NameCheck.taken =>
                            'This username is already in use. Try another.',
                          _NameCheck.error => 'Unable to verify username. Check your connection and try again.',
                          _NameCheck.idle =>
                            'Check username availability before continuing.',
                          _NameCheck.available => null,
                        },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _email,
                    enabled: !busy,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    onChanged: _onEmailChanged,
                    decoration: InputDecoration(
                      labelText: 'Email',
                      suffixIcon: TextButton(
                        onPressed:
                            busy ||
                                _emailVerified ||
                                _emailSending ||
                                _cooldownSeconds(OtpChannel.email) > 0
                            ? null
                            : () => _requestOtp(OtpChannel.email),
                        child: Text(
                          _emailSending
                              ? 'Sending…'
                              : _sendCodeLabel(OtpChannel.email),
                        ),
                      ),
                    ),
                    validator: Validators.email,
                  ),
                  _otpCodeField(OtpChannel.email, busy),
                  _otpStatus(OtpChannel.email),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _phone,
                    enabled: !busy,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    onChanged: _onPhoneChanged,
                    decoration: InputDecoration(
                      labelText: 'Mobile number',
                      prefixText: '+880 ',
                      helperText: 'A verification code expires in 5 minutes.',
                      suffixIcon: TextButton(
                        onPressed:
                            busy ||
                                _phoneVerified ||
                                _phoneSending ||
                                _cooldownSeconds(OtpChannel.phone) > 0
                            ? null
                            : () => _requestOtp(OtpChannel.phone),
                        child: Text(
                          _phoneSending
                              ? 'Sending…'
                              : _sendCodeLabel(OtpChannel.phone),
                        ),
                      ),
                    ),
                    validator: Validators.phone,
                  ),
                  _otpCodeField(OtpChannel.phone, busy),
                  _otpStatus(OtpChannel.phone),
                  const SizedBox(height: 14),
                  PasswordField(
                    controller: _pw,
                    enabled: !busy,
                    validator: Validators.password,
                    onChanged: (_) => setState(() {}),
                  ),
                  PasswordStrengthBar(_pw.text),
                  const SizedBox(height: 14),
                  PasswordField(
                    controller: _pw2,
                    enabled: !busy,
                    label: 'Confirm password',
                    validator: Validators.confirmPassword(() => _pw.text),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<String>(
                    initialValue: _area,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Area in Chattogram',
                    ),
                    items: areas
                        .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                        .toList(),
                    onChanged: busy ? null : (v) => setState(() => _area = v),
                    validator: Validators.required('your area'),
                  ),
                  const SizedBox(height: 14),
                  if (_role == 'tutor') ...[
                    TextFormField(
                      controller: _tutorSubjects,
                      enabled: !busy,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      decoration: const InputDecoration(
                        labelText: 'Subjects taught',
                        helperText: 'Separate multiple subjects with commas.',
                      ),
                      validator: (value) =>
                          _validateTutorList(value, 100, 'subject'),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _tutorClassLevels,
                      enabled: !busy,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      decoration: const InputDecoration(
                        labelText: 'Class levels taught',
                        helperText:
                            'Separate multiple class levels with commas.',
                      ),
                      validator: (value) =>
                          _validateTutorList(value, 30, 'class level'),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _monthlyFee,
                      enabled: !busy,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      decoration: const InputDecoration(
                        labelText: 'Monthly fee (৳)',
                      ),
                      validator: _validateTutorFee,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_role == 'student')
                    DropdownButtonFormField<String>(
                      initialValue: _grade,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Grade level',
                      ),
                      items: grades
                          .map(
                            (g) => DropdownMenuItem(value: g, child: Text(g)),
                          )
                          .toList(),
                      onChanged: busy
                          ? null
                          : (v) => setState(() => _grade = v),
                      validator: Validators.required('your grade level'),
                    )
                  else
                    DropdownButtonFormField<String>(
                      initialValue: _mode,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Teaching mode',
                      ),
                      items: teachingModes
                          .map(
                            (g) => DropdownMenuItem(value: g, child: Text(g)),
                          )
                          .toList(),
                      onChanged: busy ? null : (v) => setState(() => _mode = v),
                      validator: Validators.required('a teaching mode'),
                    ),
                  const SizedBox(height: 10),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _agree,
                    onChanged: busy
                        ? null
                        : (v) => setState(() {
                            _agree = v ?? false;
                            _agreeError = false;
                          }),
                    title: const Text(
                      'I agree to the Terms and Privacy Policy',
                    ),
                    subtitle: _agreeError
                        ? const Text(
                            'You need to agree to continue',
                            style: TextStyle(color: C.danger),
                          )
                        : null,
                  ),
                  const SizedBox(height: 14),
                  AnimatedButtonInteraction(
                    enabled: !busy,
                    child: FilledButton(
                      onPressed: busy ? null : _submit,
                      child: busy
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Create account'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────── screens/filter_sheet.dart ─────────
/// Returns the edited query, or null if dismissed.
Future<TutorQuery?> showFilterSheet(BuildContext context, TutorQuery current) {
  return showModalBottomSheet<TutorQuery>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.of(context).size.height * 0.9,
    ),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _FilterSheet(current),
  );
}

class _FilterSheet extends StatefulWidget {
  final TutorQuery initial;
  const _FilterSheet(this.initial);

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late TutorQuery d = widget.initial.copy();

  void _reset() => setState(() {
    d
      ..area = null
      ..classLevel = null
      ..mode = null
      ..feeMin = TutorQuery.feeFloor
      ..feeMax = TutorQuery.feeCeil
      ..minRating = 0
      ..sort = SortOption.bestMatch
      ..maxDistanceKm = null
      ..verifiedOnly = false
      ..availableOnly = true;
  });

  @override
  Widget build(BuildContext context) {
    final km = d.maxDistanceKm ?? TutorQuery.distanceAny;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Filters',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                ),
                TextButton(onPressed: _reset, child: const Text('Reset')),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String?>(
                      initialValue: d.area,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Area in Chattogram',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Any area'),
                        ),
                        ...areas.map(
                          (a) => DropdownMenuItem<String?>(
                            value: a,
                            child: Text(a),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => d.area = v),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      initialValue: d.classLevel,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Class level',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Any class level'),
                        ),
                        ...classLevels.map(
                          (c) => DropdownMenuItem<String?>(
                            value: c,
                            child: Text(c),
                          ),
                        ),
                      ],
                      onChanged: (v) => setState(() => d.classLevel = v),
                    ),
                    const SizedBox(height: 16),
                    const DemoBanner(
                      'Distance and verified filters are not supported by the server yet, so they are switched off for now.',
                    ),
                    const SizedBox(height: 12),
                    Opacity(
                      opacity: .45,
                      child: IgnorePointer(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              km >= TutorQuery.distanceAny
                                  ? 'Distance: any'
                                  : 'Within ${km.toStringAsFixed(0)} km (unavailable)',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Slider(
                              value: km,
                              min: 1,
                              max: TutorQuery.distanceAny,
                              divisions: 9,
                              label: km >= TutorQuery.distanceAny
                                  ? 'Any'
                                  : '${km.toStringAsFixed(0)} km',
                              onChanged: (v) => setState(
                                () => d.maxDistanceKm =
                                    v >= TutorQuery.distanceAny ? null : v,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Teaching mode',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final entry in teachingModeFilterOptions.entries)
                          ChoiceChip(
                            label: Text(entry.key),
                            selected: d.mode == entry.value,
                            onSelected: (selected) => setState(
                              () => d.mode = selected ? entry.value : null,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Monthly fee: ${formatTaka(d.feeMin)} to ${formatTaka(d.feeMax)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    RangeSlider(
                      values: RangeValues(
                        d.feeMin.toDouble(),
                        d.feeMax.toDouble(),
                      ),
                      min: TutorQuery.feeFloor.toDouble(),
                      max: TutorQuery.feeCeil.toDouble(),
                      divisions: 20,
                      labels: RangeLabels(
                        formatTaka(d.feeMin),
                        formatTaka(d.feeMax),
                      ),
                      onChanged: (v) => setState(() {
                        d.feeMin = v.start.round();
                        d.feeMax = v.end.round();
                      }),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Minimum rating: ${d.minRating == 0 ? 'any' : '${d.minRating.toStringAsFixed(0)} stars and above'}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Slider(
                      value: d.minRating,
                      min: 0,
                      max: 5,
                      divisions: 5,
                      label: d.minRating == 0
                          ? 'Any'
                          : '${d.minRating.toStringAsFixed(0)} stars',
                      onChanged: (v) => setState(() => d.minRating = v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Available tutors only'),
                      value: d.availableOnly,
                      onChanged: (value) =>
                          setState(() => d.availableOnly = value),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<SortOption>(
                      initialValue: d.sort,
                      decoration: const InputDecoration(
                        labelText: 'Sort tutors by',
                      ),
                      items: [
                        for (final option in [
                          SortOption.rating,
                          SortOption.feeLow,
                          SortOption.feeHigh,
                          SortOption.newest,
                          SortOption.bestMatch,
                        ])
                          DropdownMenuItem(
                            value: option,
                            child: Text(sortLabels[option]!),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => d.sort = value);
                        }
                      },
                    ),
                    const SizedBox(height: 16),
                    Opacity(
                      opacity: .45,
                      child: IgnorePointer(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'Verified tutor filter (unavailable)',
                              ),
                              value: d.verifiedOnly,
                              onChanged: (v) =>
                                  setState(() => d.verifiedOnly = v),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            AnimatedButtonInteraction(
              child: FilledButton(
                onPressed: () => Navigator.pop(context, d),
                child: const Text('Show results'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────── screens/search_screen.dart ─────────
class SearchScreen extends StatefulWidget {
  final String? initialSubject;
  const SearchScreen({super.key, this.initialSubject});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _keyword = TextEditingController();
  final _scroll = ScrollController();
  final Set<int> _animatedTutorIds = {};
  late TutorQuery _q = TutorQuery(subject: widget.initialSubject);
  PagedResult<Tutor>? _result;
  bool _loading = true, _mapView = false;
  String? _error;
  Timer? _debounce;
  int _token = 0;
  String? _lastKey; // request key of the latest search that was started

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _keyword.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _fetch({bool force = false}) async {
    // Skip a request identical to the one already loading or already shown.
    final key = _q.requestKey;
    if (!force &&
        key == _lastKey &&
        (_loading || (_result != null && _error == null))) {
      return;
    }
    _lastKey = key;
    final token = ++_token;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await Services.tutors.search(_q);
      if (!mounted || token != _token) return; // ignore stale responses
      setState(() {
        _result = r;
        _loading = false;
      });
    } on ServiceException catch (e) {
      if (!mounted || token != _token) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      debugPrint('Unexpected search error: $e');
      if (!mounted || token != _token) return;
      setState(() {
        _error = 'Something unexpected went wrong. Please try again.';
        _loading = false;
      });
    }
  }

  void _apply(void Function(TutorQuery q) change) {
    _q = _q.copy()..page = 1;
    change(_q);
    _fetch();
  }

  void _goToPage(int p) {
    if (p == _q.page) return;
    _q = _q.copy()..page = p;
    _fetch();
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _openFilters() async {
    final next = await showFilterSheet(context, _q);
    if (next == null || !mounted) return;
    _q = next..page = 1;
    _fetch();
  }

  void _clearAll() {
    _debounce?.cancel();
    _keyword.clear();
    _q = TutorQuery();
    _fetch();
  }

  List<Widget> _activeChips() {
    final modeLabel = switch (_q.mode) {
      'online' => 'Online',
      'offline' => 'Offline',
      'both' => 'Both',
      _ => _q.mode,
    };
    Widget chip(String label, VoidCallback onDelete) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InputChip(
        label: Text(label),
        onDeleted: onDelete,
        backgroundColor: Colors.white,
        side: const BorderSide(color: C.line),
      ),
    );
    return [
      if (_q.area != null) chip(_q.area!, () => _apply((q) => q.area = null)),
      if (_q.classLevel != null)
        chip(_q.classLevel!, () => _apply((q) => q.classLevel = null)),
      if (_q.mode != null)
        chip('$modeLabel lessons', () => _apply((q) => q.mode = null)),
      if (_q.hasFee)
        chip(
          '${formatTaka(_q.feeMin)} - ${formatTaka(_q.feeMax)}',
          () => _apply((q) {
            q.feeMin = TutorQuery.feeFloor;
            q.feeMax = TutorQuery.feeCeil;
          }),
        ),
      if (_q.minRating > 0)
        chip(
          '${_q.minRating.toStringAsFixed(0)}+ rating',
          () => _apply((q) => q.minRating = 0),
        ),
      if (!_q.availableOnly)
        chip(
          'Including unavailable tutors',
          () => _apply((q) => q.availableOnly = true),
        ),
      if (_q.sort != SortOption.bestMatch)
        chip(
          sortLabels[_q.sort]!,
          () => _apply((q) => q.sort = SortOption.bestMatch),
        ),
      if (_q.maxDistanceKm != null)
        chip(
          'Within ${_q.maxDistanceKm!.toStringAsFixed(0)} km',
          () => _apply((q) => q.maxDistanceKm = null),
        ),
      if (_q.verifiedOnly)
        chip(
          'Verified tutor filter unavailable',
          () => _apply((q) => q.verifiedOnly = false),
        ),
    ];
  }

  Widget _searchStateTransition(Widget child, Animation<double> animation) {
    final slide = animation.drive(
      Tween<Offset>(begin: const Offset(0, 0.025), end: Offset.zero),
    );
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(position: slide, child: child),
    );
  }

  Widget _body() {
    late final Widget child;
    if (_error != null) {
      child = KeyedSubtree(
        key: const ValueKey<String>('search-error'),
        child: ErrorView(message: _error!, onRetry: () => _fetch(force: true)),
      );
    } else {
      final r = _result;
      if (_loading && r == null) {
        child = const KeyedSubtree(
          key: ValueKey<String>('search-loading'),
          child: LoadingView(label: 'Searching tutors…'),
        );
      } else if (r == null) {
        child = const KeyedSubtree(
          key: ValueKey<String>('search-idle'),
          child: SizedBox.shrink(),
        );
      } else if (r.items.isEmpty && !_loading) {
        child = KeyedSubtree(
          key: const ValueKey<String>('search-empty'),
          child: EmptyView(
            icon: Icons.search_off,
            title: 'No tutors match',
            message: 'Try another subject, area or class level, or clear the filters.',
            actionLabel: 'Clear all filters',
            onAction: _clearAll,
          ),
        );
      } else if (_mapView) {
        child = KeyedSubtree(
          key: const ValueKey<String>('search-map'),
          child: MapPreview(r.items),
        );
      } else {
        child = KeyedSubtree(
          key: const ValueKey<String>('search-results-list'),
          child: Stack(
            children: [
              ListView.separated(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                itemCount: r.items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (_, i) {
                  final tutor = r.items[i];
                  final firstAppearance = _animatedTutorIds.add(tutor.id);
                  final disableAnimations = MediaQuery.of(context)
                      .disableAnimations;
                  return _TutorCardEntrance(
                    key: ValueKey<int>(tutor.id),
                    animate: firstAppearance && !disableAnimations,
                    disableAnimations: disableAnimations,
                    child: TutorCard(tutor),
                  );
                },
              ),
              if (_loading)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(minHeight: 3),
                ),
            ],
          ),
        );
      }
    }

    final reduceMotion = MediaQuery.of(context).disableAnimations;
    return AnimatedSwitcher(
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 220),
      reverseDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: _searchStateTransition,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [
          for (final previousChild in previousChildren)
            Positioned.fill(child: IgnorePointer(child: previousChild)),
          if (currentChild != null) Positioned.fill(child: currentChild),
        ],
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final chips = _activeChips();
    return SafeArea(
      child: ResponsiveCenter(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Find tutors by subject, area and class level',
                      style: TextStyle(color: C.muted),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Badge(
                    isLabelVisible: _q.activeFilterCount > 0,
                    label: Text('${_q.activeFilterCount}'),
                    child: IconButton.filled(
                      tooltip: 'Filters',
                      style: IconButton.styleFrom(
                        backgroundColor: C.harbor,
                        minimumSize: const Size(50, 50),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _openFilters,
                      icon: const Icon(Icons.tune),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('All subjects'),
                      selected: _q.subject == null,
                      onSelected: (_) => _apply((q) => q.subject = null),
                    ),
                  ),
                  for (final s in subjects)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(s),
                        selected: _q.subject == s,
                        onSelected: (sel) =>
                            _apply((q) => q.subject = sel ? s : null),
                      ),
                    ),
                ],
              ),
            ),
            if (chips.isNotEmpty)
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: chips,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      r == null
                          ? ''
                          : '${r.total} tutors · page ${r.page} of ${r.totalPages}',
                      style: const TextStyle(color: C.muted, fontSize: 13),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      setState(() {
                        _mapView = !_mapView;
                      });
                    },
                    icon: Icon(
                      _mapView ? Icons.view_list : Icons.map_outlined,
                      color: C.harbor,
                    ),
                    label: Text(
                      _mapView ? 'List View' : 'Map View',
                      style: const TextStyle(
                        color: C.harbor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(child: _body()),
            if (!_mapView && r != null && r.total > 0)
              Pager(page: r.page, pages: r.totalPages, onChange: _goToPage),
          ],
        ),
      ),
    );
  }
}

// ───────── screens/booking_sheet.dart ─────────
/// Returns the created booking request, or null if dismissed.
Future<Booking?> showBookingSheet(
  BuildContext context,
  Tutor tutor, {
  String? subject,
  DateTime? date,
  String? slot,
}) {
  return showModalBottomSheet<Booking>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) =>
        _BookingSheet(tutor: tutor, subject: subject, date: date, slot: slot),
  );
}

class _BookingSheet extends StatefulWidget {
  final Tutor tutor;
  final String? subject, slot;
  final DateTime? date;
  const _BookingSheet({
    required this.tutor,
    this.subject,
    this.date,
    this.slot,
  });

  @override
  State<_BookingSheet> createState() => _BookingSheetState();
}

class _BookingSheetState extends State<_BookingSheet> {
  final _note = TextEditingController();
  late String _subject = widget.subject ?? widget.tutor.subjects.first;
  late DateTime? _date = widget.date;
  late String? _slot = widget.slot;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// Real tutors from the API have no weekly schedule yet; for them the
  /// student proposes a preferred time and the tutor would confirm it.
  bool get _hasSchedule => widget.tutor.availability.isNotEmpty;

  List<String> get _slotsForDate => _date == null
      ? const []
      : (_hasSchedule
            ? (widget.tutor.availability[_date!.weekday] ?? const [])
            : _slots);

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final first = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(const Duration(days: 1));
    final picked = await showDatePicker(
      context: context,
      initialDate:
          _date ??
          (_hasSchedule
              ? nextDateFor(widget.tutor.availability.keys.first)
              : first),
      firstDate: first,
      lastDate: first.add(const Duration(days: 90)),
      helpText: _hasSchedule
          ? 'Pick a day the tutor is available'
          : 'Pick your preferred day',
      selectableDayPredicate: (d) =>
          !_hasSchedule || widget.tutor.availability.containsKey(d.weekday),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _date = picked;
      if (!_slotsForDate.contains(_slot)) _slot = null;
      _error = null;
    });
  }

  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final b = await Services.bookings.create(
        tutor: widget.tutor,
        subject: _subject,
        date: _date!,
        slot: _slot!,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
      );
      if (!mounted) return;
      Navigator.pop(context, b);
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _date != null && _slot != null && widget.tutor.isAvailable;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        0,
        24,
        MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Book ${widget.tutor.name}',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Choose a preferred time. The tutor will review your request.',
                style: TextStyle(color: C.muted),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _subject,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Subject'),
                items: widget.tutor.subjects
                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                    .toList(),
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _subject = v ?? _subject),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.calendar_month_outlined),
                label: Text(_date == null ? 'Pick a date' : formatDate(_date!)),
                onPressed: _busy ? null : _pickDate,
              ),
              const SizedBox(height: 12),
              if (_date == null)
                const Text(
                  'Choose a date to see available times.',
                  style: TextStyle(color: C.muted),
                )
              else ...[
                Text(
                  _hasSchedule
                      ? 'Available times'
                      : 'Preferred times (the tutor will confirm)',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final s in _slotsForDate)
                      ChoiceChip(
                        label: Text(s),
                        selected: _slot == s,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _slot = s),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                enabled: !_busy,
                maxLength: 150,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Note to tutor (optional)',
                ),
              ),
              if (!widget.tutor.isAvailable)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    'This tutor is not accepting new students right now.',
                    style: TextStyle(color: C.danger),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: const TextStyle(color: C.danger)),
                ),
              AnimatedButtonInteraction(
                enabled: ready && !_busy,
                child: FilledButton(
                  onPressed: (!ready || _busy) ? null : _confirm,
                  child: _busy
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          'Send booking request · ${formatTaka(widget.tutor.monthlyFee)}/month',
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

// ───────── screens/tutor_profile_screen.dart ─────────

class TutorCommentReactionHandler {
  final Set<String> _pendingCommentIds = {};

  Future<void> react({
    required TutorService service,
    required int tutorId,
    required TutorComment comment,
    required Reaction reaction,
    required List<TutorComment>? Function() getComments,
    required bool Function() isMounted,
    required void Function(List<TutorComment>) onUpdated,
  }) async {
    if (!_pendingCommentIds.add(comment.id)) return;

    try {
      final updated = await service.react(tutorId, comment.id, reaction);
      if (!isMounted()) return;

      final comments = getComments();
      final index =
          comments?.indexWhere((current) => current.id == updated.id) ?? -1;
      if (index < 0) return;

      final nextComments = List<TutorComment>.of(comments!);
      nextComments[index] = updated;
      onUpdated(nextComments);
    } finally {
      _pendingCommentIds.remove(comment.id);
    }
  }
}

class TutorProfileScreen extends StatefulWidget {
  final Tutor tutor;
  const TutorProfileScreen(this.tutor, {super.key});

  @override
  State<TutorProfileScreen> createState() => _TutorProfileScreenState();
}

class _TutorProfileScreenState extends State<TutorProfileScreen> {
  final _commentCtrl = TextEditingController();
  List<TutorComment>? _comments;
  final _commentReactionHandler = TutorCommentReactionHandler();
  String? _commentsError, _commentFieldError;
  bool _posting = false, _rating = false;
  int? _myRating;
  TutorRatingSummary? _ratingSummary;
  YoutubePlayerController? _introVideoController;
  late final TutorRealtimeService _realtime = TutorRealtimeService(
    tokenProvider: _readRealtimeToken,
  );
  StreamSubscription<TutorComment>? _realtimeSubscription;
  StreamSubscription<TutorReactionUpdate>? _reactionUpdateSubscription;
  final Map<String, TutorReactionUpdate> _pendingReactionUpdates = {};

  Tutor get t => widget.tutor;
  String? _youtubeVideoId(String? url) {
    if (url == null || url.trim().isEmpty) return null;

    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;

    if (uri.host.contains('youtu.be')) {
      return uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    }

    final videoId = uri.queryParameters['v'];
    if (videoId != null && videoId.isNotEmpty) {
      return videoId;
    }

    final segments = uri.pathSegments;
    final index = segments.indexWhere(
      (s) => ['embed', 'shorts', 'live'].contains(s),
    );

    if (index >= 0 && index + 1 < segments.length) {
      return segments[index + 1];
    }

    return null;
  }

  @override
  void initState() {
    super.initState();

    // Initialize YouTube intro video
    final videoId = _youtubeVideoId(t.introVideoUrl);

    if (videoId != null) {
      _introVideoController = YoutubePlayerController.fromVideoId(
        videoId: videoId,
        autoPlay: false,
        params: const YoutubePlayerParams(
          showControls: true,
          showFullscreenButton: true,
        ),
      );
    }

    _loadComments();
    _realtimeSubscription = _realtime.comments.listen((comment) {
      if (!mounted) return;
      setState(() => _upsertComment(comment));
    });
    _reactionUpdateSubscription = _realtime.reactionUpdates.listen(
      _handleReactionUpdate,
    );
    _joinTutorRoom(t.id);
    _loadMyRating();
    _loadRatingSummary();
  }

  @override
  void didUpdateWidget(covariant TutorProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tutor.id != widget.tutor.id) {
      _comments = null;
      _commentsError = null;
      _commentFieldError = null;
      _posting = false;
      _pendingReactionUpdates.clear();
      _joinTutorRoom(widget.tutor.id);
      _loadComments(widget.tutor.id);
    }
  }

  Future<String?> _readRealtimeToken() async {
    final auth = Services.auth;
    if (auth is! RestAuthService) return null;
    if (auth.token == null || auth.token!.isEmpty) await auth.restoreToken();
    return auth.token;
  }

  Future<void> _joinTutorRoom(int tutorId) async {
    if (!mounted || tutorId != t.id) return;
    try {
      await _realtime.joinTutor(tutorId);
    } catch (error) {
      debugPrint('Could not join tutor realtime room: $error');
    }
  }

  void _upsertComment(TutorComment comment) {
    final comments = List<TutorComment>.of(_comments ?? const []);
    final index = comments.indexWhere((existing) => existing.id == comment.id);
    if (index >= 0) {
      comments[index] = comment;
    } else {
      comments.insert(0, comment);
    }
    _comments = comments;
  }

  void _handleReactionUpdate(TutorReactionUpdate update) {
    if (!mounted || update.tutorId != t.id) return;
    if (_comments == null) {
      _pendingReactionUpdates[update.commentId] = update;
      return;
    }

    final updatedComments = applyTutorReactionUpdate(
      displayedTutorId: t.id,
      comments: _comments,
      update: update,
    );
    if (identical(updatedComments, _comments)) return;
    setState(() => _comments = updatedComments);
  }

  @override
  void dispose() {
    _realtimeSubscription?.cancel();
    _reactionUpdateSubscription?.cancel();
    _realtime.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadMyRating() async {
    try {
      final r = await Services.tutors.myRating(t.id);
      if (!mounted) return;
      setState(() => _myRating = r);
    } on ServiceException catch (e) {
      if (!mounted) return;
      showError(context, e.message);
    }
  }

  Future<void> _loadRatingSummary() async {
    try {
      final summary = await Services.tutors.ratingSummary(t.id);

      if (!mounted) return;

      setState(() {
        _ratingSummary = summary;
        _myRating = summary.myRating;
      });
    } on ServiceException catch (e) {
      if (!mounted) return;
      showError(context, e.message);
    }
  }

  Future<void> _loadComments([int? tutorId]) async {
    final requestedTutorId = tutorId ?? t.id;
    _pendingReactionUpdates.clear();
    setState(() {
      _comments = null;
      _commentsError = null;
    });
    try {
      final list = await Services.tutors.comments(requestedTutorId);
      if (!mounted || requestedTutorId != t.id) return;
      setState(() {
        var comments = mergeTutorCommentsForTutor(
          requestedTutorId: requestedTutorId,
          displayedTutorId: t.id,
          current: _comments ?? const <TutorComment>[],
          fetched: list,
        );
        for (final update in _pendingReactionUpdates.values) {
          comments =
              applyTutorReactionUpdate(
                displayedTutorId: t.id,
                comments: comments,
                update: update,
              ) ??
              comments;
        }
        _pendingReactionUpdates.clear();
        _comments = comments;
      });
    } on ServiceException catch (e) {
      if (!mounted || requestedTutorId != t.id) return;
      setState(() => _commentsError = e.message);
    }
  }

  Future<void> _postComment() async {
    final tutorId = t.id;
    final text = _commentCtrl.text.trim();
    if (text.length < 3) {
      setState(() => _commentFieldError = 'Write at least 3 characters');
      return;
    }
    setState(() {
      _posting = true;
      _commentFieldError = null;
    });
    try {
      final c = await Services.tutors.addComment(tutorId, text);
      if (!mounted || tutorId != t.id) return;
      _commentCtrl.clear();
      setState(() {
        _posting = false;
        _upsertComment(c);
      });
      showSuccess(context, 'Comment added.');
    } on ServiceException catch (e) {
      if (!mounted || tutorId != t.id) return;
      setState(() => _posting = false);
      showError(context, e.message);
    }
  }

  Future<void> _react(TutorComment c, Reaction r) async {
    try {
      await _commentReactionHandler.react(
        service: Services.tutors,
        tutorId: t.id,
        comment: c,
        reaction: r,
        getComments: () => _comments,
        isMounted: () => mounted,
        onUpdated: (comments) => setState(() => _comments = comments),
      );
    } on ServiceException catch (e) {
      if (!mounted) return;
      showError(context, e.message);
    }
  }

  Future<void> _rate(int stars) async {
    if (_rating) return;

    setState(() => _rating = true);

    try {
      await Services.tutors.rate(t.id, stars);

      if (!mounted) return;

      setState(() {
        _myRating = stars;
        _rating = false;
      });

      await _loadRatingSummary();
      if (!mounted) return;

      showSuccess(
        context,
        'Your $stars-star rating has been saved successfully.',
      );
    } on ServiceException catch (e) {
      if (!mounted) return;

      setState(() => _rating = false);
      showError(context, e.message);
    }
  }

  Widget _buildRatingBreakdownRow(int star) {
    final count = _ratingSummary?.breakdown[star] ?? 0;
    final total = _ratingSummary?.totalRatings ?? 0;

    final progress = total == 0 ? 0.0 : count / total;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: Text(
              '$star',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          const Icon(Icons.star_rounded, color: C.marigold, size: 17),
          const SizedBox(width: 10),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 8,
                backgroundColor: C.muted.withValues(alpha: 0.15),
                valueColor: const AlwaysStoppedAnimation<Color>(C.marigold),
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 25,
            child: Text(
              '$count',
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 12, color: C.muted),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _book({DateTime? date, String? slot}) async {
    final b = await showBookingSheet(context, t, date: date, slot: slot);
    if (b == null || !mounted) return;
    showSuccess(
      context,
      'Booking request sent for ${formatDate(b.date)}, ${b.slot}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final days = weekOrder.where(t.availability.containsKey).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Tutor profile')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: AnimatedButtonInteraction(
            enabled: t.isAvailable && !t.isSample,
            child: FilledButton(
              onPressed: t.isAvailable && !t.isSample ? () => _book() : null,
              child: Text(
                t.isSample
                    ? 'Booking unavailable for preview profile'
                    : t.isAvailable
                    ? 'Book a session · ${formatTaka(t.monthlyFee)}/month'
                    : 'Currently not available',
              ),
            ),
          ),
        ),
      ),
      body: ResponsiveCenter(
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          children: [
            if (t.isSample) ...[
              const DemoBanner(
                'Preview profile. Details, badges, and reviews are illustrative and may not represent a real tutor.',
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Avatar(t.name, size: 84, imageUrl: t.profileImageUrl),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              t.name,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (t.verified)
                            const Padding(
                              padding: EdgeInsets.only(left: 6),
                              child: Icon(Icons.verified, color: C.sea),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        t.education ?? 'Teaches ${t.subjects.join(', ')}',
                        style: const TextStyle(color: C.muted),
                      ),
                      const SizedBox(height: 6),
                      RatingChip(t.rating, count: t.reviewCount),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (t.experienceYears != null)
                  _Stat('${t.experienceYears} yrs', 'Experience'),
                _Stat(formatTaka(t.monthlyFee), 'Per month'),
                if (t.classLevel != null) _Stat(t.classLevel!, 'Class level'),
                if (t.mode != null) _Stat(t.mode!, 'Mode'),
                if (t.area.isNotEmpty) _Stat(t.area, 'Area'),
                _Stat(t.isAvailable ? 'Available' : 'Unavailable', 'Status'),
              ],
            ),

            const SizedBox(height: 22),
            if (t.bio != null) ...[
              const SectionTitle('About'),
              const SizedBox(height: 6),
              Text(t.bio!, style: const TextStyle(color: C.ink, height: 1.45)),
              const SizedBox(height: 18),
            ],
            const SectionTitle('Subjects'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in t.subjects)
                  Chip(
                    label: Text(s),
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: C.line),
                  ),
              ],
            ),
            if (days.isNotEmpty) ...[
              const SizedBox(height: 18),
              const SectionTitle('Weekly availability'),
              const SizedBox(height: 4),
              const Text(
                'Tap a time to book it.',
                style: TextStyle(color: C.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              for (final d in days)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 44,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            weekdayShort[d]!,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: C.harbor,
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 0,
                          children: [
                            for (final s in t.availability[d]!)
                              ActionChip(
                                label: Text(s),
                                onPressed: () =>
                                    _book(date: nextDateFor(d), slot: s),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 14),
            const SectionTitle('Intro video'),
            const SizedBox(height: 8),

            if (_introVideoController != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: YoutubePlayer(
                  controller: _introVideoController!,
                  aspectRatio: 16 / 9,
                ),
              )
            else
              Container(
                height: 170,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: C.harbor,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.play_circle_fill, size: 54, color: C.marigold),
                    SizedBox(height: 6),
                    Text(
                      'No intro video available',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 22),
            const SectionTitle('Tutor Rating'),
            const SizedBox(height: 8),

            Row(
              children: [
                const Icon(Icons.star_rounded, color: C.marigold, size: 32),
                const SizedBox(width: 6),

                Text(
                  (_ratingSummary?.averageRating ?? t.rating).toStringAsFixed(
                    1,
                  ),
                  style: const TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                const SizedBox(width: 10),

                Text(
                  '/ 5.0',
                  style: const TextStyle(color: C.muted, fontSize: 14),
                ),

                const SizedBox(width: 12),

                Text(
                  '(${_ratingSummary?.totalRatings ?? t.reviewCount ?? 0} ${(_ratingSummary?.totalRatings ?? t.reviewCount ?? 0) == 1 ? 'rating' : 'ratings'})',
                  style: const TextStyle(color: C.muted, fontSize: 13),
                ),
              ],
            ),

            const SizedBox(height: 18),
            const SectionTitle('Rating Breakdown'),
            const SizedBox(height: 8),

            if (_ratingSummary == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: LinearProgressIndicator(),
              )
            else
              for (var star = 5; star >= 1; star--)
                _buildRatingBreakdownRow(star),

            const SizedBox(height: 18),

            const SizedBox(height: 18),
            const SectionTitle('Rate this tutor'),
            const SizedBox(height: 4),
            Text(
              _myRating == null
                  ? 'Tap a star to rate this tutor.'
                  : 'Your rating: $_myRating of 5',
              style: const TextStyle(color: C.muted, fontSize: 13),
            ),
            Row(
              children: [
                for (var i = 1; i <= 5; i++)
                  IconButton(
                    tooltip: '$i star${i == 1 ? '' : 's'}',
                    onPressed: _rating ? null : () => _rate(i),
                    icon: Icon(
                      i <= (_myRating ?? 0)
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: C.marigold,
                      size: 34,
                    ),
                  ),
                if (_rating)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            SectionTitle(
              'Comments${_comments == null ? '' : ' (${_comments!.length})'}',
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _commentCtrl,
                    enabled: !_posting,
                    maxLength: 300,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.newline,
                    onChanged: (_) {
                      if (_commentFieldError != null) {
                        setState(() => _commentFieldError = null);
                      }
                    },
                    decoration: InputDecoration(
                      hintText: 'Write a comment',
                      errorText: _commentFieldError,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: IconButton.filled(
                    tooltip: 'Post comment',
                    style: IconButton.styleFrom(
                      backgroundColor: C.sea,
                      minimumSize: const Size(50, 50),
                    ),
                    onPressed: _posting ? null : _postComment,
                    icon: _posting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_commentsError != null)
              ErrorView(message: _commentsError!, onRetry: _loadComments)
            else if (_comments == null)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_comments!.isEmpty)
              const EmptyView(
                icon: Icons.chat_bubble_outline,
                title: 'No comments yet',
                message: 'Be the first to share your experience.',
              )
            else
              for (final c in _comments!)
                CommentTile(comment: c, onReact: (r) => _react(c, r)),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  final String value, label;
  const _Stat(this.value, this.label);

  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: C.line),
      ),
      child: Column(
        children: [
          Text(
            value,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: C.harbor,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11, color: C.muted)),
        ],
      ),
    ),
  );
}

// ───────── screens/bookings_screen.dart ─────────
class BookingsScreen extends StatefulWidget {
  const BookingsScreen({super.key});

  @override
  State<BookingsScreen> createState() => _BookingsScreenState();
}

class _BookingsScreenState extends State<BookingsScreen> {
  late final BookingRealtimeService _realtime = BookingRealtimeService(
    tokenProvider: _bookingToken,
  );
  StreamSubscription<void>? _realtimeSubscription;
  List<Booking>? _items;
  String? _error;
  bool _upcoming = true;
  bool _isTutor = false;
  String? _cancelling;
  String? _responding;

  @override
  void initState() {
    super.initState();
    Services.bookings.revision.addListener(_load);
    _realtimeSubscription = _realtime.updates.listen((_) => _load());
    _connectRealtime();
    _load();
  }

  @override
  void dispose() {
    Services.bookings.revision.removeListener(_load);
    _realtimeSubscription?.cancel();
    _realtime.dispose();
    super.dispose();
  }

  Future<String?> _bookingToken() async {
    final auth = Services.auth;
    if (auth is! RestAuthService) return null;
    if (auth.token == null || auth.token!.isEmpty) await auth.restoreToken();
    return auth.token;
  }

  Future<void> _connectRealtime() async {
    try {
      await _realtime.connect();
    } catch (error) {
      debugPrint('Booking notifications unavailable: $error');
    }
  }

  Future<void> _load() async {
    if (mounted) setState(() => _error = null);
    try {
      final profile = await Services.profile.getProfile();
      final list = await Services.bookings.list();
      if (!mounted) return;
      setState(() {
        _isTutor = profile.isTutor;
        _items = list;
      });
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  Future<void> _respond(Booking booking, BookingStatus status) async {
    setState(() => _responding = booking.id);
    try {
      await Services.bookings.respond(booking.id, status);
      if (!mounted) return;
      setState(() => _responding = null);
      await _load();
      if (mounted)
        showSuccess(
          context,
          status == BookingStatus.accepted
              ? 'Booking accepted.'
              : 'Booking rejected.',
        );
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _responding = null);
      showError(context, e.message);
    }
  }

  Future<void> _cancel(Booking b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this booking?'),
        content: Text('${b.tutor.name} · ${formatDate(b.date)}, ${b.slot}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep it'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Cancel booking',
              style: TextStyle(color: C.danger),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _cancelling = b.id);
    try {
      await Services.bookings.cancel(b.id);
      if (!mounted) return;
      setState(() => _cancelling = null);
      showSuccess(context, 'Booking cancelled.');
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _cancelling = null);
      showError(context, e.message);
    }
  }

  (String, Color) _statusStyle(BookingStatus s) => switch (s) {
    BookingStatus.pending => ('Pending', const Color(0xFF8A5A0B)),
    BookingStatus.accepted => ('Accepted', C.success),
    BookingStatus.rejected => ('Rejected', C.danger),
    BookingStatus.completed => ('Completed', C.muted),
    BookingStatus.cancelled => ('Cancelled', C.danger),
  };

  Widget _body() {
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    if (_items == null) return const LoadingView(label: 'Loading bookings…');
    final shown = _items!.where((b) => b.isUpcoming == _upcoming).toList();
    if (shown.isEmpty) {
      return EmptyView(
        icon: Icons.event_busy_outlined,
        title: _upcoming ? 'No upcoming bookings' : 'No past bookings',
        message: _upcoming
            ? 'Open a tutor profile and tap a time to book a session.'
            : 'Completed and cancelled sessions appear here.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        itemCount: shown.length,
        separatorBuilder: (_, _) => const SizedBox(height: 12),
        itemBuilder: (_, i) {
          final b = shown[i];
          final (label, color) = _statusStyle(b.status);
          final heading = _isTutor
              ? (b.studentName ?? 'Student')
              : b.tutor.name;
          return InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _isTutor
                ? null
                : () => Navigator.push(
                    context,
                    smoothPageRoute<void>(
                      context,
                      builder: (_) => TutorProfileScreen(b.tutor),
                    ),
                  ),
            child: Ink(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: C.line),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Avatar(
                        heading,
                        size: 48,
                        imageUrl: b.tutor.profileImageUrl,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              heading,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${b.subject} · ${formatDate(b.date)}, ${b.slot}',
                              style: const TextStyle(
                                color: C.muted,
                                fontSize: 13,
                              ),
                            ),
                            if (b.note != null && b.note!.isNotEmpty)
                              Text(
                                '${_isTutor ? 'Student' : 'Your'} message: ${b.note}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: C.muted,
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: color.soft(.14),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (b.tutorResponse != null && b.tutorResponse!.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Tutor response: ${b.tutorResponse}',
                          style: const TextStyle(color: C.muted),
                        ),
                      ),
                    ),
                  if (_isTutor && b.status == BookingStatus.pending)
                    _responding == b.id
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                onPressed: () =>
                                    _respond(b, BookingStatus.rejected),
                                child: const Text(
                                  'Reject',
                                  style: TextStyle(color: C.danger),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton.tonal(
                                onPressed: () =>
                                    _respond(b, BookingStatus.accepted),
                                child: const Text('Accept'),
                              ),
                            ],
                          ),
                  if (!_isTutor && b.status == BookingStatus.pending)
                    Align(
                      alignment: Alignment.centerRight,
                      child: _cancelling == b.id
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : TextButton(
                              onPressed: () => _cancel(b),
                              child: const Text(
                                'Cancel booking',
                                style: TextStyle(color: C.danger),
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

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ResponsiveCenter(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Your bookings',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Text(
                'Booking requests and tutor responses are saved to your account.',
                style: TextStyle(color: C.muted),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: true, label: Text('Upcoming')),
                  ButtonSegment(value: false, label: Text('Past')),
                ],
                selected: {_upcoming},
                onSelectionChanged: (s) => setState(() => _upcoming = s.first),
              ),
            ),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }
}

// ───────── screens/chatbot_screen.dart ─────────
class ChatbotScreen extends StatefulWidget {
  const ChatbotScreen({super.key});

  @override
  State<ChatbotScreen> createState() => _ChatbotScreenState();
}

class _ChatbotScreenState extends State<ChatbotScreen> {
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  late final List<ChatMessage> _msgs = [
    ChatMessage(fromUser: false, text: Services.chat.welcome),
  ];
  bool _typing = false;

  static const _suggestions = [
    'Math tutor in Khulshi',
    'Under ৳5,000 per month',
    'Online HSC Physics',
    'English in Agrabad',
  ];

  @override
  void dispose() {
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _ctrl.text).trim();
    if (text.isEmpty || _typing) return;
    _ctrl.clear();
    setState(() {
      _msgs.add(ChatMessage(fromUser: true, text: text));
      _typing = true;
    });
    _scrollToEnd();
    try {
      final reply = await Services.chat.reply(text);
      if (!mounted) return;
      setState(() {
        _msgs.add(reply);
        _typing = false;
      });
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() {
        _msgs.add(ChatMessage(fromUser: false, text: e.message));
        _typing = false;
      });
    }
    _scrollToEnd();
  }

  void _clear() {
    setState(() {
      _msgs
        ..clear()
        ..add(ChatMessage(fromUser: false, text: Services.chat.welcome));
    });
  }

  @override
  Widget build(BuildContext context) {
    final maxBubble = MediaQuery.of(context).size.width * .78;
    return SafeArea(
      child: ResponsiveCenter(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Tutor assistant',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Clear chat',
                    onPressed: _typing ? null : _clear,
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: DemoBanner(
                'AI replies use the local assistant. Tutor cards come from SmartTutor listings.',
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.all(16),
                itemCount: _msgs.length + (_typing ? 1 : 0),
                itemBuilder: (_, i) {
                  if (i == _msgs.length) {
                    return const Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: Text(
                          'Assistant is typing…',
                          style: TextStyle(color: C.muted),
                        ),
                      ),
                    );
                  }
                  final m = _msgs[i];
                  return Column(
                    crossAxisAlignment: m.fromUser
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    children: [
                      Container(
                        constraints: BoxConstraints(maxWidth: maxBubble),
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: m.fromUser ? C.harbor : Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: m.fromUser ? null : Border.all(color: C.line),
                        ),
                        child: Text(
                          m.text,
                          style: TextStyle(
                            color: m.fromUser ? Colors.white : C.ink,
                            height: 1.35,
                          ),
                        ),
                      ),
                      for (final t in m.tutors)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: TutorCard(t),
                        ),
                    ],
                  );
                },
              ),
            ),
            SizedBox(
              height: 46,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final s in _suggestions)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        label: Text(s),
                        onPressed: _typing ? null : () => _send(s),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctrl,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: 'Ask about tutors',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Send',
                    style: IconButton.styleFrom(
                      backgroundColor: C.sea,
                      minimumSize: const Size(50, 50),
                    ),
                    onPressed: _typing ? null : _send,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────── screens/edit_profile_screen.dart ─────────
class EditTutorProfileScreen extends StatefulWidget {
  final Tutor tutor;

  const EditTutorProfileScreen({required this.tutor, super.key});

  @override
  State<EditTutorProfileScreen> createState() => _EditTutorProfileScreenState();
}

class _EditTutorProfileScreenState extends State<EditTutorProfileScreen> {
  final _form = GlobalKey<FormState>();
  late final _subject = TextEditingController(
    text: widget.tutor.subjects.join(', '),
  );
  late final _classLevel = TextEditingController(
    text: widget.tutor.classLevel ?? '',
  );
  late final _location = TextEditingController(text: widget.tutor.area);
  late final _monthlyFee = TextEditingController(
    text: widget.tutor.monthlyFee.toString(),
  );
  late final _education = TextEditingController(
    text: widget.tutor.education ?? '',
  );
  late final _experienceYears = TextEditingController(
    text: widget.tutor.experienceYears?.toString() ?? '',
  );
  late final _bio = TextEditingController(text: widget.tutor.bio ?? '');
  late final _introVideoUrl = TextEditingController(
    text: widget.tutor.introVideoUrl ?? '',
  );
  late String _teachingMode = _teachingModeLabel(widget.tutor.mode);
  late bool _isAvailable = widget.tutor.isAvailable;
  bool _saving = false;
  String? _error;

  String _teachingModeLabel(String? value) =>
      switch (value?.trim().toLowerCase()) {
        'home' || 'offline' => 'Home',
        'online' => 'Online',
        _ => 'Both',
      };

  @override
  void dispose() {
    for (final controller in [
      _subject,
      _classLevel,
      _location,
      _monthlyFee,
      _education,
      _experienceYears,
      _bio,
      _introVideoUrl,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) return;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await Services.tutors.updateMyTutorProfile(
        TutorProfileUpdate(
          subject: _subject.text.trim(),
          classLevel: _classLevel.text.trim(),
          location: _location.text.trim(),
          monthlyFee: int.parse(_monthlyFee.text.trim()),
          teachingMode: _teachingMode.toLowerCase(),
          education: _education.text.trim().isEmpty
              ? null
              : _education.text.trim(),
          experienceYears: _experienceYears.text.trim().isEmpty
              ? null
              : int.parse(_experienceYears.text.trim()),
          bio: _bio.text.trim().isEmpty ? null : _bio.text.trim(),
          introVideoUrl: _introVideoUrl.text.trim().isEmpty
              ? null
              : _introVideoUrl.text.trim(),
          isAvailable: _isAvailable,
        ),
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not update your tutor profile. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Edit Profile')),
    body: SafeArea(
      child: ResponsiveCenter(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              TextFormField(
                key: const ValueKey('tutor-subject'),
                controller: _subject,
                enabled: !_saving,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Subject'),
                validator: Validators.tutorSubject,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-class-level'),
                controller: _classLevel,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Class level'),
                validator: Validators.tutorClassLevel,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-location'),
                controller: _location,
                enabled: !_saving,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Location'),
                validator: Validators.tutorLocation,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-monthly-fee'),
                controller: _monthlyFee,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Monthly fee (BDT)',
                ),
                validator: Validators.tutorMonthlyFee,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-education'),
                controller: _education,
                enabled: !_saving,
                textCapitalization: TextCapitalization.words,
                maxLength: 150,
                decoration: const InputDecoration(
                  labelText: 'Education / Qualification (optional)',
                ),
                validator: Validators.tutorEducation,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-experience'),
                controller: _experienceYears,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Experience (years, optional)',
                ),
                validator: Validators.tutorExperienceYears,
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                key: const ValueKey('tutor-teaching-mode'),
                initialValue: _teachingMode,
                decoration: const InputDecoration(labelText: 'Teaching mode'),
                items: teachingModes
                    .map(
                      (mode) =>
                          DropdownMenuItem(value: mode, child: Text(mode)),
                    )
                    .toList(),
                onChanged: _saving
                    ? null
                    : (mode) =>
                          setState(() => _teachingMode = mode ?? _teachingMode),
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-bio'),
                controller: _bio,
                enabled: !_saving,
                maxLength: 1000,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Introduction / Bio (optional)',
                  alignLabelWithHint: true,
                ),
                validator: Validators.tutorBio,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('tutor-video-url'),
                controller: _introVideoUrl,
                enabled: !_saving,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'YouTube introduction video URL (optional)',
                ),
                validator: Validators.youtubeVideoUrl,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                key: const ValueKey('tutor-availability'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Available for new students'),
                value: _isAvailable,
                onChanged: _saving
                    ? null
                    : (available) => setState(() => _isAvailable = available),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: const TextStyle(color: C.danger)),
              ],
              const SizedBox(height: 18),
              AnimatedButtonInteraction(
                enabled: !_saving,
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Save changes'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class EditProfileScreen extends StatefulWidget {
  final UserProfile profile;
  final Tutor? tutorProfile;
  final String? profileImageKey;
  final String? profileImageUrl;
  final ValueChanged<TutorProfileImage?>? onProfileImageChanged;

  const EditProfileScreen(
    this.profile, {
    super.key,
    this.tutorProfile,
    this.profileImageKey,
    this.profileImageUrl,
    this.onProfileImageChanged,
  });

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile.fullName);
  late final _user = TextEditingController(text: widget.profile.username);
  late final _email = TextEditingController(text: widget.profile.email);
  late final _phone = TextEditingController(text: widget.profile.phone);
  late String? _area = widget.profile.area;
  late String? _grade = widget.profile.grade;
  late String? _teachingMode = widget.profile.teachingMode;
  late String? _profileImageKey = widget.profileImageKey;
  late String? _profileImageUrl = widget.profileImageUrl;
  final _imagePicker = ImagePicker();
  Uint8List? _selectedImageBytes;
  String? _selectedImageName;
  bool _imageBusy = false;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _user, _email, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _chooseTutorImage() async {
    if (_saving || _imageBusy) return;
    setState(() => _imageBusy = true);
    try {
      final selected = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2000,
        maxHeight: 2000,
        imageQuality: 90,
      );
      if (selected == null || !mounted) return;

      final bytes = await selected.readAsBytes();
      if (!mounted) return;
      if (bytes.isEmpty) {
        showError(
          context,
          'The selected image is empty. Choose another image.',
        );
        return;
      }
      if (bytes.length > ApiTutorService.maxProfileImageBytes) {
        showError(context, 'Choose an image that is 5 MB or smaller.');
        return;
      }
      if (!ApiTutorService._isSupportedProfileImage(bytes, selected.name)) {
        showError(context, 'Choose a valid JPEG, PNG, or WebP image.');
        return;
      }

      setState(() {
        _selectedImageBytes = bytes;
        _selectedImageName = selected.name;
      });
    } catch (_) {
      if (mounted) {
        showError(
          context,
          'Could not open the selected image. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _uploadTutorImage() async {
    final bytes = _selectedImageBytes;
    if (bytes == null || _saving || _imageBusy) return;
    setState(() => _imageBusy = true);
    try {
      final image = await Services.tutors.uploadMyProfileImage(
        bytes: bytes,
        filename: _selectedImageName ?? 'profile-image',
        isTutor: widget.profile.isTutor,
      );
      widget.onProfileImageChanged?.call(image);
      if (!mounted) return;
      setState(() {
        _profileImageKey = image.key;
        _profileImageUrl = image.url;
        _selectedImageBytes = null;
        _selectedImageName = null;
      });
      if (image.cleanupWarning) {
        showInfo(
          context,
          'Image updated, but its previous copy could not be removed. Please contact support.',
        );
      } else {
        showSuccess(context, 'Profile image updated.');
      }
    } on ServiceException catch (error) {
      if (mounted) showError(context, error.message);
    } catch (_) {
      if (mounted) {
        showError(context, 'Could not upload the image. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _removeTutorImage() async {
    if (_profileImageKey == null || _saving || _imageBusy) return;
    setState(() => _imageBusy = true);
    try {
      final cleanupWarning = await Services.tutors.deleteMyProfileImage(
        isTutor: widget.profile.isTutor,
      );
      widget.onProfileImageChanged?.call(null);
      if (!mounted) return;
      setState(() {
        _profileImageKey = null;
        _profileImageUrl = null;
        _selectedImageBytes = null;
        _selectedImageName = null;
      });
      if (cleanupWarning) {
        showInfo(
          context,
          'Profile image removed, but its cloud copy could not be deleted. Please contact support.',
        );
      } else {
        showSuccess(context, 'Profile image removed.');
      }
    } on ServiceException catch (error) {
      if (mounted) showError(context, error.message);
    } catch (_) {
      if (mounted) {
        showError(context, 'Could not remove the image. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) {
      showError(context, 'Please fix the highlighted fields.');
      return;
    }
    setState(() => _saving = true);
    try {
      await Services.profile.updateProfile(
        widget.profile.copyWith(
          fullName: _name.text.trim(),
          username: _user.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
          area: _area,
          grade: _grade,
          teachingMode: _teachingMode,
        ),
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showError(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.profile.isTutor
              ? 'Edit tutor profile'
              : widget.profile.isStudent
              ? 'Edit student profile'
              : 'Edit profile',
        ),
      ),
      body: SafeArea(
        child: ResponsiveCenter(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(24),
            child: Form(
              key: _form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.profile.isTutor || widget.profile.isStudent) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: C.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Profile photo',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: C.ink,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Avatar(
                                widget.profile.fullName,
                                size: 76,
                                imageUrl: _selectedImageBytes == null
                                    ? _profileImageUrl ??
                                          tutorProfileImageUrl(_profileImageKey)
                                    : null,
                                imageBytes: _selectedImageBytes,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _selectedImageBytes == null
                                          ? 'Use a clear JPEG, PNG, or WebP image.'
                                          : _selectedImageName ??
                                                'Selected image',
                                      style: const TextStyle(
                                        color: C.muted,
                                        fontSize: 13,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    OutlinedButton.icon(
                                      onPressed: _imageBusy || _saving
                                          ? null
                                          : _chooseTutorImage,
                                      icon: const Icon(
                                        Icons.photo_library_outlined,
                                      ),
                                      label: Text(
                                        _selectedImageBytes == null
                                            ? _profileImageKey == null
                                                  ? 'Choose photo'
                                                  : 'Replace photo'
                                            : 'Choose another',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (_imageBusy) ...[
                            const SizedBox(height: 8),
                            const LinearProgressIndicator(),
                          ],
                          if (_selectedImageBytes != null) ...[
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: _imageBusy || _saving
                                  ? null
                                  : _uploadTutorImage,
                              icon: const Icon(Icons.cloud_upload_outlined),
                              label: const Text('Upload image'),
                            ),
                          ],
                          if (_profileImageKey != null) ...[
                            const SizedBox(height: 4),
                            TextButton.icon(
                              onPressed: _imageBusy || _saving
                                  ? null
                                  : _removeTutorImage,
                              style: TextButton.styleFrom(
                                foregroundColor: C.danger,
                              ),
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Remove image'),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    if (widget.tutorProfile != null) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: C.line),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Teaching profile',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: C.ink,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Subject: ${widget.tutorProfile!.subjects.join(', ')}',
                            ),
                            if (widget.tutorProfile!.classLevel != null)
                              Text(
                                'Class level: ${widget.tutorProfile!.classLevel}',
                              ),
                            if (widget.tutorProfile!.education != null)
                              Text(
                                'Education: ${widget.tutorProfile!.education}',
                              ),
                            if (widget.tutorProfile!.experienceYears != null)
                              Text(
                                'Experience: ${widget.tutorProfile!.experienceYears} years',
                              ),
                            const SizedBox(height: 8),
                            const Text(
                              'Subject, class, and experience details are read-only here.',
                              style: TextStyle(color: C.muted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                    ],
                  ],
                  const DemoBanner(
                    'Changing your email or phone does not currently trigger a new verification check.',
                  ),
                  const SizedBox(height: 18),
                  TextFormField(
                    controller: _name,
                    enabled: !_saving,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(labelText: 'Full name'),
                    validator: Validators.fullName,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _user,
                    enabled: !_saving,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(labelText: 'Username'),
                    validator: Validators.username,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _email,
                    enabled: !_saving,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(labelText: 'Email'),
                    validator: Validators.email,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _phone,
                    enabled: !_saving,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.done,
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    decoration: const InputDecoration(
                      labelText: 'Mobile number',
                      prefixText: '+880 ',
                    ),
                    validator: Validators.phone,
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<String>(
                    initialValue: _area,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Area in Chattogram',
                    ),
                    items: areas
                        .map((a) => DropdownMenuItem(value: a, child: Text(a)))
                        .toList(),
                    onChanged: _saving
                        ? null
                        : (v) => setState(() => _area = v),
                    validator: Validators.required('your area'),
                  ),
                  if (widget.profile.isStudent) ...[
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: _grade,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Grade level',
                      ),
                      items: grades
                          .map(
                            (g) => DropdownMenuItem(value: g, child: Text(g)),
                          )
                          .toList(),
                      onChanged: _saving
                          ? null
                          : (v) => setState(() => _grade = v),
                      validator: Validators.required('your grade level'),
                    ),
                  ],
                  if (widget.profile.isTutor) ...[
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: _teachingMode,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Teaching mode',
                      ),
                      items: teachingModes
                          .map(
                            (mode) => DropdownMenuItem(
                              value: mode,
                              child: Text(mode),
                            ),
                          )
                          .toList(),
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _teachingMode = value),
                      validator: Validators.required('your teaching mode'),
                    ),
                  ],
                  const SizedBox(height: 24),
                  AnimatedButtonInteraction(
                    enabled: !_saving,
                    child: FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          : const Text('Save changes'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────── screens/settings_screen.dart ─────────
class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key, this.profileService, this.reportsService});

  final ProfileService? profileService;
  final ReportsService? reportsService;

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  bool _loadingRole = true;
  String? _role;
  String? _loadError;
  ReportKind? _generating;

  ProfileService get _profileService =>
      widget.profileService ?? Services.profile;
  ReportsService get _reportsService =>
      widget.reportsService ?? Services.reports;

  @override
  void initState() {
    super.initState();
    _loadRole();
  }

  Future<void> _loadRole() async {
    setState(() {
      _loadingRole = true;
      _loadError = null;
    });
    try {
      final profile = await _profileService.getProfile();
      if (!mounted) return;
      final role = profile.normalizedRole;
      setState(() {
        _role = role == 'student' || role == 'tutor' ? role : null;
        _loadError = _role == null
            ? 'Reports are unavailable for this account.'
            : null;
        _loadingRole = false;
      });
    } on ServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error.message;
        _loadingRole = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Could not load your account. Please try again.';
        _loadingRole = false;
      });
    }
  }

  Future<void> _generateReport(ReportKind kind) async {
    setState(() => _generating = kind);
    try {
      final report = await _reportsService.generate(kind);
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ReportPreviewScreen(kind: kind, report: report),
        ),
      );
    } on ServiceException catch (error) {
      if (mounted) showError(context, error.message);
    } catch (_) {
      if (mounted) {
        showError(context, 'Could not generate the report. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _generating = null);
    }
  }

  List<ReportKind> _availableReports() => switch (_role) {
    'student' => ReportKind.values,
    'tutor' => [
      ReportKind.tutors,
      ReportKind.bookings,
      ReportKind.monthlyBookings,
    ],
    _ => const [],
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Reports')),
    body: SafeArea(
      child: _loadingRole
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_loadError!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _loadRole,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'Generate a PDF report from your SmartTutor records.',
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
                const SizedBox(height: 12),
                for (final kind in _availableReports())
                  Card(
                    color: Colors.white,
                    child: ListTile(
                      leading: Icon(
                        kind == ReportKind.monthlyBookings
                            ? Icons.bar_chart_outlined
                            : Icons.picture_as_pdf_outlined,
                        color: C.sea,
                      ),
                      title: Text(kind.title),
                      subtitle: Text(kind.description),
                      trailing: _generating == kind
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.chevron_right),
                      enabled: _generating == null,
                      onTap: _generating == null
                          ? () => _generateReport(kind)
                          : null,
                    ),
                  ),
              ],
            ),
    ),
  );
}

class ReportPreviewScreen extends StatefulWidget {
  const ReportPreviewScreen({
    required this.kind,
    required this.report,
    super.key,
  });

  final ReportKind kind;
  final ReportPdf report;

  @override
  State<ReportPreviewScreen> createState() => _ReportPreviewScreenState();
}

class _ReportPreviewScreenState extends State<ReportPreviewScreen> {
  bool _busy = false;

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      await Printing.sharePdf(
        bytes: widget.report.bytes,
        filename: widget.report.filename,
        subject: widget.kind.title,
      );
    } catch (_) {
      if (mounted) showError(context, 'Could not share this PDF.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      final savedFile = await FilePicker.saveFile(
        fileName: widget.report.filename,
        mimeType: 'application/pdf',
        dialogTitle: 'Save ${widget.kind.title}',
        allowedExtensions: const ['pdf'],
        bytes: widget.report.bytes,
      );
      if (!mounted || savedFile == null) return;
      showSuccess(context, 'PDF saved successfully.');
    } catch (_) {
      if (mounted) showError(context, 'Could not save this PDF.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.kind.title),
      actions: [
        if (_busy)
          const Padding(
            padding: EdgeInsets.all(16),
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else ...[
          IconButton(
            tooltip: 'Share PDF',
            onPressed: _share,
            icon: const Icon(Icons.share_outlined),
          ),
          IconButton(
            tooltip: 'Save PDF',
            onPressed: _save,
            icon: const Icon(Icons.download_outlined),
          ),
        ],
      ],
    ),
    body: PdfPreview(
      build: (_) async => widget.report.bytes,
      allowPrinting: false,
      allowSharing: false,
      canChangePageFormat: false,
      canChangeOrientation: false,
      canDebug: false,
      useActions: false,
      pdfFileName: widget.report.filename,
    ),
  );
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  AppSettings? _s;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final s = await Services.profile.getSettings();
      if (!mounted) return;
      setState(() => _s = s);
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  Future<void> _update(AppSettings next) async {
    final before = _s;
    setState(() => _s = next); // optimistic
    try {
      await Services.profile.saveSettings(next);
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _s = before);
      showError(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: _error != null
            ? ErrorView(message: _error!, onRetry: _load)
            : s == null
            ? const LoadingView()
            : ResponsiveCenter(
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    const DemoBanner(
                      'Notification delivery is not available yet. These preferences are saved to your account.',
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      title: const Text('Push notifications'),
                      subtitle: const Text(
                        'Notification delivery is unavailable',
                      ),
                      value: s.notifications,
                      onChanged: (v) => _update(s.copyWith(notifications: v)),
                    ),
                    SwitchListTile(
                      title: const Text('Email updates'),
                      subtitle: const Text(
                        'Email notifications are unavailable',
                      ),
                      value: s.emailUpdates,
                      onChanged: (v) => _update(s.copyWith(emailUpdates: v)),
                    ),
                    ListTile(
                      title: const Text('Language'),
                      subtitle: const Text('Bangla is not available yet'),
                      trailing: DropdownButton<String>(
                        value: s.language,
                        underline: const SizedBox.shrink(),
                        items: const [
                          DropdownMenuItem(
                            value: 'English',
                            child: Text('English'),
                          ),
                          DropdownMenuItem(
                            value: 'বাংলা',
                            child: Text('বাংলা'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          if (v != 'English') {
                            showInfo(
                              context,
                              'Bangla translation is not added yet.',
                            );
                            return;
                          }
                          _update(s.copyWith(language: v));
                        },
                      ),
                    ),
                    const ListTile(
                      leading: Icon(Icons.info_outline),
                      title: Text('SmartTutor'),
                      subtitle: Text('Version 1.0.0'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

// ───────── screens/profile_screen.dart ─────────
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  UserProfile? _profile;
  Tutor? _tutorProfile;
  String? _profileImageKey;
  String? _profileImageUrl;
  String? _error;
  bool _loggingOut = false;
  int _loadRevision = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    setState(() {
      _error = null;
      // Clear the prior account while auth/profile data is being reloaded.
      _profile = null;
      _tutorProfile = null;
      _profileImageKey = null;
      _profileImageUrl = null;
    });

    try {
      final p = await Services.profile.getProfile();
      final tutor = p.isTutor ? await Services.tutors.myTutorProfile() : null;

      if (!mounted || revision != _loadRevision) return;

      setState(() {
        _profile = p;
        _tutorProfile = tutor;
        _profileImageKey = p.isTutor
            ? tutor?.profileImageKey
            : p.profileImageKey;
        _profileImageUrl = p.isTutor
            ? tutor?.profileImageUrl
            : p.profileImageUrl;
      });
    } on ServiceException catch (e) {
      if (!mounted || revision != _loadRevision) return;
      setState(() => _error = e.message);
    }
  }

  @override
  void dispose() {
    _loadRevision++;
    super.dispose();
  }

  Future<void> _edit() async {
    final profile = _profile;
    if (profile == null) return;
    final saved = await Navigator.push<bool>(
      context,
      smoothPageRoute<bool>(
        context,
        builder: (_) => EditProfileScreen(
          profile,
          tutorProfile: _tutorProfile,
          profileImageKey: _profileImageKey,
          profileImageUrl: _profileImageUrl,
          onProfileImageChanged: (image) {
            if (!mounted) return;
            setState(() {
              _profileImageKey = image?.key;
              _profileImageUrl = image?.url;
            });
          },
        ),
      ),
    );
    if (saved == true) {
      await _load();
      if (mounted) showSuccess(context, 'Profile updated successfully.');
    }
  }

  Future<void> _editTutorProfile() async {
    final tutor = _tutorProfile;
    if (tutor == null) {
      showError(context, 'Tutor profile details are not available.');
      return;
    }
    final saved = await Navigator.push<bool>(
      context,
      smoothPageRoute<bool>(
        context,
        builder: (_) => EditTutorProfileScreen(tutor: tutor),
      ),
    );
    if (saved == true) {
      await _load();
      if (mounted) showSuccess(context, 'Tutor profile updated successfully.');
    }
  }

  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('You will return to the login screen.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _loggingOut = true);
    await Services.auth.logout();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      smoothPageRoute<void>(context, builder: (_) => const LoginScreen()),
      (_) => false,
    );
  }

  Widget _row(
    IconData icon,
    String title, {
    String? subtitle,
    VoidCallback? onTap,
    Widget? trailing,
  }) => ListTile(
    leading: Icon(icon, color: C.sea),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle),
    trailing:
        trailing ??
        (onTap == null
            ? null
            : const Icon(Icons.chevron_right, color: C.muted)),
    onTap: onTap,
  );

  Widget _profileCard(List<Widget> children) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: C.line),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(children: children),
  );

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return SafeArea(
        child: ErrorView(message: _error!, onRetry: _load),
      );
    }
    final p = _profile;
    if (p == null) return const SafeArea(child: LoadingView());
    final isTutor = p.isTutor;
    final isStudent = p.isStudent;
    final tutor = _tutorProfile;
    return SafeArea(
      child: ResponsiveCenter(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                isTutor
                    ? 'Tutor profile'
                    : isStudent
                    ? 'Student profile'
                    : 'Profile',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: C.ink,
                ),
              ),
              if (isTutor || isStudent) ...[
                const SizedBox(height: 4),
                Text(
                  isTutor
                      ? 'Your teaching details and tutor profile photo'
                      : 'Your learning details and student account',
                  style: const TextStyle(color: C.muted),
                ),
              ],
              const SizedBox(height: 12),
              Center(
                child: Column(
                  children: [
                    Avatar(
                      p.fullName,
                      size: 88,
                      imageUrl:
                          _profileImageUrl ??
                          tutorProfileImageUrl(_profileImageKey),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      p.fullName,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '@${p.username} · ${p.area}',
                      style: const TextStyle(color: C.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (isTutor) ...[
                const SectionTitle('Teaching profile'),
                const SizedBox(height: 8),
                _profileCard([
                  _row(
                    Icons.menu_book_outlined,
                    'Subject',
                    subtitle:
                        tutor?.subjects.join(', ') ??
                        'Tutor profile details are not available.',
                  ),
                  if (tutor?.classLevel != null)
                    _row(
                      Icons.school_outlined,
                      'Class level',
                      subtitle: tutor!.classLevel,
                    ),
                  _row(
                    Icons.cast_for_education_outlined,
                    'Teaching mode',
                    subtitle: p.teachingMode ?? 'Not specified',
                  ),
                  if (tutor != null)
                    _row(
                      Icons.payments_outlined,
                      'Monthly fee',
                      subtitle: formatTaka(tutor.monthlyFee),
                    ),
                  if (tutor?.education != null)
                    _row(
                      Icons.workspace_premium_outlined,
                      'Education',
                      subtitle: tutor!.education,
                    ),
                  if (tutor?.experienceYears != null)
                    _row(
                      Icons.work_outline,
                      'Experience',
                      subtitle: '${tutor!.experienceYears} years',
                    ),
                ]),
                const SizedBox(height: 16),
              ],
              if (isStudent) ...[
                const SectionTitle('Learning profile'),
                const SizedBox(height: 8),
                _profileCard([
                  _row(
                    Icons.school_outlined,
                    'Grade level',
                    subtitle: p.grade.isEmpty ? 'Not specified' : p.grade,
                  ),
                ]),
                const SizedBox(height: 16),
              ],
              const SectionTitle('Account details'),
              const SizedBox(height: 8),
              _profileCard([
                _row(Icons.mail_outline, 'Email', subtitle: p.email),
                _row(Icons.phone_android, 'Phone', subtitle: '+880 ${p.phone}'),
              ]),
              const SizedBox(height: 16),
              const SectionTitle('Profile actions'),
              const SizedBox(height: 8),
              _profileCard([
                if (isTutor)
                  _row(
                    Icons.edit_outlined,
                    'Edit Profile',
                    onTap: _editTutorProfile,
                  ),
                _row(
                  Icons.edit_outlined,
                  isTutor ? 'Edit account details' : 'Edit student profile',
                  onTap: _edit,
                ),
                if (isTutor)
                  _row(
                    Icons.location_on_outlined,
                    'Set my tutor location',
                    onTap: () => Navigator.push(
                      context,
                      smoothPageRoute<void>(
                        context,
                        builder: (_) => const TutorLocationPickerScreen(),
                      ),
                    ),
                  ),
                if (isStudent) ...[
                  _row(
                    Icons.upload_file_outlined,
                    'Upload documents',
                    onTap: () => showInfo(
                      context,
                      'Document upload is not available yet.',
                    ),
                  ),
                  _row(
                    Icons.picture_as_pdf_outlined,
                    'Download my report',
                    onTap: () =>
                        showInfo(context, 'PDF reports are not available yet.'),
                  ),
                ],
                _row(
                  Icons.settings_outlined,
                  'Settings',
                  onTap: () => Navigator.push(
                    context,
                    smoothPageRoute<void>(
                      context,
                      builder: (_) => const SettingsScreen(),
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 20),
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: C.danger),
                onPressed: _loggingOut ? null : _logout,
                child: _loggingOut
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Log out'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────── screens/home_screen.dart ─────────
const _subjectIcons = {
  'Mathematics': Icons.functions,
  'Physics': Icons.bolt,
  'Chemistry': Icons.science_outlined,
  'Biology': Icons.eco_outlined,
  'English': Icons.translate,
  'ICT': Icons.computer,
  'Accounting': Icons.calculate_outlined,
  'Bangla': Icons.auto_stories_outlined,
};

class HomeScreen extends StatefulWidget {
  final void Function({String? subject}) onOpenSearch;
  final int unreadNotificationCount;
  final VoidCallback onOpenNotifications;

  const HomeScreen({
    super.key,
    required this.onOpenSearch,
    required this.unreadNotificationCount,
    required this.onOpenNotifications,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Tutor>? _top;
  List<TutorRecommendation>? _recommendations;
  String? _recommendationError;
  bool _isStudent = false;
  String _firstName = 'there';
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _top = null;
      _recommendations = null;
      _recommendationError = null;
      _error = null;
    });
    try {
      final profile = await Services.profile.getProfile();
      List<Tutor>? top;
      String? topError;
      try {
        top = await Services.tutors.topRated();
      } on ServiceException catch (error) {
        topError = error.message;
      } catch (error) {
        debugPrint('Unexpected top-rated tutor error: $error');
        topError = 'Tutors could not be loaded. Please try again.';
      }
      List<TutorRecommendation>? recommendations;
      String? recommendationError;
      if (profile.isStudent) {
        try {
          recommendations = await Services.tutors.recommendations();
        } on ServiceException catch (error) {
          recommendationError = error.message;
        } catch (error) {
          debugPrint('Unexpected recommendation error: $error');
          recommendationError =
              'Recommendations could not be loaded. Please try again.';
        }
      }
      if (!mounted) return;
      setState(() {
        _firstName = profile.fullName.split(' ').first;
        _top = top;
        _isStudent = profile.isStudent;
        _recommendations = recommendations;
        _recommendationError = recommendationError;
        _error = topError;
      });
    } on ServiceException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ResponsiveCenter(
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Hello, $_firstName',
                      style: const TextStyle(color: C.muted),
                    ),
                  ),
                  NotificationBellButton(
                    count: widget.unreadNotificationCount,
                    onPressed: widget.onOpenNotifications,
                  ),
                ],
              ),
              const Text(
                'Who do you want to learn from?',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: C.ink,
                ),
              ),
              const SizedBox(height: 16),
              Semantics(
                button: true,
                label: 'Search tutors',
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => widget.onOpenSearch(),
                  child: Ink(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 15,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: C.line),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.search, color: C.muted),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Search by subject, tutor or area',
                            style: TextStyle(color: C.muted),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: C.harbor,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Personalized matches',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Recommendations use your study preferences and tutor profile details, including ratings and reviews.',
                            style: TextStyle(
                              color: Colors.white70,
                              height: 1.35,
                            ),
                          ),
                          const SizedBox(height: 14),
                          AnimatedButtonInteraction(
                            child: FilledButton(
                              onPressed: () => widget.onOpenSearch(),
                              style: FilledButton.styleFrom(
                                backgroundColor: C.marigold,
                                foregroundColor: C.harbor,
                                minimumSize: const Size(150, 44),
                              ),
                              child: const Text('Find my tutor'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Icon(Icons.auto_awesome, size: 56, color: C.marigold),
                  ],
                ),
              ),
              if (_isStudent) ...[
                const SizedBox(height: 24),
                const SectionTitle('Recommended for you'),
                const SizedBox(height: 6),
                const Text(
                  'Ranked using your saved class, area, and lesson preferences, alongside tutor ratings and reviews.',
                  style: TextStyle(color: C.muted, height: 1.35),
                ),
                const SizedBox(height: 12),
                if (_recommendationError != null)
                  SizedBox(
                    height: 220,
                    child: ErrorView(
                      message: _recommendationError!,
                      onRetry: _load,
                    ),
                  )
                else if (_recommendations == null)
                  const SizedBox(
                    height: 120,
                    child: LoadingView(label: 'Finding suitable tutors…'),
                  )
                else if (_recommendations!.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      'No available tutors match your profile yet. Try tutor search to explore more options.',
                      style: TextStyle(color: C.muted, height: 1.4),
                    ),
                  )
                else
                  for (final recommendation in _recommendations!)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TutorCard(
                            recommendation.tutor,
                            badge:
                                '${recommendation.score.toStringAsFixed(0)}% match',
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                            child: Text(
                              recommendation.reasons.join(' · '),
                              style: const TextStyle(
                                color: C.muted,
                                fontSize: 12,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
              const SizedBox(height: 24),
              const SectionTitle('Subjects'),
              const SizedBox(height: 12),
              SizedBox(
                height: 96,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: subjects.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (_, i) => Semantics(
                    button: true,
                    label: 'Find ${subjects[i]} tutors',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => widget.onOpenSearch(subject: subjects[i]),
                      child: Ink(
                        width: 88,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: C.line),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _subjectIcons[subjects[i]],
                              color: C.sea,
                              size: 28,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              subjects[i],
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const SectionTitle('Top rated tutors'),
              const SizedBox(height: 12),
              if (_error != null)
                SizedBox(
                  height: 240,
                  child: ErrorView(message: _error!, onRetry: _load),
                )
              else if (_top == null)
                const SizedBox(
                  height: 200,
                  child: LoadingView(label: 'Loading tutors…'),
                )
              else
                for (final t in _top!)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TutorCard(
                      t,
                      badge: t.sampleMatch == null
                          ? null
                          : '${t.sampleMatch}% illustrative match',
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────── screens/main_shell.dart ─────────
Future<String?> _notificationToken() async {
  final auth = Services.auth;
  if (auth is! RestAuthService) return null;
  if (auth.token == null || auth.token!.isEmpty) await auth.restoreToken();
  return auth.token;
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tab = 0;
  int _searchVersion = 0; // changing it rebuilds SearchScreen with a new preset
  String? _presetSubject;
  bool _searchVisited =
      false; // build SearchScreen (and call the API) on first visit
  bool _reportsVisited = false;
  late final NotificationService _notificationService = NotificationService(
    tokenProvider: _notificationToken,
  );
  StreamSubscription<InAppNotification>? _notificationSubscription;
  int _unreadNotificationCount = 0;
  int _unreadCountRequestVersion = 0;

  @override
  void initState() {
    super.initState();
    _notificationSubscription = _notificationService.realtimeNotifications
        .listen(_handleRealtimeNotification);
    _loadUnreadNotificationCount();
    _connectNotificationRealtime();
  }

  @override
  void dispose() {
    _notificationSubscription?.cancel();
    _notificationService.dispose();
    super.dispose();
  }

  Future<void> _connectNotificationRealtime() async {
    try {
      await _notificationService.connectRealtime();
    } catch (error) {
      debugPrint('Notification realtime unavailable: $error');
    }
  }

  Future<void> _loadUnreadNotificationCount() async {
    final requestVersion = ++_unreadCountRequestVersion;
    try {
      final count = await _notificationService.unreadCount();
      if (mounted && requestVersion == _unreadCountRequestVersion) {
        setState(() => _unreadNotificationCount = count);
      }
    } on NotificationServiceException catch (error) {
      debugPrint('Unread notification count unavailable: ${error.message}');
    }
  }

  void _handleRealtimeNotification(InAppNotification notification) {
    if (!mounted || notification.isRead) return;
    _loadUnreadNotificationCount();
  }

  void _openNotifications() {
    Navigator.of(context).push(
      smoothPageRoute<void>(
        context,
        builder: (_) => NotificationsScreen(
          service: _notificationService,
          unreadCount: _unreadNotificationCount,
          onUnreadCountChanged: _loadUnreadNotificationCount,
          onOpenNotification: _openNotificationTarget,
        ),
      ),
    );
  }

  void _openNotificationTarget(InAppNotification notification) {
    Navigator.of(context).pop();
    if (notification.relatedEntityType == 'booking') {
      setState(() => _tab = 2);
    } else if (notification.relatedEntityType == 'tutor_comment') {
      setState(() {
        _tab = 1;
        _searchVisited = true;
      });
    }
  }

  void _openSearch({String? subject}) {
    setState(() {
      _presetSubject = subject;
      _searchVersion++;
      _searchVisited = true;
      _tab = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          HomeScreen(
            onOpenSearch: _openSearch,
            unreadNotificationCount: _unreadNotificationCount,
            onOpenNotifications: _openNotifications,
          ),
          _searchVisited
              ? SearchScreen(
                  key: ValueKey(_searchVersion),
                  initialSubject: _presetSubject,
                )
              : const SizedBox.shrink(),
          const BookingsScreen(),
          const ChatbotScreen(),
          const ProfileScreen(),
          _reportsVisited ? const ReportsScreen() : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        backgroundColor: Colors.white,
        indicatorColor: C.sea.soft(.16),
        onDestinationSelected: (v) {
          FocusScope.of(context).unfocus();
          setState(() {
            _tab = v;
            if (v == 1) _searchVisited = true;
            if (v == 5) _reportsVisited = true;
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
          NavigationDestination(
            icon: Icon(Icons.event_note_outlined),
            selectedIcon: Icon(Icons.event_note),
            label: 'Bookings',
          ),
          NavigationDestination(
            icon: Icon(Icons.smart_toy_outlined),
            selectedIcon: Icon(Icons.smart_toy),
            label: 'Assistant',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Profile',
          ),
          NavigationDestination(
            icon: Icon(Icons.assessment_outlined),
            selectedIcon: Icon(Icons.assessment),
            label: 'Reports',
          ),
        ],
      ),
    );
  }
}

// ───────── main.dart ─────────
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  runApp(const SmartTutorApp());
}

class SmartTutorApp extends StatelessWidget {
  const SmartTutorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SmartTutor',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const SplashScreen(),
    );
  }
}
