-- Mirror of the migration applied to Supabase as `kadi_deck_count`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- get_deck_count(): returns the pile size without exposing the cards.
-- game_secrets has no SELECT policy (deck must stay hidden), so the
-- frontend needs this RPC to display "N cards in deck".

create or replace function get_deck_count(p_game_id bigint)
returns integer language sql security definer set search_path = public as $$
  select coalesce(array_length(gs.pile, 1), 0)
    from game_secrets gs where gs.game_id = p_game_id;
$$;

revoke all on function get_deck_count(bigint) from public;
grant execute on function get_deck_count(bigint) to authenticated;
