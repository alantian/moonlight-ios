# Moonlight iOS/tvOS — `vibe` fork

This is **alantian's personal fork** of [moonlight-stream/moonlight-ios](https://github.com/moonlight-stream/moonlight-ios)
for iPhone, iPad and Apple TV, tuned for the [Vibeshine](https://github.com/Nonary/vibeshine) host while staying
compatible with stock Sunshine and GFE (every addition is feature-detected and falls back to upstream behaviour).

[![IPA (vibe)](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml/badge.svg?branch=vibe)](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml?query=branch%3Avibe)
[![Latest release](https://img.shields.io/github/v/release/alantian/moonlight-ios?label=download)](https://github.com/alantian/moonlight-ios/releases/latest)

**Download:** [latest release](https://github.com/alantian/moonlight-ios/releases/latest) — `Moonlight-iOS-*.ipa`
(iPhone and iPad) and `Moonlight-tvOS-*.ipa` (Apple TV). Every push to `vibe` is also built by
[CI](https://github.com/alantian/moonlight-ios/actions/workflows/ipa.yml?query=branch%3Avibe) (development builds
under *Artifacts*; GitHub login required).

**Installing:** the IPAs are **unsigned**. Sideload them with [AltStore](https://altstore.io) or
[Sideloadly](https://sideloadly.io), which sign the app with your own Apple ID (free Apple IDs must refresh the
app every 7 days).

## What this fork adds over upstream

- Unsigned IPA builds for iPhone/iPad and Apple TV in CI, published with every release.
- **PyroWave** (Vibeshine's low-latency intra-only wavelet codec) on Apple TV, iPhone and iPad — Apple TV
  support from [aixile/moonlight-ios](https://github.com/aixile/moonlight-ios) (Yanghua Jin), extended to
  iPhone/iPad here. Opt-in: *Preferred Codec → PyroWave* (Apple TV: *Settings → Apps → Moonlight*; iPhone/iPad:
  the in-app settings), with its own bitrate (100–800 Mbps) and an optional "hold last good frame". Used only when the host unambiguously advertises PyroWave; otherwise the normal codec and bitrate
  are used, so stock Sunshine/GFE hosts are unaffected. Decoded on the GPU through Vulkan (statically linked
  MoltenVK); the codec is built from sha-pinned upstream sources by an Xcode build phase. See
  [docs/pyrowave-tvos.md](docs/pyrowave-tvos.md).
- **Vibeshine launch options** (Settings > *Vibeshine Host Options* on iPhone/iPad, the Settings app on
  Apple TV), each sent only to hosts that support it:
  - *Virtual Display* (Host Decides / Always / Never) and *Host Display Scale*, sent only when the host
    reports virtual display support; app long-press offers *Launch in Virtual Display* / *Launch on Primary
    Display* (idea from [Artemis](https://github.com/ClassicOldSong/moonlight-android)).
  - *Client Name* reported to the host (defaults to the device name).
  - *Request VRR Capture* (iPhone/iPad, default off; from
    [Nonary/moonlight-qt](https://github.com/Nonary/moonlight-qt)).
  - PlayStation-controller hint (`psmap`), host launch warnings shown as an in-stream toast (from
    Nonary/moonlight-qt), and box art refreshed when the host's cover art changes (`ArtVersion`).

- **Vibeshine host controls**, each shown only when the host advertises it (stock hosts see no change):
  - *Sleep PC* in the PC's long-press menu (host power actions; needs the host admin to allow this device),
    with a confirmation and a single request.
  - *Live bitrate changes*: on hosts that support it, the left-edge swipe (iPhone/iPad) or Play/Pause
    (Apple TV) opens a small in-stream menu (bitrate up/down, presets, disconnect) instead of disconnecting
    immediately; hardware keyboards can use Ctrl+Alt+Shift+Up/Down. The applied bitrate is shown as a toast.
  - Host CPU/GPU load, encoder, temperature and VRAM plus the host's frame-limiter setting in the stats
    overlay.
  - *Remote Monitor / Remote Input* tiles with clear labels after the regular apps; Disconnect and Terminate
    run in the background and show the host's result.
  - Sleep, metrics and the session-tile idea from
    [ScaryFr92/penumbra-ios](https://github.com/ScaryFr92/penumbra-ios); the rest ported from our Android and
    PC forks.

*In progress:* the remaining Vibeshine features (PyroWave bandwidth probe, newer canary items, …) already in the
[Android](https://github.com/alantian/moonlight-android) and [PC](https://github.com/alantian/moonlight-qt) forks.

## Builds, branches, provenance

- **Builds:** each `v<upstream>-vibe.<n>` tag (e.g. `v9.0.2-vibe.1`) is published automatically as a
  [GitHub Release](https://github.com/alantian/moonlight-ios/releases) with the CI-built IPAs. Upstream's own CI
  (simulator builds) still runs unchanged.
- **Branches:** `vibe` = this fork (default). `master` = exact mirror of upstream (only fast-forwarded,
  e.g. via GitHub's "Sync fork"). Upstream is merged into `vibe` (never rebased), so history stays intact.
- **Provenance:** features from other repos are cherry-picked with `-x` keeping their original authors;
  our adaptations are separate `Adapt(...)` commits.
- **Protocol library:** uses [alantian/moonlight-common-c](https://github.com/alantian/moonlight-common-c/tree/vibe) (`vibe`).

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
* Open Moonlight.xcodeproj in Xcode
* To run on a real device, you will need to locally modify the signing options:
    * Click on "Moonlight" at the top of the left sidebar
    * Click on the "Signing & Capabilities" tab
    * Under "Targets", select "Moonlight" (for iOS/iPadOS) or "Moonlight TV" (for tvOS)
    * In the "Team" dropdown, select your name. If your name doesn't appear, you may need to sign into Xcode with your Apple account.
    * Change the "Bundle Identifier" to something different. You can add your name or some random letters to make it unique.
    * Now you can select your Apple device in the top bar as a target and click the Play button to run.
