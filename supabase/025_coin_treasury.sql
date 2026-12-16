-- 025: In-game coin treasury. Separate from the on-chain GPLS treasury contract (which this never touches).
--
-- * A public ledger of in-game coins. Anyone can see the balance and every entry.
-- * Filled by coins players spend on the server's side of the game:
--     billboard rentals (100%), SEC settlements, lawyer fees and court losses (100%), guild founding fees (5M each).
-- * Pays the weekly coin prize: every Monday 00:30 UTC, after the week closes, 25% of the treasury
--   (at most 20B coins) goes to the 10 companies that grew most that week, split 30/20/12/9/7/6/5/4/4/3.
--   Same rules as the free GPLS prize: wallet sign-in, account at least 7 days old, played on 3 days that week,
--   growth = server-checked coins earned that week (with the referral boost).
-- * Prize coins land in the winner's game as coins. They don't count as "earned" for leaderboards, so winning
--   doesn't snowball into next week's ranking.

alter table public.gpls_config
  add column if not exists treasury_week_pct numeric not null default 25,
  add column if not exists treasury_week_max numeric not null default 20000000000;
alter table public.players add column if not exists coin_credits numeric not null default 0;

create table if not exists public.treasury_ledger (
  id bigserial primary key,
  at timestamptz not null default now(),
  amount numeric not null,
  source text not null check (source in ('billboard','billboard_refund','sec','guild_founding','weekly_prize','seed','adjustment')),
  player_id uuid references public.players(id) on delete set null,
  season int,
  ref text,
  note text
);
create unique index if not exists treasury_prize_once on public.treasury_ledger (season, player_id) where source = 'weekly_prize';
create index if not exists treasury_ledger_at on public.treasury_ledger (at desc);
alter table public.treasury_ledger enable row level security;
drop policy if exists treasury_read on public.treasury_ledger;
create policy treasury_read on public.treasury_ledger for select to anon, authenticated using (true);
grant select on public.treasury_ledger to anon, authenticated;

create or replace function public.treasury_balance() returns numeric
language sql stable security definer set search_path = public as $$ select coalesce(sum(amount), 0) from public.treasury_ledger $$;

-- inflows -------------------------------------------------------------------------------------------------
create or replace function public.treasury_on_ad() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.treasury_ledger (amount, source, player_id, ref, note) values (new.price, 'billboard', new.player_id, new.id::text, new.title);
  elsif new.status = 'rejected' and old.status in ('pending','queued') then
    insert into public.treasury_ledger (amount, source, player_id, ref, note) values (-new.price, 'billboard_refund', new.player_id, new.id::text, new.title);
  end if;
  return null;
end $$;
drop trigger if exists ads_treasury on public.ads;
create trigger ads_treasury after insert or update of status on public.ads for each row execute function public.treasury_on_ad();

create or replace function public.treasury_on_sec() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.collected > old.collected then
    insert into public.treasury_ledger (amount, source, player_id, ref, note) values (new.collected - old.collected, 'sec', new.player_id, new.id::text, array_to_string(new.rules, ', '));
  end if;
  return null;
end $$;
drop trigger if exists sec_treasury on public.sec_cases;
create trigger sec_treasury after update of collected on public.sec_cases for each row execute function public.treasury_on_sec();

create or replace function public.treasury_on_guild() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.treasury_ledger (amount, source, player_id, ref, note) values (5000000, 'guild_founding', new.owner_id, new.id::text, new.name);
  return null;
end $$;
drop trigger if exists guilds_treasury on public.guilds;
create trigger guilds_treasury after insert on public.guilds for each row execute function public.treasury_on_guild();
revoke all on function public.treasury_on_ad(), public.treasury_on_sec(), public.treasury_on_guild() from public, anon, authenticated;

-- weekly coin prize ---------------------------------------------------------------------------------------
create or replace function public.treasury_pay_week(p_season int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; ws timestamptz; we timestamptz; bal numeric; pot numeric; n int; tot numeric; w record; i int := 0; amt numeric; paid numeric := 0; lines text := '';
begin
  if exists (select 1 from public.treasury_ledger where source = 'weekly_prize' and season = p_season) then return jsonb_build_object('ok', false, 'reason', 'already paid'); end if;
  select * into c from public.gpls_config where id = 1;
  ws := c.ranked_anchor + make_interval(days => (p_season - 1) * c.ranked_days); we := ws + make_interval(days => c.ranked_days);
  if p_season < 1 or now() < we then return jsonb_build_object('ok', false, 'reason', 'week not over'); end if;
  bal := public.treasury_balance();
  pot := floor(least(bal * c.treasury_week_pct / 100, c.treasury_week_max));
  if pot < 1000000 then return jsonb_build_object('ok', false, 'reason', 'treasury too small', 'balance', bal); end if;
  create temp table if not exists tw (rk int, player_id uuid, company text, growth numeric) on commit drop;
  delete from tw;
  insert into tw select row_number() over (order by g desc), id, company_name, g from (
    select p.id, p.company_name, greatest(0, p.earned_total - s.earned) * public.ref_boost(p.id) g
    from public.week_snapshots s join public.players p on p.id = s.player_id
    where s.season = p_season
      and exists (select 1 from public.player_wallets x where x.player_id = p.id)
      and we - p.created_at >= make_interval(days => coalesce(c.min_account_days, 7))
      and (select count(distinct d.day) from public.player_days d where d.player_id = p.id and d.day >= ws::date and d.day < we::date) >= coalesce(c.min_active_days, 3)
  ) q where g > 0 order by g desc limit coalesce(jsonb_array_length(c.free_shares), 10);
  select count(*) into n from tw;
  if n = 0 then return jsonb_build_object('ok', false, 'reason', 'no eligible companies', 'pot', pot); end if;
  select sum((c.free_shares->>(k - 1))::numeric) into tot from generate_series(1, n) k;
  for w in select * from tw order by rk loop
    amt := floor(pot * (c.free_shares->>(w.rk - 1))::numeric / tot);
    update public.players set coin_credits = coin_credits + amt where id = w.player_id;
    insert into public.treasury_ledger (amount, source, player_id, season, note) values (-amt, 'weekly_prize', w.player_id, p_season, '#' || w.rk);
    insert into public.messages (kind, title, body, player_id) values ('season', 'You won ' || public.coin_txt(amt) || ' coins! 🏆',
      'Your company finished #' || w.rk || ' in week ' || p_season || ' (grew ' || public.coin_txt(w.growth) || '). The prize comes from the game treasury and is added to your coins next time you play.', w.player_id);
    if w.rk <= 3 then lines := lines || E'\n' || case w.rk when 1 then '🥇' when 2 then '🥈' else '🥉' end || ' ' || coalesce(w.company, '?') || ': ' || public.coin_txt(amt); end if;
    paid := paid + amt;
  end loop;
  insert into public.messages (kind, title, body) values ('season', 'Week ' || p_season || ' coin prizes paid 🏆',
    public.coin_txt(paid) || ' coins from the game treasury went to the week''s top ' || n || ' growers.' || lines
    || E'\nThe treasury is filled by billboard rentals, SEC fines and guild fees. See it in the Company tab.');
  return jsonb_build_object('ok', true, 'season', p_season, 'pot', pot, 'paid', paid, 'winners', n);
end $$;
revoke all on function public.treasury_pay_week(int) from public, anon, authenticated;

select cron.schedule('treasury-week', '30 0 * * 1',
  $$select public.treasury_pay_week((floor(extract(epoch from now() - (select ranked_anchor from public.gpls_config where id = 1)) / ((select ranked_days from public.gpls_config where id = 1) * 86400)))::int)$$);

-- public view of the treasury ------------------------------------------------------------------------------
create or replace function public.treasury_info() returns jsonb
language sql stable security definer set search_path = public as $$
  with c as (select treasury_week_pct pct, treasury_week_max mx from public.gpls_config where id = 1), b as (select public.treasury_balance() bal)
  select jsonb_build_object(
    'balance', b.bal,
    'next_prize', floor(least(greatest(b.bal, 0) * c.pct / 100, c.mx)), 'pct', c.pct, 'max', c.mx,
    'in', coalesce((select jsonb_object_agg(source, s) from (select source, sum(amount) s from public.treasury_ledger where source not in ('weekly_prize') group by source) x), '{}'::jsonb),
    'paid_out', coalesce((select -sum(amount) from public.treasury_ledger where source = 'weekly_prize'), 0),
    'recent', coalesce((select jsonb_agg(r) from (select l.at, l.amount, l.source, l.season, l.note, p.company_name company
      from public.treasury_ledger l left join public.players p on p.id = l.player_id order by l.at desc limit 15) r), '[]'::jsonb))
  from b, c
$$;
grant execute on function public.treasury_info() to anon, authenticated;

-- prize coins reach the game like billboard refunds; they also count toward the save's net-worth limit and room size
create or replace function public.my_bills() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ads', coalesce(ads_billed, 0), 'credits', coalesce(coin_credits, 0)) from public.players where id = auth.uid()
$$;
create or replace function public.accounted_coins(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select 1500000 + coalesce((select earned_total + coin_credits from public.players where id = p_uid), 0)
       + coalesce((select sum(coins_granted) from public.gpls_purchases where player_id = p_uid), 0)
$$;
do $$
declare src text; old text := 'new_nw := least(new_nw, 1500000 + earned_now + d_life + greatest(0, bought_all - bought));';
begin
  select pg_get_functiondef('public.submit_save(jsonb)'::regprocedure) into src;
  if position(old in src) = 0 then raise exception 'submit_save changed: net worth cap line not found'; end if;
  src := replace(src, old, 'new_nw := least(new_nw, 1500000 + earned_now + d_life + greatest(0, bought_all - bought) + coalesce((select coin_credits from public.players where id = auth.uid()), 0));');
  execute src;
end $$;
