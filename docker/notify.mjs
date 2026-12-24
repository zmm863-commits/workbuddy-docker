#!/usr/bin/env node
/**
 * 可选事件通知（零依赖）：POST 到 Webhook 和/或 Apprise API。
 * 环境变量（留空 = 不通知）：
 *   NOTIFY_WEBHOOK_URL     收到 JSON：{source,event,title,text,time}
 *   NOTIFY_APPRISE_URL     Apprise API 基址（如 http://apprise:8000）；POST /notify[/<key>] {title,body,type[,urls]}
 *   NOTIFY_APPRISE_KEY     Apprise API key（可选）
 *   NOTIFY_APPRISE_URLS    逗号分隔的 Apprise URL（无状态模式可选）
 * 失败静默（只写 stderr，不阻塞主流程）；单请求超时 4 秒。
 * 也可作为 CLI：node notify.mjs <event> <title> [text]
 */
import http from 'node:http';
import https from 'node:https';
import { pathToFileURL } from 'node:url';

function post(urlStr, payload, headers = {}) {
  return new Promise((resolve) => {
    try {
      const url = new URL(urlStr);
      const lib = url.protocol === 'https:' ? https : http;
      const body = Buffer.from(JSON.stringify(payload));
      const req = lib.request(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'Content-Length': body.length, 'User-Agent': 'workbuddy-docker-notify', ...headers },
        timeout: 4000,
      }, (res) => { res.resume(); res.on('end', resolve); res.on('error', resolve); });
      req.on('timeout', () => { req.destroy(); resolve(); });
      req.on('error', () => resolve());
      req.end(body);
    } catch { resolve(); }
  });
}

export async function notify(event, title, text = '') {
  const webhook = process.env.NOTIFY_WEBHOOK_URL || '';
  const apprise = process.env.NOTIFY_APPRISE_URL || '';
  const key = process.env.NOTIFY_APPRISE_KEY || '';
  const urls = process.env.NOTIFY_APPRISE_URLS || '';
  const jobs = [];
  if (webhook) jobs.push(post(webhook, { source: 'workbuddy-docker', event, title, text: String(text), time: new Date().toISOString() }));
  if (apprise) {
    let u = apprise.replace(/\/+$/, '');
    if (key) u = `${u}/notify/${encodeURIComponent(key)}`;
    else if (!/\/notify$/.test(u)) u = `${u}/notify`;
    const payload = { title, body: String(text), type: event === 'health' ? 'failure' : 'info' };
    if (urls) payload.urls = urls;
    jobs.push(post(u, payload, key ? { 'X-API-KEY': key } : {}));
  }
  if (!jobs.length) return false;
  await Promise.all(jobs);
  return true;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [event = 'event', title = '', ...rest] = process.argv.slice(2);
  notify(event, title || event, rest.join(' ')).catch(() => {});
}
