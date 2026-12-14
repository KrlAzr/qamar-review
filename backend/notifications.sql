-- Qamar Invest content review: in-app notifications (bonus feature).
-- Run in the Supabase SQL editor after backend/migration.sql.
-- Idempotent where practical: safe to re-run.
-- Clients can only read and mark-read their own notifications. Rows are
-- created only by the security-definer trigger below, never by the API.

-- ---------------------------------------------------------------- table
create table if not exists public.notifications (
  id                 uuid primary key default gen_random_uuid(),
  user_id            uuid not null references public.profiles(id) on delete cascade,
  submission_id      uuid not null references public.submissions(id) on delete cascade,
  submission_version int  not null check (submission_version >= 1),
  type               text not null check (type in ('status_changed', 'review_requested')),
  title              text not null,
  message            text not null,
  status             text not null check (status in
                       ('screening','auto_rejected','in_review','changes_needed',
                        'screening_failed','approved','rejected')),
  is_read            boolean not null default false,
  read_at            timestamptz,
  created_at         timestamptz not null default now()
);

-- One notification per user, submission version, type and status. This makes
-- trigger retries and repeated screening failures safe: no duplicates.
create unique index if not exists idx_notifications_dedupe
  on public.notifications(user_id, submission_id, submission_version, type, status);
create index if not exists idx_notifications_user_created
  on public.notifications(user_id, created_at desc);
create index if not exists idx_notifications_user_unread
  on public.notifications(user_id) where is_read = false;

-- ---------------------------------------------------------------- RLS
alter table public.notifications enable row level security;

drop policy if exists notifications_select_own on public.notifications;
create policy notifications_select_own on public.notifications
  for select to authenticated using (user_id = auth.uid());

drop policy if exists notifications_update_own on public.notifications;
create policy notifications_update_own on public.notifications
  for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
-- No client insert or delete policy: creation is trigger-only.

revoke all on public.notifications from public, anon;
grant select, update on public.notifications to authenticated;

-- Guard: a client update may only change is_read and read_at (mark as read).
-- Everything else on the row is immutable via the API.
create or replace function public.guard_notification_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null then
    if new.id <> old.id
       or new.user_id <> old.user_id
       or new.submission_id <> old.submission_id
       or new.submission_version <> old.submission_version
       or new.type <> old.type
       or new.title <> old.title
       or new.message <> old.message
       or new.status <> old.status
       or new.created_at <> old.created_at then
      raise exception 'notifications can only be marked as read';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_notifications_guard on public.notifications;
create trigger trg_notifications_guard before update on public.notifications
  for each row execute function public.guard_notification_update();

-- ---------------------------------------------------------------- generation
-- Fires when a submission status actually changes:
--  * the submitter is notified of every meaningful new status
--    (the transient return to screening on resubmit is skipped, the
--    submitter just caused it and screening resolves seconds later), and
--  * reviewers are notified when the submission lands in their queue:
--    in_review routes to the teams with an ESCALATE finding on the current
--    version, or to Compliance for final sign-off when there are no
--    findings; screening_failed routes to Compliance in region.
-- Routing mirrors public.reviewer_routed() in migration.sql, and region
-- always matches the submission region. Findings are expected to be written
-- before the status update, as the screening function does.
create or replace function public.notify_submission_status_change() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_status_label text;
  v_title text;
  v_routed text[];
begin
  if new.status is not distinct from old.status then
    return new;
  end if;

  v_status_label := case new.status
    when 'screening'        then 'Screening'
    when 'in_review'        then 'In review'
    when 'changes_needed'   then 'Changes needed'
    when 'auto_rejected'    then 'Auto-rejected'
    when 'screening_failed' then 'Screening failed'
    when 'approved'         then 'Approved'
    when 'rejected'         then 'Rejected'
    else new.status
  end;
  v_title := left(new.title, 120);

  -- Submitter: status change on their own submission.
  if new.status <> 'screening' then
    insert into public.notifications
      (user_id, submission_id, submission_version, type, title, message, status)
    values
      (new.submitter_id, new.id, new.version, 'status_changed',
       'Submission ' || lower(v_status_label),
       '"' || v_title || '" is now ' || lower(v_status_label) || '.',
       new.status)
    on conflict do nothing;
  end if;

  -- Reviewers: only when the submission enters a review queue.
  if new.status = 'in_review' then
    select coalesce(array_agg(distinct team), '{}') into v_routed
      from public.findings
     where submission_id = new.id and version = new.version
       and severity = 'ESCALATE';
    if coalesce(array_length(v_routed, 1), 0) = 0 then
      -- No escalations: clean submission, Compliance final sign-off.
      v_routed := array['compliance'];
    end if;

    insert into public.notifications
      (user_id, submission_id, submission_version, type, title, message, status)
    select p.id, new.id, new.version, 'review_requested',
           'New submission to review',
           '"' || v_title || '" (' || new.region || ') is waiting for ' ||
             case p.role when 'shariah' then 'Shariah' else 'Compliance' end ||
             ' review.',
           new.status
      from public.profiles p
     where p.role = any(v_routed)
       and p.region = new.region
    on conflict do nothing;
  elsif new.status = 'screening_failed' then
    insert into public.notifications
      (user_id, submission_id, submission_version, type, title, message, status)
    select p.id, new.id, new.version, 'review_requested',
           'Screening failed, needs attention',
           '"' || v_title || '" (' || new.region ||
             ') could not be screened and is waiting for Compliance.',
           new.status
      from public.profiles p
     where p.role = 'compliance'
       and p.region = new.region
    on conflict do nothing;
  end if;

  return new;
end $$;

drop trigger if exists trg_submissions_notify on public.submissions;
create trigger trg_submissions_notify after update of status on public.submissions
  for each row execute function public.notify_submission_status_change();

-- Trigger functions are not API endpoints.
revoke execute on function public.guard_notification_update() from public;
revoke execute on function public.notify_submission_status_change() from public;
