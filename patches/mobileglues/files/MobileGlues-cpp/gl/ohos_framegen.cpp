#include "ohos_framegen.h"

#ifdef MG_PLATFORM_OHOS

#include "../../../../ohos_fg_bridge_abi.h"
#include "../includes.h"
#include "../gles/gles.h"
#include "../gles/loader.h"
#include "log.h"
#include "mg.h"

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <mutex>

namespace ohos_fg {
namespace {

constexpr int32_t kFgSuccess = 0;
constexpr int32_t kFgCollectingPreviousFrames = 1009500003;
constexpr int32_t kFgPredictionInterpolation = 0;
constexpr int32_t kFgPredictionExtrapolation = 1;
constexpr int32_t kFgMeBasic = 0;
constexpr int32_t kFgImageFormatRgba8 = 0;
constexpr int32_t kFgCvvMinusOneToOneForwardZ = 0;

constexpr int32_t kErrMissingLibrary = -101;
constexpr int32_t kErrMissingSymbols = -102;
constexpr int32_t kErrGlUnavailable = -103;
constexpr int32_t kErrTexture = -104;
constexpr int32_t kErrFramebuffer = -105;
constexpr int32_t kErrCreateContext = -106;

struct FG_Mat4x4 {
    float data[16];
};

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

struct FG_DispatchDescription_GLES {
    uint32_t inputColor;
    uint32_t inputDepthStencil;
    FG_Mat4x4 viewProj;
    FG_Mat4x4 invViewProj;
    uint32_t outputColor;
};

using FgCreateContextFn = void *(*)(void);
using FgSetAlgorithmModeFn = int32_t (*)(void *, const FG_AlgorithmModeInfo *);
using FgSetResolutionFn = int32_t (*)(void *, const FG_ResolutionInfo *);
using FgSetImageFormatFn = int32_t (*)(void *, int32_t);
using FgSetCvvZSemanticFn = int32_t (*)(void *, int32_t);
using FgActivateFn = int32_t (*)(void *);
using FgDispatchFn = int32_t (*)(void *, const FG_DispatchDescription_GLES *);
using FgDestroyContextFn = int32_t (*)(void **);

struct FrameGenApi {
    bool attempted = false;
    bool loaded = false;
    void *library = nullptr;
    FgCreateContextFn createContext = nullptr;
    FgSetAlgorithmModeFn setAlgorithmMode = nullptr;
    FgSetResolutionFn setResolution = nullptr;
    FgSetImageFormatFn setImageFormat = nullptr;
    FgSetCvvZSemanticFn setCvvZSemantic = nullptr;
    FgActivateFn activate = nullptr;
    FgDispatchFn dispatch = nullptr;
    FgDestroyContextFn destroyContext = nullptr;
};

struct FrameGenResources {
    int32_t width = 0;
    int32_t height = 0;
    int32_t mode = 0;
    GLuint inputColorTex = 0;
    GLuint inputColorFbo = 0;
    GLuint outputColorTex = 0;
    GLuint outputColorFbo = 0;
    GLuint fallbackDepthTex = 0;
    GLuint fallbackDepthFbo = 0;
    void *context = nullptr;
};

struct GlStateGuard {
    GLint readFramebuffer = 0;
    GLint drawFramebuffer = 0;
    GLint currentProgram = 0;
    GLint vertexArrayBinding = 0;
    GLint viewport[4] = {0, 0, 0, 0};
    GLboolean scissorTest = GL_FALSE;
    GLboolean blend = GL_FALSE;
    GLboolean depthTest = GL_FALSE;
    GLboolean stencilTest = GL_FALSE;
    GLboolean cullFace = GL_FALSE;
    GLboolean dither = GL_FALSE;
    GLboolean rasterizerDiscard = GL_FALSE;
    GLboolean colorMask[4] = {GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE};
    GLint activeTexture = GL_TEXTURE0;
    GLint textureBinding2D = 0;
    GLint samplerBinding = 0;
    GLint pixelUnpackBuffer = 0;
    GLint pixelPackBuffer = 0;
    GLboolean depthMask = GL_TRUE;
    GLint stencilMask = 0xFF;

    GlStateGuard() {
        GLES.glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &readFramebuffer);
        GLES.glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &drawFramebuffer);
        GLES.glGetIntegerv(GL_CURRENT_PROGRAM, &currentProgram);
        GLES.glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &vertexArrayBinding);
        GLES.glGetIntegerv(GL_VIEWPORT, viewport);
        scissorTest = GLES.glIsEnabled(GL_SCISSOR_TEST);
        blend = GLES.glIsEnabled(GL_BLEND);
        depthTest = GLES.glIsEnabled(GL_DEPTH_TEST);
        stencilTest = GLES.glIsEnabled(GL_STENCIL_TEST);
        cullFace = GLES.glIsEnabled(GL_CULL_FACE);
        dither = GLES.glIsEnabled(GL_DITHER);
        rasterizerDiscard = GLES.glIsEnabled(GL_RASTERIZER_DISCARD);
        GLES.glGetBooleanv(GL_COLOR_WRITEMASK, colorMask);
        GLES.glGetIntegerv(GL_ACTIVE_TEXTURE, &activeTexture);
        GLES.glActiveTexture(GL_TEXTURE0);
        GLES.glGetIntegerv(GL_TEXTURE_BINDING_2D, &textureBinding2D);
        GLES.glGetIntegerv(GL_SAMPLER_BINDING, &samplerBinding);
        GLES.glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, &pixelUnpackBuffer);
        GLES.glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &pixelPackBuffer);
        GLES.glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMask);
        GLES.glGetIntegerv(GL_STENCIL_WRITEMASK, &stencilMask);
    }

    ~GlStateGuard() {
        GLES.glUseProgram(static_cast<GLuint>(currentProgram));
        GLES.glBindVertexArray(static_cast<GLuint>(vertexArrayBinding));
        GLES.glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
        GLES.glColorMask(colorMask[0], colorMask[1], colorMask[2], colorMask[3]);
        RestoreCapability(GL_SCISSOR_TEST, scissorTest);
        RestoreCapability(GL_BLEND, blend);
        RestoreCapability(GL_DEPTH_TEST, depthTest);
        RestoreCapability(GL_STENCIL_TEST, stencilTest);
        RestoreCapability(GL_CULL_FACE, cullFace);
        RestoreCapability(GL_DITHER, dither);
        RestoreCapability(GL_RASTERIZER_DISCARD, rasterizerDiscard);
        GLES.glDepthMask(depthMask);
        GLES.glStencilMask(static_cast<GLuint>(stencilMask));
        GLES.glBindBuffer(GL_PIXEL_UNPACK_BUFFER, static_cast<GLuint>(pixelUnpackBuffer));
        GLES.glBindBuffer(GL_PIXEL_PACK_BUFFER, static_cast<GLuint>(pixelPackBuffer));
        GLES.glActiveTexture(GL_TEXTURE0);
        GLES.glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(textureBinding2D));
        GLES.glBindSampler(0, static_cast<GLuint>(samplerBinding));
        GLES.glActiveTexture(static_cast<GLenum>(activeTexture));
        GLES.glBindFramebuffer(GL_READ_FRAMEBUFFER, static_cast<GLuint>(readFramebuffer));
        GLES.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, static_cast<GLuint>(drawFramebuffer));
    }

    static void RestoreCapability(GLenum capability, GLboolean enabled) {
        if (enabled == GL_TRUE) {
            GLES.glEnable(capability);
        } else {
            GLES.glDisable(capability);
        }
    }
};

FrameGenApi gApi;
FrameGenResources gResources;
std::mutex gPresentMutex;
std::mutex gCameraMutex;
std::atomic<HhmclFgBridgeBlock *> gBridgeCache{nullptr};
std::atomic<int32_t> gFallbackMode{-1};
std::atomic<bool> gHasResources{false};
std::atomic<int32_t> gFatalMode{-1};
std::atomic<int32_t> gConsecutiveFatalErrors{0};
std::atomic<int32_t> gLastRequestedMode{0};

constexpr int32_t kFrameRateWindowMs = 500;
int64_t gFrameRateWindowStartMs = 0;
uint64_t gFrameRateLastReal = 0;
uint64_t gFrameRateLastGenerated = 0;
bool gFrameRateStarted = false;
std::mutex gFrameRateMutex;

float gCameraViewProj[16] = {0};
float gCameraInvViewProj[16] = {0};
uint32_t gCameraDepthTex = 0;
bool gCameraSubmitted = false;

void FillIdentity(float out[16]) {
    for (int i = 0; i < 16; ++i) {
        out[i] = 0.0f;
    }
    out[0] = 1.0f;
    out[5] = 1.0f;
    out[10] = 1.0f;
    out[15] = 1.0f;
}

HhmclFgBridgeBlock *GetBridge() {
    HhmclFgBridgeBlock *cached = gBridgeCache.load(std::memory_order_acquire);
    if (cached != nullptr) {
        return cached;
    }
    const char *env = std::getenv("HHMCL_FG_BRIDGE");
    if (env == nullptr || env[0] != '1' || env[1] != ':' ||
        env[2] != '0' || (env[3] != 'x' && env[3] != 'X')) {
        return nullptr;
    }
    char *end = nullptr;
    const unsigned long long raw = std::strtoull(env + 4, &end, 16);
    if (end == env + 4 || raw == 0) {
        return nullptr;
    }
    HhmclFgBridgeBlock *candidate =
        reinterpret_cast<HhmclFgBridgeBlock *>(static_cast<uintptr_t>(raw));
    if (candidate->magic != HHMCL_FG_BRIDGE_MAGIC ||
        candidate->version != HHMCL_FG_BRIDGE_VERSION) {
        return nullptr;
    }
    gBridgeCache.store(candidate, std::memory_order_release);
    return candidate;
}

int32_t ReadFallbackMode() {
    const int32_t cached = gFallbackMode.load(std::memory_order_relaxed);
    if (cached >= 0) {
        return cached;
    }
    int32_t mode = 0;
    const char *env = std::getenv("HHMCL_FG_MODE");
    if (env != nullptr) {
        char *end = nullptr;
        const long parsed = std::strtol(env, &end, 10);
        if (end != env) {
            if (parsed <= 0) {
                mode = 0;
            } else if (parsed >= 2) {
                mode = 2;
            } else {
                mode = static_cast<int32_t>(parsed);
            }
        }
    }
    gFallbackMode.store(mode, std::memory_order_relaxed);
    return mode;
}

int32_t CurrentRequestedMode(HhmclFgBridgeBlock **bridgeOut) {
    HhmclFgBridgeBlock *bridge = GetBridge();
    *bridgeOut = bridge;
    if (bridge != nullptr) {
        return bridge->requestedMode.load(std::memory_order_relaxed);
    }
    return ReadFallbackMode();
}

bool HasRequiredGlesFunctions() {
    return GLES.glGetIntegerv != nullptr && GLES.glGetBooleanv != nullptr &&
           GLES.glIsEnabled != nullptr && GLES.glColorMask != nullptr &&
           GLES.glActiveTexture != nullptr && GLES.glBindSampler != nullptr &&
           GLES.glBindVertexArray != nullptr && GLES.glUseProgram != nullptr &&
           GLES.glGenTextures != nullptr && GLES.glDeleteTextures != nullptr &&
           GLES.glBindTexture != nullptr && GLES.glTexImage2D != nullptr &&
           GLES.glTexParameteri != nullptr && GLES.glGenFramebuffers != nullptr &&
           GLES.glDeleteFramebuffers != nullptr && GLES.glBindFramebuffer != nullptr &&
           GLES.glFramebufferTexture2D != nullptr && GLES.glCheckFramebufferStatus != nullptr &&
           GLES.glBlitFramebuffer != nullptr && GLES.glClearDepthf != nullptr &&
           GLES.glClearStencil != nullptr && GLES.glDepthMask != nullptr &&
           GLES.glStencilMask != nullptr && GLES.glDisable != nullptr &&
           GLES.glEnable != nullptr && GLES.glBindBuffer != nullptr &&
           GLES.glViewport != nullptr;
}

bool LoadFrameGenApiLocked() {
    if (gApi.attempted) {
        return gApi.loaded;
    }
    gApi.attempted = true;
    const char *firstName = "libframegeneration.so";
    const char *secondName = "libframegeneration.z.so";
    void *library = dlopen(firstName, RTLD_LAZY);
    if (library == nullptr) {
        const char *firstError = dlerror();
        LOG_W_FORCE("[MG-OhosFG] dlopen %s failed: %s", firstName,
                    firstError != nullptr ? firstError : "unknown");
        library = dlopen(secondName, RTLD_LAZY);
        if (library == nullptr) {
            const char *secondError = dlerror();
            LOG_W_FORCE("[MG-OhosFG] dlopen %s failed: %s", secondName,
                        secondError != nullptr ? secondError : "unknown");
            return false;
        }
    }

    gApi.createContext = reinterpret_cast<FgCreateContextFn>(
        dlsym(library, "HMS_FG_CreateContext_GLES"));
    gApi.setAlgorithmMode = reinterpret_cast<FgSetAlgorithmModeFn>(
        dlsym(library, "HMS_FG_SetAlgorithmMode_GLES"));
    gApi.setResolution = reinterpret_cast<FgSetResolutionFn>(
        dlsym(library, "HMS_FG_SetResolution_GLES"));
    gApi.setImageFormat = reinterpret_cast<FgSetImageFormatFn>(
        dlsym(library, "HMS_FG_SetImageFormat_GLES"));
    gApi.setCvvZSemantic = reinterpret_cast<FgSetCvvZSemanticFn>(
        dlsym(library, "HMS_FG_SetCvvZSemantic_GLES"));
    gApi.activate = reinterpret_cast<FgActivateFn>(
        dlsym(library, "HMS_FG_Activate_GLES"));
    gApi.dispatch = reinterpret_cast<FgDispatchFn>(
        dlsym(library, "HMS_FG_Dispatch_GLES"));
    gApi.destroyContext = reinterpret_cast<FgDestroyContextFn>(
        dlsym(library, "HMS_FG_DestroyContext_GLES"));

    const bool complete = gApi.createContext != nullptr && gApi.setAlgorithmMode != nullptr &&
                          gApi.setResolution != nullptr && gApi.setImageFormat != nullptr &&
                          gApi.setCvvZSemantic != nullptr && gApi.activate != nullptr &&
                          gApi.dispatch != nullptr && gApi.destroyContext != nullptr;
    if (!complete) {
        LOG_W_FORCE("[MG-OhosFG] libframegeneration symbols incomplete (create=%d mode=%d res=%d fmt=%d z=%d activate=%d dispatch=%d destroy=%d)",
                    gApi.createContext != nullptr, gApi.setAlgorithmMode != nullptr,
                    gApi.setResolution != nullptr, gApi.setImageFormat != nullptr,
                    gApi.setCvvZSemantic != nullptr, gApi.activate != nullptr,
                    gApi.dispatch != nullptr, gApi.destroyContext != nullptr);
        return false;
    }
    gApi.library = library;
    gApi.loaded = true;
    return true;
}

void CleanupResourcesLocked() {
    if (gResources.context != nullptr && gApi.destroyContext != nullptr) {
        gApi.destroyContext(&gResources.context);
        gResources.context = nullptr;
    }
    if (GLES.glDeleteFramebuffers != nullptr) {
        if (gResources.inputColorFbo != 0) {
            GLES.glDeleteFramebuffers(1, &gResources.inputColorFbo);
        }
        if (gResources.outputColorFbo != 0) {
            GLES.glDeleteFramebuffers(1, &gResources.outputColorFbo);
        }
        if (gResources.fallbackDepthFbo != 0) {
            GLES.glDeleteFramebuffers(1, &gResources.fallbackDepthFbo);
        }
    }
    if (GLES.glDeleteTextures != nullptr) {
        if (gResources.inputColorTex != 0) {
            GLES.glDeleteTextures(1, &gResources.inputColorTex);
        }
        if (gResources.outputColorTex != 0) {
            GLES.glDeleteTextures(1, &gResources.outputColorTex);
        }
        if (gResources.fallbackDepthTex != 0) {
            GLES.glDeleteTextures(1, &gResources.fallbackDepthTex);
        }
    }
    gResources.inputColorFbo = 0;
    gResources.outputColorFbo = 0;
    gResources.fallbackDepthFbo = 0;
    gResources.inputColorTex = 0;
    gResources.outputColorTex = 0;
    gResources.fallbackDepthTex = 0;
    gResources.context = nullptr;
    gResources.width = 0;
    gResources.height = 0;
    gResources.mode = 0;
    gHasResources.store(false, std::memory_order_release);
}

GLuint CreateColorTexture(int32_t width, int32_t height) {
    GLuint texture = 0;
    GLES.glGenTextures(1, &texture);
    if (texture == 0) {
        return 0;
    }
    GLES.glActiveTexture(GL_TEXTURE0);
    GLES.glBindTexture(GL_TEXTURE_2D, texture);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    GLES.glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0,
                      GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    return texture;
}

GLuint CreateDepthTexture(int32_t width, int32_t height) {
    GLuint texture = 0;
    GLES.glGenTextures(1, &texture);
    if (texture == 0) {
        return 0;
    }
    GLES.glActiveTexture(GL_TEXTURE0);
    GLES.glBindTexture(GL_TEXTURE_2D, texture);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    GLES.glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    GLES.glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH24_STENCIL8, width, height, 0,
                      GL_DEPTH_STENCIL, GL_UNSIGNED_INT_24_8, nullptr);
    return texture;
}

GLuint CreateColorFramebuffer(GLuint texture) {
    GLuint fbo = 0;
    GLES.glGenFramebuffers(1, &fbo);
    if (fbo == 0) {
        return 0;
    }
    GLES.glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    GLES.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                                GL_TEXTURE_2D, texture, 0);
    if (GLES.glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        GLES.glDeleteFramebuffers(1, &fbo);
        return 0;
    }
    return fbo;
}

GLuint CreateDepthFramebuffer(GLuint texture) {
    GLuint fbo = 0;
    GLES.glGenFramebuffers(1, &fbo);
    if (fbo == 0) {
        return 0;
    }
    GLES.glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    GLES.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                GL_TEXTURE_2D, texture, 0);
    if (GLES.glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
        GLES.glDeleteFramebuffers(1, &fbo);
        return 0;
    }
    GLES.glDisable(GL_SCISSOR_TEST);
    GLES.glDepthMask(GL_TRUE);
    GLES.glStencilMask(0xFF);
    GLES.glClearDepthf(0.5f);
    GLES.glClearStencil(0);
    GLES.glClear(GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
    return fbo;
}

// Returns 0 on success or a positive FrameGeneration error code / negative
// local setup error. The caller owns error reporting and active-state update.
int32_t EnsureResourcesLocked(int32_t mode, int32_t width, int32_t height) {
    if (gResources.context != nullptr && gResources.width == width &&
        gResources.height == height && gResources.mode == mode) {
        return kFgSuccess;
    }
    CleanupResourcesLocked();
    if (!LoadFrameGenApiLocked()) {
        return kErrMissingSymbols;
    }
    if (!HasRequiredGlesFunctions()) {
        return kErrGlUnavailable;
    }

    const GLuint inputTex = CreateColorTexture(width, height);
    const GLuint outputTex = CreateColorTexture(width, height);
    const GLuint depthTex = CreateDepthTexture(width, height);
    if (inputTex == 0 || outputTex == 0 || depthTex == 0) {
        if (inputTex != 0) {
            GLES.glDeleteTextures(1, &inputTex);
        }
        if (outputTex != 0) {
            GLES.glDeleteTextures(1, &outputTex);
        }
        if (depthTex != 0) {
            GLES.glDeleteTextures(1, &depthTex);
        }
        return kErrTexture;
    }
    const GLuint inputFbo = CreateColorFramebuffer(inputTex);
    const GLuint outputFbo = CreateColorFramebuffer(outputTex);
    const GLuint depthFbo = CreateDepthFramebuffer(depthTex);
    if (inputFbo == 0 || outputFbo == 0 || depthFbo == 0) {
        GLuint deletedFbos[3] = {inputFbo, outputFbo, depthFbo};
        for (int i = 0; i < 3; ++i) {
            if (deletedFbos[i] != 0) {
                GLES.glDeleteFramebuffers(1, &deletedFbos[i]);
            }
        }
        GLuint deletedTexs[3] = {inputTex, outputTex, depthTex};
        GLES.glDeleteTextures(3, deletedTexs);
        return kErrFramebuffer;
    }

    gResources.inputColorTex = inputTex;
    gResources.outputColorTex = outputTex;
    gResources.fallbackDepthTex = depthTex;
    gResources.inputColorFbo = inputFbo;
    gResources.outputColorFbo = outputFbo;
    gResources.fallbackDepthFbo = depthFbo;
    gResources.width = width;
    gResources.height = height;
    gResources.mode = mode;

    void *context = gApi.createContext();
    if (context == nullptr) {
        CleanupResourcesLocked();
        return kErrCreateContext;
    }
    FG_AlgorithmModeInfo modeInfo{};
    modeInfo.predictionMode = (mode == 2) ? kFgPredictionExtrapolation
                                          : kFgPredictionInterpolation;
    modeInfo.meMode = kFgMeBasic;
    int32_t rc = gApi.setAlgorithmMode(context, &modeInfo);
    if (rc != kFgSuccess) {
        gApi.destroyContext(&context);
        CleanupResourcesLocked();
        return rc;
    }
    FG_ResolutionInfo resolution{};
    resolution.inputColorResolution.width = static_cast<uint32_t>(width);
    resolution.inputColorResolution.height = static_cast<uint32_t>(height);
    resolution.inputDepthStencilResolution.width = static_cast<uint32_t>(width);
    resolution.inputDepthStencilResolution.height = static_cast<uint32_t>(height);
    resolution.outputColorResolution.width = static_cast<uint32_t>(width);
    resolution.outputColorResolution.height = static_cast<uint32_t>(height);
    rc = gApi.setResolution(context, &resolution);
    if (rc != kFgSuccess) {
        gApi.destroyContext(&context);
        CleanupResourcesLocked();
        return rc;
    }
    rc = gApi.setImageFormat(context, kFgImageFormatRgba8);
    if (rc != kFgSuccess) {
        gApi.destroyContext(&context);
        CleanupResourcesLocked();
        return rc;
    }
    rc = gApi.setCvvZSemantic(context, kFgCvvMinusOneToOneForwardZ);
    if (rc != kFgSuccess) {
        gApi.destroyContext(&context);
        CleanupResourcesLocked();
        return rc;
    }
    rc = gApi.activate(context);
    if (rc != kFgSuccess) {
        gApi.destroyContext(&context);
        CleanupResourcesLocked();
        return rc;
    }
    gResources.context = context;
    gHasResources.store(true, std::memory_order_release);
    gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
    return kFgSuccess;
}

void BindFboPair(GLuint readFbo, GLuint drawFbo) {
    GLES.glBindFramebuffer(GL_READ_FRAMEBUFFER, readFbo);
    GLES.glBindFramebuffer(GL_DRAW_FRAMEBUFFER, drawFbo);
}

void BlitColor(GLuint readFbo, GLuint drawFbo, int32_t width, int32_t height) {
    BindFboPair(readFbo, drawFbo);
    GLES.glBlitFramebuffer(0, 0, width, height, 0, 0, width, height,
                           GL_COLOR_BUFFER_BIT, GL_NEAREST);
}

void PrepareBlitState() {
    GLES.glDisable(GL_SCISSOR_TEST);
    GLES.glDisable(GL_RASTERIZER_DISCARD);
    GLES.glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
}

void FillDispatchedMatrices(HhmclFgBridgeBlock *bridge, FG_DispatchDescription_GLES &desc,
                            uint32_t fallbackDepthTex) {
    FillIdentity(desc.viewProj.data);
    FillIdentity(desc.invViewProj.data);
    desc.inputDepthStencil = fallbackDepthTex;
    const bool bridgeHasCamera = bridge != nullptr &&
                                 bridge->hasCamera.load(std::memory_order_relaxed) != 0;
    std::lock_guard<std::mutex> lock(gCameraMutex);
    if (!gCameraSubmitted || (bridge != nullptr && !bridgeHasCamera)) {
        return;
    }
    std::memcpy(desc.viewProj.data, gCameraViewProj, sizeof(desc.viewProj.data));
    std::memcpy(desc.invViewProj.data, gCameraInvViewProj, sizeof(desc.invViewProj.data));
    if (gCameraDepthTex != 0) {
        desc.inputDepthStencil = gCameraDepthTex;
    }
}

void RecordFatalFailureLocked(int32_t mode, int32_t code, const char *stage,
                              HhmclFgBridgeBlock *bridge) {
    const int32_t streak = gConsecutiveFatalErrors.fetch_add(1, std::memory_order_relaxed) + 1;
    if (bridge != nullptr) {
        bridge->lastError.store(code, std::memory_order_relaxed);
    }
    LOG_W_FORCE("[MG-OhosFG] %s failed: code=%d (%d/5)", stage, code,
                streak);
    if (streak >= 5) {
        LOG_W_FORCE("[MG-OhosFG] auto-disable after 5 consecutive fatal errors (mode=%d)", mode);
        CleanupResourcesLocked();
        gFatalMode.store(mode, std::memory_order_release);
        if (bridge != nullptr) {
            bridge->active.store(0, std::memory_order_relaxed);
            bridge->activeMode.store(0, std::memory_order_relaxed);
        }
    }
}

EGLBoolean PresentOrdinary(EGLDisplay dpy, EGLSurface surface, SwapBuffersFn swapFn,
                           OpaqueAlphaFn opaqueAlphaFn, bool opaqueAlreadyApplied) {
    if (!opaqueAlreadyApplied && opaqueAlphaFn != nullptr) {
        opaqueAlphaFn(dpy, surface);
    }
    return swapFn != nullptr ? swapFn(dpy, surface) : EGL_FALSE;
}

} // namespace

bool isEnabled() {
    HhmclFgBridgeBlock *bridge = nullptr;
    const int32_t mode = CurrentRequestedMode(&bridge);
    if (mode == 0) {
        gFatalMode.store(-1, std::memory_order_release);
        gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
        gLastRequestedMode.store(0, std::memory_order_relaxed);
        return gHasResources.load(std::memory_order_acquire);
    }
    return gFatalMode.load(std::memory_order_acquire) != mode;
}

void recordRealFrame(bool generatedPredictedFrame) {
    HhmclFgBridgeBlock *bridge = GetBridge();
    if (bridge == nullptr) {
        return;
    }
    const int64_t nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
    std::lock_guard<std::mutex> lock(gFrameRateMutex);
    const uint64_t realTotal =
        bridge->realFrames.fetch_add(1, std::memory_order_relaxed) + 1;
    uint64_t generatedTotal = bridge->generatedFrames.load(std::memory_order_relaxed);
    if (generatedPredictedFrame) {
        generatedTotal =
            bridge->generatedFrames.fetch_add(1, std::memory_order_relaxed) + 1;
    }
    bridge->lastPresentSteadyMs.store(nowMs, std::memory_order_relaxed);

    if (!gFrameRateStarted || realTotal < gFrameRateLastReal ||
        generatedTotal < gFrameRateLastGenerated) {
        gFrameRateStarted = true;
        gFrameRateWindowStartMs = nowMs;
        gFrameRateLastReal = realTotal;
        gFrameRateLastGenerated = generatedTotal;
        bridge->nativeFps.store(0, std::memory_order_relaxed);
        bridge->outputFps.store(0, std::memory_order_relaxed);
        return;
    }

    const int64_t elapsedMs = nowMs - gFrameRateWindowStartMs;
    if (elapsedMs >= kFrameRateWindowMs) {
        const uint64_t deltaReal = realTotal - gFrameRateLastReal;
        const uint64_t deltaGenerated = generatedTotal - gFrameRateLastGenerated;
        if (elapsedMs > 0) {
            const double nativeRate = static_cast<double>(deltaReal) * 1000.0 /
                                      static_cast<double>(elapsedMs);
            const double outputRate = static_cast<double>(deltaReal + deltaGenerated) * 1000.0 /
                                      static_cast<double>(elapsedMs);
            bridge->nativeFps.store(
                static_cast<uint32_t>(std::llround(nativeRate)), std::memory_order_relaxed);
            bridge->outputFps.store(
                static_cast<uint32_t>(std::llround(outputRate)), std::memory_order_relaxed);
        }
        gFrameRateWindowStartMs = nowMs;
        gFrameRateLastReal = realTotal;
        gFrameRateLastGenerated = generatedTotal;
    }
}

EGLBoolean presentWithFrameGen(EGLDisplay dpy, EGLSurface surface,
                               SwapBuffersFn swapFn, OpaqueAlphaFn opaqueAlphaFn) {
    if (swapFn == nullptr) {
        return EGL_FALSE;
    }
    HhmclFgBridgeBlock *bridge = nullptr;
    const int32_t requestedMode = CurrentRequestedMode(&bridge);
    EGLint surfaceWidth = 0;
    EGLint surfaceHeight = 0;
    LOAD_EGL(eglQuerySurface)
    if (egl_eglQuerySurface != nullptr && dpy != EGL_NO_DISPLAY && surface != EGL_NO_SURFACE) {
        egl_eglQuerySurface(dpy, surface, EGL_WIDTH, &surfaceWidth);
        egl_eglQuerySurface(dpy, surface, EGL_HEIGHT, &surfaceHeight);
    }
    const int32_t width = surfaceWidth;
    const int32_t height = surfaceHeight;
    if (bridge != nullptr) {
        bridge->width.store(width > 0 ? static_cast<uint32_t>(width) : 0u,
                            std::memory_order_relaxed);
        bridge->height.store(height > 0 ? static_cast<uint32_t>(height) : 0u,
                             std::memory_order_relaxed);
    }

    std::lock_guard<std::mutex> presentLock(gPresentMutex);
    const int32_t previousRequestedMode = gLastRequestedMode.exchange(requestedMode);
    if (previousRequestedMode != requestedMode) {
        gFatalMode.store(-1, std::memory_order_release);
        gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
    }

    if (requestedMode == 0 || width < 64 || height < 64 ||
        dpy == EGL_NO_DISPLAY || surface == EGL_NO_SURFACE) {
        GlStateGuard guard;
        CleanupResourcesLocked();
        if (bridge != nullptr) {
            bridge->active.store(0, std::memory_order_relaxed);
            bridge->activeMode.store(0, std::memory_order_relaxed);
            bridge->lastError.store(0, std::memory_order_relaxed);
        }
        const EGLBoolean result = PresentOrdinary(dpy, surface, swapFn, opaqueAlphaFn, false);
        recordRealFrame(false);
        return result;
    }

    GlStateGuard guard;
    PrepareBlitState();
    const int32_t setupResult = EnsureResourcesLocked(requestedMode, width, height);
    if (setupResult != kFgSuccess) {
        if (bridge != nullptr) {
            bridge->active.store(0, std::memory_order_relaxed);
            bridge->activeMode.store(0, std::memory_order_relaxed);
        }
        RecordFatalFailureLocked(requestedMode, setupResult, "setup", bridge);
        BindFboPair(0, 0);
        const EGLBoolean result = PresentOrdinary(dpy, surface, swapFn, opaqueAlphaFn, false);
        recordRealFrame(false);
        return result;
    }
    if (bridge != nullptr) {
        bridge->activeMode.store(requestedMode, std::memory_order_relaxed);
        bridge->active.store(1, std::memory_order_relaxed);
        bridge->lastError.store(0, std::memory_order_relaxed);
    }

    FG_DispatchDescription_GLES desc{};
    desc.inputColor = gResources.inputColorTex;
    desc.outputColor = gResources.outputColorTex;
    FillDispatchedMatrices(bridge, desc, gResources.fallbackDepthTex);

    if (requestedMode == 2) {
        PrepareBlitState();
        BindFboPair(0, 0);
        if (opaqueAlphaFn != nullptr) {
            opaqueAlphaFn(dpy, surface);
        }
        BlitColor(0, gResources.inputColorFbo, width, height);
        BindFboPair(0, 0);
        const EGLBoolean realResult = swapFn(dpy, surface);
        const int32_t rc = gApi.dispatch(gResources.context, &desc);
        if (bridge != nullptr) {
            bridge->lastError.store(rc, std::memory_order_relaxed);
        }
        if (rc == kFgSuccess) {
            gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
            PrepareBlitState();
            BindFboPair(gResources.outputColorFbo, 0);
            GLES.glBlitFramebuffer(0, 0, width, height, 0, 0, width, height,
                                   GL_COLOR_BUFFER_BIT, GL_NEAREST);
            if (opaqueAlphaFn != nullptr) {
                opaqueAlphaFn(dpy, surface);
            }
            const EGLBoolean predictedResult = swapFn(dpy, surface);
            recordRealFrame(true);
            return predictedResult;
        }
        if (rc == kFgCollectingPreviousFrames) {
            gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
            recordRealFrame(false);
            return realResult;
        }
        RecordFatalFailureLocked(requestedMode, rc, "dispatch(extrapolation)", bridge);
        recordRealFrame(false);
        return realResult;
    }

    PrepareBlitState();
    BindFboPair(0, 0);
    if (opaqueAlphaFn != nullptr) {
        opaqueAlphaFn(dpy, surface);
    }
    BlitColor(0, gResources.inputColorFbo, width, height);
    const int32_t rc = gApi.dispatch(gResources.context, &desc);
    if (bridge != nullptr) {
        bridge->lastError.store(rc, std::memory_order_relaxed);
    }
    if (rc == kFgSuccess) {
        gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
        PrepareBlitState();
        BlitColor(gResources.outputColorFbo, 0, width, height);
        if (opaqueAlphaFn != nullptr) {
            opaqueAlphaFn(dpy, surface);
        }
        swapFn(dpy, surface);
        BlitColor(gResources.inputColorFbo, 0, width, height);
        if (opaqueAlphaFn != nullptr) {
            opaqueAlphaFn(dpy, surface);
        }
        const EGLBoolean realResult = swapFn(dpy, surface);
        recordRealFrame(true);
        return realResult;
    }
    if (rc == kFgCollectingPreviousFrames) {
        gConsecutiveFatalErrors.store(0, std::memory_order_relaxed);
        BindFboPair(0, 0);
        const EGLBoolean result = swapFn(dpy, surface);
        recordRealFrame(false);
        return result;
    }
    RecordFatalFailureLocked(requestedMode, rc, "dispatch(interpolation)", bridge);
    BindFboPair(0, 0);
    const EGLBoolean result = PresentOrdinary(dpy, surface, swapFn, opaqueAlphaFn, true);
    recordRealFrame(false);
    return result;
}

extern "C" void mg_ohos_fg_submit_camera(const float viewProj[16],
                                         const float invViewProj[16],
                                         uint32_t depthTex) {
    {
        std::lock_guard<std::mutex> lock(gCameraMutex);
        if (viewProj != nullptr && invViewProj != nullptr) {
            std::memcpy(gCameraViewProj, viewProj, sizeof(gCameraViewProj));
            std::memcpy(gCameraInvViewProj, invViewProj, sizeof(gCameraInvViewProj));
            gCameraSubmitted = true;
        }
        gCameraDepthTex = depthTex;
    }
    HhmclFgBridgeBlock *bridge = GetBridge();
    if (bridge != nullptr) {
        bridge->hasCamera.store((viewProj != nullptr && invViewProj != nullptr) ? 1 : 0,
                                std::memory_order_relaxed);
    }
}

} // namespace ohos_fg

#else

namespace ohos_fg {

bool isEnabled() {
    return false;
}

void recordRealFrame(bool generatedPredictedFrame) {
    (void)generatedPredictedFrame;
}

EGLBoolean presentWithFrameGen(EGLDisplay dpy, EGLSurface surface,
                               SwapBuffersFn swapFn, OpaqueAlphaFn opaqueAlphaFn) {
    if (opaqueAlphaFn != nullptr) {
        opaqueAlphaFn(dpy, surface);
    }
    return swapFn != nullptr ? swapFn(dpy, surface) : EGL_FALSE;
}

extern "C" void mg_ohos_fg_submit_camera(const float viewProj[16],
                                         const float invViewProj[16],
                                         uint32_t depthTex) {
    (void)viewProj;
    (void)invViewProj;
    (void)depthTex;
}

} // namespace ohos_fg

#endif // MG_PLATFORM_OHOS
