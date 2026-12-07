import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';
import 'package:mobile_app/widgets/animated_button_interaction.dart';

void main() {
  testWidgets('press scales down and smoothly returns on release', (
    tester,
  ) async {
    var pressCount = 0;
    await tester.pumpWidget(
      _testApp(
        AnimatedButtonInteraction(
          child: FilledButton(
            key: const ValueKey<String>('primary-action'),
            onPressed: () => pressCount++,
            child: const Text('Continue'),
          ),
        ),
      ),
    );

    final button = find.byKey(const ValueKey<String>('primary-action'));
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final pressedScale = _scale(tester);
    expect(pressedScale, lessThan(1));

    await gesture.up();
    await tester.pump();
    expect(pressCount, 1);
    await tester.pump(const Duration(milliseconds: 60));
    final returningScale = _scale(tester);
    expect(returningScale, greaterThan(pressedScale));
    expect(returningScale, lessThan(1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_scale(tester), closeTo(1, 0.001));
  });

  testWidgets('reduced motion disables scaling but preserves button action', (
    tester,
  ) async {
    var pressCount = 0;
    await tester.pumpWidget(
      _testApp(
        AnimatedButtonInteraction(
          child: FilledButton(
            onPressed: () => pressCount++,
            child: const Text('Continue'),
          ),
        ),
        disableAnimations: true,
      ),
    );

    final button = find.byType(FilledButton);
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    expect(_scale(tester), 1);

    await gesture.up();
    await tester.pump();
    expect(pressCount, 1);
    expect(_scale(tester), 1);
  });

  testWidgets('like reaction callback is preserved', (tester) async {
    final reactions = <Reaction>[];
    await tester.pumpWidget(
      _testApp(
        CommentTile(
          comment: TutorComment(
            id: 'comment-1',
            author: 'Tutor',
            text: 'Helpful explanation',
            createdAt: DateTime(2026),
            likes: 2,
            dislikes: 1,
          ),
          onReact: reactions.add,
        ),
      ),
    );

    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();

    expect(reactions, [Reaction.like]);
  });
}

Widget _testApp(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

double _scale(WidgetTester tester) => tester
    .widget<ScaleTransition>(
      find.descendant(
        of: find.byType(AnimatedButtonInteraction),
        matching: find.byType(ScaleTransition),
      ),
    )
    .scale
    .value;
