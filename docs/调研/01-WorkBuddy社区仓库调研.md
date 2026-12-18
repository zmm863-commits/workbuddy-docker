# WorkBuddy 社区仓库调研：给 workbuddy-docker 的优化输入

> 调研日期：2026-12-18（star / 更新时间均为当日 GitHub API 快照）
> 调研对象：GitHub 上与腾讯 WorkBuddy / CodeBuddy（桌面端、Linux 包、远程桌面、NAS、CLI、自动化、Skills/MCP、账号池）相关的社区仓库
> 配套基线：`workbuddy-docker` v1.0.4（Dockerfile / entrypoint / upload-server / healthcheck / compose / xstartup / kasmvnc.yaml / README / 部署说明 / 开发周期-v1.0.4）
> 本文只做调研登记与建议，**未改动项目其它文件，未打包、未提交、未重启任何服务**。

## 0. 调研方法与边界

- 用认证 GitHub API 跑了 **57 组关键词**搜索（`workbuddy`、`docker`、`linux`、`remote`、`novnc`、`kasmvnc`、`nas`、`fnos`、`极空间`、`群晖`、`skill`、`mcp`、`connector`、`cli`、`codebuddy`、`headless`、`workbuddy2api`、`scheduled`、`定时任务`、`signin`、`自动签到` 等），去重 **1185** 个仓库；按名称/描述筛出 100+ 直接相关项，精读 40+ 个仓库的 README、目录树与关键文件（Dockerfile、entrypoint、启动脚本、systemd unit、nginx、CLI 调用、CDP 桥、打包清单）。
- 只拉取 raw 文件与 GitHub API，不整仓 clone；**未下载 400MB 官方 deb，未在本机运行 WorkBuddy 客户端**。文中「实测/证据」均为**上游仓库作者记录**，凡未复验处已注明「未查证」。
- 当前官方更新接口（2026-12-18 实测）：`workbuddy-linux-x64-deb` 最新 `5.11.8.45417984`，`supportsFastUpdate:false`；接口 `sha256hash` 与 ziyue67 索引里的 `api_sha256` 一致，但**真实文件哈希本轮未重新下载核验**。
- 项目已有 `docs/生态与扩展.md` 是一份较粗的索引；本文重点在**容器化 / 远程访问 / 自动化 / CLI 的可落地做法与反模式**，并尽量给到具体文件依据。

### 一句话结论

1. 官方 Linux 包可用，但**官方更新接口的哈希/包内容并不稳定**（同版本号原地重传、接口哈希曾被实测证伪）——构建自动解析必须带来源校验、双哈希留痕与可控回退；「重建镜像」就是 Linux 版的更新路径。
2. 容器里最值得补的硬能力：**上传页鉴权**、**上传服务进健康检查**、**依赖从 deb 控制段自动校验**、**门户/桌面运行时补齐**、**Node 堆与 TMPDIR 按 NAS 小内存/小 tmpfs 适配**。
3. 剪贴板中文/图片是 VNC 系方案的共同痛点；KasmVNC 的自带剪贴板是否覆盖中文与图片**需要在真实桌面里实测**，若不行再引入「同源 HTTP 剪贴板桥」。
4. **CLI 无头服务**（`codebuddy --serve` / `-p`）是社区里成熟的新形态，和桌面端是两条路线；可作为**独立可选 profile**评估，不替换现有 KasmVNC 桌面。
5. 自动签到、账号池、OpenAI 反代、CDP 注入、app.asar 字节补丁：**社区很大（最高 5k+ star），但风控/条款/稳定性风险高，本项目只登记、不内置**。

---

## ① 仓库全景表

### A. 容器 / 远程桌面 / Linux 运行（核心参考）

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [zmm863-commits/workbuddy-docker](https://github.com/zmm863-commits/workbuddy-docker) | 0 | 2026-11-19 | Shell | Docker + KasmVNC | 与本项目同思路的公开镜像（旧版，含旧口令），可当历史对照 |
| [zuodila/workbuddy-remote](https://github.com/zuodila/workbuddy-remote) | 5 | 2026-12-16 | JS/Python | 无头 Xvfb + openbox + x11vnc + noVNC + Nginx | 桌面应用常驻 NAS；剪贴板 UTF-8/图片桥、xrandr 自适应窗口、systemd |
| [Kano-u/workbuddy-novnc](https://github.com/Kano-u/workbuddy-novnc) | 0 | 2026-12-16 | Shell | Xvfb + jwm + x11vnc + noVNC（无 Docker） | 极简栈；pid 文件 + cmdline 校验；沙箱 10 分钟清进程需重拉 |
| [thomasWeise/workbuddy_plain](https://github.com/thomasWeise/workbuddy_plain) | 0 | 2026-11-19 | Shell/Dockerfile | Docker（Ubuntu + 软件渲染 + 非 root） | 官方 deb 的「plain」容器；bwrap/headless CLI、系统运行时复用、DBus/portal 细节 |
| [hacksmo/workbuddy-remote](https://github.com/hacksmo/workbuddy-remote) | 1 | 2026-12-17 | JS/Python | CDP(9333) + 反向 SSH 隧道 | 浏览器远程完整对话/队列/真终端；token、局域网直连、Nginx 长连接 |
| [vergess3/workbuddy-remote](https://github.com/vergess3/workbuddy-remote) | 203 | 2026-11-26 | JS | 复用官方 app.asar WebUI + CDP 桥 | 隐藏窗口、密码哈希、模型密钥脱敏、刷新不重启主进程 |
| [lue-trim/codebuddy-docker](https://github.com/lue-trim/codebuddy-docker) | 0 | 2026-11-17 | Dockerfile | Node 22 + CodeBuddy CLI `--serve` | 容器化 CLI WebUI/REST；PUID/PGID、`DISABLE_AUTOUPDATER=1`、设置文件 600 |
| [WindoC/codebuddy-gateway](https://github.com/WindoC/codebuddy-gateway) | 4 | 2026-10-02 | JS | 容器内 CLI + SSH + 网关 | `codebuddy -p` 无头调用、工具禁用清单、最大轮次/超时、自动重启 |
| [The-garden-of-sinner/token-trace](https://github.com/The-garden-of-sinner/token-trace) | 4 | 2026-11-14 | Python | 只读本地 Session 分析 | 零 JS 服务端渲染、纯标准库、麒麟/UOS 实测；可做可选 sidecar |

### B. Linux 安装 / 打包 / 取包（官方 deb/rpm 链路）

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [ziyue67/workbuddy-linux](https://github.com/ziyue67/workbuddy-linux) | 90 | 2026-12-17 | Shell | 一键安装 + 版本索引 | 四通道索引；TLS 1.3 修复；同版本重传证据；实测哈希 |
| [jiashuaibei/workbuddy-linux](https://github.com/jiashuaibei/workbuddy-linux) | 81 | 2026-12-14 | Python | 官方原包追踪与镜像 | 域名白名单、重定向校验、来源证据、接口哈希 vs 实测哈希 |
| [acgq/workbuddy-linux](https://github.com/acgq/workbuddy-linux) | 30 | 2026-12-14 | Python/Shell | 非官方 deb / AUR 打包 | 从 macOS 版构建 Linux 包；Active 兼容补丁可参考 |
| [JipZeonGit/workbuddy-linux](https://github.com/JipZeonGit/workbuddy-linux) | 24 | 2026-10-31 | Shell | macOS→Linux 移植工具链 | Electron 补丁、native module 审计、打包脚本 |
| [mhzsajan/workbuddy-linux](https://github.com/mhzsajan/workbuddy-linux) | 3 | 2026-12-02 | Shell | 同上前移植 | porting-notes 记录原生模块/兼容问题 |
| [gpt4omni/workbuddy-appimage](https://github.com/gpt4omni/workbuddy-appimage) | 2 | 2026-11-06 | Shell | AppImage 构建 | 从 macOS 构建 AppImage；对官方 Linux deb 路线参考有限 |
| [JipZeonGit/codebuddy-ide-cn-linux](https://github.com/JipZeonGit/codebuddy-ide-cn-linux) | 14 | 2026-10-17 | Shell/Node | CodeBuddy IDE Linux 打包 | deb/rpm/AppImage/AUR 打包与补丁记录 |

### C. NAS / fnOS 封装与远程形态

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [mclhm8182/workbuddy-fnOS-installer](https://github.com/mclhm8182/workbuddy-fnOS-installer) | 62 | 2026-12-16 | Shell | fnOS FPK（不内置二进制） | 小内存 V8 堆分档、小 `/tmp` 规避、headless bundle、AUTH_MODE、存储池布局 |
| [1736608552/workbuddy-fnos](https://github.com/1736608552/workbuddy-fnos) | 1 | 2026-12-17 | JS | fnOS 原生 WebUI 适配层 | 反代官方 WebUI + Node 22，不串流；Brotli/Gzip、上传桥、错误采集 |
| [rua-aaa/workbuddy-fnos-fpk](https://github.com/rua-aaa/workbuddy-fnos-fpk) | 1 | 2026-12-13 | JS/Bash | FPK 自动构建 | 从官方 deb 解包生成 FPK；ASAR 提取与二进制还原脚本 |
| [MisiteQ/qdassistant](https://github.com/MisiteQ/qdassistant) | 0 | 2026-10-28 | Python | fnOS FPK 应用 | 7×24 常驻 + 自动签到；fnOS 网关并发串行化、Unix 套接字回退、升级保护 |

### D. 自动化 / 定时 / CLI / 会话管理

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [88lin/workbuddy-auto-signin](https://github.com/88lin/workbuddy-auto-signin) | 3208 | 2026-12-18 | Python | 签到脚本 | 读本机登录态、定时双模式、成长中心轮询（逆向接口，仅登记） |
| [L0NE-6/WorkBuddy-Daily](https://github.com/L0NE-6/WorkBuddy-Daily) | 863 | 2026-12-18 | Python | 签到 + 报告 | Token 续期/锁/原子写、任务回读、青龙/Actions、多语言 |
| [Tencent/workbuddy-bench](https://github.com/Tencent/workbuddy-bench) | 504 | 2026-12-17 | Python | 官方评测基准 | Docker sandbox 跑 `codebuddy-code/<ver>` CLI；官方认可无头路线 |
| [M87shaonv/workdaddy-M87](https://github.com/M87shaonv/workdaddy-M87) | 280 | 2026-12-18 | JS | 桌面增强（CDP 注入） | 多账号、会话同步/共享池、免打扰、中断续写、暂存提示词 |
| [magicapple123/workbuddy-shift](https://github.com/magicapple123/workbuddy-shift) | 259 | 2026-12-18 | Rust | 多账号管理器 | 切号、会话复制/同步/分歧、积分到期、限流恢复、CLI 轮换 |
| [Luminousyyh/skill-wb-exec](https://github.com/Luminousyyh/skill-wb-exec) | 104 | 2026-12-17 | Python | DSH 插件 | 无头 `codebuddy -p` 派工：stdin prompt、stream-json、schema、worktree |
| [xiaoliuzhuan666/workbuddy-account-migrate](https://github.com/xiaoliuzhuan666/workbuddy-account-migrate) | 95 | 2026-12-18 | Python | 数据迁移 | 会话/项目数据位置与跨机迁移；数据隔离地图 |
| [HMuSeaB/wbmux](https://github.com/HMuSeaB/wbmux) | 15 | 2026-12-15 | Go | 多环境协同 + 本地代理 | 国内/国际版一份安装双后端（环境变量覆盖）；会话导出；CDP 面板 |
| [HanoCode/BuddyBot](https://github.com/HanoCode/BuddyBot) | 41 | 2026-12-16 | Go | 账号池 + 网关 | CDP 注入 + OpenAI 反代 + 自动签到（逆向/风控） |
| [HRuiCcc/RuiC-freebuddy](https://github.com/HRuiCcc/RuiC-freebuddy) | 15 | 2026-11-26 | JS | 桌面增强（CDP） | 本机回环面板、解密登录文件、秒切（约 4s）、只读会话 |
| [xingtu1996/xingtu-scheduled](https://github.com/xingtu1996/xingtu-scheduled) | 2 | 2026-11-08 | Python | 定时任务 Registry | 工具中立清单；触发/cwd/prompt/产物/失败留痕；落盘判完成 |
| [21967201/wb-scheduler](https://github.com/21967201/wb-scheduler) | 0 | 2026-08-11 | JS | Cloudflare Worker Cron | 调 `api.workbuddy.tencent.com/v2/automation/trigger` 双触发；仍需本地在线 |

### E. Skills / MCP / 生态索引

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [infometa/workbuddyskills](https://github.com/infometa/workbuddyskills) | 495 | 2026-12-18 | HTML/MD | 离线归档 | skills/connectors/experts 大归档（约 4.9 万文件） |
| [sandbaseai/workbuddy-skill](https://github.com/sandbaseai/workbuddy-skill) | 11 | 2026-12-07 | Python | Skill Atlas | 21k+ 公共 Skill 检索与审阅包 |
| [sandbaseai/awesome-workbuddy](https://github.com/sandbaseai/awesome-workbuddy) | 11 | 2026-11-23 | Python | 资源目录 | 社区资源/技能/MCP 导航，带发现与审计流程 |
| [yehuzi2026/workbuddy-skills-hub](https://github.com/yehuzi2026/workbuddy-skills-hub) | 6 | 2026-12-07 | Python | 中文技能集 | 75 个中文实战技能，10 大类 |
| [normalpeople553/workbuddy-mcp-oauth-guide](https://github.com/normalpeople553/workbuddy-mcp-oauth-guide) | 2 | 2026-11-13 | Python | MCP OAuth 排障 | 远程 HTTP MCP 的 OAuth 2.1 + PKCE；回调 URI 白名单 |

### F. 逆向 API / 账号池网关（**只登记，不建议内置**）

| 仓库 | ★ | 最近更新 | 语言 | 形态 | 一句话 |
|---|---:|---|---|---|---|
| [linguo2625469/workbuddy2api-panel](https://github.com/linguo2625469/workbuddy2api-panel) | 5200 | 2026-12-18 | Go | 账号池 → OpenAI API + 面板 | 自动任务中心、积分任务、配置热更新 |
| [ithtelab/workbuddy-manager](https://github.com/ithtelab/workbuddy-manager) | 3577 | 2026-12-18 | Python | 账号池管理控制台 + 反代 | 扫码纳管、保活、密钥分发、IP/模型白名单、日志 |
| [HanawaBanana/workbuddy2api](https://github.com/HanawaBanana/workbuddy2api) | 174 | 2026-12-18 | Go | 反代延续仓库 | 原 Sliverkiss/workbuddy2api 删库后的延续 |
| [baiyea/workbuddy2api-ui](https://github.com/baiyea/workbuddy2api-ui) | 119 | 2026-12-18 | Go | 反代 + compose 部署 | 桌面 exe / Docker Compose、自动签到、多账号轮换 |

> 未在表中但同类的还有 CangShui/workbuddy-gateway、cookyecat/starmux、yazzang-homelab/workbuddy-cli-gateway 等；原则相同：**依赖逆向接口或账号池，默认不进入本项目**。

---

## ② 逐仓库可借鉴点（按主题）

### 2.1 客户端与运行时

**ziyue67/workbuddy-linux（安装与版本）**
- 官方更新接口四个通道：`workbuddy-linux-{x64,arm64}-{deb,rpm}`，返回 `version`、`url`、`sha256hash`、`timestamp`。官方 deb 依赖都是发行版标准库（`libgtk-3-0 libnotify4 libnss3 libxss1 libxtst6 xdg-utils libatspi2.0-0 libuuid1 libsecret-1-0` 等），Linux 官方没有 Arch 包。
- **重要坑**：接口 `sha256hash` 曾在 5.5.6 上被实测证伪；且腾讯会在**版本号、构建号、CDN 文件名都不变**时往同一 URL 重传新构建（2026-09-26 与 10-02 体积/哈希不同）。因此「看版本号判断是否最新」不可靠，必须看**实际下载字节的 size + sha256**。
- **`supportsFastUpdate:false`**：应用内点更新只会提示「前往官网下载」，Linux 用户走不通；Linux 的更新方式就是重新下载安装。对容器来说 = **重建镜像**。
- `scripts/fix-tls.sh`（[源码](https://github.com/ziyue67/workbuddy-linux/blob/main/scripts/fix-tls.sh)，issue #1）：5.6.2 的 Electron 内置 Node 默认 TLS 1.2 ClientHello 被边缘节点静默丢弃，表现为「点登录没反应 / 聊天一直转圈」；修法是把 main 进程、daemon 入口、`resources/app.asar.unpacked/cli/bin/{codebuddy,cbc-prewarm,codebuddy-lowmem}` 全部注入 `DEFAULT_MIN_VERSION="TLSv1.3"`，并用等长字节替换避免重打 asar；升级后补丁会丢。**这是版本相关的字节补丁，不应默认内置**，但排障手册应收录。
- 证据链接：[README](https://github.com/ziyue67/workbuddy-linux/blob/main/README.md)、[install.sh](https://github.com/ziyue67/workbuddy-linux/blob/main/install.sh)、[checksums.json](https://github.com/ziyue67/workbuddy-linux/blob/main/checksums.json)。

**jiashuaibei/workbuddy-linux（来源校验）**
- 只允许最终 URL 落在 `www.workbuddy.cn` / `download.codebuddy.cn` 的 HTTPS 地址，**重定向每一跳都校验**；把接口给的 `reportedSha256` 与实测算出的 `actualSha256` 分开记录，`match/mismatch/not-provided` 明确标注（[publish_official.py](https://github.com/jiashuaibei/workbuddy-linux/blob/main/scripts/publish_official.py)）。
- 定时检查状态与版本事实分开存，失败保留上次有效数据。对本项目：**更新解析函数不要只 sed 取字段**，应解析 JSON、校验域名、记录实际哈希；构建失败时给出「可钉死 DEB_URL/DEB_SHA256」的明确提示。

**thomasWeise/workbuddy_plain（无头容器化细节）**
- 镜像里装了 `bubblewrap`、`dbus`、`xdg-desktop-portal`、`xdg-desktop-portal-gtk`、`adwaita-icon-theme`、字体、`dunst`、`xauth` 等；启动前 ping `org.freedesktop.portal.Desktop` 与 GTK portal。
- 环境：`ENABLE_LINUX_SANDBOX_CLI=1`、`WORKBUDDY_ENABLE_LINUX_SANDBOX_CLI=1`、`WB_SANDBOX_BACKEND=bwrap`；`GDK_BACKEND=x11`、`XDG_SESSION_TYPE=x11`、`XDG_CURRENT_DESKTOP=GNOME`；`LIBGL_ALWAYS_SOFTWARE=1`、`GALLIUM_DRIVER=llvmpipe`、`MESA_LOADER_DRIVER_OVERRIDE=swrast`。
- 用 `dbus-run-session` 包裹会话、`setpriv --inh-caps=-all --ambient-caps=-all` 以**普通用户**运行，并预建 `.workbuddy/app/Crashpad` 等目录（注释指出 `SingletonLock` 需要 home 可写）；启动参数为 `--no-sandbox --disable-gpu --ozone-platform=x11 --disable-dev-shm-usage --disable-crash-reporter`。
- `use_system_runtimes.sh` 把官方 deb 自带 ~596MB 的 Python/Node 运行时通过软链重定向到系统版本（注意：整个 venv 根目录要链过去，不能只链 `bin`，否则 `pyvenv.cfg` 丢失；Node 目录只能含 node 相关可执行文件，避免遮蔽 python）。对我们是**可选的镜像瘦身方向**，但要实测客户端是否兼容。
- 证据：[Dockerfile](https://github.com/thomasWeise/workbuddy_plain/blob/main/Dockerfile)、[start_session.sh](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/start_session.sh)、[start_workbuddy.sh](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/start_workbuddy.sh)、[use_system_runtimes.sh](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/use_system_runtimes.sh)。

**lue-trim/codebuddy-docker（CLI 常驻形态）**
- 官方 `@tencent-ai/codebuddy-code` CLI 可用 `codebuddy --serve --host --port --agent cli --permission-mode default --base-path ... --auth password|none` 常驻为 WebUI/REST/ACP 服务；`DISABLE_AUTOUPDATER=1`。
- 首次启动把随机密码与 `gateway.auth` 写入 `settings.json`（mode 600），之后沿用；支持 `PUID/PGID` 对齐宿主机用户；入口带参数时直接 `exec` 传入命令（便于 `docker run ... codebuddy --login`）。
- 证据：[Dockerfile](https://github.com/lue-trim/codebuddy-docker/blob/main/Dockerfile)、[docker-entrypoint.sh](https://github.com/lue-trim/codebuddy-docker/blob/main/docker-entrypoint.sh)。

**acgq / JipZeonGit / mhzsajan / gpt4omni（macOS 移植路线）**
- 都是把 macOS 版改造成 Linux 可运行包的社区尝试，维护 native module 补丁与 Electron 兼容项；**本项目直接使用官方 Linux deb，不需要移植**，其价值仅在 Electron 启动参数/兼容排障参考。

### 2.2 性能与资源

**mclhm8182/workbuddy-fnOS-installer**
- **V8 堆按机器内存分档**：总内存 <3GB → `--max-old-space-size=768`，<12GB → 1024，再大 → 1536；注释明确 Node 堆外还要 100~200MB。对本项目 `deploy.resources.limits.memory: 3g` 的容器，建议显式设 `NODE_OPTIONS=--max-old-space-size=1024`（或按 3g 上限的 1/3 调），减少被 OOM 杀前把系统拖到 swap 抖动的概率。
- **小 `/tmp` 问题**：ARM NAS（如 OEC）`/tmp` 是 977MB tmpfs，装不下 400MB deb；安装器把暂存改到存储池，并设 `TMPDIR="$BASE/tmp"`。容器里 Electron/Chromium/安装包解压也会写 `/tmp`；项目当前 `/tmp` 在容器可写层，NAS 的容器目录空间有限，建议把 `TMPDIR` 指到挂载卷（如 `/opt/wb/state/tmp` 或 `/opt/wb/workspace/.tmp`）并定期清理。
- **包结构变化**：WB 5.6.2 起官方 deb 不再带完整 CLI bundle（`resources/app.asar.unpacked/cli/dist/codebuddy.js`），直接 `require('../dist/codebuddy')` 会 `MODULE_NOT_FOUND`（issue #2/#4），官方开关 `CODEBUDDY_FORCE_HEADLESS_BUNDLE=1` 指向体积更小的 `codebuddy-headless.js`；更老版本是 `CODEBUDDY_FORCE_LITE_WB_BUNDLE=1`；`CODEBUDDY_WEB_UI_ROOT` 指定 `cli/dist/web-ui`。这提醒我们：**如果未来在容器里调用内置 CLI，必须探测包结构/版本并设置对应环境变量**。
- `AUTH_MODE=password|none` 用文件切换；**默认 `none` 是其被诟病点**（无密码），我们应保持随机密码/鉴权默认开启。
- 访问认证备注：腾讯 SSO 扫码由网关主动轮询，**不需要把网关暴露公网**；不要设 `CODEBUDDY_BASE_URL`（会导致模型调用走错地址）。
- 证据：[install_funcs.sh](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/apps/workbuddy-installer/cmd/lib/install_funcs.sh)、[README](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/README.md)。

**thomasWeise / zuodila**
- thomasWeise 显式用软件渲染变量（llvmpipe/swrast），并用 `GDK_BACKEND=x11` 避免 Wayland 探测；zuodila 用 Xvfb 2560×1600 上限 + `xrandr --fb` 跟随客户端窗口。
- Kano-u 的 `deploy.sh` 用 pid 文件 + `/proc/$pid/cmdline` 校验「这个 pid 真的是我们要停的进程」，避免 PID 复用误杀；项目现有 xstartup `pkill -x xmessage` 作用域较窄风险低，但健康检查/清理脚本可借鉴 cmdline 校验思路（详见 2.3/2.6）。
- 证据：[Kano-u deploy.sh](https://github.com/Kano-u/workbuddy-novnc/blob/main/deploy.sh)、[zuodila start-wb.sh](https://github.com/zuodila/workbuddy-remote/blob/main/scripts/start-wb.sh)。

### 2.3 文件与剪贴板

**zuodila/workbuddy-remote（剪贴板桥，最详细的上游实践）**
- 根因：RFB 的 `ClientCutText`/`ServerCutText` 只按 **ISO-8859-1** 处理，x11vnc 会把非 ASCII 变 `?`；图片在协议里没有通道，某些实现会把图片降级成文件名/MIME 字符串。
- 方案：**绕开 RFB 剪贴板**，用同源 HTTP 桥读写 X 剪贴板（[clipboard.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/clipboard.md)）：
  - `GET /clip/get` 返回 `{seq,kind,text,mime,url}`；`GET /clip/image/get?seq=N` 拿图片原始字节；`POST /clip/set` 写 UTF-8 文本到 CLIPBOARD+PRIMARY；`POST /clip/image`（`X-Mime`）写图片；`GET /clip/resize?w=&h` 调 xrandr；`GET /clip/health`。
  - 关键设计：**先查 `xclip -o -t TARGETS` 判图片 MIME，图片绝不能被当文本读**；用**内容签名去重**防止「浏览器推上去 → 远端读到 → 再推回来」回环；图片写回本机时 `navigator.clipboard.write` 在失焦会抛错，用 `execCommand('copy')` 兜底；统一转 PNG；**不要同时跑 autocutsel**（会抢所有权导致图片粘贴偶发失败）；`xclip -i` 会 fork 常驻子进程，Python 调它写剪贴板时必须 `DEVNULL` 且不捕获输出，否则 8 秒超时误判。
  - 同源反代：Nginx 把 `/clip/` 反代到 `127.0.0.1:8137`，复用页面的 Basic Auth，不需要第二套口令；`proxy_buffering off`；VNC/x11vnc/websockify 只绑回环，唯一入口是 TLS 网关。
- 对容器项目的启示：KasmVNC 自带 `data_loss_prevention.clipboard`，**是否真的支持中文文本 + 图片双向需要实测**；若不支持，不要试图改 RFB 前端编码，而应引入 HTTP 桥（或至少在文档说明图片粘贴路径：用上传页）。若引入桥，需单独鉴权（KasmVNC 的 Basic 认证不能直接被上传/桥服务复用）。
- 证据：[clipboard.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/clipboard.md)、[workbuddy.conf](https://github.com/zuodila/workbuddy-remote/blob/main/scripts/nginx/workbuddy.conf)、[security.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md)。

**1736608552/workbuddy-fnos（WebUI 适配层的文件能力）**
- 适配层不是串流：`adapter/server.mjs` 反代官方 WebUI，注入浏览器端 Electron/IPC shim；其中补了 `POST /_wb/upload-attachment` 与浏览器本地文件选择桥接、`GET /_wb/local-file` + `local-file://` 改写（修复连接器图片裂图）、`GET /_wb/ext/` 同源扩展代理、`POST /_wb/client-error` 前端错误采集；静态资源开 **Brotli/Gzip** 与缓存头；骨架屏超时 25s→60s；登录态用 `workbuddy_token` cookie + `token` 查询参数完成一次性换票；退出登录除写标记还会把 auth 文件挪走，避免桌面守护进程用磁盘 session 自动恢复。对我们是**完全不同的形态参考**，非 VNC 路线的性能上限更高但版本耦合重。
- 证据：[server.mjs](https://github.com/1736608552/workbuddy-fnos/blob/main/adapter/server.mjs)、[patch-runtime.mjs](https://github.com/1736608552/workbuddy-fnos/blob/main/scripts/patch-runtime.mjs)。

**本项目上传页的对照**
- 现有流式落盘、文件名清洗、重名 `-2`、临时文件清理、413/400 明确错误，已经比社区多数方案完善；缺口在**访问控制**（任何人打开 23881 就能读写收件箱列表）、**健康检查**与**可选进度/删除/下载**（v1.0.4 自己列出的未做项）。

### 2.4 登录态与更新

- **登录态 = 数据资产**：`./home` 里的 `~/.workbuddy` 是登录态、会话、项目、定时任务；`thomasWeise` 特别提醒 `SingletonLock` 需要 home 可写、Crashpad 目录要存在并 chown；`M87` 注释列出三平台数据根目录（Linux `$XDG_CONFIG_HOME`），`magicapple123/workbuddy-shift` 和 `xiaoliuzhuan666/workbuddy-account-migrate` 都强调会话/项目/任务数据跨机迁移。对我们：备份说明应明确 `./home` + `./workspace`，并提示应用运行中备份 SQLite/日志可能不一致（**社区做法多要求先停容器再打包**，本项目未实测在线备份一致性）。
- **更新**：`ziyue67` 证明 Linux 客户端应用内更新不可用，`supportsFastUpdate:false`；我们的「重建镜像」路径正确，应写明**更新 = 改 `DEB_URL/DEB_SHA256` 或直接 `docker compose build --pull`**，并记录当前版本与实际哈希。`APP_READONLY=on` 可防误写 `/opt/wb/app`，建议评估默认开启或至少在文档推荐。
- **国内/国际版**：`HMuSeaB/wbmux` 用环境变量覆盖产品配置、不改安装目录来复用一套安装；`L0NE-6` 提醒国际版（workbuddy.ai）与国内版 token 不通用。我们的 `DEB_PLATFORM` 只区分架构，**版本/站点切换未支持，也未查证官方客户端是否有环境变量可切**，暂不建议猜。
- **TLS**：`ziyue67` issue #1 的 TLS 1.3 问题是最典型的「登录/聊天网络假故障」；容器用户如果走特定网络，值得在排障文档里给出「先 `curl` 同域名确认，再考虑 pin 版本或 TLS 修复」。**不要默认 patch asar**。
- 证据：[mclhm8182 README](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/README.md)、[wbmux README](https://github.com/HMuSeaB/wbmux/blob/main/README.md)、[ziyue67 fix-tls.sh](https://github.com/ziyue67/workbuddy-linux/blob/main/scripts/fix-tls.sh)。

### 2.5 远程协议与安全（社区方案对比）

- **KasmVNC + 直接端口（本项目）**：完整桌面、最少维护、官方客户端本体；但 `http + Basic` 默认明文，必须靠可信局域网/反代 TLS；`network.ssl.require_ssl` 目前为 false，`kasmvnc.yaml` 已有 brute force protection。`zuodila` 的 [security.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md) 给出可套用清单：只暴露一个 HTTPS 入口、`proxy_buffering off`、`client_max_body_size`、`allow` 内网段或 Tailscale、fail2ban/限速、每人独立账号/口令、怀疑泄漏立即吊销并重启会话。
- **noVNC 极简栈（Kano-u）**：启动依赖少，但默认无密码、无文件通道、无持久化；其 README 明确警告默认不设密码任何人可操作桌面，并提示 WorkBuddy 沙箱 10 分钟清进程需重新执行。**不替换 KasmVNC**。
- **CDP 桥（hacksmo / vergess3 / RuiC / M87 / wbmux）**：把桌面端 `--remote-debugging-port=9333` 暴露成 HTTP/WebSocket，能力包括完整对话队列、终端、文件预览、模型切换；优点是手机/弱网也能用、增量推送、反代省带宽，缺点是**必须重启客户端**、依赖调试入口、调试端口等于完全控制权。`vergess3` 做对了三件事：非 localhost 必须密码哈希；`hideWorkBuddyWindowAfterStart` 后主进程驻留；`maskBridgeModelSecrets` 在服务端拦截模型配置里的 Base URL/API Key 再返回浏览器。**这些只适合作独立可选工具，不应把调试端口开进本容器默认网络**。
- **MCP OAuth（normalpeople553）**：远程 HTTP MCP 用 OAuth 2.1 Authorization Code + PKCE，回调允许 loopback 或 `workbuddy://` Deep Link；必须白名单回调 URI，避免为兼容 Deep Link 引入开放重定向。本容器里 Chromium 在容器内运行，loopback 回调在容器内闭环，理论上可用；但**未实测**，排障文档应说明不要改 `BROWSER` 到宿主机。
- **本地上传页**：`zuodila` 用同源反代复用 Basic；我们目前是独立端口 23881 无认证。建议给上传服务加**可选 token/Basic + 默认随机 token**（桌面注入按钮时带 `?token=`），或至少让 `/upload` 只接受 `multipart` 并限制来源 IP/速率；`/files` 不泄露敏感文件名需鉴权。
- 证据：[zuodila security.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md)、[vergess3 README](https://github.com/vergess3/workbuddy-remote/blob/main/README.md)、[normalpeople553 README](https://github.com/normalpeople553/workbuddy-mcp-oauth-guide/blob/main/README.md)。

### 2.6 自动化 / 定时 / CLI

- **容器常开是本地定时任务的前提**：`xingtu-scheduled` 总结一条定时任务五要素：触发、工作目录、意图（prompt 全文）、产物落点、失败留痕；「完成」要认落盘产物 mtime/git log/退出码，不认模型自述。对我们：文档建议本地定时任务 `cwd` 用 `/opt/wb/workspace`（持久化卷），产物落里面；容器重启后 `restart: unless-stopped` 自动拉起，`TZ=Asia/Shanghai` 已设。
- **外部双触发**：`wb-scheduler` 用 Cloudflare Cron 调 `POST https://api.workbuddy.tencent.com/v2/automation/trigger`（Bearer Token + `workflow_id`），只做「定时点火」，真正执行仍要求本地客户端在线；适合应用内部定时器偶发漏跑时兜底，但需要用户自己的 API Token，**不建议打包进容器，文档提示即可**。
- **CLI 无头能力（值得重点评估）**：官方 Linux deb 自带 CLI（`resources/app.asar.unpacked/cli/bin/codebuddy`），社区验证的用法：
  - `codebuddy -p - --output-format stream-json --json-schema <schema> -y --permission-mode bypassPermissions`（`Luminousyyh/wb-exec`；提示词走 stdin，因为 argv 长提示会被截断；`-y` 才可非交互；子进程带 `WB_SUBAGENT=1` 防递归；结构化结果 + 真实 git diff + 越界检查）。
  - `codebuddy --serve --host --port --agent cli --permission-mode default --base-path ... --auth password|none`（`lue-trim`；容器化常驻 WebUI/REST/ACP）。`WindoC` 用 `codebuddy -p "$PROMPT" -y`，并设 `CODEBUDDY_GATEWAY_TOOLS` / `CODEBUDDY_GATEWAY_DISALLOWED_TOOLS`（默认禁 `git commit/push/rm/sudo`）、最大轮次/超时。`Tencent/workbuddy-bench` 把 `codebuddy-code` 作为 harness 跑在 Docker sandbox，说明官方认可无头 CLI 路线。
  - **安全默认**：如果未来加可选 CLI 服务，默认应 `--permission-mode default`、工具禁用写操作/提权、只监听容器内/回环、独立账号或明确告知登录态共享风险；不要默认 `bypassPermissions`。
- **无头 vs 桌面**：`Luminousyyh` 的 `wb_exec.py` 探测顺序是先 PATH 找 `codebuddy/cbc`，再找 `~/.workbuddy` 或本地 WorkBuddy 安装里的 `resources/app.asar.unpacked/cli/bin/codebuddy`。
- 证据：[Luminousyyh README](https://github.com/Luminousyyh/skill-wb-exec/blob/main/README.md)、[wb_exec.py](https://github.com/Luminousyyh/skill-wb-exec/blob/main/skills/wb-exec/scripts/wb_exec.py)、[WindoC entrypoint](https://github.com/WindoC/codebuddy-gateway/blob/main/docker-entrypoint.sh)、[workbuddy-bench README](https://github.com/Tencent/workbuddy-bench/blob/main/README.zh.md)。

### 2.7 Skills / MCP / 生态

- 社区 Skill 库体量很大（infometa 约 4.9 万文件；sandbaseai 索引 2 万+ Skill），但都是**用户内容**，本项目已有「工作空间 + 长卷」方式；建议只在文档里给入口、审阅方法与免责声明，**不内置第三方 Skill 包**。
- `sandbaseai/workbuddy-skill` 强调来源/许可证/权限审阅；`sandbaseai/awesome-workbuddy` 有发现与审计流程；`infometa/workbuddyskills` 可 clone 到 `./workspace` 离线查阅（注意体积，先看 README/许可证）。
- MCP 远程连接注意 OAuth 回调与 token 权限（见 2.5）。
- 证据：[infometa/workbuddyskills](https://github.com/infometa/workbuddyskills/blob/main/README.md)、[sandbaseai/workbuddy-skill](https://github.com/sandbaseai/workbuddy-skill/blob/main/README.md)、[sandbaseai/awesome-workbuddy](https://github.com/sandbaseai/awesome-workbuddy/blob/main/README.md)。

### 2.8 NAS / fnOS 部署

- **fnOS FPK**（mclhm8182 / rua-aaa / MisiteQ）：`dpkg-deb -x` 解包但不注册进 dpkg，避免与官方 deb 冲突；程序放存储池、应用注册放系统分区；`nodejs_v22` 由应用中心提供；`setsid`/nohup 自启而不是 systemd；`manifest` 声明 `service_port`、`install_dep_apps=nodejs_v22`、`ctl_stop=true`、`checkport=true`。MisiteQ 的经验：飞牛统一网关对**并发转发不可靠**，首屏改成单请求聚合、接口串行化；应用内启停统一清 Unix 套接字残留；升级时保护已添加账号配置 10 分钟。
- 对本项目：主形态仍是 Docker（Compose 创建时构建）无需改；可做的是 **fnOS/极空间/群晖部署说明 + 可选 FPK/套件包装**，以及注意 **ARM NAS 小内存/小 `/tmp`**（见 2.2）。
- `zmm863-commits/workbuddy-docker` 是本项目早期公开副本（README 与本项目几乎同文，但 compose 里 `VNC_PASSWORD` 仍为旧默认、已有环境变量等），可作为「老用户升级路径/旧口令风险」的提醒，不引入新结论。
- 证据：[mclhm8182 manifest/README](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/apps/workbuddy-installer/manifest)、[MisiteQ manifest](https://github.com/MisiteQ/qdassistant/blob/main/manifest)、[rua-aaa build.sh](https://github.com/rua-aaa/workbuddy-fnos-fpk/blob/main/build.sh)。

### 2.9 Issue / PR 里反复出现的问题（跨仓库归纳）

1. **应用装完打不开 / 反复重启**：WB 5.6.2+ CLI bundle 结构变化（issue #2/#4），需 `CODEBUDDY_FORCE_HEADLESS_BUNDLE=1`；容器里只装桌面主程序一般不受影响，但若健康检查把 `workbuddy` 进程名或 CLI 子进程误判，需注意（健康检查应看主进程 + Xvnc + HTTP，而不是仅端口）。
2. **登录没反应 / 聊天转圈**：TLS 1.2 ClientHello 被边缘节点丢弃（ziyue67 issue #1）；先排除网络/代理，再考虑版本或 TLS 修复。
3. **远程桌面 403 Host not allowed**（zuodila FAQ）：反代 Host/头不对；我们的直接端口模式无此问题，但加反代时需保留 Host、WebSocket Upgrade。
4. **粘贴图片变成文件名/乱码**：VNC 剪贴板协议限制；必须绕开 RFB 或明确用上传页。
5. **窗口黑边**：远端分辨率不跟随窗口；我们的 `allow_resize: true` 已处理，固定分辨率模式要接受黑边。
6. **进程被会话/终端断开带走**：`hacksmo` 提醒 SSH 里 `nohup` 仍可能被带走，需 `setsid`；我们的 xstartup 已有「不能用裸 wait」修复，继续遵守。
7. **反代下 SSE/WebSocket 卡住**：必须 `proxy_buffering off`、长 `proxy_read_timeout`、HTTP/1.1 Upgrade；`hacksmo` 还给出 keepalive upstream（隧道场景每请求多一次 RTT）。
8. **定时任务失跑**：应用离线、面板只显示「已跑」不可信、时区/夜猫子窗口、青龙裸 `python` 调脚本拿不到环境变量（L0NE issue #16）。我们的容器常开 + `TZ` 已缓解「离线」；建议文档要求「落盘判完成」。
9. **无密码默认值**：mclhm8182 默认 `AUTH_MODE=none`、Kano 默认无 VNC 密码、老版 compose 默认弱口令——我们的随机密码方向正确，上传页不要重犯。

---

## ③ 优化建议清单（针对 workbuddy-docker v1.0.4）

> 优先级：**P0** 风险低、收益直接、建议尽快；**P1** 重要，排进下一两个小版本；**P2** 需评估/文档/可选能力。每条均对照「现状」（v1.0.4 已做的不重复）。
> 链接列是「依据」而非必须照抄的代码。

| 编号 | 现状 | 建议 | 依据 | 预期收益 | 成本 / 风险 | 优先级 |
|---|---|---|---|---|---|---|
| O1 | Dockerfile / entrypoint 从官方更新接口取 URL + `sha256hash`，`curl -fL` 跟随任意重定向；sed 取 JSON 字段 | 改为解析 JSON 后用**域名白名单**（仅 `www.workbuddy.cn` / `download.codebuddy.cn` 的 https）与 `--proto =https --proto-redir =https`；下载后计算**实际 sha256**，同时记录 `version`、`reported_sha`、`actual_sha`、`url` 到 `/opt/wb/state/client-info.json` 并打印；API 哈希不匹配时默认失败但给出可操作的 pin 提示；提供 `DEB_URL/DEB_SHA256` pin 示例 | [jiashuaibei](https://github.com/jiashuaibei/workbuddy-linux/blob/main/scripts/publish_official.py)、[ziyue67 checksums](https://github.com/ziyue67/workbuddy-linux/blob/main/checksums.json) | 防接口字段变化/重定向劫持；构建失败可定位、可复现；升级可追踪 | 中：需要处理「接口哈希陈旧」场景，不能让用户卡死；运行期自动解析路径也要同步 | **P0** |
| O2 | 上传服务无鉴权，任何能访问 23881 的人可 `POST /upload`、`GET /files`、列收件箱文件名 | 增加可选鉴权：默认生成随机 token（写入 `state/upload-token.txt`，600），桌面注入按钮时拼 `?token=`；`/upload`、`/files` 校验 token（或 Basic）；`/healthz` 保持无人可访问；token 可通过 `UPLOAD_TOKEN` 固定；文档说明局域网风险 | [zuodila nginx/workbuddy.conf](https://github.com/zuodila/workbuddy-remote/blob/main/scripts/nginx/workbuddy.conf)、[zuodila security](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md) | 收件箱不再对局域网裸奔；避免被恶意写文件/探测文件名 | 低-中：要兼容旧按钮直链、`UPLOAD_UI_DISABLED`；注意 token 不要进访问日志 | **P0** |
| O3 | 健康检查只查 Xvnc、workbuddy 进程、KasmVNC HTTP；v1.0.4 自列「上传服务纳入健康检查」未做 | `healthcheck.sh` 增加：访问 `127.0.0.1:6082/healthz`、确认 node 进程（cmdline 校验）存活；KasmVNC/上传端口用 `/proc/net/tcp` 或 HTTP 探测；失败输出可读原因 | [Kano-u pid/cmdline 校验](https://github.com/Kano-u/workbuddy-novnc/blob/main/deploy.sh)、本项目 v1.0.4 文档 | 上传服务挂掉不会显示 healthy；autoheal 可拉起 | 低：需小心不要把「未启用上传（node 缺失）」误判为 unhealthy | **P0** |
| O4 | Dockerfile 用 `dpkg-deb -x` 解包官方 deb，不经过 dpkg 依赖求解；apt 依赖为手写列表 | 构建时用 `dpkg-deb -f /tmp/wb.deb Depends` 拿到依赖并检查/安装缺包（或临时 `dpkg -i`/`apt-get -f install` 后再确认）；同时补 `xdg-desktop-portal`、`xdg-desktop-portal-gtk`、`libxrandr2`、`libxcomposite1`、`libxdamage1`、`libxfixes3`、`libxt6`、`libcups2`、`libcanberra-gtk3-module` 等常见 Electron/文件对话框依赖并实测「选择文件」 | [thomasWeise Dockerfile](https://github.com/thomasWeise/workbuddy_plain/blob/main/Dockerfile)、[ziyue67 依赖表](https://github.com/ziyue67/workbuddy-linux/blob/main/README.md) | 避免官方新版新增依赖时「镜像能建、客户端打不开/文件框异常」；文件选择/通知更可靠 | 中：镜像体积增加；需实测新增包不冲突、portal 在无 systemd 容器里的表现 | **P1** |
| O5 | xstartup 启动参数：`--no-sandbox --disable-gpu --disable-dev-shm-usage`；未设 `DISABLE_AUTOUPDATER` | 增加 `--ozone-platform=x11 --disable-crash-reporter`、`LANG/LC_ALL` 与 `--lang=zh-CN`（视实测）；`APP_READONLY` 评估默认 on；设置 `DISABLE_AUTOUPDATER=1`（先确认客户端是否识别）；把启动参数集中成变量便于排障 | [thomasWeise start_workbuddy](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/start_workbuddy.sh)、[lue-trim Dockerfile](https://github.com/lue-trim/codebuddy-docker/blob/main/Dockerfile)、[ziyue67](https://github.com/ziyue67/workbuddy-linux/blob/main/README.md) | 减少 Wayland/崩显探测、避免自动更新写坏镜像层、中文界面一致 | 低-中：`--lang`、`DISABLE_AUTOUPDATER` 对 WorkBuddy 是否生效未查证，需实测 | **P1** |
| O6 | 未显式限制 Node/V8 堆；`/tmp` 在容器层；Crashpad 目录默认由应用创建 | 设 `NODE_OPTIONS=--max-old-space-size=1024`（可配，按 3g 内存上限）；`TMPDIR=/opt/wb/state/tmp` 或 workspace 下的 tmp 并清理；启动前建好 `~/.workbuddy/app/Crashpad` 并 chown | [mclhm8182 install_funcs.sh](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/apps/workbuddy-installer/cmd/lib/install_funcs.sh)、[thomasWeise start_session](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/start_session.sh) | 避免大对话/长会话 OOM 被杀或把 NAS 内存/系统盘打满；小内存 NAS 更稳 | 低：堆上限过小可能影响极大工作区，需给 `NODE_OPTIONS` 可覆盖；TMPDIR 换位置要验证 Electron/kasm 的临时文件行为 | **P1** |
| O7 | 交付说明称「支持双向复制粘贴」，但未在真实桌面验证中文/图片；KasmVNC 自带 clipboard 配置已开 unlimited | 做一次端到端实测：宿主→容器中文文本、容器→宿主中文、宿主截图→容器输入框图片、容器图片→宿主。若文本丢失/图片只变文件名，再评估加「HTTP 剪贴板桥」（独立端口+token，建议复用 6082 或单独 6083，Nginx 同源反代/反代模板），不要改 RFB 前端编码 | [zuodila clipboard.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/clipboard.md) | 把「中文剪贴板/图片粘贴」从宣称变成可验证能力 | 中：桥需要 xclip/xdotool/xrandr 与鉴权，且应避免 autocutsel；若实测 KasmVNC 已可用则只需文档 | **P1** |
| O8 | 直接暴露 KasmVNC HTTP+Basic 与上传端口；文档已有「不要暴露公网」 | 增加可选「安全反代」示例（Caddy/Nginx）：TLS、WebSocket Upgrade、`proxy_buffering off`、长超时、`client_max_body_size`（上传另端口）、内网 `allow` / Tailscale；文档补 `fail2ban`/口令轮换/会话吊销（重启容器或 kill Xvnc）；提醒 KasmVNC `ssl.require_ssl` 当前 false | [zuodila security.md](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md)、[zuodila workbuddy.conf](https://github.com/zuodila/workbuddy-remote/blob/main/scripts/nginx/workbuddy.conf)、[hacksmo nginx](https://github.com/hacksmo/workbuddy-remote/blob/main/deploy/nginx-wb.conf) | 远程访问更安全、反代下不卡顿；给外网使用明确路径 | 低-中：主要是文档 + 示例 compose；要测反代后 KasmVNC WebSocket | **P1** |
| O9 | 容器以 root 运行 X/KasmVNC/客户端；workspace/inbox 落宿主为 root 所有；无 PUID/PGID | 评估引入 `PUID/PGID` 对齐（或至少 `chown` workspace/inbox 到配置 UID），长期评估非 root 运行 + `--no-sandbox` 可去/保留边界；注意 KasmVNC 与 home 权限 | [lue-trim entrypoint](https://github.com/lue-trim/codebuddy-docker/blob/main/docker-entrypoint.sh)、[thomasWeise start_session](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/start_session.sh) | NAS 共享目录不再全是 root；降低容器逃逸/误写风险 | 中-高：涉及 home/state 权限、KasmVNC passwd 文件、老用户卷迁移，需专门测试 | **P2** |
| O10 | 更新路径靠重建镜像；容器内 APP 更新不适合；当前镜像不记录客户端版本/哈希 | 文档明确「重建镜像 = 更新」；entrypoint 把 `client-info.json` 打到日志；可加 `scripts/check-update.sh`（只调官方接口对比版本/大小/哈希，不自动下载安装）；`APP_READONLY=on` 推荐/默认评估 | [ziyue67 README](https://github.com/ziyue67/workbuddy-linux/blob/main/README.md)、[jiashuaibei](https://github.com/jiashuaibei/workbuddy-linux/blob/main/README.md) | 用户知道何时该重建；避免应用内点更新产生困惑/半写文件 | 低：需处理接口不可用/哈希字段不可信时的提示 | **P1** |
| O11 | 收件箱/工作空间备份说明较简；在线备份一致性未说明 | 文档加「备份与迁移」小节：`./home`（登录态/会话/项目/任务）+ `./workspace`（长卷/素材）+ 可选 `./state`；建议停容器后打包（SQLite/日志一致性未实测）；提示不要把 `state` 公开分享（Kasm 配置、vnc 密码、token） | [xiaoliuzhuan666](https://github.com/xiaoliuzhuan666/workbuddy-account-migrate/blob/main/README.md)、[mclhm8182](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/README.md) | 降低换机/卷损坏丢登录态与长卷数据风险 | 低：纯文档；如要在线备份需实测 sqlite `.backup` | **P1** |
| O12 | 工作空间/定时任务文档已有，但缺「任务工程化」要点 | 文档加：本地定时任务 cwd 用 `/opt/wb/workspace`；产物落盘并用 mtime/退出码判完成；长任务注意容器日志轮转；外部 Cron 兜底只作为可选说明（不内置 API Token） | [xingtu1996](https://github.com/xingtu1996/xingtu-scheduled/blob/main/README.md)、[wb-scheduler](https://github.com/21967201/wb-scheduler/blob/main/README.md) | 用户定时任务可迁移、可验证、不静默失败 | 低：文档；无需改代码 | **P1** |
| O13 | 排障文档未覆盖常见「登录没反应/聊天转圈」「远程 MCP OAuth 回调」「文件框/门户」 | 补 FAQ：TLS 1.3 现象与 pin/诊断（不默认打补丁）；远程 MCP OAuth loopback/`workbuddy://` 在容器内闭环、不要改 BROWSER；文件选择先用收件箱；反代 403 Host/WebSocket；进程/锁残留先看 healthcheck 日志 | [ziyue67 issue #1](https://github.com/ziyue67/workbuddy-linux/issues/1)、[normalpeople553](https://github.com/normalpeople553/workbuddy-mcp-oauth-guide/blob/main/README.md)、[zuodila FAQ](https://github.com/zuodila/workbuddy-remote/blob/main/docs/faq.md) | 减少误报网络故障/误装补丁；提升自排障率 | 低：文档；TLS 修复是否适用于当前 5.11.8 未查证 | **P1** |
| O14 | 没有 CLI 无头/网关服务（只有桌面端） | **评估**新增可选 compose profile/独立服务：用官方 deb 自带 `codebuddy` CLI `--serve`（WebUI/REST，独立端口与账号登录），默认不启动；如做，采用 `-p` 时提示词走 stdin、`stream-json` + schema、默认 `permission-mode default`、工具禁用清单、只读/独立卷、独立鉴权；不复用桌面登录态除非明确告知风险 | [lue-trim](https://github.com/lue-trim/codebuddy-docker/blob/main/docker-entrypoint.sh)、[WindoC](https://github.com/WindoC/codebuddy-gateway/blob/main/docker-entrypoint.sh)、[Luminousyyh](https://github.com/Luminousyyh/skill-wb-exec/blob/main/skills/wb-exec/scripts/wb_exec.py)、[workbuddy-bench](https://github.com/Tencent/workbuddy-bench/blob/main/README.zh.md) | 提供 API/自动化入口，不必开远程桌面；Docker sandbox 里跑 agent 是官方认可用法 | 中-高：需要处理登录/账号绑定、CLI 包结构探测、权限模式与数据隔离；官方客户端登录态共享未查证 | **P2** |
| O15 | 镜像可继续瘦身（`v1.0.4` 列了可选）；当前装 chromium + node + 字体 + 官方客户端 | 评估：按需去掉 chromium（若用户不需要）或改可选构建；参考 thomasWeise 把官方自带 Python/Node 运行时软链到系统版本；字体子集化；合并 apt 层 | [thomasWeise use_system_runtimes](https://github.com/thomasWeise/workbuddy_plain/blob/main/resources/use_system_runtimes.sh) | 镜像更小、构建/拉取更快；NAS 磁盘占用降低 | 中：官方客户端可能依赖其 runtime 版本，需功能实测（尤其 CLI、沙箱） | **P2** |
| O16 | 无 fnOS 套件/极空间模板 | 评估给 fnOS 的 Docker 部署图文 + 可选 FPK 包装（不内置二进制，构建时下载官方 deb）；极空间/群晖保持 Compose；注意 ARM 小内存/小 tmpfs | [mclhm8182](https://github.com/mclhm8182/workbuddy-fnOS-installer/blob/main/README.md)、[rua-aaa](https://github.com/rua-aaa/workbuddy-fnos-fpk/blob/main/build.sh)、[MisiteQ manifest](https://github.com/MisiteQ/qdassistant/blob/main/manifest) | 降低 fnOS 用户门槛 | 中：FPK 维护成本、平台适配、发布流程；先文档后套件 | **P2** |
| O17 | 无 token 用量/诊断面板；日志和 home 可能含敏感信息 | 可选 sidecar：`token-trace` 只读挂载 `~/.workbuddy` 查看会话 token/用量（零 JS、纯标准库）；文档提醒分享日志/诊断前脱敏（模型 Key、Authorization、cookie） | [token-trace](https://github.com/The-garden-of-sinner/token-trace/blob/main/README.md)、[vergess3 密钥脱敏](https://github.com/vergess3/workbuddy-remote/blob/main/README.md) | 便于排查用量与异常会话；减少凭证泄漏 | 低-中：sidecar 需额外端口/文件系统只读挂载；不是核心功能 | **P2** |
| O18 | 启动脚本用 `pkill -x xmessage` 清理壁纸弹窗；进程管理靠 pgrep/ps | 保持现有轻量方案；可借鉴 Kano-u 的「pid + cmdline 校验」用于未来任何 stop/cleanup，避免 PID 复用误杀；清理 crashpad、旧日志、`.upload-*.part` 已有/可扩展定期清理 | [Kano-u deploy.sh](https://github.com/Kano-u/workbuddy-novnc/blob/main/deploy.sh) | 长跑更稳，重启/排障更可预测 | 低：改脚本需回归测试 | **P2** |
| O19 | `kasmvnc.yaml` 已有剪贴板/压测配置，但 `network.ssl.require_ssl: false` | 文档明确「直接 HTTP 仅限可信内网」；若用户有证书，给出 KasmVNC 自带 SSL 或反代两种方案；不强制改默认（兼容 NAS 反向代理/端口转发场景） | 本项目 kasmvnc.yaml、[zuodila security](https://github.com/zuodila/workbuddy-remote/blob/main/docs/security.md) | 安全预期对齐，避免用户误把 HTTP 端口映射公网 | 低：纯文档/可选配置 | **P2** |

### 建议优先级小结（给下一周期排期参考）

- **先做（P0）**：O1 构建来源校验与留痕；O2 上传页鉴权；O3 健康检查补上传服务。
- **紧接着（P1）**：O4 依赖自动校验 + portal；O5 启动参数/禁自更新；O6 内存/TMPDIR/Crashpad；O7 剪贴板实测（决定是否建桥）；O8 安全反代示例；O10 更新说明/client-info；O11 备份迁移；O12 定时任务工程化；O13 FAQ。
- **后评估（P2）**：O9 非 root/PUID；O14 CLI 无头 profile；O15 镜像瘦身；O16 fnOS 套件；O17 token-trace；O18 清理增强；O19 SSL 说明。
- **不做（边界）**：自动签到、账号池/反代、CDP 注入面板、app.asar 字节补丁、内置第三方 Skill 包（见 ④）。

---

## ④ 明确不可行 / 不建议内置的项及理由

1. **逆向 API / OpenAI 反代 / 账号池（linguo2625469/workbuddy2api-panel、ithtelab/workbuddy-manager、baiyea/workbuddy2api-ui、HanawaBanana/workbuddy2api、HanoCode/BuddyBot、CangShui/workbuddy-gateway 等）**
   - 依赖逆向的签到/用量/对话协议，上游随时改动（多个仓库 README 自己写明「接口逆向、随时可能失效」）；账号池共享/转卖额度有明显**账号风控、封禁、条款**风险；部分还会持续刷新/保存他人登录态。**不进入本项目，不作为镜像组件、不写进默认 compose。** 若用户自行部署，应在独立环境、独立小号，并自行承担风险。
2. **自动签到 / 成长中心 / 积分自动化（88lin/workbuddy-auto-signin、L0NE-6/WorkBuddy-Daily、MisiteQ/qdassistant、HRuiCcc/Rui-C-freebuddy、magicapple123/workbuddy-shift、M87shaonv/workdaddy-M87 等）**
   - 许多走的是非公开签到接口或客户端内部通道（CDP/IPC），不是官方公开 API；增长类任务也可能涉及活动规则。虽社区 star 很高、工程实现（Token 续期锁、原子写、回读确认）值得学习，但**默认不内置、不在主号上自动跑**。我们在代码里**不读取/不解密客户端登录文件**，也不新增此类定时任务。
3. **CDP 注入 / 远程调试端口（hacksmo/workbuddy-remote、vergess3/workbuddy-remote、RuiC-freebuddy、M87、HMuSeaB/wbmux gui 等）**
   - 需要 `--remote-debugging-port`，等于把完整控制权暴露给能访问该端口的人/服务；依赖未公开的桌面端调试入口与内部 API，版本一升级可能失效。**不把 9333/CDP 或类似桥打进本容器默认网络。** 可作为用户自装的独立工具；若要借鉴，只借鉴其**密码哈希强制、模型密钥脱敏、SSE/长连接反代**等安全设计，不引入其桥实现。
4. **app.asar 字节级补丁（ziyue67/fix-tls.sh 等）**
   - 版本强相关（5.6.2 的 TLS 问题），升级即失效且可能触发完整性/签名争议；等长替换虽然保留体积但破坏了官方包的可信状态。**不默认内置**；仅作为 FAQ 的「特定版本排障选项」并提示风险、备份、升级后重打/还原。若用户遇到登录问题，优先建议 pin 到测试过的版本或等官方修复。
5. **用 macOS 版移植 Linux / AUR / AppImage 替换官方 deb（mhzsajan、JipZeonGit、acgq、gpt4omni）**
   - 官方已提供 Linux x64/arm64 deb，移植方案维护 native module、补丁与第三方构建链，增加不可控项；**不建议**作为本项目客户端来源。其打包/字段审计思路可参考，不引入。
6. **WebUI 适配层替代 KasmVNC（1736608552/workbuddy-fnos、rua-aaa 等）**
   - 不串流、性能更好、可手机访问，但依赖对官方 WebUI/Electron shim 的逐版本适配（5.6→5.11 的 mf runtime、上传、连接器图片、locale、错误注入都要补丁），工作量与维护风险大；且它默认 `AUTH_MODE=none` 的安全模型不符合我们。**列为独立可选方向评估，不替换现有 KasmVNC 方案，也不把 shim 合进本镜像。** 可取之处（Brotli/缓存、同源 token 换 cookie、上传桥、前端错误采集）按 O2/O4/O13 分步吸收。
7. **内置第三方 Skill 包 / 技能库（infometa、sandbaseai、yehuzi、awesome-workbuddy 等）**
   - 内容是用户/第三方作品，含提示词、脚本与可执行工具，存在许可证、提示词注入、权限越界与体积问题。**本项目只提供入口与审阅/导入说明**，不随镜像打包；用户导入到 `./workspace` 自行承担。
8. **自动搬运/同步多账号会话（workbuddy-shift、account-migrate 等）**
   - 涉及复制登录态/Token、跨账号会话归属迁移，可能违反账号使用边界并带来数据串号；**不内置**，只在备份文档里说明单账号 home 卷的保存/恢复。
9. **外部自动化触发器（wb-scheduler 用 API Token + workflow_id 调云端 trigger）**
   - 虽然可能是官方 API，但仍需要用户自己的 Token/凭据，且执行端仍要求本地实例在线；**不内置、不代管 Token**。仅在文档中作为「可选外部兜底」说明，并提醒不要把 token 写进仓库或镜像。
10. **默认无密码 / 弱口令（mclhm8182 AUTH_MODE=none、Kano 无 VNC 密码、老版 compose 弱口令）**
    - 与本项目 v1.0.4 的随机密码方向相反，**不采纳**；上传页也应按 O2 加鉴权。任何「为了局域网方便默认关闭认证」的建议都应拒绝。

---

## 附：本轮未完成 / 未查证

- 未在真实 WorkBuddy 5.11.8 客户端上复验：KasmVNC 剪贴板中文/图片、`xdg-desktop-portal` 对文件选择器的实际改善、`DISABLE_AUTOUPDATER`/`--lang=zh-CN`/`--ozone-platform=x11` 对 WorkBuddy 的实际行为、`NODE_OPTIONS` 在 Electron 主进程与 CLI 子进程的生效范围、非 root/PUID 与 KasmVNC 权限兼容性。
- 未下载官方 deb 实测当前 `sha256hash` 是否等于真实文件（只核对了更新接口与 ziyue67 索引的字段一致性）；O1 的双哈希策略正是为此保留余地。
- 未复验 WorkBuddy 内置 CLI 是否与桌面端共享登录态、`codebuddy --serve` 在官方 deb 自带版本上的参数兼容性（依赖 `lue-trim` 等对 npm 版 CLI 的记录，可能版本差异）。
- GitHub API 搜索结果的 star/更新时间为 2026-12-18 快照；部分仓库 star 很低（0~5），价值在实现思路而非流行度，已按「参考做法」而非「推荐依赖」登记。
- 部分 issue/PR 只读了 README 中引用的编号与摘要，未逐条翻 issue 评论原文；未查证的仓库细节未写入建议依据。

---

*调研执行：repo-survey（子代理），2026-12-18；只读调研，报告路径 `docs/调研/01-WorkBuddy社区仓库调研.md`。*
