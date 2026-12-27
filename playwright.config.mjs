import { defineConfig, devices } from '@playwright/test';

export default defineConfig({
  testDir: './e2e',
  fullyParallel: false,
  workers: 1,
  timeout: 90_000,
  expect: { timeout: 8_000 },
  reporter: 'list',
  use: {
    baseURL: 'http://127.0.0.1:8901',
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
    ...devices['Desktop Chrome'],
  },
  webServer: {
    command: 'rm -f public/js/main.js && npx shadow-cljs watch app',
    url: 'http://127.0.0.1:8901/js/main.js',
    reuseExistingServer: !process.env.CI,
    timeout: 300_000,
  },
});
