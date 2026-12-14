// Works out one week's rewards. Pure: no database, no network, so it can be tested on its own.
//
// Ranked prizes come from that week's entry fees and are always paid in full.
// Free rewards (achievements, real-validator rewards, the free weekly prize pot) come from the pool's free money,
// capped at `budget` (a share of what's free). Achievements and validator rewards go first; achievements are paid in
// full or wait for a later week; validator rewards shrink to fit; the free prize pot gets what's left.
import { split } from './merkle.ts';

export const E18 = 10n ** 18n;
export const coinsToUnits = (coins: number, rate: number) => BigInt(Math.round(coins * 1e6)) * E18 / BigInt(Math.round(rate * 1e6));

export type Row = { player_id: string; wallet: string; growth: number };
export type Ach = { player_id: string; wallet: string; id: string; name: string; coins: number };
export type Vals = { player_id: string; wallet: string; count: number };
export type Part = { ranked?: { league: number; rank: number; units: bigint }; free?: { rank: number; units: bigint }; achievements?: { id: string; name: string; units: bigint }[]; validators?: { count: number; units: bigint } };

export type League = { league: number; pool: bigint; rows: Row[] };
export function computeWeek(o: {
  rate: number; leagues: League[]; rankedShares: number[];
  freePrizeCoins: number; freeShares: number[]; free: Row[];
  achievements: Ach[]; validators: Vals[]; validatorCoins: number; budget: bigint;
}) {
  const out = new Map<string, { player_id: string; wallet: string; amount: bigint; parts: Part }>();
  const add = (w: string, pid: string, amt: bigint, fn: (p: Part) => void) => {
    if (amt <= 0n) return;
    const k = w.toLowerCase(), e = out.get(k) || { player_id: pid, wallet: k, amount: 0n, parts: {} };
    e.amount += amt; fn(e.parts); out.set(k, e);
  };
  // 1) ranked: each league's entry fees go to that league's top N by earnings
  for (const L of o.leagues) {
    const ranked = [...L.rows].sort((a, b) => b.growth - a.growth);
    split(L.pool, o.rankedShares, ranked.length).forEach((u, i) => add(ranked[i].wallet, ranked[i].player_id, u, p => p.ranked = { league: L.league, rank: i + 1, units: u }));
  }

  // 2) free money, in priority order
  const start = o.budget > 0n ? o.budget : 0n;
  let left = start;
  const achUnits = o.achievements.map(a => ({ ...a, units: coinsToUnits(a.coins, o.rate) }));
  const achTotal = achUnits.reduce((s, a) => s + a.units, 0n);
  const paidAch: Ach[] = [];
  if (achTotal > 0n && achTotal <= left) {
    left -= achTotal;
    for (const a of achUnits) { add(a.wallet, a.player_id, a.units, p => (p.achievements ||= []).push({ id: a.id, name: a.name, units: a.units })); paidAch.push(a); }
  }
  const perVal = coinsToUnits(o.validatorCoins, o.rate);
  const valWant = o.validators.reduce((s, v) => s + perVal * BigInt(v.count), 0n);
  if (valWant > 0n && left > 0n) {
    const pay = valWant <= left ? valWant : left;
    for (const v of o.validators) { const u = perVal * BigInt(v.count) * pay / valWant; add(v.wallet, v.player_id, u, p => p.validators = { count: v.count, units: u }); }
    left -= pay;
  }
  const potWant = coinsToUnits(o.freePrizeCoins, o.rate), pot = potWant <= left ? potWant : left;
  const free = o.free.filter(r => r.growth > 0).sort((a, b) => b.growth - a.growth);
  split(pot, o.freeShares, free.length).forEach((u, i) => add(free[i].wallet, free[i].player_id, u, p => p.free = { rank: i + 1, units: u }));
  if (free.length) left -= pot;
  const payouts = [...out.values()].filter(p => p.amount > 0n);
  const total = payouts.reduce((s, p) => s + p.amount, 0n);
  return { payouts, total, freeUsed: start - left, paidAch, achDeferred: paidAch.length ? 0 : o.achievements.length };
}

// achievements earned, judged only from numbers the server checked itself (saves.v_era, v_outages, v_proposed; see 012)
export function earnedAchievements(v: { era: number; outages: number; proposed: number }, extra: { streak: number; realValidators: number; referrals?: number }) {
  const got: string[] = [];
  if (v.era >= 1) got.push('rack_room');
  if (v.era >= 2) got.push('data_hall');
  if (v.era >= 3) got.push('campus');
  if (v.outages >= 100) got.push('outages_100');
  if (v.proposed >= 500) got.push('blocks_500');
  if (extra.streak >= 7) got.push('streak_7');
  if (extra.realValidators >= 1) got.push('real_node');
  if ((extra.referrals || 0) >= 3) got.push('recruit_3');
  if ((extra.referrals || 0) >= 10) got.push('recruit_10');
  return got;
}
// weekly free-leaderboard multiplier from qualified referrals: +5% each, max +50% (same as public.ref_boost)
export const refBoost = (qualified: number) => 1 + Math.min(10, Math.max(0, qualified || 0)) * 0.05;
// longest run of consecutive days ending today or yesterday
export function streak(days: string[], today: string) {
  const set = new Set(days); const d = new Date(today + 'T00:00:00Z');
  if (!set.has(today)) d.setUTCDate(d.getUTCDate() - 1);
  let n = 0; while (set.has(d.toISOString().slice(0, 10))) { n++; d.setUTCDate(d.getUTCDate() - 1); }
  return n;
}
