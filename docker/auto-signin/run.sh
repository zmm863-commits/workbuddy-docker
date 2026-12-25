#!/usr/bin/env bash
# 容器内手工/脚本入口：宿主机通过 scripts/auto-signin.sh 调它，或 docker exec 直接运行。
# 设置凭据/客户端运行时/账号目录/日志路径后原样执行 signin.py；不修改上游脚本。
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP_HOME="${APP_HOME:-/opt/wb}"
export HOME="${HOME:-/opt/wb/home}"
# 优先跟随 entrypoint 记录的热升级客户端；没有记录时回落到镜像内置
if [ -z "${WORKBUDDY_EXE:-}" ] && [ -f "$APP_HOME/state/app-current.env" ]; then
  _app_dir="$(sed -n "s/^WORKBUDDY_APP_DIR=//p" "$APP_HOME/state/app-current.env" 2>/dev/null | head -1 | tr -d "'\"")"
  if [ -n "$_app_dir" ] && [ -x "$_app_dir/workbuddy" ]; then WORKBUDDY_EXE="$_app_dir/workbuddy"; fi
fi
export WORKBUDDY_EXE="${WORKBUDDY_EXE:-$APP_HOME/app/workbuddy}"
export WORKBUDDY_ACCOUNTS_DIR="${WORKBUDDY_ACCOUNTS_DIR:-${AUTO_SIGNIN_ACCOUNTS_DIR:-$APP_HOME/state/auto-signin/accounts}}"
export WORKBUDDY_SIGNIN_LOG="${WORKBUDDY_SIGNIN_LOG:-${AUTO_SIGNIN_LOG:-$APP_HOME/logs/auto-signin.log}}"
mkdir -p "$WORKBUDDY_ACCOUNTS_DIR"
chmod 700 "$WORKBUDDY_ACCOUNTS_DIR" 2>/dev/null || true
[ "$#" -gt 0 ] || set -- help
exec python3 "$HERE/signin.py" "$@"
