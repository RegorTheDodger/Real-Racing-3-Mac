#include "discord_rpc.h"
#include "config.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <sys/socket.h>
#include <sys/un.h>
#include <poll.h>
#include <unistd.h>

#include <cerrno>
#include <cstdlib>
#endif

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <sstream>

namespace {

constexpr uint32_t kIpcOpHandshake = 0;
constexpr uint32_t kIpcOpFrame     = 1;
constexpr uint32_t kIpcOpClose     = 2;
constexpr uint32_t kIpcOpPing      = 3;
constexpr uint32_t kIpcOpPong      = 4;

#ifdef _WIN32
bool WriteAllPipe(HANDLE h, const uint8_t* data, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        DWORD chunk = 0;
        if (!WriteFile(h, data + sent, static_cast<DWORD>(len - sent), &chunk, nullptr) || chunk == 0) {
            return false;
        }
        sent += chunk;
    }
    return true;
}

bool ReadExactPipe(HANDLE h, uint8_t* dst, size_t len, const std::atomic<bool>& stop, int timeout_ms) {
    size_t got = 0;
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (got < len && !stop.load(std::memory_order_acquire)) {
        DWORD avail = 0;
        if (!PeekNamedPipe(h, nullptr, 0, nullptr, &avail, nullptr)) {
            return false;
        }
        if (avail == 0) {
            if (std::chrono::steady_clock::now() >= deadline) return false;
            Sleep(25);
            continue;
        }
        DWORD to_read = static_cast<DWORD>(std::min<size_t>(avail, len - got));
        DWORD n = 0;
        if (!ReadFile(h, dst + got, to_read, &n, nullptr) || n == 0) {
            return false;
        }
        got += n;
    }
    return got == len;
}

bool ReadIpcFrame(HANDLE h, uint32_t& out_op, std::string& out_body,
                  const std::atomic<bool>& stop, int timeout_ms) {
    uint8_t hdr[8]{};
    if (!ReadExactPipe(h, hdr, sizeof(hdr), stop, timeout_ms)) return false;
    uint32_t op = 0, len = 0;
    std::memcpy(&op, hdr, 4);
    std::memcpy(&len, hdr + 4, 4);
    if (len > 1024 * 1024) return false;
    out_body.assign(len, '\0');
    if (len > 0 && !ReadExactPipe(h, reinterpret_cast<uint8_t*>(out_body.data()), len, stop, timeout_ms)) {
        return false;
    }
    out_op = op;
    return true;
}

HANDLE ConnectDiscordPipe() {
    for (int idx = 0; idx < 10; ++idx) {
        wchar_t path[64]{};
        swprintf_s(path, L"\\\\.\\pipe\\discord-ipc-%d", idx);
        HANDLE h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        if (h != INVALID_HANDLE_VALUE) {
            return h;
        }
    }
    return INVALID_HANDLE_VALUE;
}
#else

// Discord on macOS/Linux exposes the same IPC protocol over UNIX sockets at
// $TMPDIR/discord-ipc-<n> (with /tmp as the fallback location).
bool WriteAllSock(int fd, const uint8_t* data, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        const ssize_t n = ::send(fd, data + sent, len - sent, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return false;
        }
        sent += static_cast<size_t>(n);
    }
    return true;
}

bool ReadExactSock(int fd, uint8_t* dst, size_t len, const std::atomic<bool>& stop, int timeout_ms) {
    size_t got = 0;
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (got < len && !stop.load(std::memory_order_acquire)) {
        const auto now = std::chrono::steady_clock::now();
        if (now >= deadline) return false;
        pollfd pfd{};
        pfd.fd = fd;
        pfd.events = POLLIN;
        const int wait_ms = static_cast<int>(
            std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count());
        const int pr = ::poll(&pfd, 1, std::max(1, std::min(wait_ms, 250)));
        if (pr < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (pr == 0) continue;
        if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) return false;
        const ssize_t n = ::recv(fd, dst + got, len - got, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return false;
        }
        got += static_cast<size_t>(n);
    }
    return got == len;
}

bool ReadIpcFrame(int fd, uint32_t& out_op, std::string& out_body,
                  const std::atomic<bool>& stop, int timeout_ms) {
    uint8_t hdr[8]{};
    if (!ReadExactSock(fd, hdr, sizeof(hdr), stop, timeout_ms)) return false;
    uint32_t op = 0, len = 0;
    std::memcpy(&op, hdr, 4);
    std::memcpy(&len, hdr + 4, 4);
    if (len > 1024 * 1024) return false;
    out_body.assign(len, '\0');
    if (len > 0 && !ReadExactSock(fd, reinterpret_cast<uint8_t*>(out_body.data()), len, stop, timeout_ms)) {
        return false;
    }
    out_op = op;
    return true;
}

int ConnectDiscordSocket() {
    const char* tmp = std::getenv("TMPDIR");
    const std::string dirs[] = {tmp ? std::string(tmp) : std::string(),
                                std::string("/tmp")};
    for (int idx = 0; idx < 10; ++idx) {
        for (const std::string& raw : dirs) {
            if (raw.empty()) continue;
            std::string dir = raw;
            while (!dir.empty() && dir.back() == '/') dir.pop_back();
            const std::string path = dir + "/discord-ipc-" + std::to_string(idx);
            if (path.size() >= sizeof(sockaddr_un::sun_path)) continue;

            const int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
            if (fd < 0) continue;
#ifdef SO_NOSIGPIPE
            int one = 1;
            ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
            sockaddr_un addr{};
            addr.sun_family = AF_UNIX;
            std::memcpy(addr.sun_path, path.c_str(), path.size() + 1);
            if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0) {
                return fd;
            }
            ::close(fd);
        }
    }
    return -1;
}
#endif

} // namespace

std::string EscapeDiscordJson(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s) {
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8]{};
                    std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned>(c));
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

std::string BuildDiscordHandshakeJson(const std::string& client_id) {
    return "{\"v\":1,\"client_id\":\"" + EscapeDiscordJson(client_id) + "\"}";
}

std::string BuildDiscordSetActivityJson(uint32_t pid,
                                        const std::string& nonce,
                                        int64_t start_epoch_sec,
                                        const DiscordActivity& act) {
    std::ostringstream os;
    os << "{\"cmd\":\"SET_ACTIVITY\",\"args\":{\"pid\":" << pid << ",\"activity\":{";
    bool first = true;
    auto sep = [&]() {
        if (!first) os << ",";
        first = false;
    };
    if (!act.details.empty()) {
        sep();
        os << "\"details\":\"" << EscapeDiscordJson(act.details) << "\"";
    }
    if (!act.state.empty()) {
        sep();
        os << "\"state\":\"" << EscapeDiscordJson(act.state) << "\"";
    }
    if (start_epoch_sec > 0) {
        sep();
        os << "\"timestamps\":{\"start\":" << start_epoch_sec << "}";
    }
    if (!act.large_image.empty() || !act.large_text.empty()) {
        sep();
        os << "\"assets\":{";
        bool afirst = true;
        if (!act.large_image.empty()) {
            os << "\"large_image\":\"" << EscapeDiscordJson(act.large_image) << "\"";
            afirst = false;
        }
        if (!act.large_text.empty()) {
            if (!afirst) os << ",";
            os << "\"large_text\":\"" << EscapeDiscordJson(act.large_text) << "\"";
        }
        os << "}";
    }
    if (!act.button_label.empty() && !act.button_url.empty()) {
        sep();
        os << "\"buttons\":[{\"label\":\"" << EscapeDiscordJson(act.button_label)
           << "\",\"url\":\"" << EscapeDiscordJson(act.button_url) << "\"}]";
    }
    os << "}},\"nonce\":\"" << EscapeDiscordJson(nonce) << "\"}";
    return os.str();
}

std::vector<uint8_t> EncodeDiscordIpcFrame(uint32_t opcode, const std::string& payload) {
    const uint32_t len = static_cast<uint32_t>(payload.size());
    std::vector<uint8_t> out(8 + len);
    std::memcpy(out.data(), &opcode, 4);
    std::memcpy(out.data() + 4, &len, 4);
    if (len > 0) {
        std::memcpy(out.data() + 8, payload.data(), len);
    }
    return out;
}

DiscordRpcClient::~DiscordRpcClient() {
    Shutdown();
}

void DiscordRpcClient::Start(const std::string& app_id, const DiscordActivity& activity) {
    Shutdown();
    app_id_ = app_id.empty() ? std::string(kDefaultDiscordAppId) : app_id;
    activity_ = activity;
    if (app_id_.empty()) {
        if (IsVerboseLogging()) {
            std::fprintf(stdout, "[DISCORD] Rich Presence skipped (no discord_app_id configured).\n");
        }
        return;
    }
    start_epoch_ = std::chrono::duration_cast<std::chrono::seconds>(
                       std::chrono::system_clock::now().time_since_epoch())
                       .count();
    stop_.store(false, std::memory_order_release);
    worker_ = std::thread([this]() { WorkerLoop(); });
}

void DiscordRpcClient::Shutdown() {
    stop_.store(true, std::memory_order_release);
    if (worker_.joinable()) {
        worker_.join();
    }
}

void DiscordRpcClient::WorkerLoop() {
#ifdef _WIN32
    const DWORD pid = GetCurrentProcessId();
#else
    const uint32_t pid = static_cast<uint32_t>(::getpid());
#endif
    uint64_t nonce_seq = 1;

    while (!stop_.load(std::memory_order_acquire)) {
#ifdef _WIN32
        HANDLE pipe = ConnectDiscordPipe();
        const bool connected = pipe != INVALID_HANDLE_VALUE;
        auto write_all = [&](const std::vector<uint8_t>& v) { return WriteAllPipe(pipe, v.data(), v.size()); };
        auto read_frame = [&](uint32_t& op, std::string& body, int ms) {
            return ReadIpcFrame(pipe, op, body, stop_, ms);
        };
        auto available = [&]() {
            DWORD avail = 0;
            if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &avail, nullptr)) return static_cast<DWORD>(-1);
            return avail;
        };
        auto close_pipe = [&]() { CloseHandle(pipe); };
#else
        int sock = ConnectDiscordSocket();
        const bool connected = sock >= 0;
        auto write_all = [&](const std::vector<uint8_t>& v) { return WriteAllSock(sock, v.data(), v.size()); };
        auto read_frame = [&](uint32_t& op, std::string& body, int ms) {
            return ReadIpcFrame(sock, op, body, stop_, ms);
        };
        auto available = [&]() -> int {
            pollfd pfd{};
            pfd.fd = sock;
            pfd.events = POLLIN;
            const int pr = ::poll(&pfd, 1, 0);
            if (pr < 0) return -1;
            return pr > 0 ? 1 : 0;
        };
        auto close_pipe = [&]() { ::close(sock); };
#endif
        if (!connected) {
            // Discord not running yet; retry gently every 8s while staying instantly interruptible.
            for (int i = 0; i < 40 && !stop_.load(std::memory_order_acquire); ++i) {
#ifdef _WIN32
                Sleep(200);
#else
                ::usleep(200 * 1000);
#endif
            }
            continue;
        }

        auto hs = EncodeDiscordIpcFrame(kIpcOpHandshake, BuildDiscordHandshakeJson(app_id_));
        bool ok = write_all(hs);
        uint32_t op = 0;
        std::string resp;
        if (ok) {
            ok = read_frame(op, resp, 5000) && op == kIpcOpFrame;
        }

        if (ok) {
            std::string nonce = "rr3-" + std::to_string(pid) + "-" + std::to_string(nonce_seq++);
            auto act_frame = EncodeDiscordIpcFrame(
                kIpcOpFrame, BuildDiscordSetActivityJson(pid, nonce, start_epoch_, activity_));
            ok = write_all(act_frame);
            if (ok && IsVerboseLogging()) {
                std::fprintf(stdout, "[DISCORD] Rich Presence connected (app_id=%s)\n", app_id_.c_str());
            }
        } else if (IsVerboseLogging()) {
            std::fprintf(stderr, "[DISCORD] Handshake failed (op=%u): %s\n", op, resp.c_str());
        }

        // Keep session alive, respond to Discord pings, and exit immediately on Shutdown().
        while (ok && !stop_.load(std::memory_order_acquire)) {
            const int avail = available();
            if (avail < 0) {
                break; // Discord closed or restarted
            }
            if (avail > 0) {
                uint32_t in_op = 0;
                std::string in_body;
                if (!read_frame(in_op, in_body, 1000)) break;
                if (in_op == kIpcOpClose) break;
                if (in_op == kIpcOpPing) {
                    auto pong = EncodeDiscordIpcFrame(kIpcOpPong, in_body);
                    if (!write_all(pong)) break;
                }
            } else {
#ifdef _WIN32
                Sleep(200);
#else
                ::usleep(200 * 1000);
#endif
            }
        }

        if (ok && stop_.load(std::memory_order_acquire)) {
            std::string clr = "{\"cmd\":\"SET_ACTIVITY\",\"args\":{\"pid\":" + std::to_string(pid) +
                              ",\"activity\":null},\"nonce\":\"rr3-clear\"}";
            auto clr_frame = EncodeDiscordIpcFrame(kIpcOpFrame, clr);
            write_all(clr_frame);
        }
        close_pipe();

        if (!stop_.load(std::memory_order_acquire)) {
            for (int i = 0; i < 40 && !stop_.load(std::memory_order_acquire); ++i) {
#ifdef _WIN32
                Sleep(200);
#else
                ::usleep(200 * 1000);
#endif
            }
        }
    }
}
