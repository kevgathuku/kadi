-- Mirror of the migration applied to Supabase as `kadi_referee_legality`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- assert_legal_play(): faithful port of kadi.validation/validate-play.
-- Cards are 'RS' strings ('AS', '10H'); suits are single letters S/H/D/C.
-- JSON keys mirror the Clojure engine: effects entries carry
-- type/suit/penalty-type/blocked-card-rank. Returns NULL when legal,
-- otherwise the rejection reason. Turn, membership, and non-empty are
-- enforced by play_cards() itself and not repeated here.
-- Also: start_game() now seeds state with effects:[]; play_cards() calls
-- assert_legal_play() before mutating anything.

-- Future functions stop inheriting EXECUTE TO PUBLIC.
alter default privileges in schema public revoke execute on functions from public;

-- Card anatomy + predicates (port of kadi.cards).
create or replace function card_rank(c text) returns text language sql immutable as $$
  select substring(c, 1, char_length(c) - 1) $$;
create or replace function card_suit(c text) returns text language sql immutable as $$
  select right(c, 1) $$;
create or replace function is_ace(c text) returns boolean language sql immutable as $$
  select card_rank(c) = 'A' $$;
create or replace function is_king(c text) returns boolean language sql immutable as $$
  select card_rank(c) = 'K' $$;
create or replace function is_jack(c text) returns boolean language sql immutable as $$
  select card_rank(c) = 'J' $$;
create or replace function is_two(c text) returns boolean language sql immutable as $$
  select card_rank(c) = '2' $$;
create or replace function is_three(c text) returns boolean language sql immutable as $$
  select card_rank(c) = '3' $$;
create or replace function is_question(c text) returns boolean language sql immutable as $$
  select card_rank(c) in ('Q', '8') $$;
create or replace function cards_match(a text, b text) returns boolean language sql immutable as $$
  select card_suit(a) = card_suit(b) or card_rank(a) = card_rank(b) $$;

-- Combo helpers (port of valid-combo? and friends).
create or replace function all_of_rank(cards text[], r text)
returns boolean language plpgsql immutable as $$
declare c text;
begin
  foreach c in array cards loop
    if card_rank(c) <> r then return false; end if;
  end loop;
  return true;
end $$;
create or replace function all_aces(cards text[]) returns boolean language sql immutable as $$
  select all_of_rank(cards, 'A') $$;
create or replace function all_jacks(cards text[]) returns boolean language sql immutable as $$
  select all_of_rank(cards, 'J') $$;
create or replace function all_twos(cards text[]) returns boolean language sql immutable as $$
  select all_of_rank(cards, '2') $$;
create or replace function all_threes(cards text[]) returns boolean language sql immutable as $$
  select all_of_rank(cards, '3') $$;
create or replace function all_questions(cards text[]) returns boolean language plpgsql immutable as $$
declare c text;
begin
  foreach c in array cards loop
    if not is_question(c) then return false; end if;
  end loop;
  return true;
end $$;
create or replace function all_same_rank(cards text[]) returns boolean language plpgsql immutable as $$
declare c text; r text;
begin
  if array_length(cards, 1) is null then return true; end if;
  r := card_rank(cards[1]);
  foreach c in array cards loop
    if card_rank(c) <> r then return false; end if;
  end loop;
  return true;
end $$;
create or replace function valid_combo(cards text[]) returns boolean language plpgsql immutable as $$
declare n integer;
begin
  n := array_length(cards, 1);
  if n = 1 then return true; end if;
  if all_aces(cards) or all_jacks(cards) or all_twos(cards)
     or all_threes(cards) or all_questions(cards) then return true; end if;
  if all_same_rank(cards) and not is_king(cards[1]) then return true; end if;
  return false;
end $$;

-- Effect readers (port of active-penalty / action-suit).
create or replace function active_penalty(p_state jsonb)
returns jsonb language sql stable as $$
  select e from jsonb_array_elements(coalesce(p_state->'effects', '[]'::jsonb)) e
   where e->>'type' = 'penalty' limit 1 $$;
create or replace function action_suit(p_state jsonb)
returns text language sql stable as $$
  select e->>'suit' from jsonb_array_elements(coalesce(p_state->'effects', '[]'::jsonb)) e
   where e->>'type' = 'suit-selected' limit 1 $$;
create or replace function blocked_card_rank(p_state jsonb)
returns text language sql stable as $$
  select e->>'blocked-card-rank'
    from jsonb_array_elements(coalesce(p_state->'effects', '[]'::jsonb)) e
   where e->>'type' = 'suit-selected' limit 1 $$;
create or replace function has_awaiting_answer(p_state jsonb)
returns boolean language sql stable as $$
  select exists(select 1 from jsonb_array_elements(coalesce(p_state->'effects', '[]'::jsonb)) e
   where e->>'type' = 'awaiting-answer') $$;

-- Port of first-card-matches-top?, including the Ace-blocks-penalty nuance:
-- after an Ace blocks a penalty, the next player may match the action suit
-- OR the blocked card's rank (2 answers 2, 3 answers 3).
create or replace function first_matches_top(p_cards text[], p_top text, p_state jsonb)
returns boolean language plpgsql stable as $$
declare f text; asuit text; brank text;
begin
  f := p_cards[1];
  if is_ace(f) then return true; end if;
  asuit := action_suit(p_state);
  brank := blocked_card_rank(p_state);
  if asuit is not null and is_ace(p_top) and brank is not null then
    return card_suit(f) = asuit or card_rank(f) = brank;
  end if;
  if asuit is not null then return card_suit(f) = asuit; end if;
  if is_ace(p_top) then return true; end if;
  return cards_match(f, p_top);
end $$;

-- Port of question-sequence-valid?: leading question run, each matching previous.
create or replace function question_run_valid(p_cards text[])
returns boolean language plpgsql immutable as $$
declare i integer; n integer;
begin
  n := array_length(p_cards, 1);
  for i in 2..n loop
    if not is_question(p_cards[i]) then exit; end if;
    if not cards_match(p_cards[i], p_cards[i - 1]) then return false; end if;
  end loop;
  return true;
end $$;

-- Port of answer-valid?: answers non-question, first matches last question,
-- multiple answers share one rank.
create or replace function answers_valid(p_cards text[])
returns boolean language plpgsql immutable as $$
declare n integer; q integer := 0; i integer; arank text;
begin
  n := array_length(p_cards, 1);
  while q < n and is_question(p_cards[q + 1]) loop q := q + 1; end loop;
  if q = n then return true; end if;
  if not cards_match(p_cards[q + 1], p_cards[q]) then return false; end if;
  arank := card_rank(p_cards[q + 1]);
  for i in q + 2..n loop
    if is_question(p_cards[i]) then return false; end if;
    if card_rank(p_cards[i]) <> arank then return false; end if;
  end loop;
  return true;
end $$;

-- Port of validate-play (card-legality half). NULL = legal.
create or replace function assert_legal_play(p_state jsonb, p_cards text[])
returns text language plpgsql stable as $$
declare
  n integer; top text; pen jsonb; ptype text; f text;
begin
  n := array_length(p_cards, 1);
  if n is null then return 'Must play at least one card'; end if;
  if has_awaiting_answer(p_state) then
    return 'Must draw to answer the question first';
  end if;
  pen := active_penalty(p_state);
  if pen is not null then
    ptype := pen->>'penalty-type';
    if ptype = 'two' and not (all_aces(p_cards) or all_twos(p_cards)) then
      return 'Must block penalty with matching card or Ace';
    end if;
    if ptype = 'three' and not (all_aces(p_cards) or all_threes(p_cards)) then
      return 'Must block penalty with matching card or Ace';
    end if;
    return null;
  end if;
  if all_aces(p_cards) then return null; end if;
  f := p_cards[1];
  top := p_state->>'top_card';
  if is_question(f) then
    if not first_matches_top(p_cards, top, p_state) then
      return 'Card does not match top card';
    end if;
    if not question_run_valid(p_cards) then
      return 'Question cards must match each other';
    end if;
    if not answers_valid(p_cards) then
      return 'Answer must match the question';
    end if;
    return null;
  end if;
  if not valid_combo(p_cards) then return 'Invalid card combination'; end if;
  if is_king(f) and n > 1 then return 'Kings cannot be combined'; end if;
  if not first_matches_top(p_cards, top, p_state) then
    return 'Card does not match top card';
  end if;
  return null;
end $$;

revoke all on function assert_legal_play(jsonb, text[]) from public;
grant execute on function assert_legal_play(jsonb, text[]) to authenticated;

-- start_game(): seed effects:[] so validators always see an array.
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

-- play_cards(): enforce legality before mutating anything.
create or replace function play_cards(p_game_id bigint, p_cards text[])
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_state jsonb; v_status text; v_current uuid; v_direction text;
  v_hand text[]; v_rest text[];
  v_seat integer; v_count integer; v_next_seat integer; v_next uuid;
  v_seq integer; v_reason text;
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

  select coalesce(array_agg(c), '{}') into v_rest
    from (select unnest(v_hand) except select unnest(p_cards)) t(c);
  update hands set cards = v_rest
   where game_id = p_game_id and player_id = auth.uid();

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
