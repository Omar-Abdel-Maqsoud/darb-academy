-- Darb — the language belongs to the person, not the device (run once)
alter table public.profiles add column if not exists lang text;

create or replace function public.set_my_lang(p_value text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false); end if;
  if p_value not in ('ar','en') then return jsonb_build_object('ok', false); end if;
  update public.profiles set lang = p_value where id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.set_my_lang(text) from public, anon;
grant execute on function public.set_my_lang(text) to authenticated;
