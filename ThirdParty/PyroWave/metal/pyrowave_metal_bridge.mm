// Built into libpyrowave-metal.a by the shared build/xcode-run-script.sh, via BuildScripts/prepare-pyrowave.sh (see README.md).
#include "pyrowave_metal_bridge.h"
#include "pyrowave_decoder_backend.h"

void pwmtl_get_api_version(uint32_t *major, uint32_t *minor, uint32_t *patch)
{
	pyrowave_get_api_version(major, minor, patch);
}

const char *pwmtl_result_to_string(pyrowave_result result)
{
	return pyrowave_result_to_string(result);
}

bool pwmtl_decoder_is_candidate(pyrowave_mtl_device device)
{
	return pw_decoder_backend_is_candidate(device);
}

pyrowave_result pwmtl_decoder_device_create(const pyrowave_device_create_info *info, pyrowave_device *device)
{
	return pw_decoder_device_create(info, false, device);
}

const char *pwmtl_backend_name(pyrowave_device device)
{
	return pw_decoder_backend_name(device);
}

void pwmtl_device_destroy(pyrowave_device device)
{
	pyrowave_device_destroy(device);
}

pyrowave_result pwmtl_decoder_create(const pyrowave_decoder_create_info *info, pyrowave_decoder *decoder)
{
	return pyrowave_decoder_create(info, decoder);
}

void pwmtl_decoder_destroy(pyrowave_decoder decoder)
{
	pyrowave_decoder_destroy(decoder);
}

void pwmtl_decoder_clear(pyrowave_decoder decoder)
{
	pyrowave_decoder_clear(decoder);
}

pyrowave_result pwmtl_decoder_push_packet(pyrowave_decoder decoder, const void *data, size_t size)
{
	return pyrowave_decoder_push_packet(decoder, data, size);
}

bool pwmtl_decoder_decode_is_ready(pyrowave_decoder decoder, bool allow_partial_frame)
{
	return pyrowave_decoder_decode_is_ready(decoder, allow_partial_frame);
}

bool pwmtl_decoder_decode_is_ready_with_sideband(pyrowave_decoder decoder, bool allow_partial_frame,
                                                 int num_pristine_bands, float minimum_packet_ratio,
                                                 const uint32_t *active_block_mask, size_t word_count)
{
	return pyrowave_decoder_decode_is_ready_with_sideband(decoder, allow_partial_frame, num_pristine_bands,
	                                                      minimum_packet_ratio, active_block_mask, word_count);
}

pyrowave_result pwmtl_decoder_decode_gpu_buffer(pyrowave_decoder decoder, pyrowave_mtl_command_buffer command_buffer,
                                                const pyrowave_gpu_buffers *buffers)
{
	return pyrowave_decoder_decode_gpu_buffer(decoder, command_buffer, buffers);
}
