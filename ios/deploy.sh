#!/usr/bin/env bash
# Build once, install on all tanbal iPhones (over Wi-Fi if paired & reachable).
set -euo pipefail
cd "$(dirname "$0")"

DEVICES=(
  "61B61FF2-D4D2-59B0-B6C7-C58649384627"  # Sean's iPhone 16 Plus ("iPhone (9)")
  "D850FFD5-9A9E-5622-B6C5-C2D2C4E50710"  # Nastaran's iPhone 14 (often offline)
)

bash gen-secrets.sh >/dev/null
xcodegen generate >/dev/null

# CLEAN build: the app is signed with a free Apple account, so its provisioning
# profile expires every 7 days. A plain incremental `build` reuses the stale
# embedded profile — the app then "won't open" and install fails with
# 0xe8008011 (profile expired). `clean` forces a fresh profile to be minted.
# (The "Failed to load credentials for seanroodi@gmail.com" line is a harmless
# secondary-account warning; signing uses khatiri.sean@gmail.com / team 8ZRMYP7G33.)
xcodebuild -project Tanbal.xcodeproj -scheme Tanbal \
  -destination "id=${DEVICES[0]}" -allowProvisioningUpdates clean build \
  | grep -E 'error:|BUILD' | tail -3 || true

# Resolve the built .app path — the DerivedData hash is NOT stable (a clean
# build can change it), so never hardcode it.
read -r BUILD_DIR WRAPPER < <(
  xcodebuild -project Tanbal.xcodeproj -scheme Tanbal \
    -destination "id=${DEVICES[0]}" -showBuildSettings 2>/dev/null \
    | awk -F' = ' '/ TARGET_BUILD_DIR = /{d=$2} / WRAPPER_NAME = /{w=$2} END{print d, w}'
)
APP="$BUILD_DIR/$WRAPPER"
[ -d "$APP" ] || { echo "ERROR: built app not found at $APP"; exit 1; }
echo "app: $APP"

for id in "${DEVICES[@]}"; do
  echo "installing on $id ..."
  xcrun devicectl device install app --device "$id" "$APP" 2>&1 \
    | grep -E 'App installed|ERROR' | head -1 || echo "  FAILED on $id"
done
