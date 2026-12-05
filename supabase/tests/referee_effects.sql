-- supabase/tests/referee_effects.sql
-- Unit tests for apply_card_effects() (pure: no auth needed).
-- Same loop as referee_legality.sql: DO + ASSERT, clean run is green.
-- Run: psql "$SUPABASE_BRANCH_URL" -f supabase/tests/referee_effects.sql

do $$
declare
  base jsonb := '{"direction":"clockwise","effects":[]}';
  pen2 jsonb := '{"direction":"clockwise","effects":[{"type":"penalty","penalty-type":"two"}]}';
  r jsonb;
begin
  -- King flips direction, no effects.
  r := apply_card_effects(base, array['KH'], '5C');
  assert r->>'direction' = 'counter-clockwise', 'K reverses';
  assert r->'effects' = '[]'::jsonb, 'K adds no effects';
  assert (r->>'_skip')::int = 1, 'K does not skip';

  -- 2 / 3 create penalties.
  r := apply_card_effects(base, array['2H'], '5C');
  assert r->'effects' @> '[{"type":"penalty","penalty-type":"two"}]', '2 creates penalty';
  r := apply_card_effects(base, array['3H'], '5C');
  assert r->'effects' @> '[{"type":"penalty","penalty-type":"three"}]', '3 creates penalty';

  -- Ace without penalty -> suit selection pending.
  r := apply_card_effects(base, array['AS'], '5C');
  assert r->'effects' @> '[{"type":"select-suit"}]', 'A opens suit selection';

  -- Ace onto a penalty clears it and fixes the blocked suit (no selection).
  r := apply_card_effects(pen2, array['AC'], '2H');
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e
                      where e->>'type' = 'penalty'), 'ace clears penalty';
  assert r->'effects' @>
    '[{"type":"suit-selected","suit":"H","blocked-penalty":true,"blocked-card-rank":"2"}]',
    'ace sets blocked suit';

  -- Blocking with a matching 2 passes the buck unchanged (no stacking).
  r := apply_card_effects(pen2, array['2D'], '2H');
  assert (select count(*) from jsonb_array_elements(r->'effects') e
           where e->>'type' = 'penalty') = 1, 'block leaves single penalty';

  -- Bare questions await an answer; answered questions do not.
  r := apply_card_effects(base, array['QH','8H'], '9H');
  assert r->'effects' @> '[{"type":"awaiting-answer"}]', 'bare questions await answer';
  r := apply_card_effects(base, array['QH','5H'], '9H');
  assert not exists (select 1 from jsonb_array_elements(r->'effects') e
                      where e->>'type' = 'awaiting-answer'), 'answered question clears';

  -- Jacks skip: advance = 1 + jack count.
  r := apply_card_effects(base, array['JH'], '5C');
  assert (r->>'_skip')::int = 2, 'one J skips one';
  r := apply_card_effects(base, array['JH','JD'], '5C');
  assert (r->>'_skip')::int = 3, 'two Js skip two';

  -- Regular card: nothing happens.
  r := apply_card_effects(base, array['5H'], '9H');
  assert r->'effects' = '[]'::jsonb, 'regular play clean';
  assert r->>'direction' = 'clockwise', 'direction kept';
  assert (r->>'_skip')::int = 1, 'no skip';

  raise notice 'referee_effects: all assertions passed';
end $$;
