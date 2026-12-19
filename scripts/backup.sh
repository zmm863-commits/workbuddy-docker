#!/usr/bin/env bash
# 备份/迁移：先把容器停掉再打包（避免 SQLite/登录态写入中途不一致），打完自动拉起。
#   bash scripts/backup.sh [输出目录]        # 默认 ./backups
# 产物：workbuddy-backup-YYYYmmdd-HHMMSS.tar.gz（含 home/state/workspace/inbox，不含 logs）
# 备份里有登录态与密码文件：请 chmod 600 保存，并自行加密（age / gpg）后再放共享存储。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT_DIR="${1:-$ROOT/backups}"
NAME="${CONTAINER:-workbuddy-client}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$OUT_DIR/workbuddy-backup-$STAMP.tar.gz"
mkdir -p "$OUT_DIR"; chmod 700 "$OUT_DIR" 2>/dev/null || true

WAS_RUNNING=0
if command -v docker >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" = "true" ]; then
    WAS_RUNNING=1
    echo "停止容器 $NAME ..."
    docker stop -t 30 "$NAME" >/dev/null
  fi
fi
tar --numeric-owner -czpf "$OUT" --exclude='./home/.cache' --exclude='./logs' --exclude='./inbox/.upload-*.part' \
    ./home ./state ./workspace ./inbox
chmod 600 "$OUT"
if [ "$WAS_RUNNING" = "1" ]; then
  echo "重新启动容器 $NAME ..."
  docker start "$NAME" >/dev/null
fi
echo "已生成：$OUT"
echo "提示：内含登录态与密码文件，请 chmod 600 保存并加密后再放共享存储。"
