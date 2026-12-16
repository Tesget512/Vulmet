/*
 * Vulmet Open-Source AMD GPU Services (amd_ags_x64.dll) Compatibility Shim
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Dynamically enumerates real AMD (0x1002) hardware adapters via DXGI and reads
 * Radeon driver version metadata from Wine's Display Class registry so games
 * using AGS 5.x/6.x receive accurate AMD GPU/driver version info on AccelVK
 * (RADV) without requiring proprietary Windows kernel D3DKMT UMDRIVERNAME
 * queries. Private AMD DX12/DX11 extensions are honestly reported as 0.
 */

#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <dxgi1_4.h>
#include <d3d12.h>
#include <d3d11.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define AGS_MAKE_VERSION(major, minor, patch) (((unsigned int)(major) << 22) | ((unsigned int)(minor) << 12) | (unsigned int)(patch))
#define AGS_VERSION_6_2_0 AGS_MAKE_VERSION(6, 2, 0)

typedef enum AGSReturnCode {
    AGS_SUCCESS = 0,
    AGS_FAILURE = 1,
    AGS_INVALID_ARGS = 2,
    AGS_OUT_OF_MEMORY = 3,
    AGS_MISSING_D3D_DLL = 4,
    AGS_LEGACY_DRIVER = 5,
    AGS_NO_AMD_DRIVER_INSTALLED = 6,
    AGS_EXTENSION_NOT_SUPPORTED = 7,
    AGS_ADL_FAILURE = 8,
    AGS_DX_FAILURE = 9,
    AGS_D3DDEVICE_NOT_CREATED = 10
} AGSReturnCode;

typedef enum AGSDriverVersionResult {
    AGS_SOFTWAREVERSIONCHECK_OK = 0,
    AGS_SOFTWAREVERSIONCHECK_OLDER = 1,
    AGS_SOFTWAREVERSIONCHECK_UNDEFINED = 2
} AGSDriverVersionResult;

typedef enum AGSAsicFamily {
    AGSAsicFamily_Unknown = 0,
    AGSAsicFamily_PreGCN = 1,
    AGSAsicFamily_GCN1 = 2,
    AGSAsicFamily_GCN2 = 3,
    AGSAsicFamily_GCN3 = 4,
    AGSAsicFamily_GCN4 = 5,
    AGSAsicFamily_Vega = 6,
    AGSAsicFamily_RDNA = 7,
    AGSAsicFamily_RDNA2 = 8,
    AGSAsicFamily_RDNA3 = 9,
    AGSAsicFamily_RDNA4 = 10
} AGSAsicFamily;

typedef struct AGSRect {
    int offsetX;
    int offsetY;
    int width;
    int height;
} AGSRect;

typedef struct AGSDisplayInfo {
    char name[256];
    char displayDeviceName[32];
    unsigned int isPrimaryDisplay : 1;
    unsigned int HDR10 : 1;
    unsigned int dolbyVision : 1;
    unsigned int freesync : 1;
    unsigned int freesyncHDR : 1;
    unsigned int eyefinityInGroup : 1;
    unsigned int eyefinityPreferredDisplay : 1;
    unsigned int eyefinityInPortraitMode : 1;
    unsigned int reservedPadding : 24;
    int maxResolutionX;
    int maxResolutionY;
    float maxRefreshRate;
    AGSRect currentResolution;
    AGSRect visibleResolution;
    float currentRefreshRate;
    int eyefinityGridCoordX;
    int eyefinityGridCoordY;
    double chromaticityRedX;
    double chromaticityRedY;
    double chromaticityGreenX;
    double chromaticityGreenY;
    double chromaticityBlueX;
    double chromaticityBlueY;
    double chromaticityWhitePointX;
    double chromaticityWhitePointY;
    double screenDiffuseReflectance;
    double screenSpecularReflectance;
    double minLuminance;
    double maxLuminance;
    double avgLuminance;
    int logicalDisplayIndex;
    int adlAdapterIndex;
    int reserved;
} AGSDisplayInfo;

typedef struct AGSDeviceInfo {
    const char *adapterString;
    AGSAsicFamily asicFamily;
    unsigned int isAPU : 1;
    unsigned int isPrimaryDevice : 1;
    unsigned int isExternal : 1;
    unsigned int reservedPadding : 29;
    int vendorId;
    int deviceId;
    int revisionId;
    int numCUs;
    int numWGPs;
    int numROPs;
    int coreClock;
    int memoryClock;
    int memoryBandwidth;
    float teraFlops;
    unsigned long long localMemoryInBytes;
    unsigned long long sharedMemoryInBytes;
    int numDisplays;
    AGSDisplayInfo *displays;
    int eyefinityEnabled;
    int eyefinityGridWidth;
    int eyefinityGridHeight;
    int eyefinityResolutionX;
    int eyefinityResolutionY;
    int eyefinityBezelCompensated;
    int adlAdapterIndex;
    int reserved;
} AGSDeviceInfo;

typedef void *(__stdcall *AGS_ALLOC_CALLBACK)(size_t);
typedef void (__stdcall *AGS_FREE_CALLBACK)(void *);

typedef struct AGSConfiguration {
    AGS_ALLOC_CALLBACK allocCallback;
    AGS_FREE_CALLBACK freeCallback;
} AGSConfiguration;

typedef struct AGSGPUInfo {
    const char *driverVersion;
    const char *radeonSoftwareVersion;
    int numDevices;
    AGSDeviceInfo *devices;
} AGSGPUInfo;

typedef struct AGSDX12DeviceCreationParams {
    IDXGIAdapter *pAdapter;
    IID iid;
    D3D_FEATURE_LEVEL FeatureLevel;
} AGSDX12DeviceCreationParams;

typedef struct AGSDX12ExtensionParams {
    const WCHAR *pAppName;
    const WCHAR *pEngineName;
    unsigned int appVersion;
    unsigned int engineVersion;
    unsigned int uavSlot;
} AGSDX12ExtensionParams;

typedef struct AGSDX12ReturnedParams {
    ID3D12Device *pDevice;
    uint32_t extensionsSupported;
} AGSDX12ReturnedParams;

typedef struct AGSDX11DeviceCreationParams {
    IDXGIAdapter *pAdapter;
    D3D_DRIVER_TYPE DriverType;
    HMODULE Software;
    UINT Flags;
    const D3D_FEATURE_LEVEL *pFeatureLevels;
    UINT FeatureLevels;
    UINT SDKVersion;
    const DXGI_SWAP_CHAIN_DESC *pSwapChainDesc;
} AGSDX11DeviceCreationParams;

typedef struct AGSDX11ReturnedParams {
    ID3D11Device *pDevice;
    ID3D11DeviceContext *pImmediateContext;
    IDXGISwapChain *pSwapChain;
    D3D_FEATURE_LEVEL featureLevel;
    uint32_t extensionsSupported;
    unsigned int crossfireGPUCount;
    void *breadcrumbBuffer;
} AGSDX11ReturnedParams;

#define MAX_AGS_DEVICES 8
#define MAX_AGS_DISPLAYS 4

typedef struct VulmetAGSContext {
    AGS_ALLOC_CALLBACK alloc_cb;
    AGS_FREE_CALLBACK free_cb;
    int requested_version;
    int num_devices;
    char driver_version[256];
    char radeon_version[64];
    char adapter_names[MAX_AGS_DEVICES][256];
    AGSDisplayInfo displays[MAX_AGS_DEVICES][MAX_AGS_DISPLAYS];
    AGSDeviceInfo devices[MAX_AGS_DEVICES];
} VulmetAGSContext;

static void ags_log(const char *fmt, ...) {
    char log_path[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("VULMET_AGS_LOG", log_path, sizeof(log_path));
    if (n == 0 || n >= sizeof(log_path)) return;
    FILE *fp = fopen(log_path, "a");
    if (!fp) return;
    fprintf(fp, "[vulmet-ags pid=%lu tid=%lu] ",
            (unsigned long)GetCurrentProcessId(),
            (unsigned long)GetCurrentThreadId());
    va_list ap;
    va_start(ap, fmt);
    vfprintf(fp, fmt, ap);
    va_end(ap);
    fputc('\n', fp);
    fclose(fp);
}

static int read_reg_sz(HKEY root, const char *subkey, const char *valname, char *out, size_t out_sz) {
    HKEY hk = NULL;
    if (RegOpenKeyExA(root, subkey, 0, KEY_READ, &hk) != ERROR_SUCCESS) return 0;
    DWORD type = 0, cb = (DWORD)out_sz;
    LONG rc = RegQueryValueExA(hk, valname, NULL, &type, (LPBYTE)out, &cb);
    RegCloseKey(hk);
    if (rc != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ) || cb == 0) return 0;
    out[out_sz - 1] = '\0';
    return out[0] != '\0';
}

static void read_driver_versions(VulmetAGSContext *ctx) {
    static const char *kClass0 =
        "SYSTEM\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\0000";
    static const char *kCBT = "SOFTWARE\\ATI Technologies\\CBT";

    ctx->driver_version[0] = '\0';
    ctx->radeon_version[0] = '\0';

    if (!read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "ReleaseVersion",
                     ctx->driver_version, sizeof(ctx->driver_version))) {
        read_reg_sz(HKEY_LOCAL_MACHINE, kCBT, "ReleaseVersion",
                    ctx->driver_version, sizeof(ctx->driver_version));
    }
    if (!read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "RadeonSoftwareVersion",
                     ctx->radeon_version, sizeof(ctx->radeon_version))) {
        read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "Catalyst_Version",
                    ctx->radeon_version, sizeof(ctx->radeon_version));
    }
    if (ctx->radeon_version[0] == '\0' && ctx->driver_version[0] != '\0') {
        size_t i = 0;
        int dots = 0;
        while (ctx->driver_version[i] && ctx->driver_version[i] != '-' &&
               i + 1 < sizeof(ctx->radeon_version)) {
            if (ctx->driver_version[i] == '.') {
                dots++;
                if (dots >= 3) break;
            }
            ctx->radeon_version[i] = ctx->driver_version[i];
            i++;
        }
        ctx->radeon_version[i] = '\0';
    }
    if (ctx->driver_version[0] == '\0' && ctx->radeon_version[0] != '\0') {
        snprintf(ctx->driver_version, sizeof(ctx->driver_version),
                 "%s.01-261211a-AMD-Software-Adrenalin-Edition", ctx->radeon_version);
    }
}

typedef HRESULT (WINAPI *PFN_CreateDXGIFactory1)(REFIID, void **);

/*
 * Map AMD (0x1002) PCI DeviceId ranges dynamically to AGSAsicFamily.
 * Covers discrete & APU families across GCN1-4, Vega, and RDNA1-4;
 * unrecognized PCI IDs honestly report AGSAsicFamily_Unknown.
 */
static AGSAsicFamily classify_amd_asic_family(UINT device_id) {
    /* RDNA4 (GFX12 / Navi 4x) */
    if (device_id >= 0x7550u && device_id <= 0x759Fu) {
        return AGSAsicFamily_RDNA4;
    }

    /* RDNA3 (GFX11 / Navi 3x & Phoenix / Hawk Point / Strix APUs) */
    if ((device_id >= 0x7440u && device_id <= 0x749Fu) ||
        device_id == 0x15BFu || device_id == 0x15C8u ||
        device_id == 0x150Eu || device_id == 0x1586u ||
        device_id == 0x1900u || device_id == 0x1114u) {
        return AGSAsicFamily_RDNA3;
    }

    /* RDNA2 (GFX10.3 / Navi 21-24 & VanGogh / Rembrandt / Raphael / Mendocino APUs) */
    if ((device_id >= 0x73A0u && device_id <= 0x73FFu) ||
        (device_id >= 0x7420u && device_id <= 0x743Fu) ||
        device_id == 0x163Fu || device_id == 0x164Du ||
        device_id == 0x164Eu || device_id == 0x1681u ||
        device_id == 0x1506u) {
        return AGSAsicFamily_RDNA2;
    }

    /* RDNA1 (GFX10.1 / Navi 10, 12, 14) */
    if (device_id >= 0x7310u && device_id <= 0x736Fu) {
        return AGSAsicFamily_RDNA;
    }

    /* Vega (GFX9 / Vega 10, 12, 20 & Raven / Picasso / Renoir / Cezanne / Lucienne APUs) */
    if ((device_id >= 0x6860u && device_id <= 0x687Fu) ||
        (device_id >= 0x69A0u && device_id <= 0x69AFu) ||
        (device_id >= 0x66A0u && device_id <= 0x66AFu) ||
        device_id == 0x15D8u || device_id == 0x15DDu ||
        device_id == 0x1636u || device_id == 0x1638u ||
        device_id == 0x164Cu) {
        return AGSAsicFamily_Vega;
    }

    /* GCN4 (GFX8 / Polaris 10, 11, 12, 20) */
    if ((device_id >= 0x67C0u && device_id <= 0x67FFu) ||
        (device_id >= 0x6980u && device_id <= 0x699Fu) ||
        device_id == 0x6FDFu) {
        return AGSAsicFamily_GCN4;
    }

    /* GCN3 (GFX8 / Tonga, Fiji, Carrizo, Stoney) */
    if ((device_id >= 0x6920u && device_id <= 0x693Fu) ||
        device_id == 0x7300u ||
        (device_id >= 0x9870u && device_id <= 0x987Fu) ||
        device_id == 0x98E4u) {
        return AGSAsicFamily_GCN3;
    }

    /* GCN2 (GFX7 / Bonaire, Hawaii, Kaveri, Kabini, Mullins) */
    if ((device_id >= 0x6640u && device_id <= 0x665Fu) ||
        (device_id >= 0x67A0u && device_id <= 0x67BFu) ||
        (device_id >= 0x1304u && device_id <= 0x131Fu) ||
        (device_id >= 0x9830u && device_id <= 0x985Fu)) {
        return AGSAsicFamily_GCN2;
    }

    /* GCN1 (GFX6 / Tahiti, Pitcairn, Cape Verde, Oland, Hainan) */
    if ((device_id >= 0x6780u && device_id <= 0x679Fu) ||
        (device_id >= 0x6800u && device_id <= 0x683Fu) ||
        (device_id >= 0x6600u && device_id <= 0x663Fu) ||
        (device_id >= 0x6660u && device_id <= 0x666Fu)) {
        return AGSAsicFamily_GCN1;
    }

    return AGSAsicFamily_Unknown;
}

static int populate_devices_from_dxgi(VulmetAGSContext *ctx) {
    ctx->num_devices = 0;
    int amd_found = 0;

    HMODULE hdxgi = LoadLibraryA("dxgi.dll");
    if (!hdxgi) return 0;
    PFN_CreateDXGIFactory1 pCreate =
        (PFN_CreateDXGIFactory1)GetProcAddress(hdxgi, "CreateDXGIFactory1");
    if (!pCreate) {
        FreeLibrary(hdxgi);
        return 0;
    }

    IDXGIFactory1 *factory = NULL;
    if (FAILED(pCreate(&IID_IDXGIFactory1, (void **)&factory)) || !factory) {
        FreeLibrary(hdxgi);
        return 0;
    }

    for (UINT idx = 0; idx < 16 && ctx->num_devices < MAX_AGS_DEVICES; ++idx) {
        IDXGIAdapter1 *adapter = NULL;
        if (FAILED(IDXGIFactory1_EnumAdapters1(factory, idx, &adapter)) || !adapter) {
            break;
        }
        DXGI_ADAPTER_DESC1 desc;
        memset(&desc, 0, sizeof(desc));
        if (SUCCEEDED(IDXGIAdapter1_GetDesc1(adapter, &desc))) {
            if ((desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) == 0 && desc.VendorId == 0x1002) {
                int slot = ctx->num_devices++;
                amd_found = 1;
                AGSDeviceInfo *dev = &ctx->devices[slot];
                memset(dev, 0, sizeof(*dev));

                WideCharToMultiByte(CP_UTF8, 0, desc.Description, -1,
                                    ctx->adapter_names[slot], sizeof(ctx->adapter_names[slot]) - 1,
                                    NULL, NULL);
                dev->adapterString = ctx->adapter_names[slot];
                dev->asicFamily = classify_amd_asic_family(desc.DeviceId);
                dev->isPrimaryDevice = (slot == 0) ? 1u : 0u;
                dev->vendorId = (int)desc.VendorId;
                dev->deviceId = (int)desc.DeviceId;
                dev->revisionId = (int)desc.Revision;
                dev->localMemoryInBytes = (unsigned long long)desc.DedicatedVideoMemory;
                dev->sharedMemoryInBytes = (unsigned long long)desc.SharedSystemMemory;
                dev->adlAdapterIndex = slot;
                ags_log("adapter[%d]=\"%s\" vendor=0x%04x device=0x%04x asicFamily=%d",
                        slot, dev->adapterString, desc.VendorId, desc.DeviceId, (int)dev->asicFamily);

                int disp_count = 0;
                for (UINT oidx = 0; oidx < MAX_AGS_DISPLAYS; ++oidx) {
                    IDXGIOutput *output = NULL;
                    if (FAILED(IDXGIAdapter1_EnumOutputs(adapter, oidx, &output)) || !output) {
                        break;
                    }
                    DXGI_OUTPUT_DESC odesc;
                    memset(&odesc, 0, sizeof(odesc));
                    if (SUCCEEDED(IDXGIOutput_GetDesc(output, &odesc))) {
                        AGSDisplayInfo *di = &ctx->displays[slot][disp_count];
                        memset(di, 0, sizeof(*di));
                        WideCharToMultiByte(CP_UTF8, 0, odesc.DeviceName, -1,
                                            di->displayDeviceName, sizeof(di->displayDeviceName) - 1,
                                            NULL, NULL);
                        snprintf(di->name, sizeof(di->name), "%s",
                                 di->displayDeviceName[0] ? di->displayDeviceName : "Display");
                        di->isPrimaryDisplay = (disp_count == 0) ? 1u : 0u;
                        di->currentResolution.offsetX = odesc.DesktopCoordinates.left;
                        di->currentResolution.offsetY = odesc.DesktopCoordinates.top;
                        di->currentResolution.width = odesc.DesktopCoordinates.right - odesc.DesktopCoordinates.left;
                        di->currentResolution.height = odesc.DesktopCoordinates.bottom - odesc.DesktopCoordinates.top;
                        di->visibleResolution = di->currentResolution;
                        di->maxResolutionX = di->currentResolution.width;
                        di->maxResolutionY = di->currentResolution.height;
                        di->maxRefreshRate = 60.0f;
                        di->currentRefreshRate = 60.0f;
                        di->eyefinityGridCoordX = -1;
                        di->eyefinityGridCoordY = -1;
                        di->logicalDisplayIndex = disp_count;
                        di->adlAdapterIndex = slot;
                        disp_count++;
                    }
                    IDXGIOutput_Release(output);
                }
                dev->numDisplays = disp_count;
                dev->displays = disp_count > 0 ? ctx->displays[slot] : NULL;

                ags_log("discovered AMD adapter[%d]: name=\"%s\" vid=0x%04x did=0x%04x rev=0x%02x vram=%lluMB displays=%d",
                        slot, dev->adapterString, dev->vendorId, dev->deviceId, dev->revisionId,
                        (unsigned long long)(dev->localMemoryInBytes / (1024ULL * 1024ULL)),
                        disp_count);
            }
        }
        IDXGIAdapter1_Release(adapter);
    }

    IDXGIFactory1_Release(factory);
    FreeLibrary(hdxgi);
    return amd_found;
}

static void *ctx_alloc(const AGSConfiguration *cfg, size_t sz) {
    if (cfg && cfg->allocCallback) {
        void *p = cfg->allocCallback(sz);
        if (p) memset(p, 0, sz);
        return p;
    }
    return calloc(1, sz);
}

static void ctx_free(VulmetAGSContext *ctx) {
    if (!ctx) return;
    AGS_FREE_CALLBACK fcb = ctx->free_cb;
    if (fcb) fcb(ctx);
    else free(ctx);
}

AGSReturnCode __cdecl agsInitialize(int agsVersion, const AGSConfiguration *config,
                                    VulmetAGSContext **context, AGSGPUInfo *gpuInfo) {
    if (!context) return AGS_INVALID_ARGS;
    *context = NULL;

    VulmetAGSContext *ctx = (VulmetAGSContext *)ctx_alloc(config, sizeof(VulmetAGSContext));
    if (!ctx) return AGS_OUT_OF_MEMORY;
    if (config) {
        ctx->alloc_cb = config->allocCallback;
        ctx->free_cb = config->freeCallback;
    }
    ctx->requested_version = agsVersion;
    read_driver_versions(ctx);

    if (!populate_devices_from_dxgi(ctx) || ctx->num_devices == 0) {
        ags_log("agsInitialize(ver=0x%x) -> AGS_NO_AMD_DRIVER_INSTALLED (no 0x1002 adapter)", agsVersion);
        ctx_free(ctx);
        return AGS_NO_AMD_DRIVER_INSTALLED;
    }

    if (gpuInfo) {
        memset(gpuInfo, 0, sizeof(*gpuInfo));
        gpuInfo->driverVersion = ctx->driver_version[0] ? ctx->driver_version : NULL;
        gpuInfo->radeonSoftwareVersion = ctx->radeon_version[0] ? ctx->radeon_version : NULL;
        gpuInfo->numDevices = ctx->num_devices;
        gpuInfo->devices = ctx->devices;
    }

    *context = ctx;
    ags_log("agsInitialize(ver=0x%x) -> AGS_SUCCESS driverVersion=\"%s\" radeonSoftwareVersion=\"%s\" numDevices=%d",
            agsVersion, ctx->driver_version, ctx->radeon_version, ctx->num_devices);
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDeInitialize(VulmetAGSContext *context) {
    ags_log("agsDeInitialize(ctx=%p)", (void *)context);
    if (!context) return AGS_INVALID_ARGS;
    ctx_free(context);
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsInit(VulmetAGSContext **context, const AGSConfiguration *config, void *gpuInfo) {
    (void)gpuInfo;
    return agsInitialize(AGS_MAKE_VERSION(5, 4, 2), config, context, NULL);
}

AGSReturnCode __cdecl agsDeInit(VulmetAGSContext *context) {
    return agsDeInitialize(context);
}

static int parse_software_version(const char *str, unsigned int *out_ver) {
    if (!str || !*str || !out_ver) return 0;
    unsigned int maj = 0, min = 0, pat = 0;
    int n = sscanf(str, "%u.%u.%u", &maj, &min, &pat);
    if (n < 2) return 0;
    if (maj > 1023u || min > 1023u || pat > 4095u) return 0;
    *out_ver = AGS_MAKE_VERSION(maj, min, pat);
    return 1;
}

AGSDriverVersionResult __cdecl agsCheckDriverVersion(const char *radeonSoftwareVersionReported,
                                                     unsigned int radeonSoftwareVersionRequired) {
    unsigned int reported = 0;
    if (!parse_software_version(radeonSoftwareVersionReported, &reported)) {
        ags_log("agsCheckDriverVersion(\"%s\", 0x%x) -> UNDEFINED",
                radeonSoftwareVersionReported ? radeonSoftwareVersionReported : "(null)",
                radeonSoftwareVersionRequired);
        return AGS_SOFTWAREVERSIONCHECK_UNDEFINED;
    }
    AGSDriverVersionResult res = (reported >= radeonSoftwareVersionRequired)
        ? AGS_SOFTWAREVERSIONCHECK_OK
        : AGS_SOFTWAREVERSIONCHECK_OLDER;
    ags_log("agsCheckDriverVersion(\"%s\" [0x%x], req=0x%x) -> %d",
            radeonSoftwareVersionReported, reported, radeonSoftwareVersionRequired, (int)res);
    return res;
}

int __cdecl agsGetVersionNumber(void) {
    return (int)AGS_VERSION_6_2_0;
}

AGSReturnCode __cdecl agsGetTotalGPUCount(VulmetAGSContext *context, int *gpuCount) {
    if (!context || !gpuCount) return AGS_INVALID_ARGS;
    *gpuCount = context->num_devices;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsGetGPUMemorySize(VulmetAGSContext *context, int gpuIndex, long long *memorySizeInBytes) {
    if (!context || !memorySizeInBytes || gpuIndex < 0 || gpuIndex >= context->num_devices) {
        return AGS_INVALID_ARGS;
    }
    *memorySizeInBytes = (long long)context->devices[gpuIndex].localMemoryInBytes;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsGetDriverVersionInfo(VulmetAGSContext *context, void *driverVersionInfo) {
    (void)context; (void)driverVersionInfo;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

AGSReturnCode __cdecl agsGetCrossfireGPUCount(VulmetAGSContext *context, int *crossfireGPUCount) {
    if (!context || !crossfireGPUCount) return AGS_INVALID_ARGS;
    *crossfireGPUCount = 1;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsGetEyefinityConfigInfo(VulmetAGSContext *context, int displayIndex,
                                                void *eyefinityInfo, int *numDisplaysInfo, void *displaysInfo) {
    (void)context; (void)displayIndex; (void)eyefinityInfo; (void)numDisplaysInfo; (void)displaysInfo;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

AGSReturnCode __cdecl agsSetDisplayMode(VulmetAGSContext *context, int deviceIndex, int displayIndex, const void *settings) {
    (void)context; (void)deviceIndex; (void)displayIndex; (void)settings;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

typedef HRESULT (WINAPI *PFN_D3D12CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);

AGSReturnCode __cdecl agsDriverExtensionsDX12_CreateDevice(VulmetAGSContext *context,
                                                           const AGSDX12DeviceCreationParams *creationParams,
                                                           const AGSDX12ExtensionParams *extensionParams,
                                                           AGSDX12ReturnedParams *returnedParams) {
    (void)extensionParams;
    if (!context || !creationParams || !returnedParams) return AGS_INVALID_ARGS;
    memset(returnedParams, 0, sizeof(*returnedParams));

    HMODULE hd3d12 = LoadLibraryA("d3d12.dll");
    if (!hd3d12) {
        ags_log("agsDriverExtensionsDX12_CreateDevice: LoadLibraryA(d3d12.dll) failed");
        return AGS_MISSING_D3D_DLL;
    }
    PFN_D3D12CreateDevice pCreate =
        (PFN_D3D12CreateDevice)GetProcAddress(hd3d12, "D3D12CreateDevice");
    if (!pCreate) {
        ags_log("agsDriverExtensionsDX12_CreateDevice: D3D12CreateDevice missing");
        return AGS_MISSING_D3D_DLL;
    }

    ID3D12Device *dev = NULL;
    HRESULT hr = pCreate((IUnknown *)creationParams->pAdapter,
                         creationParams->FeatureLevel,
                         &creationParams->iid,
                         (void **)&dev);
    ags_log("agsDriverExtensionsDX12_CreateDevice(adapter=%p fl=0x%x) -> hr=0x%08lx dev=%p ext=0",
            (void *)creationParams->pAdapter, (unsigned)creationParams->FeatureLevel,
            (unsigned long)hr, (void *)dev);
    if (FAILED(hr) || !dev) {
        return AGS_DX_FAILURE;
    }
    returnedParams->pDevice = dev;
    returnedParams->extensionsSupported = 0;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_DestroyDevice(VulmetAGSContext *context,
                                                            ID3D12Device *device,
                                                            unsigned int *deviceReferences) {
    (void)context;
    if (!device) return AGS_INVALID_ARGS;
    ULONG refs = ID3D12Device_Release(device);
    if (deviceReferences) *deviceReferences = (unsigned int)refs;
    ags_log("agsDriverExtensionsDX12_DestroyDevice(dev=%p) -> refs=%lu", (void *)device, (unsigned long)refs);
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_Init(VulmetAGSContext *context, ID3D12Device *device, unsigned int *extensionsSupported) {
    if (!context || !device) return AGS_INVALID_ARGS;
    if (extensionsSupported) *extensionsSupported = 0;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_DeInit(VulmetAGSContext *context) {
    return context ? AGS_SUCCESS : AGS_INVALID_ARGS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_PushMarker(VulmetAGSContext *context, ID3D12GraphicsCommandList *cmdList, const char *data) {
    (void)context; (void)cmdList; (void)data;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_PopMarker(VulmetAGSContext *context, ID3D12GraphicsCommandList *cmdList) {
    (void)context; (void)cmdList;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

AGSReturnCode __cdecl agsDriverExtensionsDX12_SetMarker(VulmetAGSContext *context, ID3D12GraphicsCommandList *cmdList, const char *data) {
    (void)context; (void)cmdList; (void)data;
    return AGS_EXTENSION_NOT_SUPPORTED;
}

typedef HRESULT (WINAPI *PFN_D3D11CreateDevice)(
    IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
    const D3D_FEATURE_LEVEL *, UINT, UINT,
    ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);

typedef HRESULT (WINAPI *PFN_D3D11CreateDeviceAndSwapChain)(
    IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
    const D3D_FEATURE_LEVEL *, UINT, UINT,
    const DXGI_SWAP_CHAIN_DESC *, IDXGISwapChain **,
    ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);

AGSReturnCode __cdecl agsDriverExtensionsDX11_CreateDevice(VulmetAGSContext *context,
                                                           const AGSDX11DeviceCreationParams *creationParams,
                                                           const void *extensionParams,
                                                           AGSDX11ReturnedParams *returnedParams) {
    (void)extensionParams;
    if (!context || !creationParams || !returnedParams) return AGS_INVALID_ARGS;
    memset(returnedParams, 0, sizeof(*returnedParams));

    HMODULE hd3d11 = LoadLibraryA("d3d11.dll");
    if (!hd3d11) return AGS_MISSING_D3D_DLL;

    HRESULT hr = E_FAIL;
    if (creationParams->pSwapChainDesc) {
        PFN_D3D11CreateDeviceAndSwapChain pFn =
            (PFN_D3D11CreateDeviceAndSwapChain)GetProcAddress(hd3d11, "D3D11CreateDeviceAndSwapChain");
        if (!pFn) return AGS_MISSING_D3D_DLL;
        hr = pFn(creationParams->pAdapter, creationParams->DriverType, creationParams->Software,
                 creationParams->Flags, creationParams->pFeatureLevels, creationParams->FeatureLevels,
                 creationParams->SDKVersion, creationParams->pSwapChainDesc,
                 &returnedParams->pSwapChain, &returnedParams->pDevice,
                 &returnedParams->featureLevel, &returnedParams->pImmediateContext);
    } else {
        PFN_D3D11CreateDevice pFn =
            (PFN_D3D11CreateDevice)GetProcAddress(hd3d11, "D3D11CreateDevice");
        if (!pFn) return AGS_MISSING_D3D_DLL;
        hr = pFn(creationParams->pAdapter, creationParams->DriverType, creationParams->Software,
                 creationParams->Flags, creationParams->pFeatureLevels, creationParams->FeatureLevels,
                 creationParams->SDKVersion, &returnedParams->pDevice,
                 &returnedParams->featureLevel, &returnedParams->pImmediateContext);
    }
    if (FAILED(hr) || !returnedParams->pDevice) {
        return AGS_DX_FAILURE;
    }
    returnedParams->extensionsSupported = 0;
    returnedParams->crossfireGPUCount = 1;
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX11_DestroyDevice(VulmetAGSContext *context,
                                                            ID3D11Device *device,
                                                            unsigned int *deviceReferences,
                                                            ID3D11DeviceContext *immediateContext,
                                                            unsigned int *immediateContextReferences) {
    (void)context;
    if (immediateContext) {
        ULONG r = ID3D11DeviceContext_Release(immediateContext);
        if (immediateContextReferences) *immediateContextReferences = (unsigned int)r;
    }
    if (device) {
        ULONG r = ID3D11Device_Release(device);
        if (deviceReferences) *deviceReferences = (unsigned int)r;
    }
    return AGS_SUCCESS;
}

AGSReturnCode __cdecl agsDriverExtensionsDX11_Init(VulmetAGSContext *c, ID3D11Device *d, unsigned int u, unsigned int *ext) { (void)u; if (!c || !d) return AGS_INVALID_ARGS; if (ext) *ext = 0; return AGS_SUCCESS; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_DeInit(VulmetAGSContext *c) { return c ? AGS_SUCCESS : AGS_INVALID_ARGS; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_BeginUAVOverlap(VulmetAGSContext *c, ID3D11DeviceContext *dx) { (void)c; (void)dx; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_EndUAVOverlap(VulmetAGSContext *c, ID3D11DeviceContext *dx) { (void)c; (void)dx; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_SetDepthBounds(VulmetAGSContext *c, ID3D11DeviceContext *dx, int e, float a, float b) { (void)c; (void)dx; (void)e; (void)a; (void)b; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_SetDiskShaderCacheEnabled(VulmetAGSContext *c, int e) { (void)c; (void)e; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_SetMaxAsyncCompileThreadCount(VulmetAGSContext *c, unsigned int n) { (void)c; (void)n; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_NumPendingAsyncCompileJobs(VulmetAGSContext *c, unsigned int *n) { if (!c || !n) return AGS_INVALID_ARGS; *n = 0; return AGS_SUCCESS; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_SetClipRects(VulmetAGSContext *c, unsigned int n, const void *r) { (void)c; (void)n; (void)r; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_IASetPrimitiveTopology(VulmetAGSContext *c, int t) { (void)c; (void)t; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_CreateBuffer(VulmetAGSContext *c, const void *a, const void *b, void **d, int e, int f) { (void)c;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_CreateTexture1D(VulmetAGSContext *c, const void *a, const void *b, void **d, int e, int f) { (void)c;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_CreateTexture2D(VulmetAGSContext *c, const void *a, const void *b, void **d, int e, int f) { (void)c;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_CreateTexture3D(VulmetAGSContext *c, const void *a, const void *b, void **d, int e, int f) { (void)c;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_NotifyResourceBeginAllAccess(VulmetAGSContext *c, void *r) { (void)c;(void)r; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_NotifyResourceEndAllAccess(VulmetAGSContext *c, void *r) { (void)c;(void)r; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_NotifyResourceEndWrites(VulmetAGSContext *c, void *r, const void *a, const void *b, unsigned int n) { (void)c;(void)r;(void)a;(void)b;(void)n; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_MultiDrawInstancedIndirect(VulmetAGSContext *c, ID3D11DeviceContext *dx, unsigned int n, void *b, unsigned int o, unsigned int s) { (void)c;(void)dx;(void)n;(void)b;(void)o;(void)s; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_MultiDrawIndexedInstancedIndirect(VulmetAGSContext *c, ID3D11DeviceContext *dx, unsigned int n, void *b, unsigned int o, unsigned int s) { (void)c;(void)dx;(void)n;(void)b;(void)o;(void)s; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_MultiDrawInstancedIndirectCountIndirect(VulmetAGSContext *c, ID3D11DeviceContext *dx, void *a, unsigned int b, void *d, unsigned int e, unsigned int f) { (void)c;(void)dx;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_MultiDrawIndexedInstancedIndirectCountIndirect(VulmetAGSContext *c, ID3D11DeviceContext *dx, void *a, unsigned int b, void *d, unsigned int e, unsigned int f) { (void)c;(void)dx;(void)a;(void)b;(void)d;(void)e;(void)f; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_SetViewBroadcastMasks(VulmetAGSContext *c, unsigned long long a, unsigned long long b, int d) { (void)c;(void)a;(void)b;(void)d; return AGS_EXTENSION_NOT_SUPPORTED; }
AGSReturnCode __cdecl agsDriverExtensionsDX11_WriteBreadcrumb(VulmetAGSContext *c, const void *a) { (void)c;(void)a; return AGS_EXTENSION_NOT_SUPPORTED; }

AGSReturnCode __cdecl agsDriverExtensions_Init(VulmetAGSContext *c, ID3D11Device *d, unsigned int *ext) { return agsDriverExtensionsDX11_Init(c, d, 0, ext); }
AGSReturnCode __cdecl agsDriverExtensions_DeInit(VulmetAGSContext *c) { return agsDriverExtensionsDX11_DeInit(c); }
AGSReturnCode __cdecl agsDriverExtensions_BeginUAVOverlap(VulmetAGSContext *c) { return agsDriverExtensionsDX11_BeginUAVOverlap(c, NULL); }
AGSReturnCode __cdecl agsDriverExtensions_EndUAVOverlap(VulmetAGSContext *c) { return agsDriverExtensionsDX11_EndUAVOverlap(c, NULL); }
AGSReturnCode __cdecl agsDriverExtensions_SetDepthBounds(VulmetAGSContext *c, int e, float a, float b) { return agsDriverExtensionsDX11_SetDepthBounds(c, NULL, e, a, b); }
AGSReturnCode __cdecl agsDriverExtensions_SetCrossfireMode(VulmetAGSContext *c, int m) { (void)c; (void)m; return AGS_EXTENSION_NOT_SUPPORTED; }

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        ags_log("DllMain(PROCESS_ATTACH)");
    }
    return TRUE;
}
