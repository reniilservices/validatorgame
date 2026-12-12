import { db, users } from './rstub.mjs';
import { ethers } from '/home/claude/pooltest/node_modules/ethers/lib.esm/index.js';
import { build } from './merkle.mjs';
let handler; const ENV = { RANKED_ADMIN_KEY:'sekret', ALERT_WEBHOOK_URL:'https://hooks.example/alert' }; globalThis.Deno = { serve: h => { handler = h; }, env:{ get: k => ENV[k] ?? 'x' } };
const E = 10n**18n, DAY = 86400e3, POOL = '0x' + '55'.repeat(20), TOKEN = '0x' + '99'.repeat(20), GAME = '0x' + '77'.repeat(20);
const W = { u1:'0x' + 'a1'.repeat(20), u2:'0x' + 'a2'.repeat(20), u3:'0x' + 'a3'.repeat(20), u4:'0x' + 'a4'.repeat(20), u5:'0x' + 'a5'.repeat(20), u6:'0x' + 'a6'.repeat(20) };
const anchor = new Date(Date.now() - 9 * DAY); anchor.setUTCHours(0,0,0,0);
db.gpls_config = [{ id:1, token:TOKEN, checkout:GAME, coins_per_gpls:1000, ranked_pool:POOL, ranked_open:true, ranked_days:7, ranked_anchor:anchor.toISOString(),
  ranked_leagues:[{id:'bronze',name:'Bronze',coins:1e6},{id:'silver',name:'Silver',coins:8e6},{id:'gold',name:'Gold',coins:32e6}],
  ranked_shares:[30,20,12,9,7,6,5,4,4,3], ranked_claim_days:30, free_prize_coins:10e6, free_shares:[30,20,12,9,7,6,5,4,4,3], validator_reward_coins:1e5, validator_reward_max:10,
  achievements:{ rack_room:{name:'Open the Server Rack Room',coins:5e4}, data_hall:{name:'Build the Data Hall',coins:25e4}, campus:{name:'Build the Campus',coins:1e6}, outages_100:{name:'Survive 100 outages',coins:1e5},
    blocks_500:{name:'Propose 500 blocks',coins:1e5}, streak_7:{name:'Play 7 days in a row',coins:1e5}, real_node:{name:'Link a real PulseChain validator',coins:25e4} },
  free_spend_pct:20, min_account_days:7, min_active_days:3, min_stake_coins:1e5, min_wallet_txs:5 }];
const ago = d => new Date(Date.now() - d * DAY).toISOString();
db.players = [{ id:'u1', company_name:'Pink Racks', earned_total:40e6, created_at:ago(30) }, { id:'u2', company_name:'Austin Nodes', earned_total:120e6, created_at:ago(30) },
  { id:'u3', company_name:'Brand New Co', earned_total:50e6, created_at:ago(3) }, { id:'u4', company_name:'Bot Farm 17', earned_total:90e6, created_at:ago(30) },
  { id:'u5', company_name:'Staker Newbie', earned_total:21e6, created_at:ago(2) }, { id:'u6', company_name:'Fresh Wallet Co', earned_total:16e6, created_at:ago(30) }];
db.player_wallets = Object.entries(W).map(([player_id, address]) => ({ player_id, address }));
const day = n => new Date(anchor.getTime() + n * DAY).toISOString().slice(0, 10);
db.player_days = [...[0,1,2,3,4,5,6].map(n => ({ player_id:'u1', day:day(n) })), ...[1,3,5].map(n => ({ player_id:'u2', day:day(n) })),
  ...[0,1,2,3,4].map(n => ({ player_id:'u3', day:day(n) })), { player_id:'u4', day:day(2) }, { player_id:'u5', day:day(5) }, ...[2,3,4].map(n => ({ player_id:'u6', day:day(n) }))];
// server-checked progress (012): the bot's save CLAIMS era 3 and 999 outages, but the server only counted era 0
db.saves = [{ player_id:'u1', v_era:2, v_outages:120, v_proposed:40 }, { player_id:'u2', v_era:1, v_outages:0, v_proposed:0 }, { player_id:'u3', v_era:3, v_outages:0, v_proposed:0 },
  { player_id:'u4', v_era:0, v_outages:3, v_proposed:10 }, { player_id:'u5', v_era:1, v_outages:0, v_proposed:0 }, { player_id:'u6', v_era:1, v_outages:0, v_proposed:0 }];
db.week_snapshots = [{ season:1, player_id:'u1', earned:10e6 }, { season:1, player_id:'u2', earned:100e6 }, { season:1, player_id:'u3', earned:1e6 }, { season:1, player_id:'u4', earned:1e6 },
  { season:1, player_id:'u5', earned:1e6 }, { season:1, player_id:'u6', earned:1e6 }];
db.real_validators = [{ validator_index:101, player_id:'u2', status:'active_ongoing', slashed:false, healthy:true, effective_gwei:'32000000000000000' },
  { validator_index:102, player_id:'u2', status:'active_ongoing', slashed:false, healthy:true, effective_gwei:'32000000000000000' }];
db.ranked_entries = [{ season:1, league:2, player_id:'u1', wallet:W.u1, tx_hash:'t1', amount_gpls:32000, start_earned:10e6 }, { season:1, league:2, player_id:'u2', wallet:W.u2, tx_hash:'t2', amount_gpls:32000, start_earned:100e6 },
  { season:1, league:0, player_id:'u5', wallet:W.u5, tx_hash:'t5', amount_gpls:1000, start_earned:1e6 }, { season:1, league:0, player_id:'u6', wallet:W.u6, tx_hash:'t6', amount_gpls:1000, start_earned:1e6 }];
db.seasons = []; db.payouts = []; db.achievements_paid = [];
const chain = { league:{ '1-0':2000n*E, '1-2':64000n*E, '2-2':32000n*E }, entries:{ 1:66000n*E, 2:32000n*E }, committed:0n, bal:(66000n + 32000n + 50000n) * E,
  staked:{ [W.u5]:200n*E, [W.u1]:50n*E }, txs:{ [W.u1]:40, [W.u2]:12, [W.u3]:9, [W.u4]:0, [W.u5]:0, [W.u6]:1 } };
const pad = x => '0x' + BigInt(x).toString(16).padStart(64, '0');
const alerts = [];
globalThis.fetch = async (url, opt) => {
  if (/hooks\.example/.test(url)){ alerts.push(JSON.parse(opt.body).content); return { json: async () => ({}) }; }
  if (/beacon/.test(url)) return { json: async () => ({ data:[{ index:'101', status:'active_ongoing', validator:{ slashed:false, effective_balance:'32000000000000000' } },
    { index:'102', status:'active_ongoing', validator:{ slashed:true, effective_balance:'31000000000000000' } }] }) };
  const b = JSON.parse(opt.body);
  if (b.method === 'eth_getTransactionCount') return { json: async () => ({ result: pad(chain.txs[b.params[0]] || 0) }) };
  const d = b.params[0].data, sel = d.slice(0, 10), w1 = BigInt('0x' + (d.slice(10, 74) || '0')), w2 = d.length > 74 ? BigInt('0x' + d.slice(74, 138)) : 0n;
  const v = sel === '0xb30906d4' ? chain.entries[Number(w1)] || 0n : sel === '0xd8789de2' ? chain.league[`${w1}-${w2}`] || 0n : sel === '0x9b6b9664' ? chain.committed
    : sel === '0x70a08231' ? chain.bal : sel === '0xaf500ba3' ? chain.staked['0x' + d.slice(-40)] || 0n : 0n;
  return { json: async () => ({ result: pad(v) }) }; };
let pubs = [];
globalThis.__publish = async (pool, season, root, total) => { pubs.push({ season, root, total }); chain.committed += total; return '0x' + 'f'.repeat(64); };
await import('./fn.mjs');
const call = async (jwt, body, hdr = {}) => { const r = await handler(new Request('http://x', { method:'POST', headers:{ ...(jwt ? { Authorization:'Bearer ' + jwt } : {}), ...hdr }, body:JSON.stringify(body) })); return [r.status, await r.json()]; };
let [, r] = await call(null, { action:'close_due' }, { 'x-admin-key':'sekret' });
const s1 = r.results[0]; console.log(`week 1: ${s1.wallets} wallets, ${s1.total_gpls} GPLS (ranked ${s1.ranked_gpls}, free ${s1.free_gpls}), stakers ${s1.stakers}, achievements paid ${s1.achievements_paid}, published ${s1.published}`);
for (const p of db.payouts.sort((a, b) => a.player_id < b.player_id ? -1 : 1)) { const x = p.parts; console.log(`  ${p.player_id}: ${p.amount_gpls} =`, x.ranked ? `${x.ranked.league} #${x.ranked.rank} ${x.ranked.gpls}` : '', x.free ? `| free #${x.free.rank} ${x.free.gpls}` : '',
  x.achievements.length ? `| ach ${x.achievements.map(a => a.id).join(',')}` : '', x.validators ? `| validators ${x.validators.count}` : ''); }
console.log('  nothing for:', ['u3','u4'].filter(u => !db.payouts.some(p => p.player_id === u)).join(', '), '| u6 achievements (1 wallet tx):', db.achievements_paid.filter(a => a.player_id === 'u6').length);
const ex = build(b => ethers.getBytes(ethers.keccak256(b)), 1, db.payouts.map(p => ({ player:p.wallet, amount:BigInt(p.amount_units) })));
console.log('  tree matches contract format:', ex.root === db.seasons[0].merkle_root, '| total matches:', db.payouts.reduce((a, p) => a + BigInt(p.amount_units), 0n).toString() === db.seasons[0].total_units);
console.log('alert sent:', alerts.length, '→', (alerts[0] || '').split('\n').slice(0, 2).join(' / ').slice(0, 160));
users.j5 = { id:'u5', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W.u5 } }] };
[, r] = await call('j5', { action:'status' });
console.log('status u5:', JSON.stringify(r.me.eligible), '| leagues', r.leagues.map(l => `${l.name} ${l.fee_gpls} GPLS pot ${l.prize_units ? BigInt(l.prize_units)/E : 0}`).join(', '));
