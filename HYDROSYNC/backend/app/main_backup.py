
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from pathlib import Path
import sqlite3

from fastapi import FastAPI, HTTPException, Query
from pydantic import BaseModel, Field, field_validator
from typing import Literal


from fastapi.middleware.cors import CORSMiddleware

from app.ml_engine import (
    analyze_measurements,
    get_model_status,
    models_available
)

BASE_DIR = Path(__file__).resolve().parents[1]
DB_PATH = BASE_DIR / "HYDROSYNC.db"


def get_connection():
    connection = sqlite3.connect(DB_PATH)
    connection.row_factory = sqlite3.Row
    return connection


def initialize_database():
    with get_connection() as connection:
        connection.execute("""
            CREATE TABLE IF NOT EXISTS readings (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                device_id TEXT NOT NULL,
                timestamp TEXT NOT NULL,
                source TEXT NOT NULL,
                ph REAL NOT NULL,
                turbidity_ntu REAL NOT NULL,
                temperature_c REAL NOT NULL,
                tds_ppm REAL NOT NULL
            )
        """)
        connection.execute("""
            CREATE TABLE IF NOT EXISTS simulation_controls (
                device_id TEXT PRIMARY KEY,
                scenario TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1,
                updated_at TEXT NOT NULL
            )
        """)
        connection.commit()

class Measurements(BaseModel):
    ph: float = Field(ge=0, le=14)
    turbidity_ntu: float = Field(ge=0)
    temperature_c: float
    tds_ppm: float = Field(ge=0)


class ReadingCreate(BaseModel):
    device_id: str = Field(min_length=3, max_length=64)

    timestamp: datetime = Field(
        default_factory=lambda: datetime.now(timezone.utc)
    )

    source: Literal["simulated", "pico_w"] = "simulated"

    measurements: Measurements

    @field_validator("timestamp")
    @classmethod
    def validate_timestamp(cls, value):
        if value.tzinfo is None:
            raise ValueError("Timestamp must include a timezone.")

        return value.astimezone(timezone.utc)

class SimulationControlUpdate(BaseModel):
    device_id: str = Field(min_length=3, max_length=64)

    scenario: Literal[
        "cycle",
        "normal",
        "turbidity_shift",
        "acidic_shift",
        "thermal_shift",
        "dissolved_solids_shift",
        "combined_shift"
    ] = "cycle"

    enabled: bool = True

@asynccontextmanager
async def lifespan(app: FastAPI):
    initialize_database()
    yield


app = FastAPI(
    title="HYDROSYNC API",
    description="Water quality monitoring and machine learning platform",
    version="0.1.0",
    lifespan=lifespan
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        "http://localhost:5000",
        "http://127.0.0.1:5000",
        "http://localhost:5001",
        "http://127.0.0.1:5001",
    ],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

@app.get("/health")
def health_check():
    return {
        "status": "online",
        "project": "HYDROSYNC",
        "version": "0.1.0"
    }

@app.get("/api/v1/simulation/control/{device_id}")
def get_simulation_control(device_id: str):

    with get_connection() as connection:
        row = connection.execute("""
            SELECT *
            FROM simulation_controls
            WHERE device_id = ?
        """, (device_id,)).fetchone()

    if row is None:
        return {
            "device_id": device_id,
            "scenario": "cycle",
            "enabled": True,
            "updated_at": None
        }

    return {
        "device_id": row["device_id"],
        "scenario": row["scenario"],
        "enabled": bool(row["enabled"]),
        "updated_at": row["updated_at"]
    }


@app.post("/api/v1/simulation/control")
def update_simulation_control(control: SimulationControlUpdate):

    updated_at = datetime.now(timezone.utc).isoformat()

    with get_connection() as connection:
        connection.execute("""
            INSERT INTO simulation_controls (
                device_id,
                scenario,
                enabled,
                updated_at
            )
            VALUES (?, ?, ?, ?)

            ON CONFLICT(device_id)
            DO UPDATE SET
                scenario = excluded.scenario,
                enabled = excluded.enabled,
                updated_at = excluded.updated_at
        """, (
            control.device_id,
            control.scenario,
            int(control.enabled),
            updated_at
        ))

        connection.commit()

    return {
        "success": True,
        "device_id": control.device_id,
        "scenario": control.scenario,
        "enabled": control.enabled,
        "updated_at": updated_at
    }

@app.post("/api/v1/readings")
def receive_reading(reading: ReadingCreate):

    data = reading.measurements

    with get_connection() as connection:
        cursor = connection.execute("""
            INSERT INTO readings (
                device_id,
                timestamp,
                source,
                ph,
                turbidity_ntu,
                temperature_c,
                tds_ppm
            )
            VALUES (?, ?, ?, ?, ?, ?, ?)
        """, (
            reading.device_id,
            reading.timestamp.isoformat(),
            reading.source,
            data.ph,
            data.turbidity_ntu,
            data.temperature_c,
            data.tds_ppm
        ))

        connection.commit()
        reading_id = cursor.lastrowid

    return {
        "success": True,
        "message": "Measurement received and stored.",
        "reading_id": reading_id,
        "device_id": reading.device_id
    }

@app.get("/api/v1/readings")
def get_readings(
    device_id: str | None = None,
    limit: int = Query(default=50, ge=1, le=500)
):

    with get_connection() as connection:

        if device_id:
            rows = connection.execute("""
                SELECT * FROM readings
                WHERE device_id = ?
                ORDER BY timestamp DESC
                LIMIT ?
            """, (device_id, limit)).fetchall()

        else:
            rows = connection.execute("""
                SELECT * FROM readings
                ORDER BY timestamp DESC
                LIMIT ?
            """, (limit,)).fetchall()

    return [dict(row) for row in rows]


@app.get("/api/v1/readings/latest")
def get_latest_reading(device_id: str):

    with get_connection() as connection:
        row = connection.execute("""
            SELECT * FROM readings
            WHERE device_id = ?
            ORDER BY timestamp DESC
            LIMIT 1
        """, (device_id,)).fetchone()

    if row is None:
        raise HTTPException(
            status_code=404,
            detail="No readings found for this device."
        )

    return dict(row)


# ==============================================
# HYDROSYNC MACHINE LEARNING API
# ==============================================

@app.get("/api/v1/models/status")
def ml_model_status():

    return get_model_status()


def analyze_database_reading(row):

    if not models_available():
        raise HTTPException(
            status_code=503,
            detail="ML models have not been trained yet."
        )

    measurements = {
        "ph": row["ph"],
        "turbidity_ntu": row["turbidity_ntu"],
        "temperature_c": row["temperature_c"],
        "tds_ppm": row["tds_ppm"]
    }

    try:
        result = analyze_measurements(measurements)

    except Exception as error:
        raise HTTPException(
            status_code=500,
            detail=f"ML analysis failed: {str(error)}"
        )

    return {
        "reading_id": row["id"],
        "device_id": row["device_id"],
        "timestamp": row["timestamp"],
        "measurements": measurements,
        "analysis": result
    }


# Analyze the newest reading from a device.

@app.get("/api/v1/analyze/latest")
def analyze_latest_reading(device_id: str):

    with get_connection() as connection:

        row = connection.execute("""
            SELECT * FROM readings
            WHERE device_id = ?
            ORDER BY timestamp DESC
            LIMIT 1
        """, (device_id,)).fetchone()

    if row is None:
        raise HTTPException(
            status_code=404,
            detail="No measurements found."
        )

    return analyze_database_reading(row)


# Analyze a specific historical reading.

@app.get("/api/v1/analyze/{reading_id}")
def analyze_specific_reading(reading_id: int):

    with get_connection() as connection:

        row = connection.execute("""
            SELECT * FROM readings
            WHERE id = ?
        """, (reading_id,)).fetchone()

    if row is None:
        raise HTTPException(
            status_code=404,
            detail="Reading not found."
        )

    return analyze_database_reading(row)
