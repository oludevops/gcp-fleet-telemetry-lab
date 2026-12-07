"""Telemetry ingest service for Cloud Run.

Receives robot heartbeat messages pushed by Pub/Sub and stores them in Cloud SQL (PostgreSQL).
Returning a 2xx tells Pub/Sub the message was handled; any other status makes Pub/Sub retry,
and after the subscription's max delivery attempts the message goes to the dead-letter topic.
"""
import base64
import json
import os

import sqlalchemy
from flask import Flask, request
from google.cloud.sql.connector import Connector

# The connector authenticates to Cloud SQL with the service account's IAM identity
# (roles/cloudsql.client), so no IP allowlisting or SSL certificates are needed.
connector = Connector()


def getconn():
    return connector.connect(
        os.environ["INSTANCE_CONN"],      # PROJECT:REGION:INSTANCE
        "pg8000",                         # pure-Python PostgreSQL driver
        user=os.environ.get("DB_USER", "fleet-app"),
        password=os.environ["DB_PASS"],   # injected from Secret Manager at deploy time
        db=os.environ.get("DB_NAME", "fleet"),
    )


engine = sqlalchemy.create_engine("postgresql+pg8000://", creator=getconn, pool_size=5)

# Create the table on startup if it does not exist yet
with engine.begin() as conn:
    conn.execute(sqlalchemy.text("""
        CREATE TABLE IF NOT EXISTS telemetry (
            id          SERIAL PRIMARY KEY,
            robot_id    TEXT NOT NULL,
            battery     INT,
            status      TEXT,
            received_at TIMESTAMPTZ DEFAULT now()
        )"""))

app = Flask(__name__)


@app.get("/health")
def health():
    """Simple liveness check.

    Not /healthz: Cloud Run reserves some URL paths ending in "z" and answers them
    with its own 404 before the request reaches the container."""
    return {"status": "ok"}


@app.post("/")
def ingest():
    envelope = request.get_json(silent=True)
    if not envelope or "message" not in envelope:
        # Malformed push: return 400 so it is retried and eventually dead-lettered, not lost
        return ("bad request: no Pub/Sub message", 400)

    msg = json.loads(base64.b64decode(envelope["message"]["data"]))
    with engine.begin() as conn:
        conn.execute(
            sqlalchemy.text(
                "INSERT INTO telemetry (robot_id, battery, status) VALUES (:r, :b, :s)"),
            {"r": msg["robot_id"], "b": msg.get("battery"), "s": msg.get("status")},
        )
    return ("", 204)
