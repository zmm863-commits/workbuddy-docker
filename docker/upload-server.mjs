#!/usr/bin/env node
/**
 * WorkBuddy 容器「收件箱」上传服务（零依赖）
 * ------------------------------------------------------------
 * 为什么需要它：VNC 协议（noVNC / x11vnc / KasmVNC 单机版）都没有文件通道，
 * 从宿主机把文件“拖进远程桌面窗口”在协议层就不存在。所以给一个网页：
 * 把文件拖到这个网页 → 落到容器内 /opt/wb/inbox → 在 WorkBuddy 的文件选择器里选它。
 *
 * 用法：INBOX=/opt/wb/inbox UPLOAD_PORT=6082 UPLOAD_TOKEN=... DESKTOP_PUBLIC_PORT=23880 node upload-server.mjs
 *
 * 上传采用「流式落盘」：不把整个请求缓存进内存，大文件（视频等）直接写入
 * INBOX/.upload-*.part，完成后原子改名；失败/超限自动清理临时文件。
 *
 * 访问控制：/upload 与 /files 必须带 token（查询参数 ?token= 或请求头 X-WB-Token）；
 * 上传还必须带 X-WB-Upload: 1、同源 Origin/Sec-Fetch-Site，且并发受限。桌面按钮会自动带 token。
 */

import http from 'node:http';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import crypto from 'node:crypto';

const PORT = Number(process.env.UPLOAD_PORT || process.env.PORT || 6082);
const HOST = process.env.UPLOAD_HOST || '0.0.0.0';
const INBOX = process.env.INBOX || '/opt/wb/inbox';
const MAX_BYTES = Number(process.env.MAX_UPLOAD_MB || 512) * 1024 * 1024;
const DESKTOP_PUBLIC_PORT = String(process.env.DESKTOP_PUBLIC_PORT || '23880');
const DESKTOP_PUBLIC_URL = process.env.DESKTOP_PUBLIC_URL || '';
const UPLOAD_TOKEN = process.env.UPLOAD_TOKEN || '';
const UPLOAD_TIMEOUT_MS = Number(process.env.UPLOAD_TIMEOUT_MS || 30 * 60 * 1000);
const UPLOAD_MAX_CONCURRENT = Math.max(1, Number(process.env.UPLOAD_MAX_CONCURRENT || 3));
const FIELD_MAX = 64 * 1024;
if (!UPLOAD_TOKEN) { console.error('缺少 UPLOAD_TOKEN 环境变量（entrypoint 会自动传入）；拒绝启动'); process.exit(1); }

fs.mkdirSync(INBOX, { recursive: true });
// 清理上次异常退出遗留的半成品临时文件（>1 天）
for (const f of await fsp.readdir(INBOX).catch(() => [])) {
  if (!f.startsWith('.upload-') || !f.endsWith('.part')) continue;
  const p = path.join(INBOX, f);
  const st = await fsp.stat(p).catch(() => null);
  if (st && Date.now() - st.mtimeMs > 24 * 3600 * 1000) await fsp.unlink(p).catch(() => {});
}

const log = (...a) => console.log(new Date().toISOString(), ...a);

const json = (res, status, obj) => {
  const b = Buffer.from(JSON.stringify(obj));
  if (res.headersSent || res.writableEnded) return;
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': b.length,
    'Cache-Control': 'no-store',
  });
  res.end(b);
};

function sanitizeName(filename) {
  const base = path.basename(String(filename || 'file').replace(/\\/g, '/'));
  const cleaned = base.replace(/[\\/:*?"<>|\x00-\x1f]/g, '_').trim().replace(/^\.+/, '').slice(0, 120);
  return cleaned || 'file';
}

/**
 * 流式接收 multipart/form-data，文件直接写到 INBOX 下的临时文件。
 * 整个过程内存峰值只与「头部大小 + 边界长度」相关，不随文件大小增长。
 */
async function receiveUpload(req, res, ct) {
  const m = /boundary=(?:"([^"]+)"|([^;]+))/i.exec(ct || '');
  const boundary = (m?.[1] || m?.[2] || '').trim();
  if (!boundary) return json(res, 400, { ok: false, error: 'multipart 缺少 boundary' });

  const first = Buffer.from('--' + boundary);
  const delim = Buffer.from('\r\n--' + boundary);
  let buf = Buffer.alloc(0);
  let state = 'preamble';      // preamble → afterBoundary → headers → body → done
  let cur = null;              // 当前 part：{ isFile, filename, name, ws, tmp, size, chunks }
  let err = null;
  let total = 0;
  const temps = [];
  const files = [];            // 已写完的临时文件 { filename, tmp, size }

  const fail = (status, message) => { if (!err) err = { status, message }; };

  async function writeBody(chunk) {
    if (!chunk.length || err) return;
    total += chunk.length; cur.size += chunk.length;
    if (total > MAX_BYTES) { fail(413, `文件过大（上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB，可用 MAX_UPLOAD_MB 调整）`); return; }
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
      c.chunks = []; // 表单字段（name 等）目前不使用，丢弃避免占内存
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
        if (buf[0] === 0x2d && buf[1] === 0x2d) { state = 'done'; return; }          // 结束：--boundary--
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
          const tmp = path.join(INBOX, `.upload-${crypto.randomBytes(8).toString('hex')}.part`);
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
      if (err || state === 'done') continue;   // 继续把剩余请求体读掉，避免客户端看到连接重置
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
      for (let i = 1; fs.existsSync(path.join(INBOX, name)); i++) name = `${stem}-${i + 1}${ext}`;
      await fsp.rename(f.tmp, path.join(INBOX, name));
      saved.push({ name, size: f.size });
      log(`收到文件 ${name} (${humanSize(f.size)})`);
    }
  } catch (e) {
    await cleanup();
    return json(res, 500, { ok: false, error: '保存失败：' + e.message });
  }
  json(res, 200, { ok: true, files: saved, inbox: INBOX });
}

const PAGE = `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>WorkBuddy 收件箱</title>
<style>
  :root{color-scheme:light dark}
  *{box-sizing:border-box}
  body{margin:0;font:15px/1.6 system-ui,-apple-system,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;
       background:#0f1115;color:#e8eaed;display:flex;flex-direction:column;min-height:100vh}
  header{padding:22px 24px 6px}
  h1{margin:0;font-size:19px;font-weight:650}
  p.sub{margin:6px 0 0;color:#9aa0a6;font-size:13px}
  main{flex:1;padding:18px 24px 28px;display:flex;flex-direction:column;gap:16px}
  #drop{border:2px dashed #3c4043;border-radius:14px;padding:44px 20px;text-align:center;
        transition:.15s;background:#15181d;cursor:pointer}
  #drop.hot{border-color:#8ab4f8;background:#1b2430}
  #drop b{font-size:16px;display:block;margin-bottom:6px}
  #drop span{color:#9aa0a6;font-size:13px}
  ul{list-style:none;margin:0;padding:0;display:grid;gap:8px}
  li{display:flex;justify-content:space-between;gap:12px;background:#15181d;border:1px solid #232830;
     border-radius:10px;padding:10px 14px;font-size:13px}
  li small{color:#8f9399;white-space:nowrap}
  .bar{display:flex;gap:10px;align-items:center;flex-wrap:wrap}
  a{color:#8ab4f8;text-decoration:none}
  code{background:#1b1f26;padding:2px 6px;border-radius:5px;font-size:12px}
  #msg{font-size:13px;color:#8ab4f8;min-height:20px}
</style></head>
<body>
<header>
  <h1>WorkBuddy 收件箱</h1>
  <p class="sub">把文件拖进下面的框，或点击选择。文件会出现在容器内的
     <code>${INBOX}</code>，然后在 WorkBuddy 的文件选择器里选它（家目录里有 <code>收件箱</code> 快捷方式）。
     访问链接需带 token；从桌面右下角「📎 传文件」按钮进入会自动带上。</p>
</header>
<main>
  <div id="drop">
    <b>拖文件到这里</b>
    <span>或点击选择（可多选，单次上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB）</span>
    <input id="file" type="file" multiple hidden>
  </div>
  <div id="msg"></div>
  <div class="bar"><strong style="font-size:13px">已收到的文件</strong>
    <a href="#" onclick="load();return false">刷新</a>
    <a href="#" id="toDesktop">去 WorkBuddy 桌面</a>
  </div>
  <ul id="list"></ul>
</main>
<script>
const drop=document.getElementById('drop'), input=document.getElementById('file'), list=document.getElementById('list'), msg=document.getElementById('msg');
const DESKTOP_PORT='${DESKTOP_PUBLIC_PORT}';
const TOKEN=new URLSearchParams(location.search).get('token')||'';
const DESKTOP_URL='${DESKTOP_PUBLIC_URL}'.replace(/\/+$/,'')||((location.protocol==='https:'?'https:':'http:')+'//'+location.hostname+':'+DESKTOP_PORT+'/');
document.getElementById('toDesktop').onclick=(e)=>{e.preventDefault();window.open(DESKTOP_URL,'_blank')};
drop.onclick=()=>input.click();
input.onchange=()=>send([...input.files]);
['dragenter','dragover'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.add('hot')}));
['dragleave','drop'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.remove('hot')}));
drop.addEventListener('drop',e=>{ if(e.dataTransfer.files.length) send([...e.dataTransfer.files]) });
async function send(files){
  if(!files.length)return;
  const fd=new FormData();
  files.forEach(f=>fd.append('files',f,f.name));
  msg.textContent='正在上传 '+files.length+' 个文件…';
  try{
    const r=await fetch('upload?token='+encodeURIComponent(TOKEN),{method:'POST',headers:{'X-WB-Token':TOKEN,'X-WB-Upload':'1'},body:fd});
    const j=await r.json();
    if(!j.ok) throw new Error(j.error||('HTTP '+r.status));
    msg.textContent='已收到 '+j.files.map(f=>f.name).join('、')+'，去 WorkBuddy 里选文件吧';
    load();
  }catch(err){ msg.textContent='上传失败：'+err.message }
  input.value='';
}
async function load(){
  if(!TOKEN){ list.innerHTML='<li><span>缺少 token：请从桌面右下角「📎 传文件」按钮进入（token 在容器 state/upload-token.txt）</span><small></small></li>'; return; }
  try{
    const r=await fetch('files?token='+encodeURIComponent(TOKEN),{headers:{'X-WB-Token':TOKEN}});
    if(!r.ok){ list.innerHTML='<li><span>未授权或读取失败（HTTP '+r.status+'）：请带正确 token 重新打开本页</span><small></small></li>'; return; }
    const j=await r.json();
    list.innerHTML=(j.files||[]).map(f=>'<li><span>'+f.name.replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]))+
      '</span><small>'+f.size_h+' · '+f.mtime+'</small></li>').join('')||'<li><span>还没有文件</span><small></small></li>';
  }catch{}
}
load();
</script>
</body></html>`;

function humanSize(n) {
  const u = ['B', 'KB', 'MB', 'GB'];
  let i = 0;
  while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
  return `${n.toFixed(n < 10 && i > 0 ? 1 : 0)}${u[i]}`;
}

function tokenOk(v) {
  if (!v) return false;
  const a = Buffer.from(String(v)), b = Buffer.from(UPLOAD_TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
function authed(req, url) {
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
let activeUploads = 0;

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  try {
    if (url.pathname === '/' && req.method === 'GET') {
      const b = Buffer.from(PAGE);
      res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Content-Length': b.length, 'Cache-Control': 'no-store' });
      return res.end(b);
    }

    if (url.pathname === '/healthz') return json(res, 200, { ok: true });

    if (url.pathname === '/files' && req.method === 'GET') {
      if (!authed(req, url)) return json(res, 401, { ok: false, error: '未授权：需要带 token（见容器 state/upload-token.txt 或桌面「📎 传文件」按钮）' });
      const names = await fsp.readdir(INBOX).catch(() => []);
      const out = [];
      for (const n of names) {
        if (n.startsWith('.')) continue;
        const st = await fsp.stat(path.join(INBOX, n)).catch(() => null);
        if (!st?.isFile()) continue;
        out.push({ name: n, size: st.size, size_h: humanSize(st.size), mtime: st.mtime.toISOString().slice(0, 16).replace('T', ' ') });
      }
      out.sort((a, b) => (a.mtime < b.mtime ? 1 : -1));
      return json(res, 200, { ok: true, inbox: INBOX, files: out });
    }

    if (url.pathname === '/upload' && req.method === 'POST') {
      if (!authed(req, url)) return json(res, 401, { ok: false, error: '未授权：需要带 token（见容器 state/upload-token.txt 或桌面「📎 传文件」按钮）' });
      if (req.headers['x-wb-upload'] !== '1') return json(res, 403, { ok: false, error: '缺少 X-WB-Upload 请求头（请从桌面「📎 传文件」按钮打开本页上传）' });
      if (!sameOrigin(req)) return json(res, 403, { ok: false, error: '跨站请求被拒绝（Origin/Sec-Fetch-Site 不同源）' });
      const cl = Number(req.headers['content-length'] || 0);
      if (cl > MAX_BYTES) { req.resume(); return json(res, 413, { ok: false, error: `文件过大（上限 ${Math.round(MAX_BYTES / 1024 / 1024)}MB，可用 MAX_UPLOAD_MB 调整）` }); }
      if (activeUploads >= UPLOAD_MAX_CONCURRENT) { req.resume(); return json(res, 429, { ok: false, error: '同时上传的任务过多，请稍后再试' }); }
      const ct = req.headers['content-type'] || '';
      if (!ct.startsWith('multipart/form-data')) { req.resume(); return json(res, 400, { ok: false, error: '需要 multipart/form-data' }); }
      activeUploads++;
      try { return await receiveUpload(req, res, ct); } finally { activeUploads--; }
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
  log(`收件箱服务已启动：http://${HOST}:${PORT}/  →  ${INBOX}（需 token；并发上限 ${UPLOAD_MAX_CONCURRENT}）`);
});
