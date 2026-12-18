---
name: longscroll
description: "长卷 LongScroll · WorkBuddy 版：上下文管理。四段式工作笔记（Goal & constraints / Attempts & dead ends / State & files / Next step & open questions）、换窗交接锚点、窗口归档与 BM25 回查、固定规则与脱敏。当用户说「/longscroll」「换窗」「交接」「记笔记」「回查旧窗口」，或对话很长、工具输出很多、要开新任务沿用旧上下文时使用。"
---

# 长卷 LongScroll · WorkBuddy 版

把 DSH 插件「长卷」的方法搬到了 WorkBuddy：**不调摘要模型**，靠四段式账本 + 固定规则 + 窗口存档，让长对话可以「换窗不断片」。

## 能力边界（先看）

| 能做 | 不能做（WorkBuddy 客户端限制） |
|---|---|
| 工作笔记、固定规则、窗口存档、BM25 回查 | 自动感知 token 预算 / 自动触发换窗 |
| 生成 Handoff 2.0 四段交接锚点（含就绪度评分） | 改写发往模型的上下文、裁剪旧工具结果 |
| 脱敏（手机号 / 邮箱 / 证件号 / 常见密钥串） | HUD、`/longscroll` 一键换窗、截断后自动续写 |

所以：**换窗需要用户手动新建任务/会话**，本 skill 负责把「交接」准备到可以直接粘贴。

## 工具位置与数据目录

- 脚本：`/opt/wb/bootstrap/longscroll/scripts/longscroll.mjs`（Node 18+，零依赖）
- 数据目录：`/opt/wb/workspace/.longscroll/`（在 NAS 大容量工作空间里，容器重建不丢）
  - `notes.md` 工作笔记 · `rules.json` 固定规则 · `windows/NNNN.md` 窗口存档 · `handoffs/NNNN.md` 交接锚点 · `state.json` 计数
- 若在别处使用（如本机），可用 `LONGSCROLL_DIR=/路径 node ...` 指定

调用示例：

```bash
node /opt/wb/bootstrap/longscroll/scripts/longscroll.mjs status
node /opt/wb/bootstrap/longscroll/scripts/longscroll.mjs notes read
```

## 何时用

- 用户说：`/longscroll`、`换窗`、`交接一下`、`开新会话继续`、`记一下笔记`、`回查之前那个窗口`
- 对话变长：工具输出很多、任务跨多步、你觉得需要压缩一下再继续时 —— **主动**提醒用户"该换窗了"，并先准备好交接锚点

## 工作流程

### 1. 一开始（新会话 / 接手旧任务）

1. 运行 `notes read`：有笔记就按它继续。
2. 运行 `handoff read`（读最近一份）：有交接锚点就按 `Handoff readiness` 说明的可信度继续；`WEAK` 时要先向用户确认。
3. 运行 `rules list`：固定规则要遵守。

### 2. 过程中：维护四段式工作笔记

每当出现关键进展、用户给出约束、遇到失败或改了什么文件，就更新笔记（整篇替换，保持四段）：

```bash
node .../longscroll.mjs notes write --text "## Goal & constraints
...
## Attempts & dead ends
...
## State & files
...
## Next step & open questions
..."
```

笔记内容要求：具体、可验证、带文件路径/命令/错误码；**不要写密码、token**（脚本也会自动脱敏）。

### 3. 换窗（用户说 /longscroll 或对话很长时）

按顺序做三件事：

1. 更新笔记：`notes write --text "..."`
2. 把本窗口要点存档（窗口卡，写到 `windows/NNNN.md`）：
   ```bash
   node .../longscroll.mjs window save --text "# Window N
   最新用户请求 / 文件 / 命令 / 错误 / 下一步 …"
   ```
3. 生成交接锚点并**把输出原样贴给用户**，请用户「新建任务/窗口 → 粘贴这段锚点作为第一条消息」：
   ```bash
   node .../longscroll.mjs handoff write --from /tmp/handoff-ledger.md
   ```
   其中 `/tmp/handoff-ledger.md` 按四段写：
   ```markdown
   ## Goal & constraints
   ## Attempts & dead ends
   ## State & files
   ## Next step & open questions
   ```

### 4. 回查旧窗口

```bash
node .../longscroll.mjs window search 23881 端口 --limit 5      # BM25 排序
node .../longscroll.mjs window search error --errors            # 只看含错误/失败的窗口
node .../longscroll.mjs window read 2 --grep 端口               # 按窗口号精确看行
```

### 5. 固定规则（最多 8 条，每条 ≤240 字）

```bash
node .../longscroll.mjs rules add "不要改 Dockerfile 里的端口"
node .../longscroll.mjs rules list
```

## 注意

- 笔记是**用户可见文件**（在 `/opt/wb/workspace/.longscroll/`），别写机密；脚本会自动脱敏手机号/邮箱/证件号/`sk-…`/`ghp_…` 形态的密钥串。
- 如果容器里没有 `node`，可直接读写 `/opt/wb/workspace/.longscroll/` 下的文件代替。
- 不要假装调用了「自动换窗 / 预算读数 / 工具结果减重」——这些 WorkBuddy 未开放，需要 dsh-longscroll 在 DSH 里用。
