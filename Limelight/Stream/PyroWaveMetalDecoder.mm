// Native Metal PyroWave decode: upstream PyroWave's Metal decoder (a32b05e; decodes the
// Vibeshine 186f0393 bitstream, which upstream froze as v1; Apple5 portable dequantizer
// from JKGiova/moonlight-tvos-pyrowave) writes luma
// straight into the IOSurface of a biplanar CVPixelBuffer and chroma into private textures,
// which one compute pass interleaves into the CbCr plane. Nothing is read back to the CPU.
// 10-bit output is MSB-aligned ('x420'/'x444'): the decoder's normalized R16 values are the
// host's P010-style code values, so they are written unchanged.
#import <Metal/Metal.h>
#import <CoreVideo/CoreVideo.h>

#include <Limelight.h>

#include "PyroWaveBackend.h"
#include "pyrowave_metal_bridge.h"

namespace {
const char* kPackSource = R"MSL(
#include <metal_stdlib>
using namespace metal;
// Interleave the decoded Cb and Cr planes into the biplanar CbCr plane (any bit depth:
// values stay normalized, the destination format quantizes).
kernel void pyrowave_pack_cbcr(texture2d<float, access::read> cb [[texture(0)]],
                               texture2d<float, access::read> cr [[texture(1)]],
                               texture2d<float, access::write> cbcr [[texture(2)]],
                               uint2 p [[thread_position_in_grid]])
{
    if (p.x < cbcr.get_width() && p.y < cbcr.get_height())
        cbcr.write(float4(cb.read(p).r, cr.read(p).r, 0.0, 1.0), p);
}
)MSL";

void logMessage(void*, const char* message)
{
    Log(LOG_I, @"PyroWave Metal: %s", message);
}

OSType pixelFormatFor(bool chroma444, bool tenBit)
{
    return chroma444 ?
        (tenBit ? kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange) :
        (tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
}

CVPixelBufferPoolRef createPool(int width, int height, OSType format)
{
    NSDictionary* attributes = @{
        (__bridge NSString*)kCVPixelBufferWidthKey: @(width),
        (__bridge NSString*)kCVPixelBufferHeightKey: @(height),
        (__bridge NSString*)kCVPixelBufferPixelFormatTypeKey: @(format),
        (__bridge NSString*)kCVPixelBufferMetalCompatibilityKey: @YES,
        (__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    CVPixelBufferPoolRef pool = nullptr;
    return CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (__bridge CFDictionaryRef)attributes, &pool) == kCVReturnSuccess ? pool : nullptr;
}

// Wraps both planes as shader-writable textures (luma R8/R16, CbCr RG8/RG16).
bool wrapPlanes(CVMetalTextureCacheRef cache, CVPixelBufferRef pixelBuffer, int width, int height,
                int chromaWidth, int chromaHeight, bool tenBit, CVMetalTextureRef* luma, CVMetalTextureRef* cbcr)
{
    NSDictionary* usage = @{ (__bridge NSString*)kCVMetalTextureUsage: @(MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite) };
    return CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pixelBuffer, (__bridge CFDictionaryRef)usage,
                                                     tenBit ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm,
                                                     width, height, 0, luma) == kCVReturnSuccess &&
           CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pixelBuffer, (__bridge CFDictionaryRef)usage,
                                                     tenBit ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm,
                                                     chromaWidth, chromaHeight, 1, cbcr) == kCVReturnSuccess;
}

// Can this OS allocate the output format and wrap its planes for writing? (small probe)
bool outputFormatUsable(id<MTLDevice> mtl, bool chroma444, bool tenBit)
{
    constexpr int size = 64;
    const int chromaSize = chroma444 ? size : size / 2;
    CVPixelBufferPoolRef pool = createPool(size, size, pixelFormatFor(chroma444, tenBit));
    CVMetalTextureCacheRef cache = nullptr;
    CVPixelBufferRef pixelBuffer = nullptr;
    CVMetalTextureRef luma = nullptr, cbcr = nullptr;
    const bool usable = pool &&
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, mtl, nullptr, &cache) == kCVReturnSuccess &&
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess &&
        wrapPlanes(cache, pixelBuffer, size, size, chromaSize, chromaSize, tenBit, &luma, &cbcr);
    if (luma) CFRelease(luma);
    if (cbcr) CFRelease(cbcr);
    if (pixelBuffer) CVPixelBufferRelease(pixelBuffer);
    if (cache) CFRelease(cache);
    if (pool) CVPixelBufferPoolRelease(pool);
    return usable;
}
}

class PyroWaveMetalDevice {
public:
    id<MTLDevice> mtl;
    id<MTLCommandQueue> queue;
    id<MTLComputePipelineState> pack;
    pyrowave_device device = nullptr;
    // VIDEO_FORMAT_PYROWAVE* whose output buffers were verified on this device
    int formats = VIDEO_FORMAT_PYROWAVE;

    ~PyroWaveMetalDevice()
    {
        if (device) pwmtl_device_destroy(device);
    }

    bool initialize()
    {
        mtl = MTLCreateSystemDefaultDevice();
        if (!mtl || !pwmtl_decoder_is_candidate((__bridge void*)mtl)) {
            Log(LOG_I, @"PyroWave Metal decoder unsupported on this GPU (needs Apple5 or later)");
            return false;
        }
        pyrowave_device_create_info info {};
        info.mtl_device = (__bridge void*)mtl;
        info.message_callback = logMessage;
        const pyrowave_result result = pwmtl_decoder_device_create(&info, &device);
        if (result != PYROWAVE_SUCCESS) {
            Log(LOG_W, @"PyroWave Metal decoder device creation failed: %s", pwmtl_result_to_string(result));
            return false;
        }
        queue = [mtl newCommandQueue];
        NSError* error = nil;
        id<MTLLibrary> library = [mtl newLibraryWithSource:@(kPackSource) options:nil error:&error];
        id<MTLFunction> function = [library newFunctionWithName:@"pyrowave_pack_cbcr"];
        pack = function ? [mtl newComputePipelineStateWithFunction:function error:&error] : nil;
        if (!queue || !pack) {
            Log(LOG_W, @"PyroWave Metal output pipeline unavailable: %@", error);
            return false;
        }
        // Only advertise what can be presented; 8-bit 4:2:0 also has the Vulkan fallback.
        if (outputFormatUsable(mtl, true, false)) formats |= VIDEO_FORMAT_PYROWAVE_444;
        if (outputFormatUsable(mtl, false, true)) formats |= VIDEO_FORMAT_PYROWAVE_HDR10;
        if (outputFormatUsable(mtl, true, true)) formats |= VIDEO_FORMAT_PYROWAVE_HDR10_444;
        if (formats != (VIDEO_FORMAT_PYROWAVE | VIDEO_FORMAT_PYROWAVE_444 | VIDEO_FORMAT_PYROWAVE_HDR10 | VIDEO_FORMAT_PYROWAVE_HDR10_444)) {
            Log(LOG_W, @"PyroWave Metal output formats limited to 0x%x on this OS", formats);
        }
        return true;
    }
};

namespace {
class MetalBackend final : public PyroWaveBackend {
public:
    MetalBackend(std::shared_ptr<PyroWaveMetalDevice> device) : m_Device(std::move(device)) {}

    ~MetalBackend() override
    {
        if (m_Decoder) pwmtl_decoder_destroy(m_Decoder);
        if (m_TextureCache) CFRelease(m_TextureCache);
        if (m_Pool) CVPixelBufferPoolRelease(m_Pool);
    }

    bool initialize(int width, int height, bool chroma444, bool tenBit)
    {
        if (width <= 0 || height <= 0 || (!chroma444 && (width % 2 || height % 2))) return false;
        m_Width = width;
        m_Height = height;
        m_ChromaWidth = chroma444 ? width : width / 2;
        m_ChromaHeight = chroma444 ? height : height / 2;
        m_TenBit = tenBit;

        pyrowave_decoder_create_info info {};
        info.device = m_Device->device;
        info.width = width;
        info.height = height;
        info.chroma = chroma444 ? PYROWAVE_CHROMA_SUBSAMPLING_444 : PYROWAVE_CHROMA_SUBSAMPLING_420;
        const pyrowave_result result = pwmtl_decoder_create(&info, &m_Decoder);
        if (result != PYROWAVE_SUCCESS) {
            Log(LOG_W, @"PyroWave Metal decoder creation failed: %s", pwmtl_result_to_string(result));
            return false;
        }

        MTLTextureDescriptor* chroma = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:tenBit ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm
                                                                                          width:m_ChromaWidth
                                                                                         height:m_ChromaHeight
                                                                                      mipmapped:NO];
        chroma.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        chroma.storageMode = MTLStorageModePrivate;
        m_Cb = [m_Device->mtl newTextureWithDescriptor:chroma];
        m_Cr = [m_Device->mtl newTextureWithDescriptor:chroma];
        if (!m_Cb || !m_Cr) return false;

        m_Pool = createPool(width, height, pixelFormatFor(chroma444, tenBit));
        if (!m_Pool ||
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, m_Device->mtl, nullptr, &m_TextureCache) != kCVReturnSuccess) {
            return false;
        }
        // Make sure this OS can wrap the format's planes as writable textures before
        // committing to the Metal path (else the renderer falls back).
        CVPixelBufferRef probe = createPixelBuffer();
        if (!probe) return false;
        CVMetalTextureRef luma = nullptr, cbcr = nullptr;
        const bool usable = wrap(probe, &luma, &cbcr);
        if (luma) CFRelease(luma);
        if (cbcr) CFRelease(cbcr);
        CVPixelBufferRelease(probe);
        return usable;
    }

    const char* name() const override { return pwmtl_backend_name(m_Device->device); }
    void clear() override { pwmtl_decoder_clear(m_Decoder); }

    bool pushPacket(const void* data, size_t size) override
    {
        return pwmtl_decoder_push_packet(m_Decoder, data, size) == PYROWAVE_SUCCESS;
    }

    bool isReady(bool partial) override
    {
        return partial ? pwmtl_decoder_decode_is_ready_with_sideband(m_Decoder, true, 0, 0.0f, nullptr, 0)
                       : pwmtl_decoder_decode_is_ready(m_Decoder, false);
    }

    CVPixelBufferRef decode() override
    {
        CVPixelBufferRef pixelBuffer = createPixelBuffer();
        if (!pixelBuffer) return nullptr;
        CVMetalTextureRef luma = nullptr, cbcr = nullptr;
        bool decoded = false;
        @autoreleasepool {
            id<MTLCommandBuffer> commands = wrap(pixelBuffer, &luma, &cbcr) ? [m_Device->queue commandBuffer] : nil;
            if (commands) {
                pyrowave_gpu_buffers planes {};
                planes.planes[0] = (__bridge void*)CVMetalTextureGetTexture(luma);
                planes.planes[1] = (__bridge void*)m_Cb;
                planes.planes[2] = (__bridge void*)m_Cr;
                if (pwmtl_decoder_decode_gpu_buffer(m_Decoder, (__bridge void*)commands, &planes) == PYROWAVE_SUCCESS) {
                    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
                    [encoder setComputePipelineState:m_Device->pack];
                    [encoder setTexture:m_Cb atIndex:0];
                    [encoder setTexture:m_Cr atIndex:1];
                    [encoder setTexture:CVMetalTextureGetTexture(cbcr) atIndex:2];
                    [encoder dispatchThreadgroups:MTLSizeMake((m_ChromaWidth + 15) / 16, (m_ChromaHeight + 15) / 16, 1)
                            threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
                    [encoder endEncoding];
                    [commands commit];
                    // The sample goes to AVFoundation as soon as this returns, so it must be complete.
                    // Waiting here keeps one frame in flight; the CPU never touches the pixels.
                    [commands waitUntilCompleted];
                    decoded = commands.status == MTLCommandBufferStatusCompleted;
                    if (!decoded) {
                        Log(LOG_W, @"PyroWave Metal decode failed: %@", commands.error);
                    }
                }
            }
        }
        if (luma) CFRelease(luma);
        if (cbcr) CFRelease(cbcr);
        // Don't let cached textures pin recycled pool surfaces (the pool is capped)
        CVMetalTextureCacheFlush(m_TextureCache, 0);
        if (!decoded) {
            CVPixelBufferRelease(pixelBuffer);
            return nullptr;
        }
        return pixelBuffer;
    }

private:
    CVPixelBufferRef createPixelBuffer()
    {
        // Bounded: the display layer holds a few buffers; never grow without limit.
        NSDictionary* limit = @{ (__bridge NSString*)kCVPixelBufferPoolAllocationThresholdKey: @6 };
        CVPixelBufferRef pixelBuffer = nullptr;
        CVReturn status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, m_Pool, (__bridge CFDictionaryRef)limit, &pixelBuffer);
        if (status == kCVReturnWouldExceedAllocationThreshold) {
            // Cached textures can keep recycled surfaces alive
            CVMetalTextureCacheFlush(m_TextureCache, 0);
            status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, m_Pool, (__bridge CFDictionaryRef)limit, &pixelBuffer);
        }
        return status == kCVReturnSuccess ? pixelBuffer : nullptr;
    }

    bool wrap(CVPixelBufferRef pixelBuffer, CVMetalTextureRef* luma, CVMetalTextureRef* cbcr)
    {
        return wrapPlanes(m_TextureCache, pixelBuffer, m_Width, m_Height, m_ChromaWidth, m_ChromaHeight, m_TenBit, luma, cbcr);
    }

    std::shared_ptr<PyroWaveMetalDevice> m_Device;
    pyrowave_decoder m_Decoder = nullptr;
    id<MTLTexture> m_Cb, m_Cr;
    CVPixelBufferPoolRef m_Pool = nullptr;
    CVMetalTextureCacheRef m_TextureCache = nullptr;
    int m_Width = 0, m_Height = 0, m_ChromaWidth = 0, m_ChromaHeight = 0;
    bool m_TenBit = false;
};
}

std::shared_ptr<PyroWaveMetalDevice> PyroWaveMetalCreateDevice()
{
    auto device = std::make_shared<PyroWaveMetalDevice>();
    return device->initialize() ? device : nullptr;
}

int PyroWaveMetalSupportedFormats(const std::shared_ptr<PyroWaveMetalDevice>& device)
{
    return device ? device->formats : 0;
}

const char* PyroWaveMetalDeviceName(const std::shared_ptr<PyroWaveMetalDevice>& device)
{
    return device ? pwmtl_backend_name(device->device) : "unavailable";
}

std::unique_ptr<PyroWaveBackend> PyroWaveMetalCreateBackend(const std::shared_ptr<PyroWaveMetalDevice>& device,
                                                            int width, int height, bool chroma444, bool tenBit)
{
    if (!device) return nullptr;
    auto backend = std::make_unique<MetalBackend>(device);
    if (!backend->initialize(width, height, chroma444, tenBit)) return nullptr;
    return backend;
}
