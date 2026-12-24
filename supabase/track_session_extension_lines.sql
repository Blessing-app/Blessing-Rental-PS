create table if not exists public.ps_session_extensions (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.ps_sessions(id) on delete cascade,
  duration_minutes integer not null check (duration_minutes between 30 and 300 and duration_minutes % 30 = 0),
  amount integer not null check (amount >= 0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default clock_timestamp()
);
alter table public.ps_session_extensions enable row level security;
drop policy if exists ps_session_extensions_public_select on public.ps_session_extensions;
drop policy if exists ps_session_extensions_public_insert on public.ps_session_extensions;
create policy ps_session_extensions_public_select on public.ps_session_extensions for select to anon using (true);
create policy ps_session_extensions_public_insert on public.ps_session_extensions for insert to anon with check (true);
revoke all on public.ps_session_extensions from public,anon,authenticated;
grant select,insert on public.ps_session_extensions to anon;
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='ps_session_extensions') then
    alter publication supabase_realtime add table public.ps_session_extensions;
  end if;
end $$;
create or replace function public.ps_add_session_time(p_session_id uuid, p_minutes integer)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare result public.ps_sessions;
begin
  if p_minutes < 30 or p_minutes > 300 or p_minutes % 30 <> 0 then
    raise exception 'Tambahan main harus kelipatan 30 menit, maksimal 5 jam';
  end if;
  update public.ps_sessions set extra_minutes=extra_minutes+p_minutes
    where id=p_session_id and end_at is null returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  insert into public.ps_session_extensions(session_id,duration_minutes,amount,created_by)
  values(result.id,p_minutes,(p_minutes / 60) * result.hourly_rate + case when p_minutes % 60 = 30 then 3000 else 0 end,auth.uid());
  return result;
end $$;
revoke all on function public.ps_add_session_time(uuid,integer) from public;
grant execute on function public.ps_add_session_time(uuid,integer) to anon;
