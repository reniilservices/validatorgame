-- 024: Billboards. Players rent ad space on billboards that stand around every company's site.
--
-- * 6 ad slots across the whole game (gpls_config.ads_slots). Every site shows 3 billboards that rotate through the
--   live ads every 20 seconds, so each live ad is on screen on every site about half the time.
-- * Rent a slot for a day or a week, paid in coins (the coins are burned). Prices rise with demand:
--   base price x (1 + 0.5 x booked ads / slots). Base: 50M a day, 250M a week (gpls_config).
-- * Only wallet players can rent; at most 2 ads per company at a time.
-- * Every ad is reviewed by the admin wallet before it goes live; a rejected ad is refunded in full.
--   The rental time starts when the ad goes live, not when it is bought. If all slots are taken the ad queues.
-- * Clicks are counted once per player.

alter table public.gpls_config
  add column if not exists ads_slots int not null default 6,
  add column if not exists ads_day_price numeric not null default 50000000,
  add column if not exists ads_week_price numeric not null default 250000000,
  add column if not exists ads_per_player int not null default 2;
alter table public.players add column if not exists ads_billed numeric not null default 0;

alter table public.messages drop constraint if exists messages_kind_check;
alter table public.messages add constraint messages_kind_check check (kind in ('announcement','event','season','sec','update','ads'));

create table if not exists public.ads (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  company text,
  title text not null check (length(title) between 1 and 40),
  tagline text not null default '' check (length(tagline) <= 80),
  link text not null check (link ~ '^https://[^\s/$.?#][^\s]*$' and length(link) <= 300),
  image_path text check (image_path is null or image_path ~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$'),
  color text not null default '#ff3cac' check (color ~ '^#[0-9a-fA-F]{6}$'),
  plan text not null check (plan in ('day','week')),
  days int not null,
  price numeric not null,
  status text not null default 'pending' check (status in ('pending','queued','live','ended','rejected','cancelled')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz, review_note text,
  starts_at timestamptz, ends_at timestamptz,
  clicks int not null default 0
);
create index if not exists ads_status on public.ads (status, ends_at);
create index if not exists ads_player on public.ads (player_id, created_at desc);
alter table public.ads enable row level security;
drop policy if exists ads_read on public.ads;
create policy ads_read on public.ads for select to anon, authenticated using (status = 'live' or player_id = auth.uid());
grant select on public.ads to anon, authenticated;

create table if not exists public.ad_clicks (
  ad_id uuid not null references public.ads(id) on delete cascade,
  player_id uuid not null,
  at timestamptz not null default now(),
  primary key (ad_id, player_id)
);
alter table public.ad_clicks enable row level security;

-- image storage: public bucket, each company uploads into its own folder, small images only
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('ads', 'ads', true, 524288, array['image/png','image/jpeg','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 524288, allowed_mime_types = array['image/png','image/jpeg','image/webp'];
drop policy if exists ads_upload on storage.objects;
create policy ads_upload on storage.objects for insert to authenticated
  with check (bucket_id = 'ads' and (storage.foldername(name))[1] = auth.uid()::text and not coalesce((auth.jwt()->>'is_anonymous')::boolean, false));
drop policy if exists ads_delete_own on storage.objects;
create policy ads_delete_own on storage.objects for delete to authenticated
  using (bucket_id = 'ads' and (storage.foldername(name))[1] = auth.uid()::text);

-- current prices (they rise as more ads are booked)
create or replace function public.ad_quote() returns jsonb
language sql stable security definer set search_path = public as $$
  with c as (select ads_slots, ads_day_price, ads_week_price, ads_per_player from public.gpls_config where id = 1),
       n as (select count(*) filter (where status in ('pending','queued','live')) booked, count(*) filter (where status = 'live') live,
                    count(*) filter (where status = 'queued') queued from public.ads)
  select jsonb_build_object('slots', c.ads_slots, 'live', n.live, 'queued', n.queued, 'booked', n.booked, 'per_player', c.ads_per_player,
    'day', round(c.ads_day_price * (1 + 0.5 * n.booked::numeric / greatest(c.ads_slots, 1)) / 1000000) * 1000000,
    'week', round(c.ads_week_price * (1 + 0.5 * n.booked::numeric / greatest(c.ads_slots, 1)) / 1000000) * 1000000)
  from c, n
$$;
grant execute on function public.ad_quote() to anon, authenticated;

create or replace function public.ad_buy(p_plan text, p_title text, p_tagline text, p_link text, p_image text, p_color text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare q jsonb := public.ad_quote(); price numeric; nw numeric; aid uuid; mine int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'reason', 'sign in first'); end if;
  if not exists (select 1 from public.player_wallets where player_id = auth.uid()) then
    return jsonb_build_object('ok', false, 'reason', 'billboards need a wallet sign-in'); end if;
  if p_plan not in ('day','week') then return jsonb_build_object('ok', false, 'reason', 'choose a day or a week'); end if;
  if coalesce(trim(p_title), '') = '' then return jsonb_build_object('ok', false, 'reason', 'add a headline'); end if;
  if coalesce(trim(p_link), '') !~ '^https://[^\s/$.?#][^\s]*$' then return jsonb_build_object('ok', false, 'reason', 'the link must start with https://'); end if;
  if p_image is not null and p_image <> '' and split_part(p_image, '/', 1) <> auth.uid()::text then
    return jsonb_build_object('ok', false, 'reason', 'bad image'); end if;
  select count(*) into mine from public.ads where player_id = auth.uid() and status in ('pending','queued','live');
  if mine >= (q->>'per_player')::int then return jsonb_build_object('ok', false, 'reason', 'you already have ' || mine || ' ads running or waiting'); end if;
  price := (q->>p_plan)::numeric;
  select net_worth into nw from public.players where id = auth.uid() for update;
  if coalesce(nw, 0) < price then return jsonb_build_object('ok', false, 'reason', 'not enough coins (save your game and try again)'); end if;
  insert into public.ads (player_id, company, title, tagline, link, image_path, color, plan, days, price)
  values (auth.uid(), (select company_name from public.players where id = auth.uid()), left(trim(p_title), 40), left(trim(coalesce(p_tagline, '')), 80),
          trim(p_link), nullif(p_image, ''), coalesce(nullif(p_color, ''), '#ff3cac'), p_plan, case p_plan when 'day' then 1 else 7 end, price)
  returning id into aid;
  update public.players set net_worth = net_worth - price, ads_billed = ads_billed + price where id = auth.uid();
  insert into public.messages (kind, title, body, player_id) values ('ads', 'Billboard booked: ' || left(trim(p_title), 40),
    'You paid ' || public.coin_txt(price) || ' for a ' || case p_plan when 'day' then 'day' else 'week' end
    || '. Your ad is waiting for review; the time starts when it goes live. If it is rejected you get the coins back.', auth.uid());
  return jsonb_build_object('ok', true, 'id', aid, 'price', price);
end $$;
revoke all on function public.ad_buy(text, text, text, text, text, text) from public, anon;
grant execute on function public.ad_buy(text, text, text, text, text, text) to authenticated;

-- end finished ads and put queued ads live when slots free up (every 5 minutes, and right after a review)
create or replace function public.ads_tick() returns int
language plpgsql security definer set search_path = public as $$
declare a record; free int; n int := 0;
begin
  for a in update public.ads set status = 'ended' where status = 'live' and ends_at <= now() returning * loop
    insert into public.messages (kind, title, body, player_id) values ('ads', 'Billboard ended: ' || a.title,
      'Your ad ran until ' || to_char(a.ends_at at time zone 'UTC', 'DD Mon HH24:MI') || ' UTC and got ' || a.clicks || ' clicks. Book another from the Company tab.', a.player_id);
  end loop;
  free := (select ads_slots from public.gpls_config where id = 1) - (select count(*) from public.ads where status = 'live');
  for a in select * from public.ads where status = 'queued' order by reviewed_at limit greatest(free, 0) for update skip locked loop
    update public.ads set status = 'live', starts_at = now(), ends_at = now() + make_interval(days => a.days) where id = a.id;
    insert into public.messages (kind, title, body, player_id) values ('ads', 'Your billboard is live: ' || a.title,
      'It shows on every company''s site until ' || to_char((now() + make_interval(days => a.days)) at time zone 'UTC', 'DD Mon HH24:MI') || ' UTC.', a.player_id);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.ads_tick() from public, anon, authenticated;

-- admin review
create or replace function public.admin_ads() returns jsonb
language sql stable security definer set search_path = public as $$
  select case when public.is_admin() then coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
    from public.ads a where a.status in ('pending','queued','live')), '[]'::jsonb) else '[]'::jsonb end
$$;
create or replace function public.admin_ad_review(p_id uuid, p_ok boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.ads%rowtype;
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'reason', 'only the admin wallet can review ads'); end if;
  select * into a from public.ads where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no such ad'); end if;
  if p_ok then
    if a.status <> 'pending' then return jsonb_build_object('ok', false, 'reason', 'this ad is already ' || a.status); end if;
    update public.ads set status = 'queued', reviewed_at = now(), review_note = p_note where id = p_id;
    perform public.ads_tick();
    if (select status from public.ads where id = p_id) = 'queued' then
      insert into public.messages (kind, title, body, player_id) values ('ads', 'Billboard approved: ' || a.title,
        'All slots are taken right now, so your ad is in the queue. It goes live as soon as a slot frees up.', a.player_id);
    end if;
  else
    if a.status not in ('pending','queued','live') then return jsonb_build_object('ok', false, 'reason', 'this ad is already ' || a.status); end if;
    -- refund only if it never ran; a live ad taken down for breaking the rules is not refunded
    update public.ads set status = case when a.status = 'live' then 'ended' else 'rejected' end, reviewed_at = now(), review_note = p_note,
      ends_at = case when a.status = 'live' then now() else ends_at end where id = p_id;
    if a.status in ('pending','queued') then
      update public.players set net_worth = net_worth + a.price, ads_billed = ads_billed - a.price where id = a.player_id;
    end if;
    insert into public.messages (kind, title, body, player_id) values ('ads', case when a.status = 'live' then 'Billboard taken down: ' else 'Billboard rejected: ' end || a.title,
      coalesce('Reason: ' || nullif(trim(p_note), '') || E'\n', '') || case when a.status = 'live' then 'It broke the billboard rules, so it was removed.' else 'Your ' || public.coin_txt(a.price) || ' coins have been refunded.' end, a.player_id);
    perform public.ads_tick();
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.admin_ads(), public.admin_ad_review(uuid, boolean, text) from public, anon;
grant execute on function public.admin_ads(), public.admin_ad_review(uuid, boolean, text) to authenticated;

create or replace function public.ad_click(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  insert into public.ad_clicks (ad_id, player_id) select p_id, auth.uid() where exists (select 1 from public.ads where id = p_id and status = 'live')
  on conflict do nothing;
  if found then update public.ads set clicks = clicks + 1 where id = p_id; end if;
end $$;
revoke all on function public.ad_click(uuid) from public, anon;
grant execute on function public.ad_click(uuid) to authenticated;

select cron.schedule('ads-tick', '*/5 * * * *', 'select public.ads_tick()');

-- saves: billboard payments are taken from the save like SEC payments
do $$
declare src text; old text := 'unpaid := greatest(0, coalesce((select sec_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''secPaid'')::numeric, 0));';
begin
  select pg_get_functiondef('public.submit_save(jsonb)'::regprocedure) into src;
  if position(old in src) = 0 then raise exception 'submit_save changed: unpaid line not found'; end if;
  src := replace(src, old, 'unpaid := greatest(0, coalesce((select sec_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''secPaid'')::numeric, 0))
         + greatest(0, coalesce((select ads_billed from public.players where id = auth.uid()), 0) - coalesce((p_state->>''adsPaid'')::numeric, 0));');
  execute src;
end $$;

-- the player's own bills, for the game to settle
create or replace function public.my_bills() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ads', coalesce(ads_billed, 0)) from public.players where id = auth.uid()
$$;
revoke all on function public.my_bills() from public, anon;
grant execute on function public.my_bills() to authenticated;

-- 024b (applied as billboard_slots_24): sites now hold 6-16 billboards, so the game has 24 ad slots
update public.gpls_config set ads_slots = 24 where id = 1;
alter table public.gpls_config alter column ads_slots set default 24;

-- 024c (applied as ads_bucket_200kb): the game shrinks ad pictures to under 150 KB (WebP), so the bucket refuses anything over 200 KB
update storage.buckets set file_size_limit = 204800, allowed_mime_types = array['image/webp','image/jpeg','image/png'] where id = 'ads';
