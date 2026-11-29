# PyroWave codec build

The PyroWave codec, its pin and patch set, the framing parser (with the host resolution cap and
the negotiated LZ4 group path) and the link policy come from the shared client stack
[alantian/moonlight-pyrowave](https://github.com/alantian/moonlight-pyrowave), checked out as the
`ThirdParty/moonlight-pyrowave` submodule (branch `vibe`); the same commit is built by moonlight-qt.
Its `codec/src` is the committed, patched codec tree (pin and patches in `codec/VENDOR.txt`), so
the build downloads nothing but MoltenVK.

`BuildScripts/prepare-pyrowave.sh` (run by the *Prepare PyroWave* build phase of both app
targets) calls the shared `build/xcode-run-script.sh`, which builds
`Build/PyroWave/<sdk>/libpyrowave.a` (Vulkan codec + framing core) and
`Build/PyroWave/<sdk>/libpyrowave-metal.a` (native Metal decoder, with the iOS-only pieces in
`metal/` here), and fetches the sha256-pinned static MoltenVK (iOS-only, so the pin stays here).
The codec revision must decode pyrowave bitstream v1 (`PYROWAVE_BITSTREAM_FAMILY`); host ids
of that family are accepted by moonlight-common-c's `LiIsPyroWaveBitstreamCompatible()`.
