#ifndef VULMET_CVULKAN_PROBE_H
#define VULMET_CVULKAN_PROBE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VulmetVulkanFSR4CapsC {
    int32_t ok;
    char errorMessage[256];
    uint32_t vendorID;
    uint32_t deviceID;
    uint32_t deviceType; /* 1=integrated, 2=discrete, 3=virtual, 4=cpu */
    uint32_t apiVersion;
    uint32_t driverID;
    char deviceName[256];
    char driverName[256];
    char driverInfo[256];
    uint32_t totalDeviceExtensions;
    uint32_t minSubgroupSize;
    uint32_t maxSubgroupSize;
    uint8_t hasFragmentShadingRate;
    uint8_t hasShaderIntegerDotProduct;
    uint8_t dot4x8SignedAccelerated;
    uint8_t dot4x8UnsignedAccelerated;
    uint8_t hasShaderFloat16Int8Ext;
    uint8_t shaderFloat16;
    uint8_t shaderInt8;
    uint8_t has8BitStorage;
    uint8_t has16BitStorage;
    uint8_t hasCooperativeMatrix;
    uint8_t cooperativeMatrixFeature;
    uint8_t hasShaderFloat8;
    uint8_t shaderFloat8Feature;
    uint8_t shaderFloat8CoopMatFeature;
} VulmetVulkanFSR4CapsC;

/* Probes physical device[0] via libvulkan.1.dylib + accelvk_icd.json (pure read-only). */
void vulmet_probe_vulkan_fsr4_caps(const char *loaderPath, const char *icdJSONPath, VulmetVulkanFSR4CapsC *outCaps);

#ifdef __cplusplus
}
#endif

#endif /* VULMET_CVULKAN_PROBE_H */
