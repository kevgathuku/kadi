-- Mirror of the migration applied to Supabase as `kadi_referee_effects`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Effect application: faithful port of game.clj apply-card-effects plus the
-- consumer actions (select-suit, answer-question, accept-penalty, draw-card).
-- Verified engine behaviors encoded here:
--   * suit-selected is single-use: cleared on every play.
--   * Turn does NOT advance while select-suit/awaiting-answer is pending.
--   * Skip (J) is transient: advance = 1 + jack count, computed at play time.
--   * K flips direction immediately; the advance uses the NEW direction.
--   * Blocking a penalty with a matching 2/3 passes the buck unchanged
--     (no accumulation); only an Ace clears it (setting suit-selected from
--     the blocked card). Only select-suit/suit-selected flow uses suits.
--   * Win = status kadi (declared) + empty hand -> finished + winner.
--     Empty hand on a special final card (K/J/2/3/A/Q/8) -> cardless instead.
--   * Pile exhaustion recycles the played stack minus top card (shuffled);
--     if nothing remains, draws are skipped but the turn still advances.
--   * Drawing resets status to normal unless maintain-kadi on a kadi player.
--   * draw-card is forbidden during an active penalty (accept it first).

-- Player lifecycle status for kadi/cardless/finished flow.
alter table game_players add column if not exists status text not null default 'normal';

-- Pure producer: port of apply-card-effects. Returns the state with updated
-- effects + direction, plus a transient '_skip' key the caller strips.
-- p_prev_top is the top card BEFORE these cards were played.
create or replace function apply_card_effects(p_state jsonb, p_cards text[], p_prev_top text)
returns jsonb language plpgsql stable as $$
declare
  eff jsonb := coalesce(p_state->'effects', '[]'::jsonb);
  dir text := coalesce(p_state->>'direction', 'clockwise');
  c text;
  has_k bool := false; has_ace bool := false; jacks int := 0;
  has_two bool := false; has_three bool := false; all_q bool := true;
  pen jsonb; skip int := 1; agg jsonb;
begin
  foreach c in array p_cards loop
    if is_king(c) then has_k := true; end if;
    if is_ace(c) then has_ace := true; end if;
    if is_jack(c) then jacks := jacks + 1; end if;
    if is_two(c) then has_two := true; end if;
    if is_three(c) then has_three := true; end if;
    if not is_question(c) then all_q := false; end if;
  end loop;
  if has_k then
    dir := case when dir = 'clockwise' then 'counter-clockwise' else 'clockwise' end;
  end if;
  pen := active_penalty(p_state);
  if has_ace and pen is not null and p_prev_top is not null then
    select coalesce(jsonb_agg(e), '[]'::jsonb) into eff
      from jsonb_array_elements(eff) e where e->>'type' <> 'penalty';
    eff := eff || jsonb_build_object('type', 'suit-selected',
             'suit', card_suit(p_prev_top),
             'blocked-penalty', true,
             'blocked-card-rank', card_rank(p_prev_top));
  elsif has_ace and pen is null then
    eff := eff || jsonb_build_object('type', 'select-suit');
  end if;
  if has_two and pen is null then
    eff := eff || jsonb_build_object('type', 'penalty', 'penalty-type', 'two');
  end if;
  if has_three and pen is null then
    eff := eff || jsonb_build_object('type', 'penalty', 'penalty-type', 'three');
  end if;
  if jacks > 0 then skip := 1 + jacks; end if;
  if all_q then
    eff := eff || jsonb_build_object('type', 'awaiting-answer');
  end if;
  return jsonb_set(jsonb_set(p_state, '{effects}', eff), '{direction}', to_jsonb(dir))
         || jsonb_build_object('_skip', skip);
end $$;

-- Pops the pile head into a hand (recycling the played stack if needed).
-- Returns the drawn card, or NULL when nothing is drawable.
create or replace function draw_one(p_game_id bigint, p_player uuid, p_maintain_kadi boolean default false)
returns text language plpgsql security definer set search_path = public as $$
declare pile text[]; card text; st text;
begin
  select gs.pile into pile from game_secrets gs where gs.game_id = p_game_id;
  if pile is null or coalesce(array_length(pile, 1), 0) = 0 then
    if not recycle_pile(p_game_id) then return null; end if;
    select gs.pile into pile from game_secrets gs where gs.game_id = p_game_id;
    if pile is null or coalesce(array_length(pile, 1), 0) = 0 then return null; end if;
  end if;
  card := pile[1];
  update game_secrets set pile = pile[2:] where game_id = p_game_id;
  update hands set cards = cards || card
   where game_id = p_game_id and player_id = p_player;
  select status into st from game_players
   where game_id = p_game_id and player_id = p_player;
  if not (p_maintain_kadi and st = 'kadi') then
    update game_players set status = 'normal'
     where game_id = p_game_id and player_id = p_player;
  end if;
  return card;
end $$;

-- Moves played-stack-minus-top back into the pile (shuffled). False when
-- there is nothing to recycle (top card is the whole stack).
create or replace function recycle_pile(p_game_id bigint)
returns boolean language plpgsql security definer set search_path = public as $$
declare st jsonb; arr jsonb; n int; newpile text[];
begin
  select state into st from games where id = p_game_id;
  arr := coalesce(st->'played_stack', '[]'::jsonb);
  n := jsonb_array_length(arr);
  if n is null or n <= 1 then return false; end if;
  select coalesce(array_agg(e order by random()), '{}') into newpile
    from jsonb_array_elements_text(arr - -1) e;
  update game_secrets set pile = pile || newpile where game_id = p_game_id;
  update games set state = jsonb_set(state, '{played_stack}', jsonb_build_array(arr->(n - 1)))
   where id = p_game_id;
  return true;
end $$;

-- Next player uuid, skipping p_skip seats in p_direction from p_from.
create or replace function next_seat_player(p_game_id bigint, p_from uuid, p_skip integer, p_direction text)
returns uuid language plpgsql security definer set search_path = public as $$
declare seat int; cnt int; tgt int;
begin
  select gp.seat into seat from game_players gp
   where gp.game_id = p_game_id and gp.player_id = p_from;
  select count(*) into cnt from game_players where game_id = p_game_id;
  if p_direction = 'counter-clockwise' then
    tgt := (seat - p_skip % cnt + cnt) % cnt;
  else
    tgt := (seat + p_skip) % cnt;
  end if;
  return (select player_id from game_players
           where game_id = p_game_id and seat = tgt);
end $$;

-- Advance current_player_id by p_skip seats in the game's direction.
create or replace function advance_turn_state(p_game_id bigint, p_skip integer default 1)
returns uuid language plpgsql security definer set search_path = public as $$
declare dir text; cur uuid; nxt uuid;
begin
  select state->>'direction', current_player_id into dir, cur
    from games where id = p_game_id;
  nxt := next_seat_player(p_game_id, cur, p_skip, dir);
  update games set current_player_id = nxt,
    state = jsonb_set(state, '{current_player_id}', to_jsonb(nxt))
   where id = p_game_id;
  return nxt;
end $$;

-- Consumer: choose the suit after an Ace (any seated member may call;
-- mirrors the engine, which checks only the pending effect + suit).
create or replace function select_suit(p_game_id bigint, p_suit text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_state jsonb; v_seq integer; eff jsonb;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_suit not in ('S', 'H', 'D', 'C') then raise exception 'Invalid suit'; end if;
  select state into v_state from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if (v_state->>'status') <> 'live' then raise exception 'game is not live'; end if;
  if not exists (select 1 from game_players
                  where game_id = p_game_id and player_id = auth.uid()) then
    raise exception 'not seated at this game';
  end if;
  if not exists (select 1 from jsonb_array_elements(coalesce(v_state->'effects', '[]'::jsonb)) e
                  where e->>'type' = 'select-suit') then
    raise exception 'No suit selection in progress';
  end if;
  select coalesce(jsonb_agg(e), '[]'::jsonb) into eff
    from jsonb_array_elements(v_state->'effects') e where e->>'type' <> 'select-suit';
  eff := eff || jsonb_build_object('type', 'suit-selected', 'suit', p_suit);
  v_state := jsonb_set(v_state, '{effects}', eff);
  update games set state = v_state where id = p_game_id;
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'suit-selected',
            jsonb_build_object('player', auth.uid(), 'suit', p_suit));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;

-- Consumer: answer a question by drawing (clears awaiting-answer, advances).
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
  v_state := jsonb_set(v_state, '{effects}', eff);
  update games set state = v_state where id = p_game_id;
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'question-answered',
            jsonb_build_object('player', auth.uid(), 'card', drawn));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;

-- Consumer: take the penalty (draws 2/3 with recycling, clears it, advances).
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
  v_state := jsonb_set(v_state, '{effects}', eff);
  update games set state = v_state where id = p_game_id;
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'penalty-accepted',
            jsonb_build_object('player', auth.uid(), 'penalty-type', pen->>'penalty-type'));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;

-- Consumer: voluntary top-up draw. Forbidden during a pending penalty.
create or replace function draw_card(p_game_id bigint, p_maintain_kadi boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_state jsonb; v_seq integer; drawn text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select state into v_state from games where id = p_game_id for update;
  if not found then raise exception 'game not found'; end if;
  if (v_state->>'status') <> 'live' then raise exception 'game is not live'; end if;
  if (v_state->>'current_player_id')::uuid <> auth.uid() then raise exception 'Not your turn'; end if;
  if active_penalty(v_state) is not null then raise exception 'Must accept penalty first'; end if;
  drawn := draw_one(p_game_id, auth.uid(), p_maintain_kadi);
  perform advance_turn_state(p_game_id, 1);
  select state into v_state from games where id = p_game_id;
  v_seq := next_seq(p_game_id);
  insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
    values (p_game_id, v_seq, 'evt_' || p_game_id || '_' || v_seq, 'card-drawn',
            jsonb_build_object('player', auth.uid(), 'card', drawn,
                               'maintain-kadi', p_maintain_kadi));
  update games set state_sequence = v_seq where id = p_game_id;
  return v_state;
end $$;

-- Internal helpers: definer-only, no direct execute for anon/authenticated.
revoke all on function apply_card_effects(jsonb, text[], text) from public;
revoke all on function apply_card_effects(jsonb, text[], text) from authenticated;
revoke all on function draw_one(bigint, uuid, boolean) from public;
revoke all on function draw_one(bigint, uuid, boolean) from authenticated;
revoke all on function recycle_pile(bigint) from public;
revoke all on function recycle_pile(bigint) from authenticated;
revoke all on function next_seat_player(bigint, uuid, integer, text) from public;
revoke all on function next_seat_player(bigint, uuid, integer, text) from authenticated;
revoke all on function advance_turn_state(bigint, integer) from public;
revoke all on function advance_turn_state(bigint, integer) from authenticated;

-- RPC surface: authenticated members only.
revoke all on function select_suit(bigint, text) from public;
grant execute on function select_suit(bigint, text) to authenticated;
revoke all on function answer_question(bigint) from public;
grant execute on function answer_question(bigint) to authenticated;
revoke all on function accept_penalty(bigint) from public;
grant execute on function accept_penalty(bigint) to authenticated;
revoke all on function draw_card(bigint, boolean) from public;
grant execute on function draw_card(bigint, boolean) to authenticated;

-- start_game(): seed the public played stack alongside the secret pile.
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

-- play_cards(): full engine sequence --
-- declare -> suit-selected cleared -> hand removal -> played stack ->
-- effects -> cardless -> win -> conditional advance -> commit.
create or replace function play_cards(p_game_id bigint, p_cards text[], p_declare_kadi boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_state jsonb; v_status text; v_current uuid; v_direction text;
  v_hand text[]; v_rest text[];
  v_count integer; v_next uuid;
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

  select cards into v_hand from hands
   where game_id = p_game_id and player_id = auth.uid();
  if not found then raise exception 'no hand at this game'; end if;
  if not (p_cards <@ v_hand) then raise exception 'cards not in hand'; end if;

  v_reason := assert_legal_play(v_state, p_cards);
  if v_reason is not null then raise exception '%', v_reason; end if;

  if p_declare_kadi then
    update game_players set status = 'kadi'
     where game_id = p_game_id and player_id = auth.uid();
  end if;

  v_prev_top := v_state->>'top_card';

  -- suit-selected is single-use: cleared on every play.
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

  -- cardless: empty hand on a special final card (even when declared).
  v_empty := coalesce(array_length(v_rest, 1), 0) = 0;
  v_final_rank := card_rank(p_cards[array_length(p_cards, 1)]);
  if v_empty and v_final_rank in ('K', 'J', '2', '3', 'A', 'Q', '8') then
    update game_players set status = 'cardless'
     where game_id = p_game_id and player_id = auth.uid();
  end if;

  -- win: declared kadi + empty hand.
  select status into v_pstatus from game_players
   where game_id = p_game_id and player_id = auth.uid();
  if v_pstatus = 'kadi' and v_empty then
    update games set status = 'finished' where id = p_game_id;
    v_state := jsonb_set(jsonb_set(v_state, '{status}', to_jsonb('finished'::text)),
                         '{winner}', to_jsonb(auth.uid()));
  end if;

  -- advance unless suit selection or question answer is pending.
  if exists (select 1 from jsonb_array_elements(coalesce(v_state->'effects', '[]'::jsonb)) e
              where e->>'type' in ('select-suit', 'awaiting-answer')) then
    v_next := v_current;
  else
    -- direction here is post-flip: apply_card_effects already updated it.
    v_next := next_seat_player(p_game_id, v_current, v_skip, v_state->>'direction');
  end if;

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
