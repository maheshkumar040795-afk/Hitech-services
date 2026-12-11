-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — fix TODAY's uploaded orders whose date came in month-first
--  (e.g. 11 Dec 2026 saved as 12 Nov 2026). Older orders are NOT touched.
--
--  Supabase → SQL Editor → New query → paste this whole file → Run.
--  It changes only orders uploaded today (India time) whose date, with day and
--  month swapped, falls within the 20 days before today, then lists what it changed.
-- ════════════════════════════════════════════════════════════════════════════

with c as (
  select id, order_date,
         make_date(extract(year from order_date)::int, extract(day from order_date)::int, extract(month from order_date)::int) as fixed_date
    from orders
   where not is_deleted
     and (created_at at time zone 'Asia/Kolkata')::date = (now() at time zone 'Asia/Kolkata')::date
     and extract(day from order_date) <= 12
     and extract(day from order_date) <> extract(month from order_date)
), fixed as (
  update orders o set order_date = c.fixed_date
    from c
   where o.id = c.id
     and c.fixed_date between (now() at time zone 'Asia/Kolkata')::date - 20 and (now() at time zone 'Asia/Kolkata')::date
     and not (c.order_date between (now() at time zone 'Asia/Kolkata')::date - 20 and (now() at time zone 'Asia/Kolkata')::date + 1)
  returning o.order_id, c.order_date as old_date, o.order_date as new_date
)
select order_id, to_char(old_date, 'DD-MM-YYYY') as was, to_char(new_date, 'DD-MM-YYYY') as now_correct
  from fixed order by order_id;
