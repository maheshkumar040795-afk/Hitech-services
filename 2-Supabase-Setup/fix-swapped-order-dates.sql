-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — ONE-TIME FIX: order dates uploaded with day and month swapped
--  (an Excel DATE of 04/12/2026 = 4 Dec was saved as 12 Apr).
--
--  Supabase → SQL Editor. Run STEP 1 first and check the list. Run STEP 2 only if the list is right.
--  An order is treated as swapped when its date with day and month swapped falls within the
--  15 days before it was uploaded, and its saved date does not.
-- ════════════════════════════════════════════════════════════════════════════

-- STEP 1 — preview: which orders would change
with c as (
  select id, order_id, customer_name, order_date,
         make_date(extract(year from order_date)::int, extract(day from order_date)::int, extract(month from order_date)::int) as fixed_date,
         (created_at at time zone 'Asia/Kolkata')::date as uploaded_on
    from orders
   where not is_deleted
     and extract(day from order_date) <= 12
     and extract(day from order_date) <> extract(month from order_date)
)
select order_id, customer_name,
       to_char(order_date, 'DD-MM-YYYY') as saved_date,
       to_char(fixed_date, 'DD-MM-YYYY') as correct_date,
       to_char(uploaded_on, 'DD-MM-YYYY') as uploaded_on
  from c
 where fixed_date between uploaded_on - 15 and uploaded_on
   and not (order_date between uploaded_on - 15 and uploaded_on)
 order by uploaded_on desc, order_id;

-- STEP 2 — fix them (remove the two dashes at the start of each line below, then Run)
-- with c as (
--   select id, order_date,
--          make_date(extract(year from order_date)::int, extract(day from order_date)::int, extract(month from order_date)::int) as fixed_date,
--          (created_at at time zone 'Asia/Kolkata')::date as uploaded_on
--     from orders
--    where not is_deleted
--      and extract(day from order_date) <= 12
--      and extract(day from order_date) <> extract(month from order_date)
-- )
-- update orders o set order_date = c.fixed_date
--   from c
--  where o.id = c.id
--    and c.fixed_date between c.uploaded_on - 15 and c.uploaded_on
--    and not (c.order_date between c.uploaded_on - 15 and c.uploaded_on);
