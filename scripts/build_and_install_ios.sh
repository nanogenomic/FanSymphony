#!/usr/bin/env bash
# FanSymphony iOS build / install helper (macOS + Xcode required).
#
# Modes:
#   --simulator                 Dry-run simulator build (no signing, no device).
#   --install                   Build a signed iphoneos Release app and install it
#                               on a connected / wireless iOS device via devicectl.
#   --testflight                Archive + export an App Store Connect upload build
#                               and print the follow-up instructions.
#
# Options:
#   --default-hub <URL>         Inject FanSymphonyDefaultHubURL into the built
#                               app's Info.plist (build output only; tracked git
#                               files are never modified). Re-signs the bundle.
#   --device-name <NAME>        Optional filter: which device to install on.
#   -h, --help                  Show this help.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IOS_DIR="$ROOT/ios"
BUILD_DIR="$ROOT/build/ios"
PROJECT="$IOS_DIR/FanSymphonyiOS.xcodeproj"
SCHEME="FanSymphonyiOS"
DERIVED="$BUILD_DIR/dd"

MODE="help"
DEFAULT_HUB=""
DEVICE_NAME=""

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        --simulator)  MODE="simulator"; shift ;;
        --install)    MODE="install"; shift ;;
        --testflight) MODE="testflight"; shift ;;
        --default-hub)
            [ $# -ge 2 ] || { echo "error: --default-hub needs a URL" >&2; exit 2; }
            DEFAULT_HUB="$2"; shift 2 ;;
        --device-name)
            [ $# -ge 2 ] || { echo "error: --device-name needs a name" >&2; exit 2; }
            DEVICE_NAME="$2"; shift 2 ;;
        -h|--help) MODE="help"; shift ;;
        *) echo "error: unknown option '$1'" >&2; usage; exit 2 ;;
    esac
done

if [ "$MODE" = "help" ]; then usage; exit 0; fi

command -v xcodebuild >/dev/null 2>&1 || { echo "error: xcodebuild not found (install Xcode)" >&2; exit 1; }

ensure_project() {
    if [ ! -d "$PROJECT" ]; then
        echo "=== Generating Xcode project with xcodegen ==="
        command -v xcodegen >/dev/null 2>&1 || { echo "error: xcodegen not found (brew install xcodegen)" >&2; exit 1; }
        (cd "$IOS_DIR" && xcodegen generate)
    fi
}

# Populates SIGN_SHA / SIGN_NAME / TEAM_ID from the first Apple Development identity.
detect_signing_identity() {
    SIGN_SHA=""
    SIGN_NAME=""
    TEAM_ID=""
    local line
    line="$(security find-identity -v -p codesigning 2>/dev/null \
            | grep 'Apple Development' | head -n 1 || true)"
    if [ -n "$line" ]; then
        SIGN_SHA="$(printf '%s\n' "$line" | awk '{print $2}')"
        SIGN_NAME="$(printf '%s\n' "$line" | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p')"
        TEAM_ID="$(printf '%s\n' "$line" | grep -oE '\([A-Z0-9]{6,12}\)' | head -n 1 | tr -d '()' || true)"
    fi
}

sign_build_settings() {
    # Appends signed-build xcodebuild args to the global SIGN_ARGS array
    # (empty when no identity found). Bash 3.2 safe (no mapfile).
    SIGN_ARGS=()
    if [ -n "$SIGN_SHA" ]; then
        SIGN_ARGS+=(-allowProvisioningUpdates CODE_SIGN_STYLE=Automatic "CODE_SIGN_IDENTITY=$SIGN_NAME")
        [ -n "$TEAM_ID" ] && SIGN_ARGS+=("DEVELOPMENT_TEAM=$TEAM_ID")
    fi
}

# Injects FanSymphonyDefaultHubURL into a built .app WITHOUT touching tracked
# git files, then re-signs so the bundle stays installable.
inject_default_hub() {
    local app="$1"
    local plist="$app/Info.plist"
    [ -f "$plist" ] || { echo "error: $app has no Info.plist" >&2; exit 1; }
    if /usr/libexec/PlistBuddy -c "Print :FanSymphonyDefaultHubURL" "$plist" >/dev/null 2>&1; then
        /usr/libexec/PlistBuddy -c "Set :FanSymphonyDefaultHubURL $DEFAULT_HUB" "$plist"
    else
        /usr/libexec/PlistBuddy -c "Add :FanSymphonyDefaultHubURL string $DEFAULT_HUB" "$plist"
    fi
    plutil -lint "$plist" >/dev/null
    echo "=== Injected FanSymphonyDefaultHubURL into built app (git-tracked files untouched) ==="
    if [ -n "$SIGN_SHA" ]; then
        codesign --force --sign "$SIGN_SHA" "$app"
        echo "Re-signed with: $SIGN_NAME"
    fi
}

# Prints the UDID of the first matching physical device (optionally name-filtered).
find_device_udid() {
    local json="$BUILD_DIR/devices.json"
    mkdir -p "$BUILD_DIR"
    xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1 || true
    python3 - "$json" "$DEVICE_NAME" <<'PY'
import json, sys

path, want = sys.argv[1], sys.argv[2].strip().lower()
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    sys.exit(1)

devices = (data.get("result") or {}).get("devices") or []
for d in devices:
    props = d.get("deviceProperties") or {}
    name = (props.get("name") or "").lower()
    platform = (props.get("platform") or "").lower()
    if platform and not any(k in platform for k in ("ios", "iphone", "ipad")):
        continue
    if want and want not in name:
        continue
    udid = d.get("udid") or d.get("identifier") or ""
    if udid:
        print(udid)
        sys.exit(0)
sys.exit(1)
PY
}

case "$MODE" in
    simulator)
        ensure_project
        echo "=== Dry-run simulator build (no code signing) ==="
        xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
            -sdk iphonesimulator \
            -destination 'generic/platform=iOS Simulator' \
            CODE_SIGNING_ALLOWED=NO \
            build
        echo "Simulator build OK."
        ;;

    install)
        ensure_project
        detect_signing_identity
        if [ -z "$SIGN_SHA" ]; then
            echo "error: no 'Apple Development' signing identity found in the keychain." >&2
            echo "Open Xcode > Settings > Accounts, sign in, and let Xcode create one," >&2
            echo "or create one in Keychain Access, then re-run this script." >&2
            exit 1
        fi
        echo "=== Signing identity: $SIGN_NAME (Team: ${TEAM_ID:-unknown}) ==="
        sign_build_settings
        echo "=== Building signed iphoneos Release app ==="
        xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
            -configuration Release \
            -destination 'generic/platform=iOS' \
            -derivedDataPath "$DERIVED" \
            ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
            build
        APP="$DERIVED/Build/Products/Release-iphoneos/$SCHEME.app"
        [ -d "$APP" ] || { echo "error: built app not found at $APP" >&2; exit 1; }
        [ -n "$DEFAULT_HUB" ] && inject_default_hub "$APP"
        echo "=== Looking for an iOS device ==="
        UDID="$(find_device_udid || true)"
        if [ -z "$UDID" ]; then
            echo "error: no physical iOS device found (trust the device, enable Wi-Fi syncing" >&2
            echo "or connect by cable; optionally pass --device-name <NAME>). Current list:" >&2
            xcrun devicectl list devices || true
            exit 1
        fi
        echo "=== Installing on device $UDID ==="
        xcrun devicectl device install app --device "$UDID" "$APP"
        echo "Installed. Trust the device under Settings > General > VPN & Device Management if prompted."
        ;;

    testflight)
        ensure_project
        detect_signing_identity
        if [ -z "$SIGN_SHA" ]; then
            echo "error: an 'Apple Distribution' or 'Apple Development' identity is required for archives." >&2
            exit 1
        fi
        ARCHIVE="$BUILD_DIR/$SCHEME.xcarchive"
        EXPORT="$BUILD_DIR/export"
        rm -rf "$ARCHIVE" "$EXPORT"
        sign_build_settings
        echo "=== Archiving ==="
        xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
            -configuration Release \
            -destination 'generic/platform=iOS' \
            -archivePath "$ARCHIVE" \
            ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
            archive
        [ -n "$DEFAULT_HUB" ] && echo "note: for TestFlight builds, set the default hub via app config or rebuild; --default-hub injection applies to device installs."
        cat > "$BUILD_DIR/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>upload</string>
    <key>teamID</key>
    <string>${TEAM_ID:-}</string>
</dict>
</plist>
PLIST
        echo "=== Exporting for App Store Connect upload ==="
        if xcodebuild -exportArchive \
            -archivePath "$ARCHIVE" \
            -exportPath "$EXPORT" \
            -exportOptionsPlist "$BUILD_DIR/ExportOptions.plist"; then
            echo "=== Next steps ==="
            echo "1. Open App Store Connect > My Apps > FanSymphony iOS."
            echo "2. The uploaded build appears under TestFlight after processing (~10 min)."
            echo "3. Add testers and submit the build for review when ready."
        else
            echo "export failed — likely missing App Store Connect API key or team config." >&2
            echo "Alternative: open $ARCHIVE in Xcode (Window > Organizer) and use Distribute App." >&2
            exit 1
        fi
        ;;
esac