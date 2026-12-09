-- Validator Tycoon — 006: GplsGame contract (checkout with auto-burn + staking lock), CEOs sold for GPLS.
alter table public.gpls_config
  add column if not exists checkout text check (checkout is null or checkout ~ '^0x[0-9a-f]{40}$'),
  -- staking tiers for in-game power: [GPLS locked, % income boost]. Staking pays no GPLS.
  add column if not exists stake_tiers jsonb not null default '[[1000,5],[10000,10],[50000,15],[250000,20]]';

-- CEOs: every player's first CEO is free; others are bought with GPLS. Ids are ceo_<character key>.
insert into public.gpls_shop (id, name, description, price_gpls, sort) values
  ('ceo_martha', 'Mei — Operations CEO',  'Broken nodes are repaired twice as fast.',                     1500, 10),
  ('ceo_louise', 'Zainab — Community CEO','Attracts 15% more stakers.',                                    1500, 11),
  ('ceo_joe',    'Daniel — Finance CEO',  '+5% block rewards.',                                            1500, 12),
  ('ceo_suzie',  'Priya — Security CEO',  'Half as many hacks, DDoS attacks, break-ins and electrical fires.', 1500, 13),
  ('ceo_bryce',  'Kai — Growth CEO',      'Servers and racks cost 10% less.',                              1500, 14),
  ('ceo_remy',   'Lars — Uptime CEO',     'Grid outages and fiber cuts end 30% sooner.',                   1500, 15)
on conflict (id) do nothing;
