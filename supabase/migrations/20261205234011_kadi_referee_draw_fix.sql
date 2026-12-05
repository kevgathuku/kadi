-- Mirror of the migration applied to Supabase as `kadi_referee_draw_fix`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Fixes ambiguous column reference in draw_one(): the plpgsql variable
-- `pile` shadowed the game_secrets.pile column in
-- `set pile = pile[2:]`. Caught by referee_flows.sql, which is exactly
-- why stateful tests exist. Fix: qualify the column.
-- (recycle_pile() has no such clash: its variable is `newpile`.)

create or replace function draw_one(p_game_id bigint, p_player uuid, p_maintain_kadi boolean default false)
returns text language plpgsql security definer set search_path = public as $$
declare pile text[]; card text; st text;
begin
  select gs.pile into pile from game_secrets gs where gs.game_id = p_game_id;
  if pile is null or coalesce(array_length(pile, 1), 0) = 0 then
    if not recycle_pile(p_game_id) then return null; end if;
    select gs.pile into pile from game_secrets gs where gs.game_id = p_game_id;
    if pile is null or coalesce(array_length(pile, 1), 0) = 0 then return null; end if;
  end if;
  card := pile[1];
  update game_secrets set pile = game_secrets.pile[2:] where game_id = p_game_id;
  update hands set cards = cards || card
   where game_id = p_game_id and player_id = p_player;
  select status into st from game_players
   where game_id = p_game_id and player_id = p_player;
  if not (p_maintain_kadi and st = 'kadi') then
    update game_players set status = 'normal'
     where game_id = p_game_id and player_id = p_player;
  end if;
  return card;
end $$;
