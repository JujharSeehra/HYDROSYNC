
import argparse
import random
import time
from datetime import datetime, timezone

import requests

API_URL = "http://127.0.0.1:8000/api/v1/readings"

DEVICE_ID = "HYDROSYNC-001"

BASELINE = {
    "ph": 7.2,
    "turbidity_ntu": 2.5,
    "temperature_c": 20.0,
    "tds_ppm": 180.0
}


def generate_normal_reading():
    """Generate a plausible baseline sensor reading."""

    return {
        "ph": round(random.gauss(7.2, 0.08), 2),
        "turbidity_ntu": round(
            max(0, random.gauss(2.5, 0.3)), 2
        ),
        "temperature_c": round(
            random.gauss(20.0, 0.3), 2
        ),
        "tds_ppm": round(
            max(0, random.gauss(180, 5)), 2
        )
    }


def generate_scenario(scenario):
    """Generate normal or unusual water conditions."""

    measurements = generate_normal_reading()

    if scenario == "normal":
        return measurements

    elif scenario == "turbidity":
        measurements["turbidity_ntu"] = round(
            random.uniform(25, 55), 2
        )

    elif scenario == "ph":
        measurements["ph"] = round(
            random.uniform(4.5, 5.5), 2
        )

    elif scenario == "temperature":
        measurements["temperature_c"] = round(
            random.uniform(30, 35), 2
        )

    elif scenario == "combined":
        measurements["ph"] = round(
            random.uniform(5.0, 5.8), 2
        )
        measurements["turbidity_ntu"] = round(
            random.uniform(30, 60), 2
        )
        measurements["tds_ppm"] = round(
            random.uniform(350, 500), 2
        )

    elif scenario == "sensor_fault":
        measurements["turbidity_ntu"] = 500.0

    return measurements


def transmit_reading(device_id, scenario):
    """Send a measurement to the HYDROSYNC API."""

    payload = {
        "device_id": device_id,
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "source": "simulated",
        "measurements": generate_scenario(scenario)
    }

    response = requests.post(
        API_URL,
        json=payload,
        timeout=5
    )

    response.raise_for_status()

    return payload


def main():

    parser = argparse.ArgumentParser(
        description="HYDROSYNC water sensor simulator"
    )

    parser.add_argument(
        "--device-id",
        default=DEVICE_ID
    )

    parser.add_argument(
        "--interval",
        type=float,
        default=3.0
    )

    parser.add_argument(
        "--scenario",
        choices=[
            "normal",
            "turbidity",
            "ph",
            "temperature",
            "combined",
            "sensor_fault",
            "cycle"
        ],
        default="cycle"
    )

    args = parser.parse_args()

    scenarios = [
        "normal",
        "normal",
        "normal",
        "turbidity",
        "normal",
        "ph",
        "temperature",
        "combined",
        "sensor_fault",
        "normal"
    ]

    count = 0

    print("=" * 50)
    print("HYDROSYNC SENSOR SIMULATOR")
    print("=" * 50)
    print(f"Device: {args.device_id}")
    print(f"API: {API_URL}")
    print(f"Interval: {args.interval} seconds")
    print(f"Mode: {args.scenario}")
    print("Press CTRL+C to stop.")
    print("=" * 50)

    try:

        while True:

            if args.scenario == "cycle":
                scenario = scenarios[
                    count % len(scenarios)
                ]
            else:
                scenario = args.scenario

            try:

                payload = transmit_reading(
                    args.device_id,
                    scenario
                )

                values = payload["measurements"]

                print(
                    f"\nReading #{count + 1} | "
                    f"{scenario.upper()}"
                )

                print(
                    f"pH: {values['ph']} | "
                    f"Turbidity: {values['turbidity_ntu']} NTU | "
                    f"Temperature: {values['temperature_c']} C | "
                    f"TDS: {values['tds_ppm']} ppm"
                )

                print("Transmission: SUCCESS")

            except requests.RequestException as error:

                print(f"Transmission failed: {error}")

            count += 1
            time.sleep(args.interval)

    except KeyboardInterrupt:

        print("\nHYDROSYNC simulator stopped.")


if __name__ == "__main__":
    main()
