#!/usr/bin/env bash
# 容器内一键自检（只读；不改配置）：docker exec workbuddy-client bash /opt/wb/bootstrap/selfcheck.sh
# 或宿主机：scripts/selfcheck.sh
APP_HOME="${APP_HOME:-/opt/wb}"
export HOME="${HOME:-$APP_HOME/home}"
ok=0; bad=0
pass(){ echo "  [OK] $*"; ok=$((ok+1)); }
fail(){ echo "  [!!] $*"; bad=$((bad+1)); }
warn(){ echo "  [--] $*"; }

echo "=== WorkBuddy 容器自检 $(date '+%F %T') ==="

# 1) 客户端版本（热升级 overlay 优先；state/app-current.env 由 entrypoint 写入）
vers=""; sha=""; app_source="image"; app_dir="$APP_HOME/app"; meta_file="$APP_HOME/meta/client.env"
if [ -f "$APP_HOME/state/app-current.env" ]; then
  vers="$(sed -n 's/^WORKBUDDY_APP_VERSION=//p' "$APP_HOME/state/app-current.env" | head -1 | tr -d "'\"")"
  app_source="$(sed -n 's/^WORKBUDDY_APP_SOURCE=//p' "$APP_HOME/state/app-current.env" | head -1 | tr -d "'\"")"
  app_dir="$(sed -n 's/^WORKBUDDY_APP_DIR=//p' "$APP_HOME/state/app-current.env" | head -1 | tr -d "'\"")"
  meta_file="$(sed -n 's/^WORKBUDDY_META_FILE=//p' "$APP_HOME/state/app-current.env" | head -1 | tr -d "'\"")"
  [ -n "$app_source" ] || app_source="image"
  [ -n "$meta_file" ] || meta_file="$APP_HOME/meta/client.env"
fi
if [ -f "$meta_file" ]; then
  [ -n "$vers" ] || vers="$(sed -n 's/^CLIENT_VERSION=//p' "$meta_file" | head -1)"
  sha="$(sed -n 's/^CLIENT_SHA256=//p' "$meta_file" | head -1)"
  if [ "$app_source" = "overlay" ]; then
    pass "客户端版本：${vers:-未知}（热升级 overlay：${app_dir}；sha256 ${sha:0:12}…）"
  else
    pass "客户端版本：${vers:-未知}（来源：image；sha256 ${sha:0:12}…）"
  fi
else
  warn "没有 $APP_HOME/state/app-current.env 或 $APP_HOME/meta/client.env（旧镜像？）"
fi

# 2) 关键进程
for p in Xvnc workbuddy fcitx5; do
  found=0
  for d in /proc/[0-9]*; do
    [ -r "$d/comm" ] || continue
    [ "$(cat "$d/comm" 2>/dev/null || true)" = "$p" ] || continue
    st="$(awk '{print $3}' "$d/stat" 2>/dev/null || true)"
    [ "$st" = "Z" ] && continue
    found=1; break
  done
  if [ "$found" = "1" ]; then pass "进程 $p 在运行"; else fail "进程 $p 不在运行"; fi
done

# 3) 服务健康
if curl -fsS --max-time 3 "http://127.0.0.1:${UPLOAD_PORT:-6082}/healthz" >/dev/null 2>&1; then
  pass "文件/状态服务 /healthz 正常（端口 ${UPLOAD_PORT:-6082}）"
else
  fail "文件/状态服务不可用（127.0.0.1:${UPLOAD_PORT:-6082}/healthz）"
fi
code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:${KASM_PORT:-8444}/" 2>/dev/null || true)"
case "${code:-000}" in
  200|401|302) pass "KasmVNC Web 可达（HTTP ${code}，端口 ${KASM_PORT:-8444}）" ;;
  *) fail "KasmVNC Web 不可达（HTTP ${code:-000}）" ;;
esac
if bash "$APP_HOME/bootstrap/healthcheck.sh" >/dev/null 2>&1; then
  pass "healthcheck.sh 通过"
else
  err="$(bash "$APP_HOME/bootstrap/healthcheck.sh" 2>&1 | tail -1 | tr '\n' ' ')"
  fail "healthcheck.sh 失败：${err:-未知原因}"
fi

# 4) 凭据文件 / 上传页鉴权
if [ -s "$APP_HOME/state/vnc-password.txt" ]; then
  pass "vnc-password.txt 存在（权限 $(stat -c %a "$APP_HOME/state/vnc-password.txt" 2>/dev/null || echo '?')、$(wc -c < "$APP_HOME/state/vnc-password.txt" | tr -d ' ') 字节）"
else
  fail "vnc-password.txt 不存在或为空"
fi
case "${UPLOAD_AUTH:-off}" in
  off|OFF|0|false|FALSE|no|NO|none|NONE)
    pass "UPLOAD_AUTH=off：上传页未启用 token 鉴权（仅限可信内网）"
    ;;
  *)
    if [ -s "$APP_HOME/state/upload-token.txt" ]; then
      pass "upload-token.txt 存在（UPLOAD_AUTH=on；权限 $(stat -c %a "$APP_HOME/state/upload-token.txt" 2>/dev/null || echo '?')）"
    else
      fail "UPLOAD_AUTH=on 但 upload-token.txt 不存在或为空"
    fi
    ;;
esac

# 5) 长卷（Skill / MCP / 命令）
if [ -r "$HOME/.workbuddy/skills/longscroll/SKILL.md" ]; then pass "长卷 Skill 已安装可读"; else warn "长卷 Skill 未安装/不可读（$HOME/.workbuddy/skills/longscroll/SKILL.md）"; fi
if [ -f "$HOME/.workbuddy/mcp.json" ]; then
  if node -e 'const fs=require("fs");const j=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));process.exit(j.mcpServers&&j.mcpServers.longscroll?0:1)' "$HOME/.workbuddy/mcp.json" 2>/dev/null; then
    pass "长卷 MCP 已配置（~/.workbuddy/mcp.json 含 longscroll）"
  else
    warn "mcp.json 存在但未配置 longscroll（LONGSCROLL_MCP=off 或尚未生成）"
  fi
else
  warn "没有 ~/.workbuddy/mcp.json（LONGSCROLL_MCP=off 或尚未生成）"
fi
if command -v longscroll >/dev/null 2>&1; then
  lout="$(longscroll status 2>/dev/null | tr '\n' '；' || true)"
  pass "长卷命令可用：${lout:0:140}"
else
  warn "longscroll 命令不可用"
fi

# 6) 数据目录与能力开关
for d in "$APP_HOME/workspace" "$APP_HOME/inbox"; do
  [ -d "$d" ] || fail "目录不存在：$d"
done
case "${CLIPBOARD_BRIDGE:-off}" in on|ON|1|true|yes) if command -v xclip >/dev/null 2>&1; then pass "剪贴板桥已启用（xclip 就绪）"; else fail "剪贴板桥已启用但缺少 xclip（需重建镜像）"; fi ;; *) warn "剪贴板桥未启用（CLIPBOARD_BRIDGE=off）" ;; esac
[ -n "${PGID:-}" ] && pass "共享目录组：PGID=${PGID}" || true
if [ -n "${NOTIFY_WEBHOOK_URL:-}" ] || [ -n "${NOTIFY_APPRISE_URL:-}" ]; then pass "事件通知已配置（webhook=$([ -n "${NOTIFY_WEBHOOK_URL:-}" ] && echo on || echo off) apprise=$([ -n "${NOTIFY_APPRISE_URL:-}" ] && echo on || echo off)）"; else warn "事件通知未配置（留空=不推送）"; fi

# 7) 客户端更新
if [ "${CHECK_CLIENT_UPDATE:-on}" != "off" ]; then
  arch="x64"; case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; esac
  latest="$(curl -fsS --max-time 4 "${UPDATE_API:-https://copilot.tencent.com/v2/update}?platform=workbuddy-linux-${arch}-deb" 2>/dev/null | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1 || true)"
  if [ -n "$latest" ]; then
    if [ -n "${vers:-}" ] && [ "$latest" != "$vers" ]; then
      warn "官方最新 $latest ≠ 当前 ${vers}（宿主机可热升级：bash scripts/upgrade-client.sh --hot，或重建镜像）"
    else
      pass "客户端已是最新（$latest）"
    fi
  else
    warn "更新接口不可达（跳过版本检查）"
  fi
fi

# 8) 可选：自动签到（AUTO_SIGNIN；默认 off）
if command -v python3 >/dev/null 2>&1; then
  pass "python3 可用（$(python3 --version 2>&1 | head -1)）"
else
  if printf '%s' "${AUTO_SIGNIN:-off}" | grep -qiE '^(on|1|true|yes)$'; then fail "AUTO_SIGNIN=on 但缺少 python3（需重建镜像）"; else warn "未安装 python3（自动签到模块不可用；需重建镜像）"; fi
fi
if [ -f "$APP_HOME/bootstrap/auto-signin/signin.py" ] && [ -f "$APP_HOME/bootstrap/auto-signin/scheduler.mjs" ]; then
  pass "自动签到组件存在（signin.py + scheduler.mjs）"
else
  warn "镜像缺少 auto-signin 组件（需重建镜像）"
fi
if printf '%s' "${AUTO_SIGNIN:-off}" | grep -qiE '^(on|1|true|yes)$'; then
  pass "自动签到已启用（每日 ${AUTO_SIGNIN_AT:-00:05}，轮询每 ${AUTO_SIGNIN_POLL_HOURS:-4} 小时；仅本人账号，风险自担）"
  lastf="$APP_HOME/state/auto-signin/last.json"
  if [ -s "$lastf" ]; then
    summary="$(node -e 'try{const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const r=j.report||j.result||"(无)";console.log((j.lastAttemptAt||"?")+" · "+(j.lastAction||"?")+" · "+(j.result||"?")+" · "+String(r).slice(0,140));}catch(e){console.log("读取失败")}' "$lastf" 2>/dev/null || true)"
    pass "最近一次签到：${summary}"
  else
    warn "自动签到尚未运行（启动约 20 秒后补跑 silent-poll，或等待 ${AUTO_SIGNIN_AT:-00:05}）"
  fi
  if node -e 'const fs=require("fs");const needle="auto-"+"signin/"+"sched"+"uler.mjs";let found=false;for(const d of fs.readdirSync("/proc")){if(!/^\d+$/.test(d))continue;try{if(fs.readFileSync("/proc/"+d+"/cmdline","utf8").includes(needle))found=true;}catch{}}process.exit(found?0:1)' 2>/dev/null; then
    pass "自动签到调度器进程在运行"
  else
    warn "未见调度器进程（看 logs/auto-signin-scheduler.log）"
  fi
else
  warn "自动签到未启用（默认 off；compose 设 AUTO_SIGNIN=on 开启）"
fi

echo
echo "访问方式（按 compose 的 DESKTOP_PUBLIC_PORT / UPLOAD_PUBLIC_PORT）："
echo "  桌面   http://<NAS-IP>:${DESKTOP_PUBLIC_PORT:-23880}/   用户 ${VNC_USER:-root}，密码见 state/vnc-password.txt"
case "${UPLOAD_PUBLIC_PORT:-23881}" in
  none|off|0) echo "  文件页 未发布端口（文件可走 SMB 收件箱）" ;;
  *)
    case "${UPLOAD_AUTH:-off}" in
      off|OFF|0|false|FALSE|no|NO|none|NONE) echo "  文件页 http://<NAS-IP>:${UPLOAD_PUBLIC_PORT:-23881}/（UPLOAD_AUTH=off，无需 token）" ;;
      *) echo "  文件页 http://<NAS-IP>:${UPLOAD_PUBLIC_PORT:-23881}/?token=<state/upload-token.txt>（收件箱/工作空间/状态/剪贴板）" ;;
    esac
    ;;
esac
echo
echo "通过 ${ok} 项，失败 ${bad} 项"
[ "$bad" = "0" ]
