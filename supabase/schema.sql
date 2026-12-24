-- Database Catatan Rental PS. Jalankan di SQL Editor pada proyek Supabase khusus aplikasi ini.
-- Tidak ada service_role key di aplikasi browser.
create extension if not exists pgcrypto;

create table if not exists public.ps_admins (
  email text primary key check (email = lower(email)),
  role text not null default 'admin' check (role in ('owner','admin')),
  created_at timestamptz not null default now()
);
create table if not exists public.ps_units (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  console_type text not null default 'Lainnya',
  hourly_rate integer not null default 0 check (hourly_rate >= 0),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists ps_units_name_lower_uq on public.ps_units (lower(name)) where active;
create table if not exists public.ps_snacks (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  category text not null check (category in ('Teteh','Anto')),
  price integer not null default 0 check (price >= 0),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists ps_snacks_name_lower_uq on public.ps_snacks (lower(name)) where active;
create table if not exists public.ps_settings (
  id integer primary key check (id = 1),
  outage_active boolean not null default false,
  outage_started_at timestamptz,
  outage_total_ms bigint not null default 0 check (outage_total_ms >= 0),
  updated_at timestamptz not null default now(),
  check ((outage_active and outage_started_at is not null) or (not outage_active and outage_started_at is null))
);
insert into public.ps_settings(id) values (1) on conflict (id) do nothing;
create table if not exists public.ps_sessions (
  id uuid primary key default gen_random_uuid(),
  customer text not null check (length(trim(customer)) > 0),
  unit_id uuid references public.ps_units(id) on delete set null,
  unit_name text not null,
  hourly_rate integer not null check (hourly_rate >= 0),
  package_hours integer not null check (package_hours between 1 and 3),
  extra_hours integer not null default 0 check (extra_hours >= 0),
  extra_minutes integer not null default 0 check (extra_minutes >= 0 and extra_minutes % 30 = 0),
  start_at timestamptz not null default now(),
  end_at timestamptz,
  outage_total_at_start bigint not null default 0 check (outage_total_at_start >= 0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists ps_sessions_start_idx on public.ps_sessions(start_at desc);
create index if not exists ps_sessions_active_unit_idx on public.ps_sessions(unit_id) where end_at is null;
create table if not exists public.ps_sales (
  id uuid primary key default gen_random_uuid(),
  session_id uuid references public.ps_sessions(id) on delete set null,
  customer text,
  unit_name text,
  snack_id uuid references public.ps_snacks(id) on delete set null,
  snack_name text not null,
  snack_category text not null check (snack_category in ('Teteh','Anto')),
  qty integer not null check (qty > 0),
  unit_price integer not null check (unit_price >= 0),
  created_at timestamptz not null default now(),
  created_by uuid references auth.users(id) on delete set null
);
create index if not exists ps_sales_created_idx on public.ps_sales(created_at desc);
create index if not exists ps_sales_session_idx on public.ps_sales(session_id);

create table if not exists public.ps_transaction_unlocks (
  transaction_type text not null check (transaction_type in ('rent','snack')),
  transaction_id uuid not null,
  unlocked_at timestamptz not null default now(),
  primary key (transaction_type, transaction_id)
);
alter table public.ps_transaction_unlocks enable row level security;
drop policy if exists ps_transaction_unlocks_public_read on public.ps_transaction_unlocks;
create policy ps_transaction_unlocks_public_read on public.ps_transaction_unlocks
  for select to anon using (true);
revoke all on public.ps_transaction_unlocks from anon;
grant select on public.ps_transaction_unlocks to anon;
create or replace function public.ps_unlock_transaction(p_type text,p_id uuid)
returns public.ps_transaction_unlocks language plpgsql security definer set search_path=public as $$
declare result public.ps_transaction_unlocks;
begin
  if p_type='rent' then
    if not exists(select 1 from public.ps_sessions where id=p_id and end_at is not null and end_at<=now()-interval '24 hours') then raise exception 'Transaksi sewa belum terkunci atau tidak ditemukan'; end if;
  elsif p_type='snack' then
    if not exists(select 1 from public.ps_sales where id=p_id and created_at<=now()-interval '24 hours') then raise exception 'Transaksi jajanan belum terkunci atau tidak ditemukan'; end if;
  else raise exception 'Jenis transaksi tidak valid'; end if;
  insert into public.ps_transaction_unlocks(transaction_type,transaction_id,unlocked_at) values(p_type,p_id,now())
  on conflict(transaction_type,transaction_id) do update set unlocked_at=excluded.unlocked_at returning * into result;
  return result;
end $$;
revoke all on function public.ps_unlock_transaction(text,uuid) from public;
grant execute on function public.ps_unlock_transaction(text,uuid) to anon;

create or replace function public.ps_is_admin() returns boolean
language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ps_admins a where a.email=lower(coalesce(auth.jwt()->>'email','')))
$$;
create or replace function public.ps_is_owner() returns boolean
language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ps_admins a where a.email=lower(coalesce(auth.jwt()->>'email','')) and a.role='owner')
$$;
revoke all on function public.ps_is_admin() from public;
revoke all on function public.ps_is_owner() from public;
grant execute on function public.ps_is_admin() to authenticated;
grant execute on function public.ps_is_owner() to authenticated;

alter table public.ps_admins enable row level security;
alter table public.ps_units enable row level security;
alter table public.ps_snacks enable row level security;
alter table public.ps_settings enable row level security;
alter table public.ps_sessions enable row level security;
alter table public.ps_sales enable row level security;

drop policy if exists ps_admins_read on public.ps_admins;
create policy ps_admins_read on public.ps_admins for select to authenticated using (public.ps_is_admin());
drop policy if exists ps_admins_manage on public.ps_admins;
create policy ps_admins_manage on public.ps_admins for all to authenticated using (public.ps_is_owner()) with check (public.ps_is_owner());

do $$ declare t text; begin
  foreach t in array array['ps_units','ps_snacks','ps_settings','ps_sessions','ps_sales'] loop
    execute format('drop policy if exists %I on public.%I', t||'_admin_access', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.ps_is_admin()) with check (public.ps_is_admin())', t||'_admin_access', t);
  end loop;
end $$;

grant select,insert,update,delete on public.ps_admins,public.ps_units,public.ps_snacks,public.ps_settings,public.ps_sessions,public.ps_sales to authenticated;
revoke all on public.ps_admins,public.ps_units,public.ps_snacks,public.ps_settings,public.ps_sessions,public.ps_sales from anon;

create or replace function public.ps_start_session(p_customer text,p_unit_id uuid,p_package_hours integer)
returns public.ps_sessions language plpgsql security definer set search_path=public as $$
declare u public.ps_units; setting public.ps_settings; result public.ps_sessions;
begin
  if not public.ps_is_admin() then raise exception 'Akses admin diperlukan'; end if;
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
returns public.ps_sessions language plpgsql security definer set search_path=public as $$
declare result public.ps_sessions;
begin
  if not public.ps_is_admin() then raise exception 'Akses admin diperlukan'; end if;
  update public.ps_sessions set extra_hours=extra_hours+1 where id=p_session_id and end_at is null returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;
create or replace function public.ps_finish_session(p_session_id uuid)
returns public.ps_sessions language plpgsql security definer set search_path=public as $$
declare result public.ps_sessions;
begin
  if not public.ps_is_admin() then raise exception 'Akses admin diperlukan'; end if;
  update public.ps_sessions set end_at=now() where id=p_session_id and end_at is null returning * into result;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  return result;
end $$;
create or replace function public.ps_set_power_outage(p_active boolean)
returns public.ps_settings language plpgsql security definer set search_path=public as $$
declare setting public.ps_settings;
begin
  if not public.ps_is_admin() then raise exception 'Akses admin diperlukan'; end if;
  select * into setting from public.ps_settings where id=1 for update;
  if p_active and not setting.outage_active then
    update public.ps_settings set outage_active=true,outage_started_at=now(),updated_at=now() where id=1 returning * into setting;
  elsif not p_active and setting.outage_active then
    update public.ps_settings set outage_total_ms=outage_total_ms+greatest(0,(extract(epoch from (now()-outage_started_at))*1000)::bigint),outage_active=false,outage_started_at=null,updated_at=now() where id=1 returning * into setting;
  end if;
  return setting;
end $$;
create or replace function public.ps_record_sale(p_session_id uuid,p_buyer text,p_snack_id uuid,p_qty integer)
returns public.ps_sales language plpgsql security definer set search_path=public as $$
declare product public.ps_snacks; sess public.ps_sessions; result public.ps_sales;
begin
  if not public.ps_is_admin() then raise exception 'Akses admin diperlukan'; end if;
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
revoke all on function public.ps_start_session(text,uuid,integer) from public;
revoke all on function public.ps_add_session_hour(uuid) from public;
revoke all on function public.ps_finish_session(uuid) from public;
revoke all on function public.ps_set_power_outage(boolean) from public;
revoke all on function public.ps_record_sale(uuid,text,uuid,integer) from public;
grant execute on function public.ps_start_session(text,uuid,integer) to authenticated;
grant execute on function public.ps_add_session_hour(uuid) to authenticated;
grant execute on function public.ps_finish_session(uuid) to authenticated;
grant execute on function public.ps_set_power_outage(boolean) to authenticated;
grant execute on function public.ps_record_sale(uuid,text,uuid,integer) to authenticated;

insert into public.ps_units(name,console_type,hourly_rate) values
 ('PS 1','PlayStation lainnya',10000),('PS 2','PlayStation lainnya',10000),('PS 3','PlayStation lainnya',10000),
 ('PS 4','PlayStation lainnya',10000),('PS 5','PlayStation lainnya',10000),('PS 6','PlayStation lainnya',10000)
on conflict do nothing;

do $$ declare t text; begin
  foreach t in array array['ps_admins','ps_units','ps_snacks','ps_settings','ps_sessions','ps_sales','ps_transaction_unlocks'] loop
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then
      execute format('alter publication supabase_realtime add table public.%I',t);
    end if;
  end loop;
end $$;

-- Setelah akun email dibuat di Authentication > Users, daftarkan admin melalui SQL:
-- insert into public.ps_admins(email,role) values
--   ('pemilik@email.com','owner'), ('admin-kedua@email.com','admin')
-- on conflict (email) do update set role=excluded.role;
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
-- Public-link mode selected by the owner for personal use without login.
-- Anyone who obtains the URL can read and change rental PS records in this project.
do $$ declare t text; begin
  foreach t in array array['ps_units','ps_snacks','ps_settings','ps_sessions','ps_sales'] loop
    execute format('drop policy if exists %I on public.%I',t||'_public_link_access',t);
    execute format('create policy %I on public.%I for all to anon using (true) with check (true)',t||'_public_link_access',t);
  end loop;
end $$;
grant select,insert,update,delete on public.ps_units,public.ps_snacks,public.ps_settings,public.ps_sessions,public.ps_sales to anon;
grant execute on function public.ps_start_session(text,uuid,integer) to anon;
grant execute on function public.ps_add_session_hour(uuid) to anon;
grant execute on function public.ps_finish_session(uuid) to anon;
grant execute on function public.ps_set_power_outage(boolean) to anon;
grant execute on function public.ps_record_sale(uuid,text,uuid,integer) to anon;
alter table public.ps_sessions add column if not exists extra_minutes integer not null default 0 check (extra_minutes >= 0 and extra_minutes % 30 = 0);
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
  return result;
end $$;
revoke all on function public.ps_add_session_time(uuid,integer) from public,anon,authenticated;
grant execute on function public.ps_add_session_time(uuid,integer) to anon;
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
revoke all on function public.ps_add_session_time(uuid,integer) from public,anon,authenticated;
grant execute on function public.ps_add_session_time(uuid,integer) to anon;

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

-- Unlimited play uses package_hours=0; fixed package data remains unchanged.
alter table public.ps_sessions drop constraint if exists ps_sessions_package_hours_check;
alter table public.ps_sessions add constraint ps_sessions_package_hours_check check (package_hours in (0, 0.5, 1, 2, 3));
alter table public.ps_sessions drop constraint if exists ps_sessions_unlimited_fields_check;
alter table public.ps_sessions add constraint ps_sessions_unlimited_fields_check check (
  package_hours <> 0 or (extra_hours = 0 and extra_minutes = 0 and
  ((end_at is null and paid_play_minutes is null and paid_rent_amount is null) or (end_at is not null and paid_play_minutes is not null and paid_rent_amount is not null)))
);

create or replace function public.ps_start_session_minutes(p_customer text,p_unit_id uuid,p_package_minutes integer,p_extra_minutes integer default 0)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare u public.ps_units; setting public.ps_settings; result public.ps_sessions;
begin
  if p_package_minutes is null or p_package_minutes not in (0,30,60,120,180) then raise exception 'Paket main tidak valid'; end if;
  if p_extra_minutes is null or p_extra_minutes not in (0,30) then raise exception 'Tambahan main tidak valid'; end if;
  if p_package_minutes = 0 and p_extra_minutes <> 0 then raise exception 'Sesi tanpa batas tidak memerlukan tambahan waktu'; end if;
  if p_package_minutes in (0,30) then
    if length(trim(coalesce(p_customer,'')))=0 then raise exception 'Nama pelanggan wajib diisi'; end if;
    select * into setting from public.ps_settings where id=1 for update;
    if setting.outage_active then raise exception 'Listrik sedang padam'; end if;
    select * into u from public.ps_units where id=p_unit_id and active for update;
    if not found then raise exception 'Unit PS tidak tersedia'; end if;
    if exists(select 1 from public.ps_sessions where unit_id=p_unit_id and end_at is null) then raise exception 'Unit PS sedang dipakai'; end if;
    insert into public.ps_sessions(customer,unit_id,unit_name,hourly_rate,package_hours,outage_total_at_start,created_by)
    values(trim(p_customer),u.id,u.name,u.hourly_rate,p_package_minutes::numeric / 60,setting.outage_total_ms,auth.uid()) returning * into result;
  else
    result := public.ps_start_session(p_customer,p_unit_id,p_package_minutes / 60);
  end if;
  if p_extra_minutes = 30 then
    result := public.ps_add_session_time(result.id,30);
  end if;
  return result;
end $$;


-- Restrict existing direct updates of active session start times; this trigger
-- is not an RPC and has no executable public grant.
create or replace function public.ps_guard_active_session_start()
returns trigger language plpgsql security invoker set search_path=public as $$
declare s public.ps_sessions; setting public.ps_settings; baseline bigint; last_start timestamptz; last_end timestamptz; last_duration bigint; now_at timestamptz;
begin
  if old.end_at is not null or new.end_at is not null or new.start_at=old.start_at then return new; end if;
  select * into setting from public.ps_settings where id=1;
  s:=old;
  now_at := clock_timestamp();
  if new.start_at is null or new.start_at > now_at then raise exception 'Jam mulai tidak boleh melebihi waktu sekarang'; end if;
  if date_trunc('minute',new.start_at)=date_trunc('minute',s.start_at) then new.start_at:=old.start_at;new.outage_total_at_start:=old.outage_total_at_start;return new;end if;
  if exists(select 1 from public.ps_sessions x where x.unit_id=s.unit_id and x.id<>s.id and x.start_at<now_at and coalesce(x.end_at,now_at)>new.start_at) then
    raise exception 'Jam mulai bertabrakan dengan sesi lain pada unit ini';
  end if;
  baseline := s.outage_total_at_start;
  if setting.outage_active and new.start_at>=setting.outage_started_at then
    baseline := setting.outage_total_ms + greatest(0,(extract(epoch from (new.start_at-setting.outage_started_at))*1000)::bigint);
  else
    -- When an outage is ongoing, last_started points at this outage, so only
    -- the previous baseline is reliable for times before the current outage.
    last_start := setting.outage_last_started_at;
    last_end := setting.outage_last_resumed_at;
    if not setting.outage_active and last_start is not null and last_end is not null and last_end>=last_start then
      last_duration := (extract(epoch from (last_end-last_start))*1000)::bigint;
      if new.start_at>=last_end then
        baseline := setting.outage_total_ms;
      elsif new.start_at>=last_start then
        baseline := greatest(0,setting.outage_total_ms-last_duration) + (extract(epoch from (new.start_at-last_start))*1000)::bigint;
      elsif new.start_at>=s.start_at and s.outage_total_at_start=greatest(0,setting.outage_total_ms-last_duration) then
        baseline := s.outage_total_at_start;
      elsif setting.outage_total_ms=last_duration then
        baseline := 0;
      else
        raise exception 'Riwayat listrik padam sebelum jam ini tidak lengkap. Pilih waktu yang lebih baru.';
      end if;
    elsif setting.outage_active then
      if last_end is not null and new.start_at>=last_end then baseline:=setting.outage_total_ms;
      elsif setting.outage_total_ms=0 then baseline:=0;
      elsif new.start_at>=s.start_at and s.outage_total_at_start=setting.outage_total_ms then baseline:=s.outage_total_at_start;
      else raise exception 'Riwayat listrik padam sebelum jam ini tidak lengkap. Pilih waktu yang lebih baru.'; end if;
    elsif setting.outage_total_ms=0 then baseline:=0;
    elsif new.start_at>=s.start_at and s.outage_total_at_start=setting.outage_total_ms then baseline:=setting.outage_total_ms;
    else raise exception 'Riwayat listrik padam sebelum jam ini tidak lengkap. Pilih waktu yang lebih baru.';
    end if;
  end if;
  new.outage_total_at_start:=baseline;
  return new;
end $$;
revoke all on function public.ps_guard_active_session_start() from public,anon,authenticated;
drop trigger if exists ps_correct_active_start_guard on public.ps_sessions;
create trigger ps_correct_active_start_guard before update of start_at on public.ps_sessions for each row execute function public.ps_guard_active_session_start();

-- Keep the existing cashier RPC and its existing privileges.
create or replace function public.ps_finish_session_early(p_session_id uuid,p_played_minutes integer,p_paid_rent_amount integer)
returns public.ps_sessions language plpgsql security invoker set search_path=public as $$
declare s public.ps_sessions; setting public.ps_settings; finished_at timestamptz; ongoing numeric:=0; elapsed numeric; played integer; rent integer;
begin
  if p_played_minutes is null or p_played_minutes < 0 then raise exception 'Durasi main tidak valid'; end if;
  if p_paid_rent_amount is null or p_paid_rent_amount < 0 then raise exception 'Nominal sewa PS harus berupa angka nol atau lebih'; end if;
  select * into setting from public.ps_settings where id=1 for update;
  select * into s from public.ps_sessions where id=p_session_id and end_at is null for update;
  if not found then raise exception 'Sesi aktif tidak ditemukan'; end if;
  finished_at:=clock_timestamp();
  played:=p_played_minutes; rent:=p_paid_rent_amount;
  if s.package_hours=0 then
    if setting.outage_active then ongoing:=greatest(0,extract(epoch from(finished_at-setting.outage_started_at))*1000); end if;
    elapsed:=greatest(0,extract(epoch from(finished_at-s.start_at))*1000-greatest(0,setting.outage_total_ms+ongoing-s.outage_total_at_start));
    played:=ceil(elapsed/60000)::integer;
    rent:=round(played::numeric*s.hourly_rate/60)::integer;
    if p_paid_rent_amount is distinct from rent then raise exception 'Tagihan berubah. Periksa nominal terbaru.'; end if;
  end if;
  update public.ps_sessions set end_at=finished_at,paid_play_minutes=played,paid_rent_amount=rent where id=s.id returning * into s;
  return s;
end $$;
notify pgrst,'reload schema';

-- Share rate versions on the existing settings row. No new access grants.
alter table public.ps_settings add column if not exists share_history jsonb not null default
  '[{"effective_at":"1970-01-01T00:00:00Z","rates":[{"name":"Anto","bps":3000},{"name":"Teteh","bps":5000},{"name":"Listrik","bps":1000},{"name":"Servis","bps":1000}]}]'::jsonb;
alter table public.ps_settings add column if not exists share_revision integer not null default 0;

-- Append-only versions, validated and timestamped on the server. Existing
-- electricity updates do not touch these fields.
create or replace function public.ps_guard_share_history()
returns trigger language plpgsql security invoker set search_path=public as $$
declare version jsonb; rates jsonb; r jsonb; name text; bps integer; sum_bps integer:=0; names text[]:='{}'; normalized jsonb:='[]'; n integer;
begin
  if new.share_revision is distinct from old.share_revision then raise exception 'Revisi bagi hasil dikelola oleh database'; end if;
  if new.share_history is not distinct from old.share_history then return new; end if;
  if jsonb_typeof(new.share_history) is distinct from 'array' then raise exception 'Format riwayat bagi hasil tidak valid'; end if;
  n:=jsonb_array_length(new.share_history);
  if n<>jsonb_array_length(old.share_history)+1 or (new.share_history-(n-1)) is distinct from old.share_history then
    raise exception 'Riwayat bagi hasil sebelumnya tidak boleh diubah';
  end if;
  version:=new.share_history->(n-1); rates:=version->'rates';
  if jsonb_typeof(rates) is distinct from 'array' then raise exception 'Daftar bagi hasil tidak valid'; end if;
  if jsonb_array_length(rates)<1 or jsonb_array_length(rates)>100 then raise exception 'Jumlah penerima tidak valid'; end if;
  for r in select value from jsonb_array_elements(rates) loop
    if jsonb_typeof(r->'name') is distinct from 'string' or jsonb_typeof(r->'bps') is distinct from 'number' then raise exception 'Nama dan persentase wajib diisi'; end if;
    name:=trim(r->>'name');
    if length(name)<1 or length(name)>60 or lower(name)=any(names) then raise exception 'Nama penerima kosong, terlalu panjang, atau duplikat'; end if;
    if (r->>'bps')::numeric<1 or (r->>'bps')::numeric>10000 or (r->>'bps')::numeric<>trunc((r->>'bps')::numeric) then raise exception 'Persentase tidak valid'; end if;
    bps:=(r->>'bps')::numeric::integer;
    names:=array_append(names,lower(name));sum_bps:=sum_bps+bps;
    normalized:=normalized||jsonb_build_array(jsonb_build_object('name',name,'bps',bps));
  end loop;
  if sum_bps<>10000 then raise exception 'Total persentase harus tepat 100%%'; end if;
  new.share_history:=old.share_history||jsonb_build_array(jsonb_build_object('effective_at',clock_timestamp(),'rates',normalized));
  new.share_revision:=old.share_revision+1;
  return new;
end $$;
revoke all on function public.ps_guard_share_history() from public,anon,authenticated;
drop trigger if exists ps_share_history_guard on public.ps_settings;
create trigger ps_share_history_guard before update of share_history,share_revision on public.ps_settings for each row execute function public.ps_guard_share_history();
notify pgrst,'reload schema';
