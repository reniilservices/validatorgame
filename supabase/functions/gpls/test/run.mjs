import { db, users } from './stub.mjs';
let handler; globalThis.Deno = { serve: h => { handler = h; }, env:{ get: k => 'x' } };
const W = '0x' + 'ab'.repeat(20), T = '0x' + '77'.repeat(20), TOKEN = '0x' + '99'.repeat(20), OTHER = '0x' + '11'.repeat(20);
users.jwtW = { id:'u1', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:W } }] };
users.jwtG = { id:'u2', is_anonymous:true, app_metadata:{ provider:'anonymous' }, identities:[] };
users.jwtW2 = { id:'u3', app_metadata:{ provider:'web3' }, identities:[{ provider:'web3', identity_data:{ address:OTHER } }] };
const pad = a => '0x' + a.slice(2).padStart(64,'0');
const TRANSFER = '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
const log = (token, from, to, units) => ({ address:token, topics:[TRANSFER, pad(from), pad(to)], data:'0x' + units.toString(16).padStart(64,'0') });
const E = 10n**18n, receipts = {};
const h = n => '0x' + n.toString(16).padStart(64, '0');
receipts[h(1)] = { status:'0x1', blockNumber:'0x10', logs:[ log(TOKEN, W, T, 1000n*E) ] };                 // exact price
receipts[h(2)] = { status:'0x1', blockNumber:'0x11', logs:[ log(TOKEN, W, T, 999n*E) ] };                  // short
receipts[h(3)] = { status:'0x1', blockNumber:'0x12', logs:[ log(OTHER, W, T, 5000n*E) ] };                 // wrong token
receipts[h(4)] = { status:'0x1', blockNumber:'0x13', logs:[ log(TOKEN, OTHER, T, 5000n*E) ] };             // someone else's payment
receipts[h(5)] = { status:'0x0', blockNumber:'0x14', logs:[] };                                            // failed tx
receipts[h(6)] = { status:'0x1', blockNumber:'0x15', logs:[ log(TOKEN, W, T, 2000n*E), log(TOKEN, W, T, 500n*E + 5n*10n**17n) ] }; // 2500.5 split
receipts[h(7)] = { status:'0x1', blockNumber:'0x16', logs:[ log(TOKEN, W, OTHER, 5000n*E) ] };             // paid wrong address
globalThis.fetch = async (url, opt) => { const b = JSON.parse(opt.body); return { json: async () => ({ result: receipts[b.params[0]] ?? null }) }; };
await import('./fn.mjs');
const call = async (jwt, body) => { const r = await handler(new Request('http://x', { method:'POST', headers:{ Authorization:'Bearer '+jwt }, body:JSON.stringify(body) })); return [r.status, await r.json()]; };
const show = (label, [st, j]) => console.log(label.padEnd(34), st, j.ok, j.reason || j.granted || '', j.items ? j.items.map(i=>i.item_id).join(',') : '');
show('guest', await call('jwtG', { action:'verify', tx:h(1), item:'founder_pack' }));
show('not configured yet', await call('jwtW', { action:'verify', tx:h(1), item:'founder_pack' }));
db.gpls_config[0].token = TOKEN; db.gpls_config[0].treasury = T;
show('short payment', await call('jwtW', { action:'verify', tx:h(2), item:'founder_pack' }));
show('wrong token', await call('jwtW', { action:'verify', tx:h(3), item:'founder_pack' }));
show("someone else's transfer", await call('jwtW', { action:'verify', tx:h(4), item:'founder_pack' }));
show('failed tx', await call('jwtW', { action:'verify', tx:h(5), item:'founder_pack' }));
show('paid wrong address', await call('jwtW', { action:'verify', tx:h(7), item:'founder_pack' }));
show('not mined yet', await call('jwtW', { action:'verify', tx:h(99), item:'founder_pack' }));
show('valid payment', await call('jwtW', { action:'verify', tx:h(1), item:'founder_pack' }));
show('same tx again (same player)', await call('jwtW', { action:'verify', tx:h(1), item:'founder_pack' }));
show('same tx by another player', await call('jwtW2', { action:'verify', tx:h(1), item:'founder_pack' }));
db.gpls_purchases = db.gpls_purchases.filter(p => p.item_id !== 'crew_bunk');
show('decimal price, two transfers', await call('jwtW', { action:'verify', tx:h(6), item:'crew_bunk' }));
show('unknown item', await call('jwtW', { action:'verify', tx:h(6), item:'nope' }));
show('list', await call('jwtW', { action:'list' }));
console.log('recorded:', JSON.stringify(db.gpls_purchases.map(p => [p.item_id, p.amount_gpls, p.block])));
show('reuse tx for another item', await call('jwtW', { action:'verify', tx:h(1), item:'crew_bunk' }));
