-- Mirror of the migration applied to Supabase as `kadi_referee_play`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- play_cards(): the move referee (structural half). Enforces, atomically:
-- authentication, live game, turn order, hand membership, single state
-- advance (top card, next player by direction, event log, seq bump).
-- Full Kadi legality (suit/rank matching, penalties, combos, effects) is
-- NOT enforced here -- see assert_legal_play, next migration. Cards in a
-- hand are unique strings (single 52-card deck), so set subtraction is safe.

create or replace function play_cards(p_game_id bigint, p_cards text[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_state jsonb; v_status text; v_current uuid; v_direction text;
  v_hand text[]; v_rest text[];
  v_seat integer; v_count integer; v_next_seat integer; v_next uuid;
  v_seq integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_cards is null or array_length(p_cards, 1) is null then
    raise exception 'no cards played';
  end if;

  -- Serialize concurrent moves on the game row.
  select status, current_player_id, state->>'direction', state
    into v_status, v_current, v_direction, v_state
    from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if v_status <> 'live' then raise exception 'game is not live'; end if;
  if v_current <> auth.uid() then raise exception 'not your turn'; end if;

  select cards into v_hand from hands
   where game_id = p_game_id and player_id = auth.uid();
  if not found then raise exception 'no hand at this game'; end if;
  if not (p_cards <@ v_hand) then raise exception 'cards not in hand'; end if;

  -- Remove played cards (unique strings: EXCEPT is exact here).
  select coalesce(array_agg(c), '{}') into v_rest
    from (select unnest(v_hand) except select unnest(p_cards)) t(c);
  update hands set cards = v_rest
   where game_id = p_game_id and player_id = auth.uid();

  -- Advance the turn respecting direction.
  select seat into v_seat from game_players
   where game_id = p_game_id and player_id = auth.uid();
  select count(*) into v_count from game_players where game_id = p_game_id;
  if v_direction = 'counter-clockwise' then
    v_next_seat := (v_seat - 1 + v_count) % v_count;
  else
    v_next_seat := (v_seat + 1) % v_count;
  end if;
  select player_id into v_next from game_players
   where game_id = p_game_id and seat = v_next_seat;

  v_state := jsonb_set(v_state, '{top_card}',
                       to_jsonb(p_cards[array_length(p_cards, 1)]));
  v_state := jsonb_set(v_state, '{current_player_id}', to_jsonb(v_next));

  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'cards-played',
            jsonb_build_object('player', auth.uid(), 'cards', p_cards));
  update games set state = v_state, current_player_id = v_next,
    state_sequence = v_seq
   where id = p_game_id;
  return v_state;
end $$;

revoke all on function play_cards(bigint, text[]) from public;
grant execute on function play_cards(bigint, text[]) to authenticated;
