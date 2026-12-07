import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/tutor_recommendation_ml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'asset preprocessing matches its Python golden feature vector',
    () async {
      final metadata = jsonDecode(
        await rootBundle.loadString(TfliteTutorMlScorer.metadataAsset),
      ) as Map<String, dynamic>;
      final encoder = TutorFeatureEncoder.fromMetadata(metadata);
      final example = metadata['golden_example'] as Map<String, dynamic>;
      final features = encoder.encode(
        example['preferences'] as Map<String, dynamic>,
        example['tutor'] as Map<String, dynamic>,
      );

      expect(
        features,
        (example['expected_features'] as List)
            .cast<num>()
            .map((v) => v.toDouble())
            .toList(),
      );
      expect(features.length, tutorFeatureOrder.length);
    },
  );

  test('rejects unsupported preprocessing and tensor metadata', () {
    expect(
      () => TutorFeatureEncoder.fromMetadata({'version': 1}),
      throwsFormatException,
    );
  });

  test(
    'returns an empty result without loading the model for no tutors',
    () async {
      expect(await TfliteTutorMlScorer().score({}, []), isEmpty);
    },
  );

  test('encodes malformed tutor values as finite safe defaults', () {
    final encoder = TutorFeatureEncoder.fromMetadata({
      'version': 1,
      'feature_order': tutorFeatureOrder,
      'input_tensor': {
        'shape_signature': [-1, tutorFeatureOrder.length],
        'dtype': 'float32',
      },
      'output_tensor': {
        'shape_signature': [-1, 1],
        'dtype': 'float32',
      },
      'normalization': {
        'rating_max': 5,
        'experience_years_max': 30,
        'review_count_saturation': 50,
      },
    });

    final features = encoder.encode({}, {
      'monthly_fee': 'not-a-number',
      'rating': double.nan,
      'experience_years': 'unknown',
      'review_count': -1,
      'is_available': 'unknown',
    });

    expect(features, [0, 0, 0, 0, 0.5, 0, 0, 0, 0]);
    expect(features.every((value) => value.isFinite), isTrue);
  });
}
