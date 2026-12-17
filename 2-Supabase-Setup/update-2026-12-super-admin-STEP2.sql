-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): SUPER ADMIN — STEP 2 of 2
--  Run AFTER STEP 1, in a NEW query: Supabase → SQL Editor → New query → paste → Run.
--  Changes no orders, payout, salary or technician data — only Reyas's role and who may do what.
--
--  • Reyas becomes SUPER ADMIN: everything an Admin can do + petrol approve / reject
--    + everyone's attendance (add / edit / leave / holiday). He is not tracked in attendance.
--  • ADMIN keeps every admin screen as before (Rate Config / tariffs, Payout, Reports, Users …).
--  • ADMIN and STAFF both check in / out. Petrol they add waits for the Super Admin.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Reyas → SUPER_ADMIN (stops with a message if the name does not match exactly one office user)
do $$
declare n int; names text;
begin
  select count(*), string_agg(name || ' (' || login || ')', ', ') into n, names
    from profiles where role::text in ('ADMIN','STAFF','SUPER_ADMIN') and (lower(trim(name)) like 'reyas%' or lower(trim(name)) like 'riyaz%');
  if n <> 1 then
    raise exception 'Expected exactly one office user named Reyas, found %: %. Edit the name in this line and run again.', n, coalesce(names, 'none');
  end if;
  update profiles set role = 'SUPER_ADMIN', updated_at = now()
   where role::text in ('ADMIN','STAFF','SUPER_ADMIN') and (lower(trim(name)) like 'reyas%' or lower(trim(name)) like 'riyaz%');
end $$;

-- 2. Who is who
create or replace function public.is_office() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text in ('SUPER_ADMIN','ADMIN','STAFF') from profiles where id = auth.uid() and is_active), false)
$$;
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text in ('ADMIN','SUPER_ADMIN') from profiles where id = auth.uid() and is_active), false)
$$;
create or replace function public.is_super_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text = 'SUPER_ADMIN' from profiles where id = auth.uid() and is_active), false)
$$;
grant execute on function public.is_super_admin() to authenticated;

-- 3. Attendance: ADMIN + STAFF are tracked; only the Super Admin sees / changes everyone's
drop policy if exists office_att_select on public.office_attendance;
create policy office_att_select on public.office_attendance for select to authenticated
  using (user_id = auth.uid() or (select public.is_super_admin()));

create or replace function public.att_admin_save(p_id uuid, p_user uuid, p_date date, p_in timestamptz, p_out timestamptz, p_note text default null)
returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance; o office_attendance;
begin
  if not is_super_admin() then raise exception 'Only the Super Admin can change attendance' using errcode = '42501'; end if;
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
  if not is_super_admin() then raise exception 'Only the Super Admin can change attendance' using errcode = '42501'; end if;
  delete from office_attendance where id = p_id returning * into o;
  if o.id is null then raise exception 'Entry not found'; end if;
  insert into audit_logs(action, entity_type, entity_id, old_value, note, actor_id)
  values ('ATTENDANCE_DELETED', 'attendance', o.id::text,
          jsonb_build_object('date', o.work_date, 'in', o.check_in, 'out', o.check_out),
          (select name from profiles where id = o.user_id), auth.uid());
end $$;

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
  using (user_id = auth.uid() or (select public.is_super_admin()));
grant select on public.office_day_status to authenticated;
grant all on public.office_day_status to service_role;

-- check in: staff only, not on a Leave / Holiday day
create or replace function public.att_check_in() returns public.office_attendance
language plpgsql security definer set search_path = public as $$
declare r office_attendance; v_kind text;
begin
  if not exists (select 1 from profiles where id = auth.uid() and role in ('ADMIN','STAFF') and is_active) then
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
  if not exists (select 1 from profiles where id = auth.uid() and role in ('ADMIN','STAFF') and is_active) then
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
  if not is_super_admin() then raise exception 'Only the Super Admin' using errcode = '42501'; end if;
  if p_date is null then raise exception 'Pick the date'; end if;
  if p_kind is null then
    delete from office_day_status where day = p_date and (p_user is null or user_id = p_user);
    get diagnostics n = row_count;
  else
    if upper(p_kind) not in ('LEAVE','HOLIDAY') then raise exception 'Pick Leave or Holiday'; end if;
    insert into office_day_status(user_id, day, kind, note, by_admin, created_by)
    select id, p_date, upper(p_kind), nullif(trim(coalesce(p_note, '')), ''), true, auth.uid()
      from profiles where role in ('ADMIN','STAFF') and is_active and (p_user is null or id = p_user)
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

-- 4. Petrol allowance: only the Super Admin approves / rejects; anyone else's entry waits for him
create or replace function public.finance_request(p_order uuid, p_amount numeric, p_note text default null, p_kind text default 'PETROL')
returns public.tech_finance
language plpgsql security definer set search_path = public as $$
declare o orders; r tech_finance; v_admin boolean := is_super_admin();
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter the amount'; end if;
  if upper(coalesce(p_kind, 'PETROL')) not in ('PETROL','ADVANCE') then raise exception 'Wrong type'; end if;
  select * into o from orders where id = p_order and not is_deleted;
  if o.id is null then raise exception 'Order not found'; end if;
  if o.technician_id is null then raise exception 'Assign a technician to this order first'; end if;
  insert into tech_finance(technician_id, kind, amount, entry_date, note, created_by, order_id, status, decided_by, decided_at)
  values (o.technician_id, upper(coalesce(p_kind, 'PETROL')), round(p_amount, 2), today_ist(),
          nullif(trim(coalesce(p_note, '')), ''), auth.uid(), o.id,
          case when v_admin then 'APPROVED' else 'PENDING' end,
          case when v_admin then auth.uid() end, case when v_admin then now() end)
  returning * into r;
  return r;
end $$;

create or replace function public.finance_decide(p_ids uuid[], p_approve boolean, p_reason text default null)
returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0; x record;
begin
  if not is_super_admin() then raise exception 'Only the Super Admin can approve' using errcode = '42501'; end if;
  if not p_approve and nullif(trim(coalesce(p_reason, '')), '') is null then raise exception 'Type the reason for rejecting'; end if;
  for x in
    update tech_finance f set status = case when p_approve then 'APPROVED' else 'REJECTED' end,
           decided_by = auth.uid(), decided_at = now(),
           reject_reason = case when p_approve then null else trim(p_reason) end,
           -- approved money counts in the month it is approved (keeps paid months closed)
           entry_date = case when p_approve then today_ist() else f.entry_date end
     where f.id = any(p_ids) and f.status = 'PENDING'
    returning f.*
  loop
    insert into audit_logs(action, entity_type, entity_id, note, actor_id, order_id)
    values (case when p_approve then 'FINANCE_APPROVED' else 'FINANCE_REJECTED' end, 'technician', x.technician_id::text,
            case when x.kind = 'PETROL' then 'Petrol allowance ₹' else 'Salary advance ₹' end || x.amount || ' · '
              || coalesce((select name from technicians where id = x.technician_id), '')
              || coalesce(' · order ' || (select order_id from orders where id = x.order_id), '')
              || case when p_approve then '' else ' · ' || trim(p_reason) end,
            auth.uid(), x.order_id);
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.finance_update_request(p_id uuid, p_amount numeric, p_note text default null)
returns public.tech_finance
language plpgsql security definer set search_path = public as $$
declare o tech_finance; r tech_finance; v_admin boolean := is_super_admin();
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter the amount'; end if;
  select * into o from tech_finance where id = p_id;
  if o.id is null then raise exception 'Request not found'; end if;
  if not v_admin and o.created_by is distinct from auth.uid() then raise exception 'Only the person who asked (or the Super Admin) can change it' using errcode = '42501'; end if;
  if o.status = 'APPROVED' and not v_admin then raise exception 'Already approved — ask the Super Admin to change it'; end if;
  update tech_finance set amount = round(p_amount, 2), note = nullif(trim(coalesce(p_note, '')), ''),
         status = case when v_admin then 'APPROVED' else 'PENDING' end,
         decided_by = case when v_admin then auth.uid() end, decided_at = case when v_admin then now() end,
         reject_reason = null,
         entry_date = case when v_admin and o.status <> 'APPROVED' then today_ist() else entry_date end
   where id = p_id returning * into r;
  insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id, order_id)
  values (case when v_admin then 'FINANCE_EDITED' else 'FINANCE_RESUBMITTED' end, 'technician', r.technician_id::text,
          jsonb_build_object('amount', o.amount, 'status', o.status, 'note', o.note),
          jsonb_build_object('amount', r.amount, 'status', r.status, 'note', r.note),
          'Petrol allowance ₹' || r.amount || ' · ' || coalesce((select name from technicians where id = r.technician_id), '')
            || coalesce(' · order ' || (select order_id from orders where id = r.order_id), '')
            || case when r.status = 'PENDING' then ' (sent again for approval)' else '' end,
          auth.uid(), r.order_id);
  return r;
end $$;

create or replace function public.finance_remove_request(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o tech_finance;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  select * into o from tech_finance where id = p_id;
  if o.id is null then raise exception 'Request not found'; end if;
  if not is_super_admin() then
    if o.created_by is distinct from auth.uid() then raise exception 'Only the person who asked (or the Super Admin) can remove it' using errcode = '42501'; end if;
    if o.status = 'APPROVED' then raise exception 'Already approved — ask the Super Admin to remove it'; end if;
  end if;
  delete from tech_finance where id = p_id;   -- the delete is written to the Activity Log by tech_finance_audit
end $$;

-- an Admin adding petrol / advance on Technicians → ₹ also waits for the Super Admin
create or replace function public.tech_finance_needs_approval() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and not is_super_admin() then
    new.status := 'PENDING'; new.decided_by := null; new.decided_at := null;
  end if;
  return new;
end $$;
drop trigger if exists tech_finance_needs_approval on public.tech_finance;
create trigger tech_finance_needs_approval before insert on public.tech_finance
  for each row execute function public.tech_finance_needs_approval();

-- 5. Small fix: editing an existing order never trips the duplicate ORDER ID check
create or replace function public.orders_block_duplicate_id() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_where text;
begin
  new.order_id := trim(new.order_id);
  -- the order upload checks duplicates itself (and updates on a Google Sheet re-read)
  if coalesce(current_setting('app.bulk_import', true), '') = 'on' then return new; end if;
  -- editing an order without changing its ORDER ID is always allowed (even for old look-alike IDs)
  if tg_op = 'UPDATE' and order_id_key(new.order_id) = order_id_key(old.order_id) then return new; end if;
  select case when is_deleted then 'deleted orders' when job_type = 'REPAIR' then 'Repairs' else 'Installation Orders' end
    into v_where from orders where order_id_key(order_id) = order_id_key(new.order_id) and id <> new.id limit 1;
  if found then
    raise exception 'Order ID % already exists (in %)', new.order_id, v_where using errcode = '23505';
  end if;
  return new;
end $$;

insert into audit_logs(action, entity_type, entity_id, note, actor_id)
select 'USER_ROLE_CHANGED', 'user', id::text, 'Role changed to SUPER_ADMIN', null from profiles where role::text = 'SUPER_ADMIN';

notify pgrst, 'reload schema';
