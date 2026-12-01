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
