import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  test(
    'a stale tutor response cannot enter the currently displayed comments',
    () {
      final currentTutorComment = _comment('new-room', 'Current tutor comment');

      final merged = mergeTutorCommentsForTutor(
        requestedTutorId: 1,
        displayedTutorId: 2,
        current: [currentTutorComment],
        fetched: [_comment('old-room', 'Stale tutor comment')],
      );

      expect(merged, [currentTutorComment]);
    },
  );

  test('REST and realtime comments are deduplicated by comment ID', () {
    final realtimeComment = _comment('same-id', 'Realtime copy');
    final restComment = _comment('same-id', 'REST copy');

    final merged = mergeTutorCommentsForTutor(
      requestedTutorId: 5,
      displayedTutorId: 5,
      current: [realtimeComment],
      fetched: [restComment],
    );

    expect(merged, hasLength(1));
    expect(merged.single.text, 'REST copy');
  });
}

TutorComment _comment(String id, String text) => TutorComment(
  id: id,
  author: 'Test Student',
  text: text,
  createdAt: DateTime(2026, 11, 29),
);
