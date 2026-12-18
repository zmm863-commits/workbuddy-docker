# 04 · WorkBuddy 能力与长卷生态调研

> 调研日期：2026-12-18
> 方式：官方文档（workbuddy.ai / open.workbuddy.cn / workbuddy.cn）+ GitHub / npm 公开材料 + **官方 Linux 客户端 deb 5.11.8.45417984 的静态审读**（下载自官方更新接口，sha256 与接口一致：`916d1a8e…6a22`；解包于本机 `/tmp`，**未改动容器、未打包、未提交**）。
> 说明：本文中的「代码已核」均指上述 deb 内 `resources/app.asar` / `app.asar.unpacked` 的静态阅读；客户端后续版本可能变更。标「待真机」的项不要当作已验证事实。
> 关联：`docs/长卷复刻说明.md`、`docs/生态与扩展.md`、`docs/调研/00-项目自审观察.md`（X16 等）。

---

## ① 关键发现摘要

1. **Skills 目录已确认**：用户级 `~/.workbuddy/skills/<name>/SKILL.md`（代码：`getWorkbuddySkillsDir()`；官方：上传/创建的技能在用户配置目录、所有项目可用）；**项目级 `<工作区>/.workbuddy/skills/`**（代码扫描 `join(cwd,'.workbuddy','skills')`，官方只说“工作目录下的项目技能目录”）。扫描器**显式跟随符号链接目录**（`Dirent.isSymbolicLink() → stat().isDirectory()`），所以本项目 `~/.workbuddy/skills/longscroll → /opt/wb/bootstrap/longscroll` 的软链方式在代码层是成立的；真机是否出现在 UI/能否触发仍待核。
2. **Skill 规范**（官方 Open Platform）：`SKILL.md`（必需）+ 可选 `references/`、`scripts/`、`templates/`；frontmatter 必填 `name`、`display_name`、`display_name_en`、`description`、`description_zh`、`description_en`、`version`、`author`，可选 `allowed-tools`、`examples_zh/en`。**本地自用扫描较宽松**（解析失败会退回目录名；`name/description/description_zh/en/when-to-use/disallowed-model-invocation/disable/license/allowed-tools` 会被读取），但长卷若要按市场规范/更好触发，建议补齐元数据。
3. **MCP 连接器规范**（官方）：包结构 `connector-meta.json` + `mcp.json`（或 `cli.json`）+ `icon.svg/png` + `skills/<skill>/SKILL.md`；`mcp.json` 支持 `sse` / `streamableHttp` / **`stdio`**，`mcpServers` 只能有一个 Server；字段含 `type/command/args/env/cwd/url/headers/timeout/disabledTools/runtime(npmRegistry…)`；认证有 无 / `token`（token-schema.json 用户自填）/ `server-side`（云端 OAuth，v4.24.0）；`runtime:{type:"node",version}` 是 **v5.0.0** 字段。官方明确：**stdio 本地进程（npx 运行）可用**，所以长卷打成 stdio MCP Server 可行。
4. **客户端自定义 MCP 的落盘文件已确认**：`~/.workbuddy/mcp.json`（`mcpServers` 形式，字段白名单 `type/command/args/env/cwd/url/headers/timeout`），由 `UserMcpFile` / `UserMcpProvider` 读写；默认 `customMcpEnabled: true`。官方界面上是 **连接器 → 自定义连接器**。这是自建 MCP 最常见的“手动装”落点（代码+官方 UI 文档），但仍需真机确认手写后在 UI/对话里可见。
5. **连接器数据目录**：按用户的状态/凭证在 `~/.workbuddy/connectors/<userId>/`（`connector-states.json`、`.credentials.v3.json` 等）；连接器自带技能扫描 `~/.workbuddy/connectors/skills/`；连接器市场/下载在 `~/.workbuddy/connectors-marketplace/`（含 `${WORKBUDDY_CONNECTOR_PACKAGE_DIR}` 变量）；`~/.workbuddy/connectors/` 还在文件保护白名单里。zspace 文档里旧路径 `~/.workbuddy/connectors/zspace-nas/credentials.json` 与现行“按 userId + v3”结构已不同，**不要照旧文档手写连接器包**。
6. **定时任务（自动化）是客户端内调度**：官方文档明确本地自动化需要“电脑开机、未休眠、运行 WorkBuddy AI”；支持单次/周期/间隔、工作空间、模型与技能、专家与连接器、权限、运行历史、测试运行（会真实执行）。代码里任务存 SQLite `~/.workbuddy/workbuddy.db` 的 `automations` / `automation_runs` 表（含 `rrule`、`next_run_at`、`cwds`、`skills_json` 等），**没有 OS cron 证据**；应用不在线会漏跑。容器 24h 在线正好适合做宿主，但“开机自启”在容器里是 entrypoint 负责。
7. **官方 Open API 可作外部触发**：官方有、且接口文档齐全——OAuth2.1 换 token 后：`GET /openapi/v2/localassistant`（本地助理是否在线）、`POST /openapi/v2/localassistant/message`（向 PC 端本地助理发消息触发任务，scope `user.localassistant.invokable`）、`GET /openapi/v2/localassistant/message`（历史/增量拉消息，scope `user.localassistant.readable`）；另有云端任务 `/openapi/v2/tasks` 与 ACP 通道。**社区 wb-scheduler 写的 `api.workbuddy.tencent.com/v2/automation/trigger` 在官方文档与客户端代码中均未找到 → 不要依赖**。
8. **客户端内置完整 CodeBuddy CLI 引擎（headless 可跑）**：deb 内置 `resources/app.asar.unpacked/cli/bin/codebuddy`（`@genie/agent-cli 2.176.0`，别名 `cbc`）。`--help` 实测支持 `-p/--print`、`--output-format json|stream-json`、`--input-format`、`--max-turns`、`--permission-mode`、`--mcp-config`、`--strict-mcp-config`、`--serve --port/--host/--auth`、`--acp`、`--resume/--continue`、`--bg`/`ps`/`logs`/`attach`/`kill`、`daemon`、`plugin`、`mcp`、`config` 等。但**独立运行要登录**：隔离 HOME 下 `-p "reply ok"` 输出 `Authentication required. Please use /login command`。CLI 默认写 `~/.codebuddy`（实测），设 `WORKBUDDY_CONFIG_DIR/CODEBUDDY_CONFIG_DIR` 后写该目录；桌面端 spawn 时传的是 `WORKBUDDY_CONFIG_DIR=<~/.workbuddy>`。**桌面登录态能否被 CLI `-p` 共享未验证**。
9. **Workspace 默认路径机制已确认，且本项目当前默认并不是 `/opt/wb/workspace`**：客户端 `AppConfigService`（`~/.workbuddy/app/app-config.json`）读 `defaultWorkspacePath`，校验（绝对路径、存在、可写、非根、不含 `~`）、无效则清空并回退 `$HOME/<AppName>`。容器 `HOME=/opt/wb/home`、AppName=`WorkBuddy` → 当前默认工作区是 **`/opt/wb/home/WorkBuddy`**。可通过界面设置（设置→系统设置→存储→默认工作空间存储路径）或**预置 `~/.workbuddy/app/app-config.json` 的 `defaultWorkspacePath: "/opt/wb/workspace"`** 改变（预置是否被保留待真机）。
10. **会话原始记录可被本地读取归档**：会话全文是 JSONL，路径 `~/.workbuddy/projects/<压缩后的cwd>/<sessionId>.jsonl`（代码 `sessionFileLocations` / `resolveLocalSessionJsonlPath`，CLI 实测也会写入；`session-artifacts.json`、`~/.workbuddy/workbuddy.db` 存会话与元数据）。桌面端还有 `deviceTransfer:exportSession/installSession` 的会话导出/导入通道。**把窗口原文（脱敏后）拷进 `.longscroll/windows/raw/` 可行，是比“让模型手写窗口卡”更接近 DSH 长卷的路线**；需真机验证 schema 稳定性与权限。
11. **配置/数据目录全景（代码已核）**：`~/.workbuddy`（可被 `WORKBUDDY_CONFIG_DIR` 覆盖）下：`app/`（Electron userData；`app/app-config.json`、`app/session/`）、`skills/`、`skills-marketplace/`、`connectors/`、`connectors-marketplace/`、`plugins/`、`experts/`、`plans/`、`binaries/`、`memory/`、`logs/`、`projects/`、`storage/`、`workbuddy.db`、`mcp.json`、`settings.json`、`settings.local.json`、`keyblob` 等；模型配置另在 **`~/.workbuddy-ai/models.json`**（官方 Model 文档）。环境变量：`WORKBUDDY_CONFIG_DIR` / `CODEBUDDY_CONFIG_DIR` / `WORKBUDDY_DATA_FOLDER_NAME`（默认 `.workbuddy`）/ `WORKBUDDY_USER_DATA_DIR` / `WORKBUDDY_APP_NAME` / `WORKBUDDY_APP_PATH` / `WORKBUDDY_INSTALL_DIR` / `WORKBUDDY_INSTANCE_NUMBER` / `WORKBUDDY_FORCE_NO_INSTANCE_NUMBER` / `WORKBUDDY_DEEPLINK_SCHEME(S)`。
12. **官方 Linux 分发现状**：官网下载页对 Linux 写的是「统信 UOS / 银河麒麟：请到系统应用商店下载」（社区 `ziyue67/workbuddy-linux` README 转述，官方更新接口印证）；实际官方有 **deb / rpm × x64 / arm64** 四个通道（更新接口 `copilot.tencent.com/v2/update?platform=workbuddy-linux-{x64,arm64}-{deb,rpm}` 返回版本 5.11.8.45417984），**没有 AppImage/tar、没有官方 apt 仓库、没有官方 Docker、没有 WorkBuddy 桌面版独立 CLI 安装文档**。官方安装指南只有 Windows/Mac。系统应用商店 = UOS/麒麟自带应用商店（第三方封装/仓库见社区 fnOS 项目）。
13. **深链**：scheme 为 `workbuddy` 和 `buddy-app`（可被 `WORKBUDDY_DEEPLINK_SCHEMES`/`WORKBUDDY_DEEPLINK_SCHEME` 覆盖；实例号可加后缀）。客户端处理 auth handoff code、聊天记录 zip 深链、MCP OAuth 回调等；完整路由表未逐一核。`.desktop` 里 `MimeType=x-scheme-handler/workbuddy;`（本项目 entrypoint 已注册）。
14. **社区生态的用途**：多数 star 高的项目是「账号池/自动签到/逆向 API 网关/CDP 注入」（非官方、有风控风险），**不建议内置**；真正可借鉴的是：`xingtu1996/xingtu-scheduled` 的自动化模板字段、`zuodila/workbuddy-remote` 的剪贴板桥接思路、`infometa/workbuddyskills` 的离线资料库、`@zenithspace/nas-connector` 的 stdio 连接器示例、`nebula-workbuddy-mcp` 的本地记忆 MCP + 历史会话导入思路。详见 ④。
15. **长卷当前缺口**：① SKILL.md 缺市场规范字段、硬编码 `/opt/wb/bootstrap/...` 路径；② 无 MCP 连接器形态；③ 窗口存档是模型手写摘要，未利用本地原始 JSONL；④ 数据目录是隐藏目录 `.longscroll` 可发现性弱；⑤ 自动换窗仍做不了（没有官方 hook/compaction 接口），但可用“原始会话 JSONL 定时归档 + 官方自动化维护”逼近“自动留痕”，而不是自动换窗。

---

## ② WorkBuddy 扩展面事实表

> 可信度：**高** = 官方文档/代码双证或实测；**中** = 单侧证据（官方文档或代码）或社区一致；**低** = 仅社区/未核。

| 面 | 结论 | 证据 | 可信度 |
|---|---|---|---|
| **Skills · 目录与加载** | 用户级：`~/.workbuddy/skills/<name>/SKILL.md`；项目级：`<cwd>/.workbuddy/skills/`；连接器自带：`~/.workbuddy/connectors/skills/`；市场包在 `~/.workbuddy/skills-marketplace/`。扫描器跟随符号链接目录、递归 ≤5 层、按目录名+`SKILL.md` 解析。 | 官方 Skills 页：上传/创建的技能默认保存在用户配置目录，所有项目可用；项目技能只在该项目可见。代码：`main/workbuddy-paths2.js` `getWorkbuddySkillsDir()`；`main/app-config-keys.js` `scanSkillsDirectory()`（含 `isSymbolicLink`）；`join(cwd,'.workbuddy','skills')`。 | 高 |
| **Skills · 格式/字段** | `SKILL.md` = YAML frontmatter + Markdown。官方市场字段：`name`、`display_name`、`display_name_en`、`description`、`description_zh`、`description_en`、`allowed-tools`（逗号分隔）、`version`、`examples_zh/en`、`author`；另有 `when-to-use`、`disable`、`disable-model-invocation`、`user-invocable`、`license` 可被本地解析。可选子目录：`references/`（`@references/xxx.md` 引用）、`scripts/`（经 Bash 执行）、`templates/`。 | 官方 [技能规范](https://open.workbuddy.cn/docs/skill)；[Skill 功能页](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Skills)。代码 `parseSkillFile()`。 | 高 |
| **Skills · 安装/管理** | UI：左侧「专家·技能·连接器」→ 技能；「添加技能」可上传 ZIP（SKILL.md 在 ZIP 根目录）/让 AI 查找创建；上传先过安全检测，低风险自动继续、高风险需手确认（设置可开“自动安装可信技能”，不跳检测）；支持关闭/卸载/更新。 | 官方 Skill 页、自动化/设置页；sandbaseai quickstart（ZIP 根目录 SKILL.md、字段补充）。 | 高 |
| **MCP 连接器 · 规范** | 包目录：`connector-meta.json` + `mcp.json` 或 `cli.json` + `icon.svg/png` + `skills/{name}/SKILL.md`（技能可选，MCP 推荐配）。`connector-meta.json`：`name`、`name_zh/en`、`description`、`description_zh/en`、`source`（全局唯一 kebab-case）、`type`（`mcp` 默认/`cli`）、`auth_mode`（无/`token`/`server-side`）、`version`、`examples_zh/en`、`minWorkbuddyVersion` 等。接入方式二选一：MCP+Skill（推荐）或 CLI+Skill。 | 官方 [连接器规范](https://open.workbuddy.cn/docs/connector)；`@zenithspace/nas-connector` npm README；`infometa/workbuddyskills/connectors/*` 632 个真实配置。 | 高 |
| **MCP 连接器 · mcp.json** | `mcpServers` 只能 1 个 Server。字段：`type`（`sse`/`streamableHttp`/`stdio`；stdio 可省）、`command`、`args`、`cwd`（v4.22.15）、`env`（支持 `${VAR}`）、`url`、`headers`、`timeout`、`disabledTools`、`runtime`（v5.0.0，仅 `{type:"node",version}`）、`npmRegistry/npmRegistries`、`staticEnv`、`staticHeaders`（v5.0.0）。HTTP 生产要求 HTTPS；stdio 可本地 `/ npx / uvx / node`。 | 官方连接器规范；`nas-connector` 实例：`{"preAuth":"cli","mcpServers":{"zspace-nas":{"type":"stdio","command":"npx","args":["-y","@zenithspace/nas-connector"],"runtime":{"type":"node","version":"20"},"timeout":60000}}}`。代码 `connector-harness-marketplace.js` 另见 `${WORKBUDDY_CONNECTOR_PACKAGE_DIR}`、`.credentials.v3.json`。 | 高 |
| **MCP 连接器 · 自定义安装路径** | ① 官方 UI「连接器 → 自定义连接器」（官方文档明确）；② 落盘 `~/.workbuddy/mcp.json`（`mcpServers`，字段白名单 `type/command/args/env/cwd/url/headers/timeout`），`UserMcpFile`/`UserMcpProvider` 读写，`customMcpEnabled` 默认 true；③ 连接器市场包由客户端下载到 `~/.workbuddy/connectors-marketplace/`，按用户状态在 `~/.workbuddy/connectors/<userId>/`，**不建议手改**；④ 社区/旧文档的 `~/.workbuddy/connectors/<name>/credentials.json` 不是现行安装规范。 | 官方 [连接器页](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Connector)；代码 `main/server.js` `UserMcpFile.filePath=join(configDir,'mcp.json')`、`loadPersistentState` `join(configDir,'connectors',userId)`；`main/module.app-server.js` `connector-states*.json`。 | 高（落盘路径）/ 中（手写后 UI 是否即时识别，待真机） |
| **MCP 连接器 · 认证** | `auth_mode` 省略=无认证；`token`=`token-schema.json` 表单（用户自填 API Key/Base URL，v4.23.0，支持 stdio 注入 `env` / HTTP 注入 `headers`/`url`）；`server-side`=云端 OAuth（`mcp_oauth` 动态注册或 `oauth2_code` 预注册，token 云端托管，v4.24.0）；另有 `preAuth:"cli"` + `cli.json`（旧式 CLI 授权调度，客户端仍识别并兼容 `applyLegacyPreAuth`）。 | 官方连接器规范；nas-connector 的 `cli.json`/`mcp.json`。 | 高 |
| **定时任务 · 本地自动化** | 客户端内「自动化」：单次/周期（日/周/两周/月/年）/间隔（小时+星期）；配置名称、工作空间、提示词、模型与技能、专家与连接器、权限、有效期；有运行历史、测试运行（真实执行）。**需电脑开机未休眠且运行 WorkBuddy AI**；没有公开 OS cron/系统级调度证据。数据在 `~/.workbuddy/workbuddy.db` 的 `automations` / `automation_runs`。 | 官方 [自动化](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Automation)；代码 `main/storage.js` 建表/迁移 `automations`、`automation_runs`；`main/server.js` 有 cloud automations（read-only）合并仓库。 | 高（本地自动化）/ 中（云自动化具体行为） |
| **定时任务 · 外部触发/远程控制** | 官方路径：① Open API 本地助理发消息（见下）；② 助理（远程控制）：微信扫码、企业微信、钉钉、Slack、Telegram、Discord → 发给 PC 上 WorkBuddy 执行并回传；多平台同一会话；需开机+运行+建议开“允许锁屏运行”。社区 `wb-scheduler` 用 `https://api.workbuddy.tencent.com/v2/automation/trigger` + Bearer Token + workflow_id：**未在官方文档、客户端代码中找到**，不采信为官方能力。 | 官方 [助理远程控制](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Assistant-Remote-Control)；官方 [Open API](https://open.workbuddy.cn/docs/openapi)（`GET/POST /openapi/v2/localassistant*`）；`21967201/wb-scheduler` README（社区）。 | 官方路径高；社区 trigger 低 |
| **CLI / headless** | 客户端内置 `@genie/agent-cli 2.176.0`（`resources/app.asar.unpacked/cli/bin/codebuddy`，别名 `cbc`）。支持 `-p/--print` 非交互、`--output-format` text/json/stream-json、`--input-format`、`--max-turns`、`--permission-mode`（default/bypassPermissions/acceptEdits/plan/dontAsk/auto）、`--allowedTools/--disallowedTools/--tools`、`--mcp-config/--strict-mcp-config`、`--serve`（HTTP/Web UI/ACP over HTTP SSE，`--port/--host/--auth`）、`--acp`、`--settings/--setting-sources`、`--resume/--continue/--session-id/--bg`、`daemon/ps/logs/attach/kill/plugin/mcp/config`。**实测空白环境 `-p` 报 “Authentication required. Please use /login command”**；CLI 独立默认为 `~/.codebuddy`，设 `WORKBUDDY_CONFIG_DIR` 后用该目录。桌面端 spawn 参数为 `--serve --no-session-persistence --setting-sources user --settings {...} --mcp-config <g> --strict-mcp-config`，env 含 `ELECTRON_RUN_AS_NODE=1`、`CODEBUDDY_CONFIG_DIR=WORKBUDDY_CONFIG_DIR=<configDir>`、`CODEBUDDY_FORCE_LITE_WB_BUNDLE=1`、`CODEBUDDY_FORCE_HEADLESS_BUNDLE=1`、`CODEBUDDY_HOST=workbuddy-desktop`。 | 官方无 WorkBuddy 桌面版 CLI/headless 文档；deb 内 CLI `--help` 实测；`main/sidecar-manager.js`；`cli/bin/codebuddy` 分流逻辑。 | 高（能力存在）/ 中低（桌面登录共享、独立跑通待真机） |
| **深链** | `workbuddy://` 与 `buddy-app://`（实例可加后缀）；`.desktop` 注册 `x-scheme-handler/workbuddy`。已见处理：auth handoff code（`loginWithAuthHandoff`）、聊天记录 zip 深链（`echatChatHistoryDeeplink`）、MCP OAuth 回调（`parseDeepLinkCallback`/`handleExternalOAuthCallback`）。完整路由表未枚举。 | `main/workbuddy-paths2.js` `deriveDefaultSchemes/getRegisteredDeepLinkSchemes`；`main/server.js` auth handoff/chat history；`app.asar` code。 | 高（scheme/寄存器）/ 中（路由全集） |
| **登录态持久化** | 应用数据都在 `~/.workbuddy`：Electron `userData=~/.workbuddy/app`、`sessionData=~/.workbuddy/app/session`（Cookie/本地存储）；`keyblob` 在配置根；`workbuddy.db`、`storage/` 等。容器把 `/opt/wb/home`（含 `.workbuddy`）整体挂载 → 登录态随 home 卷保留。未发现需要系统 keyring 才能登录的证据（应用自带 `safeStorage`/`keyblob` 保护逻辑）。 | `main/app-instance.js`（`setPath('userData', n.m()); setPath('sessionData', n.f())`）；`main/runtime-paths.js`；`main/workbuddy-paths2.js`；`fs-protection.js` 保护路径（含 `app`、`keyblob`、`memory`、`logs`）。 | 中高（结构已核；跨重建实际复登未在本轮真机验证） |
| **工作空间** | 输入框下方「选择工作空间」：已有工作区搜索、新建工作空间、**打开本地文件夹选任意目录**。默认根：`defaultWorkspacePath`（`~/.workbuddy/app/app-config.json`）→ 回退 `$HOME/<AppName>`。本项目当前默认 = `/opt/wb/home/WorkBuddy`；可预置为 `/opt/wb/workspace`。 | 官方 [创建任务](https://www.workbuddy.ai/docs/zh/workbuddy/Create-Task)；[系统设置](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/System-Settings)（默认工作空间存储路径）；代码 `server.js` `Pc='defaultWorkspacePath'`、`resolveDefaultWorkspaceRootUncached()`、`AppConfigService`。 | 高 |
| **配置 / 设置** | `~/.workbuddy/app/app-config.json`（桌面 AppConfig：`defaultWorkspacePath` 等）；`~/.workbuddy/settings.json` + `settings.local.json`（CLI/插件设置，保护路径）；项目 `.codebuddy/settings.json` 等；UI 偏好 `~/.workbuddy/storage/user-<uid>-<enterprise>/global/preferences.json`；账号快照 `~/.workbuddy/storage/skeleton/account-snapshot.json`；模型 `~/.workbuddy-ai/models.json`（官方）。官方系统设置：语言（简中/繁中/EN/葡/印尼）、字号、主题浅/深、简洁模式、发送键、允许锁屏运行、开机自启、默认工作空间路径、缓存/任务保留期（永久/90/60/30 天）、网络代理（直连/跟随系统/手动）、自动安装可信技能、专家技能推荐、智能体团队、本地技能与记忆、本地记忆/生成对话记忆、自定义模型。 | 官方系统设置页、[模型配置](https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Model-Configuration)；代码 `server.js` `AppConfigService`；`shell-env-async.js`；`app-config-keys.js`；`connector-harness-marketplace.js`（`settings.json` `enabledPlugins`）。 | 高（键名/路径）/ 中（预置 theme/language 的精确落盘 key） |
| **更新** | 官方更新接口 `https://copilot.tencent.com/v2/update?platform=workbuddy-linux-{x64,arm64}-{deb,rpm}`（失败回退 `https://www.workbuddy.cn/v2/update`），当前版本 `5.11.8.45417984`（2026-12-01 构建）；有官方 deb/rpm。客户端含 update-service，子 CLI 强制 `DISABLE_AUTOUPDATER=1`；桌面端自动更新可用本项目 `APP_READONLY=on` 间接防写（客户端目录只读）。未发现桌面端独立 `DISABLE_AUTOUPDATER` 环境变量开关。 | 实测更新接口（deb/rpm × x64/arm64 均返回）；Dockerfile 注释；`main/update-service*.js`；`main/sidecar-manager.js`（CLI env）；`ziyue67/workbuddy-linux` README（下载页说明）。 | 高 |
| **官方 Linux 支持** | 官方下载页只列 macOS/Windows/iOS/Android/鸿蒙，Linux 标注「统信 UOS / 银河麒麟：请到系统应用商店下载」；官方实际通过更新接口提供 deb/rpm × x64/arm64；无官方 apt/yum 源、无官方 Docker、无 AppImage/tar、无 WorkBuddy 桌面 CLI/headless 文档；官方安装指南仅 Win/Mac；Linux 客户端本身是 Electron（systemd/桌面环境集成、托盘等按发行版）。 | 社区 `ziyue67/workbuddy-linux` README 引官网下载页；官方更新接口实测；`workbuddy.ai` 文档导航（仅 Installation-Mac/Win）。 | 高 |
| **多账号 / 国际化 / 无障碍** | 多账号切换为社区 CDP 方案，无官方多账号文档（不作为容器能力）；国际化官方支持简中/繁中/EN/葡/印尼；无障碍（读屏等）本轮未查证；Linux 托盘/通知/无障碍依赖桌面环境，容器内 fluxbox 下未验证。 | 官方系统设置页（语言）；社区 `RuiC-freebuddy`、`BuddyBot`；其余未查证。 | 中（i18n）/ 低（无障碍、托盘） |

---

## ③ 长卷 Skill 改进清单

### 3.1 当前实现与事实对齐

- 已做对的：数据目录 `/opt/wb/workspace/.longscroll` 落在工作空间挂载卷；SKILL.md 与零依赖 `longscroll.mjs` 分离；不依赖模型摘要（笔记/规则/BM25 都是确定性文件操作）。
- 结论修正：`docs/长卷复刻说明.md` 说“WorkBuddy 的扩展面只有三样（Skill / 连接器 / 专家）”**不准确**——官方还有：自动化、助理（IM 远程控制）、Open API（含本地助理消息）、深链、内置 CLI 引擎（headless/--serve/ACP）、项目级 Skill、模型自定义。自动换窗仍做不了，但“原始会话 JSONL 归档 + 外部触发/定时维护”是官方扩展面内可做的。

### 3.2 打包成 MCP 连接器（stdio）：可行性、结构与草案

**可行性：高。** 官方连接器规范明确 stdio 本地进程可用，客户端自定义 MCP 存 `~/.workbuddy/mcp.json`，且长卷全部是本地确定性工具（无网络、无鉴权）。

**方案 A（推荐，零审核、最省事）：长卷 = Skill（保留现状）+ 可选自定义 MCP。**
- 在 `docker/longscroll/scripts/` 增 `longscroll-mcp.mjs`（或给 `longscroll.mjs` 加 `--mcp` 模式），零依赖实现 MCP stdio JSON-RPC（`initialize` → `tools/list` → `tools/call`；stdout 只输出 JSON-RPC，日志走 stderr）。
- 安装：entrypoint 在 `~/.workbuddy/mcp.json` 缺少 `longscroll` 时合并写入（用 node/python 读改写，**不覆盖用户已有 server**）。或由用户在 UI「连接器 → 自定义连接器」里粘贴同一段配置。
- 从 Skill 调用改为通过 MCP 工具调用（模型看到结构化工具描述，减少 SKILL.md 指令长度）；但 SKILL.md 仍保留，教模型何时用哪个工具。

**`~/.workbuddy/mcp.json` 草案**（客户端用户级 MCP，字段白名单内；不要放 `runtime`，该字段属于连接器包 schema）：

```json
{
  "mcpServers": {
    "longscroll": {
      "type": "stdio",
      "command": "node",
      "args": ["/opt/wb/bootstrap/longscroll/scripts/longscroll-mcp.mjs"],
      "env": {
        "LONGSCROLL_DIR": "/opt/wb/workspace/.longscroll"
      },
      "timeout": 30000
    }
  }
}
```

> 注意：容器镜像已有 `nodejs`（Node 18+）；若改用连接器包并声明 `runtime`，则需 `minWorkbuddyVersion: "5.0.0"`。若 `command` 在客户端 PATH 中不可用，可改成 `/usr/bin/node` 或镜像内绝对路径（待真机验证）。

**方案 B（分发/市场）：打成连接器包**（要提交 WorkBuddy Open Platform 审核；本地自用不必）：

```text
longscroll/
├── connector-meta.json
├── mcp.json                 # 带 runtime，见下
├── icon.png                 # 64×64+，透明底
└── skills/
    └── longscroll/
        └── SKILL.md
```

`connector-meta.json` 草案（字段按官方规范）：

```json
{
  "name": "长卷 LongScroll",
  "name_zh": "长卷 LongScroll",
  "name_en": "LongScroll",
  "description": "LongScroll work ledger for WorkBuddy: four-section notes, pinned rules, window archive with BM25 recall, and handoff anchors.",
  "description_zh": "WorkBuddy 长卷：四段式工作笔记、固定规则、窗口存档 BM25 回查与交接锚点。",
  "description_en": "LongScroll work ledger for WorkBuddy: four-section notes, pinned rules, window archive with BM25 recall, and handoff anchors.",
  "source": "longscroll",
  "type": "mcp",
  "version": "1.0.0",
  "examples_zh": [
    "读一下长卷笔记，按上次交接继续",
    "把当前窗口要点存进长卷，并生成交接锚点",
    "在旧窗口里回查 23881 端口"
  ],
  "examples_en": [
    "Read my LongScroll notes and continue from the last handoff",
    "Save this window and generate a handoff anchor",
    "Search old windows for port 23881"
  ],
  "minWorkbuddyVersion": "5.0.0"
}
```
> 无 `auth_mode`（无需认证）。若不想吃 `runtime` 的 v5.0.0 门禁，可去掉 `runtime` 与 `minWorkbuddyVersion`，直接用容器内 node 绝对路径；代价是依系统 Node。

连接器包内 `mcp.json`（比方案 A 多 `runtime`）：

```json
{
  "mcpServers": {
    "longscroll": {
      "type": "stdio",
      "command": "node",
      "args": ["scripts/longscroll-mcp.mjs"],
      "env": { "LONGSCROLL_DIR": "/opt/wb/workspace/.longscroll" },
      "timeout": 30000,
      "runtime": { "type": "node", "version": ">=18.0.0" }
    }
  }
}
```
> 连接器包内 `args` 相对路径是否按包目录解析，未在真实包验证；保守做法是包内由 `cwd`/`${WORKBUDDY_CONNECTOR_PACKAGE_DIR}` 风格解析，或先用绝对路径 + 安装脚本写配置。提交审核前需真机/审核环境验证。

**MCP 工具草案**（与当前 CLI 子命令一一对应，建议全部只读优先、写操作明确返回路径）：
- `longscroll_status()` → 目录、计数、最新窗口/交接号
- `longscroll_notes_read()` / `longscroll_notes_write(text)` / `longscroll_notes_append(text)` / `longscroll_notes_search(keyword)`
- `longscroll_rules_list()` / `longscroll_rules_add(text)` / `longscroll_rules_remove(index)`
- `longscroll_window_save(text)` / `longscroll_window_list()` / `longscroll_window_read(n, grep?)` / `longscroll_window_search(query, limit?, window?, errors?)`
- `longscroll_handoff_write(ledger)` / `longscroll_handoff_read(n?)` / `longscroll_handoff_list()`
- `longscroll_redact(text)`
- （新增）`longscroll_window_import()`：从 `~/.workbuddy/projects/*/*.jsonl` 导入原始会话并脱敏归档（见 3.4）
- 可选 MCP `annotations`：写操作标 `readOnlyHint:false`；全部本地无外发。

### 3.3 SKILL.md 优化

现状：`name`、`description` 有；`description` 里触发词较全（`/longscroll`、换窗、交接、记笔记、回查旧窗口、对话很长、工具输出多、新任务沿用旧上下文）。问题与建议：

1. **补全 frontmatter**（市场规范 + 更好展示）：`display_name: 长卷 LongScroll`、`display_name_en: LongScroll`、`description_zh`、`description_en`、`examples_zh/en`（3 条）、`version: 1.0.0`、`author: paopaocat`；`allowed-tools` 视客户端支持情况加（如 `Bash,Read`），不确定就先不加（本地解析器能识别，但客户端工具名白名单语义未真机验证）。
2. **去掉硬编码 `/opt/wb/bootstrap/longscroll/...`**：skill 内统一写 `$HOME/.workbuddy/skills/longscroll/scripts/longscroll.mjs`（跟随软链可读），或镜像加 `/usr/local/bin/longscroll` wrapper（`#!/bin/sh exec node /opt/wb/bootstrap/longscroll/scripts/longscroll.mjs "$@"`），SKILL.md 只写 `longscroll <cmd>`。这样打包成连接器/换路径都不坏。
3. **分层，避免上下文占用**：SKILL.md 保持 < 约 200 行（现在 4.7KB/约 150 行，已偏长但可接受）；把命令全表/数据结构/错误处理放到 `references/commands.md`、`references/data-model.md`，SKILL.md 只在需要时让 AI 读。官方支持 `@references/xxx.md` 引用（客户端实际是否自动内联未验证，保守写法：“需要完整参数时读取 `references/commands.md`”）。
4. **触发与守卫**：开头写清“何时用/何时不用”；加“若没有 `node` 或脚本失败，直接读写 `$LONGSCROLL_DIR` 下文件，不要编造命令输出”。提醒“不要声称自动换窗/自动裁剪工具结果”。
5. **开头流程降噪**：当前“一开始就 notes read / handoff read / rules list”会每轮增加调用；建议只在触发词命中、长任务接手或用户说“继续”时执行；否则按需。
6. **把交接锚点的写入做成一条命令**：现在 `handoff write --from /tmp/handoff-ledger.md` 需要 AI 先建临时文件；给脚本加 `--stdin` 或允许 `@file`、并支持从 std notes 自动组合模板，减少 AI 手写临时文件。
7. **数据可发现性**（3.5）写进 SKILL.md 的“文件位置”说明。

### 3.4 自动化逼近：现实边界与可行增量

- **做不了（不要承诺）**：自动感知 token 预算、自动换窗/新建会话、改写发往模型的上下文、裁剪旧工具结果、同轮续写、HUD/按钮/设置页。官方没有公开这些 hook/compaction API；客户端 UI 注入属逆向。
- **官方扩展面内可做**：
  1. **原始会话 JSONL 归档（最高价值）**：新增 `longscroll window import`，扫描 `~/.workbuddy/projects/*/*.jsonl`（以及可选 `workbuddy.db` 的 sessions 元数据），按 session 聚合、脱敏后写成 `windows/raw/<timestamp>-<sessionId>.md`，并在 BM25 索引里可查。这样回查是“原始窗口文本”，不再只是模型手写摘要。注意：只读复制、不写 `workbuddy.db`/不删原件；schema 与路径待真机验证；原始内容可能含 secrets，必须先过 `redact()`（并考虑用户显式确认）。
  2. **定时归档/维护**：用 ① 宿主 cron/脚本（最可控，读 JSONL → 脱敏 → 写入宿主可见目录）或 ② WorkBuddy 本地自动化（在客户端内建每日/每周任务，prompt 让 AI 运行 `longscroll` 维护笔记/清理旧窗口）；③ 外部系统可用官方 Open API 本地助理消息或 IM 助理触发。定时任务不能替你“换窗”，但能“自动留痕/备份/生成索引/清理过期窗口”。
  3. **CLI hooks 实验（P2，仅登记）**：内置 CLI 引擎支持 hooks（代码见 `PreToolUse/PostToolUse/UserPromptSubmit/SessionStart/SessionEnd/Stop/PreCompact`、`disableAllHooks` 等），桌面端 spawn 时 `--setting-sources user` 会加载用户 `~/.workbuddy/settings.json`。**但桌面端是否允许/生效、stop hook 输入是否带 transcript 路径均未验证，且可能有策略禁用**。若真机验证可行，Stop/SessionEnd hook 可自动把会话 JSONL 归档，价值很大；不建议现在依赖。
  4. **长卷维护自动化模板**：给用户 2~3 条可复制的自动化配置（如“每天 23:30 读 `~/.workbuddy/projects` 新会话并生成脱敏窗口卡；每周日汇总 `.longscroll/notes.md`；失败只写日志不覆盖旧文件”），依据 `xingtu1996/xingtu-scheduled` 的字段结构（触发/cwd/prompt/产物落点）。
- **数据可发现性/备份**：
  - `.longscroll/` 是隐藏目录，文件选择器/用户浏览不直观。建议（不破坏现有 CLI 默认）：保持 `/opt/wb/workspace/.longscroll` 为数据真源，同时在 `/opt/wb/workspace/长卷/` 放软链或 `README.md` + 索引；或提供 `longscroll export --to <目录>` 生成可读副本。
  - 备份：`.longscroll` 全是文本（md/json），直接随 `/opt/wb/workspace` 走 NAS 共享与备份即可；新增 `longscroll backup`（打 tar.gz 到指定目录）可交给宿主定时脚本。提醒别把整个 `.workbuddy` 的 `keyblob`/凭证拷进公开共享。
  - 若 `defaultWorkspacePath` 预置为 `/opt/wb/workspace`，用户在 UI 里看到的工作区与长卷数据根一致，可发现性最好（见 W1）。

### 3.5 真机验证方法（只给命令，不改容器/不起服务）

> 以下命令在容器内（`docker exec -it workbuddy-client bash`）执行；只读。

1. 软链与 SKILL.md 可读：
   ```bash
   ls -la /opt/wb/home/.workbuddy/skills/
   ls -la /opt/wb/home/.workbuddy/skills/longscroll/SKILL.md
   head -20 /opt/wb/home/.workbuddy/skills/longscroll/SKILL.md
   node --version && node /opt/wb/home/.workbuddy/skills/longscroll/scripts/longscroll.mjs status
   ```
2. 看客户端是否扫描到/报错（日志目录 `~/.workbuddy/logs`）：
   ```bash
   ls -la /opt/wb/home/.workbuddy/logs/ | tail
   grep -a -iE "skill|SKILL.md|longscroll|Failed to parse skill" /opt/wb/home/.workbuddy/logs/*.log 2>/dev/null | tail -40
   ```
3. UI 验证：左侧「专家·技能·连接器」→ 技能 → 已安装本地技能应出现 `longscroll`（若没有，点刷新/重启容器再试）；在对话输入 `/` 看技能选择，或直接输入 `/longscroll` / “换窗” 触发；工作空间选 `/opt/wb/workspace` 执行一次 `longscroll.mjs status` 验证写权限。
4. 项目级技能验证：在工作区 `/opt/wb/workspace/.workbuddy/skills/<name>/SKILL.md` 放一个测试技能，确认只在当前工作区可见（可选）。
5. 验证 MCP 自定义连接器（若试 W5）：先写 `~/.workbuddy/mcp.json`（不覆盖已有）→ 重启客户端或 UI 刷新 → 在连接器页看是否出现 `longscroll`；对话中问“列出 longscroll 工具”看模型能否调用；观察 `~/.workbuddy/logs` 是否有 MCP 启动错误。
6. 验证默认工作空间预置（W1）：备份并检查 `~/.workbuddy/app/app-config.json` 是否已有 `defaultWorkspacePath`；写入后重启客户端，新建任务看默认工作区是否 `/opt/wb/workspace`；确认应用未覆盖该键。
7. 验证 CLI 登录共享（W8，可选）：
   ```bash
   cd /opt/wb/app/resources/app.asar.unpacked/cli
   HOME=/opt/wb/home WORKBUDDY_CONFIG_DIR=/opt/wb/home/.workbuddy CODEBUDDY_CONFIG_DIR=/opt/wb/home/.workbuddy CODEBUDDY_FORCE_LITE_WB_BUNDLE=1 node bin/codebuddy -p "回复 ok" --max-turns 1
   ```
   若报 Authentication required：说明桌面登录态未共享给独立 CLI（或需 CLU 配置）；再看能否 `--serve`/CLI 内 `/login`（不建议把主号 token 暴露到脚本）。
8. 验证原始会话 JSONL：`find /opt/wb/home/.workbuddy/projects -name '*.jsonl' -mmin -60 | head`，确认刚聊过的窗口文件存在、结构（只读查看）；再决定 `window import` 的解析字段。

---

## ④ 其他可整合能力（含社区仓库调研）

### 4.1 社区 Skills / 定时任务 / 自动化仓库（只列可反哺本项目的点）

| 仓库 | 它做了什么 / 对 WorkBuddy 的用法 | 可反哺容器项目 | 风险 / 建议 |
|---|---|---|---|
| [xingtu1996/xingtu-scheduled](https://github.com/xingtu1996/xingtu-scheduled) | 22 条**工具中立**定时任务清单（19 条 WorkBuddy automation + 3 条 Claude Code），含触发、cwd、prompt 全文、产物落点、失败留痕；YAML registry | 直接作为“自动化模板”参考：给用户 2~3 条长卷/备份/归档任务的 prompt 模板（W4） | 纯文档/模板，低风险；路径为占位符 |
| [21967201/wb-scheduler](https://github.com/21967201/wb-scheduler) | Cloudflare Workers Cron → `POST https://api.workbuddy.tencent.com/v2/automation/trigger`（Bearer WB_TOKEN + workflow_id）；称可“双触发源”；提到本地 `localhost:8099` | “外部 Cron 点火”的思路；但应改用官方 Open API 本地助理消息（W6） | 端点未在官方文档/客户端代码找到；不要直接照搬；Cloudflare 部署会托管 token |
| [HRuiCcc/RuiC-freebuddy](https://github.com/HRuiCcc/RuiC-freebuddy) | 桌面端增强面板（Win/mac）：多账号备份/切换、签到、Token 用量、模型管理、会话分支迁移、定时任务、输入框暂存；基于 CDP 注入 | ①会话迁移/导出思路；②CDP 注入参考；③显示其找到的本地配置路径 | 仅 Win/mac、非官方、注入风险；**不移植进容器默认** |
| [HanoCode/BuddyBot](https://github.com/HanoCode/BuddyBot) | 控制台：自动任务、自动签到、号池切换、CDP 注入、主题、账号切换 | 账号池/定时任务管理思路 | 风控/条款风险；不内置 |
| [88lin/workbuddy-auto-signin](https://github.com/88lin/workbuddy-auto-signin) | 自动签到/成长中心奖励；AI 配置 Windows/macOS 定时任务；零 Token 静默 | 无（只印证 WorkBuddy 账号接口自动化存在） | 非官方、使用账号 token；**不建议主号/默认内置** |
| [L0NE-6/WorkBuddy-Daily](https://github.com/L0NE-6/WorkBuddy-Daily) | 成长中心签到（国内桌面/小程序 + 国际版），Token 永续、任务回读、补领；青龙/Actions | 定时脚本/失败回读模式 | 同上，风控风险 |
| [baiyea/workbuddy2api-ui](https://github.com/baiyea/workbuddy2api-ui) | WorkBuddy 反代为 OpenAI/Anthropic API，桌面 exe 或 docker compose，自动签到、多账号轮换 | “独立 compose 起外部服务”的部署形态 | 逆向协议、账号封禁风险；如用需独立 compose/小号，绝不放本容器 |
| [ithtelab/workbuddy-manager](https://github.com/ithtelab/workbuddy-manager) | 账号池管理 + OpenAI 兼容反代：扫码纳管、定时签到保活、密钥分发、白名单、用量 | 运维参考 | 高风险，不内置 |
| [yb-zhai/nebula-workbuddy](https://github.com/yb-zhai/nebula-workbuddy)（npm `nebula-workbuddy-mcp`） | “记忆星云”MCP Server：零依赖本地记忆引擎 + WorkBuddy 历史会话导入，stdio JSON-RPC，离线可用 | 参考其“导入 WorkBuddy 历史会话”的源路径/解析方式；参考其 MCP 打包（W3/W5） | 未审计；可读源码借鉴，不直接装 |
| [zuodila/workbuddy-remote](https://github.com/zuodila/workbuddy-remote) | 非 Docker：无头 X+WM+VNC+WebSocket 网关+Win/mac 客户端；自建剪贴板桥、图片粘贴、分辨率随窗口 | 剪贴板/图片粘贴体验改进思路（本项目 KasmVNC 是否够用待评） | 参考；不替换现方案 |
| [1736608552/workbuddy-fnos](https://github.com/1736608552/workbuddy-fnos)、[Kano-u/workbuddy-novnc](https://github.com/Kano-u/workbuddy-novnc) | fnOS 原生 WebUI 适配 / 极简 noVNC | 轻量串流/外壳参考 | 不做 Docker，仅参考 |
| [infometa/workbuddyskills](https://github.com/infometa/workbuddyskills) | 公开市场归档：295 skills、632 connectors、429 experts、61 官方插件、30 团队插件；离线检索 | 放 `workspace/skills-src/` 当离线资料库；拿真实 `mcp.json`/`connector-meta.json`/`SKILL.md` 对照写法 | 只作学习；第三方 Skill 有 prompt 注入/脚本风险，安装前审来源 |
| [sandbaseai/workbuddy-skill](https://github.com/sandbaseai/workbuddy-skill) | Atlas：2 万+ Skill 快照、精选可直接导入的 WorkBuddy 包；quickstart 整理 WorkBuddy 安装路径/字段 | 选型/适配规范参考；`docs/adapting-skills.zh-CN.md` 给出 WorkBuddy 包字段与 ZIP 根 SKILL.md 约定 | 目录不等于安全；仍需人工审阅 |
| [ziyue67/workbuddy-linux](https://github.com/ziyue67/workbuddy-linux)、[jiashuaibei/workbuddy-linux](https://github.com/jiashuaibei/workbuddy-linux) | 一键装 deb/rpm、版本索引、校验、TLS 修复建议 | 印证官方四个 Linux 通道与下载页口径（W7/W10） | 参考；项目已自行从官方接口取包 |
| [@zenithspace/nas-connector](https://www.npmjs.com/package/@zenithspace/nas-connector) | 极空间官方风格连接器：MCP stdio + `preAuth:"cli"` + cli.json；41 工具、33 Skill；README 给出包结构与安全说明 | **mcp.json / connector-meta.json / 连接器包结构的范本**（W5） | 读取授权凭证明文 JSON 等安全注意可借鉴；不直接捆绑 |

### 4.2 容器可做的“WorkBuddy 外围”能力（按 风险/收益 排序）

| 排序 | 能力 | 做法 | 评估 |
|---|---|---|---|
| 1（高收益/低风险） | **预置默认工作空间** | 首次启动写 `~/.workbuddy/app/app-config.json` `defaultWorkspacePath=/opt/wb/workspace`（文件不存在才写） | 让新任务、用户选择、长卷数据都在同一可见卷；待真机验证 |
| 2（高/低） | **保持自动化的宿主在线** | 容器 24/7 + `restart:unless-stopped` + `init:true` + 健康检查；文档写明“客户端必须在跑”；不做额外进程 | 官方自动化前提已满足；无需 cron 常驻 |
| 3（高/中） | **本地会话 JSONL 定时归档** | 宿主 cron 或容器内小脚本（非模型）扫描 `~/.workbuddy/projects/*/*.jsonl` → 脱敏 → `.longscroll/windows/raw/`；只读原文件 | 数据可回查价值高；需真机确认 schema；注意隐私 |
| 4（中/中） | **官方自动化模板 + 助理远程控制** | 文档给用户的 WorkBuddy 自动化配置模板（长卷维护/备份）；教用户开「允许锁屏运行」并用微信/Slack 助理远程触发 | 全官方能力、无逆向；需客户端保持运行与账号在线 |
| 5（中/中） | **长卷 MCP 连接器（stdio）** | `longscroll-mcp.mjs` + `~/.workbuddy/mcp.json` 合并写入；打包规范见 ③ | 结构化工具、降低 prompt 依赖；mcp.json 手写路径待真机；不替代 Skill |
| 6（中/中） | **Open API 本地助理外部触发** | 第三方应用 OAuth2.1 → `POST /openapi/v2/localassistant/message`（scope `user.localassistant.invokable`）；外部 cron/告警系统可触发本地任务 | 官方接口；需用户注册开放平台与 OAuth 授权；token 管理成本；仅作高级可选项 |
| 7（中/中） | **更新检查提示** | entrypoint 启动时请求 update API，比对已装版本（`/opt/wb/app/package.json`? 以 deb 版本为准），有新版本仅打日志提示重建镜像 | 低风险、无自动升级；超时/断网静默 |
| 8（中高/中） | **headless CLI 外壳** | 调内置 `codebuddy -p` / `--serve` 做无界面任务或外部编排；需先真机确认登录态共享 | 若通，可替代部分 GUI 操作/定时任务；若不通，保留为未启用能力 |
| 9（高/中） | **CDP 远程调试 / UI 注入** | 启动加 `--remote-debugging-port` 或注入前端（社区 RuiC/BuddyBot 路线） | 可做多账号/自动签到/UI 增强，但属逆向、暴露控制权、易随版本失效；**不默认内置** |
| 10（高/低） | **反向代理 API 网关 / 账号池** | 另起 compose（独立项目）跑 workbuddy2api / manager | 账号风控、条款风险；不放进本容器镜像，也不做集成推荐 |
| 11（低/低） | **剪贴板/通知/托盘/上传页增强** | 容器已有 BROWSER、desktop file、收件箱上传页；KasmVNC 剪贴板/通知/托盘未验 | 需真机评估后再决定是否做；暂不新增 |

---

## ⑤ 对项目的优化建议清单

> 编号 W1…；与 `00-项目自审观察.md` 的 X 编号不冲突。优先级：P0 本轮/下一轮必做；P1 值得排期；P2 可选/观察。所有改动只涉及项目文件（脚本/SKILL/文档/entrypoint 之一），不内置第三方风险能力。

| ID | 现状 | 建议 | 依据 | 收益 | 成本/风险 | 优先级 |
|---|---|---|---|---|---|---|
| W1 | compose 注释说“输入框下方选择 /opt/wb/workspace”，但默认根实际是 `/opt/wb/home/WorkBuddy` | entrypoint 首次启动（文件不存在时）预置 `~/.workbuddy/app/app-config.json` 的 `defaultWorkspacePath: "/opt/wb/workspace"`；若已有该键不覆盖；文档加“界面设置→系统设置→存储→默认工作空间路径”的手动兜底 | 代码 `AppConfigService`、`Pc='defaultWorkspacePath'`；官方系统设置页 | 新任务/工作区/长卷数据统一落在 NAS 大容量卷，用户少一步 | 文件覆盖/版本变更风险；需真机验证；成本低 | **P0** |
| W2 | 长卷 Skill 可能未被 UI 识别（软链/元数据未知），SKILL.md 硬编码 `/opt/wb/bootstrap/...` | 真机按 ③3.5 清单验证；补全 frontmatter（`display_name*`、`description_*`、`examples_*`、`version`、`author`）；脚本路径改为 `$HOME/.workbuddy/skills/longscroll/...` 或新增 `/usr/local/bin/longscroll` wrapper；SKILL.md 的“开始三步”改为按需执行；补 `references/commands.md` | 代码 `scanSkillsDirectory`（跟随软链）；官方技能规范 | 保证长卷真能用、触发稳定、少占上下文 | 低；真机验证 | **P0** |
| W3 | 窗口存档靠模型手写摘要；未利用本地原始会话 | `longscroll window import`：只读扫描 `~/.workbuddy/projects/*/*.jsonl`（可选 `workbuddy.db` 元数据），脱敏后写入 `windows/raw/` 并纳入搜索；SKILL.md 补“换窗时优先 import 当前会话” | 代码 `sessionFileLocations`、`projects/<slug>/<sessionId>.jsonl`；CLI 实测 JSONL | 原始窗口回查，接近 DSH 长卷的逐字回查 | 中；JSONL schema/权限待真机；必须只读+脱敏 | **P1** |
| W4 | 无定时维护/自动化模板 | 文档新增 2~3 条 WorkBuddy 自动化模板（每晚归档新会话 JSONL/维护长卷索引、每周汇总笔记）；提示用户开启“允许锁屏运行”，说明容器 24h 在线是前提 | 官方自动化文档（需客户端运行）；`xingtu-scheduled` 模板 | 自动留痕/维护，弥补没有 hook | 低（仅文档/脚本）；任务需要用户自行 UI 创建 | **P1** |
| W5 | 无 MCP 连接器形态（长卷只有 Skill+CLI） | 新增 `longscroll-mcp.mjs`（零依赖 stdio JSON-RPC，工具见 ③3.2）；entrypoint 合并写入 `~/.workbuddy/mcp.json`（已有则不覆盖）；同时提供连接器包源文件（connector-meta.json/mcp.json/icon/skills）以备审核/分发；先做方案 A 自定义 MCP，包分发后置 | 官方连接器规范（stdio 支持、runtime v5.0.0）；`nas-connector` 示例；`UserMcpFile` 路径 | 结构化工具、降低 prompt 依赖、可被连接器市场分发 | 中；手写 mcp.json 是否即时生效、runtime/包路径待真机；不替代 Skill | **P1**（先验证再默认装） |
| W6 | 没有官方外部触发/远程控制说明 | 文档增加“外部触发”附录：官方 Open API（本地助理在线/发消息/查消息，scope 说明）+ 助理 IM 通道；提醒社区 `wb-scheduler` 端点未证实、不要填主号 token | 官方 Open API 文档；Remote-Control 文档 | 用户可在外部 cron/IM 触发本容器里的 WorkBuddy | 低（文档）；Open API 需用户自建第三方应用/OAuth | **P1** |
| W7 | 没有版本更新提示（X15） | entrypoint 启动时后台查 `https://copilot.tencent.com/v2/update?platform=workbuddy-linux-${arch}-deb`（`curl --max-time 3`，失败静默），比较已装版本，新版本仅日志提示“重建镜像/更新”；不自动下载/替换 | 更新接口实测；Dockerfile 既有取版本逻辑 | 用户知道官方新版 | 低；仅日志；不影响启动 | **P1** |
| W8 | 内置 CLI 未利用；桌面登录态共享未知 | 真机按 ③3.5-7 验证 `codebuddy -p`（同 HOME/WORKBUDDY_CONFIG_DIR）；若可用，文档给“无界面跑长卷/摘要”的示例命令；不可用则不写入默认能力；不把 token 写进脚本 | CLI `--help`、实测报 `Authentication required`；`sidecar-manager.js` | 可能得到无 VNC 的自动化/批处理入口 | 中；登录态/账号合规风险；失败则放弃 | **P2** |
| W9 | 长卷数据是隐藏目录 `.longscroll`，UI 工作区里不显眼 | 保持数据真源不变，在 `/opt/wb/workspace` 下生成可见入口（`长卷/README.md` 或软链）；`longscroll export/backup` 命令；`longscroll doctor` 自检数据目录/权限 | 现状脚本；工作空间挂载设计 | 可发现性/可备份性 | 低；注意软链在容器内路径有效 | **P2** |
| W10 | 文档口径需修正：`长卷复刻说明.md` “扩展面只有三样” | 更新文档：补“自动化 / 助理 / Open API / 内置 CLI / 项目级 Skill / 自定义 MCP”扩展面与本报告链接；同时明确“自动换窗/压缩hook 仍不可用”，避免过度承诺 | 本报告 ②③；官方文档 | 文档准确、用户预期正确 | 低 | **P2**（可随 W1/W2 一起做） |
| W11 | SKILL.md 过长风险 | 把命令/数据格式/排障移入 `references/`；SKILL.md 精简到触发词+流程+约束；脚本加 `--stdin`/`@file` 支持 | 官方结构；现状 4.7KB | 上下文更省 | 低 | **P2** |
| W12 | 社区高风险能力（签到/网关/CDP）未涉及 | **保持不内置**；仅在 `生态与扩展.md` 保留风险标注；如做 CDP/账号池，只作为独立实验文档，不进镜像/entrypoint | 社区仓库 README；风控/条款风险 | 避免封号与供应链风险 | — | 保持（P2 明确不做） |

> 建议落地顺序：**W1 + W2（先做，P0）** → W3 + W4（P1，长卷价值最大）→ W5 先原型真机验证 → W6/W7（低风险文档/日志）→ W8/W9/W10/W11 按余量。

---

## ⑥ 未查证 / 待真机验证项

1. **长卷 Skill 真机识别与触发**：软链是否被 UI 列出、`/longscroll` 是否能选中、模型是否愿意按 SKILL.md 调 CLI（本轮仅静态确认扫描器支持软链；容器未动）。
2. **`~/.workbuddy/mcp.json` 手写后的真实行为**：UI 是否出现该 server、是否被合并进桌面会话（`--mcp-config`）、是否与「自定义连接器」表单同一存储、是否要求额外字段（`trust` 等有独立 `McpTrustStore` 文件）。`customMcpEnabled` 默认 true 已核。
3. **连接器包新旧格式差异**：当前客户端（5.11.8）连接器市场代码出现面向 Agent Plugins 的 `.workbuddy-plugin`/`plugin.json` + `$schema` mcp.json 校验，与 Open Platform 文档的 `connector-meta.json` + `mcp.json` 可能并存/迁移；提交审核前需以最新官方规范为准；本轮未查实客户端对老格式包的本机加载细节。
4. **`defaultWorkspacePath` 预置**：文件路径/键名已核，但是否在 UI 首次启动时被覆盖、是否需同时写别处（DB/localStorage）未实测。
5. **桌面登录态 vs CLI 登录态**：CLI `-p` 独立报需登录；桌面端用 `WORKBUDDY_CONFIG_DIR=~/.workbuddy` 启动 CLI 时是否共享桌面登录态（或需 `/login`）未验证；CLI 独立默认目录 `~/.codebuddy` 与桌面 `~/.workbuddy` 不同已实测。
6. **原始会话 JSONL 的完整字段与桌面端写入**：已确认路径与 CLI 写入；桌面会话是否也全部写 `~/.workbuddy/projects/*/*.jsonl`（可能有 `workbuddy.db` 内的会话+sidecar JSONL）以及是否需要会话权限/加密，未真机确认；`window import` 前需脱敏与只读测试。
7. **官方自动化的调度实现与数据写入安全**：已确认 `automations` 表结构，但调度线程/触发时机/云自动化（read-only 合并仓）与本地 `~/.workbuddy/automations/` 文件用途未细读；**不要直接改 SQLite**；需通过 UI 建任务。
8. **社区 `wb-scheduler` 的 `api.workbuddy.tencent.com/v2/automation/trigger`、`localhost:8099`**：官方文档/客户端代码中未找到，视为未证实；不写进默认方案。
9. **内置 CLI hooks 在桌面会话中是否生效**：CLI 引擎有 `PreToolUse/PostToolUse/UserPromptSubmit/SessionStart/SessionEnd/Stop/PreCompact` 等 hook 代码与 `disableAllHooks/allowManagedHooksOnly`；桌面端 `--setting-sources user` 加载用户 settings，但策略是否禁用、Stop hook 是否带 transcript 路径未知。仅列为 P2 实验，不依赖。
10. **深链完整路由**：`workbuddy://`/`buddy-app://` 已确认；除 auth handoff、chat history zip、OAuth 回调外的具体 path/query 参数（如打开任务/专家/技能页、触发导入）未枚举。
11. **代理与预置配置**：`settings.json` 的具体键名（如 proxy、autoUpdate、theme/language）未逐一核；官方设置页有“网络代理（直连/跟随系统/手动）”与“手动配置”；代码有 proxy env 解析，但容器内应优先用 HTTP(S)_PROXY 环境变量还是 UI 设置，未对照。
12. **Linux 容器桌面集成**：托盘/通知/声音/无障碍/剪贴板在 KasmVNC+fluxbox 下是否可用、是否有 DBus 依赖，未验证；`workbuddy.desktop` 仅注册了 scheme 回调，未作为自启动项；容器“开机自启”由 Docker restart 策略承担。
13. **官方 rpm 在容器内**：仅确认官方提供 rpm 通道（x64/arm64 返回）；本项目 Debian 基镜像用 deb，未评估 rpm。
14. **官方下载页原文**：官网首页为 JS 渲染；「统信 UOS / 银河麒麟：请到系统应用商店下载」来自社区 `ziyue67/workbuddy-linux` README 的转述与官方更新接口交叉；未从官网 HTML 直接摘到该句。
15. **第三方 Skill / 社区仓库代码**：本轮只读 README/目录/少量配置，未审计其脚本；全部按非官方、有风险处理。

---

## 附录：主要证据链接与代码位置

- 官方 Open Platform 规范：
  - 技能：https://open.workbuddy.cn/docs/skill
  - 连接器：https://open.workbuddy.cn/docs/connector
  - 专家：https://open.workbuddy.cn/docs/expert
  - Open API：https://open.workbuddy.cn/docs/openapi
- 官方产品文档（workbuddy.ai）：
  - 技能：https://www.workbuddy.ai/docs/zh/workbuddy/From-Beginner-to-Expert-Guide/Function-Description/Skills
  - 连接器：…/Function-Description/Connector
  - 自动化：…/Function-Description/Automation
  - 系统设置：…/Function-Description/System-Settings
  - 创建任务：https://www.workbuddy.ai/docs/zh/workbuddy/Create-Task
  - 助理远程控制：…/Function-Description/Assistant-Remote-Control
  - 模型配置：…/Function-Description/Model-Configuration
  - 数据管理：…/Function-Description/Data-Management
  - 更新日志：https://www.workbuddy.ai/docs/zh/workbuddy/Changelog
- 官方更新接口（实测）：`https://copilot.tencent.com/v2/update?platform=workbuddy-linux-x64-deb`（同 `arm64-deb`、`x64-rpm`、`arm64-rpm`）；当前版本 `5.11.8.45417984`；下载域名 `download.codebuddy.cn`。
- 官方 deb 静态审读（5.11.8.45417984，sha256 校验通过）关键文件：
  - `resources/app.asar.unpacked/cli/bin/codebuddy`（CLI 入口/分流）、`resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs`
  - `main/runtime-paths.js`、`main/workbuddy-paths2.js`、`main/server.js`、`main/app-config-keys.js`、`main/storage.js`、`main/sidecar-manager.js`、`main/connector-harness-marketplace.js`、`main/module.app-server.js`、`main/node.js`、`main/shell-env-async.js`
- 社区资料：
  - `@zenithspace/nas-connector` README & 包内 `mcp.json` / `cli.json` / `connector-meta.json`（npm registry 2.0.3）
  - `sandbaseai/workbuddy-skill`（`docs/quickstart.zh-CN.md`、`docs/adapting-skills.zh-CN.md`）
  - `infometa/workbuddyskills`（`connectors/`、`skills/`、`experts/`、`plugins/`）
  - `xingtu1996/xingtu-scheduled`、`21967201/wb-scheduler`、`HRuiCcc/RuiC-freebuddy`、`HanoCode/BuddyBot`、`88lin/workbuddy-auto-signin`、`L0NE-6/WorkBuddy-Daily`、`baiyea/workbuddy2api-ui`、`ithtelab/workbuddy-manager`、`yb-zhai/nebula-workbuddy`、`zuodila/workbuddy-remote`、`ziyue67/workbuddy-linux`（各 README）
