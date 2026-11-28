#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
deps="$root/Build/PyroWave"
qt_revision=41784d6c09c79f0cf03aea57dcb3a7262916f47e
common_revision=0577df88362d2cb756732c3968e36ed1414a6c88
moltenvk_version=v1.4.2
moltenvk_sha256=562a15a29bc358446a56a4091c5f7e08f604184187c1d34f712148b61ef17276

if [[ $# -gt 1 ]]; then
    echo "Usage: $0 [path/to/static/MoltenVK.xcframework]" >&2
    exit 2
fi

mkdir -p "$deps"
qt="$deps/qt"
if [[ ! -f "$qt/pyrowave/pyrowave.pri" ]]; then
    qt_source="$root/../moonlight-qt"
    if ! git -C "$qt_source" cat-file -e "$qt_revision^{commit}" 2>/dev/null; then
        qt_source="$deps/moonlight-qt.git"
        git init --bare "$qt_source"
        git -C "$qt_source" fetch --depth 1 https://github.com/Nonary/moonlight-qt.git "$qt_revision"
    fi
    archive_dir="$(mktemp -d "$deps/qt.XXXXXX")"
    trap 'rm -rf "$archive_dir"' EXIT
    git -C "$qt_source" archive "$qt_revision" pyrowave third-party/lz4 \
        app/streaming/video/pyrowave/pyrowaveframing.cpp \
        app/streaming/video/pyrowave/pyrowaveframing.h | tar -xf - -C "$archive_dir"
    mv "$archive_dir" "$qt"
    trap - EXIT
fi

"$root/BuildScripts/build-pyrowave-codec.sh" "$qt" "$deps"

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
