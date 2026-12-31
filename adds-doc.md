# How to use what this fork adds

This page explains the features of this fork that need you to do something: a setting to choose, a menu to
open, a link to build. Features that work on their own (fixes, automatic fallbacks, warnings) are listed in the
[README](README.md#what-this-fork-adds-over-upstream) only.

Every feature here leaves stock Sunshine and GeForce Experience hosts alone. Each section says which host it
needs.

- [Install from TestFlight](#install-from-testflight)
- [Where the settings are](#where-the-settings-are)
- [PyroWave](#pyrowave)
- [PyroWave link calibration](#pyrowave-link-calibration)
- [Virtual display and host display scale](#virtual-display-and-host-display-scale)
- [Client name](#client-name)
- [Request VRR from the host](#request-vrr-from-the-host)
- [Sleep Host](#sleep-host)
- [Video bitrate range](#video-bitrate-range)
- [In-stream menu and live bitrate changes](#in-stream-menu-and-live-bitrate-changes)
- [Statistics overlay additions](#statistics-overlay-additions)
- [Host session tiles](#host-session-tiles)
- [Audio catch-up](#audio-catch-up)
- [Open last PC on startup](#open-last-pc-on-startup)
- [Reconnect automatically](#reconnect-automatically)
- [Wait through network dropouts](#wait-through-network-dropouts)
- [Native touch and Apple Pencil](#native-touch-and-apple-pencil)
- [Rumble feel and rumble intensity](#rumble-feel-and-rumble-intensity)
- [Stick outer dead zone and trigger dead zone](#stick-outer-dead-zone-and-trigger-dead-zone)
- [Other Wake Addresses](#other-wake-addresses)
- [moonlight:// links](#moonlight-links)
- [Debug logging and log export](#debug-logging-and-log-export)
- [120 Hz HDMI output (Apple TV)](#120-hz-hdmi-output-apple-tv)

## Install from TestFlight

**iPhone, iPad and Apple TV. Invite only.** Besides the unsigned IPAs you sideload yourself (see the
[README](README.md#install)), this fork is published on Apple's TestFlight as **Moonlight Vibe**. It is the same
code as the release IPAs, signed by Apple, so there is no sideloading tool and no 7-day refresh.

1. Ask the fork's owner to add you as a tester. Builds go to TestFlight *internal* testing only (no public link,
   no Apple beta review), so you are added as a user of the Apple developer team in App Store Connect (at most
   100 people) and then to the testers; the invite goes to the email address of your Apple ID.
2. Install Apple's **TestFlight** app from the App Store (iPhone/iPad), and on the Apple TV from its App Store,
   signed in with the same Apple ID.
3. Open the invite email on the iPhone or iPad and tap **View in TestFlight** (or redeem the code in TestFlight),
   then **Install** *Moonlight Vibe*. On Apple TV open TestFlight: the app is listed there after you accepted the
   invite.
4. New builds (one per release) show up in TestFlight; turn on **Automatic Updates** there or tap **Update**.
   A TestFlight build stops launching 90 days after it was uploaded, so keep updating.

**What to expect:** *Moonlight Vibe* is a separate app from a sideloaded Moonlight and from the official Moonlight:
they can be installed side by side, and each has its own settings and paired PCs, so pair your PC again in
*Moonlight Vibe*. Everything else on this page works the same in both.


**iPhone and iPad.** Tap **Settings** in the top-left corner of Moonlight's main screen. The settings panel
slides in from the left. Scroll down: the stock settings come first, then the settings this fork adds, in this
order: **Hold Last Good PyroWave Frame**, **YUV 4:4:4 (PyroWave)**, **Rumble feel**, **Controller rumble
intensity**, **Vibeshine Host Options** (which includes **Reconnect Automatically**), **Debug logging**. Tap
**Settings** again to close the panel.

**Apple TV.** Moonlight's settings are in the Apple TV Settings app: **Settings → Apps → Moonlight**. The
**Settings** button on Moonlight's main screen takes you there. This fork adds the **Rumble**, **120 Hz Output
(Experimental)**, **Vibeshine Host Options** and **Debug logging** groups and several items in **Video Options**.

Long-press menus: on iPhone and iPad, touch and hold a PC or an app. On Apple TV, highlight it and press and hold
the centre of the clickpad.

## PyroWave

PyroWave is a very low latency codec that trades bandwidth for speed. It needs a host that offers it, such as
[Vibeshine](https://github.com/Nonary/vibeshine), and a fast local network. Use wired Ethernet for high bitrates
(a USB Ethernet adapter on iPhone or iPad). It is off by default.

**iPhone and iPad**

1. In Moonlight's settings, set **Preferred Codec** to **PyroWave**. The two PyroWave settings near the bottom
   become active.
2. Set the regular **Bitrate** slider. There is no separate PyroWave bitrate. While PyroWave is chosen the slider
   goes from 5 to 3000 Mbps (0.5 to 2000 Mbps for other codecs, see [Video bitrate range](#video-bitrate-range)).
   For PyroWave the bitrate is the **total network bandwidth** of the stream: the picture plus error correction,
   packet headers, audio and control. Choosing PyroWave raises a lower bitrate to the PyroWave default for your
   resolution, frame rate, **YUV 4:4:4 (PyroWave)** and HDR settings: the PyroWave author's picture-quality
   recommendation plus that overhead, for example 285 Mbps for 1080p at 60 FPS, 360 Mbps for 1440p60 and 365 Mbps
   for 4K60, never below 200 Mbps. Switching back to another codec resets the bitrate to the default for the resolution and frame rate.
   PyroWave needs at least 200 Mbps. Below that, the bitrate is shown in orange with "(PyroWave needs 200+)" and
   the note under the codec settings says "PyroWave needs at least 200 Mbps; below that the picture loses detail."
3. Optional: set **Hold Last Good PyroWave Frame** to **Yes**. When packets are missing, Moonlight then shows the
   last complete frame for a moment (up to about 100 ms) instead of a damaged one. The default is **No**.
4. Optional: set **YUV 4:4:4 (PyroWave)** to **Yes** for sharper text and fine colour detail. The default is
   **No**.

**Apple TV**

1. Open **Settings → Apps → Moonlight**.
2. Under **Video Options**, set **Preferred Codec** to **PyroWave**.
3. In the same group, turn on **Hold Last Good PyroWave Frame** and **YUV 4:4:4 (PyroWave)** if you want them.
4. Under **Basic Configuration**, choose **Bitrate**. There is no separate PyroWave bitrate. The entries marked
   "(PyroWave)" (2500 and 3000 Mbps) apply only while PyroWave is the Preferred Codec; other codecs use at most
   2000 Mbps. After you change Preferred Codec to PyroWave, Moonlight raises a lower Bitrate to the PyroWave default
   (as on iPhone/iPad; the Bitrate entry at or above it, for example 300 Mbps for 1080p60 and 400 Mbps for 4K60)
   the next time it opens or starts a stream. After you change it back, Moonlight resets Bitrate to the default for the
   resolution and frame rate (on Apple TV HD, for 1080p if you chose 4K). If you change Bitrate as well as
   Preferred Codec before opening Moonlight again, Moonlight keeps your Bitrate. You can change Bitrate again
   afterwards.

**What to expect**

- To check that PyroWave is in use, turn on **Statistics Overlay** and start a stream. The first line shows the
  codec, and a line **PyroWave frames with missing packets: n/m** appears.
- If you start a PyroWave stream below 200 Mbps, Moonlight shows the note "PyroWave is set to N Mbps. It needs at
  least 200 Mbps; below that the picture loses detail." The stream still runs.
- If the host does not offer PyroWave, Moonlight streams with a standard codec at the default bitrate for the
  resolution and frame rate, because **Bitrate** is sized for PyroWave. Nothing else changes.
- If you used an older build with a separate **PyroWave Bitrate**, that value moved into **Bitrate** once, if
  PyroWave was your codec. If you had kept the old default of 150 Mbps, it became at least 200 Mbps (a higher bitrate you already had is kept).
- YUV 4:4:4 and HDR with PyroWave need a recent device. On older devices Moonlight streams 8-bit 4:2:0 and, if
  you asked for 4:4:4, shows the note "PyroWave YUV 4:4:4 isn't available with this device's PyroWave decoder.
  Using 4:2:0." If you asked for HDR, it shows "This device can't decode 10-bit PyroWave, so PyroWave streams
  will be SDR." and the stream uses PyroWave in SDR.
  HDR also needs the stock HDR setting (**HDR (Beta)** on iPhone and iPad, **Request HDR Video** on Apple TV).
- If a lot of packets are lost, Moonlight shows **Severe packet loss detected / Reduce bitrate to prevent
  shimmering** over the stream. Lower **Bitrate** and start the stream again. This warning is hidden
  while the statistics overlay is on.
- For best results, [calibrate the link](#pyrowave-link-calibration) once for each host.

The [PyroWave user guide](https://github.com/alantian/moonlight-pyrowave/blob/vibe/docs/USER-GUIDE.md) has more
on tuning and troubleshooting.

## PyroWave link calibration

Calibration measures how fast the host can send to this device without losing packets. PyroWave streams to that
host then ask it to pace its frames at that speed. It needs a Vibeshine host that supports the UDP bandwidth
test. It never runs on its own. Calibration connects to a specific IP address and requires a pinned host
certificate. Hosts using a CA-issued certificate can still stream with PyroWave.

1. Set **Preferred Codec** to **PyroWave**, then choose **Bitrate** and **Frame Rate**. The test uses both. If
   another codec is chosen, the test runs at 200 Mbps instead of your bitrate.
2. Make sure nothing is being streamed from the host.
3. Long-press the PC and choose **Calibrate PyroWave Link**. The entry appears only for an online, paired PC that
   offers PyroWave.
4. Read the description and choose **Start**. The test takes about a minute and briefly uses the whole link. You
   can end it with **Stop**.
5. The result is titled **PyroWave Link Calibrated** and lists the confirmed speed and the packet loss. If the
   tested bitrate is above what the link carried, the result tells you the value to lower it to.

The result is remembered for that PC on this device. To see it, open **Calibrate PyroWave Link** again: the saved
result is shown at the bottom of the description. Choose **Forget Calibration** there to remove it.

If the menu entry answers with "To calibrate, use a host version that supports UDP bandwidth testing", the host
offers PyroWave but not the test. If it answers "The host is busy", end the running stream first.

## Virtual display and host display scale

These options ask the host to create a display just for your stream instead of capturing a real monitor. They
need a host with virtual display support (Vibeshine or Apollo). Other hosts never receive them.

**Settings**

- **iPhone and iPad:** Moonlight's settings, under **Vibeshine Host Options**.
  - **Use a Virtual Display on the Host**: **Automatic**, **Always** or **Never**. The default is **Automatic**,
    which lets the host decide.
  - **Host Display Scale**: a slider from 50% to 300% in 25% steps. The default is **100% (Default)**.
- **Apple TV:** **Settings → Apps → Moonlight**, group **Vibeshine Host Options**.
  - **Use a Virtual Display on the Host**: **Automatic (Host Decides)**, **Always** or **Never**.
  - **Host Display Scale**: 50% to 300% in 25% steps. The default is **100% (Default)**.

A scale saved by an older build is rounded to the nearest 25%.

Host Display Scale sets the size of the host's virtual display relative to the stream. At 150%, a 1920x1080
stream is rendered on a 2880x1620 display, so text and windows look smaller and sharper. The stream resolution
itself does not change.

**For one launch only**

Long-press an app while nothing is running on the host. Next to **Launch App** you get one extra entry:

- **Launch in Virtual Display** when your setting is **Automatic** or **Never**, and the host's virtual display
  driver is ready.
- **Launch on Primary Display** when your setting is **Always**.

**What to expect**

- With **Always**, if the host's virtual display driver is not ready, the stream uses the host's default display
  and Moonlight shows "The host's virtual display driver is not ready. Streaming will use the host's default
  display." for 10 seconds.
- With **Always** (or **Launch in Virtual Display**) and HDR on, Moonlight shows "The host's virtual display
  doesn't support HDR. The stream may be SDR." if the host's virtual display cannot do HDR.
- On a host without virtual display support the extra launch entry is not shown and the settings have no effect.

## Client name

The host shows this name for the device's sessions and virtual displays. Vibeshine and Apollo use it; other
hosts ignore it.

- **iPhone and iPad:** Moonlight's settings, **Vibeshine Host Options → Client Name**. Type a name and press
  **Done**. Leave the field empty to use the device name, which is shown in grey. Sideloaded apps often get only
  a generic device name from iOS, so set a name here if you use several devices.
- **Apple TV:** there is no setting. The device name is always used.

## Request VRR from the host

This asks a Vibeshine host to capture its virtual display with variable-refresh timing, which lowers latency. It
is best on devices with a ProMotion display. Other hosts ignore the request.

- **iPhone and iPad:** Moonlight's settings, **Vibeshine Host Options → Request VRR from Host**. Set it to
  **Yes**. The default is **No**.
- **Apple TV:** not available, because Apple TV has no variable-refresh output.

## Sleep Host

You can put the host PC to sleep from Moonlight. This needs a Vibeshine host with power actions, and the host
administrator must allow this device to use them in the host's paired device settings.

1. End every stream on the host, including Remote Monitor and Remote Input sessions (a running game can be quit
   in step 2, see below).
2. Long-press the PC and choose **Sleep Host**. The entry appears only when the host reports that sleep is
   supported and allowed for this device.
3. Confirm with **Sleep** in the "Put (PC name) to sleep?" dialog.

If an app is still running on the host (for example the game you just streamed, kept open for Resume), the entry is
called **Quit App and Sleep Host** instead. Confirm with **Quit and Sleep**: Moonlight quits that app first (unsaved
progress in it is lost) and asks the host to sleep only if quitting worked; otherwise it shows **Quitting App Failed**.

Moonlight shows **Sleep Requested** when the host accepts. If the host is busy or this device is not allowed, it
shows **Sleep Failed** with the reason. **Sleep Result Unknown** means the answer was lost: check the PC before
you try again. To wake the PC later, long-press it and choose **Wake PC** (stock Wake-on-LAN, which must be set
up on the PC).

## Video bitrate range

**Hosts:** any host. The host may apply less than you choose.

There is no client-side 500 Mbps limit. The bitrate setting goes from 0.5 to 2000 Mbps for H.264, HEVC and AV1,
and from 5 to 3000 Mbps with PyroWave. The default for your resolution and frame rate is unchanged.

- **iPhone and iPad:** move the **Bitrate** slider in Moonlight's settings. It moves in steps that grow with the
  bitrate: 0.5 Mbps up to 3 Mbps, 1 Mbps up to 10 Mbps, then 12, 15, 18, 20, 25, 30 Mbps, 10 Mbps up to 80 Mbps,
  then 100, 120, 150 Mbps, 50 Mbps up to 500 Mbps, 100 Mbps up to 1000 Mbps and 250 Mbps up to 2000 Mbps
  (2500 and 3000 Mbps with PyroWave). Moonlight Qt and Android use the same steps. A bitrate between two steps
  (for example the default for your resolution and frame rate) is shown and kept exactly until you move the slider.
- **Apple TV:** in **Settings → Apps → Moonlight → Basic Configuration**, choose **Bitrate**. The list goes up to
  2000 Mbps for every codec. The entries marked "(PyroWave)" (2500 and 3000 Mbps) apply only while PyroWave is
  the Preferred Codec; with another codec Moonlight uses 2000 Mbps instead.

Why 2000 Mbps: Sunshine and Vibeshine hosts can't encode H.264, HEVC or AV1 above about 2100 Mbps; above that
the stream may fail to start. PyroWave has no such limit on the host.

Only choose a high bitrate on a wired network that can carry it (a USB Ethernet adapter on iPhone or iPad).
GeForce Experience hosts never stream above 100 Mbps. A Sunshine or Vibeshine host can apply a lower limit that
is set on the host.

## In-stream menu and live bitrate changes

On a host that supports live bitrate changes (Vibeshine), the gesture that normally disconnects opens a menu
instead:

- **iPhone and iPad:** swipe in from the left edge of the screen. As with ending a stream, the swipe must be
  deliberate: drag at least a few centimetres to the right and let go (a tap or short drag at the edge is ignored).
- **Apple TV:** press **Play/Pause** on the remote.

On every other host these gestures disconnect at once, as in stock Moonlight. On Apple TV, a double press of the
**Menu** (Back) button always disconnects.

While the stream is starting, the tip at the bottom still names the stock action (disconnect): Moonlight only
learns whether the host supports live bitrate changes once the stream runs. When the host confirms it, a note
"Tip: Swipe from the left edge to open the stream menu" (Apple TV: "Tip: Tap the Play/Pause button on the Apple TV
Remote to open the stream menu") appears once per stream. Until then the gesture disconnects.

The menu title is the app name, with the current bitrate below it. Its entries:

| Entry | What it does |
| --- | --- |
| **Increase Bitrate** / **Decrease Bitrate** | Changes the bitrate by about 10% (at least 1 Mbps) without interrupting the stream. |
| **Set Bitrate...** | Opens a list of fixed values (5 to 500 Mbps; 800, 1000, 1500 and 2000 Mbps appear once the host has accepted more than 500 Mbps: use **Increase Bitrate** at 500 Mbps to try). The active value is marked **(current)**. |
| **Resolution...** | Lists 1280x720, 1920x1080, 2560x1440, 3840x2160 and **Native** (your screen). The stream reconnects with the new size; the game keeps running. |
| **Frame Rate...** | Lists 30, 60, 90 and 120 FPS, up to what your screen supports. The stream reconnects with the new rate. |
| **Disconnect** | Ends the stream and returns to the app list. |
| **Cancel** | Closes the menu. |

**Resolution...** and **Frame Rate...** are not offered in a stream started from a
[host session tile](#host-session-tiles) (Join, Resume session, extra monitor, input only).

With a hardware keyboard, **Ctrl + Option (Alt) + Shift + Up Arrow** raises the bitrate one step and **Ctrl +
Option (Alt) + Shift + Down Arrow** lowers it. On hosts without live bitrate changes these keys go to the host
like any other key.

**What to expect:** a note "Bitrate: N Mbps..." appears near the bottom of the stream while the host applies the
change, then "Bitrate: N Mbps". "(host limit)" after the value means the host applied less than you asked for.
"Bitrate change failed: ..." means the host refused. Changes made here apply to the running stream only. Your
saved settings stay as they are. Above 500 Mbps (up to 2000 Mbps) works only on hosts that allow it; the list shows those values once the host has accepted more than 500 Mbps.

## Statistics overlay additions

Turn on the stock **Statistics Overlay** setting (iPhone and iPad: Moonlight's settings; Apple TV: **Settings →
Apps → Moonlight → Troubleshooting**). This fork adds lines to it. Each line appears only when the host provides
the data:

- **Bitrate: N Mbps** — always shown.
- **PyroWave frames with missing packets: n/m** — PyroWave streams.
- **Glass to Glass Latency (estimate): median / 95th percentile / ± margin ms (to display submit)** — Vibeshine
  hosts that send capture timing. It estimates the time from the host capturing a frame to this device handing
  it to the display.
- **Average frame queue delay: N ms** — any host.
- **Host CPU usage: N%** and **Host GPU (name): N% load, N% encoder, N °C, VRAM N MB (N%)** — Vibeshine hosts
  that report hardware metrics.
- **Host frame limiter: ...** — Vibeshine hosts that report their frame limiter setting.
- **HDMI output: 2560x1440 @ 120.00 Hz SDR** — Apple TV streams that use
  [120 Hz HDMI Output](#120-hz-hdmi-output-apple-tv): the mode the HDMI output is in.

On other hosts the overlay shows the stock lines plus the bitrate.

## Host session tiles

A Vibeshine host with remote sessions adds tiles after the regular apps. Other hosts show no such tiles. Tap a
tile to use it:

| Tile | What it does |
| --- | --- |
| **Join (game name)** | Joins the game another device is streaming. |
| **Resume session** | Resumes the session that is running on the host. |
| **Join as extra monitor** | Gives this device its own extra virtual display on the host while another device keeps streaming. |
| **Join as input only** | Sends this device's keyboard, mouse and controllers to the host. No video is streamed. |
| **Disconnect monitor** / **Disconnect input** | Ends that session on the host. |
| **Terminate stream** | Closes the active game stream on the host. Moonlight asks "Terminate the stream?" first. |

The disconnect and terminate tiles do not open a stream. Moonlight shows the host's answer in a dialog when the
action is done. Long-press a tile for **Join** (or **Run**) and **Hide App**.

## Audio catch-up

On iPad, open Moonlight’s settings and choose **Audio catch-up → Yes** just above
**Vibeshine Host Options**. Start a new stream. The default is **No**.

If the audio queue stays at least 10 ms above the current refill target for two seconds,
Moonlight gradually removes the excess using short crossfades. The buffer still keeps
extra audio in reserve after a Wi-Fi stall. If you hear skips, turn this option off.

## Open last PC on startup

This setting is off by default. On iPhone or iPad, open Moonlight’s settings and choose **Vibeshine Host Options → Open last PC on startup → Yes**. On Apple TV, turn on **Settings → Apps → Moonlight → Vibeshine Host Options → Open last PC on startup**.

Open a paired PC’s app list. The next time Moonlight starts, it gives discovery up to five seconds to find that PC. If the PC is online and still paired, its apps appear. Otherwise you stay on the PC list. A shortcut, link or manual selection takes priority. Moonlight never wakes the PC or starts a game for this setting.

Turning it off keeps Moonlight’s usual startup behavior, including automatic selection when there is only one saved PC.

## Reconnect automatically

When the connection drops, Moonlight reconnects to the running game by itself. It also resumes the game when
you come back to Moonlight within 60 seconds after leaving the app (iPhone and iPad: the Home gesture or another
app; Apple TV: the TV/Home button). After a longer time away Moonlight shows "Stream ended after 60 s in the
background. The game is still running on the host." and returns to the app list; tap the game there to resume. This works with any host and is on by default.

- **iPhone and iPad:** Moonlight's settings, **Vibeshine Host Options → Reconnect Automatically**: **Yes** or
  **No**.
- **Apple TV:** **Settings → Apps → Moonlight → Vibeshine Host Options → Reconnect Automatically**.

**What to expect:** the stream shows "Connection lost. Reconnecting (attempt 1 of 5)..." and returns when the
host answers. Moonlight tries up to 5 times within about a minute. To give up earlier, tap **Cancel** (iPhone and
iPad) or press **Play/Pause** (Apple TV). After the last failed attempt Moonlight shows **Connection Lost**. If
the host ended the stream itself, for example because the game quit, Moonlight does not reconnect.

If the connection drops because the game exited on the host (for example you quit it from inside the game),
Moonlight asks the host whether a game is still running. If none is, the stream ends like a normal game exit,
without reconnecting and without an error message.

## Wait through network dropouts

Keeps a stream open through a short network outage instead of ending it after 10 seconds without contact, for
example while Wi-Fi roams between access points or a VPN moves between Wi-Fi and cellular. Off by default; it
works with any host, but only helps when the host also waits longer (see below).

- **iPhone and iPad:** Moonlight's settings, **Vibeshine Host Options → Wait Through Network Dropouts**: **Off**,
  **15 s**, **20 s**, **30 s** or **60 s**.
- **Apple TV:** **Settings → Apps → Moonlight → Vibeshine Host Options → Wait Through Network Dropouts**: Off (10
  seconds), 15, 20, 30 or 60 seconds.

**What to expect:** during the outage the picture freezes and input does not reach the host; when the network
returns within the wait, the stream continues where it was, without a reconnect. If the wait runs out, the stream
ends (or, with [Reconnect Automatically](#reconnect-automatically), starts reconnecting) and the error says "The
connection stayed silent for longer than the N-second wait set in "Wait Through Network Dropouts", or the host
ended the session".

**The host must wait too.** The host has its own timeouts and ends the session when they run out first; with their
defaults it drops a silent client after about 5 to 10 seconds, so without raising them this setting changes nothing.
Set them (in milliseconds) at least as long as the wait you choose here:

- **Vibeshine:** **Ping Timeout** (`ping_timeout`, 10000 by default) *and* **Control Peer Timeout**
  (`control_peer_timeout`, 0 by default) in the Web UI under **Configuration → Network**, or e.g.
  `ping_timeout = 30000` and `control_peer_timeout = 30000` in its config file. With Control Peer Timeout left at 0
  the host's control connection gives up after about 5 seconds of silence.
- **Sunshine v2026.1214 or newer:** **Ping Timeout** (`ping_timeout`, Configuration → Network) is enough.
  Older Sunshine releases drop a silent client after about 5 seconds whatever Ping Timeout says.

Otherwise Moonlight waits for nothing.

## Native touch and Apple Pencil

On hosts that accept touch and pen input (for example Sunshine or Vibeshine on Windows), Moonlight can send
your fingers as real touch points and the Apple Pencil as a real pen. Other hosts get the stock mouse emulation.
These settings are on iPhone and iPad only.

- **Fingers:** set **Touch Mode** to **Touchscreen**. Each finger is then sent as its own touch point. Pinch to
  zoom of the stream picture is off while this is active.
- **Apple Pencil:** stock Moonlight already sends the Pencil as a pen with pressure, tilt and hover. This fork
  adds an eraser, a side button and the **Treat Pencil as Pen** switch. Leave the switch on **Yes** (the
  default).
  - A double tap on the Pencil switches between pen and eraser. This needs a Pencil with the double-tap gesture.
  - A squeeze acts as the pen's side button for one stroke: squeeze, then draw. This needs an Apple Pencil Pro and
    iPadOS 17.5 or later.
  - Both gestures follow your Apple Pencil preferences in the iPadOS Settings app, so a gesture set to "Off"
    there is ignored.
  - Set **Treat Pencil as Pen** to **No** to make the Pencil behave like a finger.

## Rumble feel and rumble intensity

These settings shape the rumble of game controllers, including trigger rumble. They work with any host.

- **iPhone and iPad:** Moonlight's settings, above **Vibeshine Host Options**.
- **Apple TV:** **Settings → Apps → Moonlight**, group **Rumble**.

| Setting | Choices | Default |
| --- | --- | --- |
| **Rumble feel** | **Original** plays rumble as the host sends it. **Haptic** lifts quiet detail and keeps short pulses crisp, for a DualSense-like feel. | Original |
| **Controller rumble intensity** | 0% to 200% in 5% steps. 100% is the original strength and 0% turns rumble off. It is applied after Rumble feel. | 100% |

To check it, play a game with rumble and compare 100% with 200%, or **Original** with **Haptic**.

## Stick outer dead zone and trigger dead zone

These settings help with worn sticks and triggers that press by themselves. They work with any host,
apply to every game controller (not to the on-screen controls) and take effect at the next stream.

- **iPhone and iPad:** Moonlight's settings, below **Controller rumble intensity**.
- **Apple TV:** **Settings → Apps → Moonlight**, group **Dead zones**.

| Setting | Choices | Default |
| --- | --- | --- |
| **Stick outer dead zone** | 0% to 50%. A stick pushed to (100% − the setting) of its travel already sends full deflection; the travel below is stretched to match and the direction is kept. Raise it if a worn stick never reaches full speed (at 10%, a stick that only gets to 90% still reaches full). It leaves less room for fine aim near the edge. | 0% (off) |
| **Trigger dead zone** | 0% to 30%. Presses up to it read as released; the rest of the pull is stretched so a full pull still sends full. Raise it if a resting trigger presses by itself. | 0% (off) |

To check it, open a gamepad tester on the host (for example the controller page in Steam's settings).

## Other Wake Addresses

Any host; this happens only on your device.

**Wake PC** sends a Wake-on-LAN packet to the MAC address the host reported while it was online. If the PC has
another network adapter that can wake it while the one used for streaming cannot (for example a wired port next to
the Wi-Fi card that you stream over), add that adapter's MAC address and **Wake PC** wakes the PC through both.

1. Long-press the PC and choose **Other Wake Addresses**.
2. Type the MAC addresses, separated by commas or spaces: `00:11:22:33:44:55`, `00-11-22-33-44-55` and
   `001122334455` all work, up to 8.
3. Choose **Save**. Leave the field empty to remove them.

A MAC address that is not valid is refused: the dialog opens again with a message and what you typed. The
addresses are listed under the PC's status in its long-press menu and are removed with the PC (**Remove Host**). On Windows, the MAC address of an adapter is the "Physical
address" in `ipconfig /all`; the adapter must have Wake-on-LAN turned on.

## moonlight:// links

A link can start a stream:

```
moonlight://stream?host=<name, UUID, server ID or address>&app=<app name>
```

For example `moonlight://stream?host=GamingPC&app=Desktop`. Write `host` and `app` in lower case. Write a space
in an app name as `%20`. Upper and lower case do not matter in the PC and app names. A PC name may have up to
64 characters, including spaces and accented or other letters, but no control or formatting characters
(such as line breaks or invisible text-direction marks) and none of `/ \ ? # @`, and it can't be only
spaces. It must match the name of a paired PC exactly (apart from upper/lower case). Encode spaces and
other special characters with `%`, for example `host=Gaming%20PC`, or `host=B%C3%BCro` for "Büro".

On iPhone and iPad, put the link in a Shortcut, a note, a web page or a home screen launcher. On Apple TV the
link has to be opened by another app. Links work with any host.

**What happens**

1. Moonlight opens and asks **Start streaming?** with the app and host name. Choose **Yes**.
2. If another app is running on the host, Moonlight asks before it quits that app.
3. The stream starts with your normal settings.

**Rules**

- The PC must already be paired on this device. Moonlight never contacts a PC it does not know.
- The app must be in the PC's app list as Moonlight last saw it. Open the PC once in Moonlight if the app is
  new.
- Only `stream` links are accepted. Links that pair or quit are rejected.
- If the name matches more than one paired PC, use the PC's UUID in the link.
- A link is refused while a stream is running.

If something is wrong, Moonlight shows **Cannot Open Link** with the reason. A malformed link, or a host that
breaks the name rule above, gives "Invalid moonlight:// link", followed by the rule. If two paired PCs share the
name, the reason is "More than one paired computer matches …"; use the UUID instead.

## Debug logging and log export

Debug logging writes a detailed log file for troubleshooting. It is off by default. Secrets, the client unique
id and typed keys are never logged.

**iPhone and iPad**

1. In Moonlight's settings, scroll to **Debug logging** at the bottom and set **Enable debug logging** to
   **Yes**. It takes effect at once.
2. Reproduce the problem.
3. Return to the settings and tap **Export logs (ZIP)**. The share sheet opens with a file named
   `Moonlight-logs-<date>-<time>.zip`. Save it to Files or send it.

The ZIP contains system information, the newest debug log files and the system log of the current run. Host IP
and MAC addresses, pairing data, session keys, the client unique id and tokens are removed. A line under the
button confirms the export, for example "Exported 2 log file(s) and system information."

**Apple TV**

1. Open **Settings → Apps → Moonlight**, group **Debug logging**, and turn on **Enable debug logging**. It takes
   effect when you return to Moonlight.
2. Reproduce the problem.
3. Apple TV has no share sheet, so the logs cannot be exported from the app. Pair the Apple TV with Xcode on a
   Mac, open **Devices and Simulators**, select Moonlight, choose **Download Container** and look in
   `Library/Caches/Logs`. The Console app on the Mac also shows the live log.

Turn debug logging off again when you are done.

## 120 Hz HDMI output (Apple TV)

**Apple TV only, experimental, off by default. Any host** (the host only sees a 120 FPS request).

tvOS normally runs the HDMI output at 60 Hz, so Moonlight limits a 120 FPS stream to 60 FPS. With this setting,
Moonlight switches the Apple TV's HDMI output to a 120 Hz mode of the stream's size for the stream and back to
your usual mode afterwards. It works only for **1080p** and **1440p** streams (Apple TV has no 4K 120 Hz output),
and only when the TV offers that mode to the Apple TV (an HDMI 2.1 or 1440p120-capable TV or monitor).

1. **Settings → Apps → Moonlight → Basic Configuration → Stream Resolution**: **1080p** or **1440p**.
2. **Frame Rate**: **120 FPS**.
3. **120 Hz Output (Experimental) → 120 Hz HDMI Output**: on.
4. Start a stream. The TV switches to 120 Hz before the stream starts (the screen may go black for a moment)
   and back when you end the stream or leave Moonlight with the TV/Home button. With **Reconnect
   Automatically**, coming back within 60 seconds switches to 120 Hz again.

**How to tell it works:** turn on **Troubleshooting → Statistics Overlay**. It shows a line like **HDMI output:
2560x1440 @ 120.00 Hz SDR** and an incoming frame rate near 120 FPS. Many TVs also show the input's refresh rate
in their info banner. If the host switches to HDR during the stream, Moonlight uses a 120 Hz **HDR10** mode when
the TV offers one and stays in the SDR mode otherwise.

**When the TV offers no such mode**, or the resolution is 4K or 720p, nothing is switched and 120 FPS is limited
as before (usually to 60 FPS). The in-stream menu's **Frame Rate** list offers 120 FPS only when it can be
used.

**Private API:** tvOS has no public way to choose an HDMI mode. This setting uses a private tvOS interface
(`CADisplay`), which is fine for this sideloaded build but would not be allowed in the App Store. Moonlight looks it
up while running and checks every part first: if a tvOS update removes or changes it, the setting simply does
nothing. If Moonlight crashes or is force-quit during a stream, the TV can stay at 120 Hz: set your usual format
again in **Settings → Video and Audio → Format**.

Ported from [lajoerkk/moonlight-120hz](https://github.com/lajoerkk/moonlight-120hz), which reports good results at
1440p SDR on an Apple TV 4K (3rd generation) and unstable HDR at 120 Hz; prefer SDR.
