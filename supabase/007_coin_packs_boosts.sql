-- Validator Tycoon — 007: shop switch, buying coins with any amount of GPLS at a set rate, income boosts.
-- Bought coins never count for rankings. The shop is open by default (it still needs the token and treasury set).
alter table public.gpls_config
  add column if not exists shop_open      boolean not null default true,    -- switch off to pause all GPLS sales
  add column if not exists coins_per_gpls numeric not null default 1000 check (coins_per_gpls > 0);   -- 1000: 5,000 GPLS buys 5M coins
alter table public.gpls_shop
  add column if not exists kind  text    not null default 'item' check (kind in ('item','coins','boost')),
  add column if not exists grant_amount numeric not null default 0 check (grant_amount >= 0);   -- hours of +50% income for 'boost'
alter table public.gpls_purchases
  add column if not exists coins_granted numeric not null default 0;   -- coins paid at the rate in force at purchase time

-- consumables can be bought again and again; one-time items are checked by the gpls Edge Function
alter table public.gpls_purchases drop constraint if exists gpls_purchases_player_id_item_id_key;
create index if not exists gpls_purchases_player_item_idx on public.gpls_purchases(player_id, item_id);

insert into public.gpls_shop (id, name, description, price_gpls, sort, kind, grant_amount) values
  ('coins',    'Buy coins',          'Swap any amount of GPLS for in-game coins at the current rate. Bought coins never count toward season rankings or prizes.', 1, 20, 'coins', 0),
  ('boost_24h','Overclock 24h',      '+50% block income for 24 hours of real time. Stacks by adding time.',          800, 30, 'boost', 24)
on conflict (id) do nothing;

-- Ranking net worth excludes coins bought with GPLS (verified purchases only).
create or replace function public.submit_save(p_state jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  prev        public.saves%rowtype;
  elapsed     numeric;
  new_life    numeric := coalesce((p_state->>'lifetime')::numeric, 0);
  new_ema     numeric := coalesce((p_state->>'incomeEMA')::numeric, 0);
  bought      numeric := 0;
  new_nw      numeric;
  new_fp      int     := coalesce((p_state->>'forkPoints')::int, 0);
  max_gain    numeric;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;

  -- bought coins are left out of rankings, fading to zero 24 hours after each purchase (same as the game)
  select coalesce(sum(p.coins_granted * greatest(0, 1 - extract(epoch from now() - p.created_at) / 86400)), 0) into bought
    from public.gpls_purchases p where p.player_id = auth.uid() and p.created_at > now() - interval '24 hours';
  new_nw := greatest(0, coalesce((p_state->>'coins')::numeric, 0) + coalesce((p_state->>'ownStake')::numeric, 0) - bought);

  select * into prev from public.saves where player_id = auth.uid();
  if found then
    elapsed  := greatest(1, extract(epoch from now() - prev.updated_at));
    -- 4x game speed, income boost, generous headroom
    max_gain := greatest(prev.income_ema, 50000) * 3 * elapsed * 4 * 2 + 5e6;
    if new_life - prev.lifetime > max_gain then
      return jsonb_build_object('ok', false, 'reason', 'progress too fast', 'state', prev.state);
    end if;
  end if;

  insert into public.saves (player_id, state, net_worth, lifetime, income_ema, fork_points, updated_at)
  values (auth.uid(), p_state, new_nw, new_life, new_ema, new_fp, now())
  on conflict (player_id) do update set
    state = excluded.state, net_worth = excluded.net_worth, lifetime = excluded.lifetime,
    income_ema = excluded.income_ema, fork_points = excluded.fork_points, updated_at = now();

  update public.players set net_worth = new_nw, fork_points = new_fp, last_seen = now() where id = auth.uid();
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.submit_save(jsonb) from public, anon;
grant execute on function public.submit_save(jsonb) to authenticated;
