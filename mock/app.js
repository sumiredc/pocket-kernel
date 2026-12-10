'use strict';

/*
 * モックの全体。実アプリの Go エンジン（VM・故障注入・採点）の代わりに、
 * 「Nginx が応答しない」問題だけを JS の擬似シェルで再現している。
 */

// ============================================================
// 共通
// ============================================================

const $ = (sel, root = document) => root.querySelector(sel);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

// seed から決まる乱数。同じ seed なら同じ列を返す
function seededRandom(seed) {
  let a = seed >>> 0;
  return function () {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const pick = (rng, arr) => arr[Math.floor(rng() * arr.length)];
function shuffle(rng, arr) {
  const a = arr.slice();
  for (let i = a.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1));
    [a[i], a[j]] = [a[j], a[i]];
  }
  return a;
}

const pad2 = (n) => String(n).padStart(2, '0');

const GENRES = {
  log: 'ログ解析',
  process: 'プロセス・リソース',
  service: 'サービス・設定',
  storage: 'ストレージ・権限',
  network: 'ネットワーク',
};
const DIFF_LABEL = { easy: 'Easy', medium: 'Medium', hard: 'Hard' };

// ============================================================
// 問題データ
// ============================================================

function buildNginx(seed) {
  const rng = seededRandom(seed);
  const port = pick(rng, [8080, 3000, 5000, 8888]);
  const deployH = 8 + Math.floor(rng() * 3);
  const deployM = Math.floor(rng() * 60);
  const deploy = `2026/12/10 ${pad2(deployH)}:${pad2(deployM)}`;

  const dummyPool = [
    { cmd: 'python3 /opt/worker/report.py', user: 'app' },
    { cmd: 'sleep 3600', user: 'root' },
    { cmd: 'crond -f', user: 'root' },
    { cmd: 'python3 -m http.server 9100', user: 'app', listen: 9100 },
    { cmd: 'tail -f /dev/null', user: 'app' },
  ];
  const dummyCount = 2 + Math.floor(rng() * 4);
  const dummies = shuffle(rng, dummyPool).slice(0, dummyCount);

  const conf = [
    'server {',
    `    listen ${port}`,
    '    server_name _;',
    '    root /var/www/app;',
    '    access_log /var/log/nginx/access.log;',
    '    error_log /var/log/nginx/error.log;',
    '}',
    '',
  ].join('\n');

  const errorLog = [
    '2026/12/09 03:00:01 [notice] 214#214: signal process started',
    '2026/12/09 03:00:01 [notice] 214#214: reopening logs',
    '2026/12/09 21:14:52 [warn] 233#233: *1841 an upstream response is buffered to a temporary file',
    '2026/12/10 03:00:01 [notice] 219#219: signal process started',
    '2026/12/10 03:00:01 [notice] 219#219: reopening logs',
    `${deploy}:07 [notice] 2291#2291: signal process started`,
    `${deploy}:07 [notice] 2291#2291: gracefully shutting down`,
    `${deploy}:08 [emerg] 2304#2304: invalid parameter "server_name" in /etc/nginx/http.d/default.conf:3`,
    '',
  ].join('\n');

  const accessLines = [];
  for (let i = 0; i < 6; i++) {
    const m = pad2(Math.max(0, deployM - 6 + i));
    accessLines.push(`127.0.0.1 - - [10/Dec/2026:${pad2(deployH)}:${m}:${pad2(Math.floor(rng() * 60))} +0000] "GET / HTTP/1.1" 200 24 "-" "healthcheck/1.0"`);
  }

  const files = {
    '/etc/nginx/nginx.conf': [
      'user nginx;',
      'worker_processes auto;',
      'pid /run/nginx/nginx.pid;',
      '',
      'events {',
      '    worker_connections 1024;',
      '}',
      '',
      'http {',
      '    include /etc/nginx/mime.types;',
      '    include /etc/nginx/http.d/*.conf;',
      '}',
      '',
    ].join('\n'),
    '/etc/nginx/mime.types': 'types {\n    text/html html;\n}\n',
    '/etc/nginx/http.d/default.conf': conf,
    '/var/log/nginx/error.log': errorLog,
    '/var/log/nginx/access.log': accessLines.join('\n') + '\n',
    '/var/www/app/index.html': '<h1>app is running</h1>\n',
    '/etc/hosts': '127.0.0.1\tlocalhost\n::1\tlocalhost\n127.0.1.1\tweb-01\n',
    '/opt/worker/report.py': 'import time\nwhile True:\n    time.sleep(60)\n',
    '/root/README.txt': 'web-01: production web server (managed by deploy-bot)\n',
  };

  // PID は seed で決めない（PRD 4 章: seed で決めない値は再現しない）
  let pid = 100 + Math.floor(Math.random() * 400);
  const procs = [{ pid: 1, user: 'root', cmd: '/sbin/init' }];
  for (const d of dummies) {
    pid += 3 + Math.floor(Math.random() * 40);
    procs.push({ pid, user: d.user, cmd: d.cmd, listen: d.listen });
  }

  return {
    port,
    symptom: `【監視アラート】web-01 の HTTP 監視が失敗しています。http://localhost:${port}/ に接続できません。30 分前に Web サーバーの設定変更がデプロイされています。`,
    hints: [
      `まず Web サーバーのプロセスが動いているか、ポート ${port} を待ち受けているプロセスがあるかを確かめましょう。`,
      'nginx には、起動せずに設定ファイルの構文だけを確かめるオプションがあります。',
      '`nginx -t` が示す行番号の、1 つ前の行の末尾を見てください。',
    ],
    causes: shuffle(rng, [
      { text: '設定ファイルの listen 行末のセミコロンが抜け、nginx が起動できない', correct: true },
      { text: `ポート ${port} を別のプロセスが使っていて、nginx が待ち受けられない` },
      { text: 'ログディレクトリに書き込めず、nginx が起動直後に終了している' },
      { text: 'localhost の名前解決に失敗し、監視が接続できていない' },
    ]),
    explanation:
      `デプロイで listen 行末のセミコロンが抜けていた。nginx は次の行の server_name を listen の引数として読み、設定の読み込みに失敗して起動できなくなっていた。` +
      `プロセスと待ち受けポートを見ると nginx 自体が動いていないことが分かり、nginx -t でエラーの行番号を特定できる。エラーは 3 行目を指すが、原因は 2 行目にある点に注意。`,
    model: [
      ['ps aux | grep nginx', 'nginx のプロセスが無い'],
      ['ss -ltnp', `ポート ${port} を誰も待ち受けていない`],
      ['nginx -t', '設定の構文エラーと行番号を特定する'],
      ['cat -n /etc/nginx/http.d/default.conf', '2 行目の listen にセミコロンが無い'],
      [`sed -i 's/listen ${port}$/listen ${port};/' /etc/nginx/http.d/default.conf`, 'セミコロンを補う'],
      ['nginx -t && nginx', '構文を確かめてから起動する'],
      [`curl -I localhost:${port}`, '200 が返ることを確かめる'],
    ],
    vm: { files, procs, cwd: '/root', nginx: { running: false, port: null, pid: null } },
  };
}

// チケットとヒントだけを見せる問題
function stub({ symptom, hints, causes }) {
  return (seed) => {
    const rng = seededRandom(seed);
    return {
      symptom,
      hints,
      causes: shuffle(rng, causes.map((text, i) => ({ text, correct: i === 0 }))),
      explanation: '（モック: この問題の解説は未作成です）',
      model: [],
      vm: null,
    };
  };
}

const SCENARIOS = [
  {
    id: 'nginx-down', title: 'Nginx が応答しない', difficulty: 'easy', genre: 'service', target: '1〜3 分',
    playable: true, build: buildNginx,
  },
  {
    id: 'api-port-busy', title: 'API サーバーが起動しない', difficulty: 'easy', genre: 'process', target: '1〜3 分',
    build: stub({
      symptom: 'api サービスの起動に失敗しています。起動ログの最後に「address already in use」と出ています。',
      hints: ['待ち受けようとしているポートを確かめましょう。', 'そのポートを今使っているのは誰でしょうか。', 'ss -ltnp や lsof -i でプロセスを特定できます。'],
      causes: ['以前起動した API のプロセスが残り、ポートを使い続けている', 'API の設定ファイルの構文が誤っている', 'API の実行ファイルに実行権限が無い', 'localhost の名前解決に失敗している'],
    }),
  },
  {
    id: 'log-perm', title: 'アプリのログが出力されない', difficulty: 'easy', genre: 'storage', target: '1〜3 分',
    build: stub({
      symptom: 'worker のログファイルが 1 時間前から更新されていません。worker のプロセスは動いています。',
      hints: ['worker はどのユーザーで動いていますか。', 'ログファイルとディレクトリの所有者と権限を見ましょう。', 'ls -l と ps -o user を突き合わせてみましょう。'],
      causes: ['ログディレクトリの所有者が変わり、worker のユーザーが書き込めない', 'ディスクの空き容量が無い', 'worker が別のログパスに出力している', 'ログのローテーションが止まっている'],
    }),
  },
  {
    id: 'batch-failed', title: '夜間バッチが失敗した', difficulty: 'medium', genre: 'log', target: '3〜7 分',
    build: stub({
      symptom: '昨夜の集計バッチが異常終了したと通知がありました。どの処理で失敗したかを特定してください。ログはローテーション済みです。',
      hints: ['昨夜のログは今のログファイルに残っていますか。', '.gz のまま検索するコマンドがあります。', 'エラーの直前に実行されていた処理を見ましょう。'],
      causes: ['集計対象の CSV に想定外の列があり、パース処理で失敗した', 'バッチ実行時にメモリが不足した', 'DB への接続がタイムアウトした', 'バッチの実行権限が無かった'],
    }),
  },
  {
    id: 'cpu-high', title: 'CPU 使用率が下がらない', difficulty: 'medium', genre: 'process', target: '3〜7 分',
    build: stub({
      symptom: 'web-01 の CPU 使用率が 30 分以上 100% に張り付いています。この間デプロイは行っていません。',
      hints: ['CPU を使っているプロセスを特定しましょう。', 'そのプロセスの親は誰ですか。', '/proc/[pid]/cmdline と cwd を見ましょう。'],
      causes: ['親プロセスが終了した後も、子プロセスが無限ループで動き続けている', 'nginx の worker 数が多すぎる', 'ログの書き込みが詰まっている', 'cron が同じジョブを多重起動している'],
    }),
  },
  {
    id: 'db-unreachable', title: 'DB に接続できない', difficulty: 'medium', genre: 'network', target: '3〜7 分',
    build: stub({
      symptom: 'アプリから db.internal への接続が失敗しています。DB 自体は稼働していると DB チームから回答がありました。',
      hints: ['db.internal はどの IP アドレスに解決されていますか。', '名前解決の順番と、参照しているファイルを確かめましょう。', '/etc/hosts の内容を見ましょう。'],
      causes: ['/etc/hosts に古い db.internal の IP アドレスが残っている', 'DB のポートが変わった', 'アプリの接続数が上限に達している', 'resolv.conf の DNS サーバーが停止している'],
    }),
  },
  {
    id: 'disk-no-inode', title: '空き容量があるのにファイルを作れない', difficulty: 'hard', genre: 'storage', target: '7〜15 分',
    build: stub({
      symptom: '「No space left on device」でアップロードが失敗しています。しかし df -h では空き容量が 60% 以上あります。',
      hints: ['「容量」以外に、ファイルシステムが使い切るものはありますか。', 'df には別の観点を見るオプションがあります。', '小さなファイルが大量にあるディレクトリを探しましょう。'],
      causes: ['セッションファイルが大量に残り、inode を使い切っている', 'ディスクが読み取り専用でマウントされている', 'アップロード先の権限が無い', 'ユーザーごとの容量制限に達している'],
    }),
  },
  {
    id: 'disk-deleted', title: 'ログを消したのに容量が戻らない', difficulty: 'hard', genre: 'storage', target: '7〜15 分',
    build: stub({
      symptom: 'ディスク使用率 95% のアラートを受け、古いログを削除しました。しかし使用率が下がりません。',
      hints: ['削除したファイルを、まだ開いているプロセスはありませんか。', 'lsof には削除済みのファイルを探すオプションがあります。', 'プロセスにファイルを閉じさせる方法を考えましょう。'],
      causes: ['削除したログをプロセスが開いたままで、領域が解放されていない', '削除したのは別のディスクのログだった', 'ゴミ箱に移動しただけで消えていない', 'ファイルシステムの容量表示が更新されるまで時間がかかる'],
    }),
  },
  {
    id: 'intermittent-502', title: '502 が断続的に返る', difficulty: 'hard', genre: 'log', target: '7〜15 分',
    build: stub({
      symptom: 'ロードバランサー配下の web-01 で、数分おきに 502 Bad Gateway が返っています。常に起きるわけではありません。',
      hints: ['502 が出た時刻を、nginx のログから集めましょう。', '同じ時刻にアプリ側で何が起きていますか。', 'アプリのプロセスの起動時刻を見ましょう。'],
      causes: ['アプリがメモリ上限で定期的に再起動し、その間 nginx が接続できない', 'ロードバランサーのヘルスチェックの間隔が短すぎる', 'nginx の worker_connections が不足している', 'DNS の TTL が短すぎる'],
    }),
  },
];
const scenarioById = (id) => SCENARIOS.find((s) => s.id === id);

// チケットとしての属性（received は受付からの経過分。表示用の固定値）
const TICKET_META = {
  'nginx-down': { no: 'INC-2041', source: '監視アラート', reporter: '監視システム', host: 'web-01', received: 12 },
  'cpu-high': { no: 'INC-2040', source: '監視アラート', reporter: '監視システム', host: 'web-02', received: 31 },
  'api-port-busy': { no: 'INC-2039', source: '他チームからの依頼', reporter: 'API チーム', host: 'api-01', received: 48 },
  'db-unreachable': { no: 'INC-2038', source: '他チームからの依頼', reporter: 'DB チーム', host: 'app-01', received: 62 },
  'intermittent-502': { no: 'INC-2037', source: '問い合わせ', reporter: 'カスタマーサポート', host: 'web-01', received: 75 },
  'log-perm': { no: 'INC-2036', source: '問い合わせ', reporter: 'カスタマーサポート', host: 'worker-01', received: 95 },
  'disk-no-inode': { no: 'INC-2035', source: '問い合わせ', reporter: 'カスタマーサポート', host: 'upload-01', received: 140 },
  'disk-deleted': { no: 'INC-2034', source: '監視アラート', reporter: '監視システム', host: 'log-01', received: 210 },
  'batch-failed': { no: 'INC-2033', source: '監視アラート', reporter: 'ジョブ監視', host: 'batch-01', received: 380 },
};
SCENARIOS.forEach((s) => Object.assign(s, TICKET_META[s.id]));

// ============================================================
// 状態と保存
// ============================================================

const STORE_KEY = 'pocket-kernel-mock-v1';
function loadProgress() {
  try {
    const p = JSON.parse(localStorage.getItem(STORE_KEY));
    if (p && Array.isArray(p.cleared)) return p;
  } catch (_) { /* 壊れていたら初期化 */ }
  return { cleared: [], interrupted: null };
}
function saveProgress() { localStorage.setItem(STORE_KEY, JSON.stringify(state.progress)); }

const state = {
  screen: 'list',
  filter: { status: 'open', difficulty: 'all', genre: 'all', sort: 'new', q: '' },
  progress: loadProgress(),
  session: null, // 取り組み中の問題（同時に 1 つ）
  result: null,
};

const sim = { bootFail: false, verifyTimeout: false };

// ============================================================
// 画面の切り替え
// ============================================================

const screenEl = $('#screen');
function show(screen) {
  state.screen = screen;
  closeSheet();
  if (screen === 'list') renderList();
  else if (screen === 'session') renderSession();
  else if (screen === 'result') renderResult();
}

function renderSplash(host) {
  screenEl.innerHTML = `<div class="boot">${icon('server', 'xl')}<div class="spinner"></div>${host ? `<div class="mono">${esc(host)}</div>` : ''}</div>`;
}

// ---------- ダイアログ・シート・トースト ----------

function dialog({ title, message, actions, vertical = false }) {
  const backdrop = $('#dialog-backdrop');
  const box = $('#dialog');
  box.innerHTML = `
    ${title ? `<div class="dialog-body">
      <div class="dialog-title">${esc(title)}</div>
      ${message ? `<div class="dialog-msg">${esc(message)}</div>` : ''}
    </div>` : ''}
    <div class="dialog-actions ${vertical ? 'vertical' : ''}">
      ${actions.map((a, i) => `<button data-i="${i}" class="${a.style || ''}">${a.icon ? icon(a.icon) : ''}${esc(a.label)}</button>`).join('')}
    </div>`;
  backdrop.hidden = false;
  box.querySelectorAll('button').forEach((b) => {
    b.onclick = () => {
      backdrop.hidden = true;
      const a = actions[Number(b.dataset.i)];
      if (a.onClick) a.onClick();
    };
  });
}

function openSheet(html, onMount) {
  const sheet = $('#sheet');
  sheet.innerHTML = `<div class="sheet-grabber"></div>${html}`;
  sheet.hidden = false;
  $('#sheet-backdrop').hidden = false;
  if (onMount) onMount(sheet);
}
function closeSheet() {
  $('#sheet').hidden = true;
  $('#sheet-backdrop').hidden = true;
}
$('#sheet-backdrop').onclick = () => {
  // 採点中は閉じさせない
  if (state.session && state.session.grading) return;
  closeSheet();
};

let toastTimer = null;
function toast(msg) {
  const t = $('#toast');
  t.textContent = msg;
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, 2200);
}

// ============================================================
// アイコン（24px グリッドの線画。色は currentColor）
// ============================================================

const ICONS = {
  search: '<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>',
  filter: '<path d="M4 6h9M17 6h3M4 12h3M11 12h9M4 18h11M19 18h1"/><circle cx="15" cy="6" r="2"/><circle cx="9" cy="12" r="2"/><circle cx="17" cy="18" r="2"/>',
  sort: '<path d="M7 4v16M3 8l4-4 4 4M17 20V4M13 16l4 4 4-4"/>',
  x: '<path d="M18 6 6 18M6 6l12 12"/>',
  back: '<path d="m15 18-6-6 6-6"/>',
  next: '<path d="m9 18 6-6-6-6"/>',
  more: '<circle class="fill" cx="5" cy="12" r="1.6"/><circle class="fill" cx="12" cy="12" r="1.6"/><circle class="fill" cx="19" cy="12" r="1.6"/>',
  reset: '<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5"/>',
  repeat: '<path d="m17 2 4 4-4 4"/><path d="M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4"/><path d="M21 13v2a3 3 0 0 1-3 3H3"/>',
  bell: '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.94 1.94 0 0 0 3.4 0"/>',
  message: '<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>',
  users: '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75"/>',
  server: '<rect x="3" y="3" width="18" height="8" rx="2"/><rect x="3" y="13" width="18" height="8" rx="2"/><path d="M7 7h.01M7 17h.01"/>',
  clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  file: '<path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z"/><path d="M14 3v6h6M8 13h8M8 17h6"/>',
  cpu: '<rect x="5" y="5" width="14" height="14" rx="2"/><rect x="9" y="9" width="6" height="6"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/>',
  wrench: '<path d="M14.7 6.3a4 4 0 0 0-5.4 5.4L3 18l3 3 6.3-6.3a4 4 0 0 0 5.4-5.4l-2.5 2.5-2.4-.6-.6-2.4z"/>',
  drive: '<path d="M22 12H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/><path d="M6 16h.01M10 16h.01"/>',
  globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/>',
  ticket: '<path d="M3 7a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v3a2 2 0 0 0 0 4v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-3a2 2 0 0 0 0-4z"/><path d="M14 5v2M14 11v2M14 17v2"/>',
  terminal: '<rect x="2" y="4" width="20" height="16" rx="2"/><path d="m6 9 4 3-4 3M12 15h6"/>',
  bulb: '<path d="M9 18h6M10 22h4"/><path d="M12 2a7 7 0 0 0-4 12.7c.6.5 1 1.3 1 2.3h6c0-1 .4-1.8 1-2.3A7 7 0 0 0 12 2z"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  checkCircle: '<circle cx="12" cy="12" r="9"/><path d="m8 12 3 3 5-6"/>',
  xCircle: '<circle cx="12" cy="12" r="9"/><path d="m15 9-6 6M9 9l6 6"/>',
  lock: '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>',
  play: '<path class="fill" d="M8 5v14l11-7z"/>',
  pause: '<rect class="fill" x="6" y="5" width="4" height="14" rx="1"/><rect class="fill" x="14" y="5" width="4" height="14" rx="1"/>',
  dot: '<circle class="fill" cx="12" cy="12" r="5"/>',
  flag: '<path d="M4 22V4M4 4h13l-2 4 2 4H4"/>',
  hash: '<path d="M4 9h16M4 15h16M10 3 8 21M16 3l-2 18"/>',
  send: '<path d="m22 2-7 20-4-9-9-4z"/><path d="M22 2 11 13"/>',
  target: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="5"/><circle class="fill" cx="12" cy="12" r="1.5"/>',
  book: '<path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20V3H6.5A2.5 2.5 0 0 0 4 5.5z"/><path d="M4 19.5V21h16"/>',
  steps: '<path d="M9 6h11M9 12h11M9 18h11"/><path d="m3 6 1 1 2-2M3 12l1 1 2-2M3 18l1 1 2-2"/>',
  history: '<path d="M3 12a9 9 0 1 0 3-6.7L3 8"/><path d="M3 3v5h5M12 7v5l3 2"/>',
  list: '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
  alert: '<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/><path d="M12 9v4M12 17h.01"/>',
};
const icon = (name, cls = '') => `<svg class="ic ${cls}" viewBox="0 0 24 24" aria-hidden="true">${ICONS[name]}</svg>`;

const GENRE_ICON = { log: 'file', process: 'cpu', service: 'wrench', storage: 'drive', network: 'globe' };
const SOURCE_ICON = { '監視アラート': 'bell', '問い合わせ': 'message', '他チームからの依頼': 'users' };
const STATUS_ICON = { new: 'dot', doing: 'play', paused: 'pause', done: 'checkCircle' };

// 難易度は 3 本のバーで表す（Easy 1 本・Medium 2 本・Hard 3 本）
const diffBars = (d) => `<span class="bars d-${d}" title="難易度 ${DIFF_LABEL[d]}"><i></i><i></i><i></i></span>`;

// ============================================================
// チケットの状態
// ============================================================

const STATUS_LABEL = { new: '新規', doing: '対応中', paused: '中断', done: '解決済み' };

function ticketStatus(id) {
  if (state.session && state.session.scenarioId === id) return 'doing';
  if (state.progress.interrupted && state.progress.interrupted.id === id) return 'paused';
  if (state.progress.cleared.includes(id)) return 'done';
  return 'new';
}
const isOpenStatus = (st) => st !== 'done';
const receivedLabel = (min) => (min < 60 ? `${min}分` : `${Math.floor(min / 60)}時間`);
const statusIcon = (st) => `<span class="sicon s-${st}" title="${STATUS_LABEL[st]}">${icon(STATUS_ICON[st])}</span>`;

function progressRing(done, total) {
  const r = 15, c = 2 * Math.PI * r;
  return `<div class="ring" title="解決 ${done} / ${total}">
    <svg viewBox="0 0 36 36"><circle cx="18" cy="18" r="${r}" class="ring-bg"/>
      <circle cx="18" cy="18" r="${r}" class="ring-fg" stroke-dasharray="${(c * done) / total} ${c}"/></svg>
    <span>${done}/${total}</span>
  </div>`;
}

// ============================================================
// UC-1 チケット一覧
// ============================================================

const SORTS = { new: { label: '新しい順', icon: 'clock' }, difficulty: { label: '難易度順', icon: 'sort' } };

function filteredTickets() {
  const f = state.filter;
  const q = f.q.trim().toLowerCase();
  const items = SCENARIOS.filter((s) => {
    const st = ticketStatus(s.id);
    if (f.status === 'open' && !isOpenStatus(st)) return false;
    if (f.status === 'done' && st !== 'done') return false;
    if (f.difficulty !== 'all' && s.difficulty !== f.difficulty) return false;
    if (f.genre !== 'all' && s.genre !== f.genre) return false;
    if (q && !`${s.no} ${s.title} ${s.host} ${s.reporter}`.toLowerCase().includes(q)) return false;
    return true;
  });
  const order = { easy: 0, medium: 1, hard: 2 };
  items.sort((a, b) => (f.sort === 'difficulty' ? order[a.difficulty] - order[b.difficulty] : 0) || a.received - b.received);
  return items;
}

function renderList() {
  const f = state.filter;
  const { progress, session } = state;
  const counts = { open: 0, done: 0, all: SCENARIOS.length };
  SCENARIOS.forEach((s) => { if (isOpenStatus(ticketStatus(s.id))) counts.open++; else counts.done++; });
  const activeFilters = (f.difficulty !== 'all') + (f.genre !== 'all');

  const seg = [['open', '未解決'], ['done', '解決済み'], ['all', 'すべて']]
    .map(([k, v]) => `<button data-status="${k}" class="${f.status === k ? 'on' : ''}">${v}<span class="count">${counts[k]}</span></button>`)
    .join('');

  const chips = [];
  if (f.difficulty !== 'all') chips.push(`<button class="achip" data-clear="difficulty">${diffBars(f.difficulty)}${DIFF_LABEL[f.difficulty]}${icon('x', 'sm')}</button>`);
  if (f.genre !== 'all') chips.push(`<button class="achip" data-clear="genre">${icon(GENRE_ICON[f.genre], 'sm')}${esc(GENRES[f.genre])}${icon('x', 'sm')}</button>`);

  let banner = '';
  if (session) {
    const s = scenarioById(session.scenarioId);
    banner = `<button class="banner doing" data-act="resume">
        ${icon('play')}<span class="banner-main"><span class="tno">${esc(s.no)}</span> ${esc(s.title)}</span>${icon('next')}
      </button>`;
  } else if (progress.interrupted) {
    const s = scenarioById(progress.interrupted.id);
    banner = `<div class="banner paused" title="アプリが終了したため中断されました">
        ${icon('pause')}
        <span class="banner-main"><span class="tno">${esc(s.no)}</span> 中断<small>seed ${progress.interrupted.seed}</small></span>
        <button class="pill-btn" data-act="restart-interrupted">${icon('repeat', 'sm')}再開</button>
        <button class="icon-btn plain sm" data-act="dismiss-interrupted" aria-label="閉じる">${icon('x')}</button>
      </div>`;
  }

  screenEl.innerHTML = `
    <div class="list-top">
      <h1 class="large-title">チケット</h1>
      ${progressRing(counts.done, counts.all)}
    </div>
    <div class="toolbar">
      <label class="search">${icon('search')}<input id="search" type="search" placeholder="検索" value="${esc(f.q)}"></label>
      <button class="icon-btn ${activeFilters ? 'on' : ''}" data-act="filter" aria-label="絞り込み">${icon('filter')}${activeFilters ? `<span class="nbadge">${activeFilters}</span>` : ''}</button>
      <button class="icon-btn" data-act="sort" aria-label="並び替え">${icon(SORTS[f.sort].icon)}</button>
    </div>
    <div class="segmented">${seg}</div>
    ${chips.length ? `<div class="achips">${chips.join('')}</div>` : ''}
    <div class="scroll">
      ${banner}
      <div class="tlist" id="tlist"></div>
    </div>`;

  renderRows();

  screenEl.querySelectorAll('[data-status]').forEach((b) => { b.onclick = () => { f.status = b.dataset.status; renderList(); }; });
  screenEl.querySelectorAll('[data-clear]').forEach((b) => { b.onclick = () => { f[b.dataset.clear] = 'all'; renderList(); }; });
  $('#search').oninput = (e) => { f.q = e.target.value; renderRows(); };
  const act = (name, fn) => { const b = screenEl.querySelector(`[data-act="${name}"]`); if (b) b.onclick = fn; };
  act('filter', openFilter);
  act('sort', openSort);
  act('resume', () => show('session'));
  act('restart-interrupted', () => {
    const { id, seed } = progress.interrupted;
    progress.interrupted = null;
    saveProgress();
    startScenario(id, seed);
  });
  act('dismiss-interrupted', () => { progress.interrupted = null; saveProgress(); renderList(); });
}

// 検索中に入力欄を作り直さないよう、行だけを描き直す
function renderRows() {
  const items = filteredTickets();
  const el = $('#tlist');
  if (!items.length) {
    el.innerHTML = `<div class="empty">${icon('ticket', 'lg')}<div>該当なし</div></div>`;
    return;
  }
  el.innerHTML = items.map((s) => {
    const st = ticketStatus(s.id);
    return `
      <button class="trow st-${st}" data-id="${s.id}">
        <span class="gicon g-${s.genre}" title="${esc(GENRES[s.genre])}">${icon(GENRE_ICON[s.genre])}</span>
        <span class="trow-main">
          <span class="trow-title">${esc(s.title)}</span>
          <span class="trow-sub">
            <span class="tno">${esc(s.no)}</span>
            <span class="meta" title="${esc(s.source)}">${icon(SOURCE_ICON[s.source], 'sm')}</span>
            <span class="meta">${icon('server', 'sm')}${esc(s.host)}</span>
          </span>
        </span>
        <span class="trow-side">
          ${statusIcon(st)}
          <span class="trow-side-b">${diffBars(s.difficulty)}<span title="受付から">${receivedLabel(s.received)}</span></span>
        </span>
      </button>`;
  }).join('');
  el.querySelectorAll('.trow').forEach((b) => { b.onclick = () => requestStart(b.dataset.id); });
}

function openFilter() {
  const f = state.filter;
  const opt = (key, value, inner) => `<button class="opt ${f[key] === value ? 'on' : ''}" data-key="${key}" data-v="${value}">${inner}</button>`;
  openSheet(`
    <div class="sheet-title">${icon('filter')}絞り込み</div>
    <div class="opt-grid">
      ${opt('difficulty', 'all', 'すべて')}
      ${Object.keys(DIFF_LABEL).map((d) => opt('difficulty', d, `${diffBars(d)}${DIFF_LABEL[d]}`)).join('')}
    </div>
    <div class="opt-grid">
      ${opt('genre', 'all', 'すべて')}
      ${Object.entries(GENRES).map(([g, label]) => opt('genre', g, `${icon(GENRE_ICON[g], 'sm')}${esc(label)}`)).join('')}
    </div>
    <button class="btn primary block" data-done>${icon('check')}完了</button>`, (sheet) => {
    sheet.querySelectorAll('.opt').forEach((b) => {
      b.onclick = () => { f[b.dataset.key] = b.dataset.v; renderList(); openFilter(); };
    });
    sheet.querySelector('[data-done]').onclick = closeSheet;
  });
}

function openSort() {
  const f = state.filter;
  openSheet(`
    <div class="sheet-title">${icon('sort')}並び替え</div>
    <div class="picker">
      ${Object.entries(SORTS).map(([k, v]) => `<button data-v="${k}" class="${f.sort === k ? 'on' : ''}">${icon(v.icon)}<span>${v.label}</span>${icon('check', 'check')}</button>`).join('')}
    </div>`, (sheet) => {
    sheet.querySelectorAll('[data-v]').forEach((b) => {
      b.onclick = () => { f.sort = b.dataset.v; closeSheet(); renderList(); };
    });
  });
}

// ============================================================
// UC-2 対応を始める
// ============================================================

function requestStart(id) {
  const { session } = state;
  if (session && session.scenarioId === id) { show('session'); return; }
  if (session) {
    const cur = scenarioById(session.scenarioId);
    dialog({
      title: `${cur.no} を破棄しますか？`,
      message: '対応中の環境は失われます',
      actions: [
        { label: 'キャンセル' },
        { label: '破棄して開始', style: 'destructive', onClick: () => { state.session = null; startScenario(id); } },
      ],
    });
    return;
  }
  startScenario(id);
}

function startScenario(id, seed) {
  const sc = scenarioById(id);
  const useSeed = seed || 1 + Math.floor(Math.random() * 99999);
  state.session = null;
  state.screen = 'boot';
  closeSheet();
  renderSplash(sc.host);

  setTimeout(() => {
    if (sim.bootFail) {
      sim.bootFail = false;
      $('#sim-boot-fail').checked = false;
      dialog({
        title: '起動できませんでした',
        message: 'メモリが不足しています',
        actions: [{ label: 'OK', style: 'bold', onClick: () => show('list') }],
      });
      return;
    }
    // 中断していたチケットを始めたら、中断の記録は消す
    if (state.progress.interrupted && state.progress.interrupted.id === id) {
      state.progress.interrupted = null;
      saveProgress();
    }
    HOST = sc.host;
    const built = sc.build(useSeed);
    state.session = {
      scenarioId: id,
      seed: useSeed,
      ticket: built,
      hintsOpened: 0,
      attempts: 0,
      selected: [],
      grading: false,
      tab: 'ticket',
      timeline: [],
      history: [],
      term: [],
      cmdIndex: null,
      ctrlArmed: false,
      vm: built.vm ? clone(built.vm) : null,
      snapshot: built.vm ? clone(built.vm) : null, // 出題直後の状態（UC-4 のリセット先）
    };
    addActivity('start', '対応開始');
    termWelcome(state.session);
    show('session');
  }, 650);
}

const clone = (o) => JSON.parse(JSON.stringify(o));

function addActivity(kind, text, extra = {}) {
  const ss = state.session;
  ss.timeline.push({ kind, text, ...extra });
}

// ============================================================
// 対応画面
// ============================================================

function renderSession() {
  const ss = state.session;
  const sc = scenarioById(ss.scenarioId);

  screenEl.innerHTML = `
    <div class="navbar">
      <button class="icon-btn plain" data-act="back" aria-label="一覧へ">${icon('back')}</button>
      <div class="navbar-title"><span class="tno">${esc(sc.no)}</span>${statusIcon('doing')}</div>
      <button class="icon-btn plain" data-act="reset" aria-label="初期状態に戻す" title="初期状態に戻す">${icon('reset')}</button>
      <button class="icon-btn plain" data-act="menu" aria-label="メニュー">${icon('more')}</button>
    </div>
    <div class="tabs">
      <button data-tab="ticket" class="${ss.tab === 'ticket' ? 'on' : ''}">${icon('ticket')}チケット</button>
      <button data-tab="terminal" class="${ss.tab === 'terminal' ? 'on' : ''}">${icon('terminal')}<span class="mono">${esc(sc.host)}</span></button>
    </div>
    <div class="tab-body" id="tab-body"></div>
    <div class="actionbar">
      <button class="btn secondary hint-btn" data-act="hints" aria-label="ヒント">${icon('bulb')}<span id="hint-count">${ss.hintsOpened}/${ss.ticket.hints.length}</span></button>
      <button class="btn primary" data-act="answer">${icon('check')}解決を報告</button>
    </div>`;

  const act = (name, fn) => { screenEl.querySelector(`[data-act="${name}"]`).onclick = fn; };
  act('back', () => show('list'));
  act('reset', confirmReset);
  act('menu', openMenu);
  act('hints', () => openHints());
  act('answer', () => openAnswer());
  screenEl.querySelectorAll('[data-tab]').forEach((b) => { b.onclick = () => { ss.tab = b.dataset.tab; renderSession(); }; });

  if (ss.tab === 'ticket') renderTicketTab(ss, sc);
  else renderTerminalTab(ss, sc);
}

function renderTicketTab(ss, sc) {
  const chip = (ic, text, title) => `<span class="ichip" title="${esc(title)}">${ic}${text}</span>`;
  const items = [
    { kind: 'reporter', icon: SOURCE_ICON[sc.source], text: sc.reporter, when: `${receivedLabel(sc.received)}前` },
    ...ss.timeline.map((t) => ({ ...t, when: '' })),
  ];
  const TL_ICON = { start: 'play', hint: 'bulb', reset: 'reset', report: 'send', review: 'xCircle' };
  const yesNo = (ok) => icon(ok ? 'check' : 'x', `sm ${ok ? 'ok' : 'ng'}`);
  const body = (t) => {
    if (t.kind === 'review') {
      return `<span class="pair">${icon('server', 'sm')}${yesNo(t.envOk)}</span><span class="pair">${icon('target', 'sm')}${yesNo(t.causeOk)}</span>`;
    }
    return esc(t.text);
  };

  $('#tab-body').innerHTML = `
    <div class="scroll ticket-view">
      <div class="tcard">
        <h2 class="tcard-title">${esc(sc.title)}</h2>
        <div class="ichips">
          ${chip(diffBars(sc.difficulty), DIFF_LABEL[sc.difficulty], '難易度')}
          ${chip(icon(GENRE_ICON[sc.genre], 'sm'), esc(GENRES[sc.genre]), '分類')}
          ${chip(icon('server', 'sm'), `<span class="mono">${esc(sc.host)}</span>`, '対象ホスト')}
          ${chip(icon('hash', 'sm'), `<span class="mono">${ss.seed}</span>`, 'seed')}
          ${chip(icon('clock', 'sm'), esc(sc.target), '目安時間')}
        </div>
        <div class="symptom">${esc(ss.ticket.symptom)}</div>
      </div>
      <div class="timeline">
        ${items.map((t) => `
          <div class="tl tl-${t.kind}">
            <span class="tl-icon">${icon(t.icon || TL_ICON[t.kind], 'sm')}</span>
            <div class="tl-text">${body(t)}</div>
            ${t.when ? `<span class="tl-when">${esc(t.when)}</span>` : ''}
          </div>`).join('')}
      </div>
    </div>`;
}

function renderTerminalTab(ss, sc) {
  $('#tab-body').innerHTML = `
    <button class="strip" data-act="to-ticket">
      ${icon('ticket', 'sm')}<span class="strip-text">${esc(ss.ticket.symptom)}</span>
    </button>
    <div class="terminal" id="terminal"></div>
    <div class="keybar" id="keybar">
      ${['Esc', 'Ctrl', 'Tab', '^C', '|', '/', '~', '-', '>', '*', '←', '→', '↑', '↓']
        .map((k) => `<button data-key="${esc(k)}" class="${k === 'Ctrl' && ss.ctrlArmed ? 'armed' : ''}">${esc(k)}</button>`).join('')}
    </div>`;
  $('#tab-body').querySelector('[data-act="to-ticket"]').onclick = () => { ss.tab = 'ticket'; renderSession(); };
  mountTerminal(ss);
}

// ---------- メニュー（UC-4 / UC-7 / UC-8） ----------

function openMenu() {
  dialog({
    vertical: true,
    actions: [
      { label: '同じ seed で最初から', icon: 'repeat', onClick: confirmRestart },
      { label: 'ギブアップ', icon: 'flag', style: 'destructive', onClick: confirmGiveUp },
      { label: 'キャンセル', style: 'bold' },
    ],
  });
}

function confirmReset() {
  dialog({
    title: '初期状態に戻しますか？',
    message: 'ヒントと履歴は残ります',
    actions: [
      { label: 'キャンセル' },
      { label: '戻す', style: 'bold', onClick: resetEnv },
    ],
  });
}

function resetEnv() {
  const ss = state.session;
  if (ss.snapshot) ss.vm = clone(ss.snapshot);
  ss.history.push({ sep: '環境をリセット' });
  addActivity('reset', '初期状態に戻した');
  ss.term = [];
  termPrint(ss, '環境を出題直後の状態に戻しました。', 'note');
  renderSession();
  toast('初期状態に戻しました');
}

function confirmRestart() {
  const ss = state.session;
  dialog({
    title: `seed ${ss.seed} で最初から？`,
    message: 'ヒントと履歴は消えます',
    actions: [
      { label: 'キャンセル' },
      { label: '最初から', style: 'bold', onClick: () => startScenario(ss.scenarioId, ss.seed) },
    ],
  });
}

function confirmGiveUp() {
  dialog({
    title: 'ギブアップしますか？',
    message: '正解を表示します。解決済みにはなりません',
    actions: [
      { label: 'キャンセル' },
      { label: 'ギブアップ', style: 'destructive', onClick: () => finish('giveup') },
    ],
  });
}

// ---------- UC-3 ヒント ----------

function openHints() {
  const ss = state.session;
  const hints = ss.ticket.hints;
  const dots = hints.map((_, i) => `<i class="${i < ss.hintsOpened ? 'on' : ''}"></i>`).join('');
  const html = `
    <div class="sheet-title">${icon('bulb')}ヒント<span class="dots">${dots}</span></div>
    ${hints.map((h, i) => {
      if (i < ss.hintsOpened) return `<div class="hint"><span class="hint-no">${i + 1}</span><span>${esc(h)}</span></div>`;
      if (i === ss.hintsOpened) return `<button class="btn secondary block" data-open>${icon('bulb')}ヒント ${i + 1} を見る</button>`;
      return `<div class="hint locked"><span class="hint-no">${i + 1}</span>${icon('lock', 'sm')}</div>`;
    }).join('')}`;
  openSheet(html, (sheet) => {
    const b = sheet.querySelector('[data-open]');
    if (b) b.onclick = () => {
      addActivity('hint', hints[ss.hintsOpened]);
      ss.hintsOpened++;
      const c = $('#hint-count');
      if (c) c.textContent = `${ss.hintsOpened}/${hints.length}`;
      if (ss.tab === 'ticket') renderTicketTab(ss, scenarioById(ss.scenarioId));
      openHints();
    };
  });
}

// ---------- UC-5 解決の報告と採点 ----------

function openAnswer(judge) {
  const ss = state.session;
  const causes = ss.ticket.causes;
  const html = `
    <div class="sheet-title">${icon('target')}根本原因は？<span class="dim">（複数可）</span></div>
    ${judge ? renderJudge(judge) : ''}
    ${causes.map((c, i) => `
      <button class="choice ${ss.selected.includes(i) ? 'on' : ''}" data-i="${i}" ${ss.grading ? 'disabled' : ''}>
        <span class="choice-mark"></span><span>${esc(c.text)}</span>
      </button>`).join('')}
    <button class="btn primary block" data-submit ${ss.selected.length === 0 || ss.grading ? 'disabled' : ''}>
      ${ss.grading ? '<span class="spinner sm"></span>確認中' : `${icon('send')}報告`}
    </button>`;
  openSheet(html, (sheet) => {
    sheet.querySelectorAll('.choice').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.i);
        ss.selected = ss.selected.includes(i) ? ss.selected.filter((x) => x !== i) : [...ss.selected, i].sort();
        openAnswer(judge);
      };
    });
    sheet.querySelector('[data-submit]').onclick = submit;
    const back = sheet.querySelector('[data-back]');
    if (back) back.onclick = closeSheet;
  });
}

function renderJudge(j) {
  if (j.kind === 'timeout') {
    return `<div class="judge warn">${icon('alert')}<span>環境が応答しません。もう一度報告できます</span></div>`;
  }
  if (j.kind === 'unsupported') {
    return `<div class="judge warn">${icon('alert')}<span>モックでは採点できません（解けるのは INC-2041）</span></div>`;
  }
  const row = (ic, label, ok) => `<div class="judge-row">${icon(ic, 'sm')}<span>${label}</span>${icon(ok ? 'check' : 'x', ok ? 'ok' : 'ng')}</div>`;
  return `<div class="judge ng-card">
    <div class="judge-head">${icon('xCircle')}差し戻し</div>
    ${row('server', '環境の復旧', j.envOk)}
    ${row('target', '根本原因', j.causeOk)}
    <button class="btn secondary block" data-back>${icon('terminal')}調査に戻る</button>
  </div>`;
}

function submit() {
  const ss = state.session;
  if (ss.grading || ss.selected.length === 0) return; // 確認中の 2 回目は受け付けない
  ss.grading = true;
  openAnswer();

  setTimeout(() => {
    ss.grading = false;
    const sc = scenarioById(ss.scenarioId);
    if (sim.verifyTimeout) {
      sim.verifyTimeout = false;
      $('#sim-verify-timeout').checked = false;
      openAnswer({ kind: 'timeout' });
      return;
    }
    if (!sc.playable) { openAnswer({ kind: 'unsupported' }); return; }

    ss.attempts++;
    const envOk = verifyNginx(ss.vm, ss.ticket.port);
    // 正解の原因をすべて選び、それ以外を選んでいないときだけ原因が合っている
    const causeOk = ss.ticket.causes.every((c, i) => !!c.correct === ss.selected.includes(i));
    if (envOk && causeOk) { finish('clear'); return; }
    addActivity('report', ss.selected.map((i) => ss.ticket.causes[i].text).join(' / '));
    addActivity('review', '', { envOk, causeOk });
    if (ss.tab === 'ticket') renderTicketTab(ss, sc);
    openAnswer({ kind: 'wrong', envOk, causeOk });
  }, 900);
}

// 実アプリでは Go エンジンが VM の中を調べて判定する
function verifyNginx(vm, port) {
  return vm.nginx.running && vm.nginx.port === port;
}

function finish(kind) {
  const ss = state.session;
  const sc = scenarioById(ss.scenarioId);
  const wasCleared = state.progress.cleared.includes(sc.id);
  if (kind === 'clear' && !wasCleared) {
    state.progress.cleared.push(sc.id);
    saveProgress();
  }
  state.result = {
    kind,
    wasCleared,
    scenarioId: sc.id,
    seed: ss.seed,
    hintsOpened: ss.hintsOpened,
    hintsTotal: ss.ticket.hints.length,
    attempts: ss.attempts,
    ticket: ss.ticket,
    history: ss.history,
  };
  state.session = null;
  show('result');
}

// ============================================================
// UC-6 結果
// ============================================================

function renderResult() {
  const r = state.result;
  const sc = scenarioById(r.scenarioId);
  const correct = r.ticket.causes.filter((c) => c.correct);
  const isClear = r.kind === 'clear';

  const model = r.ticket.model.length
    ? r.ticket.model.map(([cmd, note]) => `<span class="c"># ${esc(note)}</span>\n${esc(cmd)}`).join('\n')
    : '（モック: 未作成）';
  const hist = r.history.length
    ? r.history.map((h) => h.sep ? `<span class="sep">── ${esc(h.sep)} ──</span>` : esc(h.cmd)).join('\n')
    : '（なし）';
  const sec = (ic, title, inner) => `<div class="sec"><div class="sec-h">${icon(ic, 'sm')}${title}</div>${inner}</div>`;
  const stat = (ic, value, title) => `<div class="stat" title="${title}">${icon(ic, 'sm')}<span>${value}</span></div>`;

  screenEl.innerHTML = `
    <div class="navbar">
      <button class="icon-btn plain" data-act="list" aria-label="一覧へ">${icon('back')}</button>
      <div class="navbar-title"><span class="tno">${esc(sc.no)}</span></div>
      <span class="navbar-spacer"></span>
    </div>
    <div class="scroll">
      <div class="hero ${isClear ? 'clear' : 'giveup'}">
        <div class="hero-icon">${icon(isClear ? 'check' : 'flag', 'xl')}</div>
        <div class="hero-title">${isClear ? '解決' : 'ギブアップ'}</div>
        <div class="hero-sub">${esc(sc.title)}</div>
        ${!isClear && !r.wasCleared ? '<div class="hero-note">未解決のまま</div>' : ''}
      </div>
      <div class="stats">
        ${stat('bulb', `${r.hintsOpened}/${r.hintsTotal}`, '開いたヒント')}
        ${stat('send', r.attempts, '報告した回数')}
      </div>
      ${sec('target', '根本原因', correct.map((c) => `<div class="card">${esc(c.text)}</div>`).join(''))}
      ${sec('book', '解説', `<div class="card">${esc(r.ticket.explanation)}</div>`)}
      ${sec('steps', '模範手順', `<div class="code">${model}</div>`)}
      ${sec('history', 'あなたの操作', `<div class="code">${hist}</div>`)}
      <div class="result-actions">
        <button class="btn secondary" data-act="retry">${icon('repeat')}同じ seed</button>
        <button class="btn primary" data-act="list2">${icon('list')}一覧へ</button>
      </div>
    </div>`;

  screenEl.querySelector('[data-act="list"]').onclick = () => show('list');
  screenEl.querySelector('[data-act="list2"]').onclick = () => show('list');
  screenEl.querySelector('[data-act="retry"]').onclick = () => startScenario(r.scenarioId, r.seed);
}

// ============================================================
// ターミナル（擬似シェル）
// ============================================================

let HOST = 'web-01'; // 対応中のチケットの対象ホスト

function promptText(ss) {
  const cwd = ss.vm ? ss.vm.cwd : '/root';
  const shown = cwd === '/root' ? '~' : cwd.startsWith('/root/') ? '~' + cwd.slice(5) : cwd;
  return `root@${HOST}:${shown}# `;
}

function termPrint(ss, text, cls = '') {
  for (const line of String(text).split('\n')) ss.term.push({ text: line, cls });
}

function termWelcome(ss) {
  const sc = scenarioById(ss.scenarioId);
  termPrint(ss, `Welcome to Alpine Linux 3.22 (${HOST})`, 'dim');
  if (sc.playable) {
    termPrint(ss, '（モック: 対応コマンドは help で確認できます）', 'note');
  } else {
    termPrint(ss, '（モック: このチケットは内容とヒントの表示だけです。ターミナルで解けるのは INC-2041「Nginx が応答しない」です）', 'note');
  }
}

function mountTerminal(ss) {
  const term = $('#terminal');
  const lines = ss.term.map((l) => `<div class="term-line ${l.cls}">${esc(l.text) || '&nbsp;'}</div>`).join('');
  term.innerHTML = lines +
    `<div class="term-input-line"><span class="term-prompt">${esc(promptText(ss))}</span>` +
    '<input class="term-input" id="term-input" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false" enterkeyhint="send"></div>';
  term.scrollTop = term.scrollHeight;
  const input = $('#term-input');
  term.onclick = () => input.focus();
  input.addEventListener('keydown', (e) => onTermKey(e, ss, input));
  input.focus({ preventScroll: true });

  $('#keybar').querySelectorAll('button').forEach((b) => {
    b.addEventListener('mousedown', (e) => e.preventDefault()); // 入力欄のフォーカスを保つ
    b.onclick = () => onKeybar(b.dataset.key, ss, input);
  });
}

function insertText(input, text) {
  const s = input.selectionStart, e = input.selectionEnd;
  input.value = input.value.slice(0, s) + text + input.value.slice(e);
  input.selectionStart = input.selectionEnd = s + text.length;
  input.focus();
}

function onKeybar(key, ss, input) {
  if (ss.ctrlArmed && key.length === 1) { ss.ctrlArmed = false; setCtrl(ss); ctrlCombo(key, ss, input); return; }
  switch (key) {
    case 'Esc': toast('Esc（モック: vi に対応していないため効果なし）'); break;
    case 'Ctrl': ss.ctrlArmed = !ss.ctrlArmed; setCtrl(ss); input.focus(); break;
    case 'Tab': complete(ss, input); break;
    case '^C': cancelLine(ss, input); break;
    case '←': input.selectionStart = input.selectionEnd = Math.max(0, input.selectionStart - 1); input.focus(); break;
    case '→': input.selectionStart = input.selectionEnd = Math.min(input.value.length, input.selectionEnd + 1); input.focus(); break;
    case '↑': historyNav(ss, input, -1); break;
    case '↓': historyNav(ss, input, 1); break;
    default: insertText(input, key);
  }
}

function setCtrl(ss) {
  const b = document.querySelector('#keybar [data-key="Ctrl"]');
  if (b) b.classList.toggle('armed', ss.ctrlArmed);
}

// 補助バーの Ctrl に続けて押した文字を、Ctrl との組み合わせとして扱う
function ctrlCombo(ch, ss, input) {
  const k = ch.toLowerCase();
  if (k === 'c') cancelLine(ss, input);
  else if (k === 'l') { ss.term = []; mountTerminal(ss); }
  else if (k === 'u') { input.value = ''; input.focus(); }
  else toast(`Ctrl+${ch.toUpperCase()}（モック: 未対応）`);
}

function onTermKey(e, ss, input) {
  if (ss.ctrlArmed && !e.ctrlKey && !e.metaKey && e.key.length === 1) {
    e.preventDefault();
    ss.ctrlArmed = false;
    setCtrl(ss);
    ctrlCombo(e.key, ss, input);
    return;
  }
  if (e.key === 'Enter') { e.preventDefault(); runLine(ss, input.value); return; }
  if (e.key === 'Tab') { e.preventDefault(); complete(ss, input); return; }
  if (e.key === 'ArrowUp') { e.preventDefault(); historyNav(ss, input, -1); return; }
  if (e.key === 'ArrowDown') { e.preventDefault(); historyNav(ss, input, 1); return; }
  if (e.ctrlKey && e.key === 'c') { e.preventDefault(); cancelLine(ss, input); return; }
  if (e.ctrlKey && e.key === 'l') { e.preventDefault(); ss.term = []; mountTerminal(ss); }
}

function cancelLine(ss, input) {
  termPrint(ss, promptText(ss) + input.value + '^C');
  ss.cmdIndex = null;
  mountTerminal(ss);
}

function historyNav(ss, input, dir) {
  const cmds = ss.history.filter((h) => h.cmd).map((h) => h.cmd);
  if (!cmds.length) return;
  let i = ss.cmdIndex === null ? cmds.length : ss.cmdIndex;
  i = Math.min(cmds.length, Math.max(0, i + dir));
  ss.cmdIndex = i;
  input.value = cmds[i] || '';
  input.focus();
}

function runLine(ss, line) {
  termPrint(ss, promptText(ss) + line);
  ss.cmdIndex = null;
  if (line.trim()) {
    ss.history.push({ cmd: line });
    if (ss.vm) {
      const out = execLine(ss, line);
      if (out.clear) ss.term = [];
      for (const o of out.lines) termPrint(ss, o.text, o.cls);
    } else {
      termPrint(ss, '（モック: この問題ではコマンドを実行できません）', 'note');
    }
  }
  mountTerminal(ss);
}

// ---------- Tab 補完 ----------

const COMMANDS = ['cat', 'cd', 'clear', 'curl', 'date', 'df', 'echo', 'grep', 'head', 'help', 'history', 'hostname',
  'id', 'kill', 'less', 'ls', 'lsof', 'nano', 'nginx', 'ps', 'pwd', 'sed', 'ss', 'tail', 'top', 'uname', 'vi', 'vim', 'wc', 'which', 'whoami'];

function complete(ss, input) {
  const v = input.value.slice(0, input.selectionStart);
  const m = v.match(/(\S*)$/);
  const word = m[1];
  const isFirst = v.trim() === word;
  let cands;
  if (isFirst) {
    cands = COMMANDS.filter((c) => c.startsWith(word));
  } else if (ss.vm) {
    const slash = word.lastIndexOf('/');
    const dirPart = slash >= 0 ? word.slice(0, slash + 1) : '';
    const base = slash >= 0 ? word.slice(slash + 1) : word;
    const dir = resolvePath(ss.vm, dirPart || '.');
    cands = listDir(ss.vm, dir)
      .filter((n) => n.name.startsWith(base))
      .map((n) => dirPart + n.name + (n.dir ? '/' : ''));
  } else {
    cands = [];
  }
  if (cands.length === 1) {
    const add = cands[0].slice(word.length) + (cands[0].endsWith('/') ? '' : ' ');
    insertText(input, add);
  } else if (cands.length > 1) {
    termPrint(ss, promptText(ss) + input.value);
    termPrint(ss, cands.join('  '));
    const keep = input.value;
    mountTerminal(ss);
    const ni = $('#term-input');
    ni.value = keep;
  }
}

// ---------- ファイルシステム ----------

function resolvePath(vm, p) {
  if (!p || p === '~') return '/root';
  if (p.startsWith('~/')) p = '/root/' + p.slice(2);
  const parts = (p.startsWith('/') ? p : vm.cwd + '/' + p).split('/');
  const out = [];
  for (const part of parts) {
    if (!part || part === '.') continue;
    if (part === '..') out.pop();
    else out.push(part);
  }
  return '/' + out.join('/');
}

const BASE_DIRS = ['/', '/bin', '/etc', '/home', '/opt', '/proc', '/root', '/run', '/run/nginx', '/tmp', '/usr', '/var', '/var/log', '/var/www'];

function allDirs(vm) {
  const set = new Set(BASE_DIRS);
  for (const f of Object.keys(vm.files)) {
    const parts = f.split('/');
    for (let i = 1; i < parts.length - 1; i++) set.add(parts.slice(0, i + 1).join('/'));
  }
  return set;
}
const isDir = (vm, p) => allDirs(vm).has(p);
const isFile = (vm, p) => Object.prototype.hasOwnProperty.call(vm.files, p);

function listDir(vm, dir) {
  const prefix = dir === '/' ? '/' : dir + '/';
  const names = new Map();
  for (const d of allDirs(vm)) {
    if (d !== dir && d.startsWith(prefix) && !d.slice(prefix.length).includes('/')) names.set(d.slice(prefix.length), true);
  }
  for (const f of Object.keys(vm.files)) {
    if (f.startsWith(prefix) && !f.slice(prefix.length).includes('/')) names.set(f.slice(prefix.length), false);
  }
  return [...names.entries()].sort().map(([name, dir]) => ({ name, dir }));
}

// ---------- コマンド列の解釈 ----------

// `a | b && c ; d` を、演算子とパイプラインの列に分ける
function parseLine(line) {
  const tokens = [];
  let cur = '', quote = null, has = false;
  const push = () => { if (has) tokens.push({ w: cur }); cur = ''; has = false; };
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (quote) {
      if (c === quote) quote = null; else cur += c;
      continue;
    }
    if (c === "'" || c === '"') { quote = c; has = true; continue; }
    if (c === ' ' || c === '\t') { push(); continue; }
    const two = line.slice(i, i + 2);
    if (two === '&&' || two === '||') { push(); tokens.push({ op: two }); i++; continue; }
    if (c === '|' || c === ';' || c === '>' || c === '<') { push(); tokens.push({ op: c }); continue; }
    cur += c; has = true;
  }
  push();
  if (quote) return { error: 'bash: 引用符が閉じられていません' };

  const seq = [];
  let pipeline = [[]], joiner = null;
  const flush = () => {
    if (pipeline.some((c) => c.length)) seq.push({ joiner, pipeline });
    pipeline = [[]];
  };
  for (const t of tokens) {
    if (t.w !== undefined) { pipeline[pipeline.length - 1].push(t.w); continue; }
    if (t.op === '|') { pipeline.push([]); continue; }
    if (t.op === '>' || t.op === '<') return { error: '（モック: リダイレクトには対応していません）' };
    flush();
    joiner = t.op;
  }
  flush();
  return { seq };
}

function execLine(ss, line) {
  const lines = [];
  const parsed = parseLine(line);
  if (parsed.error) return { lines: [{ text: parsed.error, cls: 'note' }] };
  let code = 0, clear = false;
  for (const { joiner, pipeline } of parsed.seq) {
    if (joiner === '&&' && code !== 0) continue;
    if (joiner === '||' && code === 0) continue;
    let stdin = null;
    for (let i = 0; i < pipeline.length; i++) {
      const argv = pipeline[i];
      if (!argv.length) { lines.push({ text: 'bash: syntax error near unexpected token `|\'', cls: 'err' }); return { lines }; }
      const r = runCommand(ss, argv, stdin);
      if (r.clear) { clear = true; lines.length = 0; }
      if (r.err) lines.push({ text: r.err, cls: 'err' });
      if (r.note) lines.push({ text: r.note, cls: 'note' });
      code = r.code || 0;
      stdin = r.out || '';
      if (i === pipeline.length - 1 && r.out) lines.push({ text: r.out.replace(/\n$/, ''), cls: '' });
    }
  }
  return { lines, clear };
}

// ---------- コマンド ----------

function splitFlags(args) {
  const flags = [], rest = [];
  for (const a of args) (a.startsWith('-') && a.length > 1 ? flags : rest).push(a);
  return { flags, rest, has: (ch) => flags.some((f) => !f.startsWith('--') && f.includes(ch)) };
}

function readInputs(vm, files, stdin, cmd) {
  if (!files.length) return { items: [{ name: null, text: stdin || '' }] };
  const items = [], errs = [];
  for (const f of files) {
    const p = resolvePath(vm, f);
    if (isFile(vm, p)) items.push({ name: f, text: vm.files[p] });
    else if (isDir(vm, p)) errs.push(`${cmd}: ${f}: Is a directory`);
    else errs.push(`${cmd}: ${f}: No such file or directory`);
  }
  return { items, err: errs.join('\n') };
}

const toLines = (text) => text.replace(/\n$/, '').split('\n');

function confCheck(vm) {
  // 文が ; { } で終わっていない行を探す（nginx は次の行の最初の語を不正な引数として報告する）
  const path = '/etc/nginx/http.d/default.conf';
  const lines = (vm.files[path] || '').split('\n');
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trim();
    if (!t || t.startsWith('#')) continue;
    if (!/[;{}]$/.test(t)) {
      const next = (lines[i + 1] || '').trim().split(/\s+/)[0] || '}';
      return { ok: false, msg: `nginx: [emerg] invalid parameter "${next.replace(/;$/, '')}" in ${path}:${i + 2}` };
    }
  }
  const m = (vm.files[path] || '').match(/^\s*listen\s+(\d+)\s*;/m);
  return { ok: true, port: m ? Number(m[1]) : 80 };
}

const CMD = {
  help() {
    return {
      out: [
        'モックで使えるコマンド:',
        '  ps [aux]  top  kill PID  ss -ltnp  lsof -i :PORT  curl [-v|-I] URL',
        '  nginx [-t | -s reload|stop]  cat [-n]  ls [-l] [-a]  cd  pwd',
        '  grep [-i|-n|-v|-c|-r]  head/tail [-n N]  wc -l  sed [-i] s/A/B/[g]',
        '  df [-h|-i]  echo  history  clear  whoami  hostname  uname  date  which',
        '演算子: |  &&  ||  ;',
        '実アプリでは本物の Linux が動くので、すべてのコマンドが使える。',
      ].join('\n'),
    };
  },
  pwd(ss) { return { out: ss.vm.cwd }; },
  whoami() { return { out: 'root' }; },
  id() { return { out: 'uid=0(root) gid=0(root) groups=0(root)' }; },
  hostname() { return { out: HOST }; },
  uname(ss, args) { return { out: args.includes('-a') ? `Linux ${HOST} 6.12.0-golinux #1 SMP aarch64 Linux` : 'Linux' }; },
  date() { return { out: new Date().toUTCString() }; },
  clear() { return { clear: true }; },
  echo(ss, args) { return { out: args.join(' ') }; },
  history(ss) {
    const cmds = ss.history.filter((h) => h.cmd);
    return { out: cmds.map((h, i) => `${String(i + 1).padStart(5)}  ${h.cmd}`).join('\n') };
  },
  which(ss, args) {
    const paths = { nginx: '/usr/sbin/nginx', curl: '/usr/bin/curl', ss: '/sbin/ss', lsof: '/usr/bin/lsof', python3: '/usr/bin/python3' };
    const out = args.filter((a) => paths[a] || COMMANDS.includes(a)).map((a) => paths[a] || `/bin/${a}`);
    return { out: out.join('\n'), code: out.length === args.length ? 0 : 1 };
  },
  exit() { return { note: '（モック: exit は無効です。問題を終えるには「回答する」かメニューのギブアップ）' }; },
  vi: editorNote, vim: editorNote, nano: editorNote, less: (ss, args, stdin) => CMD.cat(ss, args, stdin),
  systemctl() { return { err: 'bash: systemctl: command not found', code: 127 }; },
  service() { return { err: 'bash: service: command not found', code: 127 }; },

  cd(ss, args) {
    const p = resolvePath(ss.vm, args[0] || '~');
    if (!isDir(ss.vm, p)) return { err: `bash: cd: ${args[0]}: ${isFile(ss.vm, p) ? 'Not a directory' : 'No such file or directory'}`, code: 1 };
    ss.vm.cwd = p;
    return {};
  },

  ls(ss, args) {
    const { rest, has } = splitFlags(args);
    const targets = rest.length ? rest : ['.'];
    const out = [], errs = [];
    for (const t of targets) {
      const p = resolvePath(ss.vm, t);
      if (isFile(ss.vm, p)) { out.push(has('l') ? lsLong(ss.vm, p.split('/').pop(), false, p) : t); continue; }
      if (!isDir(ss.vm, p)) { errs.push(`ls: ${t}: No such file or directory`); continue; }
      if (targets.length > 1) out.push(`${t}:`);
      const entries = listDir(ss.vm, p);
      if (has('a')) entries.unshift({ name: '.', dir: true }, { name: '..', dir: true });
      if (has('l')) entries.forEach((e) => out.push(lsLong(ss.vm, e.name, e.dir, p + '/' + e.name)));
      else out.push(entries.map((e) => e.name).join('  '));
    }
    return { out: out.join('\n'), err: errs.join('\n') || undefined, code: errs.length ? 1 : 0 };
  },

  cat(ss, args, stdin) {
    const { flags, rest } = splitFlags(args);
    const { items, err } = readInputs(ss.vm, rest, stdin, 'cat');
    let text = items.map((i) => i.text).join('');
    if (flags.includes('-n')) text = toLines(text).map((l, i) => `${String(i + 1).padStart(6)}\t${l}`).join('\n');
    return { out: text, err, code: err ? 1 : 0 };
  },

  head(ss, args, stdin) { return headTail(ss, args, stdin, 'head'); },
  tail(ss, args, stdin) { return headTail(ss, args, stdin, 'tail'); },

  wc(ss, args, stdin) {
    const { rest } = splitFlags(args);
    const { items, err } = readInputs(ss.vm, rest, stdin, 'wc');
    const out = items.map((i) => {
      const n = i.text ? toLines(i.text).length : 0;
      return i.name ? `${String(n).padStart(7)} ${i.name}` : String(n);
    });
    return { out: out.join('\n'), err, code: err ? 1 : 0 };
  },

  grep(ss, args, stdin) {
    const opts = { i: false, n: false, v: false, c: false, r: false };
    const rest = [];
    for (const a of args) {
      if (/^-[invcrE]+$/.test(a)) { for (const ch of a.slice(1)) if (ch in opts) opts[ch] = true; } else rest.push(a);
    }
    if (!rest.length) return { err: 'usage: grep [-invcr] PATTERN [FILE]...', code: 2 };
    let re;
    try { re = new RegExp(rest[0], opts.i ? 'i' : ''); } catch (_) { re = new RegExp(rest[0].replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), opts.i ? 'i' : ''); }
    let files = rest.slice(1);
    if (opts.r) {
      const expanded = [];
      for (const f of files.length ? files : ['.']) {
        const p = resolvePath(ss.vm, f);
        if (isDir(ss.vm, p)) Object.keys(ss.vm.files).filter((k) => k.startsWith(p === '/' ? '/' : p + '/')).forEach((k) => expanded.push(k));
        else expanded.push(f);
      }
      files = expanded;
    }
    const { items, err } = readInputs(ss.vm, files, stdin, 'grep');
    const multi = items.length > 1;
    const out = [];
    let matched = 0;
    for (const it of items) {
      let count = 0;
      toLines(it.text).forEach((l, idx) => {
        if (re.test(l) !== opts.v) {
          count++;
          if (!opts.c) out.push(`${multi ? it.name + ':' : ''}${opts.n ? idx + 1 + ':' : ''}${l}`);
        }
      });
      if (opts.c) out.push(`${multi ? it.name + ':' : ''}${count}`);
      matched += count;
    }
    return { out: out.join('\n'), err, code: matched ? 0 : 1 };
  },

  sed(ss, args, stdin) {
    let inPlace = false;
    const exprs = [], files = [];
    for (let i = 0; i < args.length; i++) {
      const a = args[i];
      if (a === '-i') inPlace = true;
      else if (a === '-e') exprs.push(args[++i]);
      else if (a.startsWith('-')) return { note: `（モック: sed の ${a} には対応していません）`, code: 1 };
      else if (!exprs.length) exprs.push(a);
      else files.push(a);
    }
    const subs = [];
    for (const e of exprs) {
      const m = e && e.match(/^s(.)(.*?)\1(.*?)\1([g]*)$/);
      if (!m) return { note: '（モック: sed は s/置換前/置換後/[g] だけに対応しています）', code: 1 };
      let re;
      try { re = new RegExp(m[2], m[4]); } catch (_) { return { err: `sed: -e expression #1: invalid regex`, code: 1 }; }
      subs.push({ re, to: m[3].replace(/\\\//g, '/').replace(/&/g, '$&') });
    }
    const apply = (text) => text.split('\n').map((l) => subs.reduce((acc, s) => acc.replace(s.re, s.to), l)).join('\n');
    if (inPlace) {
      if (!files.length) return { err: 'sed: no input files', code: 1 };
      for (const f of files) {
        const p = resolvePath(ss.vm, f);
        if (!isFile(ss.vm, p)) return { err: `sed: can't read ${f}: No such file or directory`, code: 2 };
        ss.vm.files[p] = apply(ss.vm.files[p]);
      }
      return {};
    }
    const { items, err } = readInputs(ss.vm, files, stdin, 'sed');
    return { out: items.map((i) => apply(i.text)).join(''), err, code: err ? 2 : 0 };
  },

  ps(ss) { return { out: psTable(ss.vm) }; },
  top(ss) { return { out: psTable(ss.vm), note: '（モック: top は一度だけ表示します）' }; },

  kill(ss, args) {
    const pids = args.filter((a) => /^\d+$/.test(a)).map(Number);
    const errs = [];
    for (const pid of pids) {
      const vm = ss.vm;
      if (vm.nginx.running && (pid === vm.nginx.pid || pid === vm.nginx.pid + 1)) {
        vm.nginx = { running: false, port: null, pid: null };
        continue;
      }
      const i = vm.procs.findIndex((p) => p.pid === pid);
      if (i <= 0) errs.push(`bash: kill: (${pid}) - ${pid === 1 ? 'Operation not permitted' : 'No such process'}`);
      else vm.procs.splice(i, 1);
    }
    return { err: errs.join('\n') || undefined, code: errs.length ? 1 : 0 };
  },

  ss(ss, args) {
    const { has } = splitFlags(args);
    const head = 'State   Recv-Q  Send-Q   Local Address:Port    Peer Address:Port  Process';
    if (!has('l')) return { out: head };
    const rows = listeners(ss.vm).map((l) =>
      `LISTEN  0       511            0.0.0.0:${String(l.port).padEnd(5)}         0.0.0.0:*      ${has('p') ? `users:(("${l.name}",pid=${l.pid},fd=6))` : ''}`);
    return { out: [head, ...rows].join('\n') };
  },

  lsof(ss, args) {
    const i = args.indexOf('-i');
    const spec = i >= 0 ? args[i + 1] || '' : '';
    const port = Number((spec.match(/:(\d+)/) || [])[1]);
    const ls = listeners(ss.vm).filter((l) => !port || l.port === port);
    if (i < 0) return { note: '（モック: lsof は -i :PORT だけに対応しています）', code: 1 };
    if (!ls.length) return { code: 1 };
    const head = 'COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME';
    return { out: [head, ...ls.map((l) => `${l.name.padEnd(9)} ${String(l.pid).padStart(4)} ${l.user.padEnd(6)} 6u  IPv4  12345      0t0  TCP *:${l.port} (LISTEN)`)].join('\n') };
  },

  curl(ss, args) {
    const { has, rest } = splitFlags(args);
    const url = rest[0];
    if (!url) return { err: 'curl: try \'curl --help\' for more information', code: 2 };
    const m = url.replace(/^https?:\/\//, '').match(/^([^:/]+)(?::(\d+))?(\/.*)?$/);
    if (!m) return { err: `curl: (3) URL rejected: Bad hostname`, code: 3 };
    const host = m[1], port = Number(m[2] || 80);
    const verbose = has('v'), headOnly = has('I');
    if (!['localhost', '127.0.0.1', HOST].includes(host)) {
      return { err: `curl: (6) Could not resolve host: ${host}`, code: 6 };
    }
    const l = listeners(ss.vm).find((x) => x.port === port);
    const pre = verbose ? [`*   Trying 127.0.0.1:${port}...`] : [];
    if (!l) {
      return { out: pre.join('\n') || undefined, err: `curl: (7) Failed to connect to ${host} port ${port} after 0 ms: Couldn't connect to server`, code: 7 };
    }
    const body = l.name === 'nginx' ? ss.vm.files['/var/www/app/index.html'] : '<!DOCTYPE HTML>\n<title>Directory listing for /</title>\n';
    const headers = [`HTTP/1.1 200 OK`, `Server: ${l.name === 'nginx' ? 'nginx/1.28.0' : 'SimpleHTTP/0.6 Python/3.12'}`, 'Content-Type: text/html', `Content-Length: ${body.length}`];
    if (headOnly) return { out: headers.join('\n') };
    if (verbose) {
      return {
        out: [...pre, `* Connected to ${host} (127.0.0.1) port ${port}`, `> GET ${m[3] || '/'} HTTP/1.1`, `> Host: ${host}:${port}`, '>',
          ...headers.map((h) => '< ' + h), '<', body].join('\n'),
      };
    }
    return { out: body };
  },

  nginx(ss, args) {
    const vm = ss.vm;
    if (args.includes('-t') || args.includes('-T')) {
      const c = confCheck(vm);
      if (!c.ok) return { err: `${c.msg}\nnginx: configuration file /etc/nginx/nginx.conf test failed`, code: 1 };
      return { err: 'nginx: the configuration file /etc/nginx/nginx.conf syntax is ok\nnginx: configuration file /etc/nginx/nginx.conf test is successful' };
    }
    const si = args.indexOf('-s');
    if (si >= 0) {
      const sig = args[si + 1];
      if (!vm.nginx.running) return { err: 'nginx: [error] open() "/run/nginx/nginx.pid" failed (2: No such file or directory)', code: 1 };
      if (sig === 'stop' || sig === 'quit') { vm.nginx = { running: false, port: null, pid: null }; return {}; }
      if (sig === 'reload') {
        const c = confCheck(vm);
        if (!c.ok) return { err: c.msg, code: 1 };
        vm.nginx.port = c.port;
        return {};
      }
      return { err: `nginx: invalid option: "${sig}"`, code: 1 };
    }
    if (args.length) return { note: `（モック: nginx ${args.join(' ')} には対応していません）`, code: 1 };
    const c = confCheck(vm);
    if (!c.ok) return { err: c.msg, code: 1 };
    if (vm.nginx.running) return { err: `nginx: [emerg] bind() to 0.0.0.0:${vm.nginx.port} failed (98: Address in use)`, code: 1 };
    const busy = listeners(vm).find((l) => l.port === c.port);
    if (busy) return { err: `nginx: [emerg] bind() to 0.0.0.0:${c.port} failed (98: Address in use)`, code: 1 };
    const maxPid = Math.max(...vm.procs.map((p) => p.pid));
    vm.nginx = { running: true, port: c.port, pid: maxPid + 7 + Math.floor(Math.random() * 30) };
    return {};
  },

  df(ss, args) {
    if (args.includes('-i')) {
      return { out: 'Filesystem     Inodes IUsed  IFree IUse% Mounted on\n/dev/root      131072 18342 112730   14% /\ntmpfs           32768     9  32759    1% /run' };
    }
    return { out: 'Filesystem      Size  Used Avail Use% Mounted on\n/dev/root       2.0G  412M  1.5G  22% /\ntmpfs           128M  4.0K  128M   1% /run' };
  },
};

function editorNote() {
  return { note: '（モック: エディタには対応していません。sed -i \'s/置換前/置換後/\' FILE を使ってください。実アプリでは vi が使えます）', code: 1 };
}

function headTail(ss, args, stdin, cmd) {
  let n = 10;
  const files = [];
  let follow = false;
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a === '-n') n = Number(args[++i]);
    else if (/^-n\d+$/.test(a)) n = Number(a.slice(2));
    else if (/^-\d+$/.test(a)) n = Number(a.slice(1));
    else if (a === '-f' || a === '-F') follow = true;
    else files.push(a);
  }
  const { items, err } = readInputs(ss.vm, files, stdin, cmd);
  const out = items.map((it) => {
    const ls = toLines(it.text);
    const sel = cmd === 'head' ? ls.slice(0, n) : ls.slice(Math.max(0, ls.length - n));
    return (items.length > 1 ? `==> ${it.name} <==\n` : '') + sel.join('\n');
  });
  return { out: out.join('\n'), err, code: err ? 1 : 0, note: follow ? '（モック: -f は追従しません）' : undefined };
}

function listeners(vm) {
  const ls = vm.procs.filter((p) => p.listen).map((p) => ({ port: p.listen, name: p.cmd.split(' ')[0], pid: p.pid, user: p.user }));
  if (vm.nginx.running) ls.push({ port: vm.nginx.port, name: 'nginx', pid: vm.nginx.pid, user: 'root' });
  return ls.sort((a, b) => a.port - b.port);
}

function psTable(vm) {
  const rows = vm.procs.map((p) => ({ ...p }));
  if (vm.nginx.running) {
    rows.push({ pid: vm.nginx.pid, user: 'root', cmd: 'nginx: master process nginx' });
    rows.push({ pid: vm.nginx.pid + 1, user: 'nginx', cmd: 'nginx: worker process' });
  }
  return ['USER       PID %CPU %MEM    VSZ   RSS TTY      STAT START   TIME COMMAND',
    ...rows.map((p) => `${p.user.padEnd(8)} ${String(p.pid).padStart(5)}  0.0  0.4   4520  1820 ?        S    09:00   0:00 ${p.cmd}`),
    `root     ${String(Math.max(...rows.map((r) => r.pid)) + 40).padStart(5)}  0.0  0.3   2384  1532 pts/0    Ss   09:41   0:00 -bash`,
  ].join('\n');
}

function lsLong(vm, name, dir, path) {
  const size = dir ? 4096 : (vm.files[path] || '').length;
  return `${dir ? 'drwxr-xr-x' : '-rw-r--r--'}    1 root     root     ${String(size).padStart(6)} Dec 10 09:30 ${name}`;
}

function runCommand(ss, argv, stdin) {
  const [name, ...args] = argv;
  const fn = CMD[name];
  if (!fn) {
    return { err: `bash: ${name}: command not found`, note: '（モック: 対応コマンドは help で確認できます）', code: 127 };
  }
  return fn(ss, args, stdin);
}

// ============================================================
// モック操作パネル
// ============================================================

$('#sim-boot-fail').onchange = (e) => { sim.bootFail = e.target.checked; };
$('#sim-verify-timeout').onchange = (e) => { sim.verifyTimeout = e.target.checked; };

function simulateRestart() {
  if (state.session) {
    state.progress.interrupted = { id: state.session.scenarioId, seed: state.session.seed };
    saveProgress();
  }
  state.session = null;
  state.result = null;
  state.screen = 'boot';
  closeSheet();
  $('#dialog-backdrop').hidden = true;
  renderSplash('');
  setTimeout(() => show('list'), 700);
}
$('#sim-kill').onclick = simulateRestart;

$('#sim-clear').onclick = () => {
  state.progress = { cleared: [], interrupted: null };
  saveProgress();
  if (state.screen === 'list') renderList();
  toast('進捗を消しました');
};

// ページを閉じる・再読み込みすることも「アプリの終了」とみなす
window.addEventListener('pagehide', () => {
  if (state.session) {
    state.progress.interrupted = { id: state.session.scenarioId, seed: state.session.seed };
    saveProgress();
  }
});

show('list');

setTimeout(() => { throw new Error('sabotage: page exception'); }, 0);
