-- ============================================================================
--  Darb — operator layer + client-controlled support access
--  v1.5: an operator can exist with no academy (profiles.academy_id nullable)
--  Run AFTER darb-supabase-schema.sql and darb-supabase-academy-slugs.sql.
--  Safe to run twice (idempotent).
--  Full file: it replaces the earlier operator file completely.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. the operator flag
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists is_operator boolean not null default false;

-- a signed-in user must not be able to promote themselves: table-level UPDATE
-- is replaced by a column list that leaves is_operator out. Only the
-- security-definer functions below (running as the owner) can set it.
revoke update on public.profiles from authenticated;
grant update (name_ar, name_en, role, active) on public.profiles to authenticated;

-- an operator is not welded to an academy: a profile may exist without one.
-- Every RLS rule compares academy_id = current_academy(), and NULL never equals
-- NULL, so a profile with no academy matches no client row anywhere.
alter table public.profiles alter column academy_id drop not null;

-- ---------------------------------------------------------------------------
-- 2. operator sign-up: a profile with no academy
--    The app creates the auth user first, as <username>@operator.darb.local.
--    Academy accounts live on a different domain (<slug>.<username>@darb.local),
--    so an operator username can never collide with an academy account.
--    Only possible while the system has no operator yet, so nobody can hand
--    themselves the flag later.
-- ---------------------------------------------------------------------------
create or replace function public.bootstrap_operator(
  p_username text,
  p_full_ar  text,
  p_full_en  text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_username citext := lower(trim(p_username));
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'this account already has a profile';
  end if;
  if exists (select 1 from public.profiles where is_operator) then
    raise exception 'an operator already exists' using errcode = '42501';
  end if;
  if v_username is null or v_username !~ '^[a-z0-9._-]{3,}$' then raise exception 'invalid username'; end if;
  if exists (select 1 from public.profiles where username = v_username) then
    raise exception 'username already taken';
  end if;

  insert into public.profiles (id, academy_id, username, name_ar, name_en, role, is_operator)
  values (v_uid, null, v_username,
          coalesce(nullif(trim(p_full_ar), ''), v_username::text),
          coalesce(nullif(trim(p_full_en), ''), v_username::text),
          'admin', true);

  return v_uid;
end;
$$;

revoke all on function public.bootstrap_operator(text,text,text) from public, anon;
grant execute on function public.bootstrap_operator(text,text,text) to authenticated;

-- the app asks this before showing the first-run screen. It answers one
-- question: has this system been claimed by an operator yet?
create or replace function public.public_setup_open()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select not exists (select 1 from public.profiles where is_operator)
$$;

revoke all on function public.public_setup_open() from public;
grant execute on function public.public_setup_open() to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2a. academy sign-up. It no longer makes the caller an operator: operator
--     status comes only from bootstrap_operator (or the explicit statement in
--     2b). An academy-first install can still claim the system later, because
--     bootstrap_operator only checks that no operator exists.
-- ---------------------------------------------------------------------------
create or replace function public.bootstrap_academy(
  p_name_ar    text,
  p_name_en    text,
  p_centre_ar  text,
  p_centre_en  text,
  p_type       text,
  p_slug       text,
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
  v_slug     citext := lower(trim(p_slug));
  v_academy  uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'this account already belongs to an academy';
  end if;
  if v_slug is null or v_slug !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' then raise exception 'invalid slug'; end if;
  if exists (select 1 from public.academies where slug = v_slug) then raise exception 'slug already taken'; end if;
  if v_username is null or v_username !~ '^[a-z0-9._-]{3,}$' then raise exception 'invalid username'; end if;

  insert into public.academies (slug, name_ar, name_en, centre_ar, centre_en, type)
  values (
    v_slug,
    coalesce(nullif(trim(p_name_ar), ''), 'أكاديمية النخبة'),
    coalesce(nullif(trim(p_name_en), ''), 'Elite Academy'),
    coalesce(nullif(trim(p_centre_ar), ''), 'إدارة الأكاديمية'),
    coalesce(nullif(trim(p_centre_en), ''), 'Academy Suite'),
    case when p_type in ('sport','academy') then p_type::public.academy_type
         else 'edu'::public.academy_type end
  )
  returning id into v_academy;

  insert into public.profiles (id, academy_id, username, name_ar, name_en, role, is_operator)
  values (v_uid, v_academy, v_username,
          coalesce(nullif(trim(p_full_ar), ''), v_username::text),
          coalesce(nullif(trim(p_full_en), ''), v_username::text),
          'admin', false);

  return v_academy;
end;
$$;

revoke all on function public.bootstrap_academy(text,text,text,text,text,text,text,text,text) from public, anon;
grant execute on function public.bootstrap_academy(text,text,text,text,text,text,text,text,text) to authenticated;

-- ---------------------------------------------------------------------------
-- 2b. ONLY IF you already have an account and want it to be the operator.
--     This is deliberately left commented out: run by accident on a project
--     that already has client academies, it would promote a client's admin.
--     Replace the username, then run it once, while signed in as the owner in
--     the SQL Editor (the editor runs as the table owner, so RLS does not apply).
--
--   update public.profiles set is_operator = true, academy_id = null
--    where username = 'YOUR_USERNAME_HERE'
--      and not exists (select 1 from public.profiles where is_operator);
--
--     Setting academy_id = null is what detaches the operator from the academy
--     it was forced to create. Do it in this order if you also want to remove
--     that empty academy: detach first, then delete, because the foreign key
--     cascades:
--
--   update public.profiles set academy_id = null where username = 'YOUR_USERNAME_HERE';
--   delete from public.academies where slug = 'the-slug-you-created' and id not in
--     (select academy_id from public.profiles where academy_id is not null);

-- ---------------------------------------------------------------------------
-- 3. operator creates an academy for a client
--    The client's auth user is created by the app; this function only checks
--    that the caller is the operator and then writes the academy + admin row.
-- ---------------------------------------------------------------------------
drop function if exists public.operator_create_academy(text,text,text,text,text,text,uuid);

create or replace function public.operator_create_academy(
  p_name_ar  text,
  p_name_en  text,
  p_slug     text,
  p_username text,
  p_full_ar  text,
  p_full_en  text,
  p_user_id  uuid,
  p_type     text default 'edu'
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_slug     citext := lower(trim(p_slug));
  v_username citext := lower(trim(p_username));
  v_academy  uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_user_id is null or not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'user does not exist';
  end if;
  if exists (select 1 from public.profiles where id = p_user_id) then
    raise exception 'user already belongs to an academy';
  end if;
  if v_slug is null or v_slug !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' then raise exception 'invalid slug'; end if;
  if exists (select 1 from public.academies where slug = v_slug) then raise exception 'slug already taken'; end if;
  if v_username is null or v_username !~ '^[a-z0-9._-]{3,}$' then raise exception 'invalid username'; end if;

  insert into public.academies (slug, name_ar, name_en, centre_ar, centre_en, type)
  values (
    v_slug,
    coalesce(nullif(trim(p_name_ar), ''), v_username::text),
    coalesce(nullif(trim(p_name_en), ''), coalesce(nullif(trim(p_name_ar), ''), v_username::text)),
    'إدارة الأكاديمية', 'Academy Suite',
    case when p_type in ('sport','academy') then p_type::public.academy_type
         else 'edu'::public.academy_type end
  )
  returning id into v_academy;

  insert into public.profiles (id, academy_id, username, name_ar, name_en, role, is_operator)
  values (p_user_id, v_academy, v_username,
          coalesce(nullif(trim(p_full_ar), ''), v_username::text),
          coalesce(nullif(trim(p_full_en), ''), coalesce(nullif(trim(p_full_ar), ''), v_username::text)),
          'admin', false);

  return v_academy;
end;
$$;

revoke all on function public.operator_create_academy(text,text,text,text,text,text,uuid,text) from public, anon;
grant execute on function public.operator_create_academy(text,text,text,text,text,text,uuid,text) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. support access: the client's admin grants, the operator reads
--    One row per academy. Active = not revoked and not expired.
-- ---------------------------------------------------------------------------
create table if not exists public.support_grants (
  academy_id  uuid primary key references public.academies(id) on delete cascade,
  granted_by  uuid references auth.users(id) on delete set null,
  granted_at  timestamptz not null default now(),
  expires_at  timestamptz not null,
  revoked_at  timestamptz
);

alter table public.support_grants enable row level security;
revoke all on public.support_grants from anon, authenticated;
-- no policies on purpose: every read and write goes through the functions below

-- the audit trail the client can read: one row per grant, revoke, or view
create table if not exists public.support_audit (
  id         bigint generated always as identity primary key,
  academy_id uuid not null references public.academies(id) on delete cascade,
  actor_id   uuid,
  actor_name text not null default '',
  action     text not null check (action in ('grant','revoke','view')),
  screen     text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists support_audit_academy_idx
  on public.support_audit (academy_id, created_at desc);

alter table public.support_audit enable row level security;
revoke all on public.support_audit from anon, authenticated;
-- no policies: the client reads it through support_audit_list()

-- ---------------------------------------------------------------------------
-- 4a. internal helper: is support access live for this academy right now?
-- ---------------------------------------------------------------------------
create or replace function public.support_active(p_academy uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.support_grants g
     where g.academy_id = p_academy
       and g.revoked_at is null
       and g.expires_at > now()
  )
$$;

revoke all on function public.support_active(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4b. the client's own view of the switch (any member of the academy)
-- ---------------------------------------------------------------------------
create or replace function public.support_grant()
returns table (active boolean, granted_at timestamptz, expires_at timestamptz, seconds_left integer)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_academy uuid := public.current_academy();
begin
  if v_academy is null then raise exception 'not authenticated'; end if;
  return query
    select (g.revoked_at is null and g.expires_at > now()),
           g.granted_at,
           g.expires_at,
           greatest(0, floor(extract(epoch from (g.expires_at - now())))::int)
      from public.support_grants g
     where g.academy_id = v_academy;
  if not found then
    return query select false, null::timestamptz, null::timestamptz, 0;
  end if;
end;
$$;

revoke all on function public.support_grant() from public, anon;
grant execute on function public.support_grant() to authenticated;

-- ---------------------------------------------------------------------------
-- 4c. turn the switch on (24 hours) or off (immediately) — academy admin only
-- ---------------------------------------------------------------------------
create or replace function public.support_set(p_on boolean)
returns table (active boolean, granted_at timestamptz, expires_at timestamptz, seconds_left integer)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_academy uuid := public.current_academy();
  v_name    text;
begin
  if v_academy is null then raise exception 'not authenticated'; end if;
  if not public.has_perm('users.manage') then
    raise exception 'academy admin only' using errcode = '42501';
  end if;

  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_name
    from public.profiles p where p.id = auth.uid();

  if p_on then
    insert into public.support_grants (academy_id, granted_by, granted_at, expires_at, revoked_at)
    values (v_academy, auth.uid(), now(), now() + interval '24 hours', null)
    on conflict (academy_id) do update
       set granted_by = auth.uid(),
           granted_at = now(),
           expires_at = now() + interval '24 hours',
           revoked_at = null;
    insert into public.support_audit (academy_id, actor_id, actor_name, action, screen)
    values (v_academy, auth.uid(), coalesce(v_name, ''), 'grant', 'settings');
  else
    update public.support_grants
       set revoked_at = now()
     where academy_id = v_academy and revoked_at is null;
    insert into public.support_audit (academy_id, actor_id, actor_name, action, screen)
    values (v_academy, auth.uid(), coalesce(v_name, ''), 'revoke', 'settings');
  end if;

  return query select * from public.support_grant();
end;
$$;

revoke all on function public.support_set(boolean) from public, anon;
grant execute on function public.support_set(boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 4d. what the client's admin can see: every access to their academy
-- ---------------------------------------------------------------------------
create or replace function public.support_audit_list(p_limit integer default 100)
returns table (id bigint, action text, screen text, actor_name text, created_at timestamptz)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_academy uuid := public.current_academy();
begin
  if v_academy is null then raise exception 'not authenticated'; end if;
  if not public.has_perm('users.manage') then
    raise exception 'academy admin only' using errcode = '42501';
  end if;
  return query
    select a.id, a.action, a.screen, a.actor_name, a.created_at
      from public.support_audit a
     where a.academy_id = v_academy
     order by a.created_at desc
     limit greatest(1, least(coalesce(p_limit, 100), 200));
end;
$$;

revoke all on function public.support_audit_list(integer) from public, anon;
grant execute on function public.support_audit_list(integer) to authenticated;

-- ---------------------------------------------------------------------------
-- 5. operator overview — counts and support status only, never row data
--    Returns nothing at all unless the caller is the operator.
--    Dropped first because the return type changed from the earlier version.
-- ---------------------------------------------------------------------------
drop function if exists public.operator_academies();

create or replace function public.operator_academies()
returns table (
  id uuid, slug text, name_ar text, name_en text, created_at timestamptz,
  staff_count bigint, student_count bigint,
  support_active boolean, support_expires_at timestamptz,
  type text
)
language sql
stable
security definer
set search_path = public
as $$
  select a.id, a.slug::text, a.name_ar, a.name_en, a.created_at,
         (select count(*) from public.profiles p where p.academy_id = a.id) as staff_count,
         (select count(*) from public.students s where s.academy_id = a.id) as student_count,
         coalesce(g.revoked_at is null and g.expires_at > now(), false) as support_active,
         case when g.revoked_at is null and g.expires_at > now() then g.expires_at else null end
           as support_expires_at,
         a.type::text as type
    from public.academies a
    left join public.support_grants g on g.academy_id = a.id
   where exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator)
   order by a.created_at desc
$$;

revoke all on function public.operator_academies() from public, anon;
grant execute on function public.operator_academies() to authenticated;

-- ---------------------------------------------------------------------------
-- 6. the support view itself — read-only, and only while the grant is live
--    One call = one audit row. No function here writes client data.
-- ---------------------------------------------------------------------------
create or replace function public.operator_support_data(p_academy uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid     uuid := auth.uid();
  v_exp     timestamptz;
  v_academy jsonb;
  v_name    text;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;

  select g.expires_at into v_exp
    from public.support_grants g
   where g.academy_id = p_academy
     and g.revoked_at is null
     and g.expires_at > now();

  if v_exp is null then
    raise exception 'support access is off for this academy' using errcode = '42501';
  end if;

  select jsonb_build_object('id', a.id, 'slug', a.slug::text,
                            'name_ar', a.name_ar, 'name_en', a.name_en)
    into v_academy
    from public.academies a where a.id = p_academy;

  if v_academy is null then raise exception 'academy not found'; end if;

  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_name
    from public.profiles p where p.id = v_uid;

  insert into public.support_audit (academy_id, actor_id, actor_name, action, screen)
  values (p_academy, v_uid, coalesce(v_name, ''), 'view', 'support');

  return jsonb_build_object(
    'academy', v_academy,
    'expires_at', v_exp,
    'seconds_left', greatest(0, floor(extract(epoch from (v_exp - now())))::int),
    'students', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', s.id, 'name_ar', s.name_ar, 'name_en', s.name_en,
               'phone', s.phone, 'fee', s.fee, 'grade_ar', s.grade_ar,
               'group_id', s.group_id, 'joined_on', s.joined_on) order by s.name_ar)
        from public.students s where s.academy_id = p_academy), '[]'::jsonb),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', g.id, 'code', g.code, 'name_ar', g.name_ar, 'name_en', g.name_en,
               'fee', g.fee, 'capacity', g.capacity, 'days', g.days) order by g.name_ar)
        from public.groups g where g.academy_id = p_academy), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.operator_support_data(uuid) from public, anon;
grant execute on function public.operator_support_data(uuid) to authenticated;


-- ---------------------------------------------------------------------------
-- 8. academy type: academy | centre (edu) | sports
--    'edu' is the educational centre wording, 'academy' the educational
--    academy wording, 'sport' the sports one. Adding the value is additive:
--    existing rows keep whatever they already have.
-- ---------------------------------------------------------------------------
alter type public.academy_type add value if not exists 'academy';

-- ---------------------------------------------------------------------------
-- 9. academy admin resets a staff password
--    This writes auth.users.encrypted_password directly, the way Supabase
--    itself stores a bcrypt hash. It is the only way to do this from the app
--    with the publishable key. Read the warning at the bottom of this file.
-- ---------------------------------------------------------------------------
create extension if not exists pgcrypto with schema extensions;

create or replace function public.admin_set_staff_password(p_user_id uuid, p_password text)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_uid     uuid := auth.uid();
  v_academy uuid := public.current_academy();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if v_academy is null then raise exception 'not an academy account' using errcode = '42501'; end if;
  if not public.has_perm('users.manage') then raise exception 'admin only' using errcode = '42501'; end if;
  if p_user_id = v_uid then raise exception 'use your own password change'; end if;
  if p_password is null or length(p_password) < 6 then raise exception 'password too short'; end if;
  if not exists (select 1 from public.profiles where id = p_user_id and academy_id = v_academy) then
    raise exception 'that account is not in your academy' using errcode = '42501';
  end if;

  update auth.users
     set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
         updated_at = now()
   where id = p_user_id;
  if not found then raise exception 'user not found'; end if;
  return true;
end;
$$;

revoke all on function public.admin_set_staff_password(uuid,text) from public, anon;
grant execute on function public.admin_set_staff_password(uuid,text) to authenticated;

-- ---------------------------------------------------------------------------
-- 10. academy logos: one public file per academy, written only by its admin
--     Path: <academy_id>/logo  (replace = upload again with upsert)
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('academy-logos', 'academy-logos', true, 2097152,
        array['image/png','image/jpeg','image/webp'])
on conflict (id) do update
   set public = true,
       file_size_limit = excluded.file_size_limit,
       allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "academy logos are readable" on storage.objects;
create policy "academy logos are readable" on storage.objects
  for select to public
  using (bucket_id = 'academy-logos');

drop policy if exists "academy admin uploads its logo" on storage.objects;
create policy "academy admin uploads its logo" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'academy-logos'
    and public.has_perm('users.manage')
    and (storage.foldername(name))[1] = public.current_academy()::text
  );

drop policy if exists "academy admin replaces its logo" on storage.objects;
create policy "academy admin replaces its logo" on storage.objects
  for update to authenticated
  using (
    bucket_id = 'academy-logos'
    and public.has_perm('users.manage')
    and (storage.foldername(name))[1] = public.current_academy()::text
  )
  with check (
    bucket_id = 'academy-logos'
    and public.has_perm('users.manage')
    and (storage.foldername(name))[1] = public.current_academy()::text
  );

drop policy if exists "academy admin deletes its logo" on storage.objects;
create policy "academy admin deletes its logo" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'academy-logos'
    and public.has_perm('users.manage')
    and (storage.foldername(name))[1] = public.current_academy()::text
  );

-- ---------------------------------------------------------------------------
-- WARNING about section 9, read this before you rely on it
--   * It writes auth.users directly. Supabase could change that table's shape.
--   * It does not revoke the person's other sessions: they stay signed in until
--     their token expires (about an hour by default).
--   * It does not send any email. Nothing here can: every account uses a
--     synthetic @darb.local address.
--   * It is not logged. If you want a record of who reset whose password, say so
--     and I will add an audit row the same way support access has one.
--   If this system ever carries real paying clients, the right answer is a small
--   server-side function holding the service_role key, calling Supabase's admin
--   API (auth.admin.updateUserById) and writing an audit row. That keeps the
--   secret off the client and uses the supported path.
-- ---------------------------------------------------------------------------


-- ---------------------------------------------------------------------------
-- 11. deleting an academy (operator only, typed-slug confirmation)
--     Deliberately plain: no dynamic SQL, no information_schema, no loops,
--     no parameter placeholders inside strings. Straight deletes with static
--     safety checks, so it runs anywhere a plain SQL file runs.
--     A record of the deletion survives in public.academy_deletions, which has
--     no foreign key on purpose: the audit rows in support_audit cascade away
--     with the academy, so the deletion itself is recorded here instead.
-- ---------------------------------------------------------------------------
create table if not exists public.academy_deletions (
  id            bigint generated always as identity primary key,
  academy_id    uuid not null,
  slug          text not null,
  name_ar       text not null default '',
  name_en       text not null default '',
  deleted_by    uuid,
  deleted_by_name text not null default '',
  accounts      integer not null default 0,
  students      integer not null default 0,
  groups        integer not null default 0,
  created_at    timestamptz not null default now()
);

alter table public.academy_deletions enable row level security;
revoke all on public.academy_deletions from anon, authenticated;
-- no policies: the operator reads it through operator_deletions()

create or replace function public.operator_delete_academy(p_academy uuid, p_confirm_slug text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_slug     text;
  v_name_ar  text;
  v_name_en  text;
  v_me       text;
  v_accounts integer := 0;
  v_students integer := 0;
  v_groups   integer := 0;
begin
  if v_uid is null then
    raise exception 'not authenticated';
  end if;

  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;

  select a.slug, a.name_ar, a.name_en
    into v_slug, v_name_ar, v_name_en
    from public.academies a
   where a.id = p_academy;

  if v_slug is null then
    raise exception 'academy not found';
  end if;

  if lower(trim(coalesce(p_confirm_slug, ''))) <> lower(v_slug) then
    raise exception 'confirmation does not match' using errcode = '42501';
  end if;

  if p_academy = public.current_academy() then
    raise exception 'you cannot delete your own academy' using errcode = '42501';
  end if;

  select coalesce(nullif(p.name_ar, ''), p.username::text)
    into v_me
    from public.profiles p
   where p.id = v_uid;

  select count(*) into v_accounts from public.profiles where academy_id = p_academy;
  select count(*) into v_students from public.students where academy_id = p_academy;
  select count(*) into v_groups   from public.groups   where academy_id = p_academy;

  insert into public.academy_deletions
    (academy_id, slug, name_ar, name_en, deleted_by, deleted_by_name, accounts, students, groups)
  values
    (p_academy, v_slug, coalesce(v_name_ar, ''), coalesce(v_name_en, ''),
     v_uid, coalesce(v_me, ''), v_accounts, v_students, v_groups);

  -- the accounts go first: profiles, identities and sessions follow the cascade
  delete from auth.users
   where id in (select p.id from public.profiles p where p.academy_id = p_academy);

  -- then the academy: every academy-scoped table follows the cascade
  delete from public.academies where id = p_academy;

  -- refuse (and roll everything back) if anything is still pointing at it
  if exists (select 1 from public.profiles       where academy_id = p_academy) then
    raise exception 'deletion incomplete: profiles';
  end if;
  if exists (select 1 from public.students       where academy_id = p_academy) then
    raise exception 'deletion incomplete: students';
  end if;
  if exists (select 1 from public.groups         where academy_id = p_academy) then
    raise exception 'deletion incomplete: groups';
  end if;
  if exists (select 1 from public.support_grants where academy_id = p_academy) then
    raise exception 'deletion incomplete: support grants';
  end if;
  if exists (select 1 from public.support_audit  where academy_id = p_academy) then
    raise exception 'deletion incomplete: support audit';
  end if;

  return jsonb_build_object(
    'slug', v_slug, 'name_ar', v_name_ar, 'name_en', v_name_en,
    'accounts', v_accounts, 'students', v_students, 'groups', v_groups);
end;
$$;

revoke all on function public.operator_delete_academy(uuid,text) from public, anon;
grant execute on function public.operator_delete_academy(uuid,text) to authenticated;

create or replace function public.operator_deletions()
returns table (slug text, name_ar text, name_en text, accounts integer, students integer,
               groups integer, deleted_by_name text, created_at timestamptz)
language sql
stable
security definer
set search_path = public
as $$
  select d.slug, d.name_ar, d.name_en, d.accounts, d.students, d.groups, d.deleted_by_name, d.created_at
    from public.academy_deletions d
   where exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator)
   order by d.created_at desc
   limit 50
$$;

revoke all on function public.operator_deletions() from public, anon;
grant execute on function public.operator_deletions() to authenticated;

-- ---------------------------------------------------------------------------
-- 7. checks (run these after the script; they are read-only)
-- ---------------------------------------------------------------------------
-- select public.public_setup_open();                                       -- false once an operator exists
-- select id, username, is_operator, academy_id from public.profiles;       -- the operator row has academy_id = null
-- select count(*) from public.profiles where is_operator;                  -- 1 (your account)
-- select * from public.operator_academies();                               -- one row per academy + support status
-- select * from public.support_grant();                                    -- your own academy's switch
-- select * from public.support_audit_list();                               -- what happened on your academy
-- select public.operator_support_data('00000000-0000-0000-0000-000000000000');  -- fails: support access is off
--
-- what must still be true (unchanged by this file):
-- select count(*) from pg_policies where schemaname='public' and tablename='students';  -- same number as before
-- select enum_range(null::public.academy_type);                            -- {edu,sport,academy}
-- select id, public, file_size_limit from storage.buckets where id = 'academy-logos';  -- public bucket, 2 MB limit
-- select policyname from pg_policies where schemaname='storage' and tablename='objects';
-- select * from public.operator_deletions();                                  -- what has been deleted
