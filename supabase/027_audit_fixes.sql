-- 027 (applied as audit_offline_allowance_guild_fee, audit_prize_message, audit_is_admin_grant)
-- * submit_save: saves after time away now allow offline earnings (up to 16 h at half efficiency) instead of 5 minutes'
--   worth, so returning players are no longer flagged "over the limit" and their offline earnings count. False flags cleared.
-- * Guild exit fee only when a member leaves on their own, never when a guild is disbanded.
-- * Weekly prize announcement lists all treasury sources.
-- * is_admin() callable only by signed-in players.
do $$
declare src text; old text := 'elapsed    := least(300, raw_elapsed);';
begin
  select pg_get_functiondef('public.submit_save(jsonb)'::regprocedure) into src;
  if position(old in src) = 0 then raise exception 'elapsed line not found'; end if;
  execute replace(src, old, 'elapsed    := least(300, raw_elapsed) + 0.5 * least(greatest(raw_elapsed - 300, 0), 57600);   -- offline catch-up: up to 16 h at half efficiency');
end $$;
create or replace function public.treasury_on_guild_leave() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if pg_trigger_depth() > 1 then return null; end if;
  if coalesce(old.stake, 0) > 0 and exists (select 1 from public.players where id = old.player_id) then
    perform public.treasury_fee(old.player_id, old.stake * (select treasury_exit_fee_pct from public.gpls_config where id = 1) / 100, 'guild_exit_fee', (select name from public.guilds where id = old.guild_id));
  end if;
  return null;
end $$;
revoke all on function public.treasury_on_guild_leave() from public, anon, authenticated;
delete from public.sec_flags where kind = 'over_limit';
do $$
declare src text; old text := 'The treasury is filled by billboard rentals, SEC fines and guild fees. See it in the Company tab.';
begin
  select pg_get_functiondef('public.treasury_pay_week(integer)'::regprocedure) into src;
  if position(old in src) = 0 then raise exception 'text not found'; end if;
  execute replace(src, old, 'The treasury fills from billboards, SEC fines, game fees and shop spending. See it in the Company tab.');
end $$;
revoke all on function public.treasury_balance() from public, anon, authenticated;
grant execute on function public.treasury_balance() to authenticated;
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;
