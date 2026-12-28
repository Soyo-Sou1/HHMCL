#include "xcomponent_bridge.h"

#include "ace/xcomponent/native_interface_xcomponent.h"
#include "amcl_native_window_lease_broker_abi.h"
#include "hilog/log.h"

#include <native_buffer/native_buffer.h>
#include <native_window/external_window.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <mutex>
#include <shared_mutex>
#include <sstream>
#include <string>
#include <unordered_map>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLSurface"

namespace hmcl_runtime {

namespace {

std::mutex gSurfaceMutex;
std::shared_mutex gInputPublicationMutex;

// Publication snapshot. OHNativeWindow* is kept alive by gPublicationReferenceHeld.
void *gNativeWindow = nullptr;
bool gPublicationReferenceHeld = false;
uint64_t gSurfaceWidth = 0;
uint64_t gSurfaceHeight = 0;
uint64_t gPhysicalWidth = 0;
uint64_t gPhysicalHeight = 0;
double gResolutionScale = 1.0;
bool gSurfaceReady = false;
uint64_t gGeneration = 0;
uint64_t gResourceEpoch = 0;
uint64_t gGeometryEpoch = 0;
uint64_t gObjectEpoch = 0;
AmclNativeWindowPublicationState gPublicationState =
    AMCL_NATIVE_WINDOW_PUBLICATION_UNPUBLISHED;

// Lock-free publication peek pair. generation is always stored before state.
std::atomic<uint64_t> gPeekGeneration{0};
std::atomic<uint32_t> gPeekState{AMCL_NATIVE_WINDOW_PUBLICATION_UNPUBLISHED};
std::atomic<uint32_t> gPeekInputForeground{0};

// Explicit references granted to consumer leases (pointer -> lease count).
std::unordered_map<void *, uint32_t> gLeaseCounts;

// Single exclusive presentation owner. Tokens are opaque non-zero uintegers.
uint64_t gNextPresentationToken = 0;
uint64_t gPresentationToken = 0;
void *gPresentationWindow = nullptr;
uint64_t gPresentationGeneration = 0;
uint32_t gPresentationApi = 0;
uint64_t gPresentationObjectEpoch = 0;

// SDL text input demand: a non-zero monotonic identity means active.
uint64_t gTextInputDemandSerial = 0;
uint64_t gTextInputDemandGeneration = 0;
uint32_t gTextInputDemandWindowId = 0;
std::atomic<uint64_t> gTextInputDemandIdentity{0};

std::mutex gInputMutex;
std::deque<GameInputEvent> gInputQueue;
constexpr size_t kMaxInputQueueSize = 512;

int64_t NowMs() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
}

void OnSurfaceCreatedCB(OH_NativeXComponent *component, void *window) {
    XComponentBridge::Instance().OnSurfaceCreated(component, window);
}

void OnSurfaceChangedCB(OH_NativeXComponent *component, void *window) {
    XComponentBridge::Instance().OnSurfaceChanged(component, window);
}

void OnSurfaceDestroyedCB(OH_NativeXComponent *component, void *window) {
    XComponentBridge::Instance().OnSurfaceDestroyed(component, window);
}

void DispatchTouchEventCB(OH_NativeXComponent * /*component*/, void * /*window*/) {
    // ArkUI overlay handles fine-grained touch/camera/virtual-button routing and forwards
    // normalized mouse/key events via NAPI into PushKeyEvent / PushMouseMotion / PushMouseButton.
}

OH_NativeXComponent_Callback gXComponentCallback = {
    OnSurfaceCreatedCB,
    OnSurfaceChangedCB,
    OnSurfaceDestroyedCB,
    DispatchTouchEventCB
};

void AdvanceGenerationLocked() {
    ++gGeneration;
    if (gGeneration == 0) {
        gGeneration = 1;
    }
}

void WithdrawTextInputDemandLocked() {
    gTextInputDemandIdentity.store(0, std::memory_order_release);
    gTextInputDemandGeneration = 0;
    gTextInputDemandWindowId = 0;
}

void StorePeekLocked() {
    gPeekGeneration.store(gGeneration, std::memory_order_release);
    gPeekState.store(static_cast<uint32_t>(gPublicationState), std::memory_order_release);
    gPeekInputForeground.store(gSurfaceReady ? 1u : 0u, std::memory_order_release);
}

void UpdateWindowSizeEnv(uint64_t width, uint64_t height) {
    const std::string widthText = std::to_string(width);
    const std::string heightText = std::to_string(height);
    setenv("AMCL_WINDOW_WIDTH", widthText.c_str(), 1);
    setenv("AMCL_WINDOW_HEIGHT", heightText.c_str(), 1);
}

uint64_t ComputeScaledRenderDimension(uint64_t physical, uint64_t minimum, double scale) {
    if (physical == 0) {
        return 0;
    }
    const long rounded = std::lround(static_cast<double>(physical) * scale);
    uint64_t even = rounded > 0 ? static_cast<uint64_t>(rounded) : 0;
    even &= ~1ULL;
    if (even < minimum) {
        even = minimum;
    }
    return even;
}

// Caller holds gSurfaceMutex.
int32_t ApplyNativeBufferGeometryLocked() {
    if (gNativeWindow == nullptr || gSurfaceWidth == 0 || gSurfaceHeight == 0) {
        return 0;
    }
    OHNativeWindow *nw = reinterpret_cast<OHNativeWindow *>(gNativeWindow);
    OH_NativeBuffer_ColorSpace prevCs = OH_COLORSPACE_NONE;
    const int32_t getCsRet = OH_NativeWindow_GetColorSpace(nw, &prevCs);
    const int32_t setCsRet = OH_NativeWindow_SetColorSpace(nw, OH_COLORSPACE_SRGB_FULL);
    static void *sLastColorSpaceLoggedWindow = nullptr;
    if (sLastColorSpaceLoggedWindow != gNativeWindow) {
        sLastColorSpaceLoggedWindow = gNativeWindow;
        AppendGameLogLine("[HHMCL/Surface] NativeWindow ColorSpace: prev=" +
                          std::to_string(static_cast<int>(prevCs)) + " (getRet=" +
                          std::to_string(getCsRet) + ") -> OH_COLORSPACE_SRGB_FULL (setRet=" +
                          std::to_string(setCsRet) + ")");
    }
    return OH_NativeWindow_NativeWindowHandleOpt(
        nw, SET_BUFFER_GEOMETRY,
        static_cast<int32_t>(gSurfaceWidth), static_cast<int32_t>(gSurfaceHeight));
}

// Caller has taken both gInputPublicationMutex (unique) and gSurfaceMutex.
// Always takes a fresh publication reference before retiring the previous one.
bool CommitNewWindowLocked(void *window, uint64_t width, uint64_t height) {
    if (window != nullptr) {
        const int32_t refResult = OH_NativeWindow_NativeObjectReference(window);
        if (refResult != 0) {
            std::ostringstream oss;
            oss << "[HHMCL/Surface] NativeObjectReference 失败: " << refResult;
            AppendGameLogLine(oss.str());
            return false;
        }
    }
    if (gPublicationReferenceHeld && gNativeWindow != nullptr) {
        const int32_t oldRefResult = OH_NativeWindow_NativeObjectUnreference(gNativeWindow);
        if (oldRefResult != 0) {
            AppendGameLogLine("[HHMCL/WARN] 旧 OHNativeWindow Unreference 返回 " +
                              std::to_string(oldRefResult));
        }
    }

    gNativeWindow = window;
    gPublicationReferenceHeld = window != nullptr;
    gPhysicalWidth = window != nullptr ? width : 0;
    gPhysicalHeight = window != nullptr ? height : 0;
    gSurfaceWidth = window != nullptr
        ? ComputeScaledRenderDimension(gPhysicalWidth, 320, gResolutionScale) : 0;
    gSurfaceHeight = window != nullptr
        ? ComputeScaledRenderDimension(gPhysicalHeight, 240, gResolutionScale) : 0;
    AdvanceGenerationLocked();
    gResourceEpoch = gGeneration;
    gGeometryEpoch = gGeneration;
    gObjectEpoch = gGeneration;
    gSurfaceReady = window != nullptr && gSurfaceWidth > 0 && gSurfaceHeight > 0;
    gPublicationState = window == nullptr
        ? AMCL_NATIVE_WINDOW_PUBLICATION_CLEARED
        : (gSurfaceReady ? AMCL_NATIVE_WINDOW_PUBLICATION_READY
                         : AMCL_NATIVE_WINDOW_PUBLICATION_SUSPENDED);
    WithdrawTextInputDemandLocked();
    if (gSurfaceReady) {
        (void)ApplyNativeBufferGeometryLocked();
    }
    StorePeekLocked();
    UpdateWindowSizeEnv(gSurfaceWidth, gSurfaceHeight);
    return true;
}

// Returns false when the new window could not be referenced or no state changed.
bool ApplySurfaceEvent(void *window, uint64_t width, uint64_t height, bool created) {
    std::unique_lock<std::shared_mutex> inputLock(gInputPublicationMutex);
    std::lock_guard<std::mutex> stateLock(gSurfaceMutex);

    const bool sameWindow =
        window != nullptr && gNativeWindow == window && gPublicationReferenceHeld;
    if (sameWindow && !created) {
        const bool wasReady = gSurfaceReady;
        gPhysicalWidth = width;
        gPhysicalHeight = height;
        gSurfaceWidth = ComputeScaledRenderDimension(width, 320, gResolutionScale);
        gSurfaceHeight = ComputeScaledRenderDimension(height, 240, gResolutionScale);
        AdvanceGenerationLocked();
        gGeometryEpoch = gGeneration;
        gSurfaceReady = window != nullptr && gSurfaceWidth > 0 && gSurfaceHeight > 0;
        // A zero-area suspend/resume invalidates GPU resource continuity; a
        // live-to-live resize only changes geometryEpoch.
        if (!(wasReady && gSurfaceReady)) {
            gResourceEpoch = gGeneration;
        }
        gPublicationState = gSurfaceReady ? AMCL_NATIVE_WINDOW_PUBLICATION_READY
                                          : AMCL_NATIVE_WINDOW_PUBLICATION_SUSPENDED;
        WithdrawTextInputDemandLocked();
        if (gSurfaceReady) {
            (void)ApplyNativeBufferGeometryLocked();
        }
        StorePeekLocked();
        UpdateWindowSizeEnv(gSurfaceWidth, gSurfaceHeight);
        return true;
    }

    return CommitNewWindowLocked(window, width, height);
}

bool ClearSurfaceEvent(void *window) {
    std::unique_lock<std::shared_mutex> inputLock(gInputPublicationMutex);
    std::lock_guard<std::mutex> stateLock(gSurfaceMutex);
    if (gNativeWindow == nullptr) {
        return false;
    }
    if (window != nullptr && window != gNativeWindow) {
        // A late destroy callback for an already-retired surface must not clear
        // the publication that replaced it.
        return false;
    }
    if (gPublicationReferenceHeld) {
        const int32_t refResult = OH_NativeWindow_NativeObjectUnreference(gNativeWindow);
        if (refResult != 0) {
            AppendGameLogLine("[HHMCL/WARN] OHNativeWindow Unreference 返回 " +
                              std::to_string(refResult));
        }
    }
    gNativeWindow = nullptr;
    gPublicationReferenceHeld = false;
    gPhysicalWidth = 0;
    gPhysicalHeight = 0;
    gSurfaceWidth = 0;
    gSurfaceHeight = 0;
    gSurfaceReady = false;
    AdvanceGenerationLocked();
    gResourceEpoch = gGeneration;
    gGeometryEpoch = gGeneration;
    gObjectEpoch = gGeneration;
    gPublicationState = AMCL_NATIVE_WINDOW_PUBLICATION_CLEARED;
    WithdrawTextInputDemandLocked();
    StorePeekLocked();
    UpdateWindowSizeEnv(0, 0);
    return true;
}

// ---------------------------------------------------------------------------
// Window lease broker ABI v2
// ---------------------------------------------------------------------------

int AcquireLocked(void *retainedNativeWindow, uint64_t retainedGeneration,
                  void **outNativeWindow, int *outWidth, int *outHeight,
                  uint64_t *outGeneration) {
    if (outNativeWindow != nullptr) {
        *outNativeWindow = nullptr;
    }
    if (outWidth != nullptr) {
        *outWidth = 0;
    }
    if (outHeight != nullptr) {
        *outHeight = 0;
    }
    if (outGeneration != nullptr) {
        *outGeneration = gGeneration;
    }
    if (!gSurfaceReady || !gPublicationReferenceHeld || gNativeWindow == nullptr ||
        outNativeWindow == nullptr) {
        return 0;
    }

    const auto leaseIt = gLeaseCounts.find(gNativeWindow);
    int result = 1;
    if (retainedNativeWindow == gNativeWindow &&
        retainedGeneration == gGeneration && leaseIt != gLeaseCounts.end()) {
        // The retained pointer/generation is still the current publication and
        // this process already owns a lease for it. No extra reference is added.
        result = 2;
    } else {
        if (OH_NativeWindow_NativeObjectReference(gNativeWindow) != 0) {
            return 0;
        }
        if (leaseIt == gLeaseCounts.end()) {
            gLeaseCounts.emplace(gNativeWindow, 1u);
        } else {
            ++leaseIt->second;
        }
    }

    *outNativeWindow = gNativeWindow;
    if (outWidth != nullptr) {
        *outWidth = static_cast<int>(gSurfaceWidth);
    }
    if (outHeight != nullptr) {
        *outHeight = static_cast<int>(gSurfaceHeight);
    }
    if (outGeneration != nullptr) {
        *outGeneration = gGeneration;
    }
    if (gSurfaceReady) {
        (void)ApplyNativeBufferGeometryLocked();
    }
    return result;
}

int BrokerAcquire(void *retainedNativeWindow, uint64_t retainedGeneration,
                  void **outNativeWindow, int *outWidth, int *outHeight,
                  uint64_t *outGeneration) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    return AcquireLocked(retainedNativeWindow, retainedGeneration, outNativeWindow,
                         outWidth, outHeight, outGeneration);
}

void BrokerRelease(void *nativeWindow) {
    if (nativeWindow == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    const auto it = gLeaseCounts.find(nativeWindow);
    if (it == gLeaseCounts.end()) {
        return;
    }
    if (--it->second == 0) {
        gLeaseCounts.erase(it);
    }
    const int32_t refResult = OH_NativeWindow_NativeObjectUnreference(nativeWindow);
    if (refResult != 0) {
        AppendGameLogLine("[HHMCL/WARN] 释放租约 OHNativeWindow Unreference 返回 " +
                          std::to_string(refResult));
    }
}

int BrokerBeginInputPublication(int *outWidth, int *outHeight, uint64_t *outGeneration) {
    if (outWidth != nullptr) {
        *outWidth = 0;
    }
    if (outHeight != nullptr) {
        *outHeight = 0;
    }
    if (outGeneration != nullptr) {
        *outGeneration = 0;
    }

    gInputPublicationMutex.lock_shared();
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (!gSurfaceReady) {
        gInputPublicationMutex.unlock_shared();
        return 0;
    }
    if (outWidth != nullptr) {
        *outWidth = static_cast<int>(gSurfaceWidth);
    }
    if (outHeight != nullptr) {
        *outHeight = static_cast<int>(gSurfaceHeight);
    }
    if (outGeneration != nullptr) {
        *outGeneration = gGeneration;
    }
    return 1;
}

void BrokerEndInputPublication(void) {
    gInputPublicationMutex.unlock_shared();
}

uint64_t BrokerPeekGeneration(void) {
    return gPeekGeneration.load(std::memory_order_acquire);
}

AmclNativeWindowPublicationState BrokerPeekState(void) {
    return static_cast<AmclNativeWindowPublicationState>(
        gPeekState.load(std::memory_order_acquire));
}

int BrokerClaimPresentation(void *nativeWindow, uint64_t generation, uint32_t api,
                            uint64_t *outToken) {
    if (outToken != nullptr) {
        *outToken = 0;
    }
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (outToken == nullptr || !gSurfaceReady || gNativeWindow == nullptr ||
        nativeWindow != gNativeWindow || generation != gGeneration ||
        (api != 1u && api != 2u) || gPresentationToken != 0) {
        return 0;
    }
    ++gNextPresentationToken;
    if (gNextPresentationToken == 0) {
        ++gNextPresentationToken;
    }
    gPresentationToken = gNextPresentationToken;
    gPresentationWindow = nativeWindow;
    gPresentationGeneration = generation;
    gPresentationApi = api;
    gPresentationObjectEpoch = gObjectEpoch;
    (void)ApplyNativeBufferGeometryLocked();
    *outToken = gPresentationToken;
    return 1;
}

int BrokerMovePresentation(uint64_t token, void *nativeWindow, uint64_t generation) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (!gSurfaceReady || gNativeWindow == nullptr || nativeWindow != gNativeWindow ||
        generation != gGeneration || token == 0 || token != gPresentationToken) {
        return 0;
    }
    gPresentationWindow = nativeWindow;
    gPresentationGeneration = generation;
    gPresentationObjectEpoch = gObjectEpoch;
    return 1;
}

int BrokerReleasePresentation(uint64_t token) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (token == 0 || token != gPresentationToken) {
        return 0;
    }
    gPresentationToken = 0;
    gPresentationWindow = nullptr;
    gPresentationGeneration = 0;
    gPresentationApi = 0;
    gPresentationObjectEpoch = 0;
    return 1;
}

int BrokerAcquireIdentity(void *retainedNativeWindow, uint64_t retainedGeneration,
                          AmclNativeWindowIdentityV1 *identity) {
    if (identity == nullptr || identity->abiVersion != 1u ||
        identity->structSize < sizeof(AmclNativeWindowIdentityV1)) {
        return 0;
    }
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    identity->resourceEpoch = gResourceEpoch;
    identity->geometryEpoch = gGeometryEpoch;
    return AcquireLocked(retainedNativeWindow, retainedGeneration,
                         &identity->nativeWindow, &identity->width, &identity->height,
                         &identity->generation);
}

int BrokerMovePresentationGeometry(uint64_t token, void *nativeWindow,
                                   uint64_t oldGeneration, uint64_t newGeneration,
                                   uint64_t resourceEpoch) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (!gSurfaceReady || gNativeWindow == nullptr || resourceEpoch == 0 ||
        resourceEpoch != gResourceEpoch || nativeWindow != gNativeWindow ||
        newGeneration != gGeneration || token == 0 || token != gPresentationToken ||
        gPresentationGeneration != oldGeneration) {
        return 0;
    }
    gPresentationWindow = nativeWindow;
    gPresentationGeneration = newGeneration;
    gPresentationObjectEpoch = gObjectEpoch;
    return 1;
}

uint32_t BrokerPeekInputForeground(void) {
    return gPeekInputForeground.load(std::memory_order_acquire);
}

uint32_t BrokerGeometryWorkFlags(void) {
    // No geometry policy client is registered by HHMCL: nothing is pending.
    return 0;
}

int BrokerGeometryCheckpoint(void * /*nativeWindow*/, uint64_t /*generation*/,
                             uint64_t /*presentationToken*/) {
    // No geometry client exists; preserve upstream fail-closed semantics.
    return 0;
}

void BrokerObserveDrawable(void * /*nativeWindow*/, uint64_t /*generation*/,
                           uint64_t /*presentationToken*/, int /*width*/,
                           int /*height*/, uint32_t /*source*/) {
    // Drawable observations are only forwarded to a registered geometry client.
}

int BrokerMatchesPresentationIdentity(void *nativeWindow, uint64_t generation,
                                      uint64_t token, uint64_t resourceEpoch) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    return (gSurfaceReady && gNativeWindow != nullptr && resourceEpoch != 0 &&
            resourceEpoch == gResourceEpoch && gObjectEpoch == gPresentationObjectEpoch &&
            token != 0 && token == gPresentationToken &&
            nativeWindow == gPresentationWindow && nativeWindow == gNativeWindow &&
            generation == gGeneration && gPresentationGeneration == generation)
        ? 1 : 0;
}

int BrokerSetTextInputDemand(void *nativeWindow, uint64_t generation,
                             uint32_t sdlWindowId, uint32_t wanted) {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    if (!gSurfaceReady || gNativeWindow == nullptr || sdlWindowId == 0 ||
        nativeWindow != gNativeWindow || generation != gGeneration) {
        return 0;
    }
    const bool alreadyCurrent =
        gTextInputDemandGeneration == generation &&
        gTextInputDemandWindowId == sdlWindowId &&
        gTextInputDemandIdentity.load(std::memory_order_acquire) != 0;
    if (wanted != 0 && !alreadyCurrent) {
        ++gTextInputDemandSerial;
        if (gTextInputDemandSerial == 0) {
            gTextInputDemandSerial = 1;
        }
        gTextInputDemandGeneration = generation;
        gTextInputDemandWindowId = sdlWindowId;
        gTextInputDemandIdentity.store(gTextInputDemandSerial, std::memory_order_release);
    } else if (wanted == 0 && alreadyCurrent) {
        WithdrawTextInputDemandLocked();
    }
    return 1;
}

uint32_t BrokerPeekTextInputDemand(void) {
    return gTextInputDemandIdentity.load(std::memory_order_acquire) != 0 ? 1u : 0u;
}

uint64_t BrokerTextInputDemandIdentity(void) {
    return gTextInputDemandIdentity.load(std::memory_order_acquire);
}

AmclNativeWindowLeaseBrokerV2 gBroker{};

struct BrokerBootstrap {
    BrokerBootstrap() {
        gBroker.abiVersion = AMCL_NATIVE_WINDOW_LEASE_BROKER_ABI_VERSION;
        gBroker.structSize = static_cast<uint32_t>(sizeof(AmclNativeWindowLeaseBrokerV2));
        gBroker.acquire = &BrokerAcquire;
        gBroker.release = &BrokerRelease;
        gBroker.beginInputPublication = &BrokerBeginInputPublication;
        gBroker.endInputPublication = &BrokerEndInputPublication;
        gBroker.peekGeneration = &BrokerPeekGeneration;
        gBroker.peekState = &BrokerPeekState;
        gBroker.claimPresentation = &BrokerClaimPresentation;
        gBroker.movePresentation = &BrokerMovePresentation;
        gBroker.releasePresentation = &BrokerReleasePresentation;
        gBroker.acquireIdentity = &BrokerAcquireIdentity;
        gBroker.movePresentationGeometry = &BrokerMovePresentationGeometry;
        gBroker.peekInputForeground = &BrokerPeekInputForeground;
        gBroker.geometryWorkFlags = &BrokerGeometryWorkFlags;
        gBroker.geometryCheckpoint = &BrokerGeometryCheckpoint;
        gBroker.observeDrawable = &BrokerObserveDrawable;
        gBroker.matchesPresentationIdentity = &BrokerMatchesPresentationIdentity;
        gBroker.setTextInputDemand = &BrokerSetTextInputDemand;
        gBroker.peekTextInputDemand = &BrokerPeekTextInputDemand;
        gBroker.textInputDemandIdentity = &BrokerTextInputDemandIdentity;
    }
};

BrokerBootstrap gBrokerBootstrap;

// ---------------------------------------------------------------------------
// SDL3 synthetic input bridge
// ---------------------------------------------------------------------------
//
// Function pointers come from LWJGL's own libSDL3 instance through
// org.lwjgl.sdl.SDL.getLibrary().getFunctionAddress(...). They are bound by
// jvm_launcher on the JVM thread before Minecraft.main. All SDL calls are made
// without holding the OpenAL locks, and the original XComponentBridge input
// queue remains populated as a fallback.

struct SdlKeyboardEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint32_t scancode;
    uint32_t key;
    uint16_t mod;
    uint16_t raw;
    uint8_t down;
    uint8_t repeat;
};

struct SdlMouseMotionEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint32_t state;
    float x;
    float y;
    float xrel;
    float yrel;
};

struct SdlMouseButtonEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    uint8_t button;
    uint8_t down;
    uint8_t clicks;
    uint8_t padding;
    float x;
    float y;
};

struct SdlMouseWheelEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t which;
    float x;
    float y;
    uint32_t direction;
    float mouse_x;
    float mouse_y;
    int32_t integer_x;
    int32_t integer_y;
};

struct SdlWindowEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    int32_t data1;
    int32_t data2;
};

struct SdlTextInputEvent {
    uint32_t type;
    uint32_t reserved;
    uint64_t timestamp;
    uint32_t windowID;
    uint32_t padding;
    const char *text;
};

union alignas(8) SdlEvent {
    uint8_t padding[128];
    SdlWindowEvent window;
    SdlKeyboardEvent key;
    SdlMouseMotionEvent motion;
    SdlMouseButtonEvent button;
    SdlMouseWheelEvent wheel;
    SdlTextInputEvent text;
};

static_assert(sizeof(SdlKeyboardEvent) == 40, "SDL_KeyboardEvent ARM64 ABI mismatch");
static_assert(sizeof(SdlMouseMotionEvent) == 48, "SDL_MouseMotionEvent ARM64 ABI mismatch");
static_assert(sizeof(SdlMouseButtonEvent) == 40, "SDL_MouseButtonEvent ARM64 ABI mismatch");
static_assert(sizeof(SdlMouseWheelEvent) == 56, "SDL_MouseWheelEvent ARM64 ABI mismatch");
static_assert(sizeof(SdlTextInputEvent) == 32, "SDL_TextInputEvent ARM64 ABI mismatch");
static_assert(sizeof(SdlEvent) == 128, "SDL_Event must be 128 bytes");

constexpr uint32_t kSdlEventQuit = 0x100u;
constexpr uint32_t kSdlEventWindowResized = 0x206u;
constexpr uint32_t kSdlEventWindowMouseEnter = 0x20Cu;
constexpr uint32_t kSdlEventWindowFocusGained = 0x20Eu;
constexpr uint32_t kSdlEventWindowCloseRequested = 0x210u;
constexpr uint32_t kSdlEventKeyDown = 0x300u;
constexpr uint32_t kSdlEventKeyUp = 0x301u;
constexpr uint32_t kSdlEventTextInput = 0x303u;
constexpr uint32_t kSdlEventMouseMotion = 0x400u;
constexpr uint32_t kSdlEventMouseButtonDown = 0x401u;
constexpr uint32_t kSdlEventMouseButtonUp = 0x402u;
constexpr uint32_t kSdlEventMouseWheel = 0x403u;
constexpr uint32_t kSdlScancodeMask = 0x40000000u;
constexpr uint16_t kSdlModLShift = 0x0001u;
constexpr uint16_t kSdlModRShift = 0x0002u;
constexpr uint16_t kSdlModLCtrl = 0x0040u;
constexpr uint16_t kSdlModRCtrl = 0x0080u;
constexpr uint16_t kSdlModLAlt = 0x0100u;
constexpr uint16_t kSdlModRAlt = 0x0200u;
constexpr uint16_t kSdlModLGui = 0x0400u;
constexpr uint16_t kSdlModRGui = 0x0800u;
constexpr uint32_t kSdlMouseLeftMask = 1u;
constexpr uint32_t kSdlMouseMiddleMask = 2u;
constexpr uint32_t kSdlMouseRightMask = 4u;

using SdlPushEventFn = bool (*)(const SdlEvent *);
using SdlGetWindowsFn = void **(*)(int *);
using SdlGetWindowIdFn = uint32_t (*)(void *);
using SdlGetWindowSizeFn = bool (*)(void *, int *, int *);
using SdlGetWindowRelativeMouseModeFn = bool (*)(void *);
using SdlFreeFn = void (*)(void *);

std::mutex gSdlInputMutex;
static std::string gSdlTextRing[64];
static uint32_t gSdlTextRingNext = 0;
SdlPushEventFn gSdlPushEvent = nullptr;
SdlGetWindowsFn gSdlGetWindows = nullptr;
SdlGetWindowIdFn gSdlGetWindowId = nullptr;
SdlGetWindowSizeFn gSdlGetWindowSize = nullptr;
SdlGetWindowRelativeMouseModeFn gSdlGetWindowRelativeMouseMode = nullptr;
SdlFreeFn gSdlFree = nullptr;
bool gSdlInputFunctionsBound = false;
void *gSdlMainWindow = nullptr;
uint32_t gSdlMainWindowID = 0;
int gSdlWindowWidth = 0;
int gSdlWindowHeight = 0;
float gSdlCursorX = 0.0f;
float gSdlCursorY = 0.0f;
uint32_t gSdlMouseButtonState = 0;
uint16_t gSdlModifierState = 0;
uint32_t gSdlFocusedWindowID = 0;
int gSdlSyncedWidth = 0;
int gSdlSyncedHeight = 0;
uint32_t gSdlInputDebugLogs = 0;
std::atomic<bool> gHostMouseGrabbed{false};
std::atomic<uint32_t> gHostGrabLogCount{0};
std::chrono::steady_clock::time_point gSdlBindTime{};

void SetHostMouseGrabState(bool grabbed) {
    const bool previous = gHostMouseGrabbed.exchange(grabbed, std::memory_order_acq_rel);
    if (previous == grabbed) {
        return;
    }
    const uint32_t transitionIndex = gHostGrabLogCount.fetch_add(1, std::memory_order_relaxed);
    if (transitionIndex < 8) {
        AppendGameLogLine(std::string("[HHMCL/Input] SDL 相对鼠标抓取状态变更: grabbed=") +
                          (grabbed ? "1" : "0"));
    }
}

void EnsureSdlWindowFocusedLocked() {
    if (gSdlPushEvent == nullptr || gSdlMainWindowID == 0) {
        return;
    }
    int targetW = 0;
    int targetH = 0;
    {
        std::lock_guard<std::mutex> surfaceLock(gSurfaceMutex);
        targetW = static_cast<int>(gSurfaceWidth);
        targetH = static_cast<int>(gSurfaceHeight);
    }
    const int resizeW = (targetW > 0 && targetH > 0) ? targetW : gSdlWindowWidth;
    const int resizeH = (targetW > 0 && targetH > 0) ? targetH : gSdlWindowHeight;
    const bool needResize = resizeW > 0 && resizeH > 0 &&
        (gSdlSyncedWidth != resizeW || gSdlSyncedHeight != resizeH);
    const bool needFocus = gSdlFocusedWindowID != gSdlMainWindowID;
    if (!needResize && !needFocus) {
        return;
    }

    bool resizeOk = true;
    if (needResize) {
        gSdlSyncedWidth = resizeW;
        gSdlSyncedHeight = resizeH;
        SdlEvent resizeEv{};
        resizeEv.window.type = kSdlEventWindowResized;
        resizeEv.window.timestamp = 0;
        resizeEv.window.windowID = gSdlMainWindowID;
        resizeEv.window.data1 = resizeW;
        resizeEv.window.data2 = resizeH;
        resizeOk = gSdlPushEvent(&resizeEv);
    }

    bool focusOk = true;
    bool enterOk = true;
    if (needFocus) {
        gSdlFocusedWindowID = gSdlMainWindowID;

        SdlEvent focusEv{};
        focusEv.window.type = kSdlEventWindowFocusGained;
        focusEv.window.timestamp = 0;
        focusEv.window.windowID = gSdlMainWindowID;
        focusOk = gSdlPushEvent(&focusEv);

        SdlEvent enterEv{};
        enterEv.window.type = kSdlEventWindowMouseEnter;
        enterEv.window.timestamp = 0;
        enterEv.window.windowID = gSdlMainWindowID;
        enterOk = gSdlPushEvent(&enterEv);
    }

    AppendGameLogLine("[HHMCL/Input] 已同步 SDL 窗口尺寸与焦点: windowID=" +
                      std::to_string(gSdlMainWindowID) + " size=" +
                      std::to_string(resizeW) + "x" + std::to_string(resizeH) +
                      " resized=" + std::string(needResize ? (resizeOk ? "ok" : "fail") : "skip") +
                      " focus=" + std::string(needFocus ? (focusOk ? "ok" : "fail") : "skip") +
                      " enter=" + std::string(needFocus ? (enterOk ? "ok" : "fail") : "skip"));
}

uint64_t SdlEventTimestampNowLocked() {
    const auto elapsed = std::chrono::steady_clock::now() - gSdlBindTime;
    const auto nanos = std::chrono::duration_cast<std::chrono::nanoseconds>(elapsed).count();
    return nanos > 0 ? static_cast<uint64_t>(nanos) : 0ULL;
}

float ClampSdlCursorX(float value) {
    const float maximum = gSdlWindowWidth > 0 ? static_cast<float>(gSdlWindowWidth - 1) : 0.0f;
    return std::max(0.0f, std::min(maximum, value));
}

float ClampSdlCursorY(float value) {
    const float maximum = gSdlWindowHeight > 0 ? static_cast<float>(gSdlWindowHeight - 1) : 0.0f;
    return std::max(0.0f, std::min(maximum, value));
}

void ClearSdlWindowSnapshotLocked() {
    gSdlMainWindow = nullptr;
    gSdlMainWindowID = 0;
    gSdlWindowWidth = 0;
    gSdlWindowHeight = 0;
}

bool RefreshSdlWindowLocked() {
    gSdlMainWindow = nullptr;
    gSdlMainWindowID = 0;
    gSdlWindowWidth = 0;
    gSdlWindowHeight = 0;
    if (gSdlGetWindows == nullptr || gSdlGetWindowId == nullptr ||
        gSdlGetWindowSize == nullptr || gSdlFree == nullptr) {
        return false;
    }

    int count = 0;
    void **windows = gSdlGetWindows(&count);
    if (windows == nullptr) {
        return false;
    }

    void *bestWindow = nullptr;
    uint32_t bestWindowId = 0;
    int bestWidth = 0;
    int bestHeight = 0;
    uint64_t bestArea = 0;
    bool bestIsValid = false;
    int limit = count;
    if (limit <= 0 || limit > 4096) {
        limit = 4096;
    }
    for (int i = 0; i < limit; ++i) {
        void *window = windows[i];
        if (window == nullptr) {
            break;
        }
        const uint32_t windowId = gSdlGetWindowId(window);
        if (windowId == 0) {
            continue;
        }
        int width = 0;
        int height = 0;
        const bool hasSize = gSdlGetWindowSize(window, &width, &height) && width > 0 && height > 0;
        if (!hasSize) {
            width = 0;
            height = 0;
        }
        const uint64_t area = hasSize
            ? static_cast<uint64_t>(width) * static_cast<uint64_t>(height)
            : 0ULL;
        const bool valid = width > 1 && height > 1;
        if (bestWindow == nullptr || (valid && !bestIsValid) ||
            (valid == bestIsValid && area > bestArea)) {
            bestWindow = window;
            bestWindowId = windowId;
            bestWidth = width;
            bestHeight = height;
            bestArea = area;
            bestIsValid = valid;
        }
    }
    gSdlFree(windows);

    gSdlMainWindow = bestWindow;
    gSdlMainWindowID = bestWindowId;
    gSdlWindowWidth = bestWidth;
    gSdlWindowHeight = bestHeight;
    if (bestWindow != nullptr) {
        if (bestWidth > 0) {
            gSdlCursorX = ClampSdlCursorX(gSdlCursorX);
        }
        if (bestHeight > 0) {
            gSdlCursorY = ClampSdlCursorY(gSdlCursorY);
        }
    }
    return bestWindow != nullptr;
}

void UpdateSdlModifierStateLocked(uint32_t scancode, bool pressed) {
    uint16_t bit = 0;
    switch (scancode) {
        case 225u: bit = kSdlModLShift; break;
        case 229u: bit = kSdlModRShift; break;
        case 224u: bit = kSdlModLCtrl; break;
        case 228u: bit = kSdlModRCtrl; break;
        case 226u: bit = kSdlModLAlt; break;
        case 230u: bit = kSdlModRAlt; break;
        case 227u: bit = kSdlModLGui; break;
        case 231u: bit = kSdlModRGui; break;
        default: return;
    }
    if (pressed) {
        gSdlModifierState = static_cast<uint16_t>(gSdlModifierState | bit);
    } else {
        gSdlModifierState = static_cast<uint16_t>(gSdlModifierState & ~bit);
    }
}

bool MapGlfwKeyToSdl(int32_t glfwKey, uint32_t &scancodeOut, uint32_t &keycodeOut) {
    uint32_t scancode = 0;
    uint32_t keycode = 0;
    if (glfwKey >= 65 && glfwKey <= 90) {
        scancode = static_cast<uint32_t>(4 + (glfwKey - 65));
        keycode = static_cast<uint32_t>(glfwKey + 32);
    } else if (glfwKey >= 48 && glfwKey <= 57) {
        scancode = glfwKey == 48 ? 39u : static_cast<uint32_t>(30 + (glfwKey - 49));
        keycode = static_cast<uint32_t>(glfwKey);
    } else if (glfwKey >= 290 && glfwKey <= 301) {
        scancode = static_cast<uint32_t>(58 + (glfwKey - 290));
        keycode = kSdlScancodeMask | scancode;
    } else {
        switch (glfwKey) {
            case 32: scancode = 44u; keycode = 32u; break;   // space
            case 39: scancode = 52u; keycode = 39u; break;   // apostrophe
            case 44: scancode = 54u; keycode = 44u; break;   // comma
            case 45: scancode = 45u; keycode = 45u; break;   // minus
            case 46: scancode = 55u; keycode = 46u; break;   // period
            case 47: scancode = 56u; keycode = 47u; break;   // slash
            case 59: scancode = 51u; keycode = 59u; break;   // semicolon
            case 61: scancode = 46u; keycode = 61u; break;   // equal
            case 91: scancode = 47u; keycode = 91u; break;   // left bracket
            case 92: scancode = 49u; keycode = 92u; break;   // backslash
            case 93: scancode = 48u; keycode = 93u; break;   // right bracket
            case 96: scancode = 53u; keycode = 96u; break;   // grave accent
            case 256: scancode = 41u; keycode = 27u; break;  // escape
            case 257: scancode = 40u; keycode = 13u; break;  // enter
            case 258: scancode = 43u; keycode = 9u; break;   // tab
            case 259: scancode = 42u; keycode = 8u; break;   // backspace
            case 260: scancode = 73u; keycode = kSdlScancodeMask | 73u; break; // insert
            case 261: scancode = 76u; keycode = 0x7Fu; break; // delete
            case 262: scancode = 79u; keycode = kSdlScancodeMask | 79u; break; // right
            case 263: scancode = 80u; keycode = kSdlScancodeMask | 80u; break; // left
            case 264: scancode = 81u; keycode = kSdlScancodeMask | 81u; break; // down
            case 265: scancode = 82u; keycode = kSdlScancodeMask | 82u; break; // up
            case 266: scancode = 75u; keycode = kSdlScancodeMask | 75u; break; // page up
            case 267: scancode = 78u; keycode = kSdlScancodeMask | 78u; break; // page down
            case 268: scancode = 74u; keycode = kSdlScancodeMask | 74u; break; // home
            case 269: scancode = 77u; keycode = kSdlScancodeMask | 77u; break; // end
            case 280: scancode = 57u; keycode = kSdlScancodeMask | 57u; break; // caps lock
            case 281: scancode = 71u; keycode = kSdlScancodeMask | 71u; break; // scroll lock
            case 282: scancode = 83u; keycode = kSdlScancodeMask | 83u; break; // num lock
            case 283: scancode = 70u; keycode = kSdlScancodeMask | 70u; break; // print screen
            case 284: scancode = 72u; keycode = kSdlScancodeMask | 72u; break; // pause
            case 340: scancode = 225u; keycode = kSdlScancodeMask | 225u; break; // left shift
            case 341: scancode = 224u; keycode = kSdlScancodeMask | 224u; break; // left ctrl
            case 342: scancode = 226u; keycode = kSdlScancodeMask | 226u; break; // left alt
            case 343: scancode = 227u; keycode = kSdlScancodeMask | 227u; break; // left gui
            case 344: scancode = 229u; keycode = kSdlScancodeMask | 229u; break; // right shift
            case 345: scancode = 228u; keycode = kSdlScancodeMask | 228u; break; // right ctrl
            case 346: scancode = 230u; keycode = kSdlScancodeMask | 230u; break; // right alt
            case 347: scancode = 231u; keycode = kSdlScancodeMask | 231u; break; // right gui
            default: break;
        }
        if (scancode == 0 && glfwKey >= 320 && glfwKey <= 329) {
            scancode = glfwKey == 320 ? 98u : static_cast<uint32_t>(89 + (glfwKey - 321));
            keycode = kSdlScancodeMask | scancode;
        }
        if (scancode == 0) {
            switch (glfwKey) {
                case 330: scancode = 99u; break; // keypad decimal
                case 331: scancode = 84u; break; // keypad divide
                case 332: scancode = 85u; break; // keypad multiply
                case 333: scancode = 86u; break; // keypad subtract
                case 334: scancode = 87u; break; // keypad add
                case 335: scancode = 88u; break; // keypad enter
                case 336: scancode = 103u; break; // keypad equal
                default: break;
            }
            if (scancode != 0) {
                keycode = kSdlScancodeMask | scancode;
            }
        }
    }
    if (scancode == 0) {
        return false;
    }
    scancodeOut = scancode;
    keycodeOut = keycode;
    return true;
}

void InjectSdlKey(int32_t glfwKey, bool pressed) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    uint32_t scancode = 0;
    uint32_t keycode = 0;
    if (!MapGlfwKeyToSdl(glfwKey, scancode, keycode)) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    UpdateSdlModifierStateLocked(scancode, pressed);
    SdlEvent event{};
    event.key.type = pressed ? kSdlEventKeyDown : kSdlEventKeyUp;
    event.key.timestamp = 0;
    event.key.windowID = gSdlMainWindowID;
    event.key.which = 1u;
    event.key.scancode = scancode;
    event.key.key = keycode;
    event.key.mod = gSdlModifierState;
    event.key.raw = 0;
    event.key.down = pressed ? 1u : 0u;
    event.key.repeat = 0u;
    gSdlPushEvent(&event);
}

void InjectSdlMouseButton(int32_t glfwButton, bool pressed) {
    uint32_t sdlButton = 0;
    uint32_t mask = 0;
    switch (glfwButton) {
        case 0: sdlButton = 1u; mask = kSdlMouseLeftMask; break;
        case 1: sdlButton = 3u; mask = kSdlMouseRightMask; break;
        case 2: sdlButton = 2u; mask = kSdlMouseMiddleMask; break;
        default: return;
    }
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    if (pressed) {
        gSdlMouseButtonState |= mask;
    } else {
        gSdlMouseButtonState &= ~mask;
    }
    SdlEvent event{};
    event.button.type = pressed ? kSdlEventMouseButtonDown : kSdlEventMouseButtonUp;
    event.button.timestamp = 0;
    event.button.windowID = gSdlMainWindowID;
    event.button.which = 1u;
    event.button.button = static_cast<uint8_t>(sdlButton);
    event.button.down = pressed ? 1u : 0u;
    event.button.clicks = 1u;
    event.button.padding = 0u;
    event.button.x = gSdlCursorX;
    event.button.y = gSdlCursorY;
    const bool ok = gSdlPushEvent(&event);
    if (gSdlInputDebugLogs < 8) {
        ++gSdlInputDebugLogs;
        AppendGameLogLine("[HHMCL/Input] mouseBtn=" + std::to_string(sdlButton) +
                          " down=" + std::to_string(pressed ? 1 : 0) +
                          " pos=(" + std::to_string(static_cast<int>(gSdlCursorX)) + "," +
                          std::to_string(static_cast<int>(gSdlCursorY)) + ") win=" +
                          std::to_string(gSdlMainWindowID) + " ok=" + std::to_string(ok ? 1 : 0));
    }
}

void InjectSdlMouseMotion(double dx, double dy) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    const float oldX = gSdlCursorX;
    const float oldY = gSdlCursorY;
    gSdlCursorX = ClampSdlCursorX(oldX + static_cast<float>(dx));
    gSdlCursorY = ClampSdlCursorY(oldY + static_cast<float>(dy));
    SdlEvent event{};
    event.motion.type = kSdlEventMouseMotion;
    event.motion.timestamp = 0;
    event.motion.windowID = gSdlMainWindowID;
    event.motion.which = 1u;
    event.motion.state = gSdlMouseButtonState;
    event.motion.x = gSdlCursorX;
    event.motion.y = gSdlCursorY;
    event.motion.xrel = static_cast<float>(dx);
    event.motion.yrel = static_cast<float>(dy);
    gSdlPushEvent(&event);
}

void InjectSdlPointerAbsolute(double xNorm, double yNorm) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0 ||
        gSdlWindowWidth <= 0 || gSdlWindowHeight <= 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    const double clampedX = std::max(0.0, std::min(1.0, xNorm));
    const double clampedY = std::max(0.0, std::min(1.0, yNorm));
    const float oldX = gSdlCursorX;
    const float oldY = gSdlCursorY;
    gSdlCursorX = static_cast<float>(clampedX * static_cast<double>(gSdlWindowWidth - 1));
    gSdlCursorY = static_cast<float>(clampedY * static_cast<double>(gSdlWindowHeight - 1));
    SdlEvent event{};
    event.motion.type = kSdlEventMouseMotion;
    event.motion.timestamp = 0;
    event.motion.windowID = gSdlMainWindowID;
    event.motion.which = 1u;
    event.motion.state = gSdlMouseButtonState;
    event.motion.x = gSdlCursorX;
    event.motion.y = gSdlCursorY;
    event.motion.xrel = gSdlCursorX - oldX;
    event.motion.yrel = gSdlCursorY - oldY;
    const bool ok = gSdlPushEvent(&event);
    if (gSdlInputDebugLogs < 8) {
        ++gSdlInputDebugLogs;
        AppendGameLogLine("[HHMCL/Input] pointerAbs=(" +
                          std::to_string(static_cast<int>(gSdlCursorX)) + "," +
                          std::to_string(static_cast<int>(gSdlCursorY)) + ") win=" +
                          std::to_string(gSdlMainWindowID) + " ok=" + std::to_string(ok ? 1 : 0));
    }
}

void InjectSdlMouseWheel(double deltaY) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    SdlEvent event{};
    event.wheel.type = kSdlEventMouseWheel;
    event.wheel.timestamp = 0;
    event.wheel.windowID = gSdlMainWindowID;
    event.wheel.which = 1u;
    event.wheel.x = 0.0f;
    event.wheel.y = static_cast<float>(deltaY);
    event.wheel.direction = 0u;
    event.wheel.mouse_x = gSdlCursorX;
    event.wheel.mouse_y = gSdlCursorY;
    event.wheel.integer_x = 0;
    event.wheel.integer_y = static_cast<int32_t>(std::lround(deltaY));
    gSdlPushEvent(&event);
}

void InjectSdlTextInput(const std::string &utf8) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindowID == 0) {
        return;
    }
    EnsureSdlWindowFocusedLocked();
    const uint32_t slot = gSdlTextRingNext;
    gSdlTextRing[slot] = utf8;
    gSdlTextRingNext = (slot + 1u) % 64u;
    SdlEvent event{};
    event.text.type = kSdlEventTextInput;
    event.text.timestamp = 0;
    event.text.windowID = gSdlMainWindowID;
    event.text.text = gSdlTextRing[slot].c_str();
    gSdlPushEvent(&event);
}

void InjectSdlQuit() {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    if (gSdlPushEvent == nullptr) {
        return;
    }
    RefreshSdlWindowLocked();
    if (gSdlMainWindowID != 0) {
        SdlEvent closeEv{};
        closeEv.window.type = kSdlEventWindowCloseRequested;
        closeEv.window.timestamp = 0;
        closeEv.window.windowID = gSdlMainWindowID;
        gSdlPushEvent(&closeEv);
    }
    SdlEvent quitEv{};
    quitEv.window.type = kSdlEventQuit;
    quitEv.window.timestamp = 0;
    gSdlPushEvent(&quitEv);
}

bool QuerySdlCursorGrabbed() {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    const bool hostGrabbed = gHostMouseGrabbed.load(std::memory_order_acquire);
    if (gSdlGetWindowRelativeMouseMode == nullptr) {
        return hostGrabbed;
    }
    if (!RefreshSdlWindowLocked() || gSdlMainWindow == nullptr) {
        return hostGrabbed;
    }
    return hostGrabbed || gSdlGetWindowRelativeMouseMode(gSdlMainWindow);
}

} // namespace

XComponentBridge &XComponentBridge::Instance() {
    static XComponentBridge instance;
    return instance;
}

void XComponentBridge::AttachXComponent(napi_env env, napi_value exports) {
    if (env == nullptr || exports == nullptr) {
        return;
    }
    napi_value exportInstance = nullptr;
    napi_status status = napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance);
    if (status != napi_ok || exportInstance == nullptr) {
        return;
    }
    OH_NativeXComponent *nativeXComponent = nullptr;
    status = napi_unwrap(env, exportInstance, reinterpret_cast<void **>(&nativeXComponent));
    if (status != napi_ok || nativeXComponent == nullptr) {
        OH_LOG_WARN(LOG_APP, "Failed to unwrap OH_NativeXComponent");
        return;
    }
    OH_NativeXComponent_RegisterCallback(nativeXComponent, &gXComponentCallback);
    OH_LOG_INFO(LOG_APP, "Registered OH_NativeXComponent callbacks successfully");
    AppendGameLogLine("[HHMCL/Surface] XComponent 回调已挂载，等待原生窗口表面就绪...");
}

void XComponentBridge::OnSurfaceCreated(OH_NativeXComponent *component, void *window) {
    uint64_t width = 0;
    uint64_t height = 0;
    if (component != nullptr && window != nullptr) {
        OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    }
    const bool published = ApplySurfaceEvent(window, width, height, true);
    if (published) {
        std::lock_guard<std::mutex> inputLock(gSdlInputMutex);
        gSdlFocusedWindowID = 0;
        gSdlSyncedWidth = 0;
        gSdlSyncedHeight = 0;
    }
    std::ostringstream oss;
    if (published) {
        oss << "[HHMCL/Surface] OHNativeWindow 已创建 (" << width << "x" << height << ")";
    } else {
        oss << "[HHMCL/WARN] OHNativeWindow 创建发布失败 (" << width << "x" << height << ")";
    }
    OH_LOG_INFO(LOG_APP, "%{public}s", oss.str().c_str());
    AppendGameLogLine(oss.str());
}

void XComponentBridge::OnSurfaceChanged(OH_NativeXComponent *component, void *window) {
    uint64_t width = 0;
    uint64_t height = 0;
    if (component != nullptr && window != nullptr) {
        OH_NativeXComponent_GetXComponentSize(component, window, &width, &height);
    }
    const bool published = ApplySurfaceEvent(window, width, height, false);
    if (published) {
        std::lock_guard<std::mutex> inputLock(gSdlInputMutex);
        gSdlSyncedWidth = 0;
        gSdlSyncedHeight = 0;
    }
    std::ostringstream oss;
    if (published) {
        oss << "[HHMCL/Surface] OHNativeWindow 尺寸/代数变更 (" << width << "x" << height << ")";
    } else {
        oss << "[HHMCL/WARN] OHNativeWindow 尺寸更新发布失败 (" << width << "x" << height << ")";
    }
    OH_LOG_INFO(LOG_APP, "%{public}s", oss.str().c_str());
    AppendGameLogLine(oss.str());
}

void XComponentBridge::OnSurfaceDestroyed(OH_NativeXComponent * /*component*/, void *window) {
    const bool cleared = ClearSurfaceEvent(window);
    if (cleared) {
        OH_LOG_INFO(LOG_APP, "OHNativeWindow destroyed");
        AppendGameLogLine("[HHMCL/Surface] OHNativeWindow 已销毁 (publication CLEARED)");
    } else {
        AppendGameLogLine("[HHMCL/Surface] 忽略过期/重复的 OHNativeWindow 销毁回调");
    }
}

bool XComponentBridge::IsSurfaceReady() const {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    return gSurfaceReady;
}

void *XComponentBridge::GetNativeWindow() const {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    return gNativeWindow;
}

void XComponentBridge::GetSurfaceSize(uint64_t &widthOut, uint64_t &heightOut) const {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    widthOut = gSurfaceWidth;
    heightOut = gSurfaceHeight;
}

void XComponentBridge::SetResolutionScale(double scale) {
    if (!std::isfinite(scale)) {
        scale = 1.0;
    }
    if (scale < 0.35) {
        scale = 0.35;
    }
    if (scale > 1.0) {
        scale = 1.0;
    }

    bool windowValid = false;
    bool changed = false;
    uint64_t renderWidth = 0;
    uint64_t renderHeight = 0;
    uint64_t physicalWidth = 0;
    uint64_t physicalHeight = 0;
    int32_t geometryResult = 0;
    {
        std::unique_lock<std::shared_mutex> inputLock(gInputPublicationMutex);
        std::lock_guard<std::mutex> stateLock(gSurfaceMutex);
        gResolutionScale = scale;
        if (gNativeWindow != nullptr && gPhysicalWidth > 0 && gPhysicalHeight > 0) {
            windowValid = true;
            physicalWidth = gPhysicalWidth;
            physicalHeight = gPhysicalHeight;
            renderWidth = ComputeScaledRenderDimension(gPhysicalWidth, 320, scale);
            renderHeight = ComputeScaledRenderDimension(gPhysicalHeight, 240, scale);
            if (renderWidth != gSurfaceWidth || renderHeight != gSurfaceHeight) {
                gSurfaceWidth = renderWidth;
                gSurfaceHeight = renderHeight;
                AdvanceGenerationLocked();
                gGeometryEpoch = gGeneration;
                gSurfaceReady = renderWidth > 0 && renderHeight > 0;
                gPublicationState = gSurfaceReady
                    ? AMCL_NATIVE_WINDOW_PUBLICATION_READY
                    : AMCL_NATIVE_WINDOW_PUBLICATION_SUSPENDED;
                StorePeekLocked();
                UpdateWindowSizeEnv(gSurfaceWidth, gSurfaceHeight);
                changed = true;
            }
            geometryResult = ApplyNativeBufferGeometryLocked();
        }
    }

    if (windowValid) {
        std::lock_guard<std::mutex> sdlLock(gSdlInputMutex);
        gSdlSyncedWidth = 0;
        gSdlSyncedHeight = 0;
    }
    if (changed || geometryResult != 0) {
        std::ostringstream log;
        log << "[HHMCL/Surface] 分辨率缩放=" << std::lround(scale * 100.0)
            << "%, 渲染=" << renderWidth << "x" << renderHeight
            << ", 物理=" << physicalWidth << "x" << physicalHeight;
        if (geometryResult != 0) {
            log << ", SET_BUFFER_GEOMETRY=" << geometryResult;
        }
        AppendGameLogLine(log.str());
    }
}

double XComponentBridge::GetResolutionScale() const {
    std::lock_guard<std::mutex> lock(gSurfaceMutex);
    return gResolutionScale;
}

extern "C" {
int inputBridge_sdlNextEvent(void *outEvent);
void inputBridge_sdlSetActive(int active);
void inputBridge_sdlNotifyFramePresented(void);
void inputBridge_setGrabState(int grabbed);
int inputBridge_isGrabbing(void);
int inputBridge_sdlGetNonPhysicalCursorSnapshot(void *outSnapshot);
void inputBridge_setLookCursor(float x, float y);
}

void XComponentBridge::PublishWindowBrokerEnv() {
    char brokerEnv[64];
    std::snprintf(brokerEnv, sizeof(brokerEnv), "2:%p",
                  static_cast<void *>(&gBroker));
    setenv("AMCL_NATIVE_WINDOW_LEASE_BROKER", brokerEnv, 1);

    char inputBridgeEnv[256];
    std::snprintf(
        inputBridgeEnv,
        sizeof(inputBridgeEnv),
        "AMCLSDLV:3:%llu,%llu,%llu,%llu,%llu,%llu,%llu",
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_sdlNextEvent)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_sdlSetActive)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_sdlNotifyFramePresented)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_setGrabState)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_isGrabbing)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_sdlGetNonPhysicalCursorSnapshot)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_setLookCursor)));
    setenv("AMCL_SDL_INPUT_BRIDGE", inputBridgeEnv, 1);

    char glfwBridgeEnv[256];
    std::snprintf(
        glfwBridgeEnv,
        sizeof(glfwBridgeEnv),
        "HHMCLGLFW:1:%llu,%llu,%llu,%llu,%llu",
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&hhmcl_get_native_window)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&hhmcl_get_surface_size)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&hhmcl_poll_input_event)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_setGrabState)),
        static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(&inputBridge_isGrabbing)));
    setenv("HHMCL_GLFW_BRIDGE", glfwBridgeEnv, 1);

    uint64_t width = 0;
    uint64_t height = 0;
    GetSurfaceSize(width, height);
    setenv("AMCL_WINDOW_WIDTH", std::to_string(width).c_str(), 1);
    setenv("AMCL_WINDOW_HEIGHT", std::to_string(height).c_str(), 1);
}

void XComponentBridge::PushKeyEvent(int32_t glfwKey, bool pressed) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::KEY, glfwKey, pressed, 0.0, 0.0, NowMs()});
    }
    InjectSdlKey(glfwKey, pressed);
}

void XComponentBridge::PushMouseButton(int32_t button, bool pressed) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::MOUSE_BUTTON, button, pressed, 0.0, 0.0, NowMs()});
    }
    InjectSdlMouseButton(button, pressed);
}

void XComponentBridge::PushMouseMotion(double dx, double dy) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::MOUSE_MOTION, 0, false, dx, dy, NowMs()});
    }
    InjectSdlMouseMotion(dx, dy);
}

void XComponentBridge::SendPointerAbsolute(double xNorm, double yNorm) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::POINTER_ABS, 0, false, xNorm, yNorm, NowMs()});
    }
    InjectSdlPointerAbsolute(xNorm, yNorm);
}

void XComponentBridge::PushMouseWheel(double deltaY) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::MOUSE_WHEEL, 0, false, 0.0, deltaY, NowMs()});
    }
    InjectSdlMouseWheel(deltaY);
}

void XComponentBridge::PushTextInput(const std::string &utf8) {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        size_t i = 0;
        while (i < utf8.size()) {
            const unsigned char lead = static_cast<unsigned char>(utf8[i]);
            uint32_t cp = 0;
            size_t extra = 0;
            if (lead < 0x80u) {
                cp = lead;
            } else if ((lead & 0xE0u) == 0xC0u) {
                cp = lead & 0x1Fu;
                extra = 1;
            } else if ((lead & 0xF0u) == 0xE0u) {
                cp = lead & 0x0Fu;
                extra = 2;
            } else if ((lead & 0xF8u) == 0xF0u) {
                cp = lead & 0x07u;
                extra = 3;
            } else {
                ++i;
                continue;
            }
            if (i + extra >= utf8.size()) {
                break;
            }
            bool valid = true;
            for (size_t j = 1; j <= extra; ++j) {
                const unsigned char cont = static_cast<unsigned char>(utf8[i + j]);
                if ((cont & 0xC0u) != 0x80u) {
                    valid = false;
                    break;
                }
                cp = (cp << 6) | (cont & 0x3Fu);
            }
            if (!valid) {
                ++i;
                continue;
            }
            i += extra + 1;
            if (cp == 0) {
                continue;
            }
            if (gInputQueue.size() >= kMaxInputQueueSize) {
                gInputQueue.pop_front();
            }
            gInputQueue.push_back({InputEventKind::TEXT_CHAR,
                                   static_cast<int32_t>(cp), true, 0.0, 0.0, NowMs()});
        }
    }
    InjectSdlTextInput(utf8);
}

void XComponentBridge::PushQuitEvent() {
    {
        std::lock_guard<std::mutex> lock(gInputMutex);
        if (gInputQueue.size() >= kMaxInputQueueSize) {
            gInputQueue.pop_front();
        }
        gInputQueue.push_back({InputEventKind::QUIT, 0, false, 0.0, 0.0, NowMs()});
    }
    InjectSdlQuit();
}

bool XComponentBridge::IsCursorGrabbed() {
    return QuerySdlCursorGrabbed();
}

bool XComponentBridge::IsTextInputDemanded() const {
    return BrokerPeekTextInputDemand() != 0;
}

bool XComponentBridge::BindSdlInputFunctions(uintptr_t pushEvent, uintptr_t getWindows,
                                             uintptr_t getWindowId, uintptr_t getWindowSize,
                                             uintptr_t getWindowRelativeMouseMode,
                                             uintptr_t freeFunction) {
    std::lock_guard<std::mutex> lock(gSdlInputMutex);
    gSdlPushEvent = reinterpret_cast<SdlPushEventFn>(pushEvent);
    gSdlGetWindows = reinterpret_cast<SdlGetWindowsFn>(getWindows);
    gSdlGetWindowId = reinterpret_cast<SdlGetWindowIdFn>(getWindowId);
    gSdlGetWindowSize = reinterpret_cast<SdlGetWindowSizeFn>(getWindowSize);
    gSdlGetWindowRelativeMouseMode =
        reinterpret_cast<SdlGetWindowRelativeMouseModeFn>(getWindowRelativeMouseMode);
    gSdlFree = reinterpret_cast<SdlFreeFn>(freeFunction);
    gSdlInputFunctionsBound = gSdlPushEvent != nullptr && gSdlGetWindows != nullptr &&
        gSdlGetWindowId != nullptr && gSdlGetWindowSize != nullptr &&
        gSdlGetWindowRelativeMouseMode != nullptr && gSdlFree != nullptr;
    gSdlBindTime = std::chrono::steady_clock::now();
    ClearSdlWindowSnapshotLocked();
    gSdlCursorX = 0.0f;
    gSdlCursorY = 0.0f;
    gSdlMouseButtonState = 0;
    gSdlModifierState = 0;
    gSdlFocusedWindowID = 0;
    gSdlSyncedWidth = 0;
    gSdlSyncedHeight = 0;
    gSdlInputDebugLogs = 0;
    gHostMouseGrabbed.store(false, std::memory_order_release);
    gHostGrabLogCount.store(0, std::memory_order_relaxed);
    return gSdlInputFunctionsBound;
}

bool XComponentBridge::PopInputEvent(GameInputEvent &outEvent) {
    std::lock_guard<std::mutex> lock(gInputMutex);
    if (gInputQueue.empty()) {
        return false;
    }
    outEvent = gInputQueue.front();
    gInputQueue.pop_front();
    return true;
}

void XComponentBridge::ClearInputQueue() {
    std::lock_guard<std::mutex> lock(gInputMutex);
    gInputQueue.clear();
}

} // namespace hmcl_runtime

extern "C" {

void *hhmcl_get_native_window() {
    return hmcl_runtime::XComponentBridge::Instance().GetNativeWindow();
}

int hhmcl_get_surface_size(uint64_t *widthOut, uint64_t *heightOut) {
    uint64_t w = 0;
    uint64_t h = 0;
    hmcl_runtime::XComponentBridge::Instance().GetSurfaceSize(w, h);
    if (widthOut != nullptr) {
        *widthOut = w;
    }
    if (heightOut != nullptr) {
        *heightOut = h;
    }
    return hmcl_runtime::XComponentBridge::Instance().IsSurfaceReady() ? 1 : 0;
}

int hhmcl_poll_input_event(
    int32_t *kindOut, int32_t *codeOut, int32_t *pressedOut, double *dxOut, double *dyOut) {
    hmcl_runtime::GameInputEvent evt{};
    if (!hmcl_runtime::XComponentBridge::Instance().PopInputEvent(evt)) {
        return 0;
    }
    if (kindOut != nullptr) *kindOut = static_cast<int32_t>(evt.kind);
    if (codeOut != nullptr) *codeOut = evt.code;
    if (pressedOut != nullptr) *pressedOut = evt.pressed ? 1 : 0;
    if (dxOut != nullptr) *dxOut = evt.dx;
    if (dyOut != nullptr) *dyOut = evt.dy;
    return 1;
}

} // extern "C"

namespace hmcl_runtime {
extern "C" {

__attribute__((visibility("default"))) int inputBridge_sdlNextEvent(void * /*outEvent*/) {
    // Synthetic SDL input is delivered through SDL_PushEvent; no ring events.
    return 0;
}

__attribute__((visibility("default"))) void inputBridge_sdlSetActive(int /*active*/) {
}

__attribute__((visibility("default"))) void inputBridge_sdlNotifyFramePresented(void) {
}

__attribute__((visibility("default"))) void inputBridge_setGrabState(int grabbed) {
    SetHostMouseGrabState(grabbed != 0);
}

__attribute__((visibility("default"))) int inputBridge_isGrabbing(void) {
    return gHostMouseGrabbed.load(std::memory_order_acquire) ? 1 : 0;
}

__attribute__((visibility("default"))) int inputBridge_sdlGetNonPhysicalCursorSnapshot(void * /*outSnapshot*/) {
    return 0;
}

__attribute__((visibility("default"))) void inputBridge_setLookCursor(float /*x*/, float /*y*/) {
}

} // extern "C"
} // namespace hmcl_runtime
