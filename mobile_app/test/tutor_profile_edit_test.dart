import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/config/api_config.dart';
import 'package:mobile_app/main.dart';

void main() {
  test(
    'tutor profile validators reject invalid fee, experience and video URLs',
    () {
      expect(Validators.tutorMonthlyFee('2500'), isNull);
      expect(Validators.tutorMonthlyFee('2500.5'), isNotNull);
      expect(Validators.tutorMonthlyFee('-1'), isNotNull);
      expect(Validators.tutorExperienceYears(''), isNull);
      expect(Validators.tutorExperienceYears('4'), isNull);
      expect(Validators.tutorExperienceYears('61'), isNotNull);
      expect(Validators.tutorExperienceYears('four'), isNotNull);
      expect(Validators.youtubeVideoUrl(''), isNull);
      expect(
        Validators.youtubeVideoUrl('https://youtu.be/aqz-KE-bpKQ'),
        isNull,
      );
      expect(
        Validators.youtubeVideoUrl('https://youtube.com/watch?v=aqz-KE-bpKQ'),
        isNull,
      );
      expect(
        Validators.youtubeVideoUrl('https://youtube.com.evil.test/watch?v=x'),
        isNotNull,
      );
    },
  );

  testWidgets('edit form is prefilled and submits tutor profile fields', (
    tester,
  ) async {
    final oldTutorService = Services.tutors;
    final service = _RecordingTutorService();
    Services.tutors = service;
    addTearDown(() => Services.tutors = oldTutorService);
    var saved = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                saved =
                    await Navigator.push<bool>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => EditTutorProfileScreen(tutor: _tutor()),
                      ),
                    ) ??
                    false;
              },
              child: const Text('Open editor'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();

    expect(find.text('Edit Profile'), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('tutor-subject')))
          .controller!
          .text,
      'Physics',
    );
    expect(
      tester
          .widget<TextFormField>(
            find.byKey(const ValueKey('tutor-monthly-fee')),
          )
          .controller!
          .text,
      '5000',
    );

    await tester.scrollUntilVisible(
      find.text('Save changes'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(saved, isTrue);
    expect(service.lastUpdate, isNotNull);
    expect(service.lastUpdate!.subject, 'Physics');
    expect(service.lastUpdate!.monthlyFee, 5000);
    expect(service.lastUpdate!.teachingMode, 'online');
    expect(service.lastUpdate!.isAvailable, isTrue);
  });

  testWidgets('invalid monthly fee prevents profile update', (tester) async {
    final oldTutorService = Services.tutors;
    final service = _RecordingTutorService();
    Services.tutors = service;
    addTearDown(() => Services.tutors = oldTutorService);
    await tester.pumpWidget(
      MaterialApp(home: EditTutorProfileScreen(tutor: _tutor())),
    );

    await tester.enterText(
      find.byKey(const ValueKey('tutor-monthly-fee')),
      '5000.5',
    );
    await tester.scrollUntilVisible(
      find.text('Save changes'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('tutor-monthly-fee')),
      -240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.text('Enter a whole number for the monthly fee'),
      findsOneWidget,
    );
    expect(service.lastUpdate, isNull);
  });

  test(
    'API update uses authenticated self route and sends editable fields',
    () async {
      final oldAuth = Services.auth;
      Services.auth = RestAuthService()..token = 'edit-profile-test-token';
      addTearDown(() => Services.auth = oldAuth);
      late http.Request request;
      final service = ApiTutorService(
        client: MockClient((incoming) async {
          request = incoming;
          return http.Response(
            jsonEncode({'success': true, 'tutor': _tutorJson()}),
            200,
          );
        }),
      );

      final update = TutorProfileUpdate(
        subject: 'Physics',
        classLevel: 'Class 10',
        location: 'Pahartali',
        monthlyFee: 5000,
        teachingMode: 'online',
        education: 'BSc Physics',
        experienceYears: 4,
        bio: 'Concept-focused lessons.',
        introVideoUrl: 'https://youtu.be/aqz-KE-bpKQ',
        isAvailable: true,
      );
      final tutor = await service.updateMyTutorProfile(update);
      final body = jsonDecode(request.body) as Map<String, dynamic>;

      expect(request.method, 'PUT');
      expect(request.url, ApiConfig.uri('/api/tutors/me'));
      expect(
        request.headers['authorization'],
        'Bearer edit-profile-test-token',
      );
      expect(body['subject'], 'Physics');
      expect(body['monthly_fee'], 5000);
      expect(body['bio'], 'Concept-focused lessons.');
      expect(body.containsKey('user_id'), isFalse);
      expect(tutor.bio, 'Concept-focused lessons.');
    },
  );
}

Tutor _tutor() => Tutor.fromJson(_tutorJson());

Map<String, dynamic> _tutorJson() => {
  'id': 31,
  'name': 'Tutor One',
  'subject': 'Physics',
  'class_level': 'Class 10',
  'location': 'Pahartali',
  'monthly_fee': '5000',
  'rating': '4.7',
  'is_available': true,
  'education': 'BSc Physics',
  'experience_years': 4,
  'bio': 'Concept-focused lessons.',
  'teaching_mode': 'online',
  'intro_video_url': 'https://youtu.be/aqz-KE-bpKQ',
};

class _RecordingTutorService extends MockTutorService {
  TutorProfileUpdate? lastUpdate;

  @override
  Future<Tutor> updateMyTutorProfile(TutorProfileUpdate profile) async {
    lastUpdate = profile;
    return _tutor();
  }
}
