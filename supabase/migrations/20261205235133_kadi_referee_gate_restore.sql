-- Mirror of the migration applied to Supabase as `kadi_referee_gate_restore`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- The cardless gate (32919) was silently dropped: the current_fix restatement
-- (34702) was branched from pre-gate text and overwrote it, and timestamp
-- order made the stale copy win. This restores the gate on top of the
-- current-fix body. Lesson, not just fix: full-body CREATE OR REPLACE
-- migrations must always be copied from the LATEST file version, and the
-- flow suite (which caught this) runs after every migration, no exceptions.

create or replace function play_cards(p_game_id bigint, p_cards text[], p_declare_kadi boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_state jsonb; v_status text; v_current uuid; v_direction text;
  v_hand text[]; v_rest text[];
  v_next uuid;
  v_seq integer; v_reason text; v_prev_top text;
  v_eff jsonb; v_final_rank text; v_empty bool; v_pstatus text; v_skip int;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_cards is null or array_length(p_cards, 1) is null then
    raise exception 'no cards played';
  end if;

  select status, current_player_id, state->>'direction', state
    into v_status, v_current, v_direction, v_state
    from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if v_status <> 'live' then raise exception 'game is not live'; end if;
  if v_current <> auth.uid() then raise exception 'not your turn'; end if;

  select status into v_pstatus from game_players
   where game_id = p_game_id and player_id = auth.uid();
  if v_pstatus = 'cardless' then
    raise exception 'You must draw a card first (cardless)';
  end if;

  select cards into v_hand from hands
   where game_id = p_game_id and player_id = auth.uid();
  if not found then raise exception 'no hand at this game'; end if;
  if not (p_cards <@ v_hand) then raise exception 'cards not in hand'; end if;

  v_reason := assert_legal_play(v_state, p_cards);
  if v_reason is not null then raise exception '%', v_reason; end if;

  if p_declare_kadi then
    update game_players set status = 'kadi'
     where game_id = p_game_id and player_id = auth.uid();
    v_pstatus := 'kadi';
  end if;

  v_prev_top := v_state->>'top_card';

  select coalesce(jsonb_agg(e), '[]'::jsonb) into v_eff
    from jsonb_array_elements(coalesce(v_state->'effects', '[]'::jsonb)) e
   where e->>'type' <> 'suit-selected';
  v_state := jsonb_set(v_state, '{effects}', v_eff);

  select coalesce(array_agg(c), '{}') into v_rest
    from (select unnest(v_hand) except select unnest(p_cards)) t(c);
  update hands set cards = v_rest
   where game_id = p_game_id and player_id = auth.uid();

  v_state := jsonb_set(v_state, '{played_stack}',
    coalesce(v_state->'played_stack', '[]'::jsonb) || to_jsonb(p_cards));
  v_state := jsonb_set(v_state, '{top_card}',
                       to_jsonb(p_cards[array_length(p_cards, 1)]));

  v_state := apply_card_effects(v_state, p_cards, v_prev_top);
  v_skip := coalesce((v_state->>'_skip')::int, 1);
  v_state := v_state - '_skip';

  v_empty := coalesce(array_length(v_rest, 1), 0) = 0;
  v_final_rank := card_rank(p_cards[array_length(p_cards, 1)]);
  if v_empty and v_final_rank in ('K', 'J', '2', '3', 'A', 'Q', '8') then
    update game_players set status = 'cardless'
     where game_id = p_game_id and player_id = auth.uid();
  end if;

  select status into v_pstatus from game_players
   where game_id = p_game_id and player_id = auth.uid();
  if v_pstatus = 'kadi' and v_empty then
    update games set status = 'finished' where id = p_game_id;
    v_state := jsonb_set(jsonb_set(v_state, '{status}', to_jsonb('finished'::text)),
                         '{winner}', to_jsonb(auth.uid()));
  end if;

  if exists (select 1 from jsonb_array_elements(coalesce(v_state->'effects', '[]'::jsonb)) e
              where e->>'type' in ('select-suit', 'awaiting-answer')) then
    v_next := v_current;
  else
    v_next := next_seat_player(p_game_id, v_current, v_skip, v_state->>'direction');
  end if;
  v_state := jsonb_set(v_state, '{current_player_id}', to_jsonb(v_next));

  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'cards-played',
            jsonb_build_object('player', auth.uid(), 'cards', p_cards,
                               'declare-kadi', p_declare_kadi));
  update games set state = v_state, current_player_id = v_next,
    state_sequence = v_seq
   where id = p_game_id;
  return v_state;
end $$;
