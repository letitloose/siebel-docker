#!/bin/bash
# Restarts an environment that start.sh has already built: stops everything cleanly,
# then starts each service once the one it depends on is really ready.
#
# Every wait has a time limit, and a failure names the step and the logs to read.
# Logs from the previous run are kept in siebel-volumes/MDE01/previous/.
# The database lives in ORACLE_DATA_DIR on the host and is not changed.
export MSYS_NO_PATHCONV=1
set -Eeuo pipefail

cd "$(dirname "$0")/.."
set -a; source .env; set +a

REGISTRY_PORT="${GW_REGISTRY_PORT:-2322}"
GATEWAY_PORT="${GW_TLS_PORT:-2320}"
LOG_DIRS=(
    siebsrvr/log
    siebsrvr/enterprises/dev01/siebses1/log
    gtwysrvr/log
    cloudgateway/logs
    appinterface/logs
)

trap 'echo "ERROR: restart.sh stopped unexpectedly at line ${LINENO}." >&2' ERR

source scripts/lib/siebel-health.sh
FAIL_NOTE="Running restart.sh again moves these logs to ${LOGS}/previous/."

db_ready() {
    docker compose exec -T oracle19c bash -c \
        "echo 'SELECT count(*) FROM siebel.s_user;' | timeout 30 sqlplus -s -L sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
        2>/dev/null | grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$'
}

# Ask for the password now, not after the shutdown, and keep it fresh.
sudo -v
while sleep 60 && kill -0 $$ 2>/dev/null && sudo -n -v 2>/dev/null; do :; done > /dev/null 2>&1 &
SUDO_KEEPALIVE=$!
trap 'kill $SUDO_KEEPALIVE 2>/dev/null || true' EXIT

echo "==> Shutting down"
./scripts/stop.sh

echo "==> Moving logs from the last run to ${LOGS}/previous"
sudo rm -rf "${LOGS:?}/previous"
for dir in "${LOG_DIRS[@]}"; do
    sudo mkdir -p "${LOGS}/${dir}" "${LOGS}/previous/${dir}"
    sudo find "${LOGS}/${dir}" -mindepth 1 -maxdepth 1 -type f \
        -exec mv -t "${LOGS}/previous/${dir}" {} +
done
# The containers run as this user; 755 lets sysadmins read the logs over WinSCP.
sudo chown -R "${SIEBEL_UID}:${SIEBEL_GID}" "${LOGS}/"
sudo chmod -R 755 "${LOGS}/"

echo "==> Starting containers"
# --no-recreate: the files bootstrap generated live inside the mde container, not in the
# image, so recreating it would lose the configured enterprise.
docker compose up -d --no-recreate oracle19c mde

# Firewall rules are lost when the machine reboots, so set them again before Siebel starts.
./scripts/block-outbound.sh

echo "==> Removing files left by an unclean stop"
# Nothing runs in the container yet, so these can only be leftovers.
docker compose exec -T mde bash -c '
    rm -f /siebel/mde/siebsrvr/sys/osdf.* \
          /siebel/mde/siebsrvr/mw/.mw/core_data/*/watchdog.keepalive \
          /siebel/mde/siebsrvr/mw/.mw/core_data/*/logs/*.log
'

echo "==> Waiting for Oracle — expect 1-3 min"
wait_for "database" 1200 "docker compose logs --tail 50 oracle19c" db_ready

echo "==> Starting Gateway Server (Name Server + ZooKeeper) — expect ~20 s"
docker compose exec -T --workdir /config mde bash ./start_01_gateway.sh
wait_for "gateway registry (port ${REGISTRY_PORT})" 180 "${LOGS}/gtwysrvr/log/" port_open "$REGISTRY_PORT"

echo "==> Starting internal Tomcat (Cloud Gateway) — expect ~45 s"
docker compose exec -T --workdir /config mde bash ./start_ai_internal.sh
# The Siebel Server connects to this port. Tomcat's own port opens several seconds earlier,
# before the gateway inside it is ready, so waiting for that one is not enough.
wait_for "Cloud Gateway (port ${GATEWAY_PORT})" 300 "${LOGS}/cloudgateway/logs/" port_open "$GATEWAY_PORT"

echo "==> Starting Siebel Server — expect ~1 min"
mark_server_start
docker compose exec -T --workdir /config mde bash ./start_02_siebsrvr.sh
if ! siebsrvr_came_up; then
    echo "    [$(now)] The Siebel Server stopped during startup. Its log:"
    docker compose exec -T mde bash -c 'tail -n 20 /siebel/mde/siebsrvr/log/siebel.log' || true
    echo "    Trying once more..."
    docker compose exec -T --workdir /config mde bash ./start_02_siebsrvr.sh
    siebsrvr_came_up || server_failed "the Siebel Server stopped during startup twice."
fi

echo "==> Starting external Tomcat (Application Interface) — expect ~45 s"
docker compose exec -T --workdir /config mde bash ./start_ai_external.sh
wait_for "Application Interface and gateway API" 600 "${LOGS}/appinterface/logs/" gateway_api_ready

echo "==> Warming Oracle buffer cache in background (5-15 min)"
warmup_log=$(mktemp "${TMPDIR:-/tmp}/siebel-warmup.XXXXXX")
nohup ./scripts/warmup-db.sh > "$warmup_log" 2>&1 < /dev/null &
echo "    Progress: ${warmup_log}"

echo "==> Waiting for Object Managers to initialise — expect 3-5 min"
wait_for "login page" 2700 "${SERVER_LOG_DIR}/" login_or_dead

echo "==> Triggering Web Tools Object Manager initialisation in background (10-20 min)"
nohup curl -sk --max-time 1200 "https://localhost:4443/siebel/app/webtools/${SIEBEL_PRIMARY_LANG}" \
    > /dev/null 2>&1 < /dev/null &

echo "==> Siebel is up:"
echo "    ${APP_URL}"
echo "    Login: ${AI_USERNAME} / (value of AI_USER_PWD in .env)"
