# 离线/受限网络构建缓存（可选）

镜像构建时优先使用本目录里的 KasmVNC 安装包（会自动校验 sha256）；没有则自动下载官方包（GitHub 直连失败时走内置 GitHub 代理，仍失败可用 `build.args.KASM_URL` 指定可达地址）。

离线使用：

1. 在能访问 GitHub 的机器下载对应架构的包（KasmVNC v1.5.2，Debian 12/bookworm）：
   - x64：`kasmvncserver_debian_bookworm_1.5.2_amd64.deb`
     （sha256 `5f4bfda43e89178782eac37ae463b1d95d16ac5e45da8b7989ec75404e764993`）
   - arm64：`kasmvncserver_debian_bookworm_1.5.2_arm64.deb`
     （sha256 `b847429cbcf95736fdd5c3be682eea38cae4d689f012eec9c2d5f221b175d1c2`）
2. 把 `.deb` 放进本目录（仓库构建：`docker/kasmvnc-cache/`；部署包内：`bootstrap/kasmvnc-cache/`）
3. 重新构建：`docker compose build --no-cache`（或改 `WB_CACHE_BUST` 后 build）

换其他版本/自备包时：同时改 `build.args.KASM_VERSION`/`KASM_URL`（包版本要与文件名里的版本一致），并设 `KASM_SHA256` 为新包 sha256。
