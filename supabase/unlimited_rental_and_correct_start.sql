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
