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


-- Store active play duration for the abrupt close and manual rental fee.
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
