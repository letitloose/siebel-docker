#!/bin/bash
# Creates the users and roles a dump refers to but does not define.
#
# Data Pump never exports accounts flagged oracle_maintained='Y', even with FULL=Y,
# but it does export their grants. Without the accounts those grants fail on import.
# Must not set _oracle_script: that is what sets the flag in the first place.
#
# Sourced by the container's setup runner, so it must never call exit outside a subshell.

create_missing_accounts() (
    umask 077
    dumps=/opt/oracle/dumps
    connect="sys/\"${ORACLE_PWD}\"@//localhost:1521/ORCLPDB1 as sysdba"
    work=$(mktemp -d)
    trap 'rm -rf "$work" "$dumps/account_scan.sql"' EXIT
    rm -f "$dumps/account_scan.sql"

    echo "==> Scanning ${DUMP_FILE} for accounts it references but does not define"
    cat > "$work/scan.par" << PAR
USERID='${connect}'
FULL=Y
INCLUDE=USER,ROLE,GRANT,ROLE_GRANT,DEFAULT_ROLE
DIRECTORY=siebel_dumps
DUMPFILE=${DUMP_FILE}
SQLFILE=account_scan.sql
LOGFILE=account_scan.log
PAR
    impdp parfile="$work/scan.par" > "$work/scan.out" 2>&1
    if [ ! -s "$dumps/account_scan.sql" ]; then
        echo "ERROR: could not read account information from the dump"
        cat "$work/scan.out"
        exit 1
    fi

    names() { grep -oE "$1" "$dumps/account_scan.sql" | grep -oE '"[^"]+"' | tr -d '"' | sort -u; }
    names '^ *CREATE USER "[^"]+"'              > "$work/defined_users"
    names '^ *CREATE ROLE "[^"]+"'              > "$work/defined_roles"
    names '^ *ALTER USER "[^"]+" DEFAULT ROLE'  > "$work/users"
    { names '^ *GRANT "[^"]+" TO'
      grep -E '^ *GRANT ' "$dumps/account_scan.sql" | grep -oE ' TO "[^"]+"' | cut -d'"' -f2
    } | sort -u | comm -23 - "$work/users" | comm -23 - "$work/defined_users" > "$work/roles"

    {
        echo "SET SERVEROUTPUT ON FEEDBACK OFF VERIFY OFF DEFINE OFF"
        echo "WHENEVER SQLERROR EXIT FAILURE"
        cat << 'SQL'
CREATE OR REPLACE PROCEDURE sys.tmp_create_account(p_type VARCHAR2, p_name VARCHAR2, p_pwd VARCHAR2 DEFAULT NULL) AS
    n NUMBER;
BEGIN
    SELECT (SELECT COUNT(*) FROM dba_users WHERE username = p_name)
         + (SELECT COUNT(*) FROM dba_roles WHERE role = p_name) INTO n FROM dual;
    -- C## accounts belong to the container root and cannot be created in a PDB.
    IF n > 0 OR p_name = 'PUBLIC' OR p_name LIKE 'C##%' THEN RETURN; END IF;
    IF p_type = 'ROLE' THEN
        EXECUTE IMMEDIATE 'CREATE ROLE "' || p_name || '"';
    ELSE
        EXECUTE IMMEDIATE 'CREATE USER "' || p_name || '" '
            || CASE WHEN p_pwd IS NULL THEN 'NO AUTHENTICATION' ELSE 'IDENTIFIED BY "' || p_pwd || '"' END
            || ' DEFAULT TABLESPACE siebel_data TEMPORARY TABLESPACE temp';
    END IF;
    DBMS_OUTPUT.PUT_LINE('    created ' || LOWER(p_type) || ' ' || p_name);
END;
/
SQL
        comm -23 "$work/users" "$work/defined_users" | while read -r u; do
            case "$u" in
                SADMIN)   pwd="${AI_USER_PWD}" ;;
                GUESTCST) pwd="${SIEBEL_ANON_PWD}" ;;
                SIEBEL)   pwd="${SIEBEL_DB_PWD:-${AI_USER_PWD}}" ;;
                *)        pwd="" ;;
            esac
            echo "EXEC sys.tmp_create_account('USER', '${u}', '${pwd//\'/\'\'}')"
        done
        comm -23 "$work/roles" "$work/defined_roles" | while read -r r; do
            echo "EXEC sys.tmp_create_account('ROLE', '${r}')"
        done
        echo "DROP PROCEDURE sys.tmp_create_account;"
        echo "EXIT"
    } > "$work/create.sql"

    sqlplus -s "$connect" @"$work/create.sql" > "$work/create.out" 2>&1
    rc=$?
    grep 'created role' "$work/create.out"
    echo "    created $(grep -c 'created user' "$work/create.out") user(s) missing from the dump"
    if [ "$rc" -ne 0 ]; then
        echo "ERROR: failed to create accounts"
        grep -v 'created user' "$work/create.out"
        exit 1
    fi
)

# bootstrap-mde.sh refuses to continue while this file exists. It lives with the
# datafiles so it disappears when the database is wiped.
IMPORT_PROBLEMS=/opt/oracle/oradata/import_problems.txt
rm -f "$IMPORT_PROBLEMS"

create_missing_accounts || echo "Could not create the accounts missing from the dump" > "$IMPORT_PROBLEMS"
