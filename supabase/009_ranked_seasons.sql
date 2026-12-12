-- 009: ranked seasons with a GPLS entry fee.
-- Free play is unchanged. Ranked seasons are optional, weekly, and global (same dates for everyone).
-- The entry fee is set in coins (32M, one validator's stake) and paid in GPLS at the fixed 1,000 coins per GPLS: 32,000 GPLS.
-- Every entry fee goes into the SeasonPrizePool contract as that season's prize money (no cut).
-- Players are ranked by how much their net worth grows during the season (bought coins already excluded by submit_save),
-- so new and old companies compete fairly.

alter table public.gpls_config
  add column if not exists ranked_pool       text,                                        -- SeasonPrizePool address (lowercase)
  add column if not exists ranked_open       boolean not null default true,
  add column if not exists ranked_fee_coins  numeric not null default 32000000 check (ranked_fee_coins > 0),  -- paid in GPLS at 1,000 coins per GPLS
  add column if not exists ranked_days       int not null default 7 check (ranked_days between 1 and 60),
  add column if not exists ranked_anchor     timestamptz not null default '2026-12-14T00:00:00Z',   -- season 1 starts here (a Monday)
  add column if not exists ranked_shares     jsonb not null default '[30,20,12,9,7,6,5,4,4,3]', -- % for 1st, 2nd, ...
  add column if not exists ranked_claim_days int not null default 30 check (ranked_claim_days between 7 and 365);

create table if not exists public.ranked_entries (
  season       int not null,
  player_id    uuid not null references public.players(id) on delete cascade,
  wallet       text not null,
  tx_hash      text not null unique,
  amount_gpls  numeric not null,
  start_worth  numeric not null default 0,
  end_worth    numeric,                                 -- set when the season is closed
  created_at   timestamptz not null default now(),
  primary key (season, player_id)
);

create table if not exists public.ranked_prizes (
  season       int not null,
  player_id    uuid not null references public.players(id) on delete cascade,
  wallet       text not null,
  rank         int not null,
  amount_units text not null,                           -- exact, 18 decimals
  amount_gpls  numeric not null,
  proof        jsonb not null,
  primary key (season, player_id)
);

alter table public.seasons
  add column if not exists entrants     int not null default 0,
  add column if not exists total_units  text,
  add column if not exists closed_at    timestamptz;

alter table public.ranked_entries enable row level security;
alter table public.ranked_prizes  enable row level security;
-- no policies: only the `ranked` Edge Function (service role) reads and writes these; the public sees ranked_board below.

-- public standings: company name and growth only (no wallets)
create or replace function public.ranked_board(p_season int, p_limit int default 20)
returns table(rank bigint, company_name text, growth numeric, entrants bigint)
language sql stable security definer set search_path = public as $$
  with b as (
    select p.company_name, greatest(0, coalesce(e.end_worth, p.net_worth) - e.start_worth) as growth
    from public.ranked_entries e join public.players p on p.id = e.player_id
    where e.season = p_season
  )
  select rank() over (order by growth desc), company_name, growth, (select count(*) from b)
  from b order by growth desc limit least(greatest(p_limit, 1), 100)
$$;
revoke all on function public.ranked_board(int, int) from public;
grant execute on function public.ranked_board(int, int) to anon, authenticated;
