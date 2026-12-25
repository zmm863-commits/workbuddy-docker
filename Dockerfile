# WorkBuddy 官方客户端 · 预构建镜像（把依赖、KasmVNC、官方客户端全部烤进去）
# 构建后创建容器是秒级，不再首次下载 1GB 东西。
#
# 构建：docker build -t workbuddy-client:1.3.0 .
# 导出：docker save workbuddy-client:1.3.0 -o workbuddy-client-1.3.0-amd64.tar
#
# 构建参数（compose 在 build.args 里传；docker build 用 --build-arg）：
#   BASE_IMAGE=docker.m.daocloud.io/library/debian:bookworm-slim  基础镜像（国内镜像源，与官方同 digest；直连 Docker Hub 可改回 debian:bookworm-slim）
#   APT_MIRROR="http://mirrors.aliyun.com"  默认国内 Debian 镜像（http，无需先有 ca-certificates）；设空=官方 deb.debian.org
#   TARGETARCH / TARGETPLATFORM  由 buildx/Compose 自动提供（amd64/arm64）
#    注意：TARGETARCH 不能写默认值（ARG TARGETARCH=amd64）——否则多架构 buildx
#    在 linux/arm64 分支仍会拿到 amd64，导致装错 KasmVNC 包；这里由 BuildKit 注入，
#    非 BuildKit 环境才回退 dpkg --print-architecture。
#   KASM_VERSION=1.5.2  KASM_URL=""      KasmVNC 官方包版本；KASM_URL 可覆盖为镜像/本地地址
#   KASM_SHA256=""                    可选：覆盖内置的 KasmVNC 包 sha256 校验值
#   KASM_GH_MIRRORS="…"               GitHub 代理前缀（逗号分隔；默认先代理、后直连官方）；留空只直连官方
#   UPDATE_API=https://copilot.tencent.com/v2/update
#   DEB_PLATFORM=""  空/auto=按 TARGETARCH；可显式 x64|arm64
#   DEB_URL="" / DEB_SHA256=""  成对填写=钉死客户端版本（跳过更新接口）
#   WB_CACHE_BUST=""  任意新值让「取最新客户端」这一层缓存失效（升级时传时间戳）
#   DEB_ALLOWED_HOSTS="download.codebuddy.cn,www.workbuddy.cn,download.workbuddy.cn,copilot.tencent.com"
ARG BASE_IMAGE=docker.m.daocloud.io/library/debian:bookworm-slim
FROM ${BASE_IMAGE}

ENV DEBIAN_FRONTEND=noninteractive \
    APP_HOME=/opt/wb \
    RESOLUTION=1920x1080 \
    KASM_PORT=8444 \
    UPLOAD_PORT=6082 \
    UPLOAD_PUBLIC_PORT=23881 \
    DESKTOP_PUBLIC_PORT=23880 \
    BROWSER=/usr/local/bin/wb-chromium

# 通用构建参数（compose build.args 传入；docker build 用 --build-arg）
ARG TARGETARCH
ARG APT_MIRROR="http://mirrors.aliyun.com"
ARG KASM_VERSION=1.5.2
ARG KASM_URL=""
ARG KASM_SHA256=""
ARG KASM_GH_MIRRORS="https://ghfast.top/,https://gh-proxy.com/,https://ghproxy.net/"

# ---- 1) 系统依赖（X11 / VNC / 浏览器 / 输入法 / 字体 / 门户）----
# APT_MIRROR 非空：把 debian.sources 里的 deb.debian.org 换成指定主机前缀（默认 http://mirrors.aliyun.com；
# 用 http 避免极简基础镜像尚未装 ca-certificates 时 https 源校验失败；留空 = 官方 deb.debian.org）
RUN set -e; \
    if [ -n "$APT_MIRROR" ]; then \
      for f in /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list; do \
        [ -f "$f" ] && sed -i -E "s#https?://(deb|security)\.debian\.org#${APT_MIRROR}#g" "$f" || true; \
      done; \
      echo "apt 源已切换到：$APT_MIRROR"; \
    fi; \
    apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils tzdata \
      fluxbox xdotool x11-xserver-utils \
      chromium xclip \
      libgtk-3-0 libnotify4 libnss3 libxss1 libxtst6 xdg-utils libatspi2.0-0 \
      libsecret-1-0 libgbm1 libasound2 libdrm2 libxkbcommon0 libuuid1 \
      libxrandr2 libxcomposite1 libxdamage1 libxfixes3 libxt6 libcups2 \
      libcanberra-gtk3-module xdg-desktop-portal xdg-desktop-portal-gtk \
      fonts-noto-cjk dbus-x11 nodejs python3 \
      fcitx5 fcitx5-chinese-addons fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-configtool \
    && rm -rf /var/lib/apt/lists/*

# ---- 2) KasmVNC（远程桌面；按架构选包；本地缓存优先 + sha256 校验 + GitHub 代理回退）----
COPY docker/kasmvnc-cache/ /tmp/kasmvnc-cache/
RUN set -e; \
    case "${TARGETARCH:-$(dpkg --print-architecture)}" in \
      amd64) KASM_ARCH=amd64; SHA_DEFAULT=5f4bfda43e89178782eac37ae463b1d95d16ac5e45da8b7989ec75404e764993 ;; \
      arm64) KASM_ARCH=arm64; SHA_DEFAULT=b847429cbcf95736fdd5c3be682eea38cae4d689f012eec9c2d5f221b175d1c2 ;; \
      *) echo "不支持的架构：${TARGETARCH:-$(dpkg --print-architecture)}（只认 amd64/arm64）"; exit 1 ;; \
    esac; \
    EXPECT="${KASM_SHA256:-$SHA_DEFAULT}"; \
    OFFICIAL="https://github.com/kasmtech/KasmVNC/releases/download/v${KASM_VERSION}/kasmvncserver_debian_bookworm_${KASM_VERSION}_${KASM_ARCH}.deb"; \
    OK=0; \
    LOCAL=""; for f in /tmp/kasmvnc-cache/*.deb; do [ -f "$f" ] && LOCAL="$f" && break; done; \
    if [ -n "$LOCAL" ]; then \
      ACT="$(sha256sum "$LOCAL" | awk '{print $1}')"; \
      if [ "$ACT" = "$EXPECT" ]; then echo "使用本地缓存：$LOCAL（sha256 OK）"; cp "$LOCAL" /tmp/kasmvnc.deb; OK=1; \
      else echo "本地缓存 sha256 不符（$ACT），改走在线下载"; fi; \
    fi; \
    if [ "$OK" != 1 ]; then \
      if [ -n "$KASM_URL" ]; then CANDIDATES="$KASM_URL"; else \
        CANDIDATES=""; \
        IFS=','; for m in $KASM_GH_MIRRORS; do [ -n "$m" ] && CANDIDATES="$CANDIDATES $m$OFFICIAL"; done; unset IFS; \
        CANDIDATES="$CANDIDATES $OFFICIAL"; \
      fi; \
      for src in $CANDIDATES; do \
        echo "下载 KasmVNC：$src"; \
        if curl -fL --retry 3 --retry-delay 2 --retry-all-errors --connect-timeout 15 --max-time 300 --no-progress-meter -o /tmp/kasmvnc.deb "$src"; then \
          ACT="$(sha256sum /tmp/kasmvnc.deb | awk '{print $1}')"; \
          if [ "$ACT" = "$EXPECT" ]; then OK=1; break; fi; \
          echo "sha256 不匹配（期望 $EXPECT，实际 $ACT），换下一个来源"; rm -f /tmp/kasmvnc.deb; \
        fi; \
      done; \
    fi; \
    [ "$OK" = 1 ] || { echo "错误：KasmVNC 下载失败。可把 kasmvncserver_debian_bookworm_${KASM_VERSION}_${KASM_ARCH}.deb 放进 kasmvnc-cache/ 目录后重建，或在 build.args.KASM_URL 填可达地址。"; exit 1; }; \
    apt-get update -qq \
    && (dpkg -i /tmp/kasmvnc.deb || DEBIAN_FRONTEND=noninteractive apt-get -f install -y -qq) \
    && rm -f /tmp/kasmvnc.deb \
    && rm -rf /var/lib/apt/lists/* \
    && command -v kasmvncserver

# ---- 3) 官方 WorkBuddy 客户端（构建时自动取最新版 + 强制校验 + 记录实际版本/哈希）----
# 官方下载页没有直链，但更新接口会给 url 与 sha256hash：
#   ${UPDATE_API}?platform=workbuddy-linux-{x64,arm64}-deb
# 注意：接口哈希曾与实包不符 / 同 URL 会重传新构建 —— 这里必须按「实际下载字节的 sha256」核对并记录；
#      不匹配时默认失败，并给出用 DEB_URL + DEB_SHA256=<实际哈希> 钉死的提示。
ARG UPDATE_API=https://copilot.tencent.com/v2/update
ARG DEB_PLATFORM=""
ARG DEB_URL=""
ARG DEB_SHA256=""
ARG DEB_ALLOWED_HOSTS="download.codebuddy.cn,www.workbuddy.cn,download.workbuddy.cn,copilot.tencent.com"
ARG WB_CACHE_BUST=""
COPY docker/parse-update.mjs /tmp/parse-update.mjs
COPY docker/check-deps.mjs /tmp/check-deps.mjs
RUN set -e; \
    echo "WB_CACHE_BUST=${WB_CACHE_BUST:-}"; \
    case "${DEB_PLATFORM:-}" in \
      ""|auto) case "${TARGETARCH:-$(dpkg --print-architecture)}" in amd64) P=x64 ;; arm64) P=arm64 ;; *) echo "不支持的架构：${TARGETARCH:-$(dpkg --print-architecture)}"; exit 1 ;; esac ;; \
      x64|arm64) P="$DEB_PLATFORM" ;; \
      *) echo "DEB_PLATFORM 只能是空 / auto / x64 / arm64（收到：${DEB_PLATFORM}）"; exit 1 ;; \
    esac; \
    if [ -n "$DEB_URL" ] || [ -n "$DEB_SHA256" ]; then \
      [ -n "$DEB_URL" ] && [ -n "$DEB_SHA256" ] || { echo "DEB_URL 与 DEB_SHA256 必须成对提供"; exit 1; }; \
      URL="$DEB_URL"; SHA="$DEB_SHA256"; VER="pinned"; SRC="pinned"; \
    else \
      JSON=""; \
      for host in "$UPDATE_API" "https://www.workbuddy.cn/v2/update"; do \
        JSON="$(curl -fsS --max-time 20 --connect-timeout 10 --retry 2 "$host?platform=workbuddy-linux-${P}-deb" 2>/dev/null)" && [ -n "$JSON" ] && break; \
        JSON=""; \
      done; \
      [ -n "$JSON" ] || { echo "拿不到官方更新信息（$UPDATE_API）"; exit 1; }; \
      URL="$(printf '%s' "$JSON" | node /tmp/parse-update.mjs url)" || { echo "更新接口缺 url"; exit 1; }; \
      SHA="$(printf '%s' "$JSON" | node /tmp/parse-update.mjs sha256hash)" || { echo "更新接口缺 sha256hash"; exit 1; }; \
      VER="$(printf '%s' "$JSON" | node /tmp/parse-update.mjs version 2>/dev/null || echo "")"; \
      SRC="update-api"; \
      case "$URL" in https://*) ;; *) echo "下载地址必须是 https：$URL"; exit 1 ;; esac; \
      HOST="$(printf '%s' "$URL" | sed -n 's#^https://\([^/:]*\).*#\1#p')"; \
      OK=0; IFS=','; for h in $DEB_ALLOWED_HOSTS; do [ "$HOST" = "$h" ] && OK=1; done; unset IFS; \
      [ "$OK" = 1 ] || { echo "下载域名不在白名单：$HOST（DEB_ALLOWED_HOSTS 可加；或改用 DEB_URL+DEB_SHA256 钉死）"; exit 1; }; \
    fi; \
    echo "WorkBuddy 来源=$SRC 版本=${VER:-未知} 平台=$P 地址=$URL"; \
    curl -fL --proto '=https' --proto-redir '=https' --retry 5 --retry-delay 2 --retry-all-errors --connect-timeout 15 --no-progress-meter -o /tmp/wb.deb "$URL"; \
    ACTUAL="$(sha256sum /tmp/wb.deb | awk '{print $1}')"; \
    echo "接口/指定哈希=$SHA"; echo "实际文件哈希=$ACTUAL"; \
    if [ "$ACTUAL" != "$SHA" ]; then \
      echo "错误：sha256 不匹配（接口=$SHA，实际=$ACTUAL）。若确认该文件可信，可用 --build-arg DEB_URL=$URL --build-arg DEB_SHA256=$ACTUAL 钉死后重建。"; \
      exit 1; \
    fi; \
    DEPS="$(dpkg-deb -f /tmp/wb.deb Depends 2>/dev/null || true)"; \
    if [ -n "$DEPS" ]; then \
      MISSING="$(DEPS="$DEPS" node /tmp/check-deps.mjs)"; \
      if [ -n "$MISSING" ]; then \
        echo "官方 deb 声明的依赖未安装：$MISSING，尝试安装"; \
        apt-get update -qq && apt-get install -y --no-install-recommends $MISSING || true; \
        rm -rf /var/lib/apt/lists/*; \
        MISSING2="$(DEPS="$DEPS" node /tmp/check-deps.mjs)"; \
        [ -n "$MISSING2" ] && echo "警告：仍缺少依赖（请补 Dockerfile 第 1 步包清单）：$MISSING2"; \
      fi; \
    fi; \
    mkdir -p /opt/wb/app /opt/wb/meta; \
    dpkg-deb -x /tmp/wb.deb /tmp/wbx; cp -a /tmp/wbx/opt/WorkBuddy/. /opt/wb/app/; chmod +x /opt/wb/app/workbuddy; \
    printf 'CLIENT_VERSION=%s\nCLIENT_SHA256=%s\nCLIENT_PLATFORM=%s\nCLIENT_SOURCE=%s\nCLIENT_URL=%s\nBUILT_AT=%s\n' \
      "$VER" "$ACTUAL" "$P" "$SRC" "$URL" "$(date -u +%FT%TZ)" > /opt/wb/meta/client.env; \
    cat /opt/wb/meta/client.env; \
    rm -rf /tmp/wb.deb /tmp/wbx /tmp/parse-update.mjs /tmp/check-deps.mjs

# ---- 4) 启动脚本与配置（构建期固化，运行时不再写 /usr）----
COPY docker/entrypoint.sh      /opt/wb/bootstrap/entrypoint.sh
COPY docker/upgrade-client-inner.sh /opt/wb/bootstrap/upgrade-client-inner.sh
COPY docker/kasmvnc.yaml       /opt/wb/bootstrap/kasmvnc.yaml
COPY docker/xstartup-kasm.sh   /opt/wb/bootstrap/xstartup-kasm.sh
COPY docker/upload-server.mjs  /opt/wb/bootstrap/upload-server.mjs
COPY docker/notify.mjs         /opt/wb/bootstrap/notify.mjs
COPY docker/healthcheck.sh     /opt/wb/bootstrap/healthcheck.sh
COPY docker/selfcheck.sh       /opt/wb/bootstrap/selfcheck.sh
COPY docker/fcitx5-profile     /opt/wb/bootstrap/fcitx5-profile
COPY docker/longscroll/         /opt/wb/bootstrap/longscroll/
COPY docker/auto-signin/        /opt/wb/bootstrap/auto-signin/
COPY docker/wb-chromium        /usr/local/bin/wb-chromium
COPY docker/workbuddy.desktop  /usr/share/applications/workbuddy.desktop

RUN chmod +x /opt/wb/bootstrap/entrypoint.sh /opt/wb/bootstrap/upgrade-client-inner.sh /opt/wb/bootstrap/xstartup-kasm.sh /opt/wb/bootstrap/healthcheck.sh /opt/wb/bootstrap/selfcheck.sh \
      /opt/wb/bootstrap/longscroll/scripts/longscroll.mjs \
      /opt/wb/bootstrap/auto-signin/run.sh /opt/wb/bootstrap/auto-signin/scheduler.mjs \
      /opt/wb/bootstrap/longscroll/scripts/longscroll-mcp.mjs \
      /usr/local/bin/wb-chromium \
    && ln -sfn /opt/wb/bootstrap/longscroll/scripts/longscroll.mjs /usr/local/bin/longscroll \
    && for p in /usr/bin/chromium /usr/bin/chromium-browser; do \
         [ -e "$p" ] && [ ! -e "$p.orig" ] && mv "$p" "$p.orig" && ln -sf /usr/local/bin/wb-chromium "$p"; \
       done; \
    mkdir -p /opt/wb/home /opt/wb/run /opt/wb/logs /opt/wb/state /opt/wb/inbox /opt/wb/workspace /opt/wb/app-overlay

LABEL org.opencontainers.image.title="workbuddy-client" \
      org.opencontainers.image.version="1.3.0" \
      org.opencontainers.image.description="WorkBuddy official Linux client in a container, accessed via browser (KasmVNC)"

VOLUME ["/opt/wb/home", "/opt/wb/logs", "/opt/wb/state", "/opt/wb/inbox", "/opt/wb/workspace"]
EXPOSE 8444 6082

# 健康检查定义只在 compose 里（这里不再重复定义，避免两处参数打架）
CMD ["bash", "/opt/wb/bootstrap/entrypoint.sh"]
