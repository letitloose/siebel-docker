#!/bin/bash
# Runs once after 02-create-missing-accounts.sh, during first-start DB creation.
# Imports a full PDB dump placed in ./data/dumps/.
#
# SIEBEL_DATA_JCBAUSHEMA (analytics schema) is not needed to run the app and
# is not pre-created; any objects referencing it are remapped to SIEBEL_DATA.

DUMP_FILE="${DUMP_FILE}"

# For multi-file dumps (%U pattern), check that the first file exists
FIRST_FILE="${DUMP_FILE//%U/01}"
if [ ! -f "/opt/oracle/dumps/${FIRST_FILE}" ]; then
    echo "ERROR: Dump file not found: /opt/oracle/dumps/${FIRST_FILE}"
    echo "Place the dump file(s) in ./data/dumps/ and run scripts/reset.sh."
    echo "Dump file not found: ${FIRST_FILE}" >> "$IMPORT_PROBLEMS"
    return 1
fi

echo "Starting full PDB import from ${DUMP_FILE} ..."

# Use a parfile to avoid shell quoting issues with special characters in the password
cat > /tmp/impdp.par << EOF
USERID='sys/"${ORACLE_PWD}"@//localhost:1521/ORCLPDB1 as sysdba'
FULL=Y
EXCLUDE=TABLESPACE
REMAP_TABLESPACE=SIEBEL_DATA_JCBAUSHEMA:SIEBEL_DATA
REMAP_TABLESPACE=SIEBEL_ETL_DATA:SIEBEL_DATA
DIRECTORY=siebel_dumps
DUMPFILE=${DUMP_FILE}
LOGFILE=impdp_siebel.log
PARALLEL=${IMPORT_PARALLEL:-1}
EOF

# Tables in a tablespace that does not exist here would be skipped, so put them in SIEBEL_DATA.
SAVED_GRANTS="/opt/oracle/dumps/${DUMP_FILE%_%U.dmp}_grants.sql"
if [ -s "$SAVED_GRANTS" ]; then
    sqlplus -s "sys/\"${ORACLE_PWD}\"@//localhost:1521/ORCLPDB1 as sysdba" > /tmp/tablespaces << 'SQL'
SET HEADING OFF FEEDBACK OFF PAGES 0 TRIMSPOOL ON
SELECT tablespace_name FROM dba_tablespaces;
SQL
    sed -n 's/^-- TABLESPACE "\(.*\)"$/\1/p' "$SAVED_GRANTS" | grep -vxF -f /tmp/tablespaces \
        | grep -vxE 'SIEBEL_DATA_JCBAUSHEMA|SIEBEL_ETL_DATA' | while IFS= read -r ts; do
        echo "    Tablespace ${ts} does not exist here; using SIEBEL_DATA"
        echo "REMAP_TABLESPACE=${ts}:SIEBEL_DATA" >> /tmp/impdp.par
    done
    rm -f /tmp/tablespaces
fi

rm -f /opt/oracle/dumps/impdp_siebel.log
impdp parfile=/tmp/impdp.par
rm -f /tmp/impdp.par

# Everything that was not imported counts as a problem, except accounts and profiles of
# the container root (C##), which cannot exist in a PDB. "Already exists" (31684) and
# "compilation warnings" (39082) lose nothing. Neither do grants that involve an account
# left out of the export.
IMPORT_LOG=/opt/oracle/dumps/impdp_siebel.log
if ! grep -q '^Job .* completed' "$IMPORT_LOG"; then
    echo "The import did not run to completion" >> "$IMPORT_PROBLEMS"
fi
# Data Pump can refuse a dump and still report "successfully completed".
if ! grep -q '^\. \. imported' "$IMPORT_LOG"; then
    echo "No tables were imported. $(grep '^ORA-' "$IMPORT_LOG" | head -3 | tr '\n' ' ')" >> "$IMPORT_PROBLEMS"
fi
touch "$LEFT_OUT"
awk '
    FILENAME == ARGV[1] { left_out[$0]; next }
    function expected(line,   word, i, n) {
        n = split(line, word, /[^A-Za-z0-9_$#]+/)
        for (i = 1; i <= n; i++) if (word[i] in left_out) return 1
        return line ~ /C##/
    }
    function count(what) { n[what]++ }
    # The line after ORA-39083 gives the reason; the rest of that message adds nothing.
    failed != "" { if (!expected($0)) count(failed " not created: " substr($0, 1, 110)); failed = ""; same = 1; next }
    same && /^ORA-/ && !/^ORA-(39|31)/ { next }
    { same = 0 }
    /^ORA-/ && /C##/ { next }
    /^ORA-39083/ { failed = $0; sub(/^.*Object type /, "", failed); sub(/[: ].*/, "", failed); next }
    /^ORA-39112/ { count("dependent objects skipped because their table or view failed"); next }
    /^ORA-(01435|01917|01918|01919|31625|31685|31693|39171|39126|39014|39029)/ { count(substr($0, 1, 160)) }
    END { for (w in n) printf "%7d %s\n", n[w], w }
' "$LEFT_OUT" "$IMPORT_LOG" | sort -rn | head -40 >> "$IMPORT_PROBLEMS"

PERMISSIONS="/opt/oracle/dumps/${DUMP_FILE%_%U.dmp}_permissions.list"
if [ -s "$PERMISSIONS" ]; then
    echo "==> Restoring grants that Data Pump dropped"
    restore_missing_grants "$PERMISSIONS" || echo "Some grants could not be restored. Run scripts/compare-grants.sh to list them" >> "$IMPORT_PROBLEMS"
fi

echo "==> Import finished. Log: ${IMPORT_LOG}"
grep -oE 'ORA-[0-9]+' "$IMPORT_LOG" | sort | uniq -c | sort -rn
if [ -s "$IMPORT_PROBLEMS" ]; then
    echo "ERROR: the import lost data or grants:"
    cat "$IMPORT_PROBLEMS"
else
    rm -f "$IMPORT_PROBLEMS"
fi
