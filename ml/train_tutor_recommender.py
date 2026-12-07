#!/usr/bin/env python
"""Generate synthetic tutor interactions and export a small TFLite ranker."""

from __future__ import annotations

import argparse
import csv
import json
import math
import random
from collections import defaultdict
from pathlib import Path
from typing import Any

import numpy as np
import tensorflow as tf

SEED = 39021
FEATURE_ORDER = (
    "subject_match",
    "class_match",
    "location_match",
    "mode_match",
    "fee_fit",
    "rating_norm",
    "availability",
    "experience_norm",
    "review_count_norm",
)
NORMALIZATION = {
    "rating_max": 5.0,
    "experience_years_max": 30.0,
    "review_count_saturation": 50.0,
}
AREAS = (
    "Agrabad",
    "GEC Circle",
    "Khulshi",
    "Nasirabad",
    "Panchlaish",
    "Halishahar",
    "Chandgaon",
    "Muradpur",
    "Oxygen",
    "Patenga",
)
SUBJECTS = (
    "Mathematics",
    "Physics",
    "Chemistry",
    "Biology",
    "English",
    "Bangla",
    "ICT",
    "Higher Math",
    "General Science",
    "Accounting",
    "Economics",
    "History",
)
CLASS_LEVELS = tuple(f"Class {level}" for level in range(6, 11)) + ("SSC", "HSC")
TEACHING_MODES = ("online", "offline", "both")
FIRST_NAMES = (
    "Afsana",
    "Ahsan",
    "Anika",
    "Arif",
    "Farhana",
    "Fahim",
    "Hasan",
    "Jannat",
    "Mahmud",
    "Nusrat",
    "Raihan",
    "Sadia",
    "Sakib",
    "Samira",
    "Tanvir",
    "Tasnim",
    "Tawhid",
    "Zarin",
)
LAST_NAMES = (
    "Akter",
    "Alam",
    "Chowdhury",
    "Hossain",
    "Islam",
    "Khan",
    "Mahmud",
    "Rahman",
    "Siddique",
    "Uddin",
)
TUTOR_COLUMNS = (
    "tutor_id",
    "name",
    "subject",
    "class_level",
    "location",
    "monthly_fee",
    "teaching_mode",
    "rating",
    "is_available",
    "experience_years",
    "review_count",
    "is_synthetic",
)
STUDENT_COLUMNS = (
    "student_id",
    "subject",
    "class_level",
    "location",
    "mode",
    "min_fee",
    "max_fee",
)


def _text(value: Any) -> str:
    return " ".join(str(value or "").strip().lower().split())


def _number(value: Any) -> float | None:
    if value is None or value == "":
        return None
    try:
        result = float(value)
    except (TypeError, ValueError):
        return None
    return result if math.isfinite(result) else None


def _match(preferred: Any, offered: Any) -> float:
    wanted, available = _text(preferred), _text(offered)
    if not wanted or wanted == "not specified" or not available:
        return 0.0
    if wanted == available:
        return 1.0
    return 0.5 if wanted in available or available in wanted else 0.0


def _mode_match(preferred: Any, offered: Any) -> float:
    wanted, available = _text(preferred), _text(offered)
    if not wanted or wanted == "not specified" or not available:
        return 0.0
    if wanted == "both" or available == "both":
        return 1.0
    canonical = {"home": "offline"}
    return float(canonical.get(wanted, wanted) == canonical.get(available, available))


def _fee_fit(fee: Any, preferences: dict[str, Any]) -> float:
    amount = _number(fee)
    lower = _number(preferences.get("minFee", preferences.get("min_fee")))
    upper = _number(preferences.get("maxFee", preferences.get("max_fee")))
    if amount is None:
        return 0.5
    if lower is None and upper is None:
        return 0.5
    if lower is not None and amount < lower:
        return max(0.0, amount / max(lower, 1.0)) if upper is None else max(
            0.0, 1.0 - (lower - amount) / max(upper - lower, 1.0)
        )
    if upper is not None and amount > upper:
        return max(0.0, upper / max(amount, 1.0)) if lower is None else max(
            0.0, 1.0 - (amount - upper) / max(upper - lower, 1.0)
        )
    return 1.0


def feature_vector(
    preferences: dict[str, Any], tutor: dict[str, Any]
) -> list[float]:
    rating = _number(tutor.get("rating")) or 0.0
    experience = _number(tutor.get("experience_years")) or 0.0
    review_count = _number(tutor.get("review_count")) or 0.0
    available = tutor.get("is_available", False)
    if isinstance(available, str):
        available = available.strip().lower() in {"true", "1", "yes"}
    review_saturation = NORMALIZATION["review_count_saturation"]
    experience_max = NORMALIZATION["experience_years_max"]
    rating_max = NORMALIZATION["rating_max"]
    return [
        _match(preferences.get("subject"), tutor.get("subject")),
        float(
            _text(preferences.get("classLevel", preferences.get("class_level")))
            in {
                _text(level)
                for level in str(tutor.get("class_level") or "").split(",")
            }
        ),
        _match(
            preferences.get("location"),
            tutor.get("location"),
        ),
        _mode_match(
            preferences.get("mode"),
            tutor.get("teaching_mode", tutor.get("mode")),
        ),
        _fee_fit(tutor.get("monthly_fee"), preferences),
        min(max(rating, 0.0), rating_max) / rating_max,
        float(bool(available)),
        min(max(experience, 0.0), experience_max) / experience_max,
        min(max(math.log1p(max(review_count, 0.0)), 0.0), math.log1p(review_saturation))
        / math.log1p(review_saturation),
    ]


def _generate_tutors(rng: random.Random) -> list[dict[str, Any]]:
    tutors = []
    for index in range(100):
        experience = rng.randint(0, 28)
        subjects = rng.sample(SUBJECTS, k=1 if rng.random() < 0.7 else 2)
        levels = sorted(
            rng.sample(CLASS_LEVELS, k=rng.randint(2, 5)),
            key=CLASS_LEVELS.index,
        )
        rating = round(min(4.95, 3.35 + rng.random() * 0.9 + experience / 110), 2)
        fee = int(round((2800 + experience * 150 + rng.randint(0, 3800)) / 250) * 250)
        tutors.append(
            {
                "tutor_id": f"SYN-TUT-{index + 1:03d}",
                "name": f"{rng.choice(FIRST_NAMES)} {rng.choice(LAST_NAMES)}",
                "subject": ", ".join(subjects),
                "class_level": ", ".join(levels),
                "location": rng.choice(AREAS),
                "monthly_fee": fee,
                "teaching_mode": rng.choice(TEACHING_MODES),
                "rating": rating,
                "is_available": rng.random() < 0.86,
                "experience_years": experience,
                "review_count": rng.randint(0, 120),
                "is_synthetic": True,
            }
        )
    return tutors


def _generate_students(rng: random.Random, count: int) -> list[dict[str, Any]]:
    students = []
    for index in range(count):
        floor = rng.choice((0, 2000, 3000, 4000, 5000))
        ceiling = rng.randint(max(floor + 1500, 4000), 18000)
        students.append(
            {
                "student_id": f"SYN-STU-{index + 1:04d}",
                "subject": rng.choice(SUBJECTS),
                "class_level": rng.choice(CLASS_LEVELS),
                "location": rng.choice(AREAS),
                "mode": rng.choice(("online", "offline", "home", "both")),
                "min_fee": floor,
                "max_fee": ceiling,
            }
        )
    return students


def _suitability_label(rng: random.Random, features: list[float]) -> int:
    weights = (2.4, 1.1, 0.8, 0.9, 1.0, 0.7, 1.1, 0.4, 0.3)
    logit = -4.5 + sum(weight * value for weight, value in zip(weights, features))
    logit += rng.gauss(0.0, 0.55)
    probability = 1.0 / (1.0 + math.exp(-logit))
    return int(rng.random() < probability)


def _write_csv(path: Path, rows: list[dict[str, Any]], columns: tuple[str, ...]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as output:
        writer = csv.DictWriter(output, fieldnames=columns)
        writer.writeheader()
        writer.writerows(rows)


def generate_dataset(
    data_dir: Path, *, student_count: int = 300, seed: int = SEED
) -> dict[str, Any]:
    if student_count < 5:
        raise ValueError("student_count must be at least 5 for a grouped split.")
    rng = random.Random(seed)
    tutors = _generate_tutors(rng)
    students = _generate_students(rng, student_count)
    shuffled_student_ids = [student["student_id"] for student in students]
    rng.shuffle(shuffled_student_ids)
    train_count = min(student_count - 1, max(1, int(student_count * 0.8)))
    train_student_ids = set(shuffled_student_ids[:train_count])
    test_student_ids = set(shuffled_student_ids[train_count:])

    train_rows: list[dict[str, Any]] = []
    test_rows: list[dict[str, Any]] = []
    for student in students:
        target = train_rows if student["student_id"] in train_student_ids else test_rows
        preferences = {
            "subject": student["subject"],
            "classLevel": student["class_level"],
            "location": student["location"],
            "mode": student["mode"],
            "minFee": student["min_fee"],
            "maxFee": student["max_fee"],
        }
        for tutor in tutors:
            features = feature_vector(preferences, tutor)
            target.append(
                {
                    "student_id": student["student_id"],
                    "tutor_id": tutor["tutor_id"],
                    **dict(zip(FEATURE_ORDER, features)),
                    "suitable": _suitability_label(rng, features),
                }
            )

    if train_student_ids & test_student_ids:
        raise AssertionError("Student groups leaked across train and test splits.")

    data_dir.mkdir(parents=True, exist_ok=True)
    _write_csv(data_dir / "synthetic_tutors.csv", tutors, TUTOR_COLUMNS)
    _write_csv(data_dir / "synthetic_students.csv", students, STUDENT_COLUMNS)
    interaction_columns = (
        "student_id",
        "tutor_id",
        *FEATURE_ORDER,
        "suitable",
    )
    _write_csv(data_dir / "train_interactions.csv", train_rows, interaction_columns)
    _write_csv(data_dir / "test_interactions.csv", test_rows, interaction_columns)
    manifest = {
        "seed": seed,
        "tutor_count": len(tutors),
        "student_count": student_count,
        "train_student_ids": sorted(train_student_ids),
        "test_student_ids": sorted(test_student_ids),
    }
    (data_dir / "split_manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    return manifest


def _read_interactions(path: Path) -> list[dict[str, str]]:
    with path.open(newline="", encoding="utf-8") as source:
        return list(csv.DictReader(source))


def _roc_auc(labels: np.ndarray, scores: np.ndarray) -> float:
    positives = int(labels.sum())
    negatives = len(labels) - positives
    if not positives or not negatives:
        return 0.5
    order = np.argsort(scores, kind="mergesort")
    ranks = np.empty(len(scores), dtype=np.float64)
    start = 0
    while start < len(order):
        end = start + 1
        while end < len(order) and scores[order[end]] == scores[order[start]]:
            end += 1
        ranks[order[start:end]] = (start + 1 + end) / 2.0
        start = end
    positive_rank_sum = ranks[labels == 1].sum()
    return float(
        (positive_rank_sum - positives * (positives + 1) / 2)
        / (positives * negatives)
    )


def _ndcg_at_5(
    rows: list[dict[str, str]], scores: np.ndarray
) -> float:
    grouped: dict[str, list[int]] = defaultdict(list)
    for index, row in enumerate(rows):
        grouped[row["student_id"]].append(index)
    values = []
    for indexes in grouped.values():
        ranked = sorted(indexes, key=lambda index: scores[index], reverse=True)[:5]
        ideal = sorted(indexes, key=lambda index: int(rows[index]["suitable"]), reverse=True)[:5]
        dcg = sum(
            int(rows[index]["suitable"]) / math.log2(rank + 2)
            for rank, index in enumerate(ranked)
        )
        ideal_dcg = sum(
            int(rows[index]["suitable"]) / math.log2(rank + 2)
            for rank, index in enumerate(ideal)
        )
        if ideal_dcg > 0:
            values.append(dcg / ideal_dcg)
    return float(np.mean(values)) if values else 0.0


def _tflite_predict(
    model_path: Path, features: np.ndarray
) -> tuple[np.ndarray, dict[str, Any]]:
    if features.ndim != 2 or features.shape[1] != len(FEATURE_ORDER):
        raise ValueError("TFLite input must have shape [batch, feature_count].")
    if features.shape[0] == 0:
        return np.empty((0,), dtype=np.float32), {}

    interpreter = tf.lite.Interpreter(model_path=str(model_path), num_threads=1)
    input_detail = interpreter.get_input_details()[0]
    output_detail = interpreter.get_output_details()[0]
    if input_detail["dtype"] != np.float32 or output_detail["dtype"] != np.float32:
        raise TypeError("Expected float32 TFLite input and output tensors.")
    signature = input_detail.get("shape_signature", input_detail["shape"]).tolist()
    if len(signature) != 2 or signature[1] != len(FEATURE_ORDER):
        raise ValueError(f"Unexpected TFLite input signature: {signature}")
    interpreter.resize_tensor_input(
        input_detail["index"], [features.shape[0], len(FEATURE_ORDER)], strict=True
    )
    interpreter.allocate_tensors()
    input_detail = interpreter.get_input_details()[0]
    output_detail = interpreter.get_output_details()[0]
    if input_detail["shape"].tolist() != [
        features.shape[0],
        len(FEATURE_ORDER),
    ]:
        raise ValueError("TFLite input tensor shape does not match the batch.")
    if output_detail["shape"].tolist() != [features.shape[0], 1]:
        raise ValueError("TFLite output tensor shape must be [batch, 1].")
    interpreter.set_tensor(input_detail["index"], features.astype(np.float32))
    interpreter.invoke()
    result = interpreter.get_tensor(output_detail["index"]).reshape(-1)
    info = {
        "input_shape": input_detail["shape"].tolist(),
        "input_shape_signature": signature,
        "input_dtype": np.dtype(input_detail["dtype"]).name,
        "output_shape": output_detail["shape"].tolist(),
        "output_dtype": np.dtype(output_detail["dtype"]).name,
    }
    del interpreter
    return result.astype(np.float32), info


def _metadata() -> dict[str, Any]:
    golden_preferences = {
        "subject": "Physics",
        "classLevel": "Class 10",
        "location": "Khulshi",
        "mode": "online",
        "minFee": 2500,
        "maxFee": 5000,
    }
    golden_tutor = {
        "subject": "Physics",
        "class_level": "Class 9, Class 10",
        "location": "Khulshi",
        "monthly_fee": 4000,
        "teaching_mode": "online",
        "rating": 4.5,
        "is_available": True,
        "experience_years": 10,
        "review_count": 50,
    }
    return {
        "version": 1,
        "task": "Binary synthetic student-tutor suitability probability.",
        "feature_order": list(FEATURE_ORDER),
        "input_tensor": {
            "shape_signature": [-1, len(FEATURE_ORDER)],
            "dtype": "float32",
        },
        "output_tensor": {
            "shape_signature": [-1, 1],
            "dtype": "float32",
            "meaning": "Probability that the synthetic student prefers the tutor.",
        },
        "normalization": NORMALIZATION,
        "feature_rules": {
            "text_match": "1 for exact match, 0.5 for substring match, otherwise 0.",
            "mode_match": "1 for exact/both-compatible modes; home is offline.",
            "fee_fit": "1 in range; linearly decays outside a supplied fee range; 0.5 if no range.",
            "rating_norm": "clamp(rating, 0, 5) / 5.",
            "experience_norm": "clamp(years, 0, 30) / 30.",
            "review_count_norm": "min(log1p(count) / log1p(50), 1).",
        },
        "golden_example": {
            "preferences": golden_preferences,
            "tutor": golden_tutor,
            "expected_features": feature_vector(golden_preferences, golden_tutor),
        },
        "evaluation_note": (
            "Metrics are measured on held-out synthetic student groups and do not "
            "establish real-world recommendation accuracy."
        ),
    }


def train_and_export(
    data_dir: Path,
    artifact_dir: Path,
    asset_dir: Path,
    *,
    epochs: int = 20,
    seed: int = SEED,
) -> dict[str, Any]:
    train_rows = _read_interactions(data_dir / "train_interactions.csv")
    test_rows = _read_interactions(data_dir / "test_interactions.csv")
    if not train_rows or not test_rows:
        raise ValueError("Training and test interaction files must both be non-empty.")

    def arrays(rows: list[dict[str, str]]) -> tuple[np.ndarray, np.ndarray]:
        x = np.asarray(
            [[float(row[name]) for name in FEATURE_ORDER] for row in rows],
            dtype=np.float32,
        )
        y = np.asarray([int(row["suitable"]) for row in rows], dtype=np.float32)
        return x, y

    x_train, y_train = arrays(train_rows)
    x_test, y_test = arrays(test_rows)
    if len(np.unique(y_train)) != 2 or len(np.unique(y_test)) != 2:
        raise ValueError("Both splits must contain positive and negative labels.")

    tf.keras.backend.clear_session()
    tf.keras.utils.set_random_seed(seed)
    try:
        tf.config.experimental.enable_op_determinism()
    except (AttributeError, RuntimeError):
        pass

    model = tf.keras.Sequential(
        [
            tf.keras.layers.Input(shape=(len(FEATURE_ORDER),), dtype=tf.float32),
            tf.keras.layers.Dense(1, activation="sigmoid"),
        ]
    )
    model.compile(
        optimizer=tf.keras.optimizers.Adam(learning_rate=0.03),
        loss="binary_crossentropy",
    )
    model.fit(
        x_train,
        y_train,
        epochs=epochs,
        batch_size=512,
        verbose=0,
        shuffle=True,
    )

    artifact_dir.mkdir(parents=True, exist_ok=True)
    asset_dir.mkdir(parents=True, exist_ok=True)
    keras_path = artifact_dir / "tutor_suitability.keras"
    model.save(keras_path)
    converter = tf.lite.TFLiteConverter.from_keras_model(model)
    tflite_bytes = converter.convert()
    if len(tflite_bytes) < 100:
        raise RuntimeError("TFLite conversion produced an implausibly small model.")
    model_path = asset_dir / "tutor_suitability.tflite"
    model_path.write_bytes(tflite_bytes)

    metadata = _metadata()
    metadata_path = asset_dir / "preprocessing.json"
    metadata_path.write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    predictions, tensor_info = _tflite_predict(model_path, x_test)
    labels = y_test.astype(np.int32)
    predicted_labels = (predictions >= 0.5).astype(np.int32)
    true_positive = int(np.sum((predicted_labels == 1) & (labels == 1)))
    false_positive = int(np.sum((predicted_labels == 1) & (labels == 0)))
    false_negative = int(np.sum((predicted_labels == 0) & (labels == 1)))
    evaluation = {
        "seed": seed,
        "algorithm": "single-layer sigmoid logistic classifier (TensorFlow/Keras)",
        "tutors": 100,
        "students": len(
            {
                row["student_id"]
                for row in train_rows + test_rows
            }
        ),
        "train_students": len({row["student_id"] for row in train_rows}),
        "test_students": len({row["student_id"] for row in test_rows}),
        "train_interactions": len(train_rows),
        "test_interactions": len(test_rows),
        "train_positive_rate": float(y_train.mean()),
        "test_positive_rate": float(y_test.mean()),
        "metrics": {
            "roc_auc": _roc_auc(labels, predictions),
            "precision_at_0_5": true_positive / max(true_positive + false_positive, 1),
            "recall_at_0_5": true_positive / max(true_positive + false_negative, 1),
            "ndcg_at_5": _ndcg_at_5(test_rows, predictions),
        },
        "tflite": {
            "path": str(model_path),
            "bytes": len(tflite_bytes),
            **tensor_info,
        },
        "note": metadata["evaluation_note"],
    }
    (artifact_dir / "evaluation.json").write_text(
        json.dumps(evaluation, indent=2) + "\n", encoding="utf-8"
    )
    return evaluation


def run_pipeline(
    project_root: Path,
    *,
    student_count: int = 300,
    epochs: int = 20,
    seed: int = SEED,
) -> dict[str, Any]:
    data_dir = project_root / "ml" / "data"
    artifact_dir = project_root / "ml" / "artifacts"
    asset_dir = project_root / "mobile_app" / "assets" / "ml"
    generate_dataset(data_dir, student_count=student_count, seed=seed)
    return train_and_export(
        data_dir,
        artifact_dir,
        asset_dir,
        epochs=epochs,
        seed=seed,
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="SmartTutor repository root.",
    )
    parser.add_argument("--students", type=int, default=300)
    parser.add_argument("--epochs", type=int, default=20)
    parser.add_argument("--seed", type=int, default=SEED)
    arguments = parser.parse_args()
    result = run_pipeline(
        arguments.root,
        student_count=arguments.students,
        epochs=arguments.epochs,
        seed=arguments.seed,
    )
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
