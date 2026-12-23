#!/bin/bash
# Runs once after 01-setup.sql, during first-start DB creation.
# Imports a full PDB dump placed in ./data/dumps/.
#
# Users, roles and grants come from the dump with their production password
# hashes — no weak passwords are created by the setup script.
#
# SIEBEL_DATA_JCBAUSHEMA (analytics schema) is not needed to run the app and
# is not pre-created; any objects referencing it are remapped to SIEBEL_DATA.

DUMP_FILE="${DUMP_FILE}"

# For multi-file dumps (%U pattern), check that the first file exists
FIRST_FILE="${DUMP_FILE//%U/01}"
if [ ! -f "/opt/oracle/dumps/${FIRST_FILE}" ]; then
    echo "ERROR: Dump file not found: /opt/oracle/dumps/${FIRST_FILE}"
    echo "Place the dump file(s) in ./data/dumps/ and recreate the container."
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

impdp parfile=/tmp/impdp.par

echo "Import finished. Log: /opt/oracle/dumps/impdp_siebel.log"
