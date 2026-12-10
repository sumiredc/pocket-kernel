// 例外フロー: 起動の失敗・別のチケットを始めるときの確認・アプリの終了による中断・採点できないとき
import { test, expect, openTicket, chooseInDialog, report } from './fixtures.js';

test('起動に失敗すると失敗を伝えて一覧に戻り、チケットの状態は変わらない（UC-2）', async ({ page }) => {
  await page.locator('#sim-boot-fail').check();
  await page.locator('.trow[data-id="nginx-down"]').click();
  await expect(page.locator('#dialog .dialog-title')).toHaveText('起動できませんでした');
  await chooseInDialog(page, 'OK');
  await expect(page.locator('.trow[data-id="nginx-down"]')).toHaveClass(/st-new/);
  expect(await page.evaluate(() => state.session)).toBeNull();
});

test('対応中に別のチケットを選ぶと確認が出て、キャンセルすれば何も変わらない（UC-2）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  const seed = await page.evaluate(() => state.session.seed);
  await page.locator('[data-act="back"]').click();
  await page.locator('.trow[data-id="cpu-high"]').click();
  await expect(page.locator('#dialog .dialog-title')).toContainText('破棄しますか');
  await chooseInDialog(page, 'キャンセル');
  expect(await page.evaluate(() => [state.session.scenarioId, state.session.seed])).toEqual(['nginx-down', seed]);
});

test('対応中にアプリが終了すると中断になり、同じ seed で再開できる（Q-07）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  const seed = await page.evaluate(() => state.session.seed);
  await page.locator('#sim-kill').click();
  await expect(page.locator('.banner.paused')).toContainText(String(seed));
  await expect(page.locator('.trow[data-id="nginx-down"]')).toHaveClass(/st-paused/);

  await page.locator('[data-act="restart-interrupted"]').click();
  await expect(page.locator('.ticket-view')).toBeVisible();
  expect(await page.evaluate(() => state.session.seed)).toBe(seed);
  expect(await page.evaluate(() => state.progress.interrupted)).toBeNull();
});

test('中断の表示を閉じると、チケットは中断の前の状態に戻る（UC-1）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await page.locator('#sim-kill').click();
  await page.locator('[data-act="dismiss-interrupted"]').click();
  await expect(page.locator('.banner')).toHaveCount(0);
  await expect(page.locator('.trow[data-id="nginx-down"]')).toHaveClass(/st-new/);
});

test('採点中に環境が応答しないと、確認できなかったと伝え、報告した回数に数えない（UC-5）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await page.locator('#sim-verify-timeout').check();
  await report(page, { correct: true });
  await expect(page.locator('.judge.warn')).toContainText('応答しません');
  expect(await page.evaluate(() => state.session.attempts)).toBe(0);
});
