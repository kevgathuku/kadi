-- Mirror of the migration applied to Supabase as `kadi_referee_publication`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Realtime wiring (backend half): the frontend (.3) subscribes to game rows
-- and events, but Postgres only broadcasts tables in the publication.
-- game_secrets is deliberately excluded: the pile must never leave the DB.
-- RLS still applies to every broadcast frame, so subscribers receive only
-- rows they could SELECT (own hand, member games).
-- NOTE: the Supabase dashboard "Realtime" toggle / replication settings are
-- a manual complement; this migration is the versioned half.

alter publication supabase_realtime add table games;
alter publication supabase_realtime add table game_events;
alter publication supabase_realtime add table game_players;
alter publication supabase_realtime add table hands;
