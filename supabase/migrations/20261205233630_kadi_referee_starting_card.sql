-- Mirror of the migration applied to Supabase as `kadi_referee_starting_card`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Engine parity: select-starting-card forbids J/2/3 as the opening top card
-- (a penalty or skip on move zero makes no sense). start_game() took the
-- positional card blindly. Now it swaps in the first valid card at or after
-- the deal point, so the deck order (and replay determinism) is otherwise
-- untouched. Found by the rules-coverage audit.

create or replace function start_game(p_game_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_status text; v_count integer; v_seat0 uuid;
  v_deck text[]; v_start text; v_state jsonb; v_seq integer;
  r record; v_hand text[];
  sc_pos integer; i integer; tmp text;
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
  sc_pos := v_count * 4 + 1;
  -- First valid opening card (never J/2/3), swapped into place.
  for i in sc_pos..array_length(v_deck, 1) loop
    if card_rank(v_deck[i]) not in ('J', '2', '3') then
      tmp := v_deck[i]; v_deck[i] := v_deck[sc_pos]; v_deck[sc_pos] := tmp;
      exit;
    end if;
  end loop;
  v_start := v_deck[sc_pos];
  for r in select player_id, seat from game_players
            where game_id = p_game_id order by seat loop
    v_hand := v_deck[r.seat * 4 + 1 : r.seat * 4 + 4];
    insert into hands (game_id, player_id, cards)
      values (p_game_id, r.player_id, v_hand)
      on conflict (game_id, player_id) do update set cards = excluded.cards;
  end loop;
  insert into game_secrets (game_id, pile)
    values (p_game_id, v_deck[sc_pos + 1 : array_length(v_deck, 1)])
    on conflict (game_id) do update set pile = excluded.pile;

  v_state := jsonb_build_object(
    'status', 'live',
    'top_card', v_start,
    'played_stack', jsonb_build_array(v_start),
    'current_player_id', v_seat0,
    'direction', 'clockwise',
    'cards_per_player', 4,
    'effects', '[]'::jsonb);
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
