import csv
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np

from train_tutor_recommender import (
    FEATURE_ORDER,
    _metadata,
    _read_interactions,
    _tflite_predict,
    generate_dataset,
    train_and_export,
)


class TutorRecommenderPipelineTest(unittest.TestCase):
    def test_seeded_dataset_has_100_synthetic_tutors_and_grouped_split(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            first = generate_dataset(root / "first", student_count=10, seed=17)
            second = generate_dataset(root / "second", student_count=10, seed=17)

            first_tutors = (root / "first" / "synthetic_tutors.csv").read_bytes()
            second_tutors = (root / "second" / "synthetic_tutors.csv").read_bytes()
            self.assertEqual(first_tutors, second_tutors)
            with (root / "first" / "synthetic_tutors.csv").open(
                newline="", encoding="utf-8"
            ) as source:
                tutors = list(csv.DictReader(source))
            self.assertEqual(len(tutors), 100)
            self.assertTrue(all(tutor["is_synthetic"] == "True" for tutor in tutors))

            manifest = json.loads(
                (root / "first" / "split_manifest.json").read_text(encoding="utf-8")
            )
            self.assertEqual(first, second)
            self.assertFalse(
                set(manifest["train_student_ids"])
                & set(manifest["test_student_ids"])
            )
            train_rows = _read_interactions(root / "first" / "train_interactions.csv")
            test_rows = _read_interactions(root / "first" / "test_interactions.csv")
            train_students = {row["student_id"] for row in train_rows}
            test_students = {row["student_id"] for row in test_rows}
            self.assertEqual(train_students, set(manifest["train_student_ids"]))
            self.assertEqual(test_students, set(manifest["test_student_ids"]))
            self.assertFalse(train_students & test_students)
            self.assertEqual(len(train_rows), 8 * 100)
            self.assertEqual(len(test_rows), 2 * 100)

    def test_preprocessing_matches_metadata_golden_vector(self):
        example = _metadata()["golden_example"]
        self.assertEqual(
            example["expected_features"],
            [1.0, 1.0, 1.0, 1.0, 1.0, 0.9, 1.0, 1.0 / 3.0, 1.0],
        )
        self.assertEqual(len(example["expected_features"]), len(FEATURE_ORDER))

    def test_invalid_and_empty_tflite_batches_are_handled(self):
        with self.assertRaises(ValueError):
            _tflite_predict(Path("missing.tflite"), np.zeros((1, 3), np.float32))
        predictions, tensor_info = _tflite_predict(
            Path("missing.tflite"), np.zeros((0, len(FEATURE_ORDER)), np.float32)
        )
        self.assertEqual(predictions.size, 0)
        self.assertEqual(tensor_info, {})

    def test_training_exports_and_executes_a_float32_tflite_model(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            data_dir = root / "data"
            artifact_dir = root / "artifacts"
            asset_dir = root / "assets"
            generate_dataset(data_dir, student_count=20, seed=19)
            result = train_and_export(
                data_dir, artifact_dir, asset_dir, epochs=2, seed=19
            )

            model_path = asset_dir / "tutor_suitability.tflite"
            self.assertGreater(model_path.stat().st_size, 100)
            self.assertEqual(result["tflite"]["input_dtype"], "float32")
            self.assertEqual(result["tflite"]["output_dtype"], "float32")
            self.assertEqual(result["tflite"]["input_shape"], [400, 9])
            self.assertEqual(result["tflite"]["output_shape"], [400, 1])
            self.assertEqual(result["test_interactions"], 400)
            self.assertTrue(0.0 <= result["metrics"]["roc_auc"] <= 1.0)
            self.assertTrue(0.0 <= result["metrics"]["ndcg_at_5"] <= 1.0)
            self.assertTrue((artifact_dir / "tutor_suitability.keras").is_file())
            self.assertTrue((artifact_dir / "evaluation.json").is_file())
            self.assertTrue((asset_dir / "preprocessing.json").is_file())

            rows = _read_interactions(data_dir / "test_interactions.csv")
            sample = np.asarray(
                [[float(row[name]) for name in FEATURE_ORDER] for row in rows[:1]],
                dtype=np.float32,
            )
            predictions, _ = _tflite_predict(model_path, sample)
            self.assertEqual(predictions.shape, (1,))
            self.assertTrue(np.isfinite(predictions).all())
            self.assertTrue(((predictions >= 0.0) & (predictions <= 1.0)).all())


if __name__ == "__main__":
    unittest.main()
