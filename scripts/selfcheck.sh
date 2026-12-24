#!/usr/bin/env bash
# 宿主机入口：在容器里跑 selfcheck.sh（需要 docker CLI）。也可不进容器排查：
#   docker exec workbuddy-client bash /opt/wb/bootstrap/selfcheck.sh
set -euo pipefail
NAME="${CONTAINER:-workbuddy-client}"
if ! command -v docker >/dev/null 2>&1; then
  echo "本机没有 docker CLI：请到容器里执行 bash /opt/wb/bootstrap/selfcheck.sh" >&2
  exit 1
fi
exec docker exec "${NAME}" bash /opt/wb/bootstrap/selfcheck.sh "$@"
