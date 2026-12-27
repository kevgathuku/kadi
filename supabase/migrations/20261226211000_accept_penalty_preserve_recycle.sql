-- cards-qxk.5: preserve the recycled played stack when accepting a penalty.
create or replace function accept_penalty(p_game_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_state jsonb; v_seq integer; eff jsonb; pen jsonb; n int; i int;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select state into v_state from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if (v_state->>'status') <> 'live' then raise exception 'game is not live'; end if;
  if (v_state->>'current_player_id')::uuid <> auth.uid() then raise exception 'Not your turn'; end if;
  pen := active_penalty(v_state);
  if pen is null then raise exception 'No penalty in progress'; end if;
  n := case pen->>'penalty-type' when 'two' then 2 when 'three' then 3 else 0 end;
  for i in 1..n loop
    perform draw_one(p_game_id, auth.uid(), false);
  end loop;
  select coalesce(jsonb_agg(e), '[]'::jsonb) into eff
    from jsonb_array_elements(v_state->'effects') e where e->>'type' <> 'penalty';
  -- draw_one may have recycled the played stack in the stored state.
  update games set state = jsonb_set(state, '{effects}', eff) where id = p_game_id;
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'penalty-accepted',
            jsonb_build_object('player', auth.uid(), 'penalty-type', pen->>'penalty-type'));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;
