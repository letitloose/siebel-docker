#!/bin/bash
# Deletes the dump files a failed export-db.sh run left on the source database server.
# Works over the database connection, so no login to that server is needed.
#
#   ./scripts/clean-failed-export.sh NAME
#
# NAME is the name given to export-db.sh. Uses EXPORT_CONNECT, EXPORT_USER and EXPORT_DIR
# from .env. Lists the files and asks before deleting, and only touches NAME_NN.dmp.
export MSYS_NO_PATHCONV=1
set -euo pipefail

NAME="${1:-}"
if [ $# -ne 1 ] || [[ ! "$NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]]; then
    sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 1
fi
cd "$(dirname "$0")/.."
set -a; source .env; set +a
: "${EXPORT_CONNECT:?Set EXPORT_CONNECT in .env}"
EXPORT_USER="${EXPORT_USER:-sys}"
DIR="${EXPORT_DIR:-DATA_PUMP_DIR}"
[[ "$DIR" =~ ^[A-Za-z0-9_\$#]+$ ]] || { echo "ERROR: EXPORT_DIR must be the name of an Oracle directory"; exit 1; }
if [ -z "${EXPORT_PWD:-}" ]; then
    read -rsp "Password for ${EXPORT_USER} at ${EXPORT_CONNECT}: " EXPORT_PWD; echo
fi
[[ "$EXPORT_PWD" != *'"'* ]] || { echo "ERROR: EXPORT_PWD cannot contain a double quote"; exit 1; }

# Lets the container reach EXPORT_CONNECT, and nothing else outside.
./scripts/block-outbound.sh

# The login is sent on standard input so the password never shows in the process list.
source_sql() {
    { echo "set define off heading off feedback off pages 0 lines 300 trimspool on"
      echo "whenever sqlerror exit failure"
      echo "connect ${EXPORT_USER}/\"${EXPORT_PWD}\"@${EXPORT_CONNECT} as sysdba"
      echo "set serveroutput on"    # connecting resets this, so it must come after
      cat
    } | docker compose exec -T oracle19c sqlplus -s -L /nolog
}

# each_file ACTION: runs the PL/SQL statements in ACTION for every NAME_NN.dmp that exists.
each_file() {
    source_sql << SQL
declare e boolean; l number; b binary_integer; f varchar2(200); n number := 0;
begin
  for i in 1..99 loop
    f := '${NAME}_' || to_char(i, 'fm00') || '.dmp';
    utl_file.fgetattr(upper('${DIR}'), f, e, l, b);
    if e then n := n + 1; $1 end if;
  end loop;
  dbms_output.put_line('COUNT ' || n);
end;
/
prompt FINISHED
SQL
}
check() {
    grep -qx FINISHED <<< "$1" && ! grep -qE '^(ORA|SP2|PLS)-' <<< "$1" && return
    echo "ERROR: $2:"; grep -E '(ORA|SP2|PLS|TNS)-' <<< "$1" | head -5; exit 1
}

info=$(source_sql << 'SQL'
select 'Database: ' || sys_context('userenv','con_name') || ' on ' || sys_context('userenv','server_host') from dual;
select 'RUNNING ' || owner_name || '.' || job_name from dba_datapump_jobs where operation = 'EXPORT' and state <> 'NOT RUNNING';
prompt FINISHED
SQL
) || true
check "$info" "could not connect as ${EXPORT_USER}"
grep '^Database: ' <<< "$info"
if grep '^RUNNING ' <<< "$info"; then
    echo "ERROR: an export is still running on that database. Wait for it, or stop it first."; exit 1
fi

files=$(each_file "dbms_output.put_line('FILE ' || f || '  ' || round(l/1e9, 1) || ' GB');") || true
check "$files" "could not list the files"
grep -q '^COUNT ' <<< "$files" || { echo "ERROR: the database did not report which files exist."; exit 1; }
files=$(sed -n 's/^FILE /    /p' <<< "$files")
if [ -z "$files" ]; then echo "No ${NAME}_NN.dmp files in ${DIR}. Nothing to delete."; exit 0; fi
echo "Files in ${DIR} on that server:"
echo "$files"
read -rp "Delete these files? Type yes: " answer
[ "$answer" = yes ] || { echo "Nothing deleted."; exit 1; }

out=$(each_file "utl_file.fremove(upper('${DIR}'), f);") || true
check "$out" "could not delete every file"
left=$(each_file "dbms_output.put_line('FILE ' || f);") || true
check "$left" "could not check that the files are gone"
grep -qx 'COUNT 0' <<< "$left" || { echo "ERROR: some files are still there:"; grep '^FILE ' <<< "$left"; exit 1; }
echo "Deleted, and confirmed they are gone."
