import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/config/api_config.dart';
import 'package:mobile_app/main.dart';

void main() {
  group('Tutor profile image model', () {
    test('parses an image key and builds a configurable retrieval URL', () {
      final tutor = Tutor.fromJson({
        'id': 3,
        'name': 'Tutor Name',
        'subject': 'Math',
        'location': 'Chattogram',
        'monthly_fee': '3500',
        'rating': '4.8',
        'profile_image_key': 'opaque-key.webp',
      });

      expect(tutor.profileImageKey, 'opaque-key.webp');
      expect(
        tutor.profileImageUrl,
        ApiConfig.uri('/api/tutor-profile-images/opaque-key.webp').toString(),
      );
    });

    test('accepts old tutor responses without an image key', () {
      final tutor = Tutor.fromJson({
        'id': 3,
        'name': 'Tutor Name',
        'subject': 'Math',
        'location': 'Chattogram',
        'monthly_fee': '3500',
        'rating': '4.8',
      });

      expect(tutor.profileImageKey, isNull);
      expect(tutor.profileImageUrl, isNull);
    });
  });

  group('Tutor profile image service', () {
    late AuthService previousAuth;

    setUp(() {
      previousAuth = Services.auth;
      Services.auth = RestAuthService()..token = 'test-jwt';
    });

    tearDown(() {
      Services.auth = previousAuth;
    });

    test(
      'uploads multipart image using the stored JWT and resolves relative URL',
      () async {
        final client = MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url, ApiConfig.uri('/api/tutors/me/profile-image'));
          expect(request.headers['authorization'], 'Bearer test-jwt');
          expect(
            request.headers['content-type'],
            startsWith('multipart/form-data;'),
          );
          expect(request.body, contains('name="image"'));
          expect(request.body, contains('tutor.png'));
          return http.Response(
            jsonEncode({
              'success': true,
              'profile_image_key': 'generated-key.png',
              'image_url': '/api/tutor-profile-images/generated-key.png',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final result = await ApiTutorService(client: client)
            .uploadMyProfileImage(
              bytes: Uint8List.fromList([1, 2, 3]),
              filename: 'tutor.png',
            );

        expect(result.key, 'generated-key.png');
        expect(
          result.url,
          ApiConfig.uri('/api/tutor-profile-images/generated-key.png')
              .toString(),
        );
      },
    );

    test('deletes using the authenticated endpoint', () async {
      final client = MockClient((request) async {
        expect(request.method, 'DELETE');
        expect(request.url, ApiConfig.uri('/api/tutors/me/profile-image'));
        expect(request.headers['authorization'], 'Bearer test-jwt');
        return http.Response('{"success":true}', 200);
      });

      await ApiTutorService(client: client).deleteMyProfileImage();
    });

    test(
      'rejects files above the backend size limit without sending a request',
      () async {
        var sent = false;
        final client = MockClient((_) async {
          sent = true;
          return http.Response('{}', 200);
        });

        await expectLater(
          ApiTutorService(client: client).uploadMyProfileImage(
            bytes: Uint8List(ApiTutorService.maxProfileImageBytes + 1),
            filename: 'large.png',
          ),
          throwsA(isA<ServiceException>()),
        );
        expect(sent, isFalse);
      },
    );
  });

  group('Avatar', () {
    testWidgets('shows initials when no image is configured', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Avatar('Amina Rahman'))),
      );

      expect(find.text('AR'), findsOneWidget);
    });

    testWidgets('renders an image widget for a selected image preview', (
      tester,
    ) async {
      final pixel = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Avatar('Amina Rahman', imageBytes: pixel)),
        ),
      );
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('falls back to initials when a network image fails', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Avatar(
              'Amina Rahman',
              imageUrl: 'https://example.test/avatar.png',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('AR'), findsOneWidget);
    });
  });
}
