import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

const _entranceDuration = Duration(milliseconds: 280);
const _resultsStateKey = ValueKey<String>('search-results-list');

void main() {
  late TutorService originalTutorService;
  late _ControlledTutorService tutorService;

  setUp(() {
    originalTutorService = Services.tutors;
    tutorService = _ControlledTutorService();
    Services.tutors = tutorService;
  });

  tearDown(() {
    Services.tutors = originalTutorService;
  });

  testWidgets('a new tutor card fades and slides into its final position', (
    tester,
  ) async {
    final tutor = mockTutors.first;
    await tester.pumpWidget(_searchApp());
    await _completeSearch(tester, tutorService, 0, [tutor]);

    final card = _cardFinder(tutor.id);
    expect(_cardAnimationFinder(tutor.id), findsOneWidget);
    expect(_cardOpacity(tester, tutor.id), closeTo(0, 0.001));
    expect(_cardTranslation(tester, tutor.id), const Offset(0, 0.025));

    await tester.pump(_entranceDuration);
    await tester.pump();

    expect(_cardAnimationFinder(tutor.id), findsNothing);
    expect(find.text(tutor.name), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(card, findsOneWidget);
  });

  testWidgets('ordinary rebuild does not restart a card entrance', (
    tester,
  ) async {
    final tutor = mockTutors.first;
    await tester.pumpWidget(_searchApp());
    await _completeSearch(tester, tutorService, 0, [tutor]);
    await tester.pump(const Duration(milliseconds: 100));

    final progressBeforeRebuild = _cardOpacity(tester, tutor.id);
    expect(progressBeforeRebuild, greaterThan(0));

    await tester.pumpWidget(_searchApp());
    await tester.pump();

    expect(tutorService.searches, hasLength(1));
    expect(
      _cardOpacity(tester, tutor.id),
      greaterThanOrEqualTo(progressBeforeRebuild),
    );
    await tester.pump(_entranceDuration);
    await tester.pump();
    expect(_cardAnimationFinder(tutor.id), findsNothing);
  });

  testWidgets('scrolling away and back does not replay a seen tutor', (
    tester,
  ) async {
    final tutors = mockTutors.take(16).toList();
    final tutor = tutors.last;
    await tester.pumpWidget(_searchApp());
    await _completeSearch(
      tester,
      tutorService,
      0,
      tutors,
      total: tutors.length,
      pageSize: tutors.length,
    );
    await tester.pumpAndSettle();

    final listScroll = _searchListScrollable();
    final card = _cardFinder(tutor.id);
    final scrollPosition = tester.state<ScrollableState>(listScroll).position;
    expect(scrollPosition.maxScrollExtent, greaterThan(0));
    scrollPosition.jumpTo(scrollPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(_cardAnimationFinder(tutor.id), findsNothing);

    scrollPosition.jumpTo(0);
    await tester.pumpAndSettle();
    expect(card, findsNothing);

    scrollPosition.jumpTo(scrollPosition.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(_cardAnimationFinder(tutor.id), findsNothing);
  });

  testWidgets('pagination animates new tutor IDs but not previously seen IDs', (
    tester,
  ) async {
    final existingTutor = mockTutors[0];
    final previousPageTutor = mockTutors[1];
    final newTutor = mockTutors[2];
    await tester.pumpWidget(_searchApp());
    await _completeSearch(
      tester,
      tutorService,
      0,
      [existingTutor, previousPageTutor],
      total: 3,
      pageSize: 2,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('2'));
    await tester.pump();
    expect(tutorService.searches, hasLength(2));

    await _completeSearch(
      tester,
      tutorService,
      1,
      [existingTutor, newTutor],
      page: 2,
      total: 3,
      pageSize: 2,
    );

    expect(_cardFinder(existingTutor.id), findsOneWidget);
    expect(_cardAnimationFinder(existingTutor.id), findsNothing);
    expect(_cardAnimationFinder(newTutor.id), findsOneWidget);
    expect(_cardOpacity(tester, newTutor.id), closeTo(0, 0.001));
  });

  testWidgets('reduced motion displays tutor cards without animation', (
    tester,
  ) async {
    final tutor = mockTutors.first;
    await tester.pumpWidget(_searchApp(disableAnimations: true));
    await _completeSearch(tester, tutorService, 0, [tutor]);

    expect(_cardFinder(tutor.id), findsOneWidget);
    expect(_cardAnimationFinder(tutor.id), findsNothing);
    expect(
      find.descendant(
        of: _cardFinder(tutor.id),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('tutor card tap still pushes the tutor profile route', (
    tester,
  ) async {
    final tutor = mockTutors.first;
    final observer = _RecordingNavigatorObserver();
    await tester.pumpWidget(_searchApp(navigatorObserver: observer));
    await _completeSearch(tester, tutorService, 0, [tutor]);
    await tester.pump(_entranceDuration);
    await tester.pump();

    final inkWell = tester.widget<InkWell>(
      find
          .descendant(of: _cardFinder(tutor.id), matching: find.byType(InkWell))
          .first,
    );
    final previousRouteCount = observer.pushedRoutes.length;
    inkWell.onTap!();

    expect(observer.pushedRoutes, hasLength(previousRouteCount + 1));
    final route = observer.pushedRoutes.last;
    expect(route, isA<PageRouteBuilder<void>>());
    final pageRoute = route as PageRouteBuilder<void>;
    expect(pageRoute.transitionDuration, isNot(Duration.zero));
    expect(pageRoute.reverseTransitionDuration, isNot(Duration.zero));
  });

  testWidgets('screen route disables motion when reduce motion is enabled', (
    tester,
  ) async {
    final tutor = mockTutors.first;
    final observer = _RecordingNavigatorObserver();
    await tester.pumpWidget(
      _searchApp(disableAnimations: true, navigatorObserver: observer),
    );
    await _completeSearch(tester, tutorService, 0, [tutor]);

    final inkWell = tester.widget<InkWell>(
      find
          .descendant(of: _cardFinder(tutor.id), matching: find.byType(InkWell))
          .first,
    );
    inkWell.onTap!();

    final route = observer.pushedRoutes.last as PageRouteBuilder<void>;
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
  });
}

Future<void> _completeSearch(
  WidgetTester tester,
  _ControlledTutorService service,
  int requestIndex,
  List<Tutor> tutors, {
  int page = 1,
  int? total,
  int pageSize = 10,
}) async {
  service.completeSearch(
    requestIndex,
    PagedResult<Tutor>(
      items: tutors,
      total: total ?? tutors.length,
      page: page,
      pageSize: pageSize,
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1)),
  );
  await tester.pump();
}

Widget _searchApp({
  bool disableAnimations = false,
  NavigatorObserver? navigatorObserver,
}) {
  return MaterialApp(
    navigatorObservers: [?navigatorObserver],
    home: Scaffold(
      body: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: disableAnimations),
          child: const SearchScreen(),
        ),
      ),
    ),
  );
}

Finder _cardFinder(int tutorId) => find.byKey(ValueKey<int>(tutorId));

Finder _cardAnimationFinder(int tutorId) => find.descendant(
  of: _cardFinder(tutorId),
  matching: find.byType(TweenAnimationBuilder<double>),
);

double _cardOpacity(WidgetTester tester, int tutorId) => tester
    .widget<Opacity>(
      find
          .descendant(of: _cardFinder(tutorId), matching: find.byType(Opacity))
          .first,
    )
    .opacity;

Offset _cardTranslation(WidgetTester tester, int tutorId) => tester
    .widget<FractionalTranslation>(
      find
          .descendant(
            of: _cardFinder(tutorId),
            matching: find.byType(FractionalTranslation),
          )
          .first,
    )
    .translation;

Finder _searchListScrollable() => find
    .descendant(
      of: find.byKey(_resultsStateKey),
      matching: find.byType(Scrollable),
    )
    .first;

class _ControlledTutorService extends MockTutorService {
  final List<Completer<PagedResult<Tutor>>> searches = [];

  @override
  Future<PagedResult<Tutor>> search(TutorQuery query) {
    final completer = Completer<PagedResult<Tutor>>();
    searches.add(completer);
    return completer.future;
  }

  void completeSearch(int requestIndex, PagedResult<Tutor> result) {
    searches[requestIndex].complete(result);
  }
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushedRoutes = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushedRoutes.add(route);
    super.didPush(route, previousRoute);
  }
}
