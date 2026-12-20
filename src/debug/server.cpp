// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  server.cpp
//  Created by erhusoft on 2026-12-13.

#include "debug/server.h"
#include "subgraphs/graph.h"
#include <algorithm>
#include <array>
#include <cerrno>
#include <iomanip>
#include <mutex>
#include <random>
#include <sstream>
#include <string_view>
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
bool wouldBlock() { return WSAGetLastError() == WSAEWOULDBLOCK; }
void suppressSigPipe(SocketHandle) {}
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
#ifdef MSG_NOSIGNAL
    return ::send(fd, buf, len, MSG_NOSIGNAL);
#else
    return ::send(fd, buf, len, 0);
#endif
}
bool wouldBlock() { return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR; }
void suppressSigPipe(SocketHandle fd) {
#ifdef SO_NOSIGPIPE
    const int enabled = 1;
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
#else
    (void)fd;
#endif
}
using PollFd = pollfd;
} // namespace
#endif

namespace atg {
namespace {
struct Client {
    SocketHandle fd;
    std::string request;
    std::string reply;
    std::size_t sent = 0;
};

struct ServerState {
    std::mutex mutex;
    SocketHandle listenFd = kInvalidSocket;
    std::vector<Client> clients;
    std::uint16_t boundPort = 0;
    DebugServerMode mode = DebugServerMode::none;
    std::string token;
};

ServerState& state() {
    static ServerState s;
    return s;
}

constexpr std::string_view dictCommand = "GRAPH/DICT";

std::string makeReply(std::string_view command, const ServerState& server, const Graph* graph) {
    if (command.ends_with('\r')) command.remove_suffix(1);
    if (command.starts_with("PING")) return "PONG\n";
    if (command.starts_with("INFO")) return "AtomicGraph\n";
    if (command.starts_with(dictCommand)) {
        command.remove_prefix(dictCommand.size());
        if (!command.starts_with(' ') || command.substr(1) != server.token) return "ERR token\n";
        if (!graph) return "ERR no graph\n";
        return graph->graphDictDescription() + '\n';
    }
    return "OK\n";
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
    for (const auto& client : s.clients) closeSocket(client.fd);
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
    return poll(timeoutMs, nullptr);
}

std::size_t DebugServer::poll(std::uint32_t timeoutMs, const Graph* graph) {
    auto& s = state();
    std::lock_guard<std::mutex> lock(s.mutex);
    if (s.listenFd == kInvalidSocket) return 0;

    std::vector<PollFd> fds;
    fds.reserve(1 + s.clients.size());
    fds.push_back(PollFd{s.listenFd, POLLIN, 0});
    for (const auto& client : s.clients) {
        const short events = client.reply.empty() ? POLLIN : POLLOUT;
        fds.push_back(PollFd{client.fd, events, 0});
    }

    int ready = pollSockets(fds.data(), fds.size(), static_cast<int>(timeoutMs));
    if (ready <= 0) return 0;

    std::size_t handled = 0;
    if ((fds[0].revents & POLLIN) != 0) {
        sockaddr_in peer{};
        socklen_t len = sizeof(peer);
        SocketHandle client = ::accept(s.listenFd, reinterpret_cast<sockaddr*>(&peer), &len);
        if (client != kInvalidSocket) {
            setNonBlocking(client);
            suppressSigPipe(client);
            s.clients.push_back(Client{client, {}, {}, 0});
            ++handled;
        }
    }

    for (std::size_t i = 1; i < fds.size(); ++i) {
        const auto events = fds[i].revents;
        if (events == 0) continue;
        auto& client = s.clients[i - 1];
        auto disconnect = [&] {
            closeSocket(client.fd);
            client.fd = kInvalidSocket;
            ++handled;
        };

        if ((events & (POLLERR | POLLNVAL)) != 0 || ((events & POLLHUP) != 0 && (events & POLLIN) == 0)) {
            disconnect();
            continue;
        }
        if ((events & POLLIN) != 0 && client.reply.empty()) {
            std::array<char, 256> buf{};
            auto n = recvBytes(client.fd, buf.data(), buf.size());
            if (n <= 0) {
                if (n == 0 || !wouldBlock()) disconnect();
                continue;
            }
            client.request.append(buf.data(), static_cast<std::size_t>(n));
            for (auto newline = client.request.find('\n'); newline != std::string::npos;
                 newline = client.request.find('\n')) {
                if (newline != 0) {
                    client.reply += makeReply(std::string_view(client.request).substr(0, newline), s, graph);
                    ++handled;
                }
                client.request.erase(0, newline + 1);
            }
            if (!client.request.empty()) {
                const bool partialDict = dictCommand.starts_with(client.request) || client.request.starts_with(dictCommand);
                if (!partialDict || client.request.size() > dictCommand.size() + s.token.size() + 2) {
                    client.reply += makeReply(client.request, s, nullptr);
                    client.request.clear();
                    ++handled;
                }
            }
        }

        if (!client.reply.empty()) {
            constexpr std::size_t maxSend = 64 * 1024;
            const auto remaining = client.reply.size() - client.sent;
            auto n = sendBytes(client.fd, client.reply.data() + client.sent, std::min(remaining, maxSend));
            if (n < 0) {
                if (!wouldBlock()) disconnect();
                continue;
            }
            client.sent += static_cast<std::size_t>(n);
            if (client.sent == client.reply.size()) {
                client.reply.clear();
                client.sent = 0;
            }
        }
    }

    std::erase_if(s.clients, [](const Client& client) { return client.fd == kInvalidSocket; });
    return handled;
}
}
