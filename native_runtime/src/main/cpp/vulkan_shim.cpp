#define VK_NO_PROTOTYPES 1
#include <vulkan/vulkan.h>

#include "hilog/log.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLVulkan"

namespace {

constexpr const char *kExtDivisorName = "VK_EXT_vertex_attribute_divisor";
constexpr const char *kKhrDivisorName = "VK_KHR_vertex_attribute_divisor";
constexpr uint32_t kStypeDivisorPropertiesExt = 1000190000u;
constexpr uint32_t kStypeDivisorPipelineStateExt = 1000190001u;
constexpr uint32_t kStypeDivisorFeaturesExt = 1000190002u;

struct DivisorFeaturesStruct {
    VkStructureType sType;
    void *pNext;
    VkBool32 vertexAttributeInstanceRateDivisor;
    VkBool32 vertexAttributeInstanceRateZeroDivisor;
};

struct DivisorPropertiesStruct {
    VkStructureType sType;
    void *pNext;
    uint32_t maxVertexAttribDivisor;
};

struct DivisorDescriptionStruct {
    uint32_t binding;
    uint32_t divisor;
};

struct DivisorPipelineStateStruct {
    VkStructureType sType;
    const void *pNext;
    uint32_t vertexBindingDivisorCount;
    const DivisorDescriptionStruct *pVertexBindingDivisors;
};

struct PhysicalDeviceCaps {
    bool probed = false;
    bool hasExtDivisor = false;
    bool hasKhrDivisor = false;
    bool logged = false;
};

struct DeviceDispatch {
    bool emulateDivisor = false;
    PFN_vkCreateGraphicsPipelines createGraphicsPipelines = nullptr;
    PFN_vkCreateSwapchainKHR createSwapchain = nullptr;
    PFN_vkDestroyDevice destroyDevice = nullptr;
};

std::mutex gVkMutex;
void *gVulkanLib = nullptr;
PFN_vkGetInstanceProcAddr gRealGetInstanceProcAddr = nullptr;
PFN_vkGetDeviceProcAddr gRealGetDeviceProcAddr = nullptr;
VkInstance gLastInstance = VK_NULL_HANDLE;
std::unordered_map<VkPhysicalDevice, PhysicalDeviceCaps> gPhysCaps;
std::unordered_map<VkDevice, DeviceDispatch> gDeviceDispatch;

bool EnsureRealVulkanLoadedLocked() {
    if (gRealGetInstanceProcAddr != nullptr) {
        return true;
    }
    const char *candidates[] = {
        "/system/lib64/libvulkan.so",
        "libvulkan.so",
        "libvulkan.so.1"
    };
    for (const char *path : candidates) {
        void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (handle != nullptr) {
            auto getInst = reinterpret_cast<PFN_vkGetInstanceProcAddr>(
                dlsym(handle, "vkGetInstanceProcAddr"));
            auto getDev = reinterpret_cast<PFN_vkGetDeviceProcAddr>(
                dlsym(handle, "vkGetDeviceProcAddr"));
            if (getInst != nullptr) {
                gVulkanLib = handle;
                gRealGetInstanceProcAddr = getInst;
                gRealGetDeviceProcAddr = getDev;
                OH_LOG_INFO(LOG_APP, "[HHMCL/Vulkan] Loaded real Vulkan loader from %{public}s", path);
                return true;
            }
            dlclose(handle);
        }
    }
    OH_LOG_ERROR(LOG_APP, "[HHMCL/Vulkan] Failed to load system libvulkan.so");
    return false;
}

template <typename Fn>
Fn ResolveInstanceProc(const char *name) {
    VkInstance inst = VK_NULL_HANDLE;
    PFN_vkGetInstanceProcAddr getInst = nullptr;
    void *lib = nullptr;
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        if (!EnsureRealVulkanLoadedLocked()) {
            return nullptr;
        }
        inst = gLastInstance;
        getInst = gRealGetInstanceProcAddr;
        lib = gVulkanLib;
    }
    if (getInst != nullptr && inst != VK_NULL_HANDLE) {
        PFN_vkVoidFunction fn = getInst(inst, name);
        if (fn != nullptr) {
            return reinterpret_cast<Fn>(fn);
        }
    }
    if (getInst != nullptr) {
        PFN_vkVoidFunction fn = getInst(VK_NULL_HANDLE, name);
        if (fn != nullptr) {
            return reinterpret_cast<Fn>(fn);
        }
    }
    if (lib != nullptr) {
        return reinterpret_cast<Fn>(dlsym(lib, name));
    }
    return nullptr;
}

PhysicalDeviceCaps ProbePhysicalDeviceCaps(VkPhysicalDevice physicalDevice) {
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        auto it = gPhysCaps.find(physicalDevice);
        if (it != gPhysCaps.end() && it->second.probed) {
            return it->second;
        }
    }

    PhysicalDeviceCaps caps{};
    caps.probed = true;
    auto realEnum = ResolveInstanceProc<PFN_vkEnumerateDeviceExtensionProperties>(
        "vkEnumerateDeviceExtensionProperties");
    uint32_t count = 0;
    if (realEnum != nullptr &&
        realEnum(physicalDevice, nullptr, &count, nullptr) == VK_SUCCESS && count > 0) {
        std::vector<VkExtensionProperties> props(count);
        if (realEnum(physicalDevice, nullptr, &count, props.data()) == VK_SUCCESS ||
            count > 0) {
            for (uint32_t i = 0; i < count && i < props.size(); ++i) {
                if (std::strcmp(props[i].extensionName, kExtDivisorName) == 0) {
                    caps.hasExtDivisor = true;
                } else if (std::strcmp(props[i].extensionName, kKhrDivisorName) == 0) {
                    caps.hasKhrDivisor = true;
                }
            }
        }
    }

    VkPhysicalDeviceProperties devProps{};
    auto realProps = ResolveInstanceProc<PFN_vkGetPhysicalDeviceProperties>(
        "vkGetPhysicalDeviceProperties");
    if (realProps != nullptr) {
        realProps(physicalDevice, &devProps);
    }

    const uint32_t apiMajor = VK_API_VERSION_MAJOR(devProps.apiVersion);
    const uint32_t apiMinor = VK_API_VERSION_MINOR(devProps.apiVersion);
    const uint32_t apiPatch = VK_API_VERSION_PATCH(devProps.apiVersion);
    std::fprintf(stderr,
                 "[HHMCL/Vulkan] GPU=%s api=%u.%u.%u deviceExts=%u nativeExtDivisor=%d nativeKhrDivisor=%d\n",
                 devProps.deviceName[0] != '\0' ? devProps.deviceName : "<unknown>",
                 apiMajor, apiMinor, apiPatch, count,
                 caps.hasExtDivisor ? 1 : 0, caps.hasKhrDivisor ? 1 : 0);
    std::fflush(stderr);
    OH_LOG_INFO(LOG_APP,
                "[HHMCL/Vulkan] GPU=%{public}s api=%{public}u.%{public}u.%{public}u exts=%{public}u extDiv=%{public}d khrDiv=%{public}d",
                devProps.deviceName[0] != '\0' ? devProps.deviceName : "<unknown>",
                apiMajor, apiMinor, apiPatch, count,
                caps.hasExtDivisor ? 1 : 0, caps.hasKhrDivisor ? 1 : 0);
    caps.logged = true;

    std::lock_guard<std::mutex> lock(gVkMutex);
    gPhysCaps[physicalDevice] = caps;
    return caps;
}

VKAPI_ATTR VkResult VKAPI_CALL ShimEnumerateDeviceExtensionProperties(
    VkPhysicalDevice physicalDevice,
    const char *pLayerName,
    uint32_t *pPropertyCount,
    VkExtensionProperties *pProperties) {
    auto realEnum = ResolveInstanceProc<PFN_vkEnumerateDeviceExtensionProperties>(
        "vkEnumerateDeviceExtensionProperties");
    if (realEnum == nullptr) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    if (pLayerName != nullptr || pPropertyCount == nullptr) {
        return realEnum(physicalDevice, pLayerName, pPropertyCount, pProperties);
    }

    const PhysicalDeviceCaps caps = ProbePhysicalDeviceCaps(physicalDevice);
    if (caps.hasExtDivisor) {
        return realEnum(physicalDevice, pLayerName, pPropertyCount, pProperties);
    }

    uint32_t realCount = 0;
    VkResult res = realEnum(physicalDevice, nullptr, &realCount, nullptr);
    if (res != VK_SUCCESS) {
        return res;
    }
    const uint32_t totalCount = realCount + 1u;
    if (pProperties == nullptr) {
        *pPropertyCount = totalCount;
        return VK_SUCCESS;
    }

    std::vector<VkExtensionProperties> all(realCount);
    uint32_t fetched = realCount;
    if (realCount > 0) {
        res = realEnum(physicalDevice, nullptr, &fetched, all.data());
        if (res != VK_SUCCESS && res != VK_INCOMPLETE) {
            return res;
        }
        all.resize(fetched);
    }
    VkExtensionProperties synth{};
    std::snprintf(synth.extensionName, sizeof(synth.extensionName), "%s", kExtDivisorName);
    synth.specVersion = 3u;
    all.push_back(synth);

    const uint32_t capacity = *pPropertyCount;
    const uint32_t toCopy = std::min<uint32_t>(capacity, static_cast<uint32_t>(all.size()));
    if (toCopy > 0) {
        std::memcpy(pProperties, all.data(), toCopy * sizeof(VkExtensionProperties));
    }
    *pPropertyCount = toCopy;
    return capacity < all.size() ? VK_INCOMPLETE : VK_SUCCESS;
}

void PatchDivisorFeaturesChain(VkPhysicalDevice physicalDevice, VkPhysicalDeviceFeatures2 *pFeatures) {
    if (pFeatures == nullptr) {
        return;
    }
    const PhysicalDeviceCaps caps = ProbePhysicalDeviceCaps(physicalDevice);
    if (caps.hasExtDivisor) {
        return;
    }
    for (VkBaseOutStructure *node = reinterpret_cast<VkBaseOutStructure *>(pFeatures->pNext);
         node != nullptr; node = node->pNext) {
        if (static_cast<uint32_t>(node->sType) == kStypeDivisorFeaturesExt) {
            auto *div = reinterpret_cast<DivisorFeaturesStruct *>(node);
            div->vertexAttributeInstanceRateDivisor = VK_TRUE;
        }
    }
}

void PatchDivisorPropertiesChain(VkPhysicalDevice physicalDevice, VkPhysicalDeviceProperties2 *pProperties) {
    if (pProperties == nullptr) {
        return;
    }
    const PhysicalDeviceCaps caps = ProbePhysicalDeviceCaps(physicalDevice);
    if (caps.hasExtDivisor) {
        return;
    }
    for (VkBaseOutStructure *node = reinterpret_cast<VkBaseOutStructure *>(pProperties->pNext);
         node != nullptr; node = node->pNext) {
        if (static_cast<uint32_t>(node->sType) == kStypeDivisorPropertiesExt) {
            auto *div = reinterpret_cast<DivisorPropertiesStruct *>(node);
            if (div->maxVertexAttribDivisor == 0) {
                div->maxVertexAttribDivisor = 1u;
            }
        }
    }
}

VKAPI_ATTR void VKAPI_CALL ShimGetPhysicalDeviceFeatures2(
    VkPhysicalDevice physicalDevice, VkPhysicalDeviceFeatures2 *pFeatures) {
    auto realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceFeatures2>("vkGetPhysicalDeviceFeatures2");
    if (realFn != nullptr) {
        realFn(physicalDevice, pFeatures);
        PatchDivisorFeaturesChain(physicalDevice, pFeatures);
    }
}

VKAPI_ATTR void VKAPI_CALL ShimGetPhysicalDeviceFeatures2KHR(
    VkPhysicalDevice physicalDevice, VkPhysicalDeviceFeatures2 *pFeatures) {
    auto realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceFeatures2KHR>("vkGetPhysicalDeviceFeatures2KHR");
    if (realFn == nullptr) {
        realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceFeatures2>("vkGetPhysicalDeviceFeatures2");
    }
    if (realFn != nullptr) {
        realFn(physicalDevice, pFeatures);
        PatchDivisorFeaturesChain(physicalDevice, pFeatures);
    }
}

VKAPI_ATTR void VKAPI_CALL ShimGetPhysicalDeviceProperties2(
    VkPhysicalDevice physicalDevice, VkPhysicalDeviceProperties2 *pProperties) {
    auto realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceProperties2>("vkGetPhysicalDeviceProperties2");
    if (realFn != nullptr) {
        realFn(physicalDevice, pProperties);
        PatchDivisorPropertiesChain(physicalDevice, pProperties);
    }
}

VKAPI_ATTR void VKAPI_CALL ShimGetPhysicalDeviceProperties2KHR(
    VkPhysicalDevice physicalDevice, VkPhysicalDeviceProperties2 *pProperties) {
    auto realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceProperties2KHR>("vkGetPhysicalDeviceProperties2KHR");
    if (realFn == nullptr) {
        realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceProperties2>("vkGetPhysicalDeviceProperties2");
    }
    if (realFn != nullptr) {
        realFn(physicalDevice, pProperties);
        PatchDivisorPropertiesChain(physicalDevice, pProperties);
    }
}

struct ScopedUnlinkPNext {
    VkBaseOutStructure *prev = nullptr;
    VkBaseOutStructure *removed = nullptr;
    const void **headField = nullptr;

    void Unlink(const void **pHead, uint32_t targetStype) {
        if (pHead == nullptr || *pHead == nullptr) {
            return;
        }
        auto *cur = const_cast<VkBaseOutStructure *>(
            reinterpret_cast<const VkBaseOutStructure *>(*pHead));
        VkBaseOutStructure *previous = nullptr;
        while (cur != nullptr) {
            if (static_cast<uint32_t>(cur->sType) == targetStype) {
                removed = cur;
                if (previous == nullptr) {
                    headField = pHead;
                    *pHead = cur->pNext;
                } else {
                    prev = previous;
                    previous->pNext = cur->pNext;
                }
                return;
            }
            previous = cur;
            cur = cur->pNext;
        }
    }

    ~ScopedUnlinkPNext() {
        if (removed == nullptr) {
            return;
        }
        if (headField != nullptr) {
            *headField = removed;
        } else if (prev != nullptr) {
            prev->pNext = removed;
        }
    }
};

VKAPI_ATTR VkResult VKAPI_CALL ShimCreateDevice(
    VkPhysicalDevice physicalDevice,
    const VkDeviceCreateInfo *pCreateInfo,
    const VkAllocationCallbacks *pAllocator,
    VkDevice *pDevice) {
    auto realCreate = ResolveInstanceProc<PFN_vkCreateDevice>("vkCreateDevice");
    if (realCreate == nullptr) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    if (pCreateInfo == nullptr) {
        return realCreate(physicalDevice, pCreateInfo, pAllocator, pDevice);
    }

    const PhysicalDeviceCaps caps = ProbePhysicalDeviceCaps(physicalDevice);
    VkDeviceCreateInfo patched = *pCreateInfo;
    std::vector<const char *> filteredExts;
    ScopedUnlinkPNext unlinker;
    bool emulateDivisor = false;

    if (!caps.hasExtDivisor) {
        filteredExts.reserve(pCreateInfo->enabledExtensionCount);
        bool sawExtDivisor = false;
        bool hasKhrAlready = false;
        for (uint32_t i = 0; i < pCreateInfo->enabledExtensionCount; ++i) {
            const char *ext = pCreateInfo->ppEnabledExtensionNames[i];
            if (ext != nullptr && std::strcmp(ext, kKhrDivisorName) == 0) {
                hasKhrAlready = true;
            }
        }
        for (uint32_t i = 0; i < pCreateInfo->enabledExtensionCount; ++i) {
            const char *ext = pCreateInfo->ppEnabledExtensionNames[i];
            if (ext != nullptr && std::strcmp(ext, kExtDivisorName) == 0) {
                sawExtDivisor = true;
                if (caps.hasKhrDivisor && !hasKhrAlready) {
                    filteredExts.push_back(kKhrDivisorName);
                    hasKhrAlready = true;
                }
                continue;
            }
            filteredExts.push_back(ext);
        }
        if (sawExtDivisor) {
            patched.enabledExtensionCount = static_cast<uint32_t>(filteredExts.size());
            patched.ppEnabledExtensionNames = filteredExts.empty() ? nullptr : filteredExts.data();
            if (!caps.hasKhrDivisor) {
                emulateDivisor = true;
                unlinker.Unlink(&patched.pNext, kStypeDivisorFeaturesExt);
                std::fprintf(stderr,
                             "[HHMCL/Vulkan] Emulating VK_EXT_vertex_attribute_divisor (divisor=1 core rate) on Maleoon/OHOS\n");
                std::fflush(stderr);
            } else {
                std::fprintf(stderr,
                             "[HHMCL/Vulkan] Bridging VK_EXT_vertex_attribute_divisor -> native VK_KHR_vertex_attribute_divisor\n");
                std::fflush(stderr);
            }
        }
    }

    VkResult res = realCreate(physicalDevice, &patched, pAllocator, pDevice);
    if (res == VK_SUCCESS && pDevice != nullptr && *pDevice != VK_NULL_HANDLE) {
        DeviceDispatch dispatch{};
        dispatch.emulateDivisor = emulateDivisor;
        PFN_vkGetDeviceProcAddr getDev = nullptr;
        {
            std::lock_guard<std::mutex> lock(gVkMutex);
            getDev = gRealGetDeviceProcAddr;
        }
        if (getDev != nullptr) {
            dispatch.createGraphicsPipelines = reinterpret_cast<PFN_vkCreateGraphicsPipelines>(
                getDev(*pDevice, "vkCreateGraphicsPipelines"));
            dispatch.createSwapchain = reinterpret_cast<PFN_vkCreateSwapchainKHR>(
                getDev(*pDevice, "vkCreateSwapchainKHR"));
            dispatch.destroyDevice = reinterpret_cast<PFN_vkDestroyDevice>(
                getDev(*pDevice, "vkDestroyDevice"));
        }
        if (dispatch.createGraphicsPipelines == nullptr) {
            dispatch.createGraphicsPipelines = ResolveInstanceProc<PFN_vkCreateGraphicsPipelines>(
                "vkCreateGraphicsPipelines");
        }
        if (dispatch.createSwapchain == nullptr) {
            dispatch.createSwapchain = ResolveInstanceProc<PFN_vkCreateSwapchainKHR>(
                "vkCreateSwapchainKHR");
        }
        if (dispatch.destroyDevice == nullptr) {
            dispatch.destroyDevice = ResolveInstanceProc<PFN_vkDestroyDevice>("vkDestroyDevice");
        }
        std::lock_guard<std::mutex> lock(gVkMutex);
        gDeviceDispatch[*pDevice] = dispatch;
    }
    return res;
}

VKAPI_ATTR void VKAPI_CALL ShimDestroyDevice(
    VkDevice device, const VkAllocationCallbacks *pAllocator) {
    PFN_vkDestroyDevice realDestroy = nullptr;
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        auto it = gDeviceDispatch.find(device);
        if (it != gDeviceDispatch.end()) {
            realDestroy = it->second.destroyDevice;
            gDeviceDispatch.erase(it);
        }
    }
    if (realDestroy == nullptr) {
        realDestroy = ResolveInstanceProc<PFN_vkDestroyDevice>("vkDestroyDevice");
    }
    if (realDestroy != nullptr) {
        realDestroy(device, pAllocator);
    }
}

VKAPI_ATTR VkResult VKAPI_CALL ShimCreateGraphicsPipelines(
    VkDevice device,
    VkPipelineCache pipelineCache,
    uint32_t createInfoCount,
    const VkGraphicsPipelineCreateInfo *pCreateInfos,
    const VkAllocationCallbacks *pAllocator,
    VkPipeline *pPipelines) {
    DeviceDispatch dispatch{};
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        auto it = gDeviceDispatch.find(device);
        if (it != gDeviceDispatch.end()) {
            dispatch = it->second;
        }
    }
    if (dispatch.createGraphicsPipelines == nullptr) {
        dispatch.createGraphicsPipelines = ResolveInstanceProc<PFN_vkCreateGraphicsPipelines>(
            "vkCreateGraphicsPipelines");
    }
    if (dispatch.createGraphicsPipelines == nullptr) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    if (!dispatch.emulateDivisor || pCreateInfos == nullptr || createInfoCount == 0) {
        return dispatch.createGraphicsPipelines(
            device, pipelineCache, createInfoCount, pCreateInfos, pAllocator, pPipelines);
    }

    std::vector<VkGraphicsPipelineCreateInfo> patchedInfos(pCreateInfos, pCreateInfos + createInfoCount);
    std::vector<VkPipelineVertexInputStateCreateInfo> patchedVertexStates(createInfoCount);
    std::vector<ScopedUnlinkPNext> unlinkers(createInfoCount);
    static bool sWarnedNonUnitDivisor = false;

    for (uint32_t i = 0; i < createInfoCount; ++i) {
        const VkPipelineVertexInputStateCreateInfo *vis = patchedInfos[i].pVertexInputState;
        if (vis == nullptr || vis->pNext == nullptr) {
            continue;
        }
        bool foundDivisor = false;
        for (const VkBaseInStructure *node = reinterpret_cast<const VkBaseInStructure *>(vis->pNext);
             node != nullptr; node = node->pNext) {
            if (static_cast<uint32_t>(node->sType) == kStypeDivisorPipelineStateExt) {
                foundDivisor = true;
                const auto *divState = reinterpret_cast<const DivisorPipelineStateStruct *>(node);
                if (!sWarnedNonUnitDivisor && divState->pVertexBindingDivisors != nullptr) {
                    for (uint32_t d = 0; d < divState->vertexBindingDivisorCount; ++d) {
                        if (divState->pVertexBindingDivisors[d].divisor != 1u) {
                            sWarnedNonUnitDivisor = true;
                            std::fprintf(stderr,
                                         "[HHMCL/Vulkan] WARN: pipeline requested vertex divisor=%u (emulated as 1)\n",
                                         divState->pVertexBindingDivisors[d].divisor);
                            std::fflush(stderr);
                            break;
                        }
                    }
                }
                break;
            }
        }
        if (foundDivisor) {
            patchedVertexStates[i] = *vis;
            unlinkers[i].Unlink(&patchedVertexStates[i].pNext, kStypeDivisorPipelineStateExt);
            patchedInfos[i].pVertexInputState = &patchedVertexStates[i];
        }
    }

    return dispatch.createGraphicsPipelines(
        device, pipelineCache, createInfoCount, patchedInfos.data(), pAllocator, pPipelines);
}

VKAPI_ATTR VkResult VKAPI_CALL ShimGetPhysicalDeviceSurfaceCapabilitiesKHR(
    VkPhysicalDevice physicalDevice,
    VkSurfaceKHR surface,
    VkSurfaceCapabilitiesKHR *pSurfaceCapabilities) {
    auto realFn = ResolveInstanceProc<PFN_vkGetPhysicalDeviceSurfaceCapabilitiesKHR>(
        "vkGetPhysicalDeviceSurfaceCapabilitiesKHR");
    if (realFn == nullptr) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    VkResult res = realFn(physicalDevice, surface, pSurfaceCapabilities);
    if (res != VK_SUCCESS || pSurfaceCapabilities == nullptr) {
        return res;
    }
    static uint32_t sCapsLogCount = 0;
    const VkSurfaceTransformFlagBitsKHR origTransform = pSurfaceCapabilities->currentTransform;
    const bool identitySupported =
        (pSurfaceCapabilities->supportedTransforms & VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR) != 0;
    if (identitySupported && origTransform != VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR) {
        pSurfaceCapabilities->currentTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
    }
    if (sCapsLogCount < 6) {
        ++sCapsLogCount;
        std::fprintf(stderr,
                     "[HHMCL/Vulkan] SurfaceCaps: origTransform=0x%x -> 0x%x supported=0x%x current=%ux%u min=%ux%u max=%ux%u\n",
                     static_cast<unsigned>(origTransform),
                     static_cast<unsigned>(pSurfaceCapabilities->currentTransform),
                     static_cast<unsigned>(pSurfaceCapabilities->supportedTransforms),
                     pSurfaceCapabilities->currentExtent.width,
                     pSurfaceCapabilities->currentExtent.height,
                     pSurfaceCapabilities->minImageExtent.width,
                     pSurfaceCapabilities->minImageExtent.height,
                     pSurfaceCapabilities->maxImageExtent.width,
                     pSurfaceCapabilities->maxImageExtent.height);
        std::fflush(stderr);
    }
    return res;
}

VKAPI_ATTR VkResult VKAPI_CALL ShimCreateSwapchainKHR(
    VkDevice device,
    const VkSwapchainCreateInfoKHR *pCreateInfo,
    const VkAllocationCallbacks *pAllocator,
    VkSwapchainKHR *pSwapchain) {
    PFN_vkCreateSwapchainKHR realCreate = nullptr;
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        auto it = gDeviceDispatch.find(device);
        if (it != gDeviceDispatch.end()) {
            realCreate = it->second.createSwapchain;
        }
    }
    if (realCreate == nullptr) {
        realCreate = ResolveInstanceProc<PFN_vkCreateSwapchainKHR>("vkCreateSwapchainKHR");
    }
    if (realCreate == nullptr) {
        return VK_ERROR_INITIALIZATION_FAILED;
    }
    if (pCreateInfo == nullptr) {
        return realCreate(device, pCreateInfo, pAllocator, pSwapchain);
    }
    VkSwapchainCreateInfoKHR patched = *pCreateInfo;
    const VkSurfaceTransformFlagBitsKHR origTransform = patched.preTransform;
    if (origTransform != VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR) {
        patched.preTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
    }
    std::fprintf(stderr,
                 "[HHMCL/Vulkan] SwapchainCreate: extent=%ux%u format=%d colorSpace=%d preTransform=0x%x->0x%x compositeAlpha=0x%x\n",
                 patched.imageExtent.width, patched.imageExtent.height,
                 static_cast<int>(patched.imageFormat),
                 static_cast<int>(patched.imageColorSpace),
                 static_cast<unsigned>(origTransform),
                 static_cast<unsigned>(patched.preTransform),
                 static_cast<unsigned>(patched.compositeAlpha));
    std::fflush(stderr);
    return realCreate(device, &patched, pAllocator, pSwapchain);
}

} // namespace

extern "C" {

__attribute__((visibility("default")))
VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vkGetDeviceProcAddr(VkDevice device, const char *pName) {
    if (pName == nullptr) {
        return nullptr;
    }
    if (std::strcmp(pName, "vkGetDeviceProcAddr") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&vkGetDeviceProcAddr);
    }
    if (std::strcmp(pName, "vkDestroyDevice") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimDestroyDevice);
    }
    if (std::strcmp(pName, "vkCreateGraphicsPipelines") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimCreateGraphicsPipelines);
    }
    if (std::strcmp(pName, "vkCreateSwapchainKHR") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimCreateSwapchainKHR);
    }

    PFN_vkGetDeviceProcAddr realGetDev = nullptr;
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        if (!EnsureRealVulkanLoadedLocked()) {
            return nullptr;
        }
        realGetDev = gRealGetDeviceProcAddr;
    }
    return realGetDev != nullptr ? realGetDev(device, pName) : nullptr;
}

__attribute__((visibility("default")))
VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL vkGetInstanceProcAddr(VkInstance instance, const char *pName) {
    if (pName == nullptr) {
        return nullptr;
    }
    PFN_vkGetInstanceProcAddr realGetInst = nullptr;
    {
        std::lock_guard<std::mutex> lock(gVkMutex);
        if (!EnsureRealVulkanLoadedLocked()) {
            return nullptr;
        }
        if (instance != VK_NULL_HANDLE) {
            gLastInstance = instance;
        }
        realGetInst = gRealGetInstanceProcAddr;
    }

    if (std::strcmp(pName, "vkGetInstanceProcAddr") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&vkGetInstanceProcAddr);
    }
    if (std::strcmp(pName, "vkGetDeviceProcAddr") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&vkGetDeviceProcAddr);
    }
    if (std::strcmp(pName, "vkEnumerateDeviceExtensionProperties") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimEnumerateDeviceExtensionProperties);
    }
    if (std::strcmp(pName, "vkGetPhysicalDeviceFeatures2") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimGetPhysicalDeviceFeatures2);
    }
    if (std::strcmp(pName, "vkGetPhysicalDeviceFeatures2KHR") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimGetPhysicalDeviceFeatures2KHR);
    }
    if (std::strcmp(pName, "vkGetPhysicalDeviceProperties2") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimGetPhysicalDeviceProperties2);
    }
    if (std::strcmp(pName, "vkGetPhysicalDeviceProperties2KHR") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimGetPhysicalDeviceProperties2KHR);
    }
    if (std::strcmp(pName, "vkCreateDevice") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimCreateDevice);
    }
    if (std::strcmp(pName, "vkDestroyDevice") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimDestroyDevice);
    }
    if (std::strcmp(pName, "vkCreateGraphicsPipelines") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimCreateGraphicsPipelines);
    }
    if (std::strcmp(pName, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimGetPhysicalDeviceSurfaceCapabilitiesKHR);
    }
    if (std::strcmp(pName, "vkCreateSwapchainKHR") == 0) {
        return reinterpret_cast<PFN_vkVoidFunction>(&ShimCreateSwapchainKHR);
    }
    return realGetInst != nullptr ? realGetInst(instance, pName) : nullptr;
}

} // extern "C"
