#!/usr/bin/env bash
# Incident drill: simulates a bad IAM change that stops Pub/Sub from calling Cloud Run.
# Expected: push deliveries get 403, unacked message age climbs, the backlog alert fires,
# and after 5 attempts messages land in the dead-letter topic.
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh

date -u +"Incident started at %H:%M:%S UTC"

# Remove the invoker's permission to call the service
gcloud run services remove-iam-policy-binding "$SERVICE" \
  --member="serviceAccount:$INVOKER_SA" --role=roles/run.invoker >/dev/null
gcloud run services get-iam-policy "$SERVICE" --format="yaml(bindings)"   # expect: null

./02-simulate-fleet.sh 10 5   # traffic that will now fail to deliver

cat <<'MSG'

Now watch (allow 2-5 minutes for metrics to arrive):
  - Alert policy page: oldest unacked message age climbs past 60s, alert opens, email arrives
  - Cloud Run 403s:
      gcloud logging read 'resource.type="cloud_run_revision" AND resource.labels.service_name="telemetry-ingest" AND httpRequest.status=403' \
        --freshness=15m --limit=10 --format="table(timestamp, httpRequest.status, httpRequest.userAgent)"
Then run ./04-fix.sh
MSG
