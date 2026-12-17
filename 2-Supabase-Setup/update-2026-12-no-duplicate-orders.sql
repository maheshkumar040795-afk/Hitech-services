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
