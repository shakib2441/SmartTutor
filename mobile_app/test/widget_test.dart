import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/main.dart';

void main() {
  testWidgets('SmartTutor starts on its branded splash screen', (tester) async {
    await tester.pumpWidget(const SmartTutorApp());

    expect(find.text('SmartTutor'), findsOneWidget);
    expect(find.text('Find the right tutor in Chattogram'), findsOneWidget);

    // Dispose before the splash timer attempts authentication and navigation.
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
