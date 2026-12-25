#!/usr/bin/env bash
# ------------------------------------------------------------
# 宿主机：升级 WorkBuddy 客户端（v1.3.0+）
#
#   bash scripts/upgrade-client.sh --check      只读：当前版本 vs 官方最新
#   bash scripts/upgrade-client.sh --hot        热升级：容器内下载/校验/解包 → 重启 → 失败自动回滚（推荐，约 1~3 分钟）
#   bash scripts/upgrade-client.sh --rollback   回滚最近一次热升级（回上一 overlay 或镜像内置）
#   bash scripts/upgrade-client.sh --rebuild    重建镜像升级（默认；跟随官方最新，约 10~15 分钟）
#   bash scripts/upgrade-client.sh --rebuild --pin-url URL --pin-sha256 HASH
#                                               重建并钉死某个官方 deb（成对；等同 build args）
#
# 环境变量：
#   CONTAINER=workbuddy-client   容器名（多实例时改它或 .env CONTAINER_NAME）
#   UPDATE_API=...               官方更新接口（默认 copilot.tencent.com）
#
# 说明：
#   · --hot 把新客户端解到 app/ 卷（/opt/wb/app-overlay），不动镜像、不动 home/ 登录态；
#     需要 compose 已包含 app 卷挂载（v1.3.0+），否则只在当前容器内有效，重建容器后丢失。
#   · --rebuild 需要在「含 docker-compose.yml 的部署目录」运行；
#     跟随最新时自动带 WB_CACHE_BUST（否则客户端层会命中旧缓存）。
#   · 应用内「检查更新」在 Linux 容器里不生效，不要依赖。
# ------------------------------------------------------------
set -Eeuo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="${CONTAINER:-workbuddy-client}"
API="${UPDATE_API:-}"
ACTION="rebuild"
PIN_URL=""
PIN_SHA=""

log() { echo "[upgrade] $*"; }
die() { echo "[upgrade] 错误：$*" >&2; exit 1; }

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --check) ACTION="check"; shift ;;
    --hot) ACTION="hot"; shift ;;
    --rollback) ACTION="rollback"; shift ;;
    --rebuild) ACTION="rebuild"; shift ;;
    --pin-url) PIN_URL="${2:-}"; shift 2 ;;
    --pin-url=*) PIN_URL="${1#*=}"; shift ;;
    --pin-sha256) PIN_SHA="${2:-}"; shift 2 ;;
    --pin-sha256=*) PIN_SHA="${1#*=}"; shift ;;
    -h|--help|help) usage; exit 0 ;;
    *) die "未知参数：$1（bash scripts/upgrade-client.sh --help 看用法）" ;;
  esac
done
if [ -z "$PIN_URL" ] && [ -n "${DEB_URL:-}" ]; then PIN_URL="$DEB_URL"; fi
if [ -z "$PIN_SHA" ] && [ -n "${DEB_SHA256:-}" ]; then PIN_SHA="$DEB_SHA256"; fi

need_docker() {
  command -v docker >/dev/null 2>&1 || die "本机没有 docker 命令；请在 NAS 上运行本脚本，或到容器内手工执行 /opt/wb/bootstrap/upgrade-client-inner.sh"
}
container_running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || true)" = "true" ]
}
container_exists() {
  docker inspect "$NAME" >/dev/null 2>&1
}
container_arch() {
  local m
  m="$(docker exec "$NAME" uname -m 2>/dev/null || uname -m)"
  case "$m" in aarch64|arm64) printf 'arm64' ;; *) printf 'x64' ;; esac
}
# 读容器 state/app-current.env 的某个字段（去掉引号）
state_field() { # <FIELD>
  docker exec "$NAME" bash -c '
    f=/opt/wb/state/app-current.env
    [ -f "$f" ] || exit 0
    k="$1"
    sed -n "s/^${k}=//p" "$f" 2>/dev/null | head -1 | tr -d "\047\""
  ' _ "$1" 2>/dev/null || true
}
image_version() {
  docker exec "$NAME" bash -c '
    f=/opt/wb/meta/client.env
    [ -f "$f" ] || exit 0
    sed -n "s/^CLIENT_VERSION=//p" "$f" 2>/dev/null | head -1 | tr -d "\047\""
  ' 2>/dev/null || true
}
fetch_update_json() { # <url>
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 8 --connect-timeout 5 --retry 1 "$1" 2>/dev/null
  else
    docker exec "$NAME" curl -fsS --max-time 8 --connect-timeout 5 --retry 1 "$1" 2>/dev/null
  fi
}
api_latest() { # <x64|arm64>
  local a="$1" h api json=""
  api="$API"
  if [ -z "$api" ] && container_running; then
    api="$(docker exec "$NAME" printenv UPDATE_API 2>/dev/null || true)"
  fi
  api="${api:-https://copilot.tencent.com/v2/update}"
  for h in "$api" "https://www.workbuddy.cn/v2/update"; do
    json="$(fetch_update_json "$h?platform=workbuddy-linux-${a}-deb")" || json=""
    [ -n "$json" ] && break
  done
  [ -n "$json" ] || return 0
  printf '%s' "$json" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1
}
current_version() {
  local v
  v="$(state_field WORKBUDDY_APP_VERSION)"
  if [ -z "$v" ]; then v="$(image_version)"; fi
  printf '%s' "$v"
}
current_source() {
  local s
  s="$(state_field WORKBUDDY_APP_SOURCE)"
  [ -n "$s" ] || s="image"
  printf '%s' "$s"
}
print_versions() {
  local cur src img
  cur="$(current_version)"
  src="$(current_source)"
  img="$(state_field WORKBUDDY_IMAGE_VERSION)"
  [ -n "$img" ] || img="$(image_version)"
  log "当前客户端：${cur:-未知}（来源：${src}；镜像内置：${img:-未知}）"
}
print_diag() {
  log "容器最近日志："
  docker logs --tail 30 "$NAME" 2>&1 | sed 's/^/  /' || true
}

cmd_check() {
  need_docker
  container_exists || die "找不到容器 $NAME（多实例请设 CONTAINER=<名字>）"
  if ! container_running; then
    die "容器 $NAME 未运行：先 docker start $NAME（或 docker compose up -d）再检查"
  fi
  local cur src img latest a
  a="$(container_arch)"
  cur="$(current_version)"
  src="$(current_source)"
  img="$(state_field WORKBUDDY_IMAGE_VERSION)"; [ -n "$img" ] || img="$(image_version)"
  latest="$(api_latest "$a")"
  log "容器：$NAME（架构 $a）"
  log "当前：${cur:-未知}（来源：${src}；镜像内置：${img:-未知}）"
  if [ -n "$latest" ]; then
    log "官方最新：$latest"
    if [ -n "$cur" ] && [ "$latest" = "$cur" ]; then
      log "已是最新，无需升级。"
    else
      log "有更新：可热升级 bash scripts/upgrade-client.sh --hot，或重建镜像 bash scripts/upgrade-client.sh --rebuild"
    fi
  else
    log "拿不到官方最新版本（更新接口不可达）；当前版本见上。"
  fi
}

wait_ready() { # <expected_version> [timeout_sec]
  local expected="$1" timeout="${2:-90}" waited=0 ver
  while [ "$waited" -lt "$timeout" ]; do
    if container_running; then
      ver="$(state_field WORKBUDDY_APP_VERSION)"
      if [ "$ver" = "$expected" ] && docker exec "$NAME" bash -c '
          found=0
          for d in /proc/[0-9]*; do
            [ -r "$d/comm" ] || continue
            [ "$(cat "$d/comm" 2>/dev/null || true)" = "workbuddy" ] || continue
            [ "$(awk "{print \$3}" "$d/stat" 2>/dev/null || true)" = "Z" ] && continue
            found=1; break
          done
          [ "$found" = 1 ]
        ' 2>/dev/null; then
        return 0
      fi
    fi
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

# 重建后版本未知（可能在用 overlay）：只要求容器里 workbuddy 已起来且状态文件已写
wait_any_ready() { # [timeout_sec]
  local timeout="${1:-180}" waited=0 ver
  while [ "$waited" -lt "$timeout" ]; do
    if container_running; then
      ver="$(state_field WORKBUDDY_APP_VERSION)"
      if [ -n "$ver" ] && docker exec "$NAME" bash -c '
          found=0
          for d in /proc/[0-9]*; do
            [ -r "$d/comm" ] || continue
            [ "$(cat "$d/comm" 2>/dev/null || true)" = "workbuddy" ] || continue
            [ "$(awk "{print \$3}" "$d/stat" 2>/dev/null || true)" = "Z" ] && continue
            found=1; break
          done
          [ "$found" = 1 ]
        ' 2>/dev/null; then
        return 0
      fi
    fi
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

cmd_rollback() {
  need_docker
  container_running || die "容器 $NAME 未运行：先 docker compose up -d"
  docker exec "$NAME" test -f /opt/wb/bootstrap/upgrade-client-inner.sh 2>/dev/null || \
    die "容器内没有热升级脚本（镜像早于 v1.3.0）：请先更新部署包并重建镜像（--rebuild）"
  local out res newv
  out="$(docker exec -e APP_HOME=/opt/wb "$NAME" bash /opt/wb/bootstrap/upgrade-client-inner.sh rollback)" || \
    die "回滚脚本失败（现有文件未改动）"
  res="$(printf '%s\n' "$out" | sed -n 's/^RESULT=//p' | head -1)"
  newv="$(printf '%s\n' "$out" | sed -n 's/^ACTIVE_VERSION=//p' | head -1)"
  case "$res" in
    noop)
      log "没有可回滚的热升级；当前版本 ${newv:-未知}（$(current_source)）"
      return 0
      ;;
    rolledback) ;;
    *) die "回滚脚本返回异常：$out" ;;
  esac
  log "重启容器使 ${newv} 生效…"
  docker restart "$NAME" >/dev/null
  if wait_ready "$newv" 90; then
    print_versions
    log "回滚完成。"
  else
    print_versions
    print_diag
    die "回滚后容器未在 90 秒内就绪（workbuddy 进程或版本状态异常），请查看上方日志"
  fi
}

cmd_hot() {
  need_docker
  container_running || die "容器 $NAME 未运行：先 docker compose up -d"
  docker exec "$NAME" test -f /opt/wb/bootstrap/upgrade-client-inner.sh 2>/dev/null || \
    die "容器内没有热升级脚本（镜像早于 v1.3.0）：请先更新部署包并重建镜像（bash scripts/upgrade-client.sh --rebuild）"
  if ! docker inspect -f '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' "$NAME" 2>/dev/null | grep -qx '/opt/wb/app-overlay'; then
    log "警告：容器未挂载 app-overlay（compose 早于 v1.3.0？）。本次热升级只在当前容器内有效，重新创建容器后会丢失；建议同步更新 compose 的 app 卷。"
  fi
  local out res newv prev oldv
  oldv="$(current_version)"
  log "热升级：在容器内检查官方最新并下载校验…"
  out="$(docker exec -e APP_HOME=/opt/wb "$NAME" bash /opt/wb/bootstrap/upgrade-client-inner.sh upgrade)" || \
    die "热升级失败（现有客户端未改动；看上方日志）"
  res="$(printf '%s\n' "$out" | sed -n 's/^RESULT=//p' | head -1)"
  newv="$(printf '%s\n' "$out" | sed -n 's/^NEW_VERSION=//p' | head -1)"
  prev="$(printf '%s\n' "$out" | sed -n 's/^PREV_VERSION=//p' | head -1)"
  [ -n "$newv" ] || newv="$(printf '%s\n' "$out" | sed -n 's/^ACTIVE_VERSION=//p' | head -1)"
  case "$res" in
    noop)
      log "已是最新版本 ${newv:-未知}，未重启容器。"
      return 0
      ;;
    upgraded) ;;
    *) die "热升级脚本返回异常：$out" ;;
  esac
  log "新版本 ${newv} 已校验并切换，重启容器使其生效（登录态/数据不动）…"
  docker restart "$NAME" >/dev/null
  if wait_ready "$newv" 90; then
    print_versions
    log "热升级成功：${oldv:-未知} → ${newv}"
    return 0
  fi
  log "新版本 ${newv} 未在 90 秒内就绪，开始自动回滚…"
  print_diag
  local rb_out rb_res rb_v
  rb_out="$(docker exec -e APP_HOME=/opt/wb "$NAME" bash /opt/wb/bootstrap/upgrade-client-inner.sh rollback)" || \
    die "自动回滚失败，请立即人工处理：docker logs $NAME；容器内 /opt/wb/bootstrap/upgrade-client-inner.sh status"
  rb_res="$(printf '%s\n' "$rb_out" | sed -n 's/^RESULT=//p' | head -1)"
  rb_v="$(printf '%s\n' "$rb_out" | sed -n 's/^ACTIVE_VERSION=//p' | head -1)"
  if [ "$rb_res" = "noop" ] || [ -z "$rb_v" ]; then
    die "自动回滚未产生可用的回滚版本（RESULT=${rb_res:-?}）：请查看容器内 upgrade-client-inner.sh status"
  fi
  log "已切回 ${rb_v}，重启容器验证…"
  docker restart "$NAME" >/dev/null
  if wait_ready "$rb_v" 90; then
    print_versions
    log "已自动回滚到 ${rb_v}；本次热升级失败，请把上方日志/新版本号反馈排查。"
    exit 1
  fi
  print_diag
  die "自动回滚到 ${rb_v} 后仍未就绪，请查看 docker logs $NAME 与容器内 upgrade-client-inner.sh status"
}

cmd_rebuild() {
  need_docker
  if [ -n "$PIN_URL" ] || [ -n "$PIN_SHA" ]; then
    [ -n "$PIN_URL" ] && [ -n "$PIN_SHA" ] || die "--pin-url 与 --pin-sha256 必须成对提供"
    case "$PIN_URL" in https://*) ;; *) die "--pin-url 必须是 https 直链" ;; esac
  fi
  local compose=()
  if docker compose version >/dev/null 2>&1; then
    compose=(docker compose)
  elif command -v docker-compose >/dev/null 2>&1; then
    compose=(docker-compose)
  else
    die "找不到 docker compose（或 docker-compose）；请到极空间「容器 → 项目」里重建，或在有 CLI 的机器上运行"
  fi
  [ -f "$ROOT/docker-compose.yml" ] || die "找不到 $ROOT/docker-compose.yml；请在解压后的部署项目目录（scripts/ 的上一级）运行 --rebuild（源码仓库的 compose 在 docker/ 下，不适用于此脚本）"
  cd "$ROOT"

  local bust
  bust="$(date +%s)"
  local args=(build --build-arg "WB_CACHE_BUST=$bust")
  if [ -n "$PIN_URL" ]; then
    args+=(--build-arg "DEB_URL=$PIN_URL" --build-arg "DEB_SHA256=$PIN_SHA")
    log "重建镜像：钉死客户端（sha256 ${PIN_SHA:0:12}…）…"
  else
    log "重建镜像：跟随官方最新（WB_CACHE_BUST=$bust；约 10~15 分钟，依赖层命中缓存会更快）…"
  fi
  "${compose[@]}" "${args[@]}" || die "镜像构建失败（旧镜像与当前容器未受影响）"
  log "重启容器使用新镜像…"
  "${compose[@]}" up -d --force-recreate || die "docker compose up 失败；请查看 docker compose logs"
  log "等待容器就绪（最多 180 秒；首次启动/已登录会话通常 10~60 秒）…"
  if ! wait_any_ready 180; then
    print_versions
    print_diag
    die "重建后容器未在 180 秒内就绪（workbuddy 进程没有起来），请查看上方日志"
  fi
  print_versions
  local cur src latest a
  cur="$(current_version)"
  src="$(current_source)"
  if [ -n "$PIN_URL" ]; then
    log "重建升级完成（已钉死版本；元数据版本可能显示 pinned）。"
    return 0
  fi
  a="$(container_arch)"
  latest="$(api_latest "$a")"
  if [ -n "$latest" ]; then
    if [ "$src" = "image" ] && [ "$cur" != "$latest" ]; then
      die "容器已就绪，但镜像内置版本 ${cur:-未知} 仍不是官方最新 $latest；请检查构建日志是否命中了旧缓存（或官方接口变更）"
    fi
    log "重建升级完成：当前 ${cur:-未知}（来源：$src；官方最新：$latest）。"
  else
    log "重建升级完成：当前 ${cur:-未知}（来源：$src；官方最新查询失败，未比对）。"
  fi
  if [ "$src" = "overlay" ]; then
    log "提示：当前仍优先使用热升级 overlay ${cur}（高于镜像内置 $(state_field WORKBUDDY_IMAGE_VERSION)）；想改回镜像内置版本可运行 bash scripts/upgrade-client.sh --rollback"
  fi
}

case "$ACTION" in
  check)    cmd_check ;;
  hot)      cmd_hot ;;
  rollback) cmd_rollback ;;
  rebuild)  cmd_rebuild ;;
  *) die "未知动作：$ACTION" ;;
esac
