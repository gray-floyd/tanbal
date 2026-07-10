#!/usr/bin/env bash
# Build once, install on all tanbal iPhones (over Wi-Fi if paired & reachable).
set -euo pipefail
cd "$(dirname "$0")"

DEVICES=(
  "61B61FF2-D4D2-59B0-B6C7-C58649384627"  # Sean's iPhone 16 Plus
  "D850FFD5-9A9E-5622-B6C5-C2D2C4E50710"  # Nastaran's iPhone 14
)
APP="$HOME/Library/Developer/Xcode/DerivedData/Tanbal-frsfunmebytnqiftfjcuikjddnso/Build/Products/Debug-iphoneos/Tanbal.app"

bash gen-secrets.sh >/dev/null
xcodegen generate >/dev/null
xcodebuild -project Tanbal.xcodeproj -scheme Tanbal \
  -destination "id=${DEVICES[0]}" -allowProvisioningUpdates build \
  | grep -E 'error:|warning: .*deprecat|BUILD' | tail -3

for id in "${DEVICES[@]}"; do
  echo "installing on $id ..."
  xcrun devicectl device install app --device "$id" "$APP" 2>&1 \
    | grep -E 'App installed|ERROR' | head -1 || echo "  FAILED on $id"
done
