-- 008: visit other companies' server rooms.
-- Each player publishes a small snapshot of their room (layout and looks only: no coins, stakes or wallet).
-- Anyone can read a room by player id. The client cleans every value again before drawing it.
alter table public.players add column if not exists room jsonb;
alter table public.players add column if not exists room_at timestamptz;

create or replace function public.publish_room(p_room jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if p_room is null or jsonb_typeof(p_room) <> 'object' then raise exception 'bad room'; end if;
  if octet_length(p_room::text) > 6000 then raise exception 'room too large'; end if;
  if jsonb_typeof(p_room->'nodes') is distinct from 'array' or jsonb_array_length(p_room->'nodes') > 60 then raise exception 'bad nodes'; end if;
  -- simple rate limit: one update every 20 seconds
  update public.players set room = p_room, room_at = now()
   where id = auth.uid() and (room_at is null or room_at < now() - interval '20 seconds');
end $$;
revoke all on function public.publish_room(jsonb) from public, anon;
grant execute on function public.publish_room(jsonb) to authenticated;

create or replace function public.get_room(p_id uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select room from public.players where id = p_id
$$;
revoke all on function public.get_room(uuid) from public;
grant execute on function public.get_room(uuid) to anon, authenticated;
