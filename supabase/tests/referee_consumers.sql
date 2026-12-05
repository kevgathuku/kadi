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
    (gpen, array['AH','KD','3C']), (gq, array['JC']),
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

  -- p2 accepts: +2 cards, penalty cleared, turn returns.
  r := accept_penalty(gpen);
  assert (select array_length(cards, 1) from hands where game_id = gpen and player_id = p2) = 4, 'penalty drawn';
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e where e->>'type' = 'penalty'), 'penalty cleared';
  assert r->>'current_player_id' = p1::text, 'turn returns after accept';

  -- QUESTION: p1 plays bare QH -> awaiting-answer, turn stays.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gq, array['QH']);
  assert r->'effects' @> '[{"type":"awaiting-answer"}]', 'question asked';
  assert r->>'current_player_id' = p1::text, 'turn held for answer';

  -- p1 answers by drawing: effect cleared, turn passes.
  r := answer_question(gq);
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e where e->>'type' = 'awaiting-answer'), 'answer clears';
  assert (select cards from hands where game_id = gq and player_id = p1) = array['JC'], 'answer draws';
  assert r->>'current_player_id' = p2::text, 'turn passes after answer';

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
