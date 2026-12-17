-- ════════════════════════════════════════════════════════════════════════════
--  Hitech Services — update (Dec 2026): SUPER ADMIN — STEP 1 of 2
--  Supabase → SQL Editor → New query → paste → Run. Then run STEP 2 in a NEW query.
--  (Postgres needs the new role name saved before it can be used, so this is a separate run.)
-- ════════════════════════════════════════════════════════════════════════════
alter type public.user_role add value if not exists 'SUPER_ADMIN';
