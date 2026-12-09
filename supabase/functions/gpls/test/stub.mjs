// fake supabase-js: tiny in-memory tables
export const db = globalThis.__db ??= { gpls_config:[{ id:1, token:'', treasury:'' }], gpls_shop:[{ id:'founder_pack', price_gpls:1000, active:true }, { id:'crew_bunk', price_gpls:2500.5, active:true }], gpls_purchases:[] };
export const users = globalThis.__users ??= {};
class Q { constructor(t){ this.t=t; this.f=[]; this.one=false; }
  select(){ return this; } eq(c,v){ this.f.push(r => r[c]===v); return this; } maybeSingle(){ this.one=true; return this; }
  insert(row){ this.ins=row; return this; }
  then(res){ if (this.ins){ const dup = db[this.t].some(r => r.tx_hash===this.ins.tx_hash || (r.player_id===this.ins.player_id && r.item_id===this.ins.item_id));
      if (dup) return res({ error:{ message:'duplicate key value' } }); db[this.t].push(this.ins); return res({ error:null }); }
    const rows = db[this.t].filter(r => this.f.every(f => f(r))); return res({ data: this.one ? (rows[0]||null) : rows, error:null }); } }
export function createClient(){ return { auth:{ getUser: async jwt => users[jwt] ? { data:{ user:users[jwt] }, error:null } : { data:{ user:null }, error:{ message:'bad jwt' } } }, from: t => new Q(t) }; }
