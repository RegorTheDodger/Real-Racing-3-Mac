# Apple Silicon (macOS arm64) build for the RR3 PC port.
#
# The guest runtime is unchanged: Android arm64 libs are still mapped by the
# custom ELF loader and executed by Dynarmic (which has an AArch64 host backend).
# Only the host services differ:
#   GLES/EGL  -> ANGLE with the Metal backend
#   audio     -> SDL2 (CoreAudio)
#   text      -> CoreText (DirectWrite-compatible shim)
#   HTTP      -> libcurl (WinHTTP-compatible shim)
#   launcher  -> AppKit window (configurator_mac.mm)

if(NOT APPLE)
    message(FATAL_ERROR "AppleSilicon.cmake is macOS-only")
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_OBJCXX_STANDARD 20)

# This fork publishes its own releases, so the launcher's update check must follow them
# instead of the Windows upstream's tags.
add_compile_definitions("RR3_GITHUB_REPO_SLUG=\"RegorTheDodger/Real-Racing-3-Mac\"")

if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()

if(NOT CMAKE_OSX_ARCHITECTURES)
    set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "" FORCE)
endif()

set(RR3_PORT_DIR "${CMAKE_CURRENT_SOURCE_DIR}")
set(RR3_TP "${RR3_PORT_DIR}/third_party")

# Launcher key art. It sits next to the dev binaries and inside the app bundle
# (mac/make_app.sh copies it into Contents/Resources).
configure_file("${RR3_PORT_DIR}/assets/launcher_bg.jpg"
               "${CMAKE_BINARY_DIR}/launcher_bg.jpg" COPYONLY)
configure_file("${RR3_PORT_DIR}/assets/launcher_bg_blur.jpg"
               "${CMAKE_BINARY_DIR}/launcher_bg_blur.jpg" COPYONLY)
configure_file("${RR3_PORT_DIR}/assets/launcher_hero.jpg"
               "${CMAKE_BINARY_DIR}/launcher_hero.jpg" COPYONLY)
configure_file("${RR3_PORT_DIR}/assets/rr3_icon_mac.png"
               "${CMAKE_BINARY_DIR}/rr3_icon_mac.png" COPYONLY)
configure_file("${RR3_PORT_DIR}/assets/launcher_icon.png"
               "${CMAKE_BINARY_DIR}/launcher_icon.png" COPYONLY)

find_package(ZLIB REQUIRED)

# SDL2: prefer the CMake package that Homebrew's sdl2/sdl2-compat installs and
# fall back to pkg-config if only a .pc file is available.
find_package(SDL2 CONFIG QUIET)
if(TARGET SDL2::SDL2)
    set(RR3_SDL_TARGET SDL2::SDL2)
else()
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(SDL2 REQUIRED IMPORTED_TARGET sdl2)
    set(RR3_SDL_TARGET PkgConfig::SDL2)
endif()

find_package(CURL REQUIRED)

# ---- Dynarmic (A32 + A64 -> AArch64 host JIT) ----
# A32 is what runs 32-bit armeabi-v7a APKs (RR3 v3.6.0 and older), added upstream in v1.4.0.
set(BOOST_ROOT "${RR3_TP}/boost" CACHE PATH "" FORCE)
set(Boost_INCLUDE_DIR "${RR3_TP}/boost" CACHE PATH "" FORCE)
set(Boost_NO_SYSTEM_PATHS ON CACHE BOOL "" FORCE)
set(DYNARMIC_FRONTENDS "A32;A64" CACHE STRING "" FORCE)
set(DYNARMIC_TESTS OFF CACHE BOOL "" FORCE)
set(DYNARMIC_USE_BUNDLED_EXTERNALS ON CACHE BOOL "" FORCE)
set(DYNARMIC_WARNINGS_AS_ERRORS OFF CACHE BOOL "" FORCE)
set(DYNARMIC_USE_PRECOMPILED_HEADERS OFF CACHE BOOL "" FORCE)
set(DYNARMIC_FATAL_ERRORS OFF CACHE BOOL "" FORCE)
add_subdirectory("${RR3_TP}/dynarmic" EXCLUDE_FROM_ALL)

# ---- ANGLE (Metal) ----
# ANGLE is not distributable as a Homebrew formula, so the port links dylibs from
# a directory you provide. Build them with mac/build_angle.sh, or drop a prebuilt
# libEGL.dylib + libGLESv2.dylib into third_party/angle-macos/lib.
set(ANGLE_MACOS_DIR "${RR3_TP}/angle-macos" CACHE PATH "Directory with ANGLE include/ and lib/")
set(ANGLE_INCLUDE_DIR "${RR3_TP}/angle/include" CACHE PATH "ANGLE public headers")
set(ANGLE_EGL_LIB "${ANGLE_MACOS_DIR}/lib/libEGL.dylib" CACHE FILEPATH "libEGL.dylib")
set(ANGLE_GLES_LIB "${ANGLE_MACOS_DIR}/lib/libGLESv2.dylib" CACHE FILEPATH "libGLESv2.dylib")

if(NOT EXISTS "${ANGLE_EGL_LIB}" OR NOT EXISTS "${ANGLE_GLES_LIB}")
    message(FATAL_ERROR
        "ANGLE dylibs not found.\n"
        "  Expected: ${ANGLE_EGL_LIB}\n"
        "            ${ANGLE_GLES_LIB}\n"
        "Build them with port/mac/build_angle.sh, or configure with\n"
        "  -DANGLE_MACOS_DIR=/path/to/dir   (containing lib/libEGL.dylib and lib/libGLESv2.dylib)")
endif()

add_library(ANGLE_EGL SHARED IMPORTED)
set_target_properties(ANGLE_EGL PROPERTIES
    IMPORTED_LOCATION "${ANGLE_EGL_LIB}"
    INTERFACE_INCLUDE_DIRECTORIES "${ANGLE_INCLUDE_DIR}"
)
add_library(ANGLE_GLESv2 SHARED IMPORTED)
set_target_properties(ANGLE_GLESv2 PROPERTIES
    IMPORTED_LOCATION "${ANGLE_GLES_LIB}"
    INTERFACE_INCLUDE_DIRECTORIES "${ANGLE_INCLUDE_DIR}"
)

# ANGLE dylibs use @rpath install names, so copy them next to the binaries.
set(RR3_ANGLE_STAGE "${CMAKE_BINARY_DIR}/angle")
file(MAKE_DIRECTORY "${RR3_ANGLE_STAGE}")
configure_file("${ANGLE_EGL_LIB}" "${RR3_ANGLE_STAGE}/libEGL.dylib" COPYONLY)
configure_file("${ANGLE_GLES_LIB}" "${RR3_ANGLE_STAGE}/libGLESv2.dylib" COPYONLY)

# ---- Shared compile settings ----
set(RR3_COMPAT_DEFINES SDL_MAIN_HANDLED)
set(RR3_COMPAT_INCLUDES "${RR3_PORT_DIR}/compat")
set(RR3_SINGLE_HEADER_INCLUDES "${RR3_TP}/rg-etc1" "${RR3_TP}/stb")

add_library(rr3_platform STATIC
    compat/win32_shim.cpp
    compat/winhttp_shim.cpp
    compat/dwrite_coretext.cpp
)
target_include_directories(rr3_platform PUBLIC "${RR3_COMPAT_INCLUDES}")
target_compile_definitions(rr3_platform PUBLIC ${RR3_COMPAT_DEFINES})
target_link_libraries(rr3_platform PUBLIC
    CURL::libcurl
    "-framework CoreText"
    "-framework CoreGraphics"
    "-framework CoreFoundation"
    "-framework Foundation"
)

# ---- Core config + distribution tools + updater ----
add_library(rr3_config_lib STATIC
    src/config.cpp
    src/discord_rpc.cpp
    src/dist_tools.cpp
    src/updater.cpp
)
target_include_directories(rr3_config_lib PUBLIC src "${RR3_COMPAT_INCLUDES}")
target_link_libraries(rr3_config_lib PUBLIC rr3_platform ZLIB::ZLIB)

# ---- CPU + ELF loader ----
add_library(rr3_core STATIC
    src/cpu_dynarmic.cpp
    src/elf_loader.cpp
    src/rr3_patches.cpp
)
target_include_directories(rr3_core PUBLIC src "${RR3_COMPAT_INCLUDES}")
target_link_libraries(rr3_core PUBLIC dynarmic rr3_platform)

# ---- Bionic libc + layered VFS ----
add_library(rr3_bionic STATIC
    src/vfs.cpp
    src/bionic_libc.cpp
)
target_include_directories(rr3_bionic PUBLIC src)
target_link_libraries(rr3_bionic PUBLIC rr3_core rr3_config_lib)

# ---- ANGLE GLES2 bridge + fake JNI ----
add_library(rr3_gles_jni STATIC
    src/gles_bridge.cpp
    src/jni_env.cpp
    "${RR3_TP}/rg-etc1/rg_etc1.cpp"
)
target_include_directories(rr3_gles_jni PUBLIC src ${RR3_SINGLE_HEADER_INCLUDES})
target_link_libraries(rr3_gles_jni PUBLIC rr3_core rr3_config_lib ANGLE_EGL ANGLE_GLESv2)

# ---- Main executable ----
add_executable(rr3_pc
    src/main.cpp
    src/configurator_mac.mm
    src/movie_player_mac.mm
    src/java_firemint.cpp
    src/java_offline_stubs.cpp
    src/audio_opensl.cpp
    src/input_pc.cpp
)
set_source_files_properties(src/configurator_mac.mm src/movie_player_mac.mm
    PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_include_directories(rr3_pc PRIVATE
    src
    ${RR3_SINGLE_HEADER_INCLUDES}
    "${RR3_COMPAT_INCLUDES}"
)
target_compile_definitions(rr3_pc PRIVATE ${RR3_COMPAT_DEFINES})
target_link_libraries(rr3_pc PRIVATE
    rr3_bionic
    rr3_gles_jni
    rr3_platform
    ${RR3_SDL_TARGET}
    ANGLE_EGL
    ANGLE_GLESv2
    ZLIB::ZLIB
    "-framework Cocoa"
    "-framework Metal"
    "-framework QuartzCore"
    "-framework AVFoundation"
    "-framework CoreMedia"
    "-framework CoreVideo"
)
set_target_properties(rr3_pc PROPERTIES BUILD_RPATH "@executable_path/angle")
add_custom_command(TARGET rr3_pc POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${RR3_ANGLE_STAGE}" "$<TARGET_FILE_DIR:rr3_pc>/angle")

# ---- Tests ----
add_executable(test_smoke tests/test_smoke.cpp)
target_include_directories(test_smoke PRIVATE src "${RR3_COMPAT_INCLUDES}")
target_compile_definitions(test_smoke PRIVATE ${RR3_COMPAT_DEFINES})
target_link_libraries(test_smoke PRIVATE rr3_config_lib dynarmic ${RR3_SDL_TARGET} ZLIB::ZLIB)

add_executable(test_elf_cpu tests/test_elf_cpu.cpp)
target_include_directories(test_elf_cpu PRIVATE src "${RR3_COMPAT_INCLUDES}")
target_link_libraries(test_elf_cpu PRIVATE rr3_core)

add_executable(test_bionic_vfs tests/test_bionic_vfs.cpp)
target_include_directories(test_bionic_vfs PRIVATE src "${RR3_COMPAT_INCLUDES}")
target_link_libraries(test_bionic_vfs PRIVATE rr3_bionic rr3_gles_jni)

add_executable(test_gles_jni
    tests/test_gles_jni.cpp
    src/java_firemint.cpp
    src/java_offline_stubs.cpp
    src/configurator_mac.mm
)
set_source_files_properties(src/configurator_mac.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_include_directories(test_gles_jni PRIVATE
    src ${RR3_SINGLE_HEADER_INCLUDES} "${RR3_COMPAT_INCLUDES}")
target_compile_definitions(test_gles_jni PRIVATE ${RR3_COMPAT_DEFINES})
target_link_libraries(test_gles_jni PRIVATE
    rr3_bionic rr3_gles_jni rr3_platform ${RR3_SDL_TARGET} ZLIB::ZLIB
    "-framework Cocoa" "-framework Metal" "-framework QuartzCore")
set_target_properties(test_gles_jni PROPERTIES BUILD_RPATH "@executable_path/angle")

add_executable(test_input_resize
    tests/test_input_resize.cpp
    src/input_pc.cpp
    src/configurator_mac.mm
)
set_source_files_properties(src/configurator_mac.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_include_directories(test_input_resize PRIVATE src "${RR3_COMPAT_INCLUDES}")
target_compile_definitions(test_input_resize PRIVATE ${RR3_COMPAT_DEFINES})
target_link_libraries(test_input_resize PRIVATE
    rr3_bionic rr3_gles_jni rr3_platform ${RR3_SDL_TARGET}
    "-framework Cocoa" "-framework Metal" "-framework QuartzCore")
set_target_properties(test_input_resize PROPERTIES BUILD_RPATH "@executable_path/angle")

add_custom_command(TARGET test_gles_jni POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${RR3_ANGLE_STAGE}" "$<TARGET_FILE_DIR:test_gles_jni>/angle")
add_custom_command(TARGET test_input_resize POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${RR3_ANGLE_STAGE}" "$<TARGET_FILE_DIR:test_input_resize>/angle")

message(STATUS "RR3 macOS build configured (arm64, ANGLE=${ANGLE_MACOS_DIR})")
