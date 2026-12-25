# WorkBuddy in Docker · 在 NAS 上用浏览器跑官方桌面客户端

腾讯 [WorkBuddy](https://www.workbuddy.cn/) 提供 Windows、macOS、手机端，**也提供官方 Linux 版**（deb/rpm，x64 与 arm64），只是 Linux 包走应用商店分发、官网下载页不给直链，也没有公开的 Docker 镜像。这个项目把官方 Linux 客户端装进容器，配 KasmVNC 提供浏览器访问 —— **在极空间 / 群晖这类没有桌面的 NAS 上，也能 24 小时挂着 WorkBuddy**。

跑的是官方客户端本体，登录你自己的账号，专家、资料库、本地定时任务都是真的。

![部署后的桌面](docs/11-live-deploy.png)

## 特性

| | |
|---|---|
| 官方客户端 | 构建时从腾讯更新接口取最新 Linux 包，**强制 sha256 校验**并记录来源/版本/实际哈希；可用 build args 钉死版本 |
| 客户端热升级（v1.3.0） | `scripts/upgrade-client.sh`：`--check` 查当前/最新；`--hot` 在容器内下载官方最新 deb、校验 sha256、检查依赖、解包到 `app/` 卷（`/opt/wb/app-overlay`）后重启，**失败自动回滚**，不动镜像与登录态；`--rollback` 回上一版本/镜像内置；`--rebuild` 自动带 `WB_CACHE_BUST` 重建镜像并校验。最多保留当前+上一版本 |
| 浏览器访问 | KasmVNC 远程桌面，HTTP + Basic 认证，分辨率自适应；编码默认按 20fps / 2 线程 / 关无损帧调过 |
| 中文输入 | 内置 fcitx5 拼音（含配置工具），`Ctrl+Space` 切换；双向复制粘贴 |
| 传文件 | 桌面右下角「📎 传文件」上传页：流式落盘、同源/CSRF 校验、并发与大小上限；文件落进收件箱（VNC 本身没有文件通道，这是替代方案） |
| 上传页鉴权可关（v1.3.1） | 默认 `UPLOAD_AUTH=off`：上传页/状态页免 token，按钮链接不带 token（仅限可信内网）；设 `UPLOAD_AUTH=on` 恢复 token 校验，按钮自动带 token；上传页「去 WorkBuddy 桌面」改为真实链接 |
| 文件与状态页（v1.2.0） | 同一上传页升级为四个页签：**收件箱**（进度条、下载、删除、清空、总量配额 `INBOX_MAX_MB`、过期自动清理 `INBOX_KEEP_DAYS`）、**工作空间**（在 `/opt/wb/workspace` 内浏览/上传/下载/删除，不暴露 dotfiles/软链）、**状态**（客户端版本 vs 官方最新、进程、内存/磁盘、上传队列、长卷计数）、**剪贴板**（可选文本桥） |
| 自检与通知（v1.2.0） | `scripts/doctor.sh` 构建/网络体检（源、apt、KasmVNC、更新接口、端口、磁盘，并给出可抄的 `build.args` 修复行）；`scripts/selfcheck.sh` 运行自检；可选 Webhook / Apprise 通知（健康检查失败、上传完成、新版客户端） |
| 备份与恢复（v1.2.0） | `backup.sh` 支持保留最近 N 份（`--keep`）、`--encrypt`（age/gpg）；`restore.sh` 校验归档（拒绝对路径/`..`）、解密、停容器、恢复、拉起 |
| 可选叠加（v1.2.0） | 多实例参数化（`CONTAINER_NAME` / `*_PUBLIC_PORT` / `DATA_DIR`）；`docker-compose.tls.yml` + `Caddyfile` 自动 HTTPS 反代（远程桌面用）；`PGID` 共享目录组可写；可选文本剪贴板桥 `CLIPBOARD_BRIDGE=on` |
| 大容量目录 | `./workspace` 挂到 `/opt/wb/workspace`，并预置为默认工作空间；`./workspace/长卷` 指向长卷数据 |
| 24h 常驻 | `restart: unless-stopped` + tini + 日志轮转 + 健康检查（Xvnc / workbuddy 进程 / Web / 上传服务） |
| 性能可调 | `lite` / `balanced` / `quality` 三档（15 / 20 / 24fps + 编码线程 + 画质），按 NAS 的 CPU 取舍 |
| 多架构 | x86_64 与 ARM64 都支持（官方客户端与 KasmVNC 都按架构取包） |
| 密码与 token | VNC 密码首次启动随机生成并写入 `state/`（600），**不打印到日志**；重启复用，不再每次重启换密码。上传 token 仅在 `UPLOAD_AUTH=on` 时使用 |
| 自动签到（可选，v1.2.0） | 默认 `off`；`AUTO_SIGNIN=on` 后容器内每天 00:05 + 每 4 小时执行内置的第三方签到脚本（MIT，来源与固定提交见 `docker/auto-signin/UPSTREAM.md`）：领取本人 WorkBuddy 每日签到与成长中心奖励，支持多账号凭据快照；日志 `logs/auto-signin.log`，最近结果进 `/status` 的 `autoSignin`，仅领到奖励/异常时走通知通道。非官方接口、仅操作本人账号、默认不启用，风险自担 |
| 长卷 LongScroll | 自带 WorkBuddy Skill + MCP 连接器：四段式工作笔记、交接锚点、窗口 BM25 回查、原始会话导入、固定规则与脱敏；v1.2.0 增加 `longscroll report` 周报（[复刻说明](docs/长卷复刻说明.md)） |
| 安全默认 | 默认随机 VNC 密码；上传页默认免 token（仅可信内网）；暴露到反代/公网时设 `UPLOAD_AUTH=on`，并配 `no-new-privileges`、`cap_drop NET_RAW`；提供反代/VPN 文档 |

## 快速开始

需要 Docker + Compose。构建要能拉基础镜像（默认走国内镜像源 `docker.m.daocloud.io/library/debian:bookworm-slim`，与官方同 digest；直连 Docker Hub 可把 `build.args.BASE_IMAGE` 改回 `debian:bookworm-slim`）、访问 `download.codebuddy.cn`（WorkBuddy 包）与 KasmVNC 包（GitHub，失败自动走内置代理并校验 sha256）。镜像源也不通时见 [部署说明 §3.6](deploy/部署说明.md)。

```bash
# 1. 解压到一个目录（tar.gz 或 zip 都行）
mkdir -p /你的/路径/workbuddy && cd /你的/路径/workbuddy
tar -xzf workbuddy-client-deploy.tar.gz --strip-components=1
# zip 用法：unzip workbuddy-client-deploy.zip && cp -a workbuddy-client-deploy/. . && rm -rf workbuddy-client-deploy

# 2. 设置访问密码（可跳过：首次启动会自动随机生成并写入 state/vnc-password.txt）
bash install.sh --password '你的密码'

# 3. 在 NAS 的「Docker → Compose → 新建项目」里：
#    项目位置选这个目录 → 粘贴 docker-compose.yml → 确认构建上下文为 "." → 创建
```

首次构建 10~15 分钟（装依赖约 600MB + 下载客户端约 400~430MB），构建完容器自动启动。没有构建条件时也可在别的机器 `bash scripts/build-image.sh` 预构建后导入镜像 tar。

**预构建镜像（可选）**：仓库带一个手动 GitHub Actions 工作流 `.github/workflows/prebuilt-image.yml`（Actions →「Prebuilt image (GHCR)」→ Run workflow，输入版本号），构建 `linux/amd64 + linux/arm64` 多架构镜像并推到 `ghcr.io/zmm863-commits/workbuddy-client:<版本>`。能访问 `ghcr.io` 的 NAS/机器可直接拉取，例如 v1.3.1：

```bash
docker pull ghcr.io/zmm863-commits/workbuddy-client:1.3.1
docker tag ghcr.io/zmm863-commits/workbuddy-client:1.3.1 workbuddy-client:1.3.1
# 之后按上面步骤创建项目（compose 的 image 已是 workbuddy-client:1.3.1，本地已有镜像会直接复用）
```

访问不了 GHCR 时，仍可在别的机器 `bash scripts/build-image.sh` 生成可导入的 tar，或在 NAS 上直接构建。工作流在 GitHub 官方 runner 上构建：基础镜像走 Docker Hub、apt 走官方 Debian 源、KasmVNC 走 GitHub 直连，WorkBuddy 客户端仍从腾讯官方更新接口取最新版并校验 sha256，不依赖国内镜像源。

> **构建卡在 `load metadata … debian:bookworm-slim` / `dial tcp … i/o timeout`？** 这是拉不到 Docker Hub，不是 compose 的问题：
> ① 新版默认已走国内镜像源 `docker.m.daocloud.io/library/debian:bookworm-slim`；若你网络连它也超时，换 `docker.1ms.run/library/debian:bookworm-slim` / `dockerproxy.net/library/debian:bookworm-slim` / `hub.rat.dev/library/debian:bookworm-slim`（可用性以实测为准），或给 NAS Docker 配镜像加速；② 或他机 `docker pull debian:bookworm-slim && docker save -o debian-bookworm-slim.tar debian:bookworm-slim` → NAS「镜像 → 导入」后重建。后续若卡在 KasmVNC 下载：新版会自动换 GitHub 代理（仍校验 sha256），也可把 deb 放进 `bootstrap/kasmvnc-cache/` 离线构建。完整步骤见 [部署说明 §3.6](deploy/部署说明.md)。

打开 `http://<NAS-IP>:23880/`，用户名 `VNC_USER`（默认 `root`）、密码见 **`state/vnc-password.txt`**（或 `install.sh`/compose 里设的值），桌面里点 **Sign In** 用手机扫码登录。传文件点桌面右下角「📎 传文件」（默认 `UPLOAD_AUTH=off`，无需 token；设 `UPLOAD_AUTH=on` 时会自动带 token）。

完整步骤、配置项、排障见 **[部署说明](deploy/部署说明.md)**；外网访问/反代/安全见 **[反向代理与安全](docs/反向代理与安全.md)**；想找现成 Skill、定时任务模板，见 **[生态与扩展](docs/生态与扩展.md)**。

## 配置

### 下载源一览（默认优先国内；全部可换）

| 下载内容 | 默认来源 | 换源方式 |
|---|---|---|
| 基础镜像 `debian:bookworm-slim` | `docker.m.daocloud.io/library/debian:bookworm-slim`（国内，同官方 digest） | `build.args.BASE_IMAGE`（备选 `docker.1ms.run/...`、`dockerproxy.net/...`、`hub.rat.dev/...`，或他机 `save` 导入） |
| 系统包（apt：Chromium、fcitx5、Node.js、**python3**、xclip 等） | `http://mirrors.aliyun.com`（默认 `APT_MIRROR`，走 HTTP 以免极简基础镜像尚未装 CA 证书时 HTTPS 校验失败） | `build.args.APT_MIRROR`；备选 `http://mirrors.tuna.tsinghua.edu.cn`、`http://mirrors.ustc.edu.cn`、`http://mirrors.cloud.tencent.com`；设 `""` 回官方 deb.debian.org |
| KasmVNC 1.5.2 包 | 先 GitHub 代理前缀（`ghfast.top` / `gh-proxy.com` / `ghproxy.net`），再直连 GitHub 官方；本地 `kasmvnc-cache/` 优先；每个来源都校验 sha256 | `build.args.KASM_GH_MIRRORS`（设 `""` 只直连官方）、`KASM_URL`，或把 .deb 放入 `kasmvnc-cache/` 离线 |
| WorkBuddy 官方 Linux 客户端 | 腾讯更新接口 `copilot.tencent.com` + 下载 `download.codebuddy.cn`（国内） | `build.args.DEB_URL` + `DEB_SHA256` 钉死版本；`UPDATE_API` |
| 自动签到组件 `signin.py` | **已随镜像/部署包内置**（固定提交，运行时无需下载） | 更新镜像时替换 `docker/auto-signin/` 并同步 `UPSTREAM.md` |
| 可选 Caddy 反代镜像 | `docker.m.daocloud.io/library/caddy:2-alpine`（国内） | 环境变量 `CADDY_IMAGE`（如 `dockerproxy.net/library/caddy:2-alpine` 或 `caddy:2-alpine`） |
| 可选 autoheal 镜像 | `docker.m.daocloud.io/willfarrell/autoheal:latest`（国内） | 环境变量 `AUTOHEAL_IMAGE` |
| Python 第三方包 | **无**（自动签到脚本只用标准库；不 pip install） | — |

### 构建参数（compose 的 `build.args` 或 `docker compose build --build-arg`）

| 参数 | 默认 | 说明 |
|---|---|---|
| `DEB_PLATFORM` | 空（跟随架构） | 空/auto=按架构；可强制 `x64` / `arm64` |
| `DEB_URL` + `DEB_SHA256` | 空 | 成对填写=钉死客户端版本；留空=按官方更新接口取最新（**必须成对**） |
| `WB_CACHE_BUST` | 空 | 升级时改成任意新值（如日期时间），让「取最新客户端」那一层缓存失效 |
| `UPDATE_API` | `https://copilot.tencent.com/v2/update` | 官方更新接口 |
| `KASM_VERSION` / `KASM_URL` | `1.5.2` / 空 | KasmVNC 版本；`KASM_URL` 可覆盖为镜像/内网包地址 |
| `DEB_ALLOWED_HOSTS` | 官方下载域名列表 | 更新接口返回下载地址的域名白名单 |
| `BASE_IMAGE` | `docker.m.daocloud.io/library/debian:bookworm-slim` | 基础镜像（国内源，同官方 digest）；直连 Docker Hub 可改回 `debian:bookworm-slim`；也不通时换 `docker.1ms.run/library/debian:bookworm-slim` / `dockerproxy.net/library/debian:bookworm-slim` / `hub.rat.dev/library/debian:bookworm-slim`，或他机导入同名镜像 |
| `APT_MIRROR` | `http://mirrors.aliyun.com` | Debian apt 源主机前缀（**默认国内阿里云**，含 `python3`/xclip/Chromium 等系统包）；用 http 避免基础镜像尚无 CA 证书；可换 `http://mirrors.tuna.tsinghua.edu.cn` / `http://mirrors.ustc.edu.cn` / `http://mirrors.cloud.tencent.com`；设空回官方 deb.debian.org |
| `KASM_SHA256` | 空（内置 1.5.2 实际哈希） | 覆盖 KasmVNC 包校验值（换版本/自备包时） |
| `KASM_GH_MIRRORS` | `https://ghfast.top/,https://gh-proxy.com/,https://ghproxy.net/` | 先依次尝试这些 GitHub 代理前缀，全部失败再直连 GitHub 官方（每个来源都校验 sha256）；只直连官方就设空；本地 `kasmvnc-cache/` 优先于在线 |

### 运行环境变量（compose 的 `environment`）

| 变量 | 默认 | 说明 |
|---|---|---|
| `VNC_USER` | `root` | 登录用户名，改后旧用户名立即失效 |
| `VNC_PASSWORD` | 空 | 登录密码；留空=用 `state/vnc-password.txt`（文件不存在才首次随机生成，写 600，不打印日志）；填了=每次启动写回该文件 |
| `VNC_PASSWORD_FILE` | 空 | 可选：从容器内文件读密码（compose secrets），优先于 `VNC_PASSWORD` |
| `UPLOAD_AUTH` | `off` | 上传页鉴权：`off` = 不要求 token、按钮不带 token（仅限可信内网）；`on` = 要求 token，桌面按钮自动带 |
| `UPLOAD_TOKEN` | 空 | 上传页 token（仅 `UPLOAD_AUTH=on` 时使用）；留空=用/生成 `state/upload-token.txt` |
| `UPLOAD_PUBLIC_PORT` | `23881` | 设 `none` = 不注入「传文件」按钮、不打提示（文件走 SMB 收件箱） |
| `UPLOAD_PUBLISH_PORT` | `23881` | compose 发布到宿主机的端口（`ports` 左边）；多实例时与 `UPLOAD_PUBLIC_PORT` 一起改 |
| `INBOX_MAX_MB` | `0` | 收件箱总容量配额（MB，0=不限）；超出时上传 413 |
| `INBOX_KEEP_DAYS` | `0` | 收件箱自动清理 N 天前文件（0=关闭；启动 + 每小时） |
| `CLIPBOARD_BRIDGE` | `off` | `on` 启用 `/clip` 文本剪贴板桥（容器内 xclip + `DISPLAY=:1`） |
| `PGID` | 空 | 填 NAS 普通用户 gid：workspace/inbox 组可写 + setgid + umask 0002（不改进程 uid） |
| `NOTIFY_WEBHOOK_URL` / `NOTIFY_APPRISE_URL` | 空 | 事件通知（健康失败/上传完成/新版）；Apprise 可配 `NOTIFY_APPRISE_KEY`、`NOTIFY_APPRISE_URLS` |
| `AUTO_SIGNIN` | `off` | 可选自动签到开关：`on` 启用（非官方接口，仅本人账号，风险自担）；`off` 时仍可手动 `scripts/auto-signin.sh` |
| `AUTO_SIGNIN_AT` | `00:05` | 每日签到时间（本地时区，`TZ` 生效；HH:MM） |
| `AUTO_SIGNIN_POLL_HOURS` | `4` | 轮询间隔小时（0=关闭；轮询会补签并领成长中心，空跑不写日志不通知） |
| `AUTO_SIGNIN_RUN_ON_START` | `on` | 容器启动约 20 秒后先补跑一次轮询（适合夜间关机的 NAS）；`off` 关闭 |
| `WORKBUDDY_SERVERCHAN_SENDKEY` | 空 | 可选 Server酱 Turbo/³ SendKey（由脚本每日推送汇报；与 Webhook/Apprise 可并存） |
| `CONTAINER_NAME` / `DATA_DIR` | `workbuddy-client` / `.` | 多实例参数；`DATA_DIR=./instances/<名字>` 分开数据目录，`DESKTOP_PUBLIC_PORT` 与 `UPLOAD_PUBLISH_PORT`/`UPLOAD_PUBLIC_PORT` 换新端口 |
| `DESKTOP_PUBLIC_URL` / `UPLOAD_PUBLIC_URL` | 空 | 反代/HTTPS/路径前缀时填完整 URL（如 `https://nas.example.com/`、`https://nas.example.com/inbox`） |
| `MAX_UPLOAD_MB` | `512` | 收件箱单次上传上限（MB）；流式落盘，不占内存 |
| `PERF_PROFILE` | `auto` | `auto` 按容器 CPU/内存上限选档（≤2 核或 ≤4GB→`lite`；≥8 核且 ≥8GB→`quality`；其余 `balanced`）；也可手填 `lite`（2~6 画质/15fps/线程1）/ `balanced`（3~8/20fps/线程2）/ `quality`（4~8/24fps/auto） |
| `RESOLUTION` / `FIXED_RESOLUTION` | `1440x900` / 空 | 空则跟随浏览器窗口；填 `1280x800` 之类则固定 |
| `NODE_OPTIONS` | `--max-old-space-size=1024` | Node 堆上限（与 3g 内存限额匹配；大工作区可调大） |
| `LONGSCROLL_MCP` | `on` | 启动时把长卷 MCP 合并写入 `~/.workbuddy/mcp.json`；`off` 关闭 |
| `CHECK_CLIENT_UPDATE` | `on` | 启动后台查官方新版，有新版本只在日志提示（热升级 / 重建镜像） |
| `APP_READONLY` | `off` | 仅做 chmod 提示；root 下不构成写入限制，升级用 `scripts/upgrade-client.sh` |

端口：桌面 `23880`、上传页 `23881`（宿主侧可改，改完同步 `*_PUBLIC_PORT`；发布端口在 `.env` 用 `DESKTOP_PUBLIC_PORT` / `UPLOAD_PUBLISH_PORT`）。

## 运维与新增能力（v1.2.0）

```bash
# 构建/网络体检（构建前先跑，失败项会给可直接抄的修复行）
bash scripts/doctor.sh

# 运行自检（容器内 Xvnc/workbuddy/fcitx5 进程、服务、凭据、长卷、更新）
bash scripts/selfcheck.sh
# 或者直接看状态页：http://<NAS-IP>:23881/status（UPLOAD_AUTH=on 时加 ?token=<state/upload-token.txt>；页面「状态」页签）

# 文件页：桌面「📎 传文件」按钮进入 → 收件箱 / 工作空间 / 状态 / 剪贴板
# 收件箱/work空间管理：页面上直接下载/删除；配额与过期清理在 compose 里设 INBOX_MAX_MB / INBOX_KEEP_DAYS

# 备份与恢复（加密：设 BACKUP_AGE_RECIPIENT 或交互终端；也可 --encrypt 用 gpg）
bash scripts/backup.sh --out ./backups --keep 7 --encrypt
bash scripts/restore.sh ./backups/workbuddy-backup-<时间>.tar.gz.age --dry-run   # 只校验
bash scripts/restore.sh ./backups/workbuddy-backup-<时间>.tar.gz.age --yes      # 停容器→恢复→拉起

# 长卷周报（容器内：longscroll report --days 7 --out /opt/wb/workspace/周报.md）

# 可选自动签到（默认 off；compose 设 AUTO_SIGNIN: "on" 后才会定时运行；以下命令随时可手动执行）
bash scripts/auto-signin.sh doctor      # 检查凭据格式/客户端运行时（不联网、不领取）
bash scripts/auto-signin.sh status      # 只查今日是否已签（只读）
bash scripts/auto-signin.sh auto        # 立即执行签到 + 成长中心（幂等）
bash scripts/auto-signin.sh bind work   # 多账号：绑定当前登录账号；详见 help
```

- **可选通知**：`NOTIFY_WEBHOOK_URL`（POST JSON `{source,event,title,text,time}`）或 `NOTIFY_APPRISE_URL`（Apprise API，POST `/notify[/key]` `{title,body,type}`）。事件：`health`（仅在正常→失败时一次，恢复清标记）、`upload`/`workspace`（文件落盘后）、`update`（启动发现新版且版本变化时一次）。
- **可选剪贴板桥**：`CLIPBOARD_BRIDGE: "on"` 后，文件页多出「剪贴板」页签（读/写容器 X 剪贴板文本，需镜像内 `xclip`；图片/富文本请用传文件）。默认关闭。
- **可选 PGID**：`PGID: "1000"` 让 `workspace`/`inbox` 与新建文件对 NAS 普通用户所在组可写（setgid + umask 0002）；不改进程 uid，彻底非 root 运行仍属后续项。
- **可选 HTTPS 反代**：建 `.env` 设 `WB_DOMAIN`（+ `ACME_EMAIL`），把主 compose 的 23880/23881 改绑 `127.0.0.1` 或删除，然后 `docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d`；入口 `https://<域名>/` 与 `/inbox/`。只服务完整桌面远程访问——手机端日常用官方远程助理即可（不开任何 NAS 公网端口）。
- **多实例**：在 `.env` 设 `CONTAINER_NAME`、`DESKTOP_PUBLIC_PORT`、`UPLOAD_PUBLISH_PORT`、`UPLOAD_PUBLIC_PORT`、`DATA_DIR=./instances/<名字>`，用不同 `-p` 项目名或独立目录运行；同账号多端可能互踢，建议不同账号。
- **实验性 CLI**：`scripts/cli.sh -p "回复 ok" --max-turns 1`；是否共享桌面登录态需真机验证（若报 `Authentication required` 即不可用，详见 [长卷复刻说明](docs/长卷复刻说明.md) 末尾与周期文档）。
- **可选自动签到**：默认 `AUTO_SIGNIN: "off"`；设 `on` 并重建容器后，容器内调度每日 `AUTO_SIGNIN_AT`（默认 00:05）跑 `silent`、每 `AUTO_SIGNIN_POLL_HOURS`（默认 4）小时跑 `silent-poll`，启动 20 秒后补跑一次（`AUTO_SIGNIN_RUN_ON_START=off` 可关）。组件在镜像内 `bootstrap/auto-signin/`（第三方便携脚本 `signin.py`，MIT，固定提交与校验见 `UPSTREAM.md`；本项目的调度器与 `run.sh` 在同目录），依赖镜像新增的 `python3`；账号快照在 `state/auto-signin/accounts/`（700/600，属敏感数据，备份覆盖到 `state/`）；日志 `logs/auto-signin.log`；`/status` 的 `autoSignin` 与状态页显示最近一次结果；领到奖励或异常时通过 `NOTIFY_*` 推送。切号绑定时不要在客户端点「退出登录」，并先按上游 README 操作。**非官方接口、仅本人账号、默认关闭，账号/条款风险自担。**

## 升级客户端

客户端不在运行时自动更新；Linux 容器里有两种升级方式，都从官方更新接口取最新包并强制核对 sha256：

```bash
# 1) 先看当前版本 vs 官方最新（只读，不改任何东西）
bash scripts/upgrade-client.sh --check

# 2) 热升级（推荐，约 1~3 分钟）：容器内下载 → sha256/依赖检查 → 解包到 app/ 卷 → 重启验证
#    失败自动回滚；不动镜像、不动 home/ 登录态
bash scripts/upgrade-client.sh --hot

# 3) 重建镜像（约 10~15 分钟；自动带 WB_CACHE_BUST，不带会命中旧客户端缓存）
bash scripts/upgrade-client.sh --rebuild
# 或钉死某个官方包（成对）：
bash scripts/upgrade-client.sh --rebuild --pin-url https://.../workbuddy.deb --pin-sha256 <sha256>

# 4) 回滚热升级（回上一 overlay；没有上一版本则回镜像内置）
bash scripts/upgrade-client.sh --rollback
```

说明：

- **热升级**需要 compose 带 `app` 卷挂载（v1.3.0 默认已带：`${DATA_DIR:-.}/app:/opt/wb/app-overlay`）。overlay 存在时，入口会优先使用**版本严格高于镜像内置**的客户端；重建镜像到同版本或更新版本后自动改用镜像内置版本。`app/` 不随备份打包，体积约 1~2GB/版本，最多保留 2 份。
- **重建镜像**失败不影响旧镜像/当前容器；成功后自动 `docker compose up -d --force-recreate` 并等待 workbuddy 进程就绪，再比对官方最新版本。没有构建环境时可用 GHCR 预构建镜像（`ghcr.io/zmm863-commits/workbuddy-client:<版本>`，拉取后 tag 成 compose 的镜像名），或在别处 `bash scripts/build-image.sh` 构建并导入镜像 tar（升级时记得带新的 `WB_CACHE_BUST`）。
- 启动日志会打印当前客户端版本与来源（镜像内 `/opt/wb/meta/client.env` 或热升级目录）；`/status` 的 `client.appSource`/`client.imageVersion` 与 `selfcheck.sh` 也会显示来源。应用内点「更新」不会生效，请不要依赖。
- 多实例用 `CONTAINER=<容器名> bash scripts/upgrade-client.sh ...`；`--rebuild` 需在含 `docker-compose.yml` 的部署项目目录运行。

## 目录

```
Dockerfile              # 依赖 + KasmVNC + 官方客户端，全部在构建阶段装好
docker-compose.yml      # 唯一入口：创建项目时构建
docker/                 # 容器内脚本与配置（entrypoint / KasmVNC / 输入法 / 上传页 / 长卷 Skill）
deploy/部署说明.md       # 完整部署手册（架构、配置、调优、排障）
deploy/install.sh       # 可选：写入密码到 state/、建目录
docs/                   # 截图、工程说明、生态与扩展、长卷复刻说明、反向代理与安全
docker/Caddyfile / docker/docker-compose.tls.yml  # 可选 Caddy HTTPS 反代叠加
scripts/pack.sh         # 打部署包
scripts/build-image.sh  # 预构建镜像 tar（跨架构需 buildx）
scripts/backup.sh       # 停容器 → 备份（--keep N 轮转，--encrypt age/gpg）→ 拉起
scripts/restore.sh      # 校验/解密/停容器/恢复/拉起（--dry-run 只校验）
scripts/doctor.sh       # 构建/网络体检（BASE_IMAGE、apt、KasmVNC、更新接口、端口、磁盘）
scripts/selfcheck.sh    # 宿主入口：docker exec 容器内自检
scripts/upgrade-client.sh # 客户端升级：--check / --hot / --rebuild / --rollback
.github/workflows/prebuilt-image.yml # 手动预构建多架构镜像（GHCR，amd64+arm64）
scripts/cli.sh          # 实验性：内置 CodeBuddy CLI 无头入口（默认不启用，先真机验证）
scripts/auto-signin.sh  # 可选自动签到：docker exec 手动查询/绑定/执行（AUTO_SIGNIN=off 时也能用）
docker/auto-signin/     # 可选签到组件：上游 signin.py（MIT，UPSTREAM.md 固定提交）+ 本项目 scheduler.mjs / run.sh
scripts/restart-daily.sh# 可选：每天重启（-t 30）
docs/开发周期-v1.3.1-*.md # 本周期的技术文档（全部改动/理由/验证/未完成项）
```

## 说明与边界

- **不是官方项目**，与腾讯无关；仓库里**不含任何腾讯二进制**，构建时由你的机器从官方渠道下载。
- 官方支持形态是 Windows/macOS 桌面端与手机端；容器的 Linux 客户端属于非常规用法。
- 后端始终在腾讯云：断网、账号失效、腾讯改协议都会直接影响使用。
- 没有 GPU，软件渲染，**流畅度不如本地客户端**；这是硬件天花板，不是配置没调好。
- **不要把 23880 / 23881 直接暴露公网**；外网请走 VPN 或 HTTPS 反代 + 额外认证，见 [反向代理与安全](docs/反向代理与安全.md)。
- 容器内以 root 运行 Electron/Chromium（`--no-sandbox`），这是已知安全边界；不要把桌面端口暴露给不可信网络。

## License

脚本与文档：[MIT](LICENSE)。WorkBuddy 本体为腾讯专有软件，版权归腾讯，使用须遵守其用户协议。

---

整理：泡泡猫 · 公众号 **paopaocat888**
