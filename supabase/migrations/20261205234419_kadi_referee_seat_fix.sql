-- Mirror of the migration applied to Supabase as `kadi_referee_seat_fix`.
-- Convention: file first, then apply verbatim via MCP apply_migration.
-- Applied to project fpnkujujbryatmdgubpd.
--
-- Same bug class as the draw_one fix: in next_seat_player() the plpgsql
-- variable `seat` shadowed the game_players.seat column. Caught by
-- referee_flows.sql the moment play_cards reached turn advance.

create or replace function next_seat_player(p_game_id bigint, p_from uuid, p_skip integer, p_direction text)
returns uuid language plpgsql security definer set search_path = public as $$
declare seat int; cnt int; tgt int;
begin
  select gp.seat into seat from game_players gp
   where gp.game_id = p_game_id and gp.player_id = p_from;
  select count(*) into cnt from game_players where game_id = p_game_id;
  if p_direction = 'counter-clockwise' then
    tgt := (seat - p_skip % cnt + cnt) % cnt;
  else
    tgt := (seat + p_skip) % cnt;
  end if;
  return (select gp.player_id from game_players gp
           where gp.game_id = p_game_id and gp.seat = tgt);
end $$;
