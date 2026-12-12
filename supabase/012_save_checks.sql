-- 012: stronger save checks. The game runs in the browser, so the server never trusts numbers it can't check.
-- Every save is compared with the previous one and the real time between them (at most 4 game blocks a second):
--   * counted earnings can't rise faster than the most validators the player could own, each earning the most a
--     validator can earn, times their Hard Fork bonus. Anything above that simply isn't counted (the save is kept,
--     so an honest player is never stuck). What a player could own is judged from server-counted earnings only.
--   * Hard Fork points can only rise when lifetime resets, by at most what that lifetime allows.
--   * the room size (era) in the save can't be bigger than earnings + bought coins could pay for, and the room size
--     that counts for achievements (v_era) is judged from server-counted earnings + bought coins only.
--   * outage and block-proposal counters can't rise faster than time allows; anything faster is ignored.
-- The server keeps its own checked totals: players.earned_total (coins earned, for rankings), saves.v_outages and
-- saves.v_proposed (for achievements), saves.v_era. A first save starts all of them at zero, so progress made before
-- the account joined the server never counts toward rewards.

alter table public.saves
  add column if not exists v_outages numeric not null default 0,
  add column if not exists v_proposed numeric not null default 0,
  add column if not exists v_era int not null default 0;

create or replace function public.submit_save(p_state jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  prev        public.saves%rowtype;
  elapsed     numeric;
  blocks_max  numeric;
  new_life    numeric := greatest(0, coalesce((p_state->>'lifetime')::numeric, 0));
  new_ema     numeric := coalesce((p_state->>'incomeEMA')::numeric, 0);
  new_fp      int     := greatest(0, coalesce((p_state->>'forkPoints')::int, 0));
  new_era     int     := least(3, greatest(0, coalesce((p_state->>'era')::int, 0)));
  new_out     numeric := greatest(0, coalesce((p_state->'stats'->>'outagesSurvived')::numeric, 0));
  new_prop    numeric := greatest(0, coalesce((p_state->'stats'->>'proposed')::numeric, 0));
  bought      numeric := 0;     -- bought coins still left out of rankings (fades over 24 h)
  bought_all  numeric := 0;     -- every coin ever bought with GPLS
  spendable   numeric;
  era_ok      int;
  vals        numeric := 4;
  max_gain    numeric;
  d_life      numeric;
  prev_out    numeric;
  prev_prop   numeric;
  d_out       numeric := 0;
  d_prop      numeric := 0;
  new_nw      numeric;
  earned_now  numeric := 0;
  era_v       int     := 0;     -- room size the player has paid for with server-counted coins
  v_era_new   int     := 0;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;

  select coalesce(sum(p.coins_granted * greatest(0, 1 - extract(epoch from now() - p.created_at) / 86400)), 0),
         coalesce(sum(p.coins_granted), 0)
    into bought, bought_all
    from public.gpls_purchases p where p.player_id = auth.uid();

  -- room size the player can have paid for: start money + earnings this run + every coin bought
  spendable := 1500000 + new_life + bought_all;
  era_ok := case when spendable >= 351000000 then 3 when spendable >= 51000000 then 2 when spendable >= 6000000 then 1 else 0 end;
  if new_era > era_ok then
    new_era := era_ok;
    p_state := jsonb_set(p_state, '{era}', to_jsonb(era_ok));
  end if;

  select coalesce(earned_total, 0) into earned_now from public.players where id = auth.uid();
  select * into prev from public.saves where player_id = auth.uid();
  if found then
    elapsed    := greatest(1, extract(epoch from now() - prev.updated_at));
    blocks_max := elapsed * 4 + 600;

    -- Hard Fork points only grow at a fork (lifetime resets), by at most sqrt(lifetime / 1e9) * 2
    if new_fp > prev.fork_points and (new_life >= prev.lifetime or new_fp - prev.fork_points > floor(sqrt(greatest(prev.lifetime, 0) / 1e9) * 2)) then
      new_fp := prev.fork_points;
      p_state := jsonb_set(p_state, '{forkPoints}', to_jsonb(new_fp));
    end if;

    -- what the player has really paid for, judged from coins the server counted
    era_v := greatest(prev.v_era, case when 1500000 + earned_now + bought_all >= 351000000 then 3 when 1500000 + earned_now + bought_all >= 51000000 then 2
                                       when 1500000 + earned_now + bought_all >= 6000000 then 1 else 0 end);
    -- most validators that room could hold (dual rigs from the Data Hall), plus 5 server farms once affordable
    vals := case least(era_v, 3) when 0 then 4 when 1 then 10 when 2 then 48 else 96 end
            + least(200, floor((1500000 + earned_now + bought_all) / 15000000));   -- server farms: about one validator per 15M spent
    -- a validator earns about 17,600 coins a block; 40,000 allows every lasting bonus stacked (CEO, boost, staking, real validators)
    max_gain := (elapsed * 4 + 20) * 40000 * vals * (1 + 0.25 * new_fp);
    d_life := case when new_life >= prev.lifetime then new_life - prev.lifetime else new_life end;   -- a fork resets lifetime
    d_life := least(d_life, max_gain);

    -- counters: count only what real time allows (a Hard Fork resets them, so a drop counts as a fresh start)
    -- at most one outage per 150 blocks, and each validator proposes at most one block in five
    prev_out  := coalesce((prev.state->'stats'->>'outagesSurvived')::numeric, 0);
    prev_prop := coalesce((prev.state->'stats'->>'proposed')::numeric, 0);
    d_out  := least(case when new_out  >= prev_out  then new_out  - prev_out  else new_out  end, elapsed * 4 / 150);
    d_prop := least(case when new_prop >= prev_prop then new_prop - prev_prop else new_prop end, elapsed * 4 * vals * 0.2);
    v_era_new := least(new_era, era_v);
  else
    d_life := 0;   -- first save: nothing before it counts toward rankings or rewards
  end if;

  new_nw := greatest(0, coalesce((p_state->>'coins')::numeric, 0) + coalesce((p_state->>'ownStake')::numeric, 0) - bought);

  insert into public.saves (player_id, state, net_worth, lifetime, income_ema, fork_points, updated_at, v_outages, v_proposed, v_era)
  values (auth.uid(), p_state, new_nw, new_life, new_ema, new_fp, now(), 0, 0, 0)
  on conflict (player_id) do update set
    state = excluded.state, net_worth = excluded.net_worth, lifetime = excluded.lifetime,
    income_ema = excluded.income_ema, fork_points = excluded.fork_points, updated_at = now(),
    v_outages = public.saves.v_outages + d_out,
    v_proposed = public.saves.v_proposed + d_prop,
    -- a room size counts for achievements once the player has paid for it with server-counted coins
    v_era = greatest(public.saves.v_era, v_era_new);

  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),
         earned_total = earned_total + d_life
   where id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.submit_save(jsonb) from public, anon;
grant execute on function public.submit_save(jsonb) to authenticated;
