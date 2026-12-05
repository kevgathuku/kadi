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

-- Coverage block 2: branches the first suite did not reach.
do $$
declare
  plain jsonb := '{"top_card":"9H","effects":[]}';
  pen3  jsonb := '{"top_card":"9H","effects":[{"type":"penalty","penalty-type":"three"}]}';
  asuit jsonb := '{"top_card":"9H","effects":[{"type":"suit-selected","suit":"D"}]}';
  blocked jsonb := '{"top_card":"AS","effects":[{"type":"suit-selected","suit":"H","blocked-penalty":true,"blocked-card-rank":"2"}]}';
  await jsonb := '{"top_card":"9H","effects":[{"type":"awaiting-answer"}]}';
begin
  -- Empty play and awaiting-answer gate.
  assert assert_legal_play(plain, array[]::text[]) = 'Must play at least one card', 'empty rejected';
  assert assert_legal_play(await, array['5H']) = 'Must draw to answer the question first', 'answer gate';

  -- Three-penalty mirror of the two-penalty tests.
  assert assert_legal_play(pen3, array['3H']) is null, 'three blocks three';
  assert assert_legal_play(pen3, array['AH']) is null, 'ace blocks three';
  assert assert_legal_play(pen3, array['2H']) = 'Must block penalty with matching card or Ace', 'no cross-block';

  -- Same-rank combos beyond the tested pair.
  assert assert_legal_play('{"top_card":"2C","effects":[]}', array['2H','2D']) is null, 'twos combo';
  assert assert_legal_play('{"top_card":"JH","effects":[]}', array['JD','JC']) is null, 'jacks combo';
  assert assert_legal_play('{"top_card":"KD","effects":[]}', array['KH']) is null, 'lone king';

  -- Action suit: only the named suit passes.
  assert assert_legal_play(asuit, array['5D']) is null, 'action suit match';
  assert assert_legal_play(asuit, array['5C']) = 'Card does not match top card', 'action suit enforced';

  -- Ace-blocks-penalty nuance: blocked rank bypasses suit.
  assert assert_legal_play(blocked, array['2D']) is null, 'blocked rank bypasses suit';
  assert assert_legal_play(blocked, array['2H']) is null, 'blocked suit still works';
  assert assert_legal_play(blocked, array['5C']) = 'Card does not match top card', 'other suits rejected';

  -- Question sequences and answers.
  assert assert_legal_play('{"top_card":"QH","effects":[]}', array['QS','8D'])
    = 'Question cards must match each other', 'sequence must chain';
  assert assert_legal_play('{"top_card":"QH","effects":[]}', array['QH','5H','5D']) is null, 'matching answers';
  assert assert_legal_play('{"top_card":"QH","effects":[]}', array['QH','5H','6H'])
    = 'Answer must match the question', 'answers share rank';
  assert assert_legal_play('{"top_card":"QH","effects":[]}', array['QH','5H','8C'])
    = 'Answer must match the question', 'no questions in answers';

  raise notice 'referee_legality block 2: all assertions passed';
end $$;
