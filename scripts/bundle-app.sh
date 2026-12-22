#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
IOS_APPICON_DIR="$ROOT_DIR/ios/JustRemoteiOS/Resources/Assets.xcassets/AppIcon.appiconset"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="JustRemote"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_BIN_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

BUILD_CONFIG="release"
SKIP_SWIFT=0
ICONS_ONLY=0
SYNC_IOS_ICON="${SYNC_IOS_ICON:-0}"
APP_VERSION="${APP_VERSION:-1.0.0}"
APP_BUILD="${APP_BUILD:-11}"
APP_BUNDLE_ID="${APP_BUNDLE_ID:-com.sunwujie.JustRemote}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug)
      BUILD_CONFIG="debug"
      shift
      ;;
    --skip-swift)
      SKIP_SWIFT=1
      shift
      ;;
    --icons-only)
      ICONS_ONLY=1
      shift
      ;;
    --sync-ios-icon)
      SYNC_IOS_ICON=1
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--debug] [--skip-swift] [--icons-only] [--sync-ios-icon]"
      echo "Env: APP_VERSION (1.0.0), APP_BUILD (11), APP_BUNDLE_ID (com.sunwujie.JustRemote), SYNC_IOS_ICON (0|1)"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

log() {
  printf '\033[1;34m==>\033[0m %s\n' "$1"
}

generate_icons() {
  local iconset_out="$1"     # optional path to write macOS .iconset PNGs (pass "" to skip)
  local ios_icon_out="$2"    # optional path to write iOS 1024x1024 AppIcon.png (pass "" to skip)
  local menubar_dir_out="$3" # optional path to write MenuBarIcon.png & MenuBarIcon@2x.png (pass "" to skip)

  if [[ -n "$iconset_out" ]]; then
    mkdir -p "$iconset_out"
  fi
  if [[ -n "$ios_icon_out" ]]; then
    mkdir -p "$(dirname "$ios_icon_out")"
  fi
  if [[ -n "$menubar_dir_out" ]]; then
    mkdir -p "$menubar_dir_out"
  fi

  swift - "$iconset_out" "$ios_icon_out" "$menubar_dir_out" <<'SWIFT_EOF'
import AppKit
import CoreGraphics
import Foundation

let iconsetPath = CommandLine.arguments[1]
let iosIconPath = CommandLine.arguments[2]
let menubarDirPath = CommandLine.arguments[3]

let macSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Pure procedural Bezier geometry for JustRemote's Folded Continuity Portal (折叠视界).
/// Two symmetrically angled facets with tangent-exact Apple outer corner rounding (and optional subtle inner corner rounding).
func makeFoldedPortalPaths(
    in rect: CGRect,
    centerGap: CGFloat = 0,
    outerCornerRadius: CGFloat? = nil,
    innerCornerRadius: CGFloat = 0
) -> (left: CGPath, right: CGPath) {
    let w = rect.width
    let h = rect.height
    let minX = rect.minX
    let maxX = rect.maxX
    let midX = rect.midX
    let halfGap = centerGap * 0.5

    let outerBottomY = rect.minY + h * 0.04
    let outerTopY = rect.maxY - h * 0.04
    let innerBottomY = rect.minY + h * 0.175
    let innerTopY = rect.maxY - h * 0.175
    let rOuter = outerCornerRadius ?? (min(w, h) * 0.125)
    let rInner = innerCornerRadius

    func makeFacet(innerX: CGFloat, outerX: CGFloat) -> CGPath {
        let pInnerBottom = CGPoint(x: innerX, y: innerBottomY)
        let pOuterBottom = CGPoint(x: outerX, y: outerBottomY)
        let pOuterTop = CGPoint(x: outerX, y: outerTopY)
        let pInnerTop = CGPoint(x: innerX, y: innerTopY)

        let path = CGMutablePath()
        if rInner > 0.01 {
            // Start cleanly at the midpoint of the vertical inner edge so all 4 corners arc smoothly
            let innerMid = CGPoint(x: innerX, y: (innerBottomY + innerTopY) * 0.5)
            path.move(to: innerMid)
            path.addArc(tangent1End: pInnerBottom, tangent2End: pOuterBottom, radius: rInner)
            path.addArc(tangent1End: pOuterBottom, tangent2End: pOuterTop, radius: rOuter)
            path.addArc(tangent1End: pOuterTop, tangent2End: pInnerTop, radius: rOuter)
            path.addArc(tangent1End: pInnerTop, tangent2End: innerMid, radius: rInner)
            path.closeSubpath()
        } else {
            path.move(to: pInnerBottom)
            path.addArc(tangent1End: pOuterBottom, tangent2End: pOuterTop, radius: rOuter)
            path.addArc(tangent1End: pOuterTop, tangent2End: pInnerTop, radius: rOuter)
            path.addLine(to: pInnerTop)
            path.closeSubpath()
        }
        return path
    }

    let left = makeFacet(innerX: midX - halfGap, outerX: minX)
    let right = makeFacet(innerX: midX + halfGap, outerX: maxX)
    return (left, right)
}

/// Draws the separated two-wing Folded Continuity Portal mark centered inside `canvasRect` (~70% width).
func drawColorPortal(in ctx: CGContext, canvasRect: CGRect, colorSpace: CGColorSpace) {
    let markW = canvasRect.width * 0.70
    let markH = markW * 0.875
    let markRect = CGRect(
        x: canvasRect.midX - markW * 0.5,
        y: canvasRect.midY - markH * 0.5,
        width: markW,
        height: markH
    )

    // Exact separated geometry matching MenuBarIcon (~48px gap, ~72px outer R, ~18px inner R on 1024px canvas)
    let centerGap = canvasRect.width * 0.047
    let outerR = canvasRect.width * 0.070
    let innerR = canvasRect.width * 0.0175
    let (leftPath, rightPath) = makeFoldedPortalPaths(
        in: markRect,
        centerGap: centerGap,
        outerCornerRadius: outerR,
        innerCornerRadius: innerR
    )

    // Left pane (brighter lit face): Apple Sky Blue (#38B6FF) -> System Blue (#0A84FF)
    ctx.saveGState()
    ctx.addPath(leftPath)
    ctx.clip()
    let leftColors = [
        CGColor(red: 0.220, green: 0.714, blue: 1.000, alpha: 1.0), // #38B6FF
        CGColor(red: 0.039, green: 0.518, blue: 1.000, alpha: 1.0), // #0A84FF
    ] as CFArray
    let leftGrad = CGGradient(colorsSpace: colorSpace, colors: leftColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        leftGrad,
        start: CGPoint(x: markRect.minX, y: markRect.maxY),
        end: CGPoint(x: markRect.midX - centerGap * 0.5, y: markRect.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Right pane (richer shaded face): Apple System Blue (#1E6BFF) -> Royal Indigo (#5856D6)
    ctx.saveGState()
    ctx.addPath(rightPath)
    ctx.clip()
    let rightColors = [
        CGColor(red: 0.118, green: 0.420, blue: 1.000, alpha: 1.0), // #1E6BFF
        CGColor(red: 0.345, green: 0.337, blue: 0.839, alpha: 1.0), // #5856D6
    ] as CFArray
    let rightGrad = CGGradient(colorsSpace: colorSpace, colors: rightColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        rightGrad,
        start: CGPoint(x: markRect.midX + centerGap * 0.5, y: markRect.maxY),
        end: CGPoint(x: markRect.maxX, y: markRect.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()
}

/// Renders an opaque full-bleed 1024x1024 sRGB PNG for iOS SpringBoard / App Store.
func renderIOSIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let fullRect = CGRect(x: 0, y: 0, width: s, height: s)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(fullRect)

    drawColorPortal(in: ctx, canvasRect: fullRect, colorSpace: colorSpace)

    let outCG = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: outCG)
    return rep.representation(using: .png, properties: [:])!
}

/// Renders an Apple HIG macOS squircle-masked icon with soft shadow and crisp hairline rim.
func renderMacOSIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = s * 0.088
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bgRect.width * 0.225
    let bgPath = roundedRectPath(bgRect, radius: cornerRadius)

    // Soft ambient shadow under crisp #FFFFFF tile
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.034,
        color: CGColor(red: 0.08, green: 0.12, blue: 0.20, alpha: 0.22)
    )
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped white interior + procedural Folded Portal vector mark
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(bgRect)
    drawColorPortal(in: ctx, canvasRect: bgRect, colorSpace: colorSpace)
    ctx.restoreGState()

    // Delicate neutral hairline rim so white squircle stays crisp on light wallpapers
    let rimInset = max(0.5, s * 0.004)
    let rimRect = bgRect.insetBy(dx: rimInset, dy: rimInset)
    ctx.addPath(roundedRectPath(rimRect, radius: max(1, cornerRadius - rimInset)))
    ctx.setStrokeColor(CGColor(red: 0.05, green: 0.08, blue: 0.15, alpha: 0.08))
    ctx.setLineWidth(max(0.8, s * 0.006))
    ctx.strokePath()

    let outCG = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: outCG)
    return rep.representation(using: .png, properties: [:])!
}

/// Renders a razor-sharp monochrome template Menu Bar icon with a clean 1.25pt vertical crease gap.
func renderMenuBarTemplate(pixels: Int) -> Data {
    let s = CGFloat(pixels)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // ~15.5pt optical width inside 18pt macOS Menu Bar slot
    let markW = s * (15.5 / 18.0)
    let markH = markW * 0.875
    let markRect = CGRect(
        x: (s - markW) * 0.5,
        y: (s - markH) * 0.5,
        width: markW,
        height: markH
    )
    let creaseGap = s * (1.25 / 18.0)
    let (leftPath, rightPath) = makeFoldedPortalPaths(in: markRect, centerGap: creaseGap)

    ctx.addPath(leftPath)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1.0))
    ctx.fillPath()

    ctx.addPath(rightPath)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.78))
    ctx.fillPath()

    let outCG = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: outCG)
    return rep.representation(using: .png, properties: [:])!
}

if !iconsetPath.isEmpty {
    for (filename, px) in macSpecs {
        let url = URL(fileURLWithPath: iconsetPath).appendingPathComponent(filename)
        try renderMacOSIcon(size: px).write(to: url)
    }
}

if !iosIconPath.isEmpty {
    let url = URL(fileURLWithPath: iosIconPath)
    try renderIOSIcon(size: 1024).write(to: url)
}

if !menubarDirPath.isEmpty {
    let dirURL = URL(fileURLWithPath: menubarDirPath)
    try renderMenuBarTemplate(pixels: 18).write(to: dirURL.appendingPathComponent("MenuBarIcon.png"))
    try renderMenuBarTemplate(pixels: 36).write(to: dirURL.appendingPathComponent("MenuBarIcon@2x.png"))
}
SWIFT_EOF
}

TMP_ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
ICONSET_DIR="$TMP_ICON_DIR/AppIcon.iconset"
MENUBAR_ICON_DIR="$TMP_ICON_DIR/menubar"

IOS_ICON_TARGET=""
if [[ "$ICONS_ONLY" -eq 1 || "$SYNC_IOS_ICON" -eq 1 ]]; then
  IOS_ICON_TARGET="$IOS_APPICON_DIR/AppIcon.png"
fi

if [[ "$ICONS_ONLY" -eq 1 ]]; then
  log "Generating procedural vector iOS 1024x1024 AppIcon.png..."
  generate_icons "" "$IOS_ICON_TARGET" ""
  log "Done: $IOS_ICON_TARGET"
  exit 0
fi

# 1. Generate 100% procedural CoreGraphics vector icons (macOS .icns + MenuBarIcon@2x; iOS icon only when --sync-ios-icon)
log "Generating procedural vector Apple icons & Menu Bar template..."
generate_icons "$ICONSET_DIR" "$IOS_ICON_TARGET" "$MENUBAR_ICON_DIR"

# 2. Build macOS Swift executable (JustRemoteCore is 100% zero-dependency; Sparkle 2 links ONLY to JustRemoteApp)
if [[ "$SKIP_SWIFT" -eq 0 ]]; then
  log "Building macOS app ($BUILD_CONFIG)..."
  pushd "$MACOS_DIR" >/dev/null
  swift build -c "$BUILD_CONFIG"
  popd >/dev/null
fi

BIN_PATH=""
for candidate in \
  "$MACOS_DIR/.build/$BUILD_CONFIG/JustRemote" \
  "$MACOS_DIR/.build/$BUILD_CONFIG/JustRemoteApp" \
  "$MACOS_DIR/.build/arm64-apple-macosx/$BUILD_CONFIG/JustRemote" \
  "$MACOS_DIR/.build/arm64-apple-macosx/$BUILD_CONFIG/JustRemoteApp" \
  "$MACOS_DIR/.build/x86_64-apple-macosx/$BUILD_CONFIG/JustRemote" \
  "$MACOS_DIR/.build/x86_64-apple-macosx/$BUILD_CONFIG/JustRemoteApp"
do
  if [[ -x "$candidate" ]]; then
    BIN_PATH="$candidate"
    break
  fi
done

if [[ -z "$BIN_PATH" ]]; then
  echo "Error: compiled JustRemote executable not found under $MACOS_DIR/.build/$BUILD_CONFIG" >&2
  exit 1
fi

SPARKLE_SRC=""
for candidate in \
  "$MACOS_DIR/.build/$BUILD_CONFIG/Sparkle.framework" \
  "$MACOS_DIR/.build/arm64-apple-macosx/$BUILD_CONFIG/Sparkle.framework" \
  "$MACOS_DIR/.build/x86_64-apple-macosx/$BUILD_CONFIG/Sparkle.framework" \
  "$MACOS_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
do
  if [[ -d "$candidate" ]]; then
    SPARKLE_SRC="$candidate"
    break
  fi
done

if [[ -z "$SPARKLE_SRC" ]]; then
  echo "Error: Sparkle.framework not found under $MACOS_DIR/.build" >&2
  exit 1
fi

# 3. Assemble .app bundle
log "Assembling $APP_DIR..."
rm -rf "$APP_DIR"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
mkdir -p "$MACOS_BIN_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"

cp "$BIN_PATH" "$MACOS_BIN_DIR/$APP_NAME"
chmod +x "$MACOS_BIN_DIR/$APP_NAME"

# Embed Sparkle.framework preserving symlinks & ensure @executable_path/../Frameworks rpath
ditto "$SPARKLE_SRC" "$FRAMEWORKS_DIR/Sparkle.framework"
if ! otool -l "$MACOS_BIN_DIR/$APP_NAME" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_BIN_DIR/$APP_NAME"
fi

# Compile AppIcon.icns & copy Menu Bar monochrome template icon
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
cp "$MENUBAR_ICON_DIR/MenuBarIcon.png" "$RESOURCES_DIR/MenuBarIcon.png"
cp "$MENUBAR_ICON_DIR/MenuBarIcon@2x.png" "$RESOURCES_DIR/MenuBarIcon@2x.png"
cp "$ROOT_DIR/docs/licenses/Sparkle.txt" "$RESOURCES_DIR/Sparkle-LICENSE.txt"

# Build embedded CoreAudio AudioServerPlugIn (`JustRemoteMic.driver`) into Resources
DRIVER_SRC_DIR="$MACOS_DIR/Driver/JustRemoteMic"
DRIVER_BUNDLE_DIR="$RESOURCES_DIR/JustRemoteMic.driver"
if [[ -f "$DRIVER_SRC_DIR/JustRemoteMic.c" && -f "$DRIVER_SRC_DIR/Info.plist" ]]; then
  log "Compiling embedded JustRemoteMic.driver (CoreAudio AudioServerPlugIn)..."
  mkdir -p "$DRIVER_BUNDLE_DIR/Contents/MacOS"
  cp "$DRIVER_SRC_DIR/Info.plist" "$DRIVER_BUNDLE_DIR/Contents/Info.plist"
  if ! clang -std=c11 -O2 -Wall -Wextra -bundle \
      -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
      -framework CoreAudio -framework CoreFoundation \
      "$DRIVER_SRC_DIR/JustRemoteMic.c" \
      -o "$DRIVER_BUNDLE_DIR/Contents/MacOS/JustRemoteMic" 2>/dev/null; then
    log "Universal driver compile unavailable; falling back to host arch ($(uname -m))..."
    clang -std=c11 -O2 -Wall -Wextra -bundle \
      -mmacosx-version-min=14.0 \
      -framework CoreAudio -framework CoreFoundation \
      "$DRIVER_SRC_DIR/JustRemoteMic.c" \
      -o "$DRIVER_BUNDLE_DIR/Contents/MacOS/JustRemoteMic"
  fi
fi

# Localized macOS bundle display names & privacy strings (zh-Hans: 轻远控 / en: JustRemote)
mkdir -p "$RESOURCES_DIR/zh-Hans.lproj" "$RESOURCES_DIR/en.lproj"

cat > "$RESOURCES_DIR/zh-Hans.lproj/InfoPlist.strings" <<'ZH_STRINGS_EOF'
"CFBundleDisplayName" = "轻远控";
"CFBundleName" = "轻远控";
"NSScreenCaptureUsageDescription" = "轻远控需要“屏幕录制”权限以将 Mac 画面实时传输至你的 iPhone / iPad。所有数据仅在本地局域网或你的私有 Tailscale 网络中端到端加密传输。";
"NSAppleEventsUsageDescription" = "轻远控需要“辅助功能”控制权限以响应移动端的触控、多指手势、滚轮与文本输入。";
"NSLocalNetworkUsageDescription" = "轻远控在本机启动局域网与 Bonjour 服务，供同一网络下的 iPhone / iPad 低延迟直连。";
ZH_STRINGS_EOF

cat > "$RESOURCES_DIR/en.lproj/InfoPlist.strings" <<'EN_STRINGS_EOF'
"CFBundleDisplayName" = "JustRemote";
"CFBundleName" = "JustRemote";
"NSScreenCaptureUsageDescription" = "JustRemote uses Screen Recording to stream your Mac display to your iPhone / iPad over your local network or private Tailscale network with end-to-end encryption.";
"NSAppleEventsUsageDescription" = "JustRemote uses Accessibility to deliver touch, multi-finger trackpad gestures, scrolling, and text input from your iPhone / iPad.";
"NSLocalNetworkUsageDescription" = "JustRemote advertises a local Bonjour service so your iPhone / iPad can discover and connect directly over LAN.";
EN_STRINGS_EOF

# 4. Write Info.plist (with optional Sparkle 2 feed & EdDSA public key)
log "Writing Info.plist..."
SPARKLE_FEED_URL="${SPARKLE_FEED_URL:-https://github.com/zju-SWJ/JustRemote/releases/latest/download/appcast.xml}"
SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}"

if [[ -n "$SPARKLE_PUBLIC_ED_KEY" ]]; then
  SPARKLE_PLIST_BLOCK=$(cat <<EOF
    <key>SUFeedURL</key>
    <string>${SPARKLE_FEED_URL}</string>
    <key>SUPublicEDKey</key>
    <string>${SPARKLE_PUBLIC_ED_KEY}</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
EOF
)
else
  SPARKLE_PLIST_BLOCK=$(cat <<EOF
    <key>SUFeedURL</key>
    <string>${SPARKLE_FEED_URL}</string>
    <key>SUEnableAutomaticChecks</key>
    <false/>
EOF
)
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>LSHasLocalizedDisplayName</key>
    <true/>
    <key>CFBundleDisplayName</key>
    <string>JustRemote</string>
    <key>CFBundleExecutable</key>
    <string>JustRemote</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${APP_BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>JustRemote</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
${SPARKLE_PLIST_BLOCK}
    <key>NSScreenCaptureUsageDescription</key>
    <string>轻远控需要“屏幕录制”权限以将 Mac 画面实时传输至你的 iPhone / iPad。所有数据仅在本地局域网或你的私有 Tailscale 网络中端到端加密传输。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>轻远控需要“辅助功能”控制权限以响应移动端的触控、多指手势、滚轮与文本输入。</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>轻远控在本机启动局域网与 Bonjour 服务，供同一网络下的 iPhone / iPad 低延迟直连。</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_justremote._tcp</string>
    </array>
</dict>
</plist>
PLIST_EOF

# 5. Inside-out Hardened Runtime Codesigning (Notarization-ready; zero deprecated --deep!)
resolve_signing_identity() {
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    echo "$CODESIGN_IDENTITY"
    return
  fi

  local identities
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"

  local dev_id
  dev_id="$(printf '%s\n' "$identities" | grep -m1 '"Developer ID Application:' | awk '{print $2}' || true)"
  if [[ -n "$dev_id" ]]; then
    echo "$dev_id"
    return
  fi

  local apple_dev
  apple_dev="$(printf '%s\n' "$identities" | grep -m1 '"Apple Development:' | awk '{print $2}' || true)"
  if [[ -n "$apple_dev" ]]; then
    echo "$apple_dev"
    return
  fi

  echo "-"
}

SIGN_IDENTITY="$(resolve_signing_identity)"

sign_item() {
  local target="$1"
  [[ -e "$target" ]] || return 0
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$target"
  elif [[ "${CODESIGN_NO_TIMESTAMP:-0}" == "1" ]]; then
    codesign --force --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$target"
  else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$target"
  fi
}

SPARKLE_FW="$FRAMEWORKS_DIR/Sparkle.framework"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  log "Ad-hoc signing $APP_DIR inside-out (no Apple certificate found; set CODESIGN_IDENTITY to override)..."
else
  log "Signing $APP_DIR inside-out with Hardened Runtime ($SIGN_IDENTITY)..."
fi

# Strictly inside-out order required for Apple Notarization + Sparkle 2 XPC services:
sign_item "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc"
sign_item "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc"
sign_item "$SPARKLE_FW/Versions/B/Autoupdate"
sign_item "$SPARKLE_FW/Versions/B/Updater.app"
sign_item "$SPARKLE_FW"
sign_item "$RESOURCES_DIR/JustRemoteMic.driver/Contents/MacOS/JustRemoteMic"
sign_item "$RESOURCES_DIR/JustRemoteMic.driver"
sign_item "$MACOS_BIN_DIR/$APP_NAME"
sign_item "$APP_DIR"

codesign --verify --deep --strict --verbose=2 "$APP_DIR"

log "Done: $APP_DIR"
