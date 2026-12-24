#!/usr/bin/env node
/**
 * 长卷 LongScroll · WorkBuddy 轻量版（零依赖，Node 18+）
 *
 * 数据目录：$LONGSCROLL_DIR，或 /opt/wb/workspace/.longscroll，或 ./.longscroll
 * 子命令：notes | rules | window | handoff | redact | status | help
 */
import fs from 'node:fs';
import path from 'node:path';

const ROOT = process.env.LONGSCROLL_DIR
  || (fs.existsSync('/opt/wb/workspace') ? '/opt/wb/workspace/.longscroll' : path.resolve('.longscroll'));
const DIRS = { windows: path.join(ROOT, 'windows'), handoffs: path.join(ROOT, 'handoffs') };
const NOTES = path.join(ROOT, 'notes.md');
const RULES = path.join(ROOT, 'rules.json');
const STATE = path.join(ROOT, 'state.json');

for (const d of [ROOT, DIRS.windows, DIRS.handoffs]) fs.mkdirSync(d, { recursive: true });

const readJSON = (f, d) => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return d; } };
const writeJSON = (f, v) => fs.writeFileSync(f, JSON.stringify(v, null, 2) + '\n');
const readText = (f) => { try { return fs.readFileSync(f, 'utf8'); } catch { return ''; } };
/** --text 参数里的字面 \n 转成换行（方便命令行里写多行） */
const unesc = (s2) => String(s2).replace(/\\n/g, '\n');

/** 强制脱敏：手机号 / 邮箱 / 身份证号 / 常见密钥串 */
export function redact(s) {
  return String(s)
    .replace(/(?<!\d)(1[3-9]\d{9})(?!\d)/g, '[手机号已脱敏]')
    .replace(/[\w.+-]+@[\w-]+\.[\w.-]+/g, '[邮箱已脱敏]')
    .replace(/(?<!\d)\d{17}[\dXx](?!\d)/g, '[证件号已脱敏]')
    .replace(/\b(sk-[A-Za-z0-9_-]{8,}|ghp_[A-Za-z0-9]{20,})\b/g, '[密钥已脱敏]');
}

function readStdin() {
  try { return fs.readFileSync(0, 'utf8'); } catch { return ''; }
}

function parse(argv) {
  const out = { _: [], flags: {} };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--text' || a === '--from' || a === '--limit' || a === '--window' || a === '--grep' || a === '--dir' || a === '--days' || a === '--out') {
      out.flags[a.slice(2)] = argv[++i] ?? ''; continue;
    }
    if (a === '--errors' || a === '--stdin') { out.flags[a.slice(2)] = true; continue; }
    out._.push(a);
  }
  return out;
}

function nextNumber(prefix) {
  const st = readJSON(STATE, { window: 0, handoff: 0 });
  st[prefix] = (st[prefix] || 0) + 1;
  writeJSON(STATE, st);
  return String(st[prefix]).padStart(4, '0');
}
function currentNumber(prefix) {
  const st = readJSON(STATE, { window: 0, handoff: 0 });
  return String(st[prefix] || 0).padStart(4, '0');
}

function listFiles(dir) {
  return fs.readdirSync(dir).filter((f) => /\d{4}\.md$/.test(f)).sort();
}
function walkJSONL(dir, out = []) {
  let ents = [];
  try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return out; }
  for (const e of ents) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walkJSONL(p, out);
    else if (e.isFile() && e.name.endsWith('.jsonl')) out.push(p);
  }
  return out;
}

/* ---------- BM25（零依赖）---------- */
function tokenize(text) {
  const t = String(text).toLowerCase();
  const toks = [];
  for (const m of t.matchAll(/[a-z0-9_]{2,}/g)) toks.push(m[0]);
  for (const m of t.matchAll(/[\u4e00-\u9fff]+/g)) {
    const s = m[0];
    for (let i = 0; i < s.length - 1; i++) toks.push(s.slice(i, i + 2));
    if (s.length === 1) toks.push(s);
  }
  return toks;
}
function bm25(query, docs, k1 = 1.2, b = 0.75) {
  const q = tokenize(query);
  if (!q.length) return docs.map((d) => ({ ...d, score: 0 }));
  const docToks = docs.map((d) => tokenize(d.text));
  const N = docs.length;
  const avgdl = docToks.reduce((n, t) => n + t.length, 0) / Math.max(1, N);
  const df = new Map();
  for (const toks of docToks) for (const tk of new Set(toks)) df.set(tk, (df.get(tk) || 0) + 1);
  return docs.map((d, i) => {
    const toks = docToks[i];
    const tf = new Map();
    for (const tk of toks) tf.set(tk, (tf.get(tk) || 0) + 1);
    let score = 0;
    for (const tk of q) {
      const f = tf.get(tk) || 0; if (!f) continue;
      const idf = Math.log(1 + (N - (df.get(tk) || 0) + 0.5) / ((df.get(tk) || 0) + 0.5));
      score += idf * (f * (k1 + 1)) / (f + k1 * (1 - b + b * toks.length / avgdl));
    }
    return { ...d, score };
  }).sort((a, b2) => b2.score - a.score);
}

/* ---------- 子命令 ---------- */
function cmdNotes(p) {
  const sub = p._[0] || 'read';
  if (sub === 'read') {
    const t = readText(NOTES);
    console.log(t.trim() ? t : '（尚无笔记）');
    return;
  }
  if (sub === 'write') {
    let text = p.flags.text != null ? unesc(p.flags.text) : p._.slice(1).join(' ');
    if (!text) text = readStdin();
    if (!text.trim()) { console.error('无内容：用 --text "..."、位置参数或管道输入'); process.exit(2); }
    fs.writeFileSync(NOTES, redact(text).trim() + '\n');
    console.log(`笔记已写入 ${NOTES}（${redact(text).trim().length} 字符）`);
    return;
  }
  if (sub === 'append') {
    let text = p.flags.text ?? p._.slice(1).join(' ');
    if (!text) text = readStdin();
    if (!text.trim()) { console.error('无内容'); process.exit(2); }
    const prev = readText(NOTES);
    fs.writeFileSync(NOTES, (prev ? prev.replace(/\n*$/, '\n\n') : '') + redact(text).trim() + '\n');
    console.log(`已追加到 ${NOTES}`);
    return;
  }
  if (sub === 'search') {
    const kw = p._.slice(1); if (!kw.length) { console.error('用法：notes search <关键词...>'); process.exit(2); }
    const lines = readText(NOTES).split('\n');
    const hits = [];
    lines.forEach((l, i) => { if (kw.some((k) => l.toLowerCase().includes(k.toLowerCase()))) hits.push(`  ${i + 1}: ${l}`); });
    console.log(hits.length ? hits.join('\n') : '（无匹配）');
    return;
  }
  console.error('用法：notes read|write|append|search'); process.exit(2);
}

function cmdRules(p) {
  const sub = p._[0] || 'list';
  const rules = readJSON(RULES, { rules: [] });
  if (sub === 'add') {
    let text = p.flags.text ?? p._.slice(1).join(' ');
    if (!text.trim()) { console.error('用法：rules add "固定规则"'); process.exit(2); }
    text = redact(text).trim();
    if (text.length > 240) { console.error('每条规则 ≤240 字符'); process.exit(2); }
    if (rules.rules.length >= 8) { console.error('最多 8 条固定规则'); process.exit(2); }
    rules.rules.push(text); writeJSON(RULES, rules);
    console.log(`已加规则（${rules.rules.length}/8）`); rules.rules.forEach((r, i) => console.log(`  ${i + 1}. ${r}`));
    return;
  }
  if (sub === 'list') {
    if (!rules.rules.length) { console.log('（无固定规则）'); return; }
    rules.rules.forEach((r, i) => console.log(`  ${i + 1}. ${r}`)); return;
  }
  if (sub === 'remove') {
    const n = Number(p._[1]); if (!n || !rules.rules[n - 1]) { console.error('用法：rules remove <序号>'); process.exit(2); }
    rules.rules.splice(n - 1, 1); writeJSON(RULES, rules); console.log('已移除');
    return;
  }
  console.error('用法：rules add|list|remove'); process.exit(2);
}

function cmdWindow(p) {
  const sub = p._[0] || 'list';
  if (sub === 'import') {
    // 只读导入 WorkBuddy 本地会话原文（~/.workbuddy/projects/**/*.jsonl）：复制 + 强制脱敏，不改原文件
    const baseDir = p.flags.dir || process.env.LONGSCROLL_PROJECTS_DIR || path.join(process.env.HOME || '', '.workbuddy', 'projects');
    if (!fs.existsSync(baseDir)) { console.log(`（未找到会话目录：${baseDir}\n  可先聊一次再导入，或用 --dir 指定；HOME 需指向 WorkBuddy 配置所在家目录）`); return; }
    const limit = Math.max(1, Number(p.flags.limit || 20));
    const st = readJSON(STATE, { window: 0, handoff: 0, imported: {} });
    if (!st.imported || typeof st.imported !== 'object') st.imported = {};
    const files = walkJSONL(baseDir).map((f) => ({ f, st: fs.statSync(f) })).sort((a, b) => a.st.mtimeMs - b.st.mtimeMs);
    const todo = files.filter(({ f, st: s }) => st.imported[f] !== Math.round(s.mtimeMs));
    if (!todo.length) { console.log(`（没有新的会话文件；此前已导入 ${Object.keys(st.imported).length} 个）`); return; }
    const MAX = 8 * 1024 * 1024;
    let n = 0;
    for (const { f, st: s } of todo.slice(-limit)) {
      let t;
      try { t = fs.readFileSync(f, 'utf8'); } catch { continue; }
      let note = '';
      if (t.length > MAX) { t = t.slice(-MAX); note = '（文件过大，只保留末尾 8MB）'; }
      st.window = (st.window || 0) + 1;
      const num = String(st.window).padStart(4, '0');
      const rel = path.relative(baseDir, f);
      const out = path.join(DIRS.windows, `${num}.md`);
      const head = `<!-- window ${num} imported ${new Date().toISOString()} raw-session -->\n` +
        `# 原始会话归档（只读导入并脱敏）\n` +
        `session: ${rel}\nmtime: ${s.mtime.toISOString()}${note ? '\nnote: ' + note : ''}\n\n`;
      fs.writeFileSync(out, head + redact(t) + '\n');
      st.imported[f] = Math.round(s.mtimeMs);
      writeJSON(STATE, st);
      n++;
    }
    console.log(`已导入 ${n} 个会话原文 → ${DIRS.windows}/<编号>.md（只读扫描；已强制脱敏；已导入记录写入 state.json）`);
    return;
  }
  if (sub === 'save') {
    let text = p.flags.text != null ? unesc(p.flags.text) : p._.slice(1).join(' ');
    if (p.flags.from) text = readText(p.flags.from);
    if (!text) text = readStdin();
    if (!text.trim()) { console.error('无内容：--from 文件 / --text / 管道'); process.exit(2); }
    const n = nextNumber('window');
    const body = redact(text).trim();
    const file = path.join(DIRS.windows, `${n}.md`);
    fs.writeFileSync(file, `<!-- window ${n} saved ${new Date().toISOString()} -->\n${body}\n`);
    console.log(`窗口 #${n} 已存档：${file}（${body.length} 字符）`);
    return;
  }
  if (sub === 'list') {
    const files = listFiles(DIRS.windows);
    if (!files.length) { console.log('（尚无窗口存档）'); return; }
    for (const f of files) {
      const t = readText(path.join(DIRS.windows, f)).replace(/^<!--.*-->\n?/, '');
      const first = (t.split('\n').find((l) => l.trim() && !l.trim().startsWith('<!--')) || '').trim().slice(0, 80);
      console.log(`  #${f.replace('.md', '')}  ${first}  （${t.length} 字符）`);
    }
    return;
  }
  if (sub === 'read') {
    const n = String(p._[1] || currentNumber('window')).padStart(4, '0');
    const f = path.join(DIRS.windows, `${n}.md`);
    if (!fs.existsSync(f)) { console.error(`窗口 #${n} 不存在`); process.exit(1); }
    let t = readText(f);
    if (p.flags.grep) {
      const kw = p.flags.grep.toLowerCase();
      t = t.split('\n').filter((l) => l.toLowerCase().includes(kw)).join('\n') || '（无匹配行）';
    }
    console.log(t.trim()); return;
  }
  if (sub === 'search') {
    const kw = p._.slice(1); if (!kw.length) { console.error('用法：window search <关键词...> [--limit N] [--window N] [--errors]'); process.exit(2); }
    const limit = Number(p.flags.limit || 5);
    const only = p.flags.window ? String(p.flags.window).padStart(4, '0') : null;
    const docs = listFiles(DIRS.windows)
      .filter((f) => !only || f.startsWith(only))
      .map((f) => ({ n: f.replace('.md', ''), text: readText(path.join(DIRS.windows, f)) }))
      .filter((d) => !p.flags.errors || /错误|失败|error|exception|traceback/i.test(d.text));
    const hits = bm25(kw.join(' '), docs).filter((h) => h.score > 0).slice(0, limit);
    if (!hits.length) { console.log('（无匹配窗口）'); return; }
    console.log(`共 ${docs.length} 个窗口，命中 ${hits.length} 个（BM25）：`);
    for (const h of hits) {
      const first = h.text.split('\n').find((l) => l.trim() && !l.trim().startsWith('<!--')) || '';
      console.log(`  #${h.n}  score=${h.score.toFixed(2)}  ${first.slice(0, 60)}`);
    }
    return;
  }
  console.error('用法：window save|list|read|search'); process.exit(2);
}

function readiness(ledger, notesText, rules) {
  const has = (re) => re.test(ledger);
  const noteFresh = notesText.trim().length > 0;
  const items = {
    notes: noteFresh ? 2 : 0,
    goal: has(/goal/i) ? 1 : 0,
    attempts: has(/attempt|dead ?end|失败|尝试/i) ? 1 : 0,
    state: has(/state/i) ? 1 : 0,
    next: has(/next ?step|下一步/i) ? 1 : 0,
    constraints: rules.length ? 1 : 0,
  };
  const score = Object.values(items).reduce((a, b) => a + b, 0);
  const level = (noteFresh && score >= 5) ? 'READY' : (score >= 3 ? 'PARTIAL' : 'WEAK');
  const parts = [`notes=${noteFresh ? 'fresh' : 'absent'}`, `goal=${items.goal}`, `attempts=${items.attempts}`, `state=${items.state}`, `next=${items.next}`, `constraints=${rules.length}`];
  return { level, score, max: 7, line: `${level} ${score}/7 — ${parts.join('; ')}` };
}

function cmdHandoff(p) {
  const sub = p._[0] || 'list';
  if (sub === 'write') {
    let ledger = p.flags.from ? readText(p.flags.from) : (p.flags.text != null ? unesc(p.flags.text) : p._.slice(1).join(' '));
    if (!ledger) ledger = readStdin();
    if (!ledger.trim()) { console.error('用法：handoff write --from 文件（或 --text / 管道）'); process.exit(2); }
    ledger = redact(ledger).trim();
    const notesText = readText(NOTES);
    const rules = readJSON(RULES, { rules: [] }).rules;
    const hn = nextNumber('handoff');
    const r = readiness(ledger, notesText, rules);
    const lastWin = currentNumber('window');
    const head = [
      `# 长卷 LongScroll · 交接锚点（Handoff #${hn}，窗口 #${lastWin} → 新窗口）`,
      `Handoff readiness: ${r.line}`,
      rules.length ? 'Pinned rules:\n' + rules.map((x, i) => `${i + 1}. ${x}`).join('\n') : 'Pinned rules: （无）',
      '',
      ledger,
      '',
      `上下文指针：工作笔记 ${NOTES}；旧窗口存档 ${DIRS.windows}；回查用 node longscroll.mjs window search <关键词>`
    ].join('\n');
    const file = path.join(DIRS.handoffs, `${hn}.md`);
    fs.writeFileSync(file, head + '\n');
    console.log(head);
    console.log(`\n（已保存：${file}）`);
    return;
  }
  if (sub === 'list') {
    const files = listFiles(DIRS.handoffs);
    if (!files.length) { console.log('（尚无交接锚点）'); return; }
    files.forEach((f) => console.log(`  #${f.replace('.md', '')}  ${readText(path.join(DIRS.handoffs, f)).split('\n')[0]}`));
    return;
  }
  if (sub === 'read') {
    const n = String(p._[1] || currentNumber('handoff')).padStart(4, '0');
    const f = path.join(DIRS.handoffs, `${n}.md`);
    if (!fs.existsSync(f)) { console.error(`交接 #${n} 不存在`); process.exit(1); }
    console.log(readText(f).trim()); return;
  }
  console.error('用法：handoff write|list|read'); process.exit(2);
}

function cmdReport(p) {
  const days = Math.max(1, Number(p.flags.days || 7) || 7);
  const cutoff = Date.now() - days * 86400 * 1000;
  const rules = readJSON(RULES, { rules: [] }).rules;
  const notes = readText(NOTES).trim();
  const st = readJSON(STATE, { window: 0, handoff: 0, imported: {} });
  const fmtDate = (ms) => new Date(ms).toISOString().slice(0, 16).replace('T', ' ');
  const excerpt = (file) => {
    const txt = readText(file);
    const line = txt.split('\n').map((l) => l.trim()).find((l) => l && !l.startsWith('<!--') && !l.startsWith('#'));
    return redact((line || '').slice(0, 120));
  };
  const collect = (dir, re) => {
    const all = fs.readdirSync(dir).filter((f) => re.test(f)).sort();
    const recent = [];
    for (const f of all) {
      const full = path.join(dir, f);
      let stt; try { stt = fs.statSync(full); } catch { continue; }
      if (stt.mtimeMs >= cutoff) recent.push({ f, full, ms: stt.mtimeMs });
    }
    recent.sort((a, b) => b.ms - a.ms);
    return { all, recent };
  };
  const w = collect(DIRS.windows, /^\d{4}\.md$/);
  const h = collect(DIRS.handoffs, /^\d{4}\.md$/);
  const imported = Object.values(st.imported || {});
  const importedRecent = imported.filter((ms) => Number(ms) >= cutoff).length;
  const lines = [];
  lines.push(`# 长卷周报 · 近 ${days} 天`, '');
  lines.push(`生成时间：${fmtDate(Date.now())}（${new Date().toISOString()}）  `);
  lines.push(`数据目录：${ROOT}  `);
  lines.push(`统计口径：文件修改时间落在近 ${days} 天内；内容已做基础脱敏（手机号/邮箱/证件号/密钥）。`, '');
  lines.push('## 概览', '');
  lines.push(`- 窗口归档：新增 ${w.recent.length} / 总计 ${w.all.length}（最新 #${currentNumber('window')}）`);
  lines.push(`- 交接锚点：新增 ${h.recent.length} / 总计 ${h.all.length}（最新 #${currentNumber('handoff')}）`);
  lines.push(`- 原始会话导入：新增 ${importedRecent} / 累计 ${imported.length} 个文件`);
  lines.push(`- 固定规则：${rules.length} 条；工作笔记：${notes ? notes.length + ' 字符' : '空'}`);
  lines.push('', '## 固定规则', '');
  if (rules.length) rules.forEach((r, i) => lines.push(`${i + 1}. ${r}`)); else lines.push('（无）');
  lines.push('', '## 工作笔记（当前）', '', notes ? redact(notes) : '（空）', '');
  lines.push(`## 近 ${days} 天窗口`, '');
  if (w.recent.length) w.recent.forEach(({ f, full, ms }) => lines.push(`- #${f.replace('.md', '')} · ${fmtDate(ms)} · ${excerpt(full) || '（无摘要行）'}`));
  else lines.push('（无新增窗口）');
  lines.push('', `## 近 ${days} 天交接锚点`, '');
  if (h.recent.length) h.recent.forEach(({ f, full, ms }) => lines.push(`- #${f.replace('.md', '')} · ${fmtDate(ms)} · ${excerpt(full) || '（无摘要行）'}`));
  else lines.push('（无新增交接）');
  const body = lines.join('\n') + '\n';
  if (p.flags.out) {
    const out = path.resolve(String(p.flags.out));
    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.writeFileSync(out, body);
    console.log(`已生成长卷周报：${out}（近 ${days} 天：窗口 ${w.recent.length}、交接 ${h.recent.length}）`);
  } else {
    process.stdout.write(body);
  }
}

function cmdStatus() {
  const rules = readJSON(RULES, { rules: [] }).rules;
  const notes = readText(NOTES);
  console.log(`长卷数据目录：${ROOT}`);
  console.log(`窗口存档：${listFiles(DIRS.windows).length} 个（最新 #${currentNumber('window')}）`);
  console.log(`交接锚点：${listFiles(DIRS.handoffs).length} 个（最新 #${currentNumber('handoff')}）`);
  console.log(`工作笔记：${notes.trim() ? `${notes.trim().length} 字符` : '无'}`);
  console.log(`固定规则：${rules.length} 条`);
  const imported = readJSON(STATE, { imported: {} }).imported || {};
  console.log(`已导入原始会话：${Object.keys(imported).length} 个`);
}

const HELP = `长卷 LongScroll · WorkBuddy 轻量版

用法：node longscroll.mjs <命令> [参数]

  notes read|write|append|search          工作笔记（默认 notes.md）
  rules add|list|remove                   固定规则（最多 8 条，每条 ≤240 字）
  window save|list|read|search|import      窗口归档与 BM25 回查
    window save --from <文件> | --text "..."
    window search <关键词...> [--limit 5] [--window N] [--errors]
    window read N [--grep 关键词]
    window import [--dir 会话目录] [--limit 20]  只读导入 ~/.workbuddy/projects/**/*.jsonl（脱敏）
  handoff write|list|read                 生成/查看四段式交接锚点
    handoff write --from <文件> | --text "..."
  status                                  数据目录与计数
  report [--days 7] [--out <md文件>]       生成长卷周报（Markdown；默认打印到终端；内容基础脱敏）
  redact "文本"                            只看脱敏结果
  help                                    本帮助

数据目录：$LONGSCROLL_DIR，或 /opt/wb/workspace/.longscroll，或 ./.longscroll
`;

const argv = process.argv.slice(2);
if (!argv.length || argv[0] === 'help' || argv[0] === '--help' || argv[0] === '-h') { console.log(HELP); process.exit(0); }
const p = parse(argv);
const CMD = p._.shift();
switch (CMD) {
  case 'notes': cmdNotes(p); break;
  case 'rules': cmdRules(p); break;
  case 'window': cmdWindow(p); break;
  case 'handoff': cmdHandoff(p); break;
  case 'report': cmdReport(p); break;
  case 'status': cmdStatus(); break;
  case 'redact': console.log(redact(p.flags.text ?? (p._.slice(1).join(' ') || readStdin()))); break;
  default: console.error(`未知命令：${p._[0]}\n`); console.log(HELP); process.exit(2);
}
