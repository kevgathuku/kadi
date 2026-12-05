-- Mirror of the migration applied to Supabase as `kadi_referee_start`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- First referee functions: create_game / join_game / start_game.
-- All SECURITY DEFINER: they bypass RLS and authorize via auth.uid() themselves.
-- Clients hold no direct write path (no insert/update/delete policies exist).
-- Hidden deck pile lives in game_secrets, which has NO select policy:
-- only these functions (and service_role) can read it.

create table game_secrets (
  game_id bigint primary key references games (id) on delete cascade,
  pile text[] not null default '{}'
);
alter table game_secrets enable row level security;
-- Deliberately no policies: unreadable by anon/authenticated, writable only
-- via referee functions running as definer.

-- Full 52-card deck, server-shuffled. Cards are 'RS' strings ('AS', '10H').
create or replace function shuffled_deck()
returns text[] language sql security definer set search_path = public as $$
  select array_agg(card order by random())
    from (select r || s as card
            from (values ('S'),('H'),('D'),('C')) suits(s)
            cross join (values ('A'),('2'),('3'),('4'),('5'),('6'),('7'),
                               ('8'),('9'),('10'),('J'),('Q'),('K')) ranks(r)
         ) d;
$$;

create or replace function next_seq(p_game_id bigint)
returns integer language sql security definer set search_path = public as $$
  select coalesce(max(sequence_number), 0) + 1 from game_events where game_id = p_game_id;
$$;

-- Create a game; caller becomes seat 0. Appends 'game-created' (seq 1).
create or replace function create_game(p_short_code text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_game_id bigint;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  insert into games (short_code) values (p_short_code) returning id into v_game_id;
  insert into game_players (game_id, player_id, seat)
    values (v_game_id, auth.uid(), 0);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (v_game_id, 1, 'evt_' || v_game_id || '_1', 'game-created',
            jsonb_build_object('creator', auth.uid()));
  update games set state_sequence = 1 where id = v_game_id;
  return v_game_id;
end $$;

-- Join by short code; lobby games only. Appends 'player-joined'.
create or replace function join_game(p_short_code text)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  v_game_id bigint; v_status text; v_seat integer; v_seq integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select id, status into v_game_id, v_status from games
   where short_code = p_short_code for update;
  if not found then raise exception 'game not found'; end if;
  if v_status <> 'lobby' then raise exception 'game already started'; end if;
  if exists (select 1 from game_players
              where game_id = v_game_id and player_id = auth.uid()) then
    raise exception 'already seated';
  end if;
  select count(*) into v_seat from game_players where game_id = v_game_id;
  insert into game_players (game_id, player_id, seat)
    values (v_game_id, auth.uid(), v_seat);
  v_seq := next_seq(v_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (v_game_id, v_seq, 'evt_' || v_game_id || '_' || v_seq,
            'player-joined', jsonb_build_object('player', auth.uid(), 'seat', v_seat));
  update games set state_sequence = v_seq where id = v_game_id;
  return v_game_id;
end $$;

-- Deal and start. Any seated member may start once 2+ are seated.
-- Deck order is stored in the 'game-started' event so any replay is
-- deterministic; hands are dealt in seat order, 4 cards each (matches the
-- Clojure engine's cards-per-player). Remaining pile goes to game_secrets.
create or replace function start_game(p_game_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_status text; v_count integer; v_seat0 uuid;
  v_deck text[]; v_start text; v_state jsonb; v_seq integer;
  r record; v_hand text[];
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select status into v_status from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if v_status <> 'lobby' then raise exception 'game already started'; end if;
  if not exists (select 1 from game_players
                  where game_id = p_game_id and player_id = auth.uid()) then
    raise exception 'not seated at this game';
  end if;
  select count(*) into v_count from game_players where game_id = p_game_id;
  if v_count < 2 then raise exception 'need at least 2 players'; end if;
  select player_id into v_seat0 from game_players
   where game_id = p_game_id and seat = 0;

  v_deck := shuffled_deck();
  v_start := v_deck[v_count * 4 + 1];
  for r in select player_id, seat from game_players
            where game_id = p_game_id order by seat loop
    v_hand := v_deck[r.seat * 4 + 1 : r.seat * 4 + 4];
    insert into hands (game_id, player_id, cards)
      values (p_game_id, r.player_id, v_hand)
      on conflict (game_id, player_id) do update set cards = excluded.cards;
  end loop;
  insert into game_secrets (game_id, pile)
    values (p_game_id, v_deck[v_count * 4 + 2 : array_length(v_deck, 1)])
    on conflict (game_id) do update set pile = excluded.pile;

  v_state := jsonb_build_object(
    'status', 'live',
    'top_card', v_start,
    'current_player_id', v_seat0,
    'direction', 'clockwise',
    'cards_per_player', 4);
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'game-started',
            jsonb_build_object('deck', v_deck, 'starting_card', v_start,
                               'dealer', auth.uid()));
  update games set state = v_state, status = 'live',
    current_player_id = v_seat0, state_sequence = v_seq
   where id = p_game_id;
  return v_state;
end $$;

-- Only authenticated callers may execute referee functions. (service_role
-- bypasses grants regardless; anon gets nothing.)
revoke all on function shuffled_deck() from public;
revoke all on function next_seq(bigint) from public;
revoke all on function create_game(text) from public;
revoke all on function join_game(text) from public;
revoke all on function start_game(bigint) from public;
grant execute on function shuffled_deck() to authenticated;
grant execute on function next_seq(bigint) to authenticated;
grant execute on function create_game(text) to authenticated;
grant execute on function join_game(text) to authenticated;
grant execute on function start_game(bigint) to authenticated;
