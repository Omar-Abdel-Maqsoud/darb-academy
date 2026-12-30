-- Darb — student cap per academy (run once)
alter table public.academies add column if not exists student_limit int;
alter table public.academies add column if not exists restoring_until timestamptz;

create or replace function public.enforce_student_cap()
returns trigger language plpgsql security definer set search_path = public as $$
declare lim int; until_ts timestamptz; n int;
begin
  select student_limit, restoring_until into lim, until_ts from public.academies where id = new.academy_id;
  if until_ts is not null and until_ts > now() then return new; end if;
  if lim is null or lim <= 0 then return new; end if;
  select count(*) into n from public.students where academy_id = new.academy_id and deleted_at is null;
  if n >= lim then raise exception 'student cap reached: % of %', n, lim using errcode = 'P0001'; end if;
  return new;
end $$;

drop trigger if exists trg_student_cap on public.students;
create trigger trg_student_cap before insert on public.students for each row execute function public.enforce_student_cap();

create or replace function public.set_restore_mode(p_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles p where p.id = auth.uid()
                 and (p.is_operator or (p.academy_id = public.current_academy() and p.role = 'admin')))
  then raise exception 'admin only' using errcode = 'P0001'; end if;
  update public.academies
     set restoring_until = case when coalesce(p_on, false) then now() + interval '10 minutes' else null end
   where id = public.current_academy();
  return jsonb_build_object('ok', true);
end $$;
grant execute on function public.set_restore_mode(boolean) to authenticated;

create or replace function public.operator_set_student_limit(p_academy uuid, p_limit int)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_operator() then raise exception 'operator only' using errcode = 'P0001'; end if;
  update public.academies set student_limit = p_limit where id = p_academy;
  return jsonb_build_object('ok', true);
end $$;
grant execute on function public.operator_set_student_limit(uuid, int) to authenticated;
