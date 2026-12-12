import { db, users } from './rstub.mjs';
import { ethers } from '/home/claude/pooltest/node_modules/ethers/lib.esm/index.js';
import { build } from './merkle.mjs';
let handler; const ENV = { RANKED_ADMIN_KEY:'sekret' }; globalThis.Deno = { serve: h => { handler = h; }, env:{ get: k => ENV[k] ?? 'x' } };
const E = 10n**18n, DAY = 86400e3, POOL = '0x' + '55'.repeat(20), TOKEN = '0x' + '99'.repeat(20);
const W = { u1:'0x' + 'a1'.repeat(20), u2:'0x' + 'a2'.repeat(20), u3:'0x' + 'a3'.repeat(20), u4:'0x' + 'a4'.repeat(20) };
const anchor = new Date(Date.now() - 9 * DAY); anchor.setUTCHours(0,0,0,0);
db.gpls_config = [{ id:1, token:TOKEN, coins_per_gpls:1000, ranked_pool:POOL, ranked_open:true, ranked_fee_coins:32e6, ranked_days:7, ranked_anchor:anchor.toISOString(),
  ranked_shares:[30,20,12,9,7,6,5,4,4,3], ranked_claim_days:30, free_prize_coins:10e6, free_shares:[30,20,12,9,7,6,5,4,4,3], validator_reward_coins:1e5, validator_reward_max:10,
  achievements:{ rack_room:{name:'Open the Server Rack Room',coins:5e4}, data_hall:{name:'Build the Data Hall',coins:25e4}, campus:{name:'Build the Campus',coins:1e6}, outages_100:{name:'Survive 100 outages',coins:1e5},
    blocks_500:{name:'Propose 500 blocks',coins:1e5}, streak_7:{name:'Play 7 days in a row',coins:1e5}, real_node:{name:'Link a real PulseChain validator',coins:25e4} },
  free_spend_pct:20, min_account_days:7, min_active_days:3 }];
const ago = d => new Date(Date.now() - d * DAY).toISOString();
db.players = [{ id:'u1', company_name:'Pink Racks', net_worth:40e6, created_at:ago(30) }, { id:'u2', company_name:'Austin Nodes', net_worth:120e6, created_at:ago(30) },
  { id:'u3', company_name:'Brand New Co', net_worth:50e6, created_at:ago(3) }, { id:'u4', company_name:'Bot Farm 17', net_worth:90e6, created_at:ago(30) }];
db.player_wallets = Object.entries(W).map(([player_id, address]) => ({ player_id, address }));
const day = n => new Date(anchor.getTime() + n * DAY).toISOString().slice(0, 10);    // season 1 = days 0..6
db.player_days = [...[0,1,2,3,4,5,6].map(n => ({ player_id:'u1', day:day(n) })), ...[1,3,5].map(n => ({ player_id:'u2', day:day(n) })),
  ...[0,1,2,3,4].map(n => ({ player_id:'u3', day:day(n) })), { player_id:'u4', day:day(2) }];
db.saves = [{ player_id:'u1', state:{ era:2, stats:{ outagesSurvived:120, proposed:40 } } }, { player_id:'u2', state:{ era:1, stats:{} } },
  { player_id:'u3', state:{ era:3, stats:{} } }, { player_id:'u4', state:{ era:3, stats:{ outagesSurvived:999, proposed:9999 } } }];
db.week_snapshots = [{ season:1, player_id:'u1', net_worth:10e6 }, { season:1, player_id:'u2', net_worth:100e6 }, { season:1, player_id:'u3', net_worth:1e6 }, { season:1, player_id:'u4', net_worth:1e6 }];
db.real_validators = [{ validator_index:101, player_id:'u2', status:'active_ongoing', slashed:false, healthy:true, effective_gwei:'32000000000000000' },
  { validator_index:102, player_id:'u2', status:'active_ongoing', slashed:false, healthy:true, effective_gwei:'32000000000000000' }];
db.ranked_entries = [{ season:1, player_id:'u1', wallet:W.u1, tx_hash:'t1', amount_gpls:32000, start_worth:10e6 }, { season:1, player_id:'u2', wallet:W.u2, tx_hash:'t2', amount_gpls:32000, start_worth:100e6 }];
db.seasons = []; db.payouts = []; db.achievements_paid = [];
const chain = { entries:{ 1:64000n*E, 2:32000n*E }, committed:0n, bal:(64000n + 32000n + 50000n) * E };
const pad = x => '0x' + BigInt(x).toString(16).padStart(64, '0');
globalThis.fetch = async (url, opt) => {
  if (/beacon/.test(url)) return { json: async () => ({ data:[{ index:'101', status:'active_ongoing', validator:{ slashed:false, effective_balance:'32000000000000000' } },
    { index:'102', status:'active_ongoing', validator:{ slashed:true, effective_balance:'31000000000000000' } }] }) };
  const b = JSON.parse(opt.body), d = b.params[0].data, sel = d.slice(0, 10);
  const v = sel === '0xb30906d4' ? chain.entries[Number(BigInt('0x' + d.slice(10)))] || 0n : sel === '0x9b6b9664' ? chain.committed : sel === '0x70a08231' ? chain.bal : 0n;
  return { json: async () => ({ result: pad(v) }) }; };
let pubs = [], failNext = true;
globalThis.__publish = async (pool, season, root, total, deadline) => { if (failNext){ failNext = false; throw new Error('RPC timeout'); } pubs.push({ pool, season, root, total }); chain.committed += total; return '0x' + 'f'.repeat(64); };
await import('./fn.mjs');
const call = async (jwt, body, hdr = {}) => { const r = await handler(new Request('http://x', { method:'POST', headers:{ ...(jwt ? { Authorization:'Bearer ' + jwt } : {}), ...hdr }, body:JSON.stringify(body) })); return [r.status, await r.json()]; };
const ADM = { 'x-admin-key':'sekret' };
console.log('no key:', (await call(null, { action:'close_due' }))[0]);
let [, r] = await call(null, { action:'close_due' }, ADM);
const s1 = r.results[0]; console.log(`week 1 closed: ${s1.wallets} wallets, total ${s1.total_gpls} GPLS (ranked ${s1.ranked_gpls}, free ${s1.free_gpls}), achievements paid ${s1.achievements_paid}; published: ${s1.published} (${s1.reason || ''})`);
for (const p of db.payouts) { const x = p.parts; console.log(`  ${p.player_id}: ${p.amount_gpls} GPLS =`, x.ranked ? `ranked #${x.ranked.rank} ${x.ranked.gpls}` : '', x.free ? `| free #${x.free.rank} ${x.free.gpls}` : '',
  x.achievements.length ? `| achievements ${x.achievements.map(a => a.id + ' ' + a.gpls).join(', ')}` : '', x.validators ? `| validators ${x.validators.count} → ${x.validators.gpls}` : ''); }
console.log('  not paid (new account / bot):', ['u3','u4'].filter(u => !db.payouts.some(p => p.player_id === u)).join(', '));
const ex = build(b => ethers.getBytes(ethers.keccak256(b)), 1, db.payouts.map(p => ({ player:p.wallet, amount:BigInt(p.amount_units) })));
console.log('  root matches ethers:', ex.root === db.seasons[0].merkle_root, '| sum of payouts = published total:', db.payouts.reduce((a, p) => a + BigInt(p.amount_units), 0n).toString() === db.seasons[0].total_units);
[, r] = await call(null, { action:'close_due' }, ADM);
console.log('next run: retried publish →', r.results.map(x => `season ${x.season} ${x.retry ? 'retry ' : ''}${x.published ?? x.ok} ${x.reason || ''}`).join(' | '), '| on-chain publishes:', pubs.length, 'total', pubs[0] && ethers.formatEther(pubs[0].total));
[, r] = await call(null, { action:'close_due' }, ADM); console.log('third run (nothing to do):', JSON.stringify(r.results));
console.log('snapshots for week 2:', db.week_snapshots.filter(w => w.season === 2).length, 'wallet players');
users.j1 = { id:'u1', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W.u1 } }] };
[, r] = await call('j1', { action:'status' });
console.log('status for u1: eligible', JSON.stringify(r.me.eligible), '| payouts', r.me.payouts.map(p => `week ${p.season}: ${p.amount_gpls} published ${p.published}`).join(), '| free pot', r.free.prize_gpls, 'GPLS | achievements listed', r.free.achievements.length);
// week 2 with an empty free pool: achievements wait, ranked still paid
chain.bal = chain.committed + 32000n * E; db.gpls_config[0].ranked_anchor = new Date(anchor.getTime() - 7 * DAY).toISOString();
db.ranked_entries.push({ season:2, player_id:'u1', wallet:W.u1, tx_hash:'t3', amount_gpls:32000, start_worth:40e6 }); db.player_days.push(...[7,8,9].map(n => ({ player_id:'u2', day:day(n) })));
db.saves[1].state = { era:2, stats:{} };
// shift: pretend a week passed by moving the anchor back; season numbers move by one, so week 2 is now closeable as season "2"
[, r] = await call(null, { action:'close', season:2 }, ADM); const s2 = r.results[0];
console.log(`week 2 with no free money: total ${s2.total_gpls} (ranked ${s2.ranked_gpls}, free ${s2.free_gpls}), achievements waiting ${s2.achievements_waiting}`);
