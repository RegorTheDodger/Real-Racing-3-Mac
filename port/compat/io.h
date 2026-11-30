#pragma once
// <io.h> on Windows: low-level file descriptors. Declarations live in windows.h.
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "windows.h"

#ifndef _O_RDONLY
#define _O_RDONLY O_RDONLY
#endif
#ifndef _O_WRONLY
#define _O_WRONLY O_WRONLY
#endif
#ifndef _O_RDWR
#define _O_RDWR O_RDWR
#endif
#ifndef _O_CREAT
#define _O_CREAT O_CREAT
#endif
#ifndef _O_TRUNC
#define _O_TRUNC O_TRUNC
#endif
#ifndef _O_APPEND
#define _O_APPEND O_APPEND
#endif
#ifndef _O_BINARY
#define _O_BINARY 0
#endif
#ifndef _O_EXCL
#define _O_EXCL O_EXCL
#endif
#ifndef _O_NOINHERIT
#define _O_NOINHERIT 0
#endif
#ifndef _S_IREAD
#define _S_IREAD 0400
#endif
#ifndef _S_IWRITE
#define _S_IWRITE 0200
#endif
#ifndef O_BINARY
#define O_BINARY 0
#endif
