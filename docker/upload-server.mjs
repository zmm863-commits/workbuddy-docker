#!/usr/bin/env node
/**
 * WorkBuddy 容器 · 收件箱 / 工作空间 / 状态服务（零依赖）
 * ------------------------------------------------------------
 * 为什么需要它：VNC 协议（noVNC / x11vnc / KasmVNC 单机版）都没有文件通道。
 * 它提供浏览器页面与 JSON API：
 *   - 收件箱：拖拽上传（流式落盘）、下载、删除、清空、总量配额、过期清理
 *   - 工作空间：在 /opt/wb/workspace 内浏览目录、上传、下载、删除文件（不暴露 dotfiles / 不越界）
 *   - 状态页：/status 返回客户端版本与官方最新版、进程/内存/磁盘/上传队列/长卷数据
 *   - 可选剪贴板桥（CLIPBOARD_BRIDGE=on，需要镜像内 xclip；DISPLAY 默认 :1）
 *   - 可选事件通知（NOTIFY_WEBHOOK_URL / NOTIFY_APPRISE_URL，经 notify.mjs）
 *
 * 用法：INBOX=/opt/wb/inbox WORKSPACE=/opt/wb/workspace UPLOAD_PORT=6082 UPLOAD_AUTH=off node upload-server.mjs
 * 访问控制：UPLOAD_AUTH=on 时除 / 与 /healthz 外全部要求 token（?token= 或 X-WB-Token）；
 *           UPLOAD_AUTH=off（默认）时不要求 token，页面/按钮都不带 token，仅适合可信内网；
 *           写操作始终要求 X-WB-Upload: 1 + 同源（Origin/Sec-Fetch-Site）。
 * 上传：流式 multipart，不把整个请求体放进内存；失败/超限清理临时文件。
 */

import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { notify } from './notify.mjs';

const PORT = Number(process.env.UPLOAD_PORT || process.env.PORT || 6082);
const HOST = process.env.UPLOAD_HOST || '0.0.0.0';
const INBOX = process.env.INBOX || '/opt/wb/inbox';
const WORKSPACE = process.env.WORKSPACE || '/opt/wb/workspace';
const MAX_BYTES = Number(process.env.MAX_UPLOAD_MB || 512) * 1024 * 1024;
const INBOX_MAX_MB = Number(process.env.INBOX_MAX_MB || 0);
const INBOX_QUOTA_BYTES = INBOX_MAX_MB > 0 ? INBOX_MAX_MB * 1024 * 1024 : 0;
const INBOX_KEEP_DAYS = Number(process.env.INBOX_KEEP_DAYS || 0);
const INBOX_KEEP_MS = INBOX_KEEP_DAYS > 0 ? INBOX_KEEP_DAYS * 24 * 3600 * 1000 : 0;
const DESKTOP_PUBLIC_PORT = String(process.env.DESKTOP_PUBLIC_PORT || '23880');
const DESKTOP_PUBLIC_URL = process.env.DESKTOP_PUBLIC_URL || '';
const UPLOAD_TOKEN = process.env.UPLOAD_TOKEN || '';
const UPLOAD_AUTH_REQUIRED = !/^(off|0|false|no|none)$/i.test(String(process.env.UPLOAD_AUTH ?? 'off').trim() || 'off');
const UPLOAD_TIMEOUT_MS = Number(process.env.UPLOAD_TIMEOUT_MS || 30 * 60 * 1000);
const UPLOAD_MAX_CONCURRENT = Math.max(1, Number(process.env.UPLOAD_MAX_CONCURRENT || 3));
const CLIPBOARD_BRIDGE = /^(1|on|true|yes)$/i.test(process.env.CLIPBOARD_BRIDGE || '');
const CLIP_DISPLAY = process.env.CLIPBOARD_DISPLAY || ':1';
const VERSION_FILE = process.env.VERSION_FILE || '/opt/wb/meta/client.env';
const APP_HOME = process.env.APP_HOME || '/opt/wb';
const AUTO_SIGNIN_ENABLED = /^(1|on|true|yes)$/i.test(process.env.AUTO_SIGNIN || '');
const AUTO_SIGNIN_LOG = process.env.AUTO_SIGNIN_LOG || path.join(APP_HOME, 'logs', 'auto-signin.log');
const AUTO_SIGNIN_LAST = path.join(process.env.AUTO_SIGNIN_STATE_DIR || path.join(APP_HOME, 'state', 'auto-signin'), 'last.json');
const UPDATE_API = process.env.UPDATE_API || 'https://copilot.tencent.com/v2/update';
const FIELD_MAX = 64 * 1024;
const JSON_BODY_MAX = 1024 * 1024;
if (UPLOAD_AUTH_REQUIRED && !UPLOAD_TOKEN) { console.error('UPLOAD_AUTH=on 但缺少 UPLOAD_TOKEN 环境变量（entrypoint 会自动传入）；拒绝启动'); process.exit(1); }
if (!UPLOAD_AUTH_REQUIRED) console.warn('[upload] 警告：UPLOAD_AUTH=off，上传页/文件/状态 API 不要求 token；仅限可信内网');

fs.mkdirSync(INBOX, { recursive: true });
fs.mkdirSync(WORKSPACE, { recursive: true });
const WS_REAL = await fsp.realpath(WORKSPACE).catch(() => WORKSPACE);

const log = (...a) => console.log(new Date().toISOString(), ...a);

const json = (res, status, obj) => {
  const b = Buffer.from(JSON.stringify(obj));
  if (res.headersSent || res.writableEnded) return;
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': b.length, 'Cache-Control': 'no-store' });
  res.end(b);
};

function humanSize(n) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0; let v = Number(n) || 0;
  while (v >= 1024 && i < u.length - 1) { v /= 1024; i++; }
  return `${v.toFixed(v < 10 && i > 0 ? 1 : 0)}${u[i]}`;
}

function sanitizeName(filename) {
  const base = path.basename(String(filename || 'file').replace(/\\/g, '/'));
  const cleaned = base.replace(/[\\/:*?"<>|\x00-\x1f]/g, '_').trim().replace(/^\.+/, '').slice(0, 120);
  return cleaned || 'file';
}

function tokenOk(v) {
  if (!v || !UPLOAD_TOKEN) return false;
  const a = Buffer.from(String(v)), b = Buffer.from(UPLOAD_TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
function authed(req, url) {
  if (!UPLOAD_AUTH_REQUIRED) return true;
  return tokenOk(req.headers['x-wb-token']) || tokenOk(url.searchParams.get('token'));
}
function sameOrigin(req) {
  const origin = req.headers.origin;
  if (origin) {
    try { if (new URL(origin).host !== (req.headers.host || '')) return false; } catch { return false; }
  }
  const sfs = req.headers['sec-fetch-site'];
  if (sfs && sfs !== 'same-origin' && sfs !== 'none') return false;
  return true;
}
function writeGuard(req, res) {
  if (req.headers['x-wb-upload'] !== '1') { json(res, 403, { ok: false, error: '缺少 X-WB-Upload 请求头（请从页面操作）' }); return false; }
  if (!sameOrigin(req)) { json(res, 403, { ok: false, error: '跨站请求被拒绝（Origin/Sec-Fetch-Site 不同源）' }); return false; }
  return true;
}

/** 把用户给的相对路径规范到 root 内；越界返回 null */
function safeJoin(root, relRaw) {
  const raw = String(relRaw || '').replace(/\\/g, '/').replace(/\0/g, '');
  const rel = path.posix.normalize('/' + raw).replace(/^\/+/, '');
  if (rel === '.' || rel === '') return { rel: '', abs: root };
  const abs = path.resolve(root, rel);
  const r = path.resolve(root);
  if (abs !== r && !abs.startsWith(r + path.sep)) return null;
  return { rel, abs };
}
async function realInside(root, abs) {
  try {
    const rr = await fsp.realpath(root), ra = await fsp.realpath(abs);
    return ra === rr || ra.startsWith(rr + path.sep);
  } catch { return false; }
}
function inboxPath(name) {
  const n = String(name || '');
  if (!n || n.includes('/') || n.includes('\\') || n.includes('\0') || n.startsWith('.')) return null;
  const base = path.basename(n);
  if (base !== n) return null;
  return path.join(INBOX, base);
}

/** 确保工作空间内目录存在（防符号链接逃逸：检查最近已存在祖先 + 建好后再验） */
async function ensureWsDir(rel) {
  const sp = safeJoin(WS_REAL, rel);
  if (!sp) return null;
  let cur = path.dirname(sp.abs);
  while (cur && cur !== path.dirname(cur) && !fs.existsSync(cur)) cur = path.dirname(cur);
  if (cur && !(await realInside(WS_REAL, cur))) return null;
  try { await fsp.mkdir(sp.abs, { recursive: true }); } catch { return null; }
  if (!(await realInside(WS_REAL, sp.abs))) return null;
  const st = await fsp.stat(sp.abs).catch(() => null);
  if (!st || !st.isDirectory()) return null;
  return sp;
}

async function readJsonBody(req, limit = JSON_BODY_MAX) {
  const chunks = []; let size = 0;
  for await (const c of req) {
    size += c.length;
    if (size > limit) throw Object.assign(new Error('请求体过大'), { status: 413 });
    chunks.push(c);
  }
  if (!size) return {};
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { throw Object.assign(new Error('JSON 格式错误'), { status: 400 }); }
}

async function inboxUsage() {
  let total = 0;
  for (const n of await fsp.readdir(INBOX).catch(() => [])) {
    if (n.startsWith('.')) continue;
    const st = await fsp.stat(path.join(INBOX, n)).catch(() => null);
    if (st && st.isFile()) total += st.size;
  }
  return total;
}

async function cleanupInbox() {
  // 1) 遗留半成品（>1 天）
  for (const f of await fsp.readdir(INBOX).catch(() => [])) {
    const p = path.join(INBOX, f);
    const st = await fsp.stat(p).catch(() => null);
    if (!st || !st.isFile()) continue;
    if (f.startsWith('.upload-') && f.endsWith('.part') && Date.now() - st.mtimeMs > 24 * 3600 * 1000) await fsp.unlink(p).catch(() => {});
    else if (INBOX_KEEP_MS > 0 && !f.startsWith('.') && Date.now() - st.mtimeMs > INBOX_KEEP_MS) {
      await fsp.unlink(p).catch(() => {});
      log(`过期清理：${f}`);
    }
  }
}
await cleanupInbox();
if (INBOX_KEEP_MS > 0) setInterval(() => { cleanupInbox().catch(() => {}); }, 3600 * 1000).unref();

async function listInbox() {
  const out = [];
  for (const n of await fsp.readdir(INBOX).catch(() => [])) {
    if (n.startsWith('.')) continue;
    const st = await fsp.stat(path.join(INBOX, n)).catch(() => null);
    if (!st || !st.isFile()) continue;
    out.push({ name: n, size: st.size, size_h: humanSize(st.size), mtime: new Date(st.mtimeMs).toISOString().slice(0, 16).replace('T', ' ') });
  }
  out.sort((a, b) => (a.mtime < b.mtime ? 1 : -1));
  return out;
}

/** 流式接收 multipart/form-data 到 destDir；不把整个请求体放进内存 */
async function receiveUpload(req, res, ct, destDir, opts = {}) {
  const m = /boundary=(?:"([^"]+)"|([^;]+))/i.exec(ct || '');
  const boundary = (m?.[1] || m?.[2] || '').trim();
  if (!boundary) return json(res, 400, { ok: false, error: 'multipart 缺少 boundary' });

  const first = Buffer.from('--' + boundary);
  const delim = Buffer.from('\r\n--' + boundary);
  let buf = Buffer.alloc(0);
  let state = 'preamble';
  let cur = null;
  let err = null;
  let total = 0;
  const temps = [];
  const files = [];
  const quotaBytes = Number(opts.quotaBytes || 0);

  const fail = (status, message) => { if (!err) err = { status, message }; };

  async function writeBody(chunk) {
    if (!chunk.length || err) return;
    total += chunk.length; cur.size += chunk.length;
    if (total > MAX_BYTES) { fail(413, `文件过大（上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB，可用 MAX_UPLOAD_MB 调整）`); return; }
    if (quotaBytes > 0 && total > quotaBytes) { fail(413, `收件箱容量配额不足（剩余 ${humanSize(Math.max(0, quotaBytes))}；INBOX_MAX_MB=${INBOX_MAX_MB}）`); return; }
    if (cur.isFile) {
      if (!cur.ws.write(chunk)) {
        await new Promise((resolve) => {
          const done = () => { cur.ws.off('drain', done); cur.ws.off('error', done); cur.ws.off('close', done); resolve(); };
          cur.ws.once('drain', done); cur.ws.once('error', done); cur.ws.once('close', done);
        });
      }
    } else {
      if (cur.size > FIELD_MAX) { fail(400, '表单字段过大'); return; }
      cur.chunks.push(Buffer.from(chunk));
    }
  }

  async function finishCur() {
    const c = cur; cur = null;
    if (!c) return;
    if (c.isFile) {
      if (!c.wsErr && !c.ws.destroyed) {
        await new Promise((resolve) => { c.ws.once('error', () => resolve()); c.ws.end(() => resolve()); });
      }
      if (!err && !c.wsErr) files.push({ filename: c.filename, tmp: c.tmp, size: c.size });
    } else if (!err) {
      c.chunks = [];
    }
  }

  async function processBuffer() {
    for (;;) {
      if (err || state === 'done') { buf = Buffer.alloc(0); return; }
      if (state === 'preamble') {
        const i = buf.indexOf(first);
        if (i === -1) { buf = buf.slice(Math.max(0, buf.length - first.length + 1)); return; }
        buf = buf.slice(i + first.length);
        state = 'afterBoundary';
        continue;
      }
      if (state === 'afterBoundary') {
        if (buf.length < 2) return;
        if (buf[0] === 0x2d && buf[1] === 0x2d) { state = 'done'; return; }
        if (buf[0] === 0x0d && buf[1] === 0x0a) { buf = buf.slice(2); state = 'headers'; continue; }
        fail(400, 'multipart 边界格式错误'); state = 'done'; return;
      }
      if (state === 'headers') {
        const i = buf.indexOf('\r\n\r\n');
        if (i === -1) { if (buf.length > 64 * 1024) { fail(400, 'multipart 头部过大'); state = 'done'; } return; }
        const headText = buf.subarray(0, i).toString('utf8');
        buf = buf.slice(i + 4);
        const cd = /content-disposition:\s*form-data;?([^\r\n]*)/i.exec(headText)?.[1] || '';
        const name = /name="([^"]*)"/i.exec(cd)?.[1] || '';
        const filename = /filename="([^"]*)"/i.exec(cd)?.[1];
        if (filename !== undefined) {
          const tmp = path.join(destDir, `.upload-${crypto.randomBytes(8).toString('hex')}.part`);
          const ws = fs.createWriteStream(tmp, { flags: 'wx' });
          const c = { isFile: true, filename, name, ws, tmp, size: 0, wsErr: null };
          ws.on('error', (e) => { c.wsErr = e; fail(500, '写入失败：' + e.message); });
          temps.push(tmp);
          cur = c;
        } else {
          cur = { isFile: false, name, size: 0, chunks: [] };
        }
        state = 'body';
        continue;
      }
      if (state === 'body') {
        if (!cur) { state = 'afterBoundary'; continue; }
        const i = buf.indexOf(delim);
        if (i === -1) {
          const safe = buf.length - delim.length + 1;
          if (safe > 0) { await writeBody(buf.subarray(0, safe)); buf = buf.slice(safe); }
          return;
        }
        if (i > 0) await writeBody(buf.subarray(0, i));
        buf = buf.slice(i + delim.length);
        await finishCur();
        state = 'afterBoundary';
        continue;
      }
    }
  }

  try {
    for await (const chunk of req) {
      if (err || state === 'done') continue;
      buf = buf.length ? Buffer.concat([buf, chunk]) : chunk;
      await processBuffer();
    }
    if (!err && state !== 'done') fail(400, 'multipart 未正常结束');
  } catch (e) {
    fail(500, '上传中断：' + e.message);
  }
  if (cur) { try { cur.ws?.end(); } catch {} cur = null; }

  const cleanup = async () => { for (const t of temps) await fsp.unlink(t).catch(() => {}); };

  if (!err && files.length === 0) err = { status: 400, message: '没有收到文件' };
  if (err) { await cleanup(); log('上传失败：', err.message); return json(res, err.status, { ok: false, error: err.message }); }

  const saved = [];
  try {
    for (const f of files) {
      const base = sanitizeName(f.filename);
      const ext = path.extname(base);
      const stem = base.slice(0, base.length - ext.length) || 'file';
      let name = base;
      for (let i = 1; fs.existsSync(path.join(destDir, name)); i++) name = `${stem}-${i + 1}${ext}`;
      await fsp.rename(f.tmp, path.join(destDir, name));
      saved.push({ name, size: f.size });
      log(`收到文件 ${name} (${humanSize(f.size)}) → ${destDir}`);
    }
  } catch (e) {
    await cleanup();
    return json(res, 500, { ok: false, error: '保存失败：' + e.message });
  }
  json(res, 200, { ok: true, files: saved, dir: destDir });
  if (opts.notifyEvent) {
    void notify(opts.notifyEvent, opts.notifyTitle || '收到文件', saved.map((f) => `${f.name}（${humanSize(f.size)}）`).join('、')).catch(() => {});
  }
}

const PAGE = `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>WorkBuddy 文件与状态</title>
<style>
  :root{color-scheme:light dark}
  *{box-sizing:border-box}
  body{margin:0;font:15px/1.6 system-ui,-apple-system,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;
       background:#0f1115;color:#e8eaed;display:flex;flex-direction:column;min-height:100vh}
  header{padding:20px 24px 0}
  h1{margin:0;font-size:19px;font-weight:650}
  p.sub{margin:6px 0 0;color:#9aa0a6;font-size:13px}
  code{background:#1b1f26;padding:2px 6px;border-radius:5px;font-size:12px}
  nav.tabs{display:flex;gap:8px;flex-wrap:wrap;align-items:center;margin-top:14px;padding-bottom:12px;border-bottom:1px solid #232830}
  nav.tabs button{background:#15181d;color:#e8eaed;border:1px solid #232830;border-radius:8px;padding:6px 12px;cursor:pointer;font-size:13px}
  nav.tabs button.active{border-color:#8ab4f8;color:#8ab4f8}
  nav.tabs a{color:#8ab4f8;text-decoration:none;font-size:13px;margin-left:auto}
  main{flex:1;padding:16px 24px 28px;display:flex;flex-direction:column;gap:12px}
  section.tab{display:none;flex-direction:column;gap:12px}
  section.tab.active{display:flex}
  .drop{border:2px dashed #3c4043;border-radius:14px;padding:30px 20px;text-align:center;transition:.15s;background:#15181d;cursor:pointer}
  .drop.hot{border-color:#8ab4f8;background:#1b2430}
  .drop b{font-size:15px;display:block;margin-bottom:4px}
  .drop span{color:#9aa0a6;font-size:13px}
  .prog{height:8px;background:#15181d;border:1px solid #232830;border-radius:99px;overflow:hidden}
  .prog div{height:100%;width:0;background:#8ab4f8;transition:width .15s}
  .msg{font-size:13px;color:#8ab4f8;min-height:20px}
  .bar{display:flex;gap:10px;align-items:center;flex-wrap:wrap;font-size:13px}
  .bar a{color:#8ab4f8;text-decoration:none}
  .bar button, li button{background:#15181d;color:#e8eaed;border:1px solid #232830;border-radius:7px;padding:3px 10px;cursor:pointer;font-size:12px}
  .small{color:#9aa0a6;font-size:12px}
  ul{list-style:none;margin:0;padding:0;display:grid;gap:8px}
  li{display:flex;justify-content:space-between;gap:12px;align-items:center;background:#15181d;border:1px solid #232830;border-radius:10px;padding:9px 14px;font-size:13px;word-break:break-all}
  li small{color:#8f9399;white-space:nowrap}
  li a{color:#8ab4f8;text-decoration:none}
  .acts{display:flex;gap:8px;flex-shrink:0;align-items:center}
  pre{background:#15181d;border:1px solid #232830;border-radius:10px;padding:12px;font-size:12px;overflow:auto;max-height:60vh}
  textarea{width:100%;background:#15181d;color:#e8eaed;border:1px solid #232830;border-radius:10px;padding:10px;font:13px/1.5 ui-monospace,monospace}
</style></head>
<body>
<header>
  <h1>WorkBuddy 文件与状态</h1>
  <p class="sub">收件箱 <code>${INBOX}</code> · 工作空间 <code>${WORKSPACE}</code>（隐藏 dotfiles/软链）。${UPLOAD_AUTH_REQUIRED ? '均需 token；从桌面右下角「📎 传文件」按钮进入会自动带上。' : '当前未启用 token 鉴权（UPLOAD_AUTH=off，仅限可信内网）。'}</p>
  <nav class="tabs">
    <button data-tab="inbox" class="active">收件箱</button>
    <button data-tab="workspace">工作空间</button>
    <button data-tab="status">状态</button>
    <button data-tab="clip">剪贴板</button>
    <a id="toDesktop" href="#" target="_blank" rel="noopener">去 WorkBuddy 桌面</a>
  </nav>
</header>
<main>
  <section id="p-inbox" class="tab active">
    <div id="inbox-drop" class="drop"><b>拖文件到这里</b><span>或点击选择（可多选，单次上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB）</span><input id="inbox-file" type="file" multiple hidden></div>
    <div id="inbox-progress" class="prog" hidden><div></div></div>
    <div id="inbox-msg" class="msg"></div>
    <div class="bar"><strong>收件箱文件</strong><span id="inbox-quota" class="small"></span><a href="#" id="inbox-refresh">刷新</a><a href="#" id="inbox-clear">清空</a></div>
    <ul id="inbox-list"></ul>
  </section>
  <section id="p-workspace" class="tab">
    <div class="bar"><button id="ws-up" type="button">.. 上一级</button><code id="ws-path">/</code><a href="#" id="ws-refresh">刷新</a></div>
    <div id="ws-drop" class="drop"><b>上传到当前目录</b><span>或点击选择（可多选，单次上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB）</span><input id="ws-file" type="file" multiple hidden></div>
    <div id="ws-progress" class="prog" hidden><div></div></div>
    <div id="ws-msg" class="msg"></div>
    <ul id="ws-list"></ul>
  </section>
  <section id="p-status" class="tab">
    <div class="bar"><strong>运行状态</strong><a href="#" id="status-refresh">刷新</a></div>
    <pre id="status-box">加载中…</pre>
  </section>
  <section id="p-clip" class="tab">
    <p class="small">可选剪贴板桥（容器 CLIPBOARD_BRIDGE=on 时可用）：读取/写入容器 X 剪贴板文本；回桌面用 Ctrl+V 粘贴。图片/富文本请用「传文件」。</p>
    <textarea id="clip-text" rows="8" placeholder="在这里查看/编辑剪贴板文本"></textarea>
    <div class="bar"><button id="clip-read" type="button">读取容器剪贴板</button><button id="clip-write" type="button">写入容器剪贴板</button></div>
    <div id="clip-msg" class="msg"></div>
  </section>
</main>
<script>
(function(){
  function $(id){ return document.getElementById(id); }
  function el(tag, cls, text){ var e=document.createElement(tag); if(cls) e.className=cls; if(text!=null) e.textContent=text; return e; }
  function note(id, text){ var e=$(id); if(e) e.textContent=text||''; }
  var TOKEN = new URLSearchParams(location.search).get('token') || '';
  var AUTH_REQUIRED = ${UPLOAD_AUTH_REQUIRED ? 'true' : 'false'};
  var H = {'X-WB-Token': TOKEN};
  var HU = {'X-WB-Token': TOKEN, 'X-WB-Upload': '1'};
  var DESKTOP_URL = '${DESKTOP_PUBLIC_URL}'.replace(/\\/+$/, '') || ((location.protocol === 'https:' ? 'https:' : 'http:') + '//' + location.hostname + ':${DESKTOP_PUBLIC_PORT}/');
  function api(p){ return AUTH_REQUIRED ? (p + (p.indexOf('?') >= 0 ? '&' : '?') + 'token=' + encodeURIComponent(TOKEN)) : p; }
  async function jreq(p, opts){
    var r, j;
    try { r = await fetch(api(p), opts); } catch(e) { throw new Error('网络错误：' + e.message); }
    try { j = await r.json(); } catch(e) { j = {ok:false, error:'HTTP ' + r.status}; }
    if (!r.ok || !j.ok) throw new Error(j.error || ('HTTP ' + r.status));
    return j;
  }
  function jget(p){ return jreq(p, {headers: H}); }
  function jpost(p, body){ return jreq(p, {method:'POST', headers: Object.assign({'Content-Type':'application/json'}, HU), body: JSON.stringify(body || {})}); }
  function uploadXhr(route, extra, files, progEl, onDone){
    if(!files.length) return;
    var fd = new FormData();
    for(var i=0;i<files.length;i++) fd.append('files', files[i], files[i].name);
    var q = [];
    if (AUTH_REQUIRED) q.push('token=' + encodeURIComponent(TOKEN));
    if (extra) q.push(extra);
    var xhr = new XMLHttpRequest();
    xhr.open('POST', route + (q.length ? '?' + q.join('&') : ''));
    xhr.setRequestHeader('X-WB-Token', TOKEN);
    xhr.setRequestHeader('X-WB-Upload', '1');
    progEl.hidden = false; progEl.firstElementChild.style.width = '0%';
    xhr.upload.onprogress = function(e){ if(e.lengthComputable) progEl.firstElementChild.style.width = Math.round(e.loaded / e.total * 100) + '%'; };
    xhr.onload = function(){
      var j = {};
      try { j = JSON.parse(xhr.responseText); } catch(e) {}
      progEl.hidden = true;
      if(xhr.status >= 200 && xhr.status < 300 && j.ok) onDone(null, j);
      else onDone(new Error(j.error || ('HTTP ' + xhr.status)));
    };
    xhr.onerror = function(){ progEl.hidden = true; onDone(new Error('网络错误/上传中断')); };
    xhr.send(fd);
  }
  function bindDrop(dropId, inputId, handler){
    var drop = $(dropId), input = $(inputId);
    drop.onclick = function(){ input.click(); };
    input.onchange = function(){ handler(Array.prototype.slice.call(input.files)); input.value = ''; };
    ['dragenter','dragover'].forEach(function(t){ drop.addEventListener(t, function(e){ e.preventDefault(); drop.classList.add('hot'); }); });
    ['dragleave','drop'].forEach(function(t){ drop.addEventListener(t, function(e){ e.preventDefault(); drop.classList.remove('hot'); }); });
    drop.addEventListener('drop', function(e){ if(e.dataTransfer && e.dataTransfer.files.length) handler(Array.prototype.slice.call(e.dataTransfer.files)); });
  }

  // ---- tabs ----
  var tabs = document.querySelectorAll('nav.tabs button[data-tab]');
  for(var ti=0; ti<tabs.length; ti++){
    (function(btn){
      btn.onclick = function(){
        for(var k=0;k<tabs.length;k++) tabs[k].classList.toggle('active', tabs[k] === btn);
        var secs = document.querySelectorAll('section.tab');
        for(var k=0;k<secs.length;k++) secs[k].classList.toggle('active', secs[k].id === 'p-' + btn.getAttribute('data-tab'));
        if(btn.getAttribute('data-tab') === 'status') loadStatus();
        if(btn.getAttribute('data-tab') === 'workspace' && !wsLoaded) { wsLoaded = true; loadWs(); }
        if(btn.getAttribute('data-tab') === 'inbox') loadInbox();
      };
    })(tabs[ti]);
  }
  $('toDesktop').href = DESKTOP_URL;

  // ---- inbox ----
  function loadInbox(){
    var list = $('inbox-list'); list.textContent = ''; note('inbox-msg', '');
    if(AUTH_REQUIRED && !TOKEN){ list.appendChild(el('li','', '缺少 token：请从桌面右下角「📎 传文件」按钮进入（token 在容器 state/upload-token.txt）')); return; }
    jget('files').then(function(j){
      $('inbox-quota').textContent = '已用 ' + j.total_h + (j.quota > 0 ? ' / ' + j.quota_h : '（未设 INBOX_MAX_MB 配额）') + (j.keep_days > 0 ? ' · 自动清理 ' + j.keep_days + ' 天前的文件' : '');
      if(!j.files.length){ list.appendChild(el('li','', '还没有文件')); return; }
      j.files.forEach(function(f){
        var li = el('li'), left = el('span'), right = el('span','acts');
        left.appendChild(el('span','name', f.name));
        left.appendChild(el('small','', ' ' + f.size_h + ' · ' + f.mtime));
        var a = el('a','', '下载'); a.href = api('download?name=' + encodeURIComponent(f.name));
        var d = el('button','', '删除'); d.type = 'button';
        d.onclick = function(){ if(!confirm('删除 ' + f.name + ' ？')) return; jpost('delete', {name:f.name}).then(loadInbox).catch(function(err){ note('inbox-msg', '删除失败：' + err.message); }); };
        right.appendChild(a); right.appendChild(d);
        li.appendChild(left); li.appendChild(right); list.appendChild(li);
      });
    }).catch(function(e){ list.appendChild(el('li','', '读取失败：' + e.message)); });
  }
  bindDrop('inbox-drop', 'inbox-file', function(files){
    note('inbox-msg', '上传中…');
    uploadXhr('upload', '', files, $('inbox-progress'), function(err, j){
      note('inbox-msg', err ? ('上传失败：' + err.message) : ('已收到：' + j.files.map(function(f){return f.name}).join('、') + ' → 去 WorkBuddy 里选文件'));
      loadInbox();
    });
  });
  $('inbox-refresh').onclick = function(e){ e.preventDefault(); loadInbox(); };
  $('inbox-clear').onclick = function(e){ e.preventDefault(); if(!confirm('删除收件箱全部文件？')) return; jpost('clear', {}).then(loadInbox).catch(function(err){ note('inbox-msg', '清空失败：' + err.message); }); };

  // ---- workspace ----
  var wsPath = '', wsLoaded = false;
  function wsJoin(name){ return (wsPath ? wsPath + '/' : '') + name; }
  function loadWs(){
    var list = $('ws-list'); list.textContent = ''; note('ws-msg', '');
    if(AUTH_REQUIRED && !TOKEN){ list.appendChild(el('li','', '缺少 token：请从桌面「📎 传文件」按钮进入')); return; }
    jget('ws/list?path=' + encodeURIComponent(wsPath)).then(function(j){
      wsPath = j.path || '';
      $('ws-path').textContent = '/' + wsPath + (wsPath ? '/' : '');
      $('ws-up').disabled = !wsPath;
      if(!j.entries.length){ list.appendChild(el('li','', '（空目录，可在这里上传）')); return; }
      j.entries.forEach(function(e){
        var li = el('li'), left = el('span'), right = el('span','acts');
        if(e.type === 'dir'){
          var d = el('a','', e.name + '/'); d.href = '#';
          d.onclick = function(ev){ ev.preventDefault(); wsPath = wsJoin(e.name); loadWs(); };
          left.appendChild(d);
        } else {
          left.appendChild(el('span','name', e.name));
          left.appendChild(el('small','', ' ' + e.size_h + ' · ' + e.mtime));
          var a = el('a','', '下载'); a.href = api('ws/download?path=' + encodeURIComponent(wsJoin(e.name)));
          var del = el('button','', '删除'); del.type = 'button';
          del.onclick = function(){ if(!confirm('删除 ' + e.name + ' ？')) return; jpost('ws/delete', {path:wsJoin(e.name)}).then(loadWs).catch(function(err){ note('ws-msg', '删除失败：' + err.message); }); };
          right.appendChild(a); right.appendChild(del);
        }
        li.appendChild(left); li.appendChild(right); list.appendChild(li);
      });
    }).catch(function(e){ list.appendChild(el('li','', '读取失败：' + e.message)); });
  }
  $('ws-up').onclick = function(){ if(!wsPath) return; var i = wsPath.lastIndexOf('/'); wsPath = i < 0 ? '' : wsPath.slice(0, i); loadWs(); };
  $('ws-refresh').onclick = function(e){ e.preventDefault(); loadWs(); };
  bindDrop('ws-drop', 'ws-file', function(files){
    note('ws-msg', '上传中…');
    uploadXhr('ws/upload', 'path=' + encodeURIComponent(wsPath), files, $('ws-progress'), function(err, j){
      note('ws-msg', err ? ('上传失败：' + err.message) : ('已上传：' + j.files.map(function(f){return f.name}).join('、')));
      loadWs();
    });
  });

  // ---- status ----
  function loadStatus(){
    var box = $('status-box'); box.textContent = '加载中…';
    jget('status').then(function(j){ box.textContent = JSON.stringify(j, null, 2); }).catch(function(e){ box.textContent = '读取失败：' + e.message; });
  }
  $('status-refresh').onclick = function(e){ e.preventDefault(); loadStatus(); };

  // ---- clipboard ----
  $('clip-read').onclick = function(){
    note('clip-msg', '');
    jget('clip').then(function(j){ $('clip-text').value = j.text || ''; note('clip-msg', '已读取 ' + ((j.text || '').length) + ' 字符'); }).catch(function(e){ note('clip-msg', '读取失败：' + e.message); });
  };
  $('clip-write').onclick = function(){
    jpost('clip', {text: $('clip-text').value}).then(function(){ note('clip-msg', '已写入容器剪贴板（回桌面 Ctrl+V）'); }).catch(function(e){ note('clip-msg', '写入失败：' + e.message); });
  };

  loadInbox();
})();
</script>
</body></html>`;

/* ---------- 状态采集 ---------- */
function parseKV(text) {
  const o = {};
  for (const line of String(text).split('\n')) { const i = line.indexOf('='); if (i > 0) o[line.slice(0, i).trim()] = line.slice(i + 1).trim(); }
  return o;
}
function clientEnv() { try { return parseKV(fs.readFileSync(VERSION_FILE, 'utf8')); } catch { return {}; } }
function scanProcs() {
  const set = new Set();
  let dirs = [];
  try { dirs = fs.readdirSync('/proc'); } catch { return set; }
  for (const d of dirs) {
    if (!/^\d+$/.test(d)) continue;
    try {
      const comm = fs.readFileSync(`/proc/${d}/comm`, 'utf8').trim();
      const stat = fs.readFileSync(`/proc/${d}/stat`, 'utf8');
      const end = stat.lastIndexOf(')');
      const state = end >= 0 ? stat.slice(end + 2, end + 3) : '';
      if (state !== 'Z') set.add(comm);
    } catch {}
  }
  return set;
}
function memInfo() {
  const out = { usedBytes: null, limitBytes: null, hostTotalBytes: null };
  try { const m = /MemTotal:\s+(\d+) kB/.exec(fs.readFileSync('/proc/meminfo', 'utf8')); if (m) out.hostTotalBytes = Number(m[1]) * 1024; } catch {}
  const pairs = [['/sys/fs/cgroup/memory.current', '/sys/fs/cgroup/memory.max'], ['/sys/fs/cgroup/memory/memory.usage_in_bytes', '/sys/fs/cgroup/memory/memory.limit_in_bytes']];
  for (const [u, l] of pairs) {
    try {
      const uv = Number(fs.readFileSync(u, 'utf8').trim());
      if (!Number.isFinite(uv)) continue;
      out.usedBytes = uv;
      try { const lv = fs.readFileSync(l, 'utf8').trim(); if (lv !== 'max') { const n = Number(lv); if (Number.isFinite(n)) out.limitBytes = n; } } catch {}
      break;
    } catch {}
  }
  return out;
}
async function diskInfo(p) {
  try {
    const s = await fsp.statfs(p);
    return { totalBytes: s.blocks * s.bsize, freeBytes: s.bavail * s.bsize, usedBytes: (s.blocks - s.bfree) * s.bsize };
  } catch { return null; }
}
function fetchJsonHttps(url, timeout = 3500) {
  return new Promise((resolve, reject) => {
    try {
      const req = https.get(url, { timeout, headers: { 'User-Agent': 'workbuddy-docker-status/1' } }, (res) => {
        let s = '';
        res.setEncoding('utf8');
        res.on('data', (d) => { s += d; if (s.length > 200000) req.destroy(new Error('响应过大')); });
        res.on('end', () => { try { resolve(JSON.parse(s)); } catch (e) { reject(e); } });
      });
      req.on('timeout', () => req.destroy(new Error('timeout')));
      req.on('error', reject);
    } catch (e) { reject(e); }
  });
}
let latestCache = { at: 0, version: null, error: null };
async function latestVersion() {
  if (latestCache.at && Date.now() - latestCache.at < 15 * 60 * 1000) return latestCache;
  const arch = os.arch() === 'arm64' ? 'arm64' : 'x64';
  try {
    const j = await fetchJsonHttps(`${UPDATE_API}?platform=workbuddy-linux-${arch}-deb`);
    latestCache = { at: Date.now(), version: typeof j.version === 'string' ? j.version : null, error: null };
  } catch (e) {
    latestCache = { at: Date.now(), version: null, error: String(e.message || e) };
  }
  return latestCache;
}
function longscrollStats() {
  const dir = path.join(WORKSPACE, '.longscroll');
  const out = { notesChars: 0, rules: 0, windows: 0, handoffs: 0, imported: 0 };
  try { out.notesChars = fs.statSync(path.join(dir, 'notes.md')).size; } catch {}
  try { out.windows = fs.readdirSync(path.join(dir, 'windows')).filter((f) => /^\d{4}\.md$/.test(f)).length; } catch {}
  try { out.handoffs = fs.readdirSync(path.join(dir, 'handoffs')).filter((f) => /^\d{4}\.md$/.test(f)).length; } catch {}
  try { const r = JSON.parse(fs.readFileSync(path.join(dir, 'rules.json'), 'utf8')); out.rules = Array.isArray(r.rules) ? r.rules.length : 0; } catch {}
  try { const s = JSON.parse(fs.readFileSync(path.join(dir, 'state.json'), 'utf8')); out.imported = Object.keys(s.imported || {}).length; } catch {}
  return out;
}
let activeUploads = 0;
async function statusPayload() {
  const env = clientEnv();
  const procs = scanProcs();
  const mem = memInfo();
  const [latest, inboxDisk, wsDisk, inboxBytes] = await Promise.all([latestVersion(), diskInfo(INBOX), diskInfo(WORKSPACE), inboxUsage()]);
  const cur = env.CLIENT_VERSION || null;
  return {
    ok: true, time: new Date().toISOString(), hostname: os.hostname(), node: process.version,
    uptimeSec: Math.round(process.uptime()), pid: process.pid,
    client: {
      version: cur, sha256: env.CLIENT_SHA256 || null, platform: env.CLIENT_PLATFORM || null,
      source: env.CLIENT_SOURCE || null, builtAt: env.BUILT_AT || null,
      appSource: process.env.WORKBUDDY_APP_SOURCE || 'image',
      imageVersion: process.env.WORKBUDDY_IMAGE_VERSION || null,
      latest: latest.version, updateAvailable: !!(cur && latest.version && cur !== latest.version), updateError: latest.error || null,
    },
    processes: { xvnc: procs.has('Xvnc'), workbuddy: procs.has('workbuddy') || procs.has('WorkBuddy'), fcitx5: procs.has('fcitx5') },
    memory: mem,
    cpu: { cores: os.cpus().length, loadavg: os.loadavg() },
    disk: { inbox: inboxDisk, workspace: wsDisk },
    uploads: {
      active: activeUploads, max: UPLOAD_MAX_CONCURRENT, inboxBytes, inboxQuotaBytes: INBOX_QUOTA_BYTES,
      maxFileBytes: MAX_BYTES, inboxKeepDays: INBOX_KEEP_DAYS,
    },
    longscroll: longscrollStats(),
    clipboard: { enabled: CLIPBOARD_BRIDGE },
    notify: { webhook: !!process.env.NOTIFY_WEBHOOK_URL, apprise: !!process.env.NOTIFY_APPRISE_URL },
    autoSignin: (() => {
      let last = null;
      try { last = JSON.parse(fs.readFileSync(AUTO_SIGNIN_LAST, 'utf8')); } catch {}
      return { enabled: AUTO_SIGNIN_ENABLED, last, log: AUTO_SIGNIN_LOG };
    })(),
  };
}

/* ---------- 剪贴板桥（可选） ---------- */
function clipRead() {
  return execFileSync('xclip', ['-display', CLIP_DISPLAY, '-selection', 'clipboard', '-o'], { timeout: 2000, maxBuffer: 2 * 1024 * 1024 }).toString('utf8');
}
function clipWrite(text) {
  const child = spawn('xclip', ['-display', CLIP_DISPLAY, '-selection', 'clipboard', '-i'], { stdio: ['pipe', 'ignore', 'ignore'], detached: true });
  child.on('error', () => {});
  child.stdin.on('error', () => {});
  child.stdin.end(String(text || ''));
  child.unref();
}

/* ---------- 文件响应 ---------- */
async function streamFile(req, res, abs, downloadName) {
  const st = await fsp.stat(abs).catch(() => null);
  if (!st || !st.isFile()) return json(res, 404, { ok: false, error: '文件不存在' });
  const enc = encodeURIComponent(downloadName || path.basename(abs));
  res.writeHead(200, {
    'Content-Type': 'application/octet-stream', 'Content-Length': st.size,
    'Content-Disposition': `attachment; filename*=UTF-8''${enc}`, 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff',
  });
  await new Promise((resolve) => {
    const rs = fs.createReadStream(abs);
    rs.on('error', () => { try { res.destroy(); } catch {} resolve(); });
    rs.on('end', resolve);
    res.on('close', resolve);
    rs.pipe(res);
  });
}
async function listDir(root, rel) {
  const ent = await fsp.readdir(path.join(root, rel), { withFileTypes: true }).catch(() => null);
  if (!ent) return null;
  const out = [];
  for (const e of ent) {
    if (e.name.startsWith('.') || e.isSymbolicLink()) continue;
    const abs = path.join(root, rel, e.name);
    if (!(await realInside(root, abs))) continue;
    if (e.isDirectory()) out.push({ name: e.name, type: 'dir' });
    else if (e.isFile()) {
      const st = await fsp.stat(abs).catch(() => null);
      if (st) out.push({ name: e.name, type: 'file', size: st.size, size_h: humanSize(st.size), mtime: new Date(st.mtimeMs).toISOString().slice(0, 16).replace('T', ' ') });
    }
  }
  out.sort((a, b) => (a.type === b.type ? a.name.localeCompare(b.name, 'zh') : (a.type === 'dir' ? -1 : 1)));
  return out;
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  try {
    if (url.pathname === '/' && req.method === 'GET') {
      const b = Buffer.from(PAGE);
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Length': b.length, 'Cache-Control': 'no-store' });
      return res.end(b);
    }
    if (url.pathname === '/healthz') return json(res, 200, { ok: true });
    if (!authed(req, url)) return json(res, 401, { ok: false, error: '未授权：需要 token（见容器 state/upload-token.txt 或桌面「📎 传文件」按钮）' });

    if (url.pathname === '/status' && req.method === 'GET') return json(res, 200, await statusPayload());

    if (url.pathname === '/files' && req.method === 'GET') {
      const files = await listInbox();
      const total = await inboxUsage();
      return json(res, 200, {
        ok: true, files, total, total_h: humanSize(total),
        quota: INBOX_QUOTA_BYTES, quota_h: INBOX_QUOTA_BYTES ? humanSize(INBOX_QUOTA_BYTES) : null,
        keep_days: INBOX_KEEP_DAYS, inbox: INBOX,
      });
    }
    if (url.pathname === '/download' && req.method === 'GET') {
      const abs = inboxPath(url.searchParams.get('name'));
      if (!abs) return json(res, 400, { ok: false, error: '非法文件名' });
      if (!(await realInside(INBOX, abs))) return json(res, 403, { ok: false, error: '不允许的路径' });
      return streamFile(req, res, abs, path.basename(abs));
    }
    if (url.pathname === '/upload' && req.method === 'POST') {
      if (!writeGuard(req, res)) return;
      const cl = Number(req.headers['content-length'] || 0);
      if (cl > MAX_BYTES) { req.resume(); return json(res, 413, { ok: false, error: `文件过大（上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB，可用 MAX_UPLOAD_MB 调整）` }); }
      if (activeUploads >= UPLOAD_MAX_CONCURRENT) { req.resume(); return json(res, 429, { ok: false, error: '同时上传的任务过多，请稍后再试' }); }
      const ct = req.headers['content-type'] || '';
      if (!ct.startsWith('multipart/form-data')) { req.resume(); return json(res, 400, { ok: false, error: '需要 multipart/form-data' }); }
      let quotaBytes = 0;
      if (INBOX_QUOTA_BYTES > 0) {
        quotaBytes = INBOX_QUOTA_BYTES - await inboxUsage();
        if (quotaBytes <= 0) { req.resume(); return json(res, 413, { ok: false, error: `收件箱容量配额已满（INBOX_MAX_MB=${INBOX_MAX_MB}）` }); }
      }
      activeUploads++;
      try { return await receiveUpload(req, res, ct, INBOX, { quotaBytes, notifyEvent: 'upload', notifyTitle: '收件箱收到文件' }); }
      finally { activeUploads--; }
    }
    if (url.pathname === '/delete' && req.method === 'POST') {
      if (!writeGuard(req, res)) return;
      const body = await readJsonBody(req);
      const abs = inboxPath(body.name);
      if (!abs) return json(res, 400, { ok: false, error: '非法文件名' });
      const st = await fsp.lstat(abs).catch(() => null);
      if (!st || !st.isFile()) return json(res, 404, { ok: false, error: '文件不存在' });
      await fsp.unlink(abs);
      log('删除收件箱文件：', path.basename(abs));
      return json(res, 200, { ok: true, deleted: path.basename(abs) });
    }
    if (url.pathname === '/clear' && req.method === 'POST') {
      if (!writeGuard(req, res)) return;
      await readJsonBody(req).catch(() => ({}));
      let n = 0;
      for (const name of await fsp.readdir(INBOX).catch(() => [])) {
        if (name.startsWith('.')) continue;
        const p = path.join(INBOX, name);
        const st = await fsp.lstat(p).catch(() => null);
        if (st && st.isFile()) { await fsp.unlink(p).catch(() => {}); n++; }
      }
      log('清空收件箱：删除', n, '个文件');
      return json(res, 200, { ok: true, deleted: n });
    }
    if (url.pathname === '/ws/list' && req.method === 'GET') {
      const sp = safeJoin(WS_REAL, url.searchParams.get('path'));
      if (!sp) return json(res, 400, { ok: false, error: '非法路径' });
      if (!(await realInside(WS_REAL, sp.abs))) return json(res, 403, { ok: false, error: '不允许的路径' });
      const st = await fsp.stat(sp.abs).catch(() => null);
      if (!st || !st.isDirectory()) return json(res, 400, { ok: false, error: '目录不存在' });
      return json(res, 200, { ok: true, path: sp.rel, entries: (await listDir(WS_REAL, sp.rel)) || [] });
    }
    if (url.pathname === '/ws/download' && req.method === 'GET') {
      const sp = safeJoin(WS_REAL, url.searchParams.get('path'));
      if (!sp || !sp.rel) return json(res, 400, { ok: false, error: '需要文件路径' });
      if (!(await realInside(WS_REAL, sp.abs))) return json(res, 403, { ok: false, error: '不允许的路径' });
      return streamFile(req, res, sp.abs, path.basename(sp.rel));
    }
    if (url.pathname === '/ws/upload' && req.method === 'POST') {
      if (!writeGuard(req, res)) return;
      const sp = await ensureWsDir(url.searchParams.get('path'));
      if (!sp) return json(res, 400, { ok: false, error: '非法或不允许的工作空间路径' });
      const cl = Number(req.headers['content-length'] || 0);
      if (cl > MAX_BYTES) { req.resume(); return json(res, 413, { ok: false, error: `文件过大（上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB，可用 MAX_UPLOAD_MB 调整）` }); }
      if (activeUploads >= UPLOAD_MAX_CONCURRENT) { req.resume(); return json(res, 429, { ok: false, error: '同时上传的任务过多，请稍后再试' }); }
      const ct = req.headers['content-type'] || '';
      if (!ct.startsWith('multipart/form-data')) { req.resume(); return json(res, 400, { ok: false, error: '需要 multipart/form-data' }); }
      activeUploads++;
      try { return await receiveUpload(req, res, ct, sp.abs, { quotaBytes: 0, notifyEvent: 'workspace', notifyTitle: '工作空间收到文件' }); }
      finally { activeUploads--; }
    }
    if (url.pathname === '/ws/delete' && req.method === 'POST') {
      if (!writeGuard(req, res)) return;
      const body = await readJsonBody(req);
      const sp = safeJoin(WS_REAL, body.path);
      if (!sp || !sp.rel) return json(res, 400, { ok: false, error: '非法路径' });
      if (!(await realInside(WS_REAL, sp.abs))) return json(res, 403, { ok: false, error: '不允许的路径' });
      const st = await fsp.lstat(sp.abs).catch(() => null);
      if (!st) return json(res, 404, { ok: false, error: '文件不存在' });
      if (!st.isFile() || st.isSymbolicLink()) return json(res, 400, { ok: false, error: '只能删除普通文件' });
      await fsp.unlink(sp.abs);
      log('删除工作空间文件：', sp.rel);
      return json(res, 200, { ok: true, deleted: sp.rel });
    }
    if (url.pathname === '/clip') {
      if (!CLIPBOARD_BRIDGE) return json(res, 501, { ok: false, error: '剪贴板桥未启用：compose 设 CLIPBOARD_BRIDGE: "on" 并重建镜像（需 xclip）' });
      if (req.method === 'GET') {
        try { return json(res, 200, { ok: true, text: clipRead() }); }
        catch (e) { return json(res, 500, { ok: false, error: `读取剪贴板失败：${e.message || 'xclip 不可用'}` }); }
      }
      if (req.method === 'POST') {
        if (!writeGuard(req, res)) return;
        const body = await readJsonBody(req);
        const text = String(body.text || '');
        if (Buffer.byteLength(text) > 512 * 1024) return json(res, 413, { ok: false, error: '剪贴板文本过大（>512KB），请用传文件' });
        clipWrite(text);
        return json(res, 200, { ok: true, bytes: Buffer.byteLength(text) });
      }
      return json(res, 405, { ok: false, error: 'method not allowed' });
    }
    return json(res, 404, { ok: false, error: 'not_found' });
  } catch (e) {
    log('请求失败', e.message);
    return json(res, e.status || 500, { ok: false, error: e.message });
  }
});

server.requestTimeout = UPLOAD_TIMEOUT_MS;
server.headersTimeout = Math.min(60_000, UPLOAD_TIMEOUT_MS);
server.listen(PORT, HOST, () => {
  log(`文件与状态服务已启动：http://${HOST}:${PORT}/  inbox=${INBOX} workspace=${WORKSPACE}（${UPLOAD_AUTH_REQUIRED ? '需 token' : 'UPLOAD_AUTH=off，无需 token'}；并发 ${UPLOAD_MAX_CONCURRENT}）`);
});
