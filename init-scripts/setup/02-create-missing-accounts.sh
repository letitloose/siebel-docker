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

    # export-db.sh saves the passwords and grants Data Pump leaves out. Skip those for
    # accounts that every Oracle database already has.
    saved_grants="$dumps/${DUMP_FILE%_%U.dmp}_grants.sql"
    : > "$work/grants.sql"
    printf '%s\n' "SET HEADING OFF FEEDBACK OFF PAGES 0 TRIMSPOOL ON" "WHENEVER SQLERROR EXIT FAILURE" \
        "SELECT '\"' || username || '\"' FROM dba_users UNION SELECT '\"' || role || '\"' FROM dba_roles;" "EXIT" > "$work/existing.sql"
    if ! sqlplus -s "$connect" @"$work/existing.sql" > "$work/existing"; then
        echo "ERROR: could not list the existing accounts"; cat "$work/existing"; exit 1
    fi
    if [ -s "$saved_grants" ]; then
        awk -F'"' 'NR == FNR { have[$2]; next }
            /^ALTER USER/ { who = $2 }
            /^GRANT/      { who = $(NF-1) }
            /^(ALTER USER|GRANT)/ && !(who in have)' "$work/existing" "$saved_grants" > "$work/grants.sql"
        cat "$work/grants.sql" >> "$dumps/account_scan.sql"
    fi

    # Every grant of the source database. Older exports do not have this file.
    permissions="$dumps/${DUMP_FILE%_%U.dmp}_permissions.list"
    if [ -s "$permissions" ]; then
        awk -F'|' '$1 == "G" && !/ TO "(PUBLIC"|C##)/ { print $3 }' "$permissions" >> "$dumps/account_scan.sql"
    fi

    names() { grep -oE "$1" "$dumps/account_scan.sql" | grep -oE '"[^"]+"' | tr -d '"' | sort -u; }
    names '^ *CREATE USER "[^"]+"'              > "$work/defined_users"
    names '^ *CREATE ROLE "[^"]+"'              > "$work/defined_roles"
    names '^ *ALTER USER "[^"]+" DEFAULT ROLE'  > "$work/users"
    { names '^ *GRANT "[^"]+" TO'
      grep -E '^ *GRANT ' "$dumps/account_scan.sql" | grep -oE ' TO "[^"]+"' | cut -d'"' -f2
    } | sort -u | comm -23 - "$work/users" | comm -23 - "$work/defined_users" > "$work/roles"

    # A user in the source that the dump does not contain was left out of the export on
    # purpose, so do not create it as a role. 02-import.sh ignores failed grants to it.
    : > "$LEFT_OUT"
    if [ -s "$permissions" ]; then
        awk -F'|' '$1 == "A" && $2 == "USER" { print $3 }' "$permissions" | sort -u | comm -12 - "$work/roles" \
            | while IFS= read -r u; do grep -qxF "\"$u\"" "$work/existing" || echo "$u"; done > "$LEFT_OUT"
        echo "    $(wc -l < "$LEFT_OUT") account(s) of the source are not in the dump: $(head -10 "$LEFT_OUT" | tr '\n' ' ')"
        comm -23 "$work/roles" "$LEFT_OUT" > "$work/roles.kept" && mv "$work/roles.kept" "$work/roles"
        # Create ordinary roles before the import, so grants of them can be restored first.
        grep -E '^ *CREATE ROLE "[^"]+" *;' "$dumps/account_scan.sql" | cut -d'"' -f2 | sort -u > "$work/plain_roles"
        comm -23 "$work/defined_roles" "$work/plain_roles" > "$work/other_roles" && mv "$work/other_roles" "$work/defined_roles"
    fi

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
        comm -23 "$work/users" "$work/defined_users" | while IFS= read -r u; do
            case "$u" in
                SADMIN)   pwd="${AI_USER_PWD}" ;;
                GUESTCST) pwd="${SIEBEL_ANON_PWD}" ;;
                SIEBEL)   pwd="${SIEBEL_DB_PWD:-${AI_USER_PWD}}" ;;
                *)        pwd="" ;;
            esac
            echo "EXEC sys.tmp_create_account('USER', '${u}', '${pwd//\'/\'\'}')"
        done
        comm -23 "$work/roles" "$work/defined_roles" | while IFS= read -r r; do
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

    # Before the import, because creating tables needs some of these. 02-import.sh repeats
    # this for the accounts and tables that only exist afterwards.
    if [ -s "$permissions" ]; then
        restore_missing_grants "$permissions" || echo "Some grants could not be restored before the import" >> "$IMPORT_PROBLEMS"
    fi

    if [ -s "$work/grants.sql" ]; then
        { echo "SET FEEDBACK OFF DEFINE OFF ECHO ON"; cat "$work/grants.sql"; echo "EXIT"; } > "$work/apply.sql"
        sqlplus -s "$connect" @"$work/apply.sql" > "$work/apply.out" 2>&1
        echo "    applied $(grep -c '^GRANT' "$work/grants.sql") grant(s) and $(grep -c 'IDENTIFIED BY VALUES' "$work/grants.sql") password(s) saved by export-db.sh"
        if grep -qE '(ORA|SP2)-' "$work/apply.out"; then
            echo "WARNING: some saved grants failed:"
            grep -B3 -E '(ORA|SP2)-' "$work/apply.out" | sed "s/VALUES '.*/VALUES (hidden)/" | head -60
            grep -oE '(ORA|SP2)-.*' "$work/apply.out" | sort | uniq -c | sed 's/$/ (applying saved grants)/' >> "$IMPORT_PROBLEMS"
        fi
    fi
)

# bootstrap-mde.sh refuses to continue while this file exists. It lives with the
# datafiles so it disappears when the database is wiped.
IMPORT_PROBLEMS=/opt/oracle/oradata/import_problems.txt
rm -f "$IMPORT_PROBLEMS"
LEFT_OUT=/tmp/accounts_left_out
. /opt/oracle/scripts/setup/lib/restore-grants.sh

create_missing_accounts || echo "Could not create the accounts missing from the dump" > "$IMPORT_PROBLEMS"
