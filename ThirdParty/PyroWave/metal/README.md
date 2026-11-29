# PyroWave native Metal decoder

The native Metal decoder is PyroWave's own Metal port (`metal/` in
[Themaister/pyrowave](https://github.com/Themaister/pyrowave)) at upstream
`a32b05e03d70826b19d4d11ff74fe166ed74371b`, newer than the Vulkan codec's pin
`186f0393b77f7755953b5ecde994bb1cec2e4155` (= `PYROWAVE_BITSTREAM_ID` in moonlight-common-c
and Vibeshine). Upstream froze that bitstream as "v1" (2026-10-03); the later "freeze" commits
only rename enums and add the `PWV1Header` file/MKV container, which the network framing
does not carry. The packet parser (`metal/pyrowave_bitstream.{hpp,cpp}`) and the Metal
dequant shader are unchanged between the two revisions. Evidence (2026-11-29, Apple M4 Max):
frames encoded by the 186f0393 Metal encoder (1080p 8-bit 4:2:0 and 4:4:4, 720p 16-bit
4:2:0 and 4:4:4, 1400-byte packets) decode bit-identically with the a32b05e decoder,
native and Apple5-portable, as with the 186f0393 decoder; the workspace's cross-version
test also found a32b05e's Vulkan decoder bit-exact on 186f0393 streams.

`BuildScripts/prepare-pyrowave.sh` replaces the 186f0393 codec's `metal/` with a32b05e's,
copies the files below into it and applies `patches/*.patch`; `BuildScripts/build-pyrowave-codec.sh`
then builds `Build/PyroWave/<sdk>/libpyrowave-metal.a`.

| File | Origin | Licence |
|---|---|---|
| `patches/0001-apple5-portable-decoder.patch` | [JKGiova/moonlight-tvos-pyrowave](https://github.com/JKGiova/moonlight-tvos-pyrowave) `integration/patches/pyrowave-metal-apple5.patch` @ `beb3820` (written for 186f0393), rebased onto a32b05e (one conflict: upstream's new performance-stats code next to the device factory) | MIT (`LICENSE.JKGiova`) |
| `pyrowave_decoder_backend.h` | same repo, `native/apple/pyrowave_decoder_backend.h` | MIT |
| `pyrowave_apple5_msl.h`, `wavelet_dequant_apple5.metal` | same repo, `native/apple/PyroWaveApple5Source.h` (embeds the `.metal` source verbatim; derived from 186f0393's dequant shader, which a32b05e's Metal port still uses unchanged) | MIT, derived from PyroWave |
| `patches/0002-metal-decoder-reject-short-block.patch` | ours: the Vulkan patch 0003 fix for the Metal bitstream parser (the zero-length duplicate-block spin is still in upstream master) | MIT (as PyroWave) |
| `pyrowave_metal_bridge.{h,mm}` | ours: the only symbols the app links against | GPL-3.0 (app) |

## Apple5 (A12) support

Upstream's Metal decoder needs the Apple7 family (A14 and later) because its dequantizer
uses SIMD-group reductions and permutes. The JKGiova patch adds a decoder-only device
(`pw_decoder_device_create`) that keeps the upstream decoder on Apple7+
(`metal-native-apple7`) and uses a threadgroup-memory dequantizer on Apple5/6
(`metal-portable-apple5`, e.g. Apple TV 4K 2nd gen, A12). The wire format, coefficient
order and quantization are unchanged; only the dequant shader differs. The encoder is
rejected on decoder-only devices.

## Symbol isolation

The Metal and Vulkan PyroWave libraries share C function names (`pyrowave_decoder_create`, ...)
and internal C++ names (`PyroWave::`, `pyrowave_device_opaque`). The Metal library is
compiled with hidden visibility and pre-linked (`ld -r`) together with
`pyrowave_metal_bridge.mm`, which turns every hidden symbol into a local one; only the
bridge's `pwmtl_*` functions stay global. The build fails if the two libraries still
export a common symbol.
