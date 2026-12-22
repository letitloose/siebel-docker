-- 02-configure-oracle-audit.sql
-- Enables Oracle Unified Auditing for the offshore_access account.
-- Mitigates R8 (misuse goes undetected) and R11 (database privilege misuse).
--
-- Captures: all logons/logoffs, any write or DDL (should be zero),
-- any export/data pump attempt, and SELECT on the most sensitive tables.
--
-- Run as SYSDBA after 01-create-offshore-db-account.sql.
-- Usage:
--   sqlplus sys/<password>@//<host>:1521/ORCLPDB1 as sysdba \
--     @02-configure-oracle-audit.sql
--
-- Audit records land in UNIFIED_AUDIT_TRAIL and can be shipped to your SIEM
-- via Oracle Audit Vault, OCI Logging, or a scheduled export of that view.

SET SERVEROUTPUT ON SIZE UNLIMITED

PROMPT ==========================================================
PROMPT  Policy 1: Session events (logon/logoff)
PROMPT ==========================================================

-- LOGOFF is not a separate auditable action in Unified Auditing;
-- session end is captured automatically with LOGON.
CREATE AUDIT POLICY offshore_sessions
    ACTIONS LOGON;

AUDIT POLICY offshore_sessions BY offshore_access;

PROMPT ==========================================================
PROMPT  Policy 2: Any write, DDL, or object creation
PROMPT  (These should never appear. Any hit is an alert.)
PROMPT ==========================================================

-- The user has no DDL privileges so these will always fail, but auditing
-- the attempts produces evidence of any misuse.
CREATE AUDIT POLICY offshore_writes
    ACTIONS
        INSERT TABLE, UPDATE TABLE, DELETE TABLE,
        CREATE TABLE, DROP TABLE, ALTER TABLE,
        CREATE DATABASE LINK,
        EXECUTE PROCEDURE;

AUDIT POLICY offshore_writes BY offshore_access;

PROMPT ==========================================================
PROMPT  Policy 3: Data Pump export attempts
PROMPT ==========================================================

CREATE AUDIT POLICY offshore_export_attempts
    ACTIONS COMPONENT = DATAPUMP EXPORT;

AUDIT POLICY offshore_export_attempts BY offshore_access;

PROMPT ==========================================================
PROMPT  Policy 4: SELECT on highest-sensitivity tables
PROMPT  Add tables as needed based on the data classification.
PROMPT ==========================================================

CREATE AUDIT POLICY offshore_sensitive_reads
    ACTIONS
        SELECT ON SIEBEL.S_CONTACT,
        SELECT ON SIEBEL.S_ADDR_PER,
        SELECT ON SIEBEL.S_CASE,
        SELECT ON SIEBEL.S_SRV_REQ,
        SELECT ON SIEBEL.S_USER,
        SELECT ON SIEBEL.S_PARTY,
        SELECT ON SIEBEL.S_ORG_EXT,
        SELECT ON SIEBEL.S_POSTN;

AUDIT POLICY offshore_sensitive_reads BY offshore_access;

PROMPT ==========================================================
PROMPT  Verify active policies
PROMPT ==========================================================

SELECT POLICY_NAME, ENABLED_OPT, USER_NAME, SUCCESS, FAILURE
FROM   AUDIT_UNIFIED_ENABLED_POLICIES
WHERE  USER_NAME = 'OFFSHORE_ACCESS'
ORDER BY POLICY_NAME;

PROMPT
PROMPT To query the audit trail for this user:
PROMPT   SELECT EVENT_TIMESTAMP, ACTION_NAME, OBJECT_SCHEMA,
PROMPT          OBJECT_NAME, SQL_TEXT, RETURN_CODE
PROMPT   FROM   UNIFIED_AUDIT_TRAIL
PROMPT   WHERE  DBUSERNAME = 'OFFSHORE_ACCESS'
PROMPT   ORDER BY EVENT_TIMESTAMP DESC;
PROMPT
PROMPT To ship to OCI Logging: enable Database Management in the OCI Console
PROMPT and configure audit log forwarding under Security > Audit.
