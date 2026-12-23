#!/bin/bash
export MSYS_NO_PATHCONV=1
# Full setup: chown bind mounts, build images, start the database, and bootstrap Siebel.
# Safe to re-run — all steps are idempotent.
#
# First run takes ~3 hours (DB creation ~20 min + schema import ~2 hrs + bootstrap ~35 min).
#
#   ./scripts/start.sh
#
set -euo pipefail
cd "$(dirname "$0")/.."

set -a; source .env; set +a

# Prompt for sudo once, then keep it fresh so nothing blocks hours later.
sudo -v
while sleep 60 && kill -0 $$ 2>/dev/null && sudo -n -v 2>/dev/null; do :; done &
SUDO_KEEPALIVE=$!
trap 'kill $SUDO_KEEPALIVE 2>/dev/null || true' EXIT

echo "==> Setting ownership on ${DATA_DIR:-./data}/dumps/ (Oracle process runs as uid 54321)"
sudo chown -R 54321:54321 "${DATA_DIR:-./data}/dumps/"

echo "==> Preparing Oracle data directory ${ORACLE_DATA_DIR:-./oracle-data}"
mkdir -p "${ORACLE_DATA_DIR:-./oracle-data}"
sudo chown -R 54321:54321 "${ORACLE_DATA_DIR:-./oracle-data}"

echo "==> Setting ownership on siebel-volumes/ (Siebel containers run as uid ${SIEBEL_UID})"
sudo chown -R "${SIEBEL_UID}:${SIEBEL_GID}" siebel-volumes/

echo "==> 1/2  Building Oracle Instant Client base image"
docker compose build ${BUILD_NO_CACHE:+--no-cache} instantclient

echo "==> 2/2  Building Siebel MDE (all-in-one Gateway + Server + AI)"
docker compose build ${BUILD_NO_CACHE:+--no-cache} mde

echo "==> Starting Oracle database"
echo "    First run: DB creation (~20 min) + schema import (~2 hrs)"
echo "    Subsequent runs: starts the already-provisioned database in seconds"
docker compose up -d oracle19c

echo "==> Bootstrapping Siebel (waits for database health, then configures the enterprise)"
./scripts/bootstrap-mde.sh

echo "==> Warming Oracle buffer cache in background (5-15 min)"
echo "    Cache tables will be hot before the first user logs in."
./scripts/warmup-db.sh &
