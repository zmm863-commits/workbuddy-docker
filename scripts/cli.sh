#!/usr/bin/env bash
# 实验性：通过容器内官方客户端自带的 CodeBuddy CLI 引擎跑无头任务（v1.2.0+，默认不启用任何服务）
# 说明：
#   · 路径 /opt/wb/app/resources/app.asar.unpacked/cli/bin/codebuddy（@genie/agent-cli，别名 cbc）
#   · 桌面端用 WORKBUDDY_CONFIG_DIR=~/.workbuddy 启动 CLI；本脚本同样传该变量，复用容器内的登录目录。
#   · 是否共享桌面登录态尚未在真机确认：若输出 “Authentication required. Please use /login”，
#     说明当前版本 CLU 登录态不共享 → 不要继续折腾/不要把主号 token 写进脚本，保留此脚本仅作实验。
#   · 首次验证：scripts/cli.sh --help 或 scripts/cli.sh -p "回复 ok" --max-turns 1 --output-format json
#   · 带交互登录（/login）时支持 stdin：docker exec -it；本脚本默认 -i（非 TTY 不挂 tty）。
set -euo pipefail
NAME="${CONTAINER:-workbuddy-client}"
if [ "$#" -eq 0 ]; then sed -n '2,10p' "$0"; exit 2; fi
if ! command -v docker >/dev/null 2>&1; then echo "需要 docker CLI（或进容器直接跑 node /opt/wb/app/resources/app.asar.unpacked/cli/bin/codebuddy）" >&2; exit 1; fi
exec docker exec -i \
  -e HOME=/opt/wb/home \
  -e WORKBUDDY_CONFIG_DIR=/opt/wb/home/.workbuddy \
  -e CODEBUDDY_CONFIG_DIR=/opt/wb/home/.workbuddy \
  -e CODEBUDDY_FORCE_LITE_WB_BUNDLE=1 \
  "$NAME" bash -c '
    APP_DIR=/opt/wb/app
    if [ -f /opt/wb/state/app-current.env ]; then
      _d="$(sed -n "s/^WORKBUDDY_APP_DIR=//p" /opt/wb/state/app-current.env | head -1 | tr -d "\047\"")"
      [ -n "$_d" ] && [ -d "$_d" ] && APP_DIR="$_d"
    fi
    cd "$APP_DIR/resources/app.asar.unpacked/cli" || { echo "找不到内置 CLI 目录（客户端版本可能变了）" >&2; exit 127; }
    [ -f bin/codebuddy ] || { echo "找不到 bin/codebuddy（当前客户端未内置 CLI？）" >&2; exit 127; }
    exec node bin/codebuddy "$@"
  ' _ "$@"
