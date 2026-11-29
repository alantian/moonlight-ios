#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
deps="$root/Build/PyroWave"
# The PyroWave codec (pin, patches, committed source tree), the framing/policy core and the
# Apple build glue come from the shared stack in the ThirdParty/moonlight-pyrowave submodule
# (alantian/moonlight-pyrowave; see its README and codec/VENDOR.txt). Only iOS-only pieces stay
# here: the MoltenVK pin, the Apple5 decoder and the Metal bridge (ThirdParty/PyroWave/metal).
shared="$root/ThirdParty/moonlight-pyrowave"
moltenvk_version=v1.4.2
moltenvk_sha256=562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276

# Usage: prepare-pyrowave.sh [path/to/static/MoltenVK.xcframework]
# Env: PYROWAVE_SDKS - SDKs to build for (default: appletvos appletvsimulator iphoneos iphonesimulator).
# Idempotent and cached under Build/PyroWave: re-runs only redo what changed, so the
# Xcode "Prepare PyroWave" build phase runs it on every build. Produces
# Build/PyroWave/<sdk>/libpyrowave.a (Vulkan codec + shared framing/LZ4 core),
# Build/PyroWave/<sdk>/libpyrowave-metal.a (native Metal decoder with the Apple5 path, only
# pwmtl_* exported, see ThirdParty/PyroWave/metal/README.md), Build/PyroWave/metal (its headers)
# and Build/PyroWave/<sdk>/libMoltenVK.a.
if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [path/to/static/MoltenVK.xcframework]" >&2
    exit 2
fi
read -r -a sdks <<< "${PYROWAVE_SDKS:-appletvos appletvsimulator iphoneos iphonesimulator}"

if [[ ! -x "$shared/build/xcode-run-script.sh" ]]; then
    echo "error: $shared is missing; run: git submodule update --init --recursive" >&2
    exit 1
fi
mkdir -p "$deps"
# Sources from older versions of this script (downloaded and patched here) are unused now.
rm -rf "$deps/source" "$deps"/*.tar.gz

metal="$root/ThirdParty/PyroWave/metal"
"$shared/build/xcode-run-script.sh" --out "$deps" --metal \
    --metal-file "$metal/pyrowave_decoder_backend.h" \
    --metal-file "$metal/pyrowave_metal_bridge.h" \
    --metal-file "$metal/pyrowave_metal_bridge.mm" \
    --metal-file "$metal/pyrowave_apple5_msl.h:shaders/" \
    --metal-patch "$metal/patches/0001-apple5-portable-decoder.patch" \
    --metal-exports pwmtl_ \
    "${sdks[@]}"

framework="$deps/MoltenVK.xcframework"
if [[ $# -eq 1 ]]; then
    framework_source="$(cd "$1" && pwd)"
elif [[ ! -f "$framework/Info.plist" ]]; then
    archive_dir="$(mktemp -d "$deps/moltenvk.XXXXXX")"
    trap 'rm -rf "$archive_dir"' EXIT
    archive="$archive_dir/MoltenVK-all.tar"
    curl --fail --location --retry 2 \
        "https://github.com/KhronosGroup/MoltenVK/releases/download/$moltenvk_version/MoltenVK-all.tar" \
        --output "$archive"
    printf '%s  %s\n' "$moltenvk_sha256" "$archive" | shasum -a 256 --check
    framework_path=MoltenVK/MoltenVK/static/MoltenVK.xcframework
    tar -xf "$archive" -C "$archive_dir" "$framework_path"
    framework_source="$archive_dir/$framework_path"
else
    framework_source="$framework"
fi
test -f "$framework_source/Info.plist"
if [[ "$framework_source" != "$framework" ]]; then
    # copy next to the target and move it into place, so an interrupted copy is never mistaken
    # for a complete cached framework (the cache check above only looks for Info.plist)
    rm -rf "$framework.tmp.$$"
    ditto "$framework_source" "$framework.tmp.$$"
    rm -rf "$framework"
    mv "$framework.tmp.$$" "$framework"
fi

# Link the static MoltenVK slice directly (OTHER_LDFLAGS), so Xcode doesn't need the
# downloaded xcframework when it plans the build.
for sdk in "${sdks[@]}"; do
    case "$sdk" in
        appletvos) slice=tvos-arm64_arm64e ;;
        appletvsimulator) slice=tvos-arm64_x86_64-simulator ;;
        iphoneos) slice=ios-arm64 ;;
        iphonesimulator) slice=ios-arm64_x86_64-simulator ;;
        *) echo "Unsupported SDK: $sdk" >&2; exit 2 ;;
    esac
    test -f "$framework/$slice/libMoltenVK.a"
    if [[ ! "$deps/$sdk/libMoltenVK.a" -nt "$framework/$slice/libMoltenVK.a" ]]; then
        mkdir -p "$deps/$sdk"
        cp "$framework/$slice/libMoltenVK.a" "$deps/$sdk/libMoltenVK.a.tmp"
        mv "$deps/$sdk/libMoltenVK.a.tmp" "$deps/$sdk/libMoltenVK.a"
    fi
done
