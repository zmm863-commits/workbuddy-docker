#!/usr/bin/env bash
# 在任意有 docker 的机器上预构建镜像，产出可导入 NAS 的 tar（兜底：NAS 不能构建/网络差时用）
#
#   bash scripts/build-image.sh                  # 默认按当前项目 compose 的 tag、当前架构
#   TAG=workbuddy-client:1.1.2 ARCH=arm64 bash scripts/build-image.sh
#   WB_CACHE_BUST=$(date +%s) bash scripts/build-image.sh   # 强制重取最新客户端
#
# 跨架构构建（ARCH 与当前机器不同）需要 docker buildx 且已装 qemu：docker run --privileged --rm tonistiigi/binfmt --install all
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
TAG="${TAG:-$(sed -n 's/^[[:space:]]*image:[[:space:]]*//p' docker/docker-compose.yml | head -1)}"
TAG="${TAG:-workbuddy-client:1.1.2}"
ARCH="${ARCH:-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')}"
OUT="${OUT:-${TAG//:/_}-${ARCH}.tar}"
BUST="${WB_CACHE_BUST:-}"
ARGS=(--build-arg "DEB_PLATFORM=" --build-arg "WB_CACHE_BUST=${BUST}")
[ -n "${DEB_URL:-}" ] && [ -n "${DEB_SHA256:-}" ] && ARGS+=(--build-arg "DEB_URL=${DEB_URL}" --build-arg "DEB_SHA256=${DEB_SHA256}")
[ -n "${BASE_IMAGE:-}" ] && ARGS+=(--build-arg "BASE_IMAGE=${BASE_IMAGE}")
[ -n "${APT_MIRROR:-}" ] && ARGS+=(--build-arg "APT_MIRROR=${APT_MIRROR}")
[ -n "${KASM_URL:-}" ] && ARGS+=(--build-arg "KASM_URL=${KASM_URL}")
echo "构建 ${TAG}（linux/${ARCH}）→ ${OUT}"
if command -v docker >/dev/null 2>&1 && docker buildx version >/dev/null 2>&1; then
  docker buildx build --platform "linux/${ARCH}" "${ARGS[@]}" -t "$TAG" --load .
else
  [ "$ARCH" = "$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')" ] || { echo "跨架构构建需要 buildx；请安装 docker buildx 后重试" >&2; exit 1; }
  docker build "${ARGS[@]}" -t "$TAG" .
fi
docker save "$TAG" -o "$OUT"
ls -lh "$OUT"
cat <<EOF

到 NAS：镜像 → 导入 → 选 $OUT → 修改 compose 的 image 为 $TAG → 启动
（compose 里 build 段可保留；镜像已在本地时 docker compose up -d 会直接复用）
EOF
