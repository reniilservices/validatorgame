-- 018 (applied): audit fixes.
--  1. Hard Fork points are allowed from server-counted earnings (saves.v_life), not the lifetime the game reports.
--  2. Staking with other companies and pooling into a guild can't exceed what the server has accounted for.
--  3. The validator count a company reports is capped at what its room and farms can hold.
--  4. A guild founder can't hand the guild to another account.

alter table public.saves add column if not exists v_life numeric not null default 0;
update public.saves s set v_life = least(greatest(coalesce(s.lifetime, 0), 0), coalesce(p.earned_total, 0))
  from public.players p where p.id = s.player_id;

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
  v_life_new  numeric := 0;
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
    -- the game saves every 30 s while open (about once a minute in a background tab); a longer gap means it was closed and earned nothing
    elapsed    := least(300, greatest(1, extract(epoch from now() - prev.updated_at)));
    blocks_max := elapsed * 1.1 + 600;

    -- Hard Fork points only grow at a fork (lifetime resets), by at most sqrt(lifetime / 1e9) * 2
    -- Hard Fork points: only at a fork, and only as many as the server-counted earnings since the last fork allow
    if new_fp > prev.fork_points and (new_life >= prev.lifetime or new_fp - prev.fork_points > floor(sqrt(greatest(coalesce(prev.v_life, 0), 0) / 1e9) * 2)) then
      new_fp := prev.fork_points;
      p_state := jsonb_set(p_state, '{forkPoints}', to_jsonb(new_fp));
    end if;

    -- what the player has really paid for, judged from coins the server counted
    era_v := greatest(prev.v_era, case when 1500000 + earned_now + bought_all >= 351000000 then 3 when 1500000 + earned_now + bought_all >= 51000000 then 2
                                       when 1500000 + earned_now + bought_all >= 6000000 then 1 else 0 end);
    -- most validators that room could hold (dual rigs from the Data Hall), plus 5 server farms once affordable
    vals := case least(era_v, 3) when 0 then 4 when 1 then 10 when 2 then 48 else 96 end
            + least(200, floor((1500000 + earned_now + bought_all) / 15000000));
    -- validators actually running, as the company reports them (shown publicly on the map and company list), within that room
    vals := least(vals, greatest(1, coalesce((select validators from public.players where id = auth.uid()), 1)));   -- server farms: about one validator per 15M spent
    -- a validator earns about 17,600 coins a block; 40,000 allows every lasting bonus stacked (CEO, boost, staking, real validators)
    -- most a company can earn per block, from the game's own payout rules (best case, every bonus stacked):
    --   its own coins staked at the top rate (0.00085 per coin per block incl. fee mania) on at most its last checked net worth,
    --   plus 25% commission (the server's cap) on validators filled with outside stakers; bonuses at most x2.5, plus Hard Fork points
    max_gain := (elapsed * 1.1 + 20)
              * (greatest(coalesce(prev.net_worth, 0), 1500000) + bought + vals * 32000000 * 0.25) * 0.00085 * 2.5
              * (1 + 0.25 * new_fp);
    d_life := case when new_life >= prev.lifetime then new_life - prev.lifetime else new_life end;   -- a fork resets lifetime
    d_life := least(d_life, max_gain);

    -- counters: count only what real time allows (a Hard Fork resets them, so a drop counts as a fresh start)
    -- at most one outage per 150 blocks, and each validator proposes at most one block in five
    prev_out  := coalesce((prev.state->'stats'->>'outagesSurvived')::numeric, 0);
    prev_prop := coalesce((prev.state->'stats'->>'proposed')::numeric, 0);
    d_out  := least(case when new_out  >= prev_out  then new_out  - prev_out  else new_out  end, elapsed * 1.1 / 150);
    d_prop := least(case when new_prop >= prev_prop then new_prop - prev_prop else new_prop end, elapsed * 1.1 * vals * 0.2);
    v_era_new := least(new_era, era_v);
    -- server-counted lifetime since the last fork (a fork is when the reported lifetime drops)
    v_life_new := case when new_life < prev.lifetime then d_life else coalesce(prev.v_life, 0) + d_life end;
  else
    d_life := 0;   -- first save: nothing before it counts toward rankings or rewards
  end if;

  new_nw := greatest(0, coalesce((p_state->>'coins')::numeric, 0) + coalesce((p_state->>'ownStake')::numeric, 0) - bought);
  -- net worth can't be more than the server can account for: starting coins + server-counted earnings + coins bought with GPLS
  new_nw := least(new_nw, 1500000 + earned_now + d_life + greatest(0, bought_all - bought));

  insert into public.saves (player_id, state, net_worth, lifetime, income_ema, fork_points, updated_at, v_outages, v_proposed, v_era, v_life)
  values (auth.uid(), p_state, new_nw, new_life, new_ema, new_fp, now(), 0, 0, 0, 0)
  on conflict (player_id) do update set
    state = excluded.state, net_worth = excluded.net_worth, lifetime = excluded.lifetime,
    income_ema = excluded.income_ema, fork_points = excluded.fork_points, updated_at = now(),
    v_outages = public.saves.v_outages + d_out,
    v_proposed = public.saves.v_proposed + d_prop,
    -- a room size counts for achievements once the player has paid for it with server-counted coins
    v_era = greatest(public.saves.v_era, v_era_new),
    v_life = v_life_new;

  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),
         earned_total = earned_total + d_life
   where id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.submit_save(jsonb) from public, anon;
grant execute on function public.submit_save(jsonb) to authenticated;

-- what the server can account for a company: starting coins + server-counted earnings + coins bought with GPLS
create or replace function public.accounted_coins(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select 1500000 + coalesce((select earned_total from public.players where id = p_uid), 0)
       + coalesce((select sum(coins_granted) from public.gpls_purchases where player_id = p_uid), 0)
$$;
revoke all on function public.accounted_coins(uuid) from public, anon, authenticated;

create or replace function public.delegate(p_company uuid, p_amount numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare coins numeric; committed numeric;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_company = auth.uid() then raise exception 'cannot stake with yourself'; end if;
  select (state->>'coins')::numeric into coins from public.saves where player_id = auth.uid() for update;
  if p_amount <= 0 or coalesce(coins, 0) < p_amount then return jsonb_build_object('ok', false, 'reason', 'not enough coins'); end if;
  committed := coalesce((select sum(amount) from public.delegations where staker_id = auth.uid()), 0)
             + coalesce((select stake from public.guild_members where player_id = auth.uid()), 0);
  if committed + p_amount > public.accounted_coins(auth.uid()) then
    return jsonb_build_object('ok', false, 'reason', 'more than your company has earned'); end if;
  update public.saves set state = jsonb_set(state, '{coins}', to_jsonb(coins - p_amount)) where player_id = auth.uid();
  insert into public.delegations (staker_id, company_id, amount) values (auth.uid(), p_company, p_amount)
  on conflict (staker_id, company_id) do update set amount = public.delegations.amount + excluded.amount, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.guild_pool(p_delta numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare cur numeric; coins numeric; committed numeric;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select stake into cur from public.guild_members where player_id = auth.uid() for update;
  if cur is null then return jsonb_build_object('ok', false, 'reason', 'not in a guild'); end if;
  if p_delta > 0 then
    select (state->>'coins')::numeric into coins from public.saves where player_id = auth.uid() for update;
    if coalesce(coins, 0) < p_delta then return jsonb_build_object('ok', false, 'reason', 'not enough coins'); end if;
    committed := coalesce((select sum(amount) from public.delegations where staker_id = auth.uid()), 0) + cur;
    if committed + p_delta > public.accounted_coins(auth.uid()) then
      return jsonb_build_object('ok', false, 'reason', 'more than your company has earned'); end if;
    update public.saves set state = jsonb_set(state, '{coins}', to_jsonb(coins - p_delta)) where player_id = auth.uid();
  elsif -p_delta > cur then return jsonb_build_object('ok', false, 'reason', 'not that much pooled');
  end if;
  update public.guild_members set stake = cur + p_delta where player_id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;

-- the validator count a company reports can't be more than its room and server farms hold
create or replace function public.update_company(p_name text, p_city text, p_lat numeric, p_lon numeric, p_validators integer, p_reputation numeric, p_commission numeric, p_online boolean)
 returns void language plpgsql security definer set search_path to 'public' as $function$
declare room_cap int;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;
  select (case least(coalesce(s.v_era, 0), 3) when 0 then 4 when 1 then 10 when 2 then 48 else 96 end)
         + least(200, floor(public.accounted_coins(auth.uid()) / 15000000))::int
    into room_cap from public.saves s where s.player_id = auth.uid();
  update public.players set
    company_name = coalesce(nullif(left(trim(p_name), 28), ''), company_name),
    city = coalesce(city, nullif(trim(p_city), '')),
    lat  = case when city is null then p_lat else lat end,
    lon  = case when city is null then p_lon else lon end,
    validators = greatest(0, least(p_validators, coalesce(room_cap, 4), 2000)), reputation = greatest(0, least(p_reputation, 100)),
    commission = greatest(0, least(p_commission, 0.25)), online = p_online, last_seen = now()
  where id = auth.uid();
end $function$;

-- a founder can edit their guild but not give it to someone else
drop policy if exists "owner edits guild" on public.guilds;
create policy "owner edits guild" on public.guilds for update using (owner_id = auth.uid()) with check (owner_id = auth.uid());
