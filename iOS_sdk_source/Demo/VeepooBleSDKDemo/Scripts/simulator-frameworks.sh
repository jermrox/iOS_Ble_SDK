#!/bin/sh
#
# The vendored Veepoo frameworks ship device slices only (arm64/armv7, platform
# iOS), so a simulator build cannot use them as-is. Device arm64 and simulator
# arm64 share an ABI, so this derives simulator-usable copies under
# build-support/SimulatorFrameworks and lets FRAMEWORK_SEARCH_PATHS prefer them
# for iphonesimulator builds. The vendored frameworks are never modified and
# device builds do not run this script.
#
# Dylibs      -- vtool rewrites the Mach-O platform to iOS-Simulator.
# Static libs -- vtool cannot (objects lack room for the larger load command),
#                so retarget-static-archive.py rewrites their members.
# VeepooBleSDK also needs a matching .swiftinterface name, or Swift reports
#                "could not find module for target arm64-apple-ios-simulator".
#
# Usage: simulator-frameworks.sh prepare   build the retargeted copies
#        simulator-frameworks.sh embed     swap them into the built .app
#
set -e

DYLIBS="ZipZap JLDialUnit GRDFUSDK ABParTool"
STATIC_LIBS="VeepooBleSDK JL_BLEKit DFUnits"
VENDOR_DIR="$SRCROOT/VeepooBleSDKDemo"
SIM_DIR="$SRCROOT/build-support/SimulatorFrameworks"

[ "$PLATFORM_NAME" = "iphonesimulator" ] || exit 0

# Copy the framework and leave the arm64 slice alone at $dst/$name.
stage_arm64_slice() {
    src="$1"; dst="$2"; name="$3"
    rm -rf "$dst"
    cp -R "$src" "$dst"
    if lipo -info "$src/$name" | grep -q '^Non-fat'; then
        cp "$src/$name" "$dst/$name"
    else
        lipo "$src/$name" -thin arm64 -output "$dst/$name.thin"
        mv "$dst/$name.thin" "$dst/$name"
    fi
}

# Rebuild when the vendored framework or this tooling is newer than our copy.
needs_rebuild() {
    [ ! -f "$2/$3" ] && return 0
    [ "$1/$3" -nt "$2/$3" ] && return 0
    for tool in "$SRCROOT/Scripts/simulator-frameworks.sh" \
                "$SRCROOT/Scripts/retarget-static-archive.py"; do
        [ "$tool" -nt "$2/$3" ] && return 0
    done
    return 1
}

prepare() {
    mkdir -p "$SIM_DIR"

    for name in $DYLIBS; do
        src="$VENDOR_DIR/$name.framework"; dst="$SIM_DIR/$name.framework"
        needs_rebuild "$src" "$dst" "$name" || continue
        echo "note: retargeting $name.framework (dylib) for iOS Simulator"
        stage_arm64_slice "$src" "$dst" "$name"
        vtool -arch arm64 -set-build-version 7 \
              "$IPHONEOS_DEPLOYMENT_TARGET" "$SDK_VERSION" \
              -replace -output "$dst/$name" "$dst/$name"
        # vtool invalidates the signature and arm64 needs at least an ad-hoc one.
        codesign --force --sign - "$dst" >/dev/null 2>&1 || true
    done

    for name in $STATIC_LIBS; do
        src="$VENDOR_DIR/$name.framework"; dst="$SIM_DIR/$name.framework"
        needs_rebuild "$src" "$dst" "$name" || continue
        echo "note: retargeting $name.framework (static) for iOS Simulator"
        stage_arm64_slice "$src" "$dst" "$name"
        "$SRCROOT/Scripts/retarget-static-archive.py" "$dst/$name" \
            "arm64-apple-ios$IPHONEOS_DEPLOYMENT_TARGET-simulator" "$SDKROOT"
    done

    swiftmodule="$SIM_DIR/VeepooBleSDK.framework/Modules/VeepooBleSDK.swiftmodule"
    if [ -d "$swiftmodule" ]; then
        for ext in swiftinterface private.swiftinterface; do
            device="$swiftmodule/arm64-apple-ios.$ext"
            [ -f "$device" ] || continue
            sed 's/-target arm64-apple-ios\([0-9.]*\) /-target arm64-apple-ios\1-simulator /' \
                "$device" > "$swiftmodule/arm64-apple-ios-simulator.$ext"
        done
        [ -f "$swiftmodule/arm64-apple-ios.swiftdoc" ] && \
            cp "$swiftmodule/arm64-apple-ios.swiftdoc" \
               "$swiftmodule/arm64-apple-ios-simulator.swiftdoc"
    fi
}

# Embed Frameworks copies the untouched device frameworks into the bundle, so
# replace those binaries with the retargeted ones once it has run.
embed() {
    frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
    for name in $DYLIBS; do
        embedded="$frameworks/$name.framework"
        [ -d "$embedded" ] || continue
        cp "$SIM_DIR/$name.framework/$name" "$embedded/$name"
        codesign --force --sign - "$embedded" >/dev/null 2>&1 || true
    done
}

case "$1" in
    prepare) prepare ;;
    embed)   embed ;;
    *) echo "error: expected 'prepare' or 'embed'" >&2; exit 1 ;;
esac
