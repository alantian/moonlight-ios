# PyroWave codec build

`BuildScripts/prepare-pyrowave.sh` (run by the *Prepare PyroWave* build phase of both app targets) retrieves the pinned PyroWave, Granite, volk, and Vulkan-Headers archives. The PyroWave revision must match the `PYROWAVE_BITSTREAM_ID` advertised by moonlight-common-c and the streaming host.

The patches in this directory are from [Nonary's Moonlight Qt port](https://github.com/Nonary/moonlight-qt/tree/41784d6c09c79f0cf03aea57dcb3a7262916f47e/pyrowave/patches). They preserve the tested codec behavior, including the Darwin timer and MoltenVK subgroup support. The build applies them to the upstream codec source in `Build/PyroWave/source`.
