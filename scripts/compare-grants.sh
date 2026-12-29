#!/bin/bash
# Finds grants that accounts have in the source database (EXPORT_CONNECT in .env) but not in
# the imported copy. Data Pump can leave grants out without reporting an error.
#
#   ./scripts/compare-grants.sh           # only compare
#   ./scripts/compare-grants.sh --apply   # also add the missing grants to the copy
#
# The source is only read. Accounts, tables and roles that are not in the copy are ignored,
# and so are the accounts every Oracle database has.
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

APPLY=false
case "${1:-}" in
    "") ;;
    --apply) APPLY=true ;;
    *) sed -n '2,9s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
: "${EXPORT_CONNECT:?Set EXPORT_CONNECT in .env to the source database}"
EXPORT_USER="${EXPORT_USER:-sys}"
if [ -z "${EXPORT_PWD:-}" ]; then
    read -rsp "Password for ${EXPORT_USER} at ${EXPORT_CONNECT}: " EXPORT_PWD; echo
fi
[[ "$EXPORT_PWD" != *'"'* ]] || { echo "ERROR: EXPORT_PWD cannot contain a double quote"; exit 1; }
export APPLY EXPORT_CONNECT EXPORT_USER EXPORT_PWD

BODY=$(cat << 'SCRIPT'
set -euo pipefail
umask 077
export ORACLE_SID=${ORACLE_SID:-ORCLCDB} ORACLE_PDB_SID=ORCLPDB1
work=$(mktemp -d)
lib=/opt/oracle/scripts/setup/lib
trap 'rm -rf "$work"' EXIT
settings="set heading off feedback off pages 0 lines 4000 trimspool on define off"
copy_sql() { { echo "$settings"; cat; } | sqlplus -s / as sysdba; }
# The login is sent on standard input so the password never shows in the process list.
source_sql() { { echo "$settings"; echo "connect ${EXPORT_USER}/\"${EXPORT_PWD}\"@${EXPORT_CONNECT} as sysdba"; cat; } | sqlplus -s /nolog; }

compare() {
    copy_sql < "$lib/list-grants.sql" > "$work/copy"
    for f in source copy; do
        if grep -qE '^(ORA|SP2|TNS)-' "$work/$f" || ! grep -qx END "$work/$f"; then
            echo "ERROR: could not read the grants of the ${f}:"; grep -E '^(ORA|SP2|TNS)-' "$work/$f" | head -3; exit 1
        fi
    done
    awk -f "$lib/find-missing-grants.awk" "$work/copy" "$work/source" > "$work/missing"
}

echo "==> Reading the grants of both databases"
source_sql < "$lib/list-grants.sql" > "$work/source" || true
compare
total=$(wc -l < "$work/missing")
if [ "$total" -eq 0 ]; then echo "==> No grants are missing."; exit 0; fi

echo "==> ${total} grant(s) are missing from the copy ($(grep -c '^YES|' "$work/missing" || true) recorded as common in the source):"
# Counts only, so the output does not list people's accounts.
sed -E 's/^[A-Z]+\|GRANT //; s/ TO ".*//; s/^(.*) ON "([^"]+)"\..*/\1 on objects of \2/' "$work/missing" \
    | sort | uniq -c | sort -rn | awk 'NR <= 40 { $1 = sprintf("%7d ", $1); print } END { if (NR > 40) print "        and " NR - 40 " more kinds" }'

if [ "$APPLY" != true ]; then
    echo "==> Nothing was changed. To add them: ./scripts/compare-grants.sh --apply"; exit 0
fi
echo "==> Adding them"
cut -d'|' -f2- "$work/missing" | copy_sql > "$work/out" 2>&1 || true
grep -oE '^(ORA|SP2)-.*' "$work/out" | sort | uniq -c | head || true
compare
left=$(wc -l < "$work/missing")
if [ "$left" -gt 0 ]; then echo "ERROR: ${left} of ${total} could not be added"; exit 1; fi
echo "==> Done. All ${total} were added."
SCRIPT
)

# Lets the database container reach EXPORT_CONNECT, and nothing else outside.
./scripts/block-outbound.sh

docker exec -u oracle -e APPLY -e EXPORT_CONNECT -e EXPORT_USER -e EXPORT_PWD "$DB_HOST" \
    bash -c 'source ~/.bash_profile 2>/dev/null; exec bash -c "$0"' "$BODY"
