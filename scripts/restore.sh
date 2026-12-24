#!/usr/bin/env bash
# 从备份恢复（默认真实目录 = 项目根）：先校验再停容器 → 解包 → 起容器。
#   bash scripts/restore.sh <备份文件> [--dir 目标目录] [--yes] [--dry-run]
# 支持：workbuddy-backup-*.tar.gz / .tar.gz.age（age 解密，交互口令或 age 身份文件）/ .tar.gz.gpg（gpg 解密）
# 安全：拒绝含绝对路径或 .. 的归档条目；目标目录默认项目根；--dir 可恢复到别处（如新机器/测试）。
# 注意：恢复会覆盖目标里的 home/state/workspace/inbox 同名文件（先自行备份现有数据）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="$ROOT"; YES=0; DRY=0; NAME="${CONTAINER:-workbuddy-client}"
SRC=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) TARGET="${2:?--dir 需要目录}"; shift 2 ;;
    --yes|-y) YES=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    -*) echo "未知参数：$1" >&2; exit 2 ;;
    *) if [ -z "$SRC" ]; then SRC="$1"; else echo "多余参数：$1" >&2; exit 2; fi; shift ;;
  esac
done
[ -n "$SRC" ] || { echo "用法：bash scripts/restore.sh <备份文件> [--dir 目标] [--yes] [--dry-run]" >&2; exit 2; }
[ -f "$SRC" ] || { echo "找不到备份文件：$SRC" >&2; exit 1; }
mkdir -p "$TARGET"; TARGET="$(cd "$TARGET" && pwd)"

TMP=""; cleanup(){ [ -n "$TMP" ] && rm -rf "$TMP"; }; trap cleanup EXIT
TAR="$SRC"
case "$SRC" in
  *.age)
    command -v age >/dev/null 2>&1 || { echo "需要 age 才能解 .age：apt install age" >&2; exit 1; }
    TMP="$(mktemp -d)"; TAR="$TMP/backup.tar.gz"
    if [ -n "${AGE_IDENTITY:-}" ]; then age -d -i "$AGE_IDENTITY" -o "$TAR" "$SRC"
    else [ -t 0 ] || { echo "非交互环境：设 AGE_IDENTITY=<私钥文件> 再运行" >&2; exit 2; }
      age -d -o "$TAR" "$SRC"; fi ;;
  *.gpg)
    command -v gpg >/dev/null 2>&1 || { echo "需要 gpg 才能解 .gpg" >&2; exit 1; }
    TMP="$(mktemp -d)"; TAR="$TMP/backup.tar.gz"
    gpg --decrypt --output "$TAR" "$SRC" ;;
  *.tar.gz|*.tgz) ;;
  *) echo "不认识的备份后缀（需 .tar.gz / .tar.gz.age / .tar.gz.gpg）：$SRC" >&2; exit 1 ;;
esac
[ -n "$TMP" ] || { TMP="$(mktemp -d)"; }

# 校验：必须含 home/state；拒绝绝对路径 / .. / 设备文件之外的可疑路径
list="$(tar -tzf "$TAR")" || { echo "不是有效 tar.gz：$SRC" >&2; exit 1; }
echo "$list" | awk 'BEGIN{bad=0} /^\//{print "拒绝绝对路径：" $0 > "/dev/stderr"; bad=1} /(^|\/)\.\.(\/|$)/{print "拒绝 .. 路径：" $0 > "/dev/stderr"; bad=1} END{exit bad}' \
  || { echo "归档含不安全路径，已拒绝恢复" >&2; exit 1; }
have_home=0; have_state=0
echo "$list" | grep -qE '^(\./)?home(/|$)' && have_home=1
echo "$list" | grep -qE '^(\./)?state(/|$)' && have_state=1
[ "$have_home" = "1" ] && [ "$have_state" = "1" ] || { echo "归档缺少 home/ 或 state/（不像 WorkBuddy 备份），已拒绝" >&2; exit 1; }
files_n="$(echo "$list" | grep -vc '/$' || true)"
echo "备份校验通过：${SRC}（约 ${files_n} 个文件）→ 目标：$TARGET"
if [ "$DRY" = "1" ]; then echo "（--dry-run）仅校验，不恢复"; exit 0; fi
if [ "$YES" != "1" ]; then
  [ -t 0 ] || { echo "非交互环境需要加 --yes 才会恢复" >&2; exit 2; }
  printf '将覆盖 %s 里的 home/state/workspace/inbox，继续？[y/N] ' "$TARGET"; read -r ans
  case "$ans" in y|Y|yes|YES) ;; *) echo "已取消"; exit 1 ;; esac
fi

WAS_RUNNING=0
if command -v docker >/dev/null 2>&1; then
  if [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" = "true" ]; then
    WAS_RUNNING=1; echo "停止容器 $NAME ..."; docker stop -t 30 "$NAME" >/dev/null
  fi
fi
trap 'if [ "$WAS_RUNNING" = "1" ]; then echo "恢复中断，重新启动容器 $NAME ..." >&2; docker start "$NAME" >/dev/null 2>&1 || true; fi; cleanup' EXIT
# 解包前建好目录（归档内一般已有 ./home 等；空目录可能没被记录）
mkdir -p "$TARGET/home" "$TARGET/state" "$TARGET/workspace" "$TARGET/inbox"
tar --numeric-owner -xzpf "$TAR" -C "$TARGET"
chmod 600 "$TARGET/state/vnc-password.txt" "$TARGET/state/upload-token.txt" 2>/dev/null || true
if [ "$WAS_RUNNING" = "1" ]; then echo "重新启动容器 $NAME ..."; docker start "$NAME" >/dev/null; WAS_RUNNING=0; fi
echo "恢复完成：$TARGET"
echo "提示：备份里的密码/token 已随 state/ 一起恢复；如忘记密码看 state/vnc-password.txt；重建镜像后登录态仍在 home/。"
