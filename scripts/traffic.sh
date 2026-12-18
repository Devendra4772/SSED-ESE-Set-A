#!/usr/bin/env bash
# Generates traffic for the dashboard and the 5xx alert demo.
#   ./scripts/traffic.sh normal   # books + orders only (2xx)
#   ./scripts/traffic.sh errors   # ~50% of /api requests return 500 -> alert fires after ~2-3 min
# BASE defaults to the Ingress URL on kind.
MODE=${1:-normal}
BASE=${BASE:-http://localhost:8080}
DURATION=${DURATION:-300}   # seconds
end=$((SECONDS + DURATION))
echo "Sending '$MODE' traffic to $BASE for ${DURATION}s (Ctrl+C to stop)"
while [ $SECONDS -lt $end ]; do
  curl -s -o /dev/null "$BASE/api/books"
  curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"bookIds":[1]}' "$BASE/api/orders"
  if [ "$MODE" = "errors" ]; then
    curl -s -o /dev/null "$BASE/api/simulate-error"
    curl -s -o /dev/null "$BASE/api/simulate-error"
  fi
  sleep 0.2
done
echo done
