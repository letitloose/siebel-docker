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

rm -f /opt/oracle/dumps/impdp_siebel.log
impdp parfile=/tmp/impdp.par
rm -f /tmp/impdp.par

# Missing accounts (01917/01918/01919/01435), objects skipped for lack of privileges
# (31685) and table data that failed to load (31693). Other errors are only reported.
IMPORT_LOG=/opt/oracle/dumps/impdp_siebel.log
if ! grep -q '^Job .* completed' "$IMPORT_LOG"; then
    echo "The import did not run to completion" >> "$IMPORT_PROBLEMS"
fi
grep -E 'ORA-(01917|01918|01919|01435|31685|31693)' "$IMPORT_LOG" | grep -v 'C##' \
    | cut -c1-160 | sort | uniq -c | sort -rn | head -20 >> "$IMPORT_PROBLEMS"

echo "==> Import finished. Log: ${IMPORT_LOG}"
grep -oE 'ORA-[0-9]+' "$IMPORT_LOG" | sort | uniq -c | sort -rn
if [ -s "$IMPORT_PROBLEMS" ]; then
    echo "ERROR: the import lost data or grants:"
    cat "$IMPORT_PROBLEMS"
else
    rm -f "$IMPORT_PROBLEMS"
fi
