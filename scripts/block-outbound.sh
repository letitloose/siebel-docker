#!/bin/bash
# Stops the containers from opening connections to anything outside this machine, so a
# copy of a real database cannot send email or call CaseCenter and other live systems.
# Browsers and other clients can still connect in.
#
# Run by bootstrap-mde.sh, restart.sh and export-db.sh. Safe to run at any time.
# Set ALLOW_OUTBOUND=true in .env to remove the block.
#
# The one exception is the database in EXPORT_CONNECT, which export-db.sh reads from.
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

CHAIN=SIEBEL-OUTBOUND
ipt() { sudo iptables -w "$@"; }
fail() {
    echo "ERROR: outbound connections are NOT blocked: $1" >&2
    echo "Fix this before starting Siebel. If this copy may contact live systems, set ALLOW_OUTBOUND=true in .env." >&2
    exit 1
}

if [ "${ALLOW_OUTBOUND:-false}" = true ]; then
    if command -v iptables > /dev/null || [ -x /usr/sbin/iptables ]; then
        while ipt -D DOCKER-USER -j "$CHAIN" 2>/dev/null; do :; done
        ipt -F "$CHAIN" 2>/dev/null && ipt -X "$CHAIN" || true
    fi
    echo "==> WARNING: ALLOW_OUTBOUND=true, so Siebel can contact live systems"
    exit 0
fi

echo "==> Blocking outbound connections from the containers"
net_id=$(docker network inspect siebelnet --format '{{.Id}}' 2>/dev/null) || fail "the siebelnet network does not exist"
bridge="br-${net_id:0:12}"
[ -d "/sys/class/net/${bridge}" ] || fail "network interface ${bridge} not found on this machine"
ipt -n -L DOCKER-USER > /dev/null 2>&1 || fail "iptables has no DOCKER-USER chain"

allow=""
if [ -n "${EXPORT_CONNECT:-}" ]; then
    source_db=${EXPORT_CONNECT#//}
    source_db=${source_db%%/*}
    port=1521
    [[ "$source_db" != *:* ]] || port=${source_db##*:}
    db_ip=$(docker inspect "$DB_HOST" --format '{{.NetworkSettings.Networks.siebelnet.IPAddress}}' 2>/dev/null || true)
    if [ -n "$db_ip" ]; then
        for ip in $(getent ahostsv4 "${source_db%%:*}" | awk '{print $1}' | sort -u); do
            allow+="-A ${CHAIN} -s ${db_ip} -d ${ip} -p tcp --dport ${port} -j RETURN"$'\n'
            echo "    Exception: ${DB_HOST} may connect to ${ip}:${port} for exports"
        done
    fi
fi

# Replaces the whole chain in one step, so rules for an old network do not pile up.
sudo iptables-restore -w -n << RULES || fail "iptables rejected the rules"
*filter
:${CHAIN} - [0:0]
${allow}-A ${CHAIN} -i ${bridge} ! -o ${bridge} -m conntrack --ctstate NEW -j REJECT
COMMIT
RULES
# Keep the jump first: an earlier ACCEPT or RETURN rule would bypass it.
while ipt -D DOCKER-USER -j "$CHAIN" 2>/dev/null; do :; done
ipt -I DOCKER-USER 1 -j "$CHAIN"

# Prove it: 192.0.2.1 is reserved for documentation, so this never reaches a real machine.
rejected() { ipt -nvxL "$CHAIN" | awk '$3 == "REJECT" {print $1}'; }
before=$(rejected)
docker exec "$DB_HOST" timeout 5 bash -c '</dev/tcp/192.0.2.1/443' 2>/dev/null || true
after=$(rejected)
[ "${after:-0}" -gt "${before:-0}" ] || fail "a test connection was not stopped by the rule"
echo "    Tested: a connection to the outside was refused."
