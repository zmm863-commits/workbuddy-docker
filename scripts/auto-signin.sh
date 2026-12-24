#!/usr/bin/env bash
# 宿主机入口：在容器内运行可选的自动签到脚本（AUTO_SIGNIN=off 时也可手动查询/绑定）
#   bash scripts/auto-signin.sh doctor                 # 离线检查凭据格式/客户端运行时（不联网）
#   bash scripts/auto-signin.sh status                 # 只查今日签到状态（不领取）
#   bash scripts/auto-signin.sh auto                   # 签到 + 成长中心（立即执行；幂等）
#   bash scripts/auto-signin.sh accounts               # 查看已绑定账号（多账号）
#   bash scripts/auto-signin.sh bind work              # 把当前登录账号绑定为 work（快照存 state/auto-signin/accounts）
#   bash scripts/auto-signin.sh use work               # 切换单账号命令使用的绑定账号
#   bash scripts/auto-signin.sh unbind work
# 注意：切号绑定时不要在客户端点「退出登录」（会吊销旧快照）；先停容器、移走凭据快照相关或按上游 README 操作。
# 凭据/账号快照位于 state/auto-signin/accounts（权限 700/600，属敏感数据）；默认 off 仅表示不自动定时运行。
set -euo pipefail
NAME="${CONTAINER:-workbuddy-client}"
if [ "$#" -eq 0 ]; then sed -n '2,13p' "$0"; exit 2; fi
if ! command -v docker >/dev/null 2>&1; then
  echo "本机没有 docker CLI：请在容器内执行 bash /opt/wb/bootstrap/auto-signin/run.sh $*" >&2
  exit 1
fi
exec docker exec -i -e HOME=/opt/wb/home -e APP_HOME=/opt/wb "$NAME" bash /opt/wb/bootstrap/auto-signin/run.sh "$@"
