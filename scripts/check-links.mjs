#!/usr/bin/env node
// リポジトリ内の Markdown のリンク（ファイルと見出しのアンカー）が切れていないかを確かめる。
// 外部 URL は見ない。アンカーは GitHub と同じ規則で見出しから作る（日本語の見出しを含む）。
// 使い方: node scripts/check-links.mjs  （git で管理している *.md をすべて調べる）
// 見ないもの: 参照形式のリンク（[t][ref]）、HTML の <a href>、行をまたぐリンク、リンク文字列の中の [ ]。
// 今の文書では使っていない。使うようになったら、ここで扱えるようにする。
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';

const root = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
const files = execFileSync('git', ['ls-files', '-z', '--', '*.md'], { cwd: root, encoding: 'utf8' })
  .split('\0').filter(Boolean);

// コードブロックの行を空にした、行の配列を返す（CommonMark のフェンスの規則）。
// 開きは 3 つ以上の ` か ~（字下げは 3 文字まで。` の開きの情報文字列に ` を含まない）、
// 閉じは開きと同じ文字で開き以上の長さ、後ろに空白しか無いもの。閉じないまま終わったらエラーにする。
function proseLines(text, file) {
  const out = [];
  let fence = null;
  text.split('\n').forEach((line, i) => {
    if (!fence) {
      const m = line.match(/^ {0,3}(`{3,}|~{3,})(.*)$/);
      if (m && !(m[1][0] === '`' && m[2].includes('`'))) {
        fence = { ch: m[1][0], len: m[1].length, line: i + 1 };
        out.push('');
        return;
      }
      out.push(line);
      return;
    }
    const c = line.match(/^ {0,3}(`{3,}|~{3,})\s*$/);
    if (c && c[1][0] === fence.ch && c[1].length >= fence.len) fence = null;
    out.push('');
  });
  if (fence) problems.push(`${file}:${fence.line}: 閉じていないコードブロック`);
  return out;
}

// GitHub の見出しアンカーの作り方（github-slugger と同じ規則）。
// コードスパンの中身はそのまま残し、外側の強調の記号（* と、語の境目の _）を外す。
function slug(heading) {
  const parts = heading.split(/(`[^`]*`)/);
  const text = parts.map((p, i) => {
    if (i % 2 === 1) return p.slice(1, -1);
    return p
      .replace(/!\[[^\]]*\]\([^)]*\)/g, '')
      .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
      .replace(/<[^>]+>/g, '')
      .replace(/&[a-z]+;|&#\d+;/gi, '')
      .replace(/\*+/g, '')
      .replace(/(^|[^\p{L}\p{N}])_+|_+(?=[^\p{L}\p{N}]|$)/gu, '$1');
  }).join('');
  return text.toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc} -]/gu, '').replace(/ /g, '-');
}

const problems = [];
const anchorCache = new Map();
function anchorsOf(file) {
  if (!anchorCache.has(file)) {
    const set = new Set();
    for (const line of proseLines(readFileSync(file, 'utf8'), path.relative(root, file))) {
      const m = line.match(/^ {0,3}#{1,6}\s+(.*?)\s*#*\s*$/);
      if (!m) continue;
      // 同じアンカーがあれば -1, -2 … を付け、付けたものとも重ならない番号にする（github-slugger と同じ）
      const base = slug(m[1]);
      let id = base;
      for (let n = 1; set.has(id); n++) id = `${base}-${n}`;
      set.add(id);
    }
    anchorCache.set(file, set);
  }
  return anchorCache.get(file);
}

for (const rel of files) {
  const abs = path.join(root, rel);
  proseLines(readFileSync(abs, 'utf8'), rel).forEach((line, i) => {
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
