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
