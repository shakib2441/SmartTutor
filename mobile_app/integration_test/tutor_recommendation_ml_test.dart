import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mobile_app/tutor_recommendation_ml.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('loads the asset model and performs local inference', (
    tester,
  ) async {
    final scorer = TfliteTutorMlScorer();
    try {
      final scores = await scorer.score(
        {
          'subject': 'Physics',
          'classLevel': 'Class 10',
          'location': 'Khulshi',
          'mode': 'online',
          'minFee': 2500,
          'maxFee': 5000,
        },
        [
          {
            'subject': 'Physics',
            'class_level': 'Class 9, Class 10',
            'location': 'Khulshi',
            'monthly_fee': 4000,
            'teaching_mode': 'online',
            'rating': 4.5,
            'is_available': true,
            'experience_years': 10,
            'review_count': 50,
          },
        ],
      );
      expect(scores, hasLength(1));
      expect(scores.single, inInclusiveRange(0, 1));
    } finally {
      await scorer.close();
    }
  });
}
