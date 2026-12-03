#!/bin/bash
#
# Builds UnityFramework.xcframework (ios-arm64 + ios-arm64-simulator), signed, zipped, with checksum.
#
# Usage: ./frameworkBuild.sh <device-export> <simulator-export>
#   Each argument is either a Unity iOS export directory or a .zip of it.
#   Inputs are never modified: they are copied (or extracted) into a fresh work folder.
#
# Output: export/<timestamp>/UnityFramework.xcframework(.zip), checksum printed at the end.

set -euo pipefail

SIGN_IDENTITY="${SIGN_IDENTITY:-Apple Distribution: ETT S.p.A. (P553TS97AF)}"
# Same scheme as 5.2.1: device framework signed Apple Development, xcframework signed ETT Distribution.
DEV_SIGN_IDENTITY="${DEV_SIGN_IDENTITY:-Apple Development: Marco Mirisola (7BSU6WUX3P)}"
DEPLOYMENT_TARGET="15.0"
NM_TIMEOUT_SECONDS=900
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_SCRIPT="$SCRIPT_DIR/scripts/patch_unity_export.py"

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

[ $# -eq 2 ] || die "usage: $0 <device-export(.zip|dir)> <simulator-export(.zip|dir)>"
DEVICE_INPUT="$1"
SIM_INPUT="$2"
[ -e "$DEVICE_INPUT" ] || die "not found: $DEVICE_INPUT"
[ -e "$SIM_INPUT" ] || die "not found: $SIM_INPUT"
for identity in "$SIGN_IDENTITY" "$DEV_SIGN_IDENTITY"; do
  security find-identity -v -p codesigning | grep -qF "$identity" \
    || die "signing identity not found in keychain: $identity"
done

EXPORT_PATH="$SCRIPT_DIR/export/$(date +"%d%m%Y_%H%M")"
WORK="$EXPORT_PATH/work"
[ ! -e "$EXPORT_PATH" ] || die "$EXPORT_PATH already exists"
mkdir -p "$WORK"

# Copies/extracts an export into $WORK/<name> and prints the project directory.
prepare_export() {
  local input="$1" name="$2"
  local dest="$WORK/$name"
  mkdir -p "$dest"
  if [ -d "$input" ]; then
    ditto "$input" "$dest"
  else
    ditto -x -k "$input" "$dest"
  fi
  local proj
  proj="$(find "$dest" -maxdepth 2 -name Unity-iPhone.xcodeproj -type d | head -n 1)"
  [ -n "$proj" ] || die "Unity-iPhone.xcodeproj not found in $input"
  dirname "$proj"
}

archive() { # <project-dir> <sdk> <archive-path> [extra xcodebuild settings...]
  local dir="$1" sdk="$2" archive_path="$3"; shift 3
  ( cd "$dir" && xcodebuild -project Unity-iPhone.xcodeproj archive \
      -scheme UnityFramework \
      -sdk "$sdk" \
      -archivePath "$archive_path" \
      -derivedDataPath "$WORK/DerivedData-$sdk" \
      BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
      SKIP_INSTALL=NO \
      IPHONEOS_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
      DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
      DWARF_DSYM_FILE_SHOULD_ACCOMPANY_PRODUCT=YES \
      "$@" ) || die "xcodebuild archive failed for $sdk"
}

add_private_modulemap() { # <archive-path>
  local modules="$1/Products/Library/Frameworks/UnityFramework.framework/Modules"
  mkdir -p "$modules"
  cat > "$modules/module.private.modulemap" <<'EOF'
explicit module UnityFramework.Private {
    header "UnityAppController+NativeCommunication_v3.h"
    export *
}
EOF
}

step "Preparing exports"
DEVICE_DIR="$(prepare_export "$DEVICE_INPUT" device)"
SIM_DIR="$(prepare_export "$SIM_INPUT" simulator)"

step "Patching exports"
python3 -I "$PATCH_SCRIPT" "$DEVICE_DIR" || die "patch failed (device)"
python3 -I "$PATCH_SCRIPT" "$SIM_DIR" --simulator || die "patch failed (simulator)"

DEVICE_ARCHIVE="$EXPORT_PATH/archive/ios_devices.xcarchive"
SIM_ARCHIVE="$EXPORT_PATH/archive/ios_simulators.xcarchive"

step "Archive: device"
archive "$DEVICE_DIR" iphoneos "$DEVICE_ARCHIVE"
add_private_modulemap "$DEVICE_ARCHIVE"

step "Archive: simulator (arm64 only)"
archive "$SIM_DIR" iphonesimulator "$SIM_ARCHIVE" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO
add_private_modulemap "$SIM_ARCHIVE"

DEVICE_FW="$DEVICE_ARCHIVE/Products/Library/Frameworks/UnityFramework.framework"
SIM_FW="$SIM_ARCHIVE/Products/Library/Frameworks/UnityFramework.framework"
DEVICE_DSYM="$DEVICE_ARCHIVE/dSYMs/UnityFramework.framework.dSYM"
XCFW="$EXPORT_PATH/UnityFramework.xcframework"
ZIP="$EXPORT_PATH/UnityFramework.xcframework.zip"

step "Creating xcframework"
xcodebuild -create-xcframework \
  -framework "$DEVICE_FW" \
  -debug-symbols "$DEVICE_DSYM" \
  -framework "$SIM_FW" \
  -output "$XCFW" || die "create-xcframework failed"

# Debug symbols: device only (the simulator dSYM is ~720 MB). Passed via -debug-symbols so that
# the xcframework Info.plist declares DebugSymbolsPath and Xcode copies the dSYM into app archives.

step "Validating"
DEVICE_SLICE="$XCFW/ios-arm64/UnityFramework.framework"
SIM_SLICE="$XCFW/ios-arm64-simulator/UnityFramework.framework"
[ -d "$DEVICE_SLICE" ] && [ -d "$SIM_SLICE" ] || die "unexpected xcframework slices: $(ls "$XCFW")"

check_slice() { # <slice> <expected platform>
  local slice="$1" platform="$2" bin="$1/UnityFramework"
  local info
  info="$(vtool -show-build "$bin")"
  echo "$info" | grep -q "platform $platform" || die "$slice: platform != $platform"
  echo "$info" | grep -q "minos 15.0" || die "$slice: minos != 15.0"
  [ "$(lipo -archs "$bin")" = "arm64" ] || die "$slice: archs != arm64 ($(lipo -archs "$bin"))"
  [ -d "$slice/Data" ] || die "$slice: missing Data"
  [ -f "$slice/Modules/module.private.modulemap" ] || die "$slice: missing module.private.modulemap"
  [ -f "$slice/Headers/UnityAppController+NativeCommunication_v3.h" ] \
    || die "$slice: missing UnityAppController+NativeCommunication_v3.h"
  echo "ok: $slice"
}
check_slice "$DEVICE_SLICE" IOS
check_slice "$SIM_SLICE" IOSSIMULATOR

DEVICE_UUID="$(dwarfdump -u "$DEVICE_SLICE/UnityFramework" | awk '{print $2}')"
DSYM_UUID="$(dwarfdump -u "$XCFW/ios-arm64/dSYMs/UnityFramework.framework.dSYM" | awk '{print $2}')"
[ -n "$DEVICE_UUID" ] && [ "$DEVICE_UUID" = "$DSYM_UUID" ] \
  || die "device dSYM UUID ($DSYM_UUID) does not match binary UUID ($DEVICE_UUID)"
grep -q DebugSymbolsPath "$XCFW/Info.plist" || die "xcframework Info.plist does not declare DebugSymbolsPath"
echo "ok: device dSYM matches binary ($DEVICE_UUID) and is declared in Info.plist"

echo "Checking exported symbols of simulator slice (nm is slow, timeout ${NM_TIMEOUT_SECONDS}s)..."
EXPORTED="$WORK/exported-symbols.txt"
perl -e 'alarm shift; exec @ARGV' "$NM_TIMEOUT_SECONDS" nm -gU "$SIM_SLICE/UnityFramework" \
  | awk 'NF >= 3 { print $3 }' | sort -u > "$EXPORTED" || die "nm failed or timed out"
EXPECTED="$WORK/expected-symbols.txt"
grep '^_' "$SIM_DIR/Libraries/il2cpp-symbols.txt" | sort -u > "$EXPECTED"
MISSING="$(comm -23 "$EXPECTED" "$EXPORTED")"
[ -z "$MISSING" ] || die "symbols not exported by simulator slice:"$'\n'"$MISSING"
echo "ok: all $(wc -l < "$EXPECTED" | tr -d ' ') symbols of il2cpp-symbols.txt (incl. 4 ObjC) are exported"

step "Signing (device framework: $DEV_SIGN_IDENTITY, xcframework: $SIGN_IDENTITY)"
codesign --force --sign "$DEV_SIGN_IDENTITY" --timestamp=none "$DEVICE_SLICE"
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --deep "$XCFW"
codesign --verify --deep --strict "$XCFW" || die "codesign verify failed"

step "Zipping and checksum"
ditto -c -k --sequesterRsrc --keepParent "$XCFW" "$ZIP"
CHECKSUM="$(swift package compute-checksum "$ZIP")"

echo
echo "xcframework: $XCFW"
echo "zip:         $ZIP ($(du -h "$ZIP" | cut -f1))"
echo "checksum:    $CHECKSUM"
