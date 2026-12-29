# siebel-docker

Single-machine Siebel CRM 24.9 stack running in Docker Compose. One MDE container (Gateway + Server + Application Interface combined) backed by Oracle 19c Enterprise.

For a distributed 4-container setup (separate CGW, SES, SAI), see [docs/distributed.md](docs/distributed.md).

---

## Prerequisites

- Docker Desktop (Mac / Windows) or Docker Engine + Compose plugin v2 (Linux)
- A free account on [container-registry.oracle.com](https://container-registry.oracle.com) to pull the Oracle 19c image

**Windows requirements:**
- Docker Desktop with WSL2 backend enabled
- Git for Windows (includes Git Bash) — [git-scm.com](https://git-scm.com/download/win)
- **Docker Desktop memory: set to 8 GB minimum** (Settings → Resources → Memory). The default (2–4 GB) is not enough — Oracle alone needs ~4 GB and the Siebel Server needs another 4 GB.

All shell scripts run in **Git Bash** on Windows. Open Git Bash from the Start menu (or right-click the project folder → "Git Bash Here") and use the same commands as Linux/macOS.

---

## Getting started

### 1. Clone the repo

```bash
git clone <repo-url> siebel-docker
cd siebel-docker
```

### 2. Log in to Oracle Container Registry

```bash
docker login container-registry.oracle.com
```

Accept the Oracle Database licence in your account at container-registry.oracle.com → Database → enterprise (you only need to do this once).

### 3. Add the Oracle Instant Client RPMs

Download the **32-bit** Oracle Instant Client 19.31 RPMs from Oracle's website:

> Database → Technologies → Instant Client → Linux x86 32-bit

Files needed:
- `oracle-instantclient19.31-basic-19.31.0.0.0-1.i386.rpm`
- `oracle-instantclient19.31-sqlplus-19.31.0.0.0-1.i386.rpm`

Place both files in `software/instantclient/`. If you are using shared storage, place them in `$SOFTWARE_DIR/instantclient/` instead and set `SOFTWARE_DIR` in `.env`; the image builds read from it directly.

### 4. Add the Siebel Enterprise Server installer

Extract your Siebel 24.9 installer zip into `software/Siebel_Enterprise_Server/`. The directory must contain `Disk1/` after extraction. If using shared storage, extract into `$SOFTWARE_DIR/Siebel_Enterprise_Server/`.

### 5. Add the database dump

Create a dump with `./scripts/export-db.sh` (see [docs/setup-from-db-export.md](docs/setup-from-db-export.md)) and place its files in `$DATA_DIR/dumps/` (default `./data/dumps/`).

Set `DUMP_FILE` in `.env` (step 7) to match, for example `dev_full_%U.dmp`. Ownership on the dumps directory is set automatically by `start.sh`.

### 6. Add the web assets

Extract your `siebelwebroot_Backup.zip` into `$DATA_DIR/webroot/` (defaults to `./data/webroot/`):

```bash
unzip siebelwebroot_Backup.zip -d "${DATA_DIR:-./data}/webroot/"
mv "${DATA_DIR:-./data}/webroot/siebelwebroot_Backup/"* "${DATA_DIR:-./data}/webroot/"
rmdir "${DATA_DIR:-./data}/webroot/siebelwebroot_Backup"
```

On Windows, run this in Git Bash.

The webroot directory is bind-mounted into the MDE container. Changes on the host are served immediately with no container restart needed.

### 7. Configure .env

```bash
cp .env.example .env
# edit .env
```

**Values you must set:**

| Variable | What it is |
|---|---|
| `ORACLE_PWD` | Password for the Oracle SYS / SYSTEM accounts — set to anything |
| `AI_USER_PWD` | Siebel SADMIN password. If the dump includes SADMIN with its password, this **must match it**; otherwise SADMIN is created with this value |
| `SIEBEL_ANON_PWD` | Siebel GUESTCST (anonymous) password. Same rule as `AI_USER_PWD` |
| `PKI_PWD` | SSL keystore password — set to anything secure |
| `PKI_DOMAIN` | Your domain, e.g. `company.com` — used in TLS certificate SANs |
| `DUMP_FILE` | Dump filename in `$DATA_DIR/dumps/`, with `%U` for multi-file dumps |
| `MDE_HOSTNAME` | Hostname for the MDE container, e.g. `dev01mde01` |
| `SIEBEL_ENTERPRISE` | Name for the Siebel enterprise, e.g. `dev01` |

**If using shared storage (e.g. OCI block volume or NFS mount):**

| Variable | What it is |
|---|---|
| `DATA_DIR` | Path to the shared data root — `dumps/` and `webroot/` must exist under it |
| `SOFTWARE_DIR` | Path to the shared software root — `instantclient/` and `Siebel_Enterprise_Server/` must exist under it |

Everything else can stay at its default for a first run. See the [full variable reference](#env-variable-reference) below.

### 8. Run the start script

One script handles the rest: it sets bind-mount ownership, builds the images, starts the database, and runs the bootstrap. Total time from scratch is ~3 hours.

```bash
./scripts/start.sh
```

On Windows, run this in **Git Bash**.

What it does, in order:

1. `sudo chown -R 54321:54321 data/dumps/` — lets Oracle write its import log
2. `sudo chown -R 29263:29263 siebel-volumes/` — lets Siebel containers write configuration and logs
3. Build `instantclient` and `mde` images (~15–30 min, skipped on re-runs if unchanged)
4. Start `oracle19c` — first run: DB creation (~20 min) + schema import (~2 hrs); subsequent runs start the provisioned database immediately
5. Run `bootstrap-mde.sh` — waits for database health, then configures the Siebel enterprise via the Cloud Gateway REST API (~35 min)

The script is idempotent and safe to re-run.

To watch the database logs during the import (in a separate terminal):
```bash
docker compose logs -f oracle19c
```

See [docs/bootstrap.md](docs/bootstrap.md) for what the bootstrap does step by step and how to troubleshoot.

### 9. Open Siebel

Wait 3–5 minutes after the start script finishes for the object managers to initialise, then open:

```
https://localhost:4443/siebel/app/publicsector/enu
```

Login with `SADMIN` / (value of `AI_USER_PWD` in `.env`).

> Port **4443** is MDE's Application Interface. Port 443 is reserved for the standalone SAI container used in the [distributed setup](docs/distributed.md).

---

## .env variable reference

| Variable | Default | Description |
|---|---|---|
| `DATA_DIR` | `./data` | Root for runtime data — set to a shared mount on OCI/NFS. Subdirs `dumps/` and `webroot/` must exist under it |
| `ORACLE_DATA_DIR` | `./oracle-data` | Directory for Oracle datafiles — on OCI point this at a dedicated Higher Performance block volume |
| `SOFTWARE_DIR` | _(unset)_ | If set, the image builds read from here instead of `./software` — useful for shared storage with the installer RPMs and Siebel zip |
| `IMPORT_PARALLEL` | `1` | Number of parallel workers for the schema import — set to number of OCPUs on OCI for faster imports |
| `ORACLE_PWD` | — | Oracle SYS / SYSTEM password |
| `DUMP_FILE` | — | Data Pump export filename (must be in `$DATA_DIR/dumps/`) |
| `OL_VERSION` | `8` | Oracle Linux major version used as base for images |
| `ORACLE_IC_VERSION` | `19.31` | Instant Client version (must match the RPM filenames) |
| `SIEBEL_VERSION` | `24.9` | Siebel version tag applied to built images |
| `DB_HOST` | `db19sbl249` | Container name / hostname for the Oracle container |
| `DB_PORT` | `1521` | Oracle listener port, published to the host |
| `DB_SERVICE` | `ORCLPDB1` | Oracle PDB service name |
| `PKI_PWD` | — | Password for the SSL keystores baked into Siebel images |
| `PKI_DOMAIN` | `company.com` | Domain used in TLS certificate SANs |
| `GW_HTTP_PORT` | `4091` | Gateway Tomcat HTTP port (internal) |
| `GW_SHUTDOWN_PORT` | `4092` | Gateway Tomcat shutdown port (internal) |
| `GW_REDIRECT_PORT` | `4090` | Gateway Tomcat HTTPS redirect port (internal) |
| `SES_HTTP_PORT` | `5090` | Server Tomcat HTTP port (internal) |
| `SES_SHUTDOWN_PORT` | `5092` | Server Tomcat shutdown port (internal) |
| `SES_REDIRECT_PORT` | `5091` | Server Tomcat HTTPS redirect port (internal) |
| `AI_HTTP_PORT` | `6090` | Application Interface HTTP port (internal) |
| `AI_SHUTDOWN_PORT` | `6092` | Application Interface shutdown port (internal) |
| `AI_REDIRECT_PORT` | `6091` | Application Interface HTTPS port — published as **4443** on the host |
| `AI_USERNAME` | `SADMIN` | Siebel administrator Oracle DB username |
| `AI_USER_PWD` | — | Siebel administrator password |
| `SIEBEL_ENTERPRISE` | `dev01` | Siebel enterprise name |
| `MDE_HOSTNAME` | `dev01mde01` | MDE container hostname |
| `GW_TLS_PORT` | `2320` | Gateway TLS port |
| `SIEBEL_UID` | `29263` | UID of the `oracle` OS user inside Siebel containers |
| `SIEBEL_GID` | `29263` | GID of the `oracle` OS group inside Siebel containers |
| `SIEBEL_PRIMARY_LANG` | `enu` | Primary language code for the enterprise |
| `GW_REGISTRY_PORT` | `2322` | Zookeeper registry port — published from the MDE container |
| `SIEBEL_ANON_PWD` | — | Anonymous / guest login password (username is `GUESTCST`) |
| `CGW_HOSTNAME` | `dev01cgw01` | CGW container hostname — distributed setup only |
| `SES_HOSTNAME` | `dev01ses01` | SES container hostname — distributed setup only |
| `SAI_HOSTNAME` | `dev01sai01` | SAI container hostname — distributed setup only |

---

## Verifying the schema import

After the database is ready, connect and run:

```sql
SELECT app_ver FROM siebel.s_app_ver;
SELECT COUNT(*) FROM siebel.s_contact;
```

Expected: `v24.9` and `30981` respectively.

## Verifying the built images

After the build completes, confirm Siebel installed correctly:

```bash
docker run --rm ol8/siebel/mde-base:24.9np cat /siebel/mde/Siebel_version.properties
```

Expected: `SIEBEL_VERSION=24.9.0.0.0`.

---

## Script quick reference

| Situation | Command |
|---|---|
| Export a database to a dump | `./scripts/export-db.sh NAME` |
| Delete a failed export's files from the source server | `./scripts/clean-failed-export.sh NAME` |
| Block connections to live systems (runs automatically) | `./scripts/block-outbound.sh` |
| Fresh machine / first-time setup | `./scripts/start.sh` |
| Nuke everything and rebuild from dump | `./scripts/reset.sh` |
| Daily restart (already bootstrapped) | `./scripts/restart.sh` |
| Retry a failed bootstrap (DB imported, bootstrap failed) | `./scripts/bootstrap-mde.sh` |

**`reset.sh`** tears down all containers, wipes the Oracle data directory, and calls `start.sh`. Use it to verify repeatability or after replacing the dump file. Dockerfile changes are picked up automatically; pass `--rebuild-images` only to rebuild without the Docker cache.

**`start.sh`** builds images if needed, starts Oracle (which runs init scripts and the dump import on first run), then calls `bootstrap-mde.sh`.

**`restart.sh`** assumes gtwysrvr is already bootstrapped — it starts each service in order and waits for the UI to be ready. Do not use this on a clean slate.

**`bootstrap-mde.sh`** is called by `start.sh`; run it standalone only if the DB import finished but bootstrap failed partway through.

---

## Stopping and restarting

To stop all containers (data is preserved):

```bash
./scripts/stop.sh
```

To start them again without rebuilding or re-bootstrapping:

```bash
./scripts/restart.sh
```

This starts the containers, waits for Oracle, starts the Siebel Tomcats, and tells you when the UI is ready.

> **Never** delete the `ORACLE_DATA_DIR` directory (default `./oracle-data`) without intending a full rebuild — it holds the Oracle datafiles and losing it requires a full 2-hour schema re-import. Use `./scripts/reset.sh` if a full rebuild is what you want.

---

## Key operational notes

- **Changing passwords after first start**: `AI_USER_PWD` and `SIEBEL_ANON_PWD` are only applied when the database is created. If you change them in `.env` afterwards, also update the live database with `ALTER USER SADMIN IDENTIFIED BY "...";` (and `GUESTCST` similarly).
- **Failed import**: run `./scripts/reset.sh` to wipe the database and start clean.
- **Import log**: `data/dumps/impdp_siebel.log`. `ORA-01917` or `ORA-01919` (user or role does not exist) means grants were lost and bootstrap will fail. Verify with the SQL queries above.
- **Re-bootstrapping**: The bootstrap script force-recreates the MDE container every run, wiping its internal gateway state. Running it again does a full reconfiguration from scratch.
- **`ENABLE_ARCHIVELOG`** is hardcoded to `true` — required by Siebel.

---

## Running on OCI

See [docs/oci-setup.md](docs/oci-setup.md) for a step-by-step guide: creating a Block Volume for the large files, spinning up a compute instance, installing Docker, and running the start script.

---

## Distributed (4-container) setup

See [docs/distributed.md](docs/distributed.md) for the architecture using separate CGW, SES, and SAI containers. That setup uses `docker-compose.distributed.yml`.
