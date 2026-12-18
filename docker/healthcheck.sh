#!/usr/bin/env bash
# 健康检查：Xvnc 在跑 + WorkBuddy 主进程在跑 + KasmVNC Web 可访问
# 只读 /proc，不依赖 pgrep / ps；僵尸进程（state=Z）不算存活
set -euo pipefail
xvnc=0; wb=0
for d in /proc/[0-9]*; do
  [ -r "$d/comm" ] || continue
  comm="$(cat "$d/comm" 2>/dev/null || true)"
  [ "$comm" = "Xvnc" ] || case "$comm" in workbuddy|WorkBuddy) ;; *) continue ;; esac
  state="$(awk '{print $3}' "$d/stat" 2>/dev/null || true)"
  [ "$state" = "Z" ] && continue
  [ "$comm" = "Xvnc" ] && xvnc=1
  case "$comm" in workbuddy|WorkBuddy) wb=1 ;; esac
done
[ "$xvnc" = "1" ] || { echo "Xvnc 不在"; exit 1; }
[ "$wb" = "1" ] || { echo "workbuddy 不在"; exit 1; }

user="${VNC_USER:-root}"
pass="$(cat /opt/wb/state/vnc-password.txt 2>/dev/null || echo x)"
curl -fsS --max-time 4 -u "${user}:${pass}" "http://127.0.0.1:${KASM_PORT:-8444}/" >/dev/null
