# Adds the grants listed by export-db.sh that the imported database lacks. Data Pump can
# leave grants out without reporting an error. Sourced by the setup scripts.
#   restore_missing_grants LIST     returns 1 if some could not be added
restore_missing_grants() (
    umask 077
    lib=/opt/oracle/scripts/setup/lib
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    copy_sql() { { echo "SET HEADING OFF FEEDBACK OFF PAGES 0 LINES 4000 TRIMSPOOL ON DEFINE OFF"; cat; } | ORACLE_PDB_SID=ORCLPDB1 sqlplus -s / as sysdba; }
    find_missing() {
        copy_sql < "$lib/list-grants.sql" > "$work/copy"
        if ! grep -qx END "$work/copy"; then
            echo "ERROR: could not read the grants of this database"; grep -E '^(ORA|SP2)-' "$work/copy" | head -3; return 1
        fi
        awk -f "$lib/find-missing-grants.awk" "$work/copy" "$1" > "$work/missing"
    }
    find_missing "$1" || exit 1
    total=$(wc -l < "$work/missing")
    if [ "$total" -eq 0 ]; then echo "    no grants to restore"; exit 0; fi
    cut -d'|' -f2- "$work/missing" | copy_sql > "$work/out" 2>&1
    find_missing "$1" || exit 1
    left=$(wc -l < "$work/missing")
    echo "    restored $((total - left)) of ${total} missing grant(s)"
    [ "$left" -eq 0 ] && exit 0
    grep -oE '^(ORA|SP2)-.*' "$work/out" | sort | uniq -c | head
    exit 1
)
