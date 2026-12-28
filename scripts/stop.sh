#!/bin/bash
# Graceful shutdown of all Siebel components in reverse startup order.
# Each step gets a grace period; if it times out, falls back to force kill.
# Always ends with docker compose stop regardless of what happened above.
export MSYS_NO_PATHCONV=1
set -uo pipefail

cd "$(dirname "$0")/.."
set -a; source .env; set +a

graceful_stop() {
    local label="$1"
    local grace="$2"
    local cmd="$3"
    local fallback="$4"

    echo "    Stopping ${label} (grace period: ${grace}s)..."
    # Run cmd in a subshell inside the container, backgrounded, then poll until
    # it finishes or the grace period expires. Wrapping docker compose exec in
    # `timeout` only kills the exec client, not the process inside the container.
    if docker compose exec -T mde bash -c "
        ( $cmd ) &
        CMD_PID=\$!
        i=0
        while kill -0 \$CMD_PID 2>/dev/null; do
            i=\$((i+1))
            if [ \$i -ge $grace ]; then
                kill \$CMD_PID 2>/dev/null || true
                break
            fi
            sleep 1
        done
        wait \$CMD_PID 2>/dev/null
    " 2>&1; then
        echo "    [$(date '+%H:%M:%S')] ${label} stopped cleanly."
    else
        echo "    [$(date '+%H:%M:%S')] WARNING: ${label} did not stop within ${grace}s — force killing."
        docker compose exec -T mde bash -c "$fallback" 2>/dev/null || true
    fi
}

if docker compose exec -T mde true 2>/dev/null; then
    echo "==> Disconnecting active user sessions (so graceful stop doesn't wait for them)"
    docker compose exec -T mde bash -c "
        source ~/.bash_profile 2>/dev/null
        source /siebel/mde/siebsrvr/siebenv.sh 2>/dev/null
        SRVRMGR=\"/siebel/mde/siebsrvr/bin/srvrmgr /g ${MDE_HOSTNAME}:${GW_TLS_PORT} /e ${SIEBEL_ENTERPRISE} /u ${AI_USERNAME} /p ${AI_USER_PWD}\"
        # srvrmgr output includes a multi-line banner; filter to Interactive rows only
        # (user sessions) where field 4 is a numeric TK_TASKID. Banner lines and system
        # Batch tasks are excluded. printf with exit avoids srvrmgr hanging on EOF.
        STOP_CMDS=\$(
            printf 'list sessions\nexit\n' | \$SRVRMGR 2>/dev/null \
            | grep 'Interactive' \
            | awk '\$4 ~ /^[0-9]+\$/ {print \"stop task \" \$4}'
        )
        if [ -n \"\$STOP_CMDS\" ]; then
            count=\$(echo \"\$STOP_CMDS\" | wc -l | tr -d ' ')
            echo \"    Stopping \${count} user session(s)...\"
            printf '%s\nexit\n' \"\$STOP_CMDS\" | \$SRVRMGR 2>/dev/null || true
            echo \"    Waiting 10s for sessions to clear...\"
            sleep 10
        else
            echo \"    No active user sessions.\"
        fi
    " 2>/dev/null || echo "    srvrmgr unavailable (server may not be running) — skipping."

    echo "==> Stopping Siebel Server — grace period: 90s"
    graceful_stop "Siebel Server (siebses1)" 90 \
        "source ~/.bash_profile 2>/dev/null
         source /siebel/mde/siebsrvr/siebenv.sh 2>/dev/null
         /siebel/mde/siebsrvr/bin/stop_server -e ${SIEBEL_ENTERPRISE} siebses1 2>&1 || true
         mwadm stop 2>&1 || true" \
        "pkill -9 -f '[s]iebsvc.*siebsrvr' 2>/dev/null
         mwadm stop 2>/dev/null
         pkill -9 -f '[w]atchdog.*siebsrvr' 2>/dev/null
         source ~/.bash_profile 2>/dev/null
         source /siebel/mde/siebsrvr/siebenv.sh 2>/dev/null
         timeout 30 /siebel/mde/siebsrvr/bin/stop_server -f -e ${SIEBEL_ENTERPRISE} siebses1 2>/dev/null || true"

    echo "==> Cleaning up MW Core Services (ensure watchdog.keepalive removed before container stop)"
    # mwadm stop without -f exits 2 if processes are registered, skipping the file deletion.
    # Force-kill the watchdog and delete the file now so PID recycling can't cause
    # "already running" on the next startup.
    # The [x] in each pattern stops pkill matching (and killing) the shell that runs it.
    docker compose exec -T mde bash -c '
        pkill -9 -f "[w]atchdog.*siebsrvr" 2>/dev/null || true
        pkill -9 -x mwrpcss 2>/dev/null || true
        pkill -9 -x regss 2>/dev/null || true
        rm -f /siebel/mde/siebsrvr/mw/.mw/core_data/*/watchdog.keepalive 2>/dev/null || true
    ' 2>/dev/null || true

    echo "==> Stopping Application Interface (external Tomcat) — grace period: 30s"
    graceful_stop "Application Interface" 30 \
        "source ~/.bash_profile 2>/dev/null
         source /siebel/mde/applicationcontainer_external/bin/setenv.sh 2>/dev/null
         /siebel/mde/applicationcontainer_external/bin/shutdown.sh 2>&1" \
        "pkill -9 -f '[a]pplicationcontainer_external' 2>/dev/null; true"

    echo "==> Stopping Cloud Gateway (internal Tomcat) — grace period: 30s"
    graceful_stop "Cloud Gateway" 30 \
        "source ~/.bash_profile 2>/dev/null
         source /siebel/mde/applicationcontainer_internal/bin/setenv.sh 2>/dev/null
         /siebel/mde/applicationcontainer_internal/bin/shutdown.sh 2>&1" \
        "pkill -9 -f '[a]pplicationcontainer_internal' 2>/dev/null; true"

    echo "==> Stopping Gateway Server (Name Server + ZooKeeper) — grace period: 30s"
    graceful_stop "Gateway Server" 30 \
        "source ~/.bash_profile 2>/dev/null
         source /siebel/mde/gtwysrvr/siebenv.sh 2>/dev/null
         /siebel/mde/gtwysrvr/bin/stop_ns 2>&1" \
        "pkill -9 -f '[s]iebsvc.*gtwyns' 2>/dev/null; true"
else
    echo "    MDE container not running — skipping service shutdown."
fi

echo "==> Stopping containers"
# Siebel is already down, and the container's shell ignores the stop signal, so do not wait for it.
docker compose stop -t 5 mde
# Oracle shuts down cleanly on the stop signal, but can need longer than Docker's default 10 s.
docker compose stop -t 300 oracle19c
echo "    All stopped."
