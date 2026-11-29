import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  testWidgets('Like updates its count and selected state', (tester) async {
    final service = _ControlledTutorService();
    await _pumpHarness(tester, service);

    await _tapReaction(tester, 'Like', 2);
    service.completeReaction(
      _comment(likes: 3, dislikes: 1, mine: Reaction.like),
    );
    await tester.pump();

    _expectReaction(tester, 'Like', 3, selected: true);
    _expectReaction(tester, 'Dislike', 1, selected: false);
  });

  testWidgets('Dislike updates its count and selected state', (tester) async {
    final service = _ControlledTutorService();
    await _pumpHarness(tester, service);

    await _tapReaction(tester, 'Dislike', 1);
    service.completeReaction(
      _comment(likes: 2, dislikes: 2, mine: Reaction.dislike),
    );
    await tester.pump();

    _expectReaction(tester, 'Like', 2, selected: false);
    _expectReaction(tester, 'Dislike', 2, selected: true);
  });

  testWidgets('toggling off a reaction clears its selected state', (
    tester,
  ) async {
    final service = _ControlledTutorService(
      initialComment: _comment(likes: 3, dislikes: 1, mine: Reaction.like),
    );
    await _pumpHarness(tester, service);

    await _tapReaction(tester, 'Like', 3);
    service.completeReaction(_comment(likes: 2, dislikes: 1));
    await tester.pump();

    _expectReaction(tester, 'Like', 2, selected: false);
    _expectReaction(tester, 'Dislike', 1, selected: false);
  });

  testWidgets('rapid taps do not send concurrent requests for one comment', (
    tester,
  ) async {
    final service = _ControlledTutorService();
    await _pumpHarness(tester, service);

    await _tapReaction(tester, 'Like', 2);
    await _tapReaction(tester, 'Like', 2);
    expect(service.reactionRequests, 1);

    service.completeReaction(
      _comment(likes: 3, dislikes: 1, mine: Reaction.like),
    );
    await tester.pump();

    _expectReaction(tester, 'Like', 3, selected: true);
  });

  testWidgets(
    'pending reactions on different comments do not block each other',
    (tester) async {
      final service = _ControlledTutorService();
      await _pumpHarness(
        tester,
        service,
        initialComments: [
          _comment(id: 'comment-1'),
          _comment(id: 'comment-2', likes: 5, dislikes: 4),
        ],
      );

      await _tapReaction(tester, 'Like', 2);
      await _tapReaction(tester, 'Dislike', 4);
      expect(service.reactionRequests, 2);

      service.completeReactionAt(
        0,
        _comment(id: 'comment-1', likes: 3, dislikes: 1, mine: Reaction.like),
      );
      service.completeReactionAt(
        1,
        _comment(
          id: 'comment-2',
          likes: 5,
          dislikes: 5,
          mine: Reaction.dislike,
        ),
      );
      await tester.pump();

      _expectReaction(tester, 'Like', 3, selected: true);
      _expectReaction(tester, 'Dislike', 5, selected: true);
    },
  );

  testWidgets('a reaction failure preserves the previous comment state', (
    tester,
  ) async {
    final service = _ControlledTutorService();
    await _pumpHarness(tester, service);

    await _tapReaction(tester, 'Like', 2);
    service.failReaction(const ServiceException('Reaction failed'));
    await tester.pump();

    _expectReaction(tester, 'Like', 2, selected: false);
    _expectReaction(tester, 'Dislike', 1, selected: false);
    expect(find.text('Reaction failed'), findsOneWidget);
  });
}

Future<void> _pumpHarness(
  WidgetTester tester,
  _ControlledTutorService service, {
  List<TutorComment>? initialComments,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: _ReactionHarness(
          service: service,
          initialComments: initialComments ?? [service.initialComment],
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tapReaction(WidgetTester tester, String label, int count) async {
  await tester.tap(_reactionFinder(label, count));
  await tester.pump();
}

Finder _reactionFinder(String label, int count) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics && widget.properties.label == '$label, $count',
);

void _expectReaction(
  WidgetTester tester,
  String label,
  int count, {
  required bool selected,
}) {
  final reaction = tester.widget<Semantics>(_reactionFinder(label, count));
  expect(reaction.properties.selected, selected);
}

TutorComment _comment({
  String id = 'comment-1',
  int likes = 2,
  int dislikes = 1,
  Reaction? mine,
}) => TutorComment(
  id: id,
  author: 'Test Author',
  text: 'A helpful comment',
  createdAt: DateTime(2026, 1, 1),
  likes: likes,
  dislikes: dislikes,
  mine: mine,
);

class _ReactionHarness extends StatefulWidget {
  const _ReactionHarness({
    required this.service,
    required this.initialComments,
  });

  final TutorService service;
  final List<TutorComment> initialComments;

  @override
  State<_ReactionHarness> createState() => _ReactionHarnessState();
}

class _ReactionHarnessState extends State<_ReactionHarness> {
  late List<TutorComment> _comments = List.of(widget.initialComments);
  final _handler = TutorCommentReactionHandler();

  Future<void> _react(TutorComment comment, Reaction reaction) async {
    try {
      await _handler.react(
        service: widget.service,
        tutorId: 1,
        comment: comment,
        reaction: reaction,
        getComments: () => _comments,
        isMounted: () => mounted,
        onUpdated: (comments) => setState(() => _comments = comments),
      );
    } on ServiceException catch (e) {
      if (!mounted) return;
      showError(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    children: [
      for (final comment in _comments)
        CommentTile(
          comment: comment,
          onReact: (reaction) => _react(comment, reaction),
        ),
    ],
  );
}

class _ControlledTutorService extends MockTutorService {
  _ControlledTutorService({TutorComment? initialComment})
    : initialComment = initialComment ?? _comment();

  final TutorComment initialComment;
  final List<Completer<TutorComment>> _reactionResults = [];
  int reactionRequests = 0;

  @override
  Future<TutorComment> react(int tutorId, String commentId, Reaction reaction) {
    reactionRequests++;
    final result = Completer<TutorComment>();
    _reactionResults.add(result);
    return result.future;
  }

  void completeReaction(TutorComment comment) {
    _reactionResults.last.complete(comment);
  }

  void completeReactionAt(int index, TutorComment comment) {
    _reactionResults[index].complete(comment);
  }

  void failReaction(Object error) {
    _reactionResults.last.completeError(error);
  }
}
