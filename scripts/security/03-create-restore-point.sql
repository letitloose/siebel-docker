-- 03-create-restore-point.sql
-- Creates a DB restore point immediately before offshore access begins.
-- Mitigates R11 (misuse of database privileges).
--
-- If the offshore user corrupts or unintentionally modifies the copy,
-- this lets you roll back without rebuilding from the original dump.
--
-- Run as SYSDBA immediately before granting the offshore resource their
-- credentials — not days earlier, as the restore point consumes undo space
-- relative to how much the DB changes after it is created.
--
-- Usage:
--   sqlplus sys/<password>@//<host>:1521/ORCLPDB1 as sysdba \
--     @03-create-restore-point.sql

SET SERVEROUTPUT ON SIZE UNLIMITED

CREATE RESTORE POINT before_offshore_access;

SELECT NAME,
       TO_CHAR(TIME, 'YYYY-MM-DD HH24:MI:SS') AS CREATED_AT,
       GUARANTEE_FLASHBACK_DATABASE
FROM   V$RESTORE_POINT
ORDER BY TIME DESC;

PROMPT
PROMPT Restore point created.
PROMPT
PROMPT Also copy the database files with the containers stopped, or back up the
PROMPT OCI block volume. See docs/setup-from-db-export.md, Part 4.
PROMPT
PROMPT To flash back if needed (run as SYSDBA from the CDB root):
PROMPT   SHUTDOWN ABORT;
PROMPT   STARTUP MOUNT;
PROMPT   FLASHBACK DATABASE TO RESTORE POINT before_offshore_access;
PROMPT   ALTER DATABASE OPEN RESETLOGS;
PROMPT
PROMPT To drop the restore point at engagement end:
PROMPT   DROP RESTORE POINT before_offshore_access;
