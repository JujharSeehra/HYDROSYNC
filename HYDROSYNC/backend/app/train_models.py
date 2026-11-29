from pathlib import Path
from datetime import datetime, timezone
import json

import joblib
import numpy as np
import pandas as pd

from sklearn.ensemble import IsolationForest, RandomForestClassifier
from sklearn.metrics import (
    accuracy_score,
    balanced_accuracy_score,
    classification_report,
    confusion_matrix,
    f1_score,
    precision_score,
    recall_score
)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

# ==============================================
# HYDROSYNC ML TRAINING ENGINE
# ==============================================

BASE_DIR = Path(__file__).resolve().parent
MODEL_DIR = BASE_DIR / "models"

MODEL_DIR.mkdir(parents=True, exist_ok=True)

FEATURES = [
    "ph",
    "turbidity_ntu",
    "temperature_c",
    "tds_ppm"
]

CONDITIONS = [
    "normal",
    "turbidity_shift",
    "acidic_shift",
    "thermal_shift",
    "dissolved_solids_shift",
    "combined_shift"
]

RANDOM_STATE = 42
SAMPLES_PER_CLASS = 1200
RANDOM_STATE = 42
SAMPLES_PER_CLASS = 1200


# ==============================================
# SYNTHETIC DATA GENERATION
# ==============================================

# ==============================================
# REALISTIC SYNTHETIC DATA GENERATION
# ==============================================

def _tiered_values(rng, n, means, standard_deviations):

    # Randomly select mild, moderate or strong shifts.
    tiers = rng.choice(
        3,
        size=n,
        p=[0.30, 0.45, 0.25]
    )

    means = np.asarray(means)
    standard_deviations = np.asarray(
        standard_deviations
    )

    return rng.normal(
        means[tiers],
        standard_deviations[tiers]
    )


def generate_class(condition, n, rng, domain="train"):

    # Baseline environmental variation.
    ph = rng.normal(7.2, 0.25, n)

    turbidity = np.maximum(
        0,
        rng.normal(2.8, 0.9, n)
    )

    temperature = rng.normal(20.0, 2.2, n)

    tds = np.maximum(
        0,
        rng.normal(185, 32, n)
    )

    # ------------------------------------------
    # CONDITION-SPECIFIC PATTERNS
    # ------------------------------------------

    if condition == "turbidity_shift":

        turbidity = _tiered_values(
            rng,
            n,
            [5.5, 9.5, 15.0],
            [1.8, 3.0, 4.5]
        )

    elif condition == "acidic_shift":

        ph = _tiered_values(
            rng,
            n,
            [6.8, 6.35, 5.85],
            [0.20, 0.30, 0.42]
        )

    elif condition == "thermal_shift":

        temperature = _tiered_values(
            rng,
            n,
            [22.5, 25.5, 29.0],
            [1.4, 2.0, 2.8]
        )

    elif condition == "dissolved_solids_shift":

        tds = _tiered_values(
            rng,
            n,
            [220, 285, 365],
            [28, 42, 60]
        )

    elif condition == "combined_shift":

        ph = _tiered_values(
            rng,
            n,
            [6.8, 6.3, 5.8],
            [0.22, 0.32, 0.42]
        )

        turbidity = _tiered_values(
            rng,
            n,
            [5.5, 10.0, 16.0],
            [2.0, 3.0, 5.0]
        )

        tds = _tiered_values(
            rng,
            n,
            [230, 300, 375],
            [30, 45, 65]
        )

    # ------------------------------------------
    # SIMULATED SENSOR/DEVICE VARIATION
    # ------------------------------------------

    domain_profiles = {

        "train": {
            "bias": [0.0, 0.0, 0.0, 0.0],
            "noise_multiplier": 1.0
        },

        "holdout": {
            "bias": [0.03, 0.15, 0.20, 4.0],
            "noise_multiplier": 1.15
        },

        "stress": {
            "bias": [0.12, 0.55, 0.75, 14.0],
            "noise_multiplier": 1.5
        }
    }

    if domain not in domain_profiles:
        raise ValueError(
            f"Unknown synthetic domain: {domain}"
        )

    profile = domain_profiles[domain]

    bias = np.asarray(profile["bias"])

    noise = np.asarray([
        0.06,
        0.30,
        0.35,
        6.0
    ]) * profile["noise_multiplier"]

    measurement_noise = rng.normal(
        0,
        noise,
        size=(n, 4)
    )

    measurements = np.column_stack([
        ph,
        turbidity,
        temperature,
        tds
    ])

    measurements = (
        measurements
        + bias
        + measurement_noise
    )

    # Keep generated values within reasonable
    # simulation ranges.
    measurements[:, 0] = np.clip(
        measurements[:, 0], 0, 14
    )

    measurements[:, 1] = np.maximum(
        measurements[:, 1], 0
    )

    measurements[:, 2] = np.clip(
        measurements[:, 2], -5, 50
    )

    measurements[:, 3] = np.maximum(
        measurements[:, 3], 0
    )

    return pd.DataFrame({
        "ph": measurements[:, 0],
        "turbidity_ntu": measurements[:, 1],
        "temperature_c": measurements[:, 2],
        "tds_ppm": measurements[:, 3],
        "label": condition
    })


def build_dataset(
    n_per_class=SAMPLES_PER_CLASS,
    seed=RANDOM_STATE,
    domain="train"
):

    rng = np.random.default_rng(seed)

    frames = [
        generate_class(
            condition,
            n_per_class,
            rng,
            domain
        )
        for condition in CONDITIONS
    ]

    return pd.concat(
        frames,
        ignore_index=True
    ).sample(
        frac=1,
        random_state=seed
    ).reset_index(drop=True)


def build_anomaly_evaluation_dataset(
    seed,
    domain,
    total_samples=6000
):

    # Simulate a monitoring environment where
    # 95% of readings are normal and 5% are unusual.
    normal_count = int(total_samples * 0.95)

    abnormal_count = (
        total_samples - normal_count
    )

    samples_per_shift = (
        abnormal_count // (len(CONDITIONS) - 1)
    )

    rng = np.random.default_rng(seed)

    frames = [
        generate_class(
            "normal",
            normal_count,
            rng,
            domain
        )
    ]

    for condition in CONDITIONS[1:]:
        frames.append(
            generate_class(
                condition,
                samples_per_shift,
                rng,
                domain
            )
        )

    return pd.concat(
        frames,
        ignore_index=True
    ).sample(
        frac=1,
        random_state=seed
    ).reset_index(drop=True)


# ==============================================
# MODEL EVALUATION
# ==============================================

def evaluate_classifier(classifier, dataset):

    X = dataset[FEATURES]
    y = dataset["label"]

    predictions = classifier.predict(X)

    return {
        "accuracy": float(
            accuracy_score(y, predictions)
        ),

        "balanced_accuracy": float(
            balanced_accuracy_score(y, predictions)
        ),

        "macro_f1": float(
            f1_score(
                y,
                predictions,
                average="macro"
            )
        ),

        "weighted_f1": float(
            f1_score(
                y,
                predictions,
                average="weighted"
            )
        ),

        "report": classification_report(
            y,
            predictions,
            labels=CONDITIONS,
            target_names=CONDITIONS,
            output_dict=True,
            zero_division=0
        ),

        "confusion_matrix": confusion_matrix(
            y,
            predictions,
            labels=CONDITIONS
        ).tolist(),

        "class_labels": CONDITIONS
    }


def evaluate_anomaly_detector(detector, dataset):

    X = dataset[FEATURES]

    actual = (
        dataset["label"] != "normal"
    ).astype(int)

    predictions = (
        detector.predict(X) == -1
    ).astype(int)

    return {
        "precision": float(
            precision_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "recall": float(
            recall_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "f1": float(
            f1_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "actual_anomaly_rate": float(
            actual.mean()
        ),

        "predicted_alert_rate": float(
            predictions.mean()
        ),

        "confusion_matrix": confusion_matrix(
            actual,
            predictions,
            labels=[0, 1]
        ).tolist()
    }


def evaluate_statistical_baseline(
    dataset,
    baseline_mean,
    baseline_std
):

    X = dataset[FEATURES]

    actual = (
        dataset["label"] != "normal"
    ).astype(int)

    z_scores = (
        X - baseline_mean
    ) / baseline_std

    predictions = (
        z_scores.abs().max(axis=1) >= 3.0
    ).astype(int)

    return {
        "precision": float(
            precision_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "recall": float(
            recall_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "f1": float(
            f1_score(
                actual,
                predictions,
                zero_division=0
            )
        ),

        "confusion_matrix": confusion_matrix(
            actual,
            predictions,
            labels=[0, 1]
        ).tolist()
    }

# ==============================================
# MODEL TRAINING
# ==============================================

def train():

    print("\nHYDROSYNC ML TRAINING V2")
    print("=" * 55)

    # ------------------------------------------
    # DATASET CREATION
    # ------------------------------------------

    training_dataset = build_dataset(
        n_per_class=SAMPLES_PER_CLASS,
        seed=RANDOM_STATE,
        domain="train"
    )

    validation_dataset = build_dataset(
        n_per_class=400,
        seed=2026,
        domain="holdout"
    )

    stress_dataset = build_dataset(
        n_per_class=400,
        seed=2031,
        domain="stress"
    )

    anomaly_validation = build_anomaly_evaluation_dataset(
        seed=2028,
        domain="holdout"
    )

    anomaly_stress = build_anomaly_evaluation_dataset(
        seed=2032,
        domain="stress"
    )

    X_train = training_dataset[FEATURES]
    y_train = training_dataset["label"]

    print(f"Training samples: {len(training_dataset)}")
    print(f"Classifier validation samples: {len(validation_dataset)}")
    print(f"Stress test samples: {len(stress_dataset)}")

    # ------------------------------------------
    # MODEL 1: RANDOM FOREST
    # ------------------------------------------

    print("\nTraining Random Forest...")

    classifier = RandomForestClassifier(
        n_estimators=300,
        max_depth=12,
        min_samples_leaf=4,
        max_features="sqrt",
        class_weight="balanced_subsample",
        random_state=RANDOM_STATE,
        n_jobs=-1
    )

    classifier.fit(X_train, y_train)

    validation_metrics = evaluate_classifier(
        classifier,
        validation_dataset
    )

    stress_classifier_metrics = evaluate_classifier(
        classifier,
        stress_dataset
    )

    # ------------------------------------------
    # MODEL 2: ISOLATION FOREST
    # ------------------------------------------

    print("\nTraining Isolation Forest...")

    normal_training = X_train[
        y_train == "normal"
    ]

    anomaly_model = Pipeline([
        ("scaler", StandardScaler()),

        ("isolation_forest", IsolationForest(
            n_estimators=250,
            contamination=0.05,
            random_state=RANDOM_STATE,
            n_jobs=-1
        ))
    ])

    anomaly_model.fit(normal_training)

    anomaly_metrics = evaluate_anomaly_detector(
        anomaly_model,
        anomaly_validation
    )

    stress_anomaly_metrics = evaluate_anomaly_detector(
        anomaly_model,
        anomaly_stress
    )

    # ------------------------------------------
    # STATISTICAL BASELINE
    # ------------------------------------------

    print("\nEvaluating statistical baseline...")

    baseline_mean = normal_training.mean()

    baseline_std = (
        normal_training.std()
        .clip(lower=0.0001)
    )

    baseline_metrics = evaluate_statistical_baseline(
        anomaly_validation,
        baseline_mean,
        baseline_std
    )

    stress_baseline_metrics = evaluate_statistical_baseline(
        anomaly_stress,
        baseline_mean,
        baseline_std
    )

    # ------------------------------------------
    # FEATURE IMPORTANCE
    # ------------------------------------------

    feature_importance = {
        feature: float(importance)
        for feature, importance in zip(
            FEATURES,
            classifier.feature_importances_
        )
    }

    # ------------------------------------------
    # SAVE MODELS
    # ------------------------------------------

    joblib.dump(
        classifier,
        MODEL_DIR / "classifier.joblib"
    )

    joblib.dump(
        anomaly_model,
        MODEL_DIR / "anomaly_detector.joblib"
    )

    reference = {
        "mean": baseline_mean.to_dict(),
        "std": baseline_std.to_dict()
    }

    with open(
        MODEL_DIR / "baseline_stats.json",
        "w"
    ) as file:
        json.dump(reference, file, indent=4)

    # ------------------------------------------
    # TRAINING SUMMARY
    # ------------------------------------------

    stress_metrics = {
        "classifier_metrics": stress_classifier_metrics,
        "anomaly_metrics": stress_anomaly_metrics,
        "statistical_baseline_metrics": stress_baseline_metrics
    }

    summary = {

        "model_version": "2.0",

        "training_completed": datetime.now(
            timezone.utc
        ).isoformat(),

        "training_data": "synthetic",

        "evaluation_data": (
            "Independent synthetic holdout and "
            "synthetic sensor-stress evaluation."
        ),

        "real_world_validated": False,

        "sample_count": len(training_dataset),

        "training_sample_count": len(training_dataset),

        "validation_sample_count": len(validation_dataset),

        "stress_test_sample_count": len(stress_dataset),

        "class_counts": (
            training_dataset["label"]
            .value_counts()
            .to_dict()
        ),

        "evaluation_protocol": {
            "classifier_validation": (
                "400 independently generated samples "
                "per class with mild sensor variation."
            ),

            "anomaly_validation": (
                "95% simulated normal readings and "
                "5% simulated abnormal readings."
            ),

            "stress_test": (
                "Independent synthetic data with higher "
                "measurement noise and sensor offsets."
            ),

            "limitations": (
                "All evaluation data is synthetic. "
                "Metrics do not establish real-world "
                "sensor or water-quality accuracy."
            )
        },

        "classifier_metrics": validation_metrics,

        "anomaly_metrics": anomaly_metrics,

        "statistical_baseline_metrics": baseline_metrics,

        "stress_test_metrics": stress_metrics,

        "global_feature_importance": feature_importance
    }

    with open(
        MODEL_DIR / "training_summary.json",
        "w"
    ) as file:
        json.dump(summary, file, indent=4)

    # ------------------------------------------
    # RESULTS
    # ------------------------------------------

    print("\n" + "=" * 55)
    print("TRAINING COMPLETE")
    print("=" * 55)

    print("\nCLASSIFIER VALIDATION:")
    print(
        "Accuracy:",
        round(validation_metrics["accuracy"], 4)
    )
    print(
        "Balanced accuracy:",
        round(validation_metrics["balanced_accuracy"], 4)
    )
    print(
        "Macro F1:",
        round(validation_metrics["macro_f1"], 4)
    )

    print("\nCLASSIFIER CONFUSION MATRIX:")
    print("Class order:", CONDITIONS)
    print(
        np.asarray(
            validation_metrics["confusion_matrix"]
        )
    )

    print("\nANOMALY DETECTION:")
    print(json.dumps(anomaly_metrics, indent=2))

    print("\nSTATISTICAL BASELINE:")
    print(json.dumps(baseline_metrics, indent=2))

    print("\nSTRESS TEST:")
    print(
        "Classifier balanced accuracy:",
        round(
            stress_classifier_metrics["balanced_accuracy"],
            4
        )
    )
    print(
        "Classifier macro F1:",
        round(
            stress_classifier_metrics["macro_f1"],
            4
        )
    )
    print(
        "Anomaly F1:",
        round(stress_anomaly_metrics["f1"], 4)
    )

    print("\nFEATURE IMPORTANCE:")
    print(
        json.dumps(
            feature_importance,
            indent=2
        )
    )

    print("\nMODELS SAVED TO:", MODEL_DIR)

if __name__ == "__main__":
    train()
