-- 009: ranked seasons with a GPLS entry fee.
-- Free play is unchanged. Ranked seasons are optional, weekly, and global (same dates for everyone).
-- Three leagues, each with its own entry fee and its own prize pot: Bronze 1M coins (1,000 GPLS), Silver 8M (8,000 GPLS),
-- Gold 32M (32,000 GPLS, one validator's stake). Fees are set in coins and paid in GPLS at the fixed 1,000 coins per GPLS.
-- Every entry fee goes into the SeasonPrizePool contract as that league's prize money (no cut).
-- Players are ranked by coins EARNED during the season, counted by the server (players.earned_total, see 012):
-- bought coins, asset sales and edited saves don't count.

alter table public.gpls_config
  add column if not exists ranked_pool       text,                                        -- SeasonPrizePool address (lowercase)
  add column if not exists ranked_open       boolean not null default true,
  add column if not exists ranked_leagues    jsonb not null default '[{"id":"bronze","name":"Bronze","coins":1000000},{"id":"silver","name":"Silver","coins":8000000},{"id":"gold","name":"Gold","coins":32000000}]',
  add column if not exists ranked_days       int not null default 7 check (ranked_days between 1 and 60),
  add column if not exists ranked_anchor     timestamptz not null default '2026-12-14T00:00:00Z',   -- season 1 starts here (a Monday)
  add column if not exists ranked_shares     jsonb not null default '[30,20,12,9,7,6,5,4,4,3]', -- % for 1st, 2nd, ...
  add column if not exists ranked_claim_days int not null default 30 check (ranked_claim_days between 7 and 365);

-- coins earned, counted by the server across Hard Forks (submit_save adds each save's checked earnings)
alter table public.players add column if not exists earned_total numeric not null default 0;

create table if not exists public.ranked_entries (
  season       int not null,
  league       int not null default 2 check (league between 0 and 2),   -- 0 Bronze, 1 Silver, 2 Gold
  player_id    uuid not null references public.players(id) on delete cascade,
  wallet       text not null,
  tx_hash      text not null unique,
  amount_gpls  numeric not null,
  start_earned numeric not null default 0,              -- players.earned_total when entering
  end_earned   numeric,                                 -- set when the season is closed
  created_at   timestamptz not null default now(),
  primary key (season, player_id)
);

-- prizes are paid through the weekly payouts table (011), which also holds the free rewards

alter table public.seasons
  add column if not exists entrants     int not null default 0,
  add column if not exists total_units  text,
  add column if not exists closed_at    timestamptz;

alter table public.ranked_entries enable row level security;
-- no policies: only the `ranked` Edge Function (service role) reads and writes these; the public sees ranked_board below.

-- public standings: company name and growth only (no wallets)
create or replace function public.ranked_board(p_season int, p_league int, p_limit int default 20)
returns table(rank bigint, company_name text, growth numeric, entrants bigint)
language sql stable security definer set search_path = public as $$
  with b as (
    select p.company_name, greatest(0, coalesce(e.end_earned, p.earned_total) - e.start_earned) as growth
    from public.ranked_entries e join public.players p on p.id = e.player_id
    where e.season = p_season and e.league = p_league
  )
  select rank() over (order by growth desc), company_name, growth, (select count(*) from b)
  from b order by growth desc limit least(greatest(p_limit, 1), 100)
$$;
revoke all on function public.ranked_board(int, int, int) from public;
grant execute on function public.ranked_board(int, int, int) to anon, authenticated;
