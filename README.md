# Moonlight iOS/tvOS — `vibe` fork

This is **alantian's personal fork** of [moonlight-stream/moonlight-ios](https://github.com/moonlight-stream/moonlight-ios)
for iPhone, iPad and Apple TV, tuned for the [Vibeshine](https://github.com/Nonary/vibeshine) host while staying
compatible with stock Sunshine and GFE (additions that change behaviour are feature-detected and fall back to
upstream behaviour; a few optional launch parameters are always sent and ignored by hosts that do not know them).

[![IPA (vibe)](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml/badge.svg?branch=vibe)](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml?query=branch%3Avibe)
[![Latest release](https://img.shields.io/github/v/release/alantian/moonlight-ios?label=download)](https://github.com/alantian/moonlight-ios/releases/latest)

**Download:** [latest release](https://github.com/alantian/moonlight-ios/releases/latest) — `Moonlight-iOS-*.ipa`
(iPhone and iPad) and `Moonlight-tvOS-*.ipa` (Apple TV). Every push to `vibe` is also built by
[CI](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml?query=branch%3Avibe) (development builds
under *Artifacts*; GitHub login required).

**TestFlight (invite only):** the same app is also built signed as **Moonlight Vibe** for iPhone, iPad and Apple TV
and published to TestFlight for the owner's invited testers — no sideloading, no 7-day refresh
([how to install](adds-doc.md#install-from-testflight)). Without an invite, use the IPAs below.

## Install

The IPAs are **unsigned** (this fork has no paid Apple developer account). A sideloading tool signs them with
**your own Apple ID** when you install; a free Apple ID works, but apps signed with it stop launching after
7 days until they are refreshed (the tools below can do that automatically).
Consider a separate Apple ID just for sideloading.

**iPhone / iPad**
1. On a Mac or Windows PC, install [AltStore](https://altstore.io) (with its AltServer helper) or
   [Sideloadly](https://sideloadly.io), and connect the device with a cable.
2. Install the IPA:
   - **AltStore (recommended, updates itself):** add this source in AltStore → *Sources* → **+**:
     `https://github.com/alantian/moonlight-ios/releases/latest/download/altstore-source.json`
     and install *Moonlight (vibe)* from it. AltServer refreshes the app over Wi-Fi before the 7 days run
     out and AltStore offers each new release.
   - **Sideloadly:** download `Moonlight-iOS-<version>.ipa` from the
     [latest release](https://github.com/alantian/moonlight-ios/releases/latest), drop it into Sideloadly and
     sign in with your Apple ID. Re-run it with the same file every 7 days, or with a newer IPA to update.
3. On the device: *Settings → Privacy & Security → Developer Mode* → On (restart), then *Settings → General →
   VPN & Device Management* → trust your Apple ID. Allow **Local Network** access when Moonlight asks.

**Apple TV** — use [atvloadly](https://github.com/bitxeno/atvloadly) (macOS / Windows app, or Docker on a
Linux/NAS box): pair the Apple TV in atvloadly, then install `Moonlight-tvOS-<version>.ipa` from the
[latest release](https://github.com/alantian/moonlight-ios/releases/latest), or let atvloadly track this repo's
GitHub releases so it installs updates and refreshes the app by itself.

Settings and paired PCs are kept across refreshes and updates.

**Requirements:** iOS / iPadOS 17 or later, Apple TV with tvOS 17 or later — the same minimum as upstream Moonlight,
which builds with Xcode 27's recommended deployment target since moonlight-stream/moonlight-ios@d31febf. Releases up to
`v9.0.2-vibe.14` still installed on iOS/tvOS 15 and 16.

## What this fork adds over upstream

- Unsigned IPA builds for iPhone/iPad and Apple TV in CI, published with every release.
- Signed **Moonlight Vibe** builds (bundle ID `io.github.alantian.moonlight`) for iPhone/iPad and Apple TV, uploaded to
  TestFlight for invited testers by [testflight.yml](.github/workflows/testflight.yml) on every release tag (fastlane
  match, read-only; signing is applied at build time, so the project file and the unsigned IPAs stay as upstream).
  ([how to use](adds-doc.md#install-from-testflight))
- **PyroWave** (Vibeshine's low-latency intra-only wavelet codec) on Apple TV, iPhone and iPad — Apple TV
  support from [aixile/moonlight-ios](https://github.com/aixile/moonlight-ios) and extended to
  iPhone/iPad here. Opt-in: *Preferred Codec → PyroWave* (Apple TV: *Settings → Apps → Moonlight*; iPhone/iPad:
  the in-app settings), using the one *Bitrate* setting, which goes up to 3000 Mbps while PyroWave is chosen (for PyroWave it is the total wire budget: picture +
  FEC, headers, audio, control; choosing PyroWave raises it to at least the PyroWave default for the stream mode, the
  author's image recommendation as wire rate from the shared moonlight-pyrowave core, e.g. 285 Mbps at 1080p60 as our Qt
  client, never below 200 Mbps; leaving it resets the default; Settings and stream start warn below 200 Mbps), and an optional
  "hold last good frame". Used only when the host unambiguously advertises PyroWave; otherwise a normal codec at the
  stock default bitrate is used, so stock Sunshine/GFE hosts are unaffected. Decoded on the GPU through Vulkan (statically linked
  MoltenVK); the codec, framing parser and link policy come from the shared
  [alantian/moonlight-pyrowave](https://github.com/alantian/moonlight-pyrowave) stack (submodule, same commit
  family as the Qt client) and are built offline by an Xcode build phase. Follows a host-side resolution cap
  (e.g. Sunshine's `max_stream_resolution`) by decoding at the host's size instead of showing a black screen. Warns
  "Severe packet loss detected" when unrecovered packet loss makes the picture shimmer (packet-loss warning from
  [Nonary/moonlight-qt](https://github.com/Nonary/moonlight-qt), same thresholds and wording as the Qt client). See
  [docs/pyrowave-tvos.md](docs/pyrowave-tvos.md). ([how to use](adds-doc.md#pyrowave))
- **PyroWave link calibration** (host long-press → *Calibrate PyroWave Link*; from
  [Nonary/moonlight-qt](https://github.com/Nonary/moonlight-qt)'s UDP calibrator): measures loss-free UDP delivery
  at your bitrate (200 Mbps while another codec is chosen) and the fastest loss-free frame pace, remembered per host and sent as the PyroWave pace
  hint. Offered only to hosts advertising the Vibeshine UDP probe; never runs on its own. ([how to use](adds-doc.md#pyrowave-link-calibration))
- **[PyroWave user guide](https://github.com/alantian/moonlight-pyrowave/blob/vibe/docs/USER-GUIDE.md)**: settings, link calibration, overlay and troubleshooting, shared by the
  iOS/tvOS, PC and Android forks.
- **Vibeshine canary client items:** an RTSP 400 during the handshake on a non-GFE host adds a hint that the
  host's video pacing limit may be below the requested bitrate/frame rate; with Vibeshine capture timing the
  stats overlay shows an end-to-end latency estimate (host capture → display submit, median / p95). Stock hosts
  see the stock messages and overlay. ([how to use](adds-doc.md#statistics-overlay-additions))
- **RTSP 503 launch error** (from [Nonary/moonlight-qt](https://github.com/Nonary/moonlight-qt)): when the host answers the
  RTSP handshake with 503, the error says the host could not start the stream and to check its streaming logs,
  instead of a misleading firewall/port hint. Stock hosts never send 503 there.
- **Vibeshine launch options** (Settings > *Vibeshine Host Options* on iPhone/iPad, the Settings app on
  Apple TV); the virtual display options are sent only to hosts that support them, the others are ignored by
  hosts that do not know them:
  - *Use a Virtual Display on the Host* (Automatic / Always / Never) and *Host Display Scale* (50–300% in 25% steps), sent only when the host
    reports virtual display support; app long-press offers *Launch in Virtual Display* / *Launch on Primary
    Display* (idea from [Artemis](https://github.com/ClassicOldSong/moonlight-android)). ([how to use](adds-doc.md#virtual-display-and-host-display-scale))
  - *Client Name* reported to the host (iPhone/iPad setting; defaults to the device name). ([how to use](adds-doc.md#client-name))
  - *Request VRR from Host* (iPhone/iPad, default off; from
    [Nonary/moonlight-qt](https://github.com/Nonary/moonlight-qt)). ([how to use](adds-doc.md#request-vrr-from-the-host))
  - PlayStation-controller hint (`psmap`), host launch warnings shown as an in-stream toast (from
    Nonary/moonlight-qt), and box art refreshed when the host's cover art changes (`ArtVersion`).

- **Vibeshine host controls**, each shown only when the host advertises it (stock hosts see no change):
  - *Sleep Host* in the PC's long-press menu (host power actions; needs the host admin to allow this device),
    with a confirmation and a single request; *Quit App and Sleep Host* while an app is still running (idea from
    [craigmdennis/moonlight-tvos](https://github.com/craigmdennis/moonlight-tvos)). ([how to use](adds-doc.md#sleep-host))
  - *Live bitrate changes*: on hosts that support it, the left-edge swipe (iPhone/iPad) or Play/Pause
    (Apple TV) opens a small in-stream menu (bitrate up/down, presets, disconnect, and a resolution
    or frame rate change by reconnecting, from [kiyor/moonlight-ios](https://github.com/kiyor/moonlight-ios)) instead of
    disconnecting immediately; hardware keyboards can use Ctrl+Alt+Shift+Up/Down. The applied bitrate is shown as
    a toast. ([how to use](adds-doc.md#in-stream-menu-and-live-bitrate-changes))
  - Host CPU/GPU load, encoder, temperature and VRAM plus the host's frame-limiter setting in the stats
    overlay. ([how to use](adds-doc.md#statistics-overlay-additions))
  - Host OS (Windows / Linux / macOS / FreeBSD) under the host's status in the PC's long-press menu, on hosts
    that report it (Vibeshine `HostPlatform`, canary builds, from Nonary/vibeshine c6c5acf4b; same as the PC and
    Android details).
  - *Remote Monitor / Remote Input* tiles with clear labels after the regular apps; Disconnect and Terminate
    run in the background and show the host's result. ([how to use](adds-doc.md#host-session-tiles))
  - Sleep, metrics and the session-tile idea from
    [ScaryFr92/penumbra-ios](https://github.com/ScaryFr92/penumbra-ios); the rest ported from our Android and
    PC forks.
- No client-side bitrate cap: the *Bitrate* setting goes up to 2000 Mbps for H.264/HEVC/AV1 (the most Sunshine
  hosts can encode) and 3000 Mbps for PyroWave, on iPhone/iPad and Apple TV; *Set Bitrate...* in the in-stream menu
  offers up to 2000 Mbps. Defaults unchanged; the host may still limit the bitrate. ([how to use](adds-doc.md#video-bitrate-range))
- Controller rumble intensity (0–200 %) and a "Haptic" rumble feel (default: rumble exactly as the host sends
  it), for controller motors and trigger rumble — ported from [Delos](https://github.com/DELOS-STREAM/DELOS-android)
  with the same settings as our [Android](https://github.com/alantian/moonlight-android) fork (iPhone/iPad: the
  in-app settings; Apple TV: *Settings → Apps → Moonlight → Rumble*). ([how to use](adds-doc.md#rumble-feel-and-rumble-intensity))
- Stick outer dead zone (0–50 %, full deflection before the rim for worn sticks) and trigger dead zone (0–30 %, the
  rest of the pull stretched to full); both off by default, any host, same settings on our PC and Android forks (iPhone/iPad:
  the in-app settings; Apple TV: *Settings → Apps → Moonlight → Dead zones*) — ported from [RamazanKara/nightjar](https://github.com/RamazanKara/nightjar)@70fae2398 / @1e6fb4d27
  ([how to use](adds-doc.md#stick-outer-dead-zone-and-trigger-dead-zone))
- Controller model sent with the controller arrival (Xbox One / Xbox Series, DualShock 4, DualSense), so a Sunshine host with gamepad type "auto" emulates the matching model; only to hosts that advertise it (Sunshine 2026.12+), others get the plain controller family as before (automatic; same on our [PC](https://github.com/alantian/moonlight-qt) and [Android](https://github.com/alantian/moonlight-android) forks) — for [SunshineStream/Sunshine](https://github.com/SunshineStream/Sunshine)@6537135 (#6251)
- **Open last PC on startup** (off by default). Open the last online, paired PC’s app list without waking it or starting a stream. Based on [MoreOrLessSoftware/moonlight-qt](https://github.com/MoreOrLessSoftware/moonlight-qt/commit/1c32e781) and [V+](https://github.com/qiin2333/moonlight-vplus/commit/9f0584d8) for app focus on Apple TV. ([how to use](adds-doc.md#open-last-pc-on-startup))
- **Reconnect Automatically** (in *Vibeshine Host Options*; on by default, any host): after a dropped connection the running game is resumed
  (up to 5 attempts; only connection failures, as in our [PC](https://github.com/alantian/moonlight-qt) fork), and
  also after returning to Moonlight from the background within 60 seconds, on iPhone/iPad and Apple TV (from
  [kiyor/moonlight-ios](https://github.com/kiyor/moonlight-ios)). ([how to use](adds-doc.md#reconnect-automatically))
- **Wait Through Network Dropouts** (in *Vibeshine Host Options*; Off by default, any host): wait 15/20/30/60 s instead of 10 s before a silent network (Wi-Fi roam or dropout, VPN path change) ends the stream; needs the host's own timeout raised too — same choices and wording as our Qt and Android clients, from [RamazanKara/nightjar](https://github.com/RamazanKara/nightjar) ([how to use](adds-doc.md#wait-through-network-dropouts))
- A game that exits on the host (quit from inside the game) ends the stream like a normal game exit instead of "Connection terminated, error -1" and is not auto-reconnected: on -1 Moonlight asks the host's /serverinfo whether a game is still running (any host; no answer or a running game keeps the old behaviour) — same rule on Qt, Android and iOS, from [FoggyBytes/StreamLight](https://github.com/FoggyBytes/StreamLight)
- Video keeps playing when panning or zooming in absolute touch mode on iPhone and iPad
  ([Stefan Jan Palicki, upstream PR #758](https://github.com/moonlight-stream/moonlight-ios/pull/758)).
- Native multi-touch (iPhone/iPad) on hosts that advertise pen and touch events: fingers as tracked touch points
  in *Touchscreen* mode; the stock Apple Pencil pen input gains eraser, side button and a *Treat Pencil as Pen*
  switch (default on) — from [benjweaver/moonlight-ios](https://github.com/benjweaver/moonlight-ios). Other hosts
  get the stock mouse emulation. ([how to use](adds-doc.md#native-touch-and-apple-pencil))
- Statistics overlay: *Bitrate* and *Average frame queue delay* lines, and the "Frames dropped by your network
  connection" percentage with a zero-frame guard — from [cole-titze/moonlight-ios](https://github.com/cole-titze/moonlight-ios).
  ([how to use](adds-doc.md#statistics-overlay-additions))
- Small additions from pull requests that are still open upstream: bitrate choices above 150 Mbps on Apple TV
  (#712, by Yahfz) and, to match, on the iPhone/iPad slider (now up to 2000 Mbps, see above); the real client ID instead of a shared placeholder
  for non-GFE hosts, so sessions of different devices no longer collide (#715, by BananaOnGitHub); Caps Lock and
  arrow keys in the toolbar above the on-screen keyboard (by uyafuji); Korean and other composing keyboards now
  type correctly from the on-screen keyboard (by ginlimeb).
- `moonlight://stream?host=<name|uuid|address>&app=<app>` links (iPhone/iPad and Apple TV) start a stream on an
  already paired host (by name — spaces and non-ASCII allowed — UUID or address) after a Yes/No confirmation; pair/quit links are rejected and unknown hosts are never
  contacted — same rules and wording as our [Android](https://github.com/alantian/moonlight-android) and
  [PC](https://github.com/alantian/moonlight-qt) forks (from [MrOz59/Hestia](https://github.com/MrOz59/Hestia)). ([how to use](adds-doc.md#moonlight-links))
- *Other Wake Addresses* (host long-press menu, iPhone/iPad and Apple TV): MAC addresses of the PC's other network
  adapters, sent a Wake-on-LAN packet along with the address the host reports (client-only, any host; nothing changes
  until you add one) — from [RamazanKara/nightjar](https://github.com/RamazanKara/nightjar)@fbb2e8c3c; same on our
  [PC](https://github.com/alantian/moonlight-qt) and [Android](https://github.com/alantian/moonlight-android) forks. ([how to use](adds-doc.md#other-wake-addresses))
- Debug logging (off by default, same setting as our [PC](https://github.com/alantian/moonlight-qt) and
  [Android](https://github.com/alantian/moonlight-android) forks): a private debug log file, and on iPhone/iPad
  **Export logs (ZIP)** through the share sheet — system info, the newest debug logs and this run's system log,
  with host IP addresses, pairing data, session keys, the client unique id and tokens removed (the PC fork's
  redaction rules). Secrets are also kept out of the normal log. Apple TV: *Settings → Apps → Moonlight → Debug
  logging*; it has no share sheet, so fetch the logs with Xcode (*Download Container*, `Library/Caches/Logs`). ([how to use](adds-doc.md#debug-logging-and-log-export))
- **120 Hz HDMI output on Apple TV** (experimental, off by default; from
  [lajoerkk/moonlight-120hz](https://github.com/lajoerkk/moonlight-120hz)): for 1080p/1440p streams at 120 FPS,
  switches the Apple TV's HDMI output to a 120 Hz mode of that size (SDR, or HDR10 when the host sends HDR) and
  back afterwards, instead of limiting the stream to the display's 60 Hz. Uses a private tvOS interface
  (`CADisplay`), looked up at runtime: without it, or when the TV has no such mode, the stock frame rate limit
  applies. Any host. ([how to use](adds-doc.md#120-hz-hdmi-output-apple-tv))
- Streaming and PyroWave calibration choose packet size from the route to the PC.
  A local PC can keep full-size packets when an unrelated VPN is active. A tunnel, cellular link,
  or interface below 1492 MTU uses smaller packets. Based on
  [DELOS-apple](https://github.com/DELOS-STREAM/DELOS-apple/commit/6a5ad22dd8)
  and its [PPPoE fix](https://github.com/DELOS-STREAM/DELOS-apple/commit/d741465926).
- **iPad audio jitter buffer** (automatic, iPad only; iPhone and Apple TV unchanged) — from
  [Aixile/moonlight-ios PR #1](https://github.com/alantian/moonlight-ios/pull/1): stops audio crackling when
  Wi-Fi delivers audio packets in bursts after gaps of ~100 ms. Playback starts after 20 ms of audio is buffered;
  when the buffer runs dry and the next packet is 30 ms or more late, playback pauses and refills to the gap plus
  60 ms (at most 180 ms; the buffer only grows during a stream), and at most 220 ms of audio is queued. This trades
  extra audio delay after such a gap for fewer dropouts. Audio that piled up during a call or Siri interruption is
  dropped when playback resumes. Any host.
- **Audio catch-up** (iPad only, off by default) trims sustained delay above the jitter buffer’s refill
  target with short crossfades. Based on [DELOS-android](https://github.com/DELOS-STREAM/DELOS-android/commit/ab7458ffe)
  via [our Android implementation](https://github.com/alantian/moonlight-android/commit/d28f9b8f4).
  ([how to use](adds-doc.md#audio-catch-up))

*In progress:* the remaining Vibeshine features (newer canary items, …) already in the
[Android](https://github.com/alantian/moonlight-android) and [PC](https://github.com/alantian/moonlight-qt) forks.

## Builds, branches, provenance

- **Builds:** each `v<upstream>-vibe.<n>` tag (e.g. `v9.0.2-vibe.1`) is published automatically as a
  [GitHub Release](https://github.com/alantian/moonlight-ios/releases) with the CI-built IPAs. Upstream's own CI
  (simulator builds) still runs unchanged. The same tags also build signed *Moonlight Vibe* IPAs and upload them to
  TestFlight ([testflight.yml](.github/workflows/testflight.yml), `fastlane/`; signing setup:
  [docs/building.md in the workspace](https://github.com/alantian/moonlight-workspace/blob/master/docs/building.md#ios-signed-testflight-builds)).
- **Branches:** `vibe` = this fork (default). `master` = exact mirror of upstream (only fast-forwarded,
  e.g. via GitHub's "Sync fork"). Upstream is merged into `vibe` (never rebased), so history stays intact.
- **Provenance:** features from other repos are cherry-picked with `-x` keeping their original authors;
  our adaptations are separate `Adapt(...)` commits.
- **Protocol library:** uses [alantian/moonlight-common-c](https://github.com/alantian/moonlight-common-c/tree/vibe) (`vibe`).
- **Workspace:** this fork is maintained together with its sibling forks (Qt, Android, iOS, common-c) from
  [alantian/moonlight-workspace](https://github.com/alantian/moonlight-workspace) — the public, agent-driven control
  plane: repo manifest, sync / port / build / release tools, backlog and fork surveys. Use it to build these clients
  yourself, or to run the same workflow on your own forks.

Please report issues with this fork here, not upstream. Everything below is the original upstream README.

---

# Moonlight iOS/tvOS

[![CI](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml)

[Moonlight for iOS/tvOS](https://moonlight-stream.org) is an open source client for [Sunshine](https://github.com/LizardByte/Sunshine) and NVIDIA GameStream. Moonlight for iOS/tvOS allows you to stream your full collection of games and apps from your powerful desktop computer to your iOS device or Apple TV.

Moonlight also has a [PC client](https://github.com/moonlight-stream/moonlight-qt) and [Android client](https://github.com/moonlight-stream/moonlight-android).

Check out [the Moonlight wiki](https://github.com/moonlight-stream/moonlight-docs/wiki) for more detailed project information, setup guide, or troubleshooting steps.

[![Moonlight for iOS and tvOS](https://moonlight-stream.org/images/App_Store_Badge_135x40.svg)](https://apps.apple.com/us/app/moonlight-game-streaming/id1000551566)

## Building
* Install Xcode from the [App Store page](https://apps.apple.com/us/app/xcode/id497799835)
* Run `git clone --recursive https://github.com/moonlight-stream/moonlight-ios.git`
  *  If you've already clone the repo without `--recursive`, run `git submodule update --init --recursive`
* Run `python3 setup-deps.py` from within `moonlight-ios/` to download prebuilt dependencies
  * Perform `git submodule update --init --recursive` and `python3 setup-deps.py` each time you pull new changes from the Git repository
* Open Moonlight.xcodeproj in Xcode
* To run on a real device, you will need to locally modify the signing options:
    * Click on "Moonlight" at the top of the left sidebar
    * Click on the "Signing & Capabilities" tab
    * Under "Targets", select "Moonlight" (for iOS/iPadOS) or "Moonlight TV" (for tvOS)
    * In the "Team" dropdown, select your name. If your name doesn't appear, you may need to sign into Xcode with your Apple account.
    * Change the "Bundle Identifier" to something different. You can add your name or some random letters to make it unique.
    * Now you can select your Apple device in the top bar as a target and click the Play button to run.
