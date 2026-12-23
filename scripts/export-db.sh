#!/bin/bash
# Exports a full database dump that start.sh can import.
#
#   ./scripts/export-db.sh NAME                      # local Docker database
#   ./export-db.sh NAME --pdb PDB [--dir DIRECTORY]  # on a database server, as the oracle user
#
# Writes NAME_01.dmp, NAME_02.dmp, ... Set DUMP_FILE=NAME_%U.dmp in .env to import them.
# DIRECTORY is an Oracle directory object, not a path (default DATA_PUMP_DIR).
# Set EXPORT_PARALLEL to change the number of workers (default 2).
export MSYS_NO_PATHCONV=1
set -euo pipefail

usage() { sed -n '2,9s/^# \{0,1\}//p' "$0"; exit 1; }

NAME="${1:-}"
[[ "$NAME" =~ ^[A-Za-z0-9_-]+$ ]] || usage
shift
PDB=""
DIR=DATA_PUMP_DIR
while [ $# -gt 0 ]; do
    case "$1" in
        --pdb) PDB="${2:?--pdb needs a value}"; shift 2 ;;
        --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
        *) usage ;;
    esac
done

# ORACLE_PDB_SID makes "/ as sysdba" connect to the PDB. Without it the export
# silently captures the container root instead of the Siebel database.
BODY=$(cat << 'SCRIPT'
set -euo pipefail
NAME=$1 DIR=$2 PARALLEL=$3
export ORACLE_PDB_SID=$4
con=$(printf 'set heading off feedback off pages 0\nselect sys_context(%suserenv%s,%scon_name%s) from dual;\n' "'" "'" "'" "'" | sqlplus -s / as sysdba | tr -d '[:space:]')
if [ "${con^^}" != "${ORACLE_PDB_SID^^}" ]; then
    echo "ERROR: connected to '${con}', expected PDB '${ORACLE_PDB_SID}'"; exit 1
fi
path=$(printf 'set heading off feedback off pages 0 lines 4000 trimspool on\nselect directory_path from dba_directories where directory_name = upper(%s%s%s);\n' "'" "$DIR" "'" | sqlplus -s / as sysdba | tr -d '\n' | xargs)
[ -n "$path" ] || { echo "ERROR: Oracle directory ${DIR} does not exist in ${con}"; exit 1; }
if compgen -G "${path}/${NAME}_[0-9]*.dmp" > /dev/null; then
    echo "ERROR: ${path}/${NAME}_*.dmp already exists. Choose another name."; exit 1
fi
echo "==> Exporting ${con} to ${path}/${NAME}_NN.dmp"
df -h "$path" | tail -1 | awk '{print "    Free space: " $4}'
rc=0
expdp "'/ as sysdba'" FULL=Y EXCLUDE=TABLESPACE DIRECTORY="$DIR" \
    DUMPFILE="${NAME}_%U.dmp" FILESIZE=5G LOGFILE="${NAME}_export.log" PARALLEL="$PARALLEL" \
    > /dev/null 2>&1 || rc=$?
tail -1 "${path}/${NAME}_export.log"
if [ "$rc" -ne 0 ]; then
    echo "ERROR: export finished with errors. See ${path}/${NAME}_export.log"
    grep 'ORA-' "${path}/${NAME}_export.log" | sort | uniq -c | sort -rn | head
    exit 1
fi
ls -lh "${path}/${NAME}"_*.dmp | awk '{print "    " $5 "  " $NF}'
SCRIPT
)

if [ -n "$PDB" ]; then
    bash -c "$BODY" export-db "$NAME" "$DIR" "${EXPORT_PARALLEL:-2}" "$PDB"
else
    cd "$(dirname "$0")/.."
    docker compose exec -T -u oracle oracle19c bash -c \
        'source ~/.bash_profile 2>/dev/null; exec bash -c "$0" export-db "$@"' \
        "$BODY" "$NAME" siebel_dumps "${EXPORT_PARALLEL:-2}" ORCLPDB1
fi

echo "==> Done. To import it, set DUMP_FILE=${NAME}_%U.dmp in .env"
