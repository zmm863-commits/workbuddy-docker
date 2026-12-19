#!/usr/bin/env node
// 读 env DEPS（deb control 的 Depends 字段），输出未安装的依赖（空格分隔）
import { execFileSync } from 'node:child_process';
const raw = process.env.DEPS || '';
const groups = raw.split(',').map((x) => x.trim()).filter(Boolean);
const missing = [];
for (const g of groups) {
  const alts = g.split('|')
    .map((a) => a.trim().replace(/\(.*?\)/g, '').replace(/\[.*?\]/g, '').replace(/<.*?>/g, '').replace(/:.*$/, '').trim())
    .filter(Boolean);
  const ok = alts.some((name) => {
    try {
      const out = execFileSync('dpkg-query', ['-W', '-f=${Status}', name], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
      return /install ok installed/.test(out);
    } catch { return false; }
  });
  if (!ok && alts.length) missing.push(alts[0]);
}
process.stdout.write([...new Set(missing)].join(' '));
