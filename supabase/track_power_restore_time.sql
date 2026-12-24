alter table public.ps_settings
  add column if not exists outage_last_started_at timestamptz,
  add column if not exists outage_last_resumed_at timestamptz;

update public.ps_settings
set outage_last_resumed_at=updated_at
where id=1 and outage_active=false and outage_total_ms>0 and outage_last_resumed_at is null;

create or replace function public.ps_set_power_outage(p_active boolean)
returns public.ps_settings
language plpgsql
security invoker
set search_path=public
as $$
declare
  setting public.ps_settings;
  event_at timestamptz := clock_timestamp();
begin
  select * into setting from public.ps_settings where id=1 for update;
  if p_active and not setting.outage_active then
    update public.ps_settings
      set outage_active=true,
          outage_started_at=event_at,
          outage_last_started_at=event_at,
          updated_at=event_at
      where id=1 returning * into setting;
  elsif not p_active and setting.outage_active then
    update public.ps_settings
      set outage_total_ms=outage_total_ms+greatest(0,(extract(epoch from (event_at-outage_started_at))*1000)::bigint),
          outage_active=false,
          outage_started_at=null,
          outage_last_resumed_at=event_at,
          updated_at=event_at
      where id=1 returning * into setting;
  end if;
  return setting;
end $$;

revoke all on function public.ps_set_power_outage(boolean) from public;
grant execute on function public.ps_set_power_outage(boolean) to anon;
