-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): PETROL ALLOWANCE PER ORDER, WITH ADMIN APPROVAL
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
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
