import { expect, test } from '@playwright/test';

test('guests can read the landing page and request a sign-in link on mobile', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 800 });
  await page.route('**/auth/v1/otp?**', route =>
    route.fulfill({ json: {}, headers: { 'Access-Control-Allow-Origin': '*' } }));

  await page.goto('/');
  await expect(page.getByRole('heading', { name: 'Play Kadi online' })).toBeVisible();
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(360);
  await page.getByRole('link', { name: 'How to play' }).click();
  await expect(page.getByRole('heading', { name: 'How to play' })).toBeInViewport();

  await page.getByRole('link', { name: 'Sign in to play' }).first().click();
  await expect(page.getByRole('heading', { name: 'Sign in to Kadi' })).toBeVisible();
  await page.getByLabel('Email').fill('player@example.test');
  const [request] = await Promise.all([
    page.waitForRequest(request => new URL(request.url()).pathname === '/auth/v1/otp'),
    page.getByRole('button', { name: 'Send sign-in link' }).click(),
  ]);
  expect(new URL(request.url()).searchParams.get('redirect_to')).toBe(new URL(page.url()).origin);
  await expect(page).toHaveURL(/#\/check-email$/);
  await page.reload();
  await expect(page.getByRole('heading', { name: /check your email/i })).toBeVisible();
});

test('guests opening a game link are prompted to sign in', async ({ page }) => {
  await page.goto('/#/games/ABC123');
  await expect(page.getByRole('heading', { name: 'Sign in to Kadi' })).toBeVisible();
  await expect(page).toHaveURL(/#\/games\/ABC123$/);
});
