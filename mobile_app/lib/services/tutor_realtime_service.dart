import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../config/api_config.dart';
import '../models/tutor_comment.dart';

typedef TutorSocketFactory = io.Socket Function(
  String url,
  Map<String, dynamic> options,
);

const _logPrefix = '[SmartTutor Realtime]';

class TutorRealtimeService {
  TutorRealtimeService({
    required this.tokenProvider,
    TutorSocketFactory? socketFactory,
  }) : _socketFactory = socketFactory ?? io.io;

  final Future<String?> Function() tokenProvider;
  final TutorSocketFactory _socketFactory;
  final StreamController<TutorComment> _comments =
      StreamController<TutorComment>.broadcast();
  final StreamController<TutorReactionUpdate> _reactionUpdates =
      StreamController<TutorReactionUpdate>.broadcast();
  io.Socket? _socket;
  int? _tutorId;
  int _joinGeneration = 0;
  bool _disposed = false;

  Stream<TutorComment> get comments => _comments.stream;
  Stream<TutorReactionUpdate> get reactionUpdates => _reactionUpdates.stream;

  static TutorComment? parseCommentEvent(Object? payload) {
    if (payload is! Map) return null;
    return TutorComment.tryParse(payload);
  }

  Future<void> joinTutor(int tutorId) async {
    if (_disposed || tutorId < 1) {
      debugPrint(
        '$_logPrefix Skipping room join for invalid/disposed tutor $tutorId.',
      );
      return;
    }
    if (_tutorId == tutorId && _socket != null) return;
    await leaveTutor();
    final generation = ++_joinGeneration;
    String? token;
    try {
      token = await tokenProvider();
    } catch (error) {
      debugPrint(
        '$_logPrefix Authentication token lookup failed for tutor $tutorId '
        '(${error.runtimeType}).',
      );
      return;
    }
    if (_disposed ||
        generation != _joinGeneration ||
        token == null ||
        token.isEmpty) {
      if (!_disposed && generation == _joinGeneration) {
        debugPrint(
          '$_logPrefix Connection skipped for tutor $tutorId: no stored JWT is available.',
        );
      }
      return;
    }

    final base = Uri.parse(ApiConfig.baseUrl);
    final url = base
        .replace(path: '', query: null, fragment: null, userInfo: '')
        .toString();
    debugPrint(
      '$_logPrefix Connecting to $url for tutor $tutorId '
      '(transports: websocket, polling).',
    );
    final socket = _socketFactory(url, {
      'transports': ['websocket', 'polling'],
      'auth': {'token': token},
      'reconnection': false,
      'autoConnect': false,
    });
    _socket = socket;
    _tutorId = tutorId;
    socket.on('connect', (_) {
      debugPrint('$_logPrefix Connected for tutor $tutorId.');
      _joinRoom(socket, tutorId);
    });
    socket.on('comment:created', _handleComment);
    socket.on('comment:reaction_updated', _handleReactionUpdate);
    socket.on('connect_error', (error) {
      debugPrint('$_logPrefix Connection failed for tutor $tutorId: $error');
    });
    socket.on('disconnect', (reason) {
      debugPrint('$_logPrefix Disconnected for tutor $tutorId: $reason');
    });
    socket.connect();
  }

  void _handleReactionUpdate(Object? payload) {
    if (_disposed) return;
    final update = TutorReactionUpdate.tryParse(payload);
    if (update == null) {
      debugPrint(
        '$_logPrefix Ignored malformed comment:reaction_updated payload.',
      );
      return;
    }
    if (update.tutorId != _tutorId) {
      debugPrint(
        '$_logPrefix Ignored comment:reaction_updated for tutor '
        '${update.tutorId}; active tutor is $_tutorId.',
      );
      return;
    }
    debugPrint(
      '$_logPrefix Received comment:reaction_updated for tutor '
      '${update.tutorId} (comment ${update.commentId}, '
      'likes ${update.likes}, dislikes ${update.dislikes}).',
    );
    if (!_reactionUpdates.isClosed) _reactionUpdates.add(update);
  }

  void _joinRoom(io.Socket socket, int tutorId) {
    debugPrint('$_logPrefix Sending tutor:join for tutor $tutorId.');
    socket.emitWithAck(
      'tutor:join',
      tutorId,
      ack: (response) {
        if (_socket != socket || _tutorId != tutorId || _disposed) {
          debugPrint(
            '$_logPrefix Ignored stale tutor:join acknowledgement for tutor $tutorId.',
          );
          return;
        }
        if (response is Map && response['success'] == true) {
          debugPrint('$_logPrefix Joined room tutor:$tutorId.');
        } else {
          debugPrint(
            '$_logPrefix Failed to join room tutor:$tutorId: $response',
          );
        }
      },
    );
  }

  void _handleComment(Object? payload) {
    if (_disposed) return;
    if (payload is! Map) {
      debugPrint('$_logPrefix Ignored malformed comment:created payload.');
      return;
    }
    final tutorId = int.tryParse(payload['tutorId']?.toString() ?? '');
    if (tutorId != _tutorId) {
      debugPrint(
        '$_logPrefix Ignored comment:created for tutor $tutorId; '
        'active tutor is $_tutorId.',
      );
      return;
    }
    final comment = parseCommentEvent(payload);
    if (comment == null) {
      debugPrint('$_logPrefix Ignored malformed comment:created payload.');
      return;
    }
    debugPrint(
      '$_logPrefix Received comment:created for tutor $tutorId '
      '(comment ${comment.id}).',
    );
    if (!_comments.isClosed) _comments.add(comment);
  }

  Future<void> leaveTutor() async {
    _joinGeneration++;
    final socket = _socket;
    final tutorId = _tutorId;
    _socket = null;
    _tutorId = null;
    if (socket == null) return;
    socket.off('comment:created');
    socket.off('comment:reaction_updated');
    if (socket.connected && tutorId != null) {
      debugPrint('$_logPrefix Sending tutor:leave for tutor $tutorId.');
      final acknowledged = Completer<void>();
      socket.emitWithAck(
        'tutor:leave',
        tutorId,
        ack: (response) {
          if (response is Map && response['success'] == true) {
            debugPrint('$_logPrefix Left room tutor:$tutorId.');
          } else {
            debugPrint(
              '$_logPrefix Failed to leave room tutor:$tutorId: $response',
            );
          }
          if (!acknowledged.isCompleted) acknowledged.complete();
        },
      );
      try {
        await acknowledged.future.timeout(const Duration(seconds: 2));
      } on TimeoutException {
        debugPrint(
          '$_logPrefix Timed out waiting for tutor:leave acknowledgement '
          'for tutor $tutorId.',
        );
      }
    }
    socket.disconnect();
    socket.dispose();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await leaveTutor();
    await _comments.close();
    await _reactionUpdates.close();
  }
}

/// Authenticated user-scoped booking notifications. The server adds the socket
/// to its own private user room from the JWT; no client-supplied room ID exists.
class BookingRealtimeService {
  BookingRealtimeService({required this.tokenProvider, TutorSocketFactory? socketFactory})
    : _socketFactory = socketFactory ?? io.io;

  final Future<String?> Function() tokenProvider;
  final TutorSocketFactory _socketFactory;
  final StreamController<void> _updates = StreamController<void>.broadcast();
  io.Socket? _socket;
  bool _disposed = false;

  Stream<void> get updates => _updates.stream;

  Future<void> connect() async {
    if (_disposed || _socket != null) return;
    final token = await tokenProvider();
    if (_disposed || token == null || token.isEmpty) return;
    final base = Uri.parse(ApiConfig.baseUrl);
    final url = base.replace(path: '', query: null, fragment: null, userInfo: '').toString();
    final socket = _socketFactory(url, {
      'transports': ['websocket', 'polling'],
      'auth': {'token': token},
      'reconnection': true,
      'autoConnect': false,
    });
    _socket = socket;
    socket.on('booking:new', _handleUpdate);
    socket.on('booking:responded', _handleUpdate);
    socket.on('connect_error', (error) => debugPrint('Booking notifications unavailable: $error'));
    socket.connect();
  }

  void _handleUpdate(Object? payload) {
    if (_disposed || payload is! Map || int.tryParse(payload['bookingId']?.toString() ?? '') == null) return;
    if (!_updates.isClosed) _updates.add(null);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _socket?.off('booking:new');
    _socket?.off('booking:responded');
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
    await _updates.close();
  }
}
