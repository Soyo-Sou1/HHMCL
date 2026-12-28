#include "hilog/log.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLGlfw"

namespace {

// ---------------------------------------------------------------------------
// GLFW 3.4 ABI constants
// ---------------------------------------------------------------------------
constexpr int kGlfwTrue = 1;
constexpr int kGlfwFalse = 0;
constexpr int kGlfwRelease = 0;
constexpr int kGlfwPress = 1;
constexpr int kGlfwRepeat = 2;

constexpr int kGlfwFocused = 0x00020001;
constexpr int kGlfwIconified = 0x00020002;
constexpr int kGlfwResizable = 0x00020003;
constexpr int kGlfwVisible = 0x00020004;
constexpr int kGlfwDecorated = 0x00020005;
constexpr int kGlfwAutoIconify = 0x00020006;
constexpr int kGlfwFloating = 0x00020007;
constexpr int kGlfwMaximized = 0x00020008;
constexpr int kGlfwCenterCursor = 0x00020009;
constexpr int kGlfwTransparentFramebuffer = 0x0002000A;
constexpr int kGlfwHovered = 0x0002000B;
constexpr int kGlfwFocusOnShow = 0x0002000C;

constexpr int kGlfwClientApi = 0x00022001;
constexpr int kGlfwContextVersionMajor = 0x00022002;
constexpr int kGlfwContextVersionMinor = 0x00022003;
constexpr int kGlfwContextRevision = 0x00022004;
constexpr int kGlfwContextRobustness = 0x00022005;
constexpr int kGlfwOpenglForwardCompat = 0x00022006;
constexpr int kGlfwOpenglDebugContext = 0x00022007;
constexpr int kGlfwOpenglProfile = 0x00022008;
constexpr int kGlfwContextReleaseBehavior = 0x00022009;
constexpr int kGlfwContextNoError = 0x0002200A;
constexpr int kGlfwContextCreationApi = 0x0002200B;
constexpr int kGlfwSrgbCapable = 0x0002100E;

constexpr int kGlfwRedBits = 0x00021001;
constexpr int kGlfwGreenBits = 0x00021002;
constexpr int kGlfwBlueBits = 0x00021003;
constexpr int kGlfwAlphaBits = 0x00021004;
constexpr int kGlfwDepthBits = 0x00021005;
constexpr int kGlfwStencilBits = 0x00021006;

constexpr int kGlfwNoApi = 0;
constexpr int kGlfwOpenGlApi = 0x00030001;
constexpr int kGlfwOpenGlEsApi = 0x00030002;
constexpr int kGlfwOpenGlCoreProfile = 0x00032001;
constexpr int kGlfwOpenGlCompatProfile = 0x00032002;

constexpr int kGlfwCursor = 0x00033001;
constexpr int kGlfwStickyKeys = 0x00033002;
constexpr int kGlfwStickyMouseButtons = 0x00033003;
constexpr int kGlfwLockKeyMods = 0x00033004;
constexpr int kGlfwRawMouseMotion = 0x00033005;
constexpr int kGlfwIme = 0x00033006;

constexpr int kGlfwCursorNormal = 0x00034001;
constexpr int kGlfwCursorHidden = 0x00034002;
constexpr int kGlfwCursorDisabled = 0x00034003;

constexpr int kGlfwModShift = 0x0001;
constexpr int kGlfwModControl = 0x0002;
constexpr int kGlfwModAlt = 0x0004;
constexpr int kGlfwModSuper = 0x0008;

constexpr int kGlfwKeyLeftShift = 340;
constexpr int kGlfwKeyLeftControl = 341;
constexpr int kGlfwKeyLeftAlt = 342;
constexpr int kGlfwKeyLeftSuper = 343;
constexpr int kGlfwKeyRightShift = 344;
constexpr int kGlfwKeyRightControl = 345;
constexpr int kGlfwKeyRightAlt = 346;
constexpr int kGlfwKeyRightSuper = 347;

constexpr int kGlfwPlatformWayland = 0x00060003;

constexpr int kGlfwErrorNotInitialized = 0x00010001;
constexpr int kGlfwErrorInvalidValue = 0x00010004;
constexpr int kGlfwErrorPlatformError = 0x00010008;
constexpr int kGlfwErrorApiUnavailable = 0x00010006;

// Host InputEventKind values matching runtime_contract.h
constexpr int32_t kEvtKey = 1;
constexpr int32_t kEvtMouseButton = 2;
constexpr int32_t kEvtMouseMotion = 3;
constexpr int32_t kEvtPointerAbs = 4;
constexpr int32_t kEvtMouseWheel = 5;
constexpr int32_t kEvtQuit = 6;
constexpr int32_t kEvtTextChar = 7;

// ---------------------------------------------------------------------------
// Minimal Vulkan ABI definitions
// ---------------------------------------------------------------------------
using VkInstancePtr = void *;
using VkPhysicalDevicePtr = void *;
using VkVoidFn = void (*)();
using PfnVkGetInstanceProcAddr = VkVoidFn (*)(VkInstancePtr instance, const char *pName);

struct VkSurfaceCreateInfoOHOS {
    uint32_t sType;
    const void *pNext;
    uint32_t flags;
    void *window;
};

constexpr uint32_t kVkStypeSurfaceCreateInfoOHOS = 1000685000u;
constexpr int32_t kVkSuccess = 0;
constexpr int32_t kVkErrorInitializationFailed = -3;
constexpr int32_t kVkErrorExtensionNotPresent = -7;

using PfnVkCreateSurfaceOHOS = int32_t (*)(VkInstancePtr instance,
                                           const VkSurfaceCreateInfoOHOS *pCreateInfo,
                                           const void *pAllocator,
                                           uint64_t *pSurface);

// ---------------------------------------------------------------------------
// Minimal EGL ABI definitions
// ---------------------------------------------------------------------------
using EglDisplay = void *;
using EglConfig = void *;
using EglSurface = void *;
using EglContext = void *;
using EglNativeDisplayType = void *;
using EglNativeWindowType = void *;
using EglBool = unsigned int;
using EglInt = int32_t;
using EglEnum = unsigned int;

constexpr EglDisplay kEglNoDisplay = nullptr;
constexpr EglSurface kEglNoSurface = nullptr;
constexpr EglContext kEglNoContext = nullptr;
constexpr EglBool kEglFalse = 0;
constexpr EglBool kEglTrue = 1;
constexpr EglInt kEglNone = 0x3038;
constexpr EglInt kEglAlphaSize = 0x3021;
constexpr EglInt kEglBlueSize = 0x3022;
constexpr EglInt kEglGreenSize = 0x3023;
constexpr EglInt kEglRedSize = 0x3024;
constexpr EglInt kEglDepthSize = 0x3025;
constexpr EglInt kEglStencilSize = 0x3026;
constexpr EglInt kEglSurfaceType = 0x3033;
constexpr EglInt kEglWindowBit = 0x0004;
constexpr EglInt kEglPbufferBit = 0x0001;
constexpr EglInt kEglRenderableType = 0x3040;
constexpr EglInt kEglOpenglEs2Bit = 0x0004;
constexpr EglInt kEglOpenglEs3Bit = 0x0040;
constexpr EglInt kEglOpenglBit = 0x0008;
constexpr EglInt kEglWidth = 0x3057;
constexpr EglInt kEglHeight = 0x3056;
constexpr EglInt kEglContextClientVersion = 0x3098;
constexpr EglInt kEglContextMajorVersion = 0x3098;
constexpr EglInt kEglContextMinorVersion = 0x30FB;
constexpr EglInt kEglContextOpenGlProfileMask = 0x30FD;
constexpr EglInt kEglContextOpenGlCoreProfileBit = 0x00000001;
constexpr EglInt kEglContextOpenGlCompatProfileBit = 0x00000002;
constexpr EglInt kEglGlColorspace = 0x309D;
constexpr EglInt kEglGlColorspaceLinear = 0x308A;
constexpr EglEnum kEglOpenGlApi = 0x30A2;
constexpr EglEnum kEglOpenGlEsApi = 0x30A0;

struct EglProcs {
    bool loaded = false;
    void *eglHandle = nullptr;
    void *glHandle = nullptr;
    EglDisplay (*getDisplay)(EglNativeDisplayType) = nullptr;
    EglBool (*initialize)(EglDisplay, EglInt *, EglInt *) = nullptr;
    EglBool (*bindApi)(EglEnum) = nullptr;
    EglBool (*chooseConfig)(EglDisplay, const EglInt *, EglConfig *, EglInt, EglInt *) = nullptr;
    EglSurface (*createWindowSurface)(EglDisplay, EglConfig, EglNativeWindowType, const EglInt *) = nullptr;
    EglSurface (*createPbufferSurface)(EglDisplay, EglConfig, const EglInt *) = nullptr;
    EglContext (*createContext)(EglDisplay, EglConfig, EglContext, const EglInt *) = nullptr;
    EglBool (*makeCurrent)(EglDisplay, EglSurface, EglSurface, EglContext) = nullptr;
    EglBool (*swapBuffers)(EglDisplay, EglSurface) = nullptr;
    EglBool (*swapInterval)(EglDisplay, EglInt) = nullptr;
    EglBool (*destroySurface)(EglDisplay, EglSurface) = nullptr;
    EglBool (*destroyContext)(EglDisplay, EglContext) = nullptr;
    void *(*getProcAddress)(const char *) = nullptr;
    EglInt (*getError)(void) = nullptr;
};

// ---------------------------------------------------------------------------
// Host bridge resolved from HHMCL_GLFW_BRIDGE env or dlsym(RTLD_DEFAULT)
// ---------------------------------------------------------------------------
using HostGetNativeWindowFn = void *(*)(void);
using HostGetSurfaceSizeFn = int (*)(uint64_t *, uint64_t *);
using HostPollInputEventFn = int (*)(int32_t *, int32_t *, int32_t *, double *, double *);
using HostSetGrabStateFn = void (*)(int);
using HostIsGrabbingFn = int (*)(void);

struct HostBridge {
    bool initialized = false;
    HostGetNativeWindowFn getNativeWindow = nullptr;
    HostGetSurfaceSizeFn getSurfaceSize = nullptr;
    HostPollInputEventFn pollInputEvent = nullptr;
    HostSetGrabStateFn setGrabState = nullptr;
    HostIsGrabbingFn isGrabbing = nullptr;
};

// ---------------------------------------------------------------------------
// GLFW structures & callback typedefs
// ---------------------------------------------------------------------------
struct GLFWvidmode {
    int width;
    int height;
    int redBits;
    int greenBits;
    int blueBits;
    int refreshRate;
};

struct GLFWgammaramp {
    unsigned short *red;
    unsigned short *green;
    unsigned short *blue;
    unsigned int size;
};

struct GLFWimage {
    int width;
    int height;
    unsigned char *pixels;
};

struct GLFWgamepadstate {
    unsigned char buttons[15];
    float axes[6];
};

struct GLFWmonitor {
    char name[32];
};

struct GLFWcursor {
    int shape;
};

struct GLFWwindow;

using GLFWglproc = void (*)();
using GLFWvkproc = void (*)();
using GLFWerrorfun = void (*)(int, const char *);
using GLFWwindowposfun = void (*)(GLFWwindow *, int, int);
using GLFWwindowsizefun = void (*)(GLFWwindow *, int, int);
using GLFWwindowclosefun = void (*)(GLFWwindow *);
using GLFWwindowrefreshfun = void (*)(GLFWwindow *);
using GLFWwindowfocusfun = void (*)(GLFWwindow *, int);
using GLFWwindowiconifyfun = void (*)(GLFWwindow *, int);
using GLFWwindowmaximizefun = void (*)(GLFWwindow *, int);
using GLFWframebuffersizefun = void (*)(GLFWwindow *, int, int);
using GLFWwindowcontentscalefun = void (*)(GLFWwindow *, float, float);
using GLFWmousebuttonfun = void (*)(GLFWwindow *, int, int, int);
using GLFWcursorposfun = void (*)(GLFWwindow *, double, double);
using GLFWcursorenterfun = void (*)(GLFWwindow *, int);
using GLFWscrollfun = void (*)(GLFWwindow *, double, double);
using GLFWkeyfun = void (*)(GLFWwindow *, int, int, int, int);
using GLFWcharfun = void (*)(GLFWwindow *, unsigned int);
using GLFWcharmodsfun = void (*)(GLFWwindow *, unsigned int, int);
using GLFWdropfun = void (*)(GLFWwindow *, int, const char **);
using GLFWmonitorfun = void (*)(GLFWmonitor *, int);
using GLFWjoystickfun = void (*)(int, int);
using GLFWallocatefun = void *(*)(size_t, void *);
using GLFWreallocatefun = void *(*)(void *, size_t, void *);
using GLFWdeallocatefun = void (*)(void *, void *);

struct GLFWallocator {
    GLFWallocatefun allocate;
    GLFWreallocatefun reallocate;
    GLFWdeallocatefun deallocate;
    void *user;
};

struct WindowHints {
    int clientApi = kGlfwOpenGlApi;
    int contextMajor = 3;
    int contextMinor = 2;
    int openglProfile = 0;
    int forwardCompat = 0;
    int debugContext = 0;
    int contextNoError = 0;
    int visible = kGlfwTrue;
    int resizable = kGlfwTrue;
    int decorated = kGlfwTrue;
    int focused = kGlfwTrue;
    int floating = kGlfwFalse;
    int autoIconify = kGlfwTrue;
    int maximized = kGlfwFalse;
    int centerCursor = kGlfwTrue;
    int transparentFramebuffer = kGlfwFalse;
    int focusOnShow = kGlfwTrue;
    int srgbCapable = kGlfwFalse;
    int redBits = 8;
    int greenBits = 8;
    int blueBits = 8;
    int alphaBits = 8;
    int depthBits = 24;
    int stencilBits = 8;
};

struct GLFWwindow {
    int width = 1280;
    int height = 720;
    int posX = 0;
    int posY = 0;
    std::string title;
    void *userPointer = nullptr;
    int shouldClose = 0;
    int clientApi = kGlfwOpenGlApi;
    int contextMajor = 3;
    int contextMinor = 2;
    int openglProfile = 0;
    int visible = kGlfwTrue;
    int resizable = kGlfwTrue;
    int decorated = kGlfwTrue;
    int focused = kGlfwTrue;
    int floating = kGlfwFalse;
    int maximized = kGlfwFalse;
    int iconified = kGlfwFalse;
    int hovered = kGlfwTrue;
    int cursorMode = kGlfwCursorNormal;
    int stickyKeys = 0;
    int stickyMouseButtons = 0;
    int lockKeyMods = 0;
    int rawMouseMotion = 0;
    int imeEnabled = 0;
    int preeditX = 0;
    int preeditY = 0;
    int preeditW = 0;
    int preeditH = 0;
    double cursorX = 0.0;
    double cursorY = 0.0;
    uint8_t keys[512]{};
    uint8_t mouseButtons[16]{};
    int modifiers = 0;
    bool isPrimaryPresentation = false;
    bool sizeSyncedToCallbacks = false;
    bool focusSyncedToCallback = false;
    bool cursorEnterSyncedToCallback = false;

    EglDisplay eglDisplay = kEglNoDisplay;
    EglConfig eglConfig = nullptr;
    EglSurface eglSurface = kEglNoSurface;
    EglContext eglContext = kEglNoContext;

    GLFWwindowposfun posCb = nullptr;
    GLFWwindowsizefun sizeCb = nullptr;
    GLFWwindowclosefun closeCb = nullptr;
    GLFWwindowrefreshfun refreshCb = nullptr;
    GLFWwindowfocusfun focusCb = nullptr;
    GLFWwindowiconifyfun iconifyCb = nullptr;
    GLFWwindowmaximizefun maximizeCb = nullptr;
    GLFWframebuffersizefun fbSizeCb = nullptr;
    GLFWwindowcontentscalefun contentScaleCb = nullptr;
    GLFWmousebuttonfun mouseBtnCb = nullptr;
    GLFWcursorposfun cursorPosCb = nullptr;
    GLFWcursorenterfun cursorEnterCb = nullptr;
    GLFWscrollfun scrollCb = nullptr;
    GLFWkeyfun keyCb = nullptr;
    GLFWcharfun charCb = nullptr;
    GLFWcharmodsfun charModsCb = nullptr;
    GLFWdropfun dropCb = nullptr;
    void *preeditCb = nullptr;
    void *imeStatusCb = nullptr;
    void *preeditCandidateCb = nullptr;
};

// ---------------------------------------------------------------------------
// Global state
// ---------------------------------------------------------------------------
std::mutex gStateMutex;
bool gInitialized = false;
WindowHints gHints{};
HostBridge gHost{};
EglProcs gEgl{};
EglDisplay gSharedDisplay = kEglNoDisplay;
void *gVkLibHandle = nullptr;
PfnVkGetInstanceProcAddr gVkGetInstanceProcAddr = nullptr;

GLFWmonitor gPrimaryMonitor{"HarmonyOS-Display"};
GLFWvidmode gPrimaryVidMode{1280, 720, 8, 8, 8, 60};
unsigned short gGammaR[256];
unsigned short gGammaG[256];
unsigned short gGammaB[256];
GLFWgammaramp gGammaRamp{gGammaR, gGammaG, gGammaB, 256};

GLFWwindow *gPrimaryWindow = nullptr;
std::vector<GLFWwindow *> gWindows;
thread_local GLFWwindow *tCurrentContextWindow = nullptr;

GLFWerrorfun gErrorCb = nullptr;
GLFWmonitorfun gMonitorCb = nullptr;
GLFWjoystickfun gJoystickCb = nullptr;
std::string gClipboardText;
double gTimeOffset = 0.0;
std::chrono::steady_clock::time_point gStartTime = std::chrono::steady_clock::now();

void EmitGlfwError(int code, const char *message) {
    OH_LOG_WARN(LOG_APP, "[HHMCL/GLFW] error 0x%{public}x: %{public}s", code,
                message != nullptr ? message : "");
    GLFWerrorfun cb = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        cb = gErrorCb;
    }
    if (cb != nullptr) {
        cb(code, message != nullptr ? message : "");
    }
}

void EnsureHostBridgeLocked() {
    if (gHost.initialized) {
        return;
    }
    gHost.initialized = true;
    const char *env = std::getenv("HHMCL_GLFW_BRIDGE");
    if (env != nullptr && std::strncmp(env, "HHMCLGLFW:1:", 12) == 0) {
        unsigned long long ptrs[5]{};
        const int parsed = std::sscanf(
            env + 12, "%llu,%llu,%llu,%llu,%llu",
            &ptrs[0], &ptrs[1], &ptrs[2], &ptrs[3], &ptrs[4]);
        if (parsed == 5) {
            gHost.getNativeWindow = reinterpret_cast<HostGetNativeWindowFn>(static_cast<uintptr_t>(ptrs[0]));
            gHost.getSurfaceSize = reinterpret_cast<HostGetSurfaceSizeFn>(static_cast<uintptr_t>(ptrs[1]));
            gHost.pollInputEvent = reinterpret_cast<HostPollInputEventFn>(static_cast<uintptr_t>(ptrs[2]));
            gHost.setGrabState = reinterpret_cast<HostSetGrabStateFn>(static_cast<uintptr_t>(ptrs[3]));
            gHost.isGrabbing = reinterpret_cast<HostIsGrabbingFn>(static_cast<uintptr_t>(ptrs[4]));
            OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Bound host bridge via HHMCL_GLFW_BRIDGE");
            return;
        }
    }
    gHost.getNativeWindow = reinterpret_cast<HostGetNativeWindowFn>(
        dlsym(RTLD_DEFAULT, "hhmcl_get_native_window"));
    gHost.getSurfaceSize = reinterpret_cast<HostGetSurfaceSizeFn>(
        dlsym(RTLD_DEFAULT, "hhmcl_get_surface_size"));
    gHost.pollInputEvent = reinterpret_cast<HostPollInputEventFn>(
        dlsym(RTLD_DEFAULT, "hhmcl_poll_input_event"));
    gHost.setGrabState = reinterpret_cast<HostSetGrabStateFn>(
        dlsym(RTLD_DEFAULT, "inputBridge_setGrabState"));
    gHost.isGrabbing = reinterpret_cast<HostIsGrabbingFn>(
        dlsym(RTLD_DEFAULT, "inputBridge_isGrabbing"));
    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Bound host bridge via dlsym fallback (win=%{public}d size=%{public}d poll=%{public}d)",
                gHost.getNativeWindow != nullptr ? 1 : 0,
                gHost.getSurfaceSize != nullptr ? 1 : 0,
                gHost.pollInputEvent != nullptr ? 1 : 0);
}

void QueryLiveSurfaceSize(int &wOut, int &hOut) {
    HostGetSurfaceSizeFn fn = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        EnsureHostBridgeLocked();
        fn = gHost.getSurfaceSize;
    }
    if (fn != nullptr) {
        uint64_t w = 0;
        uint64_t h = 0;
        if (fn(&w, &h) != 0 && w > 0 && h > 0) {
            wOut = static_cast<int>(w);
            hOut = static_cast<int>(h);
            return;
        }
    }
    const char *envW = std::getenv("AMCL_WINDOW_WIDTH");
    const char *envH = std::getenv("AMCL_WINDOW_HEIGHT");
    const int ew = envW != nullptr ? std::atoi(envW) : 0;
    const int eh = envH != nullptr ? std::atoi(envH) : 0;
    if (ew > 0 && eh > 0) {
        wOut = ew;
        hOut = eh;
        return;
    }
    wOut = 1280;
    hOut = 720;
}

void *WaitAndGetNativeWindow(int maxWaitMs = 1500) {
    HostGetNativeWindowFn fn = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        EnsureHostBridgeLocked();
        fn = gHost.getNativeWindow;
    }
    if (fn == nullptr) {
        return nullptr;
    }
    const int stepMs = 20;
    int waited = 0;
    while (waited <= maxWaitMs) {
        void *win = fn();
        if (win != nullptr) {
            return win;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(stepMs));
        waited += stepMs;
    }
    return nullptr;
}

bool EnsureVulkanLoadedLocked() {
    if (gVkGetInstanceProcAddr != nullptr) {
        return true;
    }
    std::vector<const char *> candidates;
    const char *envVk = std::getenv("HHMCL_GLFW_VK_LIB");
    if (envVk != nullptr && envVk[0] != '\0') {
        candidates.push_back(envVk);
    }
    candidates.push_back("/system/lib64/libvulkan.so");
    candidates.push_back("libvulkan.so");
    for (const char *path : candidates) {
        void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (h != nullptr) {
            auto fn = reinterpret_cast<PfnVkGetInstanceProcAddr>(
                dlsym(h, "vkGetInstanceProcAddr"));
            if (fn != nullptr) {
                gVkLibHandle = h;
                gVkGetInstanceProcAddr = fn;
                OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Loaded Vulkan loader: %{public}s", path);
                return true;
            }
            dlclose(h);
        }
    }
    OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] Failed to load Vulkan loader");
    return false;
}

template <typename Fn>
Fn ResolveEglSym(void *handle, const char *name) {
    return reinterpret_cast<Fn>(dlsym(handle, name));
}

bool EnsureEglLoadedLocked() {
    if (gEgl.loaded) {
        return gEgl.eglHandle != nullptr && gEgl.getDisplay != nullptr &&
               gEgl.initialize != nullptr && gEgl.chooseConfig != nullptr &&
               gEgl.createContext != nullptr && gEgl.makeCurrent != nullptr;
    }
    gEgl.loaded = true;

    std::vector<const char *> eglCandidates;
    const char *envEgl = std::getenv("HHMCL_GLFW_EGL_LIB");
    if (envEgl != nullptr && envEgl[0] != '\0') {
        eglCandidates.push_back(envEgl);
    }
    eglCandidates.push_back("libEGL.so");
    eglCandidates.push_back("/system/lib64/libEGL.so");

    for (const char *path : eglCandidates) {
        void *h = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
        if (h == nullptr) {
            h = dlopen(path, RTLD_LAZY | RTLD_LOCAL);
        }
        if (h != nullptr) {
            auto getDisplay = ResolveEglSym<EglDisplay (*)(EglNativeDisplayType)>(h, "eglGetDisplay");
            auto initialize = ResolveEglSym<EglBool (*)(EglDisplay, EglInt *, EglInt *)>(h, "eglInitialize");
            if (getDisplay != nullptr && initialize != nullptr) {
                gEgl.eglHandle = h;
                gEgl.getDisplay = getDisplay;
                gEgl.initialize = initialize;
                gEgl.bindApi = ResolveEglSym<EglBool (*)(EglEnum)>(h, "eglBindAPI");
                gEgl.chooseConfig = ResolveEglSym<EglBool (*)(EglDisplay, const EglInt *, EglConfig *, EglInt, EglInt *)>(h, "eglChooseConfig");
                gEgl.createWindowSurface = ResolveEglSym<EglSurface (*)(EglDisplay, EglConfig, EglNativeWindowType, const EglInt *)>(h, "eglCreateWindowSurface");
                gEgl.createPbufferSurface = ResolveEglSym<EglSurface (*)(EglDisplay, EglConfig, const EglInt *)>(h, "eglCreatePbufferSurface");
                gEgl.createContext = ResolveEglSym<EglContext (*)(EglDisplay, EglConfig, EglContext, const EglInt *)>(h, "eglCreateContext");
                gEgl.makeCurrent = ResolveEglSym<EglBool (*)(EglDisplay, EglSurface, EglSurface, EglContext)>(h, "eglMakeCurrent");
                gEgl.swapBuffers = ResolveEglSym<EglBool (*)(EglDisplay, EglSurface)>(h, "eglSwapBuffers");
                gEgl.swapInterval = ResolveEglSym<EglBool (*)(EglDisplay, EglInt)>(h, "eglSwapInterval");
                gEgl.destroySurface = ResolveEglSym<EglBool (*)(EglDisplay, EglSurface)>(h, "eglDestroySurface");
                gEgl.destroyContext = ResolveEglSym<EglBool (*)(EglDisplay, EglContext)>(h, "eglDestroyContext");
                gEgl.getProcAddress = ResolveEglSym<void *(*)(const char *)>(h, "eglGetProcAddress");
                gEgl.getError = ResolveEglSym<EglInt (*)(void)>(h, "eglGetError");
                OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Loaded EGL library: %{public}s", path);
                break;
            }
            dlclose(h);
        }
    }

    const char *envGl = std::getenv("HHMCL_GLFW_GL_LIB");
    if (envGl != nullptr && envGl[0] != '\0') {
        if (envEgl != nullptr && std::strcmp(envGl, envEgl) == 0 && gEgl.eglHandle != nullptr) {
            gEgl.glHandle = gEgl.eglHandle;
        } else {
            gEgl.glHandle = dlopen(envGl, RTLD_NOW | RTLD_GLOBAL);
            if (gEgl.glHandle == nullptr) {
                gEgl.glHandle = dlopen(envGl, RTLD_LAZY | RTLD_LOCAL);
            }
            if (gEgl.glHandle != nullptr) {
                OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Loaded GL library: %{public}s", envGl);
            }
        }
    } else {
        gEgl.glHandle = gEgl.eglHandle;
    }

    if (gEgl.eglHandle != nullptr && gSharedDisplay == kEglNoDisplay) {
        gSharedDisplay = gEgl.getDisplay(nullptr);
        EglInt major = 0;
        EglInt minor = 0;
        if (gSharedDisplay == kEglNoDisplay || gEgl.initialize(gSharedDisplay, &major, &minor) != kEglTrue) {
            OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] eglInitialize failed");
            gSharedDisplay = kEglNoDisplay;
        } else {
            OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] EGL initialized v%{public}d.%{public}d", major, minor);
        }
    }

    return gSharedDisplay != kEglNoDisplay && gEgl.chooseConfig != nullptr &&
           gEgl.createContext != nullptr && gEgl.makeCurrent != nullptr;
}

bool CreateEglWindowContext(GLFWwindow *win, GLFWwindow *share, const WindowHints &hints, bool usePbuffer) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    if (!EnsureEglLoadedLocked()) {
        return false;
    }
    const bool wantEs = (hints.clientApi == kGlfwOpenGlEsApi);
    if (gEgl.bindApi != nullptr) {
        if (wantEs) {
            gEgl.bindApi(kEglOpenGlEsApi);
        } else {
            if (gEgl.bindApi(kEglOpenGlApi) != kEglTrue) {
                gEgl.bindApi(kEglOpenGlEsApi);
            }
        }
    }

    const EglInt surfaceBit = usePbuffer ? kEglPbufferBit : kEglWindowBit;
    EglConfig config = nullptr;
    EglInt numConfigs = 0;
    const EglInt cfgAttribsDesktop[] = {
        kEglSurfaceType, surfaceBit,
        kEglRenderableType, wantEs ? kEglOpenglEs3Bit : kEglOpenglBit,
        kEglRedSize, hints.redBits > 0 ? hints.redBits : 8,
        kEglGreenSize, hints.greenBits > 0 ? hints.greenBits : 8,
        kEglBlueSize, hints.blueBits > 0 ? hints.blueBits : 8,
        kEglAlphaSize, hints.alphaBits >= 0 ? hints.alphaBits : 8,
        kEglDepthSize, hints.depthBits >= 0 ? hints.depthBits : 24,
        kEglStencilSize, hints.stencilBits >= 0 ? hints.stencilBits : 8,
        kEglNone
    };
    gEgl.chooseConfig(gSharedDisplay, cfgAttribsDesktop, &config, 1, &numConfigs);
    if (numConfigs == 0 || config == nullptr) {
        const EglInt cfgAttribsEs3[] = {
            kEglSurfaceType, surfaceBit,
            kEglRenderableType, kEglOpenglEs3Bit,
            kEglRedSize, 8,
            kEglGreenSize, 8,
            kEglBlueSize, 8,
            kEglAlphaSize, 8,
            kEglDepthSize, 24,
            kEglNone
        };
        gEgl.chooseConfig(gSharedDisplay, cfgAttribsEs3, &config, 1, &numConfigs);
    }
    if (numConfigs == 0 || config == nullptr) {
        const EglInt cfgAttribsEs2[] = {
            kEglSurfaceType, surfaceBit,
            kEglRenderableType, kEglOpenglEs2Bit,
            kEglRedSize, 8,
            kEglGreenSize, 8,
            kEglBlueSize, 8,
            kEglNone
        };
        gEgl.chooseConfig(gSharedDisplay, cfgAttribsEs2, &config, 1, &numConfigs);
    }
    if (numConfigs == 0 || config == nullptr) {
        const EglInt cfgFallback[] = { kEglSurfaceType, surfaceBit, kEglNone };
        gEgl.chooseConfig(gSharedDisplay, cfgFallback, &config, 1, &numConfigs);
    }
    if (numConfigs == 0 || config == nullptr) {
        OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] eglChooseConfig returned 0 configs (pbuffer=%{public}d)",
                     usePbuffer ? 1 : 0);
        return false;
    }

    EglSurface surface = kEglNoSurface;
    if (usePbuffer) {
        const EglInt pbAttribs[] = { kEglWidth, 1, kEglHeight, 1, kEglNone };
        if (gEgl.createPbufferSurface != nullptr) {
            surface = gEgl.createPbufferSurface(gSharedDisplay, config, pbAttribs);
        }
    } else {
        EnsureHostBridgeLocked();
        void *nativeWin = gHost.getNativeWindow != nullptr ? gHost.getNativeWindow() : nullptr;
        if (nativeWin == nullptr) {
            gStateMutex.unlock();
            nativeWin = WaitAndGetNativeWindow(1500);
            gStateMutex.lock();
        }
        if (nativeWin != nullptr && gEgl.createWindowSurface != nullptr) {
            const EglInt linearAttribs[] = { kEglGlColorspace, kEglGlColorspaceLinear, kEglNone };
            surface = gEgl.createWindowSurface(gSharedDisplay, config, nativeWin, linearAttribs);
            if (surface == kEglNoSurface) {
                surface = gEgl.createWindowSurface(gSharedDisplay, config, nativeWin, nullptr);
            }
        }
        if (surface == kEglNoSurface && gEgl.createPbufferSurface != nullptr) {
            const EglInt pbAttribs[] = { kEglWidth, 1, kEglHeight, 1, kEglNone };
            surface = gEgl.createPbufferSurface(gSharedDisplay, config, pbAttribs);
            OH_LOG_WARN(LOG_APP, "[HHMCL/GLFW] Fallback to 1x1 pbuffer surface for window");
            std::fprintf(stderr, "[HHMCL/GLFW] WARN: fallback to 1x1 pbuffer (nativeWin=%p eglErr=0x%x)\n",
                         nativeWin, gEgl.getError != nullptr ? gEgl.getError() : 0);
            std::fflush(stderr);
        }
    }
    if (surface == kEglNoSurface) {
        const EglInt err = gEgl.getError != nullptr ? gEgl.getError() : 0;
        OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] Failed to create EGL surface (err=0x%{public}x)", err);
        std::fprintf(stderr, "[HHMCL/GLFW] ERROR: Failed to create EGL surface (pbuffer=%d err=0x%x)\n",
                     usePbuffer ? 1 : 0, err);
        std::fflush(stderr);
        return false;
    }

    EglContext shareCtx = share != nullptr ? share->eglContext : kEglNoContext;
    EglContext ctx = kEglNoContext;
    if (!wantEs) {
        const EglInt profileMask = hints.openglProfile == kGlfwOpenGlCompatProfile
            ? kEglContextOpenGlCompatProfileBit
            : kEglContextOpenGlCoreProfileBit;
        const EglInt ctxDesktop[] = {
            kEglContextMajorVersion, hints.contextMajor > 0 ? hints.contextMajor : 3,
            kEglContextMinorVersion, hints.contextMinor >= 0 ? hints.contextMinor : 2,
            kEglContextOpenGlProfileMask, profileMask,
            kEglNone
        };
        ctx = gEgl.createContext(gSharedDisplay, config, shareCtx, ctxDesktop);
    }
    if (ctx == kEglNoContext) {
        const EglInt ctxEs3[] = { kEglContextClientVersion, 3, kEglNone };
        ctx = gEgl.createContext(gSharedDisplay, config, shareCtx, ctxEs3);
    }
    if (ctx == kEglNoContext) {
        const EglInt ctxEs2[] = { kEglContextClientVersion, 2, kEglNone };
        ctx = gEgl.createContext(gSharedDisplay, config, shareCtx, ctxEs2);
    }
    if (ctx == kEglNoContext) {
        OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] eglCreateContext failed");
        if (gEgl.destroySurface != nullptr) {
            gEgl.destroySurface(gSharedDisplay, surface);
        }
        return false;
    }

    win->eglDisplay = gSharedDisplay;
    win->eglConfig = config;
    win->eglSurface = surface;
    win->eglContext = ctx;
    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] Created EGL context (pbuffer=%{public}d, GL %{public}d.%{public}d)",
                usePbuffer ? 1 : 0, hints.contextMajor, hints.contextMinor);
    std::fprintf(stderr, "[HHMCL/GLFW] Created EGL context pbuffer=%d surface=%p ctx=%p GL=%d.%d\n",
                 usePbuffer ? 1 : 0, surface, ctx, hints.contextMajor, hints.contextMinor);
    std::fflush(stderr);
    return true;
}

void UpdateModifierForKey(GLFWwindow *win, int key, bool pressed) {
    int bit = 0;
    if (key == kGlfwKeyLeftShift || key == kGlfwKeyRightShift) {
        bit = kGlfwModShift;
    } else if (key == kGlfwKeyLeftControl || key == kGlfwKeyRightControl) {
        bit = kGlfwModControl;
    } else if (key == kGlfwKeyLeftAlt || key == kGlfwKeyRightAlt) {
        bit = kGlfwModAlt;
    } else if (key == kGlfwKeyLeftSuper || key == kGlfwKeyRightSuper) {
        bit = kGlfwModSuper;
    }
    if (bit != 0) {
        if (pressed) {
            win->modifiers |= bit;
        } else {
            win->modifiers &= ~bit;
        }
    }
}

void DrainEventsInternal() {
    GLFWwindow *win = nullptr;
    HostPollInputEventFn pollFn = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        EnsureHostBridgeLocked();
        win = gPrimaryWindow;
        pollFn = gHost.pollInputEvent;
    }
    if (win == nullptr) {
        return;
    }

    // Check for live surface size changes or initial callback registration.
    int liveW = 0;
    int liveH = 0;
    QueryLiveSurfaceSize(liveW, liveH);
    if (liveW > 0 && liveH > 0 &&
        (!win->sizeSyncedToCallbacks || liveW != win->width || liveH != win->height) &&
        (win->sizeCb != nullptr || win->fbSizeCb != nullptr)) {
        win->width = liveW;
        win->height = liveH;
        win->sizeSyncedToCallbacks = true;
        {
            std::lock_guard<std::mutex> lock(gStateMutex);
            gPrimaryVidMode.width = liveW;
            gPrimaryVidMode.height = liveH;
        }
        std::fprintf(stderr, "[HHMCL/GLFW] synced sizeCb/fbSizeCb -> %dx%d\n", liveW, liveH);
        std::fflush(stderr);
        if (win->sizeCb != nullptr) {
            win->sizeCb(win, liveW, liveH);
        }
        if (win->fbSizeCb != nullptr) {
            win->fbSizeCb(win, liveW, liveH);
        }
    }
    if (!win->focusSyncedToCallback && win->focusCb != nullptr) {
        win->focusSyncedToCallback = true;
        win->focused = kGlfwTrue;
        win->focusCb(win, kGlfwTrue);
    }
    if (!win->cursorEnterSyncedToCallback && win->cursorEnterCb != nullptr) {
        win->cursorEnterSyncedToCallback = true;
        win->hovered = kGlfwTrue;
        win->cursorEnterCb(win, kGlfwTrue);
    }

    if (pollFn == nullptr) {
        return;
    }

    int32_t kind = 0;
    int32_t code = 0;
    int32_t pressed = 0;
    double dx = 0.0;
    double dy = 0.0;
    int guard = 0;
    while (guard < 256 && pollFn(&kind, &code, &pressed, &dx, &dy) != 0) {
        ++guard;
        if (kind == kEvtKey) {
            const bool isDown = pressed != 0;
            if (code >= 0 && code < 512) {
                if (!isDown && win->keys[code] == 0) {
                    continue;
                }
                win->keys[code] = isDown ? 1u : 0u;
            }
            UpdateModifierForKey(win, code, isDown);
            if (win->keyCb != nullptr) {
                win->keyCb(win, code, 0, isDown ? kGlfwPress : kGlfwRelease, win->modifiers);
            }
        } else if (kind == kEvtMouseButton) {
            const bool isDown = pressed != 0;
            if (code >= 0 && code < 16) {
                win->mouseButtons[code] = isDown ? 1u : 0u;
            }
            static std::atomic<int> sBtnLogs{0};
            const int bIdx = sBtnLogs.fetch_add(1, std::memory_order_relaxed);
            if (bIdx < 5) {
                std::fprintf(stderr, "[HHMCL/GLFW] mouseBtn #%d btn=%d down=%d pos=(%.1f,%.1f) cb=%d\n",
                             bIdx + 1, code, isDown ? 1 : 0, win->cursorX, win->cursorY,
                             win->mouseBtnCb != nullptr ? 1 : 0);
                std::fflush(stderr);
            }
            if (win->mouseBtnCb != nullptr) {
                win->mouseBtnCb(win, code, isDown ? kGlfwPress : kGlfwRelease, win->modifiers);
            }
        } else if (kind == kEvtMouseMotion) {
            win->cursorX += dx;
            win->cursorY += dy;
            if (win->cursorPosCb != nullptr) {
                win->cursorPosCb(win, win->cursorX, win->cursorY);
            }
        } else if (kind == kEvtPointerAbs) {
            const double clampedX = std::max(0.0, std::min(1.0, dx));
            const double clampedY = std::max(0.0, std::min(1.0, dy));
            win->cursorX = clampedX * static_cast<double>(std::max(1, win->width - 1));
            win->cursorY = clampedY * static_cast<double>(std::max(1, win->height - 1));
            static std::atomic<int> sPtrLogs{0};
            const int pIdx = sPtrLogs.fetch_add(1, std::memory_order_relaxed);
            if (pIdx < 5) {
                std::fprintf(stderr, "[HHMCL/GLFW] pointerAbs #%d norm=(%.3f,%.3f) pos=(%.1f,%.1f) win=%dx%d cb=%d\n",
                             pIdx + 1, clampedX, clampedY, win->cursorX, win->cursorY,
                             win->width, win->height, win->cursorPosCb != nullptr ? 1 : 0);
                std::fflush(stderr);
            }
            if (win->cursorPosCb != nullptr) {
                win->cursorPosCb(win, win->cursorX, win->cursorY);
            }
        } else if (kind == kEvtMouseWheel) {
            if (win->scrollCb != nullptr) {
                win->scrollCb(win, 0.0, dy);
            }
        } else if (kind == kEvtTextChar) {
            if (win->charCb != nullptr && code > 0) {
                win->charCb(win, static_cast<unsigned int>(code));
            }
        } else if (kind == kEvtQuit) {
            win->shouldClose = kGlfwTrue;
            if (win->closeCb != nullptr) {
                win->closeCb(win);
            }
        }
    }
}

void ResetHintsLocked() {
    gHints = WindowHints{};
}

} // namespace

// ---------------------------------------------------------------------------
// Exported GLFW 3.4 C ABI
// ---------------------------------------------------------------------------
extern "C" {

#define GLFW_API __attribute__((visibility("default")))

GLFW_API int glfwInit(void) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    gInitialized = true;
    ResetHintsLocked();
    EnsureHostBridgeLocked();
    for (int i = 0; i < 256; ++i) {
        const unsigned short v = static_cast<unsigned short>((i * 65535) / 255);
        gGammaR[i] = v;
        gGammaG[i] = v;
        gGammaB[i] = v;
    }
    gStartTime = std::chrono::steady_clock::now();
    gTimeOffset = 0.0;
    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] glfwInit() OK");
    return kGlfwTrue;
}

GLFW_API void glfwTerminate(void) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    for (GLFWwindow *w : gWindows) {
        if (w->eglDisplay != kEglNoDisplay) {
            if (w->eglContext != kEglNoContext && gEgl.destroyContext != nullptr) {
                gEgl.destroyContext(w->eglDisplay, w->eglContext);
            }
            if (w->eglSurface != kEglNoSurface && gEgl.destroySurface != nullptr) {
                gEgl.destroySurface(w->eglDisplay, w->eglSurface);
            }
        }
        delete w;
    }
    gWindows.clear();
    gPrimaryWindow = nullptr;
    tCurrentContextWindow = nullptr;
    gInitialized = false;
    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] glfwTerminate()");
}

GLFW_API void glfwInitHint(int /*hint*/, int /*value*/) {}
GLFW_API void glfwInitAllocator(const GLFWallocator * /*allocator*/) {}
GLFW_API void glfwInitVulkanLoader(PfnVkGetInstanceProcAddr loader) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    if (loader != nullptr) {
        gVkGetInstanceProcAddr = loader;
    }
}

GLFW_API void glfwGetVersion(int *major, int *minor, int *rev) {
    if (major != nullptr) *major = 3;
    if (minor != nullptr) *minor = 4;
    if (rev != nullptr) *rev = 0;
}

GLFW_API const char *glfwGetVersionString(void) {
    return "3.4.0 HarmonyOS HHMCL-GLFW-Shim";
}

GLFW_API int glfwGetError(const char **description) {
    if (description != nullptr) *description = nullptr;
    return 0;
}

GLFW_API GLFWerrorfun glfwSetErrorCallback(GLFWerrorfun callback) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    GLFWerrorfun prev = gErrorCb;
    gErrorCb = callback;
    return prev;
}

GLFW_API int glfwGetPlatform(void) {
    return kGlfwPlatformWayland;
}

GLFW_API int glfwPlatformSupported(int /*platform*/) {
    return kGlfwTrue;
}

GLFW_API GLFWmonitor **glfwGetMonitors(int *count) {
    static GLFWmonitor *monitors[1] = {&gPrimaryMonitor};
    if (count != nullptr) *count = 1;
    return monitors;
}

GLFW_API GLFWmonitor *glfwGetPrimaryMonitor(void) {
    return &gPrimaryMonitor;
}

GLFW_API void glfwGetMonitorPos(GLFWmonitor * /*monitor*/, int *xpos, int *ypos) {
    if (xpos != nullptr) *xpos = 0;
    if (ypos != nullptr) *ypos = 0;
}

GLFW_API void glfwGetMonitorWorkarea(GLFWmonitor * /*monitor*/, int *xpos, int *ypos,
                                     int *width, int *height) {
    int w = 0;
    int h = 0;
    QueryLiveSurfaceSize(w, h);
    if (xpos != nullptr) *xpos = 0;
    if (ypos != nullptr) *ypos = 0;
    if (width != nullptr) *width = w;
    if (height != nullptr) *height = h;
}

GLFW_API void glfwGetMonitorPhysicalSize(GLFWmonitor * /*monitor*/, int *widthMM, int *heightMM) {
    if (widthMM != nullptr) *widthMM = 150;
    if (heightMM != nullptr) *heightMM = 70;
}

GLFW_API void glfwGetMonitorContentScale(GLFWmonitor * /*monitor*/, float *xscale, float *yscale) {
    if (xscale != nullptr) *xscale = 1.0f;
    if (yscale != nullptr) *yscale = 1.0f;
}

GLFW_API const char *glfwGetMonitorName(GLFWmonitor * /*monitor*/) {
    return gPrimaryMonitor.name;
}

GLFW_API void glfwSetMonitorUserPointer(GLFWmonitor * /*monitor*/, void * /*pointer*/) {}
GLFW_API void *glfwGetMonitorUserPointer(GLFWmonitor * /*monitor*/) { return nullptr; }

GLFW_API GLFWmonitorfun glfwSetMonitorCallback(GLFWmonitorfun callback) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    GLFWmonitorfun prev = gMonitorCb;
    gMonitorCb = callback;
    return prev;
}

GLFW_API const GLFWvidmode *glfwGetVideoModes(GLFWmonitor * /*monitor*/, int *count) {
    int w = 0;
    int h = 0;
    QueryLiveSurfaceSize(w, h);
    std::lock_guard<std::mutex> lock(gStateMutex);
    gPrimaryVidMode.width = w;
    gPrimaryVidMode.height = h;
    if (count != nullptr) *count = 1;
    return &gPrimaryVidMode;
}

GLFW_API const GLFWvidmode *glfwGetVideoMode(GLFWmonitor * /*monitor*/) {
    int w = 0;
    int h = 0;
    QueryLiveSurfaceSize(w, h);
    std::lock_guard<std::mutex> lock(gStateMutex);
    gPrimaryVidMode.width = w;
    gPrimaryVidMode.height = h;
    return &gPrimaryVidMode;
}

GLFW_API void glfwSetGamma(GLFWmonitor * /*monitor*/, float /*gamma*/) {}
GLFW_API const GLFWgammaramp *glfwGetGammaRamp(GLFWmonitor * /*monitor*/) { return &gGammaRamp; }
GLFW_API void glfwSetGammaRamp(GLFWmonitor * /*monitor*/, const GLFWgammaramp * /*ramp*/) {}

GLFW_API void glfwDefaultWindowHints(void) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    ResetHintsLocked();
}

GLFW_API void glfwWindowHint(int hint, int value) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    switch (hint) {
        case kGlfwClientApi: gHints.clientApi = value; break;
        case kGlfwContextVersionMajor: gHints.contextMajor = value; break;
        case kGlfwContextVersionMinor: gHints.contextMinor = value; break;
        case kGlfwOpenglProfile: gHints.openglProfile = value; break;
        case kGlfwOpenglForwardCompat: gHints.forwardCompat = value; break;
        case kGlfwOpenglDebugContext: gHints.debugContext = value; break;
        case kGlfwContextNoError: gHints.contextNoError = value; break;
        case kGlfwVisible: gHints.visible = value; break;
        case kGlfwResizable: gHints.resizable = value; break;
        case kGlfwDecorated: gHints.decorated = value; break;
        case kGlfwFocused: gHints.focused = value; break;
        case kGlfwFloating: gHints.floating = value; break;
        case kGlfwAutoIconify: gHints.autoIconify = value; break;
        case kGlfwMaximized: gHints.maximized = value; break;
        case kGlfwCenterCursor: gHints.centerCursor = value; break;
        case kGlfwTransparentFramebuffer: gHints.transparentFramebuffer = value; break;
        case kGlfwFocusOnShow: gHints.focusOnShow = value; break;
        case kGlfwSrgbCapable: gHints.srgbCapable = value; break;
        case kGlfwRedBits: gHints.redBits = value; break;
        case kGlfwGreenBits: gHints.greenBits = value; break;
        case kGlfwBlueBits: gHints.blueBits = value; break;
        case kGlfwAlphaBits: gHints.alphaBits = value; break;
        case kGlfwDepthBits: gHints.depthBits = value; break;
        case kGlfwStencilBits: gHints.stencilBits = value; break;
        default: break;
    }
}

GLFW_API void glfwWindowHintString(int /*hint*/, const char * /*value*/) {}

GLFW_API GLFWwindow *glfwCreateWindow(int width, int height, const char *title,
                                      GLFWmonitor * /*monitor*/, GLFWwindow *share) {
    WindowHints hintsCopy{};
    bool claimPrimary = false;
    const bool isTinyProbe = (width <= 16 && height <= 16);
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (!gInitialized) {
            EmitGlfwError(kGlfwErrorNotInitialized, "GLFW is not initialized");
            return nullptr;
        }
        hintsCopy = gHints;
        // Minecraft often creates its main window with GLFW_VISIBLE=0 and calls
        // glfwShowWindow() later; only tiny (<=16x16) windows are offscreen probes.
        if (!isTinyProbe && gPrimaryWindow == nullptr) {
            claimPrimary = true;
        }
    }

    int liveW = width > 0 ? width : 1280;
    int liveH = height > 0 ? height : 720;
    if (claimPrimary) {
        QueryLiveSurfaceSize(liveW, liveH);
    }

    auto *win = new GLFWwindow();
    win->width = liveW;
    win->height = liveH;
    win->title = title != nullptr ? title : "";
    win->clientApi = hintsCopy.clientApi;
    win->contextMajor = hintsCopy.contextMajor;
    win->contextMinor = hintsCopy.contextMinor;
    win->openglProfile = hintsCopy.openglProfile;
    win->visible = hintsCopy.visible;
    win->resizable = hintsCopy.resizable;
    win->decorated = hintsCopy.decorated;
    win->focused = hintsCopy.focused;
    win->floating = hintsCopy.floating;
    win->maximized = hintsCopy.maximized;
    win->isPrimaryPresentation = claimPrimary;

    if (hintsCopy.clientApi != kGlfwNoApi) {
        const bool usePbuffer = !claimPrimary;
        if (!CreateEglWindowContext(win, share, hintsCopy, usePbuffer)) {
            delete win;
            EmitGlfwError(kGlfwErrorApiUnavailable, "Failed to create EGL context for GLFW window");
            return nullptr;
        }
    }

    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        gWindows.push_back(win);
        if (claimPrimary) {
            gPrimaryWindow = win;
        } else if (gPrimaryWindow == nullptr && hintsCopy.clientApi == kGlfwNoApi) {
            gPrimaryWindow = win;
            win->isPrimaryPresentation = true;
        }
    }

    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] glfwCreateWindow %{public}dx%{public}d api=%{public}d visible=%{public}d primary=%{public}d",
                win->width, win->height, win->clientApi, win->visible,
                win->isPrimaryPresentation ? 1 : 0);
    std::fprintf(stderr, "[HHMCL/GLFW] glfwCreateWindow req=%dx%d live=%dx%d api=%d visible=%d primary=%d probe=%d\n",
                 width, height, win->width, win->height, win->clientApi, win->visible,
                 win->isPrimaryPresentation ? 1 : 0, isTinyProbe ? 1 : 0);
    std::fflush(stderr);
    return win;
}

GLFW_API void glfwDestroyWindow(GLFWwindow *window) {
    if (window == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(gStateMutex);
    if (window->eglDisplay != kEglNoDisplay) {
        if (tCurrentContextWindow == window && gEgl.makeCurrent != nullptr) {
            gEgl.makeCurrent(window->eglDisplay, kEglNoSurface, kEglNoSurface, kEglNoContext);
            tCurrentContextWindow = nullptr;
        }
        if (window->eglContext != kEglNoContext && gEgl.destroyContext != nullptr) {
            gEgl.destroyContext(window->eglDisplay, window->eglContext);
        }
        if (window->eglSurface != kEglNoSurface && gEgl.destroySurface != nullptr) {
            gEgl.destroySurface(window->eglDisplay, window->eglSurface);
        }
    }
    auto it = std::find(gWindows.begin(), gWindows.end(), window);
    if (it != gWindows.end()) {
        gWindows.erase(it);
    }
    if (gPrimaryWindow == window) {
        gPrimaryWindow = nullptr;
    }
    delete window;
}

GLFW_API int glfwWindowShouldClose(GLFWwindow *window) {
    return window != nullptr ? window->shouldClose : kGlfwTrue;
}

GLFW_API void glfwSetWindowShouldClose(GLFWwindow *window, int value) {
    if (window != nullptr) {
        window->shouldClose = value;
    }
}

GLFW_API const char *glfwGetWindowTitle(GLFWwindow *window) {
    return window != nullptr ? window->title.c_str() : "";
}

GLFW_API void glfwSetWindowTitle(GLFWwindow *window, const char *title) {
    if (window != nullptr && title != nullptr) {
        window->title = title;
    }
}

GLFW_API void glfwSetWindowIcon(GLFWwindow * /*window*/, int /*count*/, const GLFWimage * /*images*/) {}

GLFW_API void glfwGetWindowPos(GLFWwindow *window, int *xpos, int *ypos) {
    if (xpos != nullptr) *xpos = window != nullptr ? window->posX : 0;
    if (ypos != nullptr) *ypos = window != nullptr ? window->posY : 0;
}

GLFW_API void glfwSetWindowPos(GLFWwindow *window, int xpos, int ypos) {
    if (window != nullptr) {
        window->posX = xpos;
        window->posY = ypos;
    }
}

GLFW_API void glfwGetWindowSize(GLFWwindow *window, int *width, int *height) {
    if (window != nullptr && window->isPrimaryPresentation) {
        int liveW = 0;
        int liveH = 0;
        QueryLiveSurfaceSize(liveW, liveH);
        if (liveW > 0 && liveH > 0) {
            window->width = liveW;
            window->height = liveH;
        }
    }
    if (width != nullptr) *width = window != nullptr ? window->width : 0;
    if (height != nullptr) *height = window != nullptr ? window->height : 0;
}

GLFW_API void glfwSetWindowSizeLimits(GLFWwindow * /*window*/, int /*minw*/, int /*minh*/,
                                      int /*maxw*/, int /*maxh*/) {}
GLFW_API void glfwSetWindowAspectRatio(GLFWwindow * /*window*/, int /*numer*/, int /*denom*/) {}
GLFW_API void glfwSetWindowSize(GLFWwindow *window, int width, int height) {
    if (window != nullptr && !window->isPrimaryPresentation && width > 0 && height > 0) {
        window->width = width;
        window->height = height;
    }
}

GLFW_API void glfwGetFramebufferSize(GLFWwindow *window, int *width, int *height) {
    glfwGetWindowSize(window, width, height);
}

GLFW_API void glfwGetWindowFrameSize(GLFWwindow * /*window*/, int *left, int *top,
                                     int *right, int *bottom) {
    if (left != nullptr) *left = 0;
    if (top != nullptr) *top = 0;
    if (right != nullptr) *right = 0;
    if (bottom != nullptr) *bottom = 0;
}

GLFW_API void glfwGetWindowContentScale(GLFWwindow * /*window*/, float *xscale, float *yscale) {
    if (xscale != nullptr) *xscale = 1.0f;
    if (yscale != nullptr) *yscale = 1.0f;
}

GLFW_API float glfwGetWindowOpacity(GLFWwindow * /*window*/) { return 1.0f; }
GLFW_API void glfwSetWindowOpacity(GLFWwindow * /*window*/, float /*opacity*/) {}
GLFW_API void glfwIconifyWindow(GLFWwindow * /*window*/) {}
GLFW_API void glfwRestoreWindow(GLFWwindow * /*window*/) {}
GLFW_API void glfwMaximizeWindow(GLFWwindow * /*window*/) {}
GLFW_API void glfwShowWindow(GLFWwindow *window) {
    if (window == nullptr) {
        return;
    }
    window->visible = kGlfwTrue;
    bool needUpgrade = false;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (!window->isPrimaryPresentation && gPrimaryWindow == nullptr &&
            window->eglDisplay != kEglNoDisplay && window->eglConfig != nullptr &&
            gEgl.createWindowSurface != nullptr) {
            needUpgrade = true;
        }
    }
    if (needUpgrade) {
        void *nativeWin = WaitAndGetNativeWindow(1500);
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (nativeWin != nullptr && !window->isPrimaryPresentation && gPrimaryWindow == nullptr &&
            gEgl.createWindowSurface != nullptr) {
            const EglInt linearAttribs[] = { kEglGlColorspace, kEglGlColorspaceLinear, kEglNone };
            EglSurface newSurface = gEgl.createWindowSurface(
                window->eglDisplay, window->eglConfig, nativeWin, linearAttribs);
            if (newSurface == kEglNoSurface) {
                newSurface = gEgl.createWindowSurface(
                    window->eglDisplay, window->eglConfig, nativeWin, nullptr);
            }
            if (newSurface != kEglNoSurface) {
                EglSurface oldSurface = window->eglSurface;
                window->eglSurface = newSurface;
                window->isPrimaryPresentation = true;
                gPrimaryWindow = window;
                if (tCurrentContextWindow == window && gEgl.makeCurrent != nullptr) {
                    gEgl.makeCurrent(window->eglDisplay, newSurface, newSurface, window->eglContext);
                }
                if (oldSurface != kEglNoSurface && gEgl.destroySurface != nullptr) {
                    gEgl.destroySurface(window->eglDisplay, oldSurface);
                }
                int liveW = 0;
                int liveH = 0;
                QueryLiveSurfaceSize(liveW, liveH);
                if (liveW > 0 && liveH > 0) {
                    window->width = liveW;
                    window->height = liveH;
                }
                std::fprintf(stderr, "[HHMCL/GLFW] glfwShowWindow upgraded pbuffer -> OHNativeWindow surface=%p (%dx%d)\n",
                             newSurface, window->width, window->height);
                std::fflush(stderr);
            }
        }
    }
    std::fprintf(stderr, "[HHMCL/GLFW] glfwShowWindow primary=%d surface=%p (%dx%d)\n",
                 window->isPrimaryPresentation ? 1 : 0, window->eglSurface,
                 window->width, window->height);
    std::fflush(stderr);
}
GLFW_API void glfwHideWindow(GLFWwindow *window) {
    if (window != nullptr) window->visible = kGlfwFalse;
}
GLFW_API void glfwFocusWindow(GLFWwindow *window) {
    if (window != nullptr) window->focused = kGlfwTrue;
}
GLFW_API void glfwRequestWindowAttention(GLFWwindow * /*window*/) {}
GLFW_API GLFWmonitor *glfwGetWindowMonitor(GLFWwindow * /*window*/) { return nullptr; }
GLFW_API void glfwSetWindowMonitor(GLFWwindow * /*window*/, GLFWmonitor * /*monitor*/,
                                   int /*xpos*/, int /*ypos*/, int /*width*/, int /*height*/,
                                   int /*refreshRate*/) {}

GLFW_API int glfwGetWindowAttrib(GLFWwindow *window, int attrib) {
    if (window == nullptr) return 0;
    switch (attrib) {
        case kGlfwFocused: return window->focused;
        case kGlfwIconified: return window->iconified;
        case kGlfwResizable: return window->resizable;
        case kGlfwVisible: return window->visible;
        case kGlfwDecorated: return window->decorated;
        case kGlfwFloating: return window->floating;
        case kGlfwMaximized: return window->maximized;
        case kGlfwHovered: return window->hovered;
        case kGlfwClientApi: return window->clientApi;
        case kGlfwContextVersionMajor: return window->contextMajor;
        case kGlfwContextVersionMinor: return window->contextMinor;
        case kGlfwOpenglProfile: return window->openglProfile;
        default: return 0;
    }
}

GLFW_API void glfwSetWindowAttrib(GLFWwindow *window, int attrib, int value) {
    if (window == nullptr) return;
    switch (attrib) {
        case kGlfwResizable: window->resizable = value; break;
        case kGlfwDecorated: window->decorated = value; break;
        case kGlfwFloating: window->floating = value; break;
        default: break;
    }
}

GLFW_API void glfwSetWindowUserPointer(GLFWwindow *window, void *pointer) {
    if (window != nullptr) window->userPointer = pointer;
}

GLFW_API void *glfwGetWindowUserPointer(GLFWwindow *window) {
    return window != nullptr ? window->userPointer : nullptr;
}

GLFW_API GLFWwindowposfun glfwSetWindowPosCallback(GLFWwindow *w, GLFWwindowposfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->posCb; w->posCb = cb; return prev;
}
GLFW_API GLFWwindowsizefun glfwSetWindowSizeCallback(GLFWwindow *w, GLFWwindowsizefun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->sizeCb; w->sizeCb = cb; w->sizeSyncedToCallbacks = false; return prev;
}
GLFW_API GLFWwindowclosefun glfwSetWindowCloseCallback(GLFWwindow *w, GLFWwindowclosefun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->closeCb; w->closeCb = cb; return prev;
}
GLFW_API GLFWwindowrefreshfun glfwSetWindowRefreshCallback(GLFWwindow *w, GLFWwindowrefreshfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->refreshCb; w->refreshCb = cb; return prev;
}
GLFW_API GLFWwindowfocusfun glfwSetWindowFocusCallback(GLFWwindow *w, GLFWwindowfocusfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->focusCb; w->focusCb = cb; w->focusSyncedToCallback = false; return prev;
}
GLFW_API GLFWwindowiconifyfun glfwSetWindowIconifyCallback(GLFWwindow *w, GLFWwindowiconifyfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->iconifyCb; w->iconifyCb = cb; return prev;
}
GLFW_API GLFWwindowmaximizefun glfwSetWindowMaximizeCallback(GLFWwindow *w, GLFWwindowmaximizefun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->maximizeCb; w->maximizeCb = cb; return prev;
}
GLFW_API GLFWframebuffersizefun glfwSetFramebufferSizeCallback(GLFWwindow *w, GLFWframebuffersizefun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->fbSizeCb; w->fbSizeCb = cb; w->sizeSyncedToCallbacks = false; return prev;
}
GLFW_API GLFWwindowcontentscalefun glfwSetWindowContentScaleCallback(GLFWwindow *w, GLFWwindowcontentscalefun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->contentScaleCb; w->contentScaleCb = cb; return prev;
}

GLFW_API void glfwPollEvents(void) {
    DrainEventsInternal();
}

GLFW_API void glfwWaitEvents(void) {
    DrainEventsInternal();
}

GLFW_API void glfwWaitEventsTimeout(double timeout) {
    DrainEventsInternal();
    if (timeout > 0.0) {
        const double clamped = timeout > 0.05 ? 0.05 : timeout;
        std::this_thread::sleep_for(std::chrono::microseconds(static_cast<int64_t>(clamped * 1e6)));
    }
}

GLFW_API void glfwPostEmptyEvent(void) {}

GLFW_API int glfwGetInputMode(GLFWwindow *window, int mode) {
    if (window == nullptr) return 0;
    switch (mode) {
        case kGlfwCursor: return window->cursorMode;
        case kGlfwStickyKeys: return window->stickyKeys;
        case kGlfwStickyMouseButtons: return window->stickyMouseButtons;
        case kGlfwLockKeyMods: return window->lockKeyMods;
        case kGlfwRawMouseMotion: return window->rawMouseMotion;
        case kGlfwIme: return window->imeEnabled;
        default: return 0;
    }
}

GLFW_API void glfwSetInputMode(GLFWwindow *window, int mode, int value) {
    if (window == nullptr) return;
    switch (mode) {
        case kGlfwCursor: {
            window->cursorMode = value;
            HostSetGrabStateFn grabFn = nullptr;
            {
                std::lock_guard<std::mutex> lock(gStateMutex);
                EnsureHostBridgeLocked();
                grabFn = gHost.setGrabState;
            }
            if (grabFn != nullptr) {
                grabFn(value == kGlfwCursorDisabled ? 1 : 0);
            }
            break;
        }
        case kGlfwStickyKeys: window->stickyKeys = value; break;
        case kGlfwStickyMouseButtons: window->stickyMouseButtons = value; break;
        case kGlfwLockKeyMods: window->lockKeyMods = value; break;
        case kGlfwRawMouseMotion: window->rawMouseMotion = value; break;
        case kGlfwIme: window->imeEnabled = value; break;
        default: break;
    }
}

GLFW_API int glfwRawMouseMotionSupported(void) { return kGlfwTrue; }
GLFW_API const char *glfwGetKeyName(int /*key*/, int /*scancode*/) { return nullptr; }
GLFW_API int glfwGetKeyScancode(int key) { return key; }

GLFW_API int glfwGetKey(GLFWwindow *window, int key) {
    if (window == nullptr || key < 0 || key >= 512) return kGlfwRelease;
    return window->keys[key] != 0 ? kGlfwPress : kGlfwRelease;
}

GLFW_API int glfwGetMouseButton(GLFWwindow *window, int button) {
    if (window == nullptr || button < 0 || button >= 16) return kGlfwRelease;
    return window->mouseButtons[button] != 0 ? kGlfwPress : kGlfwRelease;
}

GLFW_API void glfwGetCursorPos(GLFWwindow *window, double *xpos, double *ypos) {
    if (xpos != nullptr) *xpos = window != nullptr ? window->cursorX : 0.0;
    if (ypos != nullptr) *ypos = window != nullptr ? window->cursorY : 0.0;
}

GLFW_API void glfwSetCursorPos(GLFWwindow *window, double xpos, double ypos) {
    if (window != nullptr) {
        window->cursorX = xpos;
        window->cursorY = ypos;
    }
}

GLFW_API GLFWcursor *glfwCreateCursor(const GLFWimage * /*image*/, int /*xhot*/, int /*yhot*/) {
    return new GLFWcursor{0};
}
GLFW_API GLFWcursor *glfwCreateStandardCursor(int shape) {
    return new GLFWcursor{shape};
}
GLFW_API void glfwDestroyCursor(GLFWcursor *cursor) {
    delete cursor;
}
GLFW_API void glfwSetCursor(GLFWwindow * /*window*/, GLFWcursor * /*cursor*/) {}

GLFW_API GLFWkeyfun glfwSetKeyCallback(GLFWwindow *w, GLFWkeyfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->keyCb; w->keyCb = cb; return prev;
}
GLFW_API GLFWcharfun glfwSetCharCallback(GLFWwindow *w, GLFWcharfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->charCb; w->charCb = cb; return prev;
}
GLFW_API GLFWcharmodsfun glfwSetCharModsCallback(GLFWwindow *w, GLFWcharmodsfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->charModsCb; w->charModsCb = cb; return prev;
}
GLFW_API GLFWmousebuttonfun glfwSetMouseButtonCallback(GLFWwindow *w, GLFWmousebuttonfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->mouseBtnCb; w->mouseBtnCb = cb; return prev;
}
GLFW_API GLFWcursorposfun glfwSetCursorPosCallback(GLFWwindow *w, GLFWcursorposfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->cursorPosCb; w->cursorPosCb = cb; return prev;
}
GLFW_API GLFWcursorenterfun glfwSetCursorEnterCallback(GLFWwindow *w, GLFWcursorenterfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->cursorEnterCb; w->cursorEnterCb = cb; w->cursorEnterSyncedToCallback = false; return prev;
}
GLFW_API GLFWscrollfun glfwSetScrollCallback(GLFWwindow *w, GLFWscrollfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->scrollCb; w->scrollCb = cb; return prev;
}
GLFW_API GLFWdropfun glfwSetDropCallback(GLFWwindow *w, GLFWdropfun cb) {
    if (w == nullptr) return nullptr;
    auto prev = w->dropCb; w->dropCb = cb; return prev;
}

GLFW_API void glfwGetPreeditCursorRectangle(GLFWwindow *window, int *x, int *y, int *w, int *h) {
    if (x != nullptr) *x = window != nullptr ? window->preeditX : 0;
    if (y != nullptr) *y = window != nullptr ? window->preeditY : 0;
    if (w != nullptr) *w = window != nullptr ? window->preeditW : 0;
    if (h != nullptr) *h = window != nullptr ? window->preeditH : 0;
}

GLFW_API void glfwSetPreeditCursorRectangle(GLFWwindow *window, int x, int y, int w, int h) {
    if (window != nullptr) {
        window->preeditX = x;
        window->preeditY = y;
        window->preeditW = w;
        window->preeditH = h;
    }
}

GLFW_API void glfwResetPreeditText(GLFWwindow * /*window*/) {}

GLFW_API unsigned int *glfwGetPreeditCandidate(GLFWwindow * /*window*/, int /*index*/, int *textCount) {
    if (textCount != nullptr) *textCount = 0;
    return nullptr;
}

GLFW_API void *glfwSetPreeditCallback(GLFWwindow *window, void *callback) {
    if (window == nullptr) return nullptr;
    void *prev = window->preeditCb;
    window->preeditCb = callback;
    return prev;
}

GLFW_API void *glfwSetIMEStatusCallback(GLFWwindow *window, void *callback) {
    if (window == nullptr) return nullptr;
    void *prev = window->imeStatusCb;
    window->imeStatusCb = callback;
    return prev;
}

GLFW_API void *glfwSetPreeditCandidateCallback(GLFWwindow *window, void *callback) {
    if (window == nullptr) return nullptr;
    void *prev = window->preeditCandidateCb;
    window->preeditCandidateCb = callback;
    return prev;
}

GLFW_API int glfwJoystickPresent(int /*jid*/) { return kGlfwFalse; }
GLFW_API const float *glfwGetJoystickAxes(int /*jid*/, int *count) {
    if (count != nullptr) *count = 0;
    return nullptr;
}
GLFW_API const unsigned char *glfwGetJoystickButtons(int /*jid*/, int *count) {
    if (count != nullptr) *count = 0;
    return nullptr;
}
GLFW_API const unsigned char *glfwGetJoystickHats(int /*jid*/, int *count) {
    if (count != nullptr) *count = 0;
    return nullptr;
}
GLFW_API const char *glfwGetJoystickName(int /*jid*/) { return nullptr; }
GLFW_API const char *glfwGetJoystickGUID(int /*jid*/) { return nullptr; }
GLFW_API void glfwSetJoystickUserPointer(int /*jid*/, void * /*pointer*/) {}
GLFW_API void *glfwGetJoystickUserPointer(int /*jid*/) { return nullptr; }
GLFW_API int glfwJoystickIsGamepad(int /*jid*/) { return kGlfwFalse; }
GLFW_API GLFWjoystickfun glfwSetJoystickCallback(GLFWjoystickfun callback) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    auto prev = gJoystickCb; gJoystickCb = callback; return prev;
}
GLFW_API int glfwUpdateGamepadMappings(const char * /*string*/) { return kGlfwTrue; }
GLFW_API const char *glfwGetGamepadName(int /*jid*/) { return nullptr; }
GLFW_API int glfwGetGamepadState(int /*jid*/, GLFWgamepadstate *state) {
    if (state != nullptr) std::memset(state, 0, sizeof(GLFWgamepadstate));
    return kGlfwFalse;
}

GLFW_API void glfwSetClipboardString(GLFWwindow * /*window*/, const char *string) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    gClipboardText = string != nullptr ? string : "";
}

GLFW_API const char *glfwGetClipboardString(GLFWwindow * /*window*/) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    return gClipboardText.c_str();
}

GLFW_API double glfwGetTime(void) {
    const auto now = std::chrono::steady_clock::now();
    const std::chrono::duration<double> diff = now - gStartTime;
    return diff.count() + gTimeOffset;
}

GLFW_API void glfwSetTime(double time) {
    const auto now = std::chrono::steady_clock::now();
    const std::chrono::duration<double> diff = now - gStartTime;
    gTimeOffset = time - diff.count();
}

GLFW_API uint64_t glfwGetTimerValue(void) {
    const auto now = std::chrono::steady_clock::now().time_since_epoch();
    return static_cast<uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(now).count());
}

GLFW_API uint64_t glfwGetTimerFrequency(void) {
    return 1000000000ULL;
}

GLFW_API void glfwMakeContextCurrent(GLFWwindow *window) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    if (window == nullptr) {
        if (gSharedDisplay != kEglNoDisplay && gEgl.makeCurrent != nullptr) {
            gEgl.makeCurrent(gSharedDisplay, kEglNoSurface, kEglNoSurface, kEglNoContext);
        }
        tCurrentContextWindow = nullptr;
        return;
    }
    if (window->eglDisplay != kEglNoDisplay && gEgl.makeCurrent != nullptr) {
        if (gEgl.makeCurrent(window->eglDisplay, window->eglSurface, window->eglSurface,
                             window->eglContext) == kEglTrue) {
            tCurrentContextWindow = window;
        } else {
            OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] eglMakeCurrent failed");
        }
    }
}

GLFW_API GLFWwindow *glfwGetCurrentContext(void) {
    return tCurrentContextWindow;
}

GLFW_API void glfwSwapBuffers(GLFWwindow *window) {
    if (window != nullptr && window->eglDisplay != kEglNoDisplay &&
        window->eglSurface != kEglNoSurface && gEgl.swapBuffers != nullptr) {
        const EglBool ok = gEgl.swapBuffers(window->eglDisplay, window->eglSurface);
        static std::atomic<int> sSwapLogs{0};
        const int idx = sSwapLogs.fetch_add(1, std::memory_order_relaxed);
        if (idx < 3) {
            std::fprintf(stderr, "[HHMCL/GLFW] glfwSwapBuffers #%d ok=%u primary=%d surface=%p (%dx%d)\n",
                         idx + 1, ok, window->isPrimaryPresentation ? 1 : 0,
                         window->eglSurface, window->width, window->height);
            std::fflush(stderr);
        }
    }
}

GLFW_API void glfwSwapInterval(int interval) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    if (gSharedDisplay != kEglNoDisplay && gEgl.swapInterval != nullptr) {
        gEgl.swapInterval(gSharedDisplay, interval);
    }
}

GLFW_API int glfwExtensionSupported(const char * /*extension*/) {
    return kGlfwTrue;
}

GLFW_API GLFWglproc glfwGetProcAddress(const char *procname) {
    if (procname == nullptr || procname[0] == '\0') {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(gStateMutex);
    EnsureEglLoadedLocked();
    if (gEgl.glHandle != nullptr) {
        void *sym = dlsym(gEgl.glHandle, procname);
        if (sym != nullptr) {
            return reinterpret_cast<GLFWglproc>(sym);
        }
    }
    if (gEgl.getProcAddress != nullptr) {
        void *sym = gEgl.getProcAddress(procname);
        if (sym != nullptr) {
            return reinterpret_cast<GLFWglproc>(sym);
        }
    }
    if (gEgl.eglHandle != nullptr) {
        void *sym = dlsym(gEgl.eglHandle, procname);
        if (sym != nullptr) {
            return reinterpret_cast<GLFWglproc>(sym);
        }
    }
    return nullptr;
}

GLFW_API int glfwVulkanSupported(void) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    return EnsureVulkanLoadedLocked() ? kGlfwTrue : kGlfwFalse;
}

GLFW_API const char **glfwGetRequiredInstanceExtensions(uint32_t *count) {
    static const char *extensions[2] = {
        "VK_KHR_surface",
        "VK_OHOS_surface"
    };
    if (count != nullptr) {
        *count = 2;
    }
    return extensions;
}

GLFW_API GLFWvkproc glfwGetInstanceProcAddress(VkInstancePtr instance, const char *procname) {
    PfnVkGetInstanceProcAddr getter = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (!EnsureVulkanLoadedLocked()) {
            return nullptr;
        }
        getter = gVkGetInstanceProcAddr;
    }
    return reinterpret_cast<GLFWvkproc>(getter(instance, procname));
}

GLFW_API int glfwGetPhysicalDevicePresentationSupport(VkInstancePtr /*instance*/,
                                                      VkPhysicalDevicePtr /*device*/,
                                                      uint32_t /*queuefamily*/) {
    return kGlfwTrue;
}

GLFW_API int32_t glfwCreateWindowSurface(VkInstancePtr instance, GLFWwindow * /*window*/,
                                         const void *allocator, uint64_t *surfaceOut) {
    if (surfaceOut == nullptr) {
        return kVkErrorInitializationFailed;
    }
    *surfaceOut = 0;

    PfnVkGetInstanceProcAddr getter = nullptr;
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (!EnsureVulkanLoadedLocked()) {
            return kVkErrorInitializationFailed;
        }
        getter = gVkGetInstanceProcAddr;
    }

    auto createSurface = reinterpret_cast<PfnVkCreateSurfaceOHOS>(
        getter(instance, "vkCreateSurfaceOHOS"));
    if (createSurface == nullptr) {
        OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] vkCreateSurfaceOHOS not available");
        return kVkErrorExtensionNotPresent;
    }

    void *nativeWindow = WaitAndGetNativeWindow(2000);
    if (nativeWindow == nullptr) {
        OH_LOG_ERROR(LOG_APP, "[HHMCL/GLFW] OHNativeWindow is null during glfwCreateWindowSurface");
        return kVkErrorInitializationFailed;
    }

    VkSurfaceCreateInfoOHOS info{};
    info.sType = kVkStypeSurfaceCreateInfoOHOS;
    info.pNext = nullptr;
    info.flags = 0;
    info.window = nativeWindow;
    const int32_t res = createSurface(instance, &info, allocator, surfaceOut);
    OH_LOG_INFO(LOG_APP, "[HHMCL/GLFW] glfwCreateWindowSurface -> res=%{public}d surface=0x%{public}llx",
                res, static_cast<unsigned long long>(*surfaceOut));
    return res;
}

#undef GLFW_API

} // extern "C"
