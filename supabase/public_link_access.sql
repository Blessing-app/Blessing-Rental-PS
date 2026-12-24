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
grant execute on function public.ps_add_session_time(uuid,integer) to anon;
grant select,insert on public.ps_session_extensions to anon;

grant execute on function public.ps_finish_session_paid(uuid,integer) to anon;

grant execute on function public.ps_finish_session_early(uuid,integer,integer) to anon;
grant select on public.ps_transaction_unlocks to anon;
grant execute on function public.ps_unlock_transaction(text,uuid) to anon;
