# Health checks shared by bootstrap-mde.sh and restart.sh. Source it after .env, from the
# repository folder. Every wait has a time limit, and a failure says why.

MDE_URL="https://localhost:4443/siebel/v1.0"
APP_URL="https://localhost:4443/siebel/app/publicsector/${SIEBEL_PRIMARY_LANG}"
BROKER_PORT=2321    # SCBPort in bootstrap-mde.sh
LOGS=siebel-volumes/MDE01
SERVER_LOG_DIR="${LOGS}/siebsrvr/enterprises/dev01/siebses1/log"
SERVER_LOG="${SERVER_LOG_DIR}/dev01.siebses1.log"
SERVER_START=""     # set by mark_server_start; older log lines are ignored
FAIL_NOTE=""        # extra line printed by fail
NORMAL_ERRORS='SCC-000(18|25)|SCM-00028|NET-(01568|0103[34])|DAT-00(222|367|144)|SVR-(09016|0101[45]|03005)|SCB-000(11|13)|CSO-09100|SVC-00208|ADM-(02040|09217)|SMA-00146|OMS-00203|GEN-(00001|09603)|UIF-00401|CSR-00418'
WAIT_DETAIL=""      # what a check last saw, shown while waiting

now() { date '+%H:%M:%S'; }

fail() {
    echo "ERROR: $1" >&2
    [ -z "${2:-}" ] || echo "    Logs: $2" >&2
    [ -z "$FAIL_NOTE" ] || echo "    ${FAIL_NOTE}" >&2
    exit 1
}

# wait_for LABEL LIMIT_SECONDS LOGS CHECK [ARGS...]: runs CHECK until it succeeds.
wait_for() {
    local label=$1 limit=$2 logs=$3 start elapsed
    shift 3
    start=$(date +%s)
    WAIT_DETAIL=""
    until "$@"; do
        elapsed=$(( $(date +%s) - start ))
        [ "$elapsed" -lt "$limit" ] || fail "${label} was not ready after ${limit}s${WAIT_DETAIL:+ (${WAIT_DETAIL})}." "$logs"
        echo "    [$(now)] (+${elapsed}s) Waiting for ${label}${WAIT_DETAIL:+ (${WAIT_DETAIL})}..."
        sleep "${WAIT_INTERVAL:-5}"
    done
    echo "    [$(now)] ${label} ready (+$(( $(date +%s) - start ))s)."
}

port_open() {
    docker compose exec -T mde timeout 5 bash -c "</dev/tcp/${MDE_HOSTNAME}/$1" 2>/dev/null
}

gateway_api_ready() {
    local code
    code=$(curl -sk --max-time 10 -o /dev/null -w '%{http_code}' \
        "${MDE_URL}/cginfo" --user "${AI_USERNAME}:${AI_USER_PWD}") || true
    WAIT_DETAIL="HTTP ${code}"
    [ "$code" = 200 ]
}

# The bare app URL always returns a static page with status 200. ?SWECmd=Start reaches an
# Object Manager, which returns the login page (class "siebui-login-body") once it is ready.
login_page_ready() {
    local out
    out=$(curl -sk --max-time 60 -w '\n%{http_code}' "${APP_URL}?SWECmd=Start" 2>/dev/null) || true
    WAIT_DETAIL="HTTP ${out##*$'\n'}"
    [ "${out##*$'\n'}" = 200 ] && grep -qi "siebui-login-body" <<< "$out"
}

# The [s] stops pgrep matching a shell that has this pattern on its own command line.
siebsrvr_running() {
    docker compose exec -T mde pgrep -f '[s]iebsvc.*siebsrvr' > /dev/null 2>&1
}

# Call just before the Siebel Server starts. Uses the container's clock, as its logs do.
mark_server_start() {
    SERVER_START=$(docker compose exec -T mde date '+%F %T')
}

# Prints "COUNT COMPONENT REASON" for every component whose process crashed since the start.
crashed_components() {
    [ -r "$SERVER_LOG" ] || return 0
    awk -F'\t' -v since="$SERVER_START" '
        $2 == "ProcessExit" && $5 >= since && /exited with error|received signal/ {
            name = $6; gsub(/ /, "", name)
            reason = $0; sub(/.*exited with error[ -]*/, "", reason); sub(/\r$/, "", reason)
            count[name]++; why[name] = reason
        }
        END { for (n in count) print count[n], n, why[n] }' "$SERVER_LOG" | sort -k2
}

# Siebel restarts a crashed process, so one crash can be harmless. Three crashes of a
# component that the login page depends on are not.
crash_loop() {
    crashed_components | awk -v om="PSCcObjMgr_${SIEBEL_PRIMARY_LANG}" '
        $1 >= 3 && ($2 == "SCBroker" || $2 == "SRBroker" || $2 == "SvrTaskPersist" ||
                    $2 == "SvrTblCleanup" || $2 == om) { print $2; exit }'
}

# Shows why Siebel failed: crashed components, then the errors that are not normal at startup.
show_server_problems() {
    local crashes errors
    crashes=$(crashed_components)
    if [ -n "$crashes" ]; then
        echo "    Components that crashed:"
        awk '{ n = $1; c = $2; $1 = $2 = ""; printf "      %s, %d time(s): %s\n", c, n, $0 }' <<< "$crashes"
    fi
    # Left out: errors that a healthy server also logs while it starts.
    errors=$(find "${LOGS}/siebsrvr/log" "$SERVER_LOG_DIR" -maxdepth 1 -name '*.log' -exec cat {} + 2>/dev/null \
        | awk -F'\t' -v since="$SERVER_START" '$5 >= since && /SBL-|ORA-/ && $2 != "ProcessExit"' \
        | grep -vE "SBL-(${NORMAL_ERRORS})" | sort -s -t $'\t' -k5,5 \
        | grep -oE '(SBL|ORA)-.*' | tr -d '\r' | cut -c1-200 | awk '!seen[$0]++' | head -8) || true
    if [ -n "$errors" ]; then
        echo "    First errors in the logs:"
        sed 's/^/      /' <<< "$errors"
    fi
    [ -n "${crashes}${errors}" ] || echo "    The logs do not say why."
}

server_failed() {
    show_server_problems >&2
    fail "$1" "${SERVER_LOG_DIR}/ and ${LOGS}/siebsrvr/log/"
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
        [ "$elapsed" -lt 600 ] || server_failed "the Siebel Server is running but not accepting connections after 600s."
        echo "    [$(now)] (+${elapsed}s) Waiting for the Siebel Server..."
        sleep 5
    done
}

# For wait_for: succeeds when the login page works, and stops the script if Siebel has died.
login_or_dead() {
    local looping
    login_page_ready && return 0
    # Look twice, so that one failed docker command does not count as a dead server.
    if ! siebsrvr_running && sleep 5 && ! siebsrvr_running; then
        server_failed "the Siebel Server stopped while the Object Managers were starting."
    fi
    looping=$(crash_loop)
    [ -z "$looping" ] || server_failed "${looping} keeps crashing, so Siebel will not become ready."
    return 1
}
