#pragma once
// On macOS the BSD socket headers already provide getaddrinfo/freeaddrinfo,
// inet_ntop/inet_pton and the sockaddr variants that ws2tcpip.h adds on Windows.
#include "winsock2.h"
