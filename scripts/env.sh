#!/usr/bin/env bash
# Shared variables. Every other script sources this file.
export PROJECT_ID=$(gcloud config get-value project 2>/dev/null)                              # current GCP project
export PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)') # used for the Pub/Sub service agent
export REGION=${REGION:-northamerica-northeast2}                                               # Toronto region by default
export SQL_INSTANCE=fleet-db                                                                   # Cloud SQL instance name
export INSTANCE_CONN=$PROJECT_ID:$REGION:$SQL_INSTANCE                                         # connection name for the connector
export SERVICE=telemetry-ingest                                                                # Cloud Run service name
export TOPIC=robot-telemetry                                                                   # main Pub/Sub topic
export DLQ_TOPIC=robot-telemetry-dlq                                                           # dead-letter topic
export PUSH_SUB=robot-telemetry-push                                                           # push subscription to Cloud Run
export DLQ_SUB=robot-telemetry-dlq-sub                                                         # pull subscription to inspect dead letters

export RUN_SA=telemetry-run@$PROJECT_ID.iam.gserviceaccount.com       # Cloud Run runtime identity
export INVOKER_SA=pubsub-invoker@$PROJECT_ID.iam.gserviceaccount.com  # identity Pub/Sub uses to call Cloud Run
export PUB_SA=robot-publisher@$PROJECT_ID.iam.gserviceaccount.com     # identity the robot simulator publishes as
export PUBSUB_AGENT=service-$PROJECT_NUMBER@gcp-sa-pubsub.iam.gserviceaccount.com  # Google-managed Pub/Sub service agent

gcloud config set run/region "$REGION" >/dev/null 2>&1   # default region for Cloud Run commands

# Cloud Run URL, looked up each time so it survives Cloud Shell restarts (empty until the service is deployed)
export RUN_URL=$(gcloud run services describe "$SERVICE" --region="$REGION" --format='value(status.url)' 2>/dev/null)
