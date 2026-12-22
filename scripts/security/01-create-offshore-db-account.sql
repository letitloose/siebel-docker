-- 01-create-offshore-db-account.sql
-- Creates a restricted read-only Oracle account for offshore access.
-- Mitigates R11 (database privilege misuse) from the risk assessment.
--
-- Run as SYSDBA against the copy DB after the full import completes.
-- Usage:
--   sqlplus sys/<password>@//<host>:1521/ORCLPDB1 as sysdba \
--     @01-create-offshore-db-account.sql
--
-- !! Set a strong password below before running !!

SET SERVEROUTPUT ON SIZE UNLIMITED

ALTER SESSION SET CONTAINER = ORCLPDB1;

PROMPT ==========================================================
PROMPT  Creating offshore access profile
PROMPT ==========================================================

-- 30-min idle timeout, 8-hr max session, password expires with engagement (~2 months)
CREATE PROFILE offshore_profile LIMIT
    SESSIONS_PER_USER    2
    IDLE_TIME            30
    CONNECT_TIME         480
    PASSWORD_LIFE_TIME   70
    PASSWORD_REUSE_MAX   UNLIMITED
    PASSWORD_VERIFY_FUNCTION NULL;

PROMPT ==========================================================
PROMPT  Creating user
PROMPT  !! Replace <STRONG_PASSWORD> before running !!
PROMPT ==========================================================

CREATE USER offshore_access IDENTIFIED BY "<STRONG_PASSWORD>"
    PROFILE offshore_profile
    DEFAULT TABLESPACE siebel_data
    TEMPORARY TABLESPACE TEMP;

GRANT CREATE SESSION TO offshore_access;

PROMPT ==========================================================
PROMPT  Granting SELECT on all SIEBEL tables
PROMPT ==========================================================

DECLARE
    v_count NUMBER := 0;
BEGIN
    FOR t IN (
        SELECT TABLE_NAME
        FROM   DBA_TABLES
        WHERE  OWNER = 'SIEBEL'
        ORDER BY TABLE_NAME
    ) LOOP
        EXECUTE IMMEDIATE
            'GRANT SELECT ON SIEBEL.' || t.TABLE_NAME ||
            ' TO offshore_access';
        v_count := v_count + 1;
    END LOOP;
    DBMS_OUTPUT.PUT_LINE('Granted SELECT on ' || v_count || ' tables.');
END;
/

PROMPT ==========================================================
PROMPT  Blocking export and exfiltration capabilities
PROMPT  (not granted by default; revoked here to document intent
PROMPT   and guard against accidental future grants)
PROMPT ==========================================================

DECLARE
    PROCEDURE safe_revoke(p_priv VARCHAR2) IS
    BEGIN
        EXECUTE IMMEDIATE 'REVOKE ' || p_priv || ' FROM offshore_access';
    EXCEPTION
        WHEN OTHERS THEN NULL;
    END;
BEGIN
    safe_revoke('CREATE DATABASE LINK');
    safe_revoke('CREATE TABLE');
    safe_revoke('CREATE PROCEDURE');
    safe_revoke('CREATE SEQUENCE');
    safe_revoke('CREATE VIEW');
    safe_revoke('CREATE ANY DIRECTORY');
    safe_revoke('EXP_FULL_DATABASE');
    safe_revoke('DATAPUMP_EXP_FULL_DATABASE');
    safe_revoke('EXECUTE ON SYS.UTL_FILE');
    safe_revoke('EXECUTE ON SYS.UTL_HTTP');
    safe_revoke('EXECUTE ON SYS.DBMS_DATAPUMP');
    safe_revoke('EXECUTE ON SYS.DBMS_ADVISOR');
    safe_revoke('UNLIMITED TABLESPACE');
    DBMS_OUTPUT.PUT_LINE('Export/exfiltration privileges blocked.');
END;
/

PROMPT ==========================================================
PROMPT  Verify
PROMPT ==========================================================

SELECT PRIVILEGE, ADMIN_OPTION
FROM   DBA_SYS_PRIVS
WHERE  GRANTEE = 'OFFSHORE_ACCESS'
ORDER BY PRIVILEGE;

SELECT GRANTED_ROLE
FROM   DBA_ROLE_PRIVS
WHERE  GRANTEE = 'OFFSHORE_ACCESS';

PROMPT Done. The account has CREATE SESSION and SELECT on SIEBEL.* only.
PROMPT Communicate the password to the resource through a separate secure channel.
