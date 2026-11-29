import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  late TutorService originalTutorService;
  late _PendingSearchTutorService tutorService;

  setUp(() {
    originalTutorService = Services.tutors;
    tutorService = _PendingSearchTutorService();
    Services.tutors = tutorService;
  });

  tearDown(() {
    Services.tutors = originalTutorService;
  });

  testWidgets(
    'search loading and results transition without active outgoing input',
    (tester) async {
      await tester.pumpWidget(_searchApp());

      const loadingKey = ValueKey<String>('search-loading');
      const resultsKey = ValueKey<String>('search-results-list');
      expect(find.byKey(loadingKey), findsOneWidget);

      tutorService.completeWithResults();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      expect(find.byKey(loadingKey), findsOneWidget);
      expect(find.byKey(resultsKey), findsOneWidget);
      final outgoingPointer = tester.widget<IgnorePointer>(
        find
            .ancestor(
              of: find.byKey(loadingKey),
              matching: find.byType(IgnorePointer),
            )
            .first,
      );
      expect(outgoingPointer.ignoring, isTrue);

      await tester.pumpAndSettle();
      expect(find.byKey(loadingKey), findsNothing);
      expect(find.byKey(resultsKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('search state transition respects reduced motion', (
    tester,
  ) async {
    await tester.pumpWidget(_searchApp(disableAnimations: true));

    const loadingKey = ValueKey<String>('search-loading');
    final switcher = tester.widget<AnimatedSwitcher>(
      find
          .ancestor(
            of: find.byKey(loadingKey),
            matching: find.byType(AnimatedSwitcher),
          )
          .first,
    );
    expect(switcher.duration, Duration.zero);
    expect(switcher.reverseDuration, Duration.zero);

    tutorService.completeWithResults();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('search-loading')), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('search-results-list')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}

Widget _searchApp({bool disableAnimations = false}) {
  return MaterialApp(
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

class _PendingSearchTutorService extends MockTutorService {
  final Completer<PagedResult<Tutor>> _searchResult =
      Completer<PagedResult<Tutor>>();

  @override
  Future<PagedResult<Tutor>> search(TutorQuery query) => _searchResult.future;

  void completeWithResults() {
    _searchResult.complete(
      PagedResult<Tutor>(
        items: mockTutors.take(2).toList(),
        total: 2,
        page: 1,
        pageSize: 10,
      ),
    );
  }
}
