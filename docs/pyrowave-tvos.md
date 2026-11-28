# PyroWave on Apple TV

The **Moonlight TV** target supports PyroWave in 8-bit SDR with 4:2:0 chroma. Use a host that offers PyroWave, such as [Vibeshine](https://github.com/Nonary/vibeshine). Moonlight falls back to a standard codec and bitrate when PyroWave is unavailable.

## Enable PyroWave

1. Build and install the **Moonlight TV** target using the [build instructions](../README.md#building).
2. On Apple TV, open **Settings → Apps → Moonlight → Preferred Codec** and select **PyroWave**. If you renamed the build, use its installed app name in Settings.
3. Choose **PyroWave Bitrate** and start or reconnect to your stream. Moonlight uses this setting for PyroWave and uses the regular bitrate setting for other codecs.

## Tune picture quality

| Setting | What it does |
| --- | --- |
| **PyroWave Bitrate** | Sets the stream budget from 100 to 800 Mbps. The default is 150 Mbps. Increase it if the picture needs more fine detail and the connection can carry it. |
| **Hold Last Good PyroWave Frame** | Briefly holds the most recent complete frame when packets are missing. If loss continues, Moonlight resumes decoding partial frames after about 100 ms. This option is off by default. |
| **Statistics Overlay** | Shows the active codec and counts frames that arrived with missing packets. A partially received PyroWave frame can still display, so this count can rise while the whole-frame drop rate stays at zero. |

Use wired Ethernet for higher bitrates. On wired Apple TV connections, Moonlight advertises the receiver's Ethernet limit to hosts that support PyroWave sender pacing. If fine text shimmers and the overlay shows missing packets, lower **PyroWave Bitrate** and reconnect to compare the same scene.
