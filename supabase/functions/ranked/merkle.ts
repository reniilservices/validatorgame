// Merkle tree that matches OpenZeppelin's MerkleProof.verify (sorted pairs) and SeasonPrizePool's leaf:
//   leaf = keccak256(bytes.concat(keccak256(abi.encode(season, player, amount))))
// keccak is passed in so the same code runs in the Edge Function and in tests.
export type Keccak = (b: Uint8Array) => Uint8Array;
const hex = (b: Uint8Array) => '0x' + [...b].map(x => x.toString(16).padStart(2, '0')).join('');
const bytes = (h: string) => Uint8Array.from((h.replace(/^0x/, '').match(/../g) || []).map(x => parseInt(x, 16)));
const word = (v: bigint) => bytes(v.toString(16).padStart(64, '0'));
const cmp = (a: Uint8Array, b: Uint8Array) => { for (let i = 0; i < 32; i++) if (a[i] !== b[i]) return a[i] - b[i]; return 0; };
const cat = (...p: Uint8Array[]) => { const o = new Uint8Array(p.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of p) { o.set(x, i); i += x.length; } return o; };

export function leaf(keccak: Keccak, season: number, player: string, amount: bigint) {
  return keccak(keccak(cat(word(BigInt(season)), word(BigInt(player)), word(amount))));
}
const pair = (keccak: Keccak, a: Uint8Array, b: Uint8Array) => cmp(a, b) <= 0 ? keccak(cat(a, b)) : keccak(cat(b, a));

/** Build the tree; returns the root and a proof for every entry, in input order. */
export function build(keccak: Keccak, season: number, rows: { player: string; amount: bigint }[]) {
  const leaves = rows.map(r => leaf(keccak, season, r.player, r.amount));
  if (!leaves.length) return { root: '0x' + '0'.repeat(64), proofs: [] as string[][] };
  const layers: Uint8Array[][] = [leaves];
  while (layers[layers.length - 1].length > 1) {
    const prev = layers[layers.length - 1], next: Uint8Array[] = [];
    for (let i = 0; i < prev.length; i += 2) next.push(i + 1 < prev.length ? pair(keccak, prev[i], prev[i + 1]) : prev[i]);
    layers.push(next);
  }
  const proofs = leaves.map((_, idx) => {
    const p: string[] = []; let i = idx;
    for (let l = 0; l < layers.length - 1; l++) { const sib = i ^ 1; if (sib < layers[l].length) p.push(hex(layers[l][sib])); i >>= 1; }
    return p;
  });
  return { root: hex(layers[layers.length - 1][0]), proofs };
}

/** Split a pool between ranked players. Shares are percentages for 1st, 2nd, …; with fewer players the shares
 *  that are used are scaled up so the whole pool is paid out. Rounding dust goes to 1st place. */
export function split(pool: bigint, shares: number[], players: number) {
  const used = shares.slice(0, Math.max(0, players)).map(x => BigInt(Math.round(x * 100)));
  const sum = used.reduce((a, b) => a + b, 0n);
  if (!sum) return [] as bigint[];
  const out = used.map(s => pool * s / sum);
  out[0] += pool - out.reduce((a, b) => a + b, 0n);
  return out;
}
