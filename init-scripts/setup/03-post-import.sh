#!/bin/bash
# Post-import fixes applied after the SIEBEL schema is loaded.
#
# ON COMMIT materialized views refresh synchronously on every DML commit to their
# base tables. Siebel workspace creation touches base tables (e.g. S_LST_OF_VAL),
# triggering a full MV rebuild on each commit. For complex MVs this turns a
# sub-minute workspace creation into an hours-long operation.
#
# All SIEBEL-schema MVs are changed to ON DEMAND here. Schedule refreshes via
# Oracle Scheduler (or manually) based on how frequently the reports need fresh data.

echo "==> Switching all SIEBEL ON COMMIT materialized views to ON DEMAND..."

sqlplus -s / as sysdba << 'EOF'
ALTER SESSION SET CONTAINER = ORCLPDB1;

DECLARE
    v_count NUMBER := 0;
BEGIN
    FOR mv IN (
        SELECT MVIEW_NAME
        FROM DBA_MVIEWS
        WHERE OWNER = 'SIEBEL'
        AND REFRESH_MODE = 'COMMIT'
        ORDER BY MVIEW_NAME
    ) LOOP
        EXECUTE IMMEDIATE 'ALTER MATERIALIZED VIEW SIEBEL.' || mv.MVIEW_NAME || ' REFRESH ON DEMAND';
        DBMS_OUTPUT.PUT_LINE('  Changed: ' || mv.MVIEW_NAME);
        v_count := v_count + 1;
    END LOOP;

    IF v_count = 0 THEN
        DBMS_OUTPUT.PUT_LINE('  No ON COMMIT materialized views found — nothing to change.');
    ELSE
        DBMS_OUTPUT.PUT_LINE('  Done: ' || v_count || ' materialized view(s) changed to ON DEMAND.');
    END IF;
END;
/

EXIT;
EOF

echo "==> Post-import tuning complete."
