// Uses Moonlight Qt's PyroWave packet framing and decoder.
#import "PyroWaveRenderer.h"
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>

#include <vulkan/vulkan.h>
#include <pyrowave.h>
#include "pyrowaveframing.h"

#include <algorithm>
#include <cstring>
#include <memory>
#include <vector>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif

namespace {
constexpr unsigned kFrameContexts = 4;
constexpr CFTimeInterval kMaxHoldDuration = 0.1;

struct Decoder {
    PyroWaveFraming::StreamGeometry geometry {};
    PyroWaveFraming::Frame parsed;
    std::vector<uint8_t> data;
    std::vector<PyroWaveFraming::Segment> segments;
    CVPixelBufferPoolRef pixelBufferPool = nullptr;
    CMVideoFormatDescriptionRef format = nullptr;
    NSDictionary* allocationAttributes = @{ (__bridge NSString*)kCVPixelBufferPoolAllocationThresholdKey: @6 };
    std::vector<uint8_t> cbPlane;
    std::vector<uint8_t> crPlane;
    CFTimeInterval lastCompleteFrameTime = 0;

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

    ~Decoder()
    {
        if (device) {
            vkDeviceWaitIdle(device);
            if (codec) pyrowave_decoder_destroy(codec);
            if (codecDevice) pyrowave_device_destroy(codecDevice);
            vkDestroyDevice(device, nullptr);
        }
        if (instance) vkDestroyInstance(instance, nullptr);
        if (format) CFRelease(format);
        if (pixelBufferPool) CVPixelBufferPoolRelease(pixelBufferPool);
    }

    bool initialize(int width, int height)
    {
        if (width <= 0 || height <= 0 || width % 2 || height % 2) return false;
        geometry = {width, height, false};
        applicationInfo.apiVersion = VK_API_VERSION_1_2;
        applicationInfo.pApplicationName = "Moonlight TV";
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

    bool copyPackets(PDECODE_UNIT unit, bool holdLastFrame, bool& hasMissingPackets)
    {
        if (unit->fullLength <= 0) return false;
        data.resize(unit->fullLength);
        segments.clear();
        size_t offset = 0;
        for (PLENTRY entry = unit->bufferList; entry; entry = entry->next) {
            if (entry->length <= 0 || size_t(entry->length) > data.size() - offset) return false;
            const bool lost = entry->bufferType == BUFFER_TYPE_LOST;
            if (lost) {
                hasMissingPackets = true;
                if (holdLastFrame) return false;
                memset(data.data() + offset, 0, entry->length);
            } else {
                memcpy(data.data() + offset, entry->data, entry->length);
            }
            segments.push_back({offset, size_t(entry->length), lost, entry->bufferType == BUFFER_TYPE_RECORD_START});
            offset += entry->length;
        }
        return offset == data.size();
    }

    CMSampleBufferRef decode(PDECODE_UNIT unit, bool hasMissingPackets)
    {
        std::string error;
        if (!PyroWaveFraming::parse(data.data(), data.size(), segments, unit->pyrowaveCriticalPackets, geometry, parsed, error) ||
            (parsed.partial && !parsed.coarseLevelIntact)) return nullptr;

        pyrowave_decoder_clear(codec);
        for (const auto& span : parsed.spans) {
            if (pyrowave_decoder_push_packet(codec, data.data() + span.offset, span.size) != PYROWAVE_SUCCESS) return nullptr;
        }
        const bool readyToDecode = parsed.partial
            ? pyrowave_decoder_decode_is_ready_with_sideband(codec, true, 0, 0.0f, nullptr, 0)
            : pyrowave_decoder_decode_is_ready(codec, false);
        if (!readyToDecode) return nullptr;

        CVPixelBufferRef pixelBuffer = nullptr;
        if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pixelBufferPool,
                (__bridge CFDictionaryRef)allocationAttributes, &pixelBuffer) != kCVReturnSuccess) return nullptr;

        if (CVPixelBufferLockBaseAddress(pixelBuffer, 0) != kCVReturnSuccess) {
            CVPixelBufferRelease(pixelBuffer);
            return nullptr;
        }

        const size_t chromaWidth = geometry.width / 2;
        const size_t chromaHeight = geometry.height / 2;
        const size_t lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0);
        pyrowave_cpu_buffer readback {};
        readback.width = geometry.width;
        readback.height = geometry.height;
        readback.format = PYROWAVE_CPU_BUFFER_FORMAT_YUV420P;
        readback.data[0] = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0);
        readback.row_stride_in_bytes[0] = lumaStride;
        readback.plane_size_in_bytes[0] = lumaStride * geometry.height;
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

        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferChromaLocationTopFieldKey,
                              kCVImageBufferChromaLocation_Center, kCVAttachmentMode_ShouldPropagate);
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
        if (!hasMissingPackets && !parsed.partial) lastCompleteFrameTime = CACurrentMediaTime();
        return sample;
    }
};
}

@implementation PyroWaveRenderer {
    std::unique_ptr<Decoder> _decoder;
    BOOL _holdLastFrame;
}

- (instancetype)initWithWidth:(int)width height:(int)height holdLastFrame:(BOOL)holdLastFrame
{
    self = [super init];
    if (!self) return nil;
    _holdLastFrame = holdLastFrame;
    _decoder = std::make_unique<Decoder>();
    return _decoder->initialize(width, height) ? self : nil;
}

- (BOOL)matchesWidth:(int)width height:(int)height
{
    return _decoder->geometry.width == width && _decoder->geometry.height == height;
}

- (BOOL)submitDecodeUnit:(PDECODE_UNIT)decodeUnit sampleBuffer:(CMSampleBufferRef*)sample
{
    // Keep playback moving before the first complete frame and during sustained loss.
    const auto lastComplete = _decoder->lastCompleteFrameTime;
    const bool holdLastFrame = _holdLastFrame && lastComplete > 0 &&
        CACurrentMediaTime() - lastComplete < kMaxHoldDuration;
    bool hasMissingPackets = false;
    *sample = nullptr;
    if (_decoder->copyPackets(decodeUnit, holdLastFrame, hasMissingPackets)) {
        *sample = _decoder->decode(decodeUnit, hasMissingPackets);
    }
    return hasMissingPackets;
}

@end
