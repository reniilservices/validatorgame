// fake supabase-js for the ranked function
export const db = globalThis.__db ??= {};
const T = t => (db[t] ??= []);
export const users = globalThis.__users ??= {};
class Q { constructor(t){ this.t=t; this.f=[]; this.one=false; this.lim=1e9; }
  select(){ return this; }
  eq(c,v){ this.f.push(r => r[c]===v); return this; } in(c,vs){ this.f.push(r => vs.includes(r[c])); return this; } gte(c,v){ this.f.push(r => String(r[c]) >= String(v)); return this; }
  order(c, o = {}){ this.ord = [c, o.ascending !== false]; return this; } limit(n){ this.lim=n; return this; } maybeSingle(){ this.one=true; return this; }
  insert(row){ this.ins = Array.isArray(row) ? row : [row]; return this; } update(v){ this.upd=v; return this; } upsert(v){ this.ups=v; return this; }
  then(res){
    const rows0 = T(this.t);
    if (this.ins){ if (this.ins.some(r => r.tx_hash && rows0.some(x => x.tx_hash === r.tx_hash))) return res({ error:{ message:'duplicate key' } });
      rows0.push(...this.ins.map(r => ({ ...r }))); return res({ error:null }); }
    if (this.ups){ const i = rows0.findIndex(r => r.id === this.ups.id); if (i >= 0) rows0[i] = { ...rows0[i], ...this.ups }; else rows0.push({ ...this.ups }); return res({ error:null }); }
    let rows = rows0.filter(r => this.f.every(f => f(r)));
    if (this.upd){ rows.forEach(r => Object.assign(r, this.upd)); return res({ error:null }); }
    if (this.ord){ const [c, asc] = this.ord; rows = [...rows].sort((a, b) => (a[c] > b[c] ? 1 : -1) * (asc ? 1 : -1)); }
    rows = rows.slice(0, this.lim);
    return res({ data: this.one ? (rows[0] || null) : rows, error:null }); } }
export function createClient(){ return {
  auth:{ getUser: async jwt => users[jwt] ? { data:{ user:users[jwt] }, error:null } : { data:{ user:null }, error:{ message:'bad jwt' } } },
  from: t => new Q(t),
  rpc: async (fn, a) => {
    if (fn === 'ranked_board'){ const b = T('ranked_entries').filter(e => e.season === a.p_season && (e.league ?? 2) === a.p_league).map(e => { const p = T('players').find(x => x.id === e.player_id);
      return { company_name:p.company_name, growth:Math.max(0, (e.end_earned ?? p.earned_total) - e.start_earned) }; }).sort((x, y) => y.growth - x.growth);
      return { data:b.map((r, i) => ({ rank:i+1, ...r, entrants:b.length })), error:null }; }
    if (fn === 'free_board'){ const b = T('week_snapshots').filter(w => w.season === a.p_season).map(w => { const p = T('players').find(x => x.id === w.player_id);
      return { company_name:p.company_name, growth:Math.max(0, p.earned_total - w.earned) }; }).sort((x, y) => y.growth - x.growth);
      return { data:b.map((r, i) => ({ rank:i+1, ...r })), error:null }; }
    return { data:null, error:{ message:'?' } }; } }; }
