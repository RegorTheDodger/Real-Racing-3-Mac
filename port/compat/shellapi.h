#pragma once
// ShellExecuteW is declared in the compat windows.h and implemented with `open`
// in win32_shim.cpp. Nothing else from shellapi.h is used by the port.
#include "windows.h"
