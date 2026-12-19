# 长卷 LongScroll · 命令与数据参考

数据目录：`/opt/wb/workspace/.longscroll/`（可用环境变量 `LONGSCROLL_DIR` 覆盖；CLI 默认顺序：`$LONGSCROLL_DIR` → `/opt/wb/workspace/.longscroll` → `./.longscroll`）

```
.longscroll/
├── notes.md            工作笔记（四段账本）
├── rules.json          固定规则（最多 8 条，每条 ≤240 字）
├── state.json          计数与已导入会话记录
├── windows/NNNN.md     窗口存档（手写窗口卡 + 导入的原始会话）
└── handoffs/NNNN.md    交接锚点
```

## CLI 全表

入口：`longscroll <命令>`（镜像内 `/usr/local/bin/longscroll` → `/opt/wb/bootstrap/longscroll/scripts/longscroll.mjs`；也可 `node <path>/longscroll.mjs`）

| 命令 | 说明 |
|---|---|
| `notes read` | 打印笔记 |
| `notes write`（stdin / `--text` / 位置参数） | 整篇替换笔记（自动脱敏） |
| `notes append`（同上） | 追加一段 |
| `notes search <关键词...>` | 在笔记中按行搜索 |
| `rules add <文本>` / `rules list` / `rules remove <序号>` | 固定规则（1 起） |
| `window save`（stdin / `--text` / `--from 文件`） | 存窗口卡，分配下一个窗口号 |
| `window list` | 列出窗口（编号/首行/长度） |
| `window read [N] [--grep 关键词]` | 读窗口（省略 N = 最新） |
| `window search <关键词...> [--limit N] [--window N] [--errors]` | BM25 回查（空格分词，多词都命中才计分） |
| `window import [--dir 目录] [--limit N]` | 只读导入 `~/.workbuddy/projects/**/*.jsonl`（默认目录 `$LONGSCROLL_PROJECTS_DIR` → `$HOME/.workbuddy/projects`），脱敏后写入 `windows/NNNN.md`；>8MB 只留末尾 8MB；已导入按 (路径, mtime) 去重 |
| `handoff write`（stdin / `--from 文件` / `--text`） | 生成交接锚点并保存；输出含 `Handoff readiness: LEVEL score/7`、`Pinned rules` 与四段账本 |
| `handoff list` / `handoff read [N]` | 查看交接 |
| `redact`（stdin / `--text`） | 只做脱敏，不落盘 |
| `status` | 目录与计数 |
| `help` | 帮助 |

`--text` 支持字面 `\n` 转成换行。脱敏规则：手机号（`[手机号已脱敏]`）、邮箱、18 位身份证号、`sk-` / `ghp_` 形态密钥串。

## MCP 工具（stdio，与 CLI 一一对应）

`~/.workbuddy/mcp.json` 的 `mcpServers.longscroll`（entrypoint 在 `LONGSCROLL_MCP=on` 时合并写入，已有同项或非法 JSON 时不动）：

```json
{
  "mcpServers": {
    "longscroll": {
      "type": "stdio",
      "command": "/usr/bin/node",
      "args": ["/opt/wb/bootstrap/longscroll/scripts/longscroll-mcp.mjs"],
      "env": { "LONGSCROLL_DIR": "/opt/wb/workspace/.longscroll" },
      "timeout": 30000
    }
  }
}
```

工具：`longscroll_status`、`longscroll_notes_read|write|append|search`、`longscroll_rules_list|add|remove`、`longscroll_window_save|list|read|search|import`、`longscroll_handoff_write|list|read`、`longscroll_redact`。

- 若工具在会话里不可见：重启/刷新客户端，或到「连接器 → 自定义连接器」确认 `longscroll` 在列；`mcp.json` 是客户端用户级自定义 MCP 的落盘文件。
- 也可只保留 Skill、命令行方式（`LONGSCROLL_MCP: off`），两者不冲突。

## 自动化模板（WorkBuddy「自动化」，需客户端在线）

容器 24h 在线正好做宿主机；在 WorkBuddy 里新建「自动化」（周期任务）时可直接用下面的意图（cwd 选 `/opt/wb/workspace`；完成判据看产物落盘，不看模型自述）：

1. **每日归档**（每天 23:30）：读 `/opt/wb/workspace/.longscroll/references/commands.md`，运行 `longscroll window import --limit 20`，把输出写进 `/opt/wb/workspace/.longscroll/logs/import.log`。
2. **每周汇总**（周日 10:00）：读 `notes.md` 与最近 3 份 `handoffs/`，写 `/opt/wb/workspace/.longscroll/周报-YYYY-MM-DD.md`（只新增，不覆盖旧文件）。
3. **每日备份提醒**：把 `.longscroll` 打包为 `/opt/wb/workspace/.longscroll/backup-YYYY-MM-DD.tar.gz`（只留最近 7 份）。

自动化是客户端内调度（要开机、未休眠、客户端在运行）；权限建议最小化；不要填账号 token 到外部服务。

## 外部触发（官方能力，按需）

- Open API：OAuth2.1 授权后，`POST https://open.workbuddy.cn/openapi/v2/localassistant/message` 可向 PC 端本地助理发消息触发任务（scope `user.localassistant.invokable`），另有查询接口 `GET /openapi/v2/localassistant`；需自行注册第三方应用，不要把主号凭据写进脚本。
- 助理（远程控制）：微信/企微/钉钉/Slack/Telegram/Discord 连到 PC 端 WorkBuddy。
- 社区流传的 `api.workbuddy.tencent.com/v2/automation/trigger` 未在官方文档/客户端代码中确认，不建议使用，更不要填账号 Token。

## 排障

- `longscroll` 命令不存在：确认镜像是 v1.1.0+（`/usr/local/bin/longscroll` 软链），或直接用完整路径 `/opt/wb/bootstrap/longscroll/scripts/longscroll.mjs`。
- Skill 没出现在 UI：检查 `~/.workbuddy/skills/longscroll/SKILL.md` 可读（软链指向镜像内 `/opt/wb/bootstrap/longscroll`）；看客户端日志 `~/.workbuddy/logs/` 里有没有技能扫描报错；试重启客户端。
- `mcp.json` 手改/自动写入后未生效：`docker compose restart workbuddy-client` 或客户端内刷新连接器；检查 JSON 是否合法（`node -e "JSON.parse(require('fs').readFileSync(process.argv[1]))" ~/.workbuddy/mcp.json`）。
- `window import` 没有新文件：会话文件在 `~/.workbuddy/projects/<slug>/<sessionId>.jsonl`；确认容器内 `HOME=/opt/wb/home` 下有该目录；同一文件 mtime 不变不会重复导入。
- 数据被清空：检查 `/opt/wb/workspace` 挂载与权限；数据随工作空间卷备份即可恢复。
