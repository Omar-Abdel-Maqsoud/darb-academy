-- ============================================================================
--  Darb Academy Suite — Supabase schema, security model and RPCs
--  Paste this whole file into Supabase → SQL Editor → New query → Run.
--  Safe to run on a fresh project. Safe to run twice: every object is created
--  with "if not exists" / "create or replace" / "drop policy if exists".
--  It does NOT rely on the dashboard's "grant API access to new tables" option.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Extensions
-- ---------------------------------------------------------------------------
create extension if not exists citext;
create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- 1. Enums (guarded so a second run does not fail)
-- ---------------------------------------------------------------------------
do $$ begin
  create type public.academy_type as enum ('edu', 'sport');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.member_role as enum ('admin', 'accountant', 'teacher');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.attendance_status as enum ('p', 'a', 'l');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.payment_method as enum ('cash', 'vodafone', 'insta', 'bank');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.message_kind as enum ('fees', 'att', 'progress');
exception when duplicate_object then null; end $$;

-- ---------------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------------
create table if not exists public.academies (
  id          uuid primary key default gen_random_uuid(),
  name_ar     text not null default 'أكاديمية النخبة',
  name_en     text not null default 'Elite Academy',
  centre_ar   text not null default 'إدارة الأكاديمية',
  centre_en   text not null default 'Academy Suite',
  type        public.academy_type not null default 'edu',
  version     text not null default '1.0',
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  academy_id  uuid not null references public.academies(id) on delete cascade,
  username    citext not null unique,
  name_ar     text not null default '',
  name_en     text not null default '',
  role        public.member_role not null default 'teacher',
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint profiles_username_format check (username ~ '^[a-z0-9._-]{3,}$')
);

create table if not exists public.groups (
  id              uuid primary key default gen_random_uuid(),
  academy_id      uuid not null references public.academies(id) on delete cascade,
  code            text,
  name_ar         text not null,
  name_en         text not null default '',
  subject_ar      text,
  subject_en      text,
  sport_ar        text,
  sport_en        text,
  coach_ar        text,
  coach_en        text,
  teacher_profile uuid references public.profiles(id) on delete set null,
  days            smallint[] not null default '{}',
  starts_at       time,
  room_ar         text,
  room_en         text,
  birth_year      int,
  fee             numeric(10,2) not null default 0,
  capacity        int not null default 15,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create table if not exists public.students (
  id          uuid primary key default gen_random_uuid(),
  academy_id  uuid not null references public.academies(id) on delete cascade,
  group_id    uuid references public.groups(id) on delete set null,
  name_ar     text not null,
  name_en     text not null default '',
  parent_ar   text,
  parent_en   text,
  phone       text,
  grade_ar    text,
  grade_en    text,
  joined_on   date not null default current_date,
  fee         numeric(10,2) not null default 0,
  assess      int,
  female      boolean not null default false,
  note        text,
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.attendance_sessions (
  id           uuid primary key default gen_random_uuid(),
  academy_id   uuid not null references public.academies(id) on delete cascade,
  group_id     uuid not null references public.groups(id) on delete cascade,
  session_date date not null,
  saved        boolean not null default false,
  saved_at     time,
  created_by   uuid references public.profiles(id) on delete set null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (group_id, session_date)
);

create table if not exists public.attendance_marks (
  session_id  uuid not null references public.attendance_sessions(id) on delete cascade,
  student_id  uuid not null references public.students(id) on delete cascade,
  academy_id  uuid not null references public.academies(id) on delete cascade,
  status      public.attendance_status not null,
  marked_by   uuid references public.profiles(id) on delete set null,
  marked_at   timestamptz not null default now(),
  primary key (session_id, student_id)
);

create table if not exists public.fee_periods (
  id          uuid primary key default gen_random_uuid(),
  academy_id  uuid not null references public.academies(id) on delete cascade,
  student_id  uuid not null references public.students(id) on delete cascade,
  period      date not null,
  amount      numeric(10,2) not null default 0,
  due_on      date not null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (student_id, period)
);

create table if not exists public.payments (
  id            uuid primary key default gen_random_uuid(),
  academy_id    uuid not null references public.academies(id) on delete cascade,
  student_id    uuid not null references public.students(id) on delete cascade,
  fee_period_id uuid references public.fee_periods(id) on delete set null,
  amount        numeric(10,2) not null check (amount > 0),
  method        public.payment_method not null default 'cash',
  note          text,
  paid_at       timestamptz not null default now(),
  created_by    uuid references public.profiles(id) on delete set null,
  created_at    timestamptz not null default now()
);

create table if not exists public.message_templates (
  id          uuid primary key default gen_random_uuid(),
  academy_id  uuid not null references public.academies(id) on delete cascade,
  kind        public.message_kind not null,
  lang        text not null default 'ar' check (lang in ('ar', 'en')),
  body        text not null,
  updated_at  timestamptz not null default now(),
  unique (academy_id, kind, lang)
);

create table if not exists public.message_sends (
  id          uuid primary key default gen_random_uuid(),
  academy_id  uuid not null references public.academies(id) on delete cascade,
  student_id  uuid not null references public.students(id) on delete cascade,
  template_id uuid references public.message_templates(id) on delete set null,
  lang        text not null default 'ar' check (lang in ('ar', 'en')),
  body        text not null,
  channel     text not null default 'whatsapp' check (channel in ('whatsapp', 'copy')),
  sent_by     uuid references public.profiles(id) on delete set null,
  sent_at     timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 3. Indexes
-- ---------------------------------------------------------------------------
create index if not exists idx_profiles_academy        on public.profiles (academy_id);
create index if not exists idx_groups_academy          on public.groups (academy_id);
create index if not exists idx_students_academy        on public.students (academy_id);
create index if not exists idx_students_group          on public.students (group_id);
create index if not exists idx_att_sessions_academy    on public.attendance_sessions (academy_id, session_date);
create index if not exists idx_att_marks_academy       on public.attendance_marks (academy_id);
create index if not exists idx_fee_periods_academy     on public.fee_periods (academy_id, period);
create index if not exists idx_payments_academy        on public.payments (academy_id, paid_at desc);
create index if not exists idx_payments_student        on public.payments (student_id);
create index if not exists idx_message_sends_academy   on public.message_sends (academy_id, sent_at desc);

-- ---------------------------------------------------------------------------
-- 4. updated_at trigger
-- ---------------------------------------------------------------------------
create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['academies','profiles','groups','students',
                            'attendance_sessions','fee_periods','message_templates']
  loop
    execute format('drop trigger if exists trg_%1$s_updated on public.%1$s', t);
    execute format('create trigger trg_%1$s_updated before update on public.%1$s
                    for each row execute function public.set_updated_at()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Balance view (RLS of the underlying tables is honoured)
--    security_invoker needs PostgreSQL 15+. Supabase projects are 15 or 16,
--    so this is fine; on 14 the statement errors and should be reported, not
--    worked around — without it the view would bypass RLS across academies.
-- ---------------------------------------------------------------------------
create or replace view public.v_student_balance
with (security_invoker = true) as
select
  fp.academy_id,
  fp.student_id,
  fp.id                              as fee_period_id,
  fp.period,
  fp.amount,
  fp.due_on,
  coalesce(sum(p.amount), 0)::numeric(10,2) as paid,
  (fp.amount - coalesce(sum(p.amount), 0))::numeric(10,2) as balance
from public.fee_periods fp
left join public.payments p on p.fee_period_id = fp.id
group by fp.academy_id, fp.student_id, fp.id, fp.period, fp.amount, fp.due_on;

-- ---------------------------------------------------------------------------
-- 6. Helper functions (security definer: they must read profiles without
--    tripping over the profiles policies, which would recurse)
-- ---------------------------------------------------------------------------
create or replace function public.current_academy()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select academy_id from public.profiles where id = auth.uid() and active
$$;

create or replace function public.auth_role()
returns public.member_role
language sql
stable
security definer
set search_path = public
as $$
  select role from public.profiles where id = auth.uid() and active
$$;

create or replace function public.has_perm(p text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select case public.auth_role()
    when 'admin' then p in ('students.add','groups.add','att.edit','fees.view',
                            'fees.edit','export','users.manage')
    when 'accountant' then p in ('fees.view','fees.edit','export')
    when 'teacher' then p in ('att.edit')
    else false
  end
$$;

-- ---------------------------------------------------------------------------
-- 7. Row level security
-- ---------------------------------------------------------------------------
alter table public.academies           enable row level security;
alter table public.profiles            enable row level security;
alter table public.groups              enable row level security;
alter table public.students            enable row level security;
alter table public.attendance_sessions enable row level security;
alter table public.attendance_marks    enable row level security;
alter table public.fee_periods         enable row level security;
alter table public.payments            enable row level security;
alter table public.message_templates   enable row level security;
alter table public.message_sends       enable row level security;

-- academies ------------------------------------------------------------------
drop policy if exists academies_select on public.academies;
create policy academies_select on public.academies
  for select to authenticated
  using (id = public.current_academy());

drop policy if exists academies_update on public.academies;
create policy academies_update on public.academies
  for update to authenticated
  using (id = public.current_academy() and public.has_perm('users.manage'))
  with check (id = public.current_academy() and public.has_perm('users.manage'));

-- profiles -------------------------------------------------------------------
drop policy if exists profiles_select_self on public.profiles;
create policy profiles_select_self on public.profiles
  for select to authenticated
  using (id = auth.uid());

drop policy if exists profiles_select_admin on public.profiles;
create policy profiles_select_admin on public.profiles
  for select to authenticated
  using (academy_id = public.current_academy() and public.has_perm('users.manage'));

drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self on public.profiles
  for update to authenticated
  using (id = auth.uid())
  with check (id = auth.uid() and role = public.auth_role() and academy_id = public.current_academy());

drop policy if exists profiles_update_admin on public.profiles;
create policy profiles_update_admin on public.profiles
  for update to authenticated
  using (academy_id = public.current_academy() and public.has_perm('users.manage'))
  with check (academy_id = public.current_academy() and public.has_perm('users.manage'));

drop policy if exists profiles_delete_admin on public.profiles;
create policy profiles_delete_admin on public.profiles
  for delete to authenticated
  using (academy_id = public.current_academy()
         and public.has_perm('users.manage')
         and id <> auth.uid());

-- groups ---------------------------------------------------------------------
drop policy if exists groups_select on public.groups;
create policy groups_select on public.groups
  for select to authenticated
  using (academy_id = public.current_academy());

drop policy if exists groups_insert on public.groups;
create policy groups_insert on public.groups
  for insert to authenticated
  with check (academy_id = public.current_academy() and public.has_perm('groups.add'));

drop policy if exists groups_update on public.groups;
create policy groups_update on public.groups
  for update to authenticated
  using (academy_id = public.current_academy() and public.has_perm('groups.add'))
  with check (academy_id = public.current_academy() and public.has_perm('groups.add'));

drop policy if exists groups_delete on public.groups;
create policy groups_delete on public.groups
  for delete to authenticated
  using (academy_id = public.current_academy() and public.has_perm('groups.add'));

-- students -------------------------------------------------------------------
drop policy if exists students_select on public.students;
create policy students_select on public.students
  for select to authenticated
  using (academy_id = public.current_academy());

drop policy if exists students_insert on public.students;
create policy students_insert on public.students
  for insert to authenticated
  with check (academy_id = public.current_academy() and public.has_perm('students.add'));

drop policy if exists students_update on public.students;
create policy students_update on public.students
  for update to authenticated
  using (academy_id = public.current_academy() and public.has_perm('students.add'))
  with check (academy_id = public.current_academy() and public.has_perm('students.add'));

drop policy if exists students_delete on public.students;
create policy students_delete on public.students
  for delete to authenticated
  using (academy_id = public.current_academy() and public.has_perm('students.add'));

-- attendance -----------------------------------------------------------------
drop policy if exists att_sessions_all on public.attendance_sessions;
create policy att_sessions_all on public.attendance_sessions
  for all to authenticated
  using (academy_id = public.current_academy() and public.has_perm('att.edit'))
  with check (academy_id = public.current_academy() and public.has_perm('att.edit'));

drop policy if exists att_marks_all on public.attendance_marks;
create policy att_marks_all on public.attendance_marks
  for all to authenticated
  using (academy_id = public.current_academy() and public.has_perm('att.edit'))
  with check (academy_id = public.current_academy() and public.has_perm('att.edit'));

-- fees -----------------------------------------------------------------------
drop policy if exists fee_periods_select on public.fee_periods;
create policy fee_periods_select on public.fee_periods
  for select to authenticated
  using (academy_id = public.current_academy() and public.has_perm('fees.view'));

drop policy if exists fee_periods_write on public.fee_periods;
create policy fee_periods_write on public.fee_periods
  for all to authenticated
  using (academy_id = public.current_academy() and public.has_perm('fees.edit'))
  with check (academy_id = public.current_academy() and public.has_perm('fees.edit'));

drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments
  for select to authenticated
  using (academy_id = public.current_academy() and public.has_perm('fees.view'));

drop policy if exists payments_write on public.payments;
create policy payments_write on public.payments
  for all to authenticated
  using (academy_id = public.current_academy() and public.has_perm('fees.edit'))
  with check (academy_id = public.current_academy() and public.has_perm('fees.edit'));

-- messages -------------------------------------------------------------------
drop policy if exists templates_select on public.message_templates;
create policy templates_select on public.message_templates
  for select to authenticated
  using (academy_id = public.current_academy());

drop policy if exists templates_write on public.message_templates;
create policy templates_write on public.message_templates
  for all to authenticated
  using (academy_id = public.current_academy() and public.has_perm('users.manage'))
  with check (academy_id = public.current_academy() and public.has_perm('users.manage'));

drop policy if exists sends_select on public.message_sends;
create policy sends_select on public.message_sends
  for select to authenticated
  using (academy_id = public.current_academy());

drop policy if exists sends_insert on public.message_sends;
create policy sends_insert on public.message_sends
  for insert to authenticated
  with check (academy_id = public.current_academy()
              and public.auth_role() in ('admin','accountant','teacher'));

-- ---------------------------------------------------------------------------
-- 8. RPCs
-- ---------------------------------------------------------------------------

-- Username → email, used by the sign-in screen before auth.signInWithPassword.
-- Returns null for an unknown username so the UI can show one generic error.
create or replace function public.login_email(p_username text)
returns text
language sql
stable
security definer
set search_path = public
as $$
  select u.email
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.username = lower(trim(p_username))
    and p.active
  limit 1
$$;

-- First sign-up: creates the academy and the caller's admin profile in one
-- transaction. Refuses if the caller already has a profile or the username is
-- taken, so it cannot be used to join or hijack an existing academy.
create or replace function public.bootstrap_academy(
  p_name_ar    text,
  p_name_en    text,
  p_centre_ar  text,
  p_centre_en  text,
  p_type       text,
  p_username   text,
  p_full_ar    text,
  p_full_en    text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_username citext := lower(trim(p_username));
  v_academy  uuid;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;

  if exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'this account already belongs to an academy';
  end if;

  if v_username is null or v_username !~ '^[a-z0-9._-]{3,}$' then
    raise exception 'invalid username';
  end if;

  if exists (select 1 from public.profiles where username = v_username) then
    raise exception 'username already taken';
  end if;

  insert into public.academies (name_ar, name_en, centre_ar, centre_en, type)
  values (
    coalesce(nullif(trim(p_name_ar), ''), 'أكاديمية النخبة'),
    coalesce(nullif(trim(p_name_en), ''), 'Elite Academy'),
    coalesce(nullif(trim(p_centre_ar), ''), 'إدارة الأكاديمية'),
    coalesce(nullif(trim(p_centre_en), ''), 'Academy Suite'),
    case when p_type = 'sport' then 'sport'::public.academy_type
         else 'edu'::public.academy_type end
  )
  returning id into v_academy;

  insert into public.profiles (id, academy_id, username, name_ar, name_en, role)
  values (v_uid, v_academy, v_username,
          coalesce(nullif(trim(p_full_ar), ''), v_username::text),
          coalesce(nullif(trim(p_full_en), ''), v_username::text),
          'admin');

  return v_academy;
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Grants (explicit — nothing depends on dashboard defaults)
-- ---------------------------------------------------------------------------
grant usage on schema public to anon, authenticated;

-- data tables: signed-in users only; RLS decides which rows
revoke all on all tables in schema public from anon;
grant select, insert, update, delete on all tables in schema public to authenticated;

-- helper + RPC functions: nobody but signed-in users may call these
revoke all on function public.current_academy() from public, anon;
revoke all on function public.auth_role()       from public, anon;
revoke all on function public.has_perm(text)    from public, anon;
revoke all on function public.bootstrap_academy(text,text,text,text,text,text,text,text) from public, anon;

grant execute on function public.current_academy() to authenticated;
grant execute on function public.auth_role()    to authenticated;
grant execute on function public.has_perm(text)    to authenticated;
grant execute on function public.bootstrap_academy(text,text,text,text,text,text,text,text) to authenticated;

-- login_email is the one function anon must be able to call: it runs before
-- the user has a session. It returns only an email address for a known
-- username, never any academy data.
grant execute on function public.login_email(text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 10. What should exist afterwards — run these checks if anything looks wrong
-- ---------------------------------------------------------------------------
-- Tables (expect 10):
--   select count(*) from information_schema.tables
--    where table_schema = 'public' and table_type = 'BASE TABLE';
--
--   academies, profiles, groups, students, attendance_sessions,
--   attendance_marks, fee_periods, payments, message_templates, message_sends
--
-- Views (expect 1):  v_student_balance
-- Enums (expect 5):  academy_type, member_role, attendance_status,
--                    payment_method, message_kind
-- Functions (expect 6):
--   current_academy(), auth_role(), has_perm(text), login_email(text),
--   bootstrap_academy(text,text,text,text,text,text,text,text), set_updated_at()
--
-- RLS on every table (expect rowsecurity = true for all 10):
--   select tablename, rowsecurity from pg_tables where schemaname = 'public' order by 1;
--
-- Policies (expect 25):
--   select count(*) from pg_policies where schemaname = 'public';
--
-- The two RPCs are callable:
--   select public.login_email('admin');        -- returns null until a profile exists
--   select public.current_academy();           -- returns null while signed out
--   select public.auth_role();                 -- returns null while signed out
--
-- If the script stops early, the error names the object; fix and re-run the
-- whole file — every statement is safe to repeat.
