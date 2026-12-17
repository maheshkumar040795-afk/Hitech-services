-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): ATTENDANCE — LEAVE / HOLIDAY, ADMIN NOT TRACKED
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
--  Safe to re-run. Run AFTER update-2026-12-attendance.sql.
--
--  • Attendance is for STAFF logins only (the admin / founder is not tracked).
--  • Staff can mark Leave or Holiday for today or a future day (not past days), and clear it again.
--  • The admin can set Leave / Holiday / clear for anyone on any day, or a Holiday for all staff at once.
--  • A day marked Leave / Holiday cannot be checked in (clear it first).
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.office_day_status (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  day        date not null,
  kind       text not null check (kind in ('LEAVE','HOLIDAY')),
  note       text,
  by_admin   boolean not null default false,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (user_id, day)
);
create index if not exists office_day_status_day_idx on public.office_day_status (day);
alter table public.office_day_status enable row level security;
drop policy if exists office_day_status_select on public.office_day_status;
create policy office_day_status_select on public.office_day_status for select to authenticated
  using (user_id = auth.uid() or (select public.is_admin()));
grant select on public.office_day_status to authenticated;
grant all on public.office_day_status to service_role;

-- check in: staff only, not on a Leave / Holiday day
create or replace function public.att_check_in() returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance; v_kind text;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'STAFF' and is_active) then
    raise exception 'Attendance is only for office staff' using errcode = '42501';
  end if;
  select kind into v_kind from office_day_status where user_id = auth.uid() and day = ist_today();
  if v_kind is not null then
    raise exception 'Today is marked %. Remove it first to check in.', case when v_kind = 'LEAVE' then 'Leave' else 'Holiday' end;
  end if;
  if exists (select 1 from office_attendance where user_id = auth.uid() and work_date = ist_today() and check_out is null) then
    raise exception 'You are already checked in';
  end if;
  insert into office_attendance(user_id, work_date, check_in) values (auth.uid(), ist_today(), now()) returning * into r;
  return r;
end $$;

-- staff: mark Leave / Holiday (today or later) or clear it (p_kind null)
create or replace function public.att_mark_day(p_date date, p_kind text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from profiles where id = auth.uid() and role = 'STAFF' and is_active) then
    raise exception 'Attendance is only for office staff' using errcode = '42501';
  end if;
  if p_date is null or p_date < ist_today() then raise exception 'Past days cannot be changed — ask the admin'; end if;
  if p_date > ist_today() + 90 then raise exception 'Pick a date within the next 90 days'; end if;
  if p_kind is null then
    delete from office_day_status where user_id = auth.uid() and day = p_date and not by_admin;
    if not found and exists (select 1 from office_day_status where user_id = auth.uid() and day = p_date) then
      raise exception 'This day was set by the admin — ask the admin to change it';
    end if;
    return;
  end if;
  if upper(p_kind) not in ('LEAVE','HOLIDAY') then raise exception 'Pick Leave or Holiday'; end if;
  if exists (select 1 from office_attendance where user_id = auth.uid() and work_date = p_date) then
    raise exception 'You already checked in on this day';
  end if;
  if exists (select 1 from office_day_status where user_id = auth.uid() and day = p_date and by_admin) then
    raise exception 'This day was set by the admin — ask the admin to change it';
  end if;
  insert into office_day_status(user_id, day, kind, note, created_by)
  values (auth.uid(), p_date, upper(p_kind), nullif(trim(coalesce(p_note, '')), ''), auth.uid())
  on conflict (user_id, day) do update set kind = excluded.kind, note = excluded.note, created_by = excluded.created_by, created_at = now();
end $$;

-- admin: Leave / Holiday / clear for one person (p_user) or every active staff (p_user null), any day
create or replace function public.att_admin_day(p_user uuid, p_date date, p_kind text, p_note text default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0;
begin
  if not is_admin() then raise exception 'Only the admin' using errcode = '42501'; end if;
  if p_date is null then raise exception 'Pick the date'; end if;
  if p_kind is null then
    delete from office_day_status where day = p_date and (p_user is null or user_id = p_user);
    get diagnostics n = row_count;
  else
    if upper(p_kind) not in ('LEAVE','HOLIDAY') then raise exception 'Pick Leave or Holiday'; end if;
    insert into office_day_status(user_id, day, kind, note, by_admin, created_by)
    select id, p_date, upper(p_kind), nullif(trim(coalesce(p_note, '')), ''), true, auth.uid()
      from profiles where role = 'STAFF' and is_active and (p_user is null or id = p_user)
    on conflict (user_id, day) do update set kind = excluded.kind, note = excluded.note, by_admin = true,
                                            created_by = excluded.created_by, created_at = now();
    get diagnostics n = row_count;
  end if;
  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('ATTENDANCE_DAY', 'attendance', coalesce(p_user::text, 'all-staff'),
          jsonb_build_object('date', p_date, 'kind', coalesce(upper(p_kind), 'CLEARED'), 'people', n),
          coalesce((select name from profiles where id = p_user), 'All staff') || ' · ' || to_char(p_date, 'DD-MM-YYYY') || ' · '
            || coalesce(initcap(p_kind), 'cleared'), auth.uid());
  return n;
end $$;

revoke execute on function public.att_mark_day(date, text, text), public.att_admin_day(uuid, date, text, text) from public, anon;
grant execute on function public.att_mark_day(date, text, text), public.att_admin_day(uuid, date, text, text) to authenticated;

notify pgrst, 'reload schema';
