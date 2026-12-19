---
name: longscroll
display_name: 长卷 LongScroll
display_name_en: LongScroll
description: "长卷 LongScroll · WorkBuddy 版：上下文与长会话管理。四段式工作笔记（Goal & constraints / Attempts & dead ends / State & files / Next step & open questions）、固定规则、交接锚点（含 Handoff readiness 评分）、窗口存档与 BM25 回查、原始会话导入、强制脱敏。用户说「/longscroll」「换窗」「交接一下」「记个笔记」「回查旧窗口」「继续上次」或对话很长/工具输出很多/要开新任务沿用旧上下文时使用。"
description_zh: "WorkBuddy 版长卷：四段式账本笔记、固定规则、交接锚点、窗口 BM25 回查、原始会话导入与脱敏。"
description_en: "LongScroll for WorkBuddy: four-section working notes, pinned rules, handoff anchors, BM25 window archive recall, raw session import and redaction."
version: 1.1.0
author: paopaocat
examples_zh:
  - "读一下长卷笔记，接着上次的交接继续做"
  - "/longscroll 把当前窗口收个尾，生成交接锚点"
  - "在旧窗口里回查 23881 端口那次的报错"
  - "把最近聊天原文导入长卷，检查里面的手机号有没有打码"
examples_en:
  - "Read my LongScroll notes and continue from the last handoff"
  - "/longscroll: wrap up this window and generate a handoff anchor"
  - "Search old windows for the error about port 23881"
---

# 长卷 LongScroll · WorkBuddy 版

把「窗口快满就机械换窗、内容无损可查」的方法搬进 WorkBuddy：**不调用摘要模型**，靠四段式账本 + 固定规则 + 窗口存档 + 原始会话导入，让长对话「换窗不断片」。

## 能力边界（不要假装）

| 能做 | 不能做（客户端限制） |
|---|---|
| 工作笔记、固定规则、窗口存档、BM25 回查、会话原文导入、脱敏 | 自动感知 token 预算、自动触发换窗 |
| 生成 Handoff 2.0 四段交接锚点（含 readiness 评分） | 改写发往模型的上下文、裁剪旧工具结果 |
| 原始会话 JSONL 只读导入（脱敏后可按 BM25 回查） | HUD、`/longscroll` 一键换窗、截断后自动续写 |

换窗 = 你准备好交接锚点，**请用户新建任务/会话并粘贴锚点**。

## 工具

- 首选：已安装的 **MCP 工具** `longscroll_*`（`~/.workbuddy/mcp.json` 里 `mcpServers.longscroll`，17 个工具，和下面命令一一对应）。
- 也可用 CLI（镜像内有 `longscroll` 命令；等价于 `node ~/.workbuddy/skills/longscroll/scripts/longscroll.mjs`）。
- 详细命令、数据布局、MCP 工具表、排障：[`references/commands.md`](references/commands.md)。

数据目录：`/opt/wb/workspace/.longscroll/`（即工作空间下 `.longscroll/`，工作空间里另有 `长卷` 软链指向它；随工作空间卷持久化与备份）。

## 何时用 / 何时不用

- 用：用户说 `/longscroll`、`换窗`、`交接`、`开新会话继续`、`记笔记`、`回查`；长任务跨多轮、工具输出很多、准备把上下文交给新任务；刚接手旧任务。
- 不用：简单一两轮问答、与历史上下文无关的新问题（不要为了用而用）。

## 流程

### 1. 接手（新会话 / 继续旧任务）

按需执行，不必每次都全跑：

1. `notes read`：有笔记就按它继续（笔记比任何交接都新）。
2. `handoff read`（读最近一份）：看 `Handoff readiness`；`READY`/`PARTIAL` 可信，`WEAK` 先向用户确认。
3. `rules list`：固定规则必须遵守。

### 2. 过程中：维护四段式工作笔记

关键进展、用户给出约束、遇到失败、改了文件后更新笔记（整篇替换，保持四段）：

```bash
longscroll notes write   # 文本经 stdin 传入；或用 MCP longscroll_notes_write
```

要求：具体、可验证、带文件路径/命令/错误码；**别写密码、token**（写入时会自动脱敏手机号/邮箱/证件号/`sk-…`/`ghp_…`）。

四段：`## Goal & constraints` / `## Attempts & dead ends` / `## State & files` / `## Next step & open questions`。

### 3. 换窗（用户说 `/longscroll` 或对话很长时）

1. 更新笔记（`notes write`）。
2. 存窗口卡：`window save`（最新请求 / 文件 / 命令 / 错误 / 下一步）。
3. 写交接锚点并把输出**原样贴给用户**，请用户「新建任务/窗口 → 把这段粘贴为第一条消息」：

```bash
longscroll handoff write   # 四段账本走 stdin；输出含 Handoff readiness、固定规则与四段内容
```

### 4. 回查旧窗口

```bash
longscroll window search 23881 端口 --limit 5     # BM25 排序
longscroll window search error --errors           # 只看含错误/失败的窗口
longscroll window read 2 --grep 端口              # 按窗口号看行
longscroll window import --limit 20               # 只读导入 ~/.workbuddy/projects/**/*.jsonl（脱敏）
```

导入会扫描 WorkBuddy 本地原始会话 JSONL，脱敏后写成 `windows/NNNN.md` 一并纳入 BM25 回查；只读复制，不改原文件；同一文件未变化不会重复导入（记录在 `state.json`）。

### 5. 固定规则（最多 8 条，每条 ≤240 字）

```bash
longscroll rules add "不要改 Dockerfile 里的端口"
longscroll rules list
longscroll rules remove 2
```

## 注意

- 所有笔记/窗口/交接都在工作空间可见，别写机密；脱敏只是兜底，不是保密承诺。
- 如果容器里没有 `longscroll` 命令或没有 node，直接读写 `/opt/wb/workspace/.longscroll/` 下的文件代替，不要编造命令输出。
- 不要声称调用了自动换窗 / 预算读数 / 工具结果减重 / HUD——这些 WorkBuddy 未开放。
- 更多细节（命令全表、MCP 工具、自动化模板、排障）见 [`references/commands.md`](references/commands.md)。
