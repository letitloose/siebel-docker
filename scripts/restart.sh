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

MDE_URL="https://localhost:4443/siebel/v1.0"
APP_URL="https://localhost:4443/siebel/app/publicsector/${SIEBEL_PRIMARY_LANG}"
REGISTRY_PORT="${GW_REGISTRY_PORT:-2322}"
GATEWAY_PORT="${GW_TLS_PORT:-2320}"
BROKER_PORT=2321    # SCBPort in bootstrap-mde.sh
LOGS=siebel-volumes/MDE01
LOG_DIRS=(
    siebsrvr/log
    siebsrvr/enterprises/dev01/siebses1/log
    gtwysrvr/log
    cloudgateway/logs
    appinterface/logs
)

trap 'echo "ERROR: restart.sh stopped unexpectedly at line ${LINENO}." >&2' ERR

now() { date '+%H:%M:%S'; }

fail() {
    echo "ERROR: $1" >&2
    [ -z "${2:-}" ] || echo "    Logs: $2" >&2
    echo "    Running restart.sh again moves these logs to ${LOGS}/previous/." >&2
    exit 1
}

# wait_for LABEL LIMIT_SECONDS LOGS CHECK [ARGS...]: runs CHECK until it succeeds.
wait_for() {
    local label=$1 limit=$2 logs=$3 start elapsed
    shift 3
    start=$(date +%s)
    until "$@"; do
        elapsed=$(( $(date +%s) - start ))
        [ "$elapsed" -lt "$limit" ] || fail "${label} was not ready after ${limit}s." "$logs"
        echo "    [$(now)] (+${elapsed}s) Waiting for ${label}..."
        sleep 5
    done
    echo "    [$(now)] ${label} ready (+$(( $(date +%s) - start ))s)."
}

port_open() {
    docker compose exec -T mde timeout 5 bash -c "</dev/tcp/${MDE_HOSTNAME}/$1" 2>/dev/null
}

db_ready() {
    docker compose exec -T oracle19c bash -c \
        "echo 'SELECT count(*) FROM siebel.s_app_ver;' | timeout 30 sqlplus -s -L sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
        2>/dev/null | grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$'
}

gateway_api_ready() {
    [ "$(curl -sk --max-time 10 -o /dev/null -w '%{http_code}' \
        "${MDE_URL}/cginfo" --user "${AI_USERNAME}:${AI_USER_PWD}")" = "200" ]
}

# The [s] stops pgrep matching a shell that has this pattern on its own command line.
siebsrvr_running() {
    docker compose exec -T mde pgrep -f '[s]iebsvc.*siebsrvr' > /dev/null 2>&1
}

# Returns 0 once the server accepts connections, 1 if its process has gone.
# A failed start takes about 30 s to exit, so a missing process only counts after that.
siebsrvr_came_up() {
    local start elapsed
    start=$(date +%s)
    while true; do
        elapsed=$(( $(date +%s) - start ))
        if port_open "$BROKER_PORT"; then
            echo "    [$(now)] Siebel Server accepting connections (+${elapsed}s)."
            return 0
        fi
        if [ "$elapsed" -ge 40 ] && ! siebsrvr_running; then
            return 1
        fi
        [ "$elapsed" -lt 600 ] || fail "the Siebel Server is running but not accepting connections after 600s." "${LOGS}/siebsrvr/log/"
        echo "    [$(now)] (+${elapsed}s) Waiting for the Siebel Server..."
        sleep 5
    done
}

# The bare app URL always returns a static page with status 200. ?SWECmd=Start reaches an
# Object Manager, which returns the login page (class "siebui-login-body") once it is ready.
login_page_ready() {
    local out
    out=$(curl -sk --max-time 60 "${APP_URL}?SWECmd=Start" 2>/dev/null) || return 1
    grep -qi "siebui-login-body" <<< "$out"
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
docker compose exec -T --workdir /config mde bash ./start_02_siebsrvr.sh
if ! siebsrvr_came_up; then
    echo "    [$(now)] The Siebel Server stopped during startup. Its log:"
    docker compose exec -T mde bash -c 'tail -n 20 /siebel/mde/siebsrvr/log/siebel.log' || true
    echo "    Trying once more..."
    docker compose exec -T --workdir /config mde bash ./start_02_siebsrvr.sh
    siebsrvr_came_up || fail "the Siebel Server stopped during startup twice." "${LOGS}/siebsrvr/log/"
fi

echo "==> Starting external Tomcat (Application Interface) — expect ~45 s"
docker compose exec -T --workdir /config mde bash ./start_ai_external.sh
wait_for "Application Interface and gateway API" 600 "${LOGS}/appinterface/logs/" gateway_api_ready

echo "==> Warming Oracle buffer cache in background (5-15 min)"
warmup_log=$(mktemp "${TMPDIR:-/tmp}/siebel-warmup.XXXXXX")
nohup ./scripts/warmup-db.sh > "$warmup_log" 2>&1 < /dev/null &
echo "    Progress: ${warmup_log}"

echo "==> Waiting for Object Managers to initialise — expect 3-5 min"
login_or_dead() {
    login_page_ready && return 0
    siebsrvr_running || fail "the Siebel Server stopped while the Object Managers were starting." "${LOGS}/siebsrvr/"
    return 1
}
wait_for "login page" 2700 "${LOGS}/siebsrvr/enterprises/dev01/siebses1/log/" login_or_dead

echo "==> Triggering Web Tools Object Manager initialisation in background (10-20 min)"
nohup curl -sk --max-time 1200 "https://localhost:4443/siebel/app/webtools/${SIEBEL_PRIMARY_LANG}" \
    > /dev/null 2>&1 < /dev/null &

echo "==> Siebel is up:"
echo "    ${APP_URL}"
echo "    Login: ${AI_USERNAME} / (value of AI_USER_PWD in .env)"
