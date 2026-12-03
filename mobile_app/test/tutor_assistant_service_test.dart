import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/main.dart';

void main() {
  late AuthService previousAuth;

  setUp(() {
    previousAuth = Services.auth;
    Services.auth = RestAuthService()..token = 'assistant-test-token';
  });

  tearDown(() => Services.auth = previousAuth);

  test(
    'posts an authenticated message and parses database tutor cards',
    () async {
      late http.Request request;
      final service = RestChatService(
        client: MockClient((incoming) async {
          request = incoming;
          return http.Response(
            jsonEncode({
              'success': true,
              'answer': 'I found a tutor for your search.',
              'tutors': [
                {
                  'id': 42,
                  'name': 'Tutor from API',
                  'subject': 'Physics',
                  'class_level': 'HSC',
                  'location': 'Agrabad',
                  'monthly_fee': '4500.00',
                  'rating': '4.8',
                  'is_available': true,
                  'review_count': 3,
                },
              ],
              'search': {
                'filters': {'subject': 'Physics'},
                'pagination': {'page': 1, 'limit': 3, 'total': 1},
              },
            }),
            200,
          );
        }),
      );

      final reply = await service.reply('Find an HSC Physics tutor');

      expect(request.method, 'POST');
      expect(request.url.path, '/api/assistant/chat');
      expect(request.headers['authorization'], 'Bearer assistant-test-token');
      expect(jsonDecode(request.body), {
        'message': 'Find an HSC Physics tutor',
      });
      expect(reply.fromUser, false);
      expect(reply.text, 'I found a tutor for your search.');
      expect(reply.tutors.single.name, 'Tutor from API');
      expect(reply.tutors.single.monthlyFee, 4500);
    },
  );

  test('sends and displays Bangla assistant messages', () async {
    late String requestBody;
    final service = RestChatService(
      client: MockClient((request) async {
        requestBody = request.body;
        return http.Response(
          jsonEncode({
            'success': true,
            'answer': 'আপনার জন্য কিছু শিক্ষক খুঁজে দেখছি।',
            'tutors': <Object>[],
            'search': null,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final reply = await service.reply('গণিত শিক্ষক খুঁজছি');

    expect(
      (jsonDecode(requestBody) as Map<String, dynamic>)['message'],
      'গণিত শিক্ষক খুঁজছি',
    );
    expect(reply.text, 'আপনার জন্য কিছু শিক্ষক খুঁজে দেখছি।');
  });

  test(
    'rejects empty and overlong messages without making a request',
    () async {
      var requests = 0;
      final service = RestChatService(
        client: MockClient((_) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );

      await expectLater(service.reply('  '), throwsA(isA<ServiceException>()));
      await expectLater(
        service.reply(List.filled(1201, 'x').join()),
        throwsA(isA<ServiceException>()),
      );
      expect(requests, 0);
    },
  );

  test(
    'shows an explicit unavailable error when the backend reports Ollama down',
    () async {
      final service = RestChatService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'success': false,
              'code': 'ASSISTANT_UNAVAILABLE',
              'message': 'SmartTutor Assistant is temporarily unavailable. Please try again later.',
            }),
            503,
          ),
        ),
      );

      await expectLater(
        service.reply('Hello'),
        throwsA(
          isA<ServiceException>().having(
            (error) => error.message,
            'message',
            contains('temporarily unavailable'),
          ),
        ),
      );
    },
  );

  testWidgets(
    'shows an unavailable response in the chat when the service fails',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final previousChat = Services.chat;
      Services.chat = _UnavailableChatService();
      addTearDown(() => Services.chat = previousChat);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: const Scaffold(body: ChatbotScreen()),
        ),
      );
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'SmartTutor Assistant is temporarily unavailable. Please try again later.',
        ),
        findsOneWidget,
      );
    },
  );
}

class _UnavailableChatService implements ChatService {
  @override
  String get welcome => 'Welcome';

  @override
  Future<ChatMessage> reply(String text) async {
    throw const ServiceException(
      'SmartTutor Assistant is temporarily unavailable. Please try again later.',
    );
  }
}
