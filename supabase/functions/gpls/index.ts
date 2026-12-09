// Validator Tycoon — `gpls` Edge Function.
// Grants a GPLS shop item only after checking PulseChain: the player's transaction must have succeeded and contain an ERC-20
// Transfer of the GPLS token from the player's signed-in wallet to the treasury, for at least the item's price.
// Each transaction can be used once. Actions: verify {tx, item} · list
import { createClient } from 'npm:@supabase/supabase-js@2';

const RPCS = ['https://rpc.pulsechain.com', 'https://pulsechain-rpc.publicnode.com'];
const TRANSFER = '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';
const PURCHASE = '0x9b429a8fe2296e0c55b003fb026b35c55fc68cea615f6fb9d533ec800634dd4b';   // GplsGame Purchase(address,bytes32,uint256,uint256)
const itemTopic = (id: string) => '0x' + [...new TextEncoder().encode(id)].map(b => b.toString(16).padStart(2, '0')).join('').padEnd(64, '0');
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });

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
const topicAddr = (t: string) => '0x' + String(t || '').slice(-40).toLowerCase();
const toUnits = (gpls: string | number) => {           // decimal GPLS -> 18-decimal units, exact
  const [i, f = ''] = String(gpls).split('.');
  return BigInt(i || '0') * 10n ** 18n + BigInt((f + '0'.repeat(18)).slice(0, 18) || '0');
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ ok: false, reason: 'POST only' }, 405);
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
  const { data: ud, error: ue } = await admin.auth.getUser(jwt);
  if (ue || !ud?.user) return json({ ok: false, reason: 'Sign in first.' }, 401);
  const user = ud.user, addr = walletOf(user);
  if (!addr) return json({ ok: false, reason: 'Sign in with a wallet to use GPLS.' }, 403);

  let body: any = {};
  try { body = await req.json(); } catch { /* empty */ }
  const owned = async () => ((await admin.from('gpls_purchases').select('item_id, tx_hash, coins_granted, created_at').eq('player_id', user.id)).data || []);
  // one-time items can only be bought once; coin packs and boosts can be bought again

  if (body.action !== 'verify') return json({ ok: true, items: await owned() });

  const tx = String(body.tx || '').toLowerCase(), itemId = String(body.item || '');
  if (!/^0x[0-9a-f]{64}$/.test(tx)) return json({ ok: false, reason: 'Bad transaction hash.' }, 400);
  const [{ data: cfg }, { data: item }, { data: used }] = await Promise.all([
    admin.from('gpls_config').select('token, treasury, checkout, shop_open, coins_per_gpls').eq('id', 1).maybeSingle(),
    admin.from('gpls_shop').select('id, price_gpls, active, kind').eq('id', itemId).maybeSingle(),
    admin.from('gpls_purchases').select('player_id, item_id').eq('tx_hash', tx).maybeSingle(),
  ]);
  if (!cfg?.token || !cfg?.treasury) return json({ ok: false, reason: 'GPLS payments are not switched on yet.' }, 409);
  if (!item || !item.active) return json({ ok: false, reason: 'That item is not for sale.' }, 404);
  // a payment made before the shop opened is still honoured if it is verified later; new sales need the shop open
  if (!cfg.shop_open && !used) return json({ ok: false, reason: 'The GPLS shop opens after GPLS launches.' }, 409);
  if (!used && (item.kind ?? 'item') === 'item' && (await owned()).some(r => r.item_id === item.id))
    return json({ ok: false, reason: 'You already own that item.', items: await owned() }, 409);
  if (used) {
    const same = used.player_id === user.id && used.item_id === itemId;   // a retry of the same purchase
    return json({ ok: same, reason: same ? 'Already counted.' : 'That payment was already used.', items: await owned() }, same ? 200 : 409);
  }

  let receipt: any;
  try { receipt = await rpc('eth_getTransactionReceipt', [tx]); } catch { return json({ ok: false, pending: true, reason: 'PulseChain is slow to answer. Retrying…' }, 202); }
  if (!receipt) return json({ ok: false, pending: true, reason: 'Waiting for the payment to confirm…' }, 202);
  if (receipt.status !== '0x1') return json({ ok: false, reason: 'That transaction failed on-chain. No GPLS was spent.' }, 400);

  const need = toUnits(item.price_gpls);
  // Via the GplsGame checkout contract (burn share + treasury share, one Purchase event per item),
  // or a plain GPLS transfer to the treasury when no checkout contract is configured.
  const logs = receipt.logs || [];
  const paid = cfg.checkout
    ? logs.filter((l: any) => String(l.address).toLowerCase() === cfg.checkout && l.topics?.[0] === PURCHASE &&
        topicAddr(l.topics[1]) === addr && String(l.topics[2]).toLowerCase() === itemTopic(item.id))
      .reduce((a: bigint, l: any) => a + BigInt('0x' + String(l.data).slice(2, 66)), 0n)
    : logs.filter((l: any) => String(l.address).toLowerCase() === cfg.token && l.topics?.[0] === TRANSFER &&
        topicAddr(l.topics[1]) === addr && topicAddr(l.topics[2]) === cfg.treasury)
      .reduce((a: bigint, l: any) => a + BigInt(l.data), 0n);
  if (paid < need) return json({ ok: false, reason: paid === 0n ? (cfg.checkout ? 'No GPLS purchase of that item from your wallet in that transaction.' : 'No GPLS transfer from your wallet to the treasury in that transaction.') : 'The payment was less than the price.' }, 400);

  const paidGpls = Number(paid / 10n ** 12n) / 1e6;
  const coins = (item.kind ?? 'item') === 'coins' ? Math.floor(paidGpls * Number(cfg.coins_per_gpls || 1)) : 0;
  const { error } = await admin.from('gpls_purchases').insert({
    tx_hash: tx, player_id: user.id, item_id: item.id, amount_gpls: paidGpls.toString(), block: parseInt(receipt.blockNumber, 16), coins_granted: coins,
  });
  if (error) return json({ ok: false, reason: /unique|duplicate/i.test(error.message) ? 'You already own that item.' : 'Could not record the purchase.' }, 409);
  return json({ ok: true, granted: item.id, items: await owned() });
});
