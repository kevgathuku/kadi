-- supabase/tests/referee_flows.sql
-- Stateful flow tests with fabricated rows + faked JWT claims.
-- recycle_pile()/draw_one() check no auth, so they run as-is. For authed
-- RPCs the test sets request.jwt.claims itself (auth.uid() reads it), plays
-- a real multi-action game, then deletes the fixture. No users, no browser.
-- Run: psql "$SUPABASE_BRANCH_URL" -f supabase/tests/referee_flows.sql

do $$
declare
  p1 uuid := '11111111-1111-1111-1111-111111111111';
  p2 uuid := '22222222-2222-2222-2222-222222222222';
  gid bigint; r jsonb; pile text[]; hand text[];
begin
  -- Fixture: live 2-player game, top 9H, p1 to move, pile ['AH','2D'].
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('FLOWTEST', 'live',
      jsonb_build_object('status', 'live', 'top_card', '9H',
        'played_stack', jsonb_build_array('5C', '9H'),
        'current_player_id', p1, 'direction', 'clockwise',
        'cards_per_player', 4, 'effects', '[]'::jsonb),
      0, p1)
    returning id into gid;
  insert into game_players (game_id, player_id, seat)
    values (gid, p1, 0), (gid, p2, 1);
  insert into hands (game_id, player_id, cards)
    values (gid, p1, array['9S','5C']), (gid, p2, array['KD','3H']);
  insert into game_secrets (game_id, pile) values (gid, array['AH','2D']);

  -- Recycle: pile emptied, played stack ['5C','9H'] -> pile ['5C'], stack ['9H'].
  update game_secrets set pile = '{}' where game_id = gid;
  assert recycle_pile(gid), 'recycle reports work';
  select gs.pile into pile from game_secrets gs where gs.game_id = gid;
  assert pile = array['5C'], 'recycled card returns to pile';
  select state->'played_stack' into r from games where id = gid;
  assert r = '["9H"]'::jsonb, 'stack collapses to top';

  -- Draw: pile ['AH','2D'] restored, p1 draws head.
  update game_secrets set pile = array['AH','2D'] where game_id = gid;
  assert draw_one(gid, p1) = 'AH', 'draw returns head card';
  select cards into hand from hands where game_id = gid and player_id = p1;
  assert hand @> array['9S','5C','AH'] and array_length(hand, 1) = 3, 'hand grows';

  -- Authenticated play as p1 (9S matches 9H by rank).
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p1)::text, true);
  r := play_cards(gid, array['9S']);
  assert r->>'top_card' = '9S', 'top advances';
  assert r->>'current_player_id' = p2::text, 'turn passes';
  -- stack was collapsed to ["9H"] by the recycle step above.
  assert (r->'played_stack') = '["9H","9S"]'::jsonb, 'stack grows';
  select cards into hand from hands where game_id = gid and player_id = p1;
  assert hand @> array['5C','AH'] and array_length(hand, 1) = 2, 'hand shrinks';

  -- p1 acting out of turn is rejected.
  begin
    perform play_cards(gid, array['5C']);
    raise exception 'should have failed';
  exception when others then
    assert SQLERRM = 'not your turn', 'wrong turn rejected, got: ' || SQLERRM;
  end;

  -- p2 draws (top 9S matches nothing in [KD,3H]) and the turn returns.
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p2)::text, true);
  r := draw_card(gid);
  select cards into hand from hands where game_id = gid and player_id = p2;
  assert hand @> array['KD','3H','2D'] and array_length(hand, 1) = 3, 'p2 draws 2D';
  assert r->>'current_player_id' = p1::text, 'turn returns to p1';

  -- Log is consistent: 2 events, sequence matches cached state.
  assert (select count(*) from game_events where game_id = gid) = 2, 'two events logged';
  assert (select state_sequence from games where id = gid) = 2, 'seq tracks log';
  assert (select max(sequence_number) from game_events where game_id = gid)
       = (select state_sequence from games where id = gid), 'seq consistent';

  delete from games where id = gid;
  raise notice 'referee_flows: all assertions passed';
end $$;
