#!/bin/bash
set -euo pipefail

codec="$1"
output="$2"
shift 2
sdks=("$@")
if [[ ${#sdks[@]} -eq 0 ]]; then
    sdks=(appletvos appletvsimulator)
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
framing="$root/Limelight/Stream/pyrowaveframing"
granite="$codec/Granite"
jobs="$(sysctl -n hw.ncpu 2>/dev/null || printf 4)"


sources=(
    "$codec/pyrowave_c.cpp"
    "$codec/pyrowave_common.cpp"
    "$codec/pyrowave_decoder.cpp"
    "$codec/pyrowave_encoder.cpp"
    "$granite/video/scaler.cpp"
    "$granite/third_party/volk/volk.c"
    "$granite/math/aabb.cpp"
    "$granite/math/frustum.cpp"
    "$granite/math/interpolation.cpp"
    "$granite/math/math.cpp"
    "$granite/math/muglm/muglm.cpp"
    "$granite/math/transforms.cpp"
    "$granite/util/aligned_alloc.cpp"
    "$granite/util/arena_allocator.cpp"
    "$granite/util/cli_parser.cpp"
    "$granite/util/dynamic_library.cpp"
    "$granite/util/environment.cpp"
    "$granite/util/logging.cpp"
    "$granite/util/message_queue.cpp"
    "$granite/util/slab_allocator.cpp"
    "$granite/util/string_helpers.cpp"
    "$granite/util/thread_id.cpp"
    "$granite/util/thread_name.cpp"
    "$granite/util/thread_priority.cpp"
    "$granite/util/timeline_trace_file.cpp"
    "$granite/util/timer.cpp"
    "$granite/vulkan/breadcrumbs.cpp"
    "$granite/vulkan/buffer.cpp"
    "$granite/vulkan/buffer_pool.cpp"
    "$granite/vulkan/command_buffer.cpp"
    "$granite/vulkan/command_pool.cpp"
    "$granite/vulkan/context.cpp"
    "$granite/vulkan/cookie.cpp"
    "$granite/vulkan/descriptor_set.cpp"
    "$granite/vulkan/device.cpp"
    "$granite/vulkan/event_manager.cpp"
    "$granite/vulkan/fence.cpp"
    "$granite/vulkan/fence_manager.cpp"
    "$granite/vulkan/image.cpp"
    "$granite/vulkan/indirect_layout.cpp"
    "$granite/vulkan/memory_allocator.cpp"
    "$granite/vulkan/pipeline_cache.cpp"
    "$granite/vulkan/pipeline_event.cpp"
    "$granite/vulkan/query_pool.cpp"
    "$granite/vulkan/render_pass.cpp"
    "$granite/vulkan/renderdoc_capture.cpp"
    "$granite/vulkan/rtas.cpp"
    "$granite/vulkan/sampler.cpp"
    "$granite/vulkan/semaphore.cpp"
    "$granite/vulkan/semaphore_manager.cpp"
    "$granite/vulkan/shader.cpp"
    "$granite/vulkan/texture/texture_format.cpp"
    "$granite/vulkan/wsi.cpp"
    "$granite/vulkan/wsi_pacer.cpp"
    "$framing.cpp"
)

# Native Metal decoder (PyroWave's metal/ port at the same revision, plus our bridge).
metal_sources=(
    "$codec/metal/pyrowave_common.mm"
    "$codec/metal/pyrowave_decoder.mm"
    "$codec/metal/pyrowave_encoder.mm"
    "$codec/metal/pyrowave_bitstream.cpp"
    "$codec/metal/pyrowave_metal_bridge.mm"
)

compile() {
    local source_file="$1"
    local object="$objects/${source_file##*/}.o"
    # Namespace volk's Vulkan pointers to avoid colliding with MoltenVK.
    "$clang" -x c++ -std=c++17 -target "$target" -isysroot "$sysroot" \
        -O2 -DNDEBUG -DVOLK_NAMESPACE -DGRANITE_SHIPPING -DGRANITE_RENDERDOC_CAPTURE \
        -DPYROWAVE_PRECISION=1 -fvisibility=hidden -fvisibility-inlines-hidden \
        ${architecture_flags[@]+"${architecture_flags[@]}"} \
        -I"$codec" -I"$codec/shaders" -I"$granite/video" -I"$granite/vulkan" -I"$granite/util" \
        -I"$granite/math" -I"$granite/application/global" -I"$granite/third_party/volk" \
        -I"$granite/third_party/renderdoc" -I"$granite/third_party/khronos/vulkan-headers/include" \
        -c "$source_file" -o "$object"
}

compile_metal() {
    local source_file="$1"
    local object="$metal_objects/${source_file##*/}.o"
    local language=objective-c++
    [[ "$source_file" == *.cpp ]] && language=c++
    # Hidden visibility: the pre-link below makes every symbol local except the
    # bridge's pwmtl_* entry points (PyroWave's C API names match the Vulkan codec's).
    "$clang" -x "$language" -std=c++17 -target "$target" -isysroot "$sysroot" \
        -O2 -DNDEBUG -fobjc-arc -fvisibility=hidden -fvisibility-inlines-hidden \
        -I"$codec/metal" -c "$source_file" -o "$object"
}

for sdk in "${sdks[@]}"; do
    libdir="$output/$sdk"
    if [[ -s "$libdir/libpyrowave.a" && "$libdir/libpyrowave.a" -nt "$0" && \
          "$libdir/libpyrowave.a" -nt "$codec/.prepared" &&
          "$libdir/libpyrowave.a" -nt "$framing.h" && "$libdir/libpyrowave.a" -nt "$framing.cpp" &&
          -s "$libdir/libpyrowave-metal.a" && "$libdir/libpyrowave-metal.a" -nt "$0" &&
          "$libdir/libpyrowave-metal.a" -nt "$codec/.prepared" ]]; then
        continue
    fi
    mkdir -p "$libdir"
    scratch="$(mktemp -d "$libdir/codec.XXXXXX")"
    trap 'rm -rf "$scratch"' EXIT
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    clang="$(xcrun --sdk "$sdk" --find clang++)"
    architectures=(arm64)
    suffix=""
    case "$sdk" in
        appletvos|appletvsimulator) os=tvos15.0 ;;
        iphoneos|iphonesimulator) os=ios15.0 ;;
        *) echo "Unsupported SDK: $sdk" >&2; exit 2 ;;
    esac
    if [[ "$sdk" == *simulator ]]; then
        suffix="-simulator"
        architectures+=(x86_64)
    fi
    for arch in "${architectures[@]}"; do
        target="$arch-apple-$os$suffix"
        architecture_flags=()
        if [[ "$arch" == x86_64 ]]; then
            architecture_flags+=(-msse4.1)
        fi
        objects="$scratch/$arch"
        mkdir "$objects"
        pids=()
        for source_file in "${sources[@]}"; do
            compile "$source_file" &
            pids+=("$!")
            if [[ ${#pids[@]} -ge "$jobs" ]]; then
                for pid in "${pids[@]}"; do wait "$pid"; done
                pids=()
            fi
        done
        for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid"; done
        xcrun libtool -static -o "$scratch/$arch.a" "$objects"/*.o

        metal_objects="$scratch/$arch-metal"
        mkdir "$metal_objects"
        pids=()
        for source_file in "${metal_sources[@]}"; do
            compile_metal "$source_file" &
            pids+=("$!")
        done
        for pid in "${pids[@]}"; do wait "$pid"; done
        # ld -r turns hidden (private extern) symbols into local ones.
        "$clang" -target "$target" -isysroot "$sysroot" -r -nostdlib \
            -o "$metal_objects/pyrowave-metal.o" "$metal_objects"/*.o
        xcrun libtool -static -o "$scratch/metal-$arch.lib" "$metal_objects/pyrowave-metal.o"
    done
    xcrun lipo -create "$scratch"/*.a -output "$scratch/libpyrowave.a"
    xcrun lipo -create "$scratch"/metal-*.lib -output "$scratch/libpyrowave-metal.a"
    # Both libraries are linked into the app: the Metal one may only export pwmtl_*.
    # Capture first so an nm failure stops the build (set -e) instead of passing the check.
    exported="$(xcrun nm -gU -j "$scratch/libpyrowave-metal.a")"
    leaked="$(printf '%s\n' "$exported" | grep -v -e '^_pwmtl_' -e ':$' -e '^$' | sort -u || true)"
    if [[ -n "$leaked" ]]; then
        echo "error: libpyrowave-metal.a exports symbols other than pwmtl_*:" >&2
        echo "$leaked" | head -20 >&2
        exit 1
    fi
    mv "$scratch/libpyrowave-metal.a" "$libdir/libpyrowave-metal.a"
    mv "$scratch/libpyrowave.a" "$libdir/libpyrowave.a"
    rm -rf "$scratch"
    trap - EXIT
done
