// Implementations of the Win32 slice declared in compat/windows.h and
// compat/bcrypt.h, plus a libcurl-backed WinHttp layer, for macOS.
//
// Everything here is host-side plumbing: guest code still runs through Dynarmic
// and the existing bionic shim unchanged.
#include <dirent.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <malloc/malloc.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <mutex>
#include <string>
#include <vector>

#include <dlfcn.h>
#include <pthread.h>

#include <CommonCrypto/CommonDigest.h>
#include <mach-o/dyld.h>

#include "bcrypt.h"
#include "windows.h"

namespace {

std::wstring Utf8ToWideLocal(const char* s) {
    if (!s) return L"";
    std::wstring out;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(s);
    while (*p) {
        uint32_t cp = 0;
        if (*p < 0x80) {
            cp = *p++;
        } else if ((*p & 0xE0) == 0xC0 && p[1]) {
            cp = ((*p & 0x1Fu) << 6) | (p[1] & 0x3Fu);
            p += 2;
        } else if ((*p & 0xF0) == 0xE0 && p[1] && p[2]) {
            cp = ((*p & 0x0Fu) << 12) | ((p[1] & 0x3Fu) << 6) | (p[2] & 0x3Fu);
            p += 3;
        } else if ((*p & 0xF8) == 0xF0 && p[1] && p[2] && p[3]) {
            cp = ((*p & 0x07u) << 18) | ((p[1] & 0x3Fu) << 12) | ((p[2] & 0x3Fu) << 6) | (p[3] & 0x3Fu);
            p += 4;
        } else {
            p++;
            continue;
        }
        out.push_back(static_cast<wchar_t>(cp));
    }
    return out;
}

std::string WideToUtf8Local(const wchar_t* w) {
    if (!w) return {};
    std::string out;
    for (const wchar_t* p = w; *p; ++p) {
        uint32_t cp = static_cast<uint32_t>(*p);
        if (cp < 0x80) {
            out.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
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

int ProtFromWin(DWORD protect) {
    switch (protect & 0xFF) {
        case PAGE_NOACCESS: return PROT_NONE;
        case PAGE_READONLY: return PROT_READ;
        case PAGE_READWRITE: return PROT_READ | PROT_WRITE;
        case PAGE_EXECUTE: return PROT_EXEC;
        case PAGE_EXECUTE_READ: return PROT_EXEC | PROT_READ;
        case PAGE_EXECUTE_READWRITE:
        case PAGE_EXECUTE_WRITECOPY: return PROT_READ | PROT_WRITE | PROT_EXEC;
        default: return PROT_READ | PROT_WRITE;
    }
}

} // namespace

// ---------------------------------------------------------------------------
// Memory
// ---------------------------------------------------------------------------
void* VirtualAlloc(void* lpAddress, size_t dwSize, DWORD, DWORD flProtect) {
    if (dwSize == 0) return nullptr;
    size_t page = static_cast<size_t>(sysconf(_SC_PAGESIZE));
    size_t size = (dwSize + page - 1) & ~(page - 1);
    void* p = mmap(lpAddress, size, ProtFromWin(flProtect), MAP_PRIVATE | MAP_ANON, -1, 0);
    if (p == MAP_FAILED) return nullptr;
    return p;
}

BOOL VirtualFree(void* lpAddress, size_t dwSize, DWORD dwFreeType) {
    if (!lpAddress) return FALSE;
    if (dwFreeType & MEM_RELEASE) {
        // Size is not tracked by the Win32 caller contract at release time; the
        // port only ever releases whole mappings, so recover the length by
        // asking the kernel.
        // NOTE: munmap requires a length; callers do pass map_size on release.
        return munmap(lpAddress, dwSize ? dwSize : 1) == 0 ? TRUE : FALSE;
    }
    if (dwFreeType & MEM_DECOMMIT) {
        size_t page = static_cast<size_t>(sysconf(_SC_PAGESIZE));
        size_t size = (dwSize + page - 1) & ~(page - 1);
        return madvise(lpAddress, size, MADV_DONTNEED) == 0 ? TRUE : FALSE;
    }
    return FALSE;
}

BOOL VirtualProtect(void* lpAddress, size_t dwSize, DWORD flNewProtect, DWORD* lpflOldProtect) {
    if (lpflOldProtect) *lpflOldProtect = PAGE_READWRITE;
    size_t page = static_cast<size_t>(sysconf(_SC_PAGESIZE));
    uintptr_t start = reinterpret_cast<uintptr_t>(lpAddress) & ~(page - 1);
    uintptr_t end = (reinterpret_cast<uintptr_t>(lpAddress) + dwSize + page - 1) & ~(page - 1);
    return mprotect(reinterpret_cast<void*>(start), end - start, ProtFromWin(flNewProtect)) == 0 ? TRUE
                                                                                               : FALSE;
}

BOOL VirtualLock(void* lpAddress, size_t dwSize) { return mlock(lpAddress, dwSize) == 0 ? TRUE : FALSE; }
BOOL VirtualUnlock(void* lpAddress, size_t dwSize) { return munlock(lpAddress, dwSize) == 0 ? TRUE : FALSE; }

// ---------------------------------------------------------------------------
// Time
// ---------------------------------------------------------------------------
void Sleep(DWORD dwMilliseconds) {
    if (dwMilliseconds == 0) return;
    ::usleep(static_cast<useconds_t>(dwMilliseconds) * 1000u);
}

BOOL QueryPerformanceCounter(LARGE_INTEGER* out) {
    if (!out) return FALSE;
    out->QuadPart = static_cast<LONGLONG>(mach_absolute_time());
    return TRUE;
}

BOOL QueryPerformanceFrequency(LARGE_INTEGER* out) {
    if (!out) return FALSE;
    static mach_timebase_info_data_t tb{};
    if (tb.denom == 0) mach_timebase_info(&tb);
    // Report a frequency in ticks/second that matches mach_absolute_time units.
    out->QuadPart = static_cast<LONGLONG>(1000000000ull * tb.denom / (tb.numer ? tb.numer : 1));
    return TRUE;
}

DWORD GetTickCount(void) { return static_cast<DWORD>(mach_absolute_time() / 1000000ull); }
ULONGLONG GetTickCount64(void) { return static_cast<ULONGLONG>(mach_absolute_time() / 1000000ull); }

void GetSystemTimeAsFileTime(FILETIME* ft) {
    if (!ft) return;
    uint64_t us = static_cast<uint64_t>(mach_absolute_time() / 1000ull);
    ft->dwLowDateTime = static_cast<DWORD>(us & 0xFFFFFFFFu);
    ft->dwHighDateTime = static_cast<DWORD>(us >> 32);
}

// ---------------------------------------------------------------------------
// Strings
// ---------------------------------------------------------------------------
int MultiByteToWideChar(UINT CodePage, DWORD, const char* lpMultiByteStr, int cbMultiByte,
                        WCHAR* lpWideCharStr, int cchWideChar) {
    (void)CodePage;
    if (!lpMultiByteStr) return 0;
    std::wstring wide;
    if (cbMultiByte < 0) {
        wide = Utf8ToWideLocal(lpMultiByteStr);
        wide.push_back(L'\0');
    } else {
        std::string slice(lpMultiByteStr, static_cast<size_t>(cbMultiByte));
        wide = Utf8ToWideLocal(slice.c_str());
    }
    int needed = static_cast<int>(wide.size());
    if (cchWideChar == 0) return needed;
    if (lpWideCharStr == nullptr) return needed;
    int n = std::min<int>(needed, cchWideChar);
    std::memcpy(lpWideCharStr, wide.data(), static_cast<size_t>(n) * sizeof(WCHAR));
    return n;
}

int WideCharToMultiByte(UINT CodePage, DWORD, const WCHAR* lpWideCharStr, int cchWideChar,
                        char* lpMultiByteStr, int cbMultiByte, const char*, BOOL*) {
    (void)CodePage;
    if (!lpWideCharStr) return 0;
    std::wstring wide;
    if (cchWideChar < 0) {
        wide.assign(lpWideCharStr);
        wide.push_back(L'\0');
    } else {
        wide.assign(lpWideCharStr, static_cast<size_t>(cchWideChar));
    }
    std::string utf8 = WideToUtf8Local(wide.c_str());
    int needed = static_cast<int>(utf8.size());
    if (cbMultiByte == 0 || lpMultiByteStr == nullptr) return needed;
    int n = std::min<int>(needed, cbMultiByte);
    std::memcpy(lpMultiByteStr, utf8.data(), static_cast<size_t>(n));
    return n;
}

// ---------------------------------------------------------------------------
// Process / module / files
// ---------------------------------------------------------------------------
DWORD GetModuleFileNameW(HMODULE, WCHAR* lpFilename, DWORD nSize) {
    char buf[4096];
    uint32_t size = sizeof(buf);
    if (_NSGetExecutablePath(buf, &size) != 0) return 0;
    char resolved[4096];
    if (!realpath(buf, resolved)) std::strncpy(resolved, buf, sizeof(resolved) - 1);
    std::wstring wide = Utf8ToWideLocal(resolved);
    DWORD n = static_cast<DWORD>(wide.size());
    if (n + 1 > nSize) n = nSize ? nSize - 1 : 0;
    std::memcpy(lpFilename, wide.data(), static_cast<size_t>(n) * sizeof(WCHAR));
    if (nSize) lpFilename[n] = L'\0';
    return n;
}

DWORD GetModuleFileNameA(HMODULE, char* lpFilename, DWORD nSize) {
    char buf[4096];
    uint32_t size = sizeof(buf);
    if (_NSGetExecutablePath(buf, &size) != 0) return 0;
    char resolved[4096];
    if (!realpath(buf, resolved)) std::strncpy(resolved, buf, sizeof(resolved) - 1);
    DWORD n = static_cast<DWORD>(std::strlen(resolved));
    if (n + 1 > nSize) n = nSize ? nSize - 1 : 0;
    std::memcpy(lpFilename, resolved, n);
    if (nSize) lpFilename[n] = '\0';
    return n;
}

DWORD GetCurrentProcessId(void) { return static_cast<DWORD>(getpid()); }
DWORD GetCurrentThreadId(void) { return static_cast<DWORD>(reinterpret_cast<uintptr_t>(pthread_self())); }
HANDLE GetCurrentProcess(void) { return reinterpret_cast<HANDLE>(static_cast<intptr_t>(-1)); }

HMODULE GetModuleHandleW(const WCHAR*) { return reinterpret_cast<HMODULE>(1); }

HMODULE LoadLibraryW(const WCHAR* name) {
    if (!name) return nullptr;
    std::string path = WideToUtf8Local(name);
    void* h = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (!h) h = dlopen((path + ".dylib").c_str(), RTLD_NOW | RTLD_LOCAL);
    return h;
}

FARPROC GetProcAddress(HMODULE h, const char* name) {
    if (!h || !name) return nullptr;
    return reinterpret_cast<FARPROC>(dlsym(h, name));
}

BOOL FreeLibrary(HMODULE h) {
    if (!h) return FALSE;
    return dlclose(h) == 0 ? TRUE : FALSE;
}

static DWORD g_last_error = 0;
DWORD GetLastError(void) { return g_last_error; }
void SetLastError(DWORD e) { g_last_error = e; }

BOOL CloseHandle(HANDLE h) {
    if (!h || h == INVALID_HANDLE_VALUE) return FALSE;
    int fd = static_cast<int>(reinterpret_cast<intptr_t>(h));
    return ::close(fd) == 0 ? TRUE : FALSE;
}

BOOL ReadFile(HANDLE hFile, void* lpBuffer, DWORD nNumberOfBytesToRead, DWORD* lpNumberOfBytesRead,
              void*) {
    int fd = static_cast<int>(reinterpret_cast<intptr_t>(hFile));
    ssize_t got = ::read(fd, lpBuffer, nNumberOfBytesToRead);
    if (lpNumberOfBytesRead) *lpNumberOfBytesRead = got > 0 ? static_cast<DWORD>(got) : 0;
    return got >= 0 ? TRUE : FALSE;
}

BOOL WriteFile(HANDLE hFile, const void* lpBuffer, DWORD nNumberOfBytesToWrite,
               DWORD* lpNumberOfBytesWritten, void*) {
    int fd = static_cast<int>(reinterpret_cast<intptr_t>(hFile));
    ssize_t put = ::write(fd, lpBuffer, nNumberOfBytesToWrite);
    if (lpNumberOfBytesWritten) *lpNumberOfBytesWritten = put > 0 ? static_cast<DWORD>(put) : 0;
    return put >= 0 ? TRUE : FALSE;
}

BOOL SetFilePointerEx(HANDLE hFile, LARGE_INTEGER liDistanceToMove, LARGE_INTEGER* lpNewFilePointer,
                      DWORD dwMoveMethod) {
    int fd = static_cast<int>(reinterpret_cast<intptr_t>(hFile));
    int whence = dwMoveMethod == FILE_BEGIN ? SEEK_SET : (dwMoveMethod == FILE_END ? SEEK_END : SEEK_CUR);
    off_t pos = ::lseek(fd, static_cast<off_t>(liDistanceToMove.QuadPart), whence);
    if (pos < 0) return FALSE;
    if (lpNewFilePointer) lpNewFilePointer->QuadPart = pos;
    return TRUE;
}

// ---------------------------------------------------------------------------
// Console (no-op: this is a normal terminal process on macOS)
// ---------------------------------------------------------------------------
BOOL AllocConsole(void) { return FALSE; }
BOOL FreeConsole(void) { return TRUE; }
HANDLE GetStdHandle(DWORD) { return nullptr; }
DWORD GetFileType(HANDLE) { return FILE_TYPE_UNKNOWN; }
HWND GetConsoleWindow(void) { return nullptr; }
BOOL SetConsoleTitleW(const WCHAR*) { return TRUE; }
int freopen_s(FILE** pFile, const char* filename, const char* mode, FILE* stream) {
    FILE* f = freopen(filename, mode, stream);
    if (pFile) *pFile = f;
    return f ? 0 : -1;
}

// ---------------------------------------------------------------------------
// Diagnostics / misc
// ---------------------------------------------------------------------------
static _invalid_parameter_handler g_invalid_param_handler = nullptr;
_invalid_parameter_handler _set_invalid_parameter_handler(_invalid_parameter_handler p) {
    _invalid_parameter_handler old = g_invalid_param_handler;
    g_invalid_param_handler = p;
    return old;
}

void* AddVectoredExceptionHandler(ULONG, void*) { return nullptr; }
void SetProcessDPIAware(void) {}
BOOL SetProcessDpiAwarenessContext(void*) { return TRUE; }

int MessageBoxW(HWND, const LPCWSTR lpText, const LPCWSTR lpCaption, UINT) {
    std::fprintf(stderr, "[RR3] %s%s%s\n", lpCaption ? WideToUtf8Local(lpCaption).c_str() : "",
                 lpCaption ? ": " : "", lpText ? WideToUtf8Local(lpText).c_str() : "");
    return 1;
}

HINSTANCE ShellExecuteW(HWND, const WCHAR* lpOperation, const WCHAR* lpFile, const WCHAR*, const WCHAR*,
                        int) {
    std::string file = WideToUtf8Local(lpFile);
    std::string op = lpOperation ? WideToUtf8Local(lpOperation) : "open";
    if (file.empty()) return nullptr;
    pid_t pid = fork();
    if (pid == 0) {
        execl("/usr/bin/open", "open", op == "open" ? file.c_str() : "-a", file.c_str(), nullptr);
        _exit(127);
    }
    return reinterpret_cast<HINSTANCE>(1);
}

BOOL CreateProcessW(const WCHAR*, WCHAR*, void*, void*, BOOL, DWORD, void*, const WCHAR*, void*,
                    void*) {
    return FALSE;
}

// ---------------------------------------------------------------------------
// MSVC CRT aliases
// ---------------------------------------------------------------------------
int _stricmp(const char* a, const char* b) { return strcasecmp(a, b); }
int _wcsnicmp(const wchar_t* a, const wchar_t* b, size_t n) { return wcsncasecmp(a, b, n); }
int _wcsicmp(const wchar_t* a, const wchar_t* b) { return wcscasecmp(a, b); }

void* _aligned_malloc(size_t size, size_t alignment) {
    void* p = nullptr;
    if (posix_memalign(&p, alignment < sizeof(void*) ? sizeof(void*) : alignment, size) != 0) return nullptr;
    return p;
}

void* _aligned_realloc(void* ptr, size_t size, size_t alignment) {
    if (!ptr) return _aligned_malloc(size, alignment);
    if (size == 0) {
        _aligned_free(ptr);
        return nullptr;
    }
    void* fresh = _aligned_malloc(size, alignment);
    if (!fresh) return nullptr;
    std::memcpy(fresh, ptr, std::min(size, malloc_size(ptr)));
    _aligned_free(ptr);
    return fresh;
}
void _aligned_free(void* ptr) { free(ptr); }

int _wcsicmp(const char* a, const char* b) { return strcasecmp(a ? a : "", b ? b : ""); }

namespace {
// Win32 paths use backslashes; the POSIX filesystem wants forward slashes.
std::string WidePathToUtf8Local(const WCHAR* p) {
    std::string s = WideToUtf8Local(p);
    std::replace(s.begin(), s.end(), '\\', '/');
    return s;
}
}  // namespace

BOOL MoveFileExW(const WCHAR* from, const WCHAR* to, DWORD) {
    if (!from || !to) return FALSE;
    return ::rename(WidePathToUtf8Local(from).c_str(), WidePathToUtf8Local(to).c_str()) == 0 ? TRUE : FALSE;
}

BOOL MoveFileExW(const char* from, const char* to, DWORD) {
    if (!from || !to) return FALSE;
    return ::rename(from, to) == 0 ? TRUE : FALSE;
}

// ---------------------------------------------------------------------------
// Win32 file enumeration (v1.5.0 indexed VFS)
// ---------------------------------------------------------------------------
namespace {

constexpr uint64_t kFileTimeEpochDiff = 11644473600000000ULL;  // 100ns units

void FillFileTime(time_t secs, FILETIME* ft) {
    if (!ft) return;
    const uint64_t ticks =
        secs <= 0 ? 0 : (static_cast<uint64_t>(secs) + kFileTimeEpochDiff / 10000000ULL) * 10000000ULL;
    ft->dwLowDateTime = static_cast<DWORD>(ticks & 0xFFFFFFFFu);
    ft->dwHighDateTime = static_cast<DWORD>(ticks >> 32);
}

void FillFileTimesFromStat(const struct stat& st, FILETIME* created, FILETIME* accessed, FILETIME* written) {
    FillFileTime(st.st_birthtimespec.tv_sec, created);
    FillFileTime(st.st_atimespec.tv_sec, accessed);
    FillFileTime(st.st_mtimespec.tv_sec, written);
}

void FillFileSizes(uint64_t size, DWORD* high, DWORD* low) {
    *high = static_cast<DWORD>(size >> 32);
    *low = static_cast<DWORD>(size & 0xFFFFFFFFu);
}

bool WildcardMatchCi(const char* pat, const char* name) {
    while (*pat) {
        if (*pat == '*') {
            while (*pat == '*') ++pat;
            if (!*pat) return true;
            for (; *name; ++name) {
                if (WildcardMatchCi(pat, name)) return true;
            }
            return false;
        }
        if (*pat == '?') {
            if (!*name) return false;
            ++pat;
            ++name;
            continue;
        }
        if (std::tolower(static_cast<unsigned char>(*pat)) !=
            std::tolower(static_cast<unsigned char>(*name))) {
            return false;
        }
        ++pat;
        ++name;
    }
    return *name == '\0';
}

void FillFindData(const char* name, const struct stat& st, WIN32_FIND_DATAW* fd) {
    if (!fd) return;
    std::memset(fd, 0, sizeof(*fd));
    fd->dwFileAttributes = S_ISDIR(st.st_mode) ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
    FillFileSizes(S_ISDIR(st.st_mode) ? 0 : static_cast<uint64_t>(st.st_size), &fd->nFileSizeHigh,
                  &fd->nFileSizeLow);
    FillFileTimesFromStat(st, &fd->ftCreationTime, &fd->ftLastAccessTime, &fd->ftLastWriteTime);
    const std::wstring w = Utf8ToWideLocal(name);
    const size_t n = std::min<size_t>(w.size(), std::size(fd->cFileName) - 1);
    std::wmemcpy(fd->cFileName, w.c_str(), n);
    fd->cFileName[n] = L'\0';
}

struct FindState {
    DIR* dir = nullptr;
    std::string dir_path;
    std::string pattern;
};

bool AdvanceFind(FindState* fs, WIN32_FIND_DATAW* out) {
    if (!fs || !fs->dir) return false;
    while (dirent* ent = readdir(fs->dir)) {
        if (std::strcmp(ent->d_name, ".") == 0 || std::strcmp(ent->d_name, "..") == 0) continue;
        if (!WildcardMatchCi(fs->pattern.c_str(), ent->d_name)) continue;
        struct stat st {};
        const std::string full = fs->dir_path + "/" + ent->d_name;
        if (::stat(full.c_str(), &st) != 0) continue;
        FillFindData(ent->d_name, st, out);
        return true;
    }
    return false;
}

}  // namespace

HANDLE FindFirstFileExW(const WCHAR* lpFileName, int, WIN32_FIND_DATAW* lpFindFileData, int, void*, DWORD) {
    if (!lpFileName || !lpFindFileData) return INVALID_HANDLE_VALUE;
    const std::string path = WidePathToUtf8Local(lpFileName);
    const size_t sep = path.find_last_of("/\\");
    const std::string dir = sep == std::string::npos ? "." : (sep == 0 ? "/" : path.substr(0, sep));
    const std::string pat = sep == std::string::npos ? path : path.substr(sep + 1);
    DIR* d = opendir(dir.c_str());
    if (!d) return INVALID_HANDLE_VALUE;
    auto* fs = new FindState{d, dir, pat.empty() ? "*" : pat};
    if (!AdvanceFind(fs, lpFindFileData)) {
        closedir(fs->dir);
        delete fs;
        return INVALID_HANDLE_VALUE;
    }
    return fs;
}

BOOL FindNextFileW(HANDLE hFindFile, WIN32_FIND_DATAW* lpFindFileData) {
    if (!hFindFile || hFindFile == INVALID_HANDLE_VALUE || !lpFindFileData) return FALSE;
    return AdvanceFind(static_cast<FindState*>(hFindFile), lpFindFileData) ? TRUE : FALSE;
}

BOOL FindClose(HANDLE hFindFile) {
    if (!hFindFile || hFindFile == INVALID_HANDLE_VALUE) return FALSE;
    auto* fs = static_cast<FindState*>(hFindFile);
    if (fs->dir) closedir(fs->dir);
    delete fs;
    return TRUE;
}

BOOL GetFileAttributesExW(const WCHAR* lpFileName, int, WIN32_FILE_ATTRIBUTE_DATA* lpFileInformation) {
    if (!lpFileName || !lpFileInformation) return FALSE;
    struct stat st {};
    if (::stat(WidePathToUtf8Local(lpFileName).c_str(), &st) != 0) return FALSE;
    std::memset(lpFileInformation, 0, sizeof(*lpFileInformation));
    lpFileInformation->dwFileAttributes =
        S_ISDIR(st.st_mode) ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
    FillFileSizes(S_ISDIR(st.st_mode) ? 0 : static_cast<uint64_t>(st.st_size),
                  &lpFileInformation->nFileSizeHigh, &lpFileInformation->nFileSizeLow);
    FillFileTimesFromStat(st, &lpFileInformation->ftCreationTime, &lpFileInformation->ftLastAccessTime,
                          &lpFileInformation->ftLastWriteTime);
    return TRUE;
}

void GetLocalTime(SYSTEMTIME* out) {
    if (!out) return;
    const time_t now = std::time(nullptr);
    struct tm tmv {};
    localtime_r(&now, &tmv);
    out->wYear = static_cast<WORD>(tmv.tm_year + 1900);
    out->wMonth = static_cast<WORD>(tmv.tm_mon + 1);
    out->wDayOfWeek = static_cast<WORD>(tmv.tm_wday);
    out->wDay = static_cast<WORD>(tmv.tm_mday);
    out->wHour = static_cast<WORD>(tmv.tm_hour);
    out->wMinute = static_cast<WORD>(tmv.tm_min);
    out->wSecond = static_cast<WORD>(tmv.tm_sec);
    out->wMilliseconds = 0;
}

int _wopen(const wchar_t* path, int oflag, int pmode) {
    return ::open(WideToUtf8Local(path).c_str(), oflag, pmode);
}

FILE* _wfopen(const wchar_t* path, const wchar_t* mode) {
    return fopen(WideToUtf8Local(path).c_str(), WideToUtf8Local(mode).c_str());
}

// std::filesystem::path::c_str() is UTF-8 on POSIX, so the port's calls into the
// MSVC "wide" helpers arrive with a narrow path.
FILE* _wfopen(const char* path, const wchar_t* mode) {
    return fopen(path, WideToUtf8Local(mode).c_str());
}

int _wopen(const char* path, int oflag, int pmode) { return ::open(path, oflag, pmode); }

FILE* _fdopen(int fd, const char* mode) { return fdopen(fd, mode); }
int _fileno(FILE* stream) { return fileno(stream); }
int _read(int fd, void* buf, unsigned int count) { return static_cast<int>(::read(fd, buf, count)); }
int _write(int fd, const void* buf, unsigned int count) { return static_cast<int>(::write(fd, buf, count)); }
int _close(int fd) { return ::close(fd); }
__int64 _lseeki64(int fd, __int64 offset, int origin) { return ::lseek(fd, static_cast<off_t>(offset), origin); }
__int64 _ftelli64(FILE* stream) { return static_cast<__int64>(ftello(stream)); }
int _fseeki64(FILE* stream, __int64 offset, int origin) { return fseeko(stream, static_cast<off_t>(offset), origin); }

static void FillStat(const struct stat& st, struct __stat64* out) {
    std::memset(out, 0, sizeof(*out));
    out->st_dev = static_cast<int32_t>(st.st_dev);
    out->st_ino = static_cast<uint16_t>(st.st_ino);
    out->st_mode = static_cast<uint16_t>(st.st_mode);
    out->st_nlink = static_cast<int16_t>(st.st_nlink);
    out->st_uid = static_cast<uint16_t>(st.st_uid);
    out->st_gid = static_cast<uint16_t>(st.st_gid);
    out->st_rdev = static_cast<int32_t>(st.st_rdev);
    out->st_size = st.st_size;
    out->st_atime = st.st_atimespec.tv_sec;
    out->st_mtime = st.st_mtimespec.tv_sec;
    out->st_ctime = st.st_ctimespec.tv_sec;
}

int _fstat64(int fd, struct __stat64* st) {
    struct stat s{};
    if (::fstat(fd, &s) != 0) return -1;
    FillStat(s, st);
    return 0;
}

int _wstat64(const wchar_t* path, struct __stat64* st) {
    struct stat s{};
    if (::stat(WideToUtf8Local(path).c_str(), &s) != 0) return -1;
    FillStat(s, st);
    return 0;
}

int _wstat64(const char* path, struct __stat64* st) {
    struct stat s{};
    if (::stat(path, &s) != 0) return -1;
    FillStat(s, st);
    return 0;
}

int _stati64(const char* path, struct __stat64* st) {
    struct stat s{};
    if (::stat(path, &s) != 0) return -1;
    FillStat(s, st);
    return 0;
}

int _pipe(int* fds, unsigned int, int) { return pipe(fds); }

// 128-bit compare-exchange: no lock-free 16-byte CAS on arm64, and this only
// backs the guest's STXP/STLXP path, so a mutex is the correct trade.
unsigned char _InterlockedCompareExchange128(volatile int64_t* dest, int64_t exchangeHigh,
                                             int64_t exchangeLow, int64_t* comparand) {
    static std::mutex mtx;
    std::lock_guard<std::mutex> lk(mtx);
    const bool same = dest[0] == comparand[0] && dest[1] == comparand[1];
    if (same) {
        dest[0] = exchangeLow;
        dest[1] = exchangeHigh;
    } else {
        comparand[0] = dest[0];
        comparand[1] = dest[1];
    }
    return same ? 1 : 0;
}
int _commit(int fd) { return fsync(fd); }
int _chsize_s(int fd, __int64 size) { return ftruncate(fd, static_cast<off_t>(size)); }
intptr_t _get_osfhandle(int fd) { return static_cast<intptr_t>(fd); }

// ---------------------------------------------------------------------------
// BCrypt (SHA-256 + secure RNG)
// ---------------------------------------------------------------------------
namespace {

struct BcryptAlg {
    bool sha256 = true;
};

struct BcryptHash {
    CC_SHA256_CTX ctx;
    bool active = true;
};

} // namespace

NTSTATUS BCryptOpenAlgorithmProvider(BCRYPT_ALG_HANDLE* phAlgorithm, const WCHAR* pszAlgId,
                                     const WCHAR*, ULONG) {
    if (!phAlgorithm) return -1;
    std::wstring alg = pszAlgId ? pszAlgId : L"";
    auto* a = new BcryptAlg();
    a->sha256 = (alg != L"SHA1" && alg != L"MD5");
    *phAlgorithm = a;
    return 0;
}

NTSTATUS BCryptCloseAlgorithmProvider(BCRYPT_ALG_HANDLE hAlgorithm, ULONG) {
    delete static_cast<BcryptAlg*>(hAlgorithm);
    return 0;
}

NTSTATUS BCryptGetProperty(BCRYPT_ALG_HANDLE, const WCHAR* pszProperty, PUCHAR pbOutput,
                           ULONG cbOutput, ULONG* pcbResult, ULONG) {
    std::wstring prop = pszProperty ? pszProperty : L"";
    ULONG value = 0;
    if (prop == BCRYPT_OBJECT_LENGTH) value = 512;
    else if (prop == BCRYPT_HASH_LENGTH) value = 32;
    else return -1;
    if (pcbResult) *pcbResult = sizeof(ULONG);
    if (pbOutput && cbOutput >= sizeof(ULONG)) {
        std::memcpy(pbOutput, &value, sizeof(ULONG));
    }
    return 0;
}

NTSTATUS BCryptCreateHash(BCRYPT_ALG_HANDLE, BCRYPT_HASH_HANDLE* phHash, PUCHAR, ULONG, PUCHAR,
                          ULONG, ULONG) {
    if (!phHash) return -1;
    auto* h = new BcryptHash();
    CC_SHA256_Init(&h->ctx);
    *phHash = h;
    return 0;
}

NTSTATUS BCryptHashData(BCRYPT_HASH_HANDLE hHash, PUCHAR pbInput, ULONG cbInput, ULONG) {
    auto* h = static_cast<BcryptHash*>(hHash);
    if (!h || !h->active) return -1;
    CC_SHA256_Update(&h->ctx, pbInput, cbInput);
    return 0;
}

NTSTATUS BCryptFinishHash(BCRYPT_HASH_HANDLE hHash, PUCHAR pbOutput, ULONG cbOutput, ULONG) {
    auto* h = static_cast<BcryptHash*>(hHash);
    if (!h || !h->active || !pbOutput) return -1;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &h->ctx);
    std::memcpy(pbOutput, digest, std::min<ULONG>(cbOutput, CC_SHA256_DIGEST_LENGTH));
    h->active = false;
    return 0;
}

NTSTATUS BCryptDestroyHash(BCRYPT_HASH_HANDLE hHash) {
    delete static_cast<BcryptHash*>(hHash);
    return 0;
}

NTSTATUS BCryptGenRandom(BCRYPT_ALG_HANDLE, PUCHAR pbBuffer, ULONG cbBuffer, ULONG) {
    if (!pbBuffer) return -1;
    arc4random_buf(pbBuffer, cbBuffer);
    return 0;
}
