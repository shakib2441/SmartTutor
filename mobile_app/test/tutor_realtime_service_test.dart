import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/models/tutor_comment.dart';
import 'package:mobile_app/services/tutor_realtime_service.dart';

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
}
