#!/bin/bash
# Moves ORCLPDB1 to the newest time zone data in the image. A new database starts on
# version 32, and Data Pump refuses (ORA-39405) a dump from a database with a newer one.
# Runs while the database is still empty, when this takes a minute or two.

TZ_PDB=${TZ_PDB:-ORCLPDB1}
echo "==> Upgrading the time zone data in ${TZ_PDB}"
tz_versions() {
    sqlplus -s / as sysdba << SQL
SET FEEDBACK OFF HEADING OFF PAGES 0
ALTER SESSION SET CONTAINER = ${TZ_PDB};
SELECT 'TZ ' || version || ' ' || dbms_dst.get_latest_timezone_version FROM v\$timezone_file;
SQL
}
read -r _ tz_now tz_latest <<< "$(tz_versions | grep '^TZ ')"
if [ "${tz_now:-0}" -gt 0 ] && [ "$tz_now" -lt "${tz_latest:-0}" ]; then
    sqlplus -s / as sysdba << SQL
WHENEVER SQLERROR EXIT FAILURE
SET FEEDBACK OFF
ALTER SESSION SET CONTAINER = ${TZ_PDB};
ALTER PLUGGABLE DATABASE CLOSE IMMEDIATE;
ALTER PLUGGABLE DATABASE OPEN UPGRADE;
EXEC dbms_dst.begin_upgrade(${tz_latest})
ALTER PLUGGABLE DATABASE CLOSE IMMEDIATE;
ALTER PLUGGABLE DATABASE OPEN;
DECLARE
  failures PLS_INTEGER;
BEGIN
  dbms_dst.upgrade_database(failures);
  dbms_dst.end_upgrade(failures);
  IF failures > 0 THEN raise_application_error(-20001, failures || ' rows could not be converted'); END IF;
END;
/
EXIT
SQL
fi
read -r _ tz_now tz_latest <<< "$(tz_versions | grep '^TZ ')"
if [ -n "$tz_now" ] && [ "$tz_now" = "$tz_latest" ]; then
    echo "    Time zone version is ${tz_now}"
else
    echo "ERROR: the time zone version is ${tz_now:-unknown}, not ${tz_latest:-the latest}. The import may be refused."
fi
