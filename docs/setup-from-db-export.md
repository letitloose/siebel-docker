# Setting Up a New Environment from a DB Export

How to clone an existing Siebel environment by exporting the database, then importing it into a fresh Docker stack. This covers both local testing and OCI production. The prod export must stay within OCI — do not copy it to a machine outside OCI.

---

## Overview

The import uses `FULL=Y` (not `SCHEMAS=SIEBEL`) so that DB accounts, roles, grants, and password hashes come from the dump.

**Accounts missing from the dump:** Data Pump never exports accounts flagged `oracle_maintained = 'Y'`, even with `FULL=Y`. In our databases that includes `SIEBEL`, `SADMIN`, `GUESTCST`, `SSE_ROLE` and `TBLO_ROLE`. Their grants are exported, so `02-create-missing-accounts.sh` reads the account names from the dump and creates whatever is missing before the import. No change to the export is needed. The recreated accounts get these passwords:

| Account | Password |
| --- | --- |
| `SADMIN` | `AI_USER_PWD` from `.env` |
| `GUESTCST` | `SIEBEL_ANON_PWD` from `.env` |
| `SIEBEL` | `SIEBEL_DB_PWD` from `.env`, or `AI_USER_PWD` if unset |
| Any other user | None. The user cannot log in until you set one with `ALTER USER` |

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

### From an OCI DBaaS (production)

Copy `scripts/export-db.sh` to the database host and run it there as the `oracle` user, with the environment set for the right database. It needs nothing else from this repo.

```bash
./export-db.sh prod_full --pdb <PDB_NAME>
```

`--pdb` matters: a plain `expdp "/ as sysdba"` connects to the container root and exports the wrong database. The script stops if it is not connected to the PDB you named. The dump goes to the `DATA_PUMP_DIR` directory object; use `--dir` to choose another. The script prints the path and free space before it starts. Set `EXPORT_PARALLEL=4` to use more workers.

**Do not copy the dump outside OCI.** Transfer it to the new OCI VM's block volume (see Part 2b).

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

## Part 2b — OCI: transfer dump to new VM (stays within OCI)

On the DBaaS host, scp the dump files directly to the new VM's block volume. Everything stays within OCI.

```bash
# From the DBaaS host
scp <path printed by export-db.sh>/prod_full_*.dmp opc@<new-vm-private-ip>:/mnt/siebel/data/dumps/
```

Then on the new VM set `DUMP_FILE=prod_full_%U.dmp` in `.env` and run `./scripts/start.sh`.

For OCI infrastructure setup (block volumes, compute instance, Docker install) see [oci-setup.md](oci-setup.md).

---

## Part 3 — What the build does

`start.sh` builds the images, creates the database, imports the dump and runs bootstrap. Watch the import with:

```bash
docker compose logs -f oracle19c
```

On a new database these setup scripts run in order:

1. `01-setup.sh` creates the directory object and tablespaces (`SIEBEL_DATA`, `SIEBEL_INDEX`, `SIEBEL_CLONE_DATA`)
2. `02-create-missing-accounts.sh` creates users and roles the dump references but does not define
3. `02-import.sh` runs the full import, remapping `SIEBEL_DATA_JCBAUSHEMA` and `SIEBEL_ETL_DATA` to `SIEBEL_DATA`, then checks the log
4. `03-post-import.sh` switches `ON COMMIT` materialized views to `ON DEMAND`

If the import lost grants, users, objects or table data, bootstrap stops before configuring Siebel and lists what was lost. It also stops if `SADMIN` or `GUESTCST` cannot log in with the passwords in `.env` and read the Siebel tables.

See [bootstrap.md](bootstrap.md) for what bootstrap configures.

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

---

## Troubleshooting

**Bootstrap says the import lost data or grants**

Read the listed errors and `impdp_siebel.log` in the dumps directory, fix the cause, then run `./scripts/reset.sh`.

**Import fails with `ORA-01658: unable to create INITIAL extent for segment`**

A tablespace ran out of space. Check `AUTOEXTEND` is `ON` for all tablespaces, or increase `MAXSIZE` in `01-setup.sql.template`.

**impdp log shows `REMAP_TABLESPACE` warnings for unknown tablespace names**

The source DB had extra tablespaces not in the remap list. Add a `REMAP_TABLESPACE=<source>:<target>` entry to `02-import.sh` for each one, or set `TRANSFORM=SEGMENT_ATTRIBUTES:N` to drop all storage clauses (slower but avoids the issue entirely).
