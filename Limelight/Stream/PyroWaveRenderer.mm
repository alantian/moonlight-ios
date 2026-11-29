// Uses the shared PyroWave framing parser (ThirdParty/moonlight-pyrowave core/, as Moonlight Qt). Decodes with the native Metal
// decoder (PyroWaveMetalDecoder.mm) when it is available, else with the Vulkan codec on
// MoltenVK (below, 8-bit 4:2:0 only, CPU readback).
#import "PyroWaveRenderer.h"
#include "PyroWaveBackend.h"
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>

#include <vulkan/vulkan.h>
#include <pyrowave.h>
#include "pyrowaveframing.h"
#include "pyrowaveholdlastframe.h"
#include "pyrowavepacketlosswarning.h"

#include <algorithm>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif

namespace {
constexpr unsigned kFrameContexts = 4;
// Consecutive frames whose sequence header announces the same other geometry before the
// decoder is rebuilt for it (as Moonlight Qt), so one corrupt header cannot trigger it.
constexpr unsigned kGeometryConfirmFrames = 3;

uint64_t nowUs()
{
    return uint64_t(CACurrentMediaTime() * 1000000.0);
}

// The Vulkan codec on MoltenVK: decodes into CPU memory and copies into an NV12 buffer.
class VulkanBackend final : public PyroWaveBackend {
public:
    int width = 0, height = 0;
    CVPixelBufferPoolRef pixelBufferPool = nullptr;
    NSDictionary* allocationAttributes = @{ (__bridge NSString*)kCVPixelBufferPoolAllocationThresholdKey: @6 };
    std::vector<uint8_t> cbPlane;
    std::vector<uint8_t> crPlane;

    VkApplicationInfo applicationInfo {VK_STRUCTURE_TYPE_APPLICATION_INFO};
    VkInstanceCreateInfo instanceInfo {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    VkPhysicalDeviceFeatures2 features {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
    VkPhysicalDeviceVulkan12Features features12 {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
    VkPhysicalDeviceSubgroupSizeControlFeatures subgroup {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES};
    VkPhysicalDeviceSynchronization2Features sync2 {VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SYNCHRONIZATION_2_FEATURES};
    VkDeviceQueueCreateInfo queueInfo {VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
    VkDeviceCreateInfo deviceInfo {VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
    float queuePriority = 1.0f;
    std::vector<const char*> extensions;

    VkInstance instance = VK_NULL_HANDLE;
    VkDevice device = VK_NULL_HANDLE;
    VkQueue queue = VK_NULL_HANDLE;
    pyrowave_device codecDevice = nullptr;
    pyrowave_decoder codec = nullptr;

    ~VulkanBackend() override
    {
        if (device) {
            vkDeviceWaitIdle(device);
            if (codec) pyrowave_decoder_destroy(codec);
            if (codecDevice) pyrowave_device_destroy(codecDevice);
            vkDestroyDevice(device, nullptr);
        }
        if (instance) vkDestroyInstance(instance, nullptr);
        if (pixelBufferPool) CVPixelBufferPoolRelease(pixelBufferPool);
    }

    bool initialize(int width, int height)
    {
        if (width <= 0 || height <= 0 || width % 2 || height % 2) return false;
        this->width = width;
        this->height = height;
        applicationInfo.apiVersion = VK_API_VERSION_1_2;
        applicationInfo.pApplicationName = "Moonlight";
        instanceInfo.pApplicationInfo = &applicationInfo;
        if (vkCreateInstance(&instanceInfo, nullptr, &instance) != VK_SUCCESS) return false;

        uint32_t count = 0;
        if (vkEnumeratePhysicalDevices(instance, &count, nullptr) != VK_SUCCESS || count != 1) return false;
        VkPhysicalDevice physicalDevice = VK_NULL_HANDLE;
        if (vkEnumeratePhysicalDevices(instance, &count, &physicalDevice) != VK_SUCCESS) return false;
        if (vkEnumerateDeviceExtensionProperties(physicalDevice, nullptr, &count, nullptr) != VK_SUCCESS) return false;
        std::vector<VkExtensionProperties> supported(count);
        if (vkEnumerateDeviceExtensionProperties(physicalDevice, nullptr, &count, supported.data()) != VK_SUCCESS) return false;

        for (const char* required : {VK_EXT_SUBGROUP_SIZE_CONTROL_EXTENSION_NAME,
                                     VK_KHR_SYNCHRONIZATION_2_EXTENSION_NAME}) {
            auto available = std::find_if(supported.begin(), supported.end(), [required](const auto& ext) {
                return strcmp(ext.extensionName, required) == 0;
            });
            if (available == supported.end()) return false;
            extensions.push_back(required);
        }
        for (const auto& extension : supported) {
            if (strcmp(extension.extensionName, "VK_KHR_portability_subset") == 0) {
                extensions.push_back("VK_KHR_portability_subset");
                break;
            }
        }

        features.pNext = &features12;
        features12.pNext = &subgroup;
        subgroup.pNext = &sync2;
        vkGetPhysicalDeviceFeatures2(physicalDevice, &features);
        if (!features12.timelineSemaphore || !subgroup.subgroupSizeControl ||
            !subgroup.computeFullSubgroups || !sync2.synchronization2) return false;

        vkGetPhysicalDeviceQueueFamilyProperties(physicalDevice, &count, nullptr);
        std::vector<VkQueueFamilyProperties> families(count);
        vkGetPhysicalDeviceQueueFamilyProperties(physicalDevice, &count, families.data());
        for (queueInfo.queueFamilyIndex = 0; queueInfo.queueFamilyIndex < count; ++queueInfo.queueFamilyIndex) {
            constexpr auto requiredQueues = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;
            if ((families[queueInfo.queueFamilyIndex].queueFlags & requiredQueues) == requiredQueues) break;
        }
        if (queueInfo.queueFamilyIndex == count) return false;
        queueInfo.queueCount = 1;
        queueInfo.pQueuePriorities = &queuePriority;
        deviceInfo.pNext = &features;
        deviceInfo.queueCreateInfoCount = 1;
        deviceInfo.pQueueCreateInfos = &queueInfo;
        deviceInfo.enabledExtensionCount = uint32_t(extensions.size());
        deviceInfo.ppEnabledExtensionNames = extensions.data();

        if (vkCreateDevice(physicalDevice, &deviceInfo, nullptr, &device) != VK_SUCCESS) return false;
        vkGetDeviceQueue(device, queueInfo.queueFamilyIndex, 0, &queue);

        pyrowave_device_create_info codecDeviceInfo {};
        codecDeviceInfo.GetInstanceProcAddr = vkGetInstanceProcAddr;
        codecDeviceInfo.instance = instance;
        codecDeviceInfo.physical_device = physicalDevice;
        codecDeviceInfo.device = device;
        codecDeviceInfo.instance_create_info = &instanceInfo;
        codecDeviceInfo.device_create_info = &deviceInfo;
        pyrowave_device_create_queue_info codecQueue {queue, queueInfo.queueFamilyIndex, 0};
        codecDeviceInfo.queue_info = &codecQueue;
        codecDeviceInfo.queue_info_count = 1;
        if (pyrowave_create_device(&codecDeviceInfo, &codecDevice) != PYROWAVE_SUCCESS) return false;
        pyrowave_device_set_frame_contexts(codecDevice, kFrameContexts);

        pyrowave_decoder_create_info decoderInfo {};
        decoderInfo.device = codecDevice;
        decoderInfo.width = width;
        decoderInfo.height = height;
        decoderInfo.chroma = PYROWAVE_CHROMA_SUBSAMPLING_420;
        decoderInfo.fragment_path = pyrowave_decoder_device_prefers_fragment_path(codecDevice);
        if (pyrowave_decoder_create(&decoderInfo, &codec) != PYROWAVE_SUCCESS) return false;
        cbPlane.resize(size_t(width / 2) * (height / 2));
        crPlane.resize(cbPlane.size());
        NSDictionary* pixelAttributes = @{
            (__bridge NSString*)kCVPixelBufferWidthKey: @(width),
            (__bridge NSString*)kCVPixelBufferHeightKey: @(height),
            (__bridge NSString*)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            (__bridge NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{}
        };
        return CVPixelBufferPoolCreate(kCFAllocatorDefault, nullptr, (__bridge CFDictionaryRef)pixelAttributes,
                                       &pixelBufferPool) == kCVReturnSuccess;
    }


    const char* name() const override { return "vulkan-moltenvk"; }
    void clear() override { pyrowave_decoder_clear(codec); }

    bool pushPacket(const void* data, size_t size) override
    {
        return pyrowave_decoder_push_packet(codec, data, size) == PYROWAVE_SUCCESS;
    }

    bool isReady(bool partial) override
    {
        return partial ? pyrowave_decoder_decode_is_ready_with_sideband(codec, true, 0, 0.0f, nullptr, 0)
                       : pyrowave_decoder_decode_is_ready(codec, false);
    }

    CVPixelBufferRef decode() override
    {
        CVPixelBufferRef pixelBuffer = nullptr;
        if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pixelBufferPool,
                (__bridge CFDictionaryRef)allocationAttributes, &pixelBuffer) != kCVReturnSuccess) return nullptr;

        if (CVPixelBufferLockBaseAddress(pixelBuffer, 0) != kCVReturnSuccess) {
            CVPixelBufferRelease(pixelBuffer);
            return nullptr;
        }

        const size_t chromaWidth = width / 2;
        const size_t chromaHeight = height / 2;
        const size_t lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
        pyrowave_cpu_buffer readback {};
        readback.width = width;
        readback.height = height;
        readback.format = PYROWAVE_CPU_BUFFER_FORMAT_YUV420P;
        readback.data[0] = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
        readback.row_stride_in_bytes[0] = lumaStride;
        readback.plane_size_in_bytes[0] = lumaStride * height;
        readback.data[1] = cbPlane.data();
        readback.data[2] = crPlane.data();
        readback.row_stride_in_bytes[1] = readback.row_stride_in_bytes[2] = chromaWidth;
        readback.plane_size_in_bytes[1] = readback.plane_size_in_bytes[2] = cbPlane.size();

        const bool decoded = pyrowave_decoder_decode_cpu_buffer_synchronous(codec, &readback) == PYROWAVE_SUCCESS;
        if (decoded) {
            auto* chroma = static_cast<uint8_t*>(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1));
            const size_t chromaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1);
            // PyroWave produces separate chroma planes and the display layer accepts NV12.
            for (size_t y = 0; y < chromaHeight; ++y) {
                const auto* cb = cbPlane.data() + y * chromaWidth;
                const auto* cr = crPlane.data() + y * chromaWidth;
                auto* row = chroma + y * chromaStride;
                size_t x = 0;
#if defined(__aarch64__)
                for (; x + 16 <= chromaWidth; x += 16) {
                    uint8x16x2_t pair {vld1q_u8(cb + x), vld1q_u8(cr + x)};
                    vst2q_u8(row + 2 * x, pair);
                }
#endif
                for (; x < chromaWidth; ++x) {
                    row[2 * x] = cb[x];
                    row[2 * x + 1] = cr[x];
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);
        if (!decoded) {
            CVPixelBufferRelease(pixelBuffer);
            return nullptr;
        }
        return pixelBuffer;
    }
};

// Reassembles a frame's packets (shared framing parser), decodes it with the backend and
// wraps the result for AVSampleBufferDisplayLayer with this frame's colour tags.
struct Decoder {
    PyroWaveFraming::StreamGeometry geometry {};
    PyroWaveFraming::Frame parsed;
    std::vector<uint8_t> data;
    std::vector<PyroWaveFraming::Segment> segments;
    std::unique_ptr<PyroWaveBackend> backend;
    CMVideoFormatDescriptionRef format = nullptr;
    // "Hold Last Good PyroWave Frame" (shared core policy, off unless the setting is on)
    PyroWaveHoldLastFrame hold;
    // Independent LZ4 detail groups (PyroWaveCompressionVersion): only valid once negotiated,
    // which this client does not do yet, so the parser rejects them like before.
    bool allowCompression = false;

    // Host resolution cap (e.g. Sunshine's max_stream_resolution): the host may stream a
    // smaller size than negotiated. Rebuild the backend for it, with the same backend kind.
    PyroWaveFraming::StreamGeometry negotiated {};
    std::function<std::unique_ptr<PyroWaveBackend>(int width, int height)> createBackend;
    PyroWaveFraming::StreamGeometry pendingGeometry {};
    unsigned pendingGeometryFrames = 0;
    bool geometryUnsupported = false;

    ~Decoder()
    {
        if (format) CFRelease(format);
    }

    bool copyPackets(PDECODE_UNIT unit, bool& hasMissingPackets)
    {
        if (unit->fullLength <= 0) return false;
        for (PLENTRY entry = unit->bufferList; entry; entry = entry->next) {
            if (entry->bufferType == BUFFER_TYPE_LOST) {
                hasMissingPackets = true;
                break;
            }
        }
        // Keep the last complete frame on screen instead of this damaged one (for up to 100 ms)
        if (hold.shouldHold(nowUs(), hasMissingPackets)) return false;
        data.resize(unit->fullLength);
        segments.clear();
        size_t offset = 0;
        for (PLENTRY entry = unit->bufferList; entry; entry = entry->next) {
            if (entry->length <= 0 || size_t(entry->length) > data.size() - offset) return false;
            const bool lost = entry->bufferType == BUFFER_TYPE_LOST;
            if (lost) {
                memset(data.data() + offset, 0, entry->length);
            } else {
                memcpy(data.data() + offset, entry->data, entry->length);
            }
            segments.push_back({offset, size_t(entry->length), lost, entry->bufferType == BUFFER_TYPE_RECORD_START});
            offset += entry->length;
        }
        return offset == data.size();
    }

    // Called with a frame whose sequence header announced another geometry. True once the
    // backend was rebuilt for it; logs once and gives up for this stream when it can't be.
    bool followGeometryChange()
    {
        const PyroWaveFraming::StreamGeometry announced = parsed.announcedGeometry;
        if (pendingGeometryFrames != 0 && announced.width == pendingGeometry.width &&
            announced.height == pendingGeometry.height && announced.chroma444 == pendingGeometry.chroma444) {
            ++pendingGeometryFrames;
        } else {
            pendingGeometry = announced;
            pendingGeometryFrames = 1;
        }
        if (pendingGeometryFrames < kGeometryConfirmFrames) return false;
        pendingGeometryFrames = 0;

        const std::string size = std::to_string(announced.width) + "x" + std::to_string(announced.height);
        const std::string requested = std::to_string(negotiated.width) + "x" + std::to_string(negotiated.height);
        std::string unsupported;
        if (announced.chroma444 != negotiated.chroma444) {
            unsupported = std::string("the host sends ") + (announced.chroma444 ? "4:4:4" : "4:2:0") +
                          " but " + (negotiated.chroma444 ? "4:4:4" : "4:2:0") + " was negotiated";
        } else if (announced.width > negotiated.width || announced.height > negotiated.height) {
            unsupported = "the host sends " + size + ", larger than the negotiated " + requested;
        } else if (announced.width <= 0 || announced.height <= 0 ||
                   announced.width > PyroWaveFraming::k_MaxExtent || announced.height > PyroWaveFraming::k_MaxExtent ||
                   (!announced.chroma444 && ((announced.width | announced.height) & 1))) {
            unsupported = "the host sends " + size + ", which PyroWave 4:2:0 cannot decode";
        } else {
            auto resized = createBackend ? createBackend(announced.width, announced.height) : nullptr;
            if (resized) {
                Log(LOG_W, @"PyroWave: the host streams %s instead of the negotiated %s (host-side resolution cap "
                    "such as Sunshine's max_stream_resolution); decoding at the host's size and scaling to the screen",
                    size.c_str(), requested.c_str());
                backend = std::move(resized);
                geometry = announced;
                // Same as Qt/Android: ask for a fresh frame at the new size (PyroWave is intra-only,
                // so this only shortens the switch)
                LiRequestIdrFrame();
                return true;
            }
            unsupported = "the host sends " + size + " instead of the negotiated " + requested +
                          ", and the decoder could not be recreated at that size";
        }
        Log(LOG_E, @"PyroWave: %s; no video can be shown for this stream", unsupported.c_str());
        geometryUnsupported = true;
        // Stop the stream with a visible reason instead of a silent black screen (Qt/Android do the same)
        NSString* message = [NSString stringWithFormat:@"PyroWave can't show this stream: %s.\n\nIf the host limits the "
                             "stream size (Sunshine/Vibeshine max_stream_resolution), pick that resolution in Moonlight's "
                             "settings or raise the host's limit.", unsupported.c_str()];
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:@"PyroWaveStreamUnsupported"
                                                                object:nil
                                                              userInfo:@{ @"message": message }];
        });
        return false;
    }

    CMSampleBufferRef decode(PDECODE_UNIT unit, bool hasMissingPackets, NSData* mastering, NSData* contentLight)
    {
        if (geometryUnsupported) return nullptr;
        std::string error;
        if (!PyroWaveFraming::parse(data.data(), data.size(), segments, unit->pyrowaveCriticalPackets, geometry,
                                    parsed, error, allowCompression)) {
            if (!parsed.geometryMismatch || !followGeometryChange() ||
                !PyroWaveFraming::parse(data.data(), data.size(), segments, unit->pyrowaveCriticalPackets, geometry,
                                        parsed, error, allowCompression)) return nullptr;
        }
        pendingGeometryFrames = 0;
        if (parsed.partial && !parsed.coarseLevelIntact) return nullptr;

        backend->clear();
        for (const auto& span : parsed.spans) {
            // Expanded LZ4 groups live in the parser's buffer, everything else in the wire data.
            const uint8_t* base = span.expanded ? parsed.expanded.data() : data.data();
            if (!backend->pushPacket(base + span.offset, span.size)) return nullptr;
        }
        if (!backend->isReady(parsed.partial)) return nullptr;

        CVPixelBufferRef pixelBuffer = backend->decode();
        if (!pixelBuffer) return nullptr;

        // PyroWave has no VUI: tag what the host encoded. Connection.m requests Rec. 709
        // limited range; HDR frames are BT.2020 PQ (Vibeshine switches with the host display).
        CFStringRef primaries = kCVImageBufferColorPrimaries_ITU_R_709_2;
        CFStringRef matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
        if (unit->colorspace == COLORSPACE_REC_2020) {
            primaries = kCVImageBufferColorPrimaries_ITU_R_2020;
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
        } else if (unit->colorspace == COLORSPACE_REC_601) {
            primaries = kCVImageBufferColorPrimaries_SMPTE_C;
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4;
        }
        const bool hdr = unit->hdrActive && unit->colorspace == COLORSPACE_REC_2020;
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, primaries, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey,
                              hdr ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_709_2,
                              kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, matrix, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferChromaLocationTopFieldKey,
                              kCVImageBufferChromaLocation_Center, kCVAttachmentMode_ShouldPropagate);
        // Pool buffers are recycled: clear static HDR metadata unless this frame is HDR
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferMasteringDisplayColorVolumeKey);
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferContentLightLevelInfoKey);
        if (hdr && mastering) {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferMasteringDisplayColorVolumeKey,
                                  (__bridge CFDataRef)mastering, kCVAttachmentMode_ShouldPropagate);
        }
        if (hdr && contentLight) {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferContentLightLevelInfoKey,
                                  (__bridge CFDataRef)contentLight, kCVAttachmentMode_ShouldPropagate);
        }
        if (format && !CMVideoFormatDescriptionMatchesImageBuffer(format, pixelBuffer)) {
            CFRelease(format);
            format = nullptr;
        }
        if (!format && CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixelBuffer, &format) != noErr) {
            CVPixelBufferRelease(pixelBuffer);
            return nullptr;
        }

        const CMSampleTimingInfo timing {kCMTimeInvalid, CMTimeMake(unit->presentationTimeUs, 1000000), kCMTimeInvalid};
        CMSampleBufferRef sample = nullptr;
        const auto status = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixelBuffer, format, &timing, &sample);
        CVPixelBufferRelease(pixelBuffer);
        if (status != noErr) return nullptr;

        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
        if (!attachments || CFArrayGetCount(attachments) == 0) {
            CFRelease(sample);
            return nullptr;
        }
        auto values = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(values, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        hold.frameDecoded(nowUs(), !hasMissingPackets && !parsed.partial);
        return sample;
    }
};
}

@implementation PyroWaveRenderer {
    std::unique_ptr<Decoder> _decoder;
    std::shared_ptr<PyroWaveMetalDevice> _metal;
    std::unique_ptr<VulkanBackend> _vulkan;
    BOOL _holdLastFrame;
    // Severe-loss warning (Nonary, as Moonlight Qt): unrecovered packets of delivered frames
    PyroWavePacketLossWarning _lossWarning;
    BOOL _lossWarningVisible;
    int _width, _height;
    NSData* _masteringDisplayColorVolume;
    NSData* _contentLightLevelInfo;
}

- (instancetype)initWithWidth:(int)width height:(int)height holdLastFrame:(BOOL)holdLastFrame
{
    self = [super init];
    if (!self) return nil;
    _holdLastFrame = holdLastFrame;
    _width = width;
    _height = height;
    _decoder = std::make_unique<Decoder>();
    // Same bitstream (186f0393 = frozen v1) either way. Metal first: GPU-only, HDR and 4:4:4.
    _metal = PyroWaveMetalCreateDevice();
    if (_metal) {
        Log(LOG_I, @"PyroWave decoder: native Metal (%s)", PyroWaveMetalDeviceName(_metal));
        return self;
    }
    _vulkan = std::make_unique<VulkanBackend>();
    if (!_vulkan->initialize(width, height)) {
        return nil;
    }
    Log(LOG_I, @"PyroWave decoder: Vulkan via MoltenVK (8-bit 4:2:0 only)");
    return self;
}

- (int)supportedVideoFormats
{
    return _metal ? (PyroWaveMetalSupportedFormats(_metal) | VIDEO_FORMAT_PYROWAVE) : VIDEO_FORMAT_PYROWAVE;
}

- (BOOL)prepareForVideoFormat:(int)videoFormat width:(int)width height:(int)height
{
    if (!(videoFormat & VIDEO_FORMAT_MASK_PYROWAVE) || !(videoFormat & [self supportedVideoFormats])) return NO;
    const bool chroma444 = (videoFormat & VIDEO_FORMAT_MASK_YUV444) != 0;
    const bool tenBit = (videoFormat & VIDEO_FORMAT_MASK_10BIT) != 0;
    auto createVulkan = [](int w, int h) -> std::unique_ptr<PyroWaveBackend> {
        auto vulkan = std::make_unique<VulkanBackend>();
        if (!vulkan->initialize(w, h)) return nullptr;
        return vulkan;
    };
    _decoder->createBackend = nullptr;
    if (_metal) {
        _decoder->backend = PyroWaveMetalCreateBackend(_metal, width, height, chroma444, tenBit);
        if (_decoder->backend) {
            auto metal = _metal;
            _decoder->createBackend = [metal, chroma444, tenBit](int w, int h) {
                return PyroWaveMetalCreateBackend(metal, w, h, chroma444, tenBit);
            };
        } else if (videoFormat == VIDEO_FORMAT_PYROWAVE) {
            // Keep the stream: the Vulkan codec handles 8-bit 4:2:0
            Log(LOG_W, @"PyroWave Metal decoder failed for %dx%d; trying Vulkan via MoltenVK", width, height);
            _decoder->backend = createVulkan(width, height);
            if (_decoder->backend) _decoder->createBackend = createVulkan;
        }
    } else if (_vulkan && videoFormat == VIDEO_FORMAT_PYROWAVE && width == _width && height == _height) {
        _decoder->backend = std::move(_vulkan);
        _decoder->createBackend = createVulkan;
    }
    if (!_decoder->backend) return NO;
    _decoder->geometry = {width, height, chroma444};
    _decoder->negotiated = _decoder->geometry;
    _decoder->pendingGeometryFrames = 0;
    _decoder->geometryUnsupported = false;
    _decoder->hold.setEnabled(_holdLastFrame);
    _decoder->hold.reset();
    _lossWarning = {};
    [self setLossWarningVisible:NO];
    Log(LOG_I, @"PyroWave stream %dx%d %s %s using %s", width, height, tenBit ? "10-bit" : "8-bit",
        chroma444 ? "4:4:4" : "4:2:0", _decoder->backend->name());
    return YES;
}

// Shown by StreamFrameViewController next to the stock connection warnings. Posts only when
// the state changes.
- (void)setLossWarningVisible:(BOOL)visible
{
    if (visible == _lossWarningVisible) return;
    _lossWarningVisible = visible;
    NSDictionary* info = @{ @"visible": @(visible),
                            @"message": @(PyroWavePacketLossWarning::Message) };
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"PyroWavePacketLossWarning"
                                                            object:nil
                                                          userInfo:info];
    });
}

- (void)setHdrMetadataMastering:(NSData*)mastering contentLight:(NSData*)contentLight
{
    @synchronized (self) {
        _masteringDisplayColorVolume = mastering;
        _contentLightLevelInfo = contentLight;
    }
}

- (BOOL)submitDecodeUnit:(PDECODE_UNIT)decodeUnit sampleBuffer:(CMSampleBufferRef*)sample
{
    *sample = nullptr;
    if (!_decoder->backend) return NO;
    NSData* mastering;
    NSData* contentLight;
    @synchronized (self) {
        mastering = _masteringDisplayColorVolume;
        contentLight = _contentLightLevelInfo;
    }
    // Every delivered frame counts toward the loss warning, held and undecodable ones too:
    // partial frames decode, so missing detail shimmers without dropping whole frames.
    uint64_t totalPackets = 0, lostPackets = 0;
    for (PLENTRY entry = decodeUnit->bufferList; entry; entry = entry->next) {
        ++totalPackets;
        lostPackets += entry->bufferType == BUFFER_TYPE_LOST;
    }
    [self setLossWarningVisible:_lossWarning.observe(nowUs(), true, totalPackets, lostPackets)];

    bool hasMissingPackets = false;
    if (_decoder->copyPackets(decodeUnit, hasMissingPackets)) {
        *sample = _decoder->decode(decodeUnit, hasMissingPackets, mastering, contentLight);
    }
    return hasMissingPackets;
}

@end
