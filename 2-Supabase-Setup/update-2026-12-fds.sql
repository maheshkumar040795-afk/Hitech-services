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
