-- الاشتراك الكامل: باقات، بداية ونهاية، هدية، قراءة فقط، ووقف — بيان واحد بعد بيان، آمن يتنفّذ أكتر من مرة.
-- آمن يتنفّذ أكتر من مرة.

-- ١) جدول باقات الاشتراك (كتالوج المشغّل)
create table if not exists public.subscription_packages (
  id          uuid primary key default gen_random_uuid(),
  name_ar     text not null,
  months      int not null default 12,
  gift_months int not null default 0,
  price       numeric(10,2),
  created_at  timestamptz not null default now()
);
alter table public.subscription_packages enable row level security;
revoke all on public.subscription_packages from anon, authenticated;


-- ٢) الأعمدة (كارت واحد، بيان واحد)
alter table public.academies
  add column if not exists paused_until timestamptz,
  add column if not exists subscription_start date,
  add column if not exists paid_until date,
  add column if not exists gift_months int not null default 0,
  add column if not exists read_only boolean not null default false,
  add column if not exists package_id uuid references public.subscription_packages(id) on delete set null,
  add column if not exists price numeric(10,2);

-- ٣) الحارس الأول: الوقف. لو الأكاديمية موقوفة، كل قراءة وكتابة تتقفل.
create or replace function public.current_academy()
returns uuid language sql stable security definer set search_path = public as $$
  select p.academy_id from public.profiles p
  join public.academies a on a.id = p.academy_id
  where p.id = auth.uid() and p.active
    and (a.paused_until is null or a.paused_until <= now())
$$;

-- ٤) الحارس الثاني: هل مسموح يكتب؟ (الاشتراك ساري، ومش قراءة فقط)
create or replace function public.writable()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select not a.read_only
       and (a.subscription_start is null or a.subscription_start <= current_date)
       and (a.paid_until is null
            or (a.paid_until + (a.gift_months || ' months')::interval)::date >= current_date)
    from public.profiles pr join public.academies a on a.id = pr.academy_id
    where pr.id = auth.uid() and pr.active
  ), false)
$$;

-- ٥) الصلاحيات: نفس الدالة القديمة + شرط الكتابة
create or replace function public.has_perm(p text)
returns boolean language sql stable security definer set search_path = public as $$
  select case public.auth_role()
    when 'admin' then p in ('students.add','groups.add','att.edit','fees.view',
                            'fees.edit','export','users.manage')
    when 'accountant' then p in ('fees.view','fees.edit','export')
    when 'teacher' then p in ('att.edit')
    else false
  end and public.writable()
$$;

-- ٦) سياستان: واحدة بتقرأ بـ has_perm (لازم تفضل تقرا)، وواحدة كانت بتكتب من غير has_perm
drop policy if exists profiles_select_admin on public.profiles;
create policy profiles_select_admin on public.profiles
  for select to authenticated
  using (academy_id = public.current_academy() and public.auth_role() = 'admin');

drop policy if exists sends_insert on public.message_sends;
create policy sends_insert on public.message_sends
  for insert to authenticated
  with check (academy_id = public.current_academy()
              and public.auth_role() in ('admin','accountant','teacher')
              and public.writable());

-- ٧) للمشغّل: وقف / تشغيل
create or replace function public.operator_pause(p_academy uuid default null, p_until timestamptz default null)
returns table (id uuid, paused_until timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce((select p.is_operator from public.profiles p where p.id = auth.uid()), false) then
    raise exception 'operator only';
  end if;
  if p_academy is not null then
    update public.academies a set paused_until = p_until where a.id = p_academy;
  end if;
  return query select a.id, a.paused_until from public.academies a order by a.created_at;
end $$;

-- ٨) للمشغّل: باقات الاشتراك
create or replace function public.operator_packages(
  p_action text default null, p_id uuid default null, p_name text default null,
  p_months int default null, p_gift int default null, p_price numeric default null)
returns table (id uuid, name_ar text, months int, gift_months int, price numeric)
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce((select p.is_operator from public.profiles p where p.id = auth.uid()), false) then
    raise exception 'operator only';
  end if;
  if p_action = 'save' then
    if p_id is null then
      insert into public.subscription_packages(name_ar, months, gift_months, price)
      values (p_name, greatest(coalesce(p_months,12),1), greatest(coalesce(p_gift,0),0), p_price);
    else
      update public.subscription_packages sp
        set name_ar = p_name, months = greatest(coalesce(p_months,12),1),
            gift_months = greatest(coalesce(p_gift,0),0), price = p_price
      where sp.id = p_id;
    end if;
  elsif p_action = 'delete' and p_id is not null then
    update public.academies a set package_id = null where a.package_id = p_id;
    delete from public.subscription_packages sp where sp.id = p_id;
  end if;
  return query select sp.id, sp.name_ar, sp.months, sp.gift_months, sp.price
    from public.subscription_packages sp order by sp.created_at;
end $$;

-- ٩) للمشغّل: بداية ونهاية وهدية وقراءة فقط
create or replace function public.operator_plan(
  p_academy uuid default null,
  p_start date default null,
  p_paid_until date default null,
  p_gift int default null,
  p_days int default null,
  p_read_only boolean default null,
  p_package uuid default null,
  p_price numeric default null)
returns table (id uuid, subscription_start date, paid_until date, gift_months int, read_only boolean, paused_until timestamptz, package_id uuid, price numeric)
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce((select p.is_operator from public.profiles p where p.id = auth.uid()), false) then
    raise exception 'operator only';
  end if;
  if p_academy is not null then
    if p_start is not null then
      update public.academies a set subscription_start = p_start where a.id = p_academy;
    end if;
    if p_paid_until is not null then
      update public.academies a set paid_until = p_paid_until where a.id = p_academy;
    end if;
    if p_days is not null then
      update public.academies a set paid_until =
        greatest(coalesce(a.paid_until, current_date), current_date) + p_days
      where a.id = p_academy;
    end if;
    if p_gift is not null then
      update public.academies a set gift_months = greatest(p_gift, 0) where a.id = p_academy;
    end if;
    if p_read_only is not null then
      update public.academies a set read_only = p_read_only where a.id = p_academy;
    end if;
    if p_package is not null then
      update public.academies a set package_id = nullif(p_package, '00000000-0000-0000-0000-000000000000'::uuid)
      where a.id = p_academy;
    end if;
    if p_price is not null then
      update public.academies a set price = p_price where a.id = p_academy;
    end if;
  end if;
  return query select a.id, a.subscription_start, a.paid_until, a.gift_months, a.read_only, a.paused_until,
    a.package_id, a.price
    from public.academies a order by a.created_at;
end $$;

-- ١٠) الأرشفة والحماية: أرشفة الطالب، منع حذف مجموعة عليها حضور، منع دفعة أكبر من الباقي
alter table public.students add column if not exists archived_at timestamptz;
create index if not exists idx_students_archived on public.students (academy_id, archived_at);

create or replace function public.guard_group_delete()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.attendance_sessions s where s.group_id = old.id) then
    raise exception 'group has attendance' using errcode = '23503';
  end if;
  return old;
end $$;
drop trigger if exists trg_group_delete on public.groups;
create trigger trg_group_delete before delete on public.groups
  for each row execute function public.guard_group_delete();

create or replace function public.guard_payment()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_balance numeric;
begin
  if new.fee_period_id is null then return new; end if;
  select fp.amount - coalesce((
           select sum(p.amount) from public.payments p
           where p.fee_period_id = fp.id
             and p.id is distinct from new.id
             ), 0)
    into v_balance
  from public.fee_periods fp where fp.id = new.fee_period_id;
  if v_balance is not null and new.amount > v_balance then
    raise exception 'payment exceeds balance' using errcode = '23514';
  end if;
  return new;
end $$;
drop trigger if exists trg_payment_guard on public.payments;
create trigger trg_payment_guard before insert or update of amount on public.payments
  for each row execute function public.guard_payment();


-- ١١) السلة: حذف ناعم لكل حاجة، واسترجاع في أي وقت
alter table public.students            add column if not exists deleted_at timestamptz;
alter table public.students            add column if not exists deleted_by uuid;
alter table public.groups              add column if not exists deleted_at timestamptz;
alter table public.groups              add column if not exists deleted_by uuid;
alter table public.payments            add column if not exists deleted_at timestamptz;
alter table public.payments            add column if not exists deleted_by uuid;
alter table public.fee_periods         add column if not exists deleted_at timestamptz;
alter table public.fee_periods         add column if not exists deleted_by uuid;
alter table public.attendance_sessions add column if not exists deleted_at timestamptz;
alter table public.attendance_sessions add column if not exists deleted_by uuid;
alter table public.subscription_packages add column if not exists deleted_at timestamptz;

create index if not exists idx_students_live     on public.students (academy_id, created_at)   where deleted_at is null;
create index if not exists idx_groups_live       on public.groups (academy_id, name_ar)         where deleted_at is null;
create index if not exists idx_payments_live     on public.payments (academy_id, paid_at)       where deleted_at is null;
create index if not exists idx_fee_periods_live  on public.fee_periods (academy_id, period)     where deleted_at is null;
create index if not exists idx_att_sessions_live on public.attendance_sessions (academy_id, group_id, session_date) where deleted_at is null;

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
left join public.payments p on p.fee_period_id = fp.id and p.deleted_at is null
where fp.deleted_at is null
group by fp.academy_id, fp.student_id, fp.id, fp.period, fp.amount, fp.due_on;

create or replace function public.guard_payment()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_balance numeric;
begin
  if new.fee_period_id is null then return new; end if;
  select fp.amount - coalesce((
           select sum(p.amount) from public.payments p
           where p.fee_period_id = fp.id
             and p.deleted_at is null
             and p.id is distinct from new.id
             ), 0)
    into v_balance
  from public.fee_periods fp
  where fp.id = new.fee_period_id and fp.deleted_at is null;
  if v_balance is null then
    raise exception 'fee period deleted' using errcode = '23514';
  end if;
  if new.amount > v_balance then
    raise exception 'payment exceeds balance' using errcode = '23514';
  end if;
  return new;
end $$;
drop trigger if exists trg_payment_guard on public.payments;
create trigger trg_payment_guard before insert or update of amount on public.payments
  for each row execute function public.guard_payment();

create or replace function public.guard_group_delete()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.attendance_sessions s
             where s.group_id = old.id and s.deleted_at is null) then
    raise exception 'group has attendance' using errcode = '23503';
  end if;
  return old;
end $$;

create or replace function public.operator_packages(
  p_action text default null, p_id uuid default null, p_name text default null,
  p_months int default null, p_gift int default null, p_price numeric default null)
returns table (id uuid, name_ar text, months int, gift_months int, price numeric)
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce((select p.is_operator from public.profiles p where p.id = auth.uid()), false) then
    raise exception 'operator only';
  end if;
  if p_action = 'save' then
    if p_id is null then
      insert into public.subscription_packages(name_ar, months, gift_months, price)
      values (p_name, greatest(coalesce(p_months,12),1), greatest(coalesce(p_gift,0),0), p_price);
    else
      update public.subscription_packages sp
        set name_ar = p_name, months = greatest(coalesce(p_months,12),1),
            gift_months = greatest(coalesce(p_gift,0),0), price = p_price,
            deleted_at = null
      where sp.id = p_id;
    end if;
  elsif p_action = 'delete' and p_id is not null then
    update public.academies a set package_id = null where a.package_id = p_id;
    update public.subscription_packages sp set deleted_at = now() where sp.id = p_id;
  elsif p_action = 'restore' and p_id is not null then
    update public.subscription_packages sp set deleted_at = null where sp.id = p_id;
  end if;
  return query select sp.id, sp.name_ar, sp.months, sp.gift_months, sp.price
    from public.subscription_packages sp
    where p_action = 'trash' or sp.deleted_at is null
    order by sp.created_at;
end $$;


-- ١٢) سلة الأكاديميات: الحذف بقى ناعم، والاسترجاع بيرجّع كل حاجة زي ما كانت
alter table public.academies add column if not exists deleted_at timestamptz;
alter table public.academies add column if not exists deleted_by uuid;
alter table public.academy_deletions add column if not exists action text not null default 'delete';

-- القايمة العامة: الأكاديمية المحذوفة مش بتظهر لحد
create or replace function public.public_academies()
returns table (id uuid, slug text, name_ar text, name_en text)
language sql stable security definer set search_path = public as $$
  select a.id, a.slug::text, a.name_ar, a.name_en
  from public.academies a
  where a.deleted_at is null
  order by a.name_ar, a.name_en
  limit 200
$$;

create or replace function public.public_academy(p_slug text)
returns table (id uuid, slug text, name_ar text, name_en text)
language sql stable security definer set search_path = public as $$
  select a.id, a.slug::text, a.name_ar, a.name_en
  from public.academies a
  where a.slug = lower(trim(p_slug)) and a.deleted_at is null
  limit 1
$$;

-- الدخول بيتقفل فوراً لأي حد تابع لأكاديمية محذوفة
create or replace function public.login_email(p_slug text, p_username text)
returns text language sql stable security definer set search_path = public as $$
  select u.email
  from public.profiles p
  join public.academies a on a.id = p.academy_id
  join auth.users u on u.id = p.id
  where a.slug = lower(trim(p_slug))
    and a.deleted_at is null
    and p.username = lower(trim(p_username))
    and p.active
  limit 1
$$;

-- وكل قراءة وكتابة جوّه الأكاديمية كمان
create or replace function public.current_academy()
returns uuid language sql stable security definer set search_path = public as $$
  select p.academy_id from public.profiles p
  join public.academies a on a.id = p.academy_id
  where p.id = auth.uid() and p.active
    and a.deleted_at is null
    and (a.paused_until is null or a.paused_until <= now())
$$;

-- لوحة المشغّل: الأكاديميات الحية بس
create or replace function public.operator_academies()
returns table (
  id uuid, slug text, name_ar text, name_en text, created_at timestamptz,
  staff_count bigint, student_count bigint,
  support_active boolean, support_expires_at timestamptz,
  type text
)
language sql stable security definer set search_path = public as $$
  select a.id, a.slug::text, a.name_ar, a.name_en, a.created_at,
         (select count(*) from public.profiles p where p.academy_id = a.id) as staff_count,
         (select count(*) from public.students s where s.academy_id = a.id) as student_count,
         coalesce(g.revoked_at is null and g.expires_at > now(), false) as support_active,
         case when g.revoked_at is null and g.expires_at > now() then g.expires_at else null end
           as support_expires_at,
         a.type::text as type
    from public.academies a
    left join public.support_grants g on g.academy_id = a.id
   where a.deleted_at is null
     and exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator)
   order by a.created_at desc
$$;

-- الحذف من لوحة المشغّل: بيوسم بس. مفيش أي بيانات بتتمسح.
create or replace function public.operator_delete_academy(p_academy uuid, p_confirm_slug text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_slug text; v_name_ar text; v_name_en text; v_me text;
  v_accounts integer := 0; v_students integer := 0; v_groups integer := 0;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  select a.slug, a.name_ar, a.name_en into v_slug, v_name_ar, v_name_en
    from public.academies a where a.id = p_academy and a.deleted_at is null;
  if v_slug is null then raise exception 'academy not found'; end if;
  if lower(trim(coalesce(p_confirm_slug, ''))) <> lower(v_slug) then
    raise exception 'confirmation does not match' using errcode = '42501';
  end if;
  if p_academy = public.current_academy() then
    raise exception 'you cannot delete your own academy' using errcode = '42501';
  end if;

  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_me
    from public.profiles p where p.id = v_uid;
  select count(*) into v_accounts from public.profiles where academy_id = p_academy;
  select count(*) into v_students from public.students where academy_id = p_academy and deleted_at is null;
  select count(*) into v_groups   from public.groups   where academy_id = p_academy and deleted_at is null;

  update public.academies a
     set deleted_at = now(), deleted_by = v_uid
   where a.id = p_academy;

  insert into public.academy_deletions
    (academy_id, slug, name_ar, name_en, deleted_by, deleted_by_name, accounts, students, groups, action)
  values (p_academy, v_slug, coalesce(v_name_ar, ''), coalesce(v_name_en, ''),
          v_uid, coalesce(v_me, ''), v_accounts, v_students, v_groups, 'delete');

  return jsonb_build_object('ok', true, 'slug', v_slug, 'accounts', v_accounts,
                            'students', v_students, 'groups', v_groups);
end $$;

-- سلة الأكاديميات عند المشغّل
create or replace function public.operator_deleted_academies()
returns table (
  id uuid, slug text, name_ar text, name_en text, deleted_at timestamptz,
  deleted_by_name text, accounts bigint, students bigint, groups_count bigint
)
language sql stable security definer set search_path = public as $$
  select a.id, a.slug::text, a.name_ar, a.name_en, a.deleted_at,
         coalesce((select nullif(d.deleted_by_name, '') from public.academy_deletions d
                    where d.academy_id = a.id and d.action = 'delete'
                    order by d.created_at desc limit 1), ''),
         (select count(*) from public.profiles p where p.academy_id = a.id),
         (select count(*) from public.students s where s.academy_id = a.id and s.deleted_at is null),
         (select count(*) from public.groups g where g.academy_id = a.id and g.deleted_at is null)
    from public.academies a
   where a.deleted_at is not null
     and exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator)
   order by a.deleted_at desc
$$;

-- الاسترجاع: بترجع بنفس اللينك ونفس الحسابات ونفس كل حاجة
create or replace function public.operator_restore_academy(p_academy uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_slug text; v_name text;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  select a.slug, a.name_ar into v_slug, v_name
    from public.academies a where a.id = p_academy and a.deleted_at is not null;
  if v_slug is null then raise exception 'academy is not in the trash'; end if;

  update public.academies a set deleted_at = null, deleted_by = null where a.id = p_academy;

  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_name
    from public.profiles p where p.id = v_uid;

  insert into public.academy_deletions
    (academy_id, slug, name_ar, name_en, deleted_by, deleted_by_name, accounts, students, groups, action)
  values (p_academy, v_slug, '', '', v_uid, coalesce(v_name, ''), 0, 0, 0, 'restore');

  return jsonb_build_object('ok', true, 'slug', v_slug);
end $$;

-- الحذف النهائي: من جوه السلة بس، وبيعيد نفس السلوك القديم بالحرف
create or replace function public.operator_purge_academy(p_academy uuid, p_confirm_slug text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_slug text; v_name_ar text; v_name_en text; v_me text;
  v_accounts integer := 0; v_students integer := 0; v_groups integer := 0;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  select a.slug, a.name_ar, a.name_en into v_slug, v_name_ar, v_name_en
    from public.academies a where a.id = p_academy and a.deleted_at is not null;
  if v_slug is null then raise exception 'academy is not in the trash'; end if;
  if lower(trim(coalesce(p_confirm_slug, ''))) <> lower(v_slug) then
    raise exception 'confirmation does not match' using errcode = '42501';
  end if;
  if p_academy = public.current_academy() then
    raise exception 'you cannot delete your own academy' using errcode = '42501';
  end if;

  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_me
    from public.profiles p where p.id = v_uid;
  select count(*) into v_accounts from public.profiles where academy_id = p_academy;
  select count(*) into v_students from public.students where academy_id = p_academy;
  select count(*) into v_groups   from public.groups   where academy_id = p_academy;

  insert into public.academy_deletions
    (academy_id, slug, name_ar, name_en, deleted_by, deleted_by_name, accounts, students, groups, action)
  values (p_academy, v_slug, coalesce(v_name_ar, ''), coalesce(v_name_en, ''),
          v_uid, coalesce(v_me, ''), v_accounts, v_students, v_groups, 'purge');

  delete from auth.users where id in (select p.id from public.profiles p where p.academy_id = p_academy);
  delete from public.academies where id = p_academy;

  return jsonb_build_object('ok', true, 'slug', v_slug);
end $$;

-- السجل: بقى فيه نوع العملية (حذف / استرجاع / حذف نهائي)
drop function if exists public.operator_deletions();
create or replace function public.operator_deletions()
returns table (slug text, name_ar text, name_en text, accounts integer, students integer,
               groups integer, deleted_by_name text, created_at timestamptz, action text)
language sql stable security definer set search_path = public as $$
  select d.slug, d.name_ar, d.name_en, d.accounts, d.students, d.groups,
         d.deleted_by_name, d.created_at, d.action
    from public.academy_deletions d
   where exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator)
   order by d.created_at desc
   limit 50
$$;

grant execute on function public.operator_deletions() to authenticated;
grant execute on function public.operator_deleted_academies() to authenticated;
grant execute on function public.operator_restore_academy(uuid) to authenticated;
grant execute on function public.operator_purge_academy(uuid, text) to authenticated;


-- ١٣) سجل التغييرات: مين مسح إيه وامتى — لكل جدول، مش للأكاديميات بس
create table if not exists public.record_events (
  id         bigint generated always as identity primary key,
  academy_id uuid not null references public.academies(id) on delete cascade,
  table_name text not null,
  row_id     uuid not null,
  action     text not null check (action in ('delete','restore')),
  label      text not null default '',
  actor_id   uuid,
  actor_name text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists record_events_academy_idx
  on public.record_events (academy_id, created_at desc);

alter table public.record_events enable row level security;
revoke all on public.record_events from anon, authenticated;

create or replace function public.log_record_event()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_name text; v_label text; v_key text;
begin
  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_name
    from public.profiles p where p.id = auth.uid();
  /* read the label out of the row as json, so one function serves every table */
  v_key := case tg_table_name
      when 'students'            then 'name_ar'
      when 'groups'              then 'name_ar'
      when 'payments'            then 'amount'
      when 'fee_periods'         then 'period'
      when 'attendance_sessions' then 'session_date'
    end;
  v_label := coalesce(to_jsonb(new) ->> v_key, '');
  insert into public.record_events (academy_id, table_name, row_id, action, label, actor_id, actor_name)
  values (new.academy_id, tg_table_name, new.id,
          case when new.deleted_at is null then 'restore' else 'delete' end,
          v_label, auth.uid(), coalesce(v_name, ''));
  return new;
end $$;

drop trigger if exists trg_log_students on public.students;
create trigger trg_log_students after update of deleted_at on public.students
  for each row execute function public.log_record_event();

drop trigger if exists trg_log_groups on public.groups;
create trigger trg_log_groups after update of deleted_at on public.groups
  for each row execute function public.log_record_event();

drop trigger if exists trg_log_payments on public.payments;
create trigger trg_log_payments after update of deleted_at on public.payments
  for each row execute function public.log_record_event();

drop trigger if exists trg_log_fee_periods on public.fee_periods;
create trigger trg_log_fee_periods after update of deleted_at on public.fee_periods
  for each row execute function public.log_record_event();

drop trigger if exists trg_log_sessions on public.attendance_sessions;
create trigger trg_log_sessions after update of deleted_at on public.attendance_sessions
  for each row execute function public.log_record_event();

create or replace function public.record_events_list(p_limit int default 100)
returns table (table_name text, action text, label text, actor_name text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select e.table_name, e.action, e.label, e.actor_name, e.created_at
    from public.record_events e
   where e.academy_id = public.current_academy()
     and public.has_perm('users.manage')
   order by e.created_at desc
   limit greatest(1, least(coalesce(p_limit, 100), 500))
$$;

revoke all on function public.record_events_list(int) from public, anon;
grant execute on function public.record_events_list(int) to authenticated;


-- ١٤) صفحة ولي الأمر: لينك لكل طالب، من غير تسجيل دخول
alter table public.students add column if not exists parent_token text;
create unique index if not exists students_parent_token_idx
  on public.students (parent_token) where parent_token is not null;

create or replace function public.parent_token_get(p_student uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_token text; v_aid uuid := public.current_academy();
begin
  if v_aid is null then raise exception 'not authenticated'; end if;
  if not public.has_perm('students.add') then raise exception 'academy admin only' using errcode = '42501'; end if;
  select s.parent_token into v_token from public.students s
   where s.id = p_student and s.academy_id = v_aid;
  if v_token is null then
    /* no extension needed: a long random hash is plenty for an unguessable link */
    v_token := substr(md5(random()::text || clock_timestamp()::text || p_student::text), 1, 24);
    update public.students s set parent_token = v_token where s.id = p_student and s.academy_id = v_aid;
  end if;
  return v_token;
end $$;

revoke all on function public.parent_token_get(uuid) from public, anon;
grant execute on function public.parent_token_get(uuid) to authenticated;

create or replace function public.parent_page(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_st jsonb; v_sid uuid; v_aid uuid; v_acad jsonb;
begin
  if p_token is null or length(trim(p_token)) < 8 then return null; end if;
  select s.id, s.academy_id into v_sid, v_aid
    from public.students s where s.parent_token = trim(p_token) and s.deleted_at is null;
  if v_sid is null then return null; end if;

  select jsonb_build_object('name_ar', a.name_ar, 'name_en', a.name_en, 'type', a.type::text)
    into v_acad from public.academies a where a.id = v_aid and a.deleted_at is null;

  select jsonb_build_object(
    'student', coalesce(nullif(s.name_ar, ''), s.name_en),
    'group', coalesce(nullif(g.name_ar, ''), ''),
    'academy', coalesce(v_acad -> 'name_ar', to_jsonb(''::text)),
    'fee', s.fee,
    'joined_on', s.joined_on,
    'balance', coalesce((select sum(b.balance) from public.v_student_balance b
                          where b.student_id = v_sid and b.balance > 0), 0),
    'paid_total', coalesce((select sum(p.amount) from public.payments p
                             where p.student_id = v_sid and p.deleted_at is null), 0),
    'attendance', coalesce((select jsonb_build_object(
        'present', count(*) filter (where m.status = 'p'),
        'late',    count(*) filter (where m.status = 'l'),
        'absent',  count(*) filter (where m.status = 'a'),
        'total',   count(*))
      from public.attendance_marks m
      join public.attendance_sessions ss on ss.id = m.session_id and ss.deleted_at is null
      where m.student_id = v_sid), '{}'::jsonb),
    'last_sessions', coalesce((select jsonb_agg(jsonb_build_object('date', ss.session_date, 'status', m.status)
        order by ss.session_date desc)
      from (select * from public.attendance_marks where student_id = v_sid) m
      join public.attendance_sessions ss on ss.id = m.session_id and ss.deleted_at is null
      limit 10), '[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('date', p.paid_at, 'amount', p.amount, 'method', p.method::text)
        order by p.paid_at desc)
      from (select * from public.payments where student_id = v_sid and deleted_at is null
             order by paid_at desc limit 10) p), '[]'::jsonb)
  ) into v_st
  from public.students s
  left join public.groups g on g.id = s.group_id
  where s.id = v_sid;

  return v_st;
end $$;

revoke all on function public.parent_page(text) from public;
grant execute on function public.parent_page(text) to anon, authenticated;

-- ١٥) إنشاء/تصليح حساب دخول: بيكتب كل الأعمدة اللي GoTrue بيكتبها.
-- من غيرها سوبابيز بترد 500 "Database error querying schema" على أي حساب متعمل بـ SQL.
create or replace function public.darb_login_upsert(
  p_slug text, p_username text, p_password text,
  p_name_ar text default 'حساب تجريبي', p_name_en text default 'Demo Admin',
  p_role text default 'admin')
returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_aid uuid;
  v_uid uuid;
  v_mail text;
  v_col text;
  v_set text := '';
  v_cols text[] := array['confirmation_token','recovery_token','email_change_token_new',
    'email_change_token_current','email_change','email_change_token','phone_change',
    'phone_change_token','reauthentication_token','aud','role'];
begin
  select id into v_aid from public.academies where slug = p_slug limit 1;
  if v_aid is null then raise exception 'academy not found: %', p_slug; end if;
  v_mail := p_slug || '.' || lower(p_username) || '@darb.local';

  /* ١) نلاقي الحساب: بالإيميل الصح، ولا من البروفايل */
  select id into v_uid from auth.users where lower(email) = v_mail limit 1;
  if v_uid is null then
    select p.id into v_uid from public.profiles p
     where p.academy_id = v_aid and lower(p.username) = lower(p_username) limit 1;
  end if;

  /* ٢) لو مش موجود خالص ننشئه */
  if v_uid is null then
    v_uid := gen_random_uuid();
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password,
      email_confirmed_at, created_at, updated_at, raw_app_meta_data, raw_user_meta_data,
      is_sso_user, is_anonymous)
    values ('00000000-0000-0000-0000-000000000000', v_uid, 'authenticated', 'authenticated',
      v_mail, extensions.crypt(p_password, extensions.gen_salt('bf')), now(), now(), now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, false, false);
  end if;

  /* ٣) نعبّي كل عمود نصي سوبابيز بتقراه — أي واحد فيهم فاضي = الصف مش مقروء */
  foreach v_col in array v_cols loop
    if exists (select 1 from information_schema.columns c
                where c.table_schema = 'auth' and c.table_name = 'users' and c.column_name = v_col) then
      if v_col = 'aud' then
        v_set := v_set || 'aud = coalesce(aud, ''authenticated''), ';
      elsif v_col = 'role' then
        v_set := v_set || 'role = coalesce(role, ''authenticated''), ';
      else
        v_set := v_set || format('%I = coalesce(%I, ''''), ', v_col, v_col);
      end if;
    end if;
  end loop;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='email_change_confirm_status') then
    v_set := v_set || 'email_change_confirm_status = coalesce(email_change_confirm_status, 0), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='is_sso_user') then
    v_set := v_set || 'is_sso_user = coalesce(is_sso_user, false), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='is_anonymous') then
    v_set := v_set || 'is_anonymous = coalesce(is_anonymous, false), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='instance_id') then
    v_set := v_set || 'instance_id = coalesce(instance_id, ''00000000-0000-0000-0000-000000000000''), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='created_at') then
    v_set := v_set || 'created_at = coalesce(created_at, now()), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='raw_app_meta_data') then
    v_set := v_set || 'raw_app_meta_data = coalesce(raw_app_meta_data, ''{"provider":"email","providers":["email"]}''::jsonb), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='raw_user_meta_data') then
    v_set := v_set || 'raw_user_meta_data = coalesce(raw_user_meta_data, ''{}''::jsonb), ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='banned_until') then
    v_set := v_set || 'banned_until = null, ';
  end if;
  if exists (select 1 from information_schema.columns where table_schema='auth' and table_name='users' and column_name='deleted_at') then
    v_set := v_set || 'deleted_at = null, ';
  end if;

  v_set := v_set || format(
    'email = %L, encrypted_password = extensions.crypt(%L, extensions.gen_salt(''bf'')), email_confirmed_at = coalesce(email_confirmed_at, now()), updated_at = now()',
    v_mail, p_password);
  execute format('update auth.users set %s where id = %L', v_set, v_uid);

  /* ٤) صف الهوية: id = user_id و provider_id = user_id زي تسجيل سوبابيز العادي */
  delete from auth.identities where user_id = v_uid and provider = 'email';
  insert into auth.identities (id, user_id, identity_data, provider, provider_id,
                               last_sign_in_at, created_at, updated_at)
  values (v_uid, v_uid,
          jsonb_build_object('sub', v_uid::text, 'email', v_mail, 'email_verified', true),
          'email', v_uid::text, now(), now(), now());

  /* ٥) البروفايل */
  insert into public.profiles (id, academy_id, username, name_ar, name_en, role, active, is_operator)
  values (v_uid, v_aid, lower(p_username), p_name_ar, p_name_en, p_role::public.member_role, true, false)
  on conflict (id) do update
    set academy_id = v_aid, username = lower(p_username), role = p_role::public.member_role,
        active = true, updated_at = now();

  return v_uid;
end $$;

/* الدالة دي بتلمس auth.users، فممنوع أي حد يناديها من المتصفح */
revoke all on function public.darb_login_upsert(text, text, text, text, text, text) from public, anon, authenticated;

revoke all on function public.darb_login_upsert(text, text, text, text, text, text)
  from public, anon, authenticated;


-- ١٦) أكاديمية تجريبية بضغطة: بيانات جاهزة + حساب دخول شغّال
create or replace function public.operator_demo_academy()
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid uuid := auth.uid();
  v_aid uuid;
  v_slug text;
  v_username text;
  v_password text := 'demo1234';
  v_email text;
  v_g1 uuid; v_g2 uuid; v_g3 uuid;
  v_names text[] := array['أحمد محمد','محمود سيد','يوسف علي','كريم حسن','عمر خالد','سيف إبراهيم',
                          'مريم أحمد','سلمى ماهر','نور حسين','هبة سمير','رنا فؤاد','جنى عمرو',
                          'زياد طارق','مازن شريف','آدم رامي','حمزة نبيل','ليلى عادل','ياسمين عمر',
                          'فارس مجدي','طه أيمن','حلا وليد','ملك صابر','أنس رأفت','روان هاني'];
  v_i int; v_sid uuid; v_fp uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;

  v_slug := 'demo-' || substr(md5(random()::text), 1, 6);
  insert into public.academies (slug, name_ar, name_en, centre_ar, centre_en, type)
  values (v_slug, 'أكاديمية تجريبية', 'Demo Academy', 'إدارة الأكاديمية', 'Academy Suite', 'edu')
  returning id into v_aid;

  insert into public.groups (academy_id, code, name_ar, fee, capacity) values (v_aid, 'G-1', 'مجموعة الصباح', 900, 20) returning id into v_g1;
  insert into public.groups (academy_id, code, name_ar, fee, capacity) values (v_aid, 'G-2', 'مجموعة المساء', 750, 18) returning id into v_g2;
  insert into public.groups (academy_id, code, name_ar, fee, capacity) values (v_aid, 'G-3', 'مجموعة الويك إند', 1100, 15) returning id into v_g3;

  for v_i in 1..24 loop
    insert into public.students (academy_id, group_id, name_ar, name_en, fee, phone, joined_on)
    values (v_aid,
            case when v_i % 3 = 0 then v_g1 when v_i % 3 = 1 then v_g2 else v_g3 end,
            v_names[v_i], 'Student ' || v_i,
            case when v_i % 3 = 0 then 900 when v_i % 3 = 1 then 750 else 1100 end,
            '010' || lpad((10000000 + v_i * 137)::text, 8, '0'),
            current_date - (v_i * 7))
    returning id into v_sid;

    insert into public.fee_periods (academy_id, student_id, period, amount, due_on)
    values (v_aid, v_sid, date_trunc('month', current_date)::date,
            case when v_i % 3 = 0 then 900 when v_i % 3 = 1 then 750 else 1100 end,
            date_trunc('month', current_date)::date + 6)
    returning id into v_fp;

    if v_i % 3 <> 0 then
      insert into public.payments (academy_id, student_id, fee_period_id, amount, method, paid_at, created_by)
      values (v_aid, v_sid, v_fp,
              case when v_i % 2 = 0 then (select amount from public.fee_periods where id = v_fp)
                   else round((select amount from public.fee_periods where id = v_fp) / 2, 2) end,
              (array['cash','vodafone','insta','bank'])[1 + (v_i % 4)]::public.payment_method,
              now() - (v_i || ' days')::interval, v_uid);
    end if;
  end loop;

  insert into public.attendance_sessions (academy_id, group_id, session_date, saved, created_by)
  values (v_aid, v_g1, current_date - 2, true, v_uid),
         (v_aid, v_g1, current_date - 1, true, v_uid);

  insert into public.attendance_marks (academy_id, session_id, student_id, status)
  select v_aid, s.id, st.id, case when (row_number() over (order by st.name_ar)) % 5 = 0 then 'a'::public.attendance_status else 'p'::public.attendance_status end
    from public.attendance_sessions s
    join public.students st on st.academy_id = v_aid and st.group_id = v_g1
   where s.academy_id = v_aid and s.group_id = v_g1;

  /* الحساب اللي بيدخل بيه — بنفس دالة الإنشاء، فكل الأعمدة متعبّية */
  v_username := 'demo' || substr(md5(random()::text), 1, 6);
  v_email := v_slug || '.' || v_username || '@darb.local';
  perform public.darb_login_upsert(v_slug, v_username, v_password, 'حساب تجريبي', 'Demo Admin', 'admin');

  return jsonb_build_object('ok', true, 'slug', v_slug, 'academy_id', v_aid,
                            'username', v_username, 'password', v_password, 'email', v_email,
                            'students', 24, 'groups', 3);
end $$;

revoke all on function public.operator_demo_academy() from public, anon;
grant execute on function public.operator_demo_academy() to authenticated;


-- ١٧) إدارة حسابات أي أكاديمية من لوحة المشغّل
-- أ) قائمة حسابات الأكاديمية
create or replace function public.operator_staff(p_academy uuid)
returns table (id uuid, username text, name_ar text, name_en text, role text,
               active boolean, last_sign_in_at timestamptz, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  return query
    select p.id, p.username::text, p.name_ar, p.name_en, p.role::text, p.active,
           u.last_sign_in_at, p.created_at
      from public.profiles p
      left join auth.users u on u.id = p.id
     where p.academy_id = p_academy
       and coalesce(p.is_operator, false) = false
     order by p.created_at;
end $$;

-- ب) تغيير باسورد أي حساب
create or replace function public.operator_set_password(p_user uuid, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid uuid := auth.uid();
  v_slug text; v_user text; v_ar text; v_en text; v_role text;
  v_academy uuid; v_active boolean;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_password is null or length(p_password) < 6 then
    raise exception 'password too short' using errcode = '22023';
  end if;
  select p.academy_id, a.slug::text, p.username::text, p.name_ar, p.name_en,
         p.role::text, p.active
    into v_academy, v_slug, v_user, v_ar, v_en, v_role, v_active
    from public.profiles p join public.academies a on a.id = p.academy_id
   where p.id = p_user;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;

  perform public.darb_login_upsert(v_slug, v_user, p_password,
                                   coalesce(v_ar, 'حساب'), coalesce(v_en, 'Account'), v_role);
  /* تغيير الباسورد مش المفروض يرجّع حساب موقوف للشغل */
  update public.profiles set active = coalesce(v_active, true) where id = p_user;

  return jsonb_build_object('ok', true, 'username', v_user, 'slug', v_slug, 'password', p_password);
end $$;

-- ج) تغيير صلاحية حساب
create or replace function public.operator_set_role(p_user uuid, p_role text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_academy uuid; v_old text; v_active boolean;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_role not in ('admin', 'accountant', 'teacher') then
    raise exception 'bad role' using errcode = '22023';
  end if;
  select academy_id, role::text, active into v_academy, v_old, v_active
    from public.profiles where id = p_user;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;
  if v_old = 'admin' and p_role <> 'admin' and v_active then
    if (select count(*) from public.profiles
         where academy_id = v_academy and role = 'admin' and active and id <> p_user) = 0 then
      raise exception 'an academy needs one active admin' using errcode = '42501';
    end if;
  end if;
  update public.profiles set role = p_role::public.member_role, updated_at = now() where id = p_user;
  return jsonb_build_object('ok', true, 'role', p_role);
end $$;

-- د) إيقاف / تشغيل حساب
create or replace function public.operator_set_active(p_user uuid, p_active boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_academy uuid; v_role text; v_is_op boolean;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_user = v_uid then raise exception 'you cannot stop your own account' using errcode = '42501'; end if;
  select academy_id, role::text, coalesce(is_operator, false) into v_academy, v_role, v_is_op
    from public.profiles where id = p_user;
  if v_is_op then raise exception 'operator only' using errcode = '42501'; end if;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;
  if p_active is false and v_role = 'admin' then
    if (select count(*) from public.profiles
         where academy_id = v_academy and role = 'admin' and active and id <> p_user) = 0 then
      raise exception 'an academy needs one active admin' using errcode = '42501';
    end if;
  end if;
  update public.profiles set active = p_active, updated_at = now() where id = p_user;
  return jsonb_build_object('ok', true, 'active', p_active);
end $$;

-- هـ) الصلاحيات: المشغّل بس (authenticated) والباقي ممنوع
revoke all on function public.operator_staff(uuid) from public, anon;
grant execute on function public.operator_staff(uuid) to authenticated;
revoke all on function public.operator_set_password(uuid, text) from public, anon;
grant execute on function public.operator_set_password(uuid, text) to authenticated;
revoke all on function public.operator_set_role(uuid, text) from public, anon;
grant execute on function public.operator_set_role(uuid, text) to authenticated;
revoke all on function public.operator_set_active(uuid, boolean) from public, anon;
grant execute on function public.operator_set_active(uuid, boolean) to authenticated;


-- ١٨) الشفافية: الأكاديمية تشوف كل حاجة المشغّل بيعملها، وبانر طول ما الصلاحية مفتوحة
-- أ) أنواع الأحداث في السجل
do $$
declare c text;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.support_audit'::regclass
              and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%action%' loop
    execute format('alter table public.support_audit drop constraint %I', c);
  end loop;
end $$;

alter table public.support_audit add constraint support_audit_action_check
  check (action in ('grant','revoke','view','staff','password','role','stop','start'));

alter table public.support_audit add column if not exists target text not null default '';

-- ب) علامة «آخر مرة الأكاديمية شافت السجل»
create table if not exists public.support_seen (
  academy_id uuid primary key references public.academies(id) on delete cascade,
  seen_at    timestamptz not null default now()
);
alter table public.support_seen enable row level security;
revoke all on public.support_seen from anon, authenticated;

-- ج) كتابة سطر في السجل (داخلية — ممنوع من المتصفح)
create or replace function public.support_log(p_academy uuid, p_action text, p_target text default '')
returns void language plpgsql security definer set search_path = public as $$
declare v_name text;
begin
  select coalesce(nullif(p.name_ar, ''), p.username::text) into v_name
    from public.profiles p where p.id = auth.uid();
  insert into public.support_audit (academy_id, actor_id, actor_name, action, screen, target)
  values (p_academy, auth.uid(), coalesce(v_name, ''), p_action, 'operator', coalesce(p_target, ''));
end $$;

revoke all on function public.support_log(uuid, text, text) from public, anon, authenticated;

-- د) قائمة الحسابات: بتتسجل مرة كل نص ساعة (مش مع كل فتحة)
create or replace function public.operator_staff(p_academy uuid)
returns table (id uuid, username text, name_ar text, name_en text, role text,
               active boolean, last_sign_in_at timestamptz, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles me where me.id = auth.uid() and me.is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if not exists (select 1 from public.support_audit a
                  where a.academy_id = p_academy and a.action = 'staff'
                    and a.created_at > now() - interval '30 minutes') then
    perform public.support_log(p_academy, 'staff', '');
  end if;
  return query
    select p.id, p.username::text, p.name_ar, p.name_en, p.role::text, p.active,
           u.last_sign_in_at, p.created_at
      from public.profiles p
      left join auth.users u on u.id = p.id
     where p.academy_id = p_academy
       and coalesce(p.is_operator, false) = false
     order by p.created_at;
end $$;

-- هـ) تغيير باسورد + تسجيل
create or replace function public.operator_set_password(p_user uuid, p_password text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  v_uid uuid := auth.uid();
  v_slug text; v_user text; v_ar text; v_en text; v_role text;
  v_academy uuid; v_active boolean;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_password is null or length(p_password) < 6 then
    raise exception 'password too short' using errcode = '22023';
  end if;
  select p.academy_id, a.slug::text, p.username::text, p.name_ar, p.name_en,
         p.role::text, p.active
    into v_academy, v_slug, v_user, v_ar, v_en, v_role, v_active
    from public.profiles p join public.academies a on a.id = p.academy_id
   where p.id = p_user;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;

  perform public.darb_login_upsert(v_slug, v_user, p_password,
                                   coalesce(v_ar, 'حساب'), coalesce(v_en, 'Account'), v_role);
  /* تغيير الباسورد مش المفروض يرجّع حساب موقوف للشغل */
  update public.profiles set active = coalesce(v_active, true) where id = p_user;
  perform public.support_log(v_academy, 'password', v_user);

  return jsonb_build_object('ok', true, 'username', v_user, 'slug', v_slug, 'password', p_password);
end $$;

-- و) تغيير صلاحية + تسجيل
create or replace function public.operator_set_role(p_user uuid, p_role text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_academy uuid; v_old text; v_active boolean; v_user text;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_role not in ('admin', 'accountant', 'teacher') then
    raise exception 'bad role' using errcode = '22023';
  end if;
  select academy_id, role::text, active, username::text
    into v_academy, v_old, v_active, v_user
    from public.profiles where id = p_user;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;
  if v_old = 'admin' and p_role <> 'admin' and v_active then
    if (select count(*) from public.profiles
         where academy_id = v_academy and role = 'admin' and active and id <> p_user) = 0 then
      raise exception 'an academy needs one active admin' using errcode = '42501';
    end if;
  end if;
  update public.profiles set role = p_role::public.member_role, updated_at = now() where id = p_user;
  perform public.support_log(v_academy, 'role', v_user);
  return jsonb_build_object('ok', true, 'role', p_role);
end $$;

-- ز) إيقاف / تشغيل + تسجيل
create or replace function public.operator_set_active(p_user uuid, p_active boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_academy uuid; v_role text; v_is_op boolean; v_user text;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and is_operator) then
    raise exception 'operator only' using errcode = '42501';
  end if;
  if p_user = v_uid then raise exception 'you cannot stop your own account' using errcode = '42501'; end if;
  select academy_id, role::text, coalesce(is_operator, false), username::text
    into v_academy, v_role, v_is_op, v_user
    from public.profiles where id = p_user;
  if v_is_op then raise exception 'operator only' using errcode = '42501'; end if;
  if v_academy is null then raise exception 'that account is not in an academy'; end if;
  if p_active is false and v_role = 'admin' then
    if (select count(*) from public.profiles
         where academy_id = v_academy and role = 'admin' and active and id <> p_user) = 0 then
      raise exception 'an academy needs one active admin' using errcode = '42501';
    end if;
  end if;
  update public.profiles set active = p_active, updated_at = now() where id = p_user;
  perform public.support_log(v_academy, case when p_active then 'start' else 'stop' end, v_user);
  return jsonb_build_object('ok', true, 'active', p_active);
end $$;

-- ح) اللي الأكاديمية بتقراه في السجل (بقى فيه عمود الحساب)
drop function if exists public.support_audit_list(integer);
create or replace function public.support_audit_list(p_limit integer default 100)
returns table (id bigint, action text, screen text, actor_name text, target text, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
declare
  v_academy uuid := public.current_academy();
begin
  if v_academy is null then raise exception 'not authenticated'; end if;
  if not public.has_perm('users.manage') then
    raise exception 'academy admin only' using errcode = '42501';
  end if;
  return query
    select a.id, a.action, a.screen, a.actor_name, a.target, a.created_at
      from public.support_audit a
     where a.academy_id = v_academy
     order by a.created_at desc
     limit greatest(1, least(coalesce(p_limit, 100), 200));
end $$;

revoke all on function public.support_audit_list(integer) from public, anon;
grant execute on function public.support_audit_list(integer) to authenticated;

-- ط) التنبيه: هل الصلاحية مفتوحة، وفيه كام حدث جديد من آخر مرة شفت السجل
create or replace function public.support_notice()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_academy uuid := public.current_academy();
  v_seen timestamptz;
  v_exp timestamptz;
  v_active boolean := false;
  v_unseen int := 0;
  v_events jsonb := '[]'::jsonb;
begin
  if v_academy is null then return jsonb_build_object('active', false, 'unseen', 0, 'events', '[]'::jsonb); end if;
  if not coalesce((select public.has_perm('users.manage')), false) then
    return jsonb_build_object('active', false, 'unseen', 0, 'events', '[]'::jsonb);
  end if;

  select g.expires_at, (g.revoked_at is null and g.expires_at > now())
    into v_exp, v_active
    from public.support_grants g where g.academy_id = v_academy;

  select s.seen_at into v_seen from public.support_seen s where s.academy_id = v_academy;
  v_seen := coalesce(v_seen, to_timestamp(0));

  select count(*)::int into v_unseen
    from public.support_audit a
   where a.academy_id = v_academy and a.created_at > v_seen;

  select coalesce(jsonb_agg(jsonb_build_object(
           'action', x.action, 'actor_name', x.actor_name,
           'target', x.target, 'created_at', x.created_at) order by x.created_at desc), '[]'::jsonb)
    into v_events
    from (select a.action, a.actor_name, a.target, a.created_at
            from public.support_audit a
           where a.academy_id = v_academy and a.created_at > v_seen
           order by a.created_at desc limit 5) x;

  return jsonb_build_object(
    'active', coalesce(v_active, false),
    'expires_at', v_exp,
    'seconds_left', case when coalesce(v_active, false)
                         then greatest(0, floor(extract(epoch from (v_exp - now())))::int) else 0 end,
    'unseen', v_unseen,
    'events', v_events);
end $$;

revoke all on function public.support_notice() from public, anon;
grant execute on function public.support_notice() to authenticated;

-- ى) «شفت السجل»
create or replace function public.support_mark_seen()
returns void language plpgsql security definer set search_path = public as $$
declare v_academy uuid := public.current_academy();
begin
  if v_academy is null then raise exception 'not authenticated'; end if;
  if not public.has_perm('users.manage') then
    raise exception 'academy admin only' using errcode = '42501';
  end if;
  insert into public.support_seen (academy_id, seen_at) values (v_academy, now())
  on conflict (academy_id) do update set seen_at = now();
end $$;

revoke all on function public.support_mark_seen() from public, anon;
grant execute on function public.support_mark_seen() to authenticated;

