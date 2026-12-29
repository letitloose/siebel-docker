-- Lists accounts, objects and grants, for find-missing-grants.awk.
-- A = account (kind, name, whether every Oracle database has it), O = object,
-- G = grant (whether it is recorded as common, then the statement)
select 'A|USER|' || username || '|' || case when oracle_maintained = 'Y' and common = 'YES' then 'Y' else 'N' end from dba_users;
select 'A|ROLE|' || role || '|' || case when oracle_maintained = 'Y' and common = 'YES' then 'Y' else 'N' end from dba_roles;
select 'O|"' || owner || '"."' || object_name || '"' from dba_objects
where object_type in ('TABLE', 'VIEW', 'SEQUENCE', 'PACKAGE', 'PROCEDURE', 'FUNCTION', 'TYPE');
select 'G|' || common || '|GRANT ' || privilege || ' TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_sys_privs;
select 'G|' || common || '|GRANT "' || granted_role || '" TO "' || grantee || '"' || decode(admin_option, 'YES', ' WITH ADMIN OPTION') || ';'
from dba_role_privs;
select 'G|' || common || '|GRANT ' || privilege || ' ON "' || owner || '"."' || table_name || '" TO "' || grantee || '"' || decode(grantable, 'YES', ' WITH GRANT OPTION') || ';'
from dba_tab_privs where type in ('TABLE', 'VIEW', 'SEQUENCE', 'PACKAGE', 'PROCEDURE', 'FUNCTION', 'TYPE');
select 'END' from dual;
