#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
deps="$root/Build/PyroWave"
# Keep PyroWave aligned with the bitstream ID in moonlight-common-c.
pyrowave_revision=186f0393b77f7755953b5ecde994bb1cec2e4155
granite_revision=b6cffd5ce81f540f0855e6778428483e14763d9b
volk_revision=47cddf7ed97b94118a08aacb548a411188e016cc
vulkan_headers_revision=6802bb4733b63ed5efd3adb308a6c885ef180ea1
common_revision=0577df88362d2cb756732c3968e36ed1414a6c88
moltenvk_version=v1.4.2
moltenvk_sha256=562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276

if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [path/to/static/MoltenVK.xcframework]" >&2
    exit 2
fi

mkdir -p "$deps"
codec="$deps/source"
patches=("$root/ThirdParty/PyroWave/patches/"*.patch)
source_key="$(cat "$root/BuildScripts/prepare-pyrowave-tvos.sh" "${patches[@]}" | shasum -a 256 | cut -d ' ' -f 1)"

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
    printf '%s\n' "$source_key" > "$source_tree/.prepared"
    if [[ -e "$codec" ]]; then
        mv "$codec" "$archive_dir/previous"
    fi
    mv "$source_tree" "$codec"
    rm -rf "$archive_dir"
    trap - EXIT
fi

"$root/BuildScripts/build-pyrowave-codec.sh" "$codec" "$deps"

common="$deps/common"
if [[ ! -f "$common/src/Limelight.h" || ! -f "$common/enet/include/enet/enet.h" || ! -f "$common/nanors/rs.h" ]]; then
    git init "$common"
    git -C "$common" fetch --depth 1 https://github.com/Nonary/moonlight-common-c.git "$common_revision"
    git -C "$common" checkout --detach FETCH_HEAD
    git -C "$common" submodule update --init --recursive --depth 1
fi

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
    ditto "$framework_source" "$framework"
fi
