# Setting Up a New Environment from a DB Export

How to clone an existing Siebel environment by exporting the database, then importing it into a fresh Docker stack. This covers both local testing and OCI production. The prod export must stay within OCI — do not copy it to a machine outside OCI.

---

## Overview

The import uses `FULL=Y` (not `SCHEMAS=SIEBEL`) so that DB accounts, roles, grants, and password hashes come from the dump.

**Accounts missing from the dump:** Data Pump never exports accounts flagged `oracle_maintained = 'Y'`, even with `FULL=Y`. In our databases that includes `SIEBEL`, `SADMIN`, `GUESTCST`, `SSE_ROLE` and `TBLO_ROLE`. Their grants are exported, so `02-create-missing-accounts.sh` reads the account names from the dump and creates whatever is missing before the import. The recreated accounts get these passwords:

| Account | Password |
| --- | --- |
| `SADMIN` | `AI_USER_PWD` from `.env` |
| `GUESTCST` | `SIEBEL_ANON_PWD` from `.env` |
| `SIEBEL` | `SIEBEL_DB_PWD` from `.env`, or `AI_USER_PWD` if unset |
| Any other user | The same password as in the source database, if `<name>_grants.sql` is next to the dump. Otherwise none, and the user cannot log in until you set one with `ALTER USER` |

**Passwords and grants missing from the dump:** Data Pump gives no warning about any of this. It never exports the accounts above, and when Siebel lives in the container root (`CDB$ROOT`) it leaves out every account with its password. It can also drop some grants in any database. `export-db.sh` saves the accounts, passwords and tablespace names in `<name>_grants.sql` next to the dump, and a list of every grant in `<name>_permissions.list`. The import applies them before loading tables, adds back any grant that is still missing afterwards, and puts tables from any tablespace it does not have in `SIEBEL_DATA`. If either file is missing, run the same `export-db.sh` command again. It adds the file without repeating the export. The export connects `AS SYSDBA`, because nothing less can read passwords. The files contain password hashes and account names, so keep them private and delete them with the dump.

```
Source DB (expdp FULL=Y)
       │
       ▼
  Dump file(s)  ──── local: ./data/dumps/
                └─── OCI:   block volume on new VM (copy within OCI)
       │
       ▼
  Fresh Docker Oracle (impdp FULL=Y EXCLUDE=TABLESPACE)
       │
       ▼
  bootstrap-mde.sh
```

---

## Part 1 — Export the source database

### From a local Docker Oracle

With the `oracle19c` container running and healthy:

```bash
./scripts/export-db.sh dev_full
```

This writes `dev_full_01.dmp`, `dev_full_02.dmp` and so on to `./data/dumps/` (about 6 minutes and 22 GB for the dev database). It refuses to overwrite an existing dump.

### From a remote database (OCI DBaaS)

Run this on the OCI instance that will do the import. Its `oracle19c` container must be running, because it does the export and copy. Set the source in `.env`:

```
EXPORT_CONNECT=//<db-host>:1521/<service-name>
EXPORT_USER=sys
EXPORT_SLIM=true
```

The script checks whether Siebel is in the container root or in a PDB and exports it correctly either way. If `EXPORT_CONNECT` points to the container but Siebel is in one of its PDBs, the script switches to that PDB and prints the connect string it used.

Then run it inside `tmux`, so a dropped connection does not stop it:

```bash
./scripts/export-db.sh prod_full
```

The script asks for the password unless `EXPORT_PWD` is set. It prints the source database and server before it starts, and stops if that database does not contain the Siebel tables.

Oracle writes the dump on the source server. The script then copies each file over the database connection to `DATA_DIR/dumps` and deletes it from the server. If the copy is interrupted, run the same command again.

You need:

- Port 1521 open from the instance to the database server
- An account on the source database that can connect `AS SYSDBA`: `SYS`, or your own if it has that privilege. Set it as `EXPORT_USER`. Oracle does not let SYSDBA connections copy files between databases, so the script creates a temporary account, `SIEBEL_DUMP_COPY_TMP`, for the copy and drops it afterwards. That account can only read and write `EXPORT_DIR`, and it is never in the dump.
- Enough free space for the whole dump on the source server (in `EXPORT_DIR`, default `DATA_PUMP_DIR`) and on the block volume

#### Finding the service name

You need one working connection first. In the OCI Console, open the source database, choose **DB Connection** and copy the **Easy Connect** string (`host:1521/service-name`). An existing connection in a SQL tool works too.

Connect `AS SYSDBA` and list the services:

```sql
select con_id, network_name from v$services where network_name is not null;
```

Then check which container Siebel is in. It is not always a PDB: in OCI dev it is in the container root.

```sql
select c.con_id, c.name from cdb_tables t join v$containers c on c.con_id = t.con_id
where t.owner = 'SIEBEL' and t.table_name = 'S_EVT_ACT';
```

Use a service with the same `con_id` as Siebel. If there are several, use the full name that includes a domain (`something.paas.oracle.com`). If none has a domain, add the database's own (`select value from v$parameter where name = 'db_domain'`). From a PDB both queries show only that PDB; from the root they show every container.

If the root is the only connection you have, use it. The export script finds the PDB that contains Siebel, and asks you to choose only if there is more than one.

Accounts whose names start with `C##` do not come across from the root, because a PDB cannot hold them.

#### Testing the connection

Before exporting, confirm that this is the database you mean to copy, not the live one:

```sql
select sys_context('userenv','con_name') pdb, sys_context('userenv','db_unique_name') db,
       sys_context('userenv','server_host') server from dual;
```

Set `EXPORT_CONNECT` in `.env`, then test it from the instance. The firewall rules block every outside address except the one in `EXPORT_CONNECT`, so apply them again first:

```bash
./scripts/block-outbound.sh
set -a; source .env; set +a
docker compose exec oracle19c sqlplus "${EXPORT_USER}@${EXPORT_CONNECT} as sysdba"
```

- `ORA-12514`: the host is right but the service name is wrong.
- A hang or timeout: the instance cannot reach the server on port 1521. Check the OCI network rules.

#### Export options

Set `EXPORT_PARALLEL=4` to use more workers. Use `--local` to export the local Docker database while `EXPORT_CONNECT` is set.

For a copy that does not need full history, add `--slim` or set `EXPORT_SLIM=true`:

```bash
./scripts/export-db.sh prod_full --slim
```

This leaves out:

- The analytics schemas `JCBAUSCHEMA` and `LMILESCREATE`
- Old copies of tables: any with `BKUP` in the name, plus the ones listed in `SLIM_LEFTOVERS` in the script
- Emails (`S_EVT_MAIL`), audit history and workflow logs. The tables are created empty.
- All activities except templates, in `S_EVT_ACT` and its child tables. Cases will show no activity history.

Use `--exclude-schema` and `--skip-data` to leave out more.

**Do not copy the dump outside OCI.**

---

## Part 2a — Local: build from the dump

Set `DUMP_FILE` in `.env`, using `%U` so every file in the set is found:

```
DUMP_FILE=dev_full_%U.dmp
```

Then, from a regular terminal:

```bash
./scripts/reset.sh
```

This **deletes the current database**, imports the dump and runs bootstrap. On a machine with no database yet, use `./scripts/start.sh` instead.

---

## Part 2b — OCI: build from the dump

The export script leaves the dump in `DATA_DIR/dumps` on the block volume. Set `DUMP_FILE=prod_full_%U.dmp` in `.env`, then run `./scripts/start.sh` for a new environment or `./scripts/reset.sh` to replace an existing database.

For OCI infrastructure setup (block volumes, compute instance, Docker install) see [oci-setup.md](oci-setup.md).

---

## Part 3 — What the build does

`start.sh` builds the images, creates the database, imports the dump and runs bootstrap. Watch the import with:

```bash
docker compose logs -f oracle19c
```

On a new database these setup scripts run in order, after `00-tune-*.sh` sets memory and optimizer options and `00-upgrade-timezone.sh` installs the newest time zone data (without it, Oracle refuses dumps from more recently patched databases):

1. `01-setup.sh` creates the directory object and tablespaces (`SIEBEL_DATA`, `SIEBEL_INDEX`, `SIEBEL_CLONE_DATA`)
2. `02-create-missing-accounts.sh` creates users and roles the dump references but does not define, and applies `<name>_grants.sql` and `<name>_permissions.list` if they exist. Accounts left out of the export are not created
3. `02-import.sh` runs the full import, remapping `SIEBEL_DATA_JCBAUSHEMA` and `SIEBEL_ETL_DATA` to `SIEBEL_DATA`, then restores any missing grants and checks the log. Failed grants to accounts left out of the export are not reported
4. `03-post-import.sh` switches `ON COMMIT` materialized views to `ON DEMAND`

If the import lost grants, users, objects or table data, bootstrap stops before configuring Siebel and lists what was lost. It also stops if `SADMIN` or `GUESTCST` cannot log in with the passwords in `.env` and read the Siebel tables.

See [bootstrap.md](bootstrap.md) for what bootstrap configures.

---

### Protection against contacting live systems

A copied database carries the source's scheduled jobs, mail servers and CaseCenter addresses. Two protections are on by default:

- `block-outbound.sh` adds firewall rules that stop the containers opening connections to anything outside the machine, then tests them. `bootstrap-mde.sh` and `restart.sh` run it before Siebel starts and stop if it fails. The only exception is the database container connecting to `EXPORT_CONNECT`.
- `disable-outbound-data.sh` cancels every waiting Siebel job and replaces the addresses of mail servers, CaseCenter and web services with `blocked.invalid`. `bootstrap-mde.sh` runs it after the import.

Email, CaseCenter and other integrations therefore do not work in the copy. A reboot removes the firewall rules, so the containers do not start by themselves afterwards. Start them with `restart.sh`, which sets the rules again.

Set `ALLOW_OUTBOUND=true` in `.env` before building to turn both off. Never do this for a copy of production. Turning it on later removes the firewall rules but does not bring back the jobs and addresses; rebuild from the dump for that.

#### Limiting who can connect

Set `INBOUND_ALLOW` in `.env` for any copy of production. Only the listed addresses can then reach Siebel, the database and the gateway from other machines:

```
INBOUND_ALLOW=<bastion-private-ip>
```

Use addresses or ranges (`10.0.0.0/29`), separated by commas. `block-outbound.sh` applies it. SSH is not affected, and tunnels through a listed machine keep working. Everyone who can log in to a listed machine can still reach the ports. To undo it, remove the line and run `./scripts/block-outbound.sh`.

#### Protecting an older copy

To protect a copy that was built before these scripts existed:

```bash
./scripts/block-outbound.sh
./scripts/disable-outbound-data.sh
./scripts/restart.sh
```

---

## Part 4 — Optional: offshore access setup

If this environment needs to be accessible to an offshore resource, set these variables in `.env` before running bootstrap:

```
OFFSHORE_ACCESS=true
OFFSHORE_OS_USER=offshore
OFFSHORE_ACCOUNT_EXPIRY=YYYY-MM-DD
OFFSHORE_DB_PWD=<strong-password>
```

Bootstrap will then run the offshore setup scripts automatically:

- `scripts/security/01-create-offshore-db-account.sql` — creates `offshore_access` Oracle user (SELECT-only, 30-min idle timeout, 70-day password life)
- `scripts/security/02-configure-oracle-audit.sql` — Oracle Unified Auditing (logins, writes, Data Pump exports, SELECT on sensitive tables)
- `scripts/security/05-setup-docker-vm-user.sh` — creates a named OS user with SSH-key-only auth, no docker/sudo, hard account expiry

Before handing over credentials, take a restore point by copying the database files with everything stopped. `docker commit` does **not** work for this: the database is in `ORACLE_DATA_DIR` on the host, not in the container.

```bash
./scripts/stop.sh
sudo cp -a ./oracle-data ./oracle-data-before-offshore   # needs as much free space as the database uses
./scripts/restart.sh
```

To roll back:

```bash
./scripts/stop.sh
sudo mv ./oracle-data ./oracle-data-replaced
sudo cp -a ./oracle-data-before-offshore ./oracle-data
./scripts/restart.sh
```

Use your own path if `ORACLE_DATA_DIR` is set in `.env`. On OCI, a block volume backup of the Oracle data volume, taken while the containers are stopped, does the same job.

To go back and forth more often, for example to repeat a test of a SQL script, use named snapshots. They are kept in `DATA_DIR/db-snapshots` and contain the real data, so delete them when you are done:

```bash
./scripts/db-snapshot.sh save before-test
./scripts/db-snapshot.sh restore before-test   # every change since then is lost
./scripts/db-snapshot.sh list
./scripts/db-snapshot.sh delete before-test
```

---

## Troubleshooting

**The Siebel server stops during startup, and `S_APP_VER` and `S_APPLET` are empty**

The source was a copy without Siebel configuration, such as one made for reporting. Load the configuration from an export of an environment that has it (`oci_dev2` in this example). The business data stays as it is:

```bash
./scripts/db-snapshot.sh save before-config
./scripts/load-config.sh oci_dev2 --check   # shows what would be loaded
./scripts/load-config.sh oci_dev2
./scripts/bootstrap-mde.sh
```

If `load-config.sh` stops partway, fix the cause and run it again; it continues with the tables that are still empty. Siebel then behaves like the environment the configuration came from, so the web files must come from that environment too.

**Bootstrap says the import lost data or grants**

Read the listed errors and `impdp_siebel.log` in the dumps directory. If something you need was lost, fix the cause, then run `./scripts/reset.sh`.

If only grants are missing, you do not need to import again. With `EXPORT_CONNECT` set to the source database, `./scripts/compare-grants.sh` shows what is missing and `./scripts/compare-grants.sh --apply` adds it. The source is only read.

**`ORA-01045: user SADMIN lacks CREATE SESSION privilege`**

The import lost grants. Use `./scripts/compare-grants.sh` as above, then run `./scripts/bootstrap-mde.sh`.

If there are many missing grants, tablespaces or skipped tables, check that `<name>_grants.sql` and `<name>_permissions.list` are next to the dump (see "Passwords and grants missing from the dump" above).

**Import fails with `ORA-01658: unable to create INITIAL extent for segment`**

A tablespace ran out of space. Check `AUTOEXTEND` is `ON` for all tablespaces, or increase `MAXSIZE` in `01-setup.sql.template`.

**impdp log shows `REMAP_TABLESPACE` warnings for unknown tablespace names**

The source DB had extra tablespaces not in the remap list. Add a `REMAP_TABLESPACE=<source>:<target>` entry to `02-import.sh` for each one, or set `TRANSFORM=SEGMENT_ATTRIBUTES:N` to drop all storage clauses (slower but avoids the issue entirely).
