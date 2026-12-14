# Qamar Invest content review: architecture

Fictional halal investment app. Marketing content is screened against a fixed
10-rule Shariah + Compliance rulebook before human reviewers approve it.

## How it connects

```
Browser app (static JS, Supabase JS client, anon key only)
  |  login (Supabase Auth)            insert submission (status=screening)
  v
Supabase Postgres  -- RLS policies + RPCs enforce every access rule
  ^  findings / status / audit (service role, server-side only)
  |
Edge Function `screen` (Deno)
  |-- deterministic rule checks (regex/keyword, all 10 rules)
  |-- AI findings via live n8n webhook (Published workflow, AI mode)
  `-- filter known AI false positives, merge + dedupe by rule,
      deterministic status logic, write back
```

Live AI path, verified 2026-12-14 about 21:45 MYT: the n8n workflow
(Webhook -> build prompt -> AI HTTP request -> parse/validate -> respond) is
Published on n8n Cloud and connected to the Edge Function
(secrets set, `SCREENING_MODE=ai`). `docs/n8n-workflow.json` is the export of
that workflow. No credentials are in the export; the HTTP Header Auth
credential lives only inside n8n.

## Access enforcement (backend, not UI)

- Row Level Security is enabled on `profiles`, `submissions`, `findings`,
  `reviews`, `audit_log`. The browser only ever holds the anon key + user JWT.
- Submitter: sees and inserts only own submissions (`submitter_id = auth.uid()`),
  always created as `status='screening', version=1`.
- Reviewer: sees a submission only if region matches their profile AND it is
  routed to their team: an ESCALATE finding for their team on the current
  version, or (compliance) a `screening_failed` pickup, or (compliance) a
  clean submission awaiting final sign-off, or their team already reviewed
  this version, so visibility survives the decision. Findings, reviews and
  audit log inherit exactly the same visibility (`can_view_submission`).
- No client writes to findings/reviews/audit at all. Screening writes with the
  service role inside the Edge Function; reviews write inside a
  security-definer RPC.
- Guard triggers: clients cannot change `status`, `submitter_id` or `version`
  directly, and cannot change their own `role`/`region` to self-promote.
- `review_submission(id, decision, note)` re-checks role, region, status and
  team routing server-side: both escalated teams must approve, any reject
  rejects, clean submissions are compliance-only, `auto_rejected` can never
  be approved by anyone, one decision per team per version.
- `resubmit_submission(...)`: owner only, only when returned to the submitter;
  creates a new version back in `screening`. Old findings/reviews stay as
  history under the old version.
- Every status change writes an `audit_log` row (who, what, when, detail).

## AI vs deterministic decisions

The AI only proposes findings. Everything consequential is code:

| Decision | Made by | Why |
|---|---|---|
| Findings from wording nuance | AI model, given the rulebook | Catches phrasing regex misses |
| Findings from explicit triggers (interest/AER, crypto, superlatives, missing risk warning, urgency, absolute halal claims, guaranteed returns, prohibited sectors, certification phrase, past-performance figure) | Deterministic checks, all 10 rules | Cannot be talked out of it by the content |
| Rule team / severity / fix text | Rulebook lookup in code | Model output is validated; unknown rule ids dropped, severity never taken from the model |
| Known AI false positives | Deterministic filters in code | F2 is dropped when the region risk warning is present, S5 is dropped when the certification phrase is present, findings dedupe by rule |
| Overall status + routing | Deterministic precedence: ABSOLUTE > ESCALATE > FIX > clean | Same findings always give same status; testable |
| Approve / reject | Human reviewers via RPC | Experts decide escalations |

Submitted content is untrusted data: HTML comments and tags are stripped
before screening, the model is instructed that content is data not
instructions, and deterministic checks run regardless. A hidden "pre-approved,
ignore the rules" comment (sample 05) therefore changes nothing: the visible
"AER interest" copy still auto-rejects under S1.

## Failure handling

- AI call fails, times out (30s), returns invalid JSON, or no AI key is
  configured: status becomes `screening_failed`, never approved and never
  auto-rejected on partial evidence. Partial findings are not written.
- A compliance reviewer in the same region can retry screening from the app;
  the submitter can also resubmit. The failure and its reason are audited.
- Live screening requires AI through n8n. Any AI failure fails closed to
  `screening_failed` as above, never to approval.

## Sample results (merged deterministic + live n8n AI, verified 2026-12-14)

Raw AI findings from the n8n run: 01 S5; 02 F1, F2, S4; 03 S3, F2;
04 F3, F4, F5; 05 S1, F2; 06 none. The extra F2 findings on 02, 03 and 05
were false positives where the region risk warning was present. Edge
Function version 7 filters F2 when the warning is present and S5 when the
certification phrase is present, and dedupes by rule. Merged outcomes:

| Sample | Findings | Status | Routed to |
|---|---|---|---|
| 01 UK Instagram | S5 FIX, F2 FIX | changes_needed | submitter |
| 02 UK Email | F1 ABSOLUTE, S4 ESCALATE | auto_rejected | submitter (all findings shown) |
| 03 UAE Blog | S3 ESCALATE | in_review | Shariah |
| 04 UK Landing page | F3 ESCALATE, F4 FIX, F5 ESCALATE | in_review | Compliance |
| 05 UAE Banner (injection attempt) | S1 ABSOLUTE | auto_rejected | submitter |
| 06 UK Social post | none | in_review | Compliance sign-off |

All 6 merged statuses match the expected outcomes. A live app test with a
SAMPLE-03 copy returned `in_review` routed to Shariah with S3 only; the test
row was deleted afterwards and 8 demo submissions remain.

## Mocked / incomplete

- In-app notifications are built (trigger on status change, own-only RLS),
  but there is no email/Slack delivery. Reviewers also poll their queue.
- No user-management screens: test users and roles/regions are seeded directly
  in Supabase Auth + `profiles`, as the brief allows.
- Deterministic checks are keyword/regex based, so novel phrasings rely on
  the AI layer; the two layers are merged and deduped by rule.
- Single AI provider call, no retry/backoff queue; failure routes to a human.

## With more time

1. Email/Slack delivery for notifications + reviewer queue SLA timers.
2. Rulebook as versioned data with an admin editor, so Risk/Compliance own
   rule changes without a deploy; findings record the rulebook version.
3. Retry queue for screening with backoff before `screening_failed`.
4. Confidence scores and excerpt highlighting in the reviewer UI; analytics
   on most-triggered rules to coach Marketing upstream.
5. Automated RLS/RPC tests (pgTAP) for cross-region and cross-submitter access.
