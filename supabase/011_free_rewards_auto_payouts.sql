-- 011: free ways to earn GPLS + automatic weekly payouts.
-- Who qualifies for free rewards: a wallet, plus EITHER GPLS staked (min_stake_coins) OR an account at least
-- min_account_days old with min_active_days of play that week. Achievements for non-stakers also need a PulseChain
-- wallet with at least min_wallet_txs transactions. Progress is judged from server-checked numbers only (012).
-- Money: GplsGame sends 20% of every GPLS purchase to the rewards pool (SeasonPrizePool), next to ranked entry fees.
-- Every Monday the `ranked` Edge Function (run by pg_cron) works out each wallet's rewards for the week that ended:
--   ranked prizes (entry fees) + free weekly prizes + achievements + real-validator rewards,
-- combines them into one amount per wallet, builds a Merkle tree and publishes it to the pool with the publisher key.
-- Claims open after the pool's veto window (24 h), during which the owner can cancel a wrong result.
-- All reward sizes are set in coins and paid at the fixed 1 GPLS = 1,000 coins.

alter table public.gpls_config
  add column if not exists publisher              text,                                   -- publisher address (public; the key is a server secret)
  add column if not exists free_prize_coins       numeric not null default 10000000,      -- free weekly prize pot: 10M coins = 10,000 GPLS
  add column if not exists free_shares            jsonb   not null default '[30,20,12,9,7,6,5,4,4,3]',
  add column if not exists validator_reward_coins numeric not null default 100000,        -- per healthy real validator per week: 100 GPLS
  add column if not exists validator_reward_max   int     not null default 10,            -- validators paid per player per week
  add column if not exists achievements           jsonb   not null default '{
      "rack_room":   {"name":"Open the Server Rack Room", "coins":50000},
      "data_hall":   {"name":"Build the Data Hall",       "coins":250000},
      "campus":      {"name":"Build the Campus",          "coins":1000000},
      "outages_100": {"name":"Survive 100 outages",       "coins":100000},
      "blocks_500":  {"name":"Propose 500 blocks",        "coins":100000},
      "streak_7":    {"name":"Play 7 days in a row",      "coins":100000},
      "real_node":   {"name":"Link a real PulseChain validator", "coins":250000}
    }',
  add column if not exists free_spend_pct         int     not null default 20 check (free_spend_pct between 0 and 100),  -- max share of the pool's free money paid per week
  add column if not exists min_account_days       int     not null default 7,             -- anti-bot: account age for free rewards
  add column if not exists min_active_days        int     not null default 3,             -- anti-bot: days played in the week
  add column if not exists min_stake_coins        numeric not null default 100000,        -- stakers of at least this (100 GPLS) qualify without the two checks above
  add column if not exists min_wallet_txs         int     not null default 5;             -- anti-bot: non-stakers need this many PulseChain transactions for achievements

-- days each player saved a game (UTC), for streaks and "days played" checks
create table if not exists public.player_days (
  player_id uuid not null references public.players(id) on delete cascade,
  day       date not null,
  primary key (player_id, day)
);
create or replace function public.log_player_day() returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.player_days(player_id, day) values (new.player_id, (now() at time zone 'utc')::date) on conflict do nothing;
  return new;
end $$;
drop trigger if exists saves_log_day on public.saves;
create trigger saves_log_day after insert or update on public.saves for each row execute function public.log_player_day();

-- server-counted earnings at the start of each week, for the free weekly leaderboard
create table if not exists public.week_snapshots (
  season    int not null,
  player_id uuid not null references public.players(id) on delete cascade,
  earned    numeric not null,
  primary key (season, player_id)
);

-- each achievement pays once per player and once per wallet
create table if not exists public.achievements_paid (
  player_id   uuid not null references public.players(id) on delete cascade,
  ach_id      text not null,
  wallet      text not null,
  season      int not null,
  amount_gpls numeric not null,
  created_at  timestamptz not null default now(),
  primary key (player_id, ach_id),
  unique (wallet, ach_id)
);

-- one payout per wallet per week (all reward kinds added together)
create table if not exists public.payouts (
  season       int not null,
  wallet       text not null,
  player_id    uuid not null references public.players(id) on delete cascade,
  amount_units text not null,          -- exact, 18 decimals
  amount_gpls  numeric not null,
  parts        jsonb not null,         -- {ranked:{rank,gpls}, free:{rank,gpls}, achievements:[{id,name,gpls}], validators:{count,gpls}}
  proof        jsonb not null,
  primary key (season, wallet)
);
create index if not exists payouts_player_idx on public.payouts(player_id);

alter table public.seasons
  add column if not exists free_gpls   numeric,
  add column if not exists publish_tx  text,
  add column if not exists claim_from  timestamptz,
  add column if not exists publish_error text;

alter table public.player_days       enable row level security;
alter table public.week_snapshots    enable row level security;
alter table public.achievements_paid enable row level security;
alter table public.payouts           enable row level security;
-- no policies: only the `ranked` Edge Function (service role) reads and writes these.

-- public free weekly standings: company name and growth only
create or replace function public.free_board(p_season int, p_limit int default 20)
returns table(rank bigint, company_name text, growth numeric)
language sql stable security definer set search_path = public as $$
  select rank() over (order by p.earned_total - w.earned desc), p.company_name, greatest(0, p.earned_total - w.earned)
  from public.week_snapshots w join public.players p on p.id = w.player_id
  where w.season = p_season
  order by p.earned_total - w.earned desc limit least(greatest(p_limit, 1), 100)
$$;
revoke all on function public.free_board(int, int) from public;
grant execute on function public.free_board(int, int) to anon, authenticated;

-- Weekly schedule (run once, after deploying the function; needs the pg_cron and pg_net extensions):
--   select vault.create_secret('<the RANKED_ADMIN_KEY value>', 'ranked_admin_key');
--   select cron.schedule('weekly-payouts', '10 0 * * 1', $job$
--     select net.http_post(
--       url := 'https://<project-ref>.supabase.co/functions/v1/ranked',
--       headers := jsonb_build_object('content-type', 'application/json',
--                    'x-admin-key', (select decrypted_secret from vault.decrypted_secrets where name = 'ranked_admin_key')),
--       body := '{"action":"close_due"}'::jsonb, timeout_milliseconds := 120000);
--   $job$);
-- It runs every Monday 00:10 UTC, catches up any week it missed, and retries a failed publish.
