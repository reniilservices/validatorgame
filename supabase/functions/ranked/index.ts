// Validator Tycoon — `ranked` Edge Function: weekly ranked seasons with a GPLS entry fee.
// Actions (POST JSON):
//   status            anyone: current season, entry fee, prize pool, standings; signed-in players also get their own entry and prizes
//   enter {tx}        signed-in wallet: checks the SeasonPrizePool `Entered` event on PulseChain and records the entry
//   close {season}    admin only (header x-admin-key = RANKED_ADMIN_KEY): ranks a finished season, splits its entry fees,
//                     builds the Merkle tree and stores each winner's proof. Then publish the root on-chain from the owner wallet.
import { createClient } from 'npm:@supabase/supabase-js@2';
import { keccak_256 } from 'npm:@noble/hashes@1.4.0/sha3';
import { build, split } from './merkle.ts';

const RPCS = ['https://rpc.pulsechain.com', 'https://pulsechain-rpc.publicnode.com'];
const ENTERED = '0xd0dd2854ead3f00ed4d2a97d8efad0e6b6b93f2cdafa6da62bf260033728e8eb';   // Entered(uint256,address,uint256)
const SEL_ENTRIES = '0xb30906d4';                                                         // entries(uint256)
const VSTAKE = 32_000_000;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-admin-key',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const E18 = 10n ** 18n;
const toUnits = (g: string | number) => { const [i, f = ''] = String(g).split('.'); return BigInt(i || '0') * E18 + BigInt((f + '0'.repeat(18)).slice(0, 18) || '0'); };
const fromUnits = (u: bigint) => { const s = u.toString().padStart(19, '0'); const f = s.slice(-18).replace(/0+$/, ''); return s.slice(0, -18) + (f ? '.' + f : ''); };
const pad = (n: bigint | number) => BigInt(n).toString(16).padStart(64, '0');
const topicAddr = (t: string) => '0x' + String(t || '').slice(-40).toLowerCase();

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
function walletOf(user: any): string | null {
  const web3 = user?.app_metadata?.provider === 'web3' || (user?.identities || []).some((i: any) => i.provider === 'web3');
  if (!web3 || user?.is_anonymous) return null;
  const m = JSON.stringify([user.identities, user.user_metadata, user.app_metadata]).match(/0x[0-9a-fA-F]{40}/);
  return m ? m[0].toLowerCase() : null;
}
// season n runs from anchor + (n-1)*days to anchor + n*days
function seasonAt(cfg: any, t = Date.now()) {
  const a = new Date(cfg.ranked_anchor).getTime(), len = (cfg.ranked_days || 7) * 86400e3;
  const n = Math.floor((t - a) / len) + 1;
  return { n, starts: new Date(a + (n - 1) * len).toISOString(), ends: new Date(a + n * len).toISOString() };
}
// fee is set in coins and converted at the fixed ratio (never from GPLS's market price)
const feeGpls = (cfg: any) => String(Math.ceil((+cfg.ranked_fee_coins || VSTAKE) / (+cfg.coins_per_gpls || 1000)));

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'POST only' }, 405);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  let body: any = {};
  try { body = await req.json(); } catch { /* empty */ }
  const { data: cfg } = await admin.from('gpls_config').select('token, coins_per_gpls, ranked_pool, ranked_open, ranked_fee_coins, ranked_days, ranked_anchor, ranked_shares, ranked_claim_days').eq('id', 1).maybeSingle();
  if (!cfg) return json({ ok: false, reason: 'Ranked seasons are not set up.' }, 409);
  const live = !!(cfg.token && cfg.ranked_pool && cfg.ranked_open);
  const cur = seasonAt(cfg), fee = feeGpls(cfg);

  // who is asking (optional for status)
  const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  let user: any = null;
  if (jwt) { const { data } = await admin.auth.getUser(jwt); user = data?.user || null; }
  const addr = user ? walletOf(user) : null;

  // ---------------------------------------------------------------- close (admin)
  if (body.action === 'close') {
    const key = Deno.env.get('RANKED_ADMIN_KEY');
    if (!key || req.headers.get('x-admin-key') !== key) return json({ ok: false, reason: 'Not allowed.' }, 403);
    const season = Math.floor(+body.season);
    if (!(season >= 1) || season >= cur.n) return json({ ok: false, reason: 'That season has not ended yet.' }, 409);
    const { data: done } = await admin.from('ranked_prizes').select('season').eq('season', season).limit(1);
    if (done?.length) return json({ ok: false, reason: 'Season already closed.' }, 409);
    const { data: ents } = await admin.from('ranked_entries').select('player_id, wallet, start_worth, players(net_worth)').eq('season', season);
    const rows = (ents || []).map((e: any) => ({ ...e, end: +(e.players?.net_worth ?? e.start_worth), growth: Math.max(0, +(e.players?.net_worth ?? 0) - +e.start_worth) }))
      .sort((a: any, b: any) => b.growth - a.growth);
    // prize money = entry fees paid into the contract for this season (read on-chain), plus any extra the admin adds from the pool
    const onchain = BigInt(await rpc('eth_call', [{ to: cfg.ranked_pool, data: SEL_ENTRIES + pad(season) }, 'latest']));
    const pool = onchain + (body.extra_gpls ? toUnits(body.extra_gpls) : 0n);
    const shares: number[] = Array.isArray(cfg.ranked_shares) ? cfg.ranked_shares.map(Number) : [100];
    const amounts = split(pool, shares, rows.length);
    const winners = amounts.map((amount, i) => ({ ...rows[i], amount })).filter(w => w.amount > 0n);
    const { root, proofs } = build(keccak_256, season, winners.map(w => ({ player: w.wallet, amount: w.amount })));
    for (const r of rows) await admin.from('ranked_entries').update({ end_worth: r.end }).eq('season', season).eq('player_id', r.player_id);
    if (winners.length) {
      const { error } = await admin.from('ranked_prizes').insert(winners.map((w, i) => ({ season, player_id: w.player_id, wallet: w.wallet, rank: i + 1,
        amount_units: w.amount.toString(), amount_gpls: fromUnits(w.amount), proof: proofs[i] })));
      if (error) return json({ ok: false, reason: error.message }, 500);
    }
    const s = seasonAt(cfg, new Date(cfg.ranked_anchor).getTime() + (season - 0.5) * (cfg.ranked_days || 7) * 86400e3);
    const deadline = Math.floor(Date.now() / 1000) + (cfg.ranked_claim_days || 30) * 86400;
    await admin.from('seasons').upsert({ id: season, starts_at: s.starts, ends_at: s.ends, prize_pool: fromUnits(pool), merkle_root: root,
      entrants: rows.length, total_units: pool.toString(), closed_at: new Date().toISOString() });
    return json({ ok: true, season, entrants: rows.length, winners: winners.length, total_gpls: fromUnits(pool), root, total_units: pool.toString(), claim_deadline: deadline,
      next: `From the pool owner wallet call publishSeason(${season}, ${root}, ${pool.toString()}, ${deadline}) on ${cfg.ranked_pool}.` });
  }

  // ---------------------------------------------------------------- enter
  if (body.action === 'enter') {
    if (!user) return json({ ok: false, reason: 'Sign in first.' }, 401);
    if (!addr) return json({ ok: false, reason: 'Sign in with a wallet to play ranked.' }, 403);
    if (!live) return json({ ok: false, reason: 'Ranked seasons open after GPLS launches.' }, 409);
    const tx = String(body.tx || '').toLowerCase();
    if (!/^0x[0-9a-f]{64}$/.test(tx)) return json({ ok: false, reason: 'Bad transaction hash.' }, 400);
    const { data: used } = await admin.from('ranked_entries').select('player_id, season').eq('tx_hash', tx).maybeSingle();
    if (used) return json({ ok: used.player_id === user.id, reason: used.player_id === user.id ? 'Already entered.' : 'That payment was already used.' }, used.player_id === user.id ? 200 : 409);
    let receipt: any;
    try { receipt = await rpc('eth_getTransactionReceipt', [tx]); } catch { return json({ ok: false, pending: true, reason: 'PulseChain is slow to answer. Retrying…' }, 202); }
    if (!receipt) return json({ ok: false, pending: true, reason: 'Waiting for the payment to confirm…' }, 202);
    if (receipt.status !== '0x1') return json({ ok: false, reason: 'That transaction failed on-chain.' }, 409);
    const log = (receipt.logs || []).find((l: any) => String(l.address).toLowerCase() === cfg.ranked_pool.toLowerCase() && l.topics?.[0] === ENTERED);
    if (!log) return json({ ok: false, reason: 'No ranked entry found in that transaction.' }, 409);
    const season = Number(BigInt(log.topics[1])), payer = topicAddr(log.topics[2]), paid = BigInt(log.data);
    if (payer !== addr) return json({ ok: false, reason: 'That entry was paid from a different wallet.' }, 409);
    // a payment for this season counts; one for a season that ended while it was confirming counts for the new season
    if (season !== cur.n && season !== cur.n - 1) return json({ ok: false, reason: `That entry was for season ${season}; the current season is ${cur.n}.` }, 409);
    if (paid < toUnits(fee)) return json({ ok: false, reason: `The entry fee is ${fee} GPLS.` }, 409);
    const { data: mine } = await admin.from('ranked_entries').select('season').eq('season', cur.n).eq('player_id', user.id).maybeSingle();
    if (mine) return json({ ok: false, reason: 'You are already in this season.' }, 409);
    const { data: p } = await admin.from('players').select('net_worth').eq('id', user.id).maybeSingle();
    const { error } = await admin.from('ranked_entries').insert({ season: cur.n, player_id: user.id, wallet: addr, tx_hash: tx, amount_gpls: fromUnits(paid), start_worth: +(p?.net_worth || 0) });
    if (error) return json({ ok: false, reason: error.message }, 500);
    return json({ ok: true, season: cur.n });
  }

  // ---------------------------------------------------------------- status
  const [{ data: board }, poolUnits] = await Promise.all([
    admin.rpc('ranked_board', { p_season: cur.n, p_limit: 20 }),
    cfg.ranked_pool ? rpc('eth_call', [{ to: cfg.ranked_pool, data: SEL_ENTRIES + pad(cur.n) }, 'latest']).then((x: string) => BigInt(x)).catch(() => null) : Promise.resolve(null),
  ]);
  let me: any = null;
  if (user) {
    const [{ data: ent }, { data: prizes }] = await Promise.all([
      admin.from('ranked_entries').select('season, start_worth').eq('season', cur.n).eq('player_id', user.id).maybeSingle(),
      admin.from('ranked_prizes').select('season, rank, amount_units, amount_gpls, proof, wallet').eq('player_id', user.id).order('season', { ascending: false }).limit(20),
    ]);
    const { data: seasons } = await admin.from('seasons').select('id, closed_at').in('id', (prizes || []).map((p: any) => p.season));
    me = { wallet: addr, entered: !!ent, start_worth: ent ? +ent.start_worth : null,
      prizes: (prizes || []).map((p: any) => ({ ...p, closed: !!(seasons || []).find((s: any) => s.id === p.season)?.closed_at })) };
  }
  return json({ ok: true, live, season: cur.n, starts_at: cur.starts, ends_at: cur.ends, fee_gpls: fee, pool: cfg.ranked_pool || null,
    prize_units: poolUnits == null ? null : poolUnits.toString(), shares: cfg.ranked_shares, board: board || [], me });
});
