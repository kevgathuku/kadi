-- cards-6sk: preserve the recycled played stack when drawing to answer.
create or replace function answer_question(p_game_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_state jsonb; v_seq integer; eff jsonb; drawn text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select state into v_state from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if (v_state->>'status') <> 'live' then raise exception 'game is not live'; end if;
  if (v_state->>'current_player_id')::uuid <> auth.uid() then raise exception 'Not your turn'; end if;
  if not exists (select 1 from jsonb_array_elements(coalesce(v_state->'effects', '[]'::jsonb)) e
                  where e->>'type' = 'awaiting-answer') then
    raise exception 'Not awaiting answer';
  end if;
  drawn := draw_one(p_game_id, auth.uid(), false);
  select coalesce(jsonb_agg(e), '[]'::jsonb) into eff
    from jsonb_array_elements(v_state->'effects') e where e->>'type' <> 'awaiting-answer';
  -- draw_one may have recycled the played stack in the stored state.
  update games set state = jsonb_set(state, '{effects}', eff) where id = p_game_id;
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'question-answered',
            jsonb_build_object('player', auth.uid(), 'card', drawn));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;
