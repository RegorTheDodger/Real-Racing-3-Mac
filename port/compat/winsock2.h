// Winsock -> BSD sockets compatibility layer for macOS.
//
// The bionic shim keeps a virtual fd table mapping guest fds to SOCKET handles.
// On Windows a SOCKET is a UINT_PTR; on macOS a socket is a plain int, so the
// same table works unchanged. Only the WSA-specific names need mapping.
#pragma once

#ifndef RR3_COMPAT_WINSOCK2_H
#define RR3_COMPAT_WINSOCK2_H

#include "windows.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

using SOCKET = int;
using u_long = unsigned long;
using u_int = unsigned int;
using u_short = unsigned short;
using USHORT = unsigned short;
using ADDRESS_FAMILY = unsigned short;

#ifndef INVALID_SOCKET
#define INVALID_SOCKET (-1)
#endif
#ifndef SOCKET_ERROR
#define SOCKET_ERROR (-1)
#endif

struct WSAData {
    WORD wVersion;
    WORD wHighVersion;
    char szDescription[257];
    char szSystemStatus[129];
    unsigned short iMaxSockets;
    unsigned short iMaxUdpDg;
    char* lpVendorInfo;
};
using WSADATA = WSAData;

inline int WSAStartup(WORD, WSADATA* data) {
    if (data) {
        std::memset(data, 0, sizeof(*data));
        data->wVersion = 0x0202;
        data->wHighVersion = 0x0202;
    }
    return 0;
}
inline int WSACleanup(void) { return 0; }
inline int closesocket(SOCKET s) { return ::close(s); }
inline int WSAGetLastError(void) { return errno; }

// Winsock error codes map onto the matching POSIX errno values so the guest
// errno translation table in bionic_libc.cpp stays correct.
#define WSAEINTR EINTR
#define WSAEBADF EBADF
#define WSAEACCES EACCES
#define WSAEFAULT EFAULT
#define WSAEINVAL EINVAL
#define WSAEMFILE EMFILE
#define WSAEWOULDBLOCK EWOULDBLOCK
#define WSAEINPROGRESS EINPROGRESS
#define WSAEALREADY EALREADY
#define WSAENOTSOCK ENOTSOCK
#define WSAEMSGSIZE EMSGSIZE
#define WSAEPROTONOSUPPORT EPROTONOSUPPORT
#define WSAEOPNOTSUPP EOPNOTSUPP
#define WSAEAFNOSUPPORT EAFNOSUPPORT
#define WSAEADDRINUSE EADDRINUSE
#define WSAEADDRNOTAVAIL EADDRNOTAVAIL
#define WSAENETDOWN ENETDOWN
#define WSAENETUNREACH ENETUNREACH
#define WSAECONNABORTED ECONNABORTED
#define WSAECONNRESET ECONNRESET
#define WSAENOBUFS ENOBUFS
#define WSAEISCONN EISCONN
#define WSAENOTCONN ENOTCONN
#define WSAESHUTDOWN ESHUTDOWN
#define WSAETIMEDOUT ETIMEDOUT
#define WSAECONNREFUSED ECONNREFUSED
#define WSAEHOSTUNREACH EHOSTUNREACH

#define FIONBIO 0x5421
#define FIONREAD 0x541B

#ifndef MAKEWORD
#define MAKEWORD(a, b) ((WORD)(((BYTE)(a)) | (((WORD)((BYTE)(b))) << 8)))
#endif

using WSAPOLLFD = struct pollfd;
#define WSAPoll poll

// Windows' socket calls take int* lengths where POSIX takes socklen_t*.
// The guest pointers are always int*, so wrap the handful the port uses.
inline int rr3_accept(SOCKET s, struct sockaddr* addr, int* addrlen) {
    socklen_t len = addrlen ? static_cast<socklen_t>(*addrlen) : 0;
    int r = ::accept(s, addr, addrlen ? &len : nullptr);
    if (addrlen) *addrlen = static_cast<int>(len);
    return r;
}
inline int rr3_getsockname(SOCKET s, struct sockaddr* addr, int* addrlen) {
    socklen_t len = addrlen ? static_cast<socklen_t>(*addrlen) : 0;
    int r = ::getsockname(s, addr, addrlen ? &len : nullptr);
    if (addrlen) *addrlen = static_cast<int>(len);
    return r;
}
inline int rr3_getpeername(SOCKET s, struct sockaddr* addr, int* addrlen) {
    socklen_t len = addrlen ? static_cast<socklen_t>(*addrlen) : 0;
    int r = ::getpeername(s, addr, addrlen ? &len : nullptr);
    if (addrlen) *addrlen = static_cast<int>(len);
    return r;
}
inline int rr3_getsockopt(SOCKET s, int level, int optname, void* optval, int* optlen) {
    socklen_t len = optlen ? static_cast<socklen_t>(*optlen) : 0;
    int r = ::getsockopt(s, level, optname, optval, optlen ? &len : nullptr);
    if (optlen) *optlen = static_cast<int>(len);
    return r;
}
inline int rr3_recvfrom(SOCKET s, void* buf, size_t len, int flags, struct sockaddr* from,
                        int* fromlen) {
    socklen_t fl = fromlen ? static_cast<socklen_t>(*fromlen) : 0;
    ssize_t r = ::recvfrom(s, buf, len, flags, from, fromlen ? &fl : nullptr);
    if (fromlen) *fromlen = static_cast<int>(fl);
    return static_cast<int>(r);
}
inline int rr3_sendto(SOCKET s, const void* buf, size_t len, int flags, const struct sockaddr* to,
                      int tolen) {
    return static_cast<int>(::sendto(s, buf, len, flags, to, static_cast<socklen_t>(tolen)));
}

#define accept rr3_accept
#define getsockname rr3_getsockname
#define getpeername rr3_getpeername
#define getsockopt rr3_getsockopt
#define recvfrom rr3_recvfrom
#define sendto rr3_sendto

// ioctlsocket(fd, FIONBIO, &mode) -> fcntl-based non-blocking toggle.
inline int ioctlsocket(SOCKET s, long cmd, u_long* argp) {
    if (cmd == FIONBIO) {
        int flags = fcntl(s, F_GETFL, 0);
        if (flags < 0) return SOCKET_ERROR;
        if (argp && *argp) {
            flags |= O_NONBLOCK;
        } else {
            flags &= ~O_NONBLOCK;
        }
        return fcntl(s, F_SETFL, flags) < 0 ? SOCKET_ERROR : 0;
    }
    if (cmd == FIONREAD && argp) {
        int avail = 0;
        if (ioctl(s, FIONREAD, &avail) < 0) return SOCKET_ERROR;
        *argp = static_cast<u_long>(avail);
        return 0;
    }
    return SOCKET_ERROR;
}

#endif // RR3_COMPAT_WINSOCK2_H
