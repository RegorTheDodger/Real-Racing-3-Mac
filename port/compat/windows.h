// macOS / Apple Silicon compatibility layer for the RR3 PC port.
//
// The runtime core (ELF loader, Dynarmic glue, bionic libc, VFS, dist tools) is
// written against a small, well-defined slice of the Win32 API. Rather than
// rewriting all of it, this header provides that slice on top of POSIX so the
// guest-runtime sources stay identical between Windows and macOS.
//
// Only the APIs actually used by port/src are provided; anything Win32-GUI
// (the launcher) has a native macOS implementation instead.
#pragma once

#ifndef RR3_COMPAT_WINDOWS_H
#define RR3_COMPAT_WINDOWS_H

#include <sys/stat.h>
#include <strings.h>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <cwchar>
#include <mutex>
#include <string>
#include <vector>

// macOS <sys/stat.h> turns these into macros for the BSD *timespec members,
// which would collide with the MSVC-shaped struct below.
#undef st_atime
#undef st_mtime
#undef st_ctime
#undef st_size

// ---------------------------------------------------------------------------
// Base types
// ---------------------------------------------------------------------------
using BOOL = int;
using BYTE = uint8_t;
using WORD = uint16_t;
using DWORD = uint32_t;
using QWORD = uint64_t;
using UINT = uint32_t;
using UINT32 = uint32_t;
using UINT16 = uint16_t;
using LONG = int32_t;
using ULONG = uint32_t;
using LONGLONG = int64_t;
using ULONGLONG = uint64_t;
using CHAR = char;
using WCHAR = wchar_t;
using LPCWSTR = const wchar_t*;
using LPWSTR = wchar_t*;
using LPCSTR = const char*;
using LPSTR = char*;
using PUCHAR = unsigned char*;
using UCHAR = unsigned char;

using HANDLE = void*;
using HMODULE = void*;
using HINSTANCE = void*;
using HWND = void*;
using HDC = void*;
using HICON = void*;
using HBRUSH = void*;
using HMENU = void*;
using HFONT = void*;
using HKEY = void*;
using FARPROC = void*;

using LPARAM = intptr_t;
using WPARAM = uintptr_t;
using DWORD_PTR = uintptr_t;
using FLOAT = float;
using SIZE_T = size_t;
using SSIZE_T = ssize_t;
using ADDRESS_FAMILY = unsigned short;
using SHORT = short;
using LRESULT = intptr_t;
using WNDPROC = LRESULT (*)(HWND, UINT, WPARAM, LPARAM);

#ifdef __OBJC__
// Objective-C already defines BOOL; keep our own name out of the way there.
#else
#ifndef TRUE
#define TRUE 1
#endif
#ifndef FALSE
#define FALSE 0
#endif
#endif

#ifndef TRUE
#define TRUE 1
#endif
#ifndef FALSE
#define FALSE 0
#endif

#define INVALID_HANDLE_VALUE (reinterpret_cast<HANDLE>(static_cast<intptr_t>(-1)))
#define INVALID_SOCKET (-1)

typedef struct RECT {
    LONG left;
    LONG top;
    LONG right;
    LONG bottom;
} RECT, *PRECT, *LPRECT;

typedef struct POINT {
    LONG x;
    LONG y;
} POINT, *PPOINT, *LPPOINT;

typedef struct SIZE {
    LONG cx;
    LONG cy;
} SIZE, *PSIZE;

typedef struct FILETIME {
    DWORD dwLowDateTime;
    DWORD dwHighDateTime;
} FILETIME, *PFILETIME;

union LARGE_INTEGER {
    struct {
        DWORD LowPart;
        LONG HighPart;
    } u;
    LONGLONG QuadPart;
};

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------
#define MEM_COMMIT 0x00001000
#define MEM_RESERVE 0x00002000
#define MEM_RELEASE 0x00008000
#define MEM_DECOMMIT 0x00004000
#define PAGE_NOACCESS 0x01
#define PAGE_READONLY 0x02
#define PAGE_READWRITE 0x04
#define PAGE_EXECUTE 0x10
#define PAGE_EXECUTE_READ 0x20
#define PAGE_EXECUTE_READWRITE 0x40
#define PAGE_EXECUTE_WRITECOPY 0x80

#define CP_UTF8 65001
#define CP_ACP 0
#define MB_ERR_INVALID_CHARS 0x00000008

#define STD_INPUT_HANDLE ((DWORD)-10)
#define STD_OUTPUT_HANDLE ((DWORD)-11)
#define STD_ERROR_HANDLE ((DWORD)-12)
#define FILE_TYPE_UNKNOWN 0x0000
#define FILE_TYPE_DISK 0x0001
#define FILE_TYPE_CHAR 0x0002
#define FILE_TYPE_PIPE 0x0003

#define FILE_BEGIN 0
#define FILE_CURRENT 1
#define FILE_END 2

#define MB_OK 0x00000000
#define MB_ICONINFORMATION 0x00000040
#define MB_ICONWARNING 0x00000030
#define MB_ICONERROR 0x00000010
#define SW_SHOWNORMAL 1

#define INFINITE 0xFFFFFFFF

// ---------------------------------------------------------------------------
// Memory
// ---------------------------------------------------------------------------
void* VirtualAlloc(void* lpAddress, size_t dwSize, DWORD flAllocationType, DWORD flProtect);
BOOL VirtualFree(void* lpAddress, size_t dwSize, DWORD dwFreeType);
BOOL VirtualProtect(void* lpAddress, size_t dwSize, DWORD flNewProtect, DWORD* lpflOldProtect);
BOOL VirtualLock(void* lpAddress, size_t dwSize);
BOOL VirtualUnlock(void* lpAddress, size_t dwSize);

// ---------------------------------------------------------------------------
// Time
// ---------------------------------------------------------------------------
void Sleep(DWORD dwMilliseconds);
DWORD GetTickCount(void);
ULONGLONG GetTickCount64(void);
BOOL QueryPerformanceCounter(LARGE_INTEGER* lpPerformanceCount);
BOOL QueryPerformanceFrequency(LARGE_INTEGER* lpFrequency);
void GetSystemTimeAsFileTime(FILETIME* ft);

// ---------------------------------------------------------------------------
// Strings
// ---------------------------------------------------------------------------
int MultiByteToWideChar(UINT CodePage, DWORD dwFlags, const char* lpMultiByteStr, int cbMultiByte,
                        WCHAR* lpWideCharStr, int cchWideChar);
int WideCharToMultiByte(UINT CodePage, DWORD dwFlags, const WCHAR* lpWideCharStr, int cchWideChar,
                        char* lpMultiByteStr, int cbMultiByte, const char* lpDefaultChar,
                        BOOL* lpUsedDefaultChar);

// ---------------------------------------------------------------------------
// Process / module / files
// ---------------------------------------------------------------------------
DWORD GetModuleFileNameW(HMODULE hModule, WCHAR* lpFilename, DWORD nSize);
DWORD GetModuleFileNameA(HMODULE hModule, char* lpFilename, DWORD nSize);
DWORD GetCurrentProcessId(void);
DWORD GetCurrentThreadId(void);
HANDLE GetCurrentProcess(void);
HMODULE GetModuleHandleW(const WCHAR* lpModuleName);
HMODULE LoadLibraryW(const WCHAR* lpLibFileName);
FARPROC GetProcAddress(HMODULE hModule, const char* lpProcName);
BOOL FreeLibrary(HMODULE hLibModule);
DWORD GetLastError(void);
void SetLastError(DWORD dwErrCode);

BOOL CloseHandle(HANDLE hObject);
BOOL ReadFile(HANDLE hFile, void* lpBuffer, DWORD nNumberOfBytesToRead,
              DWORD* lpNumberOfBytesRead, void* lpOverlapped);
BOOL WriteFile(HANDLE hFile, const void* lpBuffer, DWORD nNumberOfBytesToWrite,
               DWORD* lpNumberOfBytesWritten, void* lpOverlapped);
BOOL SetFilePointerEx(HANDLE hFile, LARGE_INTEGER liDistanceToMove,
                      LARGE_INTEGER* lpNewFilePointer, DWORD dwMoveMethod);

// ---------------------------------------------------------------------------
// Console (no-ops on macOS: the app is a normal terminal process)
// ---------------------------------------------------------------------------
BOOL AllocConsole(void);
BOOL FreeConsole(void);
HANDLE GetStdHandle(DWORD nStdHandle);
DWORD GetFileType(HANDLE hFile);
HWND GetConsoleWindow(void);
BOOL SetConsoleTitleW(const WCHAR* lpConsoleTitle);
int freopen_s(FILE** pFile, const char* filename, const char* mode, FILE* stream);

// ---------------------------------------------------------------------------
// Diagnostics / misc
// ---------------------------------------------------------------------------
typedef void (*_invalid_parameter_handler)(const wchar_t*, const wchar_t*, const wchar_t*,
                                           unsigned int, uintptr_t);
_invalid_parameter_handler _set_invalid_parameter_handler(_invalid_parameter_handler pNew);

struct EXCEPTION_RECORD;
struct EXCEPTION_POINTERS {
    EXCEPTION_RECORD* ExceptionRecord;
    void* ContextRecord;
};
void* AddVectoredExceptionHandler(ULONG First, void* Handler);
void SetProcessDPIAware(void);
BOOL SetProcessDpiAwarenessContext(void* value);
#define DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 (reinterpret_cast<void*>(-4))

int MessageBoxW(HWND hWnd, const LPCWSTR lpText, const LPCWSTR lpCaption, UINT uType);
HINSTANCE ShellExecuteW(HWND hwnd, const WCHAR* lpOperation, const WCHAR* lpFile,
                        const WCHAR* lpParameters, const WCHAR* lpDirectory, int nShowCmd);
BOOL CreateProcessW(const WCHAR* app, WCHAR* cmd, void* pa, void* ta, BOOL inherit,
                    DWORD flags, void* env, const WCHAR* cwd, void* si, void* pi);

// ---------------------------------------------------------------------------
// MSVC CRT aliases used by the bionic shim
// ---------------------------------------------------------------------------
using __int64 = long long;
using __time64_t = long long;

// MSVC spells the 64-bit stat struct `struct _stat64`.
#define _stat64 __stat64

struct __stat64;
int _wstat64(const wchar_t* path, struct __stat64* st);

struct __stat64 {
    int32_t st_dev;
    uint16_t st_ino;
    uint16_t st_mode;
    int16_t st_nlink;
    uint16_t st_uid;
    uint16_t st_gid;
    int32_t st_rdev;
    __int64 st_size;
    __int64 st_atime;
    __int64 st_mtime;
    __int64 st_ctime;
};

int _stricmp(const char* a, const char* b);
inline int _strnicmp(const char* a, const char* b, size_t n) { return strncasecmp(a, b, n); }
int _wcsnicmp(const wchar_t* a, const wchar_t* b, size_t n);
int _wcsicmp(const wchar_t* a, const wchar_t* b);

// ---- Win32 synchronisation/interlocked primitives used by the ARMv7 arena ----
// SRWLOCK is an exclusive lock in the port, so std::mutex has the right semantics.
using SRWLOCK = std::mutex;
#define SRWLOCK_INIT {}
inline void AcquireSRWLockExclusive(SRWLOCK* lock) { if (lock) lock->lock(); }
inline void ReleaseSRWLockExclusive(SRWLOCK* lock) { if (lock) lock->unlock(); }

inline unsigned char _BitScanReverse(unsigned long* index, unsigned long mask) {
    if (!mask) return 0;
    *index = 31ul - static_cast<unsigned long>(__builtin_clz(mask));
    return 1;
}
void* _aligned_malloc(size_t size, size_t alignment);
void _aligned_free(void* ptr);

int _wopen(const wchar_t* path, int oflag, int pmode);
FILE* _wfopen(const wchar_t* path, const wchar_t* mode);
FILE* _fdopen(int fd, const char* mode);

// On POSIX std::filesystem::path::c_str() is UTF-8 char*, so the port's call
// sites pass narrow paths to the MSVC "wide" helpers. Provide both spellings.
int _wopen(const char* path, int oflag, int pmode);
FILE* _wfopen(const char* path, const wchar_t* mode);
int _wstat64(const char* path, struct __stat64* st);
int _fileno(FILE* stream);
int _read(int fd, void* buf, unsigned int count);
int _write(int fd, const void* buf, unsigned int count);
int _close(int fd);
__int64 _lseeki64(int fd, __int64 offset, int origin);
__int64 _ftelli64(FILE* stream);
int _fseeki64(FILE* stream, __int64 offset, int origin);
int _fstat64(int fd, struct __stat64* st);
int _wstat64(const wchar_t* path, struct __stat64* st);
int _stati64(const char* path, struct __stat64* st);
int _pipe(int* fds, unsigned int psize, int textmode);

// ---- MSVC interlocked intrinsics on top of C11 atomics ----
// A single compare-exchange must NOT retry: on failure it returns the value that
// was actually there, and it must not write. Retrying would turn the guest's
// exclusive store (LDXR/STXR) into an unconditional write.
inline char _InterlockedCompareExchange8(volatile char* dest, char exchange, char comparand) {
    char expected = comparand;
    __atomic_compare_exchange_n(dest, &expected, exchange, false, __ATOMIC_SEQ_CST,
                                __ATOMIC_SEQ_CST);
    return expected;
}
inline short _InterlockedCompareExchange16(volatile short* dest, short exchange, short comparand) {
    short expected = comparand;
    __atomic_compare_exchange_n(dest, &expected, exchange, false, __ATOMIC_SEQ_CST,
                                __ATOMIC_SEQ_CST);
    return expected;
}
inline int32_t _InterlockedCompareExchange(volatile int32_t* dest, int32_t exchange, int32_t comparand) {
    int32_t expected = comparand;
    __atomic_compare_exchange_n(dest, &expected, exchange, false, __ATOMIC_SEQ_CST,
                                __ATOMIC_SEQ_CST);
    return expected;
}
inline int32_t _InterlockedExchange(volatile int32_t* dest, int32_t value) {
    return __atomic_exchange_n(dest, value, __ATOMIC_SEQ_CST);
}
inline int64_t _InterlockedCompareExchange64(volatile int64_t* dest, int64_t exchange, int64_t comparand) {
    int64_t expected = comparand;
    __atomic_compare_exchange_n(dest, &expected, exchange, false, __ATOMIC_SEQ_CST,
                                __ATOMIC_SEQ_CST);
    return expected;
}
unsigned char _InterlockedCompareExchange128(volatile int64_t* dest, int64_t exchangeHigh,
                                             int64_t exchangeLow, int64_t* comparand);

#ifndef strtok_s
#define strtok_s(str, delim, context) strtok_r((str), (delim), (context))
#endif
int _commit(int fd);
int _chsize_s(int fd, __int64 size);
intptr_t _get_osfhandle(int fd);

// File-type bits used when converting host stat() into the guest struct stat.
#define _S_IFMT 0170000
#define _S_IFDIR 0040000
#define _S_IFREG 0100000

inline int rr3_ctime_s(char* buf, size_t size, const std::time_t* t) {
    if (!buf || size < 26 || !t) return -1;
    return ctime_r(t, buf) ? 0 : -1;
}
#define ctime_s(buf, size, t) rr3_ctime_s((buf), (size), (t))
inline int rr3_localtime_s(struct tm* out, const time_t* t) { return localtime_r(t, out) ? 0 : -1; }
inline int rr3_gmtime_s(struct tm* out, const time_t* t) { return gmtime_r(t, out) ? 0 : -1; }
#define localtime_s(out, t) rr3_localtime_s((out), (t))
#define gmtime_s(out, t) rr3_gmtime_s((out), (t))

#ifndef _close
#define _close _close
#endif

#endif // RR3_COMPAT_WINDOWS_H
