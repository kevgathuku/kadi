-- supabase/tests/referee_properties.sql
-- Property-style tests: randomized inputs, invariant assertions, seeded RNG.
-- setseed() makes every run byte-reproducible: a failure prints its inputs,
-- and re-running with the same seed replays the exact case (poor man's
-- shrinking). One DO block; clean run is green.
-- Run: psql "$SUPABASE_BRANCH_URL" -f supabase/tests/referee_properties.sql
--
-- NOTE: the tried-cards variable is named try_cards (not cards) because a
-- plpgsql variable named `cards` would shadow the hands.cards column in
-- every query in this block. See migrations kadi_referee_draw_fix /
-- kadi_referee_seat_fix for why this matters.

do $$
declare
  suits text[] := array['S','H','D','C'];
  ranks text[] := array['A','2','3','4','5','6','7','8','9','10','J','Q','K'];
  s text; r text; deck text[]; tmp text[];
  i int; g int; a int; gid bigint;
  players uuid[]; p uuid; cur uuid; hand text[]; pick text[];
  k int; pilelen int; playedlen int; hands_total int;
  st jsonb; top text; eff jsonb; try_cards text[];
  accepted int := 0; rejected int := 0;
begin
  perform setseed(0.1701);

  -- P1: shuffle determinism. Same seed -> identical deck (replay depends on it).
  deck := (select array_agg(c order by random())
             from (select unnest(shuffled_deck()) c) t);
  perform setseed(0.1701);
  tmp := (select array_agg(c order by random())
            from (select unnest(shuffled_deck()) c) t);
  assert deck = tmp, 'shuffle is seed-deterministic';

  -- P2: opener validity over many shuffles (statistical proof of the swap).
  for i in 1..30 loop
    players := array[gen_random_uuid(), gen_random_uuid()];
    insert into games (short_code, status, state, state_sequence, current_player_id)
      values ('PROP' || i, 'lobby', '{}', 0, null) returning id into gid;
    insert into game_players (game_id, player_id, seat)
      values (gid, players[1], 0), (gid, players[2], 1);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', players[1])::text, true);
    st := start_game(gid);
    top := st->>'top_card';
    assert card_rank(top) not in ('J', '2', '3'), 'opener valid, got ' || top;
    assert (select array_length(h.cards, 1) from hands h where h.game_id = gid and h.player_id = players[1]) = 4, 'deal 4';
    assert (select array_length(gs.pile, 1) from game_secrets gs where gs.game_id = gid) = 43, 'pile 43';
    delete from games where id = gid;
  end loop;

  -- P3: assert_legal_play totality. Random cards x tops x effects: never raises.
  for i in 1..200 loop
    try_cards := (select coalesce(array_agg(x order by random()), '{}')
                from (select (suits[1+floor(random()*4)::int] ||
                              ranks[1+floor(random()*13)::int]) x
                      from generate_series(1, 1 + floor(random()*3)::int)) s);
    top := suits[1+floor(random()*4)::int] || ranks[1+floor(random()*13)::int];
    case floor(random()*4)::int
      when 1 then eff := '[{"type":"penalty","penalty-type":"two"}]'::jsonb;
      when 2 then eff := '[{"type":"awaiting-answer"}]'::jsonb;
      when 3 then eff := '[{"type":"suit-selected","suit":"D"}]'::jsonb;
      else eff := '[]'::jsonb;
    end case;
    st := jsonb_build_object('top_card', top, 'effects', eff);
    begin
      perform assert_legal_play(st, try_cards);
    exception when others then
      raise exception 'totality violated on % / % / %: %',
        try_cards, top, eff, SQLERRM;
    end;
  end loop;

  -- P4: conservation fuzz. Random games, random attempts; every accepted
  -- action must preserve the 52-card invariant across hands+pile+stack.
  for g in 1..5 loop
    players := array[]::uuid[];
    for i in 1..(2 + floor(random()*3)::int) loop
      players := players || gen_random_uuid();
    end loop;
    deck := array[]::text[];
    foreach s in array suits loop
      foreach r in array ranks loop
        deck := deck || (r || s);
      end loop;
    end loop;
    deck := (select array_agg(c order by random()) from (select unnest(deck) c) t);
    -- Sequential deal: hands take deck[1..4n], top is next, pile is the rest.
    -- (Positional deck[17] would strand cards when n < 4.)
    top := deck[array_length(players, 1) * 4 + 1];
    insert into games (short_code, status, state, state_sequence, current_player_id)
      values ('FZ' || g, 'live',
        jsonb_build_object('status','live','top_card',top,
          'played_stack', jsonb_build_array(top),
          'current_player_id', players[1], 'direction','clockwise',
          'cards_per_player',4,'effects','[]'::jsonb),
        0, players[1]) returning id into gid;
    for i in 1..array_length(players, 1) loop
      insert into game_players (game_id, player_id, seat) values (gid, players[i], i - 1);
      insert into hands (game_id, player_id, cards)
        values (gid, players[i], deck[(i-1)*4+1 : i*4]);
    end loop;
    -- Full remainder stays in the pile: the 52-card universe must be
    -- exact from setup, or conservation is meaningless. (Recycling is
    -- covered deterministically below, not left to chance.)
    update game_secrets set pile = deck[array_length(players, 1) * 4 + 2 : 52] where game_id = gid;
    if not exists (select 1 from game_secrets where game_id = gid) then
      insert into game_secrets (game_id, pile)
        values (gid, deck[array_length(players, 1) * 4 + 2 : 52]);
    end if;

    for a in 1..12 loop
      select current_player_id, state into cur, st from games where id = gid;
      exit when (select status from games where id = gid) <> 'live';
      select h.cards into hand from hands h where h.game_id = gid and h.player_id = cur;
      perform set_config('request.jwt.claims', jsonb_build_object('sub', cur)::text, true);
      begin
        if random() < 0.3 or coalesce(array_length(hand, 1), 0) = 0 then
          perform draw_card(gid);
        else
          k := least(1 + floor(random()*3)::int, array_length(hand, 1));
          select coalesce(array_agg(x), '{}') into pick from (
            select x from unnest(hand) x order by random() limit k) s;
          perform play_cards(gid, pick);
        end if;
        accepted := accepted + 1;
        select coalesce(sum(array_length(h.cards, 1)), 0) into hands_total
          from hands h where h.game_id = gid;
        select coalesce(array_length(gs.pile, 1), 0) into pilelen
          from game_secrets gs where gs.game_id = gid;
        select jsonb_array_length(coalesce(state->'played_stack', '[]'::jsonb)) into playedlen
          from games where id = gid;
        assert hands_total + pilelen + playedlen = 52,
          'conservation violated: hands=' || hands_total || ' pile=' || pilelen || ' stack=' || playedlen;
      exception when others then
        rejected := rejected + 1;  -- illegal random attempts are expected
      end;
    end loop;
    delete from games where id = gid;
  end loop;

  -- P5: forced recycle. One-card pile, two-card stack: first draw takes the
  -- pile head, second draw recycles the stack and keeps going.
  insert into games (short_code, status, state, state_sequence, current_player_id)
    values ('RCY', 'live',
      jsonb_build_object('status','live','top_card','9H',
        'played_stack', jsonb_build_array('5C', '9H'),
        'current_player_id', players[1], 'direction','clockwise',
        'cards_per_player',4,'effects','[]'::jsonb),
      0, players[1]) returning id into gid;
  insert into game_players (game_id, player_id, seat) values (gid, players[1], 0), (gid, players[2], 1);
  insert into hands (game_id, player_id, cards) values (gid, players[1], array['9S']);
  insert into game_secrets (game_id, pile) values (gid, array['AH']);
  assert draw_one(gid, players[1]) = 'AH', 'takes pile head';
  assert draw_one(gid, players[1]) = '5C', 'recycles then draws';
  select state->'played_stack' into st from games where id = gid;
  assert st = '["9H"]'::jsonb, 'stack collapsed by recycle';
  delete from games where id = gid;

  raise notice 'referee_properties: accepted=%, rejected=%, all invariants held', accepted, rejected;
end $$;
