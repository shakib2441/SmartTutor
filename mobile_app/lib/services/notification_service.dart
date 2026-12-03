import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/api_config.dart';
import '../models/in_app_notification.dart';

typedef NotificationTokenProvider = Future<String?> Function();
typedef NotificationSocketFactory = io.Socket Function(
  String url,
  Map<String, dynamic> options,
);

class NotificationServiceException implements Exception {
  const NotificationServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}

class NotificationService {
  NotificationService({
    required this.tokenProvider,
    http.Client? client,
    NotificationSocketFactory? socketFactory,
  }) : _client = client ?? http.Client(),
       _socketFactory = socketFactory ?? io.io;

  final NotificationTokenProvider tokenProvider;
  final http.Client _client;
  final NotificationSocketFactory _socketFactory;
  final StreamController<InAppNotification> _realtime =
      StreamController<InAppNotification>.broadcast();
  io.Socket? _socket;
  bool _disposed = false;

  Stream<InAppNotification> get realtimeNotifications => _realtime.stream;

  Future<NotificationPage> list({int limit = 20, String? before}) async {
    if (limit < 1 || limit > 50) {
      throw const NotificationServiceException(
        'Choose a page size between 1 and 50.',
      );
    }
    final query = <String, String>{'limit': '$limit'};
    if (before != null) query['before'] = before;
    final response = await _request(
      'GET',
      ApiConfig.uri('/api/notifications', query),
    );
    try {
      return NotificationPage.fromJson(response);
    } on FormatException {
      throw const NotificationServiceException(
        'The server sent an invalid notification list.',
      );
    } on TypeError {
      throw const NotificationServiceException(
        'The server sent invalid notification data.',
      );
    }
  }

  Future<int> unreadCount() async {
    final response = await _request(
      'GET',
      ApiConfig.uri('/api/notifications/unread-count'),
    );
    final count = response['unreadCount'];
    if (response['success'] != true || count is! int || count < 0) {
      throw const NotificationServiceException(
        'The server sent an invalid unread count.',
      );
    }
    return count;
  }

  Future<void> markRead(String id) async {
    await _request(
      'PATCH',
      ApiConfig.uri('/api/notifications/$id/read'),
      body: const {},
    );
  }

  Future<int> markAllRead() async {
    final response = await _request(
      'PATCH',
      ApiConfig.uri('/api/notifications/read-all'),
      body: const {},
    );
    final updatedCount = response['updatedCount'];
    if (updatedCount is! int || updatedCount < 0) {
      throw const NotificationServiceException(
        'The server sent an invalid notification update count.',
      );
    }
    return updatedCount;
  }

  Future<void> connectRealtime() async {
    if (_disposed || _socket != null) return;
    final token = await tokenProvider();
    if (_disposed || token == null || token.isEmpty) return;

    final base = Uri.parse(ApiConfig.baseUrl);
    final url = base
        .replace(path: '', query: null, fragment: null, userInfo: '')
        .toString();
    final socket = _socketFactory(url, {
      'transports': ['websocket', 'polling'],
      'auth': {'token': token},
      'reconnection': true,
      'autoConnect': false,
    });
    _socket = socket;
    socket.on('notification:new', _handleRealtimeNotification);
    socket.on(
      'connect_error',
      (error) => debugPrint('Notification realtime connection failed: $error'),
    );
    socket.connect();
  }

  void _handleRealtimeNotification(Object? payload) {
    if (_disposed || payload is! Map) return;
    final notification = InAppNotification.tryParse(payload['notification']);
    if (notification != null && !_realtime.isClosed) {
      _realtime.add(notification);
    }
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
  }) async {
    final token = await tokenProvider();
    if (token == null || token.isEmpty) {
      throw const NotificationServiceException(
        'Your session has expired. Please log in again.',
      );
    }
    final headers = {
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
      if (body != null) 'Content-Type': 'application/json',
    };
    try {
      final response = switch (method) {
        'PATCH' =>
          await _client
              .patch(uri, headers: headers, body: jsonEncode(body))
              .timeout(ApiConfig.requestTimeout),
        _ =>
          await _client
              .get(uri, headers: headers)
              .timeout(ApiConfig.requestTimeout),
      };
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const NotificationServiceException(
          'The server sent an unexpected notification response.',
        );
      }
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          decoded['success'] != true) {
        final message = decoded['message'];
        throw NotificationServiceException(
          message is String
              ? message
              : 'Notification request failed (HTTP ${response.statusCode}).',
        );
      }
      return decoded;
    } on TimeoutException {
      throw const NotificationServiceException(
        'The server took too long to respond. Please try again.',
      );
    } on http.ClientException {
      throw NotificationServiceException(
        'Could not reach the server at ${ApiConfig.baseUrl}.',
      );
    } on FormatException {
      throw const NotificationServiceException(
        'The server sent an unreadable notification response.',
      );
    } on NotificationServiceException {
      rethrow;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _socket?.off('notification:new');
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
    await _realtime.close();
    _client.close();
  }
}
