import { writeFile } from 'node:fs/promises';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { test as base, expect } from '@playwright/test';
import { createClient } from '@supabase/supabase-js';

const localUrl = 'http://127.0.0.1:55321';

function localConfig() {
  let output;
  try {
    output = execFileSync('./node_modules/.bin/supabase', ['status', '-o', 'env'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    });
  } catch {
    throw new Error('Start the local Supabase stack first with `supabase start`.');
  }
  const values = Object.fromEntries([...output.matchAll(/^([A-Z_]+)=(?:"([^"]*)"|'([^']*)'|([^\r\n]*))$/gm)]
    .map(([, key, doubleQuoted, singleQuoted, plain]) => [key, doubleQuoted ?? singleQuoted ?? plain]));
  const url = values.API_URL;
  if (!url || !['127.0.0.1', 'localhost'].includes(new URL(url).hostname)) {
    throw new Error('Playwright only accepts a local Supabase API URL.');
  }
  if (url !== localUrl || !values.SERVICE_ROLE_KEY || !values.ANON_KEY) {
    throw new Error(`Local Supabase must be running at ${localUrl} with status output containing its local keys.`);
  }
  return { url, serviceKey: values.SERVICE_ROLE_KEY, publicKey: values.ANON_KEY };
}

const test = base.extend({
  game: async ({ browser }, use, testInfo) => {
    const config = localConfig();
    const admin = createClient(config.url, config.serviceKey, { auth: { persistSession: false } });
    const run = { admin, users: [], contexts: [], log: [], gameId: null };
    try {
      const p1 = await addPlayer(run, browser, config, 'Player One');
      const p2 = await addPlayer(run, browser, config, 'Player Two');
      await p1.page.goto('/');
      await p2.page.goto('/');
      await expect(p1.page.getByText('Hi, Player One')).toBeVisible();
      await expect(p2.page.getByText('Hi, Player Two')).toBeVisible();
      await expect(p1.page.getByRole('button', { name: 'Create Game' })).toBeVisible();
      await p1.page.getByRole('button', { name: 'Create Game' }).click();
      await expect(p1.page.locator('.game-code code')).toHaveText(/^[A-Z0-9]{6}$/);
      await expect(p1.page.getByRole('navigation', { name: 'Main navigation' })
        .getByRole('link', { name: 'Kadi', exact: true })).toBeVisible();
      const code = await p1.page.locator('.game-code code').innerText();
      run.code = code;
      const { data: createdGame, error: createLookupError } = await admin.from('games').select('id').eq('short_code', code).maybeSingle();
      if (createLookupError || !createdGame) throw createLookupError ?? new Error(`Create Game did not persist code ${code}.`);
      await p1.page.getByRole('link', { name: 'Kadi', exact: true }).click();
      const lobbyRow = p1.page.getByRole('listitem').filter({ hasText: `Game ${code}` });
      await expect(lobbyRow.getByText('Lobby', { exact: true })).toBeVisible();
      await expect(lobbyRow.getByText('1 player', { exact: true })).toBeVisible();
      await lobbyRow.getByRole('link', { name: `Continue game ${code}` }).click();
      await expect(p1.page.locator('.game-code code')).toHaveText(code);
      await p2.page.getByRole('link', { name: 'Join Game' }).click();
      await p2.page.locator('#code').fill(code);
      await expect(p2.page.locator('#code')).toHaveValue(code);
      await p2.page.getByRole('button', { name: 'Join Game' }).click();
      await expect(p2.page.locator('.game-code code')).toHaveText(code);
      await p1.page.getByRole('button', { name: 'Refresh' }).click();
      await expect(p1.page.getByRole('button', { name: 'Start Game' })).toBeVisible();
      await p1.page.getByRole('button', { name: 'Start Game' }).click();
      await expect(p1.page.locator('#my-hand')).toBeVisible();
      await expect(p2.page.locator('#my-hand')).toBeVisible();
      const { data: gameRow, error } = await admin.from('games').select('id,state_sequence').eq('short_code', code).single();
      if (error) throw error;
      run.gameId = gameRow.id;
      run.p1 = p1;
      run.p2 = p2;
      run.eventSequence = gameRow.state_sequence;
      await use(run);
    } finally {
      if (run.gameId === null && run.code) {
        const { data: partialGame } = await admin.from('games').select('id').eq('short_code', run.code).maybeSingle();
        run.gameId = partialGame?.id ?? null;
      }
      if (run.gameId !== null) {
        const { data: events } = await admin.from('game_events')
          .select('sequence_number,event_type,event_data').eq('game_id', run.gameId).order('sequence_number');
        const log = JSON.stringify({ code: run.code, steps: run.log, events }, null, 2);
        await writeFile(testInfo.outputPath('browser-game-log.json'), log);
        await testInfo.attach('browser-game-log.json', {
          body: Buffer.from(log),
          contentType: 'application/json',
        });
        await admin.from('games').delete().eq('id', run.gameId);
      }
      for (const context of run.contexts) await context.close();
      for (const user of run.users) await admin.auth.admin.deleteUser(user.id);
    }
  },
});

async function addPlayer(run, browser, config, username) {
  const email = `e2e-${randomUUID()}@example.test`;
  const password = randomUUID();
  const { data: created, error: createError } = await run.admin.auth.admin.createUser({
    email, password, email_confirm: true,
  });
  if (createError) throw createError;
  run.users.push(created.user);
  const userClient = createClient(config.url, config.publicKey, { auth: { persistSession: false } });
  const { data: signedIn, error: signInError } = await userClient.auth.signInWithPassword({ email, password });
  if (signInError) throw signInError;
  const { error: profileError } = await run.admin.from('profiles').upsert({ id: created.user.id, username });
  if (profileError) throw profileError;
  const context = await browser.newContext();
  run.contexts.push(context);
  await context.addInitScript(({ storageKey, session }) => {
    localStorage.setItem(storageKey, JSON.stringify(session));
  }, { storageKey: userClient.auth.storageKey, session: signedIn.session });
  return { id: created.user.id, name: username, page: await context.newPage() };
}

async function seed(run, { current = run.p1, p1Hand, p2Hand, pile, top, stack, effects = [] }) {
  const state = {
    status: 'live',
    top_card: top,
    current_player_id: current.id,
    direction: 'clockwise',
    effects,
    played_stack: stack,
  };
  const { error: handsError } = await run.admin.from('hands').upsert([
    { game_id: run.gameId, player_id: run.p1.id, cards: p1Hand },
    { game_id: run.gameId, player_id: run.p2.id, cards: p2Hand },
  ], { onConflict: 'game_id,player_id' });
  if (handsError) throw handsError;
  const { error: pileError } = await run.admin.from('game_secrets').upsert({ game_id: run.gameId, pile });
  if (pileError) throw pileError;
  const { error: statusError } = await run.admin.from('game_players').update({ status: 'normal' }).eq('game_id', run.gameId);
  if (statusError) throw statusError;
  const sequence = ++run.eventSequence;
  const { error: gameError } = await run.admin.from('games').update({
    state, status: 'live', current_player_id: current.id, state_sequence: sequence,
  }).eq('id', run.gameId);
  if (gameError) throw gameError;
  const { error: eventError } = await run.admin.from('game_events').insert({
    game_id: run.gameId, sequence_number: sequence, event_id: `e2e-${run.gameId}-${sequence}`,
    event_type: 'e2e-fixture', event_data: { top },
  });
  if (eventError) throw eventError;
  await Promise.all([run.p1.page.reload(), run.p2.page.reload()]);
  await Promise.all([expect(run.p1.page.locator('#my-hand')).toBeVisible(), expect(run.p2.page.locator('#my-hand')).toBeVisible()]);
}

async function view(page) {
  return {
    current: await page.locator('.scoreboard__row--active .scoreboard__name').innerText(),
    deck: Number((await page.locator('.game-meta').innerText()).match(/^(\d+) cards in deck/)?.[1]),
    ownCards: await page.locator('#my-hand .playing-card').count(),
  };
}

async function assertBoth(run, { current, deck, p1Cards, p2Cards }) {
  const snapshots = {};
  for (const [page, own, other] of [
    [run.p1.page, p1Cards, p2Cards],
    [run.p2.page, p2Cards, p1Cards],
  ]) {
    await expect.poll(async () => (await view(page)).current).toBe(current.name);
    await expect.poll(async () => (await view(page)).deck).toBe(deck);
    await expect.poll(async () => (await view(page)).ownCards).toBe(own);
    const ownName = page === run.p1.page ? run.p1.name : run.p2.name;
    const ownRow = page.locator('.scoreboard__row').filter({ hasText: ownName });
    const otherName = page === run.p1.page ? run.p2.name : run.p1.name;
    const otherRow = page.locator('.scoreboard__row').filter({ hasText: otherName });
    const ownPublic = ownRow.locator('.scoreboard__mini-card');
    const otherPublic = otherRow.locator('.scoreboard__mini-card');
    await expect.poll(() => ownPublic.count()).toBe(own);
    await expect.poll(() => otherPublic.count()).toBe(other);
    const actual = await view(page);
    snapshots[ownName] = {
      current: actual.current,
      deck: actual.deck,
      privateHandCount: own,
      publicHandCounts: { [ownName]: await ownPublic.count(), [otherName]: await otherPublic.count() },
    };
  }
  return snapshots;
}

async function step(run, action, actor, expected, eventType, perform) {
  try {
    await perform();
    const visibleState = await assertBoth(run, expected);
    const { data: event, error } = await run.admin.from('game_events')
      .select('sequence_number,event_type').eq('game_id', run.gameId)
      .order('sequence_number', { ascending: false }).limit(1).single();
    if (error) throw error;
    expect(event.sequence_number).toBe(run.eventSequence + 1);
    expect(event.event_type).toBe(eventType);
    run.eventSequence = event.sequence_number;
    run.log.push({ action, actor: actor.name, refereeEvent: event, visibleState });
  } catch (error) {
    run.log.push({ action, actor: actor.name, error: String(error) });
    throw error;
  }
}

async function play(page, card, declare = false) {
  await page.locator('#my-hand .playing-card').filter({ hasText: card }).click();
  if (declare) await page.getByLabel('Declare Kadi').check();
  await page.locator('.btn-action-block').click();
}

test('two-player browser game covers special cards, draw, Kadi, and reload recovery', async ({ game }) => {
  await seed(game, {
    p1Hand: ['5H', 'JH', 'KH', 'QH'],
    p2Hand: ['6H', '7H', '8H', '9H'],
    pile: ['2C', '10H', '4S'],
    top: '4H', stack: ['4H'],
  });
  const p1 = game.p1;
  const p2 = game.p2;
  const state = (current, deck, p1Cards, p2Cards) => ({ current, deck, p1Cards, p2Cards });
  await assertBoth(game, state(p1, 3, 4, 4));
  await step(game, 'play 5H', p1, state(p2, 3, 3, 4), 'cards-played', () => play(p1.page, '5♥'));
  await p2.page.reload();
  const reloadState = await assertBoth(game, state(p2, 3, 3, 4));
  game.log.push({ action: 'reload P2 midgame', actor: p2.name, visibleState: reloadState });
  await step(game, 'voluntary draw', p2, state(p1, 2, 3, 5), 'card-drawn', () => p2.page.getByRole('button', { name: 'Draw Card' }).click());
  await step(game, 'play Jack', p1, state(p1, 2, 2, 5), 'cards-played', () => play(p1.page, 'J♥'));
  await step(game, 'play King', p1, state(p2, 2, 1, 5), 'cards-played', () => play(p1.page, 'K♥'));
  await step(game, 'play 6H', p2, state(p1, 2, 1, 4), 'cards-played', () => play(p2.page, '6♥'));
  await step(game, 'play Queen', p1, state(p1, 2, 0, 4), 'cards-played', () => play(p1.page, 'Q♥'));
  await expect(p1.page.getByRole('button', { name: 'Draw to Answer' })).toBeVisible();
  await expect(p2.page.getByRole('button', { name: 'Draw to Answer' })).toHaveCount(0);
  await step(game, 'answer Queen', p1, state(p2, 1, 1, 4), 'question-answered', () => p1.page.getByRole('button', { name: 'Draw to Answer' }).click());
  await step(game, 'play 7H', p2, state(p1, 1, 1, 3), 'cards-played', () => play(p2.page, '7♥'));
  await p1.page.locator('#my-hand .playing-card').filter({ hasText: '10♥' }).waitFor();
  await step(game, 'declare Kadi and finish', p1, state(p2, 1, 0, 3), 'cards-played', async () => {
    await p1.page.locator('#my-hand .playing-card').filter({ hasText: '10♥' }).click();
    await p1.page.locator('#my-hand .kadi-toggle-text-sm').click();
    await p1.page.locator('.btn-action-block').click();
  });
  await expect(p1.page.locator('.game-finished-banner')).toContainText(`Winner: ${p1.name}`);
  await expect(p2.page.locator('.game-finished-banner')).toContainText(`Winner: ${p1.name}`);
});

test('answering a final Queen recycles the played stack and updates both browsers', async ({ game }) => {
  await seed(game, {
    p1Hand: [], p2Hand: ['6H'], pile: [], top: 'QH', stack: ['4D', '5S', 'QH'],
    effects: [{ type: 'awaiting-answer' }],
  });
  await expect(game.p1.page.getByRole('button', { name: 'Draw to Answer' })).toBeVisible();
  await expect(game.p2.page.getByRole('button', { name: 'Draw to Answer' })).toHaveCount(0);
  await expect(game.p2.page.locator('.waiting-label')).toContainText(game.p1.name);
  await step(game, 'answer after recycle', game.p1, { current: game.p2, deck: 1, p1Cards: 1, p2Cards: 1 }, 'question-answered',
    () => game.p1.page.getByRole('button', { name: 'Draw to Answer' }).click());
});

test('accepting a penalty across the recycle boundary updates both browsers', async ({ game }) => {
  await seed(game, {
    p1Hand: ['AS'], p2Hand: ['6H'], pile: ['4S'], top: '3H', stack: ['5H', '9D', '3H'],
    effects: [{ type: 'penalty', 'penalty-type': 'three' }],
  });
  await expect(game.p1.page.getByRole('button', { name: 'Accept — Draw 3' })).toBeVisible();
  await expect(game.p2.page.getByRole('button', { name: 'Accept — Draw 3' })).toHaveCount(0);
  await expect(game.p2.page.locator('.waiting-label')).toContainText(game.p1.name);
  await step(game, 'accept penalty through recycle', game.p1, { current: game.p2, deck: 0, p1Cards: 4, p2Cards: 1 }, 'penalty-accepted',
    () => game.p1.page.getByRole('button', { name: 'Accept — Draw 3' }).click());
});
