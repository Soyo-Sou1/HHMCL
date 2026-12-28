#include "hilog/log.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLDialog"

extern "C" {

__attribute__((visibility("default"))) int AmclGameDialogAvailableV1(void) {
    return 0;
}

__attribute__((visibility("default"))) int AmclGameDialogMessageV1(
    const char *title,
    const char *message,
    const char *dialogType,
    const char *iconType,
    int defaultButton) {
    OH_LOG_INFO(LOG_APP,
                "[HHMCL/Dialog] message title=%{public}s type=%{public}s icon=%{public}s: %{public}s",
                title != nullptr ? title : "",
                dialogType != nullptr ? dialogType : "",
                iconType != nullptr ? iconType : "",
                message != nullptr ? message : "");
    return defaultButton;
}

__attribute__((visibility("default"))) int AmclGameDialogNotifyV1(
    const char *title,
    const char *message,
    const char *iconType) {
    OH_LOG_INFO(LOG_APP,
                "[HHMCL/Dialog] notify title=%{public}s icon=%{public}s: %{public}s",
                title != nullptr ? title : "",
                iconType != nullptr ? iconType : "",
                message != nullptr ? message : "");
    return 0;
}

} // extern "C"
