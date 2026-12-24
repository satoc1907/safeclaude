#!/usr/bin/env node
// Claude Code の会話記録 (.jsonl) を、人が読める Markdown に書き出す。
//
// Stop / SessionEnd フックから呼ばれる（managed-settings.json 参照）。
// 標準入力でフックの JSON を受け取り、transcript_path の内容を
//   <作業ディレクトリ>/.claude-logs/<開始日時>_<セッションID先頭8桁>.md
// に書き出す。応答のたびに同じファイルを上書きする。
//
// 手動でも実行できる:
//   node export-markdown.cjs <transcript.jsonl> [出力ディレクトリ]
//
// 方針: このスクリプトが失敗しても Claude Code の動作を止めない
// （常に終了コード 0、標準出力には何も出さない）。
'use strict';

const fs = require('fs');
const path = require('path');

const TZ = process.env.SAFECLAUDE_LOG_TZ || process.env.TZ || 'Asia/Tokyo';
const OUT_DIR_NAME = '.claude-logs';

function parts(ts) {
  const d = new Date(ts);
  if (isNaN(d)) return null;
  let f;
  try {
    f = new Intl.DateTimeFormat('en-CA', {
      timeZone: TZ, hour12: false,
      year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit',
    });
  } catch (_) {
    f = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'UTC', hour12: false,
      year: 'numeric', month: '2-digit', day: '2-digit',
      hour: '2-digit', minute: '2-digit',
    });
  }
  const p = {};
  for (const x of f.formatToParts(d)) p[x.type] = x.value;
  if (p.hour === '24') p.hour = '00';
  return p;
}
const fmtFull = (ts) => { const p = parts(ts); return p ? `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}` : '?'; };
const fmtFile = (ts) => { const p = parts(ts); return p ? `${p.year}-${p.month}-${p.day}_${p.hour}${p.minute}` : 'unknown'; };

function oneLine(s, max) {
  s = String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
  return s.length > max ? s.slice(0, max) + '…' : s;
}

function code(s) {
  s = String(s);
  if (!s) return '';
  let fence = '`';
  while (s.includes(fence)) fence += '`';
  const pad = s.startsWith('`') || s.endsWith('`') ? ' ' : '';
  return fence + pad + s + pad + fence;
}

function toolLine(block) {
  const inp = block.input || {};
  const name = block.name || 'tool';
  let detail =
    inp.command || inp.file_path || inp.path || inp.notebook_path ||
    inp.pattern || inp.query || inp.url || inp.description || inp.prompt || inp.skill;
  if (detail == null) {
    try { detail = JSON.stringify(inp); } catch (_) { detail = ''; }
    if (detail === '{}') detail = '';
  }
  detail = oneLine(detail, 200);
  return `- 🔧 ${name}${detail ? ': ' + code(detail) : ''}`;
}

// Claude Code が内部的に差し込む user メッセージ（スラッシュコマンドやその出力など）。
// タグのままだと Markdown 表示で消えるので、読める形に直す。題名にも使わない。
const INTERNAL = /^\s*<(command-name|command-message|command-args|local-command-[a-z]+|bash-[a-z]+|task-notification|system-reminder)\b/;

function fence(s) {
  let f = '```';
  while (s.includes(f)) f += '`';
  return [f + 'text', s, f];
}

function internalBlock(text) {
  const m = text.match(/<command-name>([\s\S]*?)<\/command-name>/);
  if (m) {
    const a = text.match(/<command-args>([\s\S]*?)<\/command-args>/);
    const cmd = (m[1].trim() + ' ' + (a ? a[1].trim() : '')).trim();
    const rest = text.match(/<local-command-stdout>([\s\S]*?)<\/local-command-stdout>/);
    const out = [`*コマンド:* ${code(cmd)}`, ''];
    if (rest && rest[1].trim()) out.push(...fence(rest[1].trim()), '');
    return out;
  }
  return [...fence(text.trim()), ''];
}

function userText(text, meta, body, heading, ts) {
  if (!text || !text.trim()) return;
  heading('user', ts);
  if (INTERNAL.test(text)) { body.push(...internalBlock(text)); return; }
  if (!meta.firstPrompt) meta.firstPrompt = text;
  body.push(text.trim(), '');
}

function resultText(block) {
  const c = block.content;
  if (typeof c === 'string') return c;
  if (Array.isArray(c)) return c.map((x) => (x && x.type === 'text' ? x.text : '')).join('\n');
  return '';
}

function render(lines) {
  const meta = { sessionId: '', first: null, last: null, cwd: '', branch: '', title: '', firstPrompt: '' };
  const body = [];
  let speaker = null;

  const heading = (who, ts) => {
    if (speaker === who) return;
    speaker = who;
    const label = who === 'user' ? '👤 ユーザー' : '🤖 Claude';
    body.push('', '---', '', `## ${label}（${fmtFull(ts)}）`, '');
  };

  for (const line of lines) {
    if (!line.trim()) continue;
    let e;
    try { e = JSON.parse(line); } catch (_) { continue; }
    if (!e || typeof e !== 'object') continue;

    if (e.sessionId && !meta.sessionId) meta.sessionId = e.sessionId;
    if (e.type === 'ai-title' && e.aiTitle) meta.title = e.aiTitle;
    if (e.type === 'custom-title' && e.customTitle) meta.title = e.customTitle;
    if (e.timestamp) { if (!meta.first) meta.first = e.timestamp; meta.last = e.timestamp; }
    if (e.cwd && !meta.cwd) meta.cwd = e.cwd;
    if (e.gitBranch) meta.branch = e.gitBranch;

    if (e.type !== 'user' && e.type !== 'assistant') continue;
    if (e.isSidechain || e.isMeta) continue;
    const msg = e.message;
    if (!msg) continue;
    const content = msg.content;

    if (e.type === 'user') {
      if (typeof content === 'string') {
        if (!content.trim()) continue;
        if (e.isCompactSummary) {
          heading('user', e.timestamp);
          body.push('*（ここまでの会話の自動要約）*', '', content.trim(), '');
        } else {
          userText(content, meta, body, heading, e.timestamp);
        }
      } else if (Array.isArray(content)) {
        for (const b of content) {
          if (!b) continue;
          if (b.type === 'text') {
            userText(b.text, meta, body, heading, e.timestamp);
          } else if (b.type === 'image') {
            heading('user', e.timestamp);
            body.push('*（画像）*', '');
          } else if (b.type === 'tool_result' && b.is_error) {
            // ツールの出力は省略するが、失敗だけは一行で残す
            body.push(`  - ⚠️ エラー: ${code(oneLine(resultText(b), 200))}`);
          }
        }
      }
    } else {
      if (!Array.isArray(content)) continue;
      for (const b of content) {
        if (!b) continue;
        if (b.type === 'text' && b.text && b.text.trim()) {
          heading('assistant', e.timestamp);
          // 直前がツールの箇条書きだと本文がその続きに見えるので、空行で区切る
          body.push('', b.text.trim(), '');
        } else if (b.type === 'tool_use') {
          heading('assistant', e.timestamp);
          body.push(toolLine(b));
        }
      }
    }
  }

  const title = oneLine(meta.title || meta.firstPrompt || '(無題のセッション)', 80).replace(/^#+\s*/, '');
  const head = [
    `# ${title}`,
    '',
    `- セッションID: ${code(meta.sessionId || '?')}`,
    `- 開始: ${fmtFull(meta.first)}（${TZ}）`,
    `- 最終更新: ${fmtFull(meta.last)}`,
  ];
  if (meta.cwd) head.push(`- 作業ディレクトリ: ${code(meta.cwd)}`);
  if (meta.branch) head.push(`- ブランチ: ${code(meta.branch)}`);
  head.push(
    '',
    '> このファイルは自動生成です（応答のたびに上書き）。ツールの出力と思考過程は省略しています。',
    '> 全文は `.claude-memory/` 以下の同じセッションIDの `.jsonl` にあります。',
  );
  return { meta, title, text: head.concat(body).join('\n').replace(/\n{3,}/g, '\n\n') + '\n' };
}

function writeAtomic(file, text) {
  const tmp = `${file}.tmp-${process.pid}`;
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

function updateIndex(outDir) {
  const rows = [];
  for (const name of fs.readdirSync(outDir)) {
    if (!/^\d{4}-\d{2}-\d{2}_\d{4}_[0-9a-f]{8}\.md$/.test(name)) continue;
    let title = '';
    try {
      const fd = fs.openSync(path.join(outDir, name), 'r');
      const buf = Buffer.alloc(600);
      const n = fs.readSync(fd, buf, 0, 600, 0);
      fs.closeSync(fd);
      title = buf.slice(0, n).toString('utf8').split('\n')[0].replace(/^#\s*/, '').replace(/\uFFFD+$/, '');
    } catch (_) { /* 読めないものは題名なしで載せる */ }
    rows.push({ name, title });
  }
  rows.sort((a, b) => (a.name < b.name ? 1 : -1));
  const out = ['# 会話ログ一覧', '', '新しい順。自動生成（応答のたびに上書き）。', ''];
  for (const r of rows) {
    const when = r.name.slice(0, 10) + ' ' + r.name.slice(11, 13) + ':' + r.name.slice(13, 15);
    out.push(`- ${when} — [${r.title.replace(/[\[\]]/g, '') || r.name}](${r.name})`);
  }
  writeAtomic(path.join(outDir, 'INDEX.md'), out.join('\n') + '\n');
}

function main() {
  let transcript = process.argv[2];
  let outDir = process.argv[3];
  if (!transcript) {
    let input = {};
    try { input = JSON.parse(fs.readFileSync(0, 'utf8') || '{}'); } catch (_) { input = {}; }
    transcript = input.transcript_path;
    const base = process.env.CLAUDE_PROJECT_DIR || input.cwd;
    if (base) outDir = path.join(base, OUT_DIR_NAME);
  }
  if (!transcript || !fs.existsSync(transcript)) return;
  if (!outDir) outDir = path.join(process.cwd(), OUT_DIR_NAME);

  const lines = fs.readFileSync(transcript, 'utf8').split('\n');
  const { meta, text } = render(lines);
  if (!meta.first) return; // まだ会話が始まっていない

  const sid = meta.sessionId || path.basename(transcript, '.jsonl');
  const sid8 = sid.replace(/[^0-9a-f]/gi, '').slice(0, 8).toLowerCase().padEnd(8, '0');
  fs.mkdirSync(outDir, { recursive: true });
  writeAtomic(path.join(outDir, `${fmtFile(meta.first)}_${sid8}.md`), text);
  try { updateIndex(outDir); } catch (_) { /* 一覧は作れなくても本体は残す */ }
}

try { main(); } catch (_) { /* フックとしては常に成功扱いにする */ }
process.exit(0);
