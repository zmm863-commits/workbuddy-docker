#!/usr/bin/env bash
# 健康检查：Xvnc 在跑 + WorkBuddy 主进程在跑 + KasmVNC Web 可访问（401/200 均视为在）
# 只读 /proc，不依赖 pgrep / ps；僵尸进程（state=Z）不算存活
# 若上传端口已发布（UPLOAD_PUBLIC_PORT 不是 none/off/0），还检查上传服务 /healthz
# 可选：失败时（仅在 正常→失败 的转变时）用 notify.mjs 推送 NOTIFY_WEBHOOK_URL / NOTIFY_APPRISE_URL；恢复后清除标记
set -euo pipefail
APP_HOME="${APP_HOME:-/opt/wb}"
FAIL_MARK="$APP_HOME/state/.health-fail"

fail() {
  echo "$1"
  if [ ! -f "$FAIL_MARK" ]; then
    mkdir -p "$(dirname "$FAIL_MARK")" 2>/dev/null || true
    echo "$1" > "$FAIL_MARK" 2>/dev/null || true
    if [ -f "$APP_HOME/bootstrap/notify.mjs" ] && { [ -n "${NOTIFY_WEBHOOK_URL:-}" ] || [ -n "${NOTIFY_APPRISE_URL:-}" ]; }; then
      node "$APP_HOME/bootstrap/notify.mjs" health "WorkBuddy 容器健康检查失败" "$1（$(hostname 2>/dev/null || echo container)）" >/dev/null 2>&1 || true
    fi
  fi
  exit 1
}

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
[ "$xvnc" = "1" ] || fail "Xvnc 不在"
[ "$wb" = "1" ] || fail "workbuddy 不在"

code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 4 "http://127.0.0.1:${KASM_PORT:-8444}/" 2>/dev/null || true)"
case "${code:-000}" in
  200|401|302) ;;
  *) fail "KasmVNC Web 不可达（HTTP ${code:-000}）" ;;
esac

up="${UPLOAD_PUBLIC_PORT:-23881}"
case "$up" in
  none|off|0) ;;
  *)
    curl -fsS --max-time 4 "http://127.0.0.1:${UPLOAD_PORT:-6082}/healthz" >/dev/null 2>&1 \
      || fail "上传服务不可用（127.0.0.1:${UPLOAD_PORT:-6082}/healthz）"
    ;;
esac

rm -f "$FAIL_MARK" 2>/dev/null || true
