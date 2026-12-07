#!/usr/bin/env bash
# Recovery, in incident-response order:
#   1. look at what was dead-lettered (without acknowledging it, so nothing is lost)
#   2. fix the cause: restore the invoker permission
#   3. replay the dead-lettered messages so they reach the database
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh

echo "== 1. Dead-lettered messages (peek only, not acknowledged) =="
gcloud pubsub subscriptions pull "$DLQ_SUB" --limit=10 \
  --format="table(message.data.decode(base64), message.attributes.CloudPubSubDeadLetterSourceDeliveryCount, message.publishTime)"

echo "== 2. Restoring invoker permission =="
date -u +"Fix applied at %H:%M:%S UTC"
gcloud run services add-iam-policy-binding "$SERVICE" \
  --member="serviceAccount:$INVOKER_SA" --role=roles/run.invoker >/dev/null
gcloud run services get-iam-policy "$SERVICE" --format="yaml(bindings)"

echo "Waiting 60s for the IAM change to take effect..."
sleep 60

echo "== 3. Replaying dead-lettered messages =="
./05-replay-dlq.sh

echo "Verify in psql: SELECT count(*) FROM telemetry;"
