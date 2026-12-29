#!/bin/bash
# Exports a full database dump into DATA_DIR/dumps, ready for start.sh or reset.sh to import.
#
#   ./scripts/export-db.sh NAME [options]
#
# Exports the database set by EXPORT_CONNECT in .env, or the local Docker database
# if that is not set. Writes NAME_01.dmp, NAME_02.dmp, ...
# If copying from a remote database is interrupted, run the same command again.
#
#   --local                export the local Docker database even if EXPORT_CONNECT is set
#   --slim                 leave out the analytics schemas, emails, audit history, workflow
#                          logs, old backup copies of tables, and all activities
#                          except templates (or EXPORT_SLIM=true)
#   --exclude-schema A,B   leave out whole schemas (uppercase)
#   --skip-data T1,T2      export these tables empty (uppercase)
export MSYS_NO_PATHCONV=1
set -euo pipefail

usage() { sed -n '2,15s/^# \{0,1\}//p' "$0"; exit 1; }

NAME="${1:-}"
[[ "$NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] || usage
shift
cd "$(dirname "$0")/.."
set -a; source .env; set +a

SLIM="${EXPORT_SLIM:-false}"
EXCLUDE_SCHEMAS=""
SKIP_DATA=""
SLIM_SCHEMAS=JCBAUSCHEMA,LMILESCREATE
SLIM_TABLES=S_EVT_MAIL,S_EVT_MAIL_STAT,S_AUDIT_ITEM,S_AUDIT_READ,S_WFA_STPRP_LOG,S_WFA_INSTP_LOG,S_WFA_INST_LOG,S_EVT_ACT_3FNIDMOV
# Old copies of other tables, left out completely
SLIM_LEFTOVERS=S_INCIDENT_3FNIDMOV,S_SRV_REQ_3FNIDMOV,S_ACT_EMP_3FNIDMOV,S_CONTACT_BKP10202022,S_CASE_11022023,S_CASE_20230331,S_CASE_POSTN_20230331
while [ $# -gt 0 ]; do
    case "$1" in
        --local) EXPORT_CONNECT=""; shift ;;
        --slim) SLIM=true; shift ;;
        --exclude-schema) EXCLUDE_SCHEMAS="${2:?--exclude-schema needs a value}"; shift 2 ;;
        --skip-data) SKIP_DATA="${2:?--skip-data needs a value}"; shift 2 ;;
        *) usage ;;
    esac
done
if [ "$SLIM" = true ]; then
    EXCLUDE_SCHEMAS="${SLIM_SCHEMAS}${EXCLUDE_SCHEMAS:+,$EXCLUDE_SCHEMAS}"
    SKIP_DATA="${SLIM_TABLES}${SKIP_DATA:+,$SKIP_DATA}"
fi
[[ "${EXCLUDE_SCHEMAS}${SKIP_DATA}" =~ ^[A-Z0-9_,\$]*$ ]] || usage

EXPORT_CONNECT="${EXPORT_CONNECT:-}"
EXPORT_USER="${EXPORT_USER:-sys}"
EXPORT_DIR="${EXPORT_DIR:-DATA_PUMP_DIR}"
EXPORT_PARALLEL="${EXPORT_PARALLEL:-2}"
if [ -n "$EXPORT_CONNECT" ]; then
    if [ -z "${EXPORT_PWD:-}" ]; then
        read -rsp "Password for ${EXPORT_USER} at ${EXPORT_CONNECT}: " EXPORT_PWD; echo
    fi
    [[ "$EXPORT_PWD" != *'"'* ]] || { echo "ERROR: EXPORT_PWD cannot contain a double quote"; exit 1; }
fi
export NAME SLIM SLIM_LEFTOVERS EXCLUDE_SCHEMAS SKIP_DATA EXPORT_CONNECT EXPORT_USER EXPORT_PWD="${EXPORT_PWD:-}" EXPORT_DIR EXPORT_PARALLEL

# Runs inside the local Oracle container. A remote database writes its dump on its own
# server, so the local database then pulls the files over a temporary database link.
BODY=$(cat << 'SCRIPT'
set -euo pipefail
umask 077
export ORACLE_SID=${ORACLE_SID:-ORCLCDB} ORACLE_PDB_SID=ORCLPDB1
dumps=/opt/oracle/dumps
log="${dumps}/${NAME}_export.log"
exec 9> "${dumps}/.${NAME}.lock"
flock -n 9 || { echo "ERROR: an export named ${NAME} is still running. Wait for it to finish, then run this again."; exit 1; }
quoted() { echo "'${1//,/\',\'}'"; }
local_sql() { { echo "set heading off feedback off pages 0 lines 4000 trimspool on define off serveroutput on"; cat; } | sqlplus -s / as sysdba; }

COPY_USER=SIEBEL_DUMP_COPY_TMP
if [ -n "$EXPORT_CONNECT" ]; then
    # Connecting as SYSDBA makes any account act as SYS, which reading passwords requires.
    login="${EXPORT_USER}/\"${EXPORT_PWD}\"@${EXPORT_CONNECT} as sysdba"
    par_login="'${login}'"
    # Oracle does not allow SYSDBA over a database link, so the copy uses a temporary
    # account. It is created after the export, so it is never in the dump.
    link_user=$COPY_USER
    link_pwd="Qz7#_Xk9$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
    source_name="$EXPORT_CONNECT"
    dir=$EXPORT_DIR
    # The login is sent on standard input so the password never shows in the process list.
    source_sql() { { echo "set heading off feedback off pages 0 lines 4000 trimspool on define off"; echo "connect ${login}"; cat; } | sqlplus -s /nolog; }
else
    par_login="'/ as sysdba'"
    source_name="local Docker database"
    dir=siebel_dumps
    source_sql() { local_sql; }
fi

read_source() {
    info=$(source_sql << SQL
select 'CON=' || sys_context('userenv','con_name') from dual;
select 'HOST=' || sys_context('userenv','server_host') from dual;
select 'DIR=' || directory_path from dba_directories where directory_name = upper('${dir}');
select 'SIEBEL=' || count(*) from dba_tables where owner = 'SIEBEL' and table_name in ('S_EVT_ACT', 'S_CONTACT', 'S_APP_VER');
select 'GB=' || round(sum(bytes)/1e9) from dba_segments;
SQL
) || true
}
read_source
field() { sed -n "s/^$1=//p" <<< "$info" | head -1; }
con=$(field CON)
[ -n "$con" ] || { echo "ERROR: could not connect to ${source_name}${EXPORT_CONNECT:+ as ${EXPORT_USER} (as sysdba)}:"; echo "$info" | grep -E '(ORA|TNS|SP2)-' | head -3; exit 1; }
# Siebel can be in the container root or in a PDB. If this is the root and Siebel is in one
# of its PDBs, connect to that PDB instead.
if [ -n "$EXPORT_CONNECT" ] && [ "$con" = 'CDB$ROOT' ] && [ "$(field SIEBEL)" != 3 ]; then
    found=$(source_sql << 'SQL' | sed -n 's/^PDB=//p'
select 'PDB=' || p.name || ' ' || min(s.network_name) from v$pdbs p
join v$active_services s on s.con_id = p.con_id
 and (lower(s.network_name) = lower(p.name) or lower(s.network_name) like lower(p.name) || '.%')
where p.con_id in (select con_id from cdb_tables
    where owner = 'SIEBEL' and table_name in ('S_EVT_ACT', 'S_CONTACT', 'S_APP_VER')
    group by con_id having count(*) = 3)
group by p.name;
SQL
)
    if [ "$(grep -c . <<< "$found")" -gt 1 ]; then
        echo "ERROR: more than one PDB contains Siebel. Set EXPORT_CONNECT to the service name of the one you want:"
        echo "$found" | sed 's/^/    /'; exit 1
    elif [ -n "$found" ]; then
        pdb_connect="${EXPORT_CONNECT%/*}/${found#* }"
        echo "==> Siebel is in the PDB ${found%% *}, not the container root. Using ${pdb_connect}"
        login="${login//"$EXPORT_CONNECT"/$pdb_connect}"
        par_login="${par_login//"$EXPORT_CONNECT"/$pdb_connect}"
        EXPORT_CONNECT=$pdb_connect source_name=$pdb_connect
        read_source
        con=$(field CON)
        [ -n "$con" ] || { echo "ERROR: could not connect to ${source_name}:"; echo "$info" | grep -E '(ORA|TNS|SP2)-' | head -3; exit 1; }
    fi
fi
if [ -z "$(field SIEBEL)" ]; then
    echo "ERROR: connected to ${con} on $(field HOST), but could not look up its tables:"
    echo "$info" | grep -E '(ORA|SP2)-' | head -3; exit 1
fi
[ "$(field SIEBEL)" = 3 ] || { echo "ERROR: ${con} on $(field HOST) does not contain the Siebel tables. Siebel may be in another PDB, or in the container root."; exit 1; }
# Accounts created in the container root must have this prefix.
if [ "$con" = 'CDB$ROOT' ] && [ "${link_user:-}" = "$COPY_USER" ]; then COPY_USER="C##${COPY_USER}"; link_user=$COPY_USER; fi
path=$(field DIR)
[ -n "$path" ] || { echo "ERROR: Oracle directory ${dir} does not exist in ${con}, or ${EXPORT_USER} cannot see it"; exit 1; }
if [ -n "$EXPORT_CONNECT" ] && [[ "$path" == +* ]]; then
    echo "ERROR: ${dir} is in ASM storage (${path}). Set EXPORT_DIR to a directory on a normal filesystem."; exit 1
fi
echo "==> Source: ${con} on $(field HOST) ($(field GB) GB in use), via ${source_name}"

if [ -n "$EXPORT_CONNECT" ] && [ -f "$log" ] && grep -qE '^Job .* completed ' "$log"; then
    grep -qxF "Source: ${source_name}" "$log" || { echo "ERROR: ${NAME} was exported from a different database. Choose another name."; exit 1; }
    echo "==> ${NAME} is already exported. Copying any files that are missing (export options are ignored)"
else
    if compgen -G "${dumps}/${NAME}_[0-9]*.dmp" > /dev/null; then
        echo "ERROR: ${NAME}_*.dmp already exists in the dumps folder. Choose another name."; exit 1
    fi
    par=$(mktemp)
    trap 'rm -f "$par"' EXIT
    cat > "$par" << PAR
USERID=${par_login}
FULL=Y
EXCLUDE=TABLESPACE
DIRECTORY=${dir}
DUMPFILE=${NAME}_%U.dmp
FILESIZE=20G
NOLOGFILE=Y
PARALLEL=${EXPORT_PARALLEL}
PAR
    if [ -n "$EXCLUDE_SCHEMAS" ]; then
        echo "EXCLUDE=SCHEMA:\"IN ($(quoted "$EXCLUDE_SCHEMAS"))\"" >> "$par"
        echo "    Leaving out schemas: ${EXCLUDE_SCHEMAS}"
    fi
    if [ -n "$SKIP_DATA" ]; then
        echo "EXCLUDE=TABLE_DATA:\"IN ($(quoted "$SKIP_DATA"))\"" >> "$par"
        echo "    Exporting these tables empty: ${SKIP_DATA}"
    fi
    if [ "$SLIM" = true ]; then
        echo "EXCLUDE=TABLE:\"LIKE '%BKUP%'\"" >> "$par"
        echo "EXCLUDE=TABLE:\"IN ($(quoted "$SLIM_LEFTOVERS"))\"" >> "$par"
        echo "    Leaving out tables with BKUP in the name, and: ${SLIM_LEFTOVERS}"
        # Child tables are found by column so that tables this database lacks are ignored.
        queries=$(source_sql << 'SQL'
select 'QUERY=SIEBEL.S_EVT_ACT:"WHERE TEMPLATE_FLG <> ''N''"' from dual;
select 'QUERY=SIEBEL.' || table_name || ':"WHERE ' || column_name ||
       ' IN (SELECT ROW_ID FROM SIEBEL.S_EVT_ACT WHERE TEMPLATE_FLG <> ''N'')"'
from dba_tab_columns
where owner = 'SIEBEL'
and ((column_name = 'PAR_ROW_ID' and table_name in ('S_EVT_ACT_FNX','S_EVT_ACT_CAL','S_EVT_ACT_FSX',
        'S_EVT_ACT_LSX','S_EVT_ACT_X','S_EVT_ACT_CSX','S_EVT_CAL','S_EVT_MKTG','S_ACTIVITY_ATT'))
  or (column_name = 'ACTIVITY_ID' and table_name in ('S_ACT_EMP','S_ACT_CONTACT')))
order by table_name;
SQL
)
        if grep -v '^QUERY=' <<< "$queries"; then echo "ERROR: could not build the activity filter"; exit 1; fi
        echo "$queries" >> "$par"
        echo "    Keeping only template activities (S_EVT_ACT and its child tables)"
    fi
    echo "==> Exporting to ${path}. Progress: ${NAME}_export.log in the dumps folder"
    echo "Source: ${source_name}" > "$log"
    expdp parfile="$par" < /dev/null >> "$log" 2>&1 || true
    if ! grep -E '^Job .* completed ' "$log"; then
        echo "ERROR: the export failed:"; grep -E '(ORA|LRM|UDE)-' "$log" | head; exit 1
    fi
fi

# Data Pump silently leaves out some accounts with their passwords (all of them when Siebel
# is in the container root), and grants made for all containers. The import applies this file
# before loading tables, and uses the tablespace list to redirect tables whose tablespace it
# does not have. SADMIN, GUESTCST and SIEBEL get their passwords from .env instead.
grants="${dumps}/${NAME}_grants.sql"
if ! grep -qsx -- '-- complete with passwords' "$grants"; then
    echo "==> Saving the accounts, passwords and grants that Data Pump leaves out"
    if [ "$con" = 'CDB$ROOT' ]; then
        omitted="d.username not like 'C##%' and d.username not in ('SYS', 'SYSTEM')" grants_omitted="1 = 1"
    else
        omitted="d.common = 'NO' and d.oracle_maintained = 'Y'" grants_omitted="1 = 0"
    fi
    source_sql > "${grants}.part" << SQL || true
select 'ALTER USER "' || d.username || '" DEFAULT ROLE ALL;' from dba_users d where ${omitted} order by 1;
select 'ALTER USER "' || d.username || '" IDENTIFIED BY VALUES ''' ||
       u.spare4 || nvl2(u.spare4, nvl2(u.password, ';', ''), '') || u.password || ''';'
from dba_users d join sys.user\$ u on u.user# = d.user_id
where ${omitted} and d.authentication_type = 'PASSWORD' and (u.spare4 is not null or u.password is not null)
and d.username not in ('SADMIN', 'GUESTCST', 'SIEBEL') order by 1;
select 'ALTER USER "' || d.username || '" ACCOUNT LOCK;' from dba_users d
where ${omitted} and d.account_status like '%LOCKED%' and d.username not in ('SADMIN', 'GUESTCST', 'SIEBEL') order by 1;
select 'GRANT ' || privilege || ' TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_sys_privs where ${grants_omitted} and common = 'YES' and grantee not like 'C##%' and grantee <> 'PUBLIC' order by 1;
select 'GRANT "' || granted_role || '" TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_role_privs where ${grants_omitted} and common = 'YES' and grantee not like 'C##%' and granted_role not like 'C##%' and grantee <> 'PUBLIC' order by 1;
select 'GRANT ' || privilege || ' ON "' || owner || '"."' || table_name || '" TO "' || grantee || '"' || decode(grantable, 'YES', ' WITH GRANT OPTION') || ';'
from dba_tab_privs where ${grants_omitted} and common = 'YES' and grantee not like 'C##%' and grantee <> 'PUBLIC'
and type in ('TABLE', 'VIEW', 'SEQUENCE', 'PACKAGE', 'PROCEDURE', 'FUNCTION', 'TYPE') order by 1;
select '-- TABLESPACE "' || tablespace_name || '"' from dba_tablespaces
where contents = 'PERMANENT' and tablespace_name not in ('SYSTEM', 'SYSAUX') order by 1;
select '-- complete with passwords' from dual;
SQL
    if grep -qE '^(ORA|SP2)-' "${grants}.part" || ! grep -qx -- '-- complete with passwords' "${grants}.part"; then
        echo "ERROR: could not read the accounts. Fix the cause, then run the same command again."
        grep -E '^(ORA|SP2)-' "${grants}.part" | head -3; rm -f "${grants}.part"; exit 1
    fi
    mv "${grants}.part" "$grants"
    echo "    $(grep -c 'IDENTIFIED BY VALUES' "$grants" || true) password(s) saved as hashes. Keep ${NAME}_grants.sql private and delete it with the dump."
fi

files=$(sed -nE "s#^  .*/(${NAME}_[0-9]+\.dmp)\$#\1#p" "$log" | sort -u)
[ -n "$files" ] || { echo "ERROR: no dump files listed in the export log"; exit 1; }

if [ -n "$EXPORT_CONNECT" ]; then
    link="EXPORT_SOURCE_LINK"
    drop_copy_access() {
        local_sql <<< "drop database link ${link};" > /dev/null || true
        [ "$link_user" != "$COPY_USER" ] || source_sql <<< "drop user ${link_user} cascade;" || true
    }
    # A killed run can leave these behind
    drop_copy_access > /dev/null
    finish() {
        rm -f "${par:-}"
        left=$(drop_copy_access | grep -E '(ORA|SP2)-' || true)
        [ -z "$left" ] || echo "WARNING: could not drop ${link_user} on the source database. Drop it yourself: ${left}"
    }
    trap finish EXIT
    if [ "$link_user" = "$COPY_USER" ]; then
        out=$(source_sql << SQL
create user ${link_user} identified by "${link_pwd}";
grant create session to ${link_user};
grant read, write on directory ${dir} to ${link_user};
grant execute on sys.dbms_file_transfer to ${link_user};
grant execute on sys.utl_file to ${link_user};
SQL
)
        [ -z "$out" ] || { echo "ERROR: could not create the temporary copy account:"; echo "$out" | head -5; exit 1; }
    fi
    local_sql <<< "create database link ${link} connect to ${link_user} identified by \"${link_pwd}\" using '${EXPORT_CONNECT}';" | grep -v '^$' || true
    need=0
    declare -A size
    for f in $files; do
        [ ! -f "${dumps}/${f}" ] || continue
        out=$(local_sql << SQL
declare e boolean; l number; b binary_integer;
begin utl_file.fgetattr@${link}('${dir}', '${f}', e, l, b); dbms_output.put_line('SIZE=' || l); end;
/
SQL
)
        size[$f]=$(sed -n 's/^SIZE=//p' <<< "$out")
        [ -n "${size[$f]}" ] || { echo "ERROR: cannot read ${f} on the database server"; echo "$out" | head -5; exit 1; }
        need=$(( need + size[$f] ))
    done
    free=$(df --output=avail -B1 "$dumps" | tail -1)
    [ "$free" -gt "$need" ] || { echo "ERROR: the dumps folder needs $((need / 1000000000)) GB, but only $((free / 1000000000)) GB is free"; exit 1; }
    for f in $files; do
        if [ -f "${dumps}/${f}" ]; then echo "    ${f} already copied"; continue; fi
        echo "    Copying ${f} ($(numfmt --to=iec "${size[$f]}"))"
        rm -f "${dumps}/${f}.part"
        out=$(local_sql <<< "exec dbms_file_transfer.get_file('${dir}', '${f}', '${link}', 'SIEBEL_DUMPS', '${f}.part');")
        if [ -n "$out" ] || [ "$(stat -c %s "${dumps}/${f}.part" 2>/dev/null)" != "${size[$f]}" ]; then
            echo "ERROR: ${f} did not copy correctly. Run the same command again."; echo "$out" | head -5; exit 1
        fi
        mv "${dumps}/${f}.part" "${dumps}/${f}"
        out=$(local_sql <<< "exec utl_file.fremove@${link}('${dir}', '${f}');")
        [ -z "$out" ] || echo "    WARNING: could not delete ${path}/${f} from the database server"
    done
fi

rm -f "${dumps}/.${NAME}.lock"
for f in $files; do ls -lh "${dumps}/${f}" | awk '{print "    " $5 "  " $NF}'; done
# ORA-39173 only says that data from an encrypted database is readable in the dump.
if grep -q '^ORA-39173' "$log"; then
    echo "    NOTE: the source database is encrypted but the dump is not. Keep it private and delete it when done."
fi
if grep '^ORA-' "$log" | grep -qv '^ORA-39173'; then
    echo "ERROR: the export finished with errors, so data may be missing:"
    grep '^ORA-' "$log" | grep -v '^ORA-39173' | sort | uniq -c | sort -rn | head
    exit 1
fi
SCRIPT
)

# Lets this container reach EXPORT_CONNECT, and nothing else outside.
if [ -n "$EXPORT_CONNECT" ]; then ./scripts/block-outbound.sh; fi

docker exec -u oracle -e NAME -e SLIM -e SLIM_LEFTOVERS -e EXCLUDE_SCHEMAS -e SKIP_DATA -e EXPORT_CONNECT -e EXPORT_USER \
    -e EXPORT_PWD -e EXPORT_DIR -e EXPORT_PARALLEL "$DB_HOST" \
    bash -c 'source ~/.bash_profile 2>/dev/null; exec bash -c "$0"' "$BODY"

echo "==> Done. To import it, set DUMP_FILE=${NAME}_%U.dmp in .env"
