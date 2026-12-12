// fake supabase-js for the ranked function
export const db = globalThis.__db ??= { gpls_config:[], players:[], ranked_entries:[], ranked_prizes:[], seasons:[] };
export const users = globalThis.__users ??= {};
class Q { constructor(t){ this.t=t; this.f=[]; this.one=false; this.lim=1e9; this.join=false; }
  select(cols=''){ this.join = /players\(net_worth\)/.test(cols); return this; }
  eq(c,v){ this.f.push(r => r[c]===v); return this; } in(c,vs){ this.f.push(r => vs.includes(r[c])); return this; }
  order(){ return this; } limit(n){ this.lim=n; return this; } maybeSingle(){ this.one=true; return this; }
  insert(row){ this.ins = Array.isArray(row) ? row : [row]; return this; } update(v){ this.upd=v; return this; } upsert(v){ this.ups=v; return this; }
  then(res){
    const T = db[this.t];
    if (this.ins){ if (this.ins.some(r => r.tx_hash && T.some(x => x.tx_hash === r.tx_hash))) return res({ error:{ message:'duplicate key' } });
      if (this.t === 'ranked_entries' && this.ins.some(r => T.some(x => x.season === r.season && x.player_id === r.player_id))) return res({ error:{ message:'duplicate key' } });
      T.push(...this.ins.map(r => ({ ...r }))); return res({ error:null }); }
    if (this.ups){ const i = T.findIndex(r => r.id === this.ups.id); if (i >= 0) T[i] = { ...T[i], ...this.ups }; else T.push({ ...this.ups }); return res({ error:null }); }
    let rows = T.filter(r => this.f.every(f => f(r)));
    if (this.upd){ rows.forEach(r => Object.assign(r, this.upd)); return res({ error:null }); }
    if (this.join) rows = rows.map(r => ({ ...r, players:{ net_worth:(db.players.find(p => p.id === r.player_id) || {}).net_worth } }));
    rows = rows.slice(0, this.lim);
    return res({ data: this.one ? (rows[0] || null) : rows, error:null }); } }
export function createClient(){ return {
  auth:{ getUser: async jwt => users[jwt] ? { data:{ user:users[jwt] }, error:null } : { data:{ user:null }, error:{ message:'bad jwt' } } },
  from: t => new Q(t),
  rpc: async (fn, a) => { if (fn !== 'ranked_board') return { data:null, error:{ message:'?' } };
    const b = db.ranked_entries.filter(e => e.season === a.p_season).map(e => { const p = db.players.find(x => x.id === e.player_id);
      return { company_name:p.company_name, growth:Math.max(0, (e.end_worth ?? p.net_worth) - e.start_worth) }; }).sort((x, y) => y.growth - x.growth);
    return { data:b.map((r, i) => ({ rank:i+1, ...r, entrants:b.length })), error:null }; } }; }
