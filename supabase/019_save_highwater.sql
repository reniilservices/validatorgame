-- 019 (applied): save fixes found while checking MTD2026.
--  1. Earnings count only above the highest lifetime reached since the last Hard Fork (saves.hi_life). A lifetime that
--     drops without a real Hard Fork (another tab or device with an older copy) is refused as 'stale'; a Reset is allowed
--     but earns nothing until it passes the old high mark. One player's saves are handled one at a time (row lock).
--  2. The block counter can't run faster than real time ('too fast').
alter table public.saves add column if not exists hi_life numeric;
update public.saves set hi_life = lifetime where hi_life is null;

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
    -- earnings count only above the highest lifetime reached since the last Hard Fork, so the same coins never count twice
    hi_new := case when is_fork then new_life else greatest(coalesce(prev.hi_life, prev.lifetime), new_life) end;
    d_life := case when is_fork then new_life else greatest(0, new_life - coalesce(prev.hi_life, prev.lifetime)) end;
    d_life := least(d_life, max_gain);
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
