#!/usr/bin/env bash
# 备份/迁移：先把容器停掉再打包（避免 SQLite/登录态写入中途不一致），打完自动拉起。
#   bash scripts/backup.sh [输出目录] [--out DIR] [--keep N] [--encrypt]
# 环境变量：
#   CONTAINER=workbuddy-client   容器名
#   BACKUP_KEEP=7                保留最近 N 份（0=不轮转删除，默认 7）
#   --encrypt：加密备份（age 优先，gpg 兜底）
#       非交互：设 BACKUP_AGE_RECIPIENT=<age 公钥或 -R 文件>（age 自动加密）
#       交互终端：age -p（口令）或 gpg --symmetric（无 age 时）
# 产物：workbuddy-backup-YYYYmmdd-HHMMSS.tar.gz[.age|.gpg]
#       含 home/state/workspace/inbox（不含 logs、home/.cache、未完成上传临时文件）
# 备份内有登录态与密码文件：权限 600；放共享存储前建议加密。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OUT_DIR="$ROOT/backups"; DO_ENCRYPT=0; KEEP="${BACKUP_KEEP:-7}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) OUT_DIR="${2:?--out 需要目录}"; shift 2 ;;
    --keep) KEEP="${2:?--keep 需要数字}"; shift 2 ;;
    --encrypt) DO_ENCRYPT=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    -*) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
    *) OUT_DIR="$1"; shift ;;
  esac
done
case "$KEEP" in ''|*[!0-9]*) echo "BACKUP_KEEP/--keep 必须是非负整数：$KEEP" >&2; exit 2 ;; esac
NAME="${CONTAINER:-workbuddy-client}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$OUT_DIR/workbuddy-backup-$STAMP.tar.gz"
mkdir -p "$OUT_DIR"; chmod 700 "$OUT_DIR" 2>/dev/null || true

# 加密前置检查（避免停完容器才发现工具/收件人缺失）
ENC_TOOL=""
if [ "$DO_ENCRYPT" = "1" ]; then
  if command -v age >/dev/null 2>&1 && { [ -n "${BACKUP_AGE_RECIPIENT:-}" ] || [ -t 0 ]; }; then ENC_TOOL=age
  elif command -v gpg >/dev/null 2>&1 && [ -t 0 ]; then ENC_TOOL=gpg
  else
    echo "无法加密：需要 age（并设 BACKUP_AGE_RECIPIENT，或交互终端输口令）或 gpg（交互终端）" >&2
    echo "  非交互备选：export BACKUP_AGE_RECIPIENT='age1...'；或去掉 --encrypt 后用 age/gpg 手动加密" >&2
    exit 2
  fi
fi

WAS_RUNNING=0
if command -v docker >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" = "true" ]; then
    WAS_RUNNING=1
    echo "停止容器 $NAME ..."
    docker stop -t 30 "$NAME" >/dev/null
  fi
fi
trap 'if [ "$WAS_RUNNING" = "1" ]; then echo "异常退出，重新启动容器 $NAME ..." >&2; docker start "$NAME" >/dev/null 2>&1 || true; fi' ERR

tar --numeric-owner -czpf "$OUT" --exclude='./home/.cache' --exclude='./logs' --exclude='./inbox/.upload-*.part' --exclude='./inbox/.upload-*.part' \
    ./home ./state ./workspace ./inbox
chmod 600 "$OUT"

if [ "$WAS_RUNNING" = "1" ]; then
  echo "重新启动容器 $NAME ..."
  docker start "$NAME" >/dev/null
fi
trap - ERR

FINAL="$OUT"
if [ "$DO_ENCRYPT" = "1" ]; then
  if [ "$ENC_TOOL" = "age" ]; then
    if [ -n "${BACKUP_AGE_RECIPIENT:-}" ]; then age -r "$BACKUP_AGE_RECIPIENT" -o "$OUT.age" "$OUT"
    else age -p -o "$OUT.age" "$OUT"; fi
    FINAL="$OUT.age"
  else
    gpg --symmetric --cipher-algo AES256 --output "$OUT.gpg" "$OUT"
    FINAL="$OUT.gpg"
  fi
  chmod 600 "$FINAL"; rm -f "$OUT"
  echo "已加密：$FINAL"
fi

# 轮转：只清理本目录下匹配 workbuddy-backup-* 的旧备份，保留最近 KEEP 份（KEEP=0 不删）
if [ "$KEEP" -gt 0 ]; then
  mapfile -t olds < <(ls -1t "$OUT_DIR"/workbuddy-backup-*.tar.gz "$OUT_DIR"/workbuddy-backup-*.tar.gz.age "$OUT_DIR"/workbuddy-backup-*.tar.gz.gpg 2>/dev/null || true)
  n=0; removed=0
  for f in "${olds[@]}"; do
    n=$((n+1))
    if [ "$n" -gt "$KEEP" ]; then rm -f -- "$f"; removed=$((removed+1)); echo "轮转删除旧备份：$(basename "$f")"; fi
  done
fi
echo "已生成：$FINAL"
echo "提示：内含登录态与密码文件，权限已设 600；放共享存储前建议 age/gpg 加密（--encrypt）。"
echo "恢复：bash scripts/restore.sh \"$FINAL\""
