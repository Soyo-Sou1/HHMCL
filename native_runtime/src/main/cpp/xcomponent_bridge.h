#ifndef HMCL_XCOMPONENT_BRIDGE_H
#define HMCL_XCOMPONENT_BRIDGE_H

#include "napi/native_api.h"
#include "runtime_contract.h"

#include <cstdint>

struct OH_NativeXComponent;
struct NativeWindow;

namespace hmcl_runtime {

class XComponentBridge {
public:
    static XComponentBridge &Instance();

    void AttachXComponent(napi_env env, napi_value exports);
    void PublishWindowBrokerEnv();

    void OnSurfaceCreated(OH_NativeXComponent *component, void *window);
    void OnSurfaceChanged(OH_NativeXComponent *component, void *window);
    void OnSurfaceDestroyed(OH_NativeXComponent *component, void *window);

    bool IsSurfaceReady() const;
    void *GetNativeWindow() const;
    void GetSurfaceSize(uint64_t &widthOut, uint64_t &heightOut) const;
    void SetResolutionScale(double scale);
    double GetResolutionScale() const;

    void PushKeyEvent(int32_t glfwKey, bool pressed);
    void PushMouseButton(int32_t button, bool pressed);
    void PushMouseMotion(double dx, double dy);
    void SendPointerAbsolute(double xNorm, double yNorm);
    void PushMouseWheel(double deltaY);
    void PushTextInput(const std::string &utf8);
    void PushQuitEvent();
    bool IsCursorGrabbed();
    bool IsTextInputDemanded() const;
    bool BindSdlInputFunctions(uintptr_t pushEvent, uintptr_t getWindows,
                               uintptr_t getWindowId, uintptr_t getWindowSize,
                               uintptr_t getWindowRelativeMouseMode, uintptr_t freeFunction);
    bool PopInputEvent(GameInputEvent &outEvent);
    void ClearInputQueue();

private:
    XComponentBridge() = default;
};

} // namespace hmcl_runtime

// C ABI exports so dynamically loaded libglfw.so / renderers (Milestone 2.2) can
// resolve the active OHNativeWindow and input events via dlsym(RTLD_DEFAULT, ...).
extern "C" {
__attribute__((visibility("default"))) void *hhmcl_get_native_window();
__attribute__((visibility("default"))) int hhmcl_get_surface_size(uint64_t *widthOut, uint64_t *heightOut);
__attribute__((visibility("default"))) int hhmcl_poll_input_event(
    int32_t *kindOut, int32_t *codeOut, int32_t *pressedOut, double *dxOut, double *dyOut);
}

#endif // HMCL_XCOMPONENT_BRIDGE_H
