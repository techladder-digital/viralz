#!/usr/bin/env bash
# Restart the running Viralz production stack without rebuilding the image.
# Run from the repo root on the server: bash deploy/restart.sh
# For a new build (code changes), use deploy/deploy.sh instead.
set -euo pipefail

if [ ! -f secrets/postgres_password.txt ] || [ ! -f secrets/temporal_postgres_password.txt ]; then
  echo "Missing secrets/postgres_password.txt or secrets/temporal_postgres_password.txt"
  echo "(run this from the repo root on the server)"
  exit 1
fi

# docker compose needs this for the temporal service; without it Temporal starts
# with an empty password and every workflow fails.
export TEMPORAL_PG_PASSWORD
TEMPORAL_PG_PASSWORD=$(cat secrets/temporal_postgres_password.txt)

# `up -d` recreates only containers whose config drifted (e.g. temporal created
# without its password) and starts stopped ones, leaving the data stores alone.
# `restart viralz` then actually restarts the app.
echo "== Starting any stopped or changed services (no rebuild) =="
docker compose -f docker-compose.production.yaml up -d

echo "== Restarting the app container =="
docker compose -f docker-compose.production.yaml restart viralz

echo "== Waiting for Postgres to be healthy =="
until docker exec viralz-postgres pg_isready -U viralz-user -d viralz-db >/dev/null 2>&1; do
  sleep 2
done

# 401 from /api/user/self means the backend is up and answering (no session).
api_status() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 3 http://127.0.0.1:4007/api/user/self || true
}

echo "== Waiting for the backend to answer =="
for attempt in 1 2; do
  for _ in $(seq 1 45); do
    if [ "$(api_status)" = "401" ]; then
      echo "== Backend is up. Done. Check status with: docker compose -f docker-compose.production.yaml ps =="
      exit 0
    fi
    sleep 4
  done
  if [ "$attempt" = "1" ]; then
    # The backend sometimes hangs on its first start; a pm2 restart clears it.
    echo "== Backend did not answer in about 3-5 minutes - restarting backend and orchestrator =="
    docker exec viralz pm2 restart backend orchestrator || echo "!! pm2 restart failed"
  fi
done

echo "!! Backend still not answering. Check logs with: docker exec viralz pm2 logs backend --lines 100"
exit 1
