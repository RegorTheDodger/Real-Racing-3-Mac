#pragma once
// <direct.h> on Windows: directory helpers. POSIX equivalents live here.
#include <sys/stat.h>
#include <unistd.h>

#include "windows.h"

#ifndef _mkdir
#define _mkdir(path) mkdir((path), 0777)
#endif
#ifndef _rmdir
#define _rmdir(path) rmdir(path)
#endif
#ifndef _chdir
#define _chdir(path) chdir(path)
#endif
#ifndef _getcwd
#define _getcwd(buf, size) getcwd((buf), (size))
#endif
