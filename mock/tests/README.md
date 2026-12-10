# mock/tests — モックの通しテスト

[モック](../index.html) を Playwright で操作し、PRD のユースケース（UC-1〜UC-8 と例外フロー）の流れが壊れていないかを確かめる。CI の `mock` ジョブがこれを実行する。

手元で動かす（リポジトリの直下から）:

```sh
cd mock/tests
npm ci
npx playwright install chromium
npm test
```

- ページの例外とコンソールのエラーが 1 つでも出たテストは失敗する（`fixtures.js`）
- seed や PID のようにモックが乱数で決める値は、ページから読んで使う。決まった時間は待たず、Playwright の自動待機に任せる
