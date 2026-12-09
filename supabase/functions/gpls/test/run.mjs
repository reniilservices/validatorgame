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
// ---- checkout-contract mode
const CHK = '0x' + '5c'.repeat(20), PUR = '0xe77cbc13e5c997e7e50f7bcc53ab26c0ad8be2382c137a6464d4fb30097f4363';
const itemT = id => '0x' + Buffer.from(id).toString('hex').padEnd(64, '0');
const plog = (who, id, units, burned) => ({ address:CHK, topics:[PUR, pad(who), itemT(id)], data:'0x' + units.toString(16).padStart(64,'0') + burned.toString(16).padStart(64,'0') });
db.gpls_config[0].checkout = CHK; db.gpls_shop.push({ id:'ceo_suzie', price_gpls:1500, active:true }, { id:'ceo_joe', price_gpls:1500, active:true });
receipts[h(20)] = { status:'0x1', blockNumber:'0x20', logs:[ plog(W, 'ceo_suzie', 1500n*E, 375n*E) ] };
receipts[h(21)] = { status:'0x1', blockNumber:'0x21', logs:[ plog(W, 'ceo_joe', 1499n*E, 0n) ] };
receipts[h(22)] = { status:'0x1', blockNumber:'0x22', logs:[ plog(OTHER, 'ceo_joe', 1500n*E, 0n) ] };
receipts[h(23)] = { status:'0x1', blockNumber:'0x23', logs:[ plog(W, 'ceo_suzie', 1500n*E, 0n) ] };
receipts[h(24)] = { status:'0x1', blockNumber:'0x24', logs:[ log(TOKEN, W, T, 5000n*E) ] };     // plain transfer no longer accepted in checkout mode
show('checkout: valid CEO purchase', await call('jwtW', { action:'verify', tx:h(20), item:'ceo_suzie' }));
show('checkout: short', await call('jwtW', { action:'verify', tx:h(21), item:'ceo_joe' }));
show("checkout: other player's", await call('jwtW', { action:'verify', tx:h(22), item:'ceo_joe' }));
show('checkout: event for other item', await call('jwtW', { action:'verify', tx:h(23), item:'ceo_joe' }));
show('checkout: plain transfer', await call('jwtW', { action:'verify', tx:h(24), item:'ceo_joe' }));
// ---- repeatable coin packs (plain-transfer mode)
db.gpls_config[0].checkout = '';
receipts[h(30)] = { status:'0x1', blockNumber:'0x30', logs:[ log(TOKEN, W, T, 500n*E) ] };
receipts[h(31)] = { status:'0x1', blockNumber:'0x31', logs:[ log(TOKEN, W, T, 500n*E) ] };
receipts[h(32)] = { status:'0x1', blockNumber:'0x32', logs:[ log(TOKEN, W, T, 1000n*E) ] };
show('buy coins #1 (500 GPLS @2)', await call('jwtW', { action:'verify', tx:h(30), item:'coins' }));
show('buy coins #2 (repeat ok)', await call('jwtW', { action:'verify', tx:h(31), item:'coins' }));
console.log('coins granted:', JSON.stringify(db.gpls_purchases.filter(p=>p.item_id==='coins').map(p=>p.coins_granted)));
db.gpls_config[0].shop_open = false;
receipts[h(33)] = { status:'0x1', blockNumber:'0x33', logs:[ log(TOKEN, W, T, 800n*E) ] };
show('shop closed: new sale refused', await call('jwtW', { action:'verify', tx:h(33), item:'coins' }));
show('founder pack again (one-time)', await call('jwtW', { action:'verify', tx:h(32), item:'founder_pack' }));
