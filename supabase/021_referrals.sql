-- 021 (applied): referrals, and wallet players are always registered for weekly rewards.
--
-- Every wallet player has an invite code (players.ref_code). A new player who opens the game from an invite link is
-- linked to the inviter (players.referred_by) and, if the inviter is in a guild and they are not, joins that guild.
-- A referral QUALIFIES once the new player has signed in with a wallet, earned 5M server-checked coins and played on
-- 2 different days. Each qualified referral adds +5% to the inviter's weekly free-leaderboard score (max +50%), and
-- 3 / 10 qualified referrals are achievements paid in GPLS.

-- ---------------------------------------------------------------- wallets: register every wallet player on save
-- (weekly rewards only look at player_wallets, which used to be filled only when a player opened the Mainnet panel)
create or replace function public.sync_player_wallet() returns trigger
language plpgsql security definer set search_path = public, auth as $$
declare a text;
begin
  if exists (select 1 from public.player_wallets where player_id = new.player_id) then return new; end if;
  select lower(i.identity_data->'custom_claims'->>'address') into a
    from auth.identities i where i.user_id = new.player_id and i.provider = 'web3' limit 1;
  if a ~ '^0x[0-9a-f]{40}$' then
    insert into public.player_wallets (player_id, address) values (new.player_id, a) on conflict do nothing;
  end if;
  return new;
end $$;
revoke all on function public.sync_player_wallet() from public, anon, authenticated;
drop trigger if exists saves_sync_wallet on public.saves;
create trigger saves_sync_wallet after insert or update on public.saves for each row execute function public.sync_player_wallet();
insert into public.player_wallets (player_id, address)
  select i.user_id, lower(i.identity_data->'custom_claims'->>'address') from auth.identities i
  where i.provider = 'web3' and lower(i.identity_data->'custom_claims'->>'address') ~ '^0x[0-9a-f]{40}$'
    and exists (select 1 from public.players p where p.id = i.user_id)
on conflict do nothing;

-- ---------------------------------------------------------------- referral columns
alter table public.players add column if not exists ref_code text;
alter table public.players add column if not exists referred_by uuid references public.players(id) on delete set null;
alter table public.players add column if not exists referred_at timestamptz;
create unique index if not exists players_ref_code_key on public.players (ref_code);
create index if not exists players_referred_by_idx on public.players (referred_by);

-- how many qualified referrals a player has (wallet sign-in, 5M server-checked coins, 2 days played)
create or replace function public.ref_qualified(p_uid uuid) returns int
language sql stable security definer set search_path = public, auth as $$
  select count(*)::int from public.players r
  where r.referred_by = p_uid and r.earned_total >= 5000000
    and exists (select 1 from auth.users u where u.id = r.id and not coalesce(u.is_anonymous, false))
    and (select count(distinct d.day) from public.player_days d where d.player_id = r.id) >= 2
$$;
revoke all on function public.ref_qualified(uuid) from public, anon, authenticated;
-- weekly-score multiplier from referrals: +5% each, max +50%
create or replace function public.ref_boost(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$ select 1 + least(10, public.ref_qualified(p_uid)) * 0.05 $$;
revoke all on function public.ref_boost(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- my invite code and stats
create or replace function public.my_referral() returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare code text; tries int := 0; total int; qual int;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if exists (select 1 from auth.users where id = auth.uid() and coalesce(is_anonymous, false)) then
    return jsonb_build_object('ok', false, 'reason', 'Sign in with a wallet to get your invite link.'); end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;
  select ref_code into code from public.players where id = auth.uid();
  while code is null and tries < 5 loop
    begin
      update public.players set ref_code = upper(substr(md5(id::text || clock_timestamp()::text), 1, 7)) where id = auth.uid() returning ref_code into code;
    exception when unique_violation then code := null; end;
    tries := tries + 1;
  end loop;
  select count(*) into total from public.players where referred_by = auth.uid();
  qual := public.ref_qualified(auth.uid());
  return jsonb_build_object('ok', true, 'code', code, 'joined', total, 'qualified', qual, 'boost', least(10, qual) * 0.05,
    'friends', coalesce((select jsonb_agg(jsonb_build_object('name', coalesce(r.company_name, 'New company'), 'earned', round(r.earned_total),
        'qualified', r.earned_total >= 5000000 and exists (select 1 from auth.users u where u.id = r.id and not coalesce(u.is_anonymous, false))
                     and (select count(distinct d.day) from public.player_days d where d.player_id = r.id) >= 2) order by r.referred_at desc)
      from (select * from public.players where referred_by = auth.uid() order by referred_at desc limit 30) r), '[]'::jsonb));
end $$;
revoke all on function public.my_referral() from public, anon;
grant execute on function public.my_referral() to authenticated;

-- ---------------------------------------------------------------- use an invite code (new players only, once)
create or replace function public.claim_referral(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ref uuid; me public.players%rowtype; gid uuid; gname text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into public.players (id) values (auth.uid()) on conflict do nothing;
  select id into ref from public.players where ref_code = upper(trim(p_code));
  if ref is null then return jsonb_build_object('ok', false, 'reason', 'unknown code'); end if;
  if ref = auth.uid() then return jsonb_build_object('ok', false, 'reason', 'own code'); end if;
  select * into me from public.players where id = auth.uid() for update;
  if me.referred_by is not null then return jsonb_build_object('ok', false, 'reason', 'already referred'); end if;
  if me.created_at < now() - interval '3 days' or coalesce(me.earned_total, 0) > 20000000 then
    return jsonb_build_object('ok', false, 'reason', 'not a new player'); end if;
  if exists (select 1 from public.players where id = ref and referred_by = auth.uid()) then
    return jsonb_build_object('ok', false, 'reason', 'circular'); end if;
  update public.players set referred_by = ref, referred_at = now() where id = auth.uid();
  -- join the inviter's guild if they have one and you don't
  select m.guild_id, g.name into gid, gname from public.guild_members m join public.guilds g on g.id = m.guild_id where m.player_id = ref;
  if gid is not null and not exists (select 1 from public.guild_members where player_id = auth.uid()) then
    insert into public.guild_members (guild_id, player_id, stake) values (gid, auth.uid(), 0) on conflict do nothing;
  else gid := null; gname := null;
  end if;
  return jsonb_build_object('ok', true, 'inviter', (select company_name from public.players where id = ref), 'guild_id', gid, 'guild', gname);
end $$;
revoke all on function public.claim_referral(text) from public, anon;
grant execute on function public.claim_referral(text) to authenticated;

-- ---------------------------------------------------------------- weekly free leaderboard counts the referral boost
drop function if exists public.free_board(integer, integer);
create function public.free_board(p_season integer, p_limit integer default 20)
returns table(rank bigint, company_name text, growth numeric, boost numeric)
language sql stable security definer set search_path = public as $$
  with s as (select p.company_name, greatest(0, p.earned_total - w.earned) g, public.ref_boost(p.id) b
             from public.week_snapshots w join public.players p on p.id = w.player_id where w.season = p_season)
  select rank() over (order by g * b desc), company_name, round(g * b), b from s
  order by g * b desc limit least(greatest(p_limit, 1), 100)
$$;
grant execute on function public.free_board(integer, integer) to anon, authenticated;

-- ---------------------------------------------------------------- referral achievements (paid in GPLS like the others)
update public.gpls_config set achievements = achievements
  || '{"recruit_3": {"name": "Bring 3 players to the game", "coins": 150000}, "recruit_10": {"name": "Bring 10 players to the game", "coins": 500000}}'::jsonb
 where id = 1;

-- qualified referrals per player, for the weekly close (service role only)
create or replace function public.ref_counts() returns table(player_id uuid, qualified int)
language sql stable security definer set search_path = public as $$
  select p.id, public.ref_qualified(p.id) from public.players p where exists (select 1 from public.players r where r.referred_by = p.id)
$$;
revoke all on function public.ref_counts() from public, anon, authenticated;
grant execute on function public.ref_counts() to service_role;
