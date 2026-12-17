-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): EDIT / REMOVE / RESUBMIT PETROL REQUESTS
--  Run ONCE in: Supabase Dashboard → SQL Editor → New query → paste → Run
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
