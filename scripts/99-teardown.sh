#!/usr/bin/env bash
# Deletes what the lab created, resource by resource. Cloud SQL is the only part with a real hourly cost.
#
# Simplest alternative: if the project was created only for this lab, delete the whole project instead.
# That also removes the alert policy, notification channel, Artifact Registry images and Cloud Build
# source uploads, which this script does not touch:
#     gcloud projects delete "$PROJECT_ID"
set -uo pipefail   # no -e: keep going if something was already deleted
cd "$(dirname "$0")"
source ./env.sh

gcloud sql instances delete "$SQL_INSTANCE" --quiet
gcloud run services delete "$SERVICE" --quiet
gcloud pubsub subscriptions delete "$PUSH_SUB" "$DLQ_SUB" --quiet
gcloud pubsub topics delete "$TOPIC" "$DLQ_TOPIC" --quiet
gcloud secrets delete db-pass --quiet
# Remove the project-level Cloud SQL binding before deleting the account that holds it
gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:$RUN_SA" --role=roles/cloudsql.client --condition=None >/dev/null
gcloud iam service-accounts delete "$RUN_SA" --quiet
gcloud iam service-accounts delete "$INVOKER_SA" --quiet
gcloud iam service-accounts delete "$PUB_SA" --quiet
echo "Teardown complete. Alert policy, notification channel and Artifact Registry images remain (see note at top)."
