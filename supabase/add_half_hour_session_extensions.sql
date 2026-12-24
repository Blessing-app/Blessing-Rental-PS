alter table public.ps_sessions add column if not exists extra_minutes integer not null default 0 check (extra_minutes >= 0 and extra_minutes % 30 = 0);

create or replace function public.ps_add_session_time(p_session_id uuid, p_minutes integer)
returns public.ps_sessions
language plpgsql
security invoker
set search_path = public
as $$
declare result public.ps_sessions;
begin
  if p_minutes < 30 or p_minutes > 300 or p_minutes % 30 <> 0 then
    raise exception 'Tambahan main harus kelipatan 30 menit, maksimal 5 jam';
  end if;
  update public.ps_sessions
  set extra_minutes = extra_minutes + p_minutes
  where id = p_session_id and end_at is null
  returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end
$$;

revoke all on function public.ps_add_session_time(uuid, integer) from public;
grant execute on function public.ps_add_session_time(uuid, integer) to anon;
