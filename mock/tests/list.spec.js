// UC-1 チケットを選ぶ: 状態の切り替え・絞り込み・検索・並べ替え
import { test, expect, rowIds } from './fixtures.js';

test('最初は未解決のチケットだけが、受付の新しい順に並ぶ', async ({ page }) => {
  const ids = await rowIds(page);
  expect(ids).toHaveLength(9);
  const received = await page.evaluate((list) => list.map((id) => TICKET_META[id].received), ids);
  expect(received).toEqual([...received].sort((a, b) => a - b));
});

test('難易度で絞り込むと、その難易度だけが出て、条件のチップで外せる', async ({ page }) => {
  await page.locator('[data-act="filter"]').click();
  await page.locator('.opt[data-key="difficulty"][data-v="hard"]').click();
  await page.locator('[data-done]').click();
  const ids = await rowIds(page);
  expect(ids.length).toBeGreaterThan(0);
  const diffs = await page.evaluate((list) => list.map((id) => scenarioById(id).difficulty), ids);
  expect(new Set(diffs)).toEqual(new Set(['hard']));

  await page.locator('[data-clear="difficulty"]').click();
  await expect(page.locator('.trow')).toHaveCount(9);
});

test('分類で絞り込むと、その分類だけが出る', async ({ page }) => {
  await page.locator('[data-act="filter"]').click();
  await page.locator('.opt[data-key="genre"][data-v="storage"]').click();
  await page.locator('[data-done]').click();
  const ids = await rowIds(page);
  expect(ids.length).toBeGreaterThan(0);
  const genres = await page.evaluate((list) => list.map((id) => scenarioById(id).genre), ids);
  expect(new Set(genres)).toEqual(new Set(['storage']));
});

test('対象ホストの文字で検索でき、該当が無ければ該当なしと出る', async ({ page }) => {
  await page.locator('#search').fill('web-01');
  const ids = await rowIds(page);
  expect(ids).toContain('nginx-down');
  const hosts = await page.evaluate((list) => list.map((id) => scenarioById(id).host), ids);
  expect(new Set(hosts)).toEqual(new Set(['web-01']));

  await page.locator('#search').fill('存在しないホスト');
  await expect(page.locator('.trow')).toHaveCount(0);
});

test('難易度順に並べ替えると、Easy → Medium → Hard の順になる', async ({ page }) => {
  await page.locator('[data-act="sort"]').click();
  await page.locator('#sheet button[data-v="difficulty"]').click();
  const ids = await rowIds(page);
  const order = { easy: 0, medium: 1, hard: 2 };
  const ranks = await page.evaluate((list) => list.map((id) => scenarioById(id).difficulty), ids);
  const nums = ranks.map((d) => order[d]);
  expect(nums).toEqual([...nums].sort((a, b) => a - b));
});

test('状態を「解決済み」に切り替えると、最初は 1 件も無い', async ({ page }) => {
  await page.locator('[data-status="done"]').click();
  await expect(page.locator('.trow')).toHaveCount(0);
  await page.locator('[data-status="all"]').click();
  await expect(page.locator('.trow')).toHaveCount(9);
});
