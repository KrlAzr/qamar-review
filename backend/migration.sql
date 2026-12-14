-- Qamar Invest content review: schema, RLS, RPCs.
-- Run in Supabase SQL editor (or supabase db push). Idempotent-ish: safe to re-run.
-- Access is enforced here (RLS + security-definer RPCs), never by hiding UI buttons.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- tables
create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  email        text not null unique,
  display_name text not null default '',
  role         text not null check (role in ('submitter','shariah','compliance')),
  region       text check (region in ('UK','UAE')),
  created_at   timestamptz not null default now(),
  check (role = 'submitter' or region is not null)  -- reviewers are region-scoped
);

create table if not exists public.submissions (
  id           uuid primary key default gen_random_uuid(),
  submitter_id uuid not null references public.profiles(id),
  title        text not null check (length(trim(title)) > 0),
  region       text not null check (region in ('UK','UAE')),
  channel      text not null check (length(trim(channel)) > 0),
  content      text not null check (length(trim(content)) > 0),
  status       text not null default 'screening' check (status in
                 ('screening','auto_rejected','in_review','changes_needed',
                  'screening_failed','approved','rejected')),
  version      int  not null default 1 check (version >= 1),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table if not exists public.findings (
  id            uuid primary key default gen_random_uuid(),
  submission_id uuid not null references public.submissions(id) on delete cascade,
  version       int  not null,
  rule_id       text not null check (rule_id in ('S1','S2','S3','S4','S5','F1','F2','F3','F4','F5')),
  team          text not null check (team in ('shariah','compliance')),
  severity      text not null check (severity in ('ABSOLUTE','ESCALATE','FIX')),
  excerpt       text not null default '',
  suggested_fix text not null default '',
  source        text not null check (source in ('ai','deterministic')),
  created_at    timestamptz not null default now()
);

create table if not exists public.reviews (
  id            uuid primary key default gen_random_uuid(),
  submission_id uuid not null references public.submissions(id) on delete cascade,
  version       int  not null,
  team          text not null check (team in ('shariah','compliance')),
  reviewer_id   uuid not null references public.profiles(id),
  decision      text not null check (decision in ('approved','rejected')),
  note          text not null default '',
  created_at    timestamptz not null default now(),
  unique (submission_id, version, team)   -- one decision per team per version
);

create table if not exists public.audit_log (
  id            uuid primary key default gen_random_uuid(),
  submission_id uuid not null references public.submissions(id) on delete cascade,
  actor_id      uuid references public.profiles(id),  -- null = system / screening
  actor_label   text not null default 'system',
  action        text not null,
  detail        jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now()
);

create index if not exists idx_submissions_submitter on public.submissions(submitter_id, created_at desc);
create index if not exists idx_submissions_region_status on public.submissions(region, status, created_at desc);
create index if not exists idx_findings_sub_version on public.findings(submission_id, version);
create index if not exists idx_reviews_sub_version on public.reviews(submission_id, version);
create index if not exists idx_audit_sub_created on public.audit_log(submission_id, created_at);

-- ---------------------------------------------------------------- helpers
-- security definer so policies can read profiles/submissions without RLS recursion.
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid()
$$;

create or replace function public.my_region() returns text
language sql stable security definer set search_path = public as $$
  select region from public.profiles where id = auth.uid()
$$;

-- Is the current reviewer routed this submission? Region must match, and one of:
--  * an ESCALATE finding (current version) for their team, or
--  * compliance picking up a screening_failed submission in region, or
--  * compliance final sign-off: in_review/approved/rejected with zero findings, or
--  * their team already reviewed this version (visibility survives the decision).
create or replace function public.reviewer_routed(p_submission_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.submissions s
    where s.id = p_submission_id
      and public.my_role() in ('shariah','compliance')
      and s.region = public.my_region()
      and (
        exists (select 1 from public.findings f
                where f.submission_id = s.id and f.version = s.version
                  and f.severity = 'ESCALATE' and f.team = public.my_role())
        or (public.my_role() = 'compliance' and s.status = 'screening_failed')
        or (public.my_role() = 'compliance'
            and s.status in ('in_review','approved','rejected')
            and not exists (select 1 from public.findings f
                            where f.submission_id = s.id and f.version = s.version))
        or exists (select 1 from public.reviews r
                   where r.submission_id = s.id and r.version = s.version
                     and r.team = public.my_role())
      )
  )
$$;

create or replace function public.can_view_submission(p_submission_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.submissions s
    where s.id = p_submission_id
      and (s.submitter_id = auth.uid() or public.reviewer_routed(s.id))
  )
$$;

-- ---------------------------------------------------------------- RLS
alter table public.profiles    enable row level security;
alter table public.submissions enable row level security;
alter table public.findings    enable row level security;
alter table public.reviews     enable row level security;
alter table public.audit_log   enable row level security;

drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles
  for select to authenticated using (id = auth.uid());

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
-- no client insert/delete on profiles: seeded by admin/service role only.

drop policy if exists submissions_select on public.submissions;
create policy submissions_select on public.submissions
  for select to authenticated
  using (submitter_id = auth.uid() or public.reviewer_routed(id));

drop policy if exists submissions_insert_own on public.submissions;
create policy submissions_insert_own on public.submissions
  for insert to authenticated
  with check (submitter_id = auth.uid()
              and public.my_role() = 'submitter'
              and status = 'screening' and version = 1);

-- Direct edits only while returned to the submitter; resubmit goes via RPC.
-- The guard trigger below blocks direct status/submitter/version changes.
drop policy if exists submissions_update_own_editable on public.submissions;
create policy submissions_update_own_editable on public.submissions
  for update to authenticated
  using (submitter_id = auth.uid()
         and status in ('changes_needed','auto_rejected','screening_failed','rejected'))
  with check (submitter_id = auth.uid()
              and status in ('changes_needed','auto_rejected','screening_failed','rejected'));
-- no client delete on submissions.

-- Findings / reviews / audit: readable by anyone who can see the submission,
-- writable by nobody via the API (service role + RPCs only).
drop policy if exists findings_select on public.findings;
create policy findings_select on public.findings
  for select to authenticated using (public.can_view_submission(submission_id));

drop policy if exists reviews_select on public.reviews;
create policy reviews_select on public.reviews
  for select to authenticated using (public.can_view_submission(submission_id));

drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log
  for select to authenticated using (public.can_view_submission(submission_id));

grant select, update on public.profiles to authenticated;
grant select, insert, update on public.submissions to authenticated;
grant select on public.findings, public.reviews, public.audit_log to authenticated;

-- ---------------------------------------------------------------- triggers
create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at = now(); return new; end $$;

drop trigger if exists trg_submissions_touch on public.submissions;
create trigger trg_submissions_touch before update on public.submissions
  for each row execute function public.touch_updated_at();

-- Guard: clients may never change status/submitter/version directly.
-- Service role (auth.uid() is null) and RPCs (app.bypass_guard='on') may.
create or replace function public.guard_submission_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and coalesce(current_setting('app.bypass_guard', true), '') <> 'on' then
    if new.status <> old.status or new.submitter_id <> old.submitter_id
       or new.version <> old.version or new.id <> old.id then
      raise exception 'status, submitter and version can only change via screening or RPC';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_submissions_guard on public.submissions;
create trigger trg_submissions_guard before update on public.submissions
  for each row execute function public.guard_submission_update();

-- Guard: clients may not promote themselves (role/region/email immutable via API).
create or replace function public.guard_profile_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null
     and coalesce(current_setting('app.bypass_guard', true), '') <> 'on' then
    if new.role <> old.role or new.region is distinct from old.region
       or new.email <> old.email or new.id <> old.id then
      raise exception 'role, region and email are admin-managed';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_profiles_guard on public.profiles;
create trigger trg_profiles_guard before update on public.profiles
  for each row execute function public.guard_profile_update();

-- Audit every new submission.
create or replace function public.audit_submission_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.audit_log(submission_id, actor_id, actor_label, action, detail)
  values (new.id, new.submitter_id,
          coalesce((select email from public.profiles where id = new.submitter_id), 'submitter'),
          'submitted',
          jsonb_build_object('version', new.version, 'region', new.region, 'channel', new.channel));
  return new;
end $$;

drop trigger if exists trg_submissions_audit_insert on public.submissions;
create trigger trg_submissions_audit_insert after insert on public.submissions
  for each row execute function public.audit_submission_insert();

-- ---------------------------------------------------------------- RPCs
-- Resubmit: owner only, only when returned to submitter. New version, back to
-- screening. Old findings/reviews stay as history under the old version.
create or replace function public.resubmit_submission(
  p_submission_id uuid, p_title text, p_region text, p_channel text, p_content text
) returns public.submissions
language plpgsql security definer set search_path = public as $$
declare
  v_sub public.submissions;
  v_email text;
begin
  if public.my_role() is distinct from 'submitter' then
    raise exception 'only a submitter can resubmit';
  end if;
  if p_region not in ('UK','UAE') or length(trim(coalesce(p_title,''))) = 0
     or length(trim(coalesce(p_channel,''))) = 0
     or length(trim(coalesce(p_content,''))) = 0 then
    raise exception 'title, region (UK/UAE), channel and content are required';
  end if;

  select * into v_sub from public.submissions
   where id = p_submission_id for update;
  if not found then raise exception 'submission not found'; end if;
  if v_sub.submitter_id <> auth.uid() then
    raise exception 'you can only resubmit your own submissions';
  end if;
  if v_sub.status not in ('changes_needed','auto_rejected','screening_failed','rejected') then
    raise exception 'cannot resubmit while status is %', v_sub.status;
  end if;

  perform set_config('app.bypass_guard', 'on', true);
  update public.submissions
     set title = p_title, region = p_region, channel = p_channel,
         content = p_content, version = version + 1, status = 'screening'
   where id = p_submission_id
   returning * into v_sub;

  select email into v_email from public.profiles where id = auth.uid();
  insert into public.audit_log(submission_id, actor_id, actor_label, action, detail)
  values (v_sub.id, auth.uid(), coalesce(v_email,'submitter'), 'resubmitted',
          jsonb_build_object('version', v_sub.version, 'region', v_sub.region));
  return v_sub;
end $$;

-- Review: routed reviewer only. Both escalated teams must approve; any reject
-- rejects; no-issue submissions are compliance sign-off only; auto_rejected
-- can never be approved by anyone.
create or replace function public.review_submission(
  p_submission_id uuid, p_decision text, p_note text default ''
) returns public.submissions
language plpgsql security definer set search_path = public as $$
declare
  v_sub public.submissions;
  v_role text := public.my_role();
  v_decision text := lower(trim(coalesce(p_decision,'')));
  v_routed text[];
  v_approved text[];
  v_email text;
  v_new_status text;
begin
  if v_decision in ('approve','approved') then v_decision := 'approved';
  elsif v_decision in ('reject','rejected') then v_decision := 'rejected';
  else raise exception 'decision must be approved or rejected'; end if;

  if v_role not in ('shariah','compliance') then
    raise exception 'only reviewers can review';
  end if;

  select * into v_sub from public.submissions
   where id = p_submission_id for update;
  if not found then raise exception 'submission not found'; end if;
  if v_sub.region <> public.my_region() then
    raise exception 'submission is outside your region';
  end if;
  if v_sub.status = 'auto_rejected' then
    raise exception 'auto-rejected submissions cannot be approved or reviewed';
  end if;
  if v_sub.status <> 'in_review' then
    raise exception 'cannot review while status is %', v_sub.status;
  end if;

  -- Routed teams = teams with an ESCALATE finding on the current version.
  select coalesce(array_agg(distinct team), '{}') into v_routed
    from public.findings
   where submission_id = v_sub.id and version = v_sub.version
     and severity = 'ESCALATE';

  if coalesce(array_length(v_routed,1),0) = 0 then
    -- No escalations: only a clean submission reaches in_review, and only
    -- compliance gives final sign-off.
    if exists (select 1 from public.findings
                where submission_id = v_sub.id and version = v_sub.version) then
      raise exception 'submission has findings but no escalated team; not reviewable';
    end if;
    v_routed := array['compliance'];
  end if;

  if not (v_role = any(v_routed)) then
    raise exception 'this submission is routed to %, not %',
      array_to_string(v_routed, ' + '), v_role;
  end if;

  begin
    insert into public.reviews(submission_id, version, team, reviewer_id, decision, note)
    values (v_sub.id, v_sub.version, v_role, auth.uid(), v_decision, coalesce(p_note,''));
  exception when unique_violation then
    raise exception 'your team has already reviewed this version';
  end;

  select coalesce(array_agg(distinct team), '{}') into v_approved
    from public.reviews
   where submission_id = v_sub.id and version = v_sub.version
     and decision = 'approved';

  if v_decision = 'rejected' then
    v_new_status := 'rejected';
  elsif v_routed <@ v_approved then   -- every routed team has approved
    v_new_status := 'approved';
  else
    v_new_status := 'in_review';      -- waiting on the other team
  end if;

  perform set_config('app.bypass_guard', 'on', true);
  update public.submissions set status = v_new_status
   where id = v_sub.id returning * into v_sub;

  select email into v_email from public.profiles where id = auth.uid();
  insert into public.audit_log(submission_id, actor_id, actor_label, action, detail)
  values (v_sub.id, auth.uid(), coalesce(v_email, v_role),
          case when v_decision = 'approved' then 'review_approved' else 'review_rejected' end,
          jsonb_build_object('version', v_sub.version, 'team', v_role,
                             'note', coalesce(p_note,''),
                             'routed_teams', to_jsonb(v_routed),
                             'resulting_status', v_new_status));
  return v_sub;
end $$;

revoke execute on function public.resubmit_submission(uuid,text,text,text,text) from public;
revoke execute on function public.review_submission(uuid,text,text) from public;
grant execute on function public.resubmit_submission(uuid,text,text,text,text) to authenticated;
grant execute on function public.review_submission(uuid,text,text) to authenticated;

-- ---------------------------------------------------------------- seed profiles
-- Create the six test users in Supabase Auth first (test password only), then
-- re-run this file: profiles are seeded from auth.users by email. No-op before.
insert into public.profiles(id, email, display_name, role, region)
select u.id, u.email,
       case u.email
         when 'submitter.a@qamar.test'  then 'Submitter A'
         when 'submitter.b@qamar.test'  then 'Submitter B'
         when 'shariah.uk@qamar.test'   then 'Shariah Reviewer (UK)'
         when 'shariah.uae@qamar.test'  then 'Shariah Reviewer (UAE)'
         when 'compliance.uk@qamar.test'  then 'Compliance Reviewer (UK)'
         when 'compliance.uae@qamar.test' then 'Compliance Reviewer (UAE)'
       end,
       case when u.email like 'submitter.%'  then 'submitter'
            when u.email like 'shariah.%'    then 'shariah'
            else 'compliance' end,
       case when u.email like '%.uk@%'  then 'UK'
            when u.email like '%.uae@%' then 'UAE'
            else null end
  from auth.users u
 where u.email in ('submitter.a@qamar.test','submitter.b@qamar.test',
                   'shariah.uk@qamar.test','shariah.uae@qamar.test',
                   'compliance.uk@qamar.test','compliance.uae@qamar.test')
on conflict (id) do update
  set email = excluded.email, display_name = excluded.display_name,
      role = excluded.role, region = excluded.region;
