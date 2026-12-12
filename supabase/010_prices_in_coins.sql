-- 010: prices are set in in-game coins, never from GPLS's market price.
-- The ratio is fixed: 1 GPLS = 1,000 coins. Each item's GPLS price is worked out from its coin price,
-- so a 1M-coin item always costs 1,000 GPLS whether GPLS goes up or down on the market.

-- lock the ratio
update public.gpls_config set coins_per_gpls = 1000;
alter table public.gpls_config alter column coins_per_gpls set default 1000;
alter table public.gpls_config drop constraint if exists gpls_ratio_fixed;
alter table public.gpls_config add constraint gpls_ratio_fixed check (coins_per_gpls = 1000);

-- the coin price is what you set; price_gpls follows it automatically
alter table public.gpls_shop add column if not exists price_coins numeric;
update public.gpls_shop set price_coins = price_gpls * 1000 where price_coins is null;
alter table public.gpls_shop alter column price_coins set not null;
alter table public.gpls_shop drop constraint if exists gpls_shop_price_coins_check;
alter table public.gpls_shop add constraint gpls_shop_price_coins_check check (price_coins > 0);

create or replace function public.gpls_shop_price_from_coins() returns trigger
language plpgsql set search_path = public as $$
begin
  new.price_gpls := trim_scale(new.price_coins / 1000.0);
  return new;
end $$;
drop trigger if exists gpls_shop_price_from_coins on public.gpls_shop;
create trigger gpls_shop_price_from_coins before insert or update on public.gpls_shop
  for each row execute function public.gpls_shop_price_from_coins();
update public.gpls_shop set price_coins = price_coins;   -- run the trigger once for every row

-- Prices today (coins -> GPLS): Founder Pack 1M -> 1,000 · Night Shift 2.5M -> 2,500 · Crew Bunk 2.5M -> 2,500
-- CEOs 1.5M -> 1,500 each · Overclock 24h 800k -> 800 · coin packs from 1,000 coins (1 GPLS) · ranked entry 32M -> 32,000
-- To change a price later, edit price_coins only.
