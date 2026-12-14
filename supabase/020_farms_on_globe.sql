-- 020 (applied): every company's server farms are shown on everyone's globe.
-- players.farms (city + tier, max 5) is kept in step with each save by a trigger; world_companies now includes it.
alter table public.players add column if not exists farms jsonb not null default '[]'::jsonb;

create or replace function public.sync_player_farms() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.players set farms = coalesce((
    select jsonb_agg(jsonb_build_object('city', left(f->>'city', 40), 'tier', least(2, greatest(0, coalesce((f->>'tier')::int, 0)))))
    from (select f from jsonb_array_elements(case when jsonb_typeof(new.state->'farms') = 'array' then new.state->'farms' else '[]'::jsonb end) f
          where jsonb_typeof(f) = 'object' and coalesce(f->>'city', '') <> '' limit 5) x), '[]'::jsonb)
  where id = new.player_id;
  return new;
end $$;
revoke all on function public.sync_player_farms() from public, anon, authenticated;
drop trigger if exists saves_sync_farms on public.saves;
create trigger saves_sync_farms after insert or update of state on public.saves for each row execute function public.sync_player_farms();
update public.saves set state = state;

create or replace view public.world_companies with (security_invoker = true) as
 SELECT p.id, p.company_name, p.city, p.lat, p.lon, p.validators, p.reputation, p.commission, p.online,
    p.slashed_at > (now() - '00:05:00'::interval) AS recently_slashed,
    m.guild_id, p.net_worth, p.farms
   FROM players p
     LEFT JOIN guild_members m ON m.player_id = p.id
  WHERE p.last_seen > (now() - '7 days'::interval) AND COALESCE(p.net_worth, 0::numeric) > 0::numeric;
