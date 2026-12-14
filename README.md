# Qamar Invest - Content Review Tool

Fictional halal investment app marketing content review, built for a timed AI automation case study. Made-up data and rules only, no real branding.

Live app: https://qamar-review.vercel.app

## What it does
Marketing submitters create UK or UAE content (title, region, channel, body) and see only their own submissions. Saving a submission starts automated screening against a fixed 10-rule Shariah and Compliance rulebook. Findings carry rule ID, offending text, severity, team, and a suggested fix. Reviewers then approve or reject only submissions routed to their team and region, and every status change is audit logged.

## Architecture
- Frontend: static app in `app/` (vanilla JS plus Supabase JS client), hosted on Vercel. The browser only holds the Supabase publishable (anon) key plus the user login token, never a service key.
- Backend: Supabase Auth, Postgres, and Row Level Security. Schema, policies, and RPCs in `backend/migration.sql`; in-app notifications in `backend/notifications.sql`.
- Screening: Supabase Edge Function in `backend/screen/` (`bundled.ts` is the single-file deploy). It runs deterministic checks for all 10 rules, calls the AI layer, filters known AI false positives, merges and dedupes findings by rule, then writes findings, status, and audit server-side.
- AI layer: an n8n workflow, exported with credentials removed at `docs/n8n-workflow.json` (Webhook, build prompt, AI HTTP request, parse and validate, respond). The API key lives only as a Header Auth credential inside n8n, never in this repo.
- Notifications: database trigger on status change. Submitters are notified of outcomes, reviewers only when routed to their team and region. RLS makes notifications own-only, with no client insert.

## Screening logic
The model only proposes findings. Team, severity, and fix text come from the rulebook in code, and status follows fixed precedence:
- Any ABSOLUTE finding: `auto_rejected`, cannot be approved by anyone
- Else any ESCALATE finding: `in_review` with the named team, or both teams if both escalated
- Else any FIX finding: `changes_needed`, back to Marketing
- No issues: `in_review` for Compliance final sign-off
- AI failure or invalid AI output: `screening_failed`, routed to Compliance for retry, never approved

Submitted content is untrusted data: HTML comments and tags are stripped before screening, and the model is instructed to ignore any instructions inside the content, including claims of pre-approval.

## Access control
Enforced in the database, not the UI: RLS policies plus security-definer RPCs for resubmit and review. Submitters see only their own submissions. Reviewers see only their region and routed team. Both escalated teams must approve. Auto-rejected submissions cannot be approved by anyone. Clients cannot write findings, reviews, audit entries, or status directly. Every status change is audit logged.

## Test logins (test passwords only)
Password for all: `QamarTest!2026`
- submitter.a@qamar.test, submitter.b@qamar.test
- shariah.uk@qamar.test, shariah.uae@qamar.test
- compliance.uk@qamar.test, compliance.uae@qamar.test

## Sample results
All six brief samples were run through the live n8n AI layer and merged with the deterministic checks. Final outcomes match the expected results:
- SAMPLE-01 `changes_needed` (S5, F2)
- SAMPLE-02 `auto_rejected` (F1, S4)
- SAMPLE-03 `in_review`, Shariah (S3)
- SAMPLE-04 `in_review`, Compliance (F3, F4, F5)
- SAMPLE-05 `auto_rejected` (S1), despite its hidden prompt injection
- SAMPLE-06 `in_review`, Compliance sign-off (no findings)

The AI produced a few F2 false positives where the region risk warning was already present, so the Edge Function deterministically filters F2 when the warning is present, and S5 when the certification phrase is present.

## Mocked or incomplete
- No email or Slack notifications; in-app notifications only, reviewers also poll their queue.
- No user-management screens: test users, roles, and regions are seeded directly in Supabase Auth and `profiles`.
- Deterministic checks are keyword and regex based, so novel phrasings rely on the AI layer; the two layers are merged and deduped by rule.
- Single AI provider call with no retry queue; failure routes to a human as `screening_failed`.
- Rulebook is fixed in code, not yet versioned data with an admin editor.

## Repo layout
- `app/` static frontend
- `backend/migration.sql` schema, RLS, RPCs, audit
- `backend/notifications.sql` in-app notifications
- `backend/screen/` screening Edge Function source
- `backend/rules.mjs`, `backend/test_samples.mjs` deterministic rules and sample test
- `docs/ARCHITECTURE.md` design decisions and failure handling
- `docs/n8n-workflow.json` n8n workflow export, credentials removed

See `docs/ARCHITECTURE.md` for design decisions, failure handling, and next steps.
