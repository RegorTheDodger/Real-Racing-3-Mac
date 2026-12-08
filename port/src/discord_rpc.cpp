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
#include <cctype>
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
bool WriteAllPipe(HANDLE h, const uint8_t* data, size_t len,
                  const std::atomic<bool>& stop, int timeout_ms) {
    HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ev) return false;
    size_t sent = 0;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    bool success = true;
    while (sent < len) {
        if (stop.load(std::memory_order_acquire)) {
            success = false;
            break;
        }
        ResetEvent(ev);
        OVERLAPPED ov{};
        ov.hEvent = ev;
        DWORD chunk = 0;
        BOOL ok = WriteFile(h, data + sent, static_cast<DWORD>(len - sent), &chunk, &ov);
        if (!ok) {
            if (GetLastError() != ERROR_IO_PENDING) {
                success = false;
                break;
            }
            for (;;) {
                const DWORD w = WaitForSingleObject(ev, 50);
                if (w == WAIT_OBJECT_0) {
                    if (!GetOverlappedResult(h, &ov, &chunk, FALSE)) {
                        success = false;
                    }
                    break;
                }
                if (w != WAIT_TIMEOUT || stop.load(std::memory_order_acquire) ||
                    std::chrono::steady_clock::now() >= deadline) {
                    CancelIoEx(h, &ov);
                    DWORD ignored = 0;
                    GetOverlappedResult(h, &ov, &ignored, TRUE);
                    success = false;
                    break;
                }
            }
            if (!success) break;
        }
        if (chunk == 0) {
            success = false;
            break;
        }
        sent += chunk;
    }
    CloseHandle(ev);
    return success && sent == len;
}

bool ReadExactPipe(HANDLE h, uint8_t* dst, size_t len, const std::atomic<bool>& stop, int timeout_ms) {
    HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ev) return false;
    size_t got = 0;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    bool success = true;
    while (got < len) {
        if (stop.load(std::memory_order_acquire)) {
            success = false;
            break;
        }
        ResetEvent(ev);
        OVERLAPPED ov{};
        ov.hEvent = ev;
        DWORD n = 0;
        BOOL ok = ReadFile(h, dst + got, static_cast<DWORD>(len - got), &n, &ov);
        if (!ok) {
            if (GetLastError() != ERROR_IO_PENDING) {
                success = false;
                break;
            }
            for (;;) {
                const DWORD w = WaitForSingleObject(ev, 50);
                if (w == WAIT_OBJECT_0) {
                    if (!GetOverlappedResult(h, &ov, &n, FALSE)) {
                        success = false;
                    }
                    break;
                }
                if (w != WAIT_TIMEOUT || stop.load(std::memory_order_acquire) ||
                    std::chrono::steady_clock::now() >= deadline) {
                    CancelIoEx(h, &ov);
                    DWORD ignored = 0;
                    GetOverlappedResult(h, &ov, &ignored, TRUE);
                    success = false;
                    break;
                }
            }
            if (!success) break;
        }
        if (n == 0) {
            success = false;
            break;
        }
        got += n;
    }
    CloseHandle(ev);
    return success && got == len;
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

HANDLE ConnectDiscordPipe(int start_idx, int& out_idx) {
    for (int k = 0; k < 10; ++k) {
        const int idx = (start_idx + k) % 10;
        wchar_t path[64]{};
        swprintf_s(path, L"\\\\.\\pipe\\discord-ipc-%d", idx);
        HANDLE h = CreateFileW(path, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                               OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
        if (h != INVALID_HANDLE_VALUE) {
            out_idx = idx;
            return h;
        }
    }
    out_idx = -1;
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

int ConnectDiscordSocket(int start_idx, int& out_idx) {
    const char* tmp = std::getenv("TMPDIR");
    const std::string dirs[] = {tmp ? std::string(tmp) : std::string(),
                                std::string("/tmp")};
    for (int k = 0; k < 10; ++k) {
        const int idx = (start_idx + k) % 10;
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
                out_idx = idx;
                return fd;
            }
            ::close(fd);
        }
    }
    out_idx = -1;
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

std::string FormatRr3TrackName(const std::string& slug) {
    if (slug.empty()) return {};
    std::string low = slug;
    std::transform(low.begin(), low.end(), low.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });

    static const std::pair<const char*, const char*> kKnown[] = {
        {"lemans",                 "Le Mans"},
        {"spa",                    "Spa-Francorchamps"},
        {"nuerburgring",           "Nurburgring"},
        {"nurburgring",            "Nurburgring"},
        {"bathurst",               "Mount Panorama"},
        {"leipzig",                "Porsche Test Track"},
        {"monza",                  "Monza"},
        {"suzuka",                 "Suzuka Circuit"},
        {"laguna_seca",            "Laguna Seca"},
        {"brands_hatch",           "Brands Hatch"},
        {"circuit_de_catalunya",   "Circuit de Catalunya"},
        {"dubai_autodrome",        "Dubai Autodrome"},
        {"hockenheim",             "Hockenheimring"},
        {"indianapolis",           "Indianapolis"},
        {"melbourne",              "Melbourne"},
        {"richmond",               "Richmond"},
        {"silverstone",            "Silverstone"},
        {"yas_marina",             "Yas Marina"},
        {"yasmarina",              "Yas Marina"},
        {"red_bull_ring",          "Red Bull Ring"},
        {"redbull",                "Red Bull Ring"},
        {"cota",                   "Circuit of the Americas"},
        {"circuit_of_the_americas","Circuit of the Americas"},
        {"daytona",                "Daytona"},
        {"monaco",                 "Monaco"},
        {"singapore",              "Marina Bay"},
        {"interlagos",             "Interlagos"},
        {"brazil",                 "Interlagos"},
        {"hongkong",               "Hong Kong"},
        {"limerock",               "Lime Rock Park"},
        {"newyork",                "New York"},
        {"newyork2021",            "New York"},
        {"r3berlin",               "Berlin"},
        {"sebring",                "Sebring"},
        {"tutorial",               "Tutorial"},
    };
    for (const auto& [k, v] : kKnown) {
        if (low == k) return v;
    }

    std::string out;
    out.reserve(slug.size());
    bool cap_next = true;
    for (unsigned char c : slug) {
        if (c == '_' || c == '-') {
            if (!out.empty() && out.back() != ' ') out.push_back(' ');
            cap_next = true;
        } else {
            out.push_back(static_cast<char>(cap_next ? std::toupper(c) : std::tolower(c)));
            cap_next = false;
        }
    }
    return out;
}

DiscordActivity BuildRr3DiscordActivity(Rr3PresenceState mode, const std::string& track_slug) {
    DiscordActivity act;
    act.details = "Real Racing 3 PC Port by paithon_xd";
    act.large_image = kDefaultDiscordIconUrl;
    act.large_text = "Real Racing 3 PC Port by paithon_xd";
    act.button_label = "GitHub Repo";
    act.button_url = kGithubRepoUrl;
    switch (mode) {
        case Rr3PresenceState::Garage:
            act.state = "In the Garage";
            break;
        case Rr3PresenceState::Racing: {
            const std::string track = FormatRr3TrackName(track_slug);
            act.state = track.empty() ? "In a Race" : ("Racing at " + track);
            break;
        }
        case Rr3PresenceState::Menus:
        default:
            act.state = "In Menus";
            break;
    }
    return act;
}

DiscordRpcClient::~DiscordRpcClient() {
    Shutdown();
}

void DiscordRpcClient::Start(const std::string& app_id, const DiscordActivity& activity) {
    Shutdown();
    app_id_ = app_id.empty() ? std::string(kDefaultDiscordAppId) : app_id;
    {
        std::lock_guard<std::mutex> lk(state_mtx_);
        activity_ = activity;
        start_epoch_ = std::chrono::duration_cast<std::chrono::seconds>(
                           std::chrono::system_clock::now().time_since_epoch())
                           .count();
        activity_ver_ = 1;
    }
    if (app_id_.empty()) {
        if (IsVerboseLogging()) {
            std::fprintf(stdout, "[DISCORD] Rich Presence skipped (no discord_app_id configured).\n");
        }
        return;
    }
    stop_.store(false, std::memory_order_release);
    worker_ = std::thread([this]() { WorkerLoop(); });
}

void DiscordRpcClient::UpdateActivity(const DiscordActivity& activity, bool reset_timer) {
    std::lock_guard<std::mutex> lk(state_mtx_);
    const bool same = (activity.details == activity_.details &&
                       activity.state == activity_.state &&
                       activity.large_image == activity_.large_image &&
                       activity.large_text == activity_.large_text &&
                       activity.button_label == activity_.button_label &&
                       activity.button_url == activity_.button_url);
    if (same && !reset_timer) return;
    activity_ = activity;
    if (reset_timer || start_epoch_ == 0) {
        start_epoch_ = std::chrono::duration_cast<std::chrono::seconds>(
                           std::chrono::system_clock::now().time_since_epoch())
                           .count();
    }
    ++activity_ver_;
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
    int next_pipe_idx = 0;
    int consecutive_hs_fail = 0;

    while (!stop_.load(std::memory_order_acquire)) {
        int used_idx = -1;
#ifdef _WIN32
        HANDLE pipe = ConnectDiscordPipe(next_pipe_idx, used_idx);
        const bool connected = pipe != INVALID_HANDLE_VALUE;
        auto write_all = [&](const std::vector<uint8_t>& v) {
            return WriteAllPipe(pipe, v.data(), v.size(), stop_, 2000);
        };
        auto read_frame = [&](uint32_t& op, std::string& body, int ms) {
            return ReadIpcFrame(pipe, op, body, stop_, ms);
        };
        auto available = [&]() -> long long {
            DWORD avail = 0;
            if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &avail, nullptr)) return -1;
            return static_cast<long long>(avail);
        };
        auto close_pipe = [&]() { CloseHandle(pipe); };
#else
        int sock = ConnectDiscordSocket(next_pipe_idx, used_idx);
        const bool connected = sock >= 0;
        auto write_all = [&](const std::vector<uint8_t>& v) { return WriteAllSock(sock, v.data(), v.size()); };
        auto read_frame = [&](uint32_t& op, std::string& body, int ms) {
            return ReadIpcFrame(sock, op, body, stop_, ms);
        };
        auto available = [&]() -> long long {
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
            consecutive_hs_fail = 0;
            next_pipe_idx = 0;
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

        uint64_t sent_ver = 0;
        auto last_send = std::chrono::steady_clock::now() - std::chrono::seconds(10);
        auto send_latest_activity = [&]() -> bool {
            DiscordActivity snap;
            int64_t epoch = 0;
            uint64_t ver = 0;
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                snap = activity_;
                epoch = start_epoch_;
                ver = activity_ver_;
            }
            std::string nonce = "rr3-" + std::to_string(pid) + "-" + std::to_string(nonce_seq++);
            auto act_frame = EncodeDiscordIpcFrame(
                kIpcOpFrame, BuildDiscordSetActivityJson(pid, nonce, epoch, snap));
            if (!write_all(act_frame)) {
                return false;
            }
            sent_ver = ver;
            last_send = std::chrono::steady_clock::now();
            return true;
        };

        if (ok) {
            ok = send_latest_activity();
            if (ok) {
                consecutive_hs_fail = 0;
                if (IsVerboseLogging()) {
                    std::fprintf(stdout, "[DISCORD] Rich Presence connected (app_id=%s, slot=%d)\n",
                                 app_id_.c_str(), used_idx);
                }
            }
        } else {
            ++consecutive_hs_fail;
            next_pipe_idx = (used_idx + 1) % 10;
            if (IsVerboseLogging()) {
                std::fprintf(stderr, "[DISCORD] Handshake failed on slot %d (op=%u): %s\n",
                             used_idx, op, resp.c_str());
            }
        }

        // Keep session alive, push live activity updates, respond to pings, and exit on Shutdown().
        while (ok && !stop_.load(std::memory_order_acquire)) {
            uint64_t cur_ver = 0;
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                cur_ver = activity_ver_;
            }
            if (cur_ver != sent_ver &&
                std::chrono::steady_clock::now() - last_send >= std::chrono::milliseconds(1500)) {
                if (!send_latest_activity()) break;
            }

            const long long avail = available();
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
#ifdef _WIN32
            std::atomic<bool> no_stop{false};
            WriteAllPipe(pipe, clr_frame.data(), clr_frame.size(), no_stop, 300);
#else
            WriteAllSock(sock, clr_frame.data(), clr_frame.size());
#endif
        }
        close_pipe();

        if (!stop_.load(std::memory_order_acquire)) {
            // Try the next slot immediately after a dead-slot handshake failure before backing off.
            if (consecutive_hs_fail > 0 && consecutive_hs_fail < 10) {
                continue;
            }
            consecutive_hs_fail = 0;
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
