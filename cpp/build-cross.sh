#!/usr/bin/env bash
# Cross-build the Pi (arm64 Linux) binary on an Apple Silicon Mac via Docker,
# then copy it to the Pi. Native arm64 (no emulation) → fast; ABI matches
# Raspberry Pi OS Bookworm. Requires Docker Desktop running.
set -euo pipefail
cd "$(dirname "$0")"

PI="${PI:-tanbal@10.0.0.227}"
IMAGE=tanbal-builder

echo "[1/3] building builder image (cached after first run)..."
docker build --platform linux/arm64 -f Dockerfile.build -t "$IMAGE" .

echo "[2/3] compiling tanbal-cpp (arm64 linux)..."
docker run --rm --platform linux/arm64 -v "$PWD":/src -w /src "$IMAGE" \
  bash -lc "cmake -S . -B build-docker -DCMAKE_BUILD_TYPE=Release && cmake --build build-docker -j\$(nproc)"

echo "[3/3] copying binary to $PI:~/tanbal/cpp/tanbal-cpp ..."
ssh "$PI" 'echo tanbal | sudo -S systemctl stop tanbal-cpp 2>/dev/null; pkill -x tanbal-cpp; true'
scp -o StrictHostKeyChecking=no build-docker/tanbal-cpp "$PI":~/tanbal/cpp/tanbal-cpp
ssh "$PI" 'echo tanbal | sudo -S systemctl start tanbal-cpp 2>/dev/null || true'
echo "done. tanbal-cpp service restarted on the Pi (systemctl status tanbal-cpp)"
