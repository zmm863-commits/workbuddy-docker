# 02 · 远程桌面与 Electron 性能调研（workbuddy-docker）

日期：2026-12-18　范围：只读调研，不改项目代码　对象：KasmVNC 1.5.2 + WorkBuddy（Electron）+ Chromium + fluxbox/fcitx5

**证据标记**（全文统一）：

- **E1 官方/源码**：KasmVNC 文档、发布说明、v1.5.2 源码/官方 .deb、Electron/Chromium 文档或源码。
- **E2 实测复现**：GitHub issue 中有复现步骤或量化数据的报告（不等同于本机实测）。
- **E3 经验推断**：由上述证据推导，未在本项目实测。
- **U 未查证**：没有可靠来源，不应当作结论。

> 本机没有运行 WorkBuddy 容器，所有「当前值」来自仓库文件；所有「收益/风险」除注明外均为推断，落地前应在 NAS 上 A/B 实测（开 KasmVNC 自带性能面板 / `docker stats`）。

---

## ① 关键发现摘要

1. **KasmVNC 1.5.2 默认开启了「Video Streaming Mode」协商**。官方 deb 的 `/usr/share/kasmvnc/kasmvnc_defaults.yaml` 里写着 `encoding.video_streaming_mode.codec: auto`（E1，已解包 deb 核对）。当服务端能加载 FFmpeg 动态库（`libavformat/libavcodec/libavutil/libswscale`）且浏览器支持 WebCodecs 时，Chromium 客户端会优先选择 H.264/H.265 视频流，而不是项目花大力气调过的 JPEG/WebP rect 模式（E1，读 v1.5.2 源码与客户端 `noVNC/app/ui.js`、`core/codecs.js`）。
2. **项目镜像当前大概率没有 FFmpeg 动态库**：Dockerfile 包清单不含 ffmpeg，Debian bookworm 的 `chromium` 也不依赖 `libavcodec`（E1，packages.debian.org 依赖列表）。这与 issue #395 的报错「Could not open libavformat.so」一致（E2）。**结论：现状走 JPEG/WebP 路径；一旦以后在镜像里装了 ffmpeg，视频流模式会悄悄接管，所有 rect/JPEG/WebP 调优全部失效**——必须在容器里确认并在未来显式配置。
3. **KasmVNC 编码永远是 CPU**：维护者明确说即使开 3D 硬件加速，编码仍走 CPU，且「KasmVNC 会尽可能吃掉所有 CPU 来按 60fps 送 rect」（E2，#154）。`rectangle_compress_threads: auto` 会按核数开线程；多核 NAS 上应显式限线程，否则和 Electron 抢核。
4. **1.5.2 有三个与生产稳定性直接相关的已知问题**：
   - #395（E2）：慢链路（约 80ms RTT）+ 60fps 全屏动画时，Xvnc 匿名 RSS 数秒内从 ~120MiB 暴涨到 >4GiB 被 OOM；`-FrameRate 15` 的单次试验未复现；修复提交 `5aa6aa1`（EncCache 重构）目前只在 master。
   - #383（E2）：TLS 连接路径每个 TLS 握手泄漏约 86–130KB（两个 HAProxy 每 2 秒健康检查 → 0.6–1.2GiB/h）；调查确认**纯 HTTP 连接不泄漏**。项目当前是 `require_ssl: false` 纯 HTTP，刚好避开；若启用 KasmVNC 自带 TLS 或反代对后端做 TLS 健康检查，则会踩中。
   - #377/#379（E2）：软件 H.264 每帧成本与整屏面积相关（1944×1154、4 线程时单行文字变化 16.4ms CPU/帧），且关键帧会造成明显卡顿。若视频流模式被启用，NAS 上代价很高。
5. **客户端可覆盖服务端编码设置**：`runtime_configuration.allow_client_to_override_kasm_server_settings` 默认 `true`（E1 文档）。issue #176 证实客户端「流质量」设置会覆盖服务端（E2）。也就是说，当前 `max_frame_rate: 24` 等上限未必能挡住浏览器 localStorage 里存了 60fps/高画质的客户端。#395 的解决思路之一就是把帧率真正压下来。
6. **WebP 是 CPU 大户**：客户端文档说 WebP 省约 30% 带宽，但「低端客户端可关闭 WebP 以换取更高帧率」（E1）；1.4.0 引入 `webp_encoding_time`（默认 30，占每帧编码时间预算的百分比）来平衡带宽与 CPU（E1 发布说明）。NAS 无 GPU，建议降到 10–15。
7. **Electron/Chromium 启动参数现状基本合理**：`--no-sandbox --disable-gpu --disable-dev-shm-usage`（WorkBuddy 与 wb-chromium 都有）。`--disable-gpu` 在无 GPU 的 Xvnc 是必要的（E1 Chromium 源码注释：禁用 GPU 硬件加速）；`--no-sandbox` 是 root 运行的硬要求，但 Electron 官方明确「仅测试用」（E1），这是安全债而不是性能问题。
8. **桌面栈无需更换**：fluxbox 很轻，仅提供窗口管理与焦点，Electron 在无 WM 的裸 Xvnc 上容易出现焦点/窗口位置问题（E3），保留成本低。真正值得作为备选的是 **Selkies（linuxserver webtop 现用）**：纯 WebSocket 默认、可选 WebRTC、自带双向剪贴板/文件传输/音频/麦克风/手柄，官方称无 GPU 的 CPU 管线在普通硬件上也可流畅（E1）。迁移成本高，建议列为 P2 评估。
9. **音频在开源 KasmVNC 1.5.2 不可实现**：源码中没有任何 audio/Pulse 实现（E1 全仓 grep），官方 issue #31/#130 明确不支持，只有商业 Kasm Workspaces 提供（E2）。在容器里起 PulseAudio 并不能把声音送进浏览器（E3）。需要音频就换 Selkies/Neko 或试验性 WHIP 方案（不推荐）。**不值当做。**
10. **文件传输/剪贴板**：KasmVNC 1.5.2 没有通用文件传输通道（E1 源码/文档无此项），项目的 Node 上传页 + 收件箱仍需保留；不过 Selkies/Webtop 有内置文件传输可作长期替代。剪贴板当前双向 unlimited 正常（E1 文档），可考虑加上限。

---

## ② KasmVNC 配置逐项优化表

当前配置来自 `docker/kasmvnc.yaml`（entrypoint 复制到 `$HOME/.vnc/kasmvnc.yaml`，`PERF_PROFILE` 会 sed 覆盖画质/帧率）。字段名与默认值已逐一对照 v1.5.2 官方 `kasmvnc_defaults.yaml` 与 [Configuration Reference](https://docs.kasmvnc.com/docs/latest/configuration/)（E1）。

### 2.1 编码/性能相关

| 字段 | 项目当前值 | 官方默认(V1.5.2) | 建议值 | 依据 | 预期收益 | 风险/备注 |
|---|---|---|---|---|---|---|
| `encoding.max_frame_rate` | 24（lite 18 / quality 30） | 60 | balanced **20**；lite **15**；quality 24–30 | #395：60fps+慢链路 OOM，15fps 单次未复现；#377 关键帧延迟随帧率放大（E2）。24 已比默认好，15–20 更稳 | 直接降编码/传输量；缓解内存暴涨 | 动画/滚动观感下降；客户端可能覆盖（见下） |
| `encoding.rect_encoding_mode.min_quality` | 4（lite 2 / quality 6） | 7 | balanced 3；lite 2；quality 4–5 | 文档：画面剧变时质量自动降到 min，0 低 9 高（E1）。NAS 上「动起来不卡」优先于动态模糊 | 降低 JPEG 编码与解码带宽（WebP 编码成本对 quality 不敏感，见 webp_encoding_time） | 快速滚动时文字更糊；静止后由 max/lossless 恢复（需确认 consider_lossless 行为） |
| `encoding.rect_encoding_mode.max_quality` | 8（lite 6 / quality 8） | 8 | 保持 balanced 8 / lite 6 / quality 8 | 文档默认 8（E1） | 静止画面清晰度不变 | quality 档 8 已够；不必到 9（无损成本高） |
| `encoding.rect_encoding_mode.consider_lossless_quality` | 9 | 10 | 显式写 **10**（关闭无损刷新） | 文档+ServerCore 参数说明：达到该质量即视为无损并周期性发无损帧，10=关闭（E1）。当前 max=8<9 实际等价于关闭，但语义不清 | 去掉歧义，避免误调成 ≤8 触发全量无损 | 文本边缘在滚动/切换时可能需等下一帧恢复 |
| `encoding.rect_encoding_mode.rectangle_compress_threads` | `auto` | `auto`(0=按核数) | balanced **2**；lite **1**；quality 0(auto) | #154：auto 会按核数开线程，维护者建议高核数机器手动限制（E2）。多核 NAS 上 Xvnc 会和 Electron 抢核 | 限制 Xvnc 峰值 CPU，给 Electron 留响应 | 大块变化编码变慢、帧率可能下降；须 A/B 实测；`1` 在源码里是关闭并行（E1） |
| `encoding.video_encoding_mode.jpeg_quality` | 7（lite 5 / quality 9） | -1（沿用普通模式） | balanced 6；lite 4–5；quality 8 | 仅在进入旧「视频模式」（大量区域持续变化）时生效（E1 文档） | 全屏动画/视频时省 CPU 与带宽 | 只在 videoDetected 时生效；注意与视频流模式名称区分 |
| `encoding.video_encoding_mode.webp_quality` | 7（lite 5 / quality 9） | -1 | 同 jpeg_quality | 同上（E1） | 同上 | 同上 |
| `encoding.video_encoding_mode.webp_encoding_time` | 未设置（默认 30） | 30 | balanced **15**；lite **10** | 1.4.0 发布说明：按每帧编码时间预算的百分比决定用多少 WebP 来平衡带宽与 CPU；客户端文档承认 WebP 费 CPU（E1） | 减少 WebP 编码占比，明显降 CPU（推断 E3，需实测） | 带宽占用上升；WebP 画质优势减弱（可能更多回退 JPEG） |
| `encoding.video_encoding_mode.max_resolution` | 1920×1080 | 1920×1080 | **1280×720**（桌面≤1440×900 时） | 文档：视频模式下把画面缩到该上限再编码（E1）；当前桌面 1440×900 时 1080 上限不生效；720 可少约 29% 像素（1440×900→1280×800 约 -21%） | 旧视频模式/全屏滚动时省 CPU 与带宽 | 仅在 video mode 生效；文字/表格类全屏内容会变糊；若用户把浏览器放大到 4K 更明显 |
| `encoding.video_encoding_mode.scaling_algorithm` | `bilinear` | `progressive_bilinear` | 保持 `bilinear` 或默认 | 文档三选一：nearest / bilinear / progressive_bilinear（E1）；成本差异 **U 未查证** | 画面观感平滑 | 无已知风险；若要省一点 CPU 可试 nearest（画质差，不推荐） |
| `encoding.compare_framebuffer` | `auto` | `auto`（0 off / 1 always / 2 auto） | 保持 `auto` | 源码：按需对帧缓冲做像素比较，过滤无效更新（E1）。auto 由客户端比较器状态决定 | 过滤无效重绘，省编码 | 改成 always 会增加逐帧 memcmp CPU；改成 off 可能重复编码——均不建议 |
| `encoding.zrle_zlib_level` / `hextile_improved_compression` | 未设 | auto / true | 保持默认 | 仅 ZRLE/Hextile 编码，Chromium 走 Tight JPEG/WebP（E1） | — | 无关紧要 |
| `encoding.video_streaming_mode.codec` | **未设（继承默认 `auto`）** | `auto` | 保持依赖「镜像内无 FFmpeg」的现状；或升级时显式锁定 | 已解包官方 deb 的 defaults.yaml 验证为 `auto`；源码：只有 ffmpeg 可加载且 codec 非空才会进入视频流；客户端默认会挑 preferred 编码（软件 H.265/AVC）（E1） | 防止 1.5.2 的软 H.264/H.265 路径悄悄接管（CPU 实测 16–21ms/帧，E2 #379） | **当前镜像大概率未装 ffmpeg，属潜伏项**；如未来加 ffmpeg，必须重测；空值/禁用写法未实测（U），不要盲抄 |
| `encoding.video_streaming_mode.quality` / `gop` | 未设 | 17 / 24 | 若真启用视频流：quality 26–30、gop 30–60、帧率 15–24 | 官方文档：CRF/CQP 越大越省；gop 越小关键帧越多（E1）；#377 关键帧越大越卡（E2） | 视频流模式下降 CPU/带宽 | 仅当启用视频流模式才有意义；本机不启用 |
| `encoding.scrolling.*` | 未设（默认全 false） | false | 保持 false | 文档默认关闭；开启会额外做滚动检测（E1） | 避免额外 CPU | — |

### 2.2 会话/网络/安全/其他

| 字段 | 当前值 | 建议值 | 依据 | 收益 | 风险/备注 |
|---|---|---|---|---|---|
| `runtime_configuration.allow_client_to_override_kasm_server_settings` | 未设（默认 `true`） | **`false`**（至少评估） | 默认允许客户端改编码参数（E1）；#176 证实质量设置会覆盖服务端（E2）；客户端可把帧率调到 60 | 服务端 CPU 上限真正生效（配合 20fps/线程数） | 用户失去界面里手动画质/帧率的能力；改后需确认 KasmVNC 客户端 UI 不会误报设置成功（#176 里 UI 仍显示可改） |
| `runtime_configuration.allow_override_standard_vnc_server_settings` | 未设（默认 true） | false（可选） | 同上；默认允许 `vncconfig` 改 pointer/clipboard 等 | 减少被客户端改写的面 | 可能影响剪贴板开关等运行时能力；非必需，P2 |
| `desktop.allow_resize` | true | 保持 true；弱 NAS 可改 FIXED_RESOLUTION=1280x800 | 文档：true 时客户端连接会自动 resize（E1）；浏览器窗口越大像素越多，编码越贵 | 自适应体验最好；固定分辨率可兜底 CPU | true 意味着「全屏浏览器=像素翻 2–3 倍」；建议在 README 写明弱机可设 `FIXED_RESOLUTION` 或客户端选 Static 720p 预设 |
| `desktop.resolution.width/height` | 1920×1080（模板值） | 由 `RESOLUTION` 生成一致值 | entrypoint 实际传 `-geometry $RESOLUTION`（默认 1440×900）；vncserver 中 CLI 已指定则忽略 yaml 该字段（E1 源码 `ConstructOptFromConfig`/`WasOptionSpecifiedViaCli`） | 消除「yaml 写 1920 但实际 1440」的误读 | 无功能 bug；仅配置可读性（模板可改成注释说明 CLI 优先） |
| `desktop.pixel_depth` | 24 | 保持 24 | 文档允许 16/24/32（E1）；#355 报告 1.4.0 上 16bpp 连接触发段错误（E2，1.5.2 是否修复未知） | 16bpp 本可省一半，但风险高 | 不推荐 16bpp；24 是安全默认 |
| `desktop.gpu.hw3d` | 未设（false） | 保持 false | 无 GPU 的 NAS 开启无意义；且维护者称编码仍走 CPU（E2 #154） | — | 保持关闭 |
| `network.protocol` | `http` | 保持 `http` | 文档：http 走内置 Web 服务器，vnc 为传统 VNC 端口，两者不能同时开（E1；#309 维护者确认传统 VNC 端口不被测试） | 与项目「浏览器即客户端」一致 | 无 |
| `network.interface` / `websocket_port` | `0.0.0.0` / 8444 | 保持（容器内） | 默认 `websocket_port: auto` = 8443+display（E1）；项目固定 8444 并只映射宿主端口 | 无 | 容器内网卡暴露不是问题，由 compose 端口映射控制 |
| `network.ssl.require_ssl` | `false` | 保持 false **仅当**前端有反代 TLS 或纯可信局域网；否则改 true 并反代 TLS | 文档默认 true；官方认证是「HTTPS Basic Auth」，Safari 不支持 Basic Auth over websocket（E1）。但 1.5.2 自带 TLS 路径有每握手泄漏（E2 #383），**推荐在 nginx/caddy 终止 TLS，后端继续 HTTP** | Basic 凭据不再明文；避免 #383（后端纯 HTTP 不触发） | 配反代需 `Upgrade/Connection` 头、长超时、`proxy_buffering off`（#144 示例，E2）；反代健康检查不要用 TLS 连后端 |
| `security.brute_force_protection.blacklist_threshold` / `blacklist_timeout` | 5 / 10 | **3 / 30** | 源码：失败达阈值后按初始 timeout 封锁，随后每次允许重试后 timeout 翻倍（E1 `Blacklist.cxx`）；10 秒起步偏短 | 提高暴力破解成本；随机 12 位 hex 密码本身已够强 | 误输 3 次就要等 30 秒，体验略差；有反代限速可放宽 |
| `data_loss_prevention.clipboard.server_to_client/client_to_server.size` | unlimited | 保持，或按需 `10485760`(10MB) | 文档支持按字节限长（E1） | 防止异常大剪贴板拖垮浏览器/服务端 | 复制大图会被截断；P2 |
| `logging.level` | 30 | 保持 30 | 文档 0–100，30 为默认（E1） | — | 排障可临时 40–50；勿长期 100（日志写满 NAS 磁盘） |
| `security` 其他（用户会话） | `user_session.*` 未设（默认允许共享、无并发提示） | 单用户场景可评估 `session_type: exclusive` | 文档：默认取客户端设置；shared 允许多客户端同看（E1） | 防止多人同时连接推高编码负载 | 可能把第二设备挡在外面；行为组合较绕，改动前看文档并在测试容器验证（E3） |
| `server.advanced.kasm_password_file` | `/opt/wb/home/.kasmpasswd` | 保持 | entrypoint 每启动重建、只保留一个用户（E1 项目实现） | 换用户名旧账号立即失效 | 无 |

> 补充：`-geometry`、`-depth`、`-AlwaysShared` 是 Xvnc 传统参数。项目用 `-geometry`、`-depth 24` 没问题；`-AlwaysShared` 由 `user_session` 字段替代，项目未用，也不需要（E1 文档/源码）。`server.http.headers` 的 COEP/COOP 默认头不要动（客户端需要跨源隔离来用 SharedArrayBuffer 等，E1）。

---

## ③ Electron / Chromium 启动参数建议表

当前：WorkBuddy `--no-sandbox --disable-gpu --disable-dev-shm-usage`；`wb-chromium` 额外加 `--no-first-run --no-default-browser-check --password-store=basic`（`xstartup-kasm.sh`、`entrypoint.sh`）。下表把常见参数按「保留 / 可试 / 不建议」归类。

| 参数 | 现状 | 建议 | 依据与说明 | 收益 | 风险/前提 |
|---|---|---|---|---|---|
| `--no-sandbox` | 有 | **保留**（短期）；长期评估非 root 运行 | Electron 官方 sandbox 文档：`--no-sandbox` 仅测试用，生产不推荐（E1）；root 下 Chromium/Electron 沙箱无法初始化，容器内默认只能这样。真正替代方案：建非 root 用户 + 启用 user namespace（Docker 默认 seccomp 常禁 `CLONE_NEWUSER`，NAS 内核常关 userns）或 setuid sandbox（Electron 无 chrome-sandbox，Chromium 有但以 root 跑无意义）（E3；#17972/#42510 是这类报错的常见来源） | 保留可跑 | 安全债：渲染进程可逃逸到容器内 root。威胁模型是「加载的远程网页/应用被攻破」；在 NAS 侧还有卷权限可放大。改动涉及卷属主/权限，成本高（P2） |
| `--disable-gpu` | 有 | **保留**（无 GPU 环境） | Chromium 源码注释：`disable-gpu` 禁用 GPU 硬件加速，若没有软件渲染器则 GPU 进程不启动（E1）。Xvnc 没有 GLX/EGL 硬件，留着可避免反复尝试初始化 GPU；Electron 的 `app.disableHardwareAcceleration()` 等价于此（E1） | 避免 GPU 进程空转/报错；合成走 CPU 软件路径（本来就是唯一路径） | 已知注意点（非 Linux 复现）：Electron 38+ Windows 上该开关不再完全消除 GPU 进程（#51363，E2）；若在容器里用 `top`/`ps` 看到多条 `--type=gpu-process` 仍活跃，不要惊讶，也不代表白加 |
| `--disable-dev-shm-usage` | 有 | **保留但消除矛盾**（compose 已给 shm 1gb） | Chromium 源码：该开关针对容器常见 64MiB `/dev/shm`，改用临时目录（E1）。项目 compose 已 `shm_size: "1gb"` 并注释「Chromium 需要足够共享内存」；两者并存有点互相打脸。非 compose 安装路径可能仍是 64MB，所以保留最省事 | 避免 /dev/shm 不足崩溃；保留对非 compose 部署的兜底 | 改走 /tmp（容器可写层/磁盘）而非内存 tmpfs，可能增加 NAS 磁盘 I/O、且写入计入容器层；**若确认总是 compose 1gb，可去掉**，属 P2 清理，收益有限（E3） |
| `--disable-gpu-compositing` | 无 | 可试（P2） | 与 `--disable-gpu` 叠加会连部分 GPU 合成路径也关掉；在纯软件环境重复但可能消除 GPU 合成分支 | 可能略省 GPU 进程 CPU | 某些 Electron 版本上可能影响窗口/画布刷新；改动前 A/B 验证白屏/闪烁（E3） |
| `--disable-software-rasterizer` | 无 | **默认不加**；仅当「动画/WebGL 把 CPU 打满」且确认 App 不需要 3D 时试 | Chromium 源码：禁用 3D 软件光栅化（SwiftShader）（E1）。Electron 页面若用 WebGL/Canvas（图表、视频、流程图）会报错或黑块 | 若页面仅有普通 DOM，可省下 SwiftShader 的 CPU | 功能损坏风险高；WorkBuddy 是 Electron 聊天/办公类，不确定是否用 WebGL（U）→ 先查 `chrome://gpu` 或 Electron 日志再决定 |
| `--use-gl=swiftshader` / `--use-angle=swiftshader` | 无 | 不建议 | 强制软件 GL；GL 源码注释：`swiftshader` 是软件渲染器（E1）。在「必须 WebGL 且 GPU 禁用导致失败」时才需要；与 `--disable-gpu` 组合语义还依赖版本（U） | 让 WebGL 可用 | 比纯软件合成更吃 CPU；不要与 `--disable-software-rasterizer` 同用 |
| `--in-process-gpu` | 无 | 不建议（除非实测内存紧） | 把 GPU 线程并进浏览器主进程，省一个进程开销；但 GPU 崩溃会带走主进程；Chromium 自身用于测试/特殊场景（E1 有 switch，U 具体行为） | 可省几百 MB 级?（U） | 崩溃域扩大；无 GPU 时收益不明 |
| `--js-flags=--max-old-space-size=N` | 无 | 不建议默认加；若知道 Electron 内存泄漏可限 1024–2048 试 | 调 V8 老生代上限，设太小会让 App 频繁 GC 甚至 OOM 崩溃 | 封顶浏览器内存 | 影响 App 表现；Electron 主进程/渲染进程各自限制（U）；不要盲目照抄 |
| `--disable-renderer-backgrounding` / `--disable-backgrounding-occluded-windows` / `--disable-background-timer-throttling` | 无 | 不建议默认加 | Chromium 源码注释：让后台/被遮挡渲染进程不被降优先级/节流（E1） | 桌面窗口失焦时仍保持响应 | 单桌面场景收益小，反而在后台/最小化时持续吃 CPU；与省 CPU 目标相悖 |
| `--force-device-scale-factor=1` | 无 | 可选（P2 排障用） | 避免 HiDPI 缩放带来的额外渲染像素；Xvnc 屏幕是 1x | 排除 DPI 相关模糊/额外开销 | 正常时不需要；设错界面会变小（E3） |
| `--ozone-platform=x11` | 无（默认就已走 X11） | 可选显式写 | Electron/Chromium 在 `DISPLAY` 存在、无 Wayland 时默认 X11（U 引用；官方 Chromium 支持该 switch）；容器里没有 Wayland | 防止未来 base 镜像/环境变量引入 Wayland 自动探测 | 若误设 wayland 会直接起不来；当前无必要 |
| `--autoplay-policy=no-user-gesture-required` | 无 | 不需要 | 只影响媒体自动播放策略，不解决 CPU | — | — |
| `--password-store=basic` (wb-chromium) | 有 | 保留 | 容器里没有 gnome-keyring，避免弹 keyring 错误/卡住 | 启动干净 | 密码明文存 profile；本来就在容器内 |
| `--disable-features=...`（自定义） | 无 | 不建议默认加 | 具体 feature 名称随 Chromium 版本变化，盲目照抄可能无效或副作用（U） | — | 若确要关某特性，先查当前 Electron/Chromium 版本的 feature 列表 |
| `--mute-audio`（Chromium） | 无 | 可选（P2） | 无音频通道时避免音频设备初始化报错（U 确切 switch 名/行为需验证） | 日志干净 | 可能影响 App 内音频逻辑；低优先 |

**Chromium 是否必要**：项目用它承接 `workbuddy://` 回调、OAuth 登录、外部链接（`BROWSER=/usr/local/bin/wb-chromium`）。删掉它需要把回调链改到宿主浏览器，不适合（E3）。保留 `wb-chromium` 包装是合理的。

**安全替代 `--no-sandbox` 的可行性结论**：在「root + 任意 NAS Docker + 挂载可写工作空间」的约束下，窃以为 **短期维持现状，文档写明风险**；非 root 重构是唯一的干净解法，但要改卷属主、QR 登录态路径、`kasmvncpasswd`、上传服务写入权限，属于独立一轮工作（P2），不建议在性能调研里顺手做（E3）。

---

## ④ 桌面栈与替代方案对比

### 4.1 当前栈的启动/进程管理（E1 项目源码 + E1 KasmVNC 文档）

- entrypoint：清 X 锁 → 启 KasmVNC（`kasmvncserver :1 -geometry $GEOMETRY -depth 24`）→ 等 `Xvnc` 进程出现 → 守护循环（`while xvnc_alive; do sleep 5; done`）。KasmVNC 自己负责 X server，xstartup 只拉起桌面与应用。
- xstartup：fluxbox（后台）→ xsetroot 深色背景 + 定时清理 fbsetbg 的 xmessage → fcitx5 -d → WorkBuddy 前台，`wait APP_PID` 维持会话。
- 结论：启动顺序正确（X 就绪后才起 fcitx5/Electron；先 fcitx5 后 Electron 保证 XIM 可用）。未发现需要调整的进程管理问题。
- fluxbox 是否必要：**建议保留**。它只做窗口管理/焦点/装饰，内存占用很小；无 WM 时 Electron 窗口可能没有焦点、无法正常切窗、弹窗定位异常（E3）。要减体积可换 `openbox`/`i3`（差异不大，不建议为省几 MB 折腾）；`feh` 当前未在脚本中使用（Dockerfile 仍安装），可顺手从镜像移除（P2 瘦身，E1 grep）。
- 崩溃恢复：xstartup 退出（WorkBuddy 退出）后会话结束，容器 `restart: unless-stopped` 兜底；若只想重启 Electron 而不重启桌面，需要额外 supervisor（如 `while ! pgrep workbuddy; do ...`），但会改变「退出即结束会话」的语义，且 KasmVNC 会话是否在 xstartup 退出后存活需验证（U）。不建议在没需求前做。
- 若不用 KasmVNC 的替代（只做可行性判断，不实现）：

| 方案 | 传输/编码 | 音频 | 剪贴板 | 文件传输 | CPU 适配（无 GPU） | 改造成本 | 适合本项目？ |
|---|---|---|---|---|---|---|---|
| **KasmVNC 1.5.2（现状）** | WebSocket；Tight JPEG/WebP（+可选 H.264/H.265/AV1） | ❌ 开源版无 | ✅ 文本/二进制（Chromium 无缝） | ❌ 无（需自建上传页） | 纯 CPU 编码；可调帧率/质量/线程（E1/E2） | 0 | ✅ 保持 |
| **Selkies（linuxserver webtop 现用）** | 默认 WebSocket，可选 WebRTC/UDP；CPU/GPU 硬件或软件编码 | ✅ | ✅ 双向文本+图片 | ✅ 客户端内置 | 文档称 CPU 管线在普通硬件足够流畅；无 GPU 可运行（E1） | 高（替换服务端/端口/认证/镜像基座） | 备选（P2）：若「音频/文件传输/更好动态画质」成为硬需求 |
| **Neko（m1k1o/neko）** | WebRTC（GStreamer） | ✅ 内置 | ✅ | 有限 | WebRTC 需要 TURN（公网/NAT 场景）；CPU 编码；多用户同步是特色（E1） | 高 | 不太适合：面向虚拟浏览器/多人观影，单用户 Electron 桌面收益不大 |
| **TigerVNC + noVNC** | WebSocket 代理（websockify）；RFB 编码（Tight/ZRLE） | ❌ | ✅（noVNC 剪贴板面板/部分无缝） | ❌ | 纯 CPU；缺少 KasmVNC 的 WebP/动态质量/视频模式/多线程编码优化（E1） | 中 | 不如现状；仅在 KasmVNC 被安全/兼容问题卡住时兜底 |
| **Xpra + HTML5 client** | 自有协议（WebSocket）；多种编码（x264/vp8/webp 等） | ✅ | ✅ | ✅ | 需要 Python 服务端；编码可调；适合无缝应用而非整桌面（E1 README） | 高 | 适合「只要单个应用窗口」的场景；整桌面+Electron 的收益不明（U） |
| **webtop（linuxserver）** | 即 Selkies 发行版 | ✅ | ✅ | ✅ | 同 Selkies | 中高（换基础镜像） | 想省事可直接评估 webtop 基座，但它是整套桌面镜像，不是单纯替换 KasmVNC |

> LinuxServer webtop 当前 `latest` 已注明基于 Selkies（README：`latest = Selkies Ubuntu`；docs.linuxserver.io/selkies）；Neko 用 WebRTC/GStreamer（README）；Selkies 支持 WebSocket 默认 + WebRTC 可选、双向剪贴板/文件传输/音频/麦克风（README 与 docs）。以上为 E1。

---

## ⑤ fcitx5 / 中文输入优化

现状（E1 项目文件）：entrypoint `dbus-launch` 导出会话总线并 `export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx INPUT_METHOD=fcitx SDL_IM_MODULE=fcitx`；xstartup 再重复 export 并 `fcitx5 -d`；profile 默认 `pinyin` + `keyboard-us`，切换键沿用 fcitx5 默认（Ctrl+Space，README 已写）。

对照官方 [Setup Fcitx 5](https://fcitx-im.org/wiki/Setup_Fcitx_5)（E1）：

- 官方必需的是 `XMODIFIERS=@im=fcitx`、`GTK_IM_MODULE=fcitx`、`QT_IM_MODULE=fcitx`；SDL2 用 `SDL_IM_MODULE=fcitx`；kitty 用 `GLFW_IM_MODULE=ibus`。**`INPUT_METHOD=fcitx` 不在官方列表**（旧 ibus 兼容变量），无害但多余，可删可留。
- fcitx5 依赖 DBus 会话总线；项目在 entrypoint 已起 `dbus-launch`，且在 xstartup 之前（环境变量继承）。**潜在坑**：KasmVNC 的 vncserver 守护化时是否完整保留 `DBUS_SESSION_BUS_ADDRESS` 未在本项目实测（U）；若候选框不出，首选排查办法是**在 xstartup 里兜底**：`[ -n "$DBUS_SESSION_BUS_ADDRESS" ] || eval "$(dbus-launch --sh-syntax)"`，然后再 `fcitx5 -d`（E3 排障建议）。
- 顺序：先 fcitx5 后 Electron 是对的（Electron 启动时通过 XIM 连接）。若先起 App 后起输入法，Chromium 可能连不上输入法；当前顺序无需改。
- X11 vs Wayland：KasmVNC 是纯 X11；Electron/Chromium 在 X11 下通过 XIM（`XMODIFIERS`）与 fcitx5 通信，**不需要 `--ozone-platform=wayland` 或 `--enable-wayland-ime`**（Wayland IME 相关参数在 Xvnc 下不适用；E3）。也不要加 `--disable-wayland`：无 Wayland 后端，属多余。
- 候选框/主题：fcitx5 默认 classicui 在无合成器的 fluxbox 下是普通 X11 窗口，正常可见；若文字看不清/太小，可装 `fcitx5-material-color` 主题或 `fcitx5-configtool` 调整，字体用镜像已有的 `fonts-wqy-zenhei`/`fonts-noto-cjk`（E3）。当前镜像未装 `fcitx5-configtool`，桌面内无法图形化配置输入法；建议加入镜像（P2，体积约几十 MB，视依赖而定，U 具体大小）。
- GTK/Qt 模块：已装 `fcitx5-frontend-gtk3/gtk4`；Electron 主体不是 GTK 输入框，主要靠 XIM；但 Electron 打开 GTK 文件选择框时可受益于 GTK3 模块；Qt 只需在用到 Qt 应用时装 `fcitx5-frontend-qt5`（当前无 Qt 应用，不用）。
- 兜底 XIM：`fcitx5-modules` 里的 XIM 前端（Debian `fcitx5` 包通常依赖它）负责 `XMODIFIERS`；项目已通过 XMODIFIERS 启用，无需额外配置（E1 官方文档）。
- `fcitx5-diagnose`：Debian fcitx5 自带诊断脚本，可在容器内 `DISPLAY=:1 fcitx5-diagnose` 查看 XIM/DBus 状态（E3；包内是否含该脚本 U）。
- 结论：现状可用；收益最大的两件事是 **xstartup DBus 兜底**（防偶发候选框不出）与 **装 fcitx5-configtool 便于用户改键位/皮肤**。性能上 fcitx5 占用极小，不是瓶颈。

---

## ⑥ 音频 / 剪贴板 / 文件通道

- **音频**：KasmVNC 1.5.2 开源版完全不支持浏览器音频（E1：源码无 audio/pulse；issue #31 答复「KasmVNC does not support audio at this time」；#130 至今 open，社区建议改用 Selkies 或自己用 FFmpeg+WHIP 推送（#31 末条评论，实验性质，E2））。在容器里跑 PulseAudio 只能让应用「有设备可写」，没有到浏览器的传输通道，听不到声音（E3）。**结论：不值得在 KasmVNC 路线上投入音频**；若必须音频，切换到 Selkies/Webtop（P2）。WorkBuddy 若只是提示音，Electron 会静默失败，可在容器日志看到 ALSA 警告，可考虑 `--mute-audio` 减少刷屏（U 参数行为）。
- **剪贴板**：项目双向开启、unlimited。KasmVNC 支持文本与 Chromium 无缝剪贴板（含 `text/html`、`image/png` 等二进制类型；E1 文档默认 `allow_mimetypes` 列表）。在 Chromium 客户端里直接 Ctrl+C/V 即可，Firefox 不支持无缝，需要用 KasmVNC 侧栏剪贴板面板（E1 clientside 文档）。注意：`allow_mimetypes` 项目未设，用默认列表，够用。可考虑限制 size（如 10–20MB）防止异常剪贴板把内存打高（P2）。
- **文件通道**：KasmVNC 1.5.2 没有拖拽上传/下载通道（E1；`noVNC` 里的 printer/smartcard relay 是专门扩展，不是通用文件传输）。项目的做法（Node 上传页 + 收件箱目录 + 桌面按钮 + SMB 方案）是必要且合理的，**不能因为升级 KasmVNC 而删掉**。若未来换 Selkies，客户端自带文件传输，可评估替换上传页（P2）。
- **上传服务的性能**：v1.0.4 已改流式落盘，1GB 级上传不占 Node 内存，这部分没有新问题。

---

## ⑦ 优化建议清单

| # | 现状 | 建议 | 依据链接 | 收益 | 成本/风险 | 优先级 |
|---|---|---|---|---|---|---|
| 1 | 依赖 KasmVNC 1.5.2 默认 `video_streaming_mode.codec: auto`；但镜像未装 ffmpeg，当前走 JPEG/WebP | 在构建或启动自检里确认容器无 `libavformat/libavcodec`（例如 `ldconfig -p \| grep libavformat`）；在 README/注释写明「装了 ffmpeg 会触发视频流模式，必须重新调参」；若将来装 ffmpeg，显式固定 `codec` 并 A/B 对比 CPU | [defaults.yaml](https://github.com/kasmtech/KasmVNC/blob/v1.5.2/unix/kasmvnc_defaults.yaml) / [src EncodeManager](https://github.com/kasmtech/KasmVNC/blob/v1.5.2/common/rfb/EncodeManager.cxx) / [#395](https://github.com/kasmtech/KasmVNC/issues/395) / [#379](https://github.com/kasmtech/KasmVNC/issues/379) | 避免调优被悄悄绕过；避免软 H.264/H.265 吃满核 | 低（只加检测/文档） | **P0**（自检+文档） |
| 2 | `max_frame_rate` balanced 24 / lite 18；客户端可能覆盖为 60 | 服务端降为 balanced 20 / lite 15；并设 `runtime_configuration.allow_client_to_override_kasm_server_settings: false`（或先验证客户端是否真能改帧率） | [Configuration](https://docs.kasmvnc.com/docs/latest/configuration/) / [#395](https://github.com/kasmtech/KasmVNC/issues/395) / [#176](https://github.com/kasmtech/KasmVNC/issues/176) | 防慢客户端 OOM（#395），降 CPU | 中：用户不能自助调高画质；改后需真机验证 Web/功能正常 | **P0** |
| 3 | 未启用 TLS，HTTP+Basic | 保持纯 HTTP 仅限可信局域网；对外统一由 nginx/caddy 终止 TLS 后反代到 23880；**不要**启用 KasmVNC 自带 TLS，也不要让反代健康检查用 HTTPS 直连后端 | [#383](https://github.com/kasmtech/KasmVNC/issues/383) / [#144](https://github.com/kasmtech/KasmVNC/issues/144) / [clientside](https://docs.kasmvnc.com/docs/latest/serverside/) | 避免 1.5.2 TLS 泄漏；保护 Basic 凭据 | 低：反代配置与文档 | **P0**（文档/部署） |
| 4 | `rectangle_compress_threads: auto`；`webp_encoding_time` 默认 30 | balanced 改 `rectangle_compress_threads: 2`、`webp_encoding_time: 15`；lite 改 `1` / `10`；quality 保持 auto/30。做 A/B（滚动长文档、Electron 打字、全屏动画 3 个场景） | [#154](https://github.com/kasmtech/KasmVNC/issues/154) / [1.4.0 release](https://github.com/kasmtech/KasmVNC/releases/tag/v1.4.0) / [Configuration](https://docs.kasmvnc.com/docs/latest/configuration/) | 限制 Xvnc 抢核、少做 WebP 编码；NAS 打字/滚动更跟手 | 中：帧率/带宽可能变化，须实测回退 | **P1** |
| 5 | 视频模式上限 1920×1080，桌面默认 1440×900 | 改 `max_resolution: 1280×720`；`consider_lossless_quality` 显式写 10；`min_quality` 按档位微调（3/2/4） | [Configuration](https://docs.kasmvnc.com/docs/latest/configuration/) / [#379](https://github.com/kasmtech/KasmVNC/issues/379) | 全屏运动时省像素；去掉无损歧义 | 低：仅动 yaml 模板 | **P1** |
| 6 | 弱 NAS 默认 1440×900 自适应，浏览器最大化会放大像素 | 文档写明弱机用 `FIXED_RESOLUTION=1280x800` 或客户端 Static 720p 预设；评估把默认 `RESOLUTION` 降到 1280×800 | [clientside 预设](https://docs.kasmvnc.com/docs/latest/clientside/) / [serverside](https://docs.kasmvnc.com/docs/latest/serverside/) | 像素数下降 20–50%，编码量近似线性下降 | 低：观感/可读性下降 | **P1** |
| 7 | blacklist 5 次 / 10 秒 | 改 3 次 / 30 秒（或保留 5 次但 timeout 30） | [Configuration security](https://docs.kasmvnc.com/docs/latest/configuration/#security) / [Blacklist.cxx](https://github.com/kasmtech/KasmVNC/blob/v1.5.2/common/rfb/Blacklist.cxx) | 提高 Basic 暴力破解门槛 | 低：输错等待变久 | **P2** |
| 8 | Electron 已带 `--disable-gpu --disable-dev-shm-usage --no-sandbox` | 保持；不要默认加 `--disable-software-rasterizer`/`--in-process-gpu`/`--js-flags`/后台不节流类开关；`--disable-dev-shm-usage` 与 compose 1gb 二选一（建议保留开关、注释说明用途） | [Electron sandbox](https://www.electronjs.org/docs/latest/tutorial/sandbox) / [Chromium switches](https://source.chromium.org/chromium/chromium/src/+/main:content/public/common/content_switches.cc) / [base_switches.h](https://github.com/chromium/chromium/blob/main/base/base_switches.h) / [#51363](https://github.com/electron/electron/issues/51363) | 不引入新风险；避免抄错参数导致白屏/卡顿 | 低 | **P2**（仅清理） |
| 9 | `--no-sandbox`（root 运行） | 文档明示风险；中长期评估非 root 用户 + 启用沙箱（需改卷属主与启动流程），不在本轮做 | [Electron sandbox](https://www.electronjs.org/docs/latest/tutorial/sandbox) / [#17972](https://github.com/electron/electron/issues/17972) | 降低渲染进程 RCE 的影响面 | 高：权限/登录态/上传服务适配 | **P2** |
| 10 | fcitx5 依赖 entrypoint 的 dbus；无图形配置工具 | xstartup 增加 DBus 兜底；镜像加 `fcitx5-configtool`（可选 `fcitx5-material-color`）；保留现有 X11 环境变量，删可选 `INPUT_METHOD`；不加 Wayland 参数 | [Setup Fcitx 5](https://fcitx-im.org/wiki/Setup_Fcitx_5) / [Using Fcitx 5 on Wayland](https://fcitx-im.org/wiki/Using_Fcitx_5_on_Wayland) | 减少偶发候选框不出；用户可自助改键位/皮肤 | 低（小体积增量，具体大小 U） | **P1** |
| 11 | KasmVNC 1.5.2 存在 #395/#383 等已知修复只在 master | 跟踪 1.5.3；若用户报告 OOM，可评估 cherry-pick `5aa6aa1`（EncCache）与 `5657bbe`（TLS leak）；不要自造未验证补丁 | [#395](https://github.com/kasmtech/KasmVNC/issues/395) / [#383](https://github.com/kasmtech/KasmVNC/issues/383) / [commit 5aa6aa1](https://github.com/kasmtech/KasmVNC/commit/5aa6aa1eca0628e868ca94f6642826107b98f095) | 根治内存膨胀 | 中：自编译/打补丁维护成本 | **P2** |
| 12 | 开源 KasmVNC 无音频、无文件传输；项目自建上传页 | 维持现状；若「音频 + 文件传输 + 更低延迟」成为硬需求，评估迁到 Selkies（linuxserver webtop 基座），先做隔离 POC 再决定 | [#31](https://github.com/kasmtech/KasmVNC/issues/31) / [#130](https://github.com/kasmtech/KasmVNC/issues/130) / [Selkies](https://github.com/selkies-project/selkies) / [webtop](https://github.com/linuxserver/docker-webtop) | 一次性补齐能力 | 高：换整套服务端/镜像/认证 | **P2**（仅评估） |
| 13 | 剪贴板 unlimited；镜像装了未使用的 `feh` | 剪贴板可选 10MB 上限；Dockerfile/entrypoint 移除 `feh` | [Configuration](https://docs.kasmvnc.com/docs/latest/configuration/) / 项目 Dockerfile | 防异常剪贴板、轻微瘦身 | 低 | **P2** |

---

## ⑧ 依据链接与未查证清单

**主要来源（均已核对）**

- KasmVNC v1.5.2：官方包解包 `/usr/share/kasmvnc/kasmvnc_defaults.yaml`、[源码](https://github.com/kasmtech/KasmVNC/tree/v1.5.2)、[Configuration Reference](https://docs.kasmvnc.com/docs/latest/configuration/)、[Server Side](https://docs.kasmvnc.com/docs/latest/serverside/)、[Client Side](https://docs.kasmvnc.com/docs/latest/clientside/)、[Video Streaming Mode](https://docs.kasmvnc.com/docs/latest/video_streaming_mode/)、[GPU Acceleration](https://docs.kasmvnc.com/docs/latest/gpu_acceleration/)
- 关键源码：`common/rfb/ServerCore.cxx`（CompareFB/FrameRate/RectThreads 默认值与语义）、`common/rfb/Blacklist.cxx`（指数退避）、`common/rfb/EncodeManager.cxx`（video mode 判定、video_mode_available）、`common/rfb/encoders/EncoderProbe.cpp`（auto 探测含软件 H.264/H.265）、`common/rfb/encoders/SoftwareEncoder.cxx`（x264 ultrafast/zerolatency/crf）、`unix/vncserver`（yaml→CLI；CLI 优先于 yaml）、`kasmtech/noVNC` 子模块 `app/ui.js`/`core/codecs.js`（`getBestStreamingMode` 默认选 preferred codec）
- 关键 issue：[#31 audio](https://github.com/kasmtech/KasmVNC/issues/31)、[#130 audio](https://github.com/kasmtech/KasmVNC/issues/130)、[#154 high CPU](https://github.com/kasmtech/KasmVNC/issues/154)、[#176 force quality](https://github.com/kasmtech/KasmVNC/issues/176)、[#309 VNC port](https://github.com/kasmtech/KasmVNC/issues/309)、[#377 H.264 keyframe](https://github.com/kasmtech/KasmVNC/issues/377)、[#379 software H.264 CPU](https://github.com/kasmtech/KasmVNC/issues/379)、[#383 memory leak/TLS](https://github.com/kasmtech/KasmVNC/issues/383)、[#395 OOM slow link](https://github.com/kasmtech/KasmVNC/issues/395)
- Electron/Chromium：[Electron sandbox](https://www.electronjs.org/docs/latest/tutorial/sandbox)、[Chromium content_switches.cc](https://github.com/chromium/chromium/blob/main/content/public/common/content_switches.cc)、[base_switches.h](https://github.com/chromium/chromium/blob/main/base/base_switches.h)、[gl_switches.cc](https://github.com/chromium/chromium/blob/main/ui/gl/gl_switches.cc)、[electron#51363](https://github.com/electron/electron/issues/51363)
- 输入法：[Setup Fcitx 5](https://fcitx-im.org/wiki/Setup_Fcitx_5)、[Using Fcitx 5 on Wayland](https://fcitx-im.org/wiki/Using_Fcitx_5_on_Wayland)
- 替代方案：[Selkies](https://github.com/selkies-project/selkies)、[linuxserver/docker-webtop](https://github.com/linuxserver/docker-webtop)、[Neko](https://github.com/m1k1o/neko)、[noVNC](https://github.com/novnc/noVNC)、[Xpra](https://github.com/Xpra-org/xpra)

**未查证 / 需实测（不要当结论）**

- 本机容器内是否真的无 `libavformat.so`（仅按包依赖推断）；`video_streaming_mode.codec` 如何显式禁用（空串/具体值）未验证。
- `rectangle_compress_threads` 改 1/2 后实际帧率与 CPU 的变化幅度；`webp_encoding_time` 10/15 对带宽与 CPU 的量化影响。
- `allow_client_to_override_kasm_server_settings: false` 后 KasmVNC 网页设置面板的具体表现（是否只读、是否报错）；客户端帧率设置是否真的走服务端覆盖路径。
- Chromium/Electron 的 `--disable-gpu-compositing`、`--disable-software-rasterizer` 在该 WorkBuddy Electron 版本上的具体效果与兼容性。
- WorkBuddy 客户端内嵌 Electron 的具体版本、是否使用 WebGL、是否会播放音频。
- 1.5.2 是否已缓解 #395 在低帧率（20–24fps）与局域网 RTT 下的内存增长；本报告仅依据 issue 单次 FrameRate 15 试验。
- `user_session.session_type: exclusive` 的具体连接行为与安全影响。
- Debian bookworm 下 `fcitx5-configtool` 的依赖体积、`fcitx5-diagnose` 是否随包安装。
- 容器内反代 TLS 终止（宿主侧 nginx）与 WorkBuddy `workbuddy://` 回调/剪贴板是否全部正常——需部署后验证。
