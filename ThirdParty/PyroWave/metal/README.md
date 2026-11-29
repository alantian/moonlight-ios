# PyroWave native Metal decoder

The native Metal decoder is PyroWave's own Metal port (`metal/` in
[Themaister/pyrowave](https://github.com/Themaister/pyrowave)) at the **same pinned
revision as the Vulkan codec**, `186f0393b77f7755953b5ecde994bb1cec2e4155`. That is the
revision behind `PYROWAVE_BITSTREAM_ID` in moonlight-common-c and Vibeshine, so the Metal
and the MoltenVK/Vulkan decoders read exactly the same bitstream. Newer PyroWave revisions
changed the bitstream ("freeze" series) and are not used.

`BuildScripts/prepare-pyrowave.sh` copies the files below into the unpacked codec source
and applies `patches/*.patch` to its `metal/` directory; `BuildScripts/build-pyrowave-codec.sh`
then builds `Build/PyroWave/<sdk>/libpyrowave-metal.a`.

| File | Origin | Licence |
|---|---|---|
| `patches/0001-apple5-portable-decoder.patch` | [JKGiova/moonlight-tvos-pyrowave](https://github.com/JKGiova/moonlight-tvos-pyrowave) `integration/patches/pyrowave-metal-apple5.patch` @ `beb3820` | MIT (`LICENSE.JKGiova`) |
| `pyrowave_decoder_backend.h` | same repo, `native/apple/pyrowave_decoder_backend.h` | MIT |
| `pyrowave_apple5_msl.h`, `wavelet_dequant_apple5.metal` | same repo, `native/apple/PyroWaveApple5Source.h` (embeds the `.metal` source verbatim) | MIT, derived from PyroWave |
| `patches/0002-metal-decoder-reject-short-block.patch` | ours: the Vulkan patch 0003 fix applied to the Metal bitstream parser | MIT (as PyroWave) |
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
