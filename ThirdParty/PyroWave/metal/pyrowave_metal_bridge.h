// The app's only entry points into the native Metal PyroWave decoder (libpyrowave-metal.a).
// libpyrowave-metal.a is pre-linked with hidden visibility, so PyroWave's own pyrowave_*
// symbols stay local and cannot collide with the Vulkan codec in libpyrowave.a. Types come
// from pyrowave_metal.h; never include it together with the Vulkan pyrowave.h.
#pragma once

#include "pyrowave_metal.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PWMTL_API __attribute__((visibility("default")))

// Version of the pinned Metal API (0.5.0 at PyroWave 186f0393).
PWMTL_API void pwmtl_get_api_version(uint32_t *major, uint32_t *minor, uint32_t *patch);
PWMTL_API const char *pwmtl_result_to_string(pyrowave_result result);

// Cheap check: can this id<MTLDevice> (NULL = system default) possibly run the decoder
// (Apple5 family or later)? Pipeline creation can still fail.
PWMTL_API bool pwmtl_decoder_is_candidate(pyrowave_mtl_device device);
// Decoder-only device: Apple7+ uses PyroWave's Metal decoder, Apple5/6 the portable
// dequantizer. Compiles all decode pipelines (expensive; create once per stream).
PWMTL_API pyrowave_result pwmtl_decoder_device_create(const pyrowave_device_create_info *info,
                                                      pyrowave_device *device);
// "metal-native-apple7", "metal-portable-apple5" or "unavailable".
PWMTL_API const char *pwmtl_backend_name(pyrowave_device device);
PWMTL_API void pwmtl_device_destroy(pyrowave_device device);

PWMTL_API pyrowave_result pwmtl_decoder_create(const pyrowave_decoder_create_info *info,
                                               pyrowave_decoder *decoder);
PWMTL_API void pwmtl_decoder_destroy(pyrowave_decoder decoder);
PWMTL_API void pwmtl_decoder_clear(pyrowave_decoder decoder);
PWMTL_API pyrowave_result pwmtl_decoder_push_packet(pyrowave_decoder decoder, const void *data, size_t size);
PWMTL_API bool pwmtl_decoder_decode_is_ready(pyrowave_decoder decoder, bool allow_partial_frame);
PWMTL_API bool pwmtl_decoder_decode_is_ready_with_sideband(pyrowave_decoder decoder, bool allow_partial_frame,
                                                           int num_pristine_bands, float minimum_packet_ratio,
                                                           const uint32_t *active_block_mask, size_t word_count);
PWMTL_API pyrowave_result pwmtl_decoder_decode_gpu_buffer(pyrowave_decoder decoder,
                                                          pyrowave_mtl_command_buffer command_buffer,
                                                          const pyrowave_gpu_buffers *buffers);

#ifdef __cplusplus
}
#endif
