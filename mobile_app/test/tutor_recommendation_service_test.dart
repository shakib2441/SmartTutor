import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/main.dart';

void main() {
  late AuthService previousAuth;

  setUp(() {
    previousAuth = Services.auth;
    Services.auth = RestAuthService()..token = 'test-jwt';
  });

  tearDown(() {
    Services.auth = previousAuth;
  });

  test(
    'requests authenticated recommendations and parses reasons and score',
    () async {
      Uri? requestedUri;
      final service = ApiTutorService(
        client: MockClient((request) async {
          requestedUri = request.url;
          expect(request.headers['authorization'], 'Bearer test-jwt');
          return http.Response(
            jsonEncode({
              'success': true,
              'recommendations': [
                {
                  'score': 92.5,
                  'reasons': [
                    'Matches your Physics subject',
                    'Fits your monthly fee preference',
                  ],
                  'tutor': {
                    'id': 42,
                    'name': 'Tutor Example',
                    'subject': 'Physics',
                    'class_level': 'Class 10',
                    'location': 'Khulshi',
                    'monthly_fee': '3500',
                    'rating': '4.8',
                    'review_count': 12,
                    'is_available': true,
                    'teaching_mode': 'online',
                  },
                },
              ],
            }),
            200,
          );
        }),
      );

      final result = await service.recommendations(
        subject: 'Physics',
        maxFee: 4000,
      );

      expect(requestedUri!.path, '/api/tutors/recommendations');
      expect(requestedUri!.queryParameters, {
        'subject': 'Physics',
        'max_fee': '4000',
      });
      expect(result.single.score, 92.5);
      expect(result.single.tutor.id, 42);
      expect(result.single.reasons, [
        'Matches your Physics subject',
        'Fits your monthly fee preference',
      ]);
    },
  );

  test('returns an empty list for a successful empty result', () async {
    final service = ApiTutorService(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({'success': true, 'recommendations': <Object>[]}),
          200,
        ),
      ),
    );

    expect(await service.recommendations(), isEmpty);
  });

  test('surfaces authentication and malformed response failures', () async {
    final unauthorized = ApiTutorService(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({'success': false, 'message': 'Authentication required'}),
          401,
        ),
      ),
    );
    await expectLater(
      unauthorized.recommendations(),
      throwsA(isA<ServiceException>()),
    );

    final malformed = ApiTutorService(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'success': true,
            'recommendations': [<String, Object>{}],
          }),
          200,
        ),
      ),
    );
    await expectLater(
      malformed.recommendations(),
      throwsA(isA<ServiceException>()),
    );
  });

  testWidgets('student home shows explainable recommendations in tutor cards', (
    tester,
  ) async {
    final previousProfile = Services.profile;
    final previousTutors = Services.tutors;
    Services.profile = MockProfileService();
    Services.tutors = _RecommendationService();
    addTearDown(() {
      Services.profile = previousProfile;
      Services.tutors = previousTutors;
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: HomeScreen(
            onOpenSearch: ({String? subject}) {},
            unreadNotificationCount: 0,
            onOpenNotifications: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect((Services.tutors as _RecommendationService).requested, isTrue);
    expect(find.text('Recommended for you'), findsOneWidget);
    expect(
      find.text(
        'Matches your Physics subject · Fits your monthly fee preference',
      ),
      findsOneWidget,
    );
    expect(find.text('93% match'), findsOneWidget);
    expect(find.byType(TutorCard), findsOneWidget);
    expect(find.text('Tutor Example'), findsOneWidget);
  });
}

class _RecommendationService extends MockTutorService {
  bool requested = false;

  @override
  Future<List<Tutor>> topRated({int limit = 4}) async => [];

  @override
  Future<List<TutorRecommendation>> recommendations({
    String? subject,
    int? maxFee,
  }) async {
    requested = true;
    return [
      TutorRecommendation(
        tutor: const Tutor(
          id: 42,
          name: 'Tutor Example',
          area: 'Khulshi',
          subjects: ['Physics'],
          monthlyFee: 3500,
          rating: 4.8,
        ),
        score: 92.5,
        reasons: [
          'Matches your Physics subject',
          'Fits your monthly fee preference',
        ],
      ),
    ];
  }
}
