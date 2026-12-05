-- Mirror of the migration applied to Supabase as `kadi_referee_rls_recursion`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- players_member_read queried game_players from inside its own policy
-- (gp.game_id = game_players.game_id), recursing forever on the first
-- authenticated read. RLS never executed before authenticated traffic
-- existed, so nothing caught it until referee_rls.sql. Fix: membership
-- check lives in a SECURITY DEFINER helper (owner bypasses RLS, so the
-- helper's own query terminates), and the policy delegates to it.
-- games/events policies query game_players too, but from other tables,
-- so they now terminate through the fixed policy.

create or replace function is_game_member(p_game_id bigint)
returns boolean language sql security definer set search_path = public as $$
  select exists (select 1 from game_players
                 where game_id = p_game_id and player_id = auth.uid());
$$;

revoke all on function is_game_member(bigint) from public;
revoke all on function is_game_member(bigint) from anon;
grant execute on function is_game_member(bigint) to authenticated;

drop policy if exists players_member_read on game_players;
create policy players_member_read on game_players for select to authenticated
  using (is_game_member(game_id));
