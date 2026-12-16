-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): OFFICE STAFF ATTENDANCE
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
--  Safe to re-run. Run AFTER update-2026-12-ALL.sql.
--
--  • Office logins only (ADMIN / STAFF) — technicians are not included.
--  • Staff check in / check out only for TODAY (India time). Several check-ins a day are
--    allowed (lunch / going out): worked time = sum of the sessions, the gaps = break time.
--  • A past day cannot be added or changed by staff — it stays locked.
--  • Only an ADMIN can add, edit or delete any day's check-in / check-out (logged in Activity Log).
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.office_attendance (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  work_date  date not null,
  check_in   timestamptz not null,
  check_out  timestamptz,
  note       text,
  by_admin   boolean not null default false,       -- added / changed by an admin
  edited_by  uuid references public.profiles(id) on delete set null,
  edited_at  timestamptz,
  created_at timestamptz not null default now(),
  check (check_out is null or check_out > check_in)
);
create index if not exists office_att_user_day_idx on public.office_attendance (user_id, work_date);
create index if not exists office_att_day_idx on public.office_attendance (work_date);

alter table public.office_attendance enable row level security;
drop policy if exists office_att_select on public.office_attendance;
create policy office_att_select on public.office_attendance for select to authenticated
  using (user_id = auth.uid() or (select public.is_admin()));
-- no insert / update / delete policies: every change goes through the functions below
grant select on public.office_attendance to authenticated;
grant all on public.office_attendance to service_role;

create or replace function public.ist_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

-- staff: check in (today only)
create or replace function public.att_check_in() returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance;
begin
  if not is_office() then raise exception 'Only office staff' using errcode = '42501'; end if;
  if exists (select 1 from office_attendance where user_id = auth.uid() and work_date = ist_today() and check_out is null) then
    raise exception 'You are already checked in';
  end if;
  insert into office_attendance(user_id, work_date, check_in) values (auth.uid(), ist_today(), now()) returning * into r;
  return r;
end $$;

-- staff: check out (closes today's open check-in)
create or replace function public.att_check_out() returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance;
begin
  if not is_office() then raise exception 'Only office staff' using errcode = '42501'; end if;
  update office_attendance set check_out = now()
   where id = (select id from office_attendance where user_id = auth.uid() and work_date = ist_today() and check_out is null
               order by check_in desc limit 1)
  returning * into r;
  if r.id is null then raise exception 'You have not checked in today'; end if;
  return r;
end $$;

-- admin: add or change one check-in / check-out (any day, any office user)
create or replace function public.att_admin_save(p_id uuid, p_user uuid, p_date date, p_in timestamptz, p_out timestamptz, p_note text default null)
returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance; o office_attendance;
begin
  if not is_admin() then raise exception 'Only the admin can change attendance' using errcode = '42501'; end if;
  if p_in is null then raise exception 'Enter the check-in time'; end if;
  if p_out is not null and p_out <= p_in then raise exception 'Check-out must be after check-in'; end if;
  if p_date > ist_today() then raise exception 'Cannot add attendance for a future date'; end if;
  if not exists (select 1 from profiles where id = p_user and role in ('ADMIN','STAFF')) then raise exception 'Not an office user'; end if;
  if p_id is null then
    insert into office_attendance(user_id, work_date, check_in, check_out, note, by_admin, edited_by, edited_at)
    values (p_user, p_date, p_in, p_out, nullif(trim(p_note), ''), true, auth.uid(), now()) returning * into r;
  else
    select * into o from office_attendance where id = p_id;
    update office_attendance set check_in = p_in, check_out = p_out, work_date = p_date, note = nullif(trim(p_note), ''),
           by_admin = true, edited_by = auth.uid(), edited_at = now()
     where id = p_id returning * into r;
    if r.id is null then raise exception 'Entry not found'; end if;
  end if;
  insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id)
  values (case when p_id is null then 'ATTENDANCE_ADDED' else 'ATTENDANCE_EDITED' end, 'attendance', r.id::text,
          case when o.id is null then null else jsonb_build_object('date', o.work_date, 'in', o.check_in, 'out', o.check_out) end,
          jsonb_build_object('date', r.work_date, 'in', r.check_in, 'out', r.check_out),
          (select name from profiles where id = r.user_id), auth.uid());
  return r;
end $$;

create or replace function public.att_admin_delete(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o office_attendance;
begin
  if not is_admin() then raise exception 'Only the admin can change attendance' using errcode = '42501'; end if;
  delete from office_attendance where id = p_id returning * into o;
  if o.id is null then raise exception 'Entry not found'; end if;
  insert into audit_logs(action, entity_type, entity_id, old_value, note, actor_id)
  values ('ATTENDANCE_DELETED', 'attendance', o.id::text,
          jsonb_build_object('date', o.work_date, 'in', o.check_in, 'out', o.check_out),
          (select name from profiles where id = o.user_id), auth.uid());
end $$;

revoke execute on function public.att_check_in(), public.att_check_out(),
  public.att_admin_save(uuid, uuid, date, timestamptz, timestamptz, text), public.att_admin_delete(uuid) from public, anon;
grant execute on function public.att_check_in(), public.att_check_out(),
  public.att_admin_save(uuid, uuid, date, timestamptz, timestamptz, text), public.att_admin_delete(uuid) to authenticated;

notify pgrst, 'reload schema';
