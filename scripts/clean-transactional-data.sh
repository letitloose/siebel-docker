#!/bin/bash
# clean-transactional-data.sh
#
# Removes transactional data from the Siebel schema while preserving:
#   - Siebel repository (application metadata)
#   - LOVs, positions, responsibilities, system users / employee contacts
#   - Internal agency org hierarchy (INT_ORG_FLG = 'Y', 53 orgs)
#   - Zip codes, system preferences, app version
#
# Safe to run repeatedly — TRUNCATE and DELETE on already-empty tables are no-ops.
#
# NO DB-LEVEL FK CONSTRAINTS exist in the Siebel schema (Siebel enforces
# referential integrity at the application layer), so order is for clarity only.
#
# Estimated data removed: ~46M rows (dominated by 28.7M workflow log rows).
#
# Usage:
#   ./scripts/clean-transactional-data.sh [--dry-run]

set -euo pipefail
cd "$(dirname "$0")/.."
source .env

DRY_RUN=false
if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=true
    echo "==> DRY-RUN mode — SQL will be printed but not executed"
fi

run_sql() {
    local label="$1"
    local sql="$2"
    echo "    [$(date '+%H:%M:%S')] ${label}"
    if [ "$DRY_RUN" = "true" ]; then
        echo "$sql"
        return
    fi
    docker compose exec -T oracle19c bash -c \
        "sqlplus -s 'sys/\"${ORACLE_PWD}\"@//localhost:1521/ORCLPDB1 as sysdba'" <<SQL
SET FEEDBACK OFF VERIFY OFF
${sql}
EXIT;
SQL
}

echo "==> Siebel transactional data cleanup"
echo "    Target: ORCLPDB1 / SIEBEL schema"
echo "    Start:  $(date)"
echo ""

# ── 1. MATERIALIZED VIEWS ────────────────────────────────────────────────────
# Aggregate case/incident data. Truncate before their base tables
# so Oracle doesn't attempt a fast refresh mid-operation.
echo "==> [1/13] Materialized views"
run_sql "CASE_MV_1 (case aggregate MV)" \
    "TRUNCATE TABLE SIEBEL.CASE_MV_1;"
run_sql "CASE_MV_2 (incident aggregate MV, 18K rows)" \
    "TRUNCATE TABLE SIEBEL.CASE_MV_2;"
run_sql "CASE_MV_3 (empty MV)" \
    "TRUNCATE TABLE SIEBEL.CASE_MV_3;"

# ── 2. CASE DOMAIN ───────────────────────────────────────────────────────────
echo "==> [2/13] Case domain (23K cases, 77K case-persons, etc.)"
run_sql "Case child tables" "
TRUNCATE TABLE SIEBEL.S_NOTE_CASE;
TRUNCATE TABLE SIEBEL.S_CASE_ATT;
TRUNCATE TABLE SIEBEL.S_CASE_DISEASE;
TRUNCATE TABLE SIEBEL.S_CASE_SRV_REQ;
TRUNCATE TABLE SIEBEL.S_CASE_LEAD;
TRUNCATE TABLE SIEBEL.S_CASE_LD_CASE;
TRUNCATE TABLE SIEBEL.S_CASE_LD_POSTN;
TRUNCATE TABLE SIEBEL.S_CASE_LD_CON;
TRUNCATE TABLE SIEBEL.S_CASE_LD_ACCNT;
TRUNCATE TABLE SIEBEL.S_CASE_LD_ASSET;
TRUNCATE TABLE SIEBEL.S_CASE_LD_ATT;
TRUNCATE TABLE SIEBEL.S_CASE_LD_DSEAS;
TRUNCATE TABLE SIEBEL.S_CASE_LD_EVDNC;
TRUNCATE TABLE SIEBEL.S_CASE_LD_HSHLD;
TRUNCATE TABLE SIEBEL.S_CASE_LD_NCDNT;
TRUNCATE TABLE SIEBEL.S_CASE_LD_SRVRQ;
TRUNCATE TABLE SIEBEL.S_CASE_REL;
TRUNCATE TABLE SIEBEL.S_CASE_COPY;
TRUNCATE TABLE SIEBEL.S_CASE_INCIDENT;
TRUNCATE TABLE SIEBEL.S_CASE_PER;
TRUNCATE TABLE SIEBEL.S_CASE_POSTN;
TRUNCATE TABLE SIEBEL.S_CASE_ORG;
TRUNCATE TABLE SIEBEL.S_CASE_BU;
TRUNCATE TABLE SIEBEL.S_CASE_X;
TRUNCATE TABLE SIEBEL.S_CASE_XM;
TRUNCATE TABLE SIEBEL.S_CASE_APPR;
TRUNCATE TABLE SIEBEL.S_CASE_ASSET;
TRUNCATE TABLE SIEBEL.S_CASE_BNFTPLAN;
TRUNCATE TABLE SIEBEL.S_CASE_CHGOFCCM;
TRUNCATE TABLE SIEBEL.S_CASE_LIT;
TRUNCATE TABLE SIEBEL.S_CASE_ORG_GRP;
TRUNCATE TABLE SIEBEL.S_CASE_PER_REL;
TRUNCATE TABLE SIEBEL.S_CASE_PRDINT;
TRUNCATE TABLE SIEBEL.S_CASE_PSX;
TRUNCATE TABLE SIEBEL.S_CASE_SKILL;
TRUNCATE TABLE SIEBEL.S_CASE_SKILL_IT;
TRUNCATE TABLE SIEBEL.S_EVT_CASE;
"
run_sql "S_CASE main table (23K rows)" \
    "TRUNCATE TABLE SIEBEL.S_CASE;"

# ── 3. INCIDENT DOMAIN ───────────────────────────────────────────────────────
echo "==> [3/13] Incident domain (18K incidents, 61K incident-contacts)"
run_sql "Incident tables" "
TRUNCATE TABLE SIEBEL.S_INCIDENT_ATT;
TRUNCATE TABLE SIEBEL.S_INCIDENT_NOTE;
TRUNCATE TABLE SIEBEL.S_INCIDENT_REL;
TRUNCATE TABLE SIEBEL.S_INCIDENT_CON;
TRUNCATE TABLE SIEBEL.S_INCIDNT_ACCNT;
TRUNCATE TABLE SIEBEL.S_INCIDENT;
"

# ── 4. OFFENSE / ARREST / ALLEGATION / REFERRAL ──────────────────────────────
echo "==> [4/13] Offense, arrest, allegation, referral"
run_sql "Offense/arrest/allegation tables" "
TRUNCATE TABLE SIEBEL.S_OFFENSE_CON;
TRUNCATE TABLE SIEBEL.S_OFFENSE_ACT;
TRUNCATE TABLE SIEBEL.S_OFFENSE_ASSET;
TRUNCATE TABLE SIEBEL.S_OFFENSE_ATT;
TRUNCATE TABLE SIEBEL.S_OFFENSE_FORCE;
TRUNCATE TABLE SIEBEL.S_OFFENSE_NOTE;
TRUNCATE TABLE SIEBEL.S_OFFENSE;
TRUNCATE TABLE SIEBEL.S_ARREST_CON;
TRUNCATE TABLE SIEBEL.S_ARREST_OFFNSE;
TRUNCATE TABLE SIEBEL.S_ARREST_ATT;
TRUNCATE TABLE SIEBEL.S_ARREST_FORCE;
TRUNCATE TABLE SIEBEL.S_ARREST_NOTE;
TRUNCATE TABLE SIEBEL.S_ARREST;
TRUNCATE TABLE SIEBEL.S_ALLEGATN_CON;
TRUNCATE TABLE SIEBEL.S_ALLEGATION;
TRUNCATE TABLE SIEBEL.S_REFERRAL;
"

# ── 5. ACTIVITY DOMAIN ───────────────────────────────────────────────────────
# ~8.5M rows. S_EVT_ACT is the parent; all others are extension/child tables.
echo "==> [5/13] Activity domain (~8.5M rows)"
run_sql "Activity child/extension tables" "
TRUNCATE TABLE SIEBEL.S_ACT_EMP;
TRUNCATE TABLE SIEBEL.S_SUSP_ACT;
TRUNCATE TABLE SIEBEL.S_EVT_ACT_CAL;
TRUNCATE TABLE SIEBEL.S_EVT_ACT_FNX;
TRUNCATE TABLE SIEBEL.S_SRV_ACT;
TRUNCATE TABLE SIEBEL.S_EVT_MKTG;
TRUNCATE TABLE SIEBEL.S_EVT_CAL;
TRUNCATE TABLE SIEBEL.S_EVT_ACT_FSX;
TRUNCATE TABLE SIEBEL.S_SALES_ACT;
TRUNCATE TABLE SIEBEL.S_EVT_ACT_LSX;
TRUNCATE TABLE SIEBEL.S_EVT_ACT_X;
TRUNCATE TABLE SIEBEL.S_CAL_REPT_EVT;
TRUNCATE TABLE SIEBEL.S_EVT_MAIL;
TRUNCATE TABLE SIEBEL.SNEVT_ACT;
"
run_sql "S_EVT_ACT main table (1.18M rows)" \
    "TRUNCATE TABLE SIEBEL.S_EVT_ACT;"

# ── 6. COMMUNICATION ─────────────────────────────────────────────────────────
echo "==> [6/13] Communication requests (~1.9M rows)"
run_sql "Communication tables" "
TRUNCATE TABLE SIEBEL.S_COMM_REQ_SRC;
TRUNCATE TABLE SIEBEL.S_COMM_REQ_PKG;
TRUNCATE TABLE SIEBEL.S_COMM_REQ;
TRUNCATE TABLE SIEBEL.S_BCSTMSG_USER;
TRUNCATE TABLE SIEBEL.S_BRDCST_MSG;
"

# ── 7. CONTACTS — non-employees only (selective DELETE) ──────────────────────
# EMP_FLG = 'Y' = employee records loaded with schema import — KEEP (1,003 rows)
# EMP_FLG = 'N' = transactional contacts (case subjects/clients) — DELETE (29,978 rows)
echo "==> [7/13] Non-employee contacts (29,978 rows) + linked party records"
run_sql "Contact child tables for non-employees" "
DELETE FROM SIEBEL.S_DQ_CON_KEY
WHERE CON_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_X
WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_BU
WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
COMMIT;
"
run_sql "S_PARTY Person entries for non-employee contacts" "
DELETE FROM SIEBEL.S_PARTY
WHERE PARTY_TYPE_CD = 'Person'
  AND ROW_ID IN (SELECT PAR_ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
COMMIT;
"
run_sql "S_CONTACT non-employees" "
DELETE FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N';
COMMIT;
"
# Household parties (1 row, transactional)
run_sql "S_PARTY Household entries" "
DELETE FROM SIEBEL.S_PARTY WHERE PARTY_TYPE_CD = 'Household';
COMMIT;
"

# ── 8. ORGANIZATIONS — external accounts (selective DELETE) ──────────────────
# INT_ORG_FLG = 'Y' = internal agency hierarchy (53 rows) — KEEP
# INT_ORG_FLG = 'N' = external accounts/organizations (28,970 rows) — DELETE
echo "==> [8/13] External organizations (28,970 rows) + linked party records"
run_sql "S_ORG_EXT_PROD for external orgs" "
DELETE FROM SIEBEL.S_ORG_EXT_PROD
WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
COMMIT;
"
run_sql "S_PARTY Organization entries for external orgs" "
DELETE FROM SIEBEL.S_PARTY
WHERE PARTY_TYPE_CD = 'Organization'
  AND ROW_ID IN (SELECT PAR_ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
COMMIT;
"
run_sql "S_ORG_EXT external orgs" "
DELETE FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N';
COMMIT;
"

# ── 9. CUSTOM NYJC TRANSACTIONAL TABLES ─────────────────────────────────────
echo "==> [9/13] Custom NYJC transactional tables"
run_sql "CX_CL_ATT / CX_CL_MSTR_ATT (incident attachments, 36K + 32K rows)" "
TRUNCATE TABLE SIEBEL.CX_CL_ATT;
TRUNCATE TABLE SIEBEL.CX_CL_MSTR_ATT;
"
run_sql "CX_NYJC_LAWFILE (law enforcement case data — charges, terrorism indicators, 8K rows)" \
    "TRUNCATE TABLE SIEBEL.CX_NYJC_LAWFILE;"
run_sql "CX_NYJC_ERROR_LOG (live operational error log, 9K rows)" \
    "TRUNCATE TABLE SIEBEL.CX_NYJC_ERROR_LOG;"

# ── 10. VALIDATION INSTANCES + PARTY PRODUCTS ────────────────────────────────
echo "==> [10/13] Validation instances and party products"
run_sql "Validation instances (1.07M rows — linked to case records)" \
    "TRUNCATE TABLE SIEBEL.S_VALDN_INST;"
# S_PARTY_PROD links contacts/orgs to products. With those parties gone, these orphan.
run_sql "Party products (515K rows)" \
    "TRUNCATE TABLE SIEBEL.S_PARTY_PROD;"

# ── 10. WORKFLOW / AUDIT / OPERATIONAL LOGS ──────────────────────────────────
# S_WFA_STPRP_LOG is 28.7M rows — the single largest table.
# All logs below are generated by Siebel Server operation, not user business data.
echo "==> [11/13] Workflow and operational logs (~32M rows)"
run_sql "S_WFA_STPRP_LOG (28.7M rows — largest table in schema)" \
    "TRUNCATE TABLE SIEBEL.S_WFA_STPRP_LOG;"
run_sql "WFA instance and analytics logs" "
TRUNCATE TABLE SIEBEL.S_WFA_INSTP_LOG;
TRUNCATE TABLE SIEBEL.S_WFA_INST_LOG;
TRUNCATE TABLE SIEBEL.S_WFA_ANLY_TS;
TRUNCATE TABLE SIEBEL.S_WFA_ANLY_INFO;
TRUNCATE TABLE SIEBEL.S_WFA_DATA;
"
run_sql "Audit logs (1.4M + 234K rows)" "
TRUNCATE TABLE SIEBEL.S_AUDIT_ITEM;
TRUNCATE TABLE SIEBEL.S_AUDIT_READ;
"
run_sql "Merge and dedup logs" "
TRUNCATE TABLE SIEBEL.S_MERGE_LOG_OBJ;
TRUNCATE TABLE SIEBEL.S_MERGE_LOG_ATTR;
TRUNCATE TABLE SIEBEL.S_DEDUP_RESULT;
"
run_sql "Mobile sync, SRM, runtime component, web service logs" "
TRUNCATE TABLE SIEBEL.S_DOCK_TXN_LOG;
TRUNCATE TABLE SIEBEL.S_SRM_REQUEST;
TRUNCATE TABLE SIEBEL.S_SRM_DATA;
TRUNCATE TABLE SIEBEL.S_RTC_OBJ_ATTR;
TRUNCATE TABLE SIEBEL.S_RTC_SUB_OBJ;
TRUNCATE TABLE SIEBEL.S_RTC_MOD_OBJ;
TRUNCATE TABLE SIEBEL.S_WS_MG_LOGOBJ;
TRUNCATE TABLE SIEBEL.S_WS_MG_LOGATTR;
"

# ── 11. EIM STAGING TABLES ───────────────────────────────────────────────────
# Leftover from the original schema import (Data Pump + EIM). Not Siebel runtime tables.
echo "==> [12/13] EIM staging tables (leftover from schema import)"
run_sql "EIM staging tables" "
TRUNCATE TABLE SIEBEL.EIM_CON_DTL;
TRUNCATE TABLE SIEBEL.EIM_CONTACT;
TRUNCATE TABLE SIEBEL.EIM_CASE;
"

# ── 12. MV LOGS + BACKUP/TEMP/EXPORT TABLES ──────────────────────────────────
echo "==> [13/13] MV change-tracking logs and backup/temp/export artifacts"
run_sql "Materialized view change-tracking logs (20 tables)" "
TRUNCATE TABLE SIEBEL.MLOG\$_S_CASE;
TRUNCATE TABLE SIEBEL.MLOG\$_S_CASE_X;
TRUNCATE TABLE SIEBEL.MLOG\$_S_CONTACT;
TRUNCATE TABLE SIEBEL.MLOG\$_S_INCIDENT;
TRUNCATE TABLE SIEBEL.MLOG\$_S_LST_OF_VAL;
TRUNCATE TABLE SIEBEL.MLOG\$_S_OFFENSE;
TRUNCATE TABLE SIEBEL.MLOG\$_S_ORG_EXT;
TRUNCATE TABLE SIEBEL.MLOG\$_S_PARTY;
TRUNCATE TABLE SIEBEL.MLOG\$_S_ADDR_PER;
TRUNCATE TABLE SIEBEL.MLOG\$_EMP;
TRUNCATE TABLE SIEBEL.RUPD\$_S_CASE;
TRUNCATE TABLE SIEBEL.RUPD\$_S_CASE_X;
TRUNCATE TABLE SIEBEL.RUPD\$_S_CONTACT;
TRUNCATE TABLE SIEBEL.RUPD\$_S_INCIDENT;
TRUNCATE TABLE SIEBEL.RUPD\$_S_LST_OF_VAL;
TRUNCATE TABLE SIEBEL.RUPD\$_S_OFFENSE;
TRUNCATE TABLE SIEBEL.RUPD\$_S_ORG_EXT;
TRUNCATE TABLE SIEBEL.RUPD\$_S_PARTY;
TRUNCATE TABLE SIEBEL.RUPD\$_S_ADDR_PER;
TRUNCATE TABLE SIEBEL.RUPD\$_EMP;
"

# Backup/temp/export tables: DROP entirely.
# These are one-off DBA backups and migration artifacts — not standard Siebel schema tables.
# They will NOT be recreated by Siebel. If any are missing, the DROP IF EXISTS pattern
# (via the error-ignore approach below) handles it gracefully.
drop_if_exists() {
    local table="$1"
    local label="${2:-$table}"
    if [ "$DRY_RUN" = "true" ]; then
        echo "    [DRY-RUN] DROP TABLE SIEBEL.${table};"
        return
    fi
    docker compose exec -T oracle19c bash -c \
        "sqlplus -s 'sys/\"${ORACLE_PWD}\"@//localhost:1521/ORCLPDB1 as sysdba'" <<SQL 2>/dev/null || true
SET FEEDBACK OFF VERIFY OFF
DECLARE
  v_count NUMBER;
BEGIN
  SELECT COUNT(*) INTO v_count FROM all_tables WHERE owner='SIEBEL' AND table_name='${table}';
  IF v_count > 0 THEN
    EXECUTE IMMEDIATE 'DROP TABLE SIEBEL.${table}';
    DBMS_OUTPUT.PUT_LINE('Dropped: ${table}');
  END IF;
END;
/
EXIT;
SQL
}

echo "    Dropping backup/temp/export artifact tables..."
drop_if_exists "EXPORT_TABLE_S_APP_VIEW_RESP"
drop_if_exists "EXPORT_TABLE_S_VIEW"
drop_if_exists "EXPORT_TABLE_S_APP_VIEW"
drop_if_exists "EXPORT_TABLE_S_POSTN_CON"
drop_if_exists "EXPORT_TABLE_S_RESP"
drop_if_exists "EXPORT_TABLE_S_USER"
drop_if_exists "EXPORT_TABLES_POSTN"
drop_if_exists "EXPORT_TABLE_CONTACT_POSITION"
drop_if_exists "S_CASE_POSTN_20230331"
drop_if_exists "S_CASE_20230414"
drop_if_exists "S_CASE_20230331"
drop_if_exists "S_CASE_BU_20230331"
drop_if_exists "S_CASE_ATT_20240305"
drop_if_exists "S_CASE_DISEASE_20230331"
drop_if_exists "S_DISEASE_20230331"
drop_if_exists "S_DISEASE_X_20230331"
drop_if_exists "S_WFA_DPLOY_DEF_20230918"
drop_if_exists "S_TMPL_PLANITEM_20241016"
drop_if_exists "CX_NYJC_ERR_LOG_20240923"
drop_if_exists "CX_NYJC_ERROR_LOG_20241210"
drop_if_exists "TEMP_NYJC_NEW_OBJECTS"
drop_if_exists "TEMP_S_CASE"
drop_if_exists "TEMP_RACE_UPDATE_BKUP"
drop_if_exists "TEMP_RACE_UPDATE"
drop_if_exists "TEMP_TABLE_LIST"
drop_if_exists "CUSTOM_CASE_AUDIT"
drop_if_exists "CUSTOM_CASE_PER_AUDIT"
drop_if_exists "CX_NYJC_RACE_TB_BKUP"
drop_if_exists "CX_NYJC_OWNFLTR_BKP"
drop_if_exists "CX_NYJC_OWNFLTR_SIT"

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
echo "==> Cleanup complete: $(date)"
echo ""
echo "    Data preserved:"
echo "      - Siebel repository (application metadata)"
echo "      - LOVs (S_LST_OF_VAL: 4.9M rows)"
echo "      - Employee contacts (S_CONTACT EMP_FLG=Y: ~1,003 rows)"
echo "      - Internal agency hierarchy (S_ORG_EXT INT_ORG_FLG=Y: 53 rows)"
echo "      - Positions, responsibilities, user-responsibility mappings"
echo "      - Zip codes, system preferences, app version"
echo ""
echo "    To verify: check row counts on key tables"
echo "      docker compose exec -T oracle19c bash -c \\"
echo "        \"sqlplus -s sys/\${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba <<< \\"
echo "         'SELECT table_name, num_rows FROM all_tables WHERE owner=\\'SIEBEL\\' AND table_name IN"
echo "          (\\'S_CASE\\',\\'S_CONTACT\\',\\'S_EVT_ACT\\',\\'S_WFA_STPRP_LOG\\') ORDER BY table_name;'\""
