import 'package:flutter_test/flutter_test.dart';

import 'package:mobile_app/main.dart';

void main() {
  for (final classLevel in classLevels) {
    test('mock search returns tutors for $classLevel', () async {
      final result = await MockTutorService().search(
        TutorQuery(classLevel: classLevel, pageSize: mockTutors.length),
      );

      expect(result.total, greaterThan(0));
      expect(result.items, isNotEmpty);
      expect(
        result.items.every((tutor) => tutor.classLevel == classLevel),
        isTrue,
      );
    });
  }
}
