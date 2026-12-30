-- Darb 5.8 — the public demo opens for any visitor, read-only, with no account (run once)
-- One function that names the demo academy, one read grant for anon, one read policy
-- per table that can only ever match that academy, and the shared demo login switched off.
-- Safe to run twice: it drops the policy before creating it.

create or replace function public.demo_academy() returns uuid
language sql stable security definer set search_path = public
as $$ select id from public.academies where slug = 'demo-3a6a94' $$;

revoke all on function public.demo_academy() from public;
grant execute on function public.demo_academy() to anon, authenticated;

grant select on public.academies, public.profiles, public.groups,
  public.students, public.attendance_sessions, public.attendance_marks,
  public.fee_periods, public.payments, public.message_templates,
  public.message_sends, public.v_student_balance to anon;

do $$
declare t text;
begin
  foreach t in array array['academies','profiles','groups','students',
    'attendance_sessions','attendance_marks','fee_periods','payments',
    'message_templates','message_sends'] loop
    execute format('drop policy if exists demo_visit on public.%I', t);
    if t = 'academies' then
      execute 'create policy demo_visit on public.academies for select to anon using (id = public.demo_academy())';
    else
      execute format('create policy demo_visit on public.%I for select to anon using (academy_id = public.demo_academy())', t);
    end if;
  end loop;
end $$;

update public.profiles set active = false where username = 'demo';

notify pgrst, 'reload schema';

select public.demo_academy() as demo_academy, (select count(*) from pg_policies where schemaname = 'public' and policyname = 'demo_visit') as demo_policies;
