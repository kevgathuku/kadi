-- Mirror of the migration applied to Supabase as `kadi_profiles`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- profiles: username as display identity. Email stays in auth.users (private,
-- never exposed to other players). Login remains email-only — Supabase Auth
-- has no username credential; this table is cosmetic, keyed to auth.uid().
-- Uniqueness is case-insensitive via a functional unique index on
-- lower(username); minimum length 3 is a CHECK constraint.

create table profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text not null check (char_length(username) >= 3),
  created_at timestamptz not null default now()
);

create unique index profiles_username_lower_idx on profiles (lower(username));

alter table profiles enable row level security;

-- Usernames are semi-public display identity: any authenticated user may read
-- (needed to render opponent names). Email is NOT stored here, so reading
-- profiles leaks no PII.
create policy profiles_select on profiles for select to authenticated
  using (true);

-- Only the owner creates/updates their own row. No delete policy: profiles
-- live as long as the auth user, and on delete cascade removes them.
create policy profiles_insert on profiles for insert to authenticated
  with check (id = auth.uid());
create policy profiles_update on profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
