# Siebel Transactional Data Cleanup — Analysis

## Key Finding: No DB-Level FK Constraints

Siebel enforces referential integrity at the application layer only.
`SELECT COUNT(*) FROM all_constraints WHERE owner='SIEBEL' AND constraint_type='R'` → **0**

This means TRUNCATE can run in any order — no constraint violations possible.

---

## Schema Overview

- **Total tables in SIEBEL schema**: 5,675
- **Populated tables** (num_rows > 0): ~100 meaningful ones

---

## Table Categories

### KEEP — Siebel Repository (application metadata)
Tables whose names follow Siebel's metadata patterns. Do not touch.
Examples: S_APPLET, S_VIEW, S_BC, S_BUSCOMP*, S_FIELD, S_COLUMN, S_CONTROL*,
S_METH*, S_PROP*, S_SCRN*, S_APPL_WTMPL_IT, S_APPL_WEB_TMPL, S_VIEW_WTMPL_IT,
S_PICKMAP, S_PICKLIST*, S_SYM_STR*, S_BOCOMP, S_JOIN*, S_INDEX_COLUMN,
S_INT_COMP, S_INT_FIELD, S_INTFLD_UPROP, S_INTCOMP_UPROP, S_INT_CKEY*,
S_WFR_PROC_FLOW, S_WFR_PROC_PROP, S_WFR_STP*, S_EIM_ATT_MAP, S_EIM_FK_MAPCOL,
S_UK_ATTJOIN, S_BUSCOMP_UPROP, S_APPLET_UPROP, S_CONTROL_UPROP, S_CONTROL_INTL

### KEEP — Seed / Reference Data
| Table | Rows | Reason |
|-------|------|--------|
| S_LST_OF_VAL | 4.9M | LOVs — all picklist values |
| S_LST_OF_VAL_NOV1325 | 3.9M | LOV archive variant |
| S_LST_OF_VAL_PROD | 34K | LOV products |
| S_USER | ~1009 | All employee logins |
| S_CONTACT (EMP_FLG='Y') | 1,003 | Employee contact records |
| S_PARTY (Position type) | 3,545 | Org position hierarchy |
| S_PARTY (AccessGroup) | 5 | Access groups |
| S_POSTN_CON | 30K | Employee↔position mappings |
| S_ORG_EXT (INT_ORG_FLG='Y') | 53 | Internal agency hierarchy |
| S_RESP | (all) | Responsibility definitions |
| S_USER_RESP | (all) | User↔responsibility mappings |
| S_APP_VIEW_RESP | 208K | View↔responsibility mappings |
| S_RESP_UI_POSTN | (all) | Responsibility UI position |
| S_ZIPCODE | 43K | Zip code reference |
| S_SYS_PREF | (all) | System preferences |
| S_APP_VER | (all) | Application version |
| CX_OFFENSE_CODE | 140 | Offense code lookup |

### TRANSACTIONAL — Safe to clean

#### Case Domain (Public Sector CRM core)
| Table | Rows | Notes |
|-------|------|-------|
| S_CASE | 23,184 | All Abuse & Neglect, Closed cases — production data |
| S_CASE_BU | 20,681 | Case business unit |
| S_CASE_X | 14,837 | Case extension |
| S_CASE_XM | 560 | Case extended multi-value |
| S_CASE_PER | 77,369 | Case persons (participants) |
| S_CASE_POSTN | 43,385 | Case position assignments |
| S_CASE_ORG | 11,601 | Case organization links |
| S_CASE_INCIDENT | 13,369 | Case↔incident links |
| S_CASE_REL | 377 | Case relationships |
| S_CASE_COPY | 4,802 | Case copy records |
| S_CASE_DISEASE | 3,142 | Case disease records |
| S_CASE_ATT | 2,952 | Case attachments |
| S_NOTE_CASE | 15,600 | Case notes |
| S_CASE_SRV_REQ | 3 | Case service requests |
| S_CASE_LEAD | 3 | Case leads |
| S_CASE_LD_* | ~3 each | Case lead child tables (all empty or tiny) |
| S_CASE_APPR / ASSET / BNFTPLAN etc. | 0 | Empty but transactional schema |
| S_EVT_CASE | 0 | Case events |

#### Incident Domain
| Table | Rows | Notes |
|-------|------|-------|
| S_INCIDENT | 18,269 | Incidents |
| S_INCIDENT_CON | 61,007 | Incident contacts |
| S_INCIDENT_NOTE | 25,254 | Incident notes |
| S_INCIDNT_ACCNT | 16,542 | Incident accounts |
| S_INCIDENT_ATT | 531 | Incident attachments |
| S_INCIDENT_REL | 71 | Incident relationships |

#### Offense / Arrest / Allegation
| Table | Rows |
|-------|------|
| S_OFFENSE | 7,410 |
| S_OFFENSE_CON | 2 |
| S_OFFENSE_* (other) | 0 |
| S_ARREST + children | 0 |
| S_ALLEGATION | 1 |
| S_ALLEGATN_CON | 0 |
| S_REFERRAL | 0 |

#### Activity Domain (~8.5M rows total)
| Table | Rows |
|-------|------|
| S_EVT_ACT | 1,180,910 |
| S_ACT_EMP | 1,207,008 |
| S_SUSP_ACT | 1,153,412 |
| S_EVT_ACT_CAL | 1,073,189 |
| S_EVT_ACT_FNX | 1,064,171 |
| S_SRV_ACT | 1,012,519 |
| S_EVT_MKTG | 980,159 |
| S_EVT_CAL | 979,886 |
| S_EVT_ACT_FSX | 979,884 |
| S_SALES_ACT | 979,883 |
| S_CAL_REPT_EVT | 699,205 |
| S_EVT_MAIL | 370,850 |
| S_EVT_ACT_LSX | 234,902 |
| S_EVT_ACT_X | 84,850 |
| SNEVT_ACT | 127,185 |

#### Communication (~1.9M rows)
| Table | Rows |
|-------|------|
| S_COMM_REQ | 625,762 |
| S_COMM_REQ_SRC | 620,300 |
| S_COMM_REQ_PKG | 618,753 |

#### Contacts — Non-Employee (selective DELETE)
- S_CONTACT WHERE EMP_FLG = 'N': **29,978 rows** (case subjects, clients)
- S_PARTY WHERE type='Person' and not employee: **~30K rows**
- S_CONTACT_X, S_CONTACT_BU, S_DQ_CON_KEY: matching child rows

**Critical**: EMP_FLG = 'Y' contacts (1,003 employees) MUST be preserved.
Use DELETE with subquery, NOT TRUNCATE.

#### Organizations — External Accounts (selective DELETE)
- S_ORG_EXT WHERE INT_ORG_FLG = 'N': **28,970 rows** (transactional accounts)
- S_ORG_EXT WHERE INT_ORG_FLG = 'Y': **53 rows** — internal agency hierarchy (KEEP)
- S_PARTY (Organization type) for external orgs: **~29K rows**

#### Workflow / Automation Operational Logs (~31.5M rows)
| Table | Rows | Notes |
|-------|------|-------|
| S_WFA_STPRP_LOG | **28,721,846** | Largest table in schema — workflow step property log |
| S_WFA_INSTP_LOG | 1,233,534 | Workflow instance property log |
| S_VALDN_INST | 1,079,058 | Validation instances for case records |
| S_WFA_INST_LOG | 122,960 | Workflow instance log |
| S_WFA_ANLY_TS | 96,640 | Workflow analytics |
| S_WFA_ANLY_INFO | 96,640 | Workflow analytics info |
| S_WFA_DATA | 34,550 | Workflow data |

#### Audit / Merge / Dedup Logs
| Table | Rows |
|-------|------|
| S_AUDIT_ITEM | 1,412,059 |
| S_MERGE_LOG_OBJ | 467,783 |
| S_MERGE_LOG_ATTR | 382,486 |
| S_AUDIT_READ | 234,284 |
| S_DEDUP_RESULT | 289,993 |
| S_DQ_CON_KEY | 88,416 |

#### Broadcast Messages
| Table | Rows |
|-------|------|
| S_BCSTMSG_USER | 333,193 |
| S_BRDCST_MSG | 313,682 |

#### Operational Infrastructure (safe to clear in dev)
| Table | Rows | Notes |
|-------|------|-------|
| S_DOCK_TXN_LOG | 46,186 | Mobile sync transaction log |
| S_SRM_REQUEST | 43,949 | Siebel Remote Manager |
| S_SRM_DATA | 30,387 | Siebel Remote Manager data |
| S_RTC_OBJ_ATTR | 322,162 | Runtime component attributes |
| S_RTC_SUB_OBJ | 72,527 | Runtime component sub-objects |
| S_RTC_MOD_OBJ | 36,236 | Runtime component module objects |
| S_WS_MG_LOGOBJ | 127,118 | Web service management log |
| S_WS_MG_LOGATTR | 74,775 | Web service log attributes |

#### EIM Staging Tables (leftover from schema import)
| Table | Rows |
|-------|------|
| EIM_CON_DTL | 315,963 |
| EIM_CONTACT | 176,905 |
| EIM_CASE | 48,023 |

#### Materialized Views — truncate underlying table
| Table | Rows | Notes |
|-------|------|-------|
| CASE_MV_1 | 528 | MV aggregating case-related data |
| CASE_MV_2 | 18,269 | MV aggregating incident data (= S_INCIDENT row count) |
| CASE_MV_3 | 0 | Empty MV |

#### MV Change-Tracking Logs (all 20 — safe to truncate)
MLOG$_EMP, MLOG$_S_ADDR_PER, MLOG$_S_CASE, MLOG$_S_CASE_X, MLOG$_S_CONTACT,
MLOG$_S_INCIDENT, MLOG$_S_LST_OF_VAL, MLOG$_S_OFFENSE, MLOG$_S_ORG_EXT,
MLOG$_S_PARTY, RUPD$_EMP, RUPD$_S_ADDR_PER, RUPD$_S_CASE, RUPD$_S_CASE_X,
RUPD$_S_CONTACT, RUPD$_S_INCIDENT, RUPD$_S_LST_OF_VAL, RUPD$_S_OFFENSE,
RUPD$_S_ORG_EXT, RUPD$_S_PARTY

These are repopulated automatically by Oracle on next DML against their base tables.

#### Backup / Temp / Export Artifact Tables — DROP entirely
These are not standard Siebel schema tables. They are one-off DBA backups and migration
artifacts. Safe to DROP (they will not be recreated by Siebel).

| Table | Rows | Origin |
|-------|------|--------|
| S_CASE_POSTN_20230331 | 38,912 | DBA backup Mar 2023 |
| S_CASE_20230414 | 18,760 | DBA backup Apr 2023 |
| S_CASE_20230331 | 18,681 | DBA backup Mar 2023 |
| S_CASE_BU_20230331 | 16,659 | DBA backup Mar 2023 |
| TEMP_NYJC_NEW_OBJECTS | 28,761 | Dev temp table |
| CX_NYJC_ERR_LOG_20240923 | 17,587 | Error log backup |
| EXPORT_TABLE_S_APP_VIEW_RESP | 74,998 | Migration export |
| EXPORT_TABLE_S_VIEW | 65,248 | Migration export |
| EXPORT_TABLE_S_POSTN_CON | 17,172 | Migration export |
| EXPORT_TABLE_S_APP_VIEW | 13,198 | Migration export |
| CX_NYJC_ERROR_LOG_20241210 | 11,312 | Error log backup |
| EXPORT_TABLES_POSTN | 3,404 | Migration export |
| S_CASE_ATT_20240305 | 2,802 | DBA backup |
| S_CASE_DISEASE_20230331 | 2,466 | DBA backup |
| S_DISEASE_20230331 | 2,157 | DBA backup |
| S_DISEASE_X_20230331 | 1,904 | DBA backup |
| EXPORT_TABLE_S_USER | 844 | Migration export |
| EXPORT_TABLE_S_RESP | 822 | Migration export |
| TEMP_S_CASE | 797 | Dev temp table |
| S_WFA_DPLOY_DEF_20230918 | 544 | WFA backup Sep 2023 |
| TEMP_RACE_UPDATE_BKUP | 212 | Dev temp table |
| TEMP_TABLE_LIST | 210 | Dev temp table |
| S_TMPL_PLANITEM_20241016 | 112 | DBA backup |
| EXPORT_TABLE_CONTACT_POSITION | 0 | Migration export |
| TEMP_RACE_UPDATE | 0 | Dev temp table |
| CUSTOM_CASE_AUDIT | 3 | Custom audit table |
| CUSTOM_CASE_PER_AUDIT | 2 | Custom audit table |

---

## Estimated Row Reduction

| Category | Approx Rows |
|----------|-------------|
| Workflow logs (S_WFA_STPRP_LOG alone) | 28.7M |
| Activity domain | 8.5M |
| Audit / merge / dedup | 2.9M |
| Communication | 1.9M |
| WFA instance logs | 1.4M |
| Broadcast messages | 647K |
| Runtime / WS logs | 633K |
| Non-employee contacts + orgs | 60K |
| Case / incident domain | 330K |
| EIM staging | 540K |
| **Total approx** | **~46M rows removed** |

---

## Open Questions

1. **S_PARTY_PROD** (515K rows): Party-product associations. Likely transactional (products
   associated with case contacts/orgs). Included in draft script but flagged — verify before
   running in production.

2. **S_ACC_VIEW_APPL** (45K): Account view application links. Could be reference config or
   transactional. Left out of draft — needs review.

3. **UserList party type** (184 rows in S_PARTY): May be system mailing lists (reference) or
   user-created. Left alone pending review.

4. **MLOG$_S_LST_OF_VAL**: Tracks LOV changes for fast MV refresh. LOVs are reference data
   we're keeping, but the MLOG$ is safe to truncate — it will repopulate on next LOV change.
