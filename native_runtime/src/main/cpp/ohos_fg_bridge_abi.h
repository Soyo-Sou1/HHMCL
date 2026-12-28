#ifndef HHMCL_OHOS_FG_BRIDGE_ABI_H
#define HHMCL_OHOS_FG_BRIDGE_ABI_H

#include <atomic>
#include <cstdint>

// Shared process-local control block between libhmcl_runtime.so and
// libmobileglues.so. The runtime publishes its address through
// HHMCL_FG_BRIDGE=1:0x<hex>, so both sides use the exact same object even when
// HarmonyOS linker namespaces keep their other data separate.
struct HhmclFgBridgeBlock {
    uint32_t magic;
    uint32_t version;
    std::atomic<int32_t> requestedMode;
    std::atomic<int32_t> activeMode;
    std::atomic<int32_t> active;
    std::atomic<int32_t> lastError;
    std::atomic<int32_t> hasCamera;
    std::atomic<uint64_t> realFrames;
    std::atomic<uint64_t> generatedFrames;
    std::atomic<uint32_t> width;
    std::atomic<uint32_t> height;
    std::atomic<uint32_t> nativeFps;
    std::atomic<uint32_t> outputFps;
    std::atomic<int64_t> lastPresentSteadyMs;
};

constexpr uint32_t HHMCL_FG_BRIDGE_MAGIC = 0x48464731u;
constexpr uint32_t HHMCL_FG_BRIDGE_VERSION = 1u;

HhmclFgBridgeBlock *GetFgBridgeBlock();

#endif // HHMCL_OHOS_FG_BRIDGE_ABI_H
