#!/usr/bin/env node
/**
 * WorkBuddy 自动签到调度器（本项目可选组件，默认不启用）
 * ------------------------------------------------------------
 * 仅当 compose 设 AUTO_SIGNIN=on 时由 entrypoint 启动；执行同目录的第三方脚本 signin.py（MIT，见 LICENSE/UPSTREAM.md）。
 * 调度（模仿上游模式 B「系统级静默、零 Token」）：
 *   - 每天 AUTO_SIGNIN_AT（默认 00:05，本地时区由 TZ 决定）跑 `silent`（签到 + 成长中心）
 *   - 每 AUTO_SIGNIN_POLL_HOURS 小时（默认 4；0=关）跑 `silent-poll`（补签 + 成长中心；空跑不落日志）
 *   - AUTO_SIGNIN_RUN_ON_START（默认 on）：启动约 20 秒后先补跑一次 silent-poll（适合夜间关机的 NAS）
 * 结果：
 *   - 脚本自身写 WORKBUDDY_SIGNIN_LOG（默认 /opt/wb/logs/auto-signin.log）；调度器不重复触发脚本自带的 Server酱
 *   - 有新日志条目且属于「领到东西 / 异常」时，用 ../notify.mjs 推送到 NOTIFY_WEBHOOK_URL / NOTIFY_APPRISE_URL
 *   - 最近一次结果写 AUTO_SIGNIN_STATE_DIR/last.json（供 /status 与 selfcheck 展示；不含令牌）
 * 调试：node scheduler.mjs --print-schedule   |   node scheduler.mjs --run-once [daily|poll]
 */
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { notify } from '../notify.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const APP_HOME = process.env.APP_HOME || '/opt/wb';
const HOME_DIR = process.env.AUTO_SIGNIN_HOME || process.env.HOME || path.join(APP_HOME, 'home');
const WORKBUDDY_EXE = process.env.WORKBUDDY_EXE || path.join(APP_HOME, 'app', 'workbuddy');
const PYTHON = process.env.AUTO_SIGNIN_PYTHON || 'python3';
const SCRIPT = path.join(HERE, 'signin.py');
const LOG = process.env.AUTO_SIGNIN_LOG || path.join(APP_HOME, 'logs', 'auto-signin.log');
const STATE_DIR = process.env.AUTO_SIGNIN_STATE_DIR || path.join(APP_HOME, 'state', 'auto-signin');
const ACCOUNTS_DIR = process.env.AUTO_SIGNIN_ACCOUNTS_DIR || path.join(STATE_DIR, 'accounts');
const LAST_FILE = path.join(STATE_DIR, 'last.json');
const AT = parseAt(process.env.AUTO_SIGNIN_AT || '00:05');
const POLL_HOURS = parsePoll(process.env.AUTO_SIGNIN_POLL_HOURS == null || process.env.AUTO_SIGNIN_POLL_HOURS === '' ? 4 : process.env.AUTO_SIGNIN_POLL_HOURS);
const RUN_ON_START = !/^(off|0|false|no)$/i.test(process.env.AUTO_SIGNIN_RUN_ON_START || 'on');
const CHILD_TIMEOUT_MS = 15 * 60 * 1000;
const ts = () => new Date().toISOString();
const log = (...a) => console.log(ts(), ...a);

function parseAt(v) {
  const m = /^(\d{1,2}):(\d{2})$/.exec(String(v || '').trim());
  if (m) { const h = Number(m[1]), mi = Number(m[2]); if (h <= 23 && mi <= 59) return { h, m: mi }; }
  console.error(`AUTO_SIGNIN_AT 需为 HH:MM，回退 00:05：${v}`);
  return { h: 0, m: 5 };
}
function parsePoll(v) {
  const n = Number(v);
  if (!Number.isFinite(n) || n < 0 || n > 24) { console.error(`AUTO_SIGNIN_POLL_HOURS 需为 0~24，回退 4：${v}`); return 4; }
  if (n === 0) return 0;
  if (n < 1) { console.error(`AUTO_SIGNIN_POLL_HOURS 至少 1 小时（0=关闭），回退 4：${v}`); return 4; }
  return Math.floor(n);
}
const atText = () => `${String(AT.h).padStart(2, '0')}:${String(AT.m).padStart(2, '0')}`;
const fmtDate = (d) => (d ? d.toLocaleString('zh-CN', { hour12: false }) : '关闭');

function childEnv() {
  return {
    ...process.env,
    HOME: HOME_DIR,
    WORKBUDDY_EXE,
    WORKBUDDY_ACCOUNTS_DIR: ACCOUNTS_DIR,
    WORKBUDDY_SIGNIN_LOG: LOG,
  };
}
function logSize() { try { return fs.statSync(LOG).size; } catch { return 0; } }
function readAppended(beforeSize) {
  try {
    const st = fs.statSync(LOG);
    if (!st.size) return '';
    if (st.size === beforeSize) return '';
    if (st.size < beforeSize) return fs.readFileSync(LOG, 'utf8'); // 被截断/轮转：按新文件处理
    const len = st.size - beforeSize;
    const fd = fs.openSync(LOG, 'r');
    const buf = Buffer.alloc(len);
    fs.readSync(fd, buf, 0, len, beforeSize);
    fs.closeSync(fd);
    return buf.toString('utf8');
  } catch { return ''; }
}
function parseLines(text) {
  const objs = [];
  for (const line of String(text).split(/\r?\n/)) {
    const m = /^\[[^\]]+\]\s+(\{.*\})\s*$/.exec(line.trim());
    if (!m) continue;
    try { const o = JSON.parse(m[1]); if (o && typeof o === 'object') objs.push(o); } catch {}
  }
  return objs;
}
function shouldNotify(o) {
  if (!o || typeof o.report !== 'string' || !o.report) return false;
  if (o.needs_attention) return true;
  return !['ALREADY', 'INACTIVE'].includes(o.result);
}
function readLast() { try { return JSON.parse(fs.readFileSync(LAST_FILE, 'utf8')); } catch { return {}; } }
function writeLast(patch) {
  try {
    fs.mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    const obj = { ...readLast(), ...patch, updatedAt: new Date().toISOString() };
    fs.writeFileSync(LAST_FILE, JSON.stringify(obj, null, 2) + '\n', { mode: 0o600 });
  } catch (e) { log('写 last.json 失败：' + e.message); }
}
function runChild(action) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(PYTHON, [SCRIPT, action], { cwd: HERE, env: childEnv(), stdio: ['ignore', 'pipe', 'pipe'] });
    } catch (e) { resolve({ code: 127, stdout: '', stderr: String(e.message || e), timedOut: false }); return; }
    let out = '', err = '', timedOut = false;
    const CAP = 64 * 1024;
    child.stdout.on('data', (d) => { if (out.length < CAP) out += d.toString('utf8'); });
    child.stderr.on('data', (d) => { if (err.length < CAP) err += d.toString('utf8'); });
    const timer = setTimeout(() => { timedOut = true; try { child.kill('SIGTERM'); } catch {} }, CHILD_TIMEOUT_MS);
    child.on('error', (e) => { clearTimeout(timer); resolve({ code: 127, stdout: out, stderr: err + '\n' + (e.message || e), timedOut }); });
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      resolve({ code: code == null ? 1 : code, signal, stdout: out, stderr: err, timedOut });
    });
  });
}

let running = false;
const pending = [];
async function runAction(kind) {
  if (running) { pending.push(kind); log(`上一轮尚未结束，排队：${kind}`); return 0; }
  running = true;
  const action = kind === 'daily' ? 'silent' : 'silent-poll';
  let rc = 0;
  try {
    fs.mkdirSync(ACCOUNTS_DIR, { recursive: true, mode: 0o700 });
    fs.mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    try { fs.chmodSync(STATE_DIR, 0o700); fs.chmodSync(ACCOUNTS_DIR, 0o700); } catch {}
    const before = logSize();
    log(`开始 ${action}`);
    const r = await runChild(action);
    rc = r.code;
    const objs = parseLines(readAppended(before));
    const jobs = [];
    for (const o of objs) {
      if (!shouldNotify(o)) continue;
      jobs.push(notify('auto-signin', o.needs_attention ? 'WorkBuddy 自动签到需要注意' : 'WorkBuddy 自动签到', String(o.report)).catch(() => {}));
    }
    const notified = jobs.length;
    if (jobs.length) await Promise.all(jobs);
    const meaningful = objs.filter((o) => typeof o.report === 'string' && o.report).pop() || null;
    const base = { lastAttemptAt: new Date().toISOString(), lastAction: action, exitCode: r.code, timedOut: !!r.timedOut, quiet: !meaningful };
    if (meaningful) {
      writeLast({ ...base, result: meaningful.result ?? null, report: meaningful.report, needsAttention: !!meaningful.needs_attention, account: meaningful.account || null, notified });
    } else {
      writeLast(base);
    }
    log(`结束 ${action} exit=${r.code}${r.timedOut ? '（超时）' : ''}；新日志 ${objs.length} 条，通知 ${notified} 条`);
    if (r.code !== 0) {
      console.error(`${ts()} ${action} 退出码 ${r.code}；stdout=${r.stdout.slice(0, 400)}；stderr=${r.stderr.slice(0, 400)}`);
    }
  } catch (e) {
    rc = 1;
    log(`运行异常：${e.message}`);
  } finally {
    running = false;
    if (pending.length) {
      const next = pending.shift();
      setTimeout(() => { void runAction(next); }, 1000);
    }
  }
  return rc;
}

function nextDaily(now) {
  const d = new Date(now);
  d.setHours(AT.h, AT.m, 0, 0);
  if (d <= now) d.setDate(d.getDate() + 1);
  return d;
}
function nextPoll(now) {
  if (!POLL_HOURS) return null;
  const midnight = new Date(now); midnight.setHours(0, 0, 0, 0);
  const step = POLL_HOURS * 3600 * 1000;
  const k = Math.floor((now.getTime() - midnight.getTime()) / step) + 1;
  return new Date(midnight.getTime() + k * step);
}

const argv = process.argv.slice(2);
if (argv[0] === '--print-schedule') {
  const now = new Date();
  console.log(JSON.stringify({
    now: now.toISOString(), timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
    at: atText(), pollHours: POLL_HOURS, runOnStart: RUN_ON_START,
    nextDaily: nextDaily(now).toISOString(), nextPoll: nextPoll(now)?.toISOString() || null,
    log: LOG, stateDir: STATE_DIR, accountsDir: ACCOUNTS_DIR, workbuddyExe: WORKBUDDY_EXE,
  }, null, 2));
  process.exit(0);
}
if (argv[0] === '--run-once') {
  const kind = argv[1] === 'daily' ? 'daily' : 'poll';
  runAction(kind).then((code) => process.exit(code || 0));
} else {
  let dailyTimer = null, pollTimer = null, startTimer = null;
  const shutdown = () => { for (const t of [dailyTimer, pollTimer, startTimer]) if (t) clearTimeout(t); process.exit(0); };
  process.on('SIGTERM', shutdown);
  process.on('SIGINT', shutdown);
  const scheduleDaily = () => {
    const t = nextDaily(new Date());
    const delay = Math.min(Math.max(0, t.getTime() - Date.now()), 2 ** 31 - 1);
    log(`下次每日签到（${atText()}）：${fmtDate(t)}`);
    dailyTimer = setTimeout(() => { void runAction('daily'); scheduleDaily(); }, delay);
  };
  const schedulePoll = () => {
    if (!POLL_HOURS) return;
    const t = nextPoll(new Date());
    const delay = Math.min(Math.max(0, t.getTime() - Date.now()), 2 ** 31 - 1);
    log(`下次轮询（每 ${POLL_HOURS} 小时）：${fmtDate(t)}`);
    pollTimer = setTimeout(() => { void runAction('poll'); schedulePoll(); }, delay);
  };
  fs.mkdirSync(ACCOUNTS_DIR, { recursive: true, mode: 0o700 });
  fs.mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
  try { fs.chmodSync(STATE_DIR, 0o700); fs.chmodSync(ACCOUNTS_DIR, 0o700); } catch {}
  log(`调度器启动：每日 ${atText()} silent；轮询每 ${POLL_HOURS || 0} 小时 silent-poll；启动补跑=${RUN_ON_START ? 'on（+20s）' : 'off'}；日志=${LOG}`);
  if (RUN_ON_START) {
    startTimer = setTimeout(() => { startTimer = null; void runAction('poll'); }, 20 * 1000);
  }
  scheduleDaily();
  schedulePoll();
}
