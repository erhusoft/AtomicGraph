#include "atomicgraph/atg_c.h"
#include "debug/server.h"
#include "tests/check.h"
#include <array>
#include <cstring>
#include <string>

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
int sendBytes(SocketHandle fd, const char* data, std::size_t len) {
    return ::send(fd, data, static_cast<int>(len), 0);
}
int recvBytes(SocketHandle fd, char* data, std::size_t len) {
    return ::recv(fd, data, static_cast<int>(len), 0);
}
} // namespace
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
namespace {
using SocketHandle = int;
constexpr SocketHandle kInvalidSocket = -1;
void closeSocket(SocketHandle fd) { if (fd != kInvalidSocket) ::close(fd); }
ssize_t sendBytes(SocketHandle fd, const char* data, std::size_t len) {
    return ::send(fd, data, len, 0);
}
ssize_t recvBytes(SocketHandle fd, char* data, std::size_t len) {
    return ::recv(fd, data, len, 0);
}
} // namespace
#endif

int main() {
    atg::DebugServer::stop();
    CHECK(!atg::DebugServer::isRunning());
    CHECK(atg::DebugServer::port() == 0);
    CHECK(atg::DebugServer::url().empty());
    CHECK(atg::DebugServer::poll(0) == 0);

    // Start on ephemeral loopback port.
    CHECK(atg::DebugServer::start(atg::DebugServerMode::local, 0));
    CHECK(atg::DebugServer::isRunning());
    auto port = atg::DebugServer::port();
    CHECK(port > 0);
    auto u = atg::DebugServer::url();
    CHECK(u.find("ag://127.0.0.1:" + std::to_string(port) + "?token=") == 0);

    // Connect a TCP client, send PING, and receive PONG through poll().
    SocketHandle client = ::socket(AF_INET, SOCK_STREAM, 0);
    CHECK(client != kInvalidSocket);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    CHECK(::connect(client, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0);

    CHECK(atg::DebugServer::poll(50) >= 1); // accept
    const char* ping = "PING\n";
    auto sent = sendBytes(client, ping, std::strlen(ping));
    CHECK(sent > 0 && static_cast<std::size_t>(sent) == std::strlen(ping));
    CHECK(atg::DebugServer::poll(50) >= 1); // read + reply

    std::array<char, 64> buf{};
    auto n = recvBytes(client, buf.data(), buf.size() - 1);
    CHECK(n > 0);
    CHECK(std::string(buf.data(), static_cast<std::size_t>(n)) == "PONG\n");

    atg_graph_t* graph = nullptr;
    CHECK(atg_graph_create(&graph) == ATG_OK);
    atg_string_t dict{};
    CHECK(atg_graph_copy_dict_description(graph, 0, &dict) == ATG_OK);

    auto send = [&](const std::string& request) {
        CHECK(sendBytes(client, request.data(), request.size()) == static_cast<decltype(n)>(request.size()));
    };
    auto receiveLine = [&] {
        std::string reply;
        while (!reply.ends_with('\n')) {
            auto count = recvBytes(client, buf.data(), buf.size());
            CHECK(count > 0);
            reply.append(buf.data(), static_cast<std::size_t>(count));
        }
        return reply;
    };
    std::size_t handled = 0;
    send("GRAPH/DICT wrong\n");
    CHECK(atg_debug_server_poll_graph(graph, 50, &handled) == ATG_OK && handled == 1);
    CHECK(receiveLine() == "ERR token\n");

    const auto token = u.substr(u.find("?token=") + 7);
    send("GRAPH/");
    CHECK(atg_debug_server_poll_graph(graph, 50, &handled) == ATG_OK && handled == 0);
    send("DICT " + token + "\n");
    CHECK(atg_debug_server_poll_graph(graph, 50, &handled) == ATG_OK && handled == 1);
    CHECK(receiveLine() == std::string(dict.data, dict.len) + '\n');

    send("GRAPH/DICT " + token + "\n");
    CHECK(atg_debug_server_poll(50, &handled) == ATG_OK && handled == 1);
    CHECK(receiveLine() == "ERR no graph\n");
    atg_string_free(dict);
    atg_graph_destroy(graph);

    closeSocket(client);
    (void)atg::DebugServer::poll(20); // cleanup closed client

    atg::DebugServer::stop();
    CHECK(!atg::DebugServer::isRunning());
    CHECK(atg::DebugServer::port() == 0);
    CHECK(atg::DebugServer::url().empty());
    return 0;
}
