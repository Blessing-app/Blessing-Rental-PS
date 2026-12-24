-- Run once in the Supabase SQL Editor for Catatan Rental PS.
-- Allows a trusted operator using the app link to unlock a transaction for 10 minutes.
create table if not exists public.ps_transaction_unlocks (
  transaction_type text not null check (transaction_type in ('rent','snack')),
  transaction_id uuid not null,
  unlocked_at timestamptz not null default now(),
  primary key (transaction_type, transaction_id)
);

alter table public.ps_transaction_unlocks enable row level security;
drop policy if exists ps_transaction_unlocks_public_read on public.ps_transaction_unlocks;
drop policy if exists ps_transaction_unlocks_public_link on public.ps_transaction_unlocks;
create policy ps_transaction_unlocks_public_read
  on public.ps_transaction_unlocks for select to anon using (true);
revoke all on public.ps_transaction_unlocks from anon;
grant select on public.ps_transaction_unlocks to anon;

create or replace function public.ps_unlock_transaction(p_type text,p_id uuid)
returns public.ps_transaction_unlocks
language plpgsql security definer set search_path=public as $$
declare result public.ps_transaction_unlocks;
begin
  if p_type='rent' then
    if not exists(select 1 from public.ps_sessions where id=p_id and end_at is not null and end_at<=now()-interval '24 hours') then
      raise exception 'Transaksi sewa belum terkunci atau tidak ditemukan';
    end if;
  elsif p_type='snack' then
    if not exists(select 1 from public.ps_sales where id=p_id and created_at<=now()-interval '24 hours') then
      raise exception 'Transaksi jajanan belum terkunci atau tidak ditemukan';
    end if;
  else
    raise exception 'Jenis transaksi tidak valid';
  end if;
  insert into public.ps_transaction_unlocks(transaction_type,transaction_id,unlocked_at)
  values(p_type,p_id,now())
  on conflict(transaction_type,transaction_id) do update set unlocked_at=excluded.unlocked_at
  returning * into result;
  return result;
end $$;
revoke all on function public.ps_unlock_transaction(text,uuid) from public;
grant execute on function public.ps_unlock_transaction(text,uuid) to anon;

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname='supabase_realtime' and schemaname='public'
      and tablename='ps_transaction_unlocks'
  ) then
    alter publication supabase_realtime add table public.ps_transaction_unlocks;
  end if;
end $$;
