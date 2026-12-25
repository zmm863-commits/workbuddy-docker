#!/usr/bin/env bash
# ------------------------------------------------------------
# WorkBuddy 客户端 · 容器内热升级（由宿主机 scripts/upgrade-client.sh --hot / --rollback 调用）
#
# 机制：
#   官方 Linux deb → 校验 sha256 → 解包到 /opt/wb/app-overlay/v<版本>/ → 切换 current/prev 软链接
#   容器入口启动时优先使用「版本高于镜像内置」的 overlay，并写 state/app-current.env 记录来源
#   只保留 current 与 prev 两份客户端；下载/解包失败不会动现有客户端
#
# 用法：
#   upgrade-client-inner.sh upgrade   检查官方最新并热升级（已是最新时输出 RESULT=noop）
#   upgrade-client-inner.sh rollback  回滚热升级（有上一版本→上一版本；否则回镜像内置）
#   upgrade-client-inner.sh status    输出当前生效版本/来源（不改文件）
#
# 输出约定：stdout 为 KEY=VALUE（供宿主机解析）；日志与错误全部走 stderr。
# ------------------------------------------------------------
set -Eeuo pipefail

APP_HOME="${APP_HOME:-/opt/wb}"
OVL="${APP_OVERLAY_DIR:-$APP_HOME/app-overlay}"
UPDATE_API="${UPDATE_API:-https://copilot.tencent.com/v2/update}"
DEB_ALLOWED_HOSTS="${DEB_ALLOWED_HOSTS:-download.codebuddy.cn,www.workbuddy.cn,download.workbuddy.cn,copilot.tencent.com}"
IMAGE_META="${IMAGE_META:-$APP_HOME/meta/client.env}"

log() { echo "[hot-upgrade] $*" >&2; }
die() { log "错误：$*"; exit 1; }

trimq() { tr -d "'\""; }
meta_get() { # <file> <KEY>
  [ -f "$1" ] || return 0
  sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1 | trimq
}
image_version() { meta_get "$IMAGE_META" CLIENT_VERSION; }

# 只接受 app-overlay 下的 v* 目录软链，避免被坏链接带到别处
link_target() { # <current|prev 链接路径>
  [ -L "$1" ] || return 0
  local t
  t="$(readlink "$1" 2>/dev/null || true)"
  t="$(basename "$t")"
  case "$t" in v*) ;; *) return 0 ;; esac
  if [ -d "$OVL/$t" ] && [ -x "$OVL/$t/workbuddy" ]; then printf '%s' "$t"; fi
}
overlay_version_dir() { # <v目录名>
  if [ -n "${1:-}" ]; then meta_get "$OVL/$1/client.env" CLIENT_VERSION; fi
}
version_gt() { # <a> <b>：a 是否严格高于 b
  [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ "$1" != "$2" ] && \
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

# 与 entrypoint.sh 相同的选择规则：overlay 版本必须严格高于镜像内置版本才生效
compute_active() {
  ACTIVE_SOURCE="image"
  ACTIVE_VERSION="$(image_version)"
  ACTIVE_DIR="$APP_HOME/app"
  ACTIVE_META="$IMAGE_META"
  CUR="$(link_target "$OVL/current")"
  if [ -n "$CUR" ]; then
    local ov
    ov="$(overlay_version_dir "$CUR")"
    if [ -n "$ov" ] && { [ -z "$ACTIVE_VERSION" ] || version_gt "$ov" "$ACTIVE_VERSION"; }; then
      ACTIVE_SOURCE="overlay"
      ACTIVE_VERSION="$ov"
      ACTIVE_DIR="$OVL/$CUR"
      ACTIVE_META="$OVL/$CUR/client.env"
    fi
  fi
}

emit_status() {
  printf 'RESULT=status\nACTIVE_SOURCE=%s\nACTIVE_VERSION=%s\nACTIVE_DIR=%s\nACTIVE_META=%s\nIMAGE_VERSION=%s\nOVERLAY_CURRENT=%s\nOVERLAY_PREV=%s\n' \
    "$ACTIVE_SOURCE" "${ACTIVE_VERSION:-}" "${ACTIVE_DIR:-}" "${ACTIVE_META:-}" "$(image_version)" "${CUR:-}" "$(link_target "$OVL/prev")"
}

json_get() { # <字段名>：从全局 JSON 取字符串字段
  printf '%s' "$JSON" | node -e '
    let s = "";
    process.stdin.on("data", (d) => (s += d)).on("end", () => {
      try {
        const v = JSON.parse(s)[process.argv[1]];
        if (typeof v === "string" && v) process.stdout.write(v);
        else process.exit(1);
      } catch { process.exit(1); }
    });
  ' "$1"
}

cleanup_tmp() {
  rm -rf "${STAGE:-}" "${DEB:-}" "${NEWTMP:-}" 2>/dev/null || true
  [ -n "${OVL:-}" ] && rmdir "$OVL/.tmp" 2>/dev/null || true
}

cmd_status() {
  compute_active
  emit_status
}

cmd_upgrade() {
  command -v node >/dev/null 2>&1 || die "容器缺少 node，无法解析更新接口"
  command -v curl >/dev/null 2>&1 || die "容器缺少 curl"
  command -v dpkg-deb >/dev/null 2>&1 || die "容器缺少 dpkg-deb"
  command -v sha256sum >/dev/null 2>&1 || die "容器缺少 sha256sum"

  mkdir -p "$OVL" || die "无法创建 $OVL"
  chmod 700 "$OVL" 2>/dev/null || true
  compute_active

  local arch host h URL SHA SHA_LC VER JSON HOST OK avail_kb
  arch="x64"
  case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; esac

  log "当前生效：${ACTIVE_VERSION:-未知}（来源：${ACTIVE_SOURCE}；镜像内置：$(image_version)）"
  JSON=""
  for host in "$UPDATE_API" "https://www.workbuddy.cn/v2/update"; do
    JSON="$(curl -fsS --max-time 20 --connect-timeout 10 --retry 2 "$host?platform=workbuddy-linux-${arch}-deb" 2>/dev/null)" || JSON=""
    [ -n "$JSON" ] && break
  done
  [ -n "$JSON" ] || die "拿不到官方更新信息（$UPDATE_API）"

  URL="$(json_get url 2>/dev/null)" || die "更新接口缺 url"
  SHA="$(json_get sha256hash 2>/dev/null)" || die "更新接口缺 sha256hash"
  VER="$(json_get version 2>/dev/null)" || die "更新接口缺 version，无法安全热升级（可用重建镜像并钉死 DEB_URL/DEB_SHA256）"
  case "$VER" in ""|*[!A-Za-z0-9._-]*) die "接口返回的版本号非法：$VER" ;; esac
  SHA_LC="$(printf '%s' "$SHA" | tr 'A-F' 'a-f')"
  case "$SHA_LC" in *[!0-9a-f]*) die "接口返回的 sha256 非法" ;; esac
  [ "${#SHA_LC}" -eq 64 ] || die "接口返回的 sha256 长度不是 64"

  case "$URL" in https://*) ;; *) die "下载地址必须是 https：$URL" ;; esac
  HOST="$(printf '%s' "$URL" | sed -n 's#^https://\([^/:]*\).*#\1#p')"
  OK=0
  IFS=','
  for h in $DEB_ALLOWED_HOSTS; do [ "$HOST" = "$h" ] && OK=1; done
  unset IFS
  [ "$OK" = 1 ] || die "下载域名不在白名单：${HOST:-未知}（DEB_ALLOWED_HOSTS 可覆盖）"

  log "官方最新：${VER}（$URL）"
  if [ -n "$ACTIVE_VERSION" ] && ! version_gt "$VER" "$ACTIVE_VERSION"; then
    if [ "$VER" = "$ACTIVE_VERSION" ]; then
      log "已是最新版本 ${VER}，无需热升级"
    else
      log "当前版本 ${ACTIVE_VERSION} 不低于官方 ${VER}，无需热升级"
    fi
    printf 'RESULT=noop\nACTIVE_SOURCE=%s\nACTIVE_VERSION=%s\nLATEST_VERSION=%s\n' \
      "$ACTIVE_SOURCE" "$ACTIVE_VERSION" "$VER"
    return 0
  fi

  # 粗略磁盘提示：deb + 解包 + 保留上一版本大约需要 2~3GB
  avail_kb="$(df -Pk "$OVL" 2>/dev/null | awk 'NR==2{print $4}' || true)"
  case "$avail_kb" in
    ''|*[!0-9]*) ;;
    *) [ "$avail_kb" -ge 3145728 ] || log "警告：$OVL 所在磁盘可用 $((avail_kb / 1024)) MB（建议 ≥3GB）；若空间不足，解包/保留上一版本可能失败" ;;
  esac

  DEB="$OVL/.tmp/workbuddy-${VER}.deb"
  STAGE="$OVL/.stage.$$"
  NEWTMP="$OVL/.new.${VER}.$$"
  mkdir -p "$OVL/.tmp"
  chmod 700 "$OVL/.tmp" 2>/dev/null || true
  rm -f "$DEB"
  find "$OVL" -maxdepth 1 -type d -name '.stage.*' -exec rm -rf {} + 2>/dev/null || true
  cleanup_tmp
  mkdir -p "$OVL/.tmp"
  DEB="$OVL/.tmp/workbuddy-${VER}.deb"
  trap cleanup_tmp EXIT

  log "下载客户端 ${VER}（${arch}）…"
  if ! curl -fL --proto '=https' --proto-redir '=https' --retry 5 --retry-delay 2 --retry-all-errors \
      --connect-timeout 15 --no-progress-meter -o "$DEB" "$URL"; then
    rm -f "$DEB"
    die "下载失败：$URL"
  fi
  local actual
  actual="$(sha256sum "$DEB" | awk '{print $1}')"
  log "sha256（接口）=${SHA_LC}"
  log "sha256（实际）=${actual}"
  if [ "$actual" != "$SHA_LC" ]; then
    rm -f "$DEB"
    die "sha256 不匹配（接口=${SHA_LC}，实际=${actual}）；已中止，现有客户端未改动"
  fi

  mkdir -p "$STAGE/x"
  log "解包 deb…"
  if ! dpkg-deb -x "$DEB" "$STAGE/x"; then
    die "dpkg-deb 解包失败"
  fi
  [ -d "$STAGE/x/opt/WorkBuddy" ] || die "deb 内未找到 opt/WorkBuddy"
  mkdir -p "$NEWTMP"
  cp -a "$STAGE/x/opt/WorkBuddy/." "$NEWTMP/" || die "复制客户端文件失败"
  chmod +x "$NEWTMP/workbuddy" 2>/dev/null || true
  [ -x "$NEWTMP/workbuddy" ] || die "新客户端缺少可执行文件 workbuddy"

  if command -v ldd >/dev/null 2>&1; then
    local miss
    miss="$(ldd "$NEWTMP/workbuddy" 2>/dev/null | grep 'not found' || true)"
    if [ -n "$miss" ]; then
      die "新客户端缺少运行时库：$(printf '%s' "$miss" | tr '\n' ' ')。镜像依赖未覆盖该版本，请重建镜像补齐依赖（现有客户端未改动）"
    fi
  fi

  printf 'CLIENT_VERSION=%s\nCLIENT_SHA256=%s\nCLIENT_PLATFORM=%s\nCLIENT_SOURCE=%s\nCLIENT_URL=%s\nBUILT_AT=%s\n' \
    "$VER" "$actual" "$arch" "hot-upgrade" "$URL" "$(date -u +%FT%TZ)" > "$NEWTMP/client.env"

  local newreal prev_target prev_ver
  newreal="$OVL/v$VER"
  prev_target=""
  prev_ver=""
  # 只有当前确实在用 overlay 时才保留上一版本；否则回滚目标是镜像内置版本
  if [ "$ACTIVE_SOURCE" = "overlay" ] && [ -n "${CUR:-}" ]; then
    prev_target="$CUR"
    prev_ver="$(overlay_version_dir "$CUR")"
  fi

  rm -rf "$newreal"
  mv "$NEWTMP" "$newreal" || die "安装新客户端目录失败"
  if [ -n "$prev_target" ]; then
    ln -sfn "$prev_target" "$OVL/prev.tmp"
    mv -Tf "$OVL/prev.tmp" "$OVL/prev"
  else
    rm -f "$OVL/prev" "$OVL/prev.tmp"
  fi
  ln -sfn "v$VER" "$OVL/current.tmp"
  mv -Tf "$OVL/current.tmp" "$OVL/current"

  # 清理不再使用的旧版本目录（保留当前 + 上一版本）
  local d b
  for d in "$OVL"/v*; do
    [ -d "$d" ] || continue
    b="$(basename "$d")"
    [ "$b" = "v$VER" ] && continue
    [ -n "$prev_target" ] && [ "$b" = "$prev_target" ] && continue
    rm -rf "$d" 2>/dev/null || true
  done
  rm -rf "$STAGE" "$DEB" 2>/dev/null || true
  rm -rf "$OVL/.tmp" 2>/dev/null || true
  trap - EXIT

  log "已切换到 v${VER}；重启容器后生效"
  printf 'RESULT=upgraded\nNEW_VERSION=%s\nNEW_SOURCE=overlay\nPREV_VERSION=%s\nPREV_SOURCE=%s\n' \
    "$VER" "$prev_ver" "$([ -n "$prev_target" ] && echo overlay || echo image)"
}

cmd_rollback() {
  mkdir -p "$OVL" 2>/dev/null || true
  compute_active
  local cur prev old_ver prev_ver rolled
  cur="$(link_target "$OVL/current")"
  if [ -z "$cur" ]; then
    log "当前没有可回滚的热升级 overlay（使用 ${ACTIVE_SOURCE} 版本 ${ACTIVE_VERSION:-未知}）"
    printf 'RESULT=noop\nACTIVE_SOURCE=%s\nACTIVE_VERSION=%s\n' "$ACTIVE_SOURCE" "$ACTIVE_VERSION"
    return 0
  fi
  old_ver="$(overlay_version_dir "$cur")"
  prev="$(link_target "$OVL/prev")"
  rolled=""
  if [ -n "$prev" ] && [ "$prev" != "$cur" ]; then
    prev_ver="$(overlay_version_dir "$prev")"
    ln -sfn "$prev" "$OVL/current.tmp"
    mv -Tf "$OVL/current.tmp" "$OVL/current"
    rm -f "$OVL/prev" "$OVL/prev.tmp"
    rm -rf "$OVL/$cur"
    rolled="$prev"
  else
    prev_ver=""
    rm -f "$OVL/current" "$OVL/current.tmp" "$OVL/prev" "$OVL/prev.tmp"
    rm -rf "$OVL/$cur"
  fi
  # 清理其它版本目录
  local d b
  for d in "$OVL"/v*; do
    [ -d "$d" ] || continue
    b="$(basename "$d")"
    [ -n "$rolled" ] && [ "$b" = "$rolled" ] && continue
    rm -rf "$d" 2>/dev/null || true
  done
  compute_active
  # 回滚到的 overlay 若不高于镜像内置版本，入口不会使用它：顺手清掉，保持目录干净
  if [ "$ACTIVE_SOURCE" != "overlay" ] && [ -n "$rolled" ]; then
    rm -f "$OVL/current" "$OVL/current.tmp"
    rm -rf "$OVL/$rolled"
    compute_active
  fi
  log "已回滚：${old_ver:-未知} → ${ACTIVE_VERSION:-未知}（${ACTIVE_SOURCE}）；重启容器后生效"
  printf 'RESULT=rolledback\nACTIVE_SOURCE=%s\nACTIVE_VERSION=%s\nOLD_VERSION=%s\n' \
    "$ACTIVE_SOURCE" "$ACTIVE_VERSION" "$old_ver"
}

cmd="${1:-status}"
case "$cmd" in
  upgrade)  cmd_upgrade ;;
  rollback) cmd_rollback ;;
  status)   cmd_status ;;
  -h|--help|help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "未知动作：$cmd（可用：upgrade | rollback | status）" ;;
esac
