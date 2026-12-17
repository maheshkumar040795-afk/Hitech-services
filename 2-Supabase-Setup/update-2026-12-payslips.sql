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
