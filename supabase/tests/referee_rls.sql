-- supabase/tests/referee_rls.sql
-- RLS read-visibility: who can see what. Plain SQL (no DO): role switching
-- with SET ROLE is unreliable inside DO blocks, so every check is a
-- FAIL-select -- a clean run returns zero rows, any row is a violation.
-- Run whole file in one session (claims + role persist across statements):
--   psql "$SUPABASE_BRANCH_URL" -f supabase/tests/referee_rls.sql
-- Must return no rows. SET ROLE back to postgres before cleanup.

-- Fixture as postgres (bypasses RLS): G1 seated p1/p2, G2 seated p3/p4.
insert into games (short_code, status, state, state_sequence, current_player_id) values
  ('RLS1', 'live', jsonb_build_object('status','live','top_card','9H','current_player_id','11111111-1111-1111-1111-111111111111','direction','clockwise','effects','[]'::jsonb), 1, '11111111-1111-1111-1111-111111111111'),
  ('RLS2', 'live', jsonb_build_object('status','live','top_card','5C','current_player_id','33333333-3333-3333-3333-333333333333','direction','clockwise','effects','[]'::jsonb), 1, '33333333-3333-3333-3333-333333333333');
insert into game_players (game_id, player_id, seat)
  select g.id, p.pid, p.seat from games g cross join (values
    ('RLS1', '11111111-1111-1111-1111-111111111111'::uuid, 0),
    ('RLS1', '22222222-2222-2222-2222-222222222222'::uuid, 1),
    ('RLS2', '33333333-3333-3333-3333-333333333333'::uuid, 0),
    ('RLS2', '44444444-4444-4444-4444-444444444444'::uuid, 1)) p(code, pid, seat)
  where g.short_code = p.code;
insert into game_events (game_id, sequence_number, event_id, event_type, event_data)
  select g.id, 1, 'rls-' || g.short_code, 'game-started', '{}' from games g where g.short_code in ('RLS1','RLS2');
insert into hands (game_id, player_id, cards)
  select g.id, gp.player_id, array['9S'] from games g join game_players gp on gp.game_id = g.id
  where g.short_code in ('RLS1','RLS2');
insert into game_secrets (game_id, pile)
  select id, array['AH'] from games where short_code in ('RLS1','RLS2');

-- As p1 (G1 member): sees G1 only, own hand only, never secrets.
set role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', false);
select 'FAIL: p1 games' where (select count(*) from games) <> 1;
select 'FAIL: p1 wrong game' where not exists (select 1 from games where short_code = 'RLS1');
select 'FAIL: p1 events' where (select count(*) from game_events) <> 1;
select 'FAIL: p1 seating' where (select count(*) from game_players) <> 2;
select 'FAIL: p1 hands' where (select count(*) from hands) <> 1;
select 'FAIL: p1 others hand' where exists (select 1 from hands where player_id = '22222222-2222-2222-2222-222222222222');
select 'FAIL: p1 secrets' where exists (select 1 from game_secrets);

-- As p3 (G2 member, G1 stranger): G1 invisible in every table.
select set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', false);
select 'FAIL: p3 games' where (select count(*) from games) <> 1;
select 'FAIL: p3 sees G1' where exists (select 1 from games where short_code = 'RLS1');
select 'FAIL: p3 events' where (select count(*) from game_events) <> 1;
select 'FAIL: p3 hands' where (select count(*) from hands) <> 1;
select 'FAIL: p3 G1 hand' where exists (select 1 from hands h join games g on g.id = h.game_id where g.short_code = 'RLS1');
select 'FAIL: p3 secrets' where exists (select 1 from game_secrets);

-- As anon (no claims): sees nothing.
set role anon;
select 'FAIL: anon games' where exists (select 1 from games);
select 'FAIL: anon events' where exists (select 1 from game_events);
select 'FAIL: anon hands' where exists (select 1 from hands);
select 'FAIL: anon players' where exists (select 1 from game_players);
select 'FAIL: anon secrets' where exists (select 1 from game_secrets);

-- Referee tables are written through RPCs. Profiles allow owner-managed writes.
select format('FAIL: write policy %I on %I (%s)', policyname, tablename, cmd)
  from pg_policies
 where schemaname = 'public'
   and tablename in ('games', 'game_players', 'game_events', 'hands', 'game_secrets')
   and cmd in ('ALL', 'INSERT', 'UPDATE', 'DELETE');

-- Cleanup as postgres.
reset role;
delete from games where short_code in ('RLS1', 'RLS2');
