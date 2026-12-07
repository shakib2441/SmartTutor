import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  late AuthService originalAuth;
  late _TestAuthService auth;

  setUp(() {
    originalAuth = Services.auth;
    auth = _TestAuthService();
    Services.auth = auth;
  });

  tearDown(() {
    Services.auth = originalAuth;
  });

  testWidgets('debounces availability checks and shows available or taken', (
    tester,
  ) async {
    auth.checkUsername = (username) async =>
        username.toLowerCase() != 'takenuser';
    await _openRegistration(tester);
    final usernameField = find.byType(TextFormField).at(1);

    await tester.enterText(usernameField, 'Available7');
    await tester.pump(const Duration(milliseconds: 499));
    expect(auth.checkedUsernames, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();

    expect(auth.checkedUsernames, ['Available7']);
    expect(find.text('Username is available.'), findsOneWidget);

    await tester.enterText(usernameField, 'TakenUser');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(
      find.text('This username is already in use. Try another.'),
      findsWidgets,
    );
  });

  testWidgets('invalid input skips checks and rapid typing checks final value', (
    tester,
  ) async {
    await _openRegistration(tester);
    final usernameField = find.byType(TextFormField).at(1);

    await tester.enterText(usernameField, '1bad');
    await tester.pump(const Duration(milliseconds: 700));
    expect(auth.checkedUsernames, isEmpty);

    await tester.enterText(usernameField, 'FirstUser');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(usernameField, 'Final_User');
    await tester.pump(const Duration(milliseconds: 499));
    expect(auth.checkedUsernames, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();

    expect(auth.checkedUsernames, ['Final_User']);
    expect(find.text('Username is available.'), findsOneWidget);

    await tester.enterText(usernameField, 'bad-username');
    await tester.pump();
    expect(find.text('Username is available.'), findsNothing);
    expect(auth.checkedUsernames, ['Final_User']);
  });

  testWidgets('ignores stale availability responses', (tester) async {
    final requests = <Completer<bool>>[];
    auth.checkUsername = (username) {
      final request = Completer<bool>();
      requests.add(request);
      return request.future;
    };
    await _openRegistration(tester);
    final usernameField = find.byType(TextFormField).at(1);

    await tester.enterText(usernameField, 'FirstUser');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(usernameField, 'SecondUser');
    await tester.pump(const Duration(milliseconds: 500));
    expect(requests, hasLength(2));

    requests[1].complete(false);
    await tester.pump();
    requests[0].complete(true);
    await tester.pump();

    expect(
      find.text('This username is already in use. Try another.'),
      findsWidgets,
    );
    expect(find.text('Username is available.'), findsNothing);
  });

  testWidgets('shows an explicit verification error on server failure', (
    tester,
  ) async {
    auth.checkUsername = (_) =>
        Future<bool>.error(const ServiceException('Server unavailable'));
    await _openRegistration(tester);

    await tester.enterText(find.byType(TextFormField).at(1), 'NetworkUser');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(
      find.text(
        'Unable to verify username. Check your connection and try again.',
      ),
      findsOneWidget,
    );
    expect(find.text('Username is available.'), findsNothing);
  });

  testWidgets('error state can retry availability verification', (tester) async {
    var attempts = 0;
    auth.checkUsername = (_) async {
      attempts++;
      if (attempts == 1) {
        throw const ServiceException('Server unavailable');
      }
      return true;
    };
    await _openRegistration(tester);
    final usernameField = find.byType(TextFormField).at(1);
    await tester.enterText(usernameField, 'RetryUser');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(attempts, 1);
    expect(
      find.text(
        'Unable to verify username. Check your connection and try again.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Retry username check'));
    await tester.pump(const Duration(milliseconds: 499));
    expect(attempts, 1);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();

    expect(attempts, 2);
    expect(find.text('Username is available.'), findsOneWidget);
  });

  testWidgets('blocks registration while checking and when username is taken', (
    tester,
  ) async {
    final availability = Completer<bool>();
    auth.checkUsername = (_) => availability.future;
    await _openRegistration(tester);
    await _fillRegistrationFields(tester);

    await tester.enterText(find.byType(TextFormField).at(1), 'BusyUser');
    tester.testTextInput.hide();
    await tester.pump();
    final submitButton = find.widgetWithText(FilledButton, 'Create account');
    await tester.ensureVisible(submitButton);
    await tester.tap(submitButton);
    await tester.pump();
    expect(auth.registerCalls, 0);

    await tester.pump(const Duration(milliseconds: 500));
    availability.complete(false);
    await tester.pump();
    await tester.ensureVisible(submitButton);
    await tester.tap(submitButton);
    await tester.pump();

    expect(auth.registerCalls, 0);
    expect(
      find.text('This username is already in use. Try another.'),
      findsWidgets,
    );
  });

  testWidgets('registration conflict changes verified availability to taken', (
    tester,
  ) async {
    auth.registerFailure = const ServiceException(
      'This username is already in use. Please choose another.',
      statusCode: 409,
    );
    await _openRegistration(tester);
    await _fillRegistrationFields(tester);
    final usernameField = find.byType(TextFormField).at(1);
    await tester.enterText(usernameField, 'RaceUser');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Username is available.'), findsOneWidget);

    await tester.tap(find.text('Send code').first);
    await tester.pump();
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(3), '123456');
    await tester.tap(find.widgetWithText(TextButton, 'Verify').first);
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Send code').last);
    await tester.pump();
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(5), '123456');
    await tester.tap(find.widgetWithText(TextButton, 'Verify').last);
    await tester.pump();
    await tester.pump();

    expect(find.text('Verified.'), findsNWidgets(2));
    final submitButton = find.widgetWithText(FilledButton, 'Create account');
    await tester.ensureVisible(submitButton);
    await tester.tap(submitButton);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(auth.registerCalls, 1);
    expect(find.text('Username is available.'), findsNothing);
    expect(
      find.text('This username is already in use. Try another.'),
      findsWidgets,
    );
  });
}

Future<void> _openRegistration(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    const MaterialApp(home: Scaffold(body: RegisterScreen())),
  );
}

Future<void> _fillRegistrationFields(WidgetTester tester) async {
  await tester.enterText(find.byType(TextFormField).at(0), 'Test User');
  await tester.enterText(find.byType(TextFormField).at(2), 'test@example.com');
  await tester.enterText(find.byType(TextFormField).at(4), '1712345678');
  await tester.enterText(find.byType(TextFormField).at(6), 'Password1');
  await tester.enterText(find.byType(TextFormField).at(7), 'Password1');

  final dropdowns = find.byType(DropdownButtonFormField<String>);
  await tester.ensureVisible(dropdowns.at(0));
  await tester.tap(dropdowns.at(0));
  await tester.pumpAndSettle();
  await tester.tap(find.text(areas.first).last);
  await tester.pumpAndSettle();

  await tester.ensureVisible(dropdowns.at(1));
  await tester.tap(dropdowns.at(1));
  await tester.pumpAndSettle();
  await tester.tap(find.text(grades.first).last);
  await tester.pumpAndSettle();

  await tester.ensureVisible(find.byType(CheckboxListTile));
  await tester.tap(find.byType(CheckboxListTile));
  await tester.pump();
}

class _TestAuthService extends MockAuthService {
  final List<String> checkedUsernames = [];
  String? _verifiedPhone;
  Future<bool> Function(String username) checkUsername = (_) async => true;
  int registerCalls = 0;
  ServiceException? registerFailure;

  @override
  Future<void> requestOtp({
    required OtpChannel channel,
    required String target,
  }) async {}

  @override
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  }) async {
    if (channel == OtpChannel.phone) {
      _verifiedPhone = Validators.phoneE164(target);
    }
    return true;
  }

  @override
  Future<String?> phoneVerificationIdToken({required String target}) async {
    if (Validators.phoneE164(target) != _verifiedPhone) return null;
    return 'mock-firebase-phone-id-token';
  }

  @override
  Future<bool> isUsernameAvailable(String username) {
    checkedUsernames.add(username);
    return checkUsername(username);
  }

  @override
  Future<void> register(RegistrationData data) async {
    registerCalls++;
    if (registerFailure != null) throw registerFailure!;
  }
}
