---
title: A forced question draw must preserve the recycled discard pile
author: Kevin
date: 2026-12-26
branch: cards-qxk.3
id: l-c547a8cd
scope: repo
status: active
src: agent
---

## Decided
Keep the post-draw discard pile because a recycled card belongs in the player's hand once drawn.

## Tried and ruled out
A two-seat fixture plays the final queen while declaring Kadi and then answers from an empty deck. Local PostgreSQL and Clojure both mark the actor cardless, draw the previous top card, restore normal status and pass to the opponent. SQL alone leaves the drawn card in the discard pile.

## Watch out
In the code: answer_question in 20261205232027_kadi_referee_effects.sql writes back its pre-draw snapshot after draw_one may have recycled the discard pile. Clojure removes awaiting-answer from the post-draw state.
