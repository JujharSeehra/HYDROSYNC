"""HYDROSYNC sensor simulator with optional FastAPI remote scenario control.

Run in remote mode (recommended):
    python device_simulator/simulate.py

Run a fixed local scenario:
    python device_simulator/simulate.py --scenario acidic_shift

Run a local cycle without remote control:
    python device_simulator/simulate.py --scenario cycle

This is a development/demo simulator, not a real sensor driver.
"""

from __future__ import annotations

import argparse
import random
import time
from datetime import datetime, timezone
from typing import Any

import requests

API_BASE = "http://127.0.0.1:8000"
READINGS_URL = f"{API_BASE}/api/v1/readings"
CONTROL_URL = f"{API_BASE}/api/v1/simulation/control"
DEFAULT_DEVICE_ID = "HYDROSYNC-001"

SCENARIOS = (
    "normal",
    "turbidity_shift",
    "acidic_shift",
    "thermal_shift",
    "dissolved_solids_shift",
    "combined_shift",
)

CYCLE = (
    "normal",
    "normal",
    "normal",
    "turbidity_shift",
    "normal",
    "acidic_shift",
    "thermal_shift",
    "dissolved_solids_shift",
    "combined_shift",
    "normal",
)


def generate_normal_reading() -> dict[str, float]:
    """Use the same illustrative baseline distributions as train_models.py."""
    return {
        "ph": round(random.gauss(7.2, 0.12), 2),
        "turbidity_ntu": round(max(0.0, random.gauss(2.5, 0.5)), 2),
        "temperature_c": round(random.gauss(20.0, 0.8), 2),
        "tds_ppm": round(max(0.0, random.gauss(180.0, 12.0)), 2),
    }


def generate_scenario(scenario: str) -> dict[str, float]:
    """Generate a sample from the corresponding synthetic training category."""
    if scenario not in SCENARIOS:
        raise ValueError(f"Unsupported scenario: {scenario}")

    values = generate_normal_reading()

    if scenario == "turbidity_shift":
        values["turbidity_ntu"] = round(random.uniform(20.0, 60.0), 2)
    elif scenario == "acidic_shift":
        values["ph"] = round(random.uniform(4.5, 5.8), 2)
    elif scenario == "thermal_shift":
        values["temperature_c"] = round(random.uniform(30.0, 35.0), 2)
    elif scenario == "dissolved_solids_shift":
        values["tds_ppm"] = round(random.uniform(350.0, 500.0), 2)
    elif scenario == "combined_shift":
        values["ph"] = round(random.uniform(5.0, 5.8), 2)
        values["turbidity_ntu"] = round(random.uniform(30.0, 60.0), 2)
        values["tds_ppm"] = round(random.uniform(350.0, 500.0), 2)

    return values


def fetch_remote_control(session: requests.Session, device_id: str) -> dict[str, Any]:
    """Read the desired scenario and pause state from FastAPI."""
    response = session.get(
        f"{CONTROL_URL}/{device_id}",
        timeout=3,
    )
    response.raise_for_status()
    payload = response.json()

    scenario = payload.get("scenario", "cycle")
    enabled = payload.get("enabled", True)
    if scenario not in (*SCENARIOS, "cycle"):
        raise ValueError(f"API returned unsupported scenario: {scenario}")
    if not isinstance(enabled, bool):
        raise ValueError("API control field 'enabled' must be a boolean")

    return {"scenario": scenario, "enabled": enabled}


def transmit_reading(
    session: requests.Session,
    device_id: str,
    scenario: str,
) -> dict[str, Any]:
    values = generate_scenario(scenario)
    payload = {
        "device_id": device_id,
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "source": "simulated",
        "measurements": values,
    }
    response = session.post(
    READINGS_URL,
    json=payload,
    timeout=5
)

    print("API response:", response.status_code, response.text)

    response.raise_for_status()

    result = response.json()
    return {**payload, "api_result": result}


def main() -> None:
    parser = argparse.ArgumentParser(description="HYDROSYNC water sensor simulator")
    parser.add_argument("--device-id", default=DEFAULT_DEVICE_ID)
    parser.add_argument("--interval", type=float, default=3.0)
    parser.add_argument(
        "--scenario",
        choices=["remote", "cycle", *SCENARIOS],
        default="remote",
        help="remote follows the Scenario Lab API; other choices run locally",
    )
    args = parser.parse_args()

    if args.interval < 1.0:
        parser.error("--interval must be at least 1 second")

    cycle_index = 0
    last_remote_scenario = "cycle"
    remote_warning_shown = False

    print("=" * 56)
    print("HYDROSYNC SENSOR SIMULATOR")
    print("=" * 56)
    print(f"Device: {args.device_id}")
    print(f"API: {API_BASE}")
    print(f"Interval: {args.interval:g} seconds")
    print(f"Control mode: {args.scenario}")
    if args.scenario == "remote":
        print("Scenario selection is controlled by the HYDROSYNC API.")
    print("Press CTRL+C to stop.")
    print("=" * 56)

    with requests.Session() as session:
        try:
            reading_count = 0
            while True:
                enabled = True
                scenario_mode = args.scenario

                if args.scenario == "remote":
                    try:
                        control = fetch_remote_control(session, args.device_id)

                        # Use the scenario selected through FastAPI.
                        scenario_mode = control["scenario"]

                        last_remote_scenario = scenario_mode
                        enabled = control["enabled"]
                        remote_warning_shown = False
                    except (requests.RequestException, ValueError) as error:
                        if not remote_warning_shown:
                            print(f"Remote control unavailable; keeping last mode ({last_remote_scenario}): {error}")
                            remote_warning_shown = True
                        scenario_mode = last_remote_scenario

                if not enabled:
                    print("Simulation paused by HYDROSYNC Scenario Lab.")
                    time.sleep(args.interval)
                    continue

                if scenario_mode == "cycle":
                    scenario = CYCLE[cycle_index % len(CYCLE)]
                    cycle_index += 1
                else:
                    scenario = scenario_mode

                try:
                    transmitted = transmit_reading(session, args.device_id, scenario)
                    values = transmitted["measurements"]
                    reading_id = transmitted["api_result"].get("reading_id", "?")
                    reading_count += 1

                    print(
                        f"\nReading {reading_count} | DB ID {reading_id} | {scenario.upper()}"
                    )
                    print(
                        f"pH: {values['ph']:.2f} | "
                        f"Turbidity: {values['turbidity_ntu']:.2f} NTU | "
                        f"Temperature: {values['temperature_c']:.2f} C | "
                        f"TDS: {values['tds_ppm']:.2f} ppm"
                    )
                    print("Transmission: SUCCESS")
                except requests.RequestException as error:
                    print(f"Transmission failed: {error}")

                time.sleep(args.interval)

        except KeyboardInterrupt:
            print("\nHYDROSYNC simulator stopped.")


if __name__ == "__main__":
    main()
