cmake_minimum_required(VERSION 3.5.0)
project(hmcl_runtime LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(hmcl_runtime SHARED
    napi_init.cpp
    xcomponent_bridge.cpp
    jvm_launcher.cpp
)

target_include_directories(hmcl_runtime PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

target_link_libraries(hmcl_runtime PUBLIC
    libace_napi.z.so
    libace_ndk.z.so
    libnative_window.so
    libhilog_ndk.z.so
    dl
)

# Phase 2.2C-2: signed OpenAL 1.1 / ALC 1.1 compatibility shim for LWJGL.
add_library(openal SHARED openal_shim.cpp)

target_include_directories(openal PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

target_link_libraries(openal PRIVATE
    dl
    libohaudio.so
    libhilog_ndk.z.so
)

# Phase 2.4: lightweight Vulkan pass-through shim that bridges/emulates
# VK_EXT_vertex_attribute_divisor (stepRate=1 core rate) on Maleoon 910.
add_library(vk_hhmcl_shim SHARED vulkan_shim.cpp)

target_link_libraries(vk_hhmcl_shim PRIVATE
    dl
    libhilog_ndk.z.so
)

# Phase 2.5: HarmonyOS GLFW 3.4 C ABI compatibility shim (Vulkan OHOS surface +
# EGL/GL context + XComponent input bridge) for MC 26.2 and 1.16-1.21.x versions.
add_library(glfw SHARED glfw_shim.cpp)

target_link_libraries(glfw PRIVATE
    dl
    libhilog_ndk.z.so
    libnative_window.so
)

# Phase 2.5: minimal stub satisfying DT_NEEDED libamcl_game_dialog.so for
# bundled liblwjgl_tinyfd.so (prevents UnsatisfiedLinkError during LWJGL init).
add_library(amcl_game_dialog SHARED amcl_game_dialog_shim.cpp)

target_link_libraries(amcl_game_dialog PRIVATE
    libhilog_ndk.z.so
)

# Phase 2.2D: standalone signed MobileGlues (OpenGL 4.x -> hardware GLES 3.2)
# translator for SDL3 + LWJGL. The checkout is intentionally ignored by Git;
# restore it with: node tools/sync_mobileglues.mjs
set(MOBILEGLUES_CPP_DIR
    ${CMAKE_CURRENT_SOURCE_DIR}/third_party/MobileGlues/MobileGlues-cpp
)
if(NOT EXISTS "${MOBILEGLUES_CPP_DIR}/CMakeLists.txt")
    message(FATAL_ERROR
        "MobileGlues is not synchronized. Run `node tools/sync_mobileglues.mjs` from the "
        "repository root first: it clones upstream commit 7cf33a1, initializes recursive "
        "submodules, and applies patches/mobileglues/hhmcl_ohos_framegen_and_egl.patch."
    )
endif()
set(MOBILEGLUES_BUILD_STANDALONE ON CACHE BOOL "Build libmobileglues.so" FORCE)
set(MOBILEGLUES_AUTO_INIT ON CACHE BOOL "Initialize MobileGlues from a library constructor" FORCE)
set(MOBILEGLUES_ENABLE_PROFILING OFF CACHE BOOL "Build Perfetto profiling integration" FORCE)

add_subdirectory(
    ${MOBILEGLUES_CPP_DIR}
    ${CMAKE_CURRENT_BINARY_DIR}/mobileglues
)

# Keep the final shared library next to libhmcl_runtime.so/libopenal.so so Hvigor
# collects and signs it into libs/arm64/libmobileglues.so.
if(TARGET mobileglues AND CMAKE_LIBRARY_OUTPUT_DIRECTORY)
    set_target_properties(mobileglues PROPERTIES
        LIBRARY_OUTPUT_DIRECTORY "${CMAKE_LIBRARY_OUTPUT_DIRECTORY}"
    )
endif()
