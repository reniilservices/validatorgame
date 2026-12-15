-- 023: message center (announcements, events, season news, personal SEC notices), admin wallet, SEC settlement 20%.
--
-- * messages: player_id null = everyone; set = only that company sees it.
-- * Only the admin wallet (gpls_config.admin_wallet, the dev wallet) can post or remove messages, through admin_post / admin_delete.
-- * The SEC posts its own notices automatically: a personal notice with the evidence when a case opens, a public event
--   naming the company and rules, and the outcome (settled, verdict, no answer).
-- * Seasons post automatically when a week starts and when it closes.
-- * SEC settlement is now 20% of assets (lawyer fee 5%, court loss 50% unchanged).

alter table public.gpls_config add column if not exists admin_wallet text;
update public.gpls_config set admin_wallet = '0x306327b3d6188183cb23eaa9d2252ab79aa9116c' where id = 1 and admin_wallet is null;

create table if not exists public.messages (
  id bigserial primary key,
  kind text not null check (kind in ('announcement','event','season','sec','update')),
  title text not null check (length(title) between 1 and 120),
  body text not null default '' check (length(body) <= 2000),
  link text check (link is null or link ~ '^https://'),
  player_id uuid references public.players(id) on delete cascade,
  pinned boolean not null default false,
  created_at timestamptz not null default now(),
  created_by uuid
);
create index if not exists messages_player_created on public.messages (player_id, created_at desc);
alter table public.messages enable row level security;
drop policy if exists messages_read on public.messages;
create policy messages_read on public.messages for select to anon, authenticated
  using (player_id is null or player_id = auth.uid());
grant select on public.messages to anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from public.player_wallets w, public.gpls_config c
    where c.id = 1 and w.player_id = auth.uid() and c.admin_wallet is not null and lower(w.address) = lower(c.admin_wallet))
$$;
grant execute on function public.is_admin() to authenticated;

create or replace function public.admin_post(p_kind text, p_title text, p_body text, p_link text default null,
  p_pinned boolean default false, p_to uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare mid bigint;
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'reason', 'only the admin wallet can post'); end if;
  if p_kind not in ('announcement','event','season','update') then return jsonb_build_object('ok', false, 'reason', 'unknown kind'); end if;
  if coalesce(trim(p_title), '') = '' then return jsonb_build_object('ok', false, 'reason', 'add a title'); end if;
  if p_link is not null and trim(p_link) <> '' and trim(p_link) !~ '^https://' then return jsonb_build_object('ok', false, 'reason', 'links must start with https://'); end if;
  if p_to is not null and not exists (select 1 from public.players where id = p_to) then return jsonb_build_object('ok', false, 'reason', 'no such company'); end if;
  insert into public.messages (kind, title, body, link, pinned, player_id, created_by)
  values (p_kind, left(trim(p_title), 120), left(coalesce(p_body, ''), 2000), nullif(trim(coalesce(p_link, '')), ''), coalesce(p_pinned, false), p_to, auth.uid())
  returning id into mid;
  return jsonb_build_object('ok', true, 'id', mid);
end $$;
create or replace function public.admin_delete(p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then return jsonb_build_object('ok', false, 'reason', 'only the admin wallet can remove messages'); end if;
  delete from public.messages where id = p_id;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.admin_post(text, text, text, text, boolean, uuid), public.admin_delete(bigint) from public, anon;
grant execute on function public.admin_post(text, text, text, text, boolean, uuid), public.admin_delete(bigint) to authenticated;

-- short coin amounts for messages: 9.08B, 45.4M
create or replace function public.coin_txt(x numeric) returns text language sql immutable as $$
  select case when abs(x) >= 1e9 then trim(to_char(x / 1e9, 'FM999G999D00')) || 'B'
              when abs(x) >= 1e6 then trim(to_char(x / 1e6, 'FM999D0')) || 'M'
              else trim(to_char(round(x), 'FM999G999')) end
$$;

-- the SEC's own notices
create or replace function public.sec_notify_open(p_case uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.sec_cases%rowtype; e jsonb; txt text := '';
begin
  select * into c from public.sec_cases where id = p_case; e := c.evidence;
  if e ? 'R1' then txt := txt || 'R1 Unexplained earnings: the server counted ' || public.coin_txt((e->'R1'->>'server_counted')::numeric)
    || ' coins earned, but your game''s own lifetime shows ' || public.coin_txt((e->'R1'->>'game_lifetime')::numeric) || ' (' || public.coin_txt((e->'R1'->>'unexplained')::numeric)
    || ' unexplained) and the company has never Hard Forked.' || E'\n'; end if;
  if e ? 'R2' then txt := txt || 'R2 Shell guild: you hold ' || public.coin_txt((e->'R2'->>'your_stake')::numeric) || ' of a ' || public.coin_txt((e->'R2'->>'guild_pool')::numeric)
    || ' guild pool, and none of the ' || (e->'R2'->>'other_members') || ' other member(s) is a qualified player.' || E'\n'; end if;
  if e ? 'R3' then txt := txt || 'R3 Impossible speed: ' || (e->'R3'->>'refused_saves_24h') || ' saves were refused in 24 hours for running faster than real time or far over the earnings limit.' || E'\n'; end if;
  insert into public.messages (kind, title, body, player_id) values ('sec', 'The SEC has opened a case against ' || coalesce(c.company, 'your company'),
    txt || E'\nYour choice (Company tab, SEC):\n• Settle: pay ' || public.coin_txt(c.settle_amt) || ' (20% of your ' || public.coin_txt(c.assets) || ' assets) and the case closes.'
    || E'\n• Hire a lawyer: pay ' || public.coin_txt(c.fee_amt) || ' (5%) and go to court. Win and you keep everything else; lose and you also lose '
    || public.coin_txt(c.loss_amt) || ' (half your assets). The verdict comes from a future PulseChain block hash, so nobody can choose it.'
    || E'\nNo answer by ' || to_char(c.deadline at time zone 'UTC', 'DD Mon HH24:MI') || ' UTC counts as settling.', c.player_id);
  insert into public.messages (kind, title, body) values ('event', 'SEC opens a case: ' || coalesce(c.company, 'a company'),
    'Rules broken: ' || array_to_string(c.rules, ', ') || '. Cases open automatically from the published rules (Company tab, SEC). The company has 48 hours to settle or go to court.');
end $$;

create or replace function public.sec_notify_close(p_case uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c public.sec_cases%rowtype; t text; b text;
begin
  select * into c from public.sec_cases where id = p_case;
  if c.status = 'settled' then t := 'Case settled'; b := 'You settled with the SEC and paid ' || public.coin_txt(c.collected) || '. The case is closed.';
  elsif c.status = 'defaulted' then t := 'Case closed: no answer'; b := 'No answer came within 48 hours, so the settlement was applied: ' || public.coin_txt(c.collected) || ' paid.';
  elsif c.status = 'in_court' then t := 'Your lawyer has filed'; b := 'You paid the ' || public.coin_txt(c.fee_amt) || ' lawyer fee. In a few minutes the court picks a PulseChain block that doesn''t exist yet; its hash decides the verdict.';
  elsif c.status = 'won' then t := 'You won in court'; b := 'Verdict from PulseChain block #' || c.court_block || '. You keep everything else. Check it: sha256(case id + block hash), first byte under 128 wins.';
  elsif c.status = 'lost' then t := 'You lost in court'; b := 'Verdict from PulseChain block #' || c.court_block || '. Half your assets went to the SEC: ' || public.coin_txt(c.collected) || ' paid in total. Check it: sha256(case id + block hash), first byte under 128 wins.';
  else return; end if;
  insert into public.messages (kind, title, body, player_id) values ('sec', t, b, c.player_id);
  if c.status in ('won','lost','settled','defaulted') then
    insert into public.messages (kind, title, body) values ('event', 'SEC case closed: ' || coalesce(c.company, 'a company'),
      case c.status when 'won' then 'Won in court (block #' || c.court_block || ').' when 'lost' then 'Lost in court (block #' || c.court_block || ').'
                    when 'settled' then 'Settled.' else 'Settled automatically after no answer.' end);
  end if;
end $$;

create or replace function public.sec_case_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then perform public.sec_notify_open(new.id);
  elsif new.status is distinct from old.status then perform public.sec_notify_close(new.id); end if;
  return null;
end $$;
drop trigger if exists sec_cases_notify on public.sec_cases;
create trigger sec_cases_notify after insert or update of status on public.sec_cases for each row execute function public.sec_case_notify();

-- settlement is now 20% of assets
create or replace function public.sec_open_case(p_uid uuid, p_rules text[], p_evidence jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare a numeric := public.sec_assets(p_uid); cid uuid;
begin
  insert into public.sec_cases (player_id, company, rules, evidence, assets, settle_amt, fee_amt, loss_amt)
  values (p_uid, (select company_name from public.players where id = p_uid), p_rules, p_evidence, round(a),
          round(a * 0.20), round(a * 0.05), round(a * 0.50))
  returning id into cid;
  return cid;
end $$;
revoke all on function public.sec_open_case(uuid, text[], jsonb), public.sec_notify_open(uuid), public.sec_notify_close(uuid) from public, anon, authenticated;
-- cases still awaiting an answer move to the new rate, and get their notice
update public.sec_cases set settle_amt = round(assets * 0.20) where status = 'open';
select public.sec_notify_open(id) from public.sec_cases where status = 'open';

-- seasons announce themselves
create or replace function public.season_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.messages (kind, title, body) values ('season', 'A new weekly season has started',
      'Runs until ' || to_char(new.ends_at at time zone 'UTC', 'Dy DD Mon HH24:MI') || ' UTC. Earn server-checked coins to climb the weekly board.');
  elsif old.closed_at is null and new.closed_at is not null then
    insert into public.messages (kind, title, body) values ('season', 'The weekly season has closed',
      coalesce(new.entrants, 0) || ' companies took part. Winners can claim their prizes from the Company tab.');
  end if;
  return null;
end $$;
drop trigger if exists seasons_notify on public.seasons;
create trigger seasons_notify after insert or update of closed_at on public.seasons for each row execute function public.season_notify();

-- audit tidy (applied as audit_023_tidy)
revoke all on function public.season_notify(), public.sec_case_notify() from public, anon, authenticated;
alter function public.coin_txt(numeric) set search_path = public;
revoke all on function public.is_admin() from anon;
