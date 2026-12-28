#include "napi/native_api.h"
#include "hilog/log.h"
#include "jvm_launcher.h"
#include "runtime_contract.h"
#include "xcomponent_bridge.h"
#include "ohos_fg_bridge_abi.h"

#include <sys/mman.h>
#include <unistd.h>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLRuntime"

namespace {

std::string DetectAbi() {
#if defined(__aarch64__)
    return "arm64-v8a";
#elif defined(__x86_64__)
    return "x86_64";
#elif defined(__arm__)
    return "armeabi-v7a";
#else
    return "unknown";
#endif
}

bool ProbeJitMemoryPermission(long pageSize, std::string &diagOut) {
    if (pageSize <= 0) {
        pageSize = 4096;
    }
    void *addr = mmap(nullptr, static_cast<size_t>(pageSize),
                      PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (addr == MAP_FAILED) {
        diagOut = "mmap(RW) failed";
        return false;
    }
    int protectRet = mprotect(addr, static_cast<size_t>(pageSize), PROT_READ | PROT_EXEC);
    munmap(addr, static_cast<size_t>(pageSize));

    if (protectRet == 0) {
        diagOut = "W->X transition allowed (JIT ready)";
        return true;
    }
    diagOut = "mprotect(PROT_EXEC) denied (requires ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY)";
    return false;
}

int64_t DetectTotalMemoryMb() {
    long pages = sysconf(_SC_PHYS_PAGES);
    long pageSize = sysconf(_SC_PAGE_SIZE);
    if (pages <= 0 || pageSize <= 0) {
        return 0;
    }
    return static_cast<int64_t>((static_cast<uint64_t>(pages) * static_cast<uint64_t>(pageSize)) / (1024ULL * 1024ULL));
}

std::string ReadNapiString(napi_env env, napi_value val) {
    if (val == nullptr) return "";
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok || len == 0) {
        return "";
    }
    std::string out(len, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, val, out.data(), len + 1, &copied);
    out.resize(copied);
    return out;
}

napi_value MakeNapiString(napi_env env, const std::string &s) {
    napi_value result = nullptr;
    napi_create_string_utf8(env, s.c_str(), s.size(), &result);
    return result;
}

const char *RunStateToString(hmcl_runtime::GameRunState s) {
    switch (s) {
        case hmcl_runtime::GameRunState::STARTING: return "starting";
        case hmcl_runtime::GameRunState::RUNNING: return "running";
        case hmcl_runtime::GameRunState::EXITED: return "exited";
        case hmcl_runtime::GameRunState::FAILED: return "failed";
        case hmcl_runtime::GameRunState::IDLE:
        default: return "idle";
    }
}

// ---------------------------------------------------------------------------
// Read-only runtime probes: Frame Generation SDK / EGL GLES capability.
// libframegeneration.so is resolved strictly via dlopen/dlsym and is NEVER a
// link-time dependency, so a missing vendor library cannot break app startup.
// ---------------------------------------------------------------------------

using EglBooleanValue = uint32_t;
using EglIntValue = int32_t;
using EglDisplayValue = void *;
using EglConfigValue = void *;
using EglSurfaceValue = void *;
using EglContextValue = void *;

using EglGetDisplayFn = EglDisplayValue (*)(void *);
using EglInitializeFn = EglBooleanValue (*)(EglDisplayValue, EglIntValue *, EglIntValue *);
using EglChooseConfigFn = EglBooleanValue (*)(
    EglDisplayValue, const EglIntValue *, EglConfigValue *, EglIntValue, EglIntValue *);
using EglCreatePbufferSurfaceFn = EglSurfaceValue (*)(
    EglDisplayValue, EglConfigValue, const EglIntValue *);
using EglCreateContextFn = EglContextValue (*)(
    EglDisplayValue, EglConfigValue, EglContextValue, const EglIntValue *);
using EglMakeCurrentFn = EglBooleanValue (*)(
    EglDisplayValue, EglSurfaceValue, EglSurfaceValue, EglContextValue);
using EglDestroyContextFn = EglBooleanValue (*)(EglDisplayValue, EglContextValue);
using EglDestroySurfaceFn = EglBooleanValue (*)(EglDisplayValue, EglSurfaceValue);
using EglTerminateFn = EglBooleanValue (*)(EglDisplayValue);

struct FG_AlgorithmModeInfo {
    int32_t predictionMode;
    int32_t meMode;
};

struct FG_Dimension2D {
    uint32_t width;
    uint32_t height;
};

struct FG_ResolutionInfo {
    FG_Dimension2D inputColorResolution;
    FG_Dimension2D inputDepthStencilResolution;
    FG_Dimension2D outputColorResolution;
};

using FgIsSupportedFn = bool (*)(int32_t);
using FgCreateContextFn = void *(*)(void);
using FgSetAlgorithmModeFn = int32_t (*)(void *, const FG_AlgorithmModeInfo *);
using FgSetResolutionFn = int32_t (*)(void *, const FG_ResolutionInfo *);
using FgActivateFn = int32_t (*)(void *);
using FgDestroyContextFn = int32_t (*)(void **);

struct FgModeProbeResult {
    bool contextCreated = false;
    int32_t setModeResult = -1;
    int32_t setResolutionResult = -1;
    int32_t activateResult = -1;
};

struct FgGlesProbeResult {
    std::string eglSummary = "FAIL(probe_not_run)";
    FgModeProbeResult basic{};
    FgModeProbeResult enhanced{};
};

std::string DescribeLastDlError() {
    const char *error = dlerror();
    return error != nullptr ? std::string(error) : std::string("unknown");
}

void AppendMissingFgSymbol(std::string &missing, const char *name) {
    if (!missing.empty()) {
        missing += ",";
    }
    missing += name;
}

std::string FormatFgModeProbeResult(const FgModeProbeResult &result) {
    std::ostringstream stream;
    stream << "{ctx=" << (result.contextCreated ? 1 : 0);
    if (result.contextCreated) {
        stream << ",setMode=" << result.setModeResult
               << ",setRes=" << result.setResolutionResult
               << ",activate=" << result.activateResult;
    } else {
        stream << ",setMode=na,setRes=na,activate=na";
    }
    stream << "}";
    return stream.str();
}

std::string RunFrameGenerationProbe() {
    std::ostringstream out;
    std::string loadedLib = "libframegeneration.so";
    void *fgLib = dlopen(loadedLib.c_str(), RTLD_LAZY);
    if (fgLib == nullptr) {
        const std::string firstError = DescribeLastDlError();
        loadedLib = "libframegeneration.z.so";
        fgLib = dlopen(loadedLib.c_str(), RTLD_LAZY);
        if (fgLib == nullptr) {
            const std::string secondError = DescribeLastDlError();
            out << "lib=NONE(dlopen_first=" << firstError
                << " | dlopen_second=" << secondError
                << "); features=unavailable; syms=0/6; "
                << "basic={ctx=0,setMode=na,setRes=na,activate=na}; "
                << "enhanced={ctx=0,setMode=na,setRes=na,activate=na}; egl=SKIP";
            return out.str();
        }
    }

    FgIsSupportedFn isSupportedFn = reinterpret_cast<FgIsSupportedFn>(
        dlsym(fgLib, "HMS_FG_IsFrameGenerationSupported"));
    FgCreateContextFn createContextFn = reinterpret_cast<FgCreateContextFn>(
        dlsym(fgLib, "HMS_FG_CreateContext_GLES"));
    FgSetAlgorithmModeFn setAlgorithmModeFn = reinterpret_cast<FgSetAlgorithmModeFn>(
        dlsym(fgLib, "HMS_FG_SetAlgorithmMode_GLES"));
    FgSetResolutionFn setResolutionFn = reinterpret_cast<FgSetResolutionFn>(
        dlsym(fgLib, "HMS_FG_SetResolution_GLES"));
    FgActivateFn activateFn = reinterpret_cast<FgActivateFn>(
        dlsym(fgLib, "HMS_FG_Activate_GLES"));
    FgDestroyContextFn destroyContextFn = reinterpret_cast<FgDestroyContextFn>(
        dlsym(fgLib, "HMS_FG_DestroyContext_GLES"));

    std::string missing;
    int symbolCount = 0;
    if (isSupportedFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_IsFrameGenerationSupported");
    }
    if (createContextFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_CreateContext_GLES");
    }
    if (setAlgorithmModeFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_SetAlgorithmMode_GLES");
    }
    if (setResolutionFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_SetResolution_GLES");
    }
    if (activateFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_Activate_GLES");
    }
    if (destroyContextFn != nullptr) {
        symbolCount++;
    } else {
        AppendMissingFgSymbol(missing, "HMS_FG_DestroyContext_GLES");
    }

    out << "lib=" << loadedLib << "; features=";
    if (isSupportedFn != nullptr) {
        const char *featureNames[5] = {
            "INTERPOLATION_GPU_GLES", "INTERPOLATION_GPU_VULKAN",
            "EXTRAPOLATION_GPU_GLES", "EXTRAPOLATION_GPU_VULKAN",
            "INTERPOLATION_AI_VULKAN"
        };
        out << "[";
        for (int i = 0; i < 5; ++i) {
            if (i > 0) {
                out << ",";
            }
            out << featureNames[i] << "=" << (isSupportedFn(i) ? 1 : 0);
        }
        out << "]";
    } else {
        out << "unavailable";
    }
    out << "; syms=" << symbolCount << "/6";
    if (!missing.empty()) {
        out << "(missing=" << missing << ")";
    }
    out << "; ";

    FgGlesProbeResult gles{};
    if (createContextFn == nullptr || setAlgorithmModeFn == nullptr ||
        setResolutionFn == nullptr || activateFn == nullptr || destroyContextFn == nullptr) {
        gles.eglSummary = "SKIP(framegeneration_gles_symbol_missing)";
        out << "basic=" << FormatFgModeProbeResult(gles.basic)
            << "; enhanced=" << FormatFgModeProbeResult(gles.enhanced)
            << "; egl=" << gles.eglSummary;
        return out.str();
    }

    try {
        std::thread probeThread([&]() {
            void *eglLib = dlopen("libEGL.so", RTLD_LAZY);
            if (eglLib == nullptr) {
                gles.eglSummary = "FAIL(dlopen libEGL.so: " + DescribeLastDlError() + ")";
                return;
            }
            EglGetDisplayFn getDisplay = reinterpret_cast<EglGetDisplayFn>(
                dlsym(eglLib, "eglGetDisplay"));
            EglInitializeFn initialize = reinterpret_cast<EglInitializeFn>(
                dlsym(eglLib, "eglInitialize"));
            EglChooseConfigFn chooseConfig = reinterpret_cast<EglChooseConfigFn>(
                dlsym(eglLib, "eglChooseConfig"));
            EglCreatePbufferSurfaceFn createPbufferSurface =
                reinterpret_cast<EglCreatePbufferSurfaceFn>(
                    dlsym(eglLib, "eglCreatePbufferSurface"));
            EglCreateContextFn createContext = reinterpret_cast<EglCreateContextFn>(
                dlsym(eglLib, "eglCreateContext"));
            EglMakeCurrentFn makeCurrent = reinterpret_cast<EglMakeCurrentFn>(
                dlsym(eglLib, "eglMakeCurrent"));
            EglDestroyContextFn destroyContext = reinterpret_cast<EglDestroyContextFn>(
                dlsym(eglLib, "eglDestroyContext"));
            EglDestroySurfaceFn destroySurface = reinterpret_cast<EglDestroySurfaceFn>(
                dlsym(eglLib, "eglDestroySurface"));
            EglTerminateFn terminate = reinterpret_cast<EglTerminateFn>(
                dlsym(eglLib, "eglTerminate"));
            if (getDisplay == nullptr || initialize == nullptr || chooseConfig == nullptr ||
                createPbufferSurface == nullptr || createContext == nullptr ||
                makeCurrent == nullptr || destroyContext == nullptr ||
                destroySurface == nullptr || terminate == nullptr) {
                gles.eglSummary = "FAIL(egl_dlsym)";
                return;
            }

            EglDisplayValue display = getDisplay(nullptr);
            if (display == nullptr) {
                gles.eglSummary = "FAIL(eglGetDisplay)";
                return;
            }
            EglIntValue majorVersion = 0;
            EglIntValue minorVersion = 0;
            if (initialize(display, &majorVersion, &minorVersion) == 0) {
                gles.eglSummary = "FAIL(eglInitialize)";
                return;
            }

            EglConfigValue config = nullptr;
            EglIntValue configCount = 0;
            EglSurfaceValue surface = nullptr;
            EglContextValue context = nullptr;
            std::string eglError;
            const EglIntValue configAttribs[] = {
                0x3033, 0x0001,  // EGL_SURFACE_TYPE, EGL_PBUFFER_BIT
                0x3040, 0x0040,  // EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT
                0x3024, 8,       // EGL_RED_SIZE
                0x3023, 8,       // EGL_GREEN_SIZE
                0x3022, 8,       // EGL_BLUE_SIZE
                0x3021, 8,       // EGL_ALPHA_SIZE
                0x3025, 24,      // EGL_DEPTH_SIZE
                0x3026, 8,       // EGL_STENCIL_SIZE
                0x3038           // EGL_NONE
            };
            if (chooseConfig(display, configAttribs, &config, 1, &configCount) == 0 ||
                configCount < 1 || config == nullptr) {
                eglError = "FAIL(eglChooseConfig)";
            } else {
                const EglIntValue pbufferAttribs[] = {
                    0x3057, 16, 0x3056, 16, 0x3038  // EGL_WIDTH, EGL_HEIGHT, EGL_NONE
                };
                surface = createPbufferSurface(display, config, pbufferAttribs);
                if (surface == nullptr) {
                    eglError = "FAIL(eglCreatePbufferSurface)";
                } else {
                    const EglIntValue contextAttribs[] = {
                        0x3098, 3, 0x3038  // EGL_CONTEXT_CLIENT_VERSION, EGL_NONE
                    };
                    context = createContext(display, config, nullptr, contextAttribs);
                    if (context == nullptr) {
                        eglError = "FAIL(eglCreateContext)";
                    } else if (makeCurrent(display, surface, surface, context) == 0) {
                        eglError = "FAIL(eglMakeCurrent)";
                    } else {
                        eglError.clear();
                    }
                }
            }

            if (eglError.empty()) {
                gles.eglSummary = "OK";
                auto runMode = [&](FgModeProbeResult &slot, int32_t meMode) {
                    FG_AlgorithmModeInfo modeInfo{};
                    modeInfo.predictionMode = 0;
                    modeInfo.meMode = meMode;
                    FG_ResolutionInfo resolutionInfo{};
                    resolutionInfo.inputColorResolution.width = 1280;
                    resolutionInfo.inputColorResolution.height = 720;
                    resolutionInfo.inputDepthStencilResolution.width = 1280;
                    resolutionInfo.inputDepthStencilResolution.height = 720;
                    resolutionInfo.outputColorResolution.width = 1280;
                    resolutionInfo.outputColorResolution.height = 720;

                    void *fgContext = createContextFn();
                    slot.contextCreated = fgContext != nullptr;
                    if (fgContext == nullptr) {
                        return;
                    }
                    slot.setModeResult = setAlgorithmModeFn(fgContext, &modeInfo);
                    slot.setResolutionResult = setResolutionFn(fgContext, &resolutionInfo);
                    slot.activateResult = activateFn(fgContext);
                    destroyContextFn(&fgContext);
                };
                runMode(gles.basic, 0);
                runMode(gles.enhanced, 1);
            } else {
                gles.eglSummary = eglError;
            }

            // Always leave this probe thread's EGL state clean.
            makeCurrent(display, nullptr, nullptr, nullptr);
            if (context != nullptr) {
                destroyContext(display, context);
            }
            if (surface != nullptr) {
                destroySurface(display, surface);
            }
            terminate(display);
        });
        probeThread.join();
    } catch (...) {
        gles.eglSummary = "FAIL(std::thread)";
    }

    out << "basic=" << FormatFgModeProbeResult(gles.basic)
        << "; enhanced=" << FormatFgModeProbeResult(gles.enhanced)
        << "; egl=" << gles.eglSummary;
    return out.str();
}

std::string ProbeFrameGeneration() {
    static std::once_flag sFgProbeOnce;
    static std::string sFgProbeSummary;
    std::call_once(sFgProbeOnce, []() {
        sFgProbeSummary = RunFrameGenerationProbe();
        OH_LOG_INFO(LOG_APP, "[HHMCL_FG_PROBE] %{public}s", sFgProbeSummary.c_str());
    });
    return sFgProbeSummary;
}
napi_value SetFrameGenMode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool ok = false;
    if (argc >= 1 && args[0] != nullptr) {
        int32_t mode = 0;
        if (napi_get_value_int32(env, args[0], &mode) == napi_ok) {
            if (mode < 0) {
                mode = 0;
            }
            if (mode > 2) {
                mode = 2;
            }
            HhmclFgBridgeBlock *bridge = GetFgBridgeBlock();
            if (bridge != nullptr && bridge->magic == HHMCL_FG_BRIDGE_MAGIC &&
                bridge->version == HHMCL_FG_BRIDGE_VERSION) {
                bridge->requestedMode.store(mode, std::memory_order_relaxed);
                ok = true;
            }
        }
    }
    napi_value result = nullptr;
    napi_get_boolean(env, ok, &result);
    return result;
}

napi_value GetFrameGenStatus(napi_env env, napi_callback_info /*info*/) {
    HhmclFgBridgeBlock *bridge = GetFgBridgeBlock();
    int32_t requestedMode = 0;
    int32_t activeMode = 0;
    int32_t active = 0;
    int32_t lastError = 0;
    uint64_t realFrames = 0;
    uint64_t generatedFrames = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    int32_t hasCamera = 0;
    uint32_t nativeFps = 0;
    uint32_t outputFps = 0;
    int64_t lastPresentSteadyMs = 0;
    if (bridge != nullptr && bridge->magic == HHMCL_FG_BRIDGE_MAGIC &&
        bridge->version == HHMCL_FG_BRIDGE_VERSION) {
        requestedMode = bridge->requestedMode.load(std::memory_order_relaxed);
        activeMode = bridge->activeMode.load(std::memory_order_relaxed);
        active = bridge->active.load(std::memory_order_relaxed);
        lastError = bridge->lastError.load(std::memory_order_relaxed);
        realFrames = bridge->realFrames.load(std::memory_order_relaxed);
        generatedFrames = bridge->generatedFrames.load(std::memory_order_relaxed);
        width = bridge->width.load(std::memory_order_relaxed);
        height = bridge->height.load(std::memory_order_relaxed);
        hasCamera = bridge->hasCamera.load(std::memory_order_relaxed);
        nativeFps = bridge->nativeFps.load(std::memory_order_relaxed);
        outputFps = bridge->outputFps.load(std::memory_order_relaxed);
        lastPresentSteadyMs = bridge->lastPresentSteadyMs.load(std::memory_order_relaxed);
    }
    const int64_t nowSteadyMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    if (lastPresentSteadyMs <= 0 || nowSteadyMs < lastPresentSteadyMs ||
        nowSteadyMs - lastPresentSteadyMs > 1500) {
        nativeFps = 0;
        outputFps = 0;
    }
    std::ostringstream json;
    json << "{\"requestedMode\":" << requestedMode
         << ",\"activeMode\":" << activeMode
         << ",\"active\":" << active
         << ",\"lastError\":" << lastError
         << ",\"realFrames\":" << realFrames
         << ",\"generatedFrames\":" << generatedFrames
         << ",\"nativeFps\":" << nativeFps
         << ",\"outputFps\":" << outputFps
         << ",\"width\":" << width
         << ",\"height\":" << height
         << ",\"hasCamera\":" << hasCamera
         << "}";
    return MakeNapiString(env, json.str());
}

napi_value ProbeEnvironment(napi_env env, napi_callback_info /*info*/) {
    long pageSize = sysconf(_SC_PAGE_SIZE);
    std::string diag;
    bool jitAllowed = ProbeJitMemoryPermission(pageSize, diag);
    std::string fgSummary = ProbeFrameGeneration();

    hmcl_runtime::EnvironmentProbeResult res;
    res.abi = DetectAbi();
    res.libcType = "musl";
    res.jitMemoryWritableAndExecutable = jitAllowed;
    res.totalMemoryMb = DetectTotalMemoryMb();
    res.pageSizeBytes = pageSize > 0 ? static_cast<int64_t>(pageSize) : 4096;
    res.phase = "phase2.1-jvm-engine";
    res.diagnostics = diag + " | FG: " + fgSummary;

    std::ostringstream json;
    json << "{"
         << "\"abi\":\"" << hmcl_runtime::EscapeJsonString(res.abi) << "\","
         << "\"libcType\":\"" << hmcl_runtime::EscapeJsonString(res.libcType) << "\","
         << "\"jitAllowed\":" << (res.jitMemoryWritableAndExecutable ? "true" : "false") << ","
         << "\"totalMemoryMb\":" << res.totalMemoryMb << ","
         << "\"pageSizeBytes\":" << res.pageSizeBytes << ","
         << "\"phase\":\"" << hmcl_runtime::EscapeJsonString(res.phase) << "\","
         << "\"diagnostics\":\"" << hmcl_runtime::EscapeJsonString(res.diagnostics) << "\""
         << "}";
    return MakeNapiString(env, json.str());
}

napi_value ValidateLaunchSpec(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    std::string specJson = argc >= 1 ? ReadNapiString(env, args[0]) : "";
    bool valid = !specJson.empty()
        && specJson.find("\"mainClass\"") != std::string::npos
        && specJson.find("\"classpath\"") != std::string::npos;

    std::ostringstream json;
    json << "{"
         << "\"valid\":" << (valid ? "true" : "false") << ","
         << "\"errorCode\":\"" << (valid ? "" : "ERR_INVALID_LAUNCH_SPEC") << "\","
         << "\"summary\":\"" << (valid
             ? "LaunchSpec 校验通过，已就绪可拉起 Phase 2.1 OpenJDK JVM 引擎"
             : "LaunchSpec JSON 缺少必需的 mainClass 或 classpath")
         << "\"}";
    return MakeNapiString(env, json.str());
}

napi_value LaunchGameStub(napi_env env, napi_callback_info /*info*/) {
    const std::string payload =
        "{\"launched\":false,\"code\":\"PHASE_2_1_READY\","
        "\"message\":\"Phase 2.1 真实 OpenJDK JVM 引擎已就绪！点击「立即启动游戏」即可进入全屏控制台并加载 libjvm.so。\"}";
    return MakeNapiString(env, payload);
}

napi_value LaunchGame(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string specJson = argc >= 1 ? ReadNapiString(env, args[0]) : "";

    std::string sessionId;
    std::string message;
    bool ok = hmcl_runtime::JvmLauncher::Instance().StartAsync(specJson, sessionId, message);

    std::ostringstream json;
    json << "{"
         << "\"launched\":" << (ok ? "true" : "false") << ","
         << "\"sessionId\":\"" << hmcl_runtime::EscapeJsonString(sessionId) << "\","
         << "\"message\":\"" << hmcl_runtime::EscapeJsonString(message) << "\""
         << "}";
    return MakeNapiString(env, json.str());
}

napi_value GetGameState(napi_env env, napi_callback_info /*info*/) {
    hmcl_runtime::GameStatusSnapshot snap = hmcl_runtime::JvmLauncher::Instance().GetStatus();
    std::ostringstream json;
    json << "{"
         << "\"state\":\"" << RunStateToString(snap.state) << "\","
         << "\"exitCode\":" << snap.exitCode << ","
         << "\"sessionId\":\"" << hmcl_runtime::EscapeJsonString(snap.sessionId) << "\","
         << "\"versionId\":\"" << hmcl_runtime::EscapeJsonString(snap.versionId) << "\","
         << "\"lastError\":\"" << hmcl_runtime::EscapeJsonString(snap.lastError) << "\","
         << "\"surfaceReady\":" << (snap.surfaceReady ? "true" : "false") << ","
         << "\"surfaceWidth\":" << snap.surfaceWidth << ","
         << "\"surfaceHeight\":" << snap.surfaceHeight << ","
         << "\"totalLogLines\":" << snap.totalLogLines
         << "}";
    return MakeNapiString(env, json.str());
}

napi_value PollGameLogs(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t maxLines = 120;
    if (argc >= 1 && args[0] != nullptr) {
        napi_get_value_int32(env, args[0], &maxLines);
        if (maxLines <= 0) maxLines = 120;
    }

    std::vector<std::string> lines = hmcl_runtime::DrainGameLogLines(static_cast<size_t>(maxLines));
    std::ostringstream json;
    json << "[";
    for (size_t i = 0; i < lines.size(); ++i) {
        if (i > 0) json << ",";
        json << "\"" << hmcl_runtime::EscapeJsonString(lines[i]) << "\"";
    }
    json << "]";
    return MakeNapiString(env, json.str());
}

napi_value SendKeyEvent(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t key = 0;
    bool pressed = false;
    if (argc >= 1 && args[0] != nullptr) napi_get_value_int32(env, args[0], &key);
    if (argc >= 2 && args[1] != nullptr) napi_get_value_bool(env, args[1], &pressed);
    hmcl_runtime::XComponentBridge::Instance().PushKeyEvent(key, pressed);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendMouseButton(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t btn = 0;
    bool pressed = false;
    if (argc >= 1 && args[0] != nullptr) napi_get_value_int32(env, args[0], &btn);
    if (argc >= 2 && args[1] != nullptr) napi_get_value_bool(env, args[1], &pressed);
    hmcl_runtime::XComponentBridge::Instance().PushMouseButton(btn, pressed);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendMouseMotion(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double dx = 0.0;
    double dy = 0.0;
    if (argc >= 1 && args[0] != nullptr) napi_get_value_double(env, args[0], &dx);
    if (argc >= 2 && args[1] != nullptr) napi_get_value_double(env, args[1], &dy);
    hmcl_runtime::XComponentBridge::Instance().PushMouseMotion(dx, dy);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendPointerAbsolute(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double xNorm = 0.0;
    double yNorm = 0.0;
    if (argc >= 1 && args[0] != nullptr) napi_get_value_double(env, args[0], &xNorm);
    if (argc >= 2 && args[1] != nullptr) napi_get_value_double(env, args[1], &yNorm);
    hmcl_runtime::XComponentBridge::Instance().SendPointerAbsolute(xNorm, yNorm);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendMouseWheel(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double deltaY = 0.0;
    if (argc >= 1 && args[0] != nullptr) napi_get_value_double(env, args[0], &deltaY);
    hmcl_runtime::XComponentBridge::Instance().PushMouseWheel(deltaY);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value SendTextInput(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string text;
    if (argc >= 1 && args[0] != nullptr) {
        text = ReadNapiString(env, args[0]);
    }
    hmcl_runtime::XComponentBridge::Instance().PushTextInput(text);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value IsCursorGrabbed(napi_env env, napi_callback_info /*info*/) {
    napi_value result = nullptr;
    napi_get_boolean(env, hmcl_runtime::XComponentBridge::Instance().IsCursorGrabbed(), &result);
    return result;
}

napi_value IsTextInputDemanded(napi_env env, napi_callback_info /*info*/) {
    napi_value result = nullptr;
    napi_get_boolean(env, hmcl_runtime::XComponentBridge::Instance().IsTextInputDemanded(), &result);
    return result;
}

napi_value NeedsProcessRestart(napi_env env, napi_callback_info /*info*/) {
    napi_value result = nullptr;
    napi_get_boolean(env, hmcl_runtime::JvmLauncher::HasCreatedJvm(), &result);
    return result;
}

napi_value SetResolutionScale(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double scale = 1.0;
    if (argc >= 1 && args[0] != nullptr) {
        napi_get_value_double(env, args[0], &scale);
    }
    hmcl_runtime::XComponentBridge::Instance().SetResolutionScale(scale);
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

napi_value RequestStopGame(napi_env env, napi_callback_info /*info*/) {
    hmcl_runtime::JvmLauncher::Instance().RequestStop();
    napi_value undef = nullptr;
    napi_get_undefined(env, &undef);
    return undef;
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"probeEnvironment", nullptr, ProbeEnvironment, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"validateLaunchSpec", nullptr, ValidateLaunchSpec, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"launchGameStub", nullptr, LaunchGameStub, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"launchGame", nullptr, LaunchGame, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getGameState", nullptr, GetGameState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pollGameLogs", nullptr, PollGameLogs, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendKeyEvent", nullptr, SendKeyEvent, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseButton", nullptr, SendMouseButton, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseMotion", nullptr, SendMouseMotion, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendPointerAbsolute", nullptr, SendPointerAbsolute, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendMouseWheel", nullptr, SendMouseWheel, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"sendTextInput", nullptr, SendTextInput, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isCursorGrabbed", nullptr, IsCursorGrabbed, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isTextInputDemanded", nullptr, IsTextInputDemanded, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"needsProcessRestart", nullptr, NeedsProcessRestart, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setResolutionScale", nullptr, SetResolutionScale, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"requestStopGame", nullptr, RequestStopGame, nullptr, nullptr, nullptr, napi_default, nullptr}
        ,{"setFrameGenMode", nullptr, SetFrameGenMode, nullptr, nullptr, nullptr, napi_default, nullptr}
        ,{"getFrameGenStatus", nullptr, GetFrameGenStatus, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    // Attach OH_NativeXComponent callback when loaded by XComponent(libraryname: 'hmcl_runtime').
    hmcl_runtime::XComponentBridge::Instance().AttachXComponent(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module hmclRuntimeModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "hmcl_runtime",
    .nm_priv = nullptr,
    .reserved = {0}
};

extern "C" __attribute__((constructor)) void RegisterHmclRuntimeModule(void) {
    napi_module_register(&hmclRuntimeModule);
}
