-- 013: the player-day trigger helper is internal only
revoke execute on function public.log_player_day() from public, anon, authenticated;
