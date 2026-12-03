import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/main.dart';

void main() {
  late AuthService previousAuth;

  setUp(() {
    previousAuth = Services.auth;
    final auth = RestAuthService()..token = 'booking-test-token';
    Services.auth = auth;
  });

  tearDown(() => Services.auth = previousAuth);

  test('student booking submission posts selected tutor, subject, date and time', () async {
    late http.Request request;
    final service = RestBookingService(
      client: MockClient((incoming) async {
        request = incoming;
        return http.Response(jsonEncode({'success': true, 'booking': _bookingJson()}), 201);
      }),
    );
    final tutor = Tutor(
      id: 7,
      name: 'Tutor One',
      area: 'Agrabad',
      subjects: const ['Mathematics'],
      monthlyFee: 3500,
      rating: 4.8,
    );
    final booking = await service.create(
      tutor: tutor,
      subject: 'Mathematics',
      date: DateTime(2030, 3, 14),
      slot: '5:00 PM',
      note: 'Please bring practice questions.',
    );
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(request.method, 'POST');
    expect(request.url.path, '/api/bookings');
    expect(body['tutor_id'], 7);
    expect(body['subject'], 'Mathematics');
    expect(body['requested_date'], '2030-03-14');
    expect(body['requested_time'], '5:00 PM');
    expect(body['student_user_id'], isNull);
    expect(booking.status, BookingStatus.pending);
  });

  test('tutor accept and reject actions send only the supported transitions', () async {
    final statuses = <String>[];
    final service = RestBookingService(
      client: MockClient((request) async {
        statuses.add((jsonDecode(request.body) as Map<String, dynamic>)['status'] as String);
        return http.Response(jsonEncode({'success': true}), 200);
      }),
    );
    await service.respond('12', BookingStatus.accepted);
    await service.respond('13', BookingStatus.rejected, message: 'Please choose another time.');
    expect(statuses, ['accepted', 'rejected']);
    await expectLater(
      service.respond('14', BookingStatus.cancelled),
      throwsA(isA<ServiceException>()),
    );
  });

  test('unowned tutor response becomes a clear booking eligibility error', () async {
    final service = RestBookingService(
      client: MockClient((_) async => http.Response(jsonEncode({
        'success': false,
        'code': 'TUTOR_PROFILE_UNOWNED',
        'message': 'Booking is temporarily unavailable because this tutor profile is not linked to a tutor account.',
      }), 409)),
    );
    final tutor = Tutor(
      id: 7,
      name: 'Tutor One',
      area: 'Agrabad',
      subjects: const ['Mathematics'],
      monthlyFee: 3500,
      rating: 4.8,
    );
    await expectLater(
      service.create(
        tutor: tutor,
        subject: 'Mathematics',
        date: DateTime(2030, 3, 14),
        slot: '5:00 PM',
      ),
      throwsA(
        isA<ServiceException>().having(
          (error) => error.message,
          'message',
          contains('temporarily unavailable for this tutor'),
        ),
      ),
    );
  });
}

Map<String, dynamic> _bookingJson() => {
  'id': 11,
  'student_user_id': 42,
  'tutor_id': 7,
  'subject': 'Mathematics',
  'requested_date': '2030-03-14',
  'requested_time': '5:00 PM',
  'message': 'Please bring practice questions.',
  'status': 'pending',
  'student_name': 'Student One',
  'tutor_name': 'Tutor One',
  'location': 'Agrabad',
  'monthly_fee': '3500',
};
