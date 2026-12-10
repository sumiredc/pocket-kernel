// UC-2〜UC-8: 対応・ヒント・リセット・解決の報告・振り返り・始め直し・ギブアップ
import { test, expect, openTicket, chooseInDialog, runInTerminal, fixNginx, report } from './fixtures.js';

test('対応を始めるとチケット側が開き、ターミナルで調べられる（UC-2）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await expect(page.locator('[data-tab="ticket"]')).toHaveClass(/on/);
  await page.locator('[data-tab="terminal"]').click();
  // 起動直後の画面に出ていない、このコマンドだけが出す文で確かめる
  await expect(page.locator('#terminal')).not.toContainText('emerg');
  await runInTerminal(page, 'nginx -t');
  await expect(page.locator('#terminal')).toContainText('emerg');
});

test('ヒントは 1 段階ずつ開き、開いた数がボタンに出る（UC-3）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await expect(page.locator('#hint-count')).toHaveText(/^0\//);
  await page.locator('[data-act="hints"]').click();
  await page.locator('[data-open]').click();
  await page.locator('#sheet-backdrop').click({ position: { x: 190, y: 100 } });
  await expect(page.locator('#hint-count')).toHaveText(/^1\//);
});

test('リセットすると故障が開始直後に戻り、ヒントは残る（UC-4）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await page.locator('[data-act="hints"]').click();
  await page.locator('[data-open]').click();
  await page.locator('#sheet-backdrop').click({ position: { x: 190, y: 100 } });
  await fixNginx(page);

  await page.locator('[data-act="reset"]').click();
  await chooseInDialog(page, '戻す');
  await runInTerminal(page, 'nginx -t');
  await expect(page.locator('#terminal')).toContainText('emerg');
  await expect(page.locator('#hint-count')).toHaveText(/^1\//);
});

test('直さずに正しい原因を報告すると差し戻しになり、環境の復旧だけが満たされていない（UC-5）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await report(page, { correct: true });
  const judge = page.locator('.judge.ng-card');
  await expect(judge).toBeVisible();
  await expect(judge.locator('.judge-row').nth(0).locator('.ng')).toBeVisible(); // 環境の復旧
  await expect(judge.locator('.judge-row').nth(1).locator('.ok')).toBeVisible(); // 根本原因
});

test('正しい原因と誤った原因を一緒に選ぶと、原因は満たされない（UC-5 の複数選択）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await fixNginx(page);
  await page.locator('[data-act="answer"]').click();
  const correct = await page.evaluate(() => state.session.ticket.causes.findIndex((c) => c.correct));
  const wrong = await page.evaluate(() => state.session.ticket.causes.findIndex((c) => !c.correct));
  await page.locator(`.choice[data-i="${correct}"]`).click();
  await page.locator(`.choice[data-i="${wrong}"]`).click();
  await page.locator('[data-submit]').click();
  const judge = page.locator('.judge.ng-card');
  await expect(judge.locator('.judge-row').nth(0).locator('.ok')).toBeVisible();
  await expect(judge.locator('.judge-row').nth(1).locator('.ng')).toBeVisible();
});

test('直してから正しい原因を報告すると解決し、結果画面に正解と履歴が出て、解決済みになる（UC-5・UC-6）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await fixNginx(page);
  await report(page, { correct: true });
  await expect(page.locator('.hero-title')).toHaveText('解決');
  await expect(page.locator('body')).toContainText('セミコロン');
  await expect(page.locator('body')).toContainText('sed -i');

  await page.locator('[data-act="list2"]').click();
  await expect(page.locator('.trow[data-id="nginx-down"]')).toHaveCount(0);
  await page.locator('[data-status="done"]').click();
  await expect(page.locator('.trow[data-id="nginx-down"]')).toHaveCount(1);
});

test('同じ seed で始め直すと、seed と選択肢の並び順が同じで、ヒントは消える（UC-7）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  // 始め直したことが見えるよう、先にヒントを 1 つ開いておく
  await page.locator('[data-act="hints"]').click();
  await page.locator('[data-open]').click();
  await page.locator('#sheet-backdrop').click({ position: { x: 190, y: 100 } });
  await expect(page.locator('#hint-count')).toHaveText(/^1\//);
  const before = await page.evaluate(() => ({
    seed: state.session.seed,
    order: state.session.ticket.causes.map((c) => c.text),
  }));
  await page.locator('[data-act="menu"]').click();
  await chooseInDialog(page, '同じ seed で最初から');
  await chooseInDialog(page, '最初から');
  await expect(page.locator('#hint-count')).toHaveText(/^0\//);
  const after = await page.evaluate(() => ({
    seed: state.session.seed,
    order: state.session.ticket.causes.map((c) => c.text),
  }));
  expect(after).toEqual(before);
});

test('ギブアップすると結果画面に進み、解決済みにはならない（UC-8）', async ({ page }) => {
  await openTicket(page, 'nginx-down');
  await page.locator('[data-act="menu"]').click();
  await chooseInDialog(page, 'ギブアップ');
  await chooseInDialog(page, 'ギブアップ');
  await expect(page.locator('.hero-title')).toHaveText('ギブアップ');
  expect(await page.evaluate(() => state.progress.cleared)).toEqual([]);
});
