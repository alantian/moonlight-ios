// PyroWave decoder backends behind PyroWaveRenderer (C++ only).
// - Native Metal (PyroWaveMetalDecoder.mm): PyroWave's own Metal decoder at the pinned
//   bitstream revision, GPU-only (no readback), 8/10-bit, 4:2:0/4:4:4. Default.
// - Vulkan via MoltenVK (PyroWaveRenderer.mm): CPU readback into NV12, 8-bit 4:2:0 only.
//   Fallback when the Metal decoder is unavailable.
// Same design as our macOS Qt client (see ThirdParty/PyroWave/metal/README.md).
#pragma once

#include <CoreVideo/CoreVideo.h>

#include <cstddef>
#include <memory>

class PyroWaveBackend {
public:
    virtual ~PyroWaveBackend() = default;
    // Short backend id for logs, e.g. "metal-native-apple7".
    virtual const char* name() const = 0;
    virtual void clear() = 0;
    virtual bool pushPacket(const void* data, size_t size) = 0;
    // partial: decode even though packets are missing (coarse level intact)
    virtual bool isReady(bool partial) = 0;
    // Decodes the pushed packets into a new IOSurface-backed pixel buffer (+1 reference;
    // 4:2:0 or 4:4:4 biplanar, 8 or 10 bits) and returns once it is fully written, or nullptr.
    virtual CVPixelBufferRef decode() = 0;
};

class PyroWaveMetalDevice;

// The shared Metal decoder device (compiles the decode pipelines), or nullptr when this
// GPU can't run it (needs the Apple5 family, e.g. A12, or later).
std::shared_ptr<PyroWaveMetalDevice> PyroWaveMetalCreateDevice();
// VIDEO_FORMAT_PYROWAVE* whose output buffers this device/OS can produce (probed at creation)
int PyroWaveMetalSupportedFormats(const std::shared_ptr<PyroWaveMetalDevice>& device);
const char* PyroWaveMetalDeviceName(const std::shared_ptr<PyroWaveMetalDevice>& device);
// A decoder for one stream geometry and format, or nullptr.
std::unique_ptr<PyroWaveBackend> PyroWaveMetalCreateBackend(const std::shared_ptr<PyroWaveMetalDevice>& device,
                                                            int width, int height, bool chroma444, bool tenBit);
