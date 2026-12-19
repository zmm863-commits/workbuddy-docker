#!/usr/bin/env bash
# 健康检查：Xvnc 在跑 + WorkBuddy 主进程在跑 + KasmVNC Web 可访问（401/200 均视为在）
# 只读 /proc，不依赖 pgrep / ps；僵尸进程（state=Z）不算存活
# 若上传端口已发布（UPLOAD_PUBLIC_PORT 不是 none/off/0），还检查上传服务 /healthz
set -euo pipefail

xvnc=0; wb=0
for d in /proc/[0-9]*; do
  [ -r "$d/comm" ] || continue
  comm="$(cat "$d/comm" 2>/dev/null || true)"
  case "$comm" in Xvnc|workbuddy|WorkBuddy) ;; *) continue ;; esac
  state="$(awk '{print $3}' "$d/stat" 2>/dev/null || true)"
  [ "$state" = "Z" ] && continue
  [ "$comm" = "Xvnc" ] && xvnc=1
  case "$comm" in workbuddy|WorkBuddy) wb=1 ;; esac
done
[ "$xvnc" = "1" ] || { echo "Xvnc 不在"; exit 1; }
[ "$wb" = "1" ] || { echo "workbuddy 不在"; exit 1; }

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 4 "http://127.0.0.1:${KASM_PORT:-8444}/" 2>/dev/null || true)"
case "${code:-000}" in
  200|401|302) ;;
  *) echo "KasmVNC Web 不可达（HTTP ${code:-000}）"; exit 1 ;;
esac

up="${UPLOAD_PUBLIC_PORT:-23881}"
case "$up" in
  none|off|0) ;;
  *)
    curl -fsS --max-time 4 "http://127.0.0.1:${UPLOAD_PORT:-6082}/healthz" >/dev/null 2>&1 \
      || { echo "上传服务不可用（127.0.0.1:${UPLOAD_PORT:-6082}/healthz）"; exit 1; }
    ;;
esac
