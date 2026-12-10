// モックのテストで共通に使う準備。ページの例外とコンソールのエラーが 1 つでも出たら、そのテストを失敗にする。
import { test as base, expect } from '@playwright/test';
import { pathToFileURL } from 'node:url';
import path from 'node:path';

const MOCK_URL = pathToFileURL(path.resolve(import.meta.dirname, '..', 'index.html')).href;

export const test = base.extend({
  page: async ({ page }, use) => {
    const errors = [];
    page.on('pageerror', (e) => errors.push(`pageerror: ${e.message}`));
    page.on('console', (m) => { if (m.type() === 'error') errors.push(`console.error: ${m.text()}`); });
    await page.goto(MOCK_URL);
    // 保存した進捗を消して、毎回まっさらな一覧から始める
    await page.evaluate(() => localStorage.clear());
    await page.reload();
    await use(page);
    expect(errors, 'ページでエラーが出ていない').toEqual([]);
  },
});

export { expect };

// 一覧に出ているチケットの id を、表示順で返す
export const rowIds = (page) => page.locator('.trow').evaluateAll((rows) => rows.map((r) => r.dataset.id));

export async function openTicket(page, id) {
  await page.locator(`.trow[data-id="${id}"]`).click();
  await expect(page.locator('.ticket-view')).toBeVisible();
}

// 確認ダイアログで、ラベルが一致するボタンを押す
export async function chooseInDialog(page, label) {
  await page.locator('#dialog .dialog-actions button', { hasText: label }).click();
}

export async function runInTerminal(page, command) {
  const input = page.locator('#term-input');
  await input.fill(command);
  await input.press('Enter');
}

// INC-2041（nginx-down）の故障を、ターミナルで調べて直す
export async function fixNginx(page) {
  await page.locator('[data-tab="terminal"]').click();
  const port = await page.evaluate(() => state.session.ticket.port);
  await runInTerminal(page, 'nginx -t');
  await expect(page.locator('#terminal')).toContainText('emerg');
  await runInTerminal(page, `sed -i 's/listen ${port}$/listen ${port};/' /etc/nginx/http.d/default.conf`);
  await runInTerminal(page, 'nginx -t && nginx');
  await runInTerminal(page, `curl -I localhost:${port}`);
  await expect(page.locator('#terminal')).toContainText('200 OK');
}

// 根本原因の選択肢を、正解だけ（correct=true）または誤りだけ選んで報告する
export async function report(page, { correct }) {
  await page.locator('[data-act="answer"]').click();
  for (const on of await page.locator('.choice.on').all()) await on.click();
  const indexes = await page.evaluate((want) =>
    state.session.ticket.causes.flatMap((c, i) => (!!c.correct === want ? [i] : [])), correct);
  for (const i of indexes) await page.locator(`.choice[data-i="${i}"]`).click();
  await page.locator('[data-submit]').click();
}
