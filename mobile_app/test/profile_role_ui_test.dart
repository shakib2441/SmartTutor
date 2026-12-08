import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  late ProfileService previousProfileService;
  late TutorService previousTutorService;
  late _RoleProfileService profileService;
  late _RoleTutorService tutorService;

  setUp(() {
    previousProfileService = Services.profile;
    previousTutorService = Services.tutors;
  });

  tearDown(() {
    Services.profile = previousProfileService;
    Services.tutors = previousTutorService;
  });

  test('user profile parsing preserves and normalizes the server role', () {
    final profile = UserProfile.fromJson({
      'full_name': 'Tola Rahman',
      'username': 'tola_tutor',
      'email': 'tola@example.com',
      'phone': '1712345678',
      'area': 'Pahartali',
      'role': '  TuToR ',
      'teaching_mode': 'online',
    });

    expect(profile.role, 'TuToR');
    expect(profile.normalizedRole, 'tutor');
    expect(profile.isTutor, isTrue);
    expect(profile.teachingMode, 'Online');
  });

  Future<void> openProfile(
    WidgetTester tester, {
    required UserProfile profile,
    Tutor? tutor,
  }) async {
    profileService = _RoleProfileService(profile);
    tutorService = _RoleTutorService(tutor);
    Services.profile = profileService;
    Services.tutors = tutorService;
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: const ProfileScreen())),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openEditScreen(WidgetTester tester) async {
    final editButton = find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          RegExp(r'Edit (student profile|account details)')
              .hasMatch(widget.data ?? ''),
    );
    await tester.scrollUntilVisible(
      editButton,
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(editButton);
    await tester.pumpAndSettle();
    await tester.tap(editButton);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'student profile shows student details and hides tutor controls',
    (tester) async {
      await openProfile(tester, profile: _studentProfile());

      expect(find.text('Student profile'), findsOneWidget);
      expect(find.text('Grade level'), findsOneWidget);
      expect(find.text('Learning profile'), findsOneWidget);
      expect(find.text('Teaching profile'), findsNothing);
      expect(
        find.text('Your learning details and student account'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Upload documents'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Upload documents'), findsOneWidget);
      expect(find.text('Subject'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Account details'),
        -220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Account details'), findsOneWidget);
      expect(find.text('sara@example.com'), findsOneWidget);
      expect(find.text('+880 1712345678'), findsOneWidget);

      await openEditScreen(tester);

      expect(find.text('Edit student profile'), findsOneWidget);
      expect(find.text('Grade level'), findsOneWidget);
      expect(find.text('Profile photo'), findsOneWidget);
      expect(find.text('Choose photo'), findsOneWidget);
      expect(find.text('Upload image'), findsNothing);
      expect(find.text('Remove image'), findsNothing);
      expect(find.text('Teaching mode'), findsNothing);
    },
  );

  testWidgets(
    'tutor without an image sees tutor details, initials and upload controls',
    (tester) async {
      await openProfile(
        tester,
        profile: _tutorUserProfile(),
        tutor: _tutorProfile(),
      );

      expect(find.text('Tutor profile'), findsOneWidget);
      expect(find.text('Subject'), findsOneWidget);
      expect(find.text('Physics'), findsOneWidget);
      expect(find.text('Teaching profile'), findsOneWidget);
      expect(find.text('Learning profile'), findsNothing);
      expect(find.text('Experience'), findsOneWidget);
      expect(
        find.text('Your teaching details and tutor profile photo'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Account details'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Account details'), findsOneWidget);
      expect(find.text('tola@example.com'), findsOneWidget);
      expect(find.text('+880 1712345678'), findsOneWidget);
      expect(find.text('Class level'), findsOneWidget);
      expect(find.text('Grade level'), findsNothing);
      expect(find.text('TR'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Edit Profile'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Edit Profile'), findsOneWidget);

      await openEditScreen(tester);

      expect(find.text('Edit tutor profile'), findsOneWidget);
      expect(find.text('Profile photo'), findsOneWidget);
      expect(find.text('Choose photo'), findsOneWidget);
      expect(find.text('Teaching mode'), findsOneWidget);
      expect(find.text('Upload image'), findsNothing);
      expect(find.text('Remove image'), findsNothing);
      expect(find.text('Grade level'), findsNothing);
    },
  );

  testWidgets(
    'tutor with an image sees its preview and replace/remove controls',
    (tester) async {
      await openProfile(
        tester,
        profile: _tutorUserProfile(),
        tutor: _tutorProfile(
          imageKey: '9c96752a-8ca4-4b87-a825-ef23bfe1ed68.webp',
        ),
      );

      expect(find.byType(Image), findsOneWidget);
      await openEditScreen(tester);

      expect(find.text('Replace photo'), findsOneWidget);
      expect(find.text('Remove image'), findsOneWidget);
      expect(find.text('Choose photo'), findsNothing);
    },
  );

  testWidgets(
    'role is reloaded from profile data after navigation and refresh',
    (tester) async {
      await openProfile(
        tester,
        profile: _tutorUserProfile(role: '  TuToR '),
        tutor: _tutorProfile(),
      );
      expect(find.text('Tutor profile'), findsOneWidget);

      await openEditScreen(tester);
      expect(find.text('Edit tutor profile'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Tutor profile'),
        -220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Tutor profile'), findsOneWidget);

      profileService.profile = _studentProfile();
      final refresh = tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
          .show();
      await tester.pump();
      await tester.pumpAndSettle();
      await refresh;

      expect(profileService.loadCount, greaterThanOrEqualTo(2));
      expect(find.text('Student profile'), findsOneWidget);
      expect(find.text('Subject'), findsNothing);
      expect(find.text('Teaching profile'), findsNothing);
      expect(find.text('Learning profile'), findsOneWidget);
      expect(find.text('Set my tutor location'), findsNothing);

      await openEditScreen(tester);
      expect(find.text('Edit student profile'), findsOneWidget);
      expect(find.text('Profile photo'), findsOneWidget);
      expect(find.text('Choose photo'), findsOneWidget);
    },
  );
}

UserProfile _studentProfile() => const UserProfile(
  fullName: 'Sara Student',
  username: 'sara_student',
  email: 'sara@example.com',
  phone: '1712345678',
  area: 'Agrabad',
  grade: 'HSC',
  role: 'student',
);

UserProfile _tutorUserProfile({String role = 'tutor'}) => UserProfile(
  fullName: 'Tola Rahman',
  username: 'tola_tutor',
  email: 'tola@example.com',
  phone: '1712345678',
  area: 'Pahartali',
  grade: '',
  role: role,
  teachingMode: 'Online',
);

Tutor _tutorProfile({String? imageKey}) => Tutor.fromJson({
  'id': 9,
  'name': 'Tola Rahman',
  'subject': 'Physics',
  'class_level': 'Class 10',
  'location': 'Pahartali',
  'monthly_fee': '5000',
  'rating': '4.7',
  'is_available': true,
  'education': 'BSc Physics',
  'experience_years': 4,
  'profile_image_key': imageKey,
});

class _RoleProfileService implements ProfileService {
  _RoleProfileService(this.profile);

  UserProfile profile;
  int loadCount = 0;

  @override
  Future<UserProfile> getProfile() async {
    loadCount++;
    return profile;
  }

  @override
  Future<UserProfile> updateProfile(UserProfile next) async {
    profile = next;
    return profile;
  }

  @override
  Future<AppSettings> getSettings() async => const AppSettings();

  @override
  Future<void> saveSettings(AppSettings settings) async {}
}

class _RoleTutorService extends MockTutorService {
  _RoleTutorService(this.profile);

  final Tutor? profile;

  @override
  Future<Tutor?> myTutorProfile() async => profile;
}
