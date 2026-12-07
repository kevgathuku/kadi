-- Mirror of the migration applied to Supabase as `kadi_hand_counts`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- get_hand_counts(): returns hand sizes for all players in a game
-- without exposing the cards. The frontend needs this to render the
-- scoreboard (hand-count per player) since RLS only returns the
-- current user's hand.

create or replace function get_hand_counts(p_game_id bigint)
returns table(player_id uuid, hand_count integer)
language sql security definer set search_path = public as $$
  select h.player_id, coalesce(array_length(h.cards, 1), 0)
    from hands h where h.game_id = p_game_id;
$$;

revoke all on function get_hand_counts(bigint) from public;
grant execute on function get_hand_counts(bigint) to authenticated;
