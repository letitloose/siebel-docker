#!/bin/bash
# Removes what would make a copy of a real database contact live systems: scheduled
# Siebel jobs, and the addresses of mail servers, CaseCenter and web services.
# Works together with block-outbound.sh, which blocks the connections themselves.
#
# Run by bootstrap-mde.sh before Siebel starts. Safe to run again, but it cancels every
# waiting Siebel job, including ones created in this copy. If Siebel is already running,
# run restart.sh afterwards so it stops using the old values.
# Does nothing when ALLOW_OUTBOUND=true in .env.
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

if [ "${ALLOW_OUTBOUND:-false}" = true ]; then
    echo "==> WARNING: ALLOW_OUTBOUND=true, so scheduled jobs and live addresses are left as they are"
    exit 0
fi

echo "==> Cancelling scheduled jobs and replacing live addresses in the Siebel database"
docker exec -i -u oracle -e ORACLE_SID=ORCLCDB -e ORACLE_PDB_SID=ORCLPDB1 "$DB_HOST" \
    bash -c 'source ~/.bash_profile 2>/dev/null; sqlplus -s / as sysdba' << 'SQL'
WHENEVER SQLERROR EXIT FAILURE ROLLBACK
WHENEVER OSERROR EXIT FAILURE ROLLBACK
SET SERVEROUTPUT ON FEEDBACK OFF DEFINE OFF
DECLARE
    -- Names ending in .invalid are guaranteed never to exist.
    dead CONSTANT VARCHAR2(30) := 'blocked.invalid';
    url  CONSTANT VARCHAR2(60) := '((https?|ftp)://)[^/:?<> ]+';
    left NUMBER;
    PROCEDURE report(what VARCHAR2) IS
    BEGIN
        DBMS_OUTPUT.PUT_LINE('    ' || RPAD(what, 48) || SQL%ROWCOUNT);
    END;
BEGIN
    UPDATE siebel.s_srm_request SET status = 'CANCELED'
    WHERE status IN ('QUEUED', 'ACTIVE', 'CREATING', 'HOLD');
    report('Siebel jobs cancelled');

    UPDATE siebel.s_cm_prof_parm SET value = dead
    WHERE value <> dead AND cm_cnctr_parm_id IN (
        SELECT row_id FROM siebel.s_cm_cnctr_parm WHERE UPPER(name) IN ('SMTP SERVER', 'POP3 SERVER', 'IMAP SERVER'));
    report('Mail servers replaced in email profiles');

    UPDATE siebel.s_cm_cnctr_parm SET dflt_value = dead
    WHERE dflt_value <> dead AND UPPER(name) IN ('SMTP SERVER', 'POP3 SERVER', 'IMAP SERVER');
    report('Default mail servers replaced');

    UPDATE siebel.s_cm_prof_parm SET value = REGEXP_REPLACE(value, url, '\1' || dead, 1, 0, 'i')
    WHERE REGEXP_LIKE(value, url, 'i') AND value NOT LIKE '%' || dead || '%';
    report('Addresses replaced in email profiles');

    UPDATE siebel.s_sys_pref SET val = REGEXP_REPLACE(val, url, '\1' || dead, 1, 0, 'i')
    WHERE REGEXP_LIKE(val, url, 'i') AND val NOT LIKE '%' || dead || '%' AND LOWER(val) NOT LIKE '%://localhost%';
    report('CaseCenter and other system preferences');

    UPDATE siebel.s_ws_port SET port_address = REGEXP_REPLACE(port_address, url, '\1' || dead, 1, 0, 'i')
    WHERE REGEXP_LIKE(port_address, url, 'i') AND port_address NOT LIKE '%' || dead || '%'
    AND LOWER(port_address) NOT LIKE '%://localhost%';
    report('Web service addresses replaced');

    UPDATE siebel.s_lst_of_val SET
        high = REGEXP_REPLACE(high, url, '\1' || dead, 1, 0, 'i'),
        low = REGEXP_REPLACE(low, url, '\1' || dead, 1, 0, 'i'),
        desc_text = REGEXP_REPLACE(desc_text, url, '\1' || dead, 1, 0, 'i')
    WHERE type = 'NYJC_OMH_DELEGATION_ADDRESS'
    AND REGEXP_LIKE(high || ' ' || low || ' ' || desc_text, url, 'i')
    AND high || ' ' || low || ' ' || desc_text NOT LIKE '%' || dead || '%';
    report('OMH delegation addresses replaced');
    COMMIT;

    -- Database jobs and code owned by application accounts
    left := 0;
    FOR t IN (SELECT DISTINCT tr.owner, tr.trigger_name FROM dba_triggers tr JOIN dba_source s
                ON s.owner = tr.owner AND s.name = tr.trigger_name AND s.type = 'TRIGGER'
              WHERE tr.status = 'ENABLED' AND REGEXP_LIKE(s.text, 'UTL_(MAIL|SMTP|HTTP|TCP)', 'i')
              AND tr.owner IN (SELECT username FROM dba_users WHERE oracle_maintained = 'N')) LOOP
        EXECUTE IMMEDIATE 'ALTER TRIGGER "' || t.owner || '"."' || t.trigger_name || '" DISABLE';
        left := left + 1;
    END LOOP;
    DBMS_OUTPUT.PUT_LINE('    ' || RPAD('Triggers that send email disabled', 48) || left);
    left := 0;
    FOR j IN (SELECT owner, job_name FROM dba_scheduler_jobs WHERE enabled = 'TRUE'
              AND owner IN (SELECT username FROM dba_users WHERE oracle_maintained = 'N')) LOOP
        DBMS_SCHEDULER.DISABLE('"' || j.owner || '"."' || j.job_name || '"', force => TRUE);
        left := left + 1;
    END LOOP;
    DBMS_OUTPUT.PUT_LINE('    ' || RPAD('Database jobs disabled', 48) || left);

    SELECT COUNT(*) INTO left FROM siebel.s_srm_request WHERE status IN ('QUEUED', 'ACTIVE', 'CREATING', 'HOLD');
    IF left > 0 THEN RAISE_APPLICATION_ERROR(-20001, left || ' Siebel jobs are still waiting to run'); END IF;
END;
/
EXIT
SQL
