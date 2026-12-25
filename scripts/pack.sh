#!/usr/bin/env bash
# 打包部署物：tar.gz + zip（极空间图形界面解压用）
# 内容：Dockerfile（按 bootstrap/ 布局）+ docker-compose.yml + bootstrap/ + docs/ + deploy/部署说明.md
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${ROOT}/deploy/workbuddy-client-deploy.tar.gz"
ZIP="${ROOT}/deploy/workbuddy-client-deploy.zip"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
D="$STAGE/workbuddy-client-deploy"

mkdir -p "$D/bootstrap" "$D/docs" "$D/deploy" "$D/scripts"
# 容器内脚本（Dockerfile 里对应 COPY docker/…，包内改 COPY bootstrap/…）
cp "$ROOT"/docker/{entrypoint.sh,upgrade-client-inner.sh,kasmvnc.yaml,xstartup-kasm.sh,upload-server.mjs,notify.mjs,selfcheck.sh,fcitx5-profile,healthcheck.sh,parse-update.mjs,check-deps.mjs,wb-chromium,workbuddy.desktop} "$D/bootstrap/"
cp -r "$ROOT"/docker/longscroll "$D/bootstrap/longscroll"
cp -r "$ROOT"/docker/auto-signin "$D/bootstrap/auto-signin"
chmod +x "$D/bootstrap/auto-signin/run.sh" "$D/bootstrap/auto-signin/scheduler.mjs"
cp -r "$ROOT"/docker/kasmvnc-cache "$D/bootstrap/kasmvnc-cache"
chmod +x "$D/bootstrap/wb-chromium" "$D/bootstrap/selfcheck.sh" "$D/bootstrap/healthcheck.sh" "$D/bootstrap/upgrade-client-inner.sh"
# compose 与安装/文档
cp "$ROOT"/docker/docker-compose.yml "$D/"
cp "$ROOT"/docker/docker-compose.autoheal.yml "$D/"          # 可选加固（叠加使用）
cp "$ROOT"/docker/docker-compose.tls.yml "$D/"              # 可选 Caddy HTTPS 反代（叠加使用）
cp "$ROOT"/docker/Caddyfile "$D/"                           # 上面 TLS 叠加的 Caddy 配置
cp "$ROOT"/deploy/install.sh "$D/"
cp "$ROOT"/scripts/{backup.sh,restore.sh,doctor.sh,selfcheck.sh,cli.sh,auto-signin.sh,build-image.sh,restart-daily.sh,upgrade-client.sh} "$D/scripts/"
cp "$ROOT"/deploy/部署说明.md "$D/DEPLOY.md"
cp "$ROOT"/deploy/部署说明.md "$D/deploy/部署说明.md"
cp "$ROOT"/README.md "$D/"
# 文档：根目录保留兼容名 + docs/ 镜像仓库布局（README/ECO 里的 docs/ 相对链接在包内可用）
cp "$ROOT"/docs/生态与扩展.md "$D/ECOLOGY.md"
cp "$ROOT"/docs/生态与扩展.md "$D/docs/生态与扩展.md"
cp "$ROOT"/docs/长卷复刻说明.md "$D/长卷复刻说明.md"
cp "$ROOT"/docs/长卷复刻说明.md "$D/docs/长卷复刻说明.md"
cp "$ROOT"/docs/反向代理与安全.md "$D/docs/反向代理与安全.md"
# 包里根目录的 Dockerfile 面向 bootstrap/ 布局，由根 Dockerfile 派生，避免两份漂移
sed 's#^COPY docker/#COPY bootstrap/#' "$ROOT/Dockerfile" > "$D/Dockerfile"

tar -czf "$OUT" -C "$STAGE" workbuddy-client-deploy
echo "已生成：$OUT"; du -h "$OUT"

python3 - "$ROOT" "$ZIP" <<'ZBUNDLE'
import sys, zipfile, pathlib
root, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
TAIL = ['README.md', 'ECOLOGY.md', 'DEPLOY.md']
pairs = [
    ('docker/entrypoint.sh',      'bootstrap/entrypoint.sh'),
    ('docker/upgrade-client-inner.sh', 'bootstrap/upgrade-client-inner.sh'),
    ('docker/kasmvnc.yaml',       'bootstrap/kasmvnc.yaml'),
    ('docker/xstartup-kasm.sh',   'bootstrap/xstartup-kasm.sh'),
    ('docker/upload-server.mjs',  'bootstrap/upload-server.mjs'),
    ('docker/notify.mjs',         'bootstrap/notify.mjs'),
    ('docker/selfcheck.sh',       'bootstrap/selfcheck.sh'),
    ('docker/fcitx5-profile',     'bootstrap/fcitx5-profile'),
    ('docker/healthcheck.sh',     'bootstrap/healthcheck.sh'),
    ('docker/parse-update.mjs',   'bootstrap/parse-update.mjs'),
    ('docker/check-deps.mjs',     'bootstrap/check-deps.mjs'),
    ('docker/wb-chromium',        'bootstrap/wb-chromium'),
    ('docker/workbuddy.desktop',  'bootstrap/workbuddy.desktop'),
    ('docker/kasmvnc-cache/README.md', 'bootstrap/kasmvnc-cache/README.md'),
    ('docker/kasmvnc-cache/.gitkeep',  'bootstrap/kasmvnc-cache/.gitkeep'),
    ('docker/docker-compose.yml', 'docker-compose.yml'),
    ('docker/docker-compose.autoheal.yml','docker-compose.autoheal.yml'),
    ('docker/docker-compose.tls.yml','docker-compose.tls.yml'),
    ('docker/Caddyfile',          'Caddyfile'),
    ('deploy/install.sh',         'install.sh'),
    ('scripts/backup.sh',         'scripts/backup.sh'),
    ('scripts/restore.sh',        'scripts/restore.sh'),
    ('scripts/doctor.sh',         'scripts/doctor.sh'),
    ('scripts/selfcheck.sh',      'scripts/selfcheck.sh'),
    ('scripts/cli.sh',            'scripts/cli.sh'),
    ('scripts/auto-signin.sh',    'scripts/auto-signin.sh'),
    ('scripts/build-image.sh',    'scripts/build-image.sh'),
    ('scripts/restart-daily.sh',  'scripts/restart-daily.sh'),
    ('scripts/upgrade-client.sh', 'scripts/upgrade-client.sh'),
    ('deploy/部署说明.md',          'DEPLOY.md'),
    ('deploy/部署说明.md',          'deploy/部署说明.md'),
    ('README.md',                 'README.md'),
    ('docs/生态与扩展.md',          'ECOLOGY.md'),
    ('docs/生态与扩展.md',          'docs/生态与扩展.md'),
    ('docs/长卷复刻说明.md',        '长卷复刻说明.md'),
    ('docs/长卷复刻说明.md',        'docs/长卷复刻说明.md'),
    ('docs/反向代理与安全.md',      'docs/反向代理与安全.md'),
]
def add(z, src, dst):
    p = root / src
    zi = zipfile.ZipInfo.from_file(p, 'workbuddy-client-deploy/' + dst)
    zi.compress_type = zipfile.ZIP_DEFLATED
    with open(p, 'rb') as f:
        z.writestr(zi, f.read())
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for src, dst in pairs:
        add(z, src, dst)
    ls = root / 'docker/longscroll'
    for p in sorted(ls.rglob('*')):
        if p.is_file():
            add(z, p.relative_to(root).as_posix(), 'bootstrap/longscroll/' + p.relative_to(ls).as_posix())
    ad = root / 'docker/auto-signin'
    for p in sorted(ad.rglob('*')):
        if p.is_file():
            add(z, p.relative_to(root).as_posix(), 'bootstrap/auto-signin/' + p.relative_to(ad).as_posix())
    # Dockerfile：把 COPY docker/ 换成 COPY bootstrap/
    text = (root / 'Dockerfile').read_text(encoding='utf-8').replace('COPY docker/', 'COPY bootstrap/')
    zi = zipfile.ZipInfo('workbuddy-client-deploy/Dockerfile')
    zi.external_attr = 0o644 << 16
    z.writestr(zi, text.encode('utf-8'))
print('已生成：' + str(out))
ZBUNDLE
du -h "$ZIP"
