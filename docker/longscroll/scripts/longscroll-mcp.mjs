#!/usr/bin/env node
/**
 * 长卷 LongScroll · MCP stdio 连接器（零依赖）
 *
 * 把 longscroll.mjs 的子命令暴露为 MCP 工具，供 WorkBuddy「连接器」调用。
 * 用法：~/.workbuddy/mcp.json 里配置 mcpServers.longscroll = {type:"stdio", command:"node", args:[本文件]}
 * 协议：MCP stdio（每行一条 JSON-RPC 消息；stdout 只输出协议，诊断写 stderr）。
 */
import { spawnSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const CLI = path.join(path.dirname(fileURLToPath(import.meta.url)), 'longscroll.mjs');
const SERVER_INFO = { name: 'longscroll', version: '1.1.0' };
const PROTOCOL_FALLBACK = '2024-11-05';

function run(args, input) {
  const r = spawnSync(process.execPath, [CLI, ...args], {
    input: input ?? undefined,
    encoding: 'utf8',
    env: process.env,
    timeout: 30000,
  });
  const out = `${r.stdout || ''}${r.stderr ? `\n${r.stderr}` : ''}`.trim();
  return { ok: !r.error && r.status === 0, text: out || (r.error ? String(r.error.message || r.error) : `(exit ${r.status})`) };
}

const str = (desc) => ({ type: 'string', description: desc });
const num = (desc) => ({ type: 'number', description: desc });

const TOOLS = [
  { name: 'longscroll_status', description: '长卷数据目录与计数（窗口、交接、笔记、规则、已导入会话）', inputSchema: { type: 'object', properties: {} }, run: () => run(['status']) },
  { name: 'longscroll_notes_read', description: '读取当前工作笔记 notes.md 全文', inputSchema: { type: 'object', properties: {} }, run: () => run(['notes', 'read']) },
  { name: 'longscroll_notes_write', description: '整篇替换工作笔记（建议按四段账本：Goal & constraints / Attempts & dead ends / State & files / Next step & open questions；自动脱敏）', inputSchema: { type: 'object', properties: { text: str('笔记全文（Markdown）') }, required: ['text'] }, run: (a) => run(['notes', 'write'], String(a.text ?? '')) },
  { name: 'longscroll_notes_append', description: '追加一段到工作笔记末尾（自动脱敏）', inputSchema: { type: 'object', properties: { text: str('要追加的文本') }, required: ['text'] }, run: (a) => run(['notes', 'append'], String(a.text ?? '')) },
  { name: 'longscroll_notes_search', description: '在工作笔记里按关键词找行', inputSchema: { type: 'object', properties: { keyword: str('关键词') }, required: ['keyword'] }, run: (a) => run(['notes', 'search', String(a.keyword ?? '')]) },
  { name: 'longscroll_rules_list', description: '列出固定规则（每次交接都会带上）', inputSchema: { type: 'object', properties: {} }, run: () => run(['rules', 'list']) },
  { name: 'longscroll_rules_add', description: '新增一条固定规则（最多 8 条，每条 ≤240 字，自动脱敏）', inputSchema: { type: 'object', properties: { text: str('规则内容') }, required: ['text'] }, run: (a) => run(['rules', 'add', String(a.text ?? '')]) },
  { name: 'longscroll_rules_remove', description: '按序号删除一条固定规则（1 起）', inputSchema: { type: 'object', properties: { index: num('规则序号（1 起）') }, required: ['index'] }, run: (a) => run(['rules', 'remove', String(a.index ?? '')]) },
  { name: 'longscroll_window_save', description: '把当前窗口要点存为一张窗口卡（windows/NNNN.md，纳入 BM25 回查；自动脱敏）', inputSchema: { type: 'object', properties: { text: str('窗口卡 Markdown（最新请求/文件/命令/错误/下一步等）') }, required: ['text'] }, run: (a) => run(['window', 'save'], String(a.text ?? '')) },
  { name: 'longscroll_window_list', description: '列出窗口存档（编号、首行、长度）', inputSchema: { type: 'object', properties: {} }, run: () => run(['window', 'list']) },
  { name: 'longscroll_window_read', description: '读取某个窗口存档；可选 grep 过滤关键词', inputSchema: { type: 'object', properties: { n: num('窗口号（如 2；省略=最新）'), grep: str('只显示包含该关键词的行（可选）') } }, run: (a) => { const args = ['window', 'read']; if (a.n != null) args.push(String(a.n)); if (a.grep) args.push('--grep', String(a.grep)); return run(args); } },
  { name: 'longscroll_window_search', description: '按 BM25 在窗口存档里回查；支持只看含错误/失败、限定窗口、限制条数', inputSchema: { type: 'object', properties: { query: str('关键词（空格分词，多个词按 AND 打分）'), limit: num('最多返回几条（默认 5）'), window: num('只查某个窗口号（可选）'), errors: { type: 'boolean', description: '只看含错误/失败/异常的窗口（可选）' } }, required: ['query'] }, run: (a) => { const args = ['window', 'search', ...String(a.query ?? '').split(/\s+/).filter(Boolean)]; if (a.limit) args.push('--limit', String(a.limit)); if (a.window) args.push('--window', String(a.window)); if (a.errors) args.push('--errors'); return run(args); } },
  { name: 'longscroll_window_import', description: '只读导入 WorkBuddy 本地原始会话（~/.workbuddy/projects/**/*.jsonl，脱敏后写入 windows/NNNN.md 供回查；不改原文件）', inputSchema: { type: 'object', properties: { dir: str('会话目录（可选；默认 ~/.workbuddy/projects 或 LONGSCROLL_PROJECTS_DIR）'), limit: num('本次最多导入几个（默认 20）') } }, run: (a) => { const args = ['window', 'import']; if (a.dir) args.push('--dir', String(a.dir)); if (a.limit) args.push('--limit', String(a.limit)); return run(args); } },
  { name: 'longscroll_handoff_write', description: '写入一份交接锚点（四段账本），输出含 Handoff readiness 评分与固定规则；把输出原样作为新会话第一条消息', inputSchema: { type: 'object', properties: { ledger: str('四段账本 Markdown（Goal & constraints / Attempts & dead ends / State & files / Next step & open questions）') }, required: ['ledger'] }, run: (a) => run(['handoff', 'write'], String(a.ledger ?? '')) },
  { name: 'longscroll_handoff_list', description: '列出交接锚点', inputSchema: { type: 'object', properties: {} }, run: () => run(['handoff', 'list']) },
  { name: 'longscroll_handoff_read', description: '读取最近（或指定）交接锚点', inputSchema: { type: 'object', properties: { n: num('交接号（省略=最新）') } }, run: (a) => { const args = ['handoff', 'read']; if (a.n != null) args.push(String(a.n)); return run(args); } },
  { name: 'longscroll_redact', description: '对一段文本做强制脱敏（手机号/邮箱/证件号/常见密钥串），不落盘', inputSchema: { type: 'object', properties: { text: str('待脱敏文本') }, required: ['text'] }, run: (a) => run(['redact'], String(a.text ?? '')) },
];

const byName = new Map(TOOLS.map((t) => [t.name, t]));
const toolsForList = TOOLS.map(({ name, description, inputSchema }) => ({ name, description, inputSchema }));

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

function handle(msg) {
  if (!msg || typeof msg !== 'object') return;
  const { id, method, params } = msg;
  const isNotification = !Object.prototype.hasOwnProperty.call(msg, 'id');
  if (method === 'initialize') {
    return send({ jsonrpc: '2.0', id, result: { protocolVersion: params?.protocolVersion || PROTOCOL_FALLBACK, capabilities: { tools: {} }, serverInfo: SERVER_INFO } });
  }
  if (method === 'notifications/initialized' || method === 'initialized') return;
  if (method === 'ping') { if (!isNotification) send({ jsonrpc: '2.0', id, result: {} }); return; }
  if (method === 'tools/list') {
    return send({ jsonrpc: '2.0', id, result: { tools: toolsForList } });
  }
  if (method === 'tools/call') {
    const name = params?.name;
    const args = params?.arguments && typeof params.arguments === 'object' ? params.arguments : {};
    const tool = byName.get(name);
    if (!tool) return send({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: `未知工具：${name}` }], isError: true } });
    try {
      const r = tool.run(args);
      return send({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: r.text }], isError: !r.ok } });
    } catch (e) {
      return send({ jsonrpc: '2.0', id, result: { content: [{ type: 'text', text: `执行失败：${e.message}` }], isError: true } });
    }
  }
  if (!isNotification) send({ jsonrpc: '2.0', id, error: { code: -32601, message: `Method not found: ${method}` } });
}

let buf = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk) => {
  buf += chunk;
  let i;
  while ((i = buf.indexOf('\n')) !== -1) {
    const line = buf.slice(0, i).trim();
    buf = buf.slice(i + 1);
    if (!line) continue;
    let msg;
    try { msg = JSON.parse(line); } catch { process.stderr.write(`[longscroll-mcp] 非法 JSON：${line.slice(0, 120)}\n`); continue; }
    try { handle(msg); } catch (e) { process.stderr.write(`[longscroll-mcp] 处理失败：${e.stack || e}\n`); }
  }
});
process.stdin.on('end', () => { try { handle(buf.trim() ? JSON.parse(buf) : null); } catch {} });
process.stderr.write('[longscroll-mcp] 已启动（stdio）\n');
