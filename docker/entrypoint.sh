#!/usr/bin/env bash
# ------------------------------------------------------------
# WorkBuddy 官方 Linux 客户端 · 容器入口
#
# 镜像构建时已装好：依赖、KasmVNC、官方客户端、浏览器包装、桌面项
# 每次启动：选择客户端（热升级 overlay 优先于镜像内置）→ 预置技能/默认工作空间/长卷 MCP → 上传服务（带 token）
#           → 密码（持久化，不打印）→ DBus + fcitx5 → KasmVNC 桌面 → 守护 Xvnc 存活
#           收到 SIGTERM 时优雅关闭会话并清锁（避免下次启动卡住）
#
# 环境变量（都有默认值）：
#   VNC_USER            登录用户名，默认 root（可改成任意名字）
#   VNC_PASSWORD        访问密码（KasmVNC 要求至少 6 字节，不能含冒号/换行）；留空则用 state/vnc-password.txt；
#                       文件也没有则首次随机生成并写入（不打印日志）；过短的配置会被忽略并回退，避免 KasmVNC 卡在交互提示
#   VNC_PASSWORD_FILE   可选：从文件读取密码（优先于 VNC_PASSWORD；同样要求至少 6 字节、不含冒号/换行）
#   RESOLUTION          自适应模式的初始分辨率，默认 1440x900
#   FIXED_RESOLUTION    非空则固定该分辨率、不跟随浏览器窗口（例 1280x800）
#   PERF_PROFILE        性能档位 lite | balanced | quality，默认 balanced
#                         lite     画质 2~6 / 15fps / 编码线程 1
#                         balanced 画质 3~8 / 20fps / 编码线程 2
#                         quality  画质 4~8 / 24fps / 编码线程 auto
#
#   KASM_PORT           容器内 KasmVNC 端口，默认 8444（别改）
#   UPLOAD_PORT         容器内上传页端口，默认 6082（别改）
#   DESKTOP_PUBLIC_PORT 浏览器访问的桌面端口，默认 23880（用于打印地址/上传页跳转）
#   DESKTOP_PUBLIC_URL  可选：桌面完整 URL（反代后如 https://nas.example.com/），上传页「去桌面」用它
#   UPLOAD_PUBLIC_PORT  浏览器访问的上传页端口，默认 23881；设 none 则不注入按钮、不打提示
#   UPLOAD_PUBLIC_URL   可选：上传页完整 URL（反代路径前缀），注入按钮「传文件」用它
#   UPLOAD_AUTH         上传页鉴权，默认 off：不要求 token、按钮不带 token（仅限可信内网；任何能访问上传端口的人可读写文件）
#                       设 on 启用 token 鉴权（桌面按钮自动带；公网/反代建议 on）
#   UPLOAD_TOKEN        上传页 token（仅 UPLOAD_AUTH=on 时使用）；留空则复用/首次生成 state/upload-token.txt
#   LONGSCROLL_MCP      默认 on：把长卷 MCP 合并写入 ~/.workbuddy/mcp.json；off 关闭
#   CHECK_CLIENT_UPDATE 默认 on：启动后台查官方更新接口，有新版本仅日志提示（不自动下载）
#   UPDATE_API          官方更新接口，默认 copilot.tencent.com（失败回退 www.workbuddy.cn）
#   APP_READONLY=on     尝试把镜像内客户端目录设为只读（root 下权限位不限制写入，仅作提示；升级用 scripts/upgrade-client.sh）
# ------------------------------------------------------------
set -Eeuo pipefail

APP_HOME="${APP_HOME:-/opt/wb}"
UPDATE_API="${UPDATE_API:-https://copilot.tencent.com/v2/update}"

RESOLUTION="${RESOLUTION:-1920x1080}"            # 自适应模式的初始尺寸
FIXED_RESOLUTION="${FIXED_RESOLUTION:-}"        # 非空则固定该尺寸、不再跟随窗口（例：2560x1440）
KASM_PORT="${KASM_PORT:-8444}"
UPLOAD_PORT="${UPLOAD_PORT:-6082}"
PERF_PROFILE="${PERF_PROFILE:-auto}"        # auto | lite | balanced | quality
DESKTOP_PUBLIC_PORT="${DESKTOP_PUBLIC_PORT:-23880}"
DESKTOP_PUBLIC_URL="${DESKTOP_PUBLIC_URL:-}"
UPLOAD_PUBLIC_PORT="${UPLOAD_PUBLIC_PORT:-23881}"
UPLOAD_PUBLIC_URL="${UPLOAD_PUBLIC_URL:-}"
# none/off/0 = 不发布上传端口：不注入按钮、不打提示（文件走 SMB 收件箱）
case "$UPLOAD_PUBLIC_PORT" in
  none|off|0|"") UPLOAD_UI_DISABLED=1 ;;
  *) UPLOAD_UI_DISABLED=0 ;;
esac
VNC_USER="${VNC_USER:-root}"              # 登录用户名（Basic 认证），默认 root
VNC_PASSWORD="${VNC_PASSWORD:-}"
VNC_PASSWORD_FILE="${VNC_PASSWORD_FILE:-}"
UPLOAD_TOKEN="${UPLOAD_TOKEN:-}"
UPLOAD_AUTH="${UPLOAD_AUTH:-off}"
case "$UPLOAD_AUTH" in
  off|OFF|0|false|FALSE|no|NO|none|NONE) UPLOAD_AUTH_ENABLED=0; UPLOAD_AUTH="off" ;;
  *) UPLOAD_AUTH_ENABLED=1; UPLOAD_AUTH="on" ;;
esac
LONGSCROLL_MCP="${LONGSCROLL_MCP:-on}"
CHECK_CLIENT_UPDATE="${CHECK_CLIENT_UPDATE:-on}"

export APP_HOME DISPLAY=:1 HOME="$APP_HOME/home"
export XDG_RUNTIME_DIR="$APP_HOME/run"
export TMPDIR="$APP_HOME/state/tmp"

log() { echo "[$(date +%H:%M:%S)] $*"; }
die() { log "错误：$*"; exit 1; }

mkdir -p "$APP_HOME"/{home,run,logs,state,inbox,workspace} "$TMPDIR" "$HOME/.workbuddy/app"
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
chmod 700 "$TMPDIR" 2>/dev/null || true

# 共享目录组权限（给 NAS 共享文件夹的普通用户读写用；compose environment PGID: "1000"）：
# 不改进程 uid（仍是 root），只用 setgid + g+rwX + umask 0002 让新建文件属组继承且组可写。
if [ -n "${PGID:-}" ]; then
  umask 0002
  for d in "$APP_HOME/workspace" "$APP_HOME/inbox"; do
    chgrp -R "$PGID" "$d" 2>/dev/null || true
    chmod -R g+rwX "$d" 2>/dev/null || true
    find "$d" -type d -exec chmod g+s {} + 2>/dev/null || true
  done
  log "共享目录组：gid=${PGID}（组可写 + setgid + umask 0002；新文件属组继承）"
fi

# ---------- 1) 预构建镜像自检 ----------
for bin in kasmvncserver kasmvncpasswd node curl; do
  command -v "$bin" >/dev/null 2>&1 || die "镜像缺少 $bin；这是预构建镜像，请用项目 Dockerfile 重新构建（docker compose build）"
done

# ---------- 1.5) 选择客户端：热升级 overlay（app-overlay/current）严格高于镜像内置才生效 ----------
IMAGE_META="$APP_HOME/meta/client.env"
[ -f "$IMAGE_META" ] || IMAGE_META="/opt/wb/meta/client.env"
IMAGE_VERSION="$(sed -n 's/^CLIENT_VERSION=//p' "$IMAGE_META" 2>/dev/null | head -1 || true)"
OVERLAY_ROOT="$APP_HOME/app-overlay"
version_gt() { # <a> <b>：a 是否严格高于 b（版本号用 sort -V 比较）
  [ -n "${1:-}" ] && [ -n "${2:-}" ] && [ "$1" != "$2" ] && \
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}
WORKBUDDY_APP_DIR="$APP_HOME/app"
WORKBUDDY_META_FILE="$IMAGE_META"
WORKBUDDY_APP_SOURCE="image"
WORKBUDDY_APP_VERSION="$IMAGE_VERSION"
if [ -e "$OVERLAY_ROOT/current" ]; then
  OV_DIR="$(readlink -f "$OVERLAY_ROOT/current" 2>/dev/null || true)"
  case "$OV_DIR" in
    "$OVERLAY_ROOT"/*)
      if [ -x "$OV_DIR/workbuddy" ] && [ -f "$OV_DIR/client.env" ]; then
        OV_VER="$(sed -n 's/^CLIENT_VERSION=//p' "$OV_DIR/client.env" 2>/dev/null | head -1 || true)"
        if [ -n "$OV_VER" ] && { [ -z "$IMAGE_VERSION" ] || version_gt "$OV_VER" "$IMAGE_VERSION"; }; then
          WORKBUDDY_APP_DIR="$OV_DIR"
          WORKBUDDY_META_FILE="$OV_DIR/client.env"
          WORKBUDDY_APP_SOURCE="overlay"
          WORKBUDDY_APP_VERSION="$OV_VER"
        else
          log "检测到热升级目录（${OV_VER:-未知}），但不高于镜像内置（${IMAGE_VERSION:-未知}），使用镜像内置客户端"
        fi
      else
        log "警告：热升级目录不完整（$OV_DIR），忽略并使用镜像内置客户端"
      fi
      ;;
    *) log "警告：热升级链接指向 app-overlay 之外（${OV_DIR:-空}），忽略" ;;
  esac
fi
[ -x "$WORKBUDDY_APP_DIR/workbuddy" ] || die "找不到 WorkBuddy 客户端（$WORKBUDDY_APP_DIR/workbuddy）：镜像或热升级目录不可用，请重建（DEB_URL/DEB_SHA256 是构建参数，不是运行环境变量）"
if [ -n "$WORKBUDDY_APP_VERSION" ]; then
  if [ "$WORKBUDDY_APP_SOURCE" = "overlay" ]; then
    log "客户端版本：${WORKBUDDY_APP_VERSION}（热升级 ${WORKBUDDY_APP_DIR}；镜像内置 ${IMAGE_VERSION:-未知}）"
  else
    log "客户端版本：${WORKBUDDY_APP_VERSION}（镜像内 ${WORKBUDDY_META_FILE}）"
  fi
fi
# 记录本次实际使用的客户端，供自动签到/CLI/状态页/selfcheck 读取
state_quote() { printf '%s' "$1" | tr -d "'\n"; }
mkdir -p "$APP_HOME/state"
{
  printf "WORKBUDDY_APP_DIR='%s'\n" "$(state_quote "$WORKBUDDY_APP_DIR")"
  printf "WORKBUDDY_APP_SOURCE='%s'\n" "$(state_quote "$WORKBUDDY_APP_SOURCE")"
  printf "WORKBUDDY_APP_VERSION='%s'\n" "$(state_quote "$WORKBUDDY_APP_VERSION")"
  printf "WORKBUDDY_META_FILE='%s'\n" "$(state_quote "$WORKBUDDY_META_FILE")"
  printf "WORKBUDDY_IMAGE_VERSION='%s'\n" "$(state_quote "$IMAGE_VERSION")"
} > "$APP_HOME/state/app-current.env.tmp"
mv -f "$APP_HOME/state/app-current.env.tmp" "$APP_HOME/state/app-current.env"
chmod 600 "$APP_HOME/state/app-current.env" 2>/dev/null || true
export WORKBUDDY_APP_DIR WORKBUDDY_APP_SOURCE WORKBUDDY_APP_VERSION WORKBUDDY_META_FILE WORKBUDDY_IMAGE_VERSION

# 可选：把客户端程序设为只读（root 有 CAP_DAC_OVERRIDE，chmod 挡不住写入；仅作提示，勿当安全边界）
if [ "${APP_READONLY:-off}" = "on" ] && [ -d "$APP_HOME/app" ]; then
  chmod -R a-w "$APP_HOME/app" 2>/dev/null || true
  log "已尝试把客户端目录设为只读（APP_READONLY=on；root 下无效，升级用 scripts/upgrade-client.sh --hot 或 --rebuild）"
fi

# ---------- 2) DBus 会话 + 中文输入法 ----------
# fcitx5 依赖 DBus：没有会话总线时进程能起，但候选框永远不出
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
  if command -v dbus-launch >/dev/null; then
    eval "$(dbus-launch --sh-syntax)"
    export DBUS_SESSION_BUS_ADDRESS
    log "DBus 会话：$DBUS_SESSION_BUS_ADDRESS"
  else
    log "警告：缺 dbus-launch，中文输入法将不可用"
  fi
fi
export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx SDL_IM_MODULE=fcitx
mkdir -p "$HOME/.config/fcitx5"
if [ ! -f "$HOME/.config/fcitx5/profile" ] && [ -f "$APP_HOME/bootstrap/fcitx5-profile" ]; then
  cp "$APP_HOME/bootstrap/fcitx5-profile" "$HOME/.config/fcitx5/profile"
fi

# ---------- 3) 浏览器回调 / 目录 / 技能 / 默认工作空间 / 长卷 MCP ----------
export BROWSER=/usr/local/bin/wb-chromium
command -v xdg-mime >/dev/null && xdg-mime default workbuddy.desktop x-scheme-handler/workbuddy 2>/dev/null || true

ln -sfn "$APP_HOME/inbox" "$HOME/收件箱"
ln -sfn "$APP_HOME/workspace" "$HOME/工作空间"
mkdir -p "$APP_HOME/workspace/.longscroll"
ln -sfn "$APP_HOME/workspace/.longscroll" "$APP_HOME/workspace/长卷"

# WorkBuddy 技能：长卷 LongScroll（数据落在 $APP_HOME/workspace/.longscroll）
if [ -d "$APP_HOME/bootstrap/longscroll" ]; then
  mkdir -p "$HOME/.workbuddy/skills"
  ln -sfn "$APP_HOME/bootstrap/longscroll" "$HOME/.workbuddy/skills/longscroll"
  log "已安装 WorkBuddy Skill：longscroll（长卷）→ $HOME/.workbuddy/skills/longscroll"
fi

# 默认工作空间：默认回退是 $HOME/WorkBuddy；首次预置为 $APP_HOME/workspace（已有值不覆盖，文件损坏不写）
ensure_default_workspace() {
  node -e '
    const fs=require("fs"), path=require("path");
    const f=process.argv[1], ws=process.argv[2];
    let o={};
    if (fs.existsSync(f)) { try { o=JSON.parse(fs.readFileSync(f,"utf8")); } catch(e) { process.exit(2); } }
    if (!o || typeof o!=="object" || Array.isArray(o)) process.exit(2);
    if (typeof o.defaultWorkspacePath==="string" && o.defaultWorkspacePath.trim()) { console.log("KEEP"); process.exit(0); }
    o.defaultWorkspacePath=ws;
    fs.mkdirSync(path.dirname(f),{recursive:true});
    fs.writeFileSync(f, JSON.stringify(o,null,2)+"\n");
    console.log("SET");
  ' "$HOME/.workbuddy/app/app-config.json" "$APP_HOME/workspace" 2>/dev/null || true
}
case "$(ensure_default_workspace)" in
  SET) log "已把默认工作空间设为：$APP_HOME/workspace（界面「系统设置」可改；已有值不覆盖）" ;;
esac

# 崩溃报告目录预建（避免首次崩溃写不进）
mkdir -p "$HOME/.workbuddy/app/Crashpad" 2>/dev/null || true

# 长卷 MCP：合并写入 ~/.workbuddy/mcp.json（已有 mcpServers.longscroll 或非法 JSON 时不覆盖）
if [ "$LONGSCROLL_MCP" != "off" ] && [ -f "$APP_HOME/bootstrap/longscroll/scripts/longscroll-mcp.mjs" ]; then
  MCP_RES="$(node -e '
    const fs=require("fs"), path=require("path");
    const f=process.argv[1], srv=process.argv[2], dir=process.argv[3], nodeBin=process.argv[4];
    let o={};
    if (fs.existsSync(f)) { try { o=JSON.parse(fs.readFileSync(f,"utf8")); } catch(e) { process.exit(2); } }
    if (!o || typeof o!=="object" || Array.isArray(o)) process.exit(2);
    if (!o.mcpServers || typeof o.mcpServers!=="object" || Array.isArray(o.mcpServers)) o.mcpServers={};
    if (o.mcpServers.longscroll) { console.log("KEEP"); process.exit(0); }
    o.mcpServers.longscroll={ type:"stdio", command: nodeBin, args:[srv], env:{ LONGSCROLL_DIR: dir }, timeout: 30000 };
    fs.mkdirSync(path.dirname(f),{recursive:true});
    fs.writeFileSync(f, JSON.stringify(o,null,2)+"\n");
    console.log("SET");
  ' "$HOME/.workbuddy/mcp.json" "$APP_HOME/bootstrap/longscroll/scripts/longscroll-mcp.mjs" "$APP_HOME/workspace/.longscroll" "$(command -v node)" 2>/dev/null || true)"
  case "$MCP_RES" in
    SET) log "已写入长卷 MCP 连接器：~/.workbuddy/mcp.json（mcpServers.longscroll）" ;;
    KEEP) log "长卷 MCP 已存在，保留现有配置" ;;
  esac
fi

# ---------- 4) 收件箱上传服务（token 鉴权可选；流式落盘） ----------
UPLOAD_TOKEN_FILE="$APP_HOME/state/upload-token.txt"
if [ "$UPLOAD_AUTH_ENABLED" = 1 ]; then
  if [ -z "$UPLOAD_TOKEN" ] && [ -s "$UPLOAD_TOKEN_FILE" ]; then
    UPLOAD_TOKEN="$(cat "$UPLOAD_TOKEN_FILE")"
  fi
  if [ -z "$UPLOAD_TOKEN" ]; then
    if command -v openssl >/dev/null 2>&1; then
      UPLOAD_TOKEN="$(openssl rand -hex 12)"
    else
      UPLOAD_TOKEN="$(head -c 64 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-24)"
    fi
    log "已生成上传页 token（写入 state/upload-token.txt，不打印）"
  fi
  printf '%s\n' "$UPLOAD_TOKEN" > "$UPLOAD_TOKEN_FILE"
  chmod 600 "$UPLOAD_TOKEN_FILE" 2>/dev/null || true
else
  UPLOAD_TOKEN=""
  log "警告：上传页 token 鉴权已关闭（UPLOAD_AUTH=off）；仅限可信内网，任何能访问端口 ${UPLOAD_PUBLIC_PORT} 的设备都可查看/上传/删除文件"
fi

if [ -f "$APP_HOME/bootstrap/upload-server.mjs" ]; then
  APP_HOME="$APP_HOME" INBOX="$APP_HOME/inbox" WORKSPACE="$APP_HOME/workspace" VERSION_FILE="$WORKBUDDY_META_FILE" \
    WORKBUDDY_APP_SOURCE="$WORKBUDDY_APP_SOURCE" WORKBUDDY_IMAGE_VERSION="$IMAGE_VERSION" \
    UPLOAD_PORT="$UPLOAD_PORT" UPLOAD_TOKEN="$UPLOAD_TOKEN" UPLOAD_AUTH="$UPLOAD_AUTH" \
    DESKTOP_PUBLIC_PORT="$DESKTOP_PUBLIC_PORT" DESKTOP_PUBLIC_URL="$DESKTOP_PUBLIC_URL" \
    nohup node "$APP_HOME/bootstrap/upload-server.mjs" \
    > "$APP_HOME/logs/upload.log" 2>&1 &
  if [ "${UPLOAD_UI_DISABLED:-0}" = "1" ]; then
    log "收件箱（未发布上传端口）：$APP_HOME/inbox（文件请走 SMB 共享）"
  elif [ "$UPLOAD_AUTH_ENABLED" = 1 ]; then
    log "收件箱：http://<主机IP>:${UPLOAD_PUBLIC_PORT}/?token=<state/upload-token.txt>  →  $APP_HOME/inbox"
  else
    log "收件箱：http://<主机IP>:${UPLOAD_PUBLIC_PORT}/  →  $APP_HOME/inbox（UPLOAD_AUTH=off，无需 token）"
  fi
fi

# 给 KasmVNC 界面注入一个「传文件」悬浮按钮（不改 KasmVNC 源码逻辑，只在入口页挂脚本）
inject_upload_button() {
  local www="/usr/share/kasmvnc/www"
  if [ "${UPLOAD_UI_DISABLED:-0}" = "1" ]; then
    log "未发布上传端口（UPLOAD_PUBLIC_PORT=none），跳过桌面按钮；传文件请用 SMB 收件箱"
    return 0
  fi
  if [ ! -d "$www" ]; then
    log "未找到 KasmVNC 前端目录，跳过按钮注入"
    return 0
  fi
  local auth_js="0" token_js=""
  if [ "$UPLOAD_AUTH_ENABLED" = 1 ]; then
    auth_js="1"
    token_js="$UPLOAD_TOKEN"
  fi
  cat > "$www/wb-tools.js" <<JS
(function () {
  if (window.__wbToolsLoaded) return;
  window.__wbToolsLoaded = true;
  var base = '${UPLOAD_PUBLIC_URL}'.replace(/\/+\$/, '') || (location.protocol + '//' + location.hostname + ':${UPLOAD_PUBLIC_PORT}');
  var AUTH_REQUIRED = ${auth_js};
  var TOKEN = '${token_js}';
  var url = base + (AUTH_REQUIRED && TOKEN ? '/?token=' + encodeURIComponent(TOKEN) : '/');
  function add() {
    if (document.getElementById('wb-upload-btn')) return;
    var a = document.createElement('a');
    a.id = 'wb-upload-btn';
    a.href = url;
    a.target = '_blank';
    a.rel = 'noopener';
    a.title = '打开收件箱上传页（拖文件进去，再在 WorkBuddy 里选）';
    a.textContent = '📎 传文件';
    a.style.cssText = 'position:fixed;right:16px;bottom:16px;z-index:2147483000;display:flex;' +
      'align-items:center;gap:6px;padding:10px 16px;border-radius:999px;background:#1a73e8;' +
      'color:#fff;font:600 14px/1 system-ui,-apple-system,"PingFang SC","Microsoft YaHei",sans-serif;' +
      'box-shadow:0 6px 20px rgba(0,0,0,.35);text-decoration:none;opacity:.95;transition:opacity .15s;';
    a.onmouseenter = function () { a.style.opacity = '1'; };
    a.onmouseleave = function () { a.style.opacity = '.95'; };
    document.body.appendChild(a);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', add);
  else add();
})();
JS
  if ! grep -q 'wb-tools.js' "$www/index.html" 2>/dev/null; then
    [ -f "$www/index.html.orig" ] || cp "$www/index.html" "$www/index.html.orig"
    sed -i 's#</body>#<script src="./wb-tools.js"></script></body>#' "$www/index.html"
    log "已在 KasmVNC 界面注入「传文件」按钮"
  fi
}
inject_upload_button

# ---------- 5) 访问密码（state/vnc-password.txt 持久化；重启复用；不打印明文） ----------
#
# 读取顺序：VNC_PASSWORD_FILE → VNC_PASSWORD(环境变量) → state/vnc-password.txt → 随机生成
# KasmVNC 的 kasmvncpasswd 要求密码至少 6 字节；短密码会失败且不生成 ~/.kasmpasswd，
# 随后 kasmvncserver 会停在交互式授权提示里直到超时。因此先校验，不可用的来源自动跳过。
PASS_FILE="$APP_HOME/state/vnc-password.txt"
VNC_PASSWORD_ENV="${VNC_PASSWORD:-}"
VNC_PASSWORD=""
PASS_SOURCE=""
IGNORED_CONFIG_PASS=0

# KasmVNC 最小长度按字节计（kasmvncpasswd 实测：2 个中文字符 = 6 字节可通过）
kasm_pass_valid() {
  local p="${1:-}" n
  case "$p" in ""|*:*|*$'\n'*|*$'\r'*) return 1 ;; esac
  n="$(printf '%s' "$p" | wc -c | tr -d '[:space:]')"
  [ "${n:-0}" -ge 6 ]
}
kasm_pass_reason() {
  local p="${1:-}" n
  case "$p" in "") printf '为空' ; return 0 ;; esac
  case "$p" in *:*|*$'\n'*|*$'\r'*) printf '包含冒号或换行' ; return 0 ;; esac
  n="$(printf '%s' "$p" | wc -c | tr -d '[:space:]')"
  if [ "${n:-0}" -lt 6 ]; then printf '长度不足 6 字节（KasmVNC 至少需要 6 位）'; fi
}

if [ -n "$VNC_PASSWORD_FILE" ] && [ -s "$VNC_PASSWORD_FILE" ]; then
  CANDIDATE="$(cat "$VNC_PASSWORD_FILE")"
  if kasm_pass_valid "$CANDIDATE"; then
    VNC_PASSWORD="$CANDIDATE"; PASS_SOURCE="VNC_PASSWORD_FILE"
  else
    IGNORED_CONFIG_PASS=1
    log "警告：忽略 VNC_PASSWORD_FILE 中的访问密码（$(kasm_pass_reason "$CANDIDATE")）"
  fi
fi
if [ -z "$VNC_PASSWORD" ] && [ -n "$VNC_PASSWORD_ENV" ]; then
  if kasm_pass_valid "$VNC_PASSWORD_ENV"; then
    VNC_PASSWORD="$VNC_PASSWORD_ENV"; PASS_SOURCE="VNC_PASSWORD"
  else
    IGNORED_CONFIG_PASS=1
    log "警告：忽略 VNC_PASSWORD 环境变量的访问密码（$(kasm_pass_reason "$VNC_PASSWORD_ENV")）"
  fi
fi
if [ -z "$VNC_PASSWORD" ] && [ -s "$PASS_FILE" ]; then
  CANDIDATE="$(cat "$PASS_FILE")"
  if kasm_pass_valid "$CANDIDATE"; then
    VNC_PASSWORD="$CANDIDATE"; PASS_SOURCE="state/vnc-password.txt"
    if [ "$IGNORED_CONFIG_PASS" = 1 ]; then
      log "已改用 $PASS_FILE 里已有的有效访问密码（不打印）"
    fi
  else
    log "警告：忽略 $PASS_FILE 里的旧访问密码（$(kasm_pass_reason "$CANDIDATE")），将重新生成"
  fi
fi
if [ -z "$VNC_PASSWORD" ]; then
  # 不用 tr|head：pipefail 下 SIGPIPE 会让脚本直接退出
  if command -v openssl >/dev/null 2>&1; then
    VNC_PASSWORD="$(openssl rand -hex 12)"
  else
    VNC_PASSWORD="$(head -c 64 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-24)"
  fi
  PASS_SOURCE="random"
  log "未设置可用访问密码，已随机生成并写入 $PASS_FILE（600；日志不打印）"
fi
printf '%s\n' "$VNC_PASSWORD" > "$PASS_FILE"
chmod 600 "$PASS_FILE" 2>/dev/null || true

# ---------- 6) 远程桌面（KasmVNC） ----------
log "启动 KasmVNC（端口 ${KASM_PORT}，HTTP + Basic 认证，用户 ${VNC_USER}）"
# 密码文件里可以存多个用户；先清空，保证只有 VNC_USER 这个账号有效（换用户名后旧账号立即失效）
rm -f "$HOME/.kasmpasswd" 2>/dev/null || true
KASM_PASS_ERR="$TMPDIR/kasmvncpasswd.$$.err"
if ! printf '%s\n%s\n' "$VNC_PASSWORD" "$VNC_PASSWORD" | kasmvncpasswd -u "$VNC_USER" -w >/dev/null 2>"$KASM_PASS_ERR"; then
  KASM_PASS_MSG="$(tr '\r\n' '  ' < "$KASM_PASS_ERR" 2>/dev/null || true)"
  KASM_PASS_MSG="${KASM_PASS_MSG:0:240}"
  rm -f "$KASM_PASS_ERR" 2>/dev/null || true
  die "kasmvncpasswd 创建 $HOME/.kasmpasswd 失败${KASM_PASS_MSG:+：$KASM_PASS_MSG}（用户 ${VNC_USER}；密码需至少 6 字节；请检查 $HOME 是否可写）"
fi
rm -f "$KASM_PASS_ERR" 2>/dev/null || true
chmod 600 "$HOME/.kasmpasswd" 2>/dev/null || true
if [ ! -s "$HOME/.kasmpasswd" ] || \
   ! awk -F: -v u="$VNC_USER" '$1 == u { for (i = 3; i <= NF; i++) if ($i ~ /w/) found = 1 } END { exit(found ? 0 : 1) }' "$HOME/.kasmpasswd"; then
  die "$HOME/.kasmpasswd 中没有带写权限的用户 ${VNC_USER}；KasmVNC 无法授权桌面操作（请检查 kasmvncpasswd 与 $HOME 权限）"
fi
mkdir -p "$HOME/.vnc"
touch "$HOME/.vnc/.de-was-selected"

# 若镜像里有 FFmpeg（libavformat），KasmVNC 1.5.2 的 video_streaming_mode.codec=auto 会启用软编码视频流，
# 绕过 kasmvnc.yaml 里的 JPEG/WebP rect 调优 —— 明确提示，避免以后装了 ffmpeg 悄悄变慢/吃满 CPU。
if ldconfig -p 2>/dev/null | grep -q 'libavformat'; then
  log "警告：镜像里检测到 libavformat（FFmpeg），KasmVNC 可能启用软件视频流模式而绕过 JPEG/WebP 调优；建议卸载 ffmpeg 或重新评估 kasmvnc.yaml"
fi

# 分辨率策略：默认自适应；设了 FIXED_RESOLUTION 就写死并关掉 allow_resize
GEOMETRY="$RESOLUTION"
if [ -n "$FIXED_RESOLUTION" ]; then
  if [[ "$FIXED_RESOLUTION" =~ ^([0-9]{3,5})x([0-9]{3,5})$ ]]; then
    GEOMETRY="$FIXED_RESOLUTION"
    log "分辨率固定为 ${FIXED_RESOLUTION}（不跟随浏览器窗口）"
  else
    log "警告：FIXED_RESOLUTION=\"$FIXED_RESOLUTION\" 格式不对（应形如 2560x1440），按自适应处理"
    FIXED_RESOLUTION=""
  fi
fi

if [ -f "$APP_HOME/bootstrap/kasmvnc.yaml" ]; then
  sed "s#/opt/wb/home#$HOME#g; s#websocket_port: 8444#websocket_port: ${KASM_PORT}#g" \
    "$APP_HOME/bootstrap/kasmvnc.yaml" > "$HOME/.vnc/kasmvnc.yaml"
  if [ -n "$FIXED_RESOLUTION" ]; then
    W="${FIXED_RESOLUTION%x*}"; H="${FIXED_RESOLUTION#*x}"
    sed -i "s/allow_resize: true/allow_resize: false/; s/width: 1920/width: ${W}/g; s/height: 1080/height: ${H}/g" \
      "$HOME/.vnc/kasmvnc.yaml"
  fi
fi

# PERF_PROFILE=auto：按容器可用 CPU/内存上限选档（内存优先读 cgroup 限额；手动值保持原样）
resolve_perf_profile() {
  local prof="$PERF_PROFILE" cores mem_bytes="" mem_mb=0 f
  if [ "$prof" = "auto" ]; then
    cores="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
    for f in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
      [ -r "$f" ] || continue
      local v; v="$(cat "$f" 2>/dev/null || true)"
      case "$v" in ''|max) v="" ;; *[!0-9]*) v="" ;; esac
      [ -n "$v" ] || continue
      if [ "$v" -gt 1099511627776 ]; then continue; fi
      mem_bytes="$v"; break
    done
    if [ -z "$mem_bytes" ]; then
      local mem_kb
      mem_kb="$(awk '/MemTotal/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
      mem_bytes=$(( ${mem_kb:-0} * 1024 ))
    fi
    mem_mb=$(( ${mem_bytes:-0} / 1048576 ))
    if { [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -le 4096 ]; } || [ "${cores:-2}" -le 2 ]; then
      prof=lite
    elif [ "${cores:-2}" -ge 8 ] && [ "$mem_mb" -ge 8192 ]; then
      prof=quality
    else
      prof=balanced
    fi
    log "PERF_PROFILE=auto → ${prof}（CPU ${cores} 核，内存上限 ${mem_mb}MB）"
  fi
  PERF_PROFILE="$prof"
}
resolve_perf_profile

# 性能档位：直接在生成好的 kasmvnc.yaml 上覆盖画质/帧率/线程（无需多份配置文件）
apply_perf_profile() {
  local f="$HOME/.vnc/kasmvnc.yaml" prof="${PERF_PROFILE}"
  [ -f "$f" ] || return 0
  local minq maxq loss jq wq fps thr wt
  case "$prof" in
    quality)  minq=4; maxq=8; loss=10; jq=8; wq=8; fps=24; thr=auto; wt=30 ;;
    lite)     minq=2; maxq=6; loss=10; jq=4; wq=4; fps=15; thr=1;    wt=10 ;;
    balanced|*) prof=balanced; minq=3; maxq=8; loss=10; jq=6; wq=6; fps=20; thr=2; wt=15 ;;
  esac
  sed -i \
    -e "s/^[[:space:]]*min_quality:.*/    min_quality: ${minq}/" \
    -e "s/^[[:space:]]*max_quality:.*/    max_quality: ${maxq}/" \
    -e "s/^[[:space:]]*consider_lossless_quality:.*/    consider_lossless_quality: ${loss}/" \
    -e "s/^[[:space:]]*jpeg_quality:.*/    jpeg_quality: ${jq}/" \
    -e "s/^[[:space:]]*webp_quality:.*/    webp_quality: ${wq}/" \
    -e "s/^[[:space:]]*webp_encoding_time:.*/    webp_encoding_time: ${wt}/" \
    -e "s/^[[:space:]]*max_frame_rate:.*/  max_frame_rate: ${fps}/" \
    -e "s/^[[:space:]]*rectangle_compress_threads:.*/    rectangle_compress_threads: ${thr}/" \
    "$f"
  PERF_MINQ="$(sed -n 's/^ *min_quality: *\([0-9]*\).*/\1/p' "$f" | head -1)"
  PERF_MAXQ="$(sed -n 's/^ *max_quality: *\([0-9]*\).*/\1/p' "$f" | head -1)"
  PERF_FPS="$(sed -n 's/^ *max_frame_rate: *\([0-9]*\).*/\1/p' "$f" | head -1)"
  log "性能档位：${prof}（画质 ${PERF_MINQ}~${PERF_MAXQ}，帧率 ${PERF_FPS}fps）"
}
apply_perf_profile

# xstartup 由 xstartup-kasm.sh 模板生成（/opt/wb → 实际 APP_HOME；__WB_APP_DIR__ → 本次选中的客户端目录）
sed "s#/opt/wb#$APP_HOME#g; s#__WB_APP_DIR__#$WORKBUDDY_APP_DIR#g" "$APP_HOME/bootstrap/xstartup-kasm.sh" > "$HOME/.vnc/xstartup"
chmod +x "$HOME/.vnc/xstartup"

# 容器重启后 /tmp 里的 X 锁与 socket 仍在，KasmVNC 会因此拒绝启动 —— 先清干净
# 只返回"活着"的 Xvnc：僵尸进程（状态 Z）不算，否则容器会误以为桌面还在
xvnc_pids() {
  local p
  if command -v pgrep >/dev/null 2>&1; then
    for p in $(pgrep -x Xvnc 2>/dev/null); do
      [ "$(awk '{print $3}' "/proc/$p/stat" 2>/dev/null)" = "Z" ] || echo "$p"
    done
  else
    ps -eo pid,stat,comm 2>/dev/null | awk '$3=="Xvnc" && $2 !~ /Z/{print $1}'
  fi
}
xvnc_alive() { [ -n "$(xvnc_pids)" ]; }

reset_x_display() {
  local d="${1#:}" pids
  timeout 5 kasmvncserver -kill ":$d" >/dev/null 2>&1 || true   # 加超时：-kill 也可能挂住
  pids="$(xvnc_pids)"
  [ -n "$pids" ] && kill $pids 2>/dev/null || true
  rm -f "/tmp/.X${d}-lock" "/tmp/.X11-unix/X${d}" "$HOME/.vnc/"*.pid 2>/dev/null || true
}
reset_x_display :1

# 收到停止信号时优雅收尾：容器被 SIGTERM 杀掉后若留下 X 锁，下次会起不来
cleanup_on_exit() {
  log "收到停止信号，关闭 KasmVNC 会话并清理 X 锁"
  timeout 5 kasmvncserver -kill :1 >/dev/null 2>&1 || true
  local pids; pids="$(xvnc_pids)"
  [ -n "$pids" ] && kill $pids 2>/dev/null || true
  rm -f /tmp/.X1-lock /tmp/.X11-unix/X1 "$HOME/.vnc/"*.pid 2>/dev/null || true
  exit 0
}
trap cleanup_on_exit TERM INT

log "执行：kasmvncserver :1 -geometry $GEOMETRY -depth 24"
set +e
# 加超时：KasmVNC 偶发在启动阶段挂住（不返回也不报错），
# 没有超时的话日志会永远停在上面这一行，外部只能看到「非正常」
timeout 30 kasmvncserver :1 -geometry "$GEOMETRY" -depth 24 > "$APP_HOME/logs/kasmvnc-start.log" 2>&1
KASM_RC=$?
set -e
log "kasmvncserver 返回码=${KASM_RC}"
if [ "$KASM_RC" -eq 124 ]; then
  log "警告：kasmvncserver 30 秒未返回，正在检查 Xvnc 是否已起"
fi

# 等 Xvnc 真正就绪（最多 15 秒），而不是只看命令返回码
i=0
while [ "$i" -lt 15 ]; do
  [ -n "$(xvnc_pids)" ] && break
  i=$((i + 1)); sleep 1
done

if [ -z "$(xvnc_pids)" ]; then
  log "错误：Xvnc 未启动（kasmvncserver 返回码 ${KASM_RC}），原因见下"
  tail -n 25 "$APP_HOME/logs/kasmvnc-start.log" 2>/dev/null | while IFS= read -r line; do log "  | $line"; done
  log "提示：把上面几行连同 docker inspect 的 exit/oom 一起发回来即可定位"
  exit 1
fi
log "KasmVNC 进程检查：Xvnc=$(xvnc_pids | tr '\n' ' ')（等待 ${i}s）"

# ---------- 7) 就绪 ----------
log "桌面已就绪：http://<主机IP>:${DESKTOP_PUBLIC_PORT}/  （用户 ${VNC_USER}；密码在容器内 state/vnc-password.txt；容器内端口 ${KASM_PORT}）"
if [ -n "$FIXED_RESOLUTION" ]; then
  log "画质：${PERF_MINQ:-3}~${PERF_MAXQ:-8} / ${PERF_FPS:-20}fps（${PERF_PROFILE}）；分辨率固定 ${FIXED_RESOLUTION}；支持双向复制粘贴"
else
  log "画质：${PERF_MINQ:-3}~${PERF_MAXQ:-8} / ${PERF_FPS:-20}fps（${PERF_PROFILE}）；分辨率自适应浏览器窗口（初始 ${RESOLUTION}）；支持双向复制粘贴"
fi
if [ "${UPLOAD_UI_DISABLED:-0}" = "1" ]; then
  log "传文件：上传页未发布端口，请用 SMB 共享写入 $APP_HOME/inbox"
elif [ "$UPLOAD_AUTH_ENABLED" = 1 ]; then
  log "传文件：桌面右下角「📎 传文件」按钮（自动带 token），或开 http://<主机IP>:${UPLOAD_PUBLIC_PORT}/?token=<state/upload-token.txt>"
else
  log "传文件：桌面右下角「📎 传文件」按钮，或开 http://<主机IP>:${UPLOAD_PUBLIC_PORT}/（UPLOAD_AUTH=off，无需 token）"
fi
if [ "$UPLOAD_AUTH_ENABLED" = 1 ]; then
  log "数据目录：收件箱 $APP_HOME/inbox ｜ 工作空间 $APP_HOME/workspace ｜ 密码文件 state/vnc-password.txt ｜ 上传 token state/upload-token.txt"
else
  log "数据目录：收件箱 $APP_HOME/inbox ｜ 工作空间 $APP_HOME/workspace ｜ 密码文件 state/vnc-password.txt ｜ 上传页鉴权 off"
fi
log "输入中文：Ctrl+Space 切换"

# 客户端版本提示（后台，仅日志）：官方接口有新版本时提示重建镜像，不自动下载/替换
check_client_update() {
  [ "$CHECK_CLIENT_UPDATE" = "off" ] && return 0
  local arch plat cur latest json host
  case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; *) arch=x64 ;; esac
  cur="$WORKBUDDY_APP_VERSION"
  local ok=0
  for host in "$UPDATE_API" "https://www.workbuddy.cn/v2/update"; do
    json="$(curl -fsS --max-time 4 --connect-timeout 3 "$host?platform=workbuddy-linux-${arch}-deb" 2>/dev/null)" || continue
    latest="$(printf '%s' "$json" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
    [ -n "$latest" ] || continue
    ok=1; break
  done
  [ "$ok" = 1 ] || return 0
  if [ -z "$cur" ] || [ "$latest" != "$cur" ]; then
    log "提示：官方客户端版本 ${latest}（当前 ${cur:-未知}，镜像内置 ${IMAGE_VERSION:-未知}）；热升级：bash scripts/upgrade-client.sh --hot；或重建镜像：bash scripts/upgrade-client.sh --rebuild"
    if [ -f "$APP_HOME/bootstrap/notify.mjs" ] && { [ -n "${NOTIFY_WEBHOOK_URL:-}" ] || [ -n "${NOTIFY_APPRISE_URL:-}" ]; }; then
      local nf="$APP_HOME/state/.notified-version"
      if [ "$(cat "$nf" 2>/dev/null || true)" != "$latest" ]; then
        printf '%s\n' "$latest" > "$nf" 2>/dev/null || true
        node "$APP_HOME/bootstrap/notify.mjs" update "WorkBuddy 有新版本" "当前 ${cur:-未知}，官方最新 ${latest}；可运行 bash scripts/upgrade-client.sh --hot 热升级，或 --rebuild 重建镜像" >/dev/null 2>&1 || true
      fi
    fi
  fi
}
( check_client_update || true ) &

# ---- 可选：自动签到调度（默认 off；仅操作本人账号；第三方 MIT 组件，非官方接口，使用风险自担）----
case "${AUTO_SIGNIN:-off}" in
  on|ON|1|true|TRUE|yes|YES)
    mkdir -p "$APP_HOME/state/auto-signin/accounts"
    chmod 700 "$APP_HOME/state/auto-signin" "$APP_HOME/state/auto-signin/accounts" 2>/dev/null || true
    if [ ! -f "$APP_HOME/bootstrap/auto-signin/scheduler.mjs" ] || [ ! -f "$APP_HOME/bootstrap/auto-signin/signin.py" ]; then
      log "警告：AUTO_SIGNIN=on 但镜像缺少 auto-signin 组件（需重建镜像）"
    elif ! command -v python3 >/dev/null 2>&1; then
      log "警告：AUTO_SIGNIN=on 但镜像缺少 python3（需重建镜像）"
    else
      APP_HOME="$APP_HOME" HOME="$HOME" \
        WORKBUDDY_EXE="${WORKBUDDY_EXE:-$WORKBUDDY_APP_DIR/workbuddy}" \
        AUTO_SIGNIN_LOG="$APP_HOME/logs/auto-signin.log" \
        AUTO_SIGNIN_STATE_DIR="$APP_HOME/state/auto-signin" \
        AUTO_SIGNIN_ACCOUNTS_DIR="$APP_HOME/state/auto-signin/accounts" \
        nohup node "$APP_HOME/bootstrap/auto-signin/scheduler.mjs" \
        >> "$APP_HOME/logs/auto-signin-scheduler.log" 2>&1 &
      log "自动签到调度：已启用（每日 ${AUTO_SIGNIN_AT:-00:05} + 每 ${AUTO_SIGNIN_POLL_HOURS:-4} 小时；日志 logs/auto-signin.log；只操作本人账号，风险自担）"
    fi
    ;;
  *)
    log "自动签到：未启用（默认 off；compose 设 AUTO_SIGNIN=on 开启）"
    ;;
esac

# 跟随 Xvnc 生命周期：不能用裸 wait —— 后台任务（上传页等）一退出就会把容器带走
log "进入守护循环（跟随 Xvnc 生命周期）"
while xvnc_alive; do sleep 5; done
log "Xvnc 已退出，容器结束（restart: unless-stopped 会拉起）"
