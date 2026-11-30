#pragma once
// Small hooks that must live in Objective-C++ on macOS but are called from the
// portable C++ entry point (main.cpp).

#ifdef __APPLE__
struct SDL_Window;

// Returns the CALayer backing an SDL window's content view. ANGLE's Metal
// backend validates EGLNativeWindowType as a CALayer (it attaches its own
// CAMetalLayer as a sublayer). Returns nullptr on failure.
void* Rr3GetRenderLayerForSDLWindow(SDL_Window* win);
#endif
