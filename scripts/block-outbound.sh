#!/bin/bash
# Sets the firewall rules for the containers. Safe to run at any time.
# Run by bootstrap-mde.sh, restart.sh, export-db.sh and clean-failed-export.sh.
#
# Outbound: stops the containers from opening connections to anything outside this machine,
# so a copy of a real database cannot send email or call CaseCenter and other live systems.
# Set ALLOW_OUTBOUND=true in .env to allow it. The one exception is the database in
# EXPORT_CONNECT, which export-db.sh reads from.
#
# Inbound: if INBOUND_ALLOW is set in .env, only those addresses can reach the published
# ports (Siebel, database, gateway). This machine itself always can. SSH is never affected.
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

CHAIN=SIEBEL-OUTBOUND
OUTBOUND=${ALLOW_OUTBOUND:-false}
INBOUND=${INBOUND_ALLOW:-}
INBOUND=${INBOUND// /}
ipt() { sudo iptables -w "$@"; }
fail() {
    echo "ERROR: the firewall rules are NOT in place: $1" >&2
    echo "Fix this before starting Siebel. If this copy may contact live systems, set ALLOW_OUTBOUND=true in .env." >&2
    exit 1
}

if [ -n "$INBOUND" ]; then
    octet='(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])'
    [[ "$INBOUND" =~ ^($octet(\.$octet){3}(/(3[0-2]|[12]?[0-9]))?(,|$))+$ && "$INBOUND" != *, ]] \
        || fail "INBOUND_ALLOW must be addresses such as 10.0.0.5 or 10.0.0.0/29, separated by commas"
fi

if [ "$OUTBOUND" = true ]; then
    echo "==> WARNING: ALLOW_OUTBOUND=true, so Siebel can contact live systems"
    if [ -z "$INBOUND" ]; then
        if command -v iptables > /dev/null || [ -x /usr/sbin/iptables ]; then
            while ipt -D DOCKER-USER -j "$CHAIN" 2>/dev/null; do :; done
            ipt -F "$CHAIN" 2>/dev/null && ipt -X "$CHAIN" || true
        fi
        exit 0
    fi
fi

# A reboot removes the rules, so Docker must not start these containers again by itself.
# restart.sh starts them and sets the rules.
for name in "$DB_HOST" "${MDE_HOSTNAME:-}"; do
    [ -n "$name" ] && docker container inspect "$name" > /dev/null 2>&1 || continue
    docker update --restart=no "$name" > /dev/null || fail "could not stop ${name} from starting after a reboot"
done

net_id=$(docker network inspect siebelnet --format '{{.Id}}' 2>/dev/null) || fail "the siebelnet network does not exist"
bridge="br-${net_id:0:12}"
[ -d "/sys/class/net/${bridge}" ] || fail "network interface ${bridge} not found on this machine"
ipt -n -L DOCKER-USER > /dev/null 2>&1 || fail "iptables has no DOCKER-USER chain"

rules=""
if [ "$OUTBOUND" != true ]; then
    echo "==> Blocking outbound connections from the containers"
    if [ -n "${EXPORT_CONNECT:-}" ]; then
        source_db=${EXPORT_CONNECT#//}
        source_db=${source_db%%/*}
        port=1521
        [[ "$source_db" != *:* ]] || port=${source_db##*:}
        db_ip=$(docker inspect "$DB_HOST" --format '{{.NetworkSettings.Networks.siebelnet.IPAddress}}' 2>/dev/null || true)
        if [ -n "$db_ip" ]; then
            for ip in $(getent ahostsv4 "${source_db%%:*}" | awk '{print $1}' | sort -u); do
                rules+="-A ${CHAIN} -s ${db_ip} -d ${ip} -p tcp --dport ${port} -j RETURN"$'\n'
                echo "    Exception: ${DB_HOST} may connect to ${ip}:${port} for exports"
            done
        fi
    fi
    rules+="-A ${CHAIN} -i ${bridge} ! -o ${bridge} -m conntrack --ctstate NEW -j REJECT"$'\n'
fi
if [ -n "$INBOUND" ]; then
    echo "==> Allowing connections to the containers only from: ${INBOUND//,/, }"
    for ip in ${INBOUND//,/ }; do
        rules+="-A ${CHAIN} -s ${ip} ! -i ${bridge} -o ${bridge} -j RETURN"$'\n'
    done
    rules+="-A ${CHAIN} ! -i ${bridge} -o ${bridge} -m conntrack --ctstate NEW -j REJECT"$'\n'
fi

# Replaces the whole chain in one step, so rules for an old network do not pile up.
sudo iptables-restore -w -n << RULES || fail "iptables rejected the rules"
*filter
:${CHAIN} - [0:0]
${rules}COMMIT
RULES
# Keep the jump first: an earlier ACCEPT or RETURN rule would bypass it.
while ipt -D DOCKER-USER -j "$CHAIN" 2>/dev/null; do :; done
ipt -I DOCKER-USER 1 -j "$CHAIN"

if [ "$OUTBOUND" != true ]; then
    # Prove it: 192.0.2.1 is reserved for documentation, so this never reaches a real machine.
    rejected() { ipt -nvxL "$CHAIN" | awk -v b="$bridge" '$3 == "REJECT" && $6 == b {print $1}'; }
    before=$(rejected)
    docker exec "$DB_HOST" timeout 5 bash -c '</dev/tcp/192.0.2.1/443' 2>/dev/null || true
    after=$(rejected)
    [ "${after:-0}" -gt "${before:-0}" ] || fail "a test connection was not stopped by the rule"
    echo "    Tested: a connection to the outside was refused."
fi
