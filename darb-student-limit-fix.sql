-- Darb — the student-limit control in the operator console needs this (run once)
-- student-cap.sql calls public.is_operator(), and no card ever created it, so saving a
-- limit from the console failed silently. This creates that function and re-creates the
-- save function on top of it. Safe to run twice.

create or replace function public.is_operator() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select p.is_operator from public.profiles p where p.id = auth.uid()), false)
$$;

revoke all on function public.is_operator() from public, anon;
grant execute on function public.is_operator() to authenticated;

create or replace function public.operator_set_student_limit(p_academy uuid, p_limit int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_operator() then raise exception 'operator only' using errcode = '42501'; end if;
  update public.academies
     set student_limit = case when p_limit is null or p_limit <= 0 then null else p_limit end
   where id = p_academy;
  select count(*) into n from public.students where academy_id = p_academy;
  return jsonb_build_object(
    'ok', true,
    'student_limit', (select student_limit from public.academies where id = p_academy),
    'students', n);
end $$;

revoke all on function public.operator_set_student_limit(uuid, int) from public, anon;
grant execute on function public.operator_set_student_limit(uuid, int) to authenticated;

select proname from pg_proc
 where proname in ('is_operator', 'operator_set_student_limit', 'enforce_student_cap')
 order by 1;
