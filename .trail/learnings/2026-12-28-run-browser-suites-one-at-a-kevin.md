---
title: Run browser suites one at a time because they share test fixtures
author: Kevin
date: 2026-12-28
branch: develop
id: l-0040f3d9
scope: repo
status: active
src: agent
touches:
  - e2e/game.spec.mjs
  - public/index.html
  - resources/public/css/game.css
  - src/kadi/client/app.cljs
---

## Decided
Run Playwright verification and visual audits sequentially when they use the same local game fixture.

## Tried and ruled out
Running the main suite alongside a temporary screenshot spec created competing player profiles and trace writers. A trace cleanup error stopped the fixture teardown and left disposable test players behind. The app assertions themselves were not the source of those errors.

## Watch out
In the code: e2e/game.spec.mjs uses the fixed usernames Player One and Player Two with a unique database constraint. Playwright also clears and reuses test-results. A distinct output directory alone does not isolate database fixtures. When investigating leftovers, verify their account identifiers belong to the failed local run before cleanup.
