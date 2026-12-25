#!/usr/bin/env bash
# 构建 / 网络 / 环境体检（宿主机跑；有 docker 查端口与运行状态，没有也能跑网络项）
# 只读：不改任何文件；输出 [OK]/[!]/[X] 与可直接照抄的 build.args 建议行。
#   用法：bash scripts/doctor.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
if [ -f docker-compose.yml ]; then COMPOSE="docker-compose.yml"; elif [ -f docker/docker-compose.yml ]; then COMPOSE="docker/docker-compose.yml"; else COMPOSE=""; fi
okc=0; warnc=0; badc=0
ok(){ printf '  \033[32m[OK]\033[0m %s\n' "$*"; okc=$((okc+1)); }
warn(){ printf '  \033[33m[!]\033[0m %s\n' "$*"; warnc=$((warnc+1)); }
bad(){ printf '  \033[31m[X]\033[0m %s\n' "$*"; badc=$((badc+1)); }
have(){ command -v "$1" >/dev/null 2>&1; }
http_code(){ # $1=url [$2=timeout] [$3..=extra curl args]
  local u="$1" t="${2:-8}"; shift 2 2>/dev/null || true
  curl -s -o /dev/null -m "$t" -w '%{http_code}' "$@" "$u" 2>/dev/null || true
}

echo "=== WorkBuddy-docker 体检 $(date '+%F %T') ==="
echo "目录：$ROOT  架构：$(uname -m)  内核：$(uname -r)"

# ---------- 1 项目文件 ----------
echo; echo "[1/7] 项目文件"
if [ -f Dockerfile ] && [ -n "$COMPOSE" ]; then ok "Dockerfile / ${COMPOSE} 存在"; else bad "缺少 Dockerfile 或 docker-compose.yml（在项目根目录运行）"; fi
if grep -q '^ARG BASE_IMAGE' Dockerfile 2>/dev/null; then ok "Dockerfile 支持 BASE_IMAGE 覆盖（v1.1.1+）"; else bad "Dockerfile 没有 ARG BASE_IMAGE → 旧包，请换新部署包"; fi
base="$(sed -n 's/^[[:space:]]*BASE_IMAGE:[[:space:]]*"\([^"]*\)".*/\1/p' "$COMPOSE" 2>/dev/null | head -1)"
[ -z "$base" ] && base="$(sed -n 's/^ARG BASE_IMAGE=//p' Dockerfile 2>/dev/null | head -1)"
[ -n "$base" ] && ok "BASE_IMAGE = ${base}" || warn "读不到 BASE_IMAGE（按默认 debian:bookworm-slim 处理）"
apt_mirror="$(sed -n 's/^[[:space:]]*APT_MIRROR:[[:space:]]*"\([^"]*\)".*/\1/p' "$COMPOSE" 2>/dev/null | head -1)"
debs="$(ls docker/kasmvnc-cache/*.deb bootstrap/kasmvnc-cache/*.deb 2>/dev/null || true)"
if [ -n "$debs" ]; then ok "本地已有 KasmVNC 包缓存：$(echo "$debs" | wc -l | tr -d ' ') 个（无需下载）"; else warn "本地无 KasmVNC 包缓存（docker/kasmvnc-cache/*.deb）；需能从 GitHub/代理下载"; fi
if [ -f bootstrap/entrypoint.sh ] || [ -f docker/entrypoint.sh ]; then ok "bootstrap/docker 文件齐全"; else bad "缺 bootstrap/ 或 docker/（部署包不完整）"; fi

# ---------- 2 Docker / 资源 ----------
echo; echo "[2/7] Docker 与资源"
if have docker; then
  ok "docker：$(docker --version 2>/dev/null)"
  if docker compose version >/dev/null 2>&1; then ok "docker compose：$(docker compose version --short 2>/dev/null)"; else warn "docker compose v2 不可用（极空间/群晖用 GUI 项目即可；命令行需 compose 插件）"; fi
else
  warn "本机没有 docker CLI（NAS 图形界面部署可忽略；第 3–5 项的网络仍能反映构建源）"
fi
mem_mb=0
if [ -r /proc/meminfo ]; then mem_mb="$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)"; fi
if [ "$mem_mb" -gt 0 ]; then
  if [ "$mem_mb" -le 4096 ]; then warn "主机内存 ${mem_mb}MB（4G 级）：建议 memory 2g~2.5g + shm 512m + PERF_PROFILE=auto（会自动 lite）"; else ok "主机内存 ${mem_mb}MB"; fi
fi
avail_g="$(df -BG --output=avail "$ROOT" 2>/dev/null | tail -1 | tr -dc '0-9' || true)"
if [ -n "$avail_g" ]; then
  if [ "$avail_g" -lt 8 ]; then bad "项目目录可用磁盘仅 ${avail_g}GB（构建 + 拉基础镜像建议 ≥10GB）"; else ok "项目目录可用磁盘 ${avail_g}GB"; fi
fi
avail_shm="$(df -BG --output=avail /dev/shm 2>/dev/null | tail -1 | tr -dc '0-9' || true)"
if [ -n "$avail_shm" ] && [ "$avail_shm" -lt 1 ]; then warn "/dev/shm 可用 ${avail_shm}GB；容器已配 shm_size，忽略即可"; fi

# ---------- 3 基础镜像源 ----------
probe_image(){ # $1=image ref；返回 0=可达
  local ref="$1" host repo tag last code
  ref="${ref%%@*}"
  last="${ref##*/}"
  if [[ "$last" == *:* ]]; then tag="${last##*:}"; ref="${ref%:"$tag"}"; else tag="bookworm-slim"; fi
  if [[ "$ref" == */* ]]; then host="${ref%%/*}"; repo="${ref#*/}"; else host="registry-1.docker.io"; repo="library/$ref"; fi
  case "$host" in docker.io|registry-1.docker.io|index.docker.io) host="registry-1.docker.io" ;; esac
  code="$(http_code "https://${host}/v2/${repo}/manifests/${tag}" 8 -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json')"
  case "$code" in 200|401|302) return 0 ;; *) printf '    （HTTP %s）\n' "${code:-000}" >&2; return 1 ;; esac
}
echo; echo "[3/7] 构建源网络"
if probe_image "${base:-debian:bookworm-slim}"; then
  ok "基础镜像注册表可达：${base:-debian:bookworm-slim}"
else
  bad "基础镜像注册表不可达：${base:-debian:bookworm-slim}"
  found=""; for cand in \
    "docker.m.daocloud.io/library/debian:bookworm-slim" \
    "docker.1ms.run/library/debian:bookworm-slim" \
    "dockerproxy.net/library/debian:bookworm-slim" \
    "docker.xuanyuan.me/library/debian:bookworm-slim" \
    "hub.rat.dev/library/debian:bookworm-slim" \
    "dockerpull.org/library/debian:bookworm-slim"; do
    if probe_image "$cand" 2>/dev/null; then printf '    · 可用镜像源：%s\n' "$cand"; [ -z "$found" ] && found="$cand"; fi
  done
  if [ -n "$found" ]; then
    echo "  → 修复：docker-compose.yml 的 build.args 改成："
    echo "        BASE_IMAGE: \"${found}\""
  else
    echo "  → 当前网络到常见镜像源均不可达：换网络，或先给 Docker 配代理/镜像加速，再跑本脚本"
  fi
fi
# apt
if [ -n "$apt_mirror" ]; then
  if [ "$(http_code "${apt_mirror%/}/debian/dists/bookworm/Release" 8)" = "200" ]; then
    ok "APT_MIRROR 可达：${apt_mirror}"
  else
    bad "APT_MIRROR 不可达：${apt_mirror}"
    for m in "http://mirrors.aliyun.com" "http://mirrors.tuna.tsinghua.edu.cn" "http://mirrors.ustc.edu.cn" "http://mirrors.cloud.tencent.com"; do
      if [ "$(http_code "${m}/debian/dists/bookworm/Release" 8)" = "200" ]; then echo "  → 修复：build.args 里设 APT_MIRROR: \"${m}\""; break; fi
    done
  fi
else
  # APT_MIRROR 留空 = 用官方 deb.debian.org（不是默认；Dockerfile/compose 默认是国内阿里云）
  if [ "$(http_code "http://deb.debian.org/debian/dists/bookworm/Release" 8)" = "200" ]; then ok "Debian apt 源可达：deb.debian.org（当前设了 APT_MIRROR=\"\"）"; else
    bad "Debian apt 官方源不可达：deb.debian.org"
    for m in "http://mirrors.aliyun.com" "http://mirrors.tuna.tsinghua.edu.cn" "http://mirrors.ustc.edu.cn"; do
      if [ "$(http_code "${m}/debian/dists/bookworm/Release" 8)" = "200" ]; then
        echo "  → 修复：build.args 里设 APT_MIRROR: \"${m}\""; break
      fi
    done
  fi
fi
# WorkBuddy 更新/下载
arch="x64"; case "$(uname -m)" in aarch64|arm64) arch="arm64" ;; esac
api="$(curl -fsS -m 8 "https://copilot.tencent.com/v2/update?platform=workbuddy-linux-${arch}-deb" 2>/dev/null || true)"
latest="$(printf '%s' "$api" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)"
if [ -n "$latest" ]; then ok "官方更新接口可达：最新客户端 ${latest}"; else warn "更新接口不可达（copilot.tencent.com）；若构建期取最新版失败，可在 build.args 里用 DEB_URL+DEB_SHA256 钉死可用包"; fi
if [ "$(http_code "https://download.codebuddy.cn/" 8)" != "000" ]; then ok "download.codebuddy.cn 可达"; else warn "download.codebuddy.cn 不可达（若上一步也不通，构建会失败；检查网络/代理）"; fi
# KasmVNC
kasm_ok=0
if [ -n "$debs" ]; then kasm_ok=1
else
  v="$(sed -n 's/^[[:space:]]*KASM_VERSION:[[:space:]]*"\([^"]*\)".*/\1/p' "$COMPOSE" 2>/dev/null | head -1)"; v="${v:-1.5.2}"
  a="amd64"; [ "$arch" = "arm64" ] && a="arm64"
  off="https://github.com/kasmtech/KasmVNC/releases/download/v${v}/kasmvncserver_debian_bookworm_${v}_${a}.deb"
  mirrors="$(sed -n 's/^[[:space:]]*KASM_GH_MIRRORS:[[:space:]]*"\([^"]*\)".*/\1/p' "$COMPOSE" 2>/dev/null | head -1)"
  IFS=',' read -ra ms <<< "${mirrors-https://ghfast.top/,https://gh-proxy.com/,https://ghproxy.net/}"
  unset IFS
  # 与 Dockerfile 顺序一致：先代理，再官方直连
  for m in "${ms[@]}"; do
    [ -n "$m" ] || continue
    c="$(curl -s -o /dev/null -L -m 10 -w '%{http_code}' -r 0-0 "${m}${off}" 2>/dev/null || true)"
    case "$c" in 206|200) ok "KasmVNC 可经代理下载：${m}"; kasm_ok=1; break ;; esac
  done
  if [ "$kasm_ok" = "0" ]; then
    if [ "$(curl -s -o /dev/null -L -m 10 -w '%{http_code}' -r 0-0 "$off" 2>/dev/null)" = "206" ] || [ "$(curl -s -o /dev/null -L -m 10 -w '%{http_code}' -I "$off" 2>/dev/null)" = "200" ]; then
      ok "KasmVNC 官方直连可达（v${v} ${a}；当前代理都不通）"; kasm_ok=1
    fi
  fi
  if [ "$kasm_ok" = "0" ]; then
    bad "KasmVNC 官方与代理均不可达（v${v} ${a}）"
    echo "  → 修复：把 kasmvncserver_debian_bookworm_${v}_${a}.deb 放到 docker/kasmvnc-cache/ 或 bootstrap/kasmvnc-cache/（并核对 KASM_SHA256），或在 KASM_URL 填可达地址"
  fi
fi

# ---------- 4 端口 ----------
echo; echo "[4/7] 端口占用（23880 / 23881）"
if have ss; then
  for p in 23880 23881 80 443; do
    line="$(ss -ltn 2>/dev/null | awk -v p=":$p" '$4 ~ p"$" {print $4}' | head -1 || true)"
    if [ -n "$line" ]; then
      if [ "$p" = "23880" ] || [ "$p" = "23881" ]; then warn "端口 ${p} 已被监听（${line}）→ 若容器正在运行属正常；否则在 compose 改 ports 左边与 *_PUBLIC_PORT"; else :; fi
    fi
  done
  [ -z "$(ss -ltn 2>/dev/null | awk '$4 ~ /:23880$/ {print $4}' | head -1)" ] && ok "端口 23880 空闲（或容器未运行）"
else
  warn "没有 ss 命令，跳过端口占用检查（用 netstat -ltn 或 NAS 界面看）"
fi

# ---------- 5 数据目录 ----------
echo; echo "[5/7] 数据目录与凭据"
for d in state home workspace inbox logs; do
  if [ -d "$d" ]; then ok "目录 $d 存在"; else warn "目录 $d 不存在（首次启动会创建）"; fi
done
if [ -s state/vnc-password.txt ]; then ok "state/vnc-password.txt 已存在（$(wc -c < state/vnc-password.txt | tr -d ' ') 字节，权限 $(stat -c %a state/vnc-password.txt 2>/dev/null || echo '?')）"; else warn "state/vnc-password.txt 尚未生成（首次启动生成；权限应为 600）"; fi
if [ -s state/upload-token.txt ]; then ok "state/upload-token.txt 已存在（$(wc -c < state/upload-token.txt | tr -d ' ') 字节）"; else warn "state/upload-token.txt 尚未生成（默认 UPLOAD_AUTH=off 不需要 token；设 on 时首次启动生成）"; fi
if [ -d home/.workbuddy ]; then
  if grep -q '"longscroll"' home/.workbuddy/mcp.json 2>/dev/null; then ok "长卷 MCP 已配置（home/.workbuddy/mcp.json）"; else warn "长卷 MCP 尚未配置（LONGSCROLL_MCP=on 时启动自动写）"; fi
else
  warn "home/.workbuddy 还不存在（首次启动登录后生成）"
fi

# ---------- 6 容器状态 ----------
echo; echo "[6/7] 容器运行状态"
if have docker && docker inspect workbuddy-client >/dev/null 2>&1; then
  st="$(docker inspect -f '{{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' workbuddy-client 2>/dev/null)"
  ok "workbuddy-client：${st}"
  img="$(docker inspect -f '{{.Config.Image}}' workbuddy-client 2>/dev/null)"
  echo "  镜像：${img}"
  case "$st" in *unhealthy*) bad "健康检查失败 → docker logs --tail 80 workbuddy-client；或 docker exec workbuddy-client bash /opt/wb/bootstrap/selfcheck.sh（v1.2.0+）";; esac
else
  warn "未发现容器 workbuddy-client（未部署/未启动/容器名不同则忽略）"
fi

# ---------- 7 总结 ----------
echo; echo "[7/7] 总结"
echo "  通过 ${okc} · 警告 ${warnc} · 失败 ${badc}"
if [ "$badc" -gt 0 ]; then
  echo "  有失败项：按上面每条的「→ 修复」处理后再构建；构建日志：docker compose build（或 NAS 界面构建）"
  exit 1
fi
echo "  没有阻塞项；可构建：docker compose build && docker compose up -d（升级客户端：bash scripts/upgrade-client.sh --hot 或 --rebuild）"
exit 0
