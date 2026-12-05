-- Mirror of the migration applied to Supabase as `kadi_referee_drop_overload`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Migration 03 created play_cards(bigint, text[]); migration 06 replaced it
-- with play_cards(bigint, text[], boolean) (defaulted). The default makes
-- 2-argument calls ambiguous, so the old overload goes. Caught by
-- referee_flows.sql.

drop function if exists play_cards(bigint, text[]);
