-- Mirror of the migration applied to Supabase as `kadi_initial_schema`.
-- Convention: author the migration as a file here FIRST, then apply its
-- exact contents via MCP apply_migration. Never apply SQL that isn't saved
-- in this directory; the file is the record of db state.
-- Applied to project fpnkujujbryatmdgubpd.

-- Kadi initial schema: event-sourced games, ported from SQLite (games, game_events, hands, game_players).
-- Write path is reserved for SECURITY DEFINER referee functions (next migration):
-- RLS denies all direct writes; policies below grant reads only.

create table games (
  id bigint generated always as identity primary key,
  short_code text unique not null,
  state jsonb not null default '{}',
  state_sequence integer not null default 0,
  status text not null default 'lobby',
  current_player_id uuid,
  created_at timestamptz not null default now()
);

create table game_players (
  game_id bigint not null references games (id) on delete cascade,
  player_id uuid not null,
  seat integer not null,
  primary key (game_id, player_id)
);

create table game_events (
  id bigint generated always as identity primary key,
  game_id bigint not null references games (id) on delete cascade,
  sequence_number integer not null,
  event_id text unique not null,
  event_type text not null,
  event_data jsonb not null default '{}',
  created_at timestamptz not null default now(),
  unique (game_id, sequence_number)
);
create index game_events_game_seq on game_events (game_id, sequence_number);

create table hands (
  game_id bigint not null references games (id) on delete cascade,
  player_id uuid not null,
  cards text[] not null default '{}',
  primary key (game_id, player_id)
);

alter table games enable row level security;
alter table game_players enable row level security;
alter table game_events enable row level security;
alter table hands enable row level security;

-- Members can see their game's row.
create policy games_member_read on games for select to authenticated
  using (exists (select 1 from game_players gp
                 where gp.game_id = games.id and gp.player_id = auth.uid()));

-- Members can read the event log (needed to fold state).
create policy events_member_read on game_events for select to authenticated
  using (exists (select 1 from game_players gp
                 where gp.game_id = game_events.game_id and gp.player_id = auth.uid()));

-- Seating is visible to members (needed to render the table).
create policy players_member_read on game_players for select to authenticated
  using (exists (select 1 from game_players gp
                 where gp.game_id = game_players.game_id and gp.player_id = auth.uid()));

-- A hand is visible only to its owner. No other hand policy exists.
create policy hands_owner_read on hands for select to authenticated
  using (player_id = auth.uid());

-- No insert/update/delete policies: all direct writes denied.
-- Writes go through referee functions (security definer) in a later migration.
