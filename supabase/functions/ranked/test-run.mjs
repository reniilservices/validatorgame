import { db, users } from './rstub.mjs';
import { ethers } from '/home/claude/pooltest/node_modules/ethers/lib.esm/index.js';
import { build } from './merkle.mjs';
let handler; const ENV = { RANKED_ADMIN_KEY:'sekret' }; globalThis.Deno = { serve: h => { handler = h; }, env:{ get: k => ENV[k] ?? 'x' } };
const W = '0x' + 'ab'.repeat(20), W2 = '0x' + 'cd'.repeat(20), OTHER = '0x' + '11'.repeat(20), POOL = '0x' + '55'.repeat(20), E = 10n**18n;
users.j1 = { id:'u1', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W } }] };
users.j2 = { id:'u2', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W2 } }] };
users.jg = { id:'u9', is_anonymous:true, app_metadata:{ provider:'anonymous' }, identities:[] };
db.gpls_config.push({ id:1, token:'0x' + '99'.repeat(20), coins_per_gpls:1000, ranked_pool:null, ranked_open:true, ranked_fee_coins:32000000, ranked_days:7,
  ranked_anchor:new Date(Date.now() - 9*86400e3).toISOString(), ranked_shares:[30,20,12,9,7,6,5,4,4,3], ranked_claim_days:30 });   // now = season 2
db.players.push({ id:'u1', company_name:'Pink Racks', net_worth:50e6 }, { id:'u2', company_name:'Austin Nodes', net_worth:900e6 }, { id:'u3', company_name:'Lagos Night Shift', net_worth:20e6 });
const ENTERED = '0xd0dd2854ead3f00ed4d2a97d8efad0e6b6b93f2cdafa6da62bf260033728e8eb', pad = x => '0x' + BigInt(x).toString(16).padStart(64, '0');
const ev = (season, who, units, addr = POOL) => ({ address:addr, topics:[ENTERED, pad(season), pad(who)], data:pad(units) });
const h = n => '0x' + n.toString(16).padStart(64, '0'), receipts = {};
receipts[h(1)] = { status:'0x1', logs:[ev(2, W, 32000n*E)] };            // good
receipts[h(2)] = { status:'0x1', logs:[ev(2, W2, 31999n*E)] };           // short
receipts[h(3)] = { status:'0x1', logs:[ev(2, OTHER, 32000n*E)] };        // someone else's
receipts[h(4)] = { status:'0x1', logs:[ev(5, W2, 32000n*E)] };           // wrong season
receipts[h(5)] = { status:'0x1', logs:[ev(2, W2, 32000n*E, OTHER)] };    // wrong contract
receipts[h(6)] = { status:'0x0', logs:[] };                              // failed
receipts[h(7)] = { status:'0x1', logs:[ev(2, W2, 32000n*E)] };           // good for W2
let onchainEntries = { 1:96000n*E, 2:64000n*E };
globalThis.fetch = async (url, opt) => { const b = JSON.parse(opt.body);
  if (b.method === 'eth_getTransactionReceipt') return { json: async () => ({ result: receipts[b.params[0]] ?? null }) };
  if (b.method === 'eth_call') return { json: async () => ({ result: pad(onchainEntries[Number(BigInt('0x' + b.params[0].data.slice(10)))] || 0n) }) }; };
await import('./fn.mjs');
const call = async (jwt, body, hdr = {}) => { const r = await handler(new Request('http://x', { method:'POST', headers:{ ...(jwt ? { Authorization:'Bearer ' + jwt } : {}), ...hdr }, body:JSON.stringify(body) })); return [r.status, await r.json()]; };
const show = (l, [st, j]) => console.log(l.padEnd(30), st, j.ok, j.reason || '');
let [, s] = await call(null, { action:'status' }); console.log('status (public): season', s.season, '| fee', s.fee_gpls, 'GPLS | live', s.live);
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
show('W2 good entry', await call('j2', { action:'enter', tx:h(7) }));
console.log('start worth recorded:', db.ranked_entries.map(e => e.player_id + '=' + e.start_worth).join(', '));
db.players[0].net_worth = 80e6; db.players[1].net_worth = 910e6;   // Pink Racks grew 30M, Austin (big) grew 10M
[, s] = await call('j1', { action:'status' }); console.log('board:', s.board.map(b => `#${b.rank} ${b.company_name} +${b.growth/1e6}M`).join(' | '), '| pool', BigInt(s.prize_units)/E, '| me entered', s.me.entered);
// season 1 (already over) had three entrants
db.ranked_entries.push({ season:1, player_id:'u1', wallet:W, tx_hash:'a', amount_gpls:32000, start_worth:10e6 }, { season:1, player_id:'u2', wallet:W2, tx_hash:'b', amount_gpls:32000, start_worth:880e6 },
  { season:1, player_id:'u3', wallet:OTHER, tx_hash:'c', amount_gpls:32000, start_worth:5e6 });
show('close without key', await call(null, { action:'close', season:1 }));
show('close current season', await call(null, { action:'close', season:2 }, { 'x-admin-key':'sekret' }));
const [st, c] = await call(null, { action:'close', season:1 }, { 'x-admin-key':'sekret' }); console.log('close season 1:', st, c.ok, c.entrants, 'entrants', c.winners, 'winners', c.total_gpls, 'GPLS'); console.log('  ', c.next);
show('close again', await call(null, { action:'close', season:1 }, { 'x-admin-key':'sekret' }));
console.log('prizes:', db.ranked_prizes.map(p => `#${p.rank} ${p.player_id} ${p.amount_gpls}`).join(' | '));
// same tree with ethers' keccak must give the same root, so the contract accepts the proofs
const ex = build(b => ethers.getBytes(ethers.keccak256(b)), 1, db.ranked_prizes.map(p => ({ player:p.wallet, amount:BigInt(p.amount_units) })));
console.log('root matches ethers build:', ex.root === c.root, '| proofs match:', JSON.stringify(ex.proofs) === JSON.stringify(db.ranked_prizes.map(p => p.proof)));
[, s] = await call('j1', { action:'status' }); console.log('my prizes:', s.me.prizes.map(p => `season ${p.season} #${p.rank} ${p.amount_gpls}`).join(', '));
