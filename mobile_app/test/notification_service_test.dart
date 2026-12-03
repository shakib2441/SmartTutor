import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/models/in_app_notification.dart';
import 'package:mobile_app/services/notification_service.dart';

void main() {
  test(
    'loads authenticated notification pages and parses the cursor',
    () async {
      late http.Request request;
      final service = NotificationService(
        tokenProvider: () async => 'notification-test-token',
        client: MockClient((incoming) async {
          request = incoming;
          return http.Response(
            jsonEncode({
              'success': true,
              'notifications': [_notificationJson()],
              'nextCursor': '40',
            }),
            200,
          );
        }),
      );

      final page = await service.list(limit: 10, before: '50');
      expect(request.method, 'GET');
      expect(request.url.path, '/api/notifications');
      expect(request.url.queryParameters, {'limit': '10', 'before': '50'});
      expect(
        request.headers['authorization'],
        'Bearer notification-test-token',
      );
      expect(page.notifications.single.id, '41');
      expect(page.nextCursor, '40');
      await service.dispose();
    },
  );

  test('gets unread count and marks one or all notifications read', () async {
    final requests = <http.Request>[];
    final service = NotificationService(
      tokenProvider: () async => 'notification-test-token',
      client: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/unread-count')) {
          return http.Response(
            jsonEncode({'success': true, 'unreadCount': 3}),
            200,
          );
        }
        if (request.url.path.endsWith('/read-all')) {
          return http.Response(
            jsonEncode({'success': true, 'updatedCount': 3}),
            200,
          );
        }
        return http.Response(jsonEncode({'success': true}), 200);
      }),
    );

    expect(await service.unreadCount(), 3);
    await service.markRead('41');
    expect(await service.markAllRead(), 3);
    expect(requests.map((request) => request.method), [
      'GET',
      'PATCH',
      'PATCH',
    ]);
    expect(requests[1].url.path, '/api/notifications/41/read');
    expect(requests[2].url.path, '/api/notifications/read-all');
    await service.dispose();
  });

  test('rejects invalid page sizes before making a request', () async {
    final service = NotificationService(
      tokenProvider: () async => 'notification-test-token',
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await expectLater(
      service.list(limit: 0),
      throwsA(isA<NotificationServiceException>()),
    );
    await service.dispose();
  });

  test(
    'parses realtime notification payloads without accepting malformed data',
    () {
      expect(InAppNotification.tryParse(_notificationJson())?.id, '41');
      expect(InAppNotification.tryParse({'id': 'bad'}), isNull);
    },
  );
}

Map<String, dynamic> _notificationJson() => {
  'id': '41',
  'type': 'booking_request',
  'title': 'New booking request',
  'message': 'Mathematics booking request for 2030-03-14.',
  'related_entity_type': 'booking',
  'related_entity_id': '15',
  'related_tutor_id': 7,
  'is_read': false,
  'created_at': '2030-03-14T12:00:00.000Z',
};
