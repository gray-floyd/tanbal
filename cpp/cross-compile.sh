#!/usr/bin/env bash
# Cross-compile tanbal-cpp for the Pi (arm64 Linux) via Docker on Apple Silicon.
# Build ONLY — deployment (transfer + service restart) is handled by `tanbaldev`.
# (cpp/build-cross.sh is the older all-in-one; superseded by tanbaldev deploy.)
set -euo pipefail
cd "$(dirname "$0")"

IMAGE=tanbal-builder
echo "[1/2] builder image (cached after first run)..."
docker build --platform linux/arm64 -f Dockerfile.build -t "$IMAGE" .
echo "[2/2] compiling tanbal-cpp (arm64 linux)..."
docker run --rm --platform linux/arm64 -v "$PWD":/src -w /src "$IMAGE" \
  bash -lc "cmake -S . -B build-docker -DCMAKE_BUILD_TYPE=Release && cmake --build build-docker -j\$(nproc)"
echo "built: $(pwd)/build-docker/tanbal-cpp"
