-- 026: More ways to fill the game treasury, a starting fund, and the GenesisCorp settlement.
--
-- New sources (all percentages are in gpls_config so they can be tuned):
--   * Network fee: 1% of every company's server-checked validator earnings. Billed to the company's coins.
--   * Hard Fork share: 10% of a company's coins and stake when it Hard Forks (those coins are wiped by the fork anyway).
--   * Staking-out fee: 1% of coins staked with another company.
--   * Guild exit fee: 1% of coins taken out of a guild pool (withdrawing or leaving).
--   * Shop share: 20% of the coins companies spend in the game's shop (nodes, rooms, upgrades, decor...).
--     The server can't check every purchase, so each save can only report spending up to the coins the company had.
-- Fees that come out of a company's coins are billed like billboard payments: the game takes them on its next sync.

alter table public.gpls_config
  add column if not exists treasury_fee_pct numeric not null default 1,
  add column if not exists treasury_fork_pct numeric not null default 10,
  add column if not exists treasury_stake_fee_pct numeric not null default 1,
  add column if not exists treasury_exit_fee_pct numeric not null default 1,
  add column if not exists treasury_shop_pct numeric not null default 20;
alter table public.players add column if not exists fees_billed numeric not null default 0;

alter table public.treasury_ledger drop constraint if exists treasury_ledger_source_check;
alter table public.treasury_ledger add constraint treasury_ledger_source_check check (source in
  ('billboard','billboard_refund','sec','guild_founding','weekly_prize','seed','adjustment','network_fee','hard_fork','stake_fee','guild_exit_fee','shop'));
-- small, frequent entries are rolled up into one row per company per day
create unique index if not exists treasury_daily on public.treasury_ledger (source, player_id, ref) where source in ('network_fee','shop');

create or replace function public.treasury_daily_add(p_source text, p_player uuid, p_amount numeric) returns void
language sql security definer set search_path = public as $$
  insert into public.treasury_ledger (amount, source, player_id, ref) values (p_amount, p_source, p_player, to_char(now() at time zone 'UTC', 'YYYY-MM-DD'))
  on conflict (source, player_id, ref) where source in ('network_fee','shop') do update set amount = public.treasury_ledger.amount + excluded.amount, at = now()
$$;
revoke all on function public.treasury_daily_add(text, uuid, numeric) from public, anon, authenticated;

-- bill a fee to a company's coins and put it in the treasury
create or replace function public.treasury_fee(p_player uuid, p_amount numeric, p_source text, p_note text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_amount, 0) < 1 then return; end if;
  update public.players set fees_billed = fees_billed + floor(p_amount), net_worth = greatest(0, net_worth - floor(p_amount)) where id = p_player;
  insert into public.treasury_ledger (amount, source, player_id, note) values (floor(p_amount), p_source, p_player, p_note);
end $$;
revoke all on function public.treasury_fee(uuid, numeric, text, text) from public, anon, authenticated;

-- staking-out fee
create or replace function public.delegate(p_company uuid, p_amount numeric) returns jsonb
language plpgsql security definer set search_path to 'public' as $function$
declare coins numeric; committed numeric; fee numeric;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_company = auth.uid() then raise exception 'cannot stake with yourself'; end if;
  fee := floor(greatest(p_amount, 0) * (select treasury_stake_fee_pct from public.gpls_config where id = 1) / 100);
  select (state->>'coins')::numeric into coins from public.saves where player_id = auth.uid() for update;
  if p_amount <= 0 or coalesce(coins, 0) < p_amount + fee then return jsonb_build_object('ok', false, 'reason', 'not enough coins (including the ' || public.coin_txt(fee) || ' staking fee)'); end if;
  committed := coalesce((select sum(amount) from public.delegations where staker_id = auth.uid()), 0)
             + coalesce((select stake from public.guild_members where player_id = auth.uid()), 0);
  if committed + p_amount > public.accounted_coins(auth.uid()) then
    return jsonb_build_object('ok', false, 'reason', 'more than your company has earned'); end if;
  update public.saves set state = jsonb_set(state, '{coins}', to_jsonb(coins - p_amount)) where player_id = auth.uid();
  insert into public.delegations (staker_id, company_id, amount) values (auth.uid(), p_company, p_amount)
  on conflict (staker_id, company_id) do update set amount = public.delegations.amount + excluded.amount, updated_at = now();
  perform public.treasury_fee(auth.uid(), fee, 'stake_fee', (select company_name from public.players where id = p_company));
  return jsonb_build_object('ok', true, 'fee', fee);
end $function$;

-- guild exit fee (withdrawing from the pool)
create or replace function public.guild_pool(p_delta numeric) returns jsonb
language plpgsql security definer set search_path to 'public' as $function$
declare cur numeric; coins numeric; committed numeric; fee numeric := 0;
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
  else fee := floor(-p_delta * (select treasury_exit_fee_pct from public.gpls_config where id = 1) / 100);
  end if;
  update public.guild_members set stake = cur + p_delta where player_id = auth.uid();
  perform public.treasury_fee(auth.uid(), fee, 'guild_exit_fee', (select g.name from public.guilds g join public.guild_members m on m.guild_id = g.id where m.player_id = auth.uid()));
  return jsonb_build_object('ok', true, 'fee', fee);
end $function$;

-- guild exit fee (leaving the guild with coins still pooled)
create or replace function public.treasury_on_guild_leave() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(old.stake, 0) > 0 and exists (select 1 from public.players where id = old.player_id) then
    perform public.treasury_fee(old.player_id, old.stake * (select treasury_exit_fee_pct from public.gpls_config where id = 1) / 100, 'guild_exit_fee', (select name from public.guilds where id = old.guild_id));
  end if;
  return null;
end $$;
drop trigger if exists guild_members_treasury on public.guild_members;
create trigger guild_members_treasury after delete on public.guild_members for each row execute function public.treasury_on_guild_leave();
revoke all on function public.treasury_on_guild_leave() from public, anon, authenticated;

-- saves: network fee, Hard Fork share, shop share; the fees bill is taken from the save like other bills
do $$
declare src text;
begin
  select pg_get_functiondef('public.submit_save(jsonb)'::regprocedure) into src;
  if position('  unpaid      numeric := 0;' in src) = 0 then raise exception 'declare line not found'; end if;
  src := replace(src, '  unpaid      numeric := 0;', '  unpaid      numeric := 0;
  tc          record;
  t_fee       numeric := 0;
  t_spent     numeric := 0;');
  if position('+ greatest(0, coalesce((select ads_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''adsPaid'')::numeric, 0));' in src) = 0 then raise exception 'unpaid line not found'; end if;
  src := replace(src, '+ greatest(0, coalesce((select ads_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''adsPaid'')::numeric, 0));',
    '+ greatest(0, coalesce((select ads_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''adsPaid'')::numeric, 0))
         + greatest(0, coalesce((select fees_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''feesPaid'')::numeric, 0));');
  if position('  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),' in src) = 0 then raise exception 'players update not found'; end if;
  src := replace(src, '  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),', '  select * into tc from public.gpls_config where id = 1;
  if found and prev.player_id is not null then
    -- network fee on server-checked earnings
    if d_life > 0 then
      t_fee := floor(d_life * tc.treasury_fee_pct / 100);
      if t_fee >= 1 then
        update public.players set fees_billed = fees_billed + t_fee where id = auth.uid();
        perform public.treasury_daily_add(''network_fee'', auth.uid(), t_fee);
        new_nw := greatest(0, new_nw - t_fee);
      end if;
    end if;
    -- Hard Fork: a share of the coins the fork wipes out
    if is_fork and coalesce(prev.net_worth, 0) > 0 then
      insert into public.treasury_ledger (amount, source, player_id, note) values (floor(prev.net_worth * tc.treasury_fork_pct / 100), ''hard_fork'', auth.uid(), ''fork '' || new_fp);
    end if;
    -- shop: a share of coins spent in the game, capped at the coins the company had
    t_spent := greatest(0, coalesce((p_state->>''spentTotal'')::numeric, 0) - coalesce((prev.state->>''spentTotal'')::numeric, 0));
    t_spent := least(t_spent, greatest(coalesce(prev.net_worth, 0), 0) + d_life + bought);
    if t_spent * tc.treasury_shop_pct / 100 >= 1 then perform public.treasury_daily_add(''shop'', auth.uid(), floor(t_spent * tc.treasury_shop_pct / 100)); end if;
  end if;
  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now(),');
  execute src;
end $$;

create or replace function public.my_bills() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ads', coalesce(ads_billed, 0), 'credits', coalesce(coin_credits, 0), 'fees', coalesce(fees_billed, 0)) from public.players where id = auth.uid()
$$;

create or replace function public.treasury_info() returns jsonb
language sql stable security definer set search_path = public as $$
  with c as (select * from public.gpls_config where id = 1), b as (select public.treasury_balance() bal)
  select jsonb_build_object(
    'balance', b.bal,
    'next_prize', floor(least(greatest(b.bal, 0) * c.treasury_week_pct / 100, c.treasury_week_max)), 'pct', c.treasury_week_pct, 'max', c.treasury_week_max,
    'rates', jsonb_build_object('network_fee', c.treasury_fee_pct, 'hard_fork', c.treasury_fork_pct, 'stake_fee', c.treasury_stake_fee_pct,
                                'guild_exit_fee', c.treasury_exit_fee_pct, 'shop', c.treasury_shop_pct),
    'in', coalesce((select jsonb_object_agg(source, s) from (select source, sum(amount) s from public.treasury_ledger where source not in ('weekly_prize') group by source) x), '{}'::jsonb),
    'paid_out', coalesce((select -sum(amount) from public.treasury_ledger where source = 'weekly_prize'), 0),
    'recent', coalesce((select jsonb_agg(r) from (select l.at, l.amount, l.source, l.season, l.note, p.company_name company
      from public.treasury_ledger l left join public.players p on p.id = l.player_id order by l.at desc limit 15) r), '[]'::jsonb))
  from b, c
$$;
grant execute on function public.treasury_info() to anon, authenticated;

-- GenesisCorp's settlement was paid before the treasury existed: credit it now
insert into public.treasury_ledger (amount, source, player_id, ref, note, at)
select c.collected, 'sec', c.player_id, c.id::text, array_to_string(c.rules, ', ') || ' (settled before the treasury opened)', coalesce(c.decided_at, now())
from public.sec_cases c where c.collected > 0 and not exists (select 1 from public.treasury_ledger l where l.source = 'sec' and l.ref = c.id::text);

-- starting fund
insert into public.treasury_ledger (amount, source, note)
select 10000000000, 'seed', 'Starting fund for the first weekly coin prizes'
where not exists (select 1 from public.treasury_ledger where source = 'seed');

-- 026b (applied as treasury_no_admin_prizes): the admin/dev wallet's company can't win treasury prizes
do $$
declare src text; old text := '      and exists (select 1 from public.player_wallets x where x.player_id = p.id)';
begin
  select pg_get_functiondef('public.treasury_pay_week(integer)'::regprocedure) into src;
  if position(old in src) = 0 then raise exception 'wallet line not found'; end if;
  src := replace(src, old, old || '
      and not exists (select 1 from public.player_wallets x where x.player_id = p.id and c.admin_wallet is not null and lower(x.address) = lower(c.admin_wallet))');
  execute src;
end $$;

-- 026c (applied as treasury_admin_eligible): reverted 026b at the owner's request; every eligible company can win, including the admin wallet's
