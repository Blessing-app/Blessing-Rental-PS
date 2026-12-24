-- Allow a 30-minute initial package while retaining all legacy hourly packages.
alter table public.ps_sessions
  drop constraint if exists ps_sessions_package_hours_check;
alter table public.ps_sessions alter column package_hours type numeric;
alter table public.ps_sessions
  add constraint ps_sessions_package_hours_check check (package_hours in (0.5, 1, 2, 3));

-- New RPC keeps old clients compatible and saves the package and optional extra
-- time atomically. Existing unit and outage checks use the same row locks.
create or replace function public.ps_start_session_minutes(p_customer text,p_unit_id uuid,p_package_minutes integer,p_extra_minutes integer default 0)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare u public.ps_units; setting public.ps_settings; result public.ps_sessions;
begin
  if p_package_minutes is null or p_package_minutes not in (30,60,120,180) then raise exception 'Paket main tidak valid'; end if;
  if p_extra_minutes is null or p_extra_minutes not in (0,30) then raise exception 'Tambahan main tidak valid'; end if;
  if p_package_minutes = 30 then
    if length(trim(coalesce(p_customer,'')))=0 then raise exception 'Nama pelanggan wajib diisi'; end if;
    select * into setting from public.ps_settings where id=1 for update;
    if setting.outage_active then raise exception 'Listrik sedang padam'; end if;
    select * into u from public.ps_units where id=p_unit_id and active for update;
    if not found then raise exception 'Unit PS tidak tersedia'; end if;
    if exists(select 1 from public.ps_sessions where unit_id=p_unit_id and end_at is null) then raise exception 'Unit PS sedang dipakai'; end if;
    insert into public.ps_sessions(customer,unit_id,unit_name,hourly_rate,package_hours,outage_total_at_start,created_by)
    values(trim(p_customer),u.id,u.name,u.hourly_rate,0.5,setting.outage_total_ms,auth.uid()) returning * into result;
  else
    result := public.ps_start_session(p_customer,p_unit_id,p_package_minutes / 60);
  end if;
  if p_extra_minutes = 30 then
    result := public.ps_add_session_time(result.id,30);
  end if;
  return result;
end $$;
revoke all on function public.ps_start_session_minutes(text,uuid,integer,integer) from public,anon,authenticated;
grant execute on function public.ps_start_session_minutes(text,uuid,integer,integer) to anon;
notify pgrst,'reload schema';
