#!/usr/bin/env bash
# Build the ARM64 Archyne image on an ARM host and push it to Alibaba Cloud ACR.
#
# Usage (from the repository root):
#   docker login --username=<Aliyun account> registry.cn-hangzhou.aliyuncs.com
#   ./scripts/build-arm64.sh
#
# Optional overrides:
#   ACR_IMAGE=registry.cn-hangzhou.aliyuncs.com/vincas/archyne
#   TARGET_PLATFORM=linux/arm64
#   NODE_IMAGE=node:22-alpine
#   NGINX_IMAGE=nginx:stable-alpine
set -euo pipefail

IMAGE="${ACR_IMAGE:-registry.cn-hangzhou.aliyuncs.com/vincas/archyne}"
PLATFORM="${TARGET_PLATFORM:-linux/arm64}"
NODE_IMAGE="${NODE_IMAGE:-node:22-alpine}"
NGINX_IMAGE="${NGINX_IMAGE:-nginx:stable-alpine}"

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v docker >/dev/null 2>&1; then
  echo "error: docker is not installed or not in PATH" >&2
  exit 1
fi

if ! docker buildx version >/dev/null 2>&1; then
  echo "error: docker buildx is required (install docker-buildx-plugin or use a newer Docker)" >&2
  exit 1
fi

if ! command -v git >/dev/null 2>&1 || ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "error: run this script from a git checkout so the commit-short tag can be generated" >&2
  exit 1
fi

COMMIT="$(git rev-parse --short=7 HEAD)"
REVISION="$(git rev-parse HEAD)"

if [ -n "$(git status --porcelain)" ]; then
  echo "warning: working tree has uncommitted changes; the image will be tagged $COMMIT but may not match that commit" >&2
fi

case "$(uname -m)" in
  aarch64|arm64) ;;
  *)
    echo "warning: host architecture is $(uname -m); building $PLATFORM may require QEMU emulation and be slow" >&2
    ;;
esac

echo "Building $IMAGE:latest and $IMAGE:$COMMIT for $PLATFORM ..."
docker buildx build \
  --platform "$PLATFORM" \
  --build-arg "NODE_IMAGE=$NODE_IMAGE" \
  --build-arg "NGINX_IMAGE=$NGINX_IMAGE" \
  --label "org.opencontainers.image.source=https://github.com/Alusss/archyne" \
  --label "org.opencontainers.image.revision=$REVISION" \
  --tag "$IMAGE:latest" \
  --tag "$IMAGE:$COMMIT" \
  --load \
  .

echo "Pushing $IMAGE:$COMMIT ..."
docker push "$IMAGE:$COMMIT"

echo "Pushing $IMAGE:latest ..."
docker push "$IMAGE:latest"

echo "Done:"
echo "  $IMAGE:latest"
echo "  $IMAGE:$COMMIT"
