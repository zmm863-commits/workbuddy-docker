# 自动签到组件（第三方，可选）

- 来源仓库：https://github.com/88lin/workbuddy-auto-signin
- 固定提交：`276e45f4c9a8019161da04a0ef235db2f5631bcc`（2026-12-19T15:23:00Z）
- 取用文件：`signin.py`（单文件，未修改）与 `LICENSE`
- `signin.py` 的 sha256：`c7de32b0459facb7f10668a5d2c4300a0c9ad9ccf50073760595ef47d0682187`
- 许可：MIT（见同目录 `LICENSE`；Copyright (c) 2026 88lin）
- 本目录额外文件：`run.sh`（容器内入口包装，设置凭据/运行时/账号目录/日志路径）、`scheduler.mjs`（定时调度、结果记录与通知）；这两个文件由本项目维护，不属于上游。
- 对接说明：上游脚本的 WorkBuddy（国内桌面端）部分作为可选模块内置；`qoder_signin.py` 不在本镜像内（Linux 容器无法自动读取 Qoder 登录态）。
- 更新方式：拿到上游新提交后更新 `signin.py` 与 `LICENSE`，同步此处的提交号/sha256，再重建镜像。上游接口变动可能使脚本失效。
