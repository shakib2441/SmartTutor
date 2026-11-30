import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  test('parses a valid comment:reaction_updated payload', () {
    final update = TutorReactionUpdate.tryParse({
      'commentId': 'comment-8',
      'tutorId': 8,
      'likes': 12,
      'dislikes': 3,
    });

    expect(update, isNotNull);
    expect(update!.commentId, 'comment-8');
    expect(update.tutorId, 8);
    expect(update.likes, 12);
    expect(update.dislikes, 3);
  });

  test('rejects malformed reaction update payloads and counts', () {
    expect(TutorReactionUpdate.tryParse(null), isNull);
    expect(TutorReactionUpdate.tryParse({'commentId': 'c1'}), isNull);
    expect(
      TutorReactionUpdate.tryParse({
        'commentId': 'c1',
        'tutorId': 1,
        'likes': -1,
        'dislikes': 0,
      }),
      isNull,
    );
  });

  test('updates only the matching comment and preserves mine state', () {
    final matching = _comment('comment-1', mine: Reaction.like);
    final unrelated = _comment('comment-2', likes: 7, dislikes: 4);
    final original = [matching, unrelated];

    final updated = applyTutorReactionUpdate(
      displayedTutorId: 5,
      comments: original,
      update: const TutorReactionUpdate(
        commentId: 'comment-1',
        tutorId: 5,
        likes: 20,
        dislikes: 9,
      ),
    );

    expect(updated, hasLength(2));
    expect(updated![0].likes, 20);
    expect(updated[0].dislikes, 9);
    expect(updated[0].mine, Reaction.like);
    expect(identical(updated[1], unrelated), isTrue);
    expect(matching.likes, 2);
    expect(matching.dislikes, 1);
  });

  test('ignores updates for another tutor or an unknown comment', () {
    final comments = [_comment('comment-1')];

    expect(
      identical(
        applyTutorReactionUpdate(
          displayedTutorId: 6,
          comments: comments,
          update: const TutorReactionUpdate(
            commentId: 'comment-1',
            tutorId: 5,
            likes: 4,
            dislikes: 2,
          ),
        ),
        comments,
      ),
      isTrue,
    );
    expect(
      identical(
        applyTutorReactionUpdate(
          displayedTutorId: 5,
          comments: comments,
          update: const TutorReactionUpdate(
            commentId: 'missing',
            tutorId: 5,
            likes: 4,
            dislikes: 2,
          ),
        ),
        comments,
      ),
      isTrue,
    );
  });
}

TutorComment _comment(
  String id, {
  int likes = 2,
  int dislikes = 1,
  Reaction? mine,
}) => TutorComment(
  id: id,
  author: 'Comment Author',
  text: 'A tutor comment',
  createdAt: DateTime(2026, 11, 30),
  likes: likes,
  dislikes: dislikes,
  mine: mine,
);
