import { db, users } from './rstub.mjs';
import { ethers } from '/home/claude/pooltest/node_modules/ethers/lib.esm/index.js';
import { build } from './merkle.mjs';
let handler; const ENV = { RANKED_ADMIN_KEY:'sekret' }; globalThis.Deno = { serve: h => { handler = h; }, env:{ get: k => ENV[k] ?? 'x' } };
const W = '0x' + 'ab'.repeat(20), W2 = '0x' + 'cd'.repeat(20), OTHER = '0x' + '11'.repeat(20), POOL = '0x' + '55'.repeat(20), E = 10n**18n;
Object.assign(db, { gpls_config:[], players:[], ranked_entries:[], seasons:[], payouts:[], week_snapshots:[], player_days:[], achievements_paid:[] });
users.j1 = { id:'u1', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W } }] };
users.j2 = { id:'u2', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W2 } }] };
users.jg = { id:'u9', is_anonymous:true, app_metadata:{ provider:'anonymous' }, identities:[] };
db.gpls_config.push({ id:1, token:'0x' + '99'.repeat(20), coins_per_gpls:1000, ranked_pool:null, ranked_open:true, ranked_leagues:[{id:'bronze',name:'Bronze',coins:1e6},{id:'silver',name:'Silver',coins:8e6},{id:'gold',name:'Gold',coins:32e6}], ranked_days:7,
  ranked_anchor:new Date(Date.now() - 9*86400e3).toISOString(), ranked_shares:[30,20,12,9,7,6,5,4,4,3], ranked_claim_days:30 });   // now = season 2
db.players.push({ id:'u1', company_name:'Pink Racks', earned_total:50e6 }, { id:'u2', company_name:'Austin Nodes', earned_total:900e6 }, { id:'u3', company_name:'Lagos Night Shift', earned_total:20e6 });
const ENTERED = '0x7e24ea5c7d24f9fcca904b36be360830154c2ff8ba0e98634d1826c53f6e06ab', pad = x => '0x' + BigInt(x).toString(16).padStart(64, '0');
const ev = (season, who, units, addr = POOL, league = 2) => ({ address:addr, topics:[ENTERED, pad(season), pad(who)], data:pad(units) + pad(league).slice(2) });
const h = n => '0x' + n.toString(16).padStart(64, '0'), receipts = {};
receipts[h(1)] = { status:'0x1', logs:[ev(2, W, 32000n*E)] };            // good
receipts[h(2)] = { status:'0x1', logs:[ev(2, W2, 31999n*E)] };           // short
receipts[h(3)] = { status:'0x1', logs:[ev(2, OTHER, 32000n*E)] };        // someone else's
receipts[h(4)] = { status:'0x1', logs:[ev(5, W2, 32000n*E)] };           // wrong season
receipts[h(5)] = { status:'0x1', logs:[ev(2, W2, 32000n*E, OTHER)] };    // wrong contract
receipts[h(6)] = { status:'0x0', logs:[] };                              // failed
receipts[h(7)] = { status:'0x1', logs:[ev(2, W2, 1000n*E, POOL, 0)] };     // W2 enters Bronze
receipts[h(8)] = { status:'0x1', logs:[ev(2, W2, 1000n*E, POOL, 2)] };     // Bronze money but claims Gold
receipts[h(9)] = { status:'0x1', logs:[ev(2, W2, 1000n*E, POOL, 7)] };     // unknown league
let onchainEntries = { 1:96000n*E, 2:64000n*E };
globalThis.fetch = async (url, opt) => { const b = JSON.parse(opt.body);
  if (b.method === 'eth_getTransactionReceipt') return { json: async () => ({ result: receipts[b.params[0]] ?? null }) };
  if (b.method === 'eth_call') return { json: async () => ({ result: pad(onchainEntries[Number(BigInt('0x' + b.params[0].data.slice(10)))] || 0n) }) }; };
await import('./fn.mjs');
const call = async (jwt, body, hdr = {}) => { const r = await handler(new Request('http://x', { method:'POST', headers:{ ...(jwt ? { Authorization:'Bearer ' + jwt } : {}), ...hdr }, body:JSON.stringify(body) })); return [r.status, await r.json()]; };
const show = (l, [st, j]) => console.log(l.padEnd(30), st, j.ok, j.reason || '');
let [, s] = await call(null, { action:'status' }); console.log('status (public): season', s.season, '| fees', s.leagues.map(l => l.fee_gpls).join(' / '), 'GPLS | live', s.live);
show('not set up yet', await call('j1', { action:'enter', tx:h(1) }));
db.gpls_config[0].ranked_pool = POOL;
show('guest', await call('jg', { action:'enter', tx:h(1) }));
show('short fee', await call('j2', { action:'enter', tx:h(2) }));
show("someone else's entry", await call('j2', { action:'enter', tx:h(3) }));
show('wrong season', await call('j2', { action:'enter', tx:h(4) }));
show('wrong contract', await call('j2', { action:'enter', tx:h(5) }));
show('failed tx', await call('j2', { action:'enter', tx:h(6) }));
show('pending tx', await call('j2', { action:'enter', tx:h(99) }));
show('good entry', await call('j1', { action:'enter', tx:h(1) }));
show('same tx again (retry)', await call('j1', { action:'enter', tx:h(1) }));
show('W2 reuses W1 tx', await call('j2', { action:'enter', tx:h(1) }));
show('W2 pays Bronze fee for Gold', await call('j2', { action:'enter', tx:h(8) }));
show('W2 unknown league', await call('j2', { action:'enter', tx:h(9) }));
show('W2 good Bronze entry', await call('j2', { action:'enter', tx:h(7) }));
console.log('entries:', db.ranked_entries.map(e => `${e.player_id} league ${e.league} from ${e.start_earned}`).join(', '));
db.players[0].earned_total = 80e6; db.players[1].earned_total = 910e6;   // Pink Racks grew 30M, Austin (big) grew 10M
[, s] = await call('j1', { action:'status' }); console.log('leagues:', s.leagues.map(l => `${l.name} (${l.fee_gpls} GPLS): ${l.board.map(b => b.company_name + ' +' + b.growth/1e6 + 'M').join(', ') || 'nobody'}`).join(' | '), '| me', s.me.league);
