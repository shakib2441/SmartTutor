import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/models/in_app_notification.dart';
import 'package:mobile_app/screens/notifications_screen.dart';
import 'package:mobile_app/services/notification_service.dart';

void main() {
  testWidgets('shows an empty state when there are no notifications', (
    tester,
  ) async {
    final service = _service(
      (_) async => http.Response(
        jsonEncode({
          'success': true,
          'notifications': <Object>[],
          'nextCursor': null,
        }),
        200,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(home: NotificationsScreen(service: service)),
    );
    await tester.pumpAndSettle();

    expect(find.text('You’re all caught up'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });

  testWidgets('lists notifications and sends mark-all-read', (tester) async {
    final paths = <String>[];
    final service = _service((request) async {
      paths.add(request.url.path);
      if (request.method == 'PATCH') {
        return http.Response(
          jsonEncode({'success': true, 'updatedCount': 1}),
          200,
        );
      }
      return http.Response(
        jsonEncode({
          'success': true,
          'notifications': [
            {
              'id': '41',
              'type': 'booking_request',
              'title': 'New booking request',
              'message': 'Mathematics booking request.',
              'related_entity_type': 'booking',
              'related_entity_id': '15',
              'related_tutor_id': 7,
              'is_read': false,
              'created_at': '2030-03-14T12:00:00.000Z',
            },
          ],
          'nextCursor': null,
        }),
        200,
      );
    });
    await tester.pumpWidget(
      MaterialApp(home: NotificationsScreen(service: service, unreadCount: 1)),
    );
    await tester.pumpAndSettle();

    expect(find.text('New booking request'), findsOneWidget);
    await tester.tap(find.text('Mark all read'));
    await tester.pumpAndSettle();

    expect(paths, ['/api/notifications', '/api/notifications/read-all']);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });

  testWidgets(
    'keeps realtime notifications received while the first page is loading',
    (tester) async {
      final page = Completer<NotificationPage>();
      final service = _RealtimeTestService(page.future);
      await tester.pumpWidget(
        MaterialApp(home: NotificationsScreen(service: service)),
      );
      await tester.pump();

      service.events.add(
        InAppNotification(
          id: '42',
          type: 'booking_request',
          title: 'Realtime booking request',
          message: 'A new booking request arrived.',
          relatedEntityType: 'booking',
          relatedEntityId: '16',
          isRead: false,
          createdAt: DateTime.utc(2030, 3, 14),
        ),
      );
      await tester.pump();
      page.complete(
        const NotificationPage(notifications: [], nextCursor: null),
      );
      await tester.pumpAndSettle();

      expect(find.text('Realtime booking request'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    },
  );
}

NotificationService _service(
  Future<http.Response> Function(http.Request) handler,
) => NotificationService(
  tokenProvider: () async => 'notification-screen-test-token',
  client: MockClient(handler),
);

class _RealtimeTestService extends NotificationService {
  _RealtimeTestService(this.page)
    : super(tokenProvider: () async => 'notification-screen-test-token');

  final Future<NotificationPage> page;
  final events = StreamController<InAppNotification>.broadcast();

  @override
  Stream<InAppNotification> get realtimeNotifications => events.stream;

  @override
  Future<NotificationPage> list({int limit = 20, String? before}) => page;

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}
