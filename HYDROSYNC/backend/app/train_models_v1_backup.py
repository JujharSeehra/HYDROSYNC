
from pathlib import Path
from datetime import datetime, timezone
import json

import joblib
import numpy as np
import pandas as pd

from sklearn.ensemble import IsolationForest, RandomForestClassifier
from sklearn.metrics import (
    accuracy_score,
    classification_report,
    confusion_matrix,
    f1_score,
    precision_score,
    recall_score
)
from sklearn.model_selection import train_test_split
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

RANDOM_STATE = 42
SAMPLES_PER_CLASS = 1200


# ==============================================
# SYNTHETIC DATA GENERATION
# ==============================================

def generate_class(condition, n, rng):

    # Illustrative baseline distributions.
    # These are NOT certified water-quality limits.

    ph = rng.normal(7.2, 0.12, n)
    turbidity = np.maximum(
        0, rng.normal(2.5, 0.5, n)
    )
    temperature = rng.normal(20.0, 0.8, n)
    tds = np.maximum(
        0, rng.normal(180, 12, n)
    )

    if condition == "turbidity_shift":
        turbidity = rng.uniform(20, 60, n)

    elif condition == "acidic_shift":
        ph = rng.uniform(4.5, 5.8, n)

    elif condition == "thermal_shift":
        temperature = rng.uniform(30, 35, n)

    elif condition == "dissolved_solids_shift":
        tds = rng.uniform(350, 500, n)

    elif condition == "combined_shift":
        ph = rng.uniform(5.0, 5.8, n)
        turbidity = rng.uniform(30, 60, n)
        tds = rng.uniform(350, 500, n)

    return pd.DataFrame({
        "ph": ph,
        "turbidity_ntu": turbidity,
        "temperature_c": temperature,
        "tds_ppm": tds,
        "label": condition
    })


def build_dataset():

    rng = np.random.default_rng(RANDOM_STATE)

    conditions = [
        "normal",
        "turbidity_shift",
        "acidic_shift",
        "thermal_shift",
        "dissolved_solids_shift",
        "combined_shift"
    ]

    frames = [
        generate_class(
            condition,
            SAMPLES_PER_CLASS,
            rng
        )
        for condition in conditions
    ]

    return pd.concat(
        frames,
        ignore_index=True
    ).sample(
        frac=1,
        random_state=RANDOM_STATE
    ).reset_index(drop=True)


# ==============================================
# MODEL TRAINING
# ==============================================

def train():

    print("\nHYDROSYNC ML TRAINING")
    print("=" * 50)

    dataset = build_dataset()

    X = dataset[FEATURES]
    y = dataset["label"]

    X_train, X_test, y_train, y_test = train_test_split(
        X,
        y,
        test_size=0.25,
        random_state=RANDOM_STATE,
        stratify=y
    )

    print(f"Total samples: {len(dataset)}")
    print(f"Training samples: {len(X_train)}")
    print(f"Testing samples: {len(X_test)}")

    # ------------------------------------------
    # MODEL 1: RANDOM FOREST CLASSIFIER
    # ------------------------------------------

    print("\nTraining Random Forest...")

    classifier = RandomForestClassifier(
        n_estimators=250,
        max_depth=14,
        min_samples_leaf=2,
        class_weight="balanced_subsample",
        random_state=RANDOM_STATE,
        n_jobs=-1
    )

    classifier.fit(X_train, y_train)

    predictions = classifier.predict(X_test)

    classification_metrics = {
        "accuracy": float(
            accuracy_score(y_test, predictions)
        ),
        "macro_f1": float(
            f1_score(
                y_test,
                predictions,
                average="macro"
            )
        ),
        "weighted_f1": float(
            f1_score(
                y_test,
                predictions,
                average="weighted"
            )
        ),
        "report": classification_report(
            y_test,
            predictions,
            output_dict=True,
            zero_division=0
        )
    }

    print(
        "Random Forest accuracy:",
        round(classification_metrics["accuracy"], 4)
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
            contamination=0.04,
            random_state=RANDOM_STATE,
            n_jobs=-1
        ))
    ])

    anomaly_model.fit(normal_training)

    anomaly_predictions = (
        anomaly_model.predict(X_test) == -1
    ).astype(int)

    anomaly_actual = (
        y_test != "normal"
    ).astype(int)

    isolation_metrics = {
        "precision": float(
            precision_score(
                anomaly_actual,
                anomaly_predictions,
                zero_division=0
            )
        ),
        "recall": float(
            recall_score(
                anomaly_actual,
                anomaly_predictions,
                zero_division=0
            )
        ),
        "f1": float(
            f1_score(
                anomaly_actual,
                anomaly_predictions,
                zero_division=0
            )
        ),
        "confusion_matrix": confusion_matrix(
            anomaly_actual,
            anomaly_predictions,
            labels=[0, 1]
        ).tolist()
    }

    print(
        "Isolation Forest F1:",
        round(isolation_metrics["f1"], 4)
    )

    # ------------------------------------------
    # BASELINE: STATISTICAL THRESHOLD DETECTOR
    # ------------------------------------------

    print("\nEvaluating statistical baseline...")

    normal_stats = X_train[
        y_train == "normal"
    ]

    baseline_mean = normal_stats.mean()
    baseline_std = normal_stats.std().clip(lower=0.0001)

    z_scores = (
        X_test - baseline_mean
    ) / baseline_std

    threshold_predictions = (
        z_scores.abs().max(axis=1) >= 3.0
    ).astype(int)

    baseline_metrics = {
        "precision": float(
            precision_score(
                anomaly_actual,
                threshold_predictions,
                zero_division=0
            )
        ),
        "recall": float(
            recall_score(
                anomaly_actual,
                threshold_predictions,
                zero_division=0
            )
        ),
        "f1": float(
            f1_score(
                anomaly_actual,
                threshold_predictions,
                zero_division=0
            )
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

    feature_importance = {
        feature: float(importance)
        for feature, importance in zip(
            FEATURES,
            classifier.feature_importances_
        )
    }

    summary = {
        "model_version": "1.0",
        "training_completed": datetime.now(
            timezone.utc
        ).isoformat(),
        "training_data": "synthetic",
        "real_world_validated": False,
        "sample_count": len(dataset),
        "class_counts": dataset["label"].value_counts().to_dict(),
        "classifier_metrics": classification_metrics,
        "anomaly_metrics": isolation_metrics,
        "statistical_baseline_metrics": baseline_metrics,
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

    print("\n" + "=" * 50)
    print("TRAINING COMPLETE")
    print("=" * 50)

    print("\nCLASSIFICATION:")
    print(
        json.dumps(
            classification_metrics,
            indent=2
        )
    )

    print("\nANOMALY DETECTION:")
    print(json.dumps(isolation_metrics, indent=2))

    print("\nSTATISTICAL BASELINE:")
    print(json.dumps(baseline_metrics, indent=2))

    print("\nMODELS SAVED TO:", MODEL_DIR)


if __name__ == "__main__":
    train()
