-- Batasi daftar admin agar setiap akun hanya dapat membaca alamat emailnya sendiri.
drop policy if exists ps_admins_read on public.ps_admins;
drop policy if exists ps_admins_manage on public.ps_admins;
drop policy if exists ps_admins_self_read on public.ps_admins;
create policy ps_admins_self_read on public.ps_admins
  for select to authenticated
  using (email = lower(coalesce(auth.jwt()->>'email','')));

-- Akses data hanya bagi akun yang emailnya dimasukkan ke daftar admin.
do $$ declare t text; begin
  foreach t in array array['ps_units','ps_snacks','ps_settings','ps_sessions','ps_sales'] loop
    execute format('drop policy if exists %I on public.%I', t||'_admin_access', t);
    execute format(
      'create policy %I on public.%I for all to authenticated using (exists(select 1 from public.ps_admins a where a.email=lower(coalesce(auth.jwt()->>''email'','''')))) with check (exists(select 1 from public.ps_admins a where a.email=lower(coalesce(auth.jwt()->>''email'',''''))))',
      t||'_admin_access', t
    );
  end loop;
end $$;

revoke all on public.ps_admins from anon, authenticated;
grant select on public.ps_admins to authenticated;
grant select,insert,update,delete on public.ps_units,public.ps_snacks,public.ps_settings,public.ps_sessions,public.ps_sales to authenticated;
revoke all on public.ps_units,public.ps_snacks,public.ps_settings,public.ps_sessions,public.ps_sales from anon;

-- Transaction RPCs use invoker permissions, so RLS also applies inside the function.
create or replace function public.ps_start_session(p_customer text,p_unit_id uuid,p_package_hours integer)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare u public.ps_units; setting public.ps_settings; result public.ps_sessions;
begin
  if length(trim(coalesce(p_customer,'')))=0 then raise exception 'Nama pelanggan wajib diisi'; end if;
  if p_package_hours not between 1 and 3 then raise exception 'Paket main tidak valid'; end if;
  select * into setting from public.ps_settings where id=1 for update;
  if setting.outage_active then raise exception 'Listrik sedang padam'; end if;
  select * into u from public.ps_units where id=p_unit_id and active for update;
  if not found then raise exception 'Unit PS tidak tersedia'; end if;
  if exists(select 1 from public.ps_sessions where unit_id=p_unit_id and end_at is null) then raise exception 'Unit PS sedang dipakai'; end if;
  insert into public.ps_sessions(customer,unit_id,unit_name,hourly_rate,package_hours,outage_total_at_start,created_by)
  values(trim(p_customer),u.id,u.name,u.hourly_rate,p_package_hours,setting.outage_total_ms,auth.uid()) returning * into result;
  return result;
end $$;
create or replace function public.ps_add_session_hour(p_session_id uuid)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare result public.ps_sessions;
begin
  update public.ps_sessions set extra_hours=extra_hours+1 where id=p_session_id and end_at is null returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;
create or replace function public.ps_finish_session(p_session_id uuid)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare result public.ps_sessions;
begin
  update public.ps_sessions set end_at=now() where id=p_session_id and end_at is null returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;
create or replace function public.ps_set_power_outage(p_active boolean)
returns public.ps_settings language plpgsql security invoker set search_path=public as $$
declare setting public.ps_settings;
begin
  select * into setting from public.ps_settings where id=1 for update;
  if p_active and not setting.outage_active then
    update public.ps_settings set outage_active=true,outage_started_at=now(),updated_at=now() where id=1 returning * into setting;
  elsif not p_active and setting.outage_active then
    update public.ps_settings set outage_total_ms=outage_total_ms+greatest(0,(extract(epoch from (now()-outage_started_at))*1000)::bigint),outage_active=false,outage_started_at=null,updated_at=now() where id=1 returning * into setting;
  end if;
  return setting;
end $$;
create or replace function public.ps_record_sale(p_session_id uuid,p_buyer text,p_snack_id uuid,p_qty integer)
returns public.ps_sales language plpgsql security invoker set search_path=public as $$
declare product public.ps_snacks; sess public.ps_sessions; result public.ps_sales;
begin
  if p_qty is null or p_qty<1 then raise exception 'Jumlah minimal satu'; end if;
  select * into product from public.ps_snacks where id=p_snack_id and active;
  if not found then raise exception 'Jajanan tidak tersedia'; end if;
  if p_session_id is not null then
    select * into sess from public.ps_sessions where id=p_session_id and end_at is null;
    if not found then raise exception 'Sesi tidak aktif'; end if;
  end if;
  insert into public.ps_sales(session_id,customer,unit_name,snack_id,snack_name,snack_category,qty,unit_price,created_by)
  values(p_session_id,case when p_session_id is null then null else sess.customer end,case when p_session_id is null then null else sess.unit_name end,product.id,product.name,product.category,p_qty,product.price,auth.uid()) returning * into result;
  if p_session_id is null and nullif(trim(coalesce(p_buyer,'')),'') is not null then
    update public.ps_sales set customer=trim(p_buyer) where id=result.id returning * into result;
  end if;
  return result;
end $$;

revoke all on function public.ps_is_admin() from public,anon,authenticated;
revoke all on function public.ps_is_owner() from public,anon,authenticated;
drop function if exists public.ps_is_admin();
drop function if exists public.ps_is_owner();
revoke all on function public.ps_start_session(text,uuid,integer) from public,anon,authenticated;
revoke all on function public.ps_add_session_hour(uuid) from public,anon,authenticated;
revoke all on function public.ps_finish_session(uuid) from public,anon,authenticated;
revoke all on function public.ps_set_power_outage(boolean) from public,anon,authenticated;
revoke all on function public.ps_record_sale(uuid,text,uuid,integer) from public,anon,authenticated;
grant execute on function public.ps_start_session(text,uuid,integer) to authenticated;
grant execute on function public.ps_add_session_hour(uuid) to authenticated;
grant execute on function public.ps_finish_session(uuid) to authenticated;
grant execute on function public.ps_set_power_outage(boolean) to authenticated;
grant execute on function public.ps_record_sale(uuid,text,uuid,integer) to authenticated;

-- Keep the latest outage and restoration times for active-session display.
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


-- Optional manual rental payment for sessions ended early.
alter table public.ps_sessions
  add column if not exists paid_rent_amount integer check (paid_rent_amount is null or paid_rent_amount >= 0);

create or replace function public.ps_finish_session_paid(
  p_session_id uuid,
  p_paid_rent_amount integer
)
returns public.ps_sessions
language plpgsql
security invoker
set search_path=public
as $$
declare result public.ps_sessions;
begin
  if p_paid_rent_amount is null or p_paid_rent_amount < 0 then
    raise exception 'Nominal sewa PS harus berupa angka nol atau lebih';
  end if;
  update public.ps_sessions
    set end_at=clock_timestamp(), paid_rent_amount=p_paid_rent_amount
    where id=p_session_id and end_at is null
    returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;

revoke all on function public.ps_finish_session_paid(uuid,integer) from public;
grant execute on function public.ps_finish_session_paid(uuid,integer) to anon;


-- Early session close: store active play duration and the editable rental amount.
alter table public.ps_sessions
  add column if not exists paid_play_minutes integer check (paid_play_minutes is null or paid_play_minutes >= 0);

create or replace function public.ps_finish_session_early(
  p_session_id uuid,
  p_played_minutes integer,
  p_paid_rent_amount integer
)
returns public.ps_sessions
language plpgsql
security invoker
set search_path=public
as $$
declare result public.ps_sessions;
begin
  if p_played_minutes is null or p_played_minutes < 0 then
    raise exception 'Durasi main tidak valid';
  end if;
  if p_paid_rent_amount is null or p_paid_rent_amount < 0 then
    raise exception 'Nominal sewa PS harus berupa angka nol atau lebih';
  end if;
  update public.ps_sessions
    set end_at=clock_timestamp(),
        paid_play_minutes=p_played_minutes,
        paid_rent_amount=p_paid_rent_amount
    where id=p_session_id and end_at is null
    returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;

revoke all on function public.ps_finish_session_early(uuid,integer,integer) from public;
grant execute on function public.ps_finish_session_early(uuid,integer,integer) to anon;
