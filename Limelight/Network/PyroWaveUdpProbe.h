// Vibeshine PyroWave UDP probe (GET /pyrowave-udp-probe), ported from Nonary
// Moonlight Qt app/backend/pyrowaveudpprobe.* and NvHTTP::probePyroWaveUdp (GPLv3).
// Objective-C++ only. Call only for hosts that advertise PyroWaveUdpProbeVersion=1.
#pragma once

#import "HttpManager.h"
#include "pyrowavelinkpolicy.h"

#include <atomic>

namespace PyroWaveUdp {
// Pin the IPv4-first probe destination for every pass, including route lookup.
NSString* probeAddress(NSString* host, const std::atomic<bool>& cancelled, int& packetSize);

// Runs one probe: opens an ephemeral UDP receiver for the host's address family,
// asks the paired host over pinned HTTPS to send kbps for 2 s as packetSize-byte
// payloads, and grades the received sequence numbers. With useHandshake
// (PyroWaveUdpHandshakeVersion=1) the receiver first sends the token to the
// sender port announced in X-PyroWave-Udp-Port, so no unsolicited inbound UDP is
// needed. With burstFps (PyroWaveUdpProbeBurstVersion=1) the host sends the same
// packets as frames paced at paceKbps; only loss is meaningful then.
// Blocking (about 2-6 s); never call on the main thread. Throws std::runtime_error.
PyroWaveLink::Result probe(HttpManager* http, NSString* hostAddress, int kbps, int packetSize,
                           const std::atomic<bool>& cancelled, bool useHandshake,
                           int burstFps = 0, int paceKbps = 0);
}
