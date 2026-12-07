#!/usr/bin/env bash
# Builds the whole pipeline: APIs, IAM, Cloud SQL, Secret Manager, Cloud Run, Pub/Sub.
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh

echo "== Enabling APIs =="
gcloud services enable run.googleapis.com sqladmin.googleapis.com pubsub.googleapis.com \
  secretmanager.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com

echo "== IAM: one service account per job (least privilege) =="
gcloud iam service-accounts create telemetry-run  --display-name="Cloud Run runtime"
gcloud iam service-accounts create pubsub-invoker --display-name="Pub/Sub push invoker"
gcloud iam service-accounts create robot-publisher --display-name="Robot publisher"

# Runtime account may connect to Cloud SQL, nothing more
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:$RUN_SA" --role=roles/cloudsql.client --condition=None
# Let your own user impersonate the publisher, so the simulator runs as that identity
gcloud iam service-accounts add-iam-policy-binding "$PUB_SA" \
  --member="user:$(gcloud config get-value account)" --role=roles/iam.serviceAccountTokenCreator

echo "== Cloud SQL (PostgreSQL), ~5-10 minutes =="
# ENTERPRISE edition is required for the low-cost shared-core tier
gcloud sql instances create "$SQL_INSTANCE" --database-version=POSTGRES_15 --edition=ENTERPRISE \
  --tier=db-f1-micro --region="$REGION"
gcloud sql databases create fleet --instance="$SQL_INSTANCE"        # telemetry database
DB_PASS=$(openssl rand -base64 18)                                  # random app password
gcloud sql users create fleet-app --instance="$SQL_INSTANCE" --password="$DB_PASS"

echo "== Secret Manager: store the DB password =="
printf "%s" "$DB_PASS" | gcloud secrets create db-pass --data-file=-
# Only the Cloud Run runtime account may read the secret
gcloud secrets add-iam-policy-binding db-pass \
  --member="serviceAccount:$RUN_SA" --role=roles/secretmanager.secretAccessor

echo "== Cloud Run: deploy the ingest service as PRIVATE =="
gcloud run deploy "$SERVICE" --source ../app \
  --service-account="$RUN_SA" \
  --no-allow-unauthenticated \
  --add-cloudsql-instances="$INSTANCE_CONN" \
  --set-env-vars="INSTANCE_CONN=$INSTANCE_CONN" \
  --set-secrets="DB_PASS=db-pass:latest"
RUN_URL=$(gcloud run services describe "$SERVICE" --format='value(status.url)')
# Only the invoker account may call the service
gcloud run services add-iam-policy-binding "$SERVICE" \
  --member="serviceAccount:$INVOKER_SA" --role=roles/run.invoker

echo "== Pub/Sub: topic, dead-letter topic, authenticated push subscription =="
gcloud pubsub topics create "$TOPIC"
gcloud pubsub topics create "$DLQ_TOPIC"
gcloud pubsub subscriptions create "$DLQ_SUB" --topic="$DLQ_TOPIC"   # lets you read dead letters
# Robots may publish only to the main topic
gcloud pubsub topics add-iam-policy-binding "$TOPIC" \
  --member="serviceAccount:$PUB_SA" --role=roles/pubsub.publisher
# Pub/Sub agent mints OIDC tokens for the invoker (required on older projects, harmless on new ones)
gcloud iam service-accounts add-iam-policy-binding "$INVOKER_SA" \
  --member="serviceAccount:$PUBSUB_AGENT" --role=roles/iam.serviceAccountTokenCreator

# Push to Cloud Run with a signed token; after 5 failed deliveries, move the message to the DLQ
gcloud pubsub subscriptions create "$PUSH_SUB" --topic="$TOPIC" \
  --push-endpoint="$RUN_URL" --push-auth-service-account="$INVOKER_SA" \
  --dead-letter-topic="$DLQ_TOPIC" --max-delivery-attempts=5 \
  --min-retry-delay=10s --max-retry-delay=60s

# Pub/Sub agent needs rights to forward messages into the dead-letter topic
gcloud pubsub topics add-iam-policy-binding "$DLQ_TOPIC" \
  --member="serviceAccount:$PUBSUB_AGENT" --role=roles/pubsub.publisher
gcloud pubsub subscriptions add-iam-policy-binding "$PUSH_SUB" \
  --member="serviceAccount:$PUBSUB_AGENT" --role=roles/pubsub.subscriber

echo "Done. Cloud Run URL: $RUN_URL"
echo "DB password (for psql verification): $DB_PASS"
