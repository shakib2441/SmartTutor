import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/api_config.dart';
import '../models/tutor_comment.dart';

typedef TutorSocketFactory = io.Socket Function(
  String url,
  Map<String, dynamic> options,
);

class TutorRealtimeService {
  TutorRealtimeService({
    required this.tokenProvider,
    TutorSocketFactory? socketFactory,
  }) : _socketFactory = socketFactory ?? io.io;

  final Future<String?> Function() tokenProvider;
  final TutorSocketFactory _socketFactory;
  final StreamController<TutorComment> _comments =
      StreamController<TutorComment>.broadcast();
  io.Socket? _socket;
  int? _tutorId;
  int _joinGeneration = 0;
  bool _disposed = false;

  Stream<TutorComment> get comments => _comments.stream;

  static TutorComment? parseCommentEvent(Object? payload) {
    if (payload is! Map) return null;
    return TutorComment.tryParse(payload);
  }

  Future<void> joinTutor(int tutorId) async {
    if (_disposed || tutorId < 1) return;
    if (_tutorId == tutorId && _socket != null) return;
    await leaveTutor();
    final generation = ++_joinGeneration;
    final token = await tokenProvider();
    if (_disposed ||
        generation != _joinGeneration ||
        token == null ||
        token.isEmpty) {
      return;
    }

    final base = Uri.parse(ApiConfig.baseUrl);
    final url = base.replace(path: '', query: null, fragment: null).toString();
    final socket = _socketFactory(url, {
      'transports': ['websocket', 'polling'],
      'auth': {'token': token},
      'reconnection': false,
      'autoConnect': false,
    });
    _socket = socket;
    _tutorId = tutorId;
    socket.on('connect', (_) => socket.emit('tutor:join', tutorId));
    socket.on('comment:created', _handleComment);
    socket.on('connect_error', (error) {
      debugPrint('Tutor realtime connection failed: $error');
    });
    socket.on('disconnect', (reason) {
      debugPrint('Tutor realtime disconnected: $reason');
    });
    socket.connect();
  }

  void _handleComment(Object? payload) {
    if (_disposed || payload is! Map) return;
    final tutorId = int.tryParse(payload['tutorId']?.toString() ?? '');
    if (tutorId != _tutorId) return;
    final comment = parseCommentEvent(payload);
    if (comment != null && !_comments.isClosed) _comments.add(comment);
  }

  Future<void> leaveTutor() async {
    _joinGeneration++;
    final socket = _socket;
    final tutorId = _tutorId;
    _socket = null;
    _tutorId = null;
    if (socket == null) return;
    socket.off('comment:created');
    if (socket.connected && tutorId != null) {
      socket.emit('tutor:leave', tutorId);
    }
    socket.disconnect();
    socket.dispose();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await leaveTutor();
    await _comments.close();
  }
}
