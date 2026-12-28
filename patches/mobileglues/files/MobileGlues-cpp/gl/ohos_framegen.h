#ifndef MOBILEGLUES_OHOS_FRAMEGEN_H
#define MOBILEGLUES_OHOS_FRAMEGEN_H

#include <EGL/egl.h>
#include <cstdint>

namespace ohos_fg {

using SwapBuffersFn = EGLBoolean (*)(EGLDisplay, EGLSurface);
using OpaqueAlphaFn = void (*)(EGLDisplay, EGLSurface);

// True while the requested frame-generation mode needs the present path (or
// while resources from a previously enabled mode still need cleanup).
bool isEnabled();

// Counts one presented real frame. When generatedPredictedFrame is true, the
// same present also contributed one generated frame to the output-rate window.
void recordRealFrame(bool generatedPredictedFrame);

// Presents the current frame through the active Huawei Frame Generation mode.
// swapFn/opaqueAlphaFn are the MobileGlues EGL present helpers.
EGLBoolean presentWithFrameGen(EGLDisplay dpy, EGLSurface surface,
                               SwapBuffersFn swapFn, OpaqueAlphaFn opaqueAlphaFn);

// Reserved for the lightweight B-2B mod bridge: supply the real camera
// matrices and depth texture. Without it, identity matrices and an internal
// GL_DEPTH24_STENCIL8 placeholder depth texture are used.
extern "C" void mg_ohos_fg_submit_camera(const float viewProj[16],
                                         const float invViewProj[16],
                                         uint32_t depthTex);

} // namespace ohos_fg

#endif // MOBILEGLUES_OHOS_FRAMEGEN_H
