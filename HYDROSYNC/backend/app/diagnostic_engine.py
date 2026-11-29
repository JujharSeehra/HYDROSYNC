"""HYDROSYNC rule-based diagnostic and recommendation layer.

This module interprets the existing model output. It does not identify
specific contaminants or determine whether water is safe to drink.
"""

from __future__ import annotations

from typing import Any


# Explanations are intentionally phrased as possibilities, not conclusions.
_DIAGNOSTICS: dict[str, dict[str, Any]] = {
    "normal": {
        "title": "No unusual pattern detected",
        "summary": (
            "The measurements resemble the model's simulated normal baseline. "
            "This is not a certification of water quality or drinking-water safety."
        ),
        "possible_explanations": [
            "The measured values are currently close to the synthetic reference pattern.",
            "A short-lived or unmeasured water-quality change may not be detected by these four sensors.",
        ],
        "recommended_actions": [
            {
                "priority": "routine",
                "action": "Continue scheduled monitoring and review trends over time.",
                "reason": "A sequence of readings is more informative than a single measurement.",
            },
            {
                "priority": "routine",
                "action": "Check sensor condition and calibration according to the manufacturer's instructions.",
                "reason": "Sensor drift can make otherwise stable readings misleading.",
            },
        ],
    },
    "turbidity_shift": {
        "title": "Elevated turbidity pattern",
        "summary": (
            "The turbidity measurement is elevated relative to the model's "
            "synthetic baseline. This indicates a change in apparent water clarity, "
            "not a specific contaminant."
        ),
        "possible_explanations": [
            "An increase in suspended particles or sediment disturbance.",
            "A change in sampling location, depth, or technique.",
            "Bubbles, deposits, or fouling affecting the turbidity sensor's optical path.",
        ],
        "recommended_actions": [
            {
                "priority": "first",
                "action": "Repeat the measurement and compare it with a second reading from the same sample.",
                "reason": "This helps determine whether the change is persistent or a one-off reading.",
            },
            {
                "priority": "next",
                "action": "Inspect the sensor and verify its calibration using the manufacturer's procedure.",
                "reason": "Optical fouling, bubbles, and calibration drift can affect turbidity readings.",
            },
            {
                "priority": "follow_up",
                "action": "If the increase persists, arrange appropriate independent water-quality testing.",
                "reason": "Turbidity alone cannot identify the material causing the change or establish safety.",
            },
        ],
    },
    "acidic_shift": {
        "title": "Lower-pH pattern",
        "summary": (
            "The pH measurement is lower than the model's synthetic baseline. "
            "The reading does not identify the cause of the change."
        ),
        "possible_explanations": [
            "A real change in the water's acid-base conditions.",
            "pH probe calibration, storage, or temperature-compensation issues.",
            "Differences in sample collection or measurement technique.",
        ],
        "recommended_actions": [
            {
                "priority": "first",
                "action": "Repeat the pH measurement with a properly calibrated meter or an independent instrument.",
                "reason": "Confirm the result before drawing conclusions from one sensor reading.",
            },
            {
                "priority": "next",
                "action": "Review the probe's calibration, condition, and measurement procedure.",
                "reason": "pH sensors can drift and require maintenance according to their manufacturer's instructions.",
            },
            {
                "priority": "follow_up",
                "action": "If the result is confirmed, seek qualified water-quality testing and advice from the relevant water provider or public-health authority.",
                "reason": "A pH value alone does not identify a cause or determine whether water is safe to use.",
            },
        ],
    },
    "thermal_shift": {
        "title": "Elevated-temperature pattern",
        "summary": (
            "The temperature measurement is elevated relative to the model's "
            "synthetic baseline. The sensor reading alone cannot establish why it changed."
        ),
        "possible_explanations": [
            "A real change in source, ambient, or process temperature.",
            "A change in sensor placement, exposure, or equilibration time.",
            "Temperature-sensor calibration or connection issues.",
        ],
        "recommended_actions": [
            {
                "priority": "first",
                "action": "Repeat the reading and compare it with an independent thermometer.",
                "reason": "This helps distinguish a real temperature change from a sensor issue.",
            },
            {
                "priority": "next",
                "action": "Check sensor placement and verify calibration according to the manufacturer's instructions.",
                "reason": "Placement and sensor condition can affect temperature measurements.",
            },
            {
                "priority": "follow_up",
                "action": "Review recent changes in the monitored source or process if the result is confirmed.",
                "reason": "Context and repeated measurements are needed to investigate the cause.",
            },
        ],
    },
    "dissolved_solids_shift": {
        "title": "Elevated dissolved-solids pattern",
        "summary": (
            "The TDS measurement is elevated relative to the model's synthetic "
            "baseline. A TDS reading does not reveal which dissolved substances are present."
        ),
        "possible_explanations": [
            "A change in dissolved ions or mineral content.",
            "Conductivity-probe calibration, temperature compensation, or fouling issues.",
            "Differences in sample collection or measurement conditions.",
        ],
        "recommended_actions": [
            {
                "priority": "first",
                "action": "Repeat the TDS measurement and compare it with a calibrated independent meter.",
                "reason": "Confirm that the change is repeatable before interpreting it.",
            },
            {
                "priority": "next",
                "action": "Inspect and verify the conductivity/TDS sensor using the manufacturer's procedure.",
                "reason": "TDS meters infer dissolved-solids levels from conductivity and can be affected by calibration and temperature compensation.",
            },
            {
                "priority": "follow_up",
                "action": "If the increase persists, request suitable laboratory analysis to identify the dissolved substances.",
                "reason": "TDS alone cannot identify specific ions or contaminants.",
            },
        ],
    },
    "combined_shift": {
        "title": "Multiple-parameter shift",
        "summary": (
            "Several measurements match a combined-shift pattern in the synthetic "
            "classifier. This warrants confirmation; it does not establish a particular cause."
        ),
        "possible_explanations": [
            "A change affecting more than one water-quality parameter.",
            "A sampling or operating-condition change.",
            "A shared sensor, calibration, power, or data-transmission issue.",
        ],
        "recommended_actions": [
            {
                "priority": "first",
                "action": "Repeat the sample measurements and independently verify the sensors showing the largest deviations.",
                "reason": "Confirming the measurements helps distinguish a real multi-parameter change from instrument problems.",
            },
            {
                "priority": "next",
                "action": "Review recent sampling, maintenance, calibration, and device events.",
                "reason": "A shared operational change can affect several readings at once.",
            },
            {
                "priority": "follow_up",
                "action": "Arrange qualified independent water-quality testing if the combined shift is confirmed.",
                "reason": "These four measurements cannot identify all possible hazards or establish water safety.",
            },
        ],
    },
}


_UNEXPECTED_PATTERN: dict[str, Any] = {
    "title": "Unusual measurement pattern",
    "summary": (
        "The anomaly detector flagged an unusual pattern. The result is an "
        "investigation prompt, not proof of contamination or a specific fault."
    ),
    "possible_explanations": [
        "A real change in one or more measured parameters.",
        "Sensor drift, fouling, calibration, or sampling variation.",
        "A value or combination of values that differs from the synthetic training baseline.",
    ],
    "recommended_actions": [
        {
            "priority": "first",
            "action": "Repeat the measurements and compare them with an independent, calibrated instrument where possible.",
            "reason": "Confirm the observation before deciding what it means.",
        },
        {
            "priority": "next",
            "action": "Inspect sensor condition, calibration, and recent device or sampling events.",
            "reason": "Instrument and operational issues can create unusual readings.",
        },
        {
            "priority": "follow_up",
            "action": "If the unusual pattern persists, arrange appropriate independent water-quality testing.",
            "reason": "The current prototype cannot identify all water-quality hazards.",
        },
    ],
}


def _format_evidence(explanation: dict[str, Any]) -> list[dict[str, Any]]:
    """Return a small, JSON-friendly list of the largest baseline deviations."""
    items = (
        explanation.get("notable_parameters")
        or explanation.get("largest_baseline_deviations")
        or []
    )

    evidence: list[dict[str, Any]] = []
    for item in items[:4]:
        evidence.append(
            {
                "parameter": item.get("parameter", "unknown"),
                "observed_value": item.get("observed_value"),
                "baseline_mean": item.get("baseline_mean"),
                "baseline_deviation": item.get("baseline_deviation"),
                "direction": item.get("direction", "unknown"),
            }
        )
    return evidence


def generate_diagnostic(
    condition: str,
    is_anomaly: bool,
    confidence: float,
    explanation: dict[str, Any],
) -> dict[str, Any]:
    """Build structured guidance from the existing ML result.

    `confidence` is the classifier's model-estimated class probability. It is
    not a probability that water is contaminated or unsafe.
    """
    confidence_value = max(0.0, min(1.0, float(confidence)))
    evidence = _format_evidence(explanation)

    # Low model confidence takes precedence over a specific class label.
    if confidence_value < 0.65:
        diagnostic = {
            "title": "Classification is uncertain",
            "summary": (
                "The classifier does not have a sufficiently strong match to "
                "one condition. Treat this result as inconclusive and gather "
                "confirmatory measurements."
            ),
            "possible_explanations": [
                "The measurement pattern may differ from the patterns represented in training data.",
                "The result may reflect sensor, sampling, or operating variation.",
            ],
            "recommended_actions": list(_UNEXPECTED_PATTERN["recommended_actions"]),
        }
        status = "uncertain"
    elif condition == "normal" and is_anomaly:
        diagnostic = dict(_UNEXPECTED_PATTERN)
        status = "investigate"
    else:
        diagnostic = dict(_DIAGNOSTICS.get(condition, _UNEXPECTED_PATTERN))
        status = "routine" if condition == "normal" and not is_anomaly else "investigate"

    actions = [dict(action) for action in diagnostic["recommended_actions"]]
    if is_anomaly and condition != "normal":
        # Make corroboration explicit when both models indicate a shift.
        actions.insert(
            0,
            {
                "priority": "first",
                "action": "Confirm the unusual pattern with repeat readings before taking corrective action.",
                "reason": "The anomaly detector flags statistical unusualness relative to synthetic training data; it does not diagnose contamination.",
            },
        )

    needs_follow_up = status in {"investigate", "uncertain"}

    return {
        "status": status,
        "title": diagnostic["title"],
        "summary": diagnostic["summary"],
        "model_estimated_confidence": round(confidence_value, 4),
        "confidence_interpretation": (
            "This is the classifier's estimated class probability, not a "
            "probability of contamination or a measure of water safety."
        ),
        "possible_explanations": list(diagnostic["possible_explanations"]),
        "evidence": evidence,
        "recommended_actions": actions,
        "professional_testing_recommended": needs_follow_up,
        "escalation_guidance": (
            "If the unusual reading is repeated, seek qualified independent "
            "water-quality testing. If this source is used for drinking and you "
            "have a safety concern, follow guidance from your water provider or "
            "local public-health authority and use a known safe alternative "
            "until the concern is resolved."
            if needs_follow_up
            else "Continue routine monitoring. This result does not certify that the water is safe to drink."
        ),
        "limitations": (
            "HYDROSYNC currently analyses pH, turbidity, temperature, and TDS. "
            "Its models were trained on synthetic data and have not been "
            "validated against real-world water samples. The system cannot "
            "identify specific contaminants or certify drinking-water safety."
        ),
        "baseline_source": "synthetic_training_data",
    }
