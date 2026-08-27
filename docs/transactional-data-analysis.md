# Siebel Transactional Data Cleanup — Analysis

## Key Finding: No DB-Level FK Constraints

Siebel enforces referential integrity at the application layer only.
`SELECT COUNT(*) FROM all_constraints WHERE owner='SIEBEL' AND constraint_type='R'` → **0**

This means TRUNCATE can run in any order — no constraint violations possible.
Selective DELETEs (contacts, orgs) still need subquery logic to avoid wiping
reference data that shares the same table.

---

## Schema Overview

- **Total tables in SIEBEL schema**: 5,675
- **Populated tables** (num_rows > 0): 1,143
- **Full scan performed**: yes — two passes covering all 1,143 populated tables

---

## Table Categories

### KEEP — Siebel Repository (application metadata)
All tables whose names follow Siebel's metadata naming patterns. Do not touch.

Examples: S_APPLET*, S_VIEW*, S_BC*, S_BUSCOMP*, S_FIELD, S_COLUMN, S_CONTROL*,
S_METH*, S_PROP*, S_SCRN*, S_APPL_WTMPL_IT, S_APPL_WEB_TMPL, S_VIEW_WTMPL_IT,
S_PICKMAP, S_PICKLIST*, S_SYM_STR*, S_BOCOMP, S_JOIN*, S_INDEX_COLUMN,
S_INT_COMP, S_INT_FIELD, S_INTFLD_UPROP, S_INTCOMP_UPROP, S_INT_CKEY*,
S_WFR_PROC_FLOW, S_WFR_PROC_PROP, S_WFR_STP*, S_EIM_ATT_MAP, S_EIM_FK_MAPCOL,
S_UK_ATTJOIN, S_BUSCOMP_UPROP, S_APPLET_UPROP, S_CONTROL_UPROP, S_CONTROL_INTL,
S_SYM_STR*, S_RR_*, S_SEED_MOD_OBJ, S_UI_OBJECT, S_UI_FILE, S_UI_OBJ_EXPR

### KEEP — STA Test Definitions (T_ tables)
These define the Siebel Test Automation test suites — they are the scripts
we will run, not execution results.

| Table | Rows | Notes |
|-------|------|-------|
| T_TEST_STEP | 29,565 | Test step definitions |
| T_EXEC_CFG_ATT | 9,869 | Execution config attributes |
| T_EXEC_CFG_USER | 3,009 | Execution config users |
| T_TEST_SCRIPT | 704 | Test scripts |
| T_EXEC_CONFIG | 1,260 | Execution configurations |
| T_SERVER_CRED | 1,258 | Server credentials |
| T_DATASET_VAL | 1,055 | Dataset values |
| T_DATASET_FIELD | 1,002 | Dataset fields |
| T_DATASET | 226 | Datasets |
| T_MASTER_SUITE | 94 | Master test suites |
| T_TEST_SET | 94 | Test sets |
| T_SUITE_TESTSET | 91 | Suite↔test set links |
| T_TESTSET_SCRPT | 397 | Test set scripts |
| T_AUTO_KEYWORD | 68 | Automation keywords |
| T_SCRIPT_RESULT | 21 | Execution results (small — leave) |

### KEEP — Seed / Reference Data

| Table | Rows | Reason |
|-------|------|--------|
| S_LST_OF_VAL | 4.9M | LOVs — all picklist values |
| S_LST_OF_VAL_NOV1325 | 3.9M | LOV archive variant |
| S_LST_OF_VAL_PROD | 34K | LOV products |
| S_ETL_LOV | 32K | ETL LOV reference |
| S_USER | ~1,009 | All employee logins |
| S_CONTACT (EMP_FLG='Y') | 1,003 | Employee contact records |
| S_PARTY (Position type) | 3,545 | Org position hierarchy |
| S_PARTY (AccessGroup) | 5 | Access groups |
| S_PARTY (UserList) | 184 | System mailing lists |
| S_POSTN_CON | 30K | Employee↔position mappings |
| S_POSTN | 3,467 | Position definitions |
| S_EMP_PER | 1,007 | Employee↔person links |
| S_ORG_EXT (INT_ORG_FLG='Y') | 53 | Internal agency hierarchy |
| S_RESP | 937 | Responsibility definitions |
| S_USER_RESP | (all) | User↔responsibility mappings |
| S_APP_VIEW_RESP | 208K | View↔responsibility mappings |
| S_RESP_UI_POSTN | (all) | Responsibility UI position |
| S_ZIPCODE | 43K | Zip code reference |
| S_SYS_PREF | 475 | System preferences |
| S_APP_VER | 1 | Application version |
| CX_OFFENSE_CODE | 140 | Offense code lookup |
| CX_NYJC_RACE_TB | 301 | Race type lookup |
| CX_NYJC_SPLCAT | 112 | Special case categories |
| CX_PORTAL_AUTH | 105 | Portal authorization codes |
| CX_NYJC_IFSUVIC | 99 | Reference mapping table |
| CX_WSIR_AUTH_CD | 8 | Web service auth codes |
| CX_WSIR_EMAILS | 4 | Web service email config |
| CX_OFF_CD_INT | 24 | Offense code international |
| CX_NYJC_OWNFLTR | 257 | Owner filter config |

---

## TRANSACTIONAL — Cleaned by script

### Materialized Views (truncated before base tables)
| Table | Rows | Notes |
|-------|------|-------|
| CASE_MV_1 | 528 | Aggregates case data |
| CASE_MV_2 | 18,269 | Aggregates incident data |
| CASE_MV_3 | 0 | Empty |

### Case Domain
| Table | Rows |
|-------|------|
| S_CASE | 23,184 |
| S_CASE_BU | 20,681 |
| S_CASE_X | 14,837 |
| S_CASE_XM | 560 |
| S_CASE_PER | 77,369 |
| S_CASE_POSTN | 43,385 |
| S_CASE_ORG | 11,601 |
| S_CASE_INCIDENT | 13,369 |
| S_CASE_REL | 377 |
| S_CASE_COPY | 4,802 |
| S_CASE_DISEASE | 3,142 |
| S_CASE_ATT | 2,952 |
| S_NOTE_CASE | 15,600 |
| S_CASE_SRV_REQ / LEAD / LD_* | ~3 each |
| S_CASE_APPR / ASSET / BNFTPLAN / etc. | 0 |

### Incident Domain
| Table | Rows |
|-------|------|
| S_INCIDENT | 18,269 |
| S_INCIDENT_CON | 61,007 |
| S_INCIDENT_NOTE | 25,254 |
| S_INCIDNT_ACCNT | 16,542 |
| S_INCIDENT_ATT | 531 |
| S_INCIDENT_REL | 71 |

### Offense / Arrest / Allegation
| Table | Rows |
|-------|------|
| S_OFFENSE | 7,410 |
| S_OFFENSE_CON | 2 |
| S_OFFENSE_* (other) | 0 |
| S_ARREST + children | 0 |
| S_ALLEGATION | 1 |
| S_ALLEGATN_CON | 0 |
| S_REFERRAL | 0 |

### Public Sector Domain (evidence, suspects, disease)
| Table | Rows |
|-------|------|
| S_EVIDENCE | 199 |
| S_EVDNC_POSTN | 23 |
| S_SUSPCT | 216 |
| S_DISEASE | 2,652 |
| S_DISEASE_X | 2,399 |
| S_DISEASE_PER | 1 |

### Activity Domain (~8.5M rows)
| Table | Rows |
|-------|------|
| S_EVT_ACT | 1,180,910 |
| S_ACT_EMP | 1,207,008 |
| S_ACT_CONTACT | 20,739 |
| S_ACT_ALARM | 87 |
| S_ACT_SR | 8 |
| S_ACTIVITY_ATT | 9,083 |
| S_NOTE_ACT | 136 |
| S_SUSP_ACT | 1,153,412 |
| S_EVT_ACT_CAL | 1,073,189 |
| S_EVT_ACT_FNX | 1,064,171 |
| S_SRV_ACT | 1,012,519 |
| S_EVT_MKTG | 980,159 |
| S_EVT_CAL | 979,886 |
| S_EVT_ACT_FSX | 979,884 |
| S_SALES_ACT | 979,883 |
| S_EVT_ACT_CSX | 1,322 |
| S_EVT_ACT_LSX | 234,902 |
| S_EVT_ACT_X | 84,850 |
| S_CAL_REPT_EVT | 699,205 |
| S_EVT_MAIL_STAT | 3,067 |
| S_EVT_MAIL | 370,850 |
| S_EVT_FUL_REQ | 13,742 |
| S_FUL_RECIP | 9,360 |
| S_FUL_POSTN | 437 |
| SNEVT_ACT | 127,185 |

### Service Requests
| Table | Rows |
|-------|------|
| S_SRV_REQ | 11,594 |
| S_SRV_REQ_BU | 7,360 |
| S_SRV_REQ_XM | 12,129 |
| S_SRV_REQ1_FNX | 6,955 |
| S_SRV_REQ2_FNX | 6,955 |
| S_SRV_REQ3_FNX | 6,955 |
| S_SRV_REQ4_FNX | 3,923 |
| S_SRV_REQ_LOYX | 6,955 |
| S_SRV_REQ_X | 309 |
| S_SR_ATT | 65 |
| S_NOTE_SR | 3,253 |

### Opportunities / Orders (tiny but transactional)
| Table | Rows |
|-------|------|
| S_OPTY + 5 extension tables | 9 each |
| S_ORDER + 5 extension tables | 8 each |

### Communication (~1.9M rows)
| Table | Rows |
|-------|------|
| S_COMM_REQ | 625,762 |
| S_COMM_REQ_SRC | 620,300 |
| S_COMM_REQ_PKG | 618,753 |
| S_BCSTMSG_USER | 333,193 |
| S_BRDCST_MSG | 313,682 |

### Standalone Notes
S_NOTE_ACCNT (1), S_NOTE_CON (379), S_NOTE (13)

### Contacts — Non-Employee (selective DELETE)
**Key**: EMP_FLG = 'Y' (1,003 employees) MUST be preserved.
DELETE WHERE EMP_FLG = 'N' on all contact tables.

| Table | Rows (non-employee) |
|-------|---------------------|
| S_CONTACT (EMP_FLG='N') | 29,978 |
| S_CONTACT_XM | ~17K |
| S_CONTACT_FNX | ~13K |
| S_CONTACT_TNTX | ~13K |
| S_CONTACT_UCMX | ~13K |
| S_CONTACT_PSX | ~12K |
| S_PS_CONTACT | ~13K |
| S_CONTACT_X | (subset) |
| S_CONTACT_BU | (subset) |
| S_CONTACT_ISS | 635 |
| S_CONTACT_ATX | 49 |
| S_CONTACT_ATT | 1,198 (non-employees) |
| S_CON_ADDR | 18,619 |
| S_ADDR_PER | 4,912 |
| S_PARTY_PER | 11,671 |
| S_PARTY (Person type) | ~30K |
| S_DQ_CON_KEY | 88,416 |

### Organizations — External Accounts (selective DELETE)
**Key**: INT_ORG_FLG = 'Y' (53 internal agencies) MUST be preserved.
DELETE WHERE INT_ORG_FLG = 'N' on all org tables.

| Table | Rows (external) |
|-------|----------------|
| S_ORG_EXT (INT_ORG_FLG='N') | 28,970 |
| S_ORG_EXT_XM | 3,600 |
| S_ORG_EXT_FNX | 835 |
| S_ORG_EXT_LSX | 783 |
| S_ORG_EXT_PSX | 782 |
| S_ORG_EXT_PROD | 61,025 |
| S_ORG_BU | 28,949 |
| S_ACCNT_POSTN | 28,949 |
| S_PARTY (Organization type) | ~29K |

### Validation Instances + Party
| Table | Rows |
|-------|------|
| S_VALDN_INST | 1,079,058 |
| S_PARTY_PROD | 515,482 |
| S_PARTY_REL | 2,398 |

### Custom NYJC Transactional
| Table | Rows | Notes |
|-------|------|-------|
| CX_CL_ATT | 36,250 | Incident attachments (INC_ID column) |
| CX_CL_MSTR_ATT | 32,017 | Master attachments |
| CX_NYJC_LAWFILE | 8,096 | Conviction charges, terrorism indicators |
| CX_NYJC_ERROR_LOG | 8,996 | Live operational error log |

### Workflow / Automation Operational Logs (~31.5M rows)
| Table | Rows |
|-------|------|
| S_WFA_STPRP_LOG | 28,721,846 |
| S_WFA_INSTP_LOG | 1,233,534 |
| S_WFA_INST_LOG | 122,960 |
| S_WFA_INSTANCE | 320 |
| S_WFA_INST_PROP | 1,007 |
| S_WFA_DEFN_LOG | 3,252 |
| S_WFA_ANLY_TS | 96,640 |
| S_WFA_ANLY_INFO | 96,640 |
| S_WFA_DATA | 34,550 |
| S_VALDN_INST | 1,079,058 |

### Audit / Merge / Dedup
| Table | Rows |
|-------|------|
| S_AUDIT_ITEM | 1,412,059 |
| S_MERGE_LOG_OBJ | 467,783 |
| S_MERGE_LOG_ATTR | 382,486 |
| S_MERGE_LOG | 1 |
| S_AUDIT_READ | 234,284 |
| S_DEDUP_RESULT | 289,993 |
| S_DQ_ORG_KEY | 3 |

### Mobile Sync / Dock / SRM / Runtime / Web Services
| Table | Rows |
|-------|------|
| S_DOCK_TXN_LOG | 46,186 |
| S_DOCK_TXN_SET | 12,275 |
| S_DOCK_ROUTE_VR | 16,487 |
| S_DOCK_SESSION | 516 |
| S_DOCK_ROUTE_DO | 379 |
| S_DOCK_STATUS | 372 |
| S_SRM_REQUEST | 43,949 |
| S_SRM_DATA | 30,387 |
| S_SRM_ACT_PARAM | 6,868 |
| S_SRM_REQ_PARAM | 1,921 |
| S_SRM_TASK_HIST | 94 |
| S_RTC_OBJ_ATTR | 322,162 |
| S_RTC_SUB_OBJ | 72,527 |
| S_RTC_MOD_OBJ | 36,236 |
| S_WS_MG_LOGOBJ | 127,118 |
| S_WS_MG_LOGATTR | 74,775 |
| S_WS_MERGE_LOG | 2,714 |
| S_EAI_QUEUE_ITM | 3,132 |
| S_DP_RTXN_HIST | 3,090 |
| S_DP_MPTXN_HIST | 613 |
| S_CM_RESP_LOG | 746 |
| S_DIAG | 9,125 |
| S_DIAG_DTL | 18,201 |
| S_DIAG_DATA | 3,409 |

### EIM Staging Tables (leftover from schema import — all)
| Table | Rows |
|-------|------|
| EIM_CON_DTL | 315,963 |
| EIM_CONTACT | 176,905 |
| EIM_CONTACT_XM | 21,369 |
| EIM_CONTACT1 | 15,927 |
| EIM_FN_CONTACT3 | 2,530 |
| EIM_ADDR_PER | 10,056 |
| EIM_CASE | 48,023 |
| EIM_DISEASE_DTL | 4,900 |
| EIM_DISEASE | 4,899 |
| EIM_ACCOUNT | 1,847 |
| EIM_ACCNT_CUT | 8 |
| EIM_ACCNT_DTL | 8 |
| EIM_ISS | 114 |

### MV Change-Tracking Logs (20 tables — all truncated)
MLOG$_EMP, MLOG$_S_ADDR_PER, MLOG$_S_CASE, MLOG$_S_CASE_X, MLOG$_S_CONTACT,
MLOG$_S_INCIDENT, MLOG$_S_LST_OF_VAL, MLOG$_S_OFFENSE, MLOG$_S_ORG_EXT,
MLOG$_S_PARTY, RUPD$_EMP, RUPD$_S_ADDR_PER, RUPD$_S_CASE, RUPD$_S_CASE_X,
RUPD$_S_CONTACT, RUPD$_S_INCIDENT, RUPD$_S_LST_OF_VAL, RUPD$_S_OFFENSE,
RUPD$_S_ORG_EXT, RUPD$_S_PARTY

Repopulated automatically by Oracle on next DML against their base tables.

### Backup / Temp / Export Artifact Tables (DROPped entirely)
Not standard Siebel schema tables — will not be recreated by Siebel.

| Category | Tables |
|----------|--------|
| Date-stamped DBA backups | S_CASE_*_2023*, S_CASE_ATT_20240305, S_DISEASE*_2023*, S_WFA_DPLOY_DEF_20230918, S_TMPL_PLANITEM_20241016 |
| Migration export artifacts | EXPORT_TABLE_* (8 tables) |
| NYJC error log archives | CX_NYJC_ERR_LOG_20240923, CX_NYJC_ERROR_LOG_20241210 |
| NYJC env/backup copies | CX_NYJC_RACE_TB_BKUP, CX_NYJC_OWNFLTR_BKP, CX_NYJC_OWNFLTR_SIT |
| Contact dedup/migration | S_CONTACT_BKUP, S_CONTACT_XM_BKUP, S_CON_ADDR_BKUP*, ADDR_DUPES_ALL*, NON_DUPES_INTER, CONTACT_NEW_ADDR, PROV_PRIMARY_B4_UPD |
| PROD/UAT UI copies | PROD_S_UI_*_TEMP, UAT_S_UI_*_TEMP (6 tables) |
| WC_ dev working tables | WC_PROD_PARAMS_VPCR, WC_LOV_UAT_111325, WC_TEMP* (4 tables) |
| Temp tables | TEMP_NYJC_NEW_OBJECTS, TEMP_S_CASE, TEMP_RACE_UPDATE*, TEMP_TABLE_LIST |
| Custom audit | CUSTOM_CASE_AUDIT, CUSTOM_CASE_PER_AUDIT |
| Misc working | APPLET_SRCH_SPEC_VALUES |

---

## Estimated Row Reduction

| Category | Approx Rows |
|----------|-------------|
| Workflow logs (S_WFA_STPRP_LOG alone) | 28.7M |
| Activity domain | 8.5M |
| Audit / merge / dedup | 2.9M |
| Validation instances | 1.1M |
| Communication | 1.9M |
| WFA instance logs | 1.5M |
| Party products | 515K |
| Broadcast messages | 647K |
| Runtime / WS / dock / diag logs | 755K |
| Non-employee contacts + all extensions | ~200K |
| External orgs + all extensions/children | ~180K |
| Case / incident domain | 330K |
| Service requests | 62K |
| EIM staging | 603K |
| NYJC custom | 86K |
| **Total approx** | **~48M rows removed** |

---

## Open Questions / Review Points

1. **S_ACCNT_POSTN join column**: Script uses `OU_EXT_ID` as the FK to S_ORG_EXT.
   Verify this is correct before running — column name should be confirmed against
   the actual schema.

2. **S_ADDR_PER deletion**: Script deletes S_ADDR_PER rows via S_CON_ADDR join.
   If S_ADDR_PER also holds employee address records, those should be preserved.
   Employees may not have S_CON_ADDR entries, but worth confirming row counts
   before and after.

3. **S_PARTY_REL** (2,398 rows): Party relationships — could link employees to
   each other (org hierarchy) or be purely transactional. Included in script
   as transactional; flag for review.

4. **S_CONTACT_ATT** (1,198 rows): Could include employee attachments. Script
   deletes only where CONTACT_ID is a non-employee; verify column name is
   `CONTACT_ID` (not `CON_ID`).

5. **UserList party type** (184 rows in S_PARTY): Left alone — may be system
   mailing lists used by workflow.
