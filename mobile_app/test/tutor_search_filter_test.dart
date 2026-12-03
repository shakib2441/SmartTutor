import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:mobile_app/main.dart';

void main() {
  test('API search sends every advanced filter and newest sort', () async {
    Uri? requestedUri;
    final service = ApiTutorService(
      client: MockClient((request) async {
        requestedUri = request.url;
        return http.Response(
          jsonEncode({
            'success': true,
            'pagination': {'page': 2, 'limit': 5, 'total': 11},
            'tutors': <Object>[],
          }),
          200,
        );
      }),
    );

    final result = await service.search(
      TutorQuery(
        classLevel: 'Class 10',
        subject: 'Physics',
        area: 'GEC',
        feeMin: 2000,
        feeMax: 5000,
        minRating: 4,
        availableOnly: false,
        sort: SortOption.newest,
        page: 2,
        pageSize: 5,
      ),
    );

    expect(requestedUri!.path, '/api/tutors');
    expect(requestedUri!.queryParameters, {
      'class_level': 'Class 10',
      'subject': 'Physics',
      'location': 'GEC',
      'min_fee': '2000',
      'max_fee': '5000',
      'min_rating': '4.0',
      'available_only': 'false',
      'sort': 'newest',
      'page': '2',
      'limit': '5',
    });
    expect(result.total, 11);
    expect(result.page, 2);
  });

  test('query copies retain availability and sort state', () {
    final query = TutorQuery(
      availableOnly: false,
      sort: SortOption.newest,
      page: 3,
    );

    final copy = query.copy();

    expect(copy.availableOnly, false);
    expect(copy.sort, SortOption.newest);
    expect(copy.page, 3);
    expect(copy.requestKey, contains('|false|SortOption.newest|3|'));
  });

  testWidgets('applying filters resets pagination and sends updated query', (
    tester,
  ) async {
    final requests = <Uri>[];
    final originalService = Services.tutors;
    Services.tutors = ApiTutorService(
      client: MockClient((request) async {
        requests.add(request.url);
        final page = int.parse(request.url.queryParameters['page']!);
        final limit = int.parse(request.url.queryParameters['limit']!);
        return http.Response(
          jsonEncode({
            'success': true,
            'pagination': {'page': page, 'limit': limit, 'total': 12},
            'tutors': <Object>[],
          }),
          200,
        );
      }),
    );
    addTearDown(() => Services.tutors = originalService);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: const Scaffold(body: SearchScreen(initialSubject: 'Physics')),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests.single.queryParameters['subject'], 'Physics');

    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();
    expect(requests.last.queryParameters['page'], '2');

    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Available tutors only'));
    await tester.tap(find.text('Available tutors only'));
    await tester.pumpAndSettle();

    final sortField = find.byType(DropdownButtonFormField<SortOption>);
    await tester.ensureVisible(sortField);
    await tester.tap(sortField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Newest Tutors').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show results'));
    await tester.pumpAndSettle();

    final applied = requests.last.queryParameters;
    expect(applied['page'], '1');
    expect(applied['subject'], 'Physics');
    expect(applied['available_only'], 'false');
    expect(applied['sort'], 'newest');
  });

  testWidgets('Clear all filters restores the unfiltered first page', (
    tester,
  ) async {
    final requests = <Uri>[];
    final originalService = Services.tutors;
    Services.tutors = ApiTutorService(
      client: MockClient((request) async {
        requests.add(request.url);
        final page = int.parse(request.url.queryParameters['page']!);
        final limit = int.parse(request.url.queryParameters['limit']!);
        return http.Response(
          jsonEncode({
            'success': true,
            'pagination': {'page': page, 'limit': limit, 'total': 0},
            'tutors': <Object>[],
          }),
          200,
        );
      }),
    );
    addTearDown(() => Services.tutors = originalService);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: const Scaffold(body: SearchScreen(initialSubject: 'Physics')),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests.single.queryParameters['subject'], 'Physics');

    await tester.tap(find.text('Clear all filters'));
    await tester.pumpAndSettle();

    expect(requests.last.queryParameters.containsKey('subject'), isFalse);
    expect(requests.last.queryParameters['page'], '1');
    expect(requests.last.queryParameters['available_only'], 'true');
  });
}
