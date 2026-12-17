#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="TokenBar"
BUNDLE_ID="com.tokenbar.app"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
VERSION="${VERSION-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER-1}"
ARCHS="${ARCHS-native}"

fail() {
  echo "Error: $*" >&2
  exit 1
}

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION must be three numbers (e.g. 1.0.0)"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || fail "BUILD_NUMBER must be a positive integer"
case "$ARCHS" in
  native) REQUIRED_ARCHS=("$(uname -m)") ;;
  universal) REQUIRED_ARCHS=(arm64 x86_64) ;;
  arm64|x86_64) REQUIRED_ARCHS=("$ARCHS") ;;
  *) fail "ARCHS must be native, universal, arm64 or x86_64" ;;
esac

if [[ -L "$APP_BUNDLE" || ( -e "$APP_BUNDLE" && ! -d "$APP_BUNDLE" ) ]]; then
  fail "Refusing to replace a symlink or non-directory at $APP_BUNDLE"
fi

echo "==> Building $APP_NAME $VERSION ($BUILD_NUMBER, release, $ARCHS)..."
cd "$ROOT_DIR"
BUILD_ARGS=(-c release --product "$APP_NAME" -Xswiftc -warnings-as-errors)
if [[ "$ARCHS" != native ]]; then
  for arch in "${REQUIRED_ARCHS[@]}"; do
    BUILD_ARGS+=(--arch "$arch")
  done
fi
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"
[[ -f "$BIN_PATH" && -x "$BIN_PATH" ]] || fail "Executable not found at $BIN_PATH"

mkdir -p "$BUILD_DIR"
STAGE_DIR="$(mktemp -d "$BUILD_DIR/.$APP_NAME.XXXXXXXX")"
BACKUP="$STAGE_DIR.previous"
cleanup() {
  # Recover a backup left by an interrupted replacement, never delete it on failure.
  if [[ -d "$BACKUP" && ! -e "$APP_BUNDLE" ]]; then
    mv "$BACKUP" "$APP_BUNDLE" || echo "Error: Restore the previous app from $BACKUP" >&2
  fi
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

STAGED_APP="$STAGE_DIR/$APP_NAME.app"
CONTENTS_DIR="$STAGED_APP/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
EXECUTABLE="$MACOS_DIR/$APP_NAME"
ICON_PATH="$RESOURCES_DIR/AppIcon.icns"
echo "==> Assembling $STAGED_APP..."
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$EXECUTABLE"

echo "==> Generating macOS app icon..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICON_PATH"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>TokenBar</string>
    <key>CFBundleExecutable</key>
    <string>TokenBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TokenBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSUserNotificationAlertStyle</key>
    <string>alert</string>
</dict>
</plist>
EOF

plutil -lint "$CONTENTS_DIR/Info.plist"
[[ -f "$EXECUTABLE" && -x "$EXECUTABLE" && -s "$EXECUTABLE" ]] || fail "Missing or invalid executable"
[[ -f "$ICON_PATH" && -s "$ICON_PATH" ]] || fail "Missing or empty AppIcon.icns"
lipo "$EXECUTABLE" -verify_arch "${REQUIRED_ARCHS[@]}" || fail "Expected architectures: ${REQUIRED_ARCHS[*]}"

echo "==> Ad-hoc code signing $STAGED_APP..."
codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --strict "$STAGED_APP"

# Foundation backs up the old bundle and removes the backup only after a successful
# same-volume replacement. Two separate mv commands would leave a gap at the app path.
swift - "$STAGED_APP" "$APP_BUNDLE" "${BACKUP##*/}" <<'SWIFT'
import Foundation

let files = FileManager.default
let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let app = URL(fileURLWithPath: CommandLine.arguments[2])
do {
    if files.fileExists(atPath: app.path) {
        _ = try files.replaceItemAt(app, withItemAt: staged, backupItemName: CommandLine.arguments[3],
                                    options: .usingNewMetadataOnly)
    } else {
        try files.moveItem(at: staged, to: app)
    }
} catch {
    fputs("Error installing \(app.path): \(error)\n", stderr)
    exit(1)
}
SWIFT

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
