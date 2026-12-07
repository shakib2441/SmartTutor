import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

const tutorFeatureOrder = <String>[
  'subject_match',
  'class_match',
  'location_match',
  'mode_match',
  'fee_fit',
  'rating_norm',
  'availability',
  'experience_norm',
  'review_count_norm',
];

abstract interface class TutorMlScorer {
  Future<List<double>> score(
    Map<String, dynamic> preferences,
    List<Map<String, dynamic>> tutors,
  );
}

class TutorFeatureEncoder {
  TutorFeatureEncoder._({
    required this.ratingMax,
    required this.experienceYearsMax,
    required this.reviewCountSaturation,
  });

  final double ratingMax;
  final double experienceYearsMax;
  final double reviewCountSaturation;

  factory TutorFeatureEncoder.fromMetadata(Map<String, dynamic> metadata) {
    if (metadata['version'] != 1 ||
        metadata['feature_order'] is! List ||
        !_sameList(
          (metadata['feature_order'] as List).cast<String>(),
          tutorFeatureOrder,
        )) {
      throw const FormatException('Unsupported tutor model metadata.');
    }
    final input = metadata['input_tensor'];
    final output = metadata['output_tensor'];
    if (input is! Map<String, dynamic> ||
        output is! Map<String, dynamic> ||
        input['dtype'] != 'float32' ||
        output['dtype'] != 'float32' ||
        !_sameList((input['shape_signature'] as List).cast<int>(), [
          -1,
          tutorFeatureOrder.length,
        ]) ||
        !_sameList((output['shape_signature'] as List).cast<int>(), [-1, 1])) {
      throw const FormatException('Unsupported tutor model tensor metadata.');
    }

    final normalization = metadata['normalization'];
    if (normalization is! Map<String, dynamic>) {
      throw const FormatException('Tutor model normalization is missing.');
    }
    final ratingMax = _finiteNumber(normalization['rating_max']);
    final experienceMax = _finiteNumber(normalization['experience_years_max']);
    final reviewSaturation = _finiteNumber(
      normalization['review_count_saturation'],
    );
    if (ratingMax == null ||
        ratingMax <= 0 ||
        experienceMax == null ||
        experienceMax <= 0 ||
        reviewSaturation == null ||
        reviewSaturation <= 0) {
      throw const FormatException('Invalid tutor model normalization.');
    }
    return TutorFeatureEncoder._(
      ratingMax: ratingMax,
      experienceYearsMax: experienceMax,
      reviewCountSaturation: reviewSaturation,
    );
  }

  List<double> encode(
    Map<String, dynamic> preferences,
    Map<String, dynamic> tutor,
  ) {
    final rating = _finiteNumber(tutor['rating']) ?? 0;
    final experience = _finiteNumber(tutor['experience_years']) ?? 0;
    final reviewCount = _finiteNumber(tutor['review_count']) ?? 0;
    final available = tutor['is_available'];
    final isAvailable = available is bool
        ? available
        : available is String &&
              const {
                'true',
                '1',
                'yes',
              }.contains(available.trim().toLowerCase());
    final classPreference = _text(
      preferences['classLevel'] ?? preferences['class_level'],
    );
    final tutorLevels = _text(tutor['class_level'])
        .split(',')
        .map(_text)
        .toSet();

    return [
      _match(preferences['subject'], tutor['subject']),
      classPreference.isNotEmpty && tutorLevels.contains(classPreference)
          ? 1
          : 0,
      _match(preferences['location'], tutor['location']),
      _modeMatch(preferences['mode'], tutor['teaching_mode'] ?? tutor['mode']),
      _feeFit(tutor['monthly_fee'], preferences),
      rating.clamp(0, ratingMax) / ratingMax,
      isAvailable ? 1 : 0,
      experience.clamp(0, experienceYearsMax) / experienceYearsMax,
      math
              .log(1 + math.max(reviewCount, 0))
              .clamp(0, math.log(1 + reviewCountSaturation)) /
          math.log(1 + reviewCountSaturation),
    ];
  }

  double _feeFit(dynamic fee, Map<String, dynamic> preferences) {
    final amount = _finiteNumber(fee);
    final lower = _finiteNumber(
      preferences['minFee'] ?? preferences['min_fee'],
    );
    final upper = _finiteNumber(
      preferences['maxFee'] ?? preferences['max_fee'],
    );
    if (amount == null) return 0.5;
    if (lower == null && upper == null) return 0.5;
    if (lower != null && amount < lower) {
      if (upper == null) return math.max(0, amount / math.max(lower, 1));
      return math.max(0, 1 - (lower - amount) / math.max(upper - lower, 1));
    }
    if (upper != null && amount > upper) {
      if (lower == null) return math.max(0, upper / math.max(amount, 1));
      return math.max(0, 1 - (amount - upper) / math.max(upper - lower, 1));
    }
    return 1;
  }
}

class TfliteTutorMlScorer implements TutorMlScorer {
  static const modelAsset = 'assets/ml/tutor_suitability.tflite';
  static const metadataAsset = 'assets/ml/preprocessing.json';

  Future<void>? _loading;
  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;
  TutorFeatureEncoder? _encoder;
  Future<void> _scoreQueue = Future<void>.value();

  @override
  Future<List<double>> score(
    Map<String, dynamic> preferences,
    List<Map<String, dynamic>> tutors,
  ) {
    if (tutors.isEmpty) return Future.value(const []);
    final previous = _scoreQueue;
    final completed = Completer<void>();
    _scoreQueue = completed.future;
    return _runQueued(previous, completed, preferences, tutors);
  }

  Future<List<double>> _runQueued(
    Future<void> previous,
    Completer<void> completed,
    Map<String, dynamic> preferences,
    List<Map<String, dynamic>> tutors,
  ) async {
    await previous;
    try {
      return await _score(preferences, tutors);
    } finally {
      completed.complete();
    }
  }

  Future<List<double>> _score(
    Map<String, dynamic> preferences,
    List<Map<String, dynamic>> tutors,
  ) async {
    final features = <List<double>>[];
    final encoder = await _loadEncoder();
    for (final tutor in tutors) {
      final vector = encoder.encode(preferences, tutor);
      if (vector.length != tutorFeatureOrder.length ||
          vector.any((value) => !value.isFinite || value < 0 || value > 1)) {
        throw const FormatException('Invalid tutor model input features.');
      }
      features.add(vector);
    }

    final isolate = _isolateInterpreter!;
    final scores = <double>[];
    for (final vector in features) {
      final output = <List<double>>[
        [0],
      ];
      await isolate.run([vector], output);
      final value = output.single.single;
      if (!value.isFinite || value < 0 || value > 1) {
        throw const FormatException('Invalid tutor model prediction.');
      }
      scores.add(value);
    }
    return scores;
  }

  Future<TutorFeatureEncoder> _loadEncoder() async {
    if (_encoder != null) return _encoder!;
    final loading = _loading ??= _initialize();
    try {
      await loading;
      return _encoder!;
    } catch (_) {
      if (identical(_loading, loading)) _loading = null;
      rethrow;
    }
  }

  Future<void> _initialize() async {
    Interpreter? interpreter;
    IsolateInterpreter? isolate;
    try {
      final metadataJson = await rootBundle.loadString(metadataAsset);
      final metadata = jsonDecode(metadataJson);
      if (metadata is! Map<String, dynamic>) {
        throw const FormatException('Invalid tutor model metadata.');
      }
      final encoder = TutorFeatureEncoder.fromMetadata(metadata);
      interpreter = await Interpreter.fromAsset(modelAsset);
      final input = interpreter.getInputTensor(0);
      final output = interpreter.getOutputTensor(0);
      if (input.type != TensorType.float32 ||
          input.shape.length != 2 ||
          input.shape[0] != 1 ||
          input.shape[1] != tutorFeatureOrder.length ||
          output.type != TensorType.float32 ||
          output.shape.length != 2 ||
          output.shape[0] != 1 ||
          output.shape[1] != 1) {
        throw StateError('Unexpected TFLite tutor model tensor specification.');
      }
      isolate = await IsolateInterpreter.create(address: interpreter.address);
      _interpreter = interpreter;
      _isolateInterpreter = isolate;
      _encoder = encoder;
    } catch (_) {
      await isolate?.close();
      interpreter?.close();
      rethrow;
    }
  }

  Future<void> close() async {
    await _scoreQueue;
    if (_loading != null) await _loading;
    await _isolateInterpreter?.close();
    _interpreter?.close();
    _isolateInterpreter = null;
    _interpreter = null;
    _encoder = null;
    _loading = null;
  }
}

double _match(dynamic preferred, dynamic offered) {
  final wanted = _text(preferred);
  final available = _text(offered);
  if (wanted.isEmpty || wanted == 'not specified' || available.isEmpty) {
    return 0;
  }
  if (wanted == available) return 1;
  return wanted.contains(available) || available.contains(wanted) ? 0.5 : 0;
}

double _modeMatch(dynamic preferred, dynamic offered) {
  final wanted = _text(preferred);
  final available = _text(offered);
  if (wanted.isEmpty || wanted == 'not specified' || available.isEmpty) {
    return 0;
  }
  if (wanted == 'both' || available == 'both') return 1;
  String canonical(String mode) => mode == 'home' ? 'offline' : mode;
  return canonical(wanted) == canonical(available) ? 1 : 0;
}

String _text(dynamic value) => value is String
    ? value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')
    : '';

double? _finiteNumber(dynamic value) {
  final number = value is num ? value.toDouble() : double.tryParse('$value');
  return number != null && number.isFinite ? number : null;
}

bool _sameList(List<dynamic> actual, List<dynamic> expected) {
  if (actual.length != expected.length) return false;
  for (var index = 0; index < actual.length; index++) {
    if (actual[index] != expected[index]) return false;
  }
  return true;
}
