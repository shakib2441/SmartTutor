import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  late AuthService originalAuth;
  late _OtpAuthService auth;

  setUp(() {
    originalAuth = Services.auth;
    auth = _OtpAuthService();
    Services.auth = auth;
  });

  tearDown(() {
    Services.auth = originalAuth;
  });

  testWidgets('email and phone OTP inputs verify independently', (
    tester,
  ) async {
    await _openRegistration(tester);
    expect(
      find.text('Not requested. Request a code to verify.'),
      findsNWidgets(2),
    );
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'student@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(4), '1712345678');

    await tester.tap(find.text('Send code').first);
    await tester.pump();
    await tester.pump();
    expect(auth.requested, [(OtpChannel.email, 'student@example.com')]);
    expect(find.textContaining('Resend in '), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).at(3), '123456');
    await tester.tap(find.widgetWithText(TextButton, 'Verify').first);
    await tester.pump();
    await tester.pump();
    expect(auth.confirmed.single.$1, OtpChannel.email);
    expect(find.text('Verified.'), findsOneWidget);

    await tester.tap(find.text('Send code').last);
    await tester.pump();
    await tester.pump();
    expect(auth.requested.last, (OtpChannel.phone, '1712345678'));

    await tester.enterText(find.byType(TextFormField).at(5), '123456');
    await tester.tap(find.widgetWithText(TextButton, 'Verify').last);
    await tester.pump();
    await tester.pump();
    expect(auth.confirmed.last.$1, OtpChannel.phone);
    expect(find.text('Verified.'), findsNWidgets(2));
  });

  testWidgets(
    'delivery failures are shown without claiming the code was sent',
    (tester) async {
      auth.requestFailure = const ServiceException(
        'SMS verification is not configured. Contact support.',
      );
      await _openRegistration(tester);
      await tester.enterText(find.byType(TextFormField).at(4), '1712345678');

      await tester.tap(find.text('Send code').last);
      await tester.pump();
      await tester.pump();

      expect(
        find.text('SMS verification is not configured. Contact support.'),
        findsOneWidget,
      );
      expect(find.text('Code sent. It expires in 5 minutes.'), findsNothing);
      expect(auth.requested, isEmpty);
    },
  );

  testWidgets('network failures are shown without marking a channel verified', (
    tester,
  ) async {
    auth.requestFailure = const ServiceException(
      'Cannot connect to server. Check your connection and backend.',
    );
    await _openRegistration(tester);
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'student@example.com',
    );

    await tester.tap(find.text('Send code').first);
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Cannot connect to server. Check your connection and backend.'),
      findsOneWidget,
    );
    expect(find.text('Code sent. It expires in 5 minutes.'), findsNothing);
    expect(find.text('Verified.'), findsNothing);
  });

  testWidgets('server retry delays disable OTP resend until available', (
    tester,
  ) async {
    auth.requestFailure = const ServiceException(
      'Please wait 60 seconds before requesting another code.',
      statusCode: 429,
      retryAfterSeconds: 60,
    );
    await _openRegistration(tester);
    await tester.enterText(find.byType(TextFormField).at(4), '1712345678');

    await tester.tap(find.text('Send code').last);
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Please wait 60 seconds before requesting another code.'),
      findsOneWidget,
    );
    final resendText = find.textContaining('Resend in ');
    expect(resendText, findsOneWidget);
    final resendButton = find.ancestor(
      of: resendText,
      matching: find.byType(TextButton),
    );
    expect(tester.widget<TextButton>(resendButton).onPressed, isNull);
  });

  testWidgets('changing a verified contact clears only its OTP state', (
    tester,
  ) async {
    await _openRegistration(tester);
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'student@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(4), '1712345678');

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

    await tester.enterText(
      find.byType(TextFormField).at(2),
      'changed@example.com',
    );
    await tester.pump();
    expect(find.text('Verified.'), findsOneWidget);
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).at(3))
          .controller
          ?.text,
      isEmpty,
    );

    await tester.enterText(find.byType(TextFormField).at(4), '1712345679');
    await tester.pump();
    expect(find.text('Verified.'), findsNothing);
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).at(5))
          .controller
          ?.text,
      isEmpty,
    );
  });

  testWidgets('a stale verification response cannot verify a changed email', (
    tester,
  ) async {
    final pendingConfirmation = Completer<bool>();
    auth.pendingConfirmation = pendingConfirmation;
    await _openRegistration(tester);
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'student@example.com',
    );
    await tester.tap(find.text('Send code').first);
    await tester.pump();
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(3), '123456');
    await tester.tap(find.widgetWithText(TextButton, 'Verify').first);
    await tester.pump();

    await tester.enterText(
      find.byType(TextFormField).at(2),
      'changed@example.com',
    );
    await tester.pump();
    pendingConfirmation.complete(true);
    await tester.pump();
    await tester.pump();

    expect(find.text('Verified.'), findsNothing);
    expect(
      find.text('Not requested. Request a code to verify.'),
      findsNWidgets(2),
    );
  });

  testWidgets(
    'student and tutor registration require both verified OTP channels',
    (tester) async {
      for (final role in ['student', 'tutor']) {
        await _fillRegistrationForm(tester, role);
        final registrationCount = auth.registered.length;

        await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
        await tester.pump();
        expect(auth.registered.length, registrationCount);

        await _verifyEmail(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
        await tester.pump();
        expect(auth.registered.length, registrationCount);

        await _verifyPhone(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
        await tester.pump();
        await tester.pump();
        expect(auth.registered.length, registrationCount + 1);
        expect(auth.registered.last.role, role);
      }
    },
  );

  testWidgets('expired registration verification can be requested again', (
    tester,
  ) async {
    const verificationError =
        'Email and phone verification are required or have expired. Request new codes and verify both again.';
    auth.registerFailure = const ServiceException(
      verificationError,
      statusCode: 403,
    );
    await _fillRegistrationForm(tester, 'student');
    await _verifyEmail(tester);
    await _verifyPhone(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Verified.'), findsNothing);
    expect(find.text(verificationError), findsAtLeastNWidgets(2));
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).at(3))
          .controller
          ?.text,
      isEmpty,
    );
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).at(5))
          .controller
          ?.text,
      isEmpty,
    );
  });

  test('phone validation accepts supported Bangladesh number formats', () {
    for (final phone in [
      '1712345678',
      '01712345678',
      '+880 1712-345678',
      '00880 1712-345678',
      '8801712345678',
    ]) {
      expect(Validators.phone(phone), isNull, reason: phone);
    }
    expect(Validators.phone('0212345678'), isNotNull);
    expect(Validators.phone('+1 212 555 0100'), isNotNull);
  });

  test('email validation matches backend format and length rules', () {
    expect(Validators.email('student@example.com'), isNull);
    expect(Validators.email('invalid@address.c'), isNotNull);
    expect(
      Validators.email('${List.filled(244, 'a').join()}@example.com'),
      isNotNull,
    );
  });
}

Future<void> _openRegistration(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      home: const Scaffold(body: RegisterScreen()),
    ),
  );
}

Future<void> _fillRegistrationForm(WidgetTester tester, String role) async {
  await _openRegistration(tester);
  if (role == 'tutor') {
    await tester.tap(find.text('Tutor'));
    await tester.pump();
  }

  final fields = find.byType(TextFormField);
  await tester.enterText(fields.at(0), 'Test User');
  await tester.enterText(fields.at(1), '${role}user');
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
  await tester.enterText(fields.at(2), '$role@example.com');
  await tester.enterText(fields.at(4), '1712345678');
  await tester.enterText(fields.at(6), 'Password123');
  await tester.enterText(fields.at(7), 'Password123');

  final dropdowns = find.byType(DropdownButtonFormField<String>);
  await tester.tap(dropdowns.at(0));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Agrabad').last);
  await tester.pumpAndSettle();
  await tester.tap(dropdowns.at(1));
  await tester.pumpAndSettle();
  await tester.tap(find.text(role == 'student' ? 'HSC' : 'Online').last);
  await tester.pumpAndSettle();
  await tester.tap(find.byType(CheckboxListTile));
  await tester.pump();
}

Future<void> _verifyEmail(WidgetTester tester) async {
  await tester.tap(find.text('Send code').first);
  await tester.pump();
  await tester.pump();
  await tester.enterText(find.byType(TextFormField).at(3), '123456');
  await tester.tap(find.widgetWithText(TextButton, 'Verify').first);
  await tester.pump();
  await tester.pump();
}

Future<void> _verifyPhone(WidgetTester tester) async {
  await tester.tap(find.text('Send code').last);
  await tester.pump();
  await tester.pump();
  await tester.enterText(find.byType(TextFormField).at(5), '123456');
  await tester.tap(find.widgetWithText(TextButton, 'Verify').last);
  await tester.pump();
  await tester.pump();
}

class _OtpAuthService extends MockAuthService {
  final List<(OtpChannel, String)> requested = [];
  final List<(OtpChannel, String, String)> confirmed = [];
  final List<RegistrationData> registered = [];
  ServiceException? requestFailure;
  ServiceException? registerFailure;
  Completer<bool>? pendingConfirmation;

  @override
  Future<bool> isUsernameAvailable(String username) async => true;

  @override
  Future<void> register(RegistrationData data) async {
    if (registerFailure != null) throw registerFailure!;
    registered.add(data);
  }

  @override
  Future<void> requestOtp({
    required OtpChannel channel,
    required String target,
  }) async {
    if (requestFailure != null) throw requestFailure!;
    requested.add((channel, target));
  }

  @override
  Future<bool> confirmOtp({
    required OtpChannel channel,
    required String target,
    required String code,
  }) async {
    confirmed.add((channel, target, code));
    final pending = pendingConfirmation;
    if (pending != null) {
      pendingConfirmation = null;
      return pending.future;
    }
    return true;
  }
}
