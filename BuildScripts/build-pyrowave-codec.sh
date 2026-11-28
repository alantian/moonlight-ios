#!/bin/bash
set -euo pipefail

qt="$1"
output="$2"
codec="$qt/pyrowave/pyrowave"
granite="$codec/Granite"
jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf 4)"

compile() {
    local path="$1"
    local object="$objects/${path##*/}.o"
    case "$path" in
        */lz4.c)
            "$clang" -x c -target "$target" -isysroot "$sysroot" -O2 -c "$path" -o "$object"
            ;;
        *)
            # Keep volk's Vulkan pointers in a C++ namespace so they cannot
            # collide with the entry points from the static MoltenVK library.
            "$clang" -x c++ -std=c++17 -target "$target" -isysroot "$sysroot" \
                -O2 -DNDEBUG -DVOLK_NAMESPACE -DGRANITE_SHIPPING -DGRANITE_RENDERDOC_CAPTURE \
                -DPYROWAVE_PRECISION=1 -fvisibility=hidden -fvisibility-inlines-hidden \
                ${architecture_flags[@]+"${architecture_flags[@]}"} \
                -I"$codec" -I"$codec/shaders" -I"$granite/video" -I"$granite/vulkan" -I"$granite/util" \
                -I"$granite/math" -I"$granite/application/global" -I"$granite/third_party/volk" \
                -I"$granite/third_party/renderdoc" -I"$granite/third_party/khronos/vulkan-headers/include" \
                -I"$qt/pyrowave/compression" -I"$qt/third-party/lz4" \
                -c "$path" -o "$object"
            ;;
    esac
}

for sdk in appletvos appletvsimulator; do
    libdir="$output/$sdk"
    if [[ -s "$libdir/libpyrowave.a" && "$libdir/libpyrowave.a" -nt "$0" && \
          "$libdir/libpyrowave.a" -nt "$qt/pyrowave/pyrowave.pri" ]]; then
        continue
    fi
    mkdir -p "$libdir"
    scratch="$(mktemp -d "$libdir/codec.XXXXXX")"
    trap 'rm -rf "$scratch"' EXIT
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    clang="$(xcrun --sdk "$sdk" --find clang++)"
    architectures=(arm64)
    suffix=""
    if [[ "$sdk" == appletvsimulator ]]; then
        suffix="-simulator"
        architectures+=(x86_64)
    fi
    for arch in "${architectures[@]}"; do
        target="$arch-apple-tvos15.0$suffix"
        architecture_flags=()
        if [[ "$arch" == x86_64 ]]; then
            architecture_flags+=(-msse4.1)
        fi
        objects="$scratch/$arch"
        mkdir "$objects"
        pids=()
        while IFS= read -r path; do
            compile "$path" &
            pids+=("$!")
            if [[ ${#pids[@]} -ge "$jobs" ]]; then
                for pid in "${pids[@]}"; do wait "$pid"; done
                pids=()
            fi
        done < <(
            # Use the same standalone codec source list as Moonlight Qt.
            awk '/^SOURCES \+= / { in_sources=1; next } in_sources && NF == 0 { exit } in_sources { print $1 }' \
                "$qt/pyrowave/pyrowave.pri" |
                sed -e "s|^\\\$\\\$PW_DIR/|$codec/|" \
                    -e "s|^\\\$\\\$GRANITE_DIR/|$granite/|" \
                    -e "s|^\\\$\\\$PWD/|$qt/pyrowave/|"
            printf '%s\n' \
                "$qt/pyrowave/compression/pyrowavecompression.cpp" \
                "$qt/app/streaming/video/pyrowave/pyrowaveframing.cpp" \
                "$qt/third-party/lz4/lz4.c"
        )
        for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid"; done
        xcrun libtool -static -o "$scratch/$arch.a" "$objects"/*.o
    done
    xcrun lipo -create "$scratch"/*.a -output "$scratch/libpyrowave.a"
    mv "$scratch/libpyrowave.a" "$libdir/libpyrowave.a"
    rm -rf "$scratch"
    trap - EXIT
done
