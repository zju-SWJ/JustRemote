#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/JustRemote.app"
SKIP_BUNDLE=0
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
VERSION_OVERRIDE=""
ARCH="$(uname -m)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-bundle)
      SKIP_BUNDLE=1
      shift
      ;;
    --notarize)
      NOTARY_PROFILE="${2:-}"
      shift 2
      ;;
    --version)
      VERSION_OVERRIDE="${2:-}"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./scripts/release-dmg.sh [--notarize <keychain-profile>] [--version <X.Y.Z>] [--skip-bundle]

Builds a Hardened Runtime signed JustRemote.app, packages a compressed UDZO .dmg
with an /Applications drag-install symlink, signs the .dmg with Developer ID,
and optionally submits to Apple notarytool + staples + validates.

Environment variables:
  APP_VERSION             Override CFBundleShortVersionString (default: 1.0.0; --version also sets this)
  APP_BUILD               Override CFBundleVersion (default: 15)
  APP_BUNDLE_ID           Override CFBundleIdentifier (default: com.sunwujie.JustRemote)
  CODESIGN_IDENTITY       Override signing identity (auto-detects Developer ID Application)
  NOTARY_PROFILE          Keychain profile name for `xcrun notarytool submit`
  SPARKLE_FEED_URL        Override SUFeedURL (default: GitHub Releases latest appcast.xml)
  SPARKLE_PUBLIC_ED_KEY   Inject SUPublicEDKey and enable Sparkle automatic checks
EOF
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

if [[ "$SKIP_BUNDLE" -eq 0 ]]; then
  if [[ -n "$VERSION_OVERRIDE" ]]; then
    APP_VERSION="$VERSION_OVERRIDE" "$ROOT_DIR/scripts/bundle-app.sh"
  else
    "$ROOT_DIR/scripts/bundle-app.sh"
  fi
fi

if [[ ! -d "$APP_DIR" ]]; then
  echo "Error: $APP_DIR not found." >&2
  exit 1
fi

VERSION="$VERSION_OVERRIDE"
if [[ -z "$VERSION" ]]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist" 2>/dev/null || echo "1.0.0")"
fi

DMG_NAME="JustRemote-v${VERSION}-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/justremote-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

log "Staging $DMG_NAME..."
ditto "$APP_DIR" "$STAGE_DIR/JustRemote.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH"
log "Creating compressed UDZO disk image..."
hdiutil create \
  -volname "轻远控 JustRemote" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

resolve_signing_identity() {
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    echo "$CODESIGN_IDENTITY"
    return
  fi
  local identities dev_id
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  dev_id="$(printf '%s\n' "$identities" | grep -m1 '"Developer ID Application:' | awk '{print $2}' || true)"
  if [[ -n "$dev_id" ]]; then
    echo "$dev_id"
    return
  fi
  echo "-"
}

SIGN_IDENTITY="$(resolve_signing_identity)"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  log "Signing $DMG_NAME with Developer ID ($SIGN_IDENTITY)..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
else
  log "Skipping DMG codesign (no Developer ID Application certificate found)."
fi

if [[ -n "$NOTARY_PROFILE" ]]; then
  log "Submitting $DMG_NAME to Apple Notary Service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$DMG_PATH" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait
  log "Stapling notarization ticket to $DMG_NAME..."
  xcrun stapler staple "$DMG_PATH"
  xcrun stapler validate "$DMG_PATH"
else
  log "Notarization skipped (set NOTARY_PROFILE=<profile> or pass --notarize <profile> to submit & staple)."
fi

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
SIZE_HUMAN="$(du -h "$DMG_PATH" | awk '{print $1}')"

printf '\n\033[1;32m✔ Release DMG ready\033[0m\n'
printf '  File:    %s (%s)\n' "$DMG_PATH" "$SIZE_HUMAN"
printf '  SHA-256: %s\n' "$SHA256"
printf '  Upload:  gh release create v%s "%s" --title "JustRemote v%s"\n' "$VERSION" "$DMG_PATH" "$VERSION"
if [[ -z "$NOTARY_PROFILE" ]]; then
  printf '  Notary:  NOTARY_PROFILE=<profile> ./scripts/release-dmg.sh --skip-bundle\n'
fi
