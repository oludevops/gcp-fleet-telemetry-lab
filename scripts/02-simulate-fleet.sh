#!/usr/bin/env bash
# Publishes heartbeat messages from a small simulated robot fleet.
# Usage: ./02-simulate-fleet.sh [message_count] [robot_count]
set -euo pipefail
cd "$(dirname "$0")"
source ./env.sh

COUNT=${1:-20}    # how many heartbeats to send
ROBOTS=${2:-5}    # how many distinct robots
STATUSES=(delivering idle charging returning)

for i in $(seq 1 "$COUNT"); do
  ROBOT="robot-$((i % ROBOTS))"                     # rotate through robot IDs
  BATTERY=$((RANDOM % 100))                         # random battery level 0-99
  STATUS=${STATUSES[$((RANDOM % ${#STATUSES[@]}))]} # random status
  # Publish as the robot-publisher identity (not your own user)
  gcloud pubsub topics publish "$TOPIC" --impersonate-service-account="$PUB_SA" --verbosity=error \
    --message="{\"robot_id\":\"$ROBOT\",\"battery\":$BATTERY,\"status\":\"$STATUS\"}" >/dev/null
  echo "sent $ROBOT battery=$BATTERY status=$STATUS"
done
