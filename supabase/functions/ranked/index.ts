// Validator Tycoon — `ranked` Edge Function: ranked seasons, free GPLS rewards and automatic weekly payouts.
// Actions (POST JSON):
//   status          anyone: this week's ranked and free standings; signed-in players also get their entry, eligibility,
//                   achievements and payouts (with Merkle proofs for claiming)
//   enter {tx}      signed-in wallet: checks the SeasonPrizePool `Entered` event on PulseChain and records the entry
//   close_due       scheduler (header x-admin-key = RANKED_ADMIN_KEY): closes every finished week not yet closed, works out
//                   all rewards, builds the Merkle tree, publishes it to the pool with PUBLISHER_KEY, and retries failed publishes
//   close {season}  same, for one week (manual)
import { createClient } from 'npm:@supabase/supabase-js@2';
import { keccak_256 } from 'npm:@noble/hashes@1.4.0/sha3';
import { Wallet, JsonRpcProvider, Contract } from 'npm:ethers@6.13.4';
import { build } from './merkle.ts';
import { computeWeek, earnedAchievements, streak, refBoost, E18 } from './weekly.ts';

const RPCS = ['https://rpc.pulsechain.com', 'https://pulsechain-rpc.publicnode.com'];
const BEACONS = ['https://pulsechain-beacon-api.publicnode.com', 'https://rpc-pulsechain.g4mm4.io/beacon-api'];
const ENTERED = '0x7e24ea5c7d24f9fcca904b36be360830154c2ff8ba0e98634d1826c53f6e06ab';   // Entered(uint256,address,uint256,uint8)
const SEL = { entries: '0xb30906d4', leagueEntries: '0xd8789de2', committed: '0x9b6b9664', balanceOf: '0x70a08231', stakedOf: '0xaf500ba3' };
const VSTAKE = 32_000_000;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-admin-key',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body, (_k, v) => typeof v === 'bigint' ? v.toString() : v), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const toUnits = (g: string | number) => { const [i, f = ''] = String(g).split('.'); return BigInt(i || '0') * E18 + BigInt((f + '0'.repeat(18)).slice(0, 18) || '0'); };
const fromUnits = (u: bigint) => { const s = u.toString().padStart(19, '0'); const f = s.slice(-18).replace(/0+$/, ''); return s.slice(0, -18) + (f ? '.' + f : ''); };
const pad = (n: bigint | number | string) => BigInt(n).toString(16).padStart(64, '0');
const topicAddr = (t: string) => '0x' + String(t || '').slice(-40).toLowerCase();
const DAY = 86400e3;

async function rpc(method: string, params: unknown[]) {
  let last: unknown;
  for (const url of RPCS) {
    try {
      const r = await fetch(url, { method: 'POST', signal: AbortSignal.timeout(9000), headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }) });
      const j = await r.json();
      if (j.error) throw new Error(j.error.message || 'rpc error');
      return j.result;
    } catch (e) { last = e; }
  }
  throw last ?? new Error('PulseChain RPC unavailable');
}
const call = async (to: string, data: string) => BigInt(await rpc('eth_call', [{ to, data }, 'latest']) || '0x0');
async function beaconStatus(ids: string[]) {
  for (const base of BEACONS) {
    try {
      const out: any[] = [];
      for (let i = 0; i < ids.length; i += 50) {
        const r = await fetch(`${base}/eth/v1/beacon/states/head/validators?id=${ids.slice(i, i + 50).join(',')}`, { signal: AbortSignal.timeout(12000) });
        out.push(...((await r.json()).data || []));
      }
      return out;
    } catch { /* next */ }
  }
  return null;
}
function walletOf(user: any): string | null {
  const web3 = user?.app_metadata?.provider === 'web3' || (user?.identities || []).some((i: any) => i.provider === 'web3');
  if (!web3 || user?.is_anonymous) return null;
  const m = JSON.stringify([user.identities, user.user_metadata, user.app_metadata]).match(/0x[0-9a-fA-F]{40}/);
  return m ? m[0].toLowerCase() : null;
}
const seasonLen = (cfg: any) => (cfg.ranked_days || 7) * DAY;
function seasonAt(cfg: any, t = Date.now()) {
  const a = new Date(cfg.ranked_anchor).getTime(), n = Math.floor((t - a) / seasonLen(cfg)) + 1;
  return { n, starts: new Date(a + (n - 1) * seasonLen(cfg)).toISOString(), ends: new Date(a + n * seasonLen(cfg)).toISOString() };
}
const seasonN = (cfg: any, n: number) => seasonAt(cfg, new Date(cfg.ranked_anchor).getTime() + (n - 0.5) * seasonLen(cfg));
const DEFAULT_LEAGUES = [{ id: 'bronze', name: 'Bronze', coins: 1_000_000 }, { id: 'silver', name: 'Silver', coins: 8_000_000 }, { id: 'gold', name: 'Gold', coins: VSTAKE }];
const leaguesOf = (cfg: any) => (Array.isArray(cfg.ranked_leagues) && cfg.ranked_leagues.length ? cfg.ranked_leagues : DEFAULT_LEAGUES).slice(0, 3);
// entry fees are set in coins and converted at the fixed ratio (never from GPLS's market price)
const feeGpls = (cfg: any, league: number) => String(Math.ceil((+leaguesOf(cfg)[league]?.coins || VSTAKE) / (+cfg.coins_per_gpls || 1000)));
const rateOf = (cfg: any) => +cfg.coins_per_gpls || 1000;
// tests swap this out; in production it signs with the publisher key
const publishFn = (globalThis as any).__publish ?? (async (pool: string, season: number, root: string, total: bigint, deadline: number) => {
  const key = Deno.env.get('PUBLISHER_KEY'); if (!key) throw new Error('PUBLISHER_KEY is not set');
  const w = new Wallet(key, new JsonRpcProvider(RPCS[0], 369, { staticNetwork: true }));
  const c = new Contract(pool, ['function publishSeason(uint256,bytes32,uint256,uint64)'], w);
  const tx = await c.publishSeason(season, root, total, deadline);
  const r = await tx.wait(1, 120000); if (!r || r.status !== 1) throw new Error('publish transaction failed');
  return tx.hash as string;
});

// payout alerts: Telegram (TELEGRAM_BOT_TOKEN + TELEGRAM_CHAT_ID) and/or any webhook (ALERT_WEBHOOK_URL, Discord-style {content})
async function alert(text: string) {
  const tg = Deno.env.get('TELEGRAM_BOT_TOKEN'), chat = Deno.env.get('TELEGRAM_CHAT_ID'), hook = Deno.env.get('ALERT_WEBHOOK_URL');
  const jobs: Promise<unknown>[] = [];
  if (tg && chat) jobs.push(fetch(`https://api.telegram.org/bot${tg}/sendMessage`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ chat_id: chat, text }) }));
  if (hook) jobs.push(fetch(hook, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ content: text, text }) }));
  await Promise.allSettled(jobs);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'POST only' }, 405);
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  let body: any = {};
  try { body = await req.json(); } catch { /* empty */ }
  const { data: cfg } = await db.from('gpls_config').select('*').eq('id', 1).maybeSingle();
  if (!cfg) return json({ ok: false, reason: 'Ranked seasons are not set up.' }, 409);
  const live = !!(cfg.token && cfg.ranked_pool && cfg.ranked_open);
  const cur = seasonAt(cfg), rate = rateOf(cfg);
  const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  let user: any = null;
  if (jwt) { const { data } = await db.auth.getUser(jwt); user = data?.user || null; }
  const addr = user ? walletOf(user) : null;

  // ================================================================ weekly close + publish (scheduler / admin)
  if (body.action === 'close_due' || body.action === 'close') {
    const key = Deno.env.get('RANKED_ADMIN_KEY');
    if (!key || req.headers.get('x-admin-key') !== key) return json({ ok: false, reason: 'Not allowed.' }, 403);
    if (!cfg.ranked_pool || !cfg.token) return json({ ok: false, reason: 'Set gpls_config.token and ranked_pool first.' }, 409);
    const { data: closedRows } = await db.from('seasons').select('id, closed_at, publish_tx, merkle_root, total_units').order('id', { ascending: false }).limit(60);
    const closed = new Map((closedRows || []).filter((r: any) => r.closed_at).map((r: any) => [r.id, r]));
    const todo: number[] = [];
    if (body.action === 'close') todo.push(Math.floor(+body.season));
    else { const last = Math.max(0, ...[...closed.keys()]); for (let s = Math.max(last + 1, cur.n - 4, 1); s < cur.n; s++) todo.push(s); }
    const results: any[] = [];
    for (const season of todo) {
      if (!(season >= 1) || season >= cur.n) { results.push({ season, ok: false, reason: 'not ended' }); continue; }
      if (closed.has(season)) { results.push({ season, ok: false, reason: 'already closed' }); continue; }
      try { results.push(await closeWeek(db, cfg, season, cur.n)); } catch (e) { results.push({ season, ok: false, reason: String((e as Error).message || e) }); }
    }
    // retry publishes that failed earlier
    for (const [season, r] of closed) {
      if (!r.publish_tx && r.merkle_root && r.total_units && BigInt(r.total_units) > 0n && season >= cur.n - 4)
        results.push({ season, retry: true, ...(await publishWeek(db, cfg, season, r.merkle_root, BigInt(r.total_units))) });
    }
    await snapshotWeek(db, cur.n);   // the free leaderboard counts growth from the start of this week
    const lines = results.filter(r => r.ok !== false || r.retry).map(r => r.ok === false ? `Week ${r.season}: failed (${r.reason})`
      : r.published ? `Week ${r.season}: ${r.total_gpls ?? ''} GPLS to ${r.wallets ?? '?'} wallets posted. Claims open in 24 h. Cancel within 24 h if this looks wrong: cancelSeason(${r.season}). Tx ${r.tx}`
      : `Week ${r.season}: NOT posted (${r.reason}). It will retry next run.`);
    const failed = results.filter(r => r.ok === false && r.reason !== 'already closed' && r.reason !== 'not ended');
    if (lines.length || failed.length) await alert(['Validator Tycoon weekly payout', ...lines, ...failed.map(r => `Week ${r.season}: error ${r.reason}`)].join('\n'));
    return json({ ok: true, current: cur.n, results });
  }

  // ================================================================ enter a ranked season
  if (body.action === 'enter') {
    if (!user) return json({ ok: false, reason: 'Sign in first.' }, 401);
    if (!addr) return json({ ok: false, reason: 'Sign in with a wallet to play ranked.' }, 403);
    if (!live) return json({ ok: false, reason: 'Ranked seasons open after GPLS launches.' }, 409);
    const tx = String(body.tx || '').toLowerCase();
    if (!/^0x[0-9a-f]{64}$/.test(tx)) return json({ ok: false, reason: 'Bad transaction hash.' }, 400);
    const { data: used } = await db.from('ranked_entries').select('player_id, season').eq('tx_hash', tx).maybeSingle();
    if (used) return json({ ok: used.player_id === user.id, reason: used.player_id === user.id ? 'Already entered.' : 'That payment was already used.' }, used.player_id === user.id ? 200 : 409);
    let receipt: any;
    try { receipt = await rpc('eth_getTransactionReceipt', [tx]); } catch { return json({ ok: false, pending: true, reason: 'PulseChain is slow to answer. Retrying…' }, 202); }
    if (!receipt) return json({ ok: false, pending: true, reason: 'Waiting for the payment to confirm…' }, 202);
    if (receipt.status !== '0x1') return json({ ok: false, reason: 'That transaction failed on-chain.' }, 409);
    const log = (receipt.logs || []).find((l: any) => String(l.address).toLowerCase() === cfg.ranked_pool.toLowerCase() && l.topics?.[0] === ENTERED);
    if (!log) return json({ ok: false, reason: 'No ranked entry found in that transaction.' }, 409);
    const data = String(log.data).replace(/^0x/, ''), season = Number(BigInt(log.topics[1])), payer = topicAddr(log.topics[2]);
    const paid = BigInt('0x' + data.slice(0, 64)), league = Number(BigInt('0x' + (data.slice(64, 128) || '0')));
    if (!(league >= 0 && league < leaguesOf(cfg).length)) return json({ ok: false, reason: 'Unknown league.' }, 409);
    if (payer !== addr) return json({ ok: false, reason: 'That entry was paid from a different wallet.' }, 409);
    if (season !== cur.n) return json({ ok: false, reason: `That entry was for season ${season}; the current season is ${cur.n}.` }, 409);
    if (paid < toUnits(feeGpls(cfg, league))) return json({ ok: false, reason: `The ${leaguesOf(cfg)[league].name} entry fee is ${feeGpls(cfg, league)} GPLS.` }, 409);
    const { data: mine } = await db.from('ranked_entries').select('season').eq('season', cur.n).eq('player_id', user.id).maybeSingle();
    if (mine) return json({ ok: false, reason: 'You are already in this season.' }, 409);
    const { data: p } = await db.from('players').select('earned_total').eq('id', user.id).maybeSingle();
    const { error } = await db.from('ranked_entries').insert({ season: cur.n, league, player_id: user.id, wallet: addr, tx_hash: tx, amount_gpls: fromUnits(paid), start_earned: +(p?.earned_total || 0) });
    if (error) return json({ ok: false, reason: error.message }, 500);
    return json({ ok: true, season: cur.n, league });
  }

  // ================================================================ status
  const LG = leaguesOf(cfg);
  const [boards, { data: freeBoard }, pots] = await Promise.all([
    Promise.all(LG.map((_: any, i: number) => db.rpc('ranked_board', { p_season: cur.n, p_league: i, p_limit: 10 }).then((r: any) => r.data || []))),
    db.rpc('free_board', { p_season: cur.n, p_limit: 10 }),
    Promise.all(LG.map((_: any, i: number) => cfg.ranked_pool ? call(cfg.ranked_pool, SEL.leagueEntries + pad(cur.n) + pad(i)).then(String).catch(() => null) : Promise.resolve(null))),
  ]);
  const leagues = LG.map((l: any, i: number) => ({ index: i, id: l.id, name: l.name, coins: +l.coins, fee_gpls: feeGpls(cfg, i), prize_units: pots[i], board: boards[i],
    entrants: boards[i][0]?.entrants ? +boards[i][0].entrants : 0 }));
  let me: any = null;
  if (user) {
    const since = new Date(Date.now() - 40 * DAY).toISOString().slice(0, 10);
    const [{ data: ent }, { data: pays }, { data: player }, { data: days }, { data: achPaid }, { data: snap }] = await Promise.all([
      db.from('ranked_entries').select('season, league, start_earned').eq('season', cur.n).eq('player_id', user.id).maybeSingle(),
      db.from('payouts').select('season, wallet, amount_units, amount_gpls, parts, proof').eq('player_id', user.id).order('season', { ascending: false }).limit(20),
      db.from('players').select('created_at, earned_total').eq('id', user.id).maybeSingle(),
      db.from('player_days').select('day').eq('player_id', user.id).gte('day', since),
      db.from('achievements_paid').select('ach_id, season, amount_gpls').eq('player_id', user.id),
      db.from('week_snapshots').select('earned').eq('season', cur.n).eq('player_id', user.id).maybeSingle(),
    ]);
    // a wallet player who joins mid-week starts the free leaderboard from now
    if (addr && player && !snap) await db.from('week_snapshots').insert({ season: cur.n, player_id: user.id, earned: +player.earned_total || 0 });
    let staked = 0n; if (addr && cfg.checkout) { try { staked = await call(cfg.checkout, SEL.stakedOf + pad(addr)); } catch { /* chain unreachable */ } }
    const { data: closedS } = await db.from('seasons').select('id, claim_from, publish_tx').in('id', (pays || []).map((p: any) => p.season));
    const dayList = (days || []).map((d: any) => String(d.day).slice(0, 10)), today = new Date().toISOString().slice(0, 10);
    const weekDays = dayList.filter(d => d >= cur.starts.slice(0, 10)).length;
    const ageDays = player ? Math.floor((Date.now() - new Date(player.created_at).getTime()) / DAY) : 0;
    me = { wallet: addr, entered: !!ent, league: ent ? ent.league : null, start_earned: ent ? +ent.start_earned : null,
      eligible: { account_days: ageDays, need_account_days: cfg.min_account_days, week_days: weekDays, need_week_days: cfg.min_active_days, streak: streak(dayList, today),
        staked_gpls: fromUnits(staked), need_stake_gpls: +(cfg.min_stake_coins ?? 100000) / rate, staker: staked > 0n && staked >= toUnits(+(cfg.min_stake_coins ?? 100000) / rate) },
      achievements_paid: achPaid || [],
      payouts: (pays || []).map((p: any) => { const s = (closedS || []).find((x: any) => x.id === p.season); return { ...p, claim_from: s?.claim_from || null, published: !!s?.publish_tx }; }) };
  }
  const ach = Object.entries(cfg.achievements || {}).map(([id, a]: any) => ({ id, name: a.name, coins: +a.coins, gpls: +a.coins / rate }));
  return json({ ok: true, live, season: cur.n, starts_at: cur.starts, ends_at: cur.ends, pool: cfg.ranked_pool || null, leagues, shares: cfg.ranked_shares,
    free: { board: freeBoard || [], prize_gpls: +cfg.free_prize_coins / rate, shares: cfg.free_shares, validator_gpls: +cfg.validator_reward_coins / rate,
      validator_max: cfg.validator_reward_max, achievements: ach, min_account_days: cfg.min_account_days, min_active_days: cfg.min_active_days,
      min_stake_gpls: +(cfg.min_stake_coins ?? 100000) / rate, min_wallet_txs: cfg.min_wallet_txs ?? 5 },
    me });
});

// ---------------------------------------------------------------- weekly close
async function snapshotWeek(db: any, season: number) {
  const { data: ws } = await db.from('player_wallets').select('player_id');
  const ids = (ws || []).map((w: any) => w.player_id); if (!ids.length) return;
  const { data: have } = await db.from('week_snapshots').select('player_id').eq('season', season);
  const got = new Set((have || []).map((h: any) => h.player_id));
  const { data: ps } = await db.from('players').select('id, earned_total').in('id', ids.filter((i: string) => !got.has(i)));
  if (ps?.length) await db.from('week_snapshots').insert(ps.map((p: any) => ({ season, player_id: p.id, earned: +p.earned_total || 0 })));
}
const streakUpTo = (days: string[], lastDay: string) => streak(days.filter(d => d <= lastDay), lastDay);

async function closeWeek(db: any, cfg: any, season: number, current: number) {
  const rate = rateOf(cfg), win = seasonN(cfg, season), LG = leaguesOf(cfg);
  const { data: wallets } = await db.from('player_wallets').select('player_id, address');
  const walletOfPlayer = new Map<string, string>((wallets || []).map((w: any) => [w.player_id, String(w.address).toLowerCase()]));
  const ids = [...walletOfPlayer.keys()];
  const [{ data: players }, { data: days }, { data: saves }, { data: paid }, { data: snaps }, { data: vals }, { data: ents }] = await Promise.all([
    db.from('players').select('id, earned_total, created_at').in('id', ids),
    db.from('player_days').select('player_id, day').in('player_id', ids).gte('day', new Date(new Date(win.starts).getTime() - 10 * DAY).toISOString().slice(0, 10)),
    db.from('saves').select('player_id, v_era, v_outages, v_proposed').in('player_id', ids),
    db.from('achievements_paid').select('player_id, ach_id, wallet'),
    db.from('week_snapshots').select('player_id, earned').eq('season', season),
    db.from('real_validators').select('validator_index, player_id, status, slashed, healthy, effective_gwei').in('player_id', ids),
    db.from('ranked_entries').select('player_id, wallet, league, start_earned').eq('season', season),
  ]);
  const P = new Map<string, any>((players || []).map((p: any) => [p.id, p]));
  // qualified referrals (wallet sign-in, 5M server-checked coins, 2 days played): boost the free leaderboard and unlock recruit achievements
  const { data: refRows } = await db.rpc('ref_counts');
  const refs = new Map<string, number>((refRows || []).map((r: any) => [r.player_id, +r.qualified || 0]));
  const dayMap = new Map<string, string[]>();
  for (const d of days || []) { if (!dayMap.has(d.player_id)) dayMap.set(d.player_id, []); dayMap.get(d.player_id)!.push(String(d.day).slice(0, 10)); }
  const startDay = win.starts.slice(0, 10), endDay = win.ends.slice(0, 10), lastDay = new Date(new Date(win.ends).getTime() - DAY).toISOString().slice(0, 10);

  // stakers qualify on their stake alone (read from the game contract now)
  const minStake = toUnits(+(cfg.min_stake_coins ?? 100000) / rate);
  const staker = new Set<string>();
  if (cfg.checkout) for (const [pid, w] of walletOfPlayer) {
    try { const st = await call(cfg.checkout, SEL.stakedOf + pad(w)); if (st > 0n && st >= minStake) staker.add(pid); } catch { /* chain unreachable: not counted as a staker this week */ }
  }
  // free rewards need a wallet plus EITHER a stake OR an account at least N days old with M days of play that week
  const eligible = (pid: string) => { const p = P.get(pid); if (!p || !walletOfPlayer.get(pid)) return false;
    if (staker.has(pid)) return true;
    const age = (new Date(win.ends).getTime() - new Date(p.created_at).getTime()) / DAY;
    const played = (dayMap.get(pid) || []).filter(d => d >= startDay && d < endDay).length;
    return age >= (cfg.min_account_days ?? 7) && played >= (cfg.min_active_days ?? 3); };
  // achievements: non-stakers also need a PulseChain wallet with some history (stops throwaway wallets)
  const txsOk = async (pid: string) => { if (staker.has(pid)) return true;
    try { return Number(BigInt(await rpc('eth_getTransactionCount', [walletOfPlayer.get(pid), 'latest']))) >= (cfg.min_wallet_txs ?? 5); } catch { return false; } };

  // real validators: re-check on the beacon chain now (active, not slashed, full 32M PLS)
  const valRows = (vals || []).filter((v: any) => eligible(v.player_id));
  const fresh = valRows.length ? await beaconStatus(valRows.map((v: any) => String(v.validator_index))) : [];
  const good = new Map<string, number>();
  for (const v of valRows) {
    const f = (fresh || []).find((x: any) => String(x.index) === String(v.validator_index));
    const status = f ? String(f.status) : String(v.status), slashed = f ? !!f.validator?.slashed : !!v.slashed;
    const eff = f ? BigInt(f.validator?.effective_balance || 0) : BigInt(v.effective_gwei || 0);
    const ok = status.startsWith('active') && !slashed && eff >= 32_000_000n * 1_000_000_000n && (f ? true : !!v.healthy);
    if (f) await db.from('real_validators').update({ status, slashed, effective_gwei: eff.toString(), checked_at: new Date().toISOString() }).eq('validator_index', v.validator_index);
    if (ok) good.set(v.player_id, (good.get(v.player_id) || 0) + 1);
  }
  const validators = [...good].map(([pid, n]) => ({ player_id: pid, wallet: walletOfPlayer.get(pid)!, count: Math.min(n, cfg.validator_reward_max ?? 10) }));

  // achievements not paid yet (once per player and once per wallet), from server-checked numbers only
  const paidKey = new Set((paid || []).flatMap((a: any) => [a.player_id + '|' + a.ach_id, String(a.wallet).toLowerCase() + '|' + a.ach_id]));
  const achCfg = cfg.achievements || {}, achievements: any[] = [];
  for (const s of saves || []) {
    if (!eligible(s.player_id)) continue;
    const w = walletOfPlayer.get(s.player_id)!;
    const got = earnedAchievements({ era: +s.v_era || 0, outages: +s.v_outages || 0, proposed: +s.v_proposed || 0 },
      { streak: streakUpTo(dayMap.get(s.player_id) || [], lastDay), realValidators: good.get(s.player_id) || 0, referrals: refs.get(s.player_id) || 0 });
    const fresh2 = got.filter(id => achCfg[id] && !paidKey.has(s.player_id + '|' + id) && !paidKey.has(w + '|' + id));
    if (!fresh2.length || !(await txsOk(s.player_id))) continue;
    for (const id of fresh2) { achievements.push({ player_id: s.player_id, wallet: w, id, name: achCfg[id].name, coins: +achCfg[id].coins }); paidKey.add(w + '|' + id); }
  }
  // free weekly leaderboard: server-counted earnings since the week's snapshot
  // non-stakers also need a wallet with some PulseChain history, the same rule as achievements (stops throwaway wallets)
  const free: any[] = [];
  for (const s of snaps || []) {
    if (!eligible(s.player_id)) continue;
    const growth = (+(P.get(s.player_id)?.earned_total ?? 0) - +s.earned) * refBoost(refs.get(s.player_id) || 0);
    if (!(growth > 0) || !(await txsOk(s.player_id))) continue;
    free.push({ player_id: s.player_id, wallet: walletOfPlayer.get(s.player_id)!, growth });
  }
  // ranked: each league's entry fees, by server-counted earnings since entry
  const pots = await Promise.all(LG.map((_: any, i: number) => call(cfg.ranked_pool, SEL.leagueEntries + pad(season) + pad(i))));
  const leagues = LG.map((_: any, i: number) => ({ league: i, pool: pots[i], rows: (ents || []).filter((e: any) => +e.league === i)
    .map((e: any) => ({ player_id: e.player_id, wallet: String(e.wallet).toLowerCase(), growth: Math.max(0, +(P.get(e.player_id)?.earned_total ?? e.start_earned) - +e.start_earned) })) }));
  const rankedPool = pots.reduce((a: bigint, b: bigint) => a + b, 0n);

  // free money = pool balance − already promised − ranked entry fees not paid out yet (this week and later)
  const bal = await call(cfg.token, SEL.balanceOf + pad(cfg.ranked_pool));
  const committed = await call(cfg.ranked_pool, SEL.committed);
  let held = 0n; for (let s = season; s <= current; s++) held += await call(cfg.ranked_pool, SEL.entries + pad(s));
  const freeMoney = bal - committed - held > 0n ? bal - committed - held : 0n;
  const budget = freeMoney * BigInt(cfg.free_spend_pct ?? 20) / 100n;

  const r = computeWeek({ rate, leagues, rankedShares: (cfg.ranked_shares || [100]).map(Number), freePrizeCoins: +cfg.free_prize_coins,
    freeShares: (cfg.free_shares || [100]).map(Number), free, achievements, validators, validatorCoins: +cfg.validator_reward_coins, budget });
  const { root, proofs } = build(keccak_256, season, r.payouts.map(p => ({ player: p.wallet, amount: p.amount })));
  const G = (u: bigint) => fromUnits(u);
  if (r.payouts.length) {
    const { error } = await db.from('payouts').insert(r.payouts.map((p, i) => ({ season, wallet: p.wallet, player_id: p.player_id, amount_units: p.amount.toString(), amount_gpls: G(p.amount),
      parts: { ranked: p.parts.ranked && { league: LG[p.parts.ranked.league]?.name, rank: p.parts.ranked.rank, gpls: G(p.parts.ranked.units) }, free: p.parts.free && { rank: p.parts.free.rank, gpls: G(p.parts.free.units) },
        achievements: (p.parts.achievements || []).map(a => ({ id: a.id, name: a.name, gpls: G(a.units) })), validators: p.parts.validators && { count: p.parts.validators.count, gpls: G(p.parts.validators.units) } },
      proof: proofs[i] })));
    if (error) throw new Error(error.message);
  }
  if (r.paidAch.length) await db.from('achievements_paid').insert(r.paidAch.map(a => ({ player_id: a.player_id, ach_id: a.id, wallet: a.wallet, season, amount_gpls: +a.coins / rate })));
  for (const e of ents || []) await db.from('ranked_entries').update({ end_earned: +(P.get(e.player_id)?.earned_total ?? e.start_earned) }).eq('season', season).eq('player_id', e.player_id);
  await db.from('seasons').upsert({ id: season, starts_at: win.starts, ends_at: win.ends, prize_pool: G(rankedPool), merkle_root: root, entrants: (ents || []).length,
    total_units: r.total.toString(), free_gpls: G(r.freeUsed), closed_at: new Date().toISOString() });
  const pub = r.total > 0n ? await publishWeek(db, cfg, season, root, r.total) : { published: false, reason: 'nothing to pay' };
  return { season, ok: true, wallets: r.payouts.length, total_gpls: G(r.total), ranked_gpls: G(rankedPool), free_gpls: G(r.freeUsed),
    stakers: staker.size, achievements_paid: r.paidAch.length, achievements_waiting: r.achDeferred, root, ...pub };
}

async function publishWeek(db: any, cfg: any, season: number, root: string, total: bigint) {
  const deadline = Math.floor(Date.now() / 1000) + (cfg.ranked_claim_days || 30) * 86400;
  try {
    const tx = await publishFn(cfg.ranked_pool, season, root, total, deadline);
    const claimFrom = new Date(Date.now() + 86400e3).toISOString();   // the pool's veto window (24 h by default)
    await db.from('seasons').update({ publish_tx: tx, claim_from: claimFrom, publish_error: null }).eq('id', season);
    return { published: true, tx, claim_from: claimFrom };
  } catch (e) {
    const msg = String((e as Error).message || e).slice(0, 300);
    await db.from('seasons').update({ publish_error: msg }).eq('id', season);
    return { published: false, reason: msg };
  }
}
