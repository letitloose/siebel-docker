# Siebel Seed / Reference Data — Cleanup & Repository Migration Analysis

**Version:** 1.0  
**Date:** August 2026  
**Companion to:** `transactional-data-analysis.md`, `admin-runbook-analysis.md`  
**Audience:** Tech Leads, Siebel Admins

---

## Background

For several years this environment has served dual duty: active development and POC sandboxing. During that time, seed and reference data — primarily LOVs — were modified directly via the Siebel admin UI, bypassing the workspace. The result is a dev schema whose reference data has drifted from production and cannot be trusted as a baseline.

The runbook analysis (`admin-runbook-analysis.md`) identified these as **Bucket 1 — Repository Objects**: items that should be workspace-managed but have accumulated years of manual admin-UI edits, and consequently appear in the deployment runbook as manual migration steps.

This document scopes:
1. Which tables actually hold contaminated seed data (the answer is narrower than expected)
2. What is contamination vs. what is a repository concern
3. How to restore the contaminated tables from production
4. How to migrate management to Siebel workspaces going forward
5. How the Docker setup enables clean dev/sandbox separation

---

## Key Finding: Most Bucket 1 Items Are a Repository Problem, Not a Data Problem

A schema inspection of this environment clarifies something important before scoping the work.

In Siebel 24.x, most of the Bucket 1 items from the runbook **do not have separate runtime data tables**. They live entirely within Siebel's repository tables (S_FIELD, S_APPLET, S_WFR_PROC*, etc.) and are managed exclusively through workspaces/Web Tools. There is no admin-UI data table to restore for these items:

| Runbook Item | Expected Runtime Table | Actual State |
|---|---|---|
| Runtime Events / Action Sets | S_RTE_ACTNSET, S_RTE_ACTN | **Tables do not exist** — fully repository-managed in 24.x |
| Personalization | S_PRSNLZTN_RLST, S_PRSNLZTN_RULE | **Tables do not exist** — fully repository-managed |
| Serialization Rules | S_SER_RULE | **Table does not exist** — fully repository-managed |
| Manifest Files / Admin / Expression | S_APL_MF_DEF | **Table does not exist** — fully repository-managed |
| Workflow Process Definitions | S_WFR_PROC, S_WFR_STP, etc. | **Repository tables** (6,410 processes, 54K steps) |

**For these items, the contamination is in the repository, not in a data table.** Fixing them requires repository management (workspace export/import via SIF), not SQL restore. This is addressed separately under [Repository Management Strategy](#repository-management-strategy).

**Two items do have data tables that are contaminated:**

| Item | Table | Rows | Status |
|---|---|---|---|
| **LOVs** | S_LST_OF_VAL | 4,983,190 | Contaminated — dev/POC LOVs mixed with production |
| **State Models** | S_STATE_MODEL | 122 | Probably clean — small, 82 standard + 40 NYJC custom |

There is also one additional artifact table to investigate:

| Table | Rows | Status |
|---|---|---|
| S_LST_OF_VAL_NOV1325 | 3,915,312 | Investigate — not a standard Siebel table; appears to be a migration snapshot |

---

## LOV Analysis — The Primary Target

### Scale

- **4,582 distinct LOV types**, 4,983,190 total rows
- Top types by volume: LOV_TYPE (583K), PUB_OFFENSE_NAME (179K), TODO_TYPE (116K), SR_AREA (85K), NYJC-specific types (22–66K each)

### Contamination Evidence

The `CREATED_BY` breakdown reveals the contamination:

| Creator | Rows | Interpretation |
|---|---|---|
| 0-1 | 4,081,557 | System seed — shipped by Oracle/Siebel, safe to trust |
| All non-system creators | ~901,000 | Mix of production additions + dev/POC additions |

The 901K non-system rows are the contamination surface. They are a mix of:
- **Production LOVs**: legitimate values added over years of real use
- **Dev LOVs**: values added for development features
- **POC LOVs**: values added for sandboxing/demos and never removed

Without a production baseline to compare against, it is not possible to determine which of the 901K rows are safe. **The only reliable path is to restore from production.**

### S_LST_OF_VAL_NOV1325 — Investigate Before Acting

This table has identical columns to S_LST_OF_VAL and contains 3.9M rows of LOV data (sample shows entries like `INS_VEHICLE_COVERAGE_TYPE`, `FINS_DTU_OPERATION` — Insurance/Financial industry LOV types not expected in a NYJC Public Sector system). It is not a standard Siebel table name and does not appear in standard schema documentation.

**Hypothesis**: This is a migration snapshot created during an earlier database import, similar to the `EXPORT_TABLE_*` and date-stamped backup tables identified in the transactional analysis. If so, it is a DROP candidate, not a restore candidate.

**Verification query to run against production:**
```sql
SELECT COUNT(*) FROM SIEBEL.S_LST_OF_VAL_NOV1325;
```
If this table does not exist in production, it is a local artifact and should be DROPped.

### State Model Assessment

S_STATE_MODEL contains 122 rows: 82 standard Siebel state models and 40 NYJC-custom state models (identified by NYJC prefix in NAME or BUSCOMP_NAME). State model transitions and authorized positions are not stored in separate data tables in this environment — they appear to be fully repository-managed in 24.x.

Given the small row count and that these state models are structural definitions (not likely to accumulate POC drift), this table is **lower priority than S_LST_OF_VAL**. Verify against production before treating it as contaminated.

---

## Restore Strategy: S_LST_OF_VAL from Production

### Step 1 — Export from Production

```bash
expdp SIEBEL/password@PROD_SID \
  TABLES=SIEBEL.S_LST_OF_VAL \
  DUMPFILE=lov_prod_$(date +%Y%m%d).dmp \
  LOGFILE=lov_prod_export.log \
  DIRECTORY=DATA_PUMP_DIR
```

The production dump drops into `data/dumps/` on the Docker host, which is mounted into the oracle19c container at `/opt/oracle/dumps`.

### Step 2 — Validate the Export

Before touching dev, confirm what we're getting:

```sql
-- On production: confirm expected row count and type count
SELECT COUNT(*) TOTAL_ROWS, COUNT(DISTINCT TYPE) DISTINCT_TYPES FROM SIEBEL.S_LST_OF_VAL;
```

Cross-check against dev numbers (4,983,190 rows, 4,582 types). The prod row count will be the post-restore dev count.

### Step 3 — Truncate and Reload in Dev

```bash
# Connect to oracle19c container
docker compose exec -T oracle19c bash -c "sqlplus -s 'sys/\"${ORACLE_PWD}\"@//localhost:1521/ORCLPDB1 as sysdba'" << 'EOF'
TRUNCATE TABLE SIEBEL.S_LST_OF_VAL;
-- Also truncate the MLOG$ tracking table (safe -- repopulates on next DML)
TRUNCATE TABLE SIEBEL.MLOG\$_S_LST_OF_VAL;
EXIT;
EOF

# Import production LOVs
docker compose exec -T oracle19c bash -c "
  impdp sys/${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba \
    DUMPFILE=lov_prod_YYYYMMDD.dmp \
    TABLE_EXISTS_ACTION=REPLACE \
    LOGFILE=lov_prod_import.log \
    DIRECTORY=DATA_PUMP_DIR
"
```

### Step 4 — Clear the LOV Cache

Siebel caches LOVs in memory. After import, clear via the admin UI:

`Administration - Application > System Preferences > Clear Cache`

Or via srvrmgr if the MDE container is running:

```
srvrmgr> set server siebses1
srvrmgr> task run component SRProc with ModeOption=UpdateCache
```

### Scripting Note

This sequence will be added to `scripts/restore-seed-data.sh` alongside `clean-transactional-data.sh`. The two scripts have different lifecycles:

- `clean-transactional-data.sh` — run to reset test data between test runs
- `restore-seed-data.sh` — run once to establish the production baseline; re-run only when a new production snapshot is available

---

## Repository Management Strategy

For the remaining Bucket 1 items (State Models beyond S_STATE_MODEL, Runtime Events, Personalization, Serialization Rules, Manifest, Workflow Definitions) — the contamination is in the repository itself, not in data tables.

### What This Means

These objects exist in Siebel's internal repository tables (S_APPLET, S_BC, S_FIELD, S_WFR_PROC, etc.). In dev/sandbox, they have accumulated changes made outside workspaces. When these changes were later "promoted" via the runbook, they bypassed workspace tracking and left the repository out of sync with what developers expected.

### The Fix (Two Parts)

**Part A — Immediate: Stop the Bleeding**

From this point forward, all changes to the following must be made in Web Tools while connected to a developer workspace — never through the admin UI directly:

| Object | Admin UI Path (no longer permitted for changes) | Web Tools Path |
|---|---|---|
| LOVs | Administration > LOVs | Web Tools > LOVs |
| State Models | Administration > Cases > State Models | Web Tools > State Models |
| Runtime Events / Action Sets | Administration > Runtime Events | Web Tools > Action Sets |
| Personalization Rules | Administration > Personalization | Web Tools > Personalization |
| Serialization Rules | Administration > Cases > Serialization | Web Tools > Serialization Rules |
| Manifest Files | Administration > Application > Manifest Files | Web Tools > Manifest Files |
| Workflow Definitions | Administration > Business Process | Web Tools > Workflow Processes |

Siebel does not technically enforce this — it is a team policy. The following items in the dev handbook should be updated to reflect this:
- Development setup guide: add "always connect to a workspace before making config changes"
- Pre-release checklist: add "no admin-UI config changes since last workspace promotion"

**Part B — Longer Term: Audit and Clean the Repository**

A dedicated spike to compare the dev repository state against production will surface dev-only repository objects that need to be removed or promoted properly. The approach:

1. Export the dev repository (Siebel Tools: `File > Export`) as a SIF file
2. Export the production repository
3. Diff the SIF files to identify dev-only objects
4. Decide per-object: merge to workspace (legitimate feature), delete (POC artifact), or leave (harmless)

This is a Siebel Tools/architect exercise, not a SQL exercise, and is out of scope for the current sprint. It is worth scheduling as a dedicated session with the developer who knows the workspace history.

---

## Docker Environment Strategy

The historical reason for contamination is that the same environment served both purposes. The Docker setup eliminates that constraint — two isolated stacks can run from the same compose file.

### Two Stacks

The existing `docker-compose.yml` is fully parameterized via `.env`. A second environment runs from the same file with a separate env file:

```
.env              → dev (port 4443, enterprise dev01, oracle-data/)
.env.sandbox      → sandbox (port 5443, enterprise sandbox01, oracle-data-sandbox/)
```

Key `.env.sandbox` overrides:

```bash
# .env.sandbox
SIEBEL_ENTERPRISE=sandbox01
MDE_HOSTNAME=sandbox01mde01
ORACLE_DATA_DIR=./oracle-data-sandbox
DATA_DIR=./data-sandbox
GW_REGISTRY_PORT=2422
# Port mappings via docker-compose override (or a separate compose override file)
```

Start the sandbox stack:

```bash
docker compose --env-file .env.sandbox --project-name siebel-sandbox up -d
```

### Baseline Snapshot Strategy

Once dev seed data is restored from production and confirmed clean, snapshot the Oracle data directory as a reusable baseline:

```bash
# After LOV restore + transactional cleanup confirmed good:
scripts/snapshot-baseline.sh   # to be written: tar oracle-data/ with timestamp
```

New sandbox environments start from this snapshot, guaranteeing they begin with known-good seed data regardless of what POC work runs in them:

```bash
# Stand up a fresh sandbox from baseline:
scripts/restore-baseline.sh sandbox01
docker compose --env-file .env.sandbox --project-name siebel-sandbox up -d
```

### Environment Roles

| Environment | Purpose | Seed Data | Transactional Data |
|---|---|---|---|
| **Dev** | Active development, regression suite | Production baseline + current workspace | Clean test dataset (from clean-transactional-data.sh) |
| **Sandbox** | POC work, demos, admin training | Production baseline snapshot | Empty or scenario-specific |
| **CI** | Automated regression (STA/Jenkins) | Production baseline snapshot | Clean test dataset |

The critical property: sandbox can be trashed and rebuilt from baseline without affecting dev or CI.

---

## Implementation Phases

| Phase | What | Prerequisite | Effort |
|---|---|---|---|
| **1** | Verify S_LST_OF_VAL_NOV1325 does not exist in production; if absent, DROP it in dev | Access to prod DB | Trivial |
| **2** | Export production S_LST_OF_VAL to dump file | Access to prod DB | Low — one expdp |
| **3** | Truncate + reload S_LST_OF_VAL in dev from production dump | Phase 2 complete | Low — scripted |
| **4** | Clear LOV cache, smoke test LOV-driven picklists in dev | Phase 3 | Low |
| **5** | Verify S_STATE_MODEL row counts match production; restore if needed | Access to prod DB | Low |
| **6** | Enforce workspace discipline going forward | Team discussion | Zero effort — policy |
| **7** | Write `scripts/restore-seed-data.sh` wrapping Phases 1–5 | Phases 1–5 proven | Low |
| **8** | Create `.env.sandbox` and document sandbox stand-up procedure | Phase 3 complete | Low |
| **9** | Write `scripts/snapshot-baseline.sh` | Phase 7 complete | Low |
| **10** | Repository audit — compare dev vs prod SIF, remove dev-only objects | Siebel Tools access | Medium — dedicated spike |

---

## Open Questions

1. **Does S_LST_OF_VAL_NOV1325 exist in production?** If not, it is a DROP candidate (migration artifact). If yes, verify whether it mirrors S_LST_OF_VAL or serves another purpose before including in restore.

2. **Production DB access method:** What is the mechanism for obtaining the production export? Direct DBA access, or a scheduled export that gets transferred? The `data/dumps/` volume mount makes file staging straightforward once the transfer path is established.

3. **S_STATE_MODEL in production:** Run `SELECT COUNT(*) FROM SIEBEL.S_STATE_MODEL` on production. If it also has ~122 rows and the names align, this table is already clean and restoration can be skipped.

4. **Workflow deployment records (S_WFA_DPLOY_DEF):** 649 activated workflow definitions in dev. These are not repository tables — they record which workflow versions have been activated. After LOV restore and future workspace promotions, workflow re-activation will update this table. No specific restore action needed, but it may be worth aligning with production after the LOV restore is complete.

5. **LOV cache timeout:** Siebel caches LOVs for performance. Confirm whether a container restart of the MDE is sufficient to clear the cache, or whether the `UpdateCache` srvrmgr task is required while the server is running.
