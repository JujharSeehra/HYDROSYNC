
from functools import lru_cache
from pathlib import Path
import json

import joblib
import numpy as np
import pandas as pd

from .diagnostic_engine import generate_diagnostic

# ==============================================
# HYDROSYNC ML INFERENCE ENGINE
# ==============================================

MODEL_DIR = Path(__file__).resolve().parent / "models"

FEATURES = [
    "ph",
    "turbidity_ntu",
    "temperature_c",
    "tds_ppm"
]


def models_available():

    required_files = [
        "classifier.joblib",
        "anomaly_detector.joblib",
        "baseline_stats.json",
        "training_summary.json"
    ]

    return all(
        (MODEL_DIR / filename).exists()
        for filename in required_files
    )


def get_model_status():

    if not models_available():
        return {
            "available": False,
            "message": "Models have not been trained yet."
        }

    with open(
        MODEL_DIR / "training_summary.json"
    ) as file:
        summary = json.load(file)

    return {
        "available": True,
        "model_version": summary["model_version"],
        "training_data": summary["training_data"],
        "real_world_validated": summary["real_world_validated"],
        "sample_count": summary["sample_count"],
        "training_completed": summary["training_completed"],
        "classifier_metrics": summary["classifier_metrics"],
        "anomaly_metrics": summary["anomaly_metrics"],
        "statistical_baseline_metrics": summary[
            "statistical_baseline_metrics"
        ],
        "global_feature_importance": summary[
            "global_feature_importance"
        ]
    }


@lru_cache(maxsize=1)
def load_models():

    if not models_available():
        raise RuntimeError(
            "ML models are missing. Run train_models.py first."
        )

    classifier = joblib.load(
        MODEL_DIR / "classifier.joblib"
    )

    anomaly_detector = joblib.load(
        MODEL_DIR / "anomaly_detector.joblib"
    )

    with open(
        MODEL_DIR / "baseline_stats.json"
    ) as file:
        reference = json.load(file)

    with open(
        MODEL_DIR / "training_summary.json"
    ) as file:
        summary = json.load(file)

    return (
        classifier,
        anomaly_detector,
        reference,
        summary
    )


# ==============================================
# EXPLAINABILITY
# ==============================================

def explain_measurements(values, reference):

    explanations = []

    for feature in FEATURES:

        observed = float(values[feature])

        mean = float(reference["mean"][feature])

        std = max(
            float(reference["std"][feature]),
            0.0001
        )

        z_score = (observed - mean) / std

        explanations.append({
            "parameter": feature,
            "observed_value": round(observed, 3),
            "baseline_mean": round(mean, 3),
            "baseline_deviation": round(z_score, 3),
            "direction": (
                "above_baseline"
                if z_score > 0
                else "below_baseline"
                if z_score < 0
                else "at_baseline"
            )
        })

    explanations.sort(
        key=lambda item: abs(
            item["baseline_deviation"]
        ),
        reverse=True
    )

    notable = [
        item for item in explanations
        if abs(item["baseline_deviation"]) >= 2
    ]

    return {
        "largest_baseline_deviations": explanations[:4],
        "notable_parameters": notable,
        "explanation_method": (
            "Standardized deviations from the "
            "synthetic normal training baseline."
        )
    }


# ==============================================
# RECOMMENDATION ENGINE
# ==============================================

def generate_recommendation(condition, is_anomaly):

    recommendations = {
        "normal": (
            "Continue routine monitoring and periodically "
            "verify sensor calibration."
        ),

        "turbidity_shift": (
            "Inspect the change in water clarity, verify "
            "the turbidity sensor and collect a confirmatory sample."
        ),

        "acidic_shift": (
            "Repeat the pH measurement using a calibrated "
            "reference instrument and investigate the change."
        ),

        "thermal_shift": (
            "Verify the temperature reading and investigate "
            "the change in thermal conditions."
        ),

        "dissolved_solids_shift": (
            "Verify conductivity or TDS measurements and "
            "investigate the change in dissolved material."
        ),

        "combined_shift": (
            "Flag for further investigation. Multiple water "
            "parameters have shifted simultaneously."
        )
    }

    recommendation = recommendations.get(
        condition,
        "Collect additional measurements and investigate."
    )

    if is_anomaly:
        recommendation += (
            " The anomaly flag indicates unusual measurements, "
            "not proof of contamination."
        )

    return recommendation


# ==============================================
# MAIN ANALYSIS FUNCTION
# ==============================================

def analyze_measurements(values):

    (
        classifier,
        anomaly_detector,
        reference,
        summary
    ) = load_models()

    # Ensure all input values are numeric.

    clean_values = {
        feature: float(values[feature])
        for feature in FEATURES
    }

    frame = pd.DataFrame(
        [clean_values],
        columns=FEATURES
    )

    # ------------------------------------------
    # ANOMALY DETECTION
    # ------------------------------------------

    anomaly_prediction = int(
        anomaly_detector.predict(frame)[0]
    )

    anomaly_flag = anomaly_prediction == -1

    anomaly_score = float(
        -anomaly_detector.decision_function(frame)[0]
    )

    # ------------------------------------------
    # CONDITION CLASSIFICATION
    # ------------------------------------------

    predicted_condition = str(
        classifier.predict(frame)[0]
    )

    probabilities = classifier.predict_proba(frame)[0]

    classes = classifier.classes_

    ranked_predictions = sorted(
        [
            {
                "condition": str(condition),
                "confidence": round(float(probability), 4)
            }
            for condition, probability in zip(
                classes,
                probabilities
            )
        ],
        key=lambda item: item["confidence"],
        reverse=True
    )

    confidence = ranked_predictions[0]["confidence"]

    # ------------------------------------------
    # EXPLAINABILITY
    # ------------------------------------------

    explanation = explain_measurements(
        clean_values,
        reference
    )

    if anomaly_flag:
        anomaly_summary = (
            "Isolation Forest detected a measurement "
            "pattern unusual relative to the simulated "
            "normal baseline."
        )
    else:
        anomaly_summary = (
            "No anomaly was detected relative to the "
            "simulated normal baseline."
        )

    # ------------------------------------------
    # FINAL RESULT
    # ------------------------------------------

    return {
        "anomaly_detection": {
            "is_anomaly": anomaly_flag,
            "anomaly_score": round(anomaly_score, 5),
            "model": "Isolation Forest",
            "summary": anomaly_summary
        },

        "classification": {
            "predicted_condition": predicted_condition,
            "confidence": confidence,
            "interpretation": (
                "Model-estimated class probability, "
                "not a validated probability of contamination."
            ),
            "top_predictions": ranked_predictions[:3]
        },

        "explanation": explanation,

        "diagnostic": generate_diagnostic(
            condition=predicted_condition,
            is_anomaly=anomaly_flag,
            confidence=confidence,
            explanation=explanation
        ),

        "recommendation": generate_recommendation(
            predicted_condition,
            anomaly_flag
        ),

        "model_information": {
            "version": summary["model_version"],
            "training_data": summary["training_data"],
            "real_world_validated": summary[
                "real_world_validated"
            ]
        }
    }
