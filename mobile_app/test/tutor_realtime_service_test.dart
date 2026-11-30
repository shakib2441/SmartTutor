import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/config/api_config.dart';
import 'package:mobile_app/models/tutor_comment.dart';
import 'package:mobile_app/services/tutor_realtime_service.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

void main() {
  test('parses a comment:created payload and ignores its tutorId metadata', () {
    final comment = TutorRealtimeService.parseCommentEvent({
      'id': '42',
      'tutorId': 7,
      'author': 'A Tutor Student',
      'text': 'Clear explanations',
      'createdAt': '2026-11-29T12:30:00.000Z',
      'likes': 3,
      'dislikes': 1,
      'mine': 'like',
    });

    expect(comment, isNotNull);
    expect(comment!.id, '42');
    expect(comment.author, 'A Tutor Student');
    expect(comment.likes, 3);
    expect(comment.dislikes, 1);
    expect(comment.mine, Reaction.like);
    expect(comment.createdAt.toUtc(), DateTime.utc(2026, 11, 29, 12, 30));
  });

  test('rejects malformed event payloads', () {
    expect(TutorRealtimeService.parseCommentEvent(null), isNull);
    expect(TutorRealtimeService.parseCommentEvent('not an object'), isNull);
    expect(
      TutorRealtimeService.parseCommentEvent({'id': 'missing-date'}),
      isNull,
    );
  });

  test(
    'joins and leaves the tutor room with server acknowledgements',
    () async {
      final socket = _FakeSocket();
      final service = TutorRealtimeService(
        tokenProvider: () async => 'test-jwt',
        socketFactory: (url, options) {
          expect(
            url,
            Uri.parse(ApiConfig.baseUrl).replace(path: '').toString(),
          );
          expect(options['auth'], {'token': 'test-jwt'});
          expect(options['transports'], ['websocket', 'polling']);
          return socket;
        },
      );

      await service.joinTutor(7);
      expect(socket.acknowledgedEvents, ['tutor:join']);

      final receivedComment = service.comments.first;
      socket.trigger('comment:created', {
        'id': 'comment-7',
        'tutorId': 7,
        'author': 'Test Student',
        'text': 'Realtime comment',
        'createdAt': '2026-11-29T12:30:00.000Z',
      });
      expect((await receivedComment).id, 'comment-7');

      final reactionUpdates = <TutorReactionUpdate>[];
      final reactionSubscription = service.reactionUpdates.listen(
        reactionUpdates.add,
      );
      socket.trigger('comment:reaction_updated', {
        'commentId': 'comment-8',
        'tutorId': 8,
        'likes': 1,
        'dislikes': 0,
      });
      socket.trigger('comment:reaction_updated', {
        'commentId': 'comment-7',
        'tutorId': 7,
        'likes': 4,
        'dislikes': 2,
      });
      await Future<void>.delayed(Duration.zero);
      expect(reactionUpdates, [
        const TutorReactionUpdate(
          commentId: 'comment-7',
          tutorId: 7,
          likes: 4,
          dislikes: 2,
        ),
      ]);
      await reactionSubscription.cancel();

      await service.dispose();
      expect(socket.acknowledgedEvents, ['tutor:join', 'tutor:leave']);
      expect(socket.disposed, isTrue);
    },
  );
}

class _FakeSocket implements io.Socket {
  final Map<String, List<dynamic Function(dynamic)>> _listeners = {};
  final List<String> acknowledgedEvents = [];
  @override
  bool connected = false;
  bool disposed = false;

  @override
  Function() on(String event, dynamic Function(dynamic) handler) {
    _listeners.putIfAbsent(event, () => []).add(handler);
    return () => off(event, handler);
  }

  @override
  void off(String event, [dynamic Function(dynamic)? handler]) {
    if (handler == null) {
      _listeners.remove(event);
    } else {
      _listeners[event]?.remove(handler);
    }
  }

  @override
  void emitWithAck(
    String event,
    dynamic data, {
    Function? ack,
    bool binary = false,
  }) {
    acknowledgedEvents.add(event);
    ack?.call({'success': true});
  }

  @override
  io.Socket connect() {
    connected = true;
    for (final listener in _listeners['connect'] ?? const []) {
      listener(null);
    }
    return this;
  }

  @override
  io.Socket disconnect() {
    connected = false;
    return this;
  }

  void trigger(String event, dynamic data) {
    for (final listener in _listeners[event] ?? const []) {
      listener(data);
    }
  }

  @override
  void dispose() {
    connected = false;
    disposed = true;
    _listeners.clear();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
