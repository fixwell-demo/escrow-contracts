import { expect, expectNoHorizontalScroll, test } from './fixtures.ts';

const heading = 'This demo is not connected to a deployment yet';

test('the committed config.json shows the not-connected screen', async ({ page, app }) => {
  await page.unroute('**/config.json');
  await app.open();
  await expect(page.getByRole('heading', { name: heading })).toBeVisible();
  await expectNoHorizontalScroll(page);
});

test('a missing config.json shows the not-connected screen', async ({ page, app }) => {
  // The browser logs the failed request itself.
  app.allowedErrors.push(/404.*config\.json/);
  await page.route('**/config.json', (route) => route.fulfill({ status: 404, body: 'Not found' }));
  await app.open();
  await expect(page.getByRole('heading', { name: heading })).toBeVisible();
});

test('an unreadable config.json shows the not-connected screen', async ({ page, app }) => {
  await page.route('**/config.json', (route) => route.fulfill({ body: '{ not json', contentType: 'application/json' }));
  await app.open();
  await expect(page.getByRole('heading', { name: heading })).toBeVisible();
});
