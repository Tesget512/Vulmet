#include "vulmet_vulkan_probe.h"

#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

/* Minimal Vulkan 1.1/1.2/1.3/EXT ABI definitions (Khronos spec-fixed sType constants and layouts). */
typedef uint32_t VkBool32;
typedef uint32_t VkFlags;
typedef int32_t VkResult;
typedef void *VkInstance;
typedef void *VkPhysicalDevice;

#define VK_SUCCESS 0
#define VK_MAKE_API_VERSION(v, maj, min, pat) ((((uint32_t)(v)) << 29) | (((uint32_t)(maj)) << 22) | (((uint32_t)(min)) << 12) | ((uint32_t)(pat)))
#define VK_API_VERSION_1_3 VK_MAKE_API_VERSION(0, 1, 3, 0)

#define VK_STRUCTURE_TYPE_APPLICATION_INFO                                  0
#define VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO                              1
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2                        1000059000
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2                      1000059001
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES               49
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES               51
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES               53
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES             54
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES                 1000196000
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_PROPERTIES  1000225000
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR   1000506000
#define VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT8_FEATURES_EXT        1000567000

typedef struct {
    int32_t sType;
    const void *pNext;
    const char *pApplicationName;
    uint32_t applicationVersion;
    const char *pEngineName;
    uint32_t engineVersion;
    uint32_t apiVersion;
} VkApplicationInfo;

typedef struct {
    int32_t sType;
    const void *pNext;
    VkFlags flags;
    const VkApplicationInfo *pApplicationInfo;
    uint32_t enabledLayerCount;
    const char *const *ppEnabledLayerNames;
    uint32_t enabledExtensionCount;
    const char *const *ppEnabledExtensionNames;
} VkInstanceCreateInfo;

typedef struct {
    char extensionName[256];
    uint32_t specVersion;
} VkExtensionProperties;

typedef struct {
    uint32_t apiVersion;
    uint32_t driverVersion;
    uint32_t vendorID;
    uint32_t deviceID;
    uint32_t deviceType;
    char deviceName[256];
    uint8_t pipelineCacheUUID[16];
    uint8_t limitsAndSparsePadding[600]; /* > sizeof(VkPhysicalDeviceLimits) + sizeof(VkPhysicalDeviceSparseProperties) */
} VkPhysicalDevicePropertiesPadded;

typedef struct {
    int32_t sType;
    void *pNext;
    VkPhysicalDevicePropertiesPadded properties;
} VkPhysicalDeviceProperties2Padded;

typedef struct {
    uint8_t major, minor, subminor, patch;
} VkConformanceVersion;

typedef struct {
    int32_t sType;
    void *pNext;
    uint32_t driverID;
    char driverName[256];
    char driverInfo[256];
    VkConformanceVersion conformanceVersion;
} VkPhysicalDeviceDriverProperties;

typedef struct {
    int32_t sType;
    void *pNext;
    uint32_t minSubgroupSize;
    uint32_t maxSubgroupSize;
    uint32_t maxComputeWorkgroupSubgroups;
    VkFlags requiredSubgroupSizeStages;
} VkPhysicalDeviceSubgroupSizeControlProperties;

typedef struct {
    int32_t sType;
    void *pNext;
    uint32_t minSubgroupSize;
    uint32_t maxSubgroupSize;
    uint32_t maxComputeWorkgroupSubgroups;
    VkFlags requiredSubgroupSizeStages;
    uint32_t maxInlineUniformBlockSize;
    uint32_t maxPerStageDescriptorInlineUniformBlocks;
    uint32_t maxPerStageDescriptorUpdateAfterBindInlineUniformBlocks;
    uint32_t maxDescriptorSetInlineUniformBlocks;
    uint32_t maxDescriptorSetUpdateAfterBindInlineUniformBlocks;
    uint32_t maxInlineUniformTotalSize;
    VkBool32 integerDotProduct8BitUnsignedAccelerated;
    VkBool32 integerDotProduct8BitSignedAccelerated;
    VkBool32 integerDotProduct8BitMixedSignednessAccelerated;
    VkBool32 integerDotProduct4x8BitPackedUnsignedAccelerated;
    VkBool32 integerDotProduct4x8BitPackedSignedAccelerated;
    VkBool32 integerDotProduct4x8BitPackedMixedSignednessAccelerated;
    VkBool32 integerDotProduct16BitUnsignedAccelerated;
    VkBool32 integerDotProduct16BitSignedAccelerated;
    VkBool32 integerDotProduct16BitMixedSignednessAccelerated;
    VkBool32 integerDotProduct32BitUnsignedAccelerated;
    VkBool32 integerDotProduct32BitSignedAccelerated;
    VkBool32 integerDotProduct32BitMixedSignednessAccelerated;
    VkBool32 integerDotProduct64BitUnsignedAccelerated;
    VkBool32 integerDotProduct64BitSignedAccelerated;
    VkBool32 integerDotProduct64BitMixedSignednessAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating8BitUnsignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating8BitSignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating8BitMixedSignednessAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating4x8BitPackedUnsignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating4x8BitPackedSignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating4x8BitPackedMixedSignednessAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating16BitUnsignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating16BitSignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating16BitMixedSignednessAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating32BitUnsignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating32BitSignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating32BitMixedSignednessAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating64BitUnsignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating64BitSignedAccelerated;
    VkBool32 integerDotProductAccumulatingSaturating64BitMixedSignednessAccelerated;
    uint64_t storageTexelBufferOffsetAlignmentBytes;
    VkBool32 storageTexelBufferOffsetSingleTexelAlignment;
    uint64_t uniformTexelBufferOffsetAlignmentBytes;
    VkBool32 uniformTexelBufferOffsetSingleTexelAlignment;
    uint64_t maxBufferSize;
} VkPhysicalDeviceVulkan13Properties;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 features[55]; /* VkPhysicalDeviceFeatures has 55 VkBool32 fields */
} VkPhysicalDeviceFeatures2Min;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 storageBuffer16BitAccess;
    VkBool32 uniformAndStorageBuffer16BitAccess;
    VkBool32 storagePushConstant16;
    VkBool32 storageInputOutput16;
    VkBool32 multiview;
    VkBool32 multiviewGeometryShader;
    VkBool32 multiviewTessellationShader;
    VkBool32 variablePointersStorageBuffer;
    VkBool32 variablePointers;
    VkBool32 protectedMemory;
    VkBool32 samplerYcbcrConversion;
    VkBool32 shaderDrawParameters;
} VkPhysicalDeviceVulkan11Features;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 samplerMirrorClampToEdge;
    VkBool32 drawIndirectCount;
    VkBool32 storageBuffer8BitAccess;
    VkBool32 uniformAndStorageBuffer8BitAccess;
    VkBool32 storagePushConstant8;
    VkBool32 shaderBufferInt64Atomics;
    VkBool32 shaderSharedInt64Atomics;
    VkBool32 shaderFloat16;
    VkBool32 shaderInt8;
    VkBool32 restPadding[40];
} VkPhysicalDeviceVulkan12Features;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 robustImageAccess;
    VkBool32 inlineUniformBlock;
    VkBool32 descriptorBindingInlineUniformBlockUpdateAfterBind;
    VkBool32 pipelineCreationCacheControl;
    VkBool32 privateData;
    VkBool32 shaderDemoteToHelperInvocation;
    VkBool32 shaderTerminateInvocation;
    VkBool32 subgroupSizeControl;
    VkBool32 computeFullSubgroups;
    VkBool32 synchronization2;
    VkBool32 textureCompressionASTC_HDR;
    VkBool32 shaderZeroInitializeWorkgroupMemory;
    VkBool32 dynamicRendering;
    VkBool32 shaderIntegerDotProduct;
    VkBool32 maintenance4;
} VkPhysicalDeviceVulkan13Features;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 cooperativeMatrix;
    VkBool32 cooperativeMatrixRobustBufferAccess;
} VkPhysicalDeviceCooperativeMatrixFeaturesKHR;

typedef struct {
    int32_t sType;
    void *pNext;
    VkBool32 shaderFloat8;
    VkBool32 shaderFloat8CooperativeMatrix;
} VkPhysicalDeviceShaderFloat8FeaturesEXT;

typedef void *(*PFN_vkGetInstanceProcAddr)(VkInstance, const char *);
typedef VkResult (*PFN_vkCreateInstance)(const VkInstanceCreateInfo *, const void *, VkInstance *);
typedef void (*PFN_vkDestroyInstance)(VkInstance, const void *);
typedef VkResult (*PFN_vkEnumeratePhysicalDevices)(VkInstance, uint32_t *, VkPhysicalDevice *);
typedef void (*PFN_vkGetPhysicalDeviceProperties2)(VkPhysicalDevice, void *);
typedef void (*PFN_vkGetPhysicalDeviceFeatures2)(VkPhysicalDevice, void *);
typedef VkResult (*PFN_vkEnumerateDeviceExtensionProperties)(VkPhysicalDevice, const char *, uint32_t *, VkExtensionProperties *);

void vulmet_probe_vulkan_fsr4_caps(const char *loaderPath, const char *icdJSONPath, VulmetVulkanFSR4CapsC *outCaps)
{
    if (!outCaps) return;
    memset(outCaps, 0, sizeof(*outCaps));

    if (!loaderPath || !loaderPath[0] || !icdJSONPath || !icdJSONPath[0]) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "Missing loaderPath or icdJSONPath");
        return;
    }

    char *prevICD = NULL;
    const char *curICD = getenv("VK_ICD_FILENAMES");
    if (curICD) prevICD = strdup(curICD);
    setenv("VK_ICD_FILENAMES", icdJSONPath, 1);

    void *lib = dlopen(loaderPath, RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "dlopen failed: %s", dlerror() ? dlerror() : "unknown");
        goto restore_env;
    }

    PFN_vkGetInstanceProcAddr gipa = (PFN_vkGetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
    if (!gipa) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "vkGetInstanceProcAddr not found");
        goto close_lib;
    }

    PFN_vkCreateInstance createInst = (PFN_vkCreateInstance)gipa(NULL, "vkCreateInstance");
    if (!createInst) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "vkCreateInstance not found");
        goto close_lib;
    }

    VkApplicationInfo app;
    memset(&app, 0, sizeof(app));
    app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    app.pApplicationName = "vulmet-fsr4-probe";
    app.apiVersion = VK_API_VERSION_1_3;

    VkInstanceCreateInfo ici;
    memset(&ici, 0, sizeof(ici));
    ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ici.pApplicationInfo = &app;

    VkInstance inst = NULL;
    VkResult res = createInst(&ici, NULL, &inst);
    if (res != VK_SUCCESS || !inst) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "vkCreateInstance failed (VkResult=%d)", res);
        goto close_lib;
    }

    PFN_vkDestroyInstance destroyInst = (PFN_vkDestroyInstance)gipa(inst, "vkDestroyInstance");
    PFN_vkEnumeratePhysicalDevices enumDevs = (PFN_vkEnumeratePhysicalDevices)gipa(inst, "vkEnumeratePhysicalDevices");
    PFN_vkGetPhysicalDeviceProperties2 getProps2 = (PFN_vkGetPhysicalDeviceProperties2)gipa(inst, "vkGetPhysicalDeviceProperties2");
    PFN_vkGetPhysicalDeviceFeatures2 getFeats2 = (PFN_vkGetPhysicalDeviceFeatures2)gipa(inst, "vkGetPhysicalDeviceFeatures2");
    PFN_vkEnumerateDeviceExtensionProperties enumExts = (PFN_vkEnumerateDeviceExtensionProperties)gipa(inst, "vkEnumerateDeviceExtensionProperties");

    uint32_t devCount = 0;
    if (!enumDevs || enumDevs(inst, &devCount, NULL) != VK_SUCCESS || devCount == 0) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "No Vulkan physical devices enumerated");
        goto destroy_inst;
    }

    VkPhysicalDevice devs[8];
    if (devCount > 8) devCount = 8;
    if (enumDevs(inst, &devCount, devs) != VK_SUCCESS || devCount == 0) {
        snprintf(outCaps->errorMessage, sizeof(outCaps->errorMessage), "Failed to fetch Vulkan physical devices");
        goto destroy_inst;
    }

    /* Prefer AMD discrete GPU if multiple devices exist */
    VkPhysicalDevice chosen = devs[0];
    for (uint32_t i = 0; i < devCount; i++) {
        VkPhysicalDeviceProperties2Padded p2;
        memset(&p2, 0, sizeof(p2));
        p2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
        getProps2(devs[i], &p2);
        if (p2.properties.vendorID == 0x1002 && p2.properties.deviceType == 2) {
            chosen = devs[i];
            break;
        }
        if (p2.properties.vendorID == 0x1002) {
            chosen = devs[i];
        }
    }

    VkPhysicalDeviceDriverProperties drv;
    memset(&drv, 0, sizeof(drv));
    drv.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES;

    VkPhysicalDeviceVulkan13Properties v13p;
    memset(&v13p, 0, sizeof(v13p));
    v13p.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES;
    v13p.pNext = &drv;

    VkPhysicalDeviceSubgroupSizeControlProperties sg;
    memset(&sg, 0, sizeof(sg));
    sg.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_PROPERTIES;
    sg.pNext = &v13p;

    VkPhysicalDeviceProperties2Padded props2;
    memset(&props2, 0, sizeof(props2));
    props2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
    props2.pNext = &sg;
    getProps2(chosen, &props2);

    outCaps->vendorID = props2.properties.vendorID;
    outCaps->deviceID = props2.properties.deviceID;
    outCaps->deviceType = props2.properties.deviceType;
    outCaps->apiVersion = props2.properties.apiVersion;
    outCaps->driverID = drv.driverID;
    strncpy(outCaps->deviceName, props2.properties.deviceName, sizeof(outCaps->deviceName) - 1);
    strncpy(outCaps->driverName, drv.driverName, sizeof(outCaps->driverName) - 1);
    strncpy(outCaps->driverInfo, drv.driverInfo, sizeof(outCaps->driverInfo) - 1);
    outCaps->minSubgroupSize = sg.minSubgroupSize ? sg.minSubgroupSize : v13p.minSubgroupSize;
    outCaps->maxSubgroupSize = sg.maxSubgroupSize ? sg.maxSubgroupSize : v13p.maxSubgroupSize;
    outCaps->dot4x8SignedAccelerated = v13p.integerDotProduct4x8BitPackedSignedAccelerated ? 1 : 0;
    outCaps->dot4x8UnsignedAccelerated = v13p.integerDotProduct4x8BitPackedUnsignedAccelerated ? 1 : 0;

    uint32_t extCount = 0;
    if (enumExts && enumExts(chosen, NULL, &extCount, NULL) == VK_SUCCESS && extCount > 0) {
        VkExtensionProperties *exts = (VkExtensionProperties *)calloc(extCount, sizeof(*exts));
        if (exts && enumExts(chosen, NULL, &extCount, exts) == VK_SUCCESS) {
            outCaps->totalDeviceExtensions = extCount;
            for (uint32_t i = 0; i < extCount; i++) {
                const char *n = exts[i].extensionName;
                if (strcmp(n, "VK_KHR_fragment_shading_rate") == 0) outCaps->hasFragmentShadingRate = 1;
                else if (strcmp(n, "VK_KHR_shader_integer_dot_product") == 0) outCaps->hasShaderIntegerDotProduct = 1;
                else if (strcmp(n, "VK_KHR_shader_float16_int8") == 0) outCaps->hasShaderFloat16Int8Ext = 1;
                else if (strcmp(n, "VK_KHR_8bit_storage") == 0) outCaps->has8BitStorage = 1;
                else if (strcmp(n, "VK_KHR_16bit_storage") == 0) outCaps->has16BitStorage = 1;
                else if (strcmp(n, "VK_KHR_cooperative_matrix") == 0) outCaps->hasCooperativeMatrix = 1;
                else if (strcmp(n, "VK_EXT_shader_float8") == 0 || strcmp(n, "VK_KHR_shader_float8") == 0) outCaps->hasShaderFloat8 = 1;
            }
        }
        free(exts);
    }

    VkPhysicalDeviceVulkan11Features v11f;
    memset(&v11f, 0, sizeof(v11f));
    v11f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES;

    VkPhysicalDeviceVulkan12Features v12f;
    memset(&v12f, 0, sizeof(v12f));
    v12f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
    v12f.pNext = &v11f;

    VkPhysicalDeviceVulkan13Features v13f;
    memset(&v13f, 0, sizeof(v13f));
    v13f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES;
    v13f.pNext = &v12f;

    void *chain = &v13f;
    VkPhysicalDeviceCooperativeMatrixFeaturesKHR cmf;
    memset(&cmf, 0, sizeof(cmf));
    if (outCaps->hasCooperativeMatrix) {
        cmf.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COOPERATIVE_MATRIX_FEATURES_KHR;
        cmf.pNext = chain;
        chain = &cmf;
    }

    VkPhysicalDeviceShaderFloat8FeaturesEXT f8f;
    memset(&f8f, 0, sizeof(f8f));
    if (outCaps->hasShaderFloat8) {
        f8f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT8_FEATURES_EXT;
        f8f.pNext = chain;
        chain = &f8f;
    }

    VkPhysicalDeviceFeatures2Min feats2;
    memset(&feats2, 0, sizeof(feats2));
    feats2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
    feats2.pNext = chain;
    getFeats2(chosen, &feats2);

    outCaps->shaderFloat16 = v12f.shaderFloat16 ? 1 : 0;
    outCaps->shaderInt8 = v12f.shaderInt8 ? 1 : 0;
    if (v11f.storageBuffer16BitAccess) outCaps->has16BitStorage = 1;
    if (v12f.storageBuffer8BitAccess) outCaps->has8BitStorage = 1;
    if (v13f.shaderIntegerDotProduct) outCaps->hasShaderIntegerDotProduct = 1;
    if (outCaps->hasCooperativeMatrix) outCaps->cooperativeMatrixFeature = cmf.cooperativeMatrix ? 1 : 0;
    if (outCaps->hasShaderFloat8) {
        outCaps->shaderFloat8Feature = f8f.shaderFloat8 ? 1 : 0;
        outCaps->shaderFloat8CoopMatFeature = f8f.shaderFloat8CooperativeMatrix ? 1 : 0;
    }
    outCaps->ok = 1;

destroy_inst:
    if (destroyInst && inst) destroyInst(inst, NULL);
close_lib:
    dlclose(lib);
restore_env:
    if (prevICD) {
        setenv("VK_ICD_FILENAMES", prevICD, 1);
        free(prevICD);
    } else {
        unsetenv("VK_ICD_FILENAMES");
    }
}
