-- 015 (applied): a company's HQ city is chosen once; later syncs can't move it.
create or replace function public.update_company(p_name text, p_city text, p_lat numeric, p_lon numeric, p_validators integer, p_reputation numeric, p_commission numeric, p_online boolean)
 returns void language plpgsql security definer set search_path to 'public' as $function$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;
  update public.players set
    company_name = coalesce(nullif(left(trim(p_name), 28), ''), company_name),
    city = coalesce(city, nullif(trim(p_city), '')),
    lat  = case when city is null then p_lat else lat end,
    lon  = case when city is null then p_lon else lon end,
    validators = greatest(0, least(p_validators, 2000)), reputation = greatest(0, least(p_reputation, 100)),
    commission = greatest(0, least(p_commission, 0.25)), online = p_online, last_seen = now()
  where id = auth.uid();
end $function$;
