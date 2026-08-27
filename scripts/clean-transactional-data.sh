#!/bin/bash
# clean-transactional-data.sh
#
# Removes transactional data from the Siebel schema while preserving:
#   - Siebel repository (application metadata)
#   - LOVs, positions, responsibilities, system users / employee contacts
#   - Internal agency org hierarchy (INT_ORG_FLG = 'Y', 53 orgs)
#   - Zip codes, system preferences, app version
#   - STA test definitions (T_ tables)
#   - Reference lookup tables (CX_OFFENSE_CODE, CX_NYJC_RACE_TB, etc.)
#
# Safe to run repeatedly — TRUNCATE and DELETE on already-empty tables are no-ops.
#
# NO DB-LEVEL FK CONSTRAINTS exist in the Siebel schema (Siebel enforces
# referential integrity at the application layer), so TRUNCATE order does
# not matter for constraint reasons. Order below is logical for clarity only.
#
# Estimated data removed: ~50M+ rows.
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

drop_if_exists() {
    local table="$1"
    echo "    [$(date '+%H:%M:%S')] DROP ${table}"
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
  SELECT COUNT(*) INTO v_count FROM all_tables
  WHERE owner='SIEBEL' AND table_name='${table}';
  IF v_count > 0 THEN
    EXECUTE IMMEDIATE 'DROP TABLE SIEBEL.${table}';
  END IF;
END;
/
EXIT;
SQL
}

echo "==> Siebel transactional data cleanup"
echo "    Target: ORCLPDB1 / SIEBEL schema"
echo "    Start:  $(date)"
echo ""

# ── 1. MATERIALIZED VIEWS ────────────────────────────────────────────────────
# Aggregate case/incident data. Truncate before their base tables so Oracle
# doesn't attempt a fast refresh mid-operation.
echo "==> [1/18] Materialized views"
run_sql "CASE_MV_1/2/3" "
TRUNCATE TABLE SIEBEL.CASE_MV_1;
TRUNCATE TABLE SIEBEL.CASE_MV_2;
TRUNCATE TABLE SIEBEL.CASE_MV_3;
"

# ── 2. CASE DOMAIN ───────────────────────────────────────────────────────────
echo "==> [2/18] Case domain"
run_sql "Case child/extension tables" "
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
run_sql "S_CASE main table (23K rows)" "TRUNCATE TABLE SIEBEL.S_CASE;"

# ── 3. INCIDENT DOMAIN ───────────────────────────────────────────────────────
echo "==> [3/18] Incident domain"
run_sql "Incident tables" "
TRUNCATE TABLE SIEBEL.S_INCIDENT_ATT;
TRUNCATE TABLE SIEBEL.S_INCIDENT_NOTE;
TRUNCATE TABLE SIEBEL.S_INCIDENT_REL;
TRUNCATE TABLE SIEBEL.S_INCIDENT_CON;
TRUNCATE TABLE SIEBEL.S_INCIDNT_ACCNT;
TRUNCATE TABLE SIEBEL.S_INCIDENT;
"

# ── 4. OFFENSE / ARREST / ALLEGATION / REFERRAL ──────────────────────────────
echo "==> [4/18] Offense, arrest, allegation, referral"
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

# ── 5. PUBLIC SECTOR — EVIDENCE / SUSPECTS / DISEASE ─────────────────────────
echo "==> [5/18] Public sector domain (evidence, suspects, disease)"
run_sql "Evidence, suspects, disease" "
TRUNCATE TABLE SIEBEL.S_EVDNC_POSTN;
TRUNCATE TABLE SIEBEL.S_EVIDENCE;
TRUNCATE TABLE SIEBEL.S_SUSPCT;
TRUNCATE TABLE SIEBEL.S_DISEASE_PER;
TRUNCATE TABLE SIEBEL.S_DISEASE_X;
TRUNCATE TABLE SIEBEL.S_DISEASE;
"

# ── 6. ACTIVITY DOMAIN ───────────────────────────────────────────────────────
# ~8.5M rows in S_EVT_ACT and its extension tables.
# S_ACT_CONTACT, S_ACTIVITY_ATT etc. are child rows referencing S_EVT_ACT.
echo "==> [6/18] Activity domain (~8.5M rows)"
run_sql "Activity child/extension/link tables" "
TRUNCATE TABLE SIEBEL.S_ACT_EMP;
TRUNCATE TABLE SIEBEL.S_ACT_CONTACT;
TRUNCATE TABLE SIEBEL.S_ACT_ALARM;
TRUNCATE TABLE SIEBEL.S_ACT_SR;
TRUNCATE TABLE SIEBEL.S_ACTIVITY_ATT;
TRUNCATE TABLE SIEBEL.S_NOTE_ACT;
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
TRUNCATE TABLE SIEBEL.S_EVT_ACT_CSX;
TRUNCATE TABLE SIEBEL.S_CAL_REPT_EVT;
TRUNCATE TABLE SIEBEL.S_EVT_MAIL_STAT;
TRUNCATE TABLE SIEBEL.S_EVT_MAIL;
TRUNCATE TABLE SIEBEL.S_EVT_FUL_REQ;
TRUNCATE TABLE SIEBEL.S_FUL_RECIP;
TRUNCATE TABLE SIEBEL.S_FUL_POSTN;
TRUNCATE TABLE SIEBEL.SNEVT_ACT;
"
run_sql "S_EVT_ACT main table (1.18M rows)" "TRUNCATE TABLE SIEBEL.S_EVT_ACT;"

# ── 7. SERVICE REQUESTS ───────────────────────────────────────────────────────
echo "==> [7/18] Service requests"
run_sql "Service request tables" "
TRUNCATE TABLE SIEBEL.S_SR_ATT;
TRUNCATE TABLE SIEBEL.S_NOTE_SR;
TRUNCATE TABLE SIEBEL.S_SRV_REQ_XM;
TRUNCATE TABLE SIEBEL.S_SRV_REQ1_FNX;
TRUNCATE TABLE SIEBEL.S_SRV_REQ2_FNX;
TRUNCATE TABLE SIEBEL.S_SRV_REQ3_FNX;
TRUNCATE TABLE SIEBEL.S_SRV_REQ4_FNX;
TRUNCATE TABLE SIEBEL.S_SRV_REQ_LOYX;
TRUNCATE TABLE SIEBEL.S_SRV_REQ_X;
TRUNCATE TABLE SIEBEL.S_SRV_REQ_BU;
TRUNCATE TABLE SIEBEL.S_SRV_REQ;
"

# ── 8. OPPORTUNITIES / ORDERS ─────────────────────────────────────────────────
# Tiny row counts (< 10 each) but still transactional.
echo "==> [8/18] Opportunities and orders"
run_sql "Opportunity and order tables" "
TRUNCATE TABLE SIEBEL.S_OPTY_CON;
TRUNCATE TABLE SIEBEL.S_OPTY_POSTN;
TRUNCATE TABLE SIEBEL.S_OPTY_BU;
TRUNCATE TABLE SIEBEL.S_OPTY_TNTX;
TRUNCATE TABLE SIEBEL.S_OPTY_UTX;
TRUNCATE TABLE SIEBEL.S_OPTY_DSGN_REG;
TRUNCATE TABLE SIEBEL.S_OPTY;
TRUNCATE TABLE SIEBEL.S_ORDER_POSTN;
TRUNCATE TABLE SIEBEL.S_ORDER_BU;
TRUNCATE TABLE SIEBEL.S_ORDER_DTL;
TRUNCATE TABLE SIEBEL.S_ORDER_FMX;
TRUNCATE TABLE SIEBEL.S_ORDER_TNTX;
TRUNCATE TABLE SIEBEL.S_ORDER;
"

# ── 9. COMMUNICATION ─────────────────────────────────────────────────────────
echo "==> [9/18] Communication requests (~1.9M rows)"
run_sql "Communication and broadcast tables" "
TRUNCATE TABLE SIEBEL.S_COMM_REQ_SRC;
TRUNCATE TABLE SIEBEL.S_COMM_REQ_PKG;
TRUNCATE TABLE SIEBEL.S_COMM_REQ;
TRUNCATE TABLE SIEBEL.S_BCSTMSG_USER;
TRUNCATE TABLE SIEBEL.S_BRDCST_MSG;
"

# ── 10. NOTES ─────────────────────────────────────────────────────────────────
echo "==> [10/18] Standalone notes"
run_sql "Notes tables" "
TRUNCATE TABLE SIEBEL.S_NOTE_ACCNT;
TRUNCATE TABLE SIEBEL.S_NOTE_CON;
TRUNCATE TABLE SIEBEL.S_NOTE;
"

# ── 11. CONTACTS — non-employees only (selective DELETE) ─────────────────────
# EMP_FLG = 'Y' = employee records loaded with schema import — KEEP (1,003 rows)
# EMP_FLG = 'N' = transactional contacts (case subjects/clients) — DELETE (29,978 rows)
#
# All contact extension tables mirror the same contact population and must
# be cleaned with matching WHERE clauses.
echo "==> [11/18] Non-employee contacts + all extension/address tables (29,978 rows)"
run_sql "Contact extension tables for non-employees" "
DELETE FROM SIEBEL.S_DQ_CON_KEY
  WHERE CON_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_X
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_BU
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_XM
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_FNX
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_TNTX
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_UCMX
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_PSX
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_PS_CONTACT
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_ISS
  WHERE CON_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_ATX
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_CONTACT_ATT
  WHERE CONTACT_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
COMMIT;
"
run_sql "Contact addresses for non-employees" "
DELETE FROM SIEBEL.S_CON_ADDR
  WHERE CON_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
DELETE FROM SIEBEL.S_ADDR_PER
  WHERE ROW_ID IN (
    SELECT ADDR_PER_ID FROM SIEBEL.S_CON_ADDR
    WHERE CON_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N'));
COMMIT;
"
run_sql "S_PARTY_PER entries for non-employee contacts" "
DELETE FROM SIEBEL.S_PARTY_PER
  WHERE PER_ID IN (SELECT ROW_ID FROM SIEBEL.S_CONTACT WHERE EMP_FLG = 'N');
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
run_sql "S_PARTY Household entries" "
DELETE FROM SIEBEL.S_PARTY WHERE PARTY_TYPE_CD = 'Household';
COMMIT;
"

# ── 12. ORGANIZATIONS — external accounts (selective DELETE) ─────────────────
# INT_ORG_FLG = 'Y' = internal agency hierarchy (53 rows) — KEEP
# INT_ORG_FLG = 'N' = external accounts/organizations (28,970 rows) — DELETE
echo "==> [12/18] External organizations + extension/child tables (28,970 rows)"
run_sql "Org extension tables for external orgs" "
DELETE FROM SIEBEL.S_ORG_EXT_PROD
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
DELETE FROM SIEBEL.S_ORG_EXT_XM
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
DELETE FROM SIEBEL.S_ORG_EXT_FNX
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
DELETE FROM SIEBEL.S_ORG_EXT_LSX
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
DELETE FROM SIEBEL.S_ORG_EXT_PSX
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
COMMIT;
"
run_sql "S_ORG_BU and S_ACCNT_POSTN for external orgs" "
DELETE FROM SIEBEL.S_ORG_BU
  WHERE OU_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
DELETE FROM SIEBEL.S_ACCNT_POSTN
  WHERE OU_EXT_ID IN (SELECT ROW_ID FROM SIEBEL.S_ORG_EXT WHERE INT_ORG_FLG = 'N');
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

# ── 13. VALIDATION INSTANCES + PARTY PRODUCTS ─────────────────────────────────
echo "==> [13/18] Validation instances and party products"
run_sql "Validation instances (1.07M rows — linked to case/contact records)" \
    "TRUNCATE TABLE SIEBEL.S_VALDN_INST;"
run_sql "Party products (515K rows — products linked to now-deleted parties)" \
    "TRUNCATE TABLE SIEBEL.S_PARTY_PROD;"
run_sql "Party relationships" \
    "TRUNCATE TABLE SIEBEL.S_PARTY_REL;"

# ── 14. CUSTOM NYJC TRANSACTIONAL TABLES ─────────────────────────────────────
echo "==> [14/18] Custom NYJC transactional tables"
run_sql "CX_CL_ATT / CX_CL_MSTR_ATT (incident attachments)" "
TRUNCATE TABLE SIEBEL.CX_CL_ATT;
TRUNCATE TABLE SIEBEL.CX_CL_MSTR_ATT;
"
run_sql "CX_NYJC_LAWFILE (law enforcement case data — charges, terrorism indicators)" \
    "TRUNCATE TABLE SIEBEL.CX_NYJC_LAWFILE;"
run_sql "CX_NYJC_ERROR_LOG (live operational error log)" \
    "TRUNCATE TABLE SIEBEL.CX_NYJC_ERROR_LOG;"

# ── 15. WORKFLOW / AUDIT / OPERATIONAL LOGS ───────────────────────────────────
# S_WFA_STPRP_LOG alone is 28.7M rows. All logs here are generated by Siebel
# Server operation or user actions — none are reference/configuration data.
echo "==> [15/18] Workflow, audit, and operational logs (~35M rows)"
run_sql "S_WFA_STPRP_LOG (28.7M rows — largest table in schema)" \
    "TRUNCATE TABLE SIEBEL.S_WFA_STPRP_LOG;"
run_sql "WFA instance and analytics logs" "
TRUNCATE TABLE SIEBEL.S_WFA_INSTP_LOG;
TRUNCATE TABLE SIEBEL.S_WFA_INST_LOG;
TRUNCATE TABLE SIEBEL.S_WFA_INSTANCE;
TRUNCATE TABLE SIEBEL.S_WFA_INST_PROP;
TRUNCATE TABLE SIEBEL.S_WFA_DEFN_LOG;
TRUNCATE TABLE SIEBEL.S_WFA_ANLY_TS;
TRUNCATE TABLE SIEBEL.S_WFA_ANLY_INFO;
TRUNCATE TABLE SIEBEL.S_WFA_DATA;
"
run_sql "Audit logs" "
TRUNCATE TABLE SIEBEL.S_AUDIT_ITEM;
TRUNCATE TABLE SIEBEL.S_AUDIT_READ;
"
run_sql "Merge, dedup, and data quality logs" "
TRUNCATE TABLE SIEBEL.S_MERGE_LOG_OBJ;
TRUNCATE TABLE SIEBEL.S_MERGE_LOG_ATTR;
TRUNCATE TABLE SIEBEL.S_MERGE_LOG;
TRUNCATE TABLE SIEBEL.S_DEDUP_RESULT;
TRUNCATE TABLE SIEBEL.S_DQ_ORG_KEY;
"
run_sql "Broadcast messages" "
TRUNCATE TABLE SIEBEL.S_BCSTMSG_USER;
TRUNCATE TABLE SIEBEL.S_BRDCST_MSG;
"
run_sql "Mobile sync / dock tables" "
TRUNCATE TABLE SIEBEL.S_DOCK_TXN_LOG;
TRUNCATE TABLE SIEBEL.S_DOCK_TXN_SET;
TRUNCATE TABLE SIEBEL.S_DOCK_ROUTE_VR;
TRUNCATE TABLE SIEBEL.S_DOCK_SESSION;
TRUNCATE TABLE SIEBEL.S_DOCK_ROUTE_DO;
TRUNCATE TABLE SIEBEL.S_DOCK_STATUS;
"
run_sql "SRM (Siebel Remote Manager)" "
TRUNCATE TABLE SIEBEL.S_SRM_REQUEST;
TRUNCATE TABLE SIEBEL.S_SRM_DATA;
TRUNCATE TABLE SIEBEL.S_SRM_ACT_PARAM;
TRUNCATE TABLE SIEBEL.S_SRM_REQ_PARAM;
TRUNCATE TABLE SIEBEL.S_SRM_TASK_HIST;
"
run_sql "Runtime component logs" "
TRUNCATE TABLE SIEBEL.S_RTC_OBJ_ATTR;
TRUNCATE TABLE SIEBEL.S_RTC_SUB_OBJ;
TRUNCATE TABLE SIEBEL.S_RTC_MOD_OBJ;
"
run_sql "Web service and EAI logs" "
TRUNCATE TABLE SIEBEL.S_WS_MG_LOGOBJ;
TRUNCATE TABLE SIEBEL.S_WS_MG_LOGATTR;
TRUNCATE TABLE SIEBEL.S_WS_MERGE_LOG;
TRUNCATE TABLE SIEBEL.S_EAI_QUEUE_ITM;
"
run_sql "Diagnostics" "
TRUNCATE TABLE SIEBEL.S_DIAG;
TRUNCATE TABLE SIEBEL.S_DIAG_DTL;
TRUNCATE TABLE SIEBEL.S_DIAG_DATA;
"
run_sql "Data propagation history" "
TRUNCATE TABLE SIEBEL.S_DP_RTXN_HIST;
TRUNCATE TABLE SIEBEL.S_DP_MPTXN_HIST;
"
run_sql "Communication manager response log" \
    "TRUNCATE TABLE SIEBEL.S_CM_RESP_LOG;"

# ── 16. EIM STAGING TABLES ────────────────────────────────────────────────────
# All EIM* tables are staging artifacts from the original schema import.
# None are used by the running Siebel application.
echo "==> [16/18] EIM staging tables (leftover from schema import)"
run_sql "EIM staging tables" "
TRUNCATE TABLE SIEBEL.EIM_CON_DTL;
TRUNCATE TABLE SIEBEL.EIM_CONTACT;
TRUNCATE TABLE SIEBEL.EIM_CONTACT_XM;
TRUNCATE TABLE SIEBEL.EIM_CONTACT1;
TRUNCATE TABLE SIEBEL.EIM_FN_CONTACT3;
TRUNCATE TABLE SIEBEL.EIM_ADDR_PER;
TRUNCATE TABLE SIEBEL.EIM_CASE;
TRUNCATE TABLE SIEBEL.EIM_DISEASE_DTL;
TRUNCATE TABLE SIEBEL.EIM_DISEASE;
TRUNCATE TABLE SIEBEL.EIM_ACCOUNT;
TRUNCATE TABLE SIEBEL.EIM_ACCNT_CUT;
TRUNCATE TABLE SIEBEL.EIM_ACCNT_DTL;
TRUNCATE TABLE SIEBEL.EIM_ISS;
"

# ── 17. MV CHANGE-TRACKING LOGS ──────────────────────────────────────────────
# Oracle automatically repopulates these on next DML against their base tables.
echo "==> [17/18] Materialized view change-tracking logs (20 tables)"
run_sql "MLOG\$ and RUPD\$ tables" "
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

# ── 18. BACKUP / TEMP / EXPORT ARTIFACT TABLES ───────────────────────────────
# DROP entirely — not standard Siebel schema tables, will not be recreated.
echo "==> [18/18] Dropping backup/temp/export artifact tables"

# Date-stamped DBA backups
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

# Migration export artifacts
drop_if_exists "EXPORT_TABLE_S_APP_VIEW_RESP"
drop_if_exists "EXPORT_TABLE_S_VIEW"
drop_if_exists "EXPORT_TABLE_S_APP_VIEW"
drop_if_exists "EXPORT_TABLE_S_POSTN_CON"
drop_if_exists "EXPORT_TABLE_S_RESP"
drop_if_exists "EXPORT_TABLE_S_USER"
drop_if_exists "EXPORT_TABLES_POSTN"
drop_if_exists "EXPORT_TABLE_CONTACT_POSITION"

# NYJC error log archives
drop_if_exists "CX_NYJC_ERR_LOG_20240923"
drop_if_exists "CX_NYJC_ERROR_LOG_20241210"

# NYJC backup/env copies
drop_if_exists "CX_NYJC_RACE_TB_BKUP"
drop_if_exists "CX_NYJC_OWNFLTR_BKP"
drop_if_exists "CX_NYJC_OWNFLTR_SIT"

# Contact dedup/migration working tables
drop_if_exists "S_CONTACT_BKUP"
drop_if_exists "S_CONTACT_XM_BKUP"
drop_if_exists "S_CON_ADDR_BKUP"
drop_if_exists "S_CON_ADDR_BKUP1"
drop_if_exists "S_CON_ADDR_PROVIDER_DUPES"
drop_if_exists "ADDR_DUPES_ALL"
drop_if_exists "ADDR_DUPES_ALL_BKUP"
drop_if_exists "NON_DUPES_INTER"
drop_if_exists "CONTACT_NEW_ADDR"
drop_if_exists "PROV_PRIMARY_B4_UPD"

# PROD/UAT environment copies of UI objects (migration artifacts)
drop_if_exists "PROD_S_UI_OBJ_EXP_FL_TEMP"
drop_if_exists "UAT_S_UI_OBJ_EXP_FL_PROD"
drop_if_exists "PROD_S_UI_FILE_TEMP"
drop_if_exists "UAT_S_UI_FILE_TEMP"
drop_if_exists "PROD_S_UI_EXPR_TEMP"
drop_if_exists "UAT_S_UI_EXPR_TEMP"

# WC_ dev/migration working tables
drop_if_exists "WC_PROD_PARAMS_VPCR"
drop_if_exists "WC_LOV_UAT_111325"
drop_if_exists "WC_TEMP"
drop_if_exists "WC_TEMP_DEV_LOV"
drop_if_exists "WC_TEMP_NEW_PDQ"
drop_if_exists "WC_TEMP_EFILES"

# Temp tables
drop_if_exists "TEMP_NYJC_NEW_OBJECTS"
drop_if_exists "TEMP_S_CASE"
drop_if_exists "TEMP_RACE_UPDATE_BKUP"
drop_if_exists "TEMP_RACE_UPDATE"
drop_if_exists "TEMP_TABLE_LIST"

# Custom audit tables
drop_if_exists "CUSTOM_CASE_AUDIT"
drop_if_exists "CUSTOM_CASE_PER_AUDIT"

# Misc one-off working tables
drop_if_exists "APPLET_SRCH_SPEC_VALUES"

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
echo "==> Cleanup complete: $(date)"
echo ""
echo "    Preserved:"
echo "      Siebel repository (application metadata)"
echo "      LOVs (S_LST_OF_VAL: ~4.9M rows)"
echo "      Employee contacts (EMP_FLG=Y: ~1,003 rows)"
echo "      Internal agency hierarchy (INT_ORG_FLG=Y: 53 orgs)"
echo "      Positions, responsibilities, user-responsibility mappings"
echo "      STA test definitions (T_ tables)"
echo "      Zip codes, system preferences, app version"
echo "      Reference lookups (CX_OFFENSE_CODE, CX_NYJC_RACE_TB, etc.)"
echo ""
echo "    Verify key tables are empty:"
echo "      docker compose exec oracle19c sqlplus sys/\${ORACLE_PWD}@//localhost:1521/ORCLPDB1 as sysdba"
echo "      SELECT table_name, num_rows FROM all_tables"
echo "        WHERE owner='SIEBEL' AND table_name IN"
echo "        ('S_CASE','S_CONTACT','S_EVT_ACT','S_WFA_STPRP_LOG','S_INCIDENT')"
echo "        ORDER BY table_name;"
