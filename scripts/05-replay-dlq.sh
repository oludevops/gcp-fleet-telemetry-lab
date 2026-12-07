#!/usr/bin/env bash
# Replays dead-lettered messages back into the main topic, one at a time.
# Safe order: pull WITHOUT acknowledging -> republish -> acknowledge only if the republish worked.
# So if a republish fails, the message stays in the dead-letter subscription instead of being lost.
set -uo pipefail
cd "$(dirname "$0")"
source ./env.sh

REPLAYED=0
EMPTY_PULLS=0

# Stop after 3 empty pulls in a row (one empty pull can happen even when messages are waiting)
while [ "$EMPTY_PULLS" -lt 3 ]; do
  # Pull ONE message, not acknowledged yet; JSON output gives us the ackId and the base64 data
  MSG=$(gcloud pubsub subscriptions pull "$DLQ_SUB" --limit=1 --format=json)

  if [ "$(echo "$MSG" | jq 'length')" -eq 0 ]; then
    EMPTY_PULLS=$((EMPTY_PULLS + 1))
    sleep 2
    continue
  fi
  EMPTY_PULLS=0

  DATA=$(echo "$MSG" | jq -r '.[0].message.data | @base64d')   # original heartbeat JSON
  ACK_ID=$(echo "$MSG" | jq -r '.[0].ackId')                    # receipt used to acknowledge it

  # Republish to the main topic as the robot identity; acknowledge only on success
  if gcloud pubsub topics publish "$TOPIC" --impersonate-service-account="$PUB_SA" \
       --verbosity=error --message="$DATA" >/dev/null; then
    gcloud pubsub subscriptions ack "$DLQ_SUB" --ack-ids="$ACK_ID" >/dev/null 2>&1
    REPLAYED=$((REPLAYED + 1))
    echo "replayed: $DATA"
  else
    echo "publish failed, left in dead-letter queue: $DATA"
  fi
done

echo "Done. Replayed $REPLAYED message(s)."
