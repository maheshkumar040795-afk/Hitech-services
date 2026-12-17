-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — Supabase database
--  Run this whole file ONCE in: Supabase Dashboard → SQL Editor → New query → Run
--  Safe to re-run: it uses IF NOT EXISTS / CREATE OR REPLACE everywhere.
--
--  Roles
--    ADMIN       office admin — everything, incl. users, reports, audit log
--    STAFF       office staff — orders, upload, assign, technicians, billing
--    TECHNICIAN  field technician — sees ONLY own jobs, updates status/amount/notes
-- ════════════════════════════════════════════════════════════════════════════

create extension if not exists pgcrypto;

-- ─── Types ──────────────────────────────────────────────────────────────────
do $$ begin create type public.user_role    as enum ('ADMIN','STAFF','TECHNICIAN'); exception when duplicate_object then null; end $$;
do $$ begin create type public.order_status as enum ('PENDING','COMPLETED','REJECTED');  exception when duplicate_object then null; end $$;
do $$ begin create type public.upload_status as enum ('SUCCESS','FAILED','PARTIAL');      exception when duplicate_object then null; end $$;

-- ─── Tables ─────────────────────────────────────────────────────────────────

-- One row per login (office user or technician). id = auth.users.id
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  name        text not null,
  login       text not null unique,          -- email for office users, 10-digit mobile for technicians
  role        public.user_role not null default 'STAFF',
  is_active   boolean not null default true,
  created_by  uuid references public.profiles(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.technicians (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  mobile      text unique check (mobile is null or mobile ~ '^[6-9][0-9]{9}$'),
  aadhar      text,
  state       text not null default 'Tamil Nadu',
  district    text,
  city        text,
  pincode     text,
  is_active   boolean not null default true,
  user_id     uuid unique references public.profiles(id) on delete set null,   -- set when app login is enabled
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create unique index if not exists technicians_name_ci on public.technicians (lower(name));

create table if not exists public.orders (
  id             uuid primary key default gen_random_uuid(),
  order_id       text not null unique,                  -- Amazon order id
  order_date     date not null default ((now() at time zone 'Asia/Kolkata')::date),
  customer_name  text not null,
  phone_no       text,
  service        text,
  brand          text,
  location       text,
  address        text,
  pin_code       text,
  status         public.order_status not null default 'PENDING',
  comments       text,                                  -- latest comment (full history in comment_logs)
  cod_amount     numeric(12,2) not null default 0 check (cod_amount >= 0),
  technician_id  uuid references public.technicians(id) on delete set null,
  assigned_by    uuid references public.profiles(id) on delete set null,
  assigned_at    timestamptz,
  modified_by    uuid references public.profiles(id) on delete set null,
  modified_at    timestamptz,
  closed_at      timestamptz,                           -- when COMPLETED / REJECTED
  is_deleted     boolean not null default false,        -- soft delete
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists orders_status_idx     on public.orders (status) where not is_deleted;
create index if not exists orders_date_idx       on public.orders (order_date desc);
create index if not exists orders_tech_idx       on public.orders (technician_id, status);
create index if not exists orders_pin_idx        on public.orders (pin_code);

create table if not exists public.comment_logs (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references public.orders(id) on delete cascade,
  user_id     uuid references public.profiles(id) on delete set null,
  comment     text not null check (length(trim(comment)) > 0),
  created_at  timestamptz not null default now()
);
create index if not exists comment_logs_order_idx on public.comment_logs (order_id, created_at desc);

create table if not exists public.upload_logs (
  id                 uuid primary key default gen_random_uuid(),
  filename           text not null,
  upload_type        text not null default 'excel',
  status             public.upload_status not null,
  records_processed  int not null default 0,
  records_created    int not null default 0,
  records_updated    int not null default 0,
  records_failed     int not null default 0,
  error_message      text,
  uploaded_by        uuid references public.profiles(id) on delete set null,
  created_at         timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id           uuid primary key default gen_random_uuid(),
  action       text not null,
  entity_type  text not null,
  entity_id    text not null,
  old_value    jsonb,
  new_value    jsonb,
  note         text,
  actor_id     uuid references public.profiles(id) on delete set null,
  order_id     uuid references public.orders(id) on delete set null,
  created_at   timestamptz not null default now()
);
create index if not exists audit_created_idx on public.audit_logs (created_at desc);
create index if not exists audit_order_idx   on public.audit_logs (order_id);

create sequence if not exists public.bill_number_seq;
create table if not exists public.bills (
  id             uuid primary key default gen_random_uuid(),
  bill_number    text not null unique,
  bill_date      date not null default ((now() at time zone 'Asia/Kolkata')::date),
  customer_name  text not null,
  address        text,
  items          jsonb not null default '[]'::jsonb,
  total_amount   numeric(12,2) not null default 0,
  order_id       uuid references public.orders(id) on delete set null,
  created_by     uuid references public.profiles(id) on delete set null,
  created_at     timestamptz not null default now()
);

-- Single-row company settings (used on printed bills)
create table if not exists public.app_settings (
  id               int primary key default 1 check (id = 1),
  company_name     text not null default 'HITECH SERVICES',
  company_address  text not null default 'Chennai, Tamil Nadu',
  company_phone    text,
  company_gstin    text,
  updated_at       timestamptz not null default now()
);
insert into public.app_settings (id) values (1) on conflict do nothing;

-- ─── Helper functions (used by security rules) ──────────────────────────────
create or replace function public.today_ist() returns date
language sql stable as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

create or replace function public.app_role() returns public.user_role
language sql stable security definer set search_path = public as $$
  select role from profiles where id = auth.uid() and is_active
$$;

create or replace function public.is_office() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('ADMIN','STAFF') from profiles where id = auth.uid() and is_active), false)
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role = 'ADMIN' from profiles where id = auth.uid() and is_active), false)
$$;

create or replace function public.my_technician_id() returns uuid
language sql stable security definer set search_path = public as $$
  select t.id from technicians t join profiles p on p.id = t.user_id
  where t.user_id = auth.uid() and p.is_active and p.role = 'TECHNICIAN' and t.is_active
$$;

create or replace function public.next_bill_number() returns text
language plpgsql as $$
declare n bigint := nextval('public.bill_number_seq');
begin
  return case when n < 1000 then lpad(n::text, 3, '0') else n::text end;
end $$;
alter table public.bills alter column bill_number set default public.next_bill_number();

-- ─── Triggers ───────────────────────────────────────────────────────────────
create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

drop trigger if exists profiles_touch on public.profiles;
create trigger profiles_touch before update on public.profiles for each row execute function public.touch_updated_at();
drop trigger if exists technicians_touch on public.technicians;
create trigger technicians_touch before update on public.technicians for each row execute function public.touch_updated_at();

-- Keeps who/when columns correct no matter who updates the order
create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status <> 'PENDING' then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status = 'PENDING' then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

drop trigger if exists orders_before_write on public.orders;
create trigger orders_before_write before insert or update on public.orders
for each row execute function public.orders_before_write();

-- Automatic audit trail (cannot be skipped by the app)
create or replace function public.orders_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare v_old_t text; v_new_t text;
begin
  if coalesce(current_setting('app.bulk_import', true), '') = 'on' then return null; end if;

  if tg_op = 'INSERT' then
    insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id, order_id)
    values ('ORDER_CREATED', 'order', new.id::text, jsonb_build_object('status', new.status),
            'Order ' || new.order_id || ' created', auth.uid(), new.id);
    return null;
  end if;

  if new.status is distinct from old.status then
    insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id, order_id)
    values ('STATUS_CHANGED', 'order', new.id::text,
            jsonb_build_object('status', old.status), jsonb_build_object('status', new.status),
            'Status: ' || old.status || ' → ' || new.status, auth.uid(), new.id);
  end if;

  if new.technician_id is distinct from old.technician_id then
    select name into v_old_t from technicians where id = old.technician_id;
    select name into v_new_t from technicians where id = new.technician_id;
    insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id, order_id)
    values (case when new.technician_id is null then 'TECH_UNASSIGNED' else 'TECH_ASSIGNED' end,
            'order', new.id::text,
            jsonb_build_object('technician', v_old_t), jsonb_build_object('technician', v_new_t),
            case when new.technician_id is null then 'Unassigned from ' || coalesce(v_old_t, '—')
                 else 'Assigned to ' || coalesce(v_new_t, '—') || coalesce(' (was ' || v_old_t || ')', '') end,
            auth.uid(), new.id);
  end if;

  if new.cod_amount is distinct from old.cod_amount then
    insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id, order_id)
    values ('AMOUNT_UPDATED', 'order', new.id::text,
            jsonb_build_object('amount', old.cod_amount), jsonb_build_object('amount', new.cod_amount),
            'Amount: ₹' || old.cod_amount || ' → ₹' || new.cod_amount, auth.uid(), new.id);
  end if;

  if new.is_deleted and not old.is_deleted then
    insert into audit_logs(action, entity_type, entity_id, note, actor_id, order_id)
    values ('ORDER_DELETED', 'order', new.id::text, 'Order ' || new.order_id || ' deleted', auth.uid(), new.id);
  elsif old.is_deleted and not new.is_deleted then
    insert into audit_logs(action, entity_type, entity_id, note, actor_id, order_id)
    values ('ORDER_RESTORED', 'order', new.id::text, 'Order ' || new.order_id || ' restored', auth.uid(), new.id);
  end if;
  return null;
end $$;

drop trigger if exists orders_audit on public.orders;
create trigger orders_audit after insert or update on public.orders
for each row execute function public.orders_audit();

-- New comment → becomes the order's "latest comment"
create or replace function public.comment_to_order() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update orders set comments = new.comment where id = new.order_id;
  return null;
end $$;
drop trigger if exists comment_to_order on public.comment_logs;
create trigger comment_to_order after insert on public.comment_logs
for each row execute function public.comment_to_order();

-- Technician changes → audit
create or replace function public.technicians_audit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values (case when tg_op = 'INSERT' then 'TECHNICIAN_CREATED' else 'TECHNICIAN_UPDATED' end,
          'technician', new.id::text,
          jsonb_build_object('name', new.name, 'mobile', new.mobile, 'city', new.city, 'active', new.is_active),
          'Technician ' || new.name || case when tg_op = 'INSERT' then ' added' else ' updated' end,
          auth.uid());
  return null;
end $$;
drop trigger if exists technicians_audit on public.technicians;
create trigger technicians_audit after insert or update of name, mobile, city, district, pincode, is_active
on public.technicians for each row
when (coalesce(current_setting('app.bulk_import', true), '') <> 'on')
execute function public.technicians_audit();

-- ─── Row Level Security ─────────────────────────────────────────────────────
alter table public.profiles     enable row level security;
alter table public.technicians  enable row level security;
alter table public.orders       enable row level security;
alter table public.comment_logs enable row level security;
alter table public.upload_logs  enable row level security;
alter table public.audit_logs   enable row level security;
alter table public.bills        enable row level security;
alter table public.app_settings enable row level security;

-- profiles: you see yourself; office sees everyone. Writes only via the admin-users Edge Function.
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or (select public.is_office()));

-- technicians: office full access; a technician sees only their own row
drop policy if exists technicians_select on public.technicians;
create policy technicians_select on public.technicians for select to authenticated
  using ((select public.is_office()) or user_id = auth.uid());
drop policy if exists technicians_insert on public.technicians;
create policy technicians_insert on public.technicians for insert to authenticated
  with check ((select public.is_office()) and user_id is null);
drop policy if exists technicians_update on public.technicians;
create policy technicians_update on public.technicians for update to authenticated
  using ((select public.is_office())) with check ((select public.is_office()));

-- orders: office full access; technician READ-ONLY on own jobs (updates go through tech_update_job)
drop policy if exists orders_select on public.orders;
create policy orders_select on public.orders for select to authenticated
  using ((select public.is_office())
         or (technician_id = (select public.my_technician_id()) and not is_deleted));
drop policy if exists orders_insert on public.orders;
create policy orders_insert on public.orders for insert to authenticated
  with check ((select public.is_office()));
drop policy if exists orders_update on public.orders;
create policy orders_update on public.orders for update to authenticated
  using ((select public.is_office())) with check ((select public.is_office()));
drop policy if exists orders_delete on public.orders;
create policy orders_delete on public.orders for delete to authenticated
  using ((select public.is_admin()));

-- comments: office on any order; technician on own jobs only
drop policy if exists comments_select on public.comment_logs;
create policy comments_select on public.comment_logs for select to authenticated
  using ((select public.is_office())
         or exists (select 1 from public.orders o where o.id = comment_logs.order_id
                    and o.technician_id = (select public.my_technician_id()) and not o.is_deleted));
drop policy if exists comments_insert on public.comment_logs;
create policy comments_insert on public.comment_logs for insert to authenticated
  with check (user_id = auth.uid() and (
    (select public.is_office())
    or exists (select 1 from public.orders o where o.id = comment_logs.order_id
               and o.technician_id = (select public.my_technician_id()) and not o.is_deleted)));

drop policy if exists uploads_select on public.upload_logs;
create policy uploads_select on public.upload_logs for select to authenticated
  using ((select public.is_office()));

-- audit: admin sees all; office staff see order history only. Rows are written by triggers.
drop policy if exists audit_select on public.audit_logs;
create policy audit_select on public.audit_logs for select to authenticated
  using ((select public.is_admin()) or ((select public.is_office()) and order_id is not null));

drop policy if exists bills_select on public.bills;
create policy bills_select on public.bills for select to authenticated using ((select public.is_office()));
drop policy if exists bills_insert on public.bills;
create policy bills_insert on public.bills for insert to authenticated
  with check ((select public.is_office()) and created_by = auth.uid());

drop policy if exists settings_select on public.app_settings;
create policy settings_select on public.app_settings for select to authenticated using (true);
drop policy if exists settings_update on public.app_settings;
create policy settings_update on public.app_settings for update to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));

-- ─── App functions (called from the web / mobile app) ───────────────────────

-- Excel / CSV import. Rows are parsed in the browser and sent as JSON.
-- Rules on re-upload of an existing ORDER ID:
--   • customer / address details are refreshed
--   • STATUS and TECHNICIAN from Excel are applied ONLY while the order is still PENDING
--     (so a re-uploaded sheet never undoes work a technician already completed)
--   • amount collected is never touched by Excel
create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      v_status := case when v_status_raw in ('PENDING','COMPLETED','REJECTED') then v_status_raw::order_status end;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      v_exists := exists (select 1 from orders where order_id = v_order_id);

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now())
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        comments      = coalesce(excluded.comments, orders.comments),
        status        = case when orders.status = 'PENDING' then coalesce(v_status, orders.status) else orders.status end,
        technician_id = case when orders.status = 'PENDING' then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;

-- Technician updates own job from the mobile app.
--   COMPLETED → amount collected required (0 allowed)
--   REJECTED  → reason required
--   PENDING   → re-open (same day only)
-- A closed job can be changed by the technician only on the day it was closed (IST).
create or replace function public.tech_update_job(p_order uuid, p_status public.order_status,
                                                  p_amount numeric default null, p_note text default null)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;

  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status <> 'PENDING' and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;

  if p_status = 'COMPLETED' and (p_amount is null or p_amount < 0) then
    raise exception 'Enter the amount collected (enter 0 if nothing was collected)';
  end if;
  if p_status = 'REJECTED' and v_note is null then
    raise exception 'Please select or type a reason';
  end if;

  update orders set
    status     = p_status,
    cod_amount = case when p_status = 'COMPLETED' then round(p_amount, 2)
                      when p_status = 'REJECTED'  then 0
                      else cod_amount end
  where id = p_order
  returning * into v_o;

  if v_note is not null then
    insert into comment_logs(order_id, user_id, comment)
    values (p_order, auth.uid(), case when p_status = 'REJECTED' then 'Not completed: ' || v_note else v_note end);
    select * into v_o from orders where id = p_order;
  end if;
  return v_o;
end $$;

-- Dashboard KPIs for a date range (+ % change vs the previous range of equal length)
create or replace function public.dashboard_summary(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; prev record; v_len int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_len := greatest((p_to - p_from) + 1, 1);

  select count(*)                                                   as total,
         count(*) filter (where status = 'COMPLETED')               as completed,
         count(*) filter (where status = 'PENDING')                 as pending,
         count(*) filter (where status = 'REJECTED')                as rejected,
         count(*) filter (where status = 'PENDING' and technician_id is null) as unassigned,
         coalesce(sum(cod_amount) filter (where status = 'COMPLETED'), 0)   as amount,
         round((avg(extract(epoch from (closed_at - assigned_at)) / 3600)
                filter (where status = 'COMPLETED' and assigned_at is not null and closed_at > assigned_at))::numeric, 1) as avg_hours
    into r
    from orders where not is_deleted and order_date between p_from and p_to;

  select count(*) as total, count(*) filter (where status = 'COMPLETED') as completed
    into prev
    from orders where not is_deleted and order_date between p_from - v_len and p_from - 1;

  return jsonb_build_object(
    'total', r.total, 'completed', r.completed, 'pending', r.pending, 'rejected', r.rejected,
    'unassigned', r.unassigned, 'amount', r.amount, 'avg_hours', r.avg_hours,
    'completion_rate', case when r.total > 0 then round(r.completed * 100.0 / r.total) else 0 end,
    'deltas', jsonb_build_object(
      'total',     case when prev.total > 0     then round((r.total - prev.total) * 100.0 / prev.total) end,
      'completed', case when prev.completed > 0 then round((r.completed - prev.completed) * 100.0 / prev.completed) end));
end $$;

create or replace function public.dashboard_trend(p_days int default 7)
returns table(day date, total bigint, completed bigint, pending bigint, rejected bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select d::date,
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status = 'PENDING'),
           count(o.id) filter (where o.status = 'REJECTED')
      from generate_series(today_ist() - (least(greatest(p_days, 1), 90) - 1), today_ist(), interval '1 day') d
      left join orders o on o.order_date = d::date and not o.is_deleted
     group by d order by d;
end $$;

create or replace function public.dashboard_breakdown(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return jsonb_build_object(
    'by_location', coalesce((select jsonb_agg(x) from (
        select initcap(lower(trim(coalesce(location, '—')))) as name, count(*) as count
          from orders where not is_deleted and order_date between p_from and p_to
         group by 1 order by 2 desc limit 10) x), '[]'::jsonb),
    'by_service', coalesce((select jsonb_agg(x) from (
        select coalesce(nullif(trim(service), ''), '—') as name, count(*) as count
          from orders where not is_deleted and order_date between p_from and p_to
         group by 1 order by 2 desc limit 8) x), '[]'::jsonb));
end $$;

-- Per-technician counts for a date range (null = all time) + today's numbers
create or replace function public.technician_stats(p_from date default null, p_to date default null)
returns table(technician_id uuid, total bigint, completed bigint, pending bigint, rejected bigint,
              amount numeric, done_today bigint, amount_today numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select t.id,
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status = 'PENDING'),
           count(o.id) filter (where o.status = 'REJECTED'),
           coalesce(sum(o.cod_amount) filter (where o.status = 'COMPLETED'), 0),
           count(o.id) filter (where o.status = 'COMPLETED' and (o.closed_at at time zone 'Asia/Kolkata')::date = today_ist()),
           coalesce(sum(o.cod_amount) filter (where o.status = 'COMPLETED' and (o.closed_at at time zone 'Asia/Kolkata')::date = today_ist()), 0)
      from technicians t
      left join orders o on o.technician_id = t.id and not o.is_deleted
                        and (p_from is null or o.order_date >= p_from)
                        and (p_to   is null or o.order_date <= p_to)
     group by t.id;
end $$;

create or replace function public.technician_monthly(p_tech uuid)
returns table(label text, total bigint, completed bigint, pending bigint, rejected bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select to_char(m, 'Mon YY'),
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status = 'PENDING'),
           count(o.id) filter (where o.status = 'REJECTED')
      from generate_series(date_trunc('month', today_ist()) - interval '5 months', date_trunc('month', today_ist()), interval '1 month') m
      left join orders o on o.technician_id = p_tech and not o.is_deleted
                        and o.order_date >= m::date and o.order_date < (m + interval '1 month')::date
     group by m order by m;
end $$;

create or replace function public.audit_stats()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return jsonb_build_object(
    'total_7d', (select count(*) from audit_logs where created_at >= now() - interval '7 days'),
    'by_action', coalesce((select jsonb_agg(x) from (
        select action, count(*) as count from audit_logs where created_at >= now() - interval '7 days'
         group by action order by 2 desc limit 6) x), '[]'::jsonb),
    'top_actors', coalesce((select jsonb_agg(x) from (
        select coalesce(p.name, 'System') as name, count(*) as count
          from audit_logs a left join profiles p on p.id = a.actor_id
         where a.created_at >= now() - interval '7 days'
         group by 1 order by 2 desc limit 5) x), '[]'::jsonb));
end $$;

-- ─── Permissions ────────────────────────────────────────────────────────────
-- Not logged in = no access at all.
revoke all on all tables in schema public from anon;
revoke execute on all functions in schema public from anon, public;
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
-- service_role = the admin-users Edge Function (server-side only, never in the browser)
grant usage on schema public to service_role;
grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;

-- ─── Realtime (live updates on dashboard + technician phones) ───────────────
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin alter publication supabase_realtime add table public.orders;       exception when duplicate_object then null; end;
    begin alter publication supabase_realtime add table public.comment_logs; exception when duplicate_object then null; end;
  end if;
end $$;


-- ════ Added Oct 2026: Technician ID + keep-alive (same as update-2026-10-technician-id.sql) ════
-- 1. Column
alter table public.technicians add column if not exists tech_code text;

-- 2. Next free HT number (ignores any custom IDs that are not HT + digits)
create or replace function public.next_tech_code() returns text
language plpgsql security definer set search_path = public as $$
declare v_n int; v_code text;
begin
  perform pg_advisory_xact_lock(hashtext('technicians.tech_code'));
  select coalesce(max(substring(tech_code from '^HT(\d+)$')::int), 0) + 1 into v_n
    from technicians where tech_code ~ '^HT\d+$';
  loop
    v_code := 'HT' || lpad(v_n::text, 3, '0');
    exit when not exists (select 1 from technicians where upper(tech_code) = v_code);
    v_n := v_n + 1;
  end loop;
  return v_code;
end $$;

-- 3. Clean typed IDs and fill blanks automatically (works for the form, Excel import and order upload)
create or replace function public.technicians_set_code() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.tech_code := nullif(upper(regexp_replace(coalesce(new.tech_code, ''), '\s+', '', 'g')), '');
  if new.tech_code is null then
    if tg_op = 'UPDATE' and old.tech_code is not null then
      new.tech_code := old.tech_code;            -- clearing the box keeps the old ID
    else
      new.tech_code := public.next_tech_code();
    end if;
  end if;
  return new;
end $$;
drop trigger if exists technicians_set_code on public.technicians;
create trigger technicians_set_code before insert or update of tech_code on public.technicians
for each row execute function public.technicians_set_code();

-- 4. Number existing technicians (oldest first)
do $$
declare r record;
begin
  for r in select id from public.technicians where tech_code is null or trim(tech_code) = '' order by created_at, name loop
    update public.technicians set tech_code = public.next_tech_code() where id = r.id;
  end loop;
end $$;

-- 5. Required + unique (case-insensitive) + simple format: letters, digits, - or /
alter table public.technicians alter column tech_code set not null;
create unique index if not exists technicians_code_uq on public.technicians (upper(tech_code));
do $$ begin
  alter table public.technicians add constraint technicians_code_check check (tech_code ~ '^[A-Z0-9/-]{1,20}$');
exception when duplicate_object then null; end $$;

-- 6. Audit log shows the ID too
create or replace function public.technicians_audit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values (case when tg_op = 'INSERT' then 'TECHNICIAN_CREATED' else 'TECHNICIAN_UPDATED' end,
          'technician', new.id::text,
          jsonb_build_object('id', new.tech_code, 'name', new.name, 'mobile', new.mobile, 'city', new.city, 'active', new.is_active),
          'Technician ' || new.name || ' (' || new.tech_code || ')' || case when tg_op = 'INSERT' then ' added' else ' updated' end,
          auth.uid());
  return null;
end $$;
drop trigger if exists technicians_audit on public.technicians;
create trigger technicians_audit after insert or update of tech_code, name, mobile, city, district, pincode, is_active
on public.technicians for each row
when (coalesce(current_setting('app.bulk_import', true), '') <> 'on')
execute function public.technicians_audit();

-- 7. Keep-alive ping for the GitHub job (read-only, returns 1)
create or replace function public.keep_alive() returns int language sql stable as $$ select 1 $$;
revoke execute on function public.keep_alive() from public;
grant execute on function public.keep_alive() to anon, authenticated;

-- next_tech_code is only for the trigger
revoke execute on function public.next_tech_code() from public, anon, authenticated;

notify pgrst, 'reload schema';


-- ════ Added Oct 2026: technician Forgot PIN (same as update-2026-10-forgot-pin.sql) ════
create table if not exists public.pin_reset_requests (
  id             uuid primary key default gen_random_uuid(),
  technician_id  uuid not null references public.technicians(id) on delete cascade,
  mobile         text not null,
  status         text not null default 'OPEN' check (status in ('OPEN','DONE','CANCELLED')),
  created_at     timestamptz not null default now(),
  resolved_at    timestamptz,
  resolved_by    uuid references public.profiles(id) on delete set null
);
create unique index if not exists pin_reset_one_open on public.pin_reset_requests (technician_id) where status = 'OPEN';
create index if not exists pin_reset_created_idx on public.pin_reset_requests (created_at desc);

alter table public.pin_reset_requests enable row level security;
drop policy if exists pin_reset_select on public.pin_reset_requests;
create policy pin_reset_select on public.pin_reset_requests for select to authenticated using ((select public.is_office()));
drop policy if exists pin_reset_update on public.pin_reset_requests;
create policy pin_reset_update on public.pin_reset_requests for update to authenticated
  using ((select public.is_office())) with check ((select public.is_office()));
grant select, update on public.pin_reset_requests to authenticated;
grant all on public.pin_reset_requests to service_role;

-- Called from the login screen (not logged in). Never reveals whether a mobile is registered.
create or replace function public.request_pin_reset(p_mobile text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_mobile text := right(regexp_replace(coalesce(p_mobile, ''), '\D', '', 'g'), 10);
  v_tech   technicians%rowtype;
  v_phone  text;
  v_recent boolean;
begin
  if v_mobile !~ '^[6-9][0-9]{9}$' then
    raise exception 'Enter your 10-digit mobile number';
  end if;
  select company_phone into v_phone from app_settings where id = 1;

  select * into v_tech from technicians where mobile = v_mobile and is_active;
  if found then
    -- at most one new request every 2 minutes per technician
    select exists (select 1 from pin_reset_requests where technician_id = v_tech.id and created_at > now() - interval '2 minutes')
      into v_recent;
    if not v_recent then
      insert into pin_reset_requests (technician_id, mobile)
      values (v_tech.id, v_mobile)
      on conflict (technician_id) where status = 'OPEN' do update set created_at = now(), mobile = excluded.mobile;
      insert into audit_logs (action, entity_type, entity_id, note)
      values ('PIN_RESET_REQUESTED', 'technician', v_tech.id::text,
              'Forgot PIN: ' || v_tech.name || coalesce(' (' || v_tech.tech_code || ')', '') || ' asked for a new PIN');
    end if;
  end if;

  return jsonb_build_object('ok', true, 'office_phone', v_phone);
end $$;
revoke execute on function public.request_pin_reset(text) from public;
grant execute on function public.request_pin_reset(text) to anon, authenticated;

-- Live badge in the office app
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin alter publication supabase_realtime add table public.pin_reset_requests; exception when duplicate_object then null; end;
  end if;
end $$;

notify pgrst, 'reload schema';


-- ════ Added Oct 2026: Reschedule, Google Maps link, Cash/Online (same as update-2026-10-orders-reschedule-payment.sql) ════

-- 1. New status "Rescheduled" (still open work: shows in the technician's Pending list)
alter type public.order_status add value if not exists 'RESCHEDULED';

-- 2. New order fields
alter table public.orders add column if not exists location_url     text;   -- Google Maps link
alter table public.orders add column if not exists rescheduled_date date;   -- new visit date when status = Rescheduled
alter table public.orders add column if not exists payment_mode     text;   -- CASH / ONLINE (how the amount was collected)
do $$ begin
  alter table public.orders add constraint orders_payment_mode_check check (payment_mode is null or payment_mode in ('CASH','ONLINE'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.orders add constraint orders_location_url_check check (location_url is null or location_url ~* '^https?://');
exception when duplicate_object then null; end $$;
create index if not exists orders_resched_idx on public.orders (rescheduled_date) where rescheduled_date is not null;

-- 3. closed_at = completed / not-done date & time (stays empty while Pending or Rescheduled)
create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

-- 4. Reschedule shows in the order history
create or replace function public.orders_reschedule_log() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and (old.status is distinct from new.status or old.rescheduled_date is distinct from new.rescheduled_date) then
    insert into comment_logs(order_id, user_id, comment)
    values (new.id, auth.uid(), 'Rescheduled to ' || to_char(new.rescheduled_date, 'DD Mon YYYY'));
  end if;
  return null;
end $$;
drop trigger if exists orders_reschedule_log on public.orders;
create trigger orders_reschedule_log after update of status, rescheduled_date on public.orders
for each row execute function public.orders_reschedule_log();

-- 5. Technician app: Completed now asks Cash or Online
drop function if exists public.tech_update_job(uuid, public.order_status, numeric, text);
create or replace function public.tech_update_job(p_order uuid, p_status public.order_status,
                                                  p_amount numeric default null, p_note text default null,
                                                  p_payment_mode text default null)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
  v_mode text := nullif(upper(trim(coalesce(p_payment_mode, ''))), '');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;

  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status::text not in ('PENDING','RESCHEDULED') and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;
  if p_status::text = 'RESCHEDULED' then raise exception 'Only the office can reschedule a job'; end if;

  if p_status::text = 'COMPLETED' and (p_amount is null or p_amount < 0) then
    raise exception 'Enter the amount collected (enter 0 if nothing was collected)';
  end if;
  if p_status::text = 'COMPLETED' and p_amount > 0 and coalesce(v_mode, '') not in ('CASH','ONLINE') then
    raise exception 'Select Cash or Online';
  end if;
  if p_status::text = 'REJECTED' and v_note is null then
    raise exception 'Please select or type a reason';
  end if;

  update orders set
    -- re-opening a rescheduled job keeps it Rescheduled (with its date)
    status       = case when p_status::text = 'PENDING' and v_o.rescheduled_date is not null then 'RESCHEDULED'::text::order_status else p_status end,
    cod_amount   = case when p_status::text = 'COMPLETED' then round(p_amount, 2)
                        when p_status::text = 'REJECTED'  then 0
                        else cod_amount end,
    payment_mode = case when p_status::text = 'COMPLETED' and p_amount > 0 then v_mode end
  where id = p_order
  returning * into v_o;

  if v_note is not null then
    insert into comment_logs(order_id, user_id, comment)
    values (p_order, auth.uid(), case when p_status::text = 'REJECTED' then 'Not completed: ' || v_note else v_note end);
    select * into v_o from orders where id = p_order;
  end if;
  return v_o;
end $$;
revoke execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text) from public, anon;
grant execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text) to authenticated;

-- 6. Counts: Rescheduled counts as open work (Pending); Cash / Online totals on the dashboard
create or replace function public.dashboard_summary(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; prev record; v_len int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  v_len := greatest((p_to - p_from) + 1, 1);

  select count(*)                                                   as total,
         count(*) filter (where status = 'COMPLETED')               as completed,
         count(*) filter (where status::text in ('PENDING','RESCHEDULED'))                 as pending,
         count(*) filter (where status = 'REJECTED')                as rejected,
         count(*) filter (where status::text in ('PENDING','RESCHEDULED') and technician_id is null) as unassigned,
         coalesce(sum(cod_amount) filter (where status = 'COMPLETED'), 0)   as amount,
         coalesce(sum(cod_amount) filter (where status = 'COMPLETED' and payment_mode = 'CASH'), 0)   as amount_cash,
         coalesce(sum(cod_amount) filter (where status = 'COMPLETED' and payment_mode = 'ONLINE'), 0) as amount_online,
         count(*) filter (where status::text = 'RESCHEDULED')       as rescheduled,
         round((avg(extract(epoch from (closed_at - assigned_at)) / 3600)
                filter (where status = 'COMPLETED' and assigned_at is not null and closed_at > assigned_at))::numeric, 1) as avg_hours
    into r
    from orders where not is_deleted and order_date between p_from and p_to;

  select count(*) as total, count(*) filter (where status = 'COMPLETED') as completed
    into prev
    from orders where not is_deleted and order_date between p_from - v_len and p_from - 1;

  return jsonb_build_object(
    'total', r.total, 'completed', r.completed, 'pending', r.pending, 'rejected', r.rejected,
    'unassigned', r.unassigned, 'amount', r.amount, 'amount_cash', r.amount_cash, 'amount_online', r.amount_online, 'rescheduled', r.rescheduled, 'avg_hours', r.avg_hours,
    'completion_rate', case when r.total > 0 then round(r.completed * 100.0 / r.total) else 0 end,
    'deltas', jsonb_build_object(
      'total',     case when prev.total > 0     then round((r.total - prev.total) * 100.0 / prev.total) end,
      'completed', case when prev.completed > 0 then round((r.completed - prev.completed) * 100.0 / prev.completed) end));
end $$;

create or replace function public.dashboard_trend(p_days int default 7)
returns table(day date, total bigint, completed bigint, pending bigint, rejected bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select d::date,
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status::text in ('PENDING','RESCHEDULED')),
           count(o.id) filter (where o.status = 'REJECTED')
      from generate_series(today_ist() - (least(greatest(p_days, 1), 90) - 1), today_ist(), interval '1 day') d
      left join orders o on o.order_date = d::date and not o.is_deleted
     group by d order by d;
end $$;

create or replace function public.technician_stats(p_from date default null, p_to date default null)
returns table(technician_id uuid, total bigint, completed bigint, pending bigint, rejected bigint,
              amount numeric, done_today bigint, amount_today numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select t.id,
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status::text in ('PENDING','RESCHEDULED')),
           count(o.id) filter (where o.status = 'REJECTED'),
           coalesce(sum(o.cod_amount) filter (where o.status = 'COMPLETED'), 0),
           count(o.id) filter (where o.status = 'COMPLETED' and (o.closed_at at time zone 'Asia/Kolkata')::date = today_ist()),
           coalesce(sum(o.cod_amount) filter (where o.status = 'COMPLETED' and (o.closed_at at time zone 'Asia/Kolkata')::date = today_ist()), 0)
      from technicians t
      left join orders o on o.technician_id = t.id and not o.is_deleted
                        and (p_from is null or o.order_date >= p_from)
                        and (p_to   is null or o.order_date <= p_to)
     group by t.id;
end $$;

create or replace function public.technician_monthly(p_tech uuid)
returns table(label text, total bigint, completed bigint, pending bigint, rejected bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return query
    select to_char(m, 'Mon YY'),
           count(o.id),
           count(o.id) filter (where o.status = 'COMPLETED'),
           count(o.id) filter (where o.status::text in ('PENDING','RESCHEDULED')),
           count(o.id) filter (where o.status = 'REJECTED')
      from generate_series(date_trunc('month', today_ist()) - interval '5 months', date_trunc('month', today_ist()), interval '1 month') m
      left join orders o on o.technician_id = p_tech and not o.is_deleted
                        and o.order_date >= m::date and o.order_date < (m + interval '1 month')::date
     group by m order by m;
end $$;

-- 7. Excel upload: optional "LOCATION URL" column; rescheduled orders treated like pending
create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      v_status := case when v_status_raw in ('PENDING','COMPLETED','REJECTED') then v_status_raw::order_status end;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      v_exists := exists (select 1 from orders where order_id = v_order_id);

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''))
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        comments      = coalesce(excluded.comments, orders.comments),
        status        = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(v_status, orders.status) else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;

notify pgrst, 'reload schema';


-- ════ Added Oct 2026: crisp audit log (same as update-2026-10-audit-trim.sql) ════
-- exact time of each change (several changes in one save keep their order)
alter table public.audit_logs alter column created_at set default clock_timestamp();
create index if not exists audit_entity_idx on public.audit_logs (entity_type, entity_id, created_at desc);

-- 1. Trim: newest 3 per order / technician / user
create or replace function public.audit_keep_recent() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from audit_logs
   where entity_type = new.entity_type and entity_id = new.entity_id
     and id not in (select id from audit_logs
                     where entity_type = new.entity_type and entity_id = new.entity_id
                     order by created_at desc, id desc limit 3);
  -- Excel uploads are one entry each: keep the last 20
  if new.entity_type = 'upload' then
    delete from audit_logs where entity_type = 'upload'
       and id not in (select id from audit_logs where entity_type = 'upload' order by created_at desc limit 20);
  end if;
  return null;
end $$;
drop trigger if exists audit_keep_recent on public.audit_logs;
create trigger audit_keep_recent after insert on public.audit_logs
for each row execute function public.audit_keep_recent();

create or replace function public.upload_logs_keep_recent() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from upload_logs where id not in (select id from upload_logs order by created_at desc limit 20);
  return null;
end $$;
drop trigger if exists upload_logs_keep_recent on public.upload_logs;
create trigger upload_logs_keep_recent after insert on public.upload_logs
for each statement execute function public.upload_logs_keep_recent();

-- 2. One-time clean-up of existing history (old/new value copies are not needed either)
delete from public.audit_logs a
 using (select id, row_number() over (partition by entity_type, entity_id order by created_at desc, id desc) as rn
          from public.audit_logs) r
 where a.id = r.id and r.rn > 3;
delete from public.audit_logs where entity_type = 'upload'
   and id not in (select id from public.audit_logs where entity_type = 'upload' order by created_at desc limit 20);
delete from public.upload_logs where id not in (select id from public.upload_logs order by created_at desc limit 20);
update public.audit_logs set old_value = null, new_value = null where old_value is not null or new_value is not null;

-- 3. Order-wise view: latest-changed orders first, each with its last 3 changes
create or replace function public.audit_by_order(p_search text default null, p_limit int default 20, p_offset int default 0)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_search, '')), '');
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  return jsonb_build_object(
    'total', (select count(distinct a.order_id) from audit_logs a join orders o on o.id = a.order_id
               where v_q is null or o.order_id ilike '%' || v_q || '%' or o.customer_name ilike '%' || v_q || '%'),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.last_at desc) from (
        select o.id, o.order_id, o.customer_name, o.status, max(a.created_at) as last_at,
               jsonb_agg(jsonb_build_object('action', a.action, 'note', a.note, 'at', a.created_at,
                                            'by', coalesce(p.name, 'System'), 'role', p.role)
                         order by a.created_at desc) as changes
          from audit_logs a
          join orders o on o.id = a.order_id
          left join profiles p on p.id = a.actor_id
         where v_q is null or o.order_id ilike '%' || v_q || '%' or o.customer_name ilike '%' || v_q || '%'
         group by o.id
         order by max(a.created_at) desc
         limit least(greatest(p_limit, 1), 100) offset greatest(p_offset, 0)) x), '[]'::jsonb));
end $$;
revoke execute on function public.audit_by_order(text, int, int) from public, anon;
grant execute on function public.audit_by_order(text, int, int) to authenticated;

drop function if exists public.audit_stats();

notify pgrst, 'reload schema';


-- ════ Added Oct 2026: new-job alerts (same as update-2026-10-job-alerts.sql) ════
-- 1. Lets the database call the Edge Function
create extension if not exists pg_net with schema extensions;

-- 2. One row per phone that turned on alerts
create table if not exists public.push_subscriptions (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references public.profiles(id) on delete cascade,
  technician_id  uuid not null references public.technicians(id) on delete cascade,
  endpoint       text not null unique,
  p256dh         text not null,
  auth           text not null,
  app_url        text,
  user_agent     text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists push_subs_tech_idx on public.push_subscriptions (technician_id);
alter table public.push_subscriptions enable row level security;
drop policy if exists push_subs_own on public.push_subscriptions;
create policy push_subs_own on public.push_subscriptions for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and technician_id = (select public.my_technician_id()));
grant select, insert, update, delete on public.push_subscriptions to authenticated;
grant all on public.push_subscriptions to service_role;

-- 3. When a job is assigned (or re-assigned) → ask the Edge Function to notify the technician
create or replace function public.notify_job_assigned() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if new.technician_id is not null and not new.is_deleted
     and new.status::text in ('PENDING', 'RESCHEDULED')
     and (tg_op = 'INSERT' or new.technician_id is distinct from old.technician_id)
     and exists (select 1 from push_subscriptions where technician_id = new.technician_id) then
    perform net.http_post(
      url     := 'https://eqtdqqhnwfsmoamxvain.supabase.co/functions/v1/notify-assign',
      body    := jsonb_build_object('order_id', new.id),
      headers := '{"Content-Type": "application/json"}'::jsonb);
  end if;
  return null;
exception when others then
  return null;   -- an alert problem must never block assigning a job
end $$;
drop trigger if exists notify_job_assigned on public.orders;
create trigger notify_job_assigned after insert or update of technician_id on public.orders
for each row execute function public.notify_job_assigned();

notify pgrst, 'reload schema';


-- ════ Added Nov 2026: technician status, rate config, payouts (same as update-2026-11-status-rates-payout.sql) ════
-- 1. Technician login / logout / last seen
alter table public.technicians add column if not exists last_seen_at   timestamptz;
alter table public.technicians add column if not exists last_login_at  timestamptz;
alter table public.technicians add column if not exists last_logout_at timestamptz;

create or replace function public.tech_activity(p_event text default 'seen') returns void
language plpgsql security definer set search_path = public as $$
begin
  update technicians set
    last_seen_at   = now(),
    last_login_at  = case when p_event = 'login'  then now() else last_login_at end,
    last_logout_at = case when p_event = 'logout' then now() else last_logout_at end
  where user_id = auth.uid();
end $$;
revoke execute on function public.tech_activity(text) from public, anon;
grant execute on function public.tech_activity(text) to authenticated;

-- 2. Rate config (per service: Within Chennai / Outside Chennai)
create table if not exists public.service_rates (
  id            uuid primary key default gen_random_uuid(),
  service       text not null check (length(trim(service)) > 0),
  rate_chennai  numeric(12,2) check (rate_chennai is null or rate_chennai >= 0),
  rate_outside  numeric(12,2) check (rate_outside is null or rate_outside >= 0),
  updated_by    uuid references public.profiles(id) on delete set null,
  updated_at    timestamptz not null default now(),
  created_at    timestamptz not null default now()
);
create unique index if not exists service_rates_key on public.service_rates (lower(trim(service)));
alter table public.service_rates enable row level security;
drop policy if exists service_rates_select on public.service_rates;
create policy service_rates_select on public.service_rates for select to authenticated using ((select public.is_office()));
drop policy if exists service_rates_write on public.service_rates;
create policy service_rates_write on public.service_rates for all to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
grant select, insert, update, delete on public.service_rates to authenticated;
grant all on public.service_rates to service_role;

-- 3. Order region + rate snapshot; "Paid on Amazon"
alter table public.orders add column if not exists region      text;   -- CHENNAI / OUTSIDE
alter table public.orders add column if not exists payout_rate numeric(12,2);   -- technician's rate for this job (set when completed)
do $$ begin
  alter table public.orders add constraint orders_region_check check (region is null or region in ('CHENNAI','OUTSIDE'));
exception when duplicate_object then null; end $$;
alter table public.orders drop constraint if exists orders_payment_mode_check;
alter table public.orders add constraint orders_payment_mode_check check (payment_mode is null or payment_mode in ('CASH','ONLINE','AMAZON'));

-- Chennai = pin code 600xxx (or no pin code); any other pin code = Outside Chennai
create or replace function public.region_for(p_pin text) returns text
language sql immutable as $$
  select case when coalesce(trim(p_pin), '') = '' or trim(p_pin) like '600%' then 'CHENNAI' else 'OUTSIDE' end
$$;

create or replace function public.rate_for(p_service text, p_region text) returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_region = 'OUTSIDE' then rate_outside else rate_chennai end
    from service_rates where lower(trim(service)) = lower(trim(coalesce(p_service, ''))) limit 1
$$;

create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;
  if new.payment_mode = 'AMAZON' then new.cod_amount := 0; end if;

  -- region: from the pin code unless the office set it
  if new.region is null or (tg_op = 'UPDATE' and new.pin_code is distinct from old.pin_code and new.region is not distinct from old.region) then
    new.region := region_for(new.pin_code);
  end if;
  -- technician rate: taken from Rate config when the job is completed (later rate changes don't alter past payouts)
  if new.status::text = 'COMPLETED' and (new.payout_rate is null
       or (tg_op = 'UPDATE' and (new.service, new.region) is distinct from (old.service, old.region) and new.payout_rate is not distinct from old.payout_rate)) then
    new.payout_rate := coalesce(rate_for(new.service, new.region), new.payout_rate);
  end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

-- Technician app: Cash / Online with an amount, or "Paid on Amazon" (amount 0)
create or replace function public.tech_update_job(p_order uuid, p_status public.order_status,
                                                  p_amount numeric default null, p_note text default null,
                                                  p_payment_mode text default null)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
  v_mode text := nullif(upper(trim(coalesce(p_payment_mode, ''))), '');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;

  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status::text not in ('PENDING','RESCHEDULED') and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;
  if p_status::text = 'RESCHEDULED' then raise exception 'Only the office can reschedule a job'; end if;

  if p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then
    p_amount := 0;
  elsif p_status::text = 'COMPLETED' and (p_amount is null or p_amount < 0) then
    raise exception 'Enter the amount collected (enter 0 if nothing was collected)';
  end if;
  if p_status::text = 'COMPLETED' and p_amount > 0 and coalesce(v_mode, '') not in ('CASH','ONLINE') then
    raise exception 'Select Cash or Online';
  end if;
  if p_status::text = 'REJECTED' and v_note is null then
    raise exception 'Please select or type a reason';
  end if;

  update orders set
    status       = case when p_status::text = 'PENDING' and v_o.rescheduled_date is not null then 'RESCHEDULED'::text::order_status else p_status end,
    cod_amount   = case when p_status::text = 'COMPLETED' then round(p_amount, 2)
                        when p_status::text = 'REJECTED'  then 0
                        else cod_amount end,
    payment_mode = case when p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then 'AMAZON'
                        when p_status::text = 'COMPLETED' and p_amount > 0 then v_mode end,
    payout_rate  = case when p_status::text = 'COMPLETED' then null else payout_rate end   -- re-taken from Rate config
  where id = p_order
  returning * into v_o;

  if v_note is not null then
    insert into comment_logs(order_id, user_id, comment)
    values (p_order, auth.uid(), case when p_status::text = 'REJECTED' then 'Not completed: ' || v_note else v_note end);
    select * into v_o from orders where id = p_order;
  end if;
  return v_o;
end $$;
revoke execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text) from public, anon;
grant execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text) to authenticated;

-- 4. Fill region for existing orders; rate for already-completed ones (once rates are entered,
--    use the "Apply rates to completed jobs" button on the Rate config page)
update public.orders set region = public.region_for(pin_code) where region is null;

create or replace function public.apply_rates_to_completed(p_from date default null, p_to date default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  update orders o set payout_rate = r.rate
    from (select id, rate_for(service, region) as rate from orders) r
   where o.id = r.id and r.rate is not null and o.status::text = 'COMPLETED' and not o.is_deleted
     and (p_from is null or (o.closed_at at time zone 'Asia/Kolkata')::date >= p_from)
     and (p_to   is null or (o.closed_at at time zone 'Asia/Kolkata')::date <= p_to)
     and o.payout_rate is distinct from r.rate;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.apply_rates_to_completed(date, date) from public, anon;
grant execute on function public.apply_rates_to_completed(date, date) to authenticated;

-- 5. Payout setting: does money paid "Online" go to the technician (deduct) or the company?
alter table public.app_settings add column if not exists online_to_technician boolean not null default true;

notify pgrst, 'reload schema';

-- ── Nov 2026: order sheet in Hi-Tech model format (product_type, sheet STATUS) ──
alter table public.orders add column if not exists product_type  text;
alter table public.orders add column if not exists source_status text;   -- STATUS exactly as in the uploaded sheet

create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      v_exists := exists (select 1 from orders where order_id = v_order_id);

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''))
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        comments      = coalesce(excluded.comments, orders.comments),
        status        = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(v_status, orders.status) else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;

notify pgrst, 'reload schema';

-- ── Nov 2026: installed item on completed jobs (rate from Rate Config by installed item) ──
alter table public.orders add column if not exists installed_item text;

-- List of items for the technician app (names only — rates stay hidden from technicians)
create or replace function public.tech_install_items() returns setof text
language sql stable security definer set search_path = public as $$
  select service from service_rates
   where my_technician_id() is not null or is_office()
   order by service
$$;
revoke execute on function public.tech_install_items() from public, anon;
grant execute on function public.tech_install_items() to authenticated;

-- Which name to look up in Rate Config for an order
create or replace function public.rate_item(p_installed text, p_service text) returns text
language sql immutable as $$
  select coalesce(nullif(trim(coalesce(p_installed, '')), ''), p_service)
$$;

create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;
  if new.payment_mode = 'AMAZON' then new.cod_amount := 0; end if;
  new.installed_item := nullif(trim(coalesce(new.installed_item, '')), '');

  -- region: from the pin code unless the office set it
  if new.region is null or (tg_op = 'UPDATE' and new.pin_code is distinct from old.pin_code and new.region is not distinct from old.region) then
    new.region := region_for(new.pin_code);
  end if;
  -- technician rate: from Rate config for the installed item (or the service) when the job is completed
  if new.status::text = 'COMPLETED' and (new.payout_rate is null
       or (tg_op = 'UPDATE' and (new.service, new.region, new.installed_item) is distinct from (old.service, old.region, old.installed_item)
           and new.payout_rate is not distinct from old.payout_rate)) then
    new.payout_rate := coalesce(rate_for(rate_item(new.installed_item, new.service), new.region), new.payout_rate);
  end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode, new.installed_item)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode, old.installed_item) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

-- Technician app: installed item + Collect amount (Cash / Online) or Paid on Amazon
drop function if exists public.tech_update_job(uuid, public.order_status, numeric, text, text);
create or replace function public.tech_update_job(p_order uuid, p_status public.order_status,
                                                  p_amount numeric default null, p_note text default null,
                                                  p_payment_mode text default null, p_installed_item text default null)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
  v_mode text := nullif(upper(trim(coalesce(p_payment_mode, ''))), '');
  v_item text := nullif(trim(coalesce(p_installed_item, '')), '');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;

  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status::text not in ('PENDING','RESCHEDULED') and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;
  if p_status::text = 'RESCHEDULED' then raise exception 'Only the office can reschedule a job'; end if;

  if p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then
    p_amount := 0;
  elsif p_status::text = 'COMPLETED' and (p_amount is null or p_amount < 0) then
    raise exception 'Enter the amount collected (enter 0 if nothing was collected)';
  end if;
  if p_status::text = 'COMPLETED' and p_amount > 0 and coalesce(v_mode, '') not in ('CASH','ONLINE') then
    raise exception 'Select Cash or Online';
  end if;
  if p_status::text = 'REJECTED' and v_note is null then
    raise exception 'Please select or type a reason';
  end if;

  update orders set
    status         = case when p_status::text = 'PENDING' and v_o.rescheduled_date is not null then 'RESCHEDULED'::text::order_status else p_status end,
    cod_amount     = case when p_status::text = 'COMPLETED' then round(p_amount, 2)
                          when p_status::text = 'REJECTED'  then 0
                          else cod_amount end,
    payment_mode   = case when p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then 'AMAZON'
                          when p_status::text = 'COMPLETED' and p_amount > 0 then v_mode end,
    installed_item = case when p_status::text = 'COMPLETED' then coalesce(v_item, installed_item) else installed_item end,
    payout_rate    = case when p_status::text = 'COMPLETED' then null else payout_rate end   -- re-taken from Rate config
  where id = p_order
  returning * into v_o;

  if v_note is not null then
    insert into comment_logs(order_id, user_id, comment)
    values (p_order, auth.uid(), case when p_status::text = 'REJECTED' then 'Not completed: ' || v_note else v_note end);
    select * into v_o from orders where id = p_order;
  end if;
  return v_o;
end $$;
revoke execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text, text) from public, anon;
grant execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text, text) to authenticated;

create or replace function public.apply_rates_to_completed(p_from date default null, p_to date default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  update orders o set payout_rate = r.rate
    from (select id, rate_for(rate_item(installed_item, service), region) as rate from orders) r
   where o.id = r.id and r.rate is not null and o.status::text = 'COMPLETED' and not o.is_deleted
     and (p_from is null or (o.closed_at at time zone 'Asia/Kolkata')::date >= p_from)
     and (p_to   is null or (o.closed_at at time zone 'Asia/Kolkata')::date <= p_to)
     and o.payout_rate is distinct from r.rate;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.apply_rates_to_completed(date, date) from public, anon;
grant execute on function public.apply_rates_to_completed(date, date) to authenticated;

notify pgrst, 'reload schema';

-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): "Cash Collect" amount on orders
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
--  Safe to re-run. Run AFTER update-2026-11-installed-item.sql.
--
--  • Office enters the amount the technician must collect from the customer
--    (Orders → "Cash Collect ₹" column, or New / Edit order).
--  • HT Jobs → Mark Completed shows "You have to collect ₹1,000 from the customer"
--    and hides "Paid on Amazon" for that job. The server refuses Amazon for it too.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.orders add column if not exists collect_amount numeric(12,2);
do $$ begin
  alter table public.orders add constraint orders_collect_amount_check check (collect_amount is null or collect_amount >= 0);
exception when duplicate_object then null; end $$;

-- Technician app: same as before, plus — when the office set a Cash Collect amount,
-- "Paid on Amazon" is refused (the technician must collect from the customer)
create or replace function public.tech_update_job(p_order uuid, p_status public.order_status,
                                                  p_amount numeric default null, p_note text default null,
                                                  p_payment_mode text default null, p_installed_item text default null)
returns public.orders
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_note text := nullif(trim(coalesce(p_note, '')), '');
  v_mode text := nullif(upper(trim(coalesce(p_payment_mode, ''))), '');
  v_item text := nullif(trim(coalesce(p_installed_item, '')), '');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;

  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status::text not in ('PENDING','RESCHEDULED') and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;
  if p_status::text = 'RESCHEDULED' then raise exception 'Only the office can reschedule a job'; end if;

  if p_status::text = 'COMPLETED' and v_mode = 'AMAZON' and coalesce(v_o.collect_amount, 0) > 0 then
    raise exception 'Collect ₹% from the customer — this order is not paid on Amazon', v_o.collect_amount;
  end if;
  if p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then
    p_amount := 0;
  elsif p_status::text = 'COMPLETED' and (p_amount is null or p_amount < 0) then
    raise exception 'Enter the amount collected (enter 0 if nothing was collected)';
  end if;
  if p_status::text = 'COMPLETED' and p_amount > 0 and coalesce(v_mode, '') not in ('CASH','ONLINE') then
    raise exception 'Select Cash or Online';
  end if;
  if p_status::text = 'REJECTED' and v_note is null then
    raise exception 'Please select or type a reason';
  end if;

  update orders set
    status         = case when p_status::text = 'PENDING' and v_o.rescheduled_date is not null then 'RESCHEDULED'::text::order_status else p_status end,
    cod_amount     = case when p_status::text = 'COMPLETED' then round(p_amount, 2)
                          when p_status::text = 'REJECTED'  then 0
                          else cod_amount end,
    payment_mode   = case when p_status::text = 'COMPLETED' and v_mode = 'AMAZON' then 'AMAZON'
                          when p_status::text = 'COMPLETED' and p_amount > 0 then v_mode end,
    installed_item = case when p_status::text = 'COMPLETED' then coalesce(v_item, installed_item) else installed_item end,
    payout_rate    = case when p_status::text = 'COMPLETED' then null else payout_rate end   -- re-taken from Rate config
  where id = p_order
  returning * into v_o;

  if v_note is not null then
    insert into comment_logs(order_id, user_id, comment)
    values (p_order, auth.uid(), case when p_status::text = 'REJECTED' then 'Not completed: ' || v_note else v_note end);
    select * into v_o from orders where id = p_order;
  end if;
  return v_o;
end $$;
revoke execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text, text) from public, anon;
grant execute on function public.tech_update_job(uuid, public.order_status, numeric, text, text, text) to authenticated;

notify pgrst, 'reload schema';

-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): monthly salary in HT Jobs + "Mark as paid"
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
--  Safe to re-run. Run AFTER update-2026-11-cash-collect.sql.
--
--  • HT Jobs shows Previous month and Current month: Earned − Collected = Net salary
--  • Technician Payout → pick a month → "Mark as paid" per technician.
--    The paid amount is saved; HT Jobs then shows that month's balance as ₹0.
--    (If more jobs of that month are completed later, only the new amount shows.)
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.salary_payments (
  id             uuid primary key default gen_random_uuid(),
  technician_id  uuid not null references public.technicians(id) on delete cascade,
  month          date not null check (extract(day from month) = 1),   -- first day of the month
  earned         numeric(12,2) not null default 0,
  collected      numeric(12,2) not null default 0,
  amount         numeric(12,2) not null default 0,                   -- net paid (earned − collected)
  paid_at        timestamptz not null default now(),
  paid_by        uuid references public.profiles(id) on delete set null,
  unique (technician_id, month)
);
alter table public.salary_payments enable row level security;
drop policy if exists salary_payments_select on public.salary_payments;
create policy salary_payments_select on public.salary_payments for select to authenticated
  using ((select public.is_office()) or technician_id = (select public.my_technician_id()));
drop policy if exists salary_payments_write on public.salary_payments;
create policy salary_payments_write on public.salary_payments for all to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
grant select, insert, update, delete on public.salary_payments to authenticated;
grant all on public.salary_payments to service_role;

-- Earned / collected for one technician in one month (by completed date, India time)
create or replace function public.tech_month_totals(p_tech uuid, p_month date)
returns table(jobs int, earned numeric, collected numeric)
language sql stable security definer set search_path = public as $$
  select count(*)::int,
         coalesce(sum(coalesce(payout_rate, rate_for(rate_item(installed_item, service), region), 0)), 0),
         coalesce(sum(case when payment_mode = 'AMAZON' then 0 else cod_amount end), 0)
    from orders
   where technician_id = p_tech and status::text = 'COMPLETED' and not is_deleted
     and (closed_at at time zone 'Asia/Kolkata')::date >= p_month
     and (closed_at at time zone 'Asia/Kolkata')::date <  (p_month + interval '1 month')::date
$$;
revoke execute on function public.tech_month_totals(uuid, date) from public, anon, authenticated;

-- HT Jobs: previous month + current month for the logged-in technician
create or replace function public.tech_salary_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_cur  date := date_trunc('month', today_ist())::date;
  v_out  jsonb := '{}'::jsonb;
  v_m    date; v_k text; t record; p salary_payments;
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  foreach v_k in array array['prev','cur'] loop
    v_m := case when v_k = 'prev' then (v_cur - interval '1 month')::date else v_cur end;
    select * into t from tech_month_totals(v_tech, v_m);
    select * into p from salary_payments where technician_id = v_tech and month = v_m;
    v_out := v_out || jsonb_build_object(v_k, jsonb_build_object(
      'month', v_m, 'jobs', t.jobs, 'earned', t.earned, 'collected', t.collected,
      'net', t.earned - t.collected,
      'paid', p.amount, 'paid_at', p.paid_at,
      'balance', t.earned - t.collected - coalesce(p.amount, 0)));
  end loop;
  return v_out;
end $$;
revoke execute on function public.tech_salary_summary() from public, anon;
grant execute on function public.tech_salary_summary() to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): "Cancelled" status + STATE and VENDOR NAME on orders
--  (same as update-2026-11-cancel-state-vendor.sql)
--
--  • New order status CANCELLED: the owner installed it himself and cancelled the order.
--    When the office sets it, the technician is removed (job leaves HT Jobs and Payout)
--    and the Orders screen shows "Own Installation" as the technician.
--    The audit log keeps which technician it was taken from.
--  • New order columns STATE and VENDOR NAME (template, upload, Google Sheet, Orders, Export).
-- ════════════════════════════════════════════════════════════════════════════

alter type public.order_status add value if not exists 'CANCELLED';

alter table public.orders add column if not exists state       text;
alter table public.orders add column if not exists vendor_name text;

create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;
  -- Cancelled = the owner installed it himself → no technician, no rate (shown as "Own Installation")
  if new.status::text = 'CANCELLED' then new.technician_id := null; new.payout_rate := null; end if;
  new.state       := nullif(trim(coalesce(new.state, '')), '');
  new.vendor_name := nullif(trim(coalesce(new.vendor_name, '')), '');
  if new.payment_mode = 'AMAZON' then new.cod_amount := 0; end if;
  new.installed_item := nullif(trim(coalesce(new.installed_item, '')), '');

  -- region: from the pin code unless the office set it
  if new.region is null or (tg_op = 'UPDATE' and new.pin_code is distinct from old.pin_code and new.region is not distinct from old.region) then
    new.region := region_for(new.pin_code);
  end if;
  -- technician rate: from Rate config for the installed item (or the service) when the job is completed
  if new.status::text = 'COMPLETED' and (new.payout_rate is null
       or (tg_op = 'UPDATE' and (new.service, new.region, new.installed_item) is distinct from (old.service, old.region, old.installed_item)
           and new.payout_rate is not distinct from old.payout_rate)) then
    new.payout_rate := coalesce(rate_for(rate_item(new.installed_item, new.service), new.region), new.payout_rate);
  end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode, new.installed_item)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode, old.installed_item) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

-- Upload / Google Sheet import: same as before, plus STATE and VENDOR NAME
create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      v_exists := exists (select 1 from orders where order_id = v_order_id);

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status,
                          state, vendor_name)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''),
              nullif(trim(v_row->>'state'), ''), nullif(trim(v_row->>'vendor_name'), ''))
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        state         = coalesce(excluded.state, orders.state),
        vendor_name   = coalesce(excluded.vendor_name, orders.vendor_name),
        comments      = coalesce(excluded.comments, orders.comments),
        status        = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(v_status, orders.status) else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): installation photos (Cloudinary)
--  (same as update-2026-11-job-photos.sql)
--
--  • HT Jobs → Mark Completed: the technician takes photos with the camera or picks
--    them from the gallery (max 10). The phone compresses them and uploads them
--    straight to Cloudinary; only the photo links are saved here (orders.photos).
--  • Office sees the photos in the order drawer, a photo count in Orders, and the
--    links in Export.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.orders add column if not exists photos text[] not null default '{}';
do $$ begin
  alter table public.orders add constraint orders_photos_check check (cardinality(photos) <= 10);
exception when duplicate_object then null; end $$;

-- Technician saves the photo list of his own job (the full list: added and removed photos).
-- Same lock as tech_update_job: a job closed on an earlier day can only be changed by the office.
create or replace function public.tech_save_photos(p_order uuid, p_urls text[])
returns int
language plpgsql security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_o    orders;
  v_urls text[] := coalesce(p_urls, '{}');
begin
  if v_tech is null then raise exception 'Only technicians can update jobs here' using errcode = '42501'; end if;
  select * into v_o from orders where id = p_order and not is_deleted for update;
  if not found or v_o.technician_id is distinct from v_tech then
    raise exception 'Job not found' using errcode = 'P0002';
  end if;
  if v_o.status::text not in ('PENDING','RESCHEDULED') and (v_o.closed_at at time zone 'Asia/Kolkata')::date < today_ist() then
    raise exception 'This job is locked. Please contact the office to change it.';
  end if;
  if cardinality(v_urls) > 10 then raise exception 'Maximum 10 photos per job'; end if;
  if exists (select 1 from unnest(v_urls) u where u !~ '^https://res\.cloudinary\.com/[A-Za-z0-9_-]+/image/upload/') then
    raise exception 'Invalid photo link';
  end if;

  update orders set photos = v_urls where id = p_order;
  if v_urls is distinct from v_o.photos then
    insert into audit_logs(action, entity_type, entity_id, note, actor_id, order_id)
    values ('PHOTOS_UPDATED', 'order', p_order::text,
            'Photos: ' || cardinality(v_urls) || ' (was ' || cardinality(coalesce(v_o.photos, '{}')) || ')', auth.uid(), p_order);
  end if;
  return cardinality(v_urls);
end $$;
revoke execute on function public.tech_save_photos(uuid, text[]) from public, anon;
grant execute on function public.tech_save_photos(uuid, text[]) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): REPAIRS (separate screen, rates, payout, HT Jobs)
--  (same as update-2026-11-repairs.sql)
--
--  • Every order now has a JOB TYPE: INSTALLATION (all existing orders) or REPAIR.
--    The office "Repairs" screen works like Orders (upload, assign, status, cancel, export).
--  • Rate Config has separate REPAIR rates (Within Chennai / Outside Chennai).
--    A completed repair takes its rate from the repair list; an installation from the installation list.
--  • Technician Payout and HT Jobs salary show installations and repairs separately.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Job type on orders (existing orders = installations)
alter table public.orders add column if not exists job_type text not null default 'INSTALLATION';
do $$ begin
  alter table public.orders add constraint orders_job_type_check check (job_type in ('INSTALLATION','REPAIR'));
exception when duplicate_object then null; end $$;
create index if not exists orders_job_type_date_idx on public.orders (job_type, order_date desc) where not is_deleted;

-- 2. Rate Config: installation rates and repair rates (same name may exist in both lists)
alter table public.service_rates add column if not exists kind text not null default 'INSTALLATION';
do $$ begin
  alter table public.service_rates add constraint service_rates_kind_check check (kind in ('INSTALLATION','REPAIR'));
exception when duplicate_object then null; end $$;
drop index if exists public.service_rates_key;
create unique index if not exists service_rates_kind_key on public.service_rates (kind, lower(trim(service)));

-- Rate for a service / item, Within or Outside Chennai, from the installation or repair list
drop function if exists public.rate_for(text, text);
create or replace function public.rate_for(p_service text, p_region text, p_kind text default 'INSTALLATION') returns numeric
language sql stable security definer set search_path = public as $$
  select case when p_region = 'OUTSIDE' then rate_outside else rate_chennai end
    from service_rates
   where kind = case when upper(coalesce(p_kind, '')) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end
     and lower(trim(service)) = lower(trim(coalesce(p_service, ''))) limit 1
$$;

-- 3. Rate on completion: from the list that matches the job type
create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;
  -- Cancelled = the owner installed it himself → no technician, no rate (shown as "Own Installation")
  if new.status::text = 'CANCELLED' then new.technician_id := null; new.payout_rate := null; end if;
  new.state       := nullif(trim(coalesce(new.state, '')), '');
  new.vendor_name := nullif(trim(coalesce(new.vendor_name, '')), '');
  if new.payment_mode = 'AMAZON' then new.cod_amount := 0; end if;
  new.installed_item := nullif(trim(coalesce(new.installed_item, '')), '');
  new.job_type := case when upper(trim(coalesce(new.job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;

  -- region: from the pin code unless the office set it
  if new.region is null or (tg_op = 'UPDATE' and new.pin_code is distinct from old.pin_code and new.region is not distinct from old.region) then
    new.region := region_for(new.pin_code);
  end if;
  -- technician rate: from Rate config for the installed item (or the service) when the job is completed
  if new.status::text = 'COMPLETED' and (new.payout_rate is null
       or (tg_op = 'UPDATE' and (new.service, new.region, new.installed_item, new.job_type) is distinct from (old.service, old.region, old.installed_item, old.job_type)
           and new.payout_rate is not distinct from old.payout_rate)) then
    new.payout_rate := coalesce(rate_for(rate_item(new.installed_item, new.service), new.region, new.job_type), new.payout_rate);
  end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode, new.installed_item)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode, old.installed_item) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

create or replace function public.apply_rates_to_completed(p_from date default null, p_to date default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  update orders o set payout_rate = r.rate
    from (select id, rate_for(rate_item(installed_item, service), region, job_type) as rate from orders) r
   where o.id = r.id and r.rate is not null and o.status::text = 'COMPLETED' and not o.is_deleted
     and (p_from is null or (o.closed_at at time zone 'Asia/Kolkata')::date >= p_from)
     and (p_to   is null or (o.closed_at at time zone 'Asia/Kolkata')::date <= p_to)
     and o.payout_rate is distinct from r.rate;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.apply_rates_to_completed(date, date) from public, anon;
grant execute on function public.apply_rates_to_completed(date, date) to authenticated;

-- 4. HT Jobs: "What did you install?" list = installation items; "What did you repair?" = repair items
create or replace function public.tech_install_items() returns setof text
language sql stable security definer set search_path = public as $$
  select service from service_rates
   where kind = 'INSTALLATION' and (my_technician_id() is not null or is_office())
   order by service
$$;
create or replace function public.tech_repair_items() returns setof text
language sql stable security definer set search_path = public as $$
  select service from service_rates
   where kind = 'REPAIR' and (my_technician_id() is not null or is_office())
   order by service
$$;
revoke execute on function public.tech_repair_items() from public, anon;
grant execute on function public.tech_repair_items() to authenticated;

-- 5. Monthly totals, split into installations and repairs
drop function if exists public.tech_month_totals(uuid, date);
create or replace function public.tech_month_totals(p_tech uuid, p_month date)
returns table(jobs int, earned numeric, collected numeric,
              installs int, install_earned numeric, repairs int, repair_earned numeric)
language sql stable security definer set search_path = public as $$
  with j as (
    select job_type,
           coalesce(payout_rate, rate_for(rate_item(installed_item, service), region, job_type), 0) as rate,
           case when payment_mode = 'AMAZON' then 0 else cod_amount end as coll
      from orders
     where technician_id = p_tech and status::text = 'COMPLETED' and not is_deleted
       and (closed_at at time zone 'Asia/Kolkata')::date >= p_month
       and (closed_at at time zone 'Asia/Kolkata')::date <  (p_month + interval '1 month')::date
  )
  select count(*)::int, coalesce(sum(rate), 0), coalesce(sum(coll), 0),
         (count(*) filter (where job_type <> 'REPAIR'))::int, coalesce(sum(rate) filter (where job_type <> 'REPAIR'), 0),
         (count(*) filter (where job_type = 'REPAIR'))::int,  coalesce(sum(rate) filter (where job_type = 'REPAIR'), 0)
    from j
$$;
revoke execute on function public.tech_month_totals(uuid, date) from public, anon, authenticated;

create or replace function public.tech_salary_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_cur  date := date_trunc('month', today_ist())::date;
  v_out  jsonb := '{}'::jsonb;
  v_m    date; v_k text; t record; p salary_payments;
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  foreach v_k in array array['prev','cur'] loop
    v_m := case when v_k = 'prev' then (v_cur - interval '1 month')::date else v_cur end;
    select * into t from tech_month_totals(v_tech, v_m);
    select * into p from salary_payments where technician_id = v_tech and month = v_m;
    v_out := v_out || jsonb_build_object(v_k, jsonb_build_object(
      'month', v_m, 'jobs', t.jobs, 'earned', t.earned, 'collected', t.collected,
      'installs', t.installs, 'install_earned', t.install_earned,
      'repairs', t.repairs, 'repair_earned', t.repair_earned,
      'net', t.earned - t.collected,
      'paid', p.amount, 'paid_at', p.paid_at,
      'balance', t.earned - t.collected - coalesce(p.amount, 0)));
  end loop;
  return v_out;
end $$;
revoke execute on function public.tech_salary_summary() from public, anon;
grant execute on function public.tech_salary_summary() to authenticated;

-- 6. Upload / Google Sheet import: Orders screen imports installations, Repairs screen imports repairs.
--    An Order ID that already exists as the other type is reported as an error (not overwritten).
drop function if exists public.import_orders(jsonb, text);
create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx', p_job_type text default 'INSTALLATION')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
  v_type text := case when upper(trim(coalesce(p_job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;
  v_other text;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      select job_type into v_other from orders where order_id = v_order_id;
      v_exists := found;
      if v_exists and v_other is distinct from v_type then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error',
          'Order ID ' || v_order_id || ' is already in ' || case when v_other = 'REPAIR' then 'Repairs' else 'Orders (installation)' end);
        continue;
      end if;

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status,
                          state, vendor_name, job_type)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''),
              nullif(trim(v_row->>'state'), ''), nullif(trim(v_row->>'vendor_name'), ''), v_type)
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        state         = coalesce(excluded.state, orders.state),
        vendor_name   = coalesce(excluded.vendor_name, orders.vendor_name),
        comments      = coalesce(excluded.comments, orders.comments),
        status        = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(v_status, orders.status) else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'job_type', v_type, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          case when v_type = 'REPAIR' then 'Repairs ' else '' end || 'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;
revoke execute on function public.import_orders(jsonb, text, text) from public, anon;
grant execute on function public.import_orders(jsonb, text, text) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): Petrol allowance + Salary advance per technician
--  (same as update-2026-11-tech-finance.sql)
--
--  • Technicians screen → ₹ (Finance) on a technician → admin adds Petrol allowance or
--    Salary advance entries (amount, date, note).
--  • Net salary = Earned − Collected from customer + Petrol allowance − Salary advance
--    (by the entry date's month), in Technician Payout and in HT Jobs.
--  • HT Jobs: tap the Previous / Current month card for the full breakdown with every entry.
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.tech_finance (
  id             uuid primary key default gen_random_uuid(),
  technician_id  uuid not null references public.technicians(id) on delete cascade,
  kind           text not null check (kind in ('PETROL','ADVANCE')),
  amount         numeric(12,2) not null check (amount > 0),
  entry_date     date not null default public.today_ist(),
  note           text,
  created_by     uuid references public.profiles(id) on delete set null,
  created_at     timestamptz not null default now()
);
create index if not exists tech_finance_tech_date_idx on public.tech_finance (technician_id, entry_date);
create index if not exists tech_finance_date_idx on public.tech_finance (entry_date);

alter table public.tech_finance enable row level security;
drop policy if exists tech_finance_select on public.tech_finance;
create policy tech_finance_select on public.tech_finance for select to authenticated
  using ((select public.is_office()) or technician_id = (select public.my_technician_id()));
drop policy if exists tech_finance_write on public.tech_finance;
create policy tech_finance_write on public.tech_finance for all to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
grant select, insert, update, delete on public.tech_finance to authenticated;
grant all on public.tech_finance to service_role;

-- Audit: who gave which allowance / advance
create or replace function public.tech_finance_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare r tech_finance := coalesce(new, old); v_name text;
begin
  select name into v_name from technicians where id = r.technician_id;
  insert into audit_logs(action, entity_type, entity_id, note, actor_id)
  values (case when tg_op = 'DELETE' then 'FINANCE_DELETED' else 'FINANCE_ADDED' end, 'technician', r.technician_id::text,
          case when r.kind = 'PETROL' then 'Petrol allowance ₹' else 'Salary advance ₹' end || r.amount
            || ' · ' || coalesce(v_name, '') || ' · ' || to_char(r.entry_date, 'DD Mon YYYY')
            || case when tg_op = 'DELETE' then ' (deleted)' else '' end
            || coalesce(' · ' || nullif(trim(r.note), ''), ''),
          auth.uid());
  return null;
end $$;
drop trigger if exists tech_finance_audit on public.tech_finance;
create trigger tech_finance_audit after insert or delete on public.tech_finance
  for each row execute function public.tech_finance_audit();

-- Salary paid: keep the petrol / advance that were part of the paid amount
alter table public.salary_payments add column if not exists petrol  numeric(12,2) not null default 0;
alter table public.salary_payments add column if not exists advance numeric(12,2) not null default 0;

-- HT Jobs: previous + current month, now with petrol allowance and salary advance (and the entries)
create or replace function public.tech_salary_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_cur  date := date_trunc('month', today_ist())::date;
  v_out  jsonb := '{}'::jsonb;
  v_m    date; v_k text; t record; p salary_payments;
  v_petrol numeric; v_adv numeric; v_entries jsonb; v_net numeric;
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  foreach v_k in array array['prev','cur'] loop
    v_m := case when v_k = 'prev' then (v_cur - interval '1 month')::date else v_cur end;
    select * into t from tech_month_totals(v_tech, v_m);
    select * into p from salary_payments where technician_id = v_tech and month = v_m;
    select coalesce(sum(amount) filter (where kind = 'PETROL'), 0), coalesce(sum(amount) filter (where kind = 'ADVANCE'), 0),
           coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount, 'date', entry_date, 'note', note)
                              order by entry_date, created_at), '[]'::jsonb)
      into v_petrol, v_adv, v_entries
      from tech_finance
     where technician_id = v_tech and entry_date >= v_m and entry_date < (v_m + interval '1 month')::date;
    v_net := t.earned - t.collected + v_petrol - v_adv;
    v_out := v_out || jsonb_build_object(v_k, jsonb_build_object(
      'month', v_m, 'jobs', t.jobs, 'earned', t.earned, 'collected', t.collected,
      'installs', t.installs, 'install_earned', t.install_earned,
      'repairs', t.repairs, 'repair_earned', t.repair_earned,
      'petrol', v_petrol, 'advance', v_adv, 'entries', v_entries,
      'net', v_net,
      'paid', p.amount, 'paid_at', p.paid_at,
      'balance', v_net - coalesce(p.amount, 0)));
  end loop;
  return v_out;
end $$;
revoke execute on function public.tech_salary_summary() from public, anon;
grant execute on function public.tech_salary_summary() to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): Google Sheet / Excel re-read keeps "Rescheduled"
--  (same as update-2026-11-import-keep-rescheduled.sql)
--
--  Before: an order rescheduled on screen went back to Pending when the sheet was read
--  again (the sheet still says NOT_SERVICED). Now it stays Rescheduled; only COMPLETED /
--  REJECTED from the sheet change it. Everything else in the import is unchanged.
-- ════════════════════════════════════════════════════════════════════════════

create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx', p_job_type text default 'INSTALLATION')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
  v_type text := case when upper(trim(coalesce(p_job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;
  v_other text;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name)
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      select job_type into v_other from orders where order_id = v_order_id;
      v_exists := found;
      if v_exists and v_other is distinct from v_type then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error',
          'Order ID ' || v_order_id || ' is already in ' || case when v_other = 'REPAIR' then 'Repairs' else 'Orders (installation)' end);
        continue;
      end if;

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status,
                          state, vendor_name, job_type)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''),
              nullif(trim(v_row->>'state'), ''), nullif(trim(v_row->>'vendor_name'), ''), v_type)
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        state         = coalesce(excluded.state, orders.state),
        vendor_name   = coalesce(excluded.vendor_name, orders.vendor_name),
        comments      = coalesce(excluded.comments, orders.comments),
        -- Pending: the sheet's status applies. Rescheduled by the office: a re-read keeps it rescheduled
        -- (the sheet still says NOT_SERVICED); only Completed / Rejected from the sheet change it.
        status        = case when orders.status::text = 'PENDING' then coalesce(v_status, orders.status)
                             when orders.status::text = 'RESCHEDULED' and v_status::text in ('COMPLETED','REJECTED') then v_status
                             else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'job_type', v_type, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          case when v_type = 'REPAIR' then 'Repairs ' else '' end || 'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;
revoke execute on function public.import_orders(jsonb, text, text) from public, anon;
grant execute on function public.import_orders(jsonb, text, text) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): DELETE TECHNICIANS (admin, with password)
--  (same as update-2026-11-delete-technicians.sql)
--
--  Technicians screen → tick technicians (or Select all) → Delete → admin password.
--  A deleted technician:
--    • disappears from Technicians, Technician Payout, assign lists and suggestions;
--    • his app (HT Jobs) login is switched off;
--    • his Pending / Rescheduled jobs become Unassigned (to give to someone else);
--    • old completed jobs keep his name in Installation Orders / Repairs / Reports (history);
--    • his mobile number and name can be used again for a new technician.
--  Nothing is wiped from the database (it is marked deleted), so a mistake can be undone there.
-- ════════════════════════════════════════════════════════════════════════════

alter table public.technicians add column if not exists deleted_at timestamptz;
alter table public.technicians add column if not exists deleted_by uuid references public.profiles(id) on delete set null;

-- mobile and name only need to be unique among technicians that are not deleted
alter table public.technicians drop constraint if exists technicians_mobile_key;
create unique index if not exists technicians_mobile_live on public.technicians (mobile) where deleted_at is null and mobile is not null;
drop index if exists public.technicians_name_ci;
create unique index if not exists technicians_name_live on public.technicians (lower(name)) where deleted_at is null;

create or replace function public.delete_technicians(p_ids uuid[]) returns int
language plpgsql security definer set search_path = public as $$
declare n int; t record; v_open int;
begin
  if not is_admin() then raise exception 'Only an admin can delete technicians' using errcode = '42501'; end if;
  for t in select * from technicians where id = any(coalesce(p_ids, '{}')) and deleted_at is null for update loop
    -- open jobs go back to Unassigned
    update orders set technician_id = null
     where technician_id = t.id and not is_deleted and status::text in ('PENDING','RESCHEDULED');
    get diagnostics v_open = row_count;
    -- HT Jobs login off
    if t.user_id is not null then update profiles set is_active = false where id = t.user_id; end if;
    update technicians set deleted_at = now(), deleted_by = auth.uid(), is_active = false where id = t.id;
    insert into audit_logs(action, entity_type, entity_id, note, actor_id)
    values ('TECH_DELETED', 'technician', t.id::text,
            'Deleted technician ' || coalesce(t.tech_code || ' · ', '') || t.name || coalesce(' · ' || t.mobile, '')
              || case when v_open > 0 then ' · ' || v_open || ' open job(s) unassigned' else '' end,
            auth.uid());
  end loop;
  select count(*) into n from technicians where id = any(coalesce(p_ids, '{}')) and deleted_at is not null;
  return n;
end $$;
revoke execute on function public.delete_technicians(uuid[]) from public, anon;
grant execute on function public.delete_technicians(uuid[]) to authenticated;

-- Upload / Google Sheet: the TECHNICIAN column never matches a deleted technician
create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx', p_job_type text default 'INSTALLATION')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
  v_type text := case when upper(trim(coalesce(p_job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;
  v_other text;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      v_order_id := nullif(trim(v_row->>'order_id'), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where deleted_at is null   -- a deleted technician never gets jobs again
            and (upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name))
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      select job_type into v_other from orders where order_id = v_order_id;
      v_exists := found;
      if v_exists and v_other is distinct from v_type then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error',
          'Order ID ' || v_order_id || ' is already in ' || case when v_other = 'REPAIR' then 'Repairs' else 'Orders (installation)' end);
        continue;
      end if;

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status,
                          state, vendor_name, job_type)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''),
              nullif(trim(v_row->>'state'), ''), nullif(trim(v_row->>'vendor_name'), ''), v_type)
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        state         = coalesce(excluded.state, orders.state),
        vendor_name   = coalesce(excluded.vendor_name, orders.vendor_name),
        comments      = coalesce(excluded.comments, orders.comments),
        -- Pending: the sheet's status applies. Rescheduled by the office: a re-read keeps it rescheduled
        -- (the sheet still says NOT_SERVICED); only Completed / Rejected from the sheet change it.
        status        = case when orders.status::text = 'PENDING' then coalesce(v_status, orders.status)
                             when orders.status::text = 'RESCHEDULED' and v_status::text in ('COMPLETED','REJECTED') then v_status
                             else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'job_type', v_type, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed),
          case when v_type = 'REPAIR' then 'Repairs ' else '' end || 'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;
revoke execute on function public.import_orders(jsonb, text, text) from public, anon;
grant execute on function public.import_orders(jsonb, text, text) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Nov 2026): HT Jobs "Done" calendar
--  (same as update-2026-11-tech-done-calendar.sql)
--
--  HT Jobs → Done: a month calendar. The technician picks a day (or the whole month) and
--  sees every completed job with installed / repaired item, EARNED (Rate Config rate),
--  cash collected, location and pin code, plus totals.
-- ════════════════════════════════════════════════════════════════════════════

-- Completed jobs of the logged-in technician between two dates (India time), max ~2 months.
create or replace function public.tech_done_jobs(p_from date, p_to date)
returns table(id uuid, order_id text, customer_name text, job_type text, service text, installed_item text,
              location text, pin_code text, region text, closed_at timestamptz, closed_on date,
              payment_mode text, earned numeric, collected numeric, photos text[])
language plpgsql stable security definer set search_path = public as $$
declare v_tech uuid := my_technician_id();
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then
    raise exception 'Pick up to 2 months';
  end if;
  return query
  select o.id, o.order_id, o.customer_name, o.job_type, o.service, o.installed_item,
         o.location, o.pin_code, o.region, o.closed_at, (o.closed_at at time zone 'Asia/Kolkata')::date,
         o.payment_mode::text,
         coalesce(o.payout_rate, rate_for(rate_item(o.installed_item, o.service), o.region, o.job_type), 0),
         case when o.payment_mode::text = 'AMAZON' then 0 else coalesce(o.cod_amount, 0) end,
         coalesce(o.photos, '{}')
    from orders o
   where o.technician_id = v_tech and o.status::text = 'COMPLETED' and not o.is_deleted
     and (o.closed_at at time zone 'Asia/Kolkata')::date between p_from and p_to
   order by o.closed_at desc;
end $$;
revoke execute on function public.tech_done_jobs(date, date) from public, anon;
grant execute on function public.tech_done_jobs(date, date) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): TARIFFS
--  (same as update-2026-12-tariffs.sql)
--  Safe to re-run. Run AFTER update-2026-11-tech-done-calendar.sql.
--
--  • Rate Config: the admin makes any number of tariffs (Tariff 1, Tariff 2, …).
--    Each tariff has its own rate for every item (AC, Fridge, Washing Machine, TV 32", TV 43" …),
--    for installations and for repairs.
--  • Each technician is put on one tariff. A completed job earns the rate of HIS tariff.
--  • Technicians with no tariff keep the old rule: the order's pin code decides
--    (Chennai pin → the tariff marked "Chennai default", other pins → "Outside default").
--  • First run: the old "Within Chennai" rates become Tariff 1 (Chennai default) and the old
--    "Outside Chennai" rates become Tariff 2 (Outside default) — nobody's pay changes.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Tariffs
create table if not exists public.tariffs (
  id             uuid primary key default gen_random_uuid(),
  name           text not null check (length(trim(name)) > 0),
  default_region text check (default_region in ('CHENNAI','OUTSIDE')),   -- used for technicians without a tariff
  sort           int  not null default 0,
  created_by     uuid references public.profiles(id) on delete set null,
  created_at     timestamptz not null default now()
);
create unique index if not exists tariffs_name_key on public.tariffs (lower(trim(name)));
create unique index if not exists tariffs_default_key on public.tariffs (default_region) where default_region is not null;

-- 2. Rate of each item in each tariff (items = the Rate Config list, installation or repair)
create table if not exists public.tariff_rates (
  tariff_id  uuid not null references public.tariffs(id) on delete cascade,
  rate_id    uuid not null references public.service_rates(id) on delete cascade,
  rate       numeric(12,2) check (rate is null or rate >= 0),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (tariff_id, rate_id)
);
create index if not exists tariff_rates_rate_idx on public.tariff_rates (rate_id);

alter table public.tariffs enable row level security;
alter table public.tariff_rates enable row level security;
drop policy if exists tariffs_select on public.tariffs;
create policy tariffs_select on public.tariffs for select to authenticated using ((select public.is_office()));
drop policy if exists tariffs_write on public.tariffs;
create policy tariffs_write on public.tariffs for all to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
drop policy if exists tariff_rates_select on public.tariff_rates;
create policy tariff_rates_select on public.tariff_rates for select to authenticated using ((select public.is_office()));
drop policy if exists tariff_rates_write on public.tariff_rates;
create policy tariff_rates_write on public.tariff_rates for all to authenticated
  using ((select public.is_admin())) with check ((select public.is_admin()));
grant select, insert, update, delete on public.tariffs, public.tariff_rates to authenticated;
grant all on public.tariffs, public.tariff_rates to service_role;

-- 3. Technician → tariff (empty = old Chennai / Outside rule by pin code)
alter table public.technicians add column if not exists tariff_id uuid references public.tariffs(id) on delete set null;
create index if not exists technicians_tariff_idx on public.technicians (tariff_id);

-- 4. First run: copy the old Within / Outside Chennai rates into Tariff 1 / Tariff 2
do $$
declare t1 uuid; t2 uuid;
begin
  if not exists (select 1 from tariffs) then
    insert into tariffs(name, default_region, sort) values ('Tariff 1', 'CHENNAI', 1) returning id into t1;
    insert into tariffs(name, default_region, sort) values ('Tariff 2', 'OUTSIDE', 2) returning id into t2;
    insert into tariff_rates(tariff_id, rate_id, rate) select t1, id, rate_chennai from service_rates where rate_chennai is not null;
    insert into tariff_rates(tariff_id, rate_id, rate) select t2, id, rate_outside from service_rates where rate_outside is not null;
  end if;
end $$;

-- 5. Rate for a technician's job: his tariff, else the Chennai / Outside default tariff by pin region
create or replace function public.rate_for_tech(p_tech uuid, p_item text, p_region text, p_kind text default 'INSTALLATION')
returns numeric
language sql stable security definer set search_path = public as $$
  select tr.rate
    from tariff_rates tr
    join service_rates s on s.id = tr.rate_id
   where tr.tariff_id = coalesce(
           (select t.tariff_id from technicians t where t.id = p_tech),
           (select id from tariffs where default_region = case when p_region = 'OUTSIDE' then 'OUTSIDE' else 'CHENNAI' end limit 1))
     and s.kind = case when upper(coalesce(p_kind, '')) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end
     and lower(trim(s.service)) = lower(trim(coalesce(p_item, '')))
   limit 1
$$;
revoke execute on function public.rate_for_tech(uuid, text, text, text) from public, anon;
grant execute on function public.rate_for_tech(uuid, text, text, text) to authenticated;

-- old helper (no technician) → default tariffs, so every place reads the same rates
create or replace function public.rate_for(p_service text, p_region text, p_kind text default 'INSTALLATION') returns numeric
language sql stable security definer set search_path = public as $$
  select public.rate_for_tech(null, p_service, p_region, p_kind)
$$;

-- 6. Rate on completion: the technician's tariff (recalculated if the technician changes)
create or replace function public.orders_before_write() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status::text = 'RESCHEDULED' and new.rescheduled_date is null then
    raise exception 'Pick the reschedule date';
  end if;
  if new.status::text <> 'COMPLETED' then new.payment_mode := null; end if;
  -- Cancelled = the owner installed it himself → no technician, no rate (shown as "Own Installation")
  if new.status::text = 'CANCELLED' then new.technician_id := null; new.payout_rate := null; end if;
  new.state       := nullif(trim(coalesce(new.state, '')), '');
  new.vendor_name := nullif(trim(coalesce(new.vendor_name, '')), '');
  if new.payment_mode = 'AMAZON' then new.cod_amount := 0; end if;
  new.installed_item := nullif(trim(coalesce(new.installed_item, '')), '');
  new.job_type := case when upper(trim(coalesce(new.job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;

  -- region: from the pin code unless the office set it
  if new.region is null or (tg_op = 'UPDATE' and new.pin_code is distinct from old.pin_code and new.region is not distinct from old.region) then
    new.region := region_for(new.pin_code);
  end if;
  -- technician rate: from his tariff for the installed item (or the service) when the job is completed
  if new.status::text = 'COMPLETED' and (new.payout_rate is null
       or (tg_op = 'UPDATE' and (new.service, new.region, new.installed_item, new.job_type, new.technician_id)
                                is distinct from (old.service, old.region, old.installed_item, old.job_type, old.technician_id)
           and new.payout_rate is not distinct from old.payout_rate)) then
    new.payout_rate := coalesce(rate_for_tech(new.technician_id, rate_item(new.installed_item, new.service), new.region, new.job_type), new.payout_rate);
  end if;

  if tg_op = 'INSERT' then
    if new.technician_id is not null then
      new.assigned_at := now(); new.assigned_by := coalesce(new.assigned_by, auth.uid());
    end if;
    if new.status::text not in ('PENDING','RESCHEDULED') then new.closed_at := now(); end if;
    return new;
  end if;

  new.updated_at := now();
  if new.status is distinct from old.status then
    new.closed_at := case when new.status::text in ('PENDING','RESCHEDULED') then null else now() end;
  end if;
  if new.technician_id is distinct from old.technician_id then
    new.assigned_by := auth.uid();
    new.assigned_at := case when new.technician_id is null then null else now() end;
  end if;
  if (new.status, new.cod_amount, new.comments, new.technician_id, new.is_deleted, new.rescheduled_date, new.payment_mode, new.installed_item)
     is distinct from (old.status, old.cod_amount, old.comments, old.technician_id, old.is_deleted, old.rescheduled_date, old.payment_mode, old.installed_item) then
    new.modified_by := coalesce(auth.uid(), new.modified_by);
    new.modified_at := now();
  end if;
  return new;
end $$;

-- "Apply rates to this month's completed jobs" — uses each technician's tariff
create or replace function public.apply_rates_to_completed(p_from date default null, p_to date default null) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not is_admin() then raise exception 'Not allowed' using errcode = '42501'; end if;
  update orders o set payout_rate = r.rate
    from (select id, rate_for_tech(technician_id, rate_item(installed_item, service), region, job_type) as rate
            from orders where status::text = 'COMPLETED' and not is_deleted) r
   where o.id = r.id and r.rate is not null
     and (p_from is null or (o.closed_at at time zone 'Asia/Kolkata')::date >= p_from)
     and (p_to   is null or (o.closed_at at time zone 'Asia/Kolkata')::date <= p_to)
     and o.payout_rate is distinct from r.rate;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.apply_rates_to_completed(date, date) from public, anon;
grant execute on function public.apply_rates_to_completed(date, date) to authenticated;

-- 7. HT Jobs salary + Done calendar: same tariff rate when a job has no saved rate yet
create or replace function public.tech_month_totals(p_tech uuid, p_month date)
returns table(jobs int, earned numeric, collected numeric,
              installs int, install_earned numeric, repairs int, repair_earned numeric)
language sql stable security definer set search_path = public as $$
  with j as (
    select job_type,
           coalesce(payout_rate, rate_for_tech(technician_id, rate_item(installed_item, service), region, job_type), 0) as rate,
           case when payment_mode = 'AMAZON' then 0 else cod_amount end as coll
      from orders
     where technician_id = p_tech and status::text = 'COMPLETED' and not is_deleted
       and (closed_at at time zone 'Asia/Kolkata')::date >= p_month
       and (closed_at at time zone 'Asia/Kolkata')::date <  (p_month + interval '1 month')::date
  )
  select count(*)::int, coalesce(sum(rate), 0), coalesce(sum(coll), 0),
         (count(*) filter (where job_type <> 'REPAIR'))::int, coalesce(sum(rate) filter (where job_type <> 'REPAIR'), 0),
         (count(*) filter (where job_type = 'REPAIR'))::int,  coalesce(sum(rate) filter (where job_type = 'REPAIR'), 0)
    from j
$$;
revoke execute on function public.tech_month_totals(uuid, date) from public, anon, authenticated;

create or replace function public.tech_done_jobs(p_from date, p_to date)
returns table(id uuid, order_id text, customer_name text, job_type text, service text, installed_item text,
              location text, pin_code text, region text, closed_at timestamptz, closed_on date,
              payment_mode text, earned numeric, collected numeric, photos text[])
language plpgsql stable security definer set search_path = public as $$
declare v_tech uuid := my_technician_id();
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 62 then
    raise exception 'Pick up to 2 months';
  end if;
  return query
  select o.id, o.order_id, o.customer_name, o.job_type, o.service, o.installed_item,
         o.location, o.pin_code, o.region, o.closed_at, (o.closed_at at time zone 'Asia/Kolkata')::date,
         o.payment_mode::text,
         coalesce(o.payout_rate, rate_for_tech(o.technician_id, rate_item(o.installed_item, o.service), o.region, o.job_type), 0),
         case when o.payment_mode::text = 'AMAZON' then 0 else coalesce(o.cod_amount, 0) end,
         coalesce(o.photos, '{}')
    from orders o
   where o.technician_id = v_tech and o.status::text = 'COMPLETED' and not o.is_deleted
     and (o.closed_at at time zone 'Asia/Kolkata')::date between p_from and p_to
   order by o.closed_at desc;
end $$;
revoke execute on function public.tech_done_jobs(date, date) from public, anon;
grant execute on function public.tech_done_jobs(date, date) to authenticated;

-- 8. Activity log: tariff created / renamed / deleted, technician tariff changed
create or replace function public.tariffs_audit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into audit_logs(action, entity_type, entity_id, new_value, actor_id)
    values ('TARIFF_ADDED', 'tariff', new.id::text, jsonb_build_object('name', new.name), auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    if (new.name, new.default_region) is distinct from (old.name, old.default_region) then
      insert into audit_logs(action, entity_type, entity_id, old_value, new_value, actor_id)
      values ('TARIFF_UPDATED', 'tariff', new.id::text,
              jsonb_build_object('name', old.name, 'default', old.default_region),
              jsonb_build_object('name', new.name, 'default', new.default_region), auth.uid());
    end if;
    return new;
  else
    insert into audit_logs(action, entity_type, entity_id, old_value, actor_id)
    values ('TARIFF_DELETED', 'tariff', old.id::text, jsonb_build_object('name', old.name), auth.uid());
    return old;
  end if;
end $$;
drop trigger if exists tariffs_audit on public.tariffs;
create trigger tariffs_audit after insert or update or delete on public.tariffs
  for each row execute function public.tariffs_audit();

create or replace function public.technician_tariff_audit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.tariff_id is distinct from old.tariff_id then
    insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id)
    values ('TECH_TARIFF', 'technician', new.id::text,
            jsonb_build_object('tariff', (select name from tariffs where id = old.tariff_id)),
            jsonb_build_object('tariff', (select name from tariffs where id = new.tariff_id)),
            new.name, auth.uid());
  end if;
  return new;
end $$;
drop trigger if exists technician_tariff_audit on public.technicians;
create trigger technician_tariff_audit after update of tariff_id on public.technicians
  for each row execute function public.technician_tariff_audit();

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): FDS priority orders
--  (same as update-2026-12-fds.sql)
--  Safe to re-run. Run AFTER update-2026-12-tariffs.sql.
--
--  • orders.is_fds — FDS = priority order to install first (from the Amazon morning report)
--  • mark_fds(order_ids) — the FDS template upload: ticks FDS on those orders
--  • the office can tick / untick FDS on any order
--  • dashboard_fds(from, to) — Total / Normal / FDS counts for the dashboard
-- ════════════════════════════════════════════════════════════════════════════

alter table public.orders add column if not exists is_fds boolean not null default false;
alter table public.orders add column if not exists fds_at timestamptz;
alter table public.orders add column if not exists fds_by uuid references public.profiles(id) on delete set null;
create index if not exists orders_fds_idx on public.orders (is_fds) where is_fds and not is_deleted;

-- who ticked / unticked FDS, and the activity log for a single tick / untick
create or replace function public.orders_fds_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.is_fds is distinct from old.is_fds then
    new.fds_at := now();
    new.fds_by := coalesce(auth.uid(), new.fds_by);
    -- the FDS upload writes one log line for the whole file instead
    if coalesce(current_setting('ht.fds_bulk', true), '') <> '1' then
      insert into audit_logs(action, entity_type, entity_id, old_value, new_value, note, actor_id)
      values (case when new.is_fds then 'FDS_MARKED' else 'FDS_CLEARED' end, 'order', new.id::text,
              jsonb_build_object('fds', old.is_fds), jsonb_build_object('fds', new.is_fds), new.order_id, auth.uid());
    end if;
  end if;
  return new;
end $$;
drop trigger if exists orders_fds_stamp on public.orders;
create trigger orders_fds_stamp before update of is_fds on public.orders
  for each row execute function public.orders_fds_stamp();

-- FDS template upload: list of ORDER IDs → tick FDS.
-- p_clear_others = true also unticks FDS on open orders that are NOT in the list (a fresh daily list).
create or replace function public.mark_fds(p_order_ids text[], p_clear_others boolean default false)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_ids text[];
  v_marked int := 0; v_already int := 0; v_cleared int := 0;
  v_missing text[];
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  select coalesce(array_agg(distinct x), '{}') into v_ids
    from (select upper(regexp_replace(trim(i), '\s+', '', 'g')) as x from unnest(coalesce(p_order_ids, '{}')) i) s
   where x <> '';
  if cardinality(v_ids) = 0 then raise exception 'No order IDs in the file'; end if;

  perform set_config('ht.fds_bulk', '1', true);

  select count(*) into v_already from orders
   where not is_deleted and is_fds and upper(order_id) = any(v_ids);

  update orders set is_fds = true
   where not is_deleted and not is_fds and upper(order_id) = any(v_ids);
  get diagnostics v_marked = row_count;

  if p_clear_others then
    update orders set is_fds = false
     where not is_deleted and is_fds and status::text in ('PENDING','RESCHEDULED')
       and not (upper(order_id) = any(v_ids));
    get diagnostics v_cleared = row_count;
  end if;

  select coalesce(array_agg(x order by x), '{}') into v_missing
    from unnest(v_ids) x
   where not exists (select 1 from orders o where not o.is_deleted and upper(o.order_id) = x);

  insert into audit_logs(action, entity_type, entity_id, new_value, actor_id)
  values ('FDS_UPLOAD', 'order', 'fds-upload',
          jsonb_build_object('in_file', cardinality(v_ids), 'marked', v_marked, 'already', v_already,
                             'not_found', cardinality(v_missing), 'cleared', v_cleared), auth.uid());

  perform set_config('ht.fds_bulk', '', true);
  return jsonb_build_object('in_file', cardinality(v_ids), 'marked', v_marked, 'already', v_already,
                            'cleared', v_cleared, 'not_found', to_jsonb(v_missing));
end $$;
revoke execute on function public.mark_fds(text[], boolean) from public, anon;
grant execute on function public.mark_fds(text[], boolean) to authenticated;

-- Dashboard: Total / Normal / FDS for the picked dates (by order date, like the other cards),
-- plus FDS still open on any date (to install first)
create or replace function public.dashboard_fds(p_from date, p_to date)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record; o record;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  select count(*) as total,
         count(*) filter (where is_fds) as fds,
         count(*) filter (where not is_fds) as normal,
         count(*) filter (where is_fds and status::text = 'COMPLETED') as fds_completed
    into r
    from orders where not is_deleted and order_date between p_from and p_to;
  select count(*) as open,
         count(*) filter (where technician_id is null) as unassigned
    into o
    from orders where not is_deleted and is_fds and status::text in ('PENDING','RESCHEDULED');
  return jsonb_build_object('total', r.total, 'normal', r.normal, 'fds', r.fds, 'fds_completed', r.fds_completed,
                            'fds_open', o.open, 'fds_unassigned', o.unassigned);
end $$;
revoke execute on function public.dashboard_fds(date, date) from public, anon;
grant execute on function public.dashboard_fds(date, date) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): NO DUPLICATE ORDER IDs
--  (same as update-2026-12-no-duplicate-orders.sql)
--  Safe to re-run. Run AFTER update-2026-12-fds.sql.
--
--  • Excel / template upload: an ORDER ID already in the app (Installation, Repairs or deleted)
--    is skipped and listed as "duplicate" — it is never added a second time or changed.
--  • The same ORDER ID twice in one file: only the first row is used.
--  • IDs are compared without spaces, case or a leading ' (Excel), so "408-12 34" = "408-1234".
--  • New Order (typed by the office) is also blocked when the ORDER ID exists.
--  • Google Sheet read keeps updating existing orders (status from the sheet), without duplicates.
-- ════════════════════════════════════════════════════════════════════════════

-- comparable form of an order ID
create or replace function public.order_id_key(p text) returns text
language sql immutable as $$ select upper(regexp_replace(coalesce(p, ''), '[\s'']', '', 'g')) $$;
create index if not exists orders_order_id_key_idx on public.orders (public.order_id_key(order_id));

-- any new order (New Order form, upload, API) with an ORDER ID that already exists is refused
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
drop trigger if exists orders_block_duplicate_id on public.orders;
create trigger orders_block_duplicate_id before insert or update of order_id on public.orders
  for each row execute function public.orders_block_duplicate_id();

drop function if exists public.import_orders(jsonb, text, text);

create or replace function public.import_orders(p_rows jsonb, p_filename text default 'upload.xlsx', p_job_type text default 'INSTALLATION',
                                                p_skip_existing boolean default false)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb; v_idx int := 0;
  v_processed int := 0; v_created int := 0; v_updated int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_order_id text; v_name text; v_tech_name text; v_tech_id uuid;
  v_status order_status; v_status_raw text; v_date date; v_exists boolean;
  v_log_id uuid; v_failed int;
  v_type text := case when upper(trim(coalesce(p_job_type, ''))) = 'REPAIR' then 'REPAIR' else 'INSTALLATION' end;
  v_other text;
  v_key text; v_found_id text; v_was_deleted boolean;
  v_seen jsonb := '{}'::jsonb;        -- order ID → first row in this file
  v_skipped int := 0; v_dups jsonb := '[]'::jsonb;
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Invalid file data'; end if;
  if jsonb_array_length(p_rows) = 0 then raise exception 'File has no data rows'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Max 5000 rows per upload'; end if;
  if not pg_try_advisory_xact_lock(hashtext('hitech_order_import')) then
    raise exception 'UPLOAD_LOCKED: Another file is being processed. Please try again in a moment.';
  end if;

  perform set_config('app.bulk_import', 'on', true);   -- skip per-row audit; one summary row below

  for v_row in select value from jsonb_array_elements(p_rows) loop
    v_idx := v_idx + 1;
    begin
      -- same order ID whatever the spaces / case / leading ' from Excel
      v_order_id := nullif(upper(regexp_replace(coalesce(v_row->>'order_id', ''), '[\s'']', '', 'g')), '');
      v_name     := nullif(trim(v_row->>'customer_name'), '');
      if v_order_id is null or v_name is null then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', 'Missing ORDER ID or CUSTOMER NAME');
        continue;
      end if;

      v_key := v_order_id;
      if v_seen ? v_key then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error',
          'Duplicate ORDER ID ' || v_order_id || ' in this file (same as row ' || (v_seen->>v_key) || ') — skipped');
        continue;
      end if;
      v_seen := v_seen || jsonb_build_object(v_key, v_idx + 1);

      v_date := coalesce(nullif(v_row->>'order_date', '')::date, today_ist());
      v_status_raw := upper(nullif(trim(v_row->>'status'), ''));
      -- Amazon / office wording → our status (anything else leaves the status as it is)
      v_status := case regexp_replace(coalesce(v_status_raw, ''), '[^A-Z]', '', 'g')
                    when 'COMPLETED' then 'COMPLETED' when 'PHYSICALLYCOMPLETED' then 'COMPLETED' when 'DONE' then 'COMPLETED' when 'CLOSED' then 'COMPLETED'
                    when 'PENDING' then 'PENDING' when 'NOTSERVICED' then 'PENDING' when 'OPEN' then 'PENDING' when 'NEW' then 'PENDING' when 'ASSIGNED' then 'PENDING'
                    when 'REJECTED' then 'REJECTED' when 'CANCELLED' then 'REJECTED' when 'CANCELED' then 'REJECTED' when 'NOTDONE' then 'REJECTED'
                  end::text::order_status;

      v_tech_id := null;
      v_tech_name := nullif(trim(v_row->>'technician'), '');
      if v_tech_name is not null then
        select id into v_tech_id from technicians
          where deleted_at is null   -- a deleted technician never gets jobs again
            and (upper(tech_code) = upper(replace(v_tech_name, ' ', '')) or lower(name) = lower(v_tech_name))
          order by (upper(tech_code) = upper(replace(v_tech_name, ' ', ''))) desc limit 1;   -- TECHNICIAN column may hold the ID (HT001) or the name
        if v_tech_id is null then
          insert into technicians(name) values (v_tech_name) returning id into v_tech_id;
        end if;
      end if;

      select order_id, job_type, is_deleted into v_found_id, v_other, v_was_deleted
        from orders where order_id_key(order_id) = v_key limit 1;
      v_exists := found;
      -- template / Excel upload: an order ID that is already in the app is never added or changed again
      if v_exists and p_skip_existing then
        v_skipped := v_skipped + 1;
        if jsonb_array_length(v_dups) < 200 then
          v_dups := v_dups || jsonb_build_object('row', v_idx + 1, 'order_id', v_found_id,
            'where', case when v_was_deleted then 'deleted' when v_other = 'REPAIR' then 'Repairs' else 'Installation Orders' end);
        end if;
        continue;
      end if;
      if v_exists then v_order_id := v_found_id; end if;   -- update the row that is already there
      if v_exists and v_other is distinct from v_type then
        v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error',
          'Order ID ' || v_order_id || ' is already in ' || case when v_other = 'REPAIR' then 'Repairs' else 'Orders (installation)' end);
        continue;
      end if;

      insert into orders (order_id, order_date, customer_name, phone_no, service, brand, location, address,
                          pin_code, status, comments, technician_id, assigned_by, modified_by, modified_at, location_url, product_type, source_status,
                          state, vendor_name, job_type)
      values (v_order_id, v_date, v_name,
              nullif(trim(v_row->>'phone_no'), ''), nullif(trim(v_row->>'service'), ''),
              nullif(trim(v_row->>'brand'), ''),    nullif(trim(v_row->>'location'), ''),
              nullif(trim(v_row->>'address'), ''),  nullif(trim(v_row->>'pin_code'), ''),
              coalesce(v_status, 'PENDING'), nullif(trim(v_row->>'comments'), ''),
              v_tech_id, auth.uid(), auth.uid(), now(), nullif(trim(v_row->>'location_url'), ''),
              nullif(trim(v_row->>'product_type'), ''), nullif(trim(v_row->>'status'), ''),
              nullif(trim(v_row->>'state'), ''), nullif(trim(v_row->>'vendor_name'), ''), v_type)
      on conflict (order_id) do update set
        order_date    = excluded.order_date,
        customer_name = excluded.customer_name,
        phone_no      = coalesce(excluded.phone_no, orders.phone_no),
        service       = coalesce(excluded.service,  orders.service),
        brand         = coalesce(excluded.brand,    orders.brand),
        location      = coalesce(excluded.location, orders.location),
        address       = coalesce(excluded.address,  orders.address),
        pin_code      = coalesce(excluded.pin_code, orders.pin_code),
        location_url  = coalesce(excluded.location_url, orders.location_url),
        product_type  = coalesce(excluded.product_type, orders.product_type),
        source_status = coalesce(excluded.source_status, orders.source_status),
        state         = coalesce(excluded.state, orders.state),
        vendor_name   = coalesce(excluded.vendor_name, orders.vendor_name),
        comments      = coalesce(excluded.comments, orders.comments),
        -- Pending: the sheet's status applies. Rescheduled by the office: a re-read keeps it rescheduled
        -- (the sheet still says NOT_SERVICED); only Completed / Rejected from the sheet change it.
        status        = case when orders.status::text = 'PENDING' then coalesce(v_status, orders.status)
                             when orders.status::text = 'RESCHEDULED' and v_status::text in ('COMPLETED','REJECTED') then v_status
                             else orders.status end,
        technician_id = case when orders.status::text in ('PENDING','RESCHEDULED') then coalesce(excluded.technician_id, orders.technician_id) else orders.technician_id end,
        is_deleted    = false;

      if v_exists then v_updated := v_updated + 1; else v_created := v_created + 1; end if;
      v_processed := v_processed + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('row', v_idx + 1, 'error', sqlerrm);
    end;
  end loop;

  v_failed := jsonb_array_length(v_errors);
  insert into upload_logs(filename, upload_type, status, records_processed, records_created, records_updated,
                          records_failed, error_message, uploaded_by)
  values (coalesce(nullif(p_filename, ''), 'upload.xlsx'), 'excel',
          case when v_processed = 0 and v_skipped = 0 then 'FAILED' when v_failed = 0 then 'SUCCESS' else 'PARTIAL' end::upload_status,
          v_processed + v_skipped, v_created, v_updated, v_failed,
          case when v_failed > 0 then left((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 20) s)::text, 4000) end,
          auth.uid())
  returning id into v_log_id;

  insert into audit_logs(action, entity_type, entity_id, new_value, note, actor_id)
  values ('UPLOAD_EXCEL', 'upload', v_log_id::text,
          jsonb_build_object('file', p_filename, 'job_type', v_type, 'processed', v_processed, 'created', v_created,
                             'updated', v_updated, 'failed', v_failed, 'duplicates_skipped', v_skipped),
          case when v_type = 'REPAIR' then 'Repairs ' else '' end || 'Excel upload "' || coalesce(p_filename, '') || '": ' || v_created || ' new, ' || v_updated || ' updated, ' || v_skipped || ' duplicate (skipped), ' || v_failed || ' failed',
          auth.uid());

  return jsonb_build_object('processed', v_processed, 'created', v_created, 'updated', v_updated,
                            'failed', v_failed, 'skipped', v_skipped, 'duplicates', v_dups,
                            'errors', coalesce((select jsonb_agg(e) from (select e from jsonb_array_elements(v_errors) e limit 50) s), '[]'::jsonb));
end $$;
revoke execute on function public.import_orders(jsonb, text, text, boolean) from public, anon;
grant execute on function public.import_orders(jsonb, text, text, boolean) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): OFFICE STAFF ATTENDANCE
--  (same as update-2026-12-attendance.sql)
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


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): PETROL ALLOWANCE PER ORDER, WITH ADMIN APPROVAL
--  (same as update-2026-12-petrol-approval.sql)
--  Safe to re-run. Run AFTER update-2026-12-attendance.sql.
--
--  • Orders → ₹ on an order: office staff ask a petrol allowance for that order's technician.
--    It is PENDING until an admin approves or rejects it (an admin's own request is approved at once).
--  • Only APPROVED amounts reach the technician's net salary (HT Jobs, Technician Payout).
--  • Entries made before this update stay as they were (approved).
-- ════════════════════════════════════════════════════════════════════════════

alter table public.tech_finance add column if not exists status text not null default 'APPROVED';
do $$ begin
  alter table public.tech_finance add constraint tech_finance_status_chk check (status in ('PENDING','APPROVED','REJECTED'));
exception when duplicate_object then null; end $$;
alter table public.tech_finance add column if not exists order_id uuid references public.orders(id) on delete set null;
alter table public.tech_finance add column if not exists decided_by uuid references public.profiles(id) on delete set null;
alter table public.tech_finance add column if not exists decided_at timestamptz;
alter table public.tech_finance add column if not exists reject_reason text;
create index if not exists tech_finance_pending_idx on public.tech_finance (created_at) where status = 'PENDING';
create index if not exists tech_finance_order_idx on public.tech_finance (order_id);

-- technicians see only approved money; office sees everything
drop policy if exists tech_finance_select on public.tech_finance;
create policy tech_finance_select on public.tech_finance for select to authenticated
  using ((select public.is_office()) or (technician_id = (select public.my_technician_id()) and status = 'APPROVED'));

-- Office staff (or admin): ask a petrol allowance for an order's technician
create or replace function public.finance_request(p_order uuid, p_amount numeric, p_note text default null, p_kind text default 'PETROL')
returns public.tech_finance
language plpgsql security definer set search_path = public as $$
declare o orders; r tech_finance; v_admin boolean := is_admin();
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

-- Admin: approve / reject one or more requests
create or replace function public.finance_decide(p_ids uuid[], p_approve boolean, p_reason text default null)
returns int
language plpgsql security definer set search_path = public as $$
declare n int := 0; x record;
begin
  if not is_admin() then raise exception 'Only the admin can approve' using errcode = '42501'; end if;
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

revoke execute on function public.finance_request(uuid, numeric, text, text), public.finance_decide(uuid[], boolean, text) from public, anon;
grant execute on function public.finance_request(uuid, numeric, text, text), public.finance_decide(uuid[], boolean, text) to authenticated;

-- Activity log: a request (pending) reads differently from a direct entry
create or replace function public.tech_finance_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare r tech_finance := coalesce(new, old); v_name text;
begin
  select name into v_name from technicians where id = r.technician_id;
  insert into audit_logs(action, entity_type, entity_id, note, actor_id, order_id)
  values (case when tg_op = 'DELETE' then 'FINANCE_DELETED' when r.status = 'PENDING' then 'FINANCE_REQUESTED' else 'FINANCE_ADDED' end,
          'technician', r.technician_id::text,
          case when r.kind = 'PETROL' then 'Petrol allowance ₹' else 'Salary advance ₹' end || r.amount
            || ' · ' || coalesce(v_name, '') || ' · ' || to_char(r.entry_date, 'DD-MM-YYYY')
            || coalesce(' · order ' || (select order_id from orders where id = r.order_id), '')
            || case when tg_op = 'DELETE' then ' (deleted)' when r.status = 'PENDING' then ' (waiting for approval)' else '' end
            || coalesce(' · ' || nullif(trim(r.note), ''), ''),
          auth.uid(), r.order_id);
  return null;
end $$;

-- HT Jobs salary: only APPROVED petrol / advance
create or replace function public.tech_salary_summary() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_tech uuid := my_technician_id();
  v_cur  date := date_trunc('month', today_ist())::date;
  v_out  jsonb := '{}'::jsonb;
  v_m    date; v_k text; t record; p salary_payments;
  v_petrol numeric; v_adv numeric; v_entries jsonb; v_net numeric;
begin
  if v_tech is null then raise exception 'Only technicians' using errcode = '42501'; end if;
  foreach v_k in array array['prev','cur'] loop
    v_m := case when v_k = 'prev' then (v_cur - interval '1 month')::date else v_cur end;
    select * into t from tech_month_totals(v_tech, v_m);
    select * into p from salary_payments where technician_id = v_tech and month = v_m;
    select coalesce(sum(amount) filter (where kind = 'PETROL'), 0), coalesce(sum(amount) filter (where kind = 'ADVANCE'), 0),
           coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount, 'date', entry_date, 'note',
                    coalesce(note, '') || coalesce(case when note is not null then ' · ' else '' end || 'Order ' || (select order_id from orders where id = tech_finance.order_id), ''))
                              order by entry_date, created_at), '[]'::jsonb)
      into v_petrol, v_adv, v_entries
      from tech_finance
     where technician_id = v_tech and status = 'APPROVED'
       and entry_date >= v_m and entry_date < (v_m + interval '1 month')::date;
    v_net := t.earned - t.collected + v_petrol - v_adv;
    v_out := v_out || jsonb_build_object(v_k, jsonb_build_object(
      'month', v_m, 'jobs', t.jobs, 'earned', t.earned, 'collected', t.collected,
      'installs', t.installs, 'install_earned', t.install_earned,
      'repairs', t.repairs, 'repair_earned', t.repair_earned,
      'petrol', v_petrol, 'advance', v_adv, 'entries', v_entries,
      'net', v_net,
      'paid', p.amount, 'paid_at', p.paid_at,
      'balance', v_net - coalesce(p.amount, 0)));
  end loop;
  return v_out;
end $$;
revoke execute on function public.tech_salary_summary() from public, anon;
grant execute on function public.tech_salary_summary() to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): EDIT / REMOVE / RESUBMIT PETROL REQUESTS
--  (same as update-2026-12-petrol-edit.sql)
--  Safe to re-run. Run AFTER update-2026-12-petrol-approval.sql.
--
--  • The office staff who asked (or an admin) can change the amount / note of a request that is
--    waiting or was rejected. Saving sends it again for approval (an admin's save approves it).
--  • They can also remove a waiting or rejected request. Approved money: only an admin can remove it.
-- ════════════════════════════════════════════════════════════════════════════

create or replace function public.finance_update_request(p_id uuid, p_amount numeric, p_note text default null)
returns public.tech_finance
language plpgsql security definer set search_path = public as $$
declare o tech_finance; r tech_finance; v_admin boolean := is_admin();
begin
  if not is_office() then raise exception 'Not allowed' using errcode = '42501'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter the amount'; end if;
  select * into o from tech_finance where id = p_id;
  if o.id is null then raise exception 'Request not found'; end if;
  if not v_admin and o.created_by is distinct from auth.uid() then raise exception 'Only the person who asked (or the admin) can change it' using errcode = '42501'; end if;
  if o.status = 'APPROVED' and not v_admin then raise exception 'Already approved — ask the admin to change it'; end if;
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
  if not is_admin() then
    if o.created_by is distinct from auth.uid() then raise exception 'Only the person who asked (or the admin) can remove it' using errcode = '42501'; end if;
    if o.status = 'APPROVED' then raise exception 'Already approved — ask the admin to remove it'; end if;
  end if;
  delete from tech_finance where id = p_id;   -- the delete is written to the Activity Log by tech_finance_audit
end $$;

revoke execute on function public.finance_update_request(uuid, numeric, text), public.finance_remove_request(uuid) from public, anon;
grant execute on function public.finance_update_request(uuid, numeric, text), public.finance_remove_request(uuid) to authenticated;

notify pgrst, 'reload schema';


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): ATTENDANCE — LEAVE / HOLIDAY, ADMIN NOT TRACKED
--  (same as update-2026-12-attendance-leave.sql)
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


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): SUPER ADMIN — STEP 1 of 2
--  Supabase → SQL Editor → New query → paste → Run. Then run STEP 2 in a NEW query.
--  (Postgres needs the new role name saved before it can be used, so this is a separate run.)
-- ════════════════════════════════════════════════════════════════════════════
alter type public.user_role add value if not exists 'SUPER_ADMIN';


-- 2. Who is who: Super Admin = all access; Admin and Staff = office staff
create or replace function public.is_office() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text in ('SUPER_ADMIN','ADMIN','STAFF') from profiles where id = auth.uid() and is_active), false)
$$;
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role::text = 'SUPER_ADMIN' from profiles where id = auth.uid() and is_active), false)
$$;

-- 3. Attendance: ADMIN + STAFF are tracked (the Super Admin is not)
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
  if not is_admin() then raise exception 'Only the admin' using errcode = '42501'; end if;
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

insert into audit_logs(action, entity_type, entity_id, note, actor_id)
select 'USER_ROLE_CHANGED', 'user', id::text, 'Role changed to SUPER_ADMIN', null from profiles where role::text = 'SUPER_ADMIN';

notify pgrst, 'reload schema';


-- (Super Admin STEP 2 — final version, replaces the one above)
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


-- ===== update-2026-12-payslips.sql =====
-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): PAYSLIP GENERATOR (office staff + admin)
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
--  Safe to re-run. Run AFTER update-2026-12-super-admin-STEP2.sql.
--
--  • Super Admin only: employee pay details + one payslip per person per month.
--  • Nothing else in the database is changed.
-- ════════════════════════════════════════════════════════════════════════════

-- Employee details printed on the payslip (one row per office login)
create table if not exists public.office_employee_info (
  user_id      uuid primary key references public.profiles(id) on delete cascade,
  emp_code     text,
  designation  text,
  department   text,
  joining_date date,
  pan          text,
  uan          text,
  bank_name    text,
  bank_account text,
  ifsc         text,
  -- default monthly salary lines, copied into a new payslip: [{ "label": "Basic", "amount": 15000 }, …]
  earnings     jsonb not null default '[]'::jsonb,
  deductions   jsonb not null default '[]'::jsonb,
  updated_by   uuid references public.profiles(id) on delete set null,
  updated_at   timestamptz not null default now()
);

create table if not exists public.office_payslips (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.profiles(id) on delete cascade,
  month            date not null,                -- first day of the month
  employee         jsonb not null default '{}'::jsonb,   -- name, code, designation … as printed
  days_in_month    int not null default 30,
  paid_days        numeric(5,1) not null default 0,
  lop_days         numeric(5,1) not null default 0,
  earnings         jsonb not null default '[]'::jsonb,
  deductions       jsonb not null default '[]'::jsonb,
  gross            numeric(12,2) not null default 0,
  total_deductions numeric(12,2) not null default 0,
  net_pay          numeric(12,2) not null default 0,
  pay_date         date,
  note             text,
  created_by       uuid references public.profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_by       uuid references public.profiles(id) on delete set null,
  updated_at       timestamptz not null default now(),
  unique (user_id, month)
);
create index if not exists office_payslips_month_idx on public.office_payslips (month);

alter table public.office_employee_info enable row level security;
alter table public.office_payslips enable row level security;
drop policy if exists office_employee_info_all on public.office_employee_info;
create policy office_employee_info_all on public.office_employee_info for all to authenticated
  using ((select public.is_super_admin())) with check ((select public.is_super_admin()));
drop policy if exists office_payslips_all on public.office_payslips;
create policy office_payslips_all on public.office_payslips for all to authenticated
  using ((select public.is_super_admin())) with check ((select public.is_super_admin()));
grant select, insert, update, delete on public.office_employee_info, public.office_payslips to authenticated;
grant all on public.office_employee_info, public.office_payslips to service_role;

-- Activity log
create or replace function public.office_payslips_audit() returns trigger
language plpgsql security definer set search_path = public as $$
declare r office_payslips := coalesce(new, old);
begin
  insert into audit_logs(action, entity_type, entity_id, note, actor_id)
  values (case tg_op when 'INSERT' then 'PAYSLIP_CREATED' when 'UPDATE' then 'PAYSLIP_UPDATED' else 'PAYSLIP_DELETED' end,
          'payslip', r.id::text,
          coalesce(r.employee->>'name', '') || ' · ' || to_char(r.month, 'Mon YYYY') || ' · net ₹' || r.net_pay,
          auth.uid());
  return null;
end $$;
drop trigger if exists office_payslips_audit on public.office_payslips;
create trigger office_payslips_audit after insert or update or delete on public.office_payslips
  for each row execute function public.office_payslips_audit();

notify pgrst, 'reload schema';
