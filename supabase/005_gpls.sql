-- Validator Tycoon — 005: GPLS token integration.
-- GPLS is created on Liberty Launch (PulseChain). The game never mints or sells GPLS: players buy it on the launchpad / LibertySwap,
-- then spend it in the game by sending it to the treasury. The `gpls` Edge Function checks each payment on-chain before granting items.
-- After launch, fill in gpls_config (token + treasury) and adjust gpls_shop prices in the Supabase dashboard. No redeploy needed.

create table if not exists public.gpls_config (
  id                int primary key default 1 check (id = 1),
  token             text check (token is null or token ~ '^0x[0-9a-f]{40}$'),
  treasury          text check (treasury is null or treasury ~ '^0x[0-9a-f]{40}$'),
  buy_url           text not null default 'https://launchpad.libertyswap.finance/',
  season_prize_gpls numeric not null default 0 check (season_prize_gpls >= 0),
  updated_at        timestamptz not null default now()
);
insert into public.gpls_config (id) values (1) on conflict (id) do nothing;
alter table public.gpls_config enable row level security;
create policy "gpls config readable by all" on public.gpls_config for select using (true);

create table if not exists public.gpls_shop (
  id          text primary key check (id ~ '^[a-z0-9_]{2,32}$'),
  name        text not null,
  description text not null,
  price_gpls  numeric not null check (price_gpls > 0),
  active      boolean not null default true,
  sort        int not null default 0
);
alter table public.gpls_shop enable row level security;
create policy "gpls shop readable by all" on public.gpls_shop for select using (true);
insert into public.gpls_shop (id, name, description, price_gpls, sort) values
  ('founder_pack', 'Founder Pack',      'Chrome racks, obsidian walls and a PulseChain-pink accent, plus a Founder badge.', 1000, 1),
  ('night_shift',  'Night Shift Contract', 'Offline earnings keep running for 16 hours instead of 8.',                         2500, 2),
  ('crew_bunk',    'Crew Bunk',         'One extra technician slot in every era.',                                           2500, 3)
on conflict (id) do nothing;

create table if not exists public.gpls_purchases (
  tx_hash     text primary key check (tx_hash ~ '^0x[0-9a-f]{64}$'),
  player_id   uuid not null references public.players(id) on delete cascade,
  item_id     text not null references public.gpls_shop(id),
  amount_gpls numeric not null,
  block       bigint not null,
  created_at  timestamptz not null default now(),
  unique (player_id, item_id)
);
create index if not exists gpls_purchases_item_idx on public.gpls_purchases(item_id);
alter table public.gpls_purchases enable row level security;
create policy "read own gpls purchases" on public.gpls_purchases for select using (player_id = (select auth.uid()));
-- Inserts only via the gpls Edge Function (service role), after the payment is verified on PulseChain.
