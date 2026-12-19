#!/usr/bin/env node
// 从官方更新接口的 JSON（stdin）取字段并打印；缺失/非法退出 1
import fs from 'node:fs';
const key = process.argv[2];
let j;
try { j = JSON.parse(fs.readFileSync(0, 'utf8')); } catch { process.exit(1); }
const v = j?.[key];
if (typeof v !== 'string' || !v) process.exit(1);
process.stdout.write(v);
