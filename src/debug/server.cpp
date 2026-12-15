// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  server.cpp
//  Created by erhusoft on 2026-12-13.

#include "debug/server.h"
#include <algorithm>
#include <array>
#include <cstring>
#include <iomanip>
#include <mutex>
#include <random>
#include <sstream>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
namespace {
using SocketHandle = SOCKET;
constexpr SocketHandle kInvalidSocket = INVALID_SOCKET;
void closeSocket(SocketHandle fd) { if (fd != kInvalidSocket) closesocket(fd); }
void setNonBlocking(SocketHandle fd) {
    u_long mode = 1;
    ioctlsocket(fd, FIONBIO, &mode);
}
int pollSockets(WSAPOLLFD* fds, std::size_t count, int timeoutMs) {
    return WSAPoll(fds, static_cast<unsigned long>(count), timeoutMs);
}
int recvBytes(SocketHandle fd, char* buf, std::size_t len) {
    return ::recv(fd, buf, static_cast<int>(len), 0);
}
int sendBytes(SocketHandle fd, const char* buf, std::size_t len) {
    return ::send(fd, buf, static_cast<int>(len), 0);
}
using PollFd = WSAPOLLFD;
} // namespace
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
namespace {
using SocketHandle = int;
constexpr SocketHandle kInvalidSocket = -1;
void closeSocket(SocketHandle fd) { if (fd != kInvalidSocket) ::close(fd); }
void setNonBlocking(SocketHandle fd) {
    int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags >= 0) ::fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}
int pollSockets(pollfd* fds, std::size_t count, int timeoutMs) {
    return ::poll(fds, static_cast<nfds_t>(count), timeoutMs);
}
ssize_t recvBytes(SocketHandle fd, char* buf, std::size_t len) {
    return ::recv(fd, buf, len, 0);
}
ssize_t sendBytes(SocketHandle fd, const char* buf, std::size_t len) {
    return ::send(fd, buf, len, 0);
}
using PollFd = pollfd;
} // namespace
#endif

namespace atg {
namespace {
struct ServerState {
    std::mutex mutex;
    SocketHandle listenFd = kInvalidSocket;
    std::vector<SocketHandle> clients;
    std::uint16_t boundPort = 0;
    DebugServerMode mode = DebugServerMode::none;
    std::string token;
};

ServerState& state() {
    static ServerState s;
    return s;
}

std::string generateToken() {
    std::random_device rd;
    std::mt19937_64 gen(rd());
    std::uniform_int_distribution<std::uint64_t> dist;
    std::ostringstream oss;
    oss << std::hex << std::setfill('0') << std::setw(16) << dist(gen);
    return oss.str();
}
} // namespace

bool DebugServer::start(DebugServerMode mode, std::uint16_t port) {
    if (mode == DebugServerMode::none) {
        stop();
        return false;
    }
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.listenFd != kInvalidSocket) return true;

#ifdef _WIN32
    WSADATA wsa{};
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) return false;
#endif

    SocketHandle fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd == kInvalidSocket) return false;

    int reuse = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));
    setNonBlocking(fd);

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = (mode == DebugServerMode::local) ? htonl(INADDR_LOOPBACK) : htonl(INADDR_ANY);

    if (::bind(fd, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) != 0) {
        closeSocket(fd);
        return false;
    }
    if (::listen(fd, 8) != 0) {
        closeSocket(fd);
        return false;
    }

    sockaddr_in bound{};
    socklen_t len = sizeof(bound);
    if (::getsockname(fd, reinterpret_cast<sockaddr*>(&bound), &len) != 0) {
        closeSocket(fd);
        return false;
    }

    s.listenFd = fd;
    s.boundPort = ntohs(bound.sin_port);
    s.mode = mode;
    s.token = generateToken();
    return true;
}

void DebugServer::stop() {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    for (auto c : s.clients) closeSocket(c);
    s.clients.clear();
    if (s.listenFd != kInvalidSocket) {
        closeSocket(s.listenFd);
        s.listenFd = kInvalidSocket;
    }
    s.boundPort = 0;
    s.mode = DebugServerMode::none;
    s.token.clear();
}

bool DebugServer::isRunning() {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.listenFd != kInvalidSocket;
}

std::uint16_t DebugServer::port() {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    return s.boundPort;
}

std::string DebugServer::url() {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.listenFd == kInvalidSocket) return {};
    std::ostringstream oss;
    oss << "ag://127.0.0.1:" << s.boundPort << "?token=" << s.token;
    return oss.str();
}

std::size_t DebugServer::poll(std::uint32_t timeoutMs) {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.listenFd == kInvalidSocket) return 0;

    std::vector<PollFd> fds;
    fds.reserve(1 + s.clients.size());
    fds.push_back(PollFd{s.listenFd, POLLIN, 0});
    for (auto c : s.clients) fds.push_back(PollFd{c, POLLIN, 0});

    int ready = pollSockets(fds.data(), fds.size(), static_cast<int>(timeoutMs));
    if (ready <= 0) return 0;

    std::size_t handled = 0;
    if ((fds[0].revents & POLLIN) != 0) {
        sockaddr_in peer{};
        socklen_t len = sizeof(peer);
        SocketHandle client = ::accept(s.listenFd, reinterpret_cast<sockaddr*>(&peer), &len);
        if (client != kInvalidSocket) {
            setNonBlocking(client);
            s.clients.push_back(client);
            ++handled;
        }
    }

    std::vector<SocketHandle> closed;
    for (std::size_t i = 1; i < fds.size(); ++i) {
        if ((fds[i].revents & (POLLIN | POLLHUP | POLLERR)) == 0) continue;
        std::array<char, 256> buf{};
        auto n = recvBytes(fds[i].fd, buf.data(), buf.size() - 1);
        if (n <= 0) {
            closed.push_back(fds[i].fd);
            ++handled;
            continue;
        }
        std::string cmd(buf.data(), static_cast<std::size_t>(n));
        std::string reply = "OK\n";
        if (cmd.rfind("PING", 0) == 0) reply = "PONG\n";
        else if (cmd.rfind("INFO", 0) == 0) reply = "AtomicGraph\n";
        (void)sendBytes(fds[i].fd, reply.data(), reply.size());
        ++handled;
    }

    for (auto fd : closed) {
        closeSocket(fd);
        std::erase(s.clients, fd);
    }
    return handled;
}
}
