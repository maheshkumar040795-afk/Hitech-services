-- Hitech Services — ALL December 2026 updates in one file (tariffs, FDS, no duplicate order IDs).
-- Supabase → SQL Editor → New query → paste everything → Run. Safe to run more than once.


-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): TARIFFS
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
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
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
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
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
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
