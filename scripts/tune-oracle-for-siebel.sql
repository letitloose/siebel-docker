-- tune-oracle-for-siebel.sql
-- Oracle tuning required for Siebel 24.x performance.
--
-- Run as SYSDBA while connected to (or able to ALTER SESSION into) the Siebel PDB.
-- Three independent fixes are applied:
--
--   1. Optimizer parameters     — prevents full-table scans; makes the app fast
--   2. Table CACHE hints        — keeps hot config tables in the buffer cache
--   3. ON COMMIT MV → ON DEMAND — prevents workspace creation from taking hours
--
-- Prerequisites:
--   CONNECT / AS SYSDBA  (or a user with ALTER SYSTEM + ALTER TABLE + ALTER M.VIEW)
--
-- Usage (SQL*Plus, already connected as SYSDBA):
--   ALTER SESSION SET CONTAINER = <your_pdb_name>;
--   @tune-oracle-for-siebel.sql
--
-- Or run directly against the PDB:
--   sqlplus sys/<password>@//<host>:<port>/<pdb_service> as sysdba @tune-oracle-for-siebel.sql

SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK ON

PROMPT ==========================================================
PROMPT  SECTION 1: Memory sizing
PROMPT  Size SGA and PGA for the available RAM on this host.
PROMPT  Requires a DB restart to take effect.
PROMPT ==========================================================
PROMPT
PROMPT  *** EDIT THESE VALUES before running. ***
PROMPT  Rule of thumb for a dedicated Siebel DB host:
PROMPT    SGA_MAX_SIZE          = ~60% of available RAM
PROMPT    SGA_TARGET            = same as SGA_MAX_SIZE
PROMPT    PGA_AGGREGATE_TARGET  = ~20% of available RAM
PROMPT  Example for a 20 GB host: SGA=12G, PGA=4G
PROMPT

-- !! Adjust these to match your host's available RAM !!
ALTER SYSTEM SET SGA_MAX_SIZE          = 12G SCOPE=SPFILE;
ALTER SYSTEM SET SGA_TARGET            = 12G SCOPE=SPFILE;
ALTER SYSTEM SET PGA_AGGREGATE_TARGET  = 4G  SCOPE=SPFILE;

PROMPT Memory parameters written to SPfile.
PROMPT A DB restart is required for SGA_MAX_SIZE to take effect.
PROMPT (SGA_TARGET and PGA_AGGREGATE_TARGET can resize dynamically
PROMPT  within SGA_MAX_SIZE after restart.)


PROMPT ==========================================================
PROMPT  SECTION 2: Optimizer parameters
PROMPT  Fixes full-table scans on Siebel's heavily-indexed schema.
PROMPT ==========================================================

-- Oracle default (100) treats index access as equally costly as a full table scan.
-- Siebel's schema is built around indexes. At 20, Oracle strongly prefers them.
ALTER SYSTEM SET optimizer_index_cost_adj = 20 SCOPE=BOTH;

-- Oracle default (0) assumes no index blocks are in the buffer cache.
-- At 90, Oracle accounts for caching, further encouraging index use over FTS.
ALTER SYSTEM SET optimizer_index_caching = 90 SCOPE=BOTH;

-- Prevents bitmap-style execution plans for B-tree indexes.
-- Those plans can perform poorly under Siebel's OLTP-heavy DML pattern.
-- SPFILE only — takes effect after the next DB restart.
ALTER SYSTEM SET "_b_tree_bitmap_plans" = FALSE SCOPE=SPFILE;

-- Flush the shared pool so the new optimizer parameters apply to new queries
-- immediately without waiting for existing cached plans to age out.
ALTER SYSTEM FLUSH SHARED_POOL;

PROMPT Done. Verify:
SELECT NAME, VALUE
FROM   V$PARAMETER
WHERE  NAME IN ('optimizer_index_cost_adj', 'optimizer_index_caching')
ORDER BY NAME;

PROMPT NOTE: _b_tree_bitmap_plans=FALSE takes effect after the next DB restart.


PROMPT ==========================================================
PROMPT  SECTION 3: Table CACHE hints
PROMPT  Keeps frequently-read Siebel config tables in the buffer
PROMPT  cache (Oracle otherwise evicts them under LRU pressure).
PROMPT ==========================================================

-- These five tables are read on virtually every Siebel operation:
--   S_APP_VER   application version / repository metadata
--   S_SYS_PREF  system preferences
--   S_RESP      responsibilities (access control)
--   S_USER      user records
--   S_POSTN     positions (org hierarchy)
-- CACHE pins them at the most-recently-used end of the buffer cache,
-- preventing large table scans from evicting them.
ALTER TABLE SIEBEL.S_APP_VER  CACHE;
ALTER TABLE SIEBEL.S_SYS_PREF CACHE;
ALTER TABLE SIEBEL.S_RESP     CACHE;
ALTER TABLE SIEBEL.S_USER     CACHE;
ALTER TABLE SIEBEL.S_POSTN    CACHE;

PROMPT Done. Verify:
SELECT TABLE_NAME, CACHE
FROM   DBA_TABLES
WHERE  OWNER = 'SIEBEL'
AND    TABLE_NAME IN ('S_APP_VER', 'S_SYS_PREF', 'S_RESP', 'S_USER', 'S_POSTN')
ORDER BY TABLE_NAME;


PROMPT ==========================================================
PROMPT  SECTION 4: ON COMMIT materialized views → ON DEMAND
PROMPT  Fixes integration workspace creation taking hours.
PROMPT ==========================================================
PROMPT
PROMPT  Root cause: SIEBEL-schema MVs with REFRESH ON COMMIT fire a
PROMPT  synchronous full rebuild on every DML commit to their base
PROMPT  tables. Siebel workspace creation touches S_LST_OF_VAL (and
PROMPT  others), which is a base table of one or more custom MVs.
PROMPT  Each commit during the workspace merge triggers a complete MV
PROMPT  rebuild — pegging the DB at 100% CPU for minutes per commit.
PROMPT
PROMPT  Fix: switch all SIEBEL-schema ON COMMIT MVs to ON DEMAND.
PROMPT  Refresh them manually or via Oracle Scheduler as needed.
PROMPT

DECLARE
    v_count NUMBER := 0;
BEGIN
    FOR mv IN (
        SELECT MVIEW_NAME
        FROM   DBA_MVIEWS
        WHERE  OWNER        = 'SIEBEL'
        AND    REFRESH_MODE = 'COMMIT'
        ORDER BY MVIEW_NAME
    ) LOOP
        EXECUTE IMMEDIATE
            'ALTER MATERIALIZED VIEW SIEBEL.' || mv.MVIEW_NAME || ' REFRESH ON DEMAND';
        DBMS_OUTPUT.PUT_LINE('  Changed to ON DEMAND: ' || mv.MVIEW_NAME);
        v_count := v_count + 1;
    END LOOP;

    IF v_count = 0 THEN
        DBMS_OUTPUT.PUT_LINE('  No ON COMMIT materialized views found — nothing to change.');
    ELSE
        DBMS_OUTPUT.PUT_LINE('  Done: ' || v_count || ' view(s) changed to ON DEMAND.');
    END IF;
END;
/

PROMPT Verify:
SELECT MVIEW_NAME, REFRESH_MODE, REFRESH_METHOD, LAST_REFRESH_DATE
FROM   DBA_MVIEWS
WHERE  OWNER = 'SIEBEL'
ORDER BY MVIEW_NAME;


PROMPT ==========================================================
PROMPT  All tuning complete.
PROMPT  Reminder: _b_tree_bitmap_plans=FALSE requires a DB restart.
PROMPT ==========================================================
