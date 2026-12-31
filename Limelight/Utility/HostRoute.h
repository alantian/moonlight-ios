// Based on DELOS-STREAM/DELOS-apple 6a5ad22dd8 and d741465926.
// Keep the classification independent of the live network for unit tests.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef enum {
    HostRouteUnknown, // no unambiguous route, use the previous VPN heuristic
    HostRouteAuto,    // normal interface, let common-c resolve the destination
    HostRouteLocal,
    HostRouteRemote
} HostRoute;

static inline HostRoute ClassifyHostRoute(const char* name, bool pointToPoint, unsigned mtu,
                                          const uint8_t* host, const uint8_t* local,
                                          const uint8_t* mask, size_t size) {
    static const uint8_t nat64[12] = {0, 0x64, 0xff, 0x9b};
    if (size == 16 && !memcmp(host, nat64, sizeof(nat64))) return HostRouteRemote;
    if (!name || !local || (size != 4 && size != 16)) return HostRouteUnknown;

    // A 1492-byte PPPoE link still fits a full-size video packet.
    if (pointToPoint || (mtu && mtu < 1492)) return HostRouteRemote;
    static const char* const tunnels[] = {"utun", "ipsec", "ppp", "tun", "tap", "feth", "zt", "pdp_ip"};
    for (size_t i = 0; i < sizeof(tunnels) / sizeof(tunnels[0]); ++i) {
        if (strncmp(name, tunnels[i], strlen(tunnels[i])) == 0) return HostRouteRemote;
    }

    if (!mask || !mask[0]) return HostRouteAuto;
    for (size_t i = 0; i < size; ++i) {
        if ((host[i] ^ local[i]) & mask[i]) return HostRouteAuto;
    }
    return HostRouteLocal;
}

static inline int HostRoutePacketSize(HostRoute route) {
    return route == HostRouteRemote ? 1024 : 1392;
}
