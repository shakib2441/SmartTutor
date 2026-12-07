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
    test('prefers the persisted cloud URL for profile images', () {
      final tutor = Tutor.fromJson({
        'id': 3,
        'name': 'Tutor Name',
        'subject': 'Math',
        'location': 'Chattogram',
        'monthly_fee': '3500',
        'rating': '4.8',
        'profile_image_key': 'smarttutor/profile-images/opaque-key',
        'profile_image_url':
            'https://res.cloudinary.com/demo/image/upload/opaque-key.webp',
      });

      expect(tutor.profileImageKey, 'smarttutor/profile-images/opaque-key');
      expect(
        tutor.profileImageUrl,
        'https://res.cloudinary.com/demo/image/upload/opaque-key.webp',
      );
    });

    test('uses the legacy image route for old records with only a key', () {
      final tutor = Tutor.fromJson({
        'id': 3,
        'name': 'Tutor Name',
        'subject': 'Math',
        'location': 'Chattogram',
        'monthly_fee': '3500',
        'rating': '4.8',
        'profile_image_key': 'legacy-key.webp',
      });

      expect(
        tutor.profileImageUrl,
        ApiConfig.uri('/api/tutor-profile-images/legacy-key.webp').toString(),
      );
    });

    test('student profile parses and retains cloud image metadata', () {
      final profile = UserProfile.fromJson({
        'full_name': 'Student Name',
        'role': 'student',
        'profile_image_key': 'smarttutor/profile-images/student-id',
        'profile_image_url':
            'https://res.cloudinary.com/demo/image/upload/student-id.png',
      });

      expect(profile.profileImageKey, 'smarttutor/profile-images/student-id');
      expect(
        profile.profileImageUrl,
        'https://res.cloudinary.com/demo/image/upload/student-id.png',
      );
      expect(
        profile.copyWith(fullName: 'Updated').profileImageUrl,
        profile.profileImageUrl,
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
          return http.Response(
            jsonEncode({
              'success': true,
              'profile_image_key': 'generated-key.png',
              'image_url': 'https://res.cloudinary.com/demo/image/upload/generated-key.png',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final result = await ApiTutorService(client: client)
            .uploadMyProfileImage(
              bytes: Uint8List.fromList(
                base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
                ),
              ),
              filename: 'tutor.png',
            );

        expect(result.key, 'generated-key.png');
        expect(
          result.url,
          'https://res.cloudinary.com/demo/image/upload/generated-key.png',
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

      expect(
        await ApiTutorService(client: client).deleteMyProfileImage(),
        false,
      );
    });

    test('reports when backend could not clean up the cloud image', () async {
      final client = MockClient((request) async {
        expect(request.method, 'DELETE');
        return http.Response(
          jsonEncode({'success': true, 'cleanup_warning': true}),
          200,
        );
      });

      expect(
        await ApiTutorService(client: client).deleteMyProfileImage(),
        true,
      );
    });

    test('student upload uses the student endpoint', () async {
      final client = MockClient((request) async {
        expect(request.url, ApiConfig.uri('/api/students/me/profile-image'));
        return http.Response(
          jsonEncode({
            'success': true,
            'profile_image_key': 'smarttutor/profile-images/student',
            'image_url':
                'https://res.cloudinary.com/demo/image/upload/student.png',
          }),
          200,
        );
      });
      await ApiTutorService(client: client).uploadMyProfileImage(
        bytes: Uint8List.fromList(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
        ),
        filename: 'student.png',
        isTutor: false,
      );
    });

    test(
      'rejects unsupported image signatures before sending a request',
      () async {
        var sent = false;
        final client = MockClient((_) async {
          sent = true;
          return http.Response('{}', 200);
        });
        await expectLater(
          ApiTutorService(client: client).uploadMyProfileImage(
            bytes: Uint8List.fromList([1, 2, 3]),
            filename: 'image.png',
          ),
          throwsA(isA<ServiceException>()),
        );
        expect(sent, isFalse);
      },
    );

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
