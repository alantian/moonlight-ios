# PyroWave on Apple TV, iPhone and iPad

> The complete guide for all alantian Moonlight clients is the **[PyroWave user guide](https://github.com/alantian/moonlight-pyrowave/blob/vibe/docs/USER-GUIDE.md)**: every setting
> (with its iPhone/iPad and Apple TV labels), link calibration, the overlay and the packet-loss warning, and
> troubleshooting. This page keeps the Apple TV install steps and a short summary.

On iPhone and iPad the same options are in Moonlight's own settings: **Preferred Codec → PyroWave**, **PyroWave Bitrate** and **Hold Last Good PyroWave Frame** (at the bottom). Everything below applies to both; use a wired connection (e.g. a USB Ethernet adapter) for higher bitrates.


The **Moonlight TV** target supports PyroWave. The native Metal decoder (A12 or later) also does 10-bit HDR and YUV 4:4:4 (**YUV 4:4:4 (PyroWave)**); older devices decode 8-bit 4:2:0 through MoltenVK. Use a host that offers PyroWave, such as [Vibeshine](https://github.com/Nonary/vibeshine). Moonlight uses PyroWave only when the host advertises it unambiguously (its `/serverinfo` carries a PyroWave key or an unambiguous PyroWave codec bit); otherwise it falls back to a standard codec and bitrate. When PyroWave is used, Moonlight requests it alone: if the host then does not confirm PyroWave during the RTSP handshake, the connection fails instead of streaming another codec at the PyroWave bitrate — choose another codec for that host.

## Enable PyroWave

1. Install `Moonlight-tvOS.ipa` from this fork's [releases](https://github.com/alantian/moonlight-ios/releases), or build the **Moonlight TV** target (the target's *Prepare PyroWave* build phase builds the codec from the `ThirdParty/moonlight-pyrowave` submodule and fetches the sha-pinned MoltenVK into `Build/PyroWave`; clone with `--recursive`).
2. On Apple TV, open **Settings → Apps → Moonlight → Preferred Codec** and select **PyroWave**. If you renamed the build, use its installed app name in Settings.
3. Choose **PyroWave Bitrate** and start or reconnect to your stream. Moonlight uses this setting for PyroWave and uses the regular bitrate setting for other codecs.

## Tune picture quality

| Setting | What it does |
| --- | --- |
| **PyroWave Bitrate** | Sets the stream budget from 100 to 800 Mbps. The default is 150 Mbps. Increase it if the picture needs more fine detail and the connection can carry it. |
| **Hold Last Good PyroWave Frame** | Briefly holds the most recent complete frame when packets are missing. If loss continues, Moonlight resumes decoding partial frames after about 100 ms. This option is off by default. |
| **Statistics Overlay** | Shows the active codec and counts frames that arrived with missing packets. A partially received PyroWave frame can still display, so this count can rise while the whole-frame drop rate stays at zero. |

If, over a few seconds, 30% of the PyroWave packets are lost and not recovered (or 15% two windows in a row), Moonlight shows **Severe packet loss detected — Reduce bitrate to prevent shimmering** at the top of the stream until loss falls to 5% or less, as the Qt client does. Like the stock connection warnings, it is hidden while the Statistics Overlay is on.

Use wired Ethernet for higher bitrates. On wired Apple TV connections, Moonlight advertises the receiver's Ethernet limit to hosts that support PyroWave sender pacing. If fine text shimmers and the overlay shows missing packets, lower **PyroWave Bitrate** and reconnect to compare the same scene.

**Downgrading:** if you install an older build without PyroWave on Apple TV while the Video Codec setting is PyroWave, streams fail until you pick another codec in Settings (the old build does not know that value).
