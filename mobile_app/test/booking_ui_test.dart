import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  late BookingService oldBookings;
  late ProfileService oldProfile;
  late AuthService oldAuth;
  late _TestBookingService bookings;

  setUp(() {
    oldBookings = Services.bookings;
    oldProfile = Services.profile;
    oldAuth = Services.auth;
    bookings = _TestBookingService();
    Services.bookings = bookings;
    Services.auth = _TestAuthService();
  });

  tearDown(() {
    Services.bookings = oldBookings;
    Services.profile = oldProfile;
    Services.auth = oldAuth;
  });

  Future<void> open(WidgetTester tester, String role) async {
    Services.profile = _TestProfileService(role);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: BookingsScreen())),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('booking screen shows loading, empty and error states', (tester) async {
    final waiting = Completer<List<Booking>>();
    bookings.pendingList = waiting.future;
    Services.profile = _TestProfileService('student');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: BookingsScreen())));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    waiting.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('No upcoming bookings'), findsOneWidget);

    bookings.listError = const ServiceException('Bookings unavailable');
    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester, 'student');
    expect(find.text('Bookings unavailable'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);

    bookings.listError = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('No upcoming bookings'), findsOneWidget);
  });

  testWidgets('student sees pending request and can cancel it', (tester) async {
    bookings.items = [_booking()];
    await open(tester, 'student');
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('Cancel booking'), findsOneWidget);
    await tester.tap(find.text('Cancel booking'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel booking').last);
    await tester.pumpAndSettle();
    expect(bookings.cancelled, ['1']);
  });

  testWidgets('tutor sees requests and can accept or reject pending bookings', (tester) async {
    bookings.items = [_booking(), _booking(id: '2')];
    await open(tester, 'tutor');
    expect(find.text('Accept'), findsNWidgets(2));
    expect(find.text('Reject'), findsNWidgets(2));
    await tester.tap(find.text('Accept').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reject').last);
    await tester.pumpAndSettle();
    expect(bookings.responses, [('1', BookingStatus.accepted), ('2', BookingStatus.rejected)]);
    expect(find.text('Cancel booking'), findsNothing);
  });
}

Booking _booking({String id = '1'}) => Booking(
  id: id,
  tutorId: 7,
  tutor: const Tutor(
    id: 7,
    name: 'Tutor One',
    area: 'Agrabad',
    subjects: ['Mathematics'],
    monthlyFee: 3500,
    rating: 4.8,
  ),
  subject: 'Mathematics',
  date: DateTime.now().add(const Duration(days: 3)),
  slot: '5:00 PM',
);

class _TestBookingService implements BookingService {
  final ValueNotifier<int> _revision = ValueNotifier(0);
  List<Booking> items = [];
  Future<List<Booking>>? pendingList;
  ServiceException? listError;
  final cancelled = <String>[];
  final responses = <(String, BookingStatus)>[];

  @override
  ValueListenable<int> get revision => _revision;

  @override
  Future<List<Booking>> list() async {
    if (listError != null) throw listError!;
    return pendingList ?? List.of(items);
  }

  @override
  Future<Booking> create({required Tutor tutor, required String subject, required DateTime date, required String slot, String? note}) async => _booking();

  @override
  Future<void> cancel(String bookingId) async {
    cancelled.add(bookingId);
    _revision.value++;
  }

  @override
  Future<void> respond(String bookingId, BookingStatus status, {String? message}) async {
    responses.add((bookingId, status));
    _revision.value++;
  }
}

class _TestProfileService implements ProfileService {
  _TestProfileService(String role)
    : profile = UserProfile(
        fullName: 'Test User', username: 'test_user', email: 'test@example.com',
        phone: '1712345678', area: 'Agrabad', grade: 'HSC', role: role,
      );
  final UserProfile profile;

  @override
  Future<UserProfile> getProfile() async => profile;
  @override
  Future<UserProfile> updateProfile(UserProfile profile) async => profile;
  @override
  Future<AppSettings> getSettings() async => const AppSettings();
  @override
  Future<void> saveSettings(AppSettings settings) async {}
}

class _TestAuthService implements AuthService {
  @override
  Future<void> login({required String identifier, required String password}) async {}
  @override
  Future<void> register(RegistrationData data) async {}
  @override
  Future<void> logout() async {}
  @override
  Future<bool> isUsernameAvailable(String username) async => true;
  @override
  Future<void> requestOtp({required OtpChannel channel, required String target}) async {}
  @override
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  }) async => true;
  @override
  Future<String?> phoneVerificationIdToken({required String target}) async =>
      null;
  @override
  Stream<String> get phoneVerificationUpdates => const Stream<String>.empty();
}
