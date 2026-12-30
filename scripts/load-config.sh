#!/bin/bash
# Loads the Siebel configuration (screens, fields, workflows...) from one export into a
# database that has business data but no configuration, such as a copy made for reporting.
#
#   ./scripts/load-config.sh NAME            # NAME_%U.dmp in DATA_DIR/dumps, from export-db.sh
#   ./scripts/load-config.sh NAME --check    # only show what would be loaded
#
# Only fills configuration tables that are empty, and adds the tables, columns and indexes that
# the configuration needs. Can be run again after a failure: it continues with what is missing.
# Business data, accounts and responsibilities are not changed, except
# that lists of values are moved to the loaded configuration's main workspace.
# Save the database first: ./scripts/db-snapshot.sh save before-config
export MSYS_NO_PATHCONV=1
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

NAME="${1:-}"
CHECK=false
[ "${2:-}" != --check ] || CHECK=true
if ! [[ "$NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] || { [ $# -gt 1 ] && [ "$CHECK" = false ]; }; then
    sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 1
fi
if [ "$CHECK" = false ]; then
    read -rp "This changes the local Docker database. Have you saved a snapshot of it? Type yes to continue: " answer
    [ "$answer" = yes ] || { echo "Nothing was changed."; exit 1; }
    echo "==> Stopping the Siebel container, so nothing uses the tables meanwhile"
    docker compose stop -t 5 mde
fi
export NAME CHECK LOAD_PARALLEL="${IMPORT_PARALLEL:-2}"

BODY=$(cat << 'SCRIPT'
set -euo pipefail
export ORACLE_SID=${ORACLE_SID:-ORCLCDB} ORACLE_PDB_SID=ORCLPDB1
dumps=/opt/oracle/dumps
log="${dumps}/${NAME}_export.log"
work=$(mktemp -d)
fail() { echo "ERROR: $1" >&2; exit 1; }
sql() { { echo "set heading off feedback off pages 0 lines 4000 trimspool on define off serveroutput on size unlimited"; cat; } | sqlplus -s / as sysdba; }
# Stops at the first error instead of carrying on with half the work done.
must() { local out; out=$({ echo "whenever sqlerror exit failure rollback"; cat; } | sql) || { echo "$out" >&2; fail "$1"; }; [ -z "$out" ] || echo "$out"; }
cleanup() {
    rm -rf "$work"
    sql <<< "declare n number; begin
      select count(*) into n from dba_users where username = 'SIEBEL_CFG_TMP';
      if n > 0 then execute immediate 'drop user siebel_cfg_tmp cascade'; end if;
      for t in (select table_name from dba_tables where owner = 'SYSTEM' and table_name in ('CFG_ROWS', 'CFG_LOAD', 'CFG_NEW', 'CFG_EMPTY')) loop
        execute immediate 'drop table system.' || t.table_name || ' purge'; end loop; end;
/" > /dev/null || true
}
trap cleanup EXIT

[ -f "${dumps}/${NAME}_01.dmp" ] || fail "${NAME}_01.dmp is not in the dumps folder"
grep -qE '^Job .* completed ' "$log" 2>/dev/null || fail "${NAME}_export.log is missing or incomplete. It lists the rows of each table."
grep -qx 'READ WRITE' <<< "$(sql <<< 'select open_mode from v$pdbs;')" || fail "the database is not open"
cleanup; work=$(mktemp -d)

echo "==> Comparing with ${NAME}"
{ echo "create table system.cfg_rows (table_name varchar2(128), n number);"
  echo "begin"
  sed -nE 's/^\. \. exported "SIEBEL"\."([A-Z0-9_$#]+)" .* ([0-9]+) rows$/insert into system.cfg_rows values ('"'\1'"', \2);/p' "$log" | grep -v ', 0);$'
  echo "null; end;"; echo "/"; } > "$work/rows.sql"
must "could not read the export log" < "$work/rows.sql"

# Configuration tables have a REPOSITORY_ID column, except S_REPOSITORY itself and a few others. Old copies and merge history do not count.
config_tables() {   # OWNER: a query for the names of its configuration tables
    cat << SQL
select t.table_name from dba_tables t where t.owner = '$1' and t.table_name like 'S\\_%' escape '\\'
and (t.table_name in ('S_REPOSITORY', 'S_APP_VER') or t.table_name like 'S\\_RTC\\_%' escape '\\' or t.table_name like 'S\\_RR\\_%' escape '\\'
     or exists (select 1 from dba_tab_columns c where c.owner = t.owner and c.table_name = t.table_name and c.column_name = 'REPOSITORY_ID'))
and not regexp_like(t.table_name, '(BAK|BKP|BKUP|TEMP|_OLD|MERGE_LOG|MG_LOG|[0-9]{4,})')
SQL
}
must "could not choose the tables" <<< "create table system.cfg_load as select * from system.cfg_rows where table_name in ($(config_tables SIEBEL));"
must "could not check the tables" << 'SQL'
create table system.cfg_empty (table_name varchar2(128), n number);
declare n number; others number := 0;
begin
  for t in (select r.table_name, l.n from system.cfg_rows r left join system.cfg_load l on l.table_name = r.table_name
            join dba_tables d on d.owner = 'SIEBEL' and d.table_name = r.table_name) loop
    execute immediate 'select count(*) from siebel."' || t.table_name || '" where rownum = 1' into n;
    if n > 0 and t.n is not null then delete from system.cfg_load where table_name = t.table_name;
    elsif n = 0 and t.n is null then others := others + 1; insert into system.cfg_empty select * from system.cfg_rows where table_name = t.table_name; end if;
  end loop;
  commit;
  select count(*) into n from system.cfg_load;
  dbms_output.put_line('    ' || n || ' configuration tables are empty here and will be loaded');
  dbms_output.put_line('    ' || others || ' other tables are also empty here and have rows in the export; they are left empty');
  select count(*) into n from system.cfg_rows r where r.table_name like 'S\_%' escape '\'
  and not exists (select 1 from dba_objects o where o.owner = 'SIEBEL' and o.object_name = r.table_name);
  dbms_output.put_line('    ' || n || ' tables with rows in the export do not exist here; those with configuration will be added');
end;
/
select '      ' || rpad(table_name, 32) || lpad(n, 9) || ' rows' from (select * from system.cfg_load order by n desc) where rownum <= 8;
SQL
rows_in() { sql <<< "select 'N=' || count(*) from system.$1;" | sed -n 's/^N=//p'; }
count=$(rows_in cfg_load)
if [ "$CHECK" = true ]; then
    { sql <<< "select table_name || ' ' || n from system.cfg_load order by 1;"
      echo; echo "Left empty here, although the export has rows:"
      sql <<< "select table_name || ' ' || n from system.cfg_empty order by 1;"; } > "${dumps}/${NAME}_config_tables.log"
    echo "==> Siebel tables that are left empty, with their rows in the export:"
    sql <<< "select table_name || ':' || n from system.cfg_empty where table_name like 'S\\_%' escape '\\' order by 1;" | paste -sd' ' | fold -s -w 150 | sed 's/^/      /'
    echo "==> Nothing was changed. Full lists: ${NAME}_config_tables.log in the dumps folder"; exit 0
fi

par() { printf '%s\n' "USERID='/ as sysdba'" "DIRECTORY=siebel_dumps" "DUMPFILE=${NAME}_%U.dmp" "SCHEMAS=SIEBEL" "$@"; }
run_import() {   # LABEL LOG
    impdp parfile="$work/$2.par" < /dev/null > "$work/$2.out" 2>&1 || true
    cp "$work/$2.out" "${dumps}/load_config_$2.log"
    grep -qE '^Job .* completed' "$work/$2.out" || { grep -E '^(ORA|UDI|LRM)-' "$work/$2.out" | head -5 >&2; fail "$1 failed. Log: load_config_$2.log in the dumps folder"; }
}

echo "==> Reading the table structure of ${NAME} (about 10 minutes)"
must "could not create the temporary schema" <<< "create user siebel_cfg_tmp no authentication default tablespace siebel_data quota unlimited on siebel_data;"
par "REMAP_SCHEMA=SIEBEL:SIEBEL_CFG_TMP" "CONTENT=METADATA_ONLY" "INCLUDE=TABLE/TABLE,TABLE/INDEX/INDEX" "PARALLEL=${LOAD_PARALLEL}" \
    "TRANSFORM=SEGMENT_ATTRIBUTES:N" "TRANSFORM=SEGMENT_CREATION:N" "LOGFILE=siebel_dumps:load_config_structure.log" > "$work/structure.par"
run_import "reading the structure" structure

echo "==> Adding columns this database lacks"
must "could not add columns" << 'SQL'
declare
  added number := 0; widened number := 0; failed number := 0; stmt varchar2(4000);
  function coltype(c dba_tab_columns%rowtype) return varchar2 is begin
    return case
      when c.data_type in ('VARCHAR2', 'CHAR') then c.data_type || '(' || c.char_length || case c.char_used when 'C' then ' CHAR' else ' BYTE' end || ')'
      when c.data_type in ('NVARCHAR2', 'NCHAR') then c.data_type || '(' || c.char_length || ')'
      when c.data_type = 'RAW' then 'RAW(' || c.data_length || ')'
      when c.data_type = 'NUMBER' and c.data_precision is not null then 'NUMBER(' || c.data_precision || ',' || nvl(c.data_scale, 0) || ')'
      when c.data_type = 'NUMBER' and c.data_scale is not null then 'NUMBER(*,' || c.data_scale || ')'
      else c.data_type end;
  end;
  procedure run(s varchar2, ok in out number) is begin
    execute immediate s; ok := ok + 1;
  exception when others then failed := failed + 1; dbms_output.put_line('    WARNING: ' || s || ': ' || sqlerrm);
  end;
begin
  for c in (select d.* from dba_tab_columns d join dba_tables t on t.owner = 'SIEBEL' and t.table_name = d.table_name
            where d.owner = 'SIEBEL_CFG_TMP' and not exists (select 1 from dba_tab_columns h
              where h.owner = 'SIEBEL' and h.table_name = d.table_name and h.column_name = d.column_name)
            order by d.table_name, d.column_id) loop
    stmt := 'alter table siebel."' || c.table_name || '" add ("' || c.column_name || '" ' || coltype(c);
    -- Without a default, a NOT NULL column cannot be added to a table that has rows.
    if c.data_default is not null then stmt := stmt || ' default ' || rtrim(c.data_default, ' ' || chr(10)); end if;
    if c.data_default is not null and c.nullable = 'N' then stmt := stmt || ' not null'; end if;
    run(stmt || ')', added);
  end loop;
  for c in (select d.* from dba_tab_columns d join dba_tab_columns h on h.owner = 'SIEBEL' and h.table_name = d.table_name and h.column_name = d.column_name
            join dba_tables t on t.owner = 'SIEBEL' and t.table_name = d.table_name
            where d.owner = 'SIEBEL_CFG_TMP' and d.data_type = 'VARCHAR2' and h.data_type = 'VARCHAR2'
            and d.char_length > h.char_length) loop
    run('alter table siebel."' || c.table_name || '" modify ("' || c.column_name || '" ' || coltype(c) || ')', widened);
  end loop;
  dbms_output.put_line('    ' || added || ' added, ' || widened || ' made longer, ' || failed || ' failed');
end;
/
SQL

create_missing() {   # QUERY LOG: creates the tables that the query names and that do not exist yet
    must "could not list the missing tables" << SQL
begin execute immediate 'drop table system.cfg_new purge'; exception when others then if sqlcode <> -942 then raise; end if; end;
/
create table system.cfg_new as select distinct table_name from ($1) q
where not exists (select 1 from dba_objects o where o.owner = 'SIEBEL' and o.object_name = q.table_name);
SQL
    new=$(rows_in cfg_new)
    [ "$new" -gt 0 ] || return 0
    par "CONTENT=METADATA_ONLY" 'INCLUDE=TABLE:"IN (SELECT table_name FROM system.cfg_new)"' \
        "TRANSFORM=SEGMENT_ATTRIBUTES:N" "LOGFILE=siebel_dumps:load_config_$2.log" > "$work/$2.par"
    run_import "creating the missing tables" "$2"
}
echo "==> Creating configuration tables this database lacks"
create_missing "select r.table_name from system.cfg_rows r where r.table_name in ($(config_tables SIEBEL_CFG_TMP))" new_config_tables
must "could not add the new tables to the list" <<< "insert into system.cfg_load select r.* from system.cfg_rows r join system.cfg_new n on n.table_name = r.table_name;
commit;"
count=$(rows_in cfg_load)
echo "    ${new} created"

# An older unique index can lack the workspace columns and then rejects valid rows.
echo "==> Matching the indexes of the configuration tables"
must "could not list the configuration tables" <<< "drop table system.cfg_new purge;
create table system.cfg_new as $(config_tables SIEBEL);"
must "could not match the indexes" << 'SQL'
declare
  added number := 0; replaced number := 0; removed number := 0; failed number := 0; seq number := 0; space varchar2(128); aside varchar2(128);
  cursor differing is
    with idx as (select i.owner, i.table_name, i.index_name, i.uniqueness, i.tablespace_name,
                   listagg('"' || c.column_name || '"', ',') within group (order by c.column_position) cols
                 from dba_indexes i join system.cfg_new t on t.table_name = i.table_name
                 join dba_ind_columns c on c.index_owner = i.owner and c.index_name = i.index_name
                 where i.owner in ('SIEBEL', 'SIEBEL_CFG_TMP') and i.table_owner = i.owner and i.index_type = 'NORMAL'
                 group by i.owner, i.table_name, i.index_name, i.uniqueness, i.tablespace_name),
    want as (select * from idx where owner = 'SIEBEL_CFG_TMP' and index_name not like 'SYS\_%' escape '\'),
    have as (select * from idx where owner = 'SIEBEL')
    select nvl(w.table_name, h.table_name) table_name, w.index_name want_name, h.index_name have_name, h.tablespace_name,
           w.uniqueness, w.cols, h.cols have_cols
    from want w full join have h on h.table_name = w.table_name and h.index_name = w.index_name
    where (h.index_name is null and not exists (select 1 from have o where o.table_name = w.table_name and o.cols = w.cols and o.uniqueness = w.uniqueness))
       or (w.index_name is not null and h.index_name is not null and (w.cols <> h.cols or w.uniqueness <> h.uniqueness))
       or (w.index_name is null and h.uniqueness = 'UNIQUE' and h.index_name not like 'SYS\_%' escape '\'
           and exists (select 1 from want o where o.table_name = h.table_name)
           and not exists (select 1 from want o where o.table_name = h.table_name and o.cols = h.cols))
    order by case when w.index_name is null then 0 else 1 end, 1, 2;
  procedure build(d differing%rowtype) is begin
    execute immediate 'create ' || case d.uniqueness when 'UNIQUE' then 'unique ' end || 'index siebel."' || d.want_name || '" on siebel."'
      || d.table_name || '" (' || d.cols || ') tablespace ' || nvl(d.tablespace_name, space);
  end;
begin
  select nvl(max(tablespace_name), 'SIEBEL_DATA') into space from dba_tablespaces where tablespace_name = 'SIEBEL_INDEX';
  for d in differing loop
    aside := null;
    begin
      if d.want_name is null then
        execute immediate 'drop index siebel."' || d.have_name || '"'; removed := removed + 1;
        dbms_output.put_line('    removed unique index ' || d.have_name || ' (' || replace(d.have_cols, '"') || '), which the export does not have');
      elsif d.have_name is null then
        build(d); added := added + 1;
      else
        -- Keep the old index until the new one exists, unless both have the same columns.
        if d.cols = d.have_cols then
          execute immediate 'drop index siebel."' || d.have_name || '"'; build(d);
        else
          seq := seq + 1;
          execute immediate 'alter index siebel."' || d.have_name || '" rename to cfg_old_' || seq; aside := 'cfg_old_' || seq;
          build(d);
          execute immediate 'drop index siebel.' || aside; aside := null;
        end if;
        replaced := replaced + 1;
        if d.uniqueness = 'UNIQUE' then dbms_output.put_line('    ' || d.want_name || ': (' || replace(d.have_cols, '"') || ') is now (' || replace(d.cols, '"') || ')'); end if;
      end if;
    exception when others then
      failed := failed + 1; dbms_output.put_line('    WARNING: index ' || nvl(d.want_name, d.have_name) || ' on ' || d.table_name || ': ' || sqlerrm);
      if aside is not null then execute immediate 'alter index siebel.' || aside || ' rename to "' || d.have_name || '"'; end if;
    end;
  end loop;
  dbms_output.put_line('    ' || added || ' added, ' || replaced || ' replaced, ' || removed || ' removed, ' || failed || ' failed');
end;
/
SQL

echo "==> Loading ${count} configuration tables"
par "CONTENT=DATA_ONLY" 'INCLUDE=TABLE:"IN (SELECT table_name FROM system.cfg_load)"' "TABLE_EXISTS_ACTION=APPEND" \
    "PARALLEL=${LOAD_PARALLEL}" "LOGFILE=siebel_dumps:load_config_data.log" > "$work/data.par"
[ "$count" -eq 0 ] || run_import "loading the configuration" data

echo "==> Creating the other tables that the configuration uses and this database lacks"
create_missing "select d.table_name from dba_tables d join siebel.s_table s on s.name = d.table_name where d.owner = 'SIEBEL_CFG_TMP'" new_tables
echo "    ${new} created, without rows"

echo "==> Moving lists of values to the main workspace of the loaded configuration"
must "could not move the lists of values" << 'SQL'
declare main varchar2(15); ids number; n number;
begin
  select row_id into main from siebel.s_workspace where name = 'MAIN';
  select count(distinct ws_id) into ids from siebel.s_lst_of_val;
  select count(*) into n from siebel.s_lst_of_val where ws_id = main;
  if n > 0 then dbms_output.put_line('    already there');
  elsif ids <> 1 then raise_application_error(-20000, 'S_LST_OF_VAL belongs to ' || ids || ' workspaces, expected 1');
  else
    update siebel.s_lst_of_val set ws_id = main where ws_id is not null;
    dbms_output.put_line('    ' || sql%rowcount || ' values moved'); commit;
  end if;
end;
/
SQL

echo "==> Updating optimizer statistics, so the new tables are not treated as empty"
must "could not update statistics" << 'SQL'
begin
  for t in (select table_name from system.cfg_load union select 'S_LST_OF_VAL' from dual) loop
    dbms_stats.gather_table_stats('SIEBEL', t.table_name, degree => 4, cascade => true, no_invalidate => false, force => true);
  end loop;
end;
/
SQL

echo "==> Checking every table against the export"
result=$(must "could not check the tables" << 'SQL'
declare n number; bad number := 0; ok number := 0;
begin
  for t in (select * from system.cfg_load order by 1) loop
    execute immediate 'select count(*) from siebel."' || t.table_name || '"' into n;
    if n = t.n then ok := ok + 1; else bad := bad + 1; dbms_output.put_line('    ' || t.table_name || ': ' || n || ' of ' || t.n || ' rows'); end if;
  end loop;
  dbms_output.put_line('OK=' || ok || ' BAD=' || bad);
end;
/
SQL
)
grep -v '^OK=' <<< "$result" || true
errors=$(cat "$work"/data.out "$work"/new_*.out 2>/dev/null | grep -E '^ORA-' | grep -vE '^ORA-(39082|31684)' | sort | uniq -c | sort -rn | head -10 || true)
[ -z "$errors" ] || { echo "Errors while loading (see load_config_*.log in the dumps folder):"; echo "$errors"; }
grep -q ' BAD=0$' <<< "$result" || fail "some tables are incomplete. Fix the cause and run this again; it continues with the tables that are still empty."
# The same tables that bootstrap-mde.sh requires.
for t in S_APP_VER S_REPOSITORY S_WORKSPACE S_APPLET; do
    [ "$(sql <<< "select 'N=' || count(*) from siebel.${t} where rownum = 1;")" = "N=1" ] || fail "${t} is still empty, so Siebel cannot start"
done
echo "==> Done: $(sed -n 's/^OK=\([0-9]*\) .*/\1/p' <<< "$result") tables loaded, with the same number of rows as ${NAME}."
echo "==> Removing the temporary copy of the structure (several minutes)"
SCRIPT
)

docker exec -u oracle -e NAME -e CHECK -e LOAD_PARALLEL "$DB_HOST" \
    bash -c 'source ~/.bash_profile 2>/dev/null; exec bash -c "$0"' "$BODY"
[ "$CHECK" = true ] || echo "    Now set Siebel up on it: ./scripts/bootstrap-mde.sh"
