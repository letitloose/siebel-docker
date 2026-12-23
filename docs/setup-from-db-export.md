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

The `oracle19c` container must be running and healthy before you can export. If it isn't already up:

```bash
docker compose up -d oracle19c
docker compose ps oracle19c   # wait until STATUS shows (healthy)
```

Use a parfile to avoid shell quoting issues with the password (special characters like `#` break EZConnect parsing when passed through multiple shell layers):

```bash
docker compose exec -u oracle oracle19c bash << 'HEREDOC'
source ~/.bash_profile
cat > /tmp/expdp.par << 'EOF'
USERID='sys/"YOUR_ORACLE_PWD"@//localhost:1521/ORCLPDB1 as sysdba'
FULL=Y
EXCLUDE=TABLESPACE
DIRECTORY=siebel_dumps
DUMPFILE=local_full_%U.dmp
FILESIZE=5G
LOGFILE=local_full_export.log
PARALLEL=2
EOF
expdp parfile=/tmp/expdp.par
HEREDOC
```

Replace `YOUR_ORACLE_PWD` with the value of `ORACLE_PWD` from your `.env`. The dump files appear in `./data/dumps/` as `local_full_01.dmp`, `local_full_02.dmp`, etc. (~6 minutes for a 21 GB dev database).

### From an OCI DBaaS (production)

SSH to the DBaaS host (via bastion) and run expdp as a DBA user:

```bash
expdp "'/ as sysdba'" \
  FULL=Y \
  EXCLUDE=TABLESPACE \
  DIRECTORY=DATA_PUMP_DIR \
  DUMPFILE=prod_full_%U.dmp \
  FILESIZE=5G \
  LOGFILE=prod_full_export.log \
  PARALLEL=4
```

Find where `DATA_PUMP_DIR` points:

```sql
SELECT directory_path FROM dba_directories WHERE directory_name = 'DATA_PUMP_DIR';
```

**Do not copy the dump outside OCI.** Transfer it to the new OCI VM's block volume (see Part 2b).

---

## Part 2a — Local: prepare the environment

The dump is already in `./data/dumps/`. Update `DUMP_FILE` in `.env` to use the `%U` wildcard so impdp discovers all files in the set:

```
DUMP_FILE=local_full_%U.dmp
```

Also comment out `ORACLE_SGA` and `ORACLE_PGA` in `.env` for now — a large SGA (e.g. 12G) causes a shared memory race condition inside DBCA during first-start DB creation. Memory will be tuned after import via the bootstrap tuning script.

```
# ORACLE_SGA=12G
# ORACLE_PGA=4G
```

Wipe the Oracle data directory and recreate it with the correct permissions, then bring Oracle up:

```bash
docker compose down oracle19c
sudo rm -rf ./oracle-data/
mkdir ./oracle-data/
chmod 777 ./oracle-data/      # Oracle container user (uid 54321) needs write access
docker compose up -d oracle19c
```

> **Why `chmod 777`**: the `oracle-data/` directory is a bind mount. After `mkdir` it's owned by your OS user; the Oracle container runs as uid 54321 and can't write to it without this step. Oracle will reset the ownership once it creates its files.

---

## Part 2b — OCI: transfer dump to new VM (stays within OCI)

On the DBaaS host, scp the dump files directly to the new VM's block volume. Everything stays within OCI.

```bash
# From the DBaaS host
scp /path/to/DATA_PUMP_DIR/prod_full_*.dmp opc@<new-vm-private-ip>:/mnt/siebel/data/dumps/
```

Then on the new VM set `DUMP_FILE` in `.env` as above.

For OCI infrastructure setup (block volumes, compute instance, Docker install) see [oci-setup.md](oci-setup.md).

---

## Part 3 — Start Oracle and run the import

Oracle is already up from Part 2a. Watch progress:

```bash
docker compose logs -f oracle19c
```

On a fresh volume the init scripts run automatically:

1. `01-setup.sh` — creates the directory object and tablespaces (`SIEBEL_DATA`, `SIEBEL_INDEX`, `SIEBEL_CLONE_DATA`)
2. `02-create-missing-accounts.sh` — creates users and roles the dump references but does not define
3. `02-import.sh` — runs the full import, remapping `SIEBEL_DATA_JCBAUSHEMA` and `SIEBEL_ETL_DATA` to `SIEBEL_DATA`

`ORA-01917` or `ORA-01919` (user or role does not exist) in `impdp_siebel.log` means grants were lost and bootstrap will fail.

Expected time: ~2 hours for a ~7 GB dump with `IMPORT_PARALLEL=4`. Watch for the line:

```
Job "SYS"."SYS_IMPORT_FULL_01" successfully completed
```

---

## Part 4 — Run bootstrap

```bash
bash scripts/bootstrap-mde.sh
```

This configures Siebel Server, the Cloud Gateway, and Application Interface. See [bootstrap.md](bootstrap.md) for details.

---

## Part 5 — Optional: offshore access setup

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

After bootstrap, take a Docker snapshot as a restore point before handing over credentials:

```bash
docker commit oracle oracle-snapshot-before-offshore
```

To roll back to this snapshot:

```bash
docker compose stop oracle
docker tag oracle oracle-backup-$(date +%Y%m%d)   # keep the current state if needed
docker tag oracle-snapshot-before-offshore oracle
docker compose start oracle
```

The manual restore point script (`scripts/security/03-create-restore-point.sql`) is an alternative if Oracle Flashback logging is enabled, but Docker commit is more reliable in a containerised environment.

---

## Troubleshooting

**Import fails with `ORA-39083: Object type USER failed to create`**

The dump contains users that already exist (e.g. from a previous partial import). Drop the Oracle data volume and retry:

```bash
docker compose down oracle && docker volume rm siebel-docker_oracle-data
```

**Import fails with `ORA-01658: unable to create INITIAL extent for segment`**

A tablespace ran out of space. Check `AUTOEXTEND` is `ON` for all tablespaces, or increase `MAXSIZE` in `01-setup.sql.template`.

**impdp log shows `REMAP_TABLESPACE` warnings for unknown tablespace names**

The source DB had extra tablespaces not in the remap list. Add a `REMAP_TABLESPACE=<source>:<target>` entry to `02-import.sh` for each one, or set `TRANSFORM=SEGMENT_ATTRIBUTES:N` to drop all storage clauses (slower but avoids the issue entirely).
