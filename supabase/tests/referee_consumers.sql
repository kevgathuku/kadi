-- supabase/tests/referee_consumers.sql
-- End-to-end consumer paths with fabricated fixtures + faked JWT claims
-- (auth.uid() reads request.jwt.claims; no real users needed).
-- Penalty block/accept, question ask/answer, suit select/use, cardless
-- gate + escape, kadi win. DO + ASSERT; clean run is green.

do $$
declare
  p1 uuid := '11111111-1111-1111-1111-111111111111';
  p2 uuid := '22222222-2222-2222-2222-222222222222';
  gpen bigint; gq bigint; gsuit bigint; gcl bigint; gwin bigint; r jsonb;
begin
  -- Fixtures: PEN / QST / SUIT / CARDLESS / WIN games.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('PEN', 'live',
      jsonb_build_object('status','live','top_card','5H',
        'played_stack', jsonb_build_array('5H'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gpen;
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('QST', 'live',
      jsonb_build_object('status','live','top_card','9H',
        'played_stack', jsonb_build_array('9H'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gq;
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('SUIT', 'live',
      jsonb_build_object('status','live','top_card','5C',
        'played_stack', jsonb_build_array('5C'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gsuit;
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('CLS', 'live',
      jsonb_build_object('status','live','top_card','KD',
        'played_stack', jsonb_build_array('KD'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gcl;
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('WIN', 'live',
      jsonb_build_object('status','live','top_card','5C',
        'played_stack', jsonb_build_array('5C'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gwin;

  insert into game_players (game_id, player_id, seat) values
    (gpen, p1, 0), (gpen, p2, 1),
    (gq, p1, 0), (gq, p2, 1),
    (gsuit, p1, 0), (gsuit, p2, 1),
    (gcl, p1, 0), (gcl, p2, 1),
    (gwin, p1, 0), (gwin, p2, 1);
  insert into hands (game_id, player_id, cards) values
    (gpen, p1, array['2H','9C']), (gpen, p2, array['4D','7S']),
    (gq, p1, array['QH']), (gq, p2, array['5D']),
    (gsuit, p1, array['AS']), (gsuit, p2, array['7D','9S']),
    (gcl, p1, array['KH']), (gcl, p2, array['5S']),
    (gwin, p1, array['5H']), (gwin, p2, array['9D']);
  insert into game_secrets (game_id, pile) values
    (gpen, array['AH']), (gq, '{}'::text[]),
    (gsuit, array['4H']), (gcl, array['6H']), (gwin, array['8S']);

  -- PENALTY: p1 plays 2H -> penalty, turn p2.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gpen, array['2H']);
  assert r->'effects' @> '[{"type":"penalty","penalty-type":"two"}]', 'penalty created';
  assert r->>'current_player_id' = p2::text, 'turn passes on penalty';

  -- p2 cannot play through it.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p2)::text, true);
  begin
    perform play_cards(gpen, array['4D']);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'Must block penalty with matching card or Ace', 'penalty enforced, got: ' || SQLERRM;
  end;

  -- The second penalty draw must recycle the previous top card.
  r := accept_penalty(gpen);
  assert (select cards from hands where game_id = gpen and player_id = p2)
    = array['4D','7S','AH','5H'], 'penalty draws from the pile and the recycled stack';
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e where e->>'type' = 'penalty'), 'penalty cleared';
  assert r->>'current_player_id' = p1::text, 'turn returns after accept';
  assert r->'played_stack' = '["2H"]'::jsonb,
    format('penalty must leave only 2H on the played stack, got %s', r->'played_stack');

  -- QUESTION: p1 plays bare QH -> awaiting-answer, turn stays.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gq, array['QH'], true);
  assert r->'effects' @> '[{"type":"awaiting-answer"}]', 'question asked';
  assert r->>'current_player_id' = p1::text, 'turn held for answer';
  assert (select status from game_players where game_id = gq and player_id = p1)
    = 'cardless', 'finishing on a question leaves P1 cardless';

  -- The empty pile forces a recycle before P1 draws to answer.
  r := answer_question(gq);
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e where e->>'type' = 'awaiting-answer'), 'answer clears';
  assert (select cards from hands where game_id = gq and player_id = p1)
    = array['9H'], 'answer draws the recycled card';
  assert r->>'current_player_id' = p2::text, 'turn passes after answer';
  assert (select status from game_players where game_id = gq and player_id = p1)
    = 'normal', 'answer clears cardless status';
  assert r->'played_stack' = '["QH"]'::jsonb,
    format('answer must leave only QH on the played stack, got %s', r->'played_stack');

  -- SUIT: p1 plays Ace -> selection pending, turn stays.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gsuit, array['AS']);
  assert r->'effects' @> '[{"type":"select-suit"}]', 'suit pending';
  assert r->>'current_player_id' = p1::text, 'turn held for suit';

  -- p1 chooses diamonds -> p2 can play 7D on it.
  r := select_suit(gsuit, 'D');
  assert r->'effects' @> '[{"type":"suit-selected","suit":"D"}]', 'suit set';
  assert r->>'current_player_id' = p2::text, 'turn passes after suit';
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p2)::text, true);
  r := play_cards(gsuit, array['7D']);
  assert r->>'top_card' = '7D', 'suit match played';

  -- CARDLESS: p1 empties on a King -> must draw before playing again.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gcl, array['KH']);
  assert (select status from game_players where game_id = gcl and player_id = p1) = 'cardless', 'cardless set';

  -- p2 draws, turn returns; p1 tries to play while cardless -> gate fires
  -- (ahead of the membership check, mirroring the engine's order).
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p2)::text, true);
  perform draw_card(gcl);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  begin
    perform play_cards(gcl, array['9S']);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'You must draw a card first (cardless)', 'cardless enforced, got: ' || SQLERRM;
  end;

  -- p1 draws out of cardless.
  perform draw_card(gcl);
  assert (select status from game_players where game_id = gcl and player_id = p1) = 'normal', 'draw clears cardless';

  -- WIN: declared kadi + empty hand on a regular card -> finished.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gwin, array['5H'], true);
  assert (select status from games where id = gwin) = 'finished', 'game finished';
  assert r->>'winner' = p1::text, 'winner recorded';

  delete from games where id in (gpen, gq, gsuit, gcl, gwin);
  raise notice 'referee_consumers: all assertions passed';
end $$;

-- Coverage block 2: lobby lifecycle, skip end-to-end, non-kadi finish,
-- invalid consumer calls, exhausted recycle. Same faked-claims pattern.
do $$
declare
  p1 uuid := '11111111-1111-1111-1111-111111111111';
  p2 uuid := '22222222-2222-2222-2222-222222222222';
  p3 uuid := '33333333-3333-3333-3333-333333333333';
  gid bigint; solo bigint; gsk bigint; gnk bigint; ginv bigint; gexh bigint;
  r jsonb; hand text[];
begin
  -- LOBBY: create -> join -> double-join rejected -> start deals validly.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  gid := create_game('LOB1');
  assert (select seat from game_players where game_id = gid and player_id = p1) = 0, 'creator seat 0';
  assert (select state_sequence from games where id = gid) = 1, 'create logs seq 1';
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p2)::text, true);
  perform join_game('LOB1');
  assert (select seat from game_players where game_id = gid and player_id = p2) = 1, 'joiner seat 1';
  begin
    perform join_game('LOB1');
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'already seated', 'double join rejected, got: ' || SQLERRM;
  end;

  -- Solo game cannot start.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  solo := create_game('SOLO');
  begin
    perform start_game(solo);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'need at least 2 players', 'solo start rejected, got: ' || SQLERRM;
  end;

  -- Start deals 4 each, valid opener, 43-card pile, seat 0 to move.
  r := start_game(gid);
  assert card_rank(r->>'top_card') not in ('J', '2', '3'), 'valid opening card';
  assert (select array_length(cards, 1) from hands where game_id = gid and player_id = p1) = 4, 'deal 4 to p1';
  assert (select array_length(cards, 1) from hands where game_id = gid and player_id = p2) = 4, 'deal 4 to p2';
  assert (select array_length(pile, 1) from game_secrets where game_id = gid) = 43, 'pile 43 left';
  assert r->>'current_player_id' = p1::text, 'seat 0 opens';

  -- Started game rejects new joiners.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p3)::text, true);
  begin
    perform join_game('LOB1');
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'game already started', 'late join rejected, got: ' || SQLERRM;
  end;

  -- SKIP: 3-player game, Jack jumps a seat.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('SKP', 'live',
      jsonb_build_object('status','live','top_card','9H',
        'played_stack', jsonb_build_array('9H'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gsk;
  insert into game_players (game_id, player_id, seat) values
    (gsk, p1, 0), (gsk, p2, 1), (gsk, p3, 2);
  insert into hands (game_id, player_id, cards) values
    (gsk, p1, array['JH','5C']), (gsk, p2, array['9D']), (gsk, p3, array['7S']);
  insert into game_secrets (game_id, pile) values (gsk, array['AH']);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gsk, array['JH']);
  assert r->>'current_player_id' = p3::text, 'jack skips a seat';

  -- NON-KADI finish: empty hand without declaration changes nothing.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('NKD', 'live',
      jsonb_build_object('status','live','top_card','5C',
        'played_stack', jsonb_build_array('5C'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gnk;
  insert into game_players (game_id, player_id, seat) values (gnk, p1, 0), (gnk, p2, 1);
  insert into hands (game_id, player_id, cards) values (gnk, p1, array['5H']), (gnk, p2, array['9D']);
  insert into game_secrets (game_id, pile) values (gnk, array['8S']);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gnk, array['5H']);
  assert r->>'status' = 'live', 'undeclared finish stays live';
  assert r->'winner' is null, 'no winner without kadi';
  assert (select status from games where id = gnk) = 'live', 'row stays live';

  -- INVALID consumers: wrong suit, missing effects, draw during penalty.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('INV', 'live',
      jsonb_build_object('status','live','top_card','9H',
        'played_stack', jsonb_build_array('9H'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,
        'effects','[{"type":"select-suit"}]'::jsonb),
      0, p1) returning id into ginv;
  insert into game_players (game_id, player_id, seat) values (ginv, p1, 0), (ginv, p2, 1);
  insert into hands (game_id, player_id, cards) values (ginv, p1, array['9S']), (ginv, p2, array['9D']);
  insert into game_secrets (game_id, pile) values (ginv, array['AH']);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  begin
    perform select_suit(ginv, 'X');
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'Invalid suit', 'bad suit rejected, got: ' || SQLERRM;
  end;
  begin
    perform answer_question(ginv);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'Not awaiting answer', 'answer gated, got: ' || SQLERRM;
  end;
  begin
    perform accept_penalty(ginv);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'No penalty in progress', 'accept gated, got: ' || SQLERRM;
  end;

  -- Draw during an active penalty is refused.
  update games set state = jsonb_set(state, '{effects}',
    '[{"type":"penalty","penalty-type":"two"}]'::jsonb) where id = ginv;
  begin
    perform draw_card(ginv);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'Must accept penalty first', 'draw gated, got: ' || SQLERRM;
  end;

  -- EXHAUSTED recycle: single-card stack, empty pile -> draw returns null.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('EXH', 'live',
      jsonb_build_object('status','live','top_card','9H',
        'played_stack', jsonb_build_array('9H'), 'current_player_id', p1,
        'direction','clockwise','cards_per_player',4,'effects','[]'::jsonb),
      0, p1) returning id into gexh;
  insert into game_players (game_id, player_id, seat) values (gexh, p1, 0), (gexh, p2, 1);
  insert into hands (game_id, player_id, cards) values (gexh, p1, array['9S']), (gexh, p2, array['9D']);
  insert into game_secrets (game_id, pile) values (gexh, '{}');
  assert draw_one(gexh, p1) is null, 'exhausted pile draws null';

  delete from games where id in (gid, solo, gsk, gnk, ginv, gexh);
  raise notice 'referee_consumers block 2: all assertions passed';
end $$;
