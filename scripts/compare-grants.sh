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
trap 'rm -rf "$work"' EXIT
settings="set heading off feedback off pages 0 lines 4000 trimspool on define off"
copy_sql() { { echo "$settings"; cat; } | sqlplus -s / as sysdba; }
# The login is sent on standard input so the password never shows in the process list.
source_sql() { { echo "$settings"; echo "connect ${EXPORT_USER}/\"${EXPORT_PWD}\"@${EXPORT_CONNECT} as sysdba"; cat; } | sqlplus -s /nolog; }

# A = account (kind, name, whether every Oracle database has it), O = object,
# G = grant (whether it is recorded as common, then the statement)
cat > "$work/list.sql" << 'SQL'
select 'A|USER|' || username || '|' || case when oracle_maintained = 'Y' and common = 'YES' then 'Y' else 'N' end from dba_users;
select 'A|ROLE|' || role || '|' || case when oracle_maintained = 'Y' and common = 'YES' then 'Y' else 'N' end from dba_roles;
select 'O|"' || owner || '"."' || object_name || '"' from dba_objects
where object_type in ('TABLE', 'VIEW', 'SEQUENCE', 'PACKAGE', 'PROCEDURE', 'FUNCTION', 'TYPE');
select 'G|' || common || '|GRANT ' || privilege || ' TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_sys_privs;
select 'G|' || common || '|GRANT "' || granted_role || '" TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_role_privs;
select 'G|' || common || '|GRANT ' || privilege || ' ON "' || owner || '"."' || table_name || '" TO "' || grantee || '"' || decode(grantable, 'YES', ' WITH GRANT OPTION') || ';'
from dba_tab_privs where type in ('TABLE', 'VIEW', 'SEQUENCE', 'PACKAGE', 'PROCEDURE', 'FUNCTION', 'TYPE');
select 'END' from dual;
SQL

compare() {
    copy_sql < "$work/list.sql" > "$work/copy"
    for f in source copy; do
        if grep -qE '^(ORA|SP2|TNS)-' "$work/$f" || ! grep -qx END "$work/$f"; then
            echo "ERROR: could not read the grants of the ${f}:"; grep -E '^(ORA|SP2|TNS)-' "$work/$f" | head -3; exit 1
        fi
    done
    awk -F'|' '
        NR == FNR && $1 == "A" { kind[$3] = $2; std[$3] = $4; next }
        NR == FNR && $1 == "O" { object[$2]; next }
        NR == FNR && $1 == "G" { have[$3]; next }
        NR == FNR { next }
        $1 == "A" { from[$3] = $2; next }
        $1 == "G" && !($3 in have) && !seen[$3]++ {
            split($3, side, " TO \""); who = side[2]; sub(/".*/, "", who)
            # Same name but a different kind: an account left out of the export on purpose.
            if (!(who in kind) || std[who] == "Y" || kind[who] != from[who]) next
            what = substr(side[1], 7)
            if (what ~ / ON "/) { obj = what; sub(/^.* ON /, "", obj); if (!(obj in object)) next }
            else if (what ~ /^"/) { role = what; gsub(/"/, "", role); if (!(role in kind)) next }
            print $2 "|" $3
        }' "$work/copy" "$work/source" > "$work/missing"
}

echo "==> Reading the grants of both databases"
source_sql < "$work/list.sql" > "$work/source" || true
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
