# Siebel Integration Workspace Development Model

**Version:** 1.1  
**Date:** August 2026  
**Audience:** All Siebel Developers and Admins

---

## Why We Are Changing

For 13 years, NYJC Siebel development has largely followed one pattern: developers commit changes directly into the development main branch. This was pragmatic when Integration Workspace creation was slow or unreliable, but it creates recurring problems that now have a direct solution.

With Integration Workspace creation now completing in under a minute, the technical barrier to adopting a proper workspace-based workflow is gone. This document defines the model we are moving to, effective immediately following the current flatten and full publish.

### Current Problems vs Target State

| Current Problems | After This Change |
|---|---|
| Hotfixes are entangled with unreleased dev work | Hotfixes isolated from in-flight development |
| No isolation between features in progress | Each release's changes staged in one IW |
| Migrations carry unintended changes to SIT/UAT/Prod | Main always reflects what has been approved and tested |
| No formal review gate before main | Release Captains gate all promotions to main |
| 13 years of accumulated workspace debt | Clean baseline from flatten & full publish |

---

## The Workspace Hierarchy

Siebel 24.x organizes the repository into a three-level hierarchy. Each level can only be promoted upward.

```
MAIN  (Level 1 — Trunk)
│   The authoritative baseline. Always in a releasable state.
│   Source for all migrations to SIT / UAT / Prod.
│
└── Integration Workspace  (Level 2 — e.g. release-2026-09)
    │   One per release cycle. Aggregates all developer workspaces.
    │   Tested here before promotion to main.
    │   Created and managed by the Release Captain.
    │
    ├── Developer Workspace  (Level 3 — e.g. dev-jsmith-vcr-r45)
    │       One per developer per story.
    │       Branched from the release IW.
    │       Submitted to the IW when work is complete.
    │
    └── Developer Workspace  (dev-alopez-sdmc-r48)
            ...
```

---

## Standard Development Workflow

Every piece of work — no matter how small — follows this path. There are no exceptions for minor changes.

### Step 1 — Release Captain creates (or confirms) the release IW

At the start of each release cycle, the Release Captain creates an Integration Workspace from current main, e.g. `release-2026-09`. This becomes the target for all developer work that release. If an IW already exists for the current release, skip this step.

### Step 2 — Developer creates a workspace from the release IW

Each developer creates their own workspace branching from the current release IW — **not from main**. Use a clear naming convention: `dev-[initials]-[story-id]`. One workspace per story is the target; avoid multi-story workspaces.

### Step 3 — Developer makes changes in their workspace

All configuration changes — LOVs, object definitions, manifest entries, state models, runtime events — are made in Web Tools while connected to the developer's own workspace. Changes are visible only in that workspace until submitted.

### Step 4 — Developer submits workspace into the release IW

When the story is complete and tested, the developer submits their workspace to the release IW. Conflicts with another developer's work are resolved at this point, not later.

### Step 5 — Team tests the Integration Workspace

The release IW is tested end-to-end: regression and new feature verification. All stories in the release are tested together before anything is promoted to main.

### Step 6 — Release Captain promotes IW to main

Only the Release Captain can promote an Integration Workspace to main. This is the quality gate. Main is only updated with tested, approved changes.

### Step 7 — Migrate and publish

With main updated, trigger the migration to SIT and then UAT/Prod via the migration tool. Run post-migration automation scripts for data changes (LOVs, responsibilities, templates). Full publish via Siebel Tools to deploy to the running server.

---

## Hotfix Workflow

This is the primary operational benefit of the new model. When production needs an urgent fix during an active release cycle, the hotfix is completely isolated from in-flight development.

### Hotfix Path

1. Create a **hotfix IW** from current main (which mirrors what is in Prod)
2. Developer creates a workspace from the hotfix IW and makes the fix
3. Submit dev workspace → hotfix IW. Test the fix in isolation
4. Release Captain promotes hotfix IW → main. Migrate immediately to Prod
5. All active release IWs **sync from main** to pick up the hotfix

### Why This Works

- The release IW and all developer workspaces are untouched — the hotfix never enters them
- Main stays clean because the hotfix IW contains only the fix, nothing from the active release
- The migration tool only sends what is in main — no risk of accidental release work reaching Prod
- IW developers sync from main promptly so the fix is not accidentally reverted by a later promotion

> **Critical:** After a hotfix is promoted to main, every active Integration Workspace must sync from main before their next promotion. This prevents the hotfix from being overwritten when release work is eventually promoted.

---

## Governance and Roles

| Role | Who | Responsibilities |
|---|---|---|
| **Release Captain** | 1–2 designated people per release | Creates and manages the release IW. The only people who promote IWs to main. Verify the IW is tested before promoting. Resolve conflicts when developer workspaces are submitted. Coordinate end-of-release testing. |
| **Developer** | All Siebel developers | Creates their own workspace from the release IW. Makes changes only in their workspace. Submits to the IW when story is complete. Syncs from main promptly after hotfixes. |
| **Migration Owner** | Release Captain | Runs migrations to SIT/UAT/Prod after main is updated. Runs post-migration automation scripts. Triggers full publish. |

---

## Integration Workspace Cadence

With a 2-month release cycle and 12 active developers, the recommended approach is **one IW per release**.

| Cadence | Pros | Cons | Verdict |
|---|---|---|---|
| **One per release** | Matches the existing 2-month cycle, predictable promotion point, clear scope boundary | All release work must merge before promotion to main | ✅ Recommended |
| One per story | Maximum isolation, easy to ship individual fixes | Too many IWs to manage with 12 developers | Too granular |
| One per quarter | Fewer IW operations | Conflicts pile up significantly; much harder to isolate issues | Too broad |

Hotfixes are handled with a separate, short-lived hotfix IW (see above) and do not affect the release IW cadence.

**Workspace lifespan rule:** Developer workspaces should be submitted or closed within the release cycle. Long-lived workspaces accumulate conflicts against main. If a story rolls over into the next release, submit the completed portion and open a new workspace against the new release IW.

---

## Transition Plan

Six of the twelve developers are already using the IW model. The remaining six have been committing directly to main — primarily because IW creation was unreliable. With creation now taking under a minute, the technical barrier is gone.

| Step | Action |
|---|---|
| **Cut-over point** | The flatten and full publish in progress is the natural hard cut-over. Once it completes, no developer commits directly to main — no exceptions. |
| **First IW** | Immediately after flatten completes, the Release Captain creates the first release IW so there is always a valid target. |
| **Enforcement** | Release Captains control main promotions — only approved IWs can reach main. Direct-to-main changes bypass the IW and become immediately visible. Address these promptly. |
| **Audit trail** | Siebel records who made changes and in which workspace. When unexpected changes appear in a migration, the source is identifiable. |

---

## Rules at a Glance

| Rule | Rationale |
|---|---|
| **Nothing goes directly to main** | Main is always a tested, promotable state. Direct commits bypass the quality gate and reintroduce the hotfix isolation problem. |
| **Always branch your workspace from the release IW, not from main** | Ensures dev work stays in the correct release scope and merges cleanly when submitted to the IW. |
| **One workspace per story** | Multi-story workspaces cannot be partially submitted. If one story is blocked, the whole workspace is blocked. |
| **Close workspaces within the release cycle** | Stale open workspaces accumulate conflicts. Submit or discard before the release ends. |
| **Sync from main after any hotfix** | Prevents the hotfix from being silently overwritten when your IW is eventually promoted to main. |
| **All configuration changes go through the workspace** | LOVs, State Models, Runtime Events, Manifest entries — all must be created via Web Tools in a workspace, not through the admin UI directly. Direct admin changes bypass the repository and require manual runbook steps instead of migrating automatically. |
