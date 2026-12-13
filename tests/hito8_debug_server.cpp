#include "debug/server.h"
#include "tests/check.h"
#include <arpa/inet.h>
#include <array>
#include <cstring>
#include <netinet/in.h>
#include <string>
#include <sys/socket.h>
#include <unistd.h>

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
    int client = ::socket(AF_INET, SOCK_STREAM, 0);
    CHECK(client >= 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    CHECK(::connect(client, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0);

    CHECK(atg::DebugServer::poll(50) >= 1); // accept
    const char* ping = "PING\n";
    CHECK(::send(client, ping, std::strlen(ping), 0) == static_cast<ssize_t>(std::strlen(ping)));
    CHECK(atg::DebugServer::poll(50) >= 1); // read + reply

    std::array<char, 64> buf{};
    auto n = ::recv(client, buf.data(), buf.size() - 1, 0);
    CHECK(n > 0);
    CHECK(std::string(buf.data(), static_cast<std::size_t>(n)) == "PONG\n");

    ::close(client);
    (void)atg::DebugServer::poll(20); // cleanup closed client

    atg::DebugServer::stop();
    CHECK(!atg::DebugServer::isRunning());
    CHECK(atg::DebugServer::port() == 0);
    CHECK(atg::DebugServer::url().empty());
    return 0;
}
