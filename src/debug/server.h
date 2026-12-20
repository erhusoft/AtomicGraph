// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  server.h
//  Created by erhusoft on 2026-12-13.

#pragma once
#include <cstddef>
#include <cstdint>
#include <string>
namespace atg {
class Graph;

/// Bind mode for ``DebugServer::start``.
enum class DebugServerMode : std::uint32_t {
    /// Disabled (do not bind a socket).
    none = 0,
    /// Bind to loopback (`127.0.0.1`).
    local = 1,
    /// Bind to all interfaces (`0.0.0.0`).
    network = 2,
};

/// Cross-platform non-blocking TCP debug server.
class DebugServer {
public:
    /// Starts the TCP listener on `port` (`0` requests an ephemeral port). Returns `true` if running.
    static bool start(DebugServerMode mode = DebugServerMode::local, std::uint16_t port = 0);
    /// Stops the listener and closes all connected client sockets.
    static void stop();
    /// Returns `true` while the debug server is actively listening.
    static bool isRunning();
    /// Returns the bound TCP port, or `0` if stopped.
    static std::uint16_t port();
    /// Returns the connection URL (`ag://127.0.0.1:<port>?token=<hex>`), or empty if stopped.
    static std::string url();
    /// Polls the listener and active client sockets for up to `timeoutMs` ms, returning handled events.
    static std::size_t poll(std::uint32_t timeoutMs = 0);
    /// Polls with a graph available to authenticated GRAPH/DICT requests during this call.
    static std::size_t poll(std::uint32_t timeoutMs, const Graph* graph);
};
}
