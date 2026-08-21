# Admin Runbook Automation Analysis

**Version:** 1.0  
**Date:** August 2026  
**Source:** AdminWorkBook_Siebel_Template_Rel_2026_07  
**Audience:** Tech Leads, Siebel Admins, Development Team

---

## Summary

The current admin runbook is a manual deployment checklist executed after every migration. This document analyzes each runbook item and categorizes it into one of four buckets:

| Bucket | What It Means |
|---|---|
| **🟢 Repository** | This is already a Siebel repository object and should migrate automatically — it's in the runbook only because it was added directly via the admin UI, bypassing the workspace. Going forward, do it through Web Tools in a workspace and it disappears from the runbook. |
| **🟡 Data (Automate)** | Genuine data that lives outside the repository. Cannot migrate automatically, but can be scripted via REST API or SQL and made part of an automated post-migration step. |
| **🔴 External** | Change is in a third-party system outside Siebel. Will remain manual regardless. |
| **🔵 File Deployment** | Physical file (JS/HTML/CSS/RTF) that needs to be copied to the webroot or server. Automate as a versioned file copy step. |

---

## 🟢 Bucket 1 — Repository Objects

These items are Siebel repository objects in 24.x. They should be migrating automatically with the workspace. The only reason they are in the runbook is that they were created or modified directly through the admin UI, bypassing the workspace.

**The fix:** From the cut-over date forward, all changes to these items must be made in Web Tools while connected to a developer workspace. Once that discipline is in place, these rows vanish from the runbook permanently.

| Runbook Sheet | What It Is | Why It Belongs Here | Action Required |
|---|---|---|---|
| **Manifest Files** | File registration records (`Administration - Application > Manifest Files`) | Repository object in Siebel 21.x+ | Create/edit via Web Tools in workspace going forward |
| **Manifest Administration** | UI Object, Object Expression, and File mappings | Repository object in Siebel 21.x+ | Create/edit via Web Tools in workspace going forward |
| **Manifest Expression** | Named expressions for manifest | Repository object in Siebel 21.x+ | Create/edit via Web Tools in workspace going forward |
| **State Model** | State model definitions, States, Transitions, Authorized Positions | Repository object — currently bypassed via admin UI | **High priority:** move all State Model changes into workspace immediately |
| **Runtime Events** | Action Sets and Event definitions | Repository object — currently bypassed via admin UI | **High priority:** move all RTE changes into workspace immediately |
| **LOVs** | List of Values types and entries | Repository objects when created via workspace | Stop adding LOVs directly to the database; all LOV changes go through Web Tools in a workspace |
| **Personalization** | Rule Sets and Rules | Repository object in Siebel 21.x+ | Create/edit via Web Tools in workspace going forward |
| **Serialization Rules** | Case serialization configuration | Repository object | Create/edit via Web Tools in workspace going forward |
| **Workflow Processes** | Workflow process definitions | Repository objects (activation is a separate post-migration step) | Definitions should already be in workspace; verify and enforce |

> **Note on LOVs:** This is the highest-volume item in the runbook (58 entries in the July 2026 release alone). Moving LOVs into the workspace eliminates the single biggest source of manual migration work. The instruction to "do a Clear Cache after updating LOVs" also goes away — workspace promotion handles cache invalidation.

> **Note on State Models and Runtime Events:** These two being in the runbook represents a significant amount of accumulated manual risk. State Model changes in particular require a component restart — catching this in the workspace migration eliminates a step that is easy to forget.

---

## 🟡 Bucket 2 — Data Changes (Automate via REST API or SQL)

These items are genuine data — they live outside the Siebel repository and will always require a post-migration step. The goal is to replace the manual runbook steps with idempotent scripts that run automatically after every migration.

All of these are accessible via the Siebel 24.x REST API, which is already running on the MDE container. Scripts would live in `scripts/post-migration/` and be parameterized by environment (`sit`, `uat`, `prod`).

| Runbook Sheet | What It Is | Automation Approach | Complexity |
|---|---|---|---|
| **Responsibilities + View Assignments** | Access control: responsibility definitions, view assignments, view local access | REST API — clean, well-documented endpoints, idempotent upsert | Low |
| **Employee Responsibilities** | Assigning responsibilities to specific user IDs (env-specific) | REST API, parameterized per environment | Low |
| **Activity Templates** | Template definitions and activity detail records | REST API; note LOV dependency — LOVs must be applied first | Low |
| **Email / Comm Templates** | Communication template records, template items, subject and body content | REST API; store template body content as files in git alongside the script | Medium |
| **Job Templates** | Server job definitions and job parameters | REST API (Server Configuration endpoints) | Low |
| **RCR / Scheduled Jobs** | Recurring server jobs (component requests that run on a schedule) | REST API (Server Management); cancel existing job and resubmit per the current runbook note | Low |
| **Audit Trail Configuration** | BusComp, Field, and Child BusComp audit trail entries | REST API | Medium |
| **BI Publisher Templates** | RTF and XLIFF file upload plus report record configuration | REST API for record + file upload; store RTF/XLIFF in git | Medium |
| **System Preferences** | Server-level preferences (`Administration - Application > System Preferences`) | REST API; values parameterized per environment | Low |
| **Comm Drivers & Profiles** | Email communication profiles with environment-specific From Address | REST API; From Address differs per env, use env parameter | Low |
| **UPDATE SQL Scripts** | Direct data migration SQL (e.g. renaming activity types, updating contact attributes) | Direct SQL execution — scripts are already written, just need a runner in the pipeline | Trivial |
| **Runtime Events reload** | Cache refresh required after RTE changes land on server | `srvrmgr` command or REST API call — single command | Trivial |
| **Workflow activation** | Activating workflow process definitions after migration | REST API (Workflow Deployment endpoint) | Low |
| **Pre-Defined Queries** | Saved queries in `Administration - Application > Pre Defined Queries` | REST API | Low |
| **Data Validation Rules (DVM)** | Validation rule sets and messages | REST API; messages must be created before importing rule sets per current runbook note | Medium |
| **EAI Value Maps** | Integration value mapping tables | REST API | Low |
| **User Lists** | User list records and members | REST API | Low |

### Post-Migration Script Structure

The goal is a single command per environment:

```bash
scripts/post-migration/run.sh sit
scripts/post-migration/run.sh uat
scripts/post-migration/run.sh prod
```

Each step checks for existence before inserting (idempotent), logs what it did, and exits non-zero on failure so the pipeline stops rather than leaving the environment in a partially-migrated state.

### Recommended Priority Order

Start with the highest-volume and highest-risk items:

1. **Responsibilities + View Assignments** — most painful manual step, clean API, low complexity
2. **UPDATE SQL scripts** — already written, trivial to automate as a runner
3. **LOVs** (until fully moved to Bucket 1) — 58 entries this release
4. **Job Templates + RCR** — easy to get wrong manually, deterministic to automate
5. **Email Templates** — complex due to body content, but high value once done
6. **BI Publisher Templates** — file handling adds complexity but eliminates a multi-step manual process

---

## 🔴 External Systems — Cannot Automate

These changes are in third-party systems outside Siebel. They will remain manual regardless of what automation is built on the Siebel side.

| Runbook Item | External System | Why It Cannot Be Automated | Mitigation |
|---|---|---|---|
| **CaseCenter Template Changes** (Deployment Day Tasks items 15–16) | Thomson Reuters CaseCenter at `nyjc.casecenter.thomsonreuters.com` | This is a separate SaaS product with its own UI and data model. No Siebel API can reach it. | Document as a clear, separate SOP checklist outside the Siebel runbook. Accept that this step is always manual. |

---

## 🔵 File Deployment

Physical files that need to land on the server. These are not repository objects or data — they are static assets deployed alongside the repository migration.

| Files | Current Location | Automation Approach |
|---|---|---|
| Custom JS files (13 files, e.g. `NYJCSDMCVolunteerSearchResultListAppletPR.js`) | `siebelwebroot/scripts/siebel/custom/` | Version-control in git under `siebel-volumes/SFS/` or a tracked `webroot/` path; file copy to webroot on migration |
| Custom HTML templates (e.g. `sdmc_volunteer_authorization_codePR.html`) | `siebelwebroot/htmltemplates/volunteerlocator/` | Same as JS files |
| Custom CSS (e.g. `sdmc-volunteer.css`) | `siebelwebroot/files/custom/` | Same as JS files |
| BI Publisher RTF/XLIFF files | Uploaded via admin UI | Store in `docs/bi-publisher/` in git; upload via REST API as part of the Bucket 2 automation |

**Prod-specific recaptcha code** (item 3, `sdmc_volunteer_authorization_codePR.html`): This is currently a manual edit for the Prod migration. Replace the hard-coded value with an environment variable substitution at deploy time so the same file works across all environments without editing.

---

## Impact Summary

| Category | Runbook Sheets Affected | Effort to Implement |
|---|---|---|
| 🟢 Move to repository (disappears from runbook) | Manifest Files, Manifest Administration, Manifest Expression, State Model, Runtime Events, LOVs, Personalization, Serialization Rules, Workflow Definitions | Low — discipline change, no scripting required |
| 🟡 Automate via REST API/SQL | Responsibilities, Activity Templates, Email Templates, Job Templates, RCR, Audit Trail, BI Publisher, System Preferences, Comm Profiles, SQL Scripts, RTE Reload, Workflow Activation | Medium — phased scripting effort |
| 🔴 Remains manual | CaseCenter (2 items) | N/A |
| 🔵 File deployment automation | JS, HTML, CSS, BI Publisher files | Low — file copy step in migration script |

If Bucket 1 discipline is adopted fully, approximately **half of all runbook steps are eliminated with no scripting required** — just the policy change of making configuration changes through a workspace instead of the admin UI.
