import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:mobile_app/main.dart';

class _FakeProfileService implements ProfileService {
  _FakeProfileService(this.role);

  final String role;

  @override
  Future<UserProfile> getProfile() async => UserProfile(
    fullName: 'Test User',
    username: 'test_user',
    email: 'test@example.test',
    phone: '',
    area: '',
    grade: '',
    role: role,
  );

  @override
  Future<UserProfile> updateProfile(UserProfile profile) async => profile;

  @override
  Future<AppSettings> getSettings() async => const AppSettings();

  @override
  Future<void> saveSettings(AppSettings settings) async {}
}

class _FakeReportsService implements ReportsService {
  final List<ReportKind> requested = [];

  @override
  Future<ReportPdf> generate(ReportKind kind) async {
    requested.add(kind);
    throw const ServiceException('Report generation failed for this test.');
  }
}

class _ResponseClient extends http.BaseClient {
  _ResponseClient(this.statusCode, this.body, this.responseHeaders);

  final int statusCode;
  final List<int> body;
  final Map<String, String> responseHeaders;
  http.BaseRequest? lastRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    lastRequest = request;
    return http.StreamedResponse(
      Stream<List<int>>.value(body),
      statusCode,
      headers: responseHeaders,
    );
  }
}

void main() {
  testWidgets('student sees all reports and can request their own report', (
    tester,
  ) async {
    final service = _FakeReportsService();
    await tester.pumpWidget(
      MaterialApp(
        home: ReportsScreen(
          profileService: _FakeProfileService('student'),
          reportsService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Reports'), findsOneWidget);
    expect(find.text('Tutor Report'), findsOneWidget);
    expect(find.text('Student Report'), findsOneWidget);
    expect(find.text('Booking Report'), findsOneWidget);
    expect(find.text('Monthly Booking Summary'), findsOneWidget);

    await tester.tap(find.text('Student Report'));
    await tester.pumpAndSettle();
    expect(service.requested, [ReportKind.student]);
    expect(
      find.text('Report generation failed for this test.'),
      findsOneWidget,
    );
  });

  testWidgets('tutor cannot access the student report card', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ReportsScreen(
          profileService: _FakeProfileService('tutor'),
          reportsService: _FakeReportsService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tutor Report'), findsOneWidget);
    expect(find.text('Student Report'), findsNothing);
    expect(find.text('Booking Report'), findsOneWidget);
    expect(find.text('Monthly Booking Summary'), findsOneWidget);
  });

  test(
    'authenticated report service downloads PDF bytes from the API',
    () async {
      final pdfBytes = Uint8List.fromList(utf8.encode('%PDF-1.4\nreport'));
      final client = _ResponseClient(200, pdfBytes, {
        'content-type': 'application/pdf',
      });
      final service = ApiReportsService(
        client: client,
        tokenProvider: () async => 'test-session-token',
      );

      final report = await service.generate(ReportKind.bookings);

      expect(report.filename, ReportKind.bookings.filename);
      expect(report.bytes, pdfBytes);
      expect(client.lastRequest?.url.path, ReportKind.bookings.endpoint);
      expect(
        client.lastRequest?.headers['authorization'],
        'Bearer test-session-token',
      );
      expect(client.lastRequest?.headers['accept'], 'application/pdf');
    },
  );

  test('report service rejects non-PDF responses', () async {
    final client = _ResponseClient(200, utf8.encode('not a pdf'), {
      'content-type': 'text/plain',
    });
    final service = ApiReportsService(
      client: client,
      tokenProvider: () async => 'test-session-token',
    );

    await expectLater(
      service.generate(ReportKind.tutors),
      throwsA(isA<ServiceException>()),
    );
  });
}
