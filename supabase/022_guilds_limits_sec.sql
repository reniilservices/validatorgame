-- 022 (applied): guild rules, validator-based earnings limit, and the SEC.
--
-- GUILDS
--   * Only "qualified" members count: signed in with a wallet (not a guest), 5M server-checked coins earned, 2 days played.
--   * A guild's validators run only with 2+ qualified members.
--   * Each member's pooled coins can run at most as many guild validators as that member's own room can hold
--     (room_cap). Anything above that, and anything pooled by unqualified members, sits idle.
-- EARNINGS
--   * A save can't count more than the company's validators could produce (own room + guild share + coins staked out).
-- SEC (automatic, rule-based; nobody picks who gets investigated or how a case ends)
--   Rules (checked every 30 minutes):
--     R1 Unexplained earnings: never Hard Forked, and server-counted earnings exceed the game's own lifetime by more than
--        2% (and 50M).
--     R2 Shell guild: holds 90%+ of a guild pool of 1B+ while no other member is a qualified player.
--     R3 Impossible speed: 10+ saves in 24 hours refused for running faster than real time or far over the earnings limit.
--   One open case at a time, and no new case within 7 days of the last one closing. R1 is charged once per company;
--   R2 at most once every 30 days.
--   A case offers: SETTLE (lose 10% of assets) or HIRE A LAWYER (5% fee, then court: win = keep everything,
--   lose = lose half of assets). No answer within 48 hours = settled automatically.
--   Assets = net worth + guild pool stake + coins staked with others, measured when the case opens.
--   Court verdicts: 5 minutes after the lawyer is hired, the server reads PulseChain's latest block number N and fixes the
--   verdict block at N+5, which does not exist yet. Verdict = first byte of sha256(case id + that block's hash): under 128
--   wins. Anyone can check it on the explorer.

-- ------------------------------------------------------------------ helpers
alter table public.players add column if not exists sec_billed numeric not null default 0;

create or replace function public.is_qualified(p_uid uuid) returns boolean
language sql stable security definer set search_path = public, auth as $$
  select exists (select 1 from auth.users u where u.id = p_uid and not coalesce(u.is_anonymous, false))
     and coalesce((select earned_total from public.players where id = p_uid), 0) >= 5000000
     and (select count(distinct day) from public.player_days where player_id = p_uid) >= 2
$$;

-- the most validators a company's own room (era + server farms) can hold, as the server counts it
create or replace function public.room_cap(p_uid uuid) returns int
language sql stable security definer set search_path = public as $$
  select ((case least(coalesce((select v_era from public.saves where player_id = p_uid), 0), 3) when 0 then 4 when 1 then 10 when 2 then 48 else 96 end)
         + least(200, floor(public.accounted_coins(p_uid) / 15000000)))::int
$$;

-- a member's guild coins that actually run validators
create or replace function public.guild_member_eff(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select case when public.is_qualified(m.player_id)
                and (select count(*) from public.guild_members o where o.guild_id = m.guild_id and public.is_qualified(o.player_id)) >= 2
              then least(m.stake, public.room_cap(m.player_id) * 32000000.0) else 0 end
  from public.guild_members m where m.player_id = p_uid
$$;
create or replace function public.guild_eff_vals(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$ select coalesce(public.guild_member_eff(p_uid), 0) / 32000000.0 $$;
revoke all on function public.guild_eff_vals(uuid) from public, anon, authenticated;
revoke all on function public.room_cap(uuid) from public, anon, authenticated;

-- what the game shows for every guild and every member (same rules as above)
create or replace view public.guild_member_info with (security_invoker = true) as
  select m.guild_id, m.player_id, m.stake, public.is_qualified(m.player_id) as qualified, public.room_cap(m.player_id) as cap,
         coalesce(public.guild_member_eff(m.player_id), 0) as eff
  from public.guild_members m;
create or replace view public.guild_pools with (security_invoker = true) as
  select g.id, g.name, g.color, g.fee, g.owner_id,
         count(i.player_id) as members,
         coalesce(sum(i.stake), 0::numeric) as pooled,
         floor(coalesce(sum(i.eff), 0::numeric) / 32000000::numeric) as validators,
         count(i.player_id) filter (where i.qualified) as qualified,
         coalesce(sum(i.eff), 0::numeric) as eff_pooled
  from public.guilds g left join public.guild_member_info i on i.guild_id = g.id
  group by g.id;
grant select on public.guild_member_info, public.guild_pools to anon, authenticated;
grant execute on function public.is_qualified(uuid), public.guild_member_eff(uuid), public.room_cap(uuid) to anon, authenticated;

-- ------------------------------------------------------------------ SEC tables
create table if not exists public.sec_flags (
  id bigserial primary key, player_id uuid not null references public.players(id) on delete cascade,
  kind text not null, detail jsonb, at timestamptz not null default now());
create index if not exists sec_flags_player_at on public.sec_flags (player_id, at);
alter table public.sec_flags enable row level security;

create table if not exists public.sec_cases (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  company text, rules text[] not null, evidence jsonb not null,
  assets numeric not null, settle_amt numeric not null, fee_amt numeric not null, loss_amt numeric not null,
  status text not null default 'open' check (status in ('open','settled','in_court','won','lost','defaulted')),
  opened_at timestamptz not null default now(), deadline timestamptz not null default now() + interval '48 hours',
  chosen_at timestamptz, court_at timestamptz, court_block bigint, court_hash text, court_req bigint,
  decided_at timestamptz, collected numeric not null default 0);
create index if not exists sec_cases_player on public.sec_cases (player_id, opened_at desc);
alter table public.sec_cases enable row level security;

create or replace function public.submit_save(p_state jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  prev        public.saves%rowtype;
  elapsed     numeric;
  new_life    numeric := greatest(0, coalesce((p_state->>'lifetime')::numeric, 0));
  new_ema     numeric := coalesce((p_state->>'incomeEMA')::numeric, 0);
  new_fp      int     := greatest(0, coalesce((p_state->>'forkPoints')::int, 0));
  new_era     int     := least(3, greatest(0, coalesce((p_state->>'era')::int, 0)));
  new_out     numeric := greatest(0, coalesce((p_state->'stats'->>'outagesSurvived')::numeric, 0));
  new_prop    numeric := greatest(0, coalesce((p_state->'stats'->>'proposed')::numeric, 0));
  bought      numeric := 0;
  bought_all  numeric := 0;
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
  era_v       int     := 0;
  v_era_new   int     := 0;
  v_life_new  numeric := 0;
  raw_elapsed numeric;
  new_block   numeric := coalesce((p_state->>'block')::numeric, 0);
  prev_block  numeric;
  is_fork     boolean := false;
  is_reset    boolean := false;
  hi_new      numeric := 0;
  d_raw       numeric := 0;
  gvals       numeric := 0;
  dvals       numeric := 0;
  vcap        numeric := 0;
  unpaid      numeric := 0;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;

  select coalesce(sum(p.coins_granted * greatest(0, 1 - extract(epoch from now() - p.created_at) / 86400)), 0),
         coalesce(sum(p.coins_granted), 0)
    into bought, bought_all
    from public.gpls_purchases p where p.player_id = auth.uid();
  spendable := 1500000 + new_life + bought_all;
  era_ok := case when spendable >= 351000000 then 3 when spendable >= 51000000 then 2 when spendable >= 6000000 then 1 else 0 end;
  if new_era > era_ok then
    new_era := era_ok;
    p_state := jsonb_set(p_state, '{era}', to_jsonb(era_ok));
  end if;

  select coalesce(earned_total, 0) into earned_now from public.players where id = auth.uid();
  -- lock the row: two copies of the game saving at once are handled one after the other
  select * into prev from public.saves where player_id = auth.uid() for update;
  if found then
    raw_elapsed := greatest(1, extract(epoch from now() - prev.updated_at));
    elapsed    := least(300, raw_elapsed);
    if new_fp > prev.fork_points and (new_life >= prev.lifetime or new_fp - prev.fork_points > floor(sqrt(greatest(coalesce(prev.v_life, 0), 0) / 1e9) * 2)) then
      new_fp := prev.fork_points;
      p_state := jsonb_set(p_state, '{forkPoints}', to_jsonb(new_fp));
    end if;
    -- a Hard Fork raises fork points; a Reset starts a brand-new company (no fork points, no forks, nearly nothing earned)
    is_fork  := new_fp > prev.fork_points;
    is_reset := not is_fork and new_life < prev.lifetime and new_fp = 0 and coalesce((p_state->>'forks')::int, 0) = 0
                and new_life < 100000000 and new_block < 7200;
    -- an older copy of the company (another tab or device) can't overwrite a newer save
    if new_life < prev.lifetime and not is_fork and not is_reset then
      return jsonb_build_object('ok', false, 'reason', 'stale');
    end if;
    -- the block counter can't run faster than real time (offline catch-up is real time too)
    prev_block := coalesce((prev.state->>'block')::numeric, 0);
    if not is_fork and not is_reset and new_block - prev_block > raw_elapsed * 1.1 + 600 then
      insert into public.sec_flags (player_id, kind, detail) values (auth.uid(), 'too_fast', jsonb_build_object('blocks', new_block - prev_block, 'seconds', round(raw_elapsed)));
      return jsonb_build_object('ok', false, 'reason', 'too fast');
    end if;
    era_v := greatest(prev.v_era, case when 1500000 + earned_now + bought_all >= 351000000 then 3 when 1500000 + earned_now + bought_all >= 51000000 then 2
                                       when 1500000 + earned_now + bought_all >= 6000000 then 1 else 0 end);
    vals := case least(era_v, 3) when 0 then 4 when 1 then 10 when 2 then 48 else 96 end
            + least(200, floor((1500000 + earned_now + bought_all) / 15000000));
    vals := least(vals, greatest(1, coalesce((select validators from public.players where id = auth.uid()), 1)));
    max_gain := (elapsed * 1.1 + 20)
              * (greatest(coalesce(prev.net_worth, 0), 1500000) + bought + vals * 32000000 * 0.25) * 0.00085 * 2.5
              * (1 + 0.25 * new_fp);
    -- and never more than the validators this company can actually run: its own room, its share of a running guild,
    -- and coins staked with others. 27,200 coins per validator per block is the most one can make (fee mania on every
    -- proposal); 2.5 covers every bonus stacked, plus 15% slack and 5M for lucky proposal streaks.
    gvals := public.guild_eff_vals(auth.uid());
    dvals := coalesce((select sum(amount) from public.delegations where staker_id = auth.uid()), 0) / 32000000.0;
    vcap  := (elapsed * 1.1 + 20) * (vals + gvals + dvals + 1) * 27200 * 2.5 * 1.15 * (1 + 0.25 * new_fp) + 5000000 + bought;
    max_gain := least(max_gain, vcap);
    -- earnings count only above the highest lifetime reached since the last Hard Fork, so the same coins never count twice
    hi_new := case when is_fork then new_life else greatest(coalesce(prev.hi_life, prev.lifetime), new_life) end;
    d_life := case when is_fork then new_life else greatest(0, new_life - coalesce(prev.hi_life, prev.lifetime)) end;
    d_raw := d_life;
    d_life := least(d_life, max_gain);
    if d_raw > max_gain * 1.2 and d_raw - max_gain > 1000000 then
      insert into public.sec_flags (player_id, kind, detail) values (auth.uid(), 'over_limit', jsonb_build_object('reported', round(d_raw), 'allowed', round(max_gain)));
    end if;
    prev_out  := coalesce((prev.state->'stats'->>'outagesSurvived')::numeric, 0);
    prev_prop := coalesce((prev.state->'stats'->>'proposed')::numeric, 0);
    d_out  := least(case when new_out  >= prev_out  then new_out  - prev_out  else new_out  end, elapsed * 1.1 / 150);
    d_prop := least(case when new_prop >= prev_prop then new_prop - prev_prop else new_prop end, elapsed * 1.1 * vals * 0.2);
    v_era_new := least(new_era, era_v);
    v_life_new := case when is_fork then d_life else coalesce(prev.v_life, 0) + d_life end;
  else
    d_life := 0; hi_new := new_life;
  end if;

  new_nw := greatest(0, coalesce((p_state->>'coins')::numeric, 0) + coalesce((p_state->>'ownStake')::numeric, 0) - bought);
  new_nw := least(new_nw, 1500000 + earned_now + d_life + greatest(0, bought_all - bought));
  unpaid := greatest(0, coalesce((select sec_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>'secPaid')::numeric, 0));
  new_nw := greatest(0, new_nw - unpaid);

  insert into public.saves (player_id, state, net_worth, lifetime, income_ema, fork_points, updated_at, v_outages, v_proposed, v_era, v_life, hi_life)
  values (auth.uid(), p_state, new_nw, new_life, new_ema, new_fp, now(), 0, 0, 0, 0, new_life)
  on conflict (player_id) do update set
    state = excluded.state, net_worth = excluded.net_worth, lifetime = excluded.lifetime,
    income_ema = excluded.income_ema, fork_points = excluded.fork_points, updated_at = now(),
    v_outages = public.saves.v_outages + d_out,
    v_proposed = public.saves.v_proposed + d_prop,
    v_era = greatest(public.saves.v_era, v_era_new),
    v_life = v_life_new,
    hi_life = hi_new;

  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),
         earned_total = earned_total + d_life
   where id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.submit_save(jsonb) from public, anon;
grant execute on function public.submit_save(jsonb) to authenticated;

-- the room cap now comes from one place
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
    validators = greatest(0, least(p_validators, public.room_cap(auth.uid()), 2000)), reputation = greatest(0, least(p_reputation, 100)),
    commission = greatest(0, least(p_commission, 0.25)), online = p_online, last_seen = now()
  where id = auth.uid();
end $function$;

-- ------------------------------------------------------------------ SEC logic
create or replace function public.sec_assets(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce((select net_worth from public.players where id = p_uid), 0)
       + coalesce((select stake from public.guild_members where player_id = p_uid), 0)
       + coalesce((select sum(amount) from public.delegations where staker_id = p_uid), 0)
$$;

-- take coins for a case: from the company's own coins first, then its guild pool, then coins staked with others
create or replace function public.sec_collect(p_case uuid, p_amount numeric) returns numeric
language plpgsql security definer set search_path = public as $$
declare c public.sec_cases%rowtype; nw numeric; from_nw numeric; rest numeric; t numeric; d record; got numeric := 0;
begin
  select * into c from public.sec_cases where id = p_case for update;
  rest := greatest(0, round(p_amount));
  select coalesce(net_worth, 0) into nw from public.players where id = c.player_id for update;
  from_nw := least(rest, nw); rest := rest - from_nw; got := from_nw;
  if rest > 0 then
    select least(rest, coalesce(stake, 0)) into t from public.guild_members where player_id = c.player_id for update;
    if coalesce(t, 0) > 0 then update public.guild_members set stake = stake - t where player_id = c.player_id; rest := rest - t; got := got + t; end if;
  end if;
  for d in select company_id, amount from public.delegations where staker_id = c.player_id order by amount desc loop
    exit when rest <= 0;
    t := least(rest, d.amount);
    if t >= d.amount then delete from public.delegations where staker_id = c.player_id and company_id = d.company_id;
    else update public.delegations set amount = amount - t, updated_at = now() where staker_id = c.player_id and company_id = d.company_id; end if;
    rest := rest - t; got := got + t;
  end loop;
  -- coins come off the server's books now; the game removes the same coins from the save when it next syncs
  update public.players set sec_billed = sec_billed + from_nw, net_worth = greatest(0, net_worth - from_nw),
         earned_total = greatest(0, earned_total - got) where id = c.player_id;
  update public.sec_cases set collected = collected + got where id = p_case;
  return got;
end $$;

create or replace function public.sec_open_case(p_uid uuid, p_rules text[], p_evidence jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare a numeric := public.sec_assets(p_uid); cid uuid;
begin
  insert into public.sec_cases (player_id, company, rules, evidence, assets, settle_amt, fee_amt, loss_amt)
  values (p_uid, (select company_name from public.players where id = p_uid), p_rules, p_evidence, round(a),
          round(a * 0.10), round(a * 0.05), round(a * 0.50))
  returning id into cid;
  return cid;
end $$;

-- run every 30 minutes: open cases for companies that break a published rule
create or replace function public.sec_scan() returns int
language plpgsql security definer set search_path = public as $$
declare p record; rules text[]; ev jsonb; n int := 0; g record; fl int;
begin
  for p in select pl.id, pl.earned_total, pl.fork_points, s.lifetime from public.players pl join public.saves s on s.player_id = pl.id
           where pl.last_seen > now() - interval '14 days' loop
    if exists (select 1 from public.sec_cases c where c.player_id = p.id
               and (c.status in ('open','in_court') or coalesce(c.decided_at, c.chosen_at, c.opened_at) > now() - interval '7 days')) then continue; end if;
    rules := '{}'; ev := '{}'::jsonb;
    -- R1 unexplained earnings
    if coalesce(p.fork_points, 0) = 0 and p.earned_total > 100000000
       and not exists (select 1 from public.sec_cases c where c.player_id = p.id and 'R1' = any(c.rules))
       and p.earned_total - coalesce(p.lifetime, 0) > greatest(50000000, 0.02 * coalesce(p.lifetime, 0)) then
      rules := rules || 'R1'::text; ev := ev || jsonb_build_object('R1', jsonb_build_object('server_counted', round(p.earned_total), 'game_lifetime', round(p.lifetime),
                                                            'unexplained', round(p.earned_total - p.lifetime)));
    end if;
    -- R2 shell guild
    select m.guild_id, m.stake, (select sum(stake) from public.guild_members x where x.guild_id = m.guild_id) as pool,
           (select count(*) from public.guild_members x where x.guild_id = m.guild_id and x.player_id <> p.id) as others,
           (select count(*) from public.guild_members x where x.guild_id = m.guild_id and x.player_id <> p.id and public.is_qualified(x.player_id)) as q_others
      into g from public.guild_members m where m.player_id = p.id;
    if g.guild_id is not null and g.pool >= 1000000000
       and not exists (select 1 from public.sec_cases c where c.player_id = p.id and 'R2' = any(c.rules) and c.opened_at > now() - interval '30 days') and g.stake >= 0.9 * g.pool and g.others >= 1 and g.q_others = 0 then
      rules := rules || 'R2'::text; ev := ev || jsonb_build_object('R2', jsonb_build_object('your_stake', round(g.stake), 'guild_pool', round(g.pool),
                                                            'other_members', g.others, 'qualified_other_members', 0));
    end if;
    -- R3 impossible speed
    select count(*) into fl from public.sec_flags f where f.player_id = p.id and f.at > now() - interval '24 hours';
    if fl >= 10 then
      rules := rules || 'R3'::text; ev := ev || jsonb_build_object('R3', jsonb_build_object('refused_saves_24h', fl));
    end if;
    if array_length(rules, 1) > 0 then perform public.sec_open_case(p.id, rules, ev); n := n + 1; end if;
  end loop;
  return n;
end $$;

-- the player's choice
create or replace function public.sec_choose(p_case uuid, p_choice text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.sec_cases%rowtype; got numeric;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into c from public.sec_cases where id = p_case and player_id = auth.uid() for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no such case'); end if;
  if c.status <> 'open' then return jsonb_build_object('ok', false, 'reason', 'this case is already ' || c.status); end if;
  if now() > c.deadline then return jsonb_build_object('ok', false, 'reason', 'the deadline has passed'); end if;
  if p_choice = 'settle' then
    got := public.sec_collect(c.id, c.settle_amt);
    update public.sec_cases set status = 'settled', chosen_at = now(), decided_at = now() where id = c.id;
  elsif p_choice = 'lawyer' then
    got := public.sec_collect(c.id, c.fee_amt);
    update public.sec_cases set status = 'in_court', chosen_at = now(), court_at = now() + interval '5 minutes' where id = c.id;
  else return jsonb_build_object('ok', false, 'reason', 'choose settle or lawyer'); end if;
  return jsonb_build_object('ok', true, 'paid', got);
end $$;

-- run every minute: courts and missed deadlines
create or replace function public.sec_court_tick() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare c record; r record; n int := 0; num bigint; h text; win boolean;
begin
  for c in select * from public.sec_cases where status = 'open' and now() > deadline loop
    perform public.sec_collect(c.id, c.settle_amt);
    update public.sec_cases set status = 'defaulted', decided_at = now() where id = c.id; n := n + 1;
  end loop;
  for c in select * from public.sec_cases where status = 'in_court' and now() >= court_at loop
    if c.court_req is not null then
      select status_code, content into r from net._http_response where id = c.court_req;
      if not found then continue; end if;
      if c.court_block is null then
        begin num := ('x' || lpad(substr((r.content::jsonb)->>'result', 3), 16, '0'))::bit(64)::bigint; exception when others then num := null; end;
        update public.sec_cases set court_req = null, court_block = case when num is not null then num + 5 else null end where id = c.id;
      else
        begin h := ((r.content::jsonb)->'result')->>'hash'; exception when others then h := null; end;
        update public.sec_cases set court_req = null, court_hash = h where id = c.id;
        if h is not null then
          win := get_byte(sha256(convert_to(c.id::text || h, 'UTF8')), 0) < 128;
          if not win then perform public.sec_collect(c.id, c.loss_amt); end if;
          update public.sec_cases set status = case when win then 'won' else 'lost' end, decided_at = now() where id = c.id; n := n + 1;
        end if;
      end if;
    else
      if c.court_block is null then
        update public.sec_cases set court_req = net.http_post(url := 'https://rpc.pulsechain.com', headers := '{"content-type":"application/json"}'::jsonb,
          body := '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}'::jsonb) where id = c.id;
      elsif c.court_hash is null then
        update public.sec_cases set court_req = net.http_post(url := 'https://rpc.pulsechain.com', headers := '{"content-type":"application/json"}'::jsonb,
          body := jsonb_build_object('jsonrpc', '2.0', 'id', 1, 'method', 'eth_getBlockByNumber', 'params', jsonb_build_array('0x' || to_hex(c.court_block), false))) where id = c.id;
      end if;
    end if;
  end loop;
  return n;
end $$;

-- what the game shows: my latest case, and the public docket
create or replace function public.sec_my() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('billed', coalesce((select sec_billed from public.players where id = auth.uid()), 0),
    'cases', coalesce((select jsonb_agg(to_jsonb(c) - 'court_req' order by c.opened_at desc) from
      (select * from public.sec_cases where player_id = auth.uid() order by opened_at desc limit 5) c), '[]'::jsonb))
$$;
create or replace function public.sec_docket() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('company', company, 'rules', rules, 'status', status, 'opened_at', opened_at,
    'decided_at', decided_at, 'collected', round(collected), 'court_block', court_block, 'court_hash', court_hash, 'id', id) order by opened_at desc), '[]'::jsonb)
  from (select * from public.sec_cases order by opened_at desc limit 30) c
$$;
revoke all on function public.sec_assets(uuid), public.sec_collect(uuid, numeric), public.sec_open_case(uuid, text[], jsonb),
  public.sec_scan(), public.sec_court_tick() from public, anon, authenticated;
revoke all on function public.sec_choose(uuid, text), public.sec_my() from public, anon;
grant execute on function public.sec_choose(uuid, text), public.sec_my() to authenticated;
grant execute on function public.sec_docket() to anon, authenticated;

select cron.schedule('sec-scan', '*/30 * * * *', 'select public.sec_scan()');
select cron.schedule('sec-court', '* * * * *', 'select public.sec_court_tick()');
