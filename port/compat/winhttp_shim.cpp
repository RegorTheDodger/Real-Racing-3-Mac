// libcurl-backed WinHTTP shim for macOS.
//
// WinHTTP is request-oriented and synchronous from the caller's point of view
// (OpenRequest -> SendRequest -> QueryHeaders/QueryDataAvailable/ReadData), so
// the whole transfer is performed inside WinHttpSendRequest and the response is
// buffered. That matches how the port uses it: JSON release lookups and small
// HTTP API calls.
#include <curl/curl.h>

#include <algorithm>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "winhttp.h"

namespace {

enum class HandleKind { Session, Connect, Request };

struct HttpHandle {
    HandleKind kind = HandleKind::Session;
    std::string agent;
    std::string host;
    int port = 443;
    bool secure = false;
    std::string method = "GET";
    std::string path = "/";
    std::vector<std::string> header_lines;
    std::string body;
    long timeout_ms = 30000;

    long status = 0;
    std::string raw_headers;
    std::string response;
    size_t read_pos = 0;
    bool sent = false;
    bool insecure = false;
};

std::mutex g_curl_mtx;

std::string W(const WCHAR* w) {
    if (!w) return {};
    std::string out;
    for (const wchar_t* p = w; *p; ++p) {
        uint32_t cp = static_cast<uint32_t>(*p);
        if (cp < 0x80) out.push_back(static_cast<char>(cp));
        else if (cp < 0x800) {
            out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }
    return out;
}

void CopyWide(const std::string& src, WCHAR* dst, DWORD* len) {
    if (!dst || !len || *len == 0) return;
    DWORD cap = *len;
    DWORD n = 0;
    for (unsigned char c : src) {
        if (n + 1 >= cap) break;
        dst[n++] = static_cast<WCHAR>(c);
    }
    dst[n] = L'\0';
    *len = n;
}

size_t HeaderCb(char* buffer, size_t size, size_t nitems, void* userdata) {
    auto* h = static_cast<HttpHandle*>(userdata);
    h->raw_headers.append(buffer, size * nitems);
    return size * nitems;
}

size_t BodyCb(char* buffer, size_t size, size_t nitems, void* userdata) {
    auto* h = static_cast<HttpHandle*>(userdata);
    h->response.append(buffer, size * nitems);
    return size * nitems;
}

bool Perform(HttpHandle* h) {
    std::string url = (h->secure ? "https://" : "http://") + h->host;
    if (!((h->secure && h->port == 443) || (!h->secure && h->port == 80))) {
        url += ":" + std::to_string(h->port);
    }
    url += h->path;

    CURL* curl = curl_easy_init();
    if (!curl) return false;

    curl_easy_setopt(curl, CURLOPT_URL, url.c_str());
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(curl, CURLOPT_MAXREDIRS, 10L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_USERAGENT, h->agent.c_str());
    curl_easy_setopt(curl, CURLOPT_TIMEOUT_MS, h->timeout_ms);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT_MS, std::min<long>(h->timeout_ms, 10000));
    curl_easy_setopt(curl, CURLOPT_HEADERFUNCTION, HeaderCb);
    curl_easy_setopt(curl, CURLOPT_HEADERDATA, h);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, BodyCb);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, h);

    if (h->method != "GET") {
        curl_easy_setopt(curl, CURLOPT_CUSTOMREQUEST, h->method.c_str());
        if (!h->body.empty()) {
            curl_easy_setopt(curl, CURLOPT_POSTFIELDS, h->body.data());
            curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, static_cast<long>(h->body.size()));
        }
    }

    struct curl_slist* headers = nullptr;
    for (const auto& line : h->header_lines) headers = curl_slist_append(headers, line.c_str());
    if (headers) curl_easy_setopt(curl, CURLOPT_HTTPHEADER, headers);

    if (h->insecure) {
        curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 0L);
        curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 0L);
    }

    CURLcode rc;
    {
        std::lock_guard<std::mutex> lk(g_curl_mtx);
        rc = curl_easy_perform(curl);
    }
    if (headers) curl_slist_free_all(headers);
    if (rc != CURLE_OK) {
        curl_easy_cleanup(curl);
        return false;
    }
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &h->status);
    curl_easy_cleanup(curl);
    h->sent = true;
    h->read_pos = 0;
    return true;
}

} // namespace

HINTERNET WinHttpOpen(const WCHAR* pszAgentW, DWORD, const WCHAR*, const WCHAR*, DWORD) {
    auto* h = new HttpHandle();
    h->kind = HandleKind::Session;
    h->agent = pszAgentW ? W(pszAgentW) : "RealRacing3-PC-Port";
    return h;
}

HINTERNET WinHttpConnect(HINTERNET hSession, const WCHAR* pswzServerName, int nServerPort, DWORD) {
    auto* s = static_cast<HttpHandle*>(hSession);
    if (!s || !pswzServerName) return nullptr;
    auto* h = new HttpHandle();
    h->kind = HandleKind::Connect;
    h->agent = s->agent;
    h->timeout_ms = s->timeout_ms;
    h->host = W(pswzServerName);
    h->port = nServerPort;
    h->secure = (nServerPort == INTERNET_DEFAULT_HTTPS_PORT);
    return h;
}

HINTERNET WinHttpOpenRequest(HINTERNET hConnect, const WCHAR* pwszVerb, const WCHAR* pwszObjectName,
                             const WCHAR*, const WCHAR*, const WCHAR**, DWORD dwFlags) {
    auto* c = static_cast<HttpHandle*>(hConnect);
    if (!c) return nullptr;
    auto* h = new HttpHandle();
    h->kind = HandleKind::Request;
    h->agent = c->agent;
    h->timeout_ms = c->timeout_ms;
    h->host = c->host;
    h->port = c->port;
    h->secure = c->secure || (dwFlags & WINHTTP_FLAG_SECURE);
    h->method = pwszVerb ? W(pwszVerb) : "GET";
    h->path = pwszObjectName ? W(pwszObjectName) : "/";
    if (h->path.empty()) h->path = "/";
    return h;
}

BOOL WinHttpSetTimeouts(HINTERNET hInternet, int, int, int nSendTimeout, int nReceiveTimeout) {
    auto* h = static_cast<HttpHandle*>(hInternet);
    if (!h) return FALSE;
    h->timeout_ms = std::max<int64_t>(1, std::max(nSendTimeout, nReceiveTimeout));
    return TRUE;
}

BOOL WinHttpSetOption(HINTERNET hInternet, DWORD dwOption, void* lpBuffer, DWORD) {
    auto* h = static_cast<HttpHandle*>(hInternet);
    if (!h) return FALSE;
    if (dwOption == WINHTTP_OPTION_SECURITY_FLAGS) {
        DWORD flags = lpBuffer ? *static_cast<DWORD*>(lpBuffer) : 0;
        h->insecure = (flags & (SECURITY_FLAG_IGNORE_UNKNOWN_CA | SECURITY_FLAG_IGNORE_CERT_CN_INVALID)) != 0;
    }
    return TRUE;
}

BOOL WinHttpSendRequest(HINTERNET hRequest, const WCHAR* lpszHeaders, DWORD dwHeadersLength,
                        void* lpOptional, DWORD dwOptionalLength, DWORD, DWORD_PTR) {
    auto* h = static_cast<HttpHandle*>(hRequest);
    if (!h) return FALSE;

    if (lpszHeaders && lpszHeaders[0]) {
        std::string block = W(lpszHeaders);
        if (dwHeadersLength != static_cast<DWORD>(-1L) && dwHeadersLength < block.size()) {
            block.resize(dwHeadersLength);
        }
        size_t start = 0;
        while (start < block.size()) {
            size_t end = block.find("\r\n", start);
            if (end == std::string::npos) end = block.size();
            std::string line = block.substr(start, end - start);
            if (!line.empty()) h->header_lines.push_back(line);
            start = end + 2;
        }
    }
    if (lpOptional && dwOptionalLength) {
        h->body.assign(static_cast<const char*>(lpOptional), dwOptionalLength);
    }
    return Perform(h) ? TRUE : FALSE;
}

BOOL WinHttpReceiveResponse(HINTERNET hRequest, void*) {
    auto* h = static_cast<HttpHandle*>(hRequest);
    return (h && h->sent) ? TRUE : FALSE;
}

BOOL WinHttpQueryHeaders(HINTERNET hRequest, DWORD dwInfoLevel, const WCHAR*, void* lpBuffer,
                         DWORD* lpdwBufferLength, DWORD*) {
    auto* h = static_cast<HttpHandle*>(hRequest);
    if (!h || !lpdwBufferLength) return FALSE;

    const DWORD query = dwInfoLevel & ~WINHTTP_QUERY_FLAG_NUMBER;

    if (query == WINHTTP_QUERY_STATUS_CODE) {
        if (!lpBuffer || *lpdwBufferLength < sizeof(DWORD)) {
            *lpdwBufferLength = sizeof(DWORD);
            return FALSE;
        }
        *static_cast<DWORD*>(lpBuffer) = static_cast<DWORD>(h->status);
        *lpdwBufferLength = sizeof(DWORD);
        return TRUE;
    }

    if (query == WINHTTP_QUERY_CONTENT_LENGTH) {
        std::string headers = h->raw_headers;
        std::string key = "content-length:";
        std::string lower = headers;
        std::transform(lower.begin(), lower.end(), lower.begin(), ::tolower);
        size_t pos = lower.rfind(key);
        if (pos == std::string::npos) return FALSE;
        size_t start = pos + key.size();
        while (start < headers.size() && (headers[start] == ' ' || headers[start] == '\t')) ++start;
        size_t end = headers.find_first_of("\r\n", start);
        std::string value = headers.substr(start, end - start);
        DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(WCHAR));
        if (!lpBuffer || *lpdwBufferLength < bytes) {
            *lpdwBufferLength = bytes;
            return FALSE;
        }
        WCHAR* out = static_cast<WCHAR*>(lpBuffer);
        for (size_t i = 0; i < value.size(); ++i) out[i] = static_cast<WCHAR>(value[i]);
        out[value.size()] = L'\0';
        *lpdwBufferLength = bytes;
        return TRUE;
    }

    if (query == WINHTTP_QUERY_RAW_HEADERS_CRLF) {
        // WinHTTP returns one NUL-terminated wide string per header line plus a
        // terminating empty string. The port joins it back into one block, so a
        // single CRLF-separated string works identically.
        std::string raw = h->raw_headers;
        DWORD bytes = static_cast<DWORD>((raw.size() + 2) * sizeof(WCHAR));
        if (!lpBuffer || *lpdwBufferLength < bytes) {
            *lpdwBufferLength = bytes;
            return FALSE;
        }
        WCHAR* out = static_cast<WCHAR*>(lpBuffer);
        size_t i = 0;
        for (; i < raw.size(); ++i) {
            out[i] = (raw[i] == '\n') ? L'\n' : static_cast<WCHAR>(raw[i]);
        }
        out[i++] = L'\0';
        out[i] = L'\0';
        *lpdwBufferLength = static_cast<DWORD>(i * sizeof(WCHAR));
        return TRUE;
    }

    return FALSE;
}

BOOL WinHttpQueryDataAvailable(HINTERNET hRequest, DWORD* lpdwNumberOfBytesAvailable) {
    auto* h = static_cast<HttpHandle*>(hRequest);
    if (!h || !lpdwNumberOfBytesAvailable) return FALSE;
    size_t remaining = h->read_pos < h->response.size() ? h->response.size() - h->read_pos : 0;
    *lpdwNumberOfBytesAvailable = static_cast<DWORD>(std::min<size_t>(remaining, 0x10000000));
    return TRUE;
}

BOOL WinHttpReadData(HINTERNET hRequest, void* lpBuffer, DWORD dwNumberOfBytesToRead,
                     DWORD* lpdwNumberOfBytesRead) {
    auto* h = static_cast<HttpHandle*>(hRequest);
    if (!h || !lpBuffer) return FALSE;
    size_t remaining = h->read_pos < h->response.size() ? h->response.size() - h->read_pos : 0;
    size_t n = std::min<size_t>(remaining, dwNumberOfBytesToRead);
    if (n) std::memcpy(lpBuffer, h->response.data() + h->read_pos, n);
    h->read_pos += n;
    if (lpdwNumberOfBytesRead) *lpdwNumberOfBytesRead = static_cast<DWORD>(n);
    return TRUE;
}

BOOL WinHttpCloseHandle(HINTERNET hInternet) {
    delete static_cast<HttpHandle*>(hInternet);
    return TRUE;
}

BOOL WinHttpCrackUrl(const WCHAR* pwszUrl, DWORD, DWORD, URL_COMPONENTS* uc) {
    if (!pwszUrl || !uc) return FALSE;
    std::string url = W(pwszUrl);

    size_t scheme_end = url.find("://");
    if (scheme_end == std::string::npos) return FALSE;
    std::string scheme = url.substr(0, scheme_end);
    if (scheme == "https") {
        uc->nScheme = INTERNET_SCHEME_HTTPS;
        uc->nPort = INTERNET_DEFAULT_HTTPS_PORT;
    } else if (scheme == "http") {
        uc->nScheme = INTERNET_SCHEME_HTTP;
        uc->nPort = INTERNET_DEFAULT_HTTP_PORT;
    } else {
        return FALSE;
    }

    size_t host_start = scheme_end + 3;
    size_t path_start = url.find_first_of("/?#", host_start);
    std::string host = url.substr(host_start, (path_start == std::string::npos ? url.size() : path_start) - host_start);
    std::string path = path_start == std::string::npos ? "/" : url.substr(path_start);

    size_t colon = host.find(':');
    if (colon != std::string::npos) {
        try {
            uc->nPort = std::stoi(host.substr(colon + 1));
        } catch (...) {
        }
        host = host.substr(0, colon);
    }

    std::string extra;
    size_t q = path.find('?');
    if (q != std::string::npos) {
        extra = path.substr(q);
        path = path.substr(0, q);
    }

    // WinHTTP reports zero-length absent components; the caller pre-fills these
    // fields with buffer capacities and treats non-zero as "credentials present".
    uc->dwUserNameLength = 0;
    uc->dwPasswordLength = 0;
    if (uc->lpszUserName) uc->lpszUserName[0] = L'\0';
    if (uc->lpszPassword) uc->lpszPassword[0] = L'\0';

    if (uc->lpszHostName) CopyWide(host, uc->lpszHostName, &uc->dwHostNameLength);
    if (uc->lpszUrlPath) CopyWide(path, uc->lpszUrlPath, &uc->dwUrlPathLength);
    if (uc->lpszExtraInfo) CopyWide(extra, uc->lpszExtraInfo, &uc->dwExtraInfoLength);
    return TRUE;
}
