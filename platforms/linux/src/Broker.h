#pragma once
#include <nlohmann/json.hpp>
#include <chrono>
#include <optional>
#include <string>

namespace zhuyintype {
// One outstanding request; a failed exchange is never replayed.
class Broker {
public:
    Broker() = default;
    ~Broker();
    Broker(const Broker &) = delete;
    Broker &operator=(const Broker &) = delete;
    bool connect();
    bool connected() const { return fd_ >= 0; }
    int fd() const { return fd_; }
    // Changes with every connection (a new socket may get the closed one's number).
    uint64_t generation() const { return generation_; }
    void disconnect();
    // The host did not reply in time a moment ago: `connect` fails until it has had time to recover.
    bool paused() const;
    std::optional<nlohmann::json> request(const std::string &context, const char *op,
                                         nlohmann::json fields = nlohmann::json::object());
    static std::string endpoint();
    // Starts the host (`zhuyintype --background`) when nothing serves the default endpoint, at most once every few
    // seconds.  Never for an endpoint chosen with ZT_IME_SOCKET (tests run their own host).
    static void launchHost();
private:
    int fd_ = -1;
    int64_t id_ = 0;
    uint64_t generation_ = 0;
    std::chrono::steady_clock::time_point pausedUntil_{};
};
}
