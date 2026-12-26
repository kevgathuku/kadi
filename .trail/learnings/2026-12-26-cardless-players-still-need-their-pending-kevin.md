---
title: Cardless players still need their pending action and penalty draws must preserve recycling
author: Kevin
date: 2026-12-26
branch: cards-qxk.3
id: l-6f332c8c
scope: repo
status: active
src: agent
---

## Decided
Treat the final-Queen browser flow and the penalty recycle as separate regression cases. The former chooses the wrong action while the latter persists stale SQL state.

## Tried and ruled out
Local PostgreSQL and JVM fixtures verified both cases. With a normal draw after the final Queen, the SQL referee passes the turn because draw_card does not consume awaiting-answer. With one card in the deck, accepting a draw-two penalty recycles the earlier discard, but SQL then restores that discard even though it is in the hand.

## Watch out
In the code: the shared play-view checks cardless before awaiting-answer, so the browser renders Draw Card instead of Draw to Answer. The SQL accept_penalty function in 20261205232027_kadi_referee_effects.sql has the same pre-draw snapshot overwrite as answer_question. Test both forced-draw consumers when changing that SQL.
