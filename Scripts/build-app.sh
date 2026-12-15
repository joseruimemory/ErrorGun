#!/bin/bash
# Builds Error Ray.app into build/Error Ray.app.
# Uses Resources/PrivateIcons/ locally when present (kept outside git); otherwise compiles the public fallback icon.
set -euo pipefail
cd "$(dirname "$0")/.."

if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate >/dev/null
fi

DD="$(mktemp -d)"
xcodebuild -project ErrorGun.xcodeproj -scheme ErrorGun -configuration Release \
  -derivedDataPath "$DD" build >/dev/null

mkdir -p build
rm -rf "build/ErrorGun.app"
rsync -a --delete "$DD/Build/Products/Release/ErrorGun.app/" "build/Error Ray.app/"
rm -rf "$DD"

APP="build/Error Ray.app"
if [ -d Resources/PrivateIcons/AppIcon.icon ]; then
  xcrun actool Resources/PrivateIcons/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --app-icon AppIcon \
    --output-partial-info-plist "$(mktemp -d)/partial.plist" >/dev/null
  if [ -d Resources/PrivateIcons/DockIcons ]; then
    cp -f Resources/PrivateIcons/DockIcons/*.png "$APP/Contents/Resources/"
  fi
fi

IDENTITY="${ERRORGUN_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" --timestamp=none "$APP" >/dev/null
echo "Built $APP (signed: ${IDENTITY:-ad hoc})"
