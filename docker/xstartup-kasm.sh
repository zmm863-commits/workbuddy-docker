#!/bin/bash
# KasmVNC 会话启动脚本：X 由 KasmVNC 自己提供，这里只拉起桌面与客户端
export HOME="${HOME:-/opt/wb/home}"
export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx SDL_IM_MODULE=fcitx
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/opt/wb/run}"
export BROWSER=/usr/local/bin/wb-chromium

mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

# DBus 兜底：fcitx5 没有会话总线就不会弹候选框（entrypoint 已起时就复用同一总线）
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-launch >/dev/null 2>&1; then
  eval "$(dbus-launch --sh-syntax)"
  export DBUS_SESSION_BUS_ADDRESS
fi

# 日志轮转：workbuddy.log 落 ./logs 卷里，不受 docker json-file 轮转约束；每次会话前转存一份
LOG_DIR=/opt/wb/logs   # 由 entrypoint 按实际 APP_HOME 替换
if [ -s "$LOG_DIR/workbuddy.log" ]; then
  mv -f "$LOG_DIR/workbuddy.log.1" "$LOG_DIR/workbuddy.log.2" 2>/dev/null || true
  mv -f "$LOG_DIR/workbuddy.log" "$LOG_DIR/workbuddy.log.1" 2>/dev/null || true
fi

# 关掉 fluxbox 的壁纸逻辑（它会调 fbsetbg，容器里没有 display → 弹报错窗）
# 注意：init 文件末行可能没有换行，直接 >> 会把配置拼进上一行，必须先规范化
mkdir -p "$HOME/.fluxbox"
touch "$HOME/.fluxbox/init"
[ -n "$(tail -c 1 "$HOME/.fluxbox/init" 2>/dev/null)" ] && echo >> "$HOME/.fluxbox/init"
sed -i '/^session\.screen0\.rootCommand:/d' "$HOME/.fluxbox/init" 2>/dev/null || true
echo 'session.screen0.rootCommand: /bin/true' >> "$HOME/.fluxbox/init"

fluxbox > /opt/wb/logs/fluxbox.log 2>&1 &
sleep 1
command -v xsetroot >/dev/null && xsetroot -solid '#20242a' 2>/dev/null || true
# fluxbox 的 fbsetbg 有时晚几百毫秒才弹壁纸报错，这里盯 6 秒干掉它
( for _ in $(seq 1 12); do
    pkill -x xmessage 2>/dev/null
    command -v xrefresh >/dev/null && xrefresh >/dev/null 2>&1
    sleep 0.5
  done ) &

command -v fcitx5 >/dev/null && fcitx5 -d > /opt/wb/logs/fcitx5.log 2>&1 &
sleep 1

cd "$HOME" || cd /tmp
__WB_APP_DIR__/workbuddy --no-sandbox --disable-gpu --disable-dev-shm-usage --ozone-platform=x11 \
  >> /opt/wb/logs/workbuddy.log 2>&1 &
APP_PID=$!

# 会话保持：只等客户端本身
# 不能用裸 wait：fcitx5 -d 这类会因为自己 daemonize 而立刻退出，
# 裸 wait 会把会话一起结束掉（表现为桌面刚起来就消失、容器反复重启）
wait "$APP_PID"
echo "[xstartup] workbuddy 退出，结束会话" >> /opt/wb/logs/workbuddy.log
