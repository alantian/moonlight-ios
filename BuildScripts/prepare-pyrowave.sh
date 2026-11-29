#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
deps="$root/Build/PyroWave"
# Keep PyroWave aligned with PYROWAVE_BITSTREAM_ID in the moonlight-common-c submodule.
pyrowave_revision=186f0393b77f7755953b5ecde994bb1cec2e4155
# The native Metal decoder comes from newer upstream: the bitstream was frozen as v1 and this
# revision decodes 186f0393 streams bit-identically (see ThirdParty/PyroWave/metal/README.md).
pyrowave_metal_revision=a32b05e03d70826b19d4d11ff74fe166ed74371b
granite_revision=b6cffd5ce81f540f0855e6778428483e14763d9b
volk_revision=47cddf7ed97b94118a08aacb548a411188e016cc
vulkan_headers_revision=6802bb4733b63ed5efd3adb308a6c885ef180ea1
moltenvk_version=v1.4.2
moltenvk_sha256=562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276

# Usage: prepare-pyrowave.sh [path/to/static/MoltenVK.xcframework]
# Env: PYROWAVE_SDKS - SDKs to build for (default: appletvos appletvsimulator iphoneos iphonesimulator).
# Idempotent and cached under Build/PyroWave: re-runs only redo what changed, so the
# Xcode "Prepare PyroWave" build phase runs it on every build. Produces
# Build/PyroWave/<sdk>/libpyrowave.a (Vulkan codec), Build/PyroWave/<sdk>/libpyrowave-metal.a
# (the same revision's native Metal decoder, see ThirdParty/PyroWave/metal/README.md) and
# Build/PyroWave/<sdk>/libMoltenVK.a.
if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [path/to/static/MoltenVK.xcframework]" >&2
    exit 2
fi
read -r -a sdks <<< "${PYROWAVE_SDKS:-appletvos appletvsimulator iphoneos iphonesimulator}"

mkdir -p "$deps"
codec="$deps/source"
patches=("$root/ThirdParty/PyroWave/patches/"*.patch)
metal="$root/ThirdParty/PyroWave/metal"
metal_patches=("$metal/patches/"*.patch)
metal_files=("$metal/pyrowave_decoder_backend.h" "$metal/pyrowave_apple5_msl.h"
             "$metal/pyrowave_metal_bridge.h" "$metal/pyrowave_metal_bridge.mm")
source_key="$(cat "$root/BuildScripts/prepare-pyrowave.sh" "${patches[@]}" "${metal_patches[@]}" "${metal_files[@]}" |
              shasum -a 256 | cut -d ' ' -f 1)"

unpack_source() {
    local repo="$1" revision="$2" checksum="$3" destination="$4"
    local name="${repo##*/}-$revision.tar.gz"
    local archive="$deps/$name"
    if [[ ! -f "$archive" ]]; then
        archive="$archive_dir/$name"
        curl --fail --location --retry 2 "https://codeload.github.com/$repo/tar.gz/$revision" --output "$archive"
    fi
    printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 --check
    mkdir -p "$destination"
    tar -xzf "$archive" --strip-components 1 -C "$destination"
    if [[ "$archive" != "$deps/$name" ]]; then
        mv "$archive" "$deps/$name"
    fi
}

if [[ ! -f "$codec/.prepared" || "$(cat "$codec/.prepared")" != "$source_key" ]]; then
    archive_dir="$(mktemp -d "$deps/source.XXXXXX")"
    trap 'rm -rf "$archive_dir"' EXIT
    source_tree="$archive_dir/source"
    unpack_source Themaister/pyrowave "$pyrowave_revision" 97c30baed03a13f505f645276c737a6e36cfa43fe272d5b1b52bc358dc4cf6c5 "$source_tree"
    unpack_source Themaister/Granite "$granite_revision" 52771877be6f00bff741fef3e8c0835721b2d8f045a53d2e5219187ec3863da1 "$source_tree/Granite"
    unpack_source zeux/volk "$volk_revision" ed771f9132ea077af0abc74d29f415a81f181f83c3ac5e0f67b2f2149976fe2d "$source_tree/Granite/third_party/volk"
    unpack_source KhronosGroup/Vulkan-Headers "$vulkan_headers_revision" 9044fbb356160e43201dc2094acb44c8a906722a63a35f48fc0f051579db9bb6 "$source_tree/Granite/third_party/khronos/vulkan-headers"
    for codec_patch in "${patches[@]}"; do
        GIT_CEILING_DIRECTORIES="$archive_dir" git -C "$source_tree" apply --whitespace=nowarn "$codec_patch"
    done
    # Native Metal decoder: upstream's metal/ port at pyrowave_metal_revision plus the Apple5 (A12) decoder.
    unpack_source Themaister/pyrowave "$pyrowave_metal_revision" 38245f2e76c6656907d39cd50b13dcb3d73ea8cc174eb28b6b38d7106db3e2f8 "$archive_dir/metal-source"
    rm -rf "$source_tree/metal"
    mv "$archive_dir/metal-source/metal" "$source_tree/metal"
    cp "$metal/pyrowave_decoder_backend.h" "$metal/pyrowave_metal_bridge.h" "$metal/pyrowave_metal_bridge.mm" "$source_tree/metal/"
    cp "$metal/pyrowave_apple5_msl.h" "$source_tree/metal/shaders/"
    for codec_patch in "${metal_patches[@]}"; do
        GIT_CEILING_DIRECTORIES="$archive_dir" git -C "$source_tree" apply --whitespace=nowarn --directory=metal "$codec_patch"
    done
    printf '%s\n' "$source_key" > "$source_tree/.prepared"
    if [[ -e "$codec" ]]; then
        mv "$codec" "$archive_dir/previous"
    fi
    mv "$source_tree" "$codec"
    rm -rf "$archive_dir"
    trap - EXIT
fi

"$root/BuildScripts/build-pyrowave-codec.sh" "$codec" "$deps" "${sdks[@]}"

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
