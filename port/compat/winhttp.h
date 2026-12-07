// WinHTTP subset used by the port (GitHub updates + Project Resurrection online
// stubs), implemented over libcurl. Keeping the WinHTTP shape means updater.cpp
// and java_offline_stubs.cpp stay byte-identical to the Windows sources.
#pragma once

#ifndef RR3_COMPAT_WINHTTP_H
#define RR3_COMPAT_WINHTTP_H

#include "windows.h"

using HINTERNET = void*;

#define WINHTTP_ACCESS_TYPE_DEFAULT_PROXY 0
#define WINHTTP_ACCESS_TYPE_NAMED_PROXY 3
#define WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY 4

#define WINHTTP_FLAG_SECURE 0x00800000
#define WINHTTP_FLAG_ASYNC 0x10000000

#define WINHTTP_NO_PROXY_NAME nullptr
#define WINHTTP_NO_PROXY_BYPASS nullptr
#define WINHTTP_NO_REFERER nullptr
#define WINHTTP_DEFAULT_ACCEPT_TYPES nullptr
#define WINHTTP_NO_ADDITIONAL_HEADERS nullptr
#define WINHTTP_NO_REQUEST_DATA nullptr
#define WINHTTP_NO_HEADER_INDEX nullptr
#define WINHTTP_HEADER_NAME_BY_INDEX nullptr

#define INTERNET_DEFAULT_HTTP_PORT 80
#define INTERNET_DEFAULT_HTTPS_PORT 443

#define INTERNET_SCHEME_HTTP 1
#define INTERNET_SCHEME_HTTPS 2

#define WINHTTP_QUERY_STATUS_CODE 19
#define WINHTTP_QUERY_RAW_HEADERS_CRLF 22
#define WINHTTP_QUERY_CONTENT_LENGTH 5
#define WINHTTP_QUERY_FLAG_NUMBER 0x20000000

#define WINHTTP_OPTION_REDIRECT_POLICY 88
#define WINHTTP_OPTION_SECURITY_FLAGS 31
#define WINHTTP_OPTION_SECURE_PROTOCOLS 84

#define WINHTTP_OPTION_REDIRECT_POLICY_DISALLOW_HTTPS_TO_HTTP 1
#define WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS 2

#define WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 0x00000800
#define WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3 0x00002000

#define SECURITY_FLAG_IGNORE_UNKNOWN_CA 0x00000100
#define SECURITY_FLAG_IGNORE_CERT_DATE_INVALID 0x00002000
#define SECURITY_FLAG_IGNORE_CERT_CN_INVALID 0x00001000
#define SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE 0x00000200

struct URL_COMPONENTS {
    DWORD dwStructSize;
    LPWSTR lpszScheme;
    DWORD dwSchemeLength;
    int nScheme;
    LPWSTR lpszHostName;
    DWORD dwHostNameLength;
    int nPort;
    LPWSTR lpszUserName;
    DWORD dwUserNameLength;
    LPWSTR lpszPassword;
    DWORD dwPasswordLength;
    LPWSTR lpszUrlPath;
    DWORD dwUrlPathLength;
    LPWSTR lpszExtraInfo;
    DWORD dwExtraInfoLength;
};

// Upstream v1.5.0 spells the struct with the W suffix; keep one definition.
using URL_COMPONENTSW = URL_COMPONENTS;

HINTERNET WinHttpOpen(const WCHAR* pszAgentW, DWORD dwAccessType, const WCHAR* pszProxyW,
                      const WCHAR* pszProxyBypassW, DWORD dwFlags);
HINTERNET WinHttpConnect(HINTERNET hSession, const WCHAR* pswzServerName, int nServerPort,
                         DWORD dwReserved);
HINTERNET WinHttpOpenRequest(HINTERNET hConnect, const WCHAR* pwszVerb, const WCHAR* pwszObjectName,
                             const WCHAR* pwszVersion, const WCHAR* pwszReferrer,
                             const WCHAR** ppwszAcceptTypes, DWORD dwFlags);
BOOL WinHttpSetTimeouts(HINTERNET hInternet, int nResolveTimeout, int nConnectTimeout,
                        int nSendTimeout, int nReceiveTimeout);
BOOL WinHttpSetOption(HINTERNET hInternet, DWORD dwOption, void* lpBuffer, DWORD dwBufferLength);
BOOL WinHttpSendRequest(HINTERNET hRequest, const WCHAR* lpszHeaders, DWORD dwHeadersLength,
                        void* lpOptional, DWORD dwOptionalLength, DWORD dwTotalLength,
                        DWORD_PTR dwContext);
BOOL WinHttpReceiveResponse(HINTERNET hRequest, void* lpReserved);
BOOL WinHttpQueryHeaders(HINTERNET hRequest, DWORD dwInfoLevel, const WCHAR* pwszName,
                         void* lpBuffer, DWORD* lpdwBufferLength, DWORD* lpdwIndex);
BOOL WinHttpQueryDataAvailable(HINTERNET hRequest, DWORD* lpdwNumberOfBytesAvailable);
BOOL WinHttpReadData(HINTERNET hRequest, void* lpBuffer, DWORD dwNumberOfBytesToRead,
                     DWORD* lpdwNumberOfBytesRead);
BOOL WinHttpCloseHandle(HINTERNET hInternet);
BOOL WinHttpCrackUrl(const WCHAR* pwszUrl, DWORD dwUrlLength, DWORD dwFlags, URL_COMPONENTS* lpUrlComponents);

#endif // RR3_COMPAT_WINHTTP_H
