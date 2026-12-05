-- supabase/tests/referee_legality.sql
-- How this works: every test is a plpgsql ASSERT inside a DO block, executed
-- by Postgres itself against the real functions. NULL from assert_legal_play()
-- means "legal". A failed ASSERT raises, aborting the block -- so a clean run
-- (no error) IS the green suite. Run it with:
--   psql "$SUPABASE_BRANCH_URL" -f supabase/tests/referee_legality.sql
-- or paste it into MCP execute_sql, or run it in CI against a preview branch.
-- Pure validators need no auth; authed paths fake JWT claims (see
-- referee_play.sql when it exists: set_config('request.jwt.claims', ...)).

do $$
declare
  plain jsonb := '{"top_card":"9H","effects":[]}';
  pen2  jsonb := '{"top_card":"9H","effects":[{"type":"penalty","penalty-type":"two"}]}';
  qtop  jsonb := '{"top_card":"QH","effects":[]}';
begin
  -- basic matching
  assert assert_legal_play(plain, array['5H']) is null, 'suit match';
  assert assert_legal_play(plain, array['9S']) is null, 'rank match';
  assert assert_legal_play(plain, array['5C']) = 'Card does not match top card', 'no match';
  assert assert_legal_play(plain, array['AS']) is null, 'ace always';

  -- combos
  assert assert_legal_play('{"top_card":"5C","effects":[]}', array['5H','5D']) is null, 'pair';
  assert assert_legal_play('{"top_card":"KH","effects":[]}', array['KH','KD'])
    = 'Invalid card combination', 'kings cannot combine';

  -- penalties
  assert assert_legal_play(pen2, array['2H']) is null, 'two blocks two';
  assert assert_legal_play(pen2, array['AH']) is null, 'ace blocks penalty';
  assert assert_legal_play(pen2, array['5H'])
    = 'Must block penalty with matching card or Ace', 'off-suit cannot block';

  -- questions
  assert assert_legal_play(qtop, array['8H']) is null, 'question matches';
  assert assert_legal_play(qtop, array['8H','5C'])
    = 'Answer must match the question', 'bad answer rejected';

  raise notice 'referee_legality: all assertions passed';
end $$;
