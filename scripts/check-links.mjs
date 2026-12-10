#!/usr/bin/env node
// リポジトリ内の Markdown のリンク（ファイルと見出しのアンカー）が切れていないかを確かめる。
// 外部 URL は見ない。アンカーは GitHub と同じ規則で見出しから作る（日本語の見出しを含む）。
// 使い方: node scripts/check-links.mjs  （git で管理している *.md をすべて調べる）
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';

const root = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
const files = execFileSync('git', ['ls-files', '-z', '--', '*.md'], { cwd: root, encoding: 'utf8' })
  .split('\0').filter(Boolean);

// コードブロックの行を除いた、行の配列を返す
function proseLines(text) {
  const out = [];
  let fence = null;
  for (const line of text.split('\n')) {
    const m = line.match(/^\s*(`{3,}|~{3,})/);
    if (m) {
      if (!fence) fence = m[1][0];
      else if (m[1][0] === fence) fence = null;
      out.push('');
      continue;
    }
    out.push(fence ? '' : line);
  }
  return out;
}

// GitHub の見出しアンカーの作り方（github-slugger と同じ規則）
function slug(heading) {
  const text = heading
    .replace(/`([^`]*)`/g, '$1')
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\*\*|__/g, '')
    .replace(/<[^>]+>/g, '');
  return text.toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc} -]/gu, '').replace(/ /g, '-');
}

const anchorCache = new Map();
function anchorsOf(file) {
  if (!anchorCache.has(file)) {
    const seen = new Map();
    const set = new Set();
    for (const line of proseLines(readFileSync(file, 'utf8'))) {
      const m = line.match(/^#{1,6}\s+(.*?)\s*#*\s*$/);
      if (!m) continue;
      const base = slug(m[1]);
      const n = seen.get(base) ?? 0;
      seen.set(base, n + 1);
      set.add(n === 0 ? base : `${base}-${n}`);
    }
    anchorCache.set(file, set);
  }
  return anchorCache.get(file);
}

const problems = [];
for (const rel of files) {
  const abs = path.join(root, rel);
  proseLines(readFileSync(abs, 'utf8')).forEach((line, i) => {
    const prose = line.replace(/`[^`]*`/g, '');
    for (const m of prose.matchAll(/!?\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)/g)) {
      const target = m[1];
      if (/^[a-z][a-z0-9+.-]*:/i.test(target)) continue; // http: / mailto: などの外部リンク
      const [rawPath, rawFrag] = target.split('#');
      const dest = rawPath ? path.resolve(path.dirname(abs), decodeURIComponent(rawPath)) : abs;
      const where = `${rel}:${i + 1}`;
      if (!existsSync(dest)) { problems.push(`${where}: ファイルが無い: ${target}`); continue; }
      if (rawFrag === undefined) continue;
      if (statSync(dest).isDirectory() || !dest.endsWith('.md')) continue; // Markdown 以外のアンカーは見ない
      const frag = decodeURIComponent(rawFrag);
      if (!anchorsOf(dest).has(frag)) problems.push(`${where}: 見出しが無い: ${target}`);
    }
  });
}

if (problems.length) {
  console.error(problems.join('\n'));
  console.error(`\nリンク切れ ${problems.length} 件`);
  process.exit(1);
}
console.log(`${files.length} 個の Markdown のリンクを確かめた。リンク切れは無い`);
