#!/bin/bash
# Self-contained restart: stops any running containers, clears operational
# artifacts (logs, stale IPC/state files), then starts everything fresh.
#
# Safe to run repeatedly — all steps are idempotent.
# The database lives in ORACLE_DATA_DIR on the host, not in a Docker volume.
export MSYS_NO_PATHCONV=1
set -euo pipefail

cd "$(dirname "$0")/.."
set -a; source .env; set +a

MDE_URL="https://localhost:4443/siebel/v1.0"

echo "==> Shutting down"
./scripts/stop.sh

echo "==> Preparing host volume directories for sysadmin WinSCP access"
# MDE01 may be root-owned from a previous Docker bind mount — sudo handles both cases.
# chown to the container UID so the container process can write without needing world-write.
sudo mkdir -p \
    siebel-volumes/MDE01/siebsrvr/log \
    siebel-volumes/MDE01/siebsrvr/enterprises/dev01/siebses1/log \
    siebel-volumes/MDE01/gtwysrvr/log \
    siebel-volumes/MDE01/cloudgateway/logs \
    siebel-volumes/MDE01/appinterface/logs
sudo chown -R "${SIEBEL_UID}:${SIEBEL_GID}" siebel-volumes/MDE01/
sudo chmod -R 755 siebel-volumes/MDE01/

echo "==> Starting containers"
# --no-recreate: starts stopped containers, creates new ones if they don't exist,
# but NEVER wipes an existing container's writable layer — critical because
# bootstrap-generated files (siebenv.sh, enterprises config) live there, not in the image.
docker compose up -d --no-recreate oracle19c mde

# Firewall rules are lost when the machine reboots, so set them again before Siebel starts.
./scripts/block-outbound.sh

echo "==> Waiting for Oracle to be ready — expect 1-3 min"
ora_start=$(date +%s)
until docker compose exec -T oracle19c bash -c \
    "echo 'SELECT count(*) FROM siebel.s_app_ver;' | sqlplus -s sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba" \
    2>/dev/null | grep -qE '^[[:space:]]*[1-9][0-9]*[[:space:]]*$'; do
    echo "    [$(date '+%H:%M:%S')] (+$(( $(date +%s) - ora_start ))s) Waiting for database..."
    sleep 10
done
echo "    [$(date '+%H:%M:%S')] Database ready."

echo "==> Clearing Oracle archive logs"
docker compose exec -T oracle19c bash -c \
    "rm -rf /opt/oracle/oradata/ORCLCDB/archive_logs/ 2>/dev/null || true"
echo "    Done."

echo "==> Clearing operational logs and stale IPC state"
docker compose exec -T mde bash -c '
    rm -f /siebel/mde/siebsrvr/log/*.log
    rm -f /siebel/mde/siebsrvr/enterprises/dev01/siebses1/log/*.log 2>/dev/null || true
    rm -f /siebel/mde/applicationcontainer_internal/logs/*.log \
           /siebel/mde/applicationcontainer_internal/logs/*.txt 2>/dev/null || true
    rm -f /siebel/mde/applicationcontainer_external/logs/*.log \
           /siebel/mde/applicationcontainer_external/logs/*.txt 2>/dev/null || true
    rm -f /siebel/mde/gtwysrvr/log/*.log 2>/dev/null || true
    rm -f /siebel/mde/siebsrvr/sys/osdf.*
    rm -f /siebel/mde/siebsrvr/mw/.mw/core_data/*/logs/*.log 2>/dev/null || true
    ipcs -s | grep oracle | awk "{print \$2}" | xargs -r -I{} ipcrm -s {} 2>/dev/null || true
    ipcs -m | grep oracle | awk "{print \$2}" | xargs -r -I{} ipcrm -m {} 2>/dev/null || true
'
echo "    Done."

echo "==> Starting Gateway Server (Name Server + ZooKeeper) — expect ~20 s"
docker compose exec -T --workdir /config mde bash ./start_01_gateway.sh
echo "    Waiting for ZooKeeper (port 2322) to accept connections..."
zk_start=$(date +%s)
until docker compose exec -T mde bash -c \
    'echo "" > /dev/tcp/localhost/2322' 2>/dev/null; do
    echo "    [$(date '+%H:%M:%S')] (+$(( $(date +%s) - zk_start ))s) ZooKeeper not yet listening..."
    sleep 5
done
echo "    [$(date '+%H:%M:%S')] Gateway ready (ZooKeeper up on port 2322)."

echo "==> Starting internal Tomcat (Cloud Gateway) — expect ~45 s"
docker compose exec -T --workdir /config mde bash ./start_ai_internal.sh
echo "    Waiting for Cloud Gateway management port (5090) to accept connections..."
cg_start=$(date +%s)
until docker compose exec -T mde bash -c \
    'echo "" > /dev/tcp/localhost/5090' 2>/dev/null; do
    echo "    [$(date '+%H:%M:%S')] (+$(( $(date +%s) - cg_start ))s) Cloud Gateway not yet listening..."
    sleep 5
done
echo "    [$(date '+%H:%M:%S')] Cloud Gateway up."

echo "==> Starting Siebel Server — expect ~30 s"
# gtwysrvr may auto-start siebsvc from autostart=yes ZK state (written by stop_server -f
# in stop.sh's force-kill path). That's fine — if siebsvc is already running we just use
# it. start_server will say "already running" and exit 0; we verify the process exists.
echo "    Launching Siebel Server (no-op if already auto-started by gtwysrvr)..."
docker compose exec -T --workdir /config mde bash ./start_02_siebsrvr.sh
# The [s] stops pgrep matching the shell that runs it, which would always look like success.
siebsvc_running() {
    docker compose exec -T mde pgrep -f '[s]iebsvc.*siebsrvr' 2>/dev/null | head -1 | tr -d '[:space:]'
}
siebsvc_stopped() {
    echo "    ERROR: the Siebel Server process is not running, so waiting will not help."
    echo "    Check the logs before restarting (a restart deletes them):"
    echo "      docker compose exec mde bash -c 'ls -lt /siebel/mde/siebsrvr/log; tail -50 /siebel/mde/siebsrvr/log/*.log'"
    exit 1
}
echo "    Verifying siebsvc stays up for 20 s..."
sleep 20
siebsvc_pid=$(siebsvc_running || true)
[ -n "$siebsvc_pid" ] || siebsvc_stopped
echo "    siebsvc is running (PID ${siebsvc_pid})."

echo "==> Starting external Tomcat (Application Interface) — expect ~45 s"
docker compose exec -T --workdir /config mde bash ./start_ai_external.sh
echo "    Waiting for Application Interface HTTPS port (4443) to accept connections..."
ai_start=$(date +%s)
until curl -sk --max-time 5 -o /dev/null -w '%{http_code}' \
    "https://localhost:4443/" 2>/dev/null | grep -qE '^[0-9]'; do
    echo "    [$(date '+%H:%M:%S')] (+$(( $(date +%s) - ai_start ))s) Application Interface not yet listening..."
    sleep 5
done
echo "    [$(date '+%H:%M:%S')] Application Interface up."

echo "==> Waiting for Cloud Gateway API to be ready (end-to-end check) — expect ~30 s"
cgapi_start=$(date +%s)
until [ "$(curl -sk --max-time 10 -o /dev/null -w '%{http_code}' \
    "${MDE_URL}/cginfo" --user "${AI_USERNAME}:${AI_USER_PWD}")" = "200" ]; do
    echo "    [$(date '+%H:%M:%S')] (+$(( $(date +%s) - cgapi_start ))s) Cloud Gateway API not yet responding..."
    sleep 10
done
echo "    [$(date '+%H:%M:%S')] Cloud Gateway API ready."

echo "==> Warming Oracle buffer cache in background (5-15 min)"
./scripts/warmup-db.sh &

echo "==> Waiting for Object Managers to initialise — expect 3-5 min"
om_wait_start=$(date +%s)
om_warned=0
while true; do
    # The bare app URL always returns a static JS bootstrap page (200, never useful).
    # ?SWECmd=Start actually hits an OM. When an OM is ready it returns the Open UI
    # login page whose body has class "siebui-login-body". Error/loading pages don't.
    http_out=$(curl -sk --max-time 30 -w '\n%{http_code}' \
        "https://localhost:4443/siebel/app/publicsector/${SIEBEL_PRIMARY_LANG}?SWECmd=Start" 2>/dev/null)
    status=$(printf '%s' "$http_out" | tail -n1)
    body=$(printf '%s' "$http_out" | head -n -1)
    if [ "$status" = "200" ] && echo "$body" | grep -qi "siebui-login-body"; then
        break
    fi
    [ -n "$(siebsvc_running || true)" ] || siebsvc_stopped
    elapsed=$(( $(date +%s) - om_wait_start ))
    mins=$(( elapsed / 60 ))
    secs=$(( elapsed % 60 ))
    echo "    [$(date '+%H:%M:%S')] (+${mins}m${secs}s) HTTP ${status} — OMs still initialising..."
    if [ "$om_warned" -eq 0 ] && [ "$elapsed" -gt 600 ]; then
        echo "    WARNING: OMs still not ready after 10 min — expected 3-5 min."
        echo "    Check if Siebel Server is still alive:"
        echo "      docker compose exec mde bash -c 'ps aux | grep siebsrvr | grep -v grep'"
        om_warned=1
    fi
    sleep 15
done
echo "    [$(date '+%H:%M:%S')] Object managers ready."

echo "==> Triggering Web Tools Object Manager initialisation in background (10-20 min)"
curl -sk --max-time 1200 \
    "https://localhost:4443/siebel/app/webtools/${SIEBEL_PRIMARY_LANG}" \
    > /dev/null 2>&1 &
echo "    Web Tools will be warm by the time you need it."

echo "==> Siebel is up:"
echo "    https://localhost:4443/siebel/app/publicsector/${SIEBEL_PRIMARY_LANG}"
echo "    Login: ${AI_USERNAME} / (value of AI_USER_PWD in .env)"
