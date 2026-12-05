-- Mirror of the migration applied to Supabase as `kadi_referee_grants`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Supabase default privileges grant EXECUTE on new functions to anon and
-- authenticated explicitly, so REVOKE FROM public alone left anon holding
-- execute on every referee function. The auth.uid() null checks inside the
-- functions already block anon, but the grant should not exist at all.
-- This revokes anon on all referee functions and removes the default
-- privileges grant so future functions don't inherit it.

revoke all on function shuffled_deck() from anon;
revoke all on function next_seq(bigint) from anon;
revoke all on function create_game(text) from anon;
revoke all on function join_game(text) from anon;
revoke all on function start_game(bigint) from anon;
revoke all on function play_cards(bigint, text[]) from anon;

alter default privileges in schema public revoke execute on functions from anon;
