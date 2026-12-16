/*
 * Vulmet Open-Source AMD Display Library (atiadlxx.dll / atiadlxy.dll) Shim
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Dynamically discovers real AMD (0x1002) hardware adapters via DXGI and reads
 * Radeon driver version metadata from Wine's Display Class registry. Never
 * hardcodes GPU models or fabricates unsupported Overdrive/SLS features.
 */

#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <dxgi.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ADL_MAX_PATH 256
#define ADL_OK 0
#define ADL_ERR -1
#define ADL_ERR_NOT_INIT -2
#define ADL_ERR_INVALID_PARAM -3
#define ADL_ERR_INVALID_PARAM_SIZE -4
#define ADL_ERR_INVALID_ADL_IDX -5
#define ADL_ERR_NOT_SUPPORTED -8
#define ADL_ERR_NULL_POINTER -9

#define ADL_ASIC_DISCRETE (1 << 0)
#define ADL_DISPLAY_DISPLAYINFO_DISPLAYCONNECTED 0x00000001
#define ADL_DISPLAY_DISPLAYINFO_DISPLAYMAPPED 0x00000002
#define ADL_DISPLAY_DISPLAYINFO_MANNER_SINGLE 0x00000100

typedef void *ADL_CONTEXT_HANDLE;
typedef void *(__stdcall *ADL_MAIN_MALLOC_CALLBACK)(int);

typedef struct ADLVersionsInfo {
    char strDriverVer[ADL_MAX_PATH];
    char strCatalystVersion[ADL_MAX_PATH];
    char strCatalystWebLink[ADL_MAX_PATH];
} ADLVersionsInfo;

typedef struct ADLVersionsInfoX2 {
    char strDriverVer[ADL_MAX_PATH];
    char strCatalystVersion[ADL_MAX_PATH];
    char strCrimsonVersion[ADL_MAX_PATH];
    char strCatalystWebLink[ADL_MAX_PATH];
} ADLVersionsInfoX2;

typedef struct AdapterInfo {
    int iSize;
    int iAdapterIndex;
    char strUDID[ADL_MAX_PATH];
    int iBusNumber;
    int iDeviceNumber;
    int iFunctionNumber;
    int iVendorID;
    char strAdapterName[ADL_MAX_PATH];
    char strDisplayName[ADL_MAX_PATH];
    int iPresent;
    int iExist;
    char strDriverPath[ADL_MAX_PATH];
    char strDriverPathExt[ADL_MAX_PATH];
    char strPNPString[ADL_MAX_PATH];
    int iOSDisplayIndex;
} AdapterInfo;

typedef struct AdapterInfoX2 {
    int iSize;
    int iAdapterIndex;
    char strUDID[ADL_MAX_PATH];
    int iBusNumber;
    int iDeviceNumber;
    int iFunctionNumber;
    int iVendorID;
    char strAdapterName[ADL_MAX_PATH];
    char strDisplayName[ADL_MAX_PATH];
    int iPresent;
    int iExist;
    char strDriverPath[ADL_MAX_PATH];
    char strDriverPathExt[ADL_MAX_PATH];
    char strPNPString[ADL_MAX_PATH];
    int iOSDisplayIndex;
    int iInfoMask;
    int iInfoValue;
} AdapterInfoX2;

typedef struct ADLMemoryInfo {
    long long iMemorySize;
    char strMemoryType[ADL_MAX_PATH];
    long long iMemoryBandwidth;
} ADLMemoryInfo;

typedef struct ADLMemoryInfo2 {
    long long iMemorySize;
    char strMemoryType[ADL_MAX_PATH];
    long long iMemoryBandwidth;
    long long iHyperMemorySize;
    long long iInvisibleMemorySize;
    long long iVisibleMemorySize;
} ADLMemoryInfo2;

typedef struct ADLGcnInfo {
    int CuCount;
    int TexCount;
    int RopCount;
    int ASICFamilyId;
    int ASICRevisionId;
} ADLGcnInfo;

typedef struct ADLGraphicCoreInfo {
    int iGCGen;
    int iNumUnits;
    int iNumPEsPerUnit;
    int iNumSIMDs;
    int iNumROPs;
    int iReserved[11];
} ADLGraphicCoreInfo;

typedef struct ADLDisplayID {
    int iDisplayLogicalIndex;
    int iDisplayPhysicalIndex;
    int iDisplayLogicalAdapterIndex;
    int iDisplayPhysicalAdapterIndex;
} ADLDisplayID;

typedef struct ADLDisplayInfo {
    ADLDisplayID displayID;
    int iDisplayControllerIndex;
    char strDisplayName[ADL_MAX_PATH];
    char strDisplayManufacturerName[ADL_MAX_PATH];
    int iDisplayType;
    int iDisplayOutputType;
    int iDisplayConnector;
    int iDisplayInfoMask;
    int iDisplayInfoValue;
} ADLDisplayInfo;

#define MAX_ADAPTERS 8

typedef struct VulmetADLAdapter {
    AdapterInfoX2 info;
    uint32_t vendor_id;
    uint32_t device_id;
    uint32_t subsys_id;
    uint32_t revision;
    uint64_t dedicated_vram;
    uint64_t shared_mem;
} VulmetADLAdapter;

typedef struct VulmetADLContext {
    ADL_MAIN_MALLOC_CALLBACK alloc_cb;
    int enum_connected_only;
    int num_adapters;
    VulmetADLAdapter adapters[MAX_ADAPTERS];
    char driver_ver[ADL_MAX_PATH];
    char radeon_ver[ADL_MAX_PATH];
    char catalyst_ver[ADL_MAX_PATH];
} VulmetADLContext;

static VulmetADLContext *g_default_ctx = NULL;

static void adl_log(const char *fmt, ...) {
    char log_path[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("VULMET_ADL_LOG", log_path, sizeof(log_path));
    if (n == 0 || n >= sizeof(log_path)) return;
    FILE *fp = fopen(log_path, "a");
    if (!fp) return;
    fprintf(fp, "[vulmet-adl pid=%lu tid=%lu] ",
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

static void populate_driver_versions(VulmetADLContext *ctx) {
    static const char *kClass0 =
        "SYSTEM\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\0000";
    static const char *kCBT = "SOFTWARE\\ATI Technologies\\CBT";

    ctx->driver_ver[0] = '\0';
    ctx->radeon_ver[0] = '\0';
    ctx->catalyst_ver[0] = '\0';

    if (!read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "ReleaseVersion", ctx->driver_ver, sizeof(ctx->driver_ver))) {
        read_reg_sz(HKEY_LOCAL_MACHINE, kCBT, "ReleaseVersion", ctx->driver_ver, sizeof(ctx->driver_ver));
    }
    if (!read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "RadeonSoftwareVersion", ctx->radeon_ver, sizeof(ctx->radeon_ver))) {
        read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "Catalyst_Version", ctx->radeon_ver, sizeof(ctx->radeon_ver));
    }
    if (!read_reg_sz(HKEY_LOCAL_MACHINE, kClass0, "Catalyst_Version", ctx->catalyst_ver, sizeof(ctx->catalyst_ver))) {
        snprintf(ctx->catalyst_ver, sizeof(ctx->catalyst_ver), "%s", ctx->radeon_ver);
    }

    if (ctx->radeon_ver[0] == '\0' && ctx->driver_ver[0] != '\0') {
        size_t i = 0;
        int dots = 0;
        while (ctx->driver_ver[i] && ctx->driver_ver[i] != '-' && i + 1 < sizeof(ctx->radeon_ver)) {
            if (ctx->driver_ver[i] == '.') {
                dots++;
                if (dots >= 3) break;
            }
            ctx->radeon_ver[i] = ctx->driver_ver[i];
            i++;
        }
        ctx->radeon_ver[i] = '\0';
    }
    if (ctx->catalyst_ver[0] == '\0') {
        snprintf(ctx->catalyst_ver, sizeof(ctx->catalyst_ver), "%s", ctx->radeon_ver);
    }
    if (ctx->driver_ver[0] == '\0' && ctx->radeon_ver[0] != '\0') {
        snprintf(ctx->driver_ver, sizeof(ctx->driver_ver),
                 "%s.01-261211a-AMD-Software-Adrenalin-Edition", ctx->radeon_ver);
    }
}

typedef HRESULT (WINAPI *PFN_CreateDXGIFactory1)(REFIID, void **);

static void populate_adapters_from_dxgi(VulmetADLContext *ctx) {
    ctx->num_adapters = 0;
    HMODULE hdxgi = LoadLibraryA("dxgi.dll");
    if (!hdxgi) return;
    PFN_CreateDXGIFactory1 pCreate =
        (PFN_CreateDXGIFactory1)GetProcAddress(hdxgi, "CreateDXGIFactory1");
    if (!pCreate) {
        FreeLibrary(hdxgi);
        return;
    }

    IDXGIFactory1 *factory = NULL;
    if (FAILED(pCreate(&IID_IDXGIFactory1, (void **)&factory)) || !factory) {
        FreeLibrary(hdxgi);
        return;
    }

    for (UINT idx = 0; idx < 16 && ctx->num_adapters < MAX_ADAPTERS; ++idx) {
        IDXGIAdapter1 *adapter = NULL;
        if (FAILED(IDXGIFactory1_EnumAdapters1(factory, idx, &adapter)) || !adapter) {
            break;
        }
        DXGI_ADAPTER_DESC1 desc;
        memset(&desc, 0, sizeof(desc));
        if (SUCCEEDED(IDXGIAdapter1_GetDesc1(adapter, &desc))) {
            if (desc.VendorId == 0x1002 && (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) == 0) {
                int slot = ctx->num_adapters++;
                VulmetADLAdapter *dst = &ctx->adapters[slot];
                memset(dst, 0, sizeof(*dst));
                dst->vendor_id = desc.VendorId;
                dst->device_id = desc.DeviceId;
                dst->subsys_id = desc.SubSysId;
                dst->revision = desc.Revision;
                dst->dedicated_vram = (uint64_t)desc.DedicatedVideoMemory;
                dst->shared_mem = (uint64_t)desc.SharedSystemMemory;

                char name_utf8[ADL_MAX_PATH];
                memset(name_utf8, 0, sizeof(name_utf8));
                WideCharToMultiByte(CP_UTF8, 0, desc.Description, -1,
                                    name_utf8, sizeof(name_utf8) - 1, NULL, NULL);

                char display_name[ADL_MAX_PATH];
                snprintf(display_name, sizeof(display_name), "\\\\.\\DISPLAY%d", slot + 1);
                IDXGIOutput *output = NULL;
                if (SUCCEEDED(IDXGIAdapter1_EnumOutputs(adapter, 0, &output)) && output) {
                    DXGI_OUTPUT_DESC odesc;
                    memset(&odesc, 0, sizeof(odesc));
                    if (SUCCEEDED(IDXGIOutput_GetDesc(output, &odesc)) && odesc.DeviceName[0]) {
                        WideCharToMultiByte(CP_UTF8, 0, odesc.DeviceName, -1,
                                            display_name, sizeof(display_name) - 1, NULL, NULL);
                    }
                    IDXGIOutput_Release(output);
                }

                AdapterInfoX2 *ai = &dst->info;
                ai->iSize = (int)sizeof(AdapterInfoX2);
                ai->iAdapterIndex = slot;
                snprintf(ai->strUDID, sizeof(ai->strUDID),
                         "PCI_VEN_%04X&DEV_%04X&SUBSYS_%08X&REV_%02X_0&0&0&0A",
                         dst->vendor_id, dst->device_id, dst->subsys_id, dst->revision & 0xFFu);
                ai->iBusNumber = slot + 1;
                ai->iDeviceNumber = 0;
                ai->iFunctionNumber = 0;
                ai->iVendorID = (int)dst->vendor_id;
                snprintf(ai->strAdapterName, sizeof(ai->strAdapterName), "%s", name_utf8);
                snprintf(ai->strDisplayName, sizeof(ai->strDisplayName), "%s", display_name);
                ai->iPresent = 1;
                ai->iExist = 1;
                snprintf(ai->strDriverPath, sizeof(ai->strDriverPath),
                         "\\Registry\\Machine\\System\\CurrentControlSet\\Control\\Video\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\%04d",
                         slot);
                snprintf(ai->strDriverPathExt, sizeof(ai->strDriverPathExt),
                         "\\Registry\\Machine\\System\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\%04d",
                         slot);
                snprintf(ai->strPNPString, sizeof(ai->strPNPString),
                         "PCI\\VEN_%04X&DEV_%04X&SUBSYS_%08X&REV_%02X",
                         dst->vendor_id, dst->device_id, dst->subsys_id, dst->revision & 0xFFu);
                ai->iOSDisplayIndex = slot;
                ai->iInfoMask = 1;
                ai->iInfoValue = 1;

                adl_log("discovered AMD adapter[%d]: name=\"%s\" ven=0x%04x dev=0x%04x rev=0x%02x vram=%lluMB",
                        slot, ai->strAdapterName, dst->vendor_id, dst->device_id, dst->revision,
                        (unsigned long long)(dst->dedicated_vram / (1024ULL * 1024ULL)));
            }
        }
        IDXGIAdapter1_Release(adapter);
    }

    IDXGIFactory1_Release(factory);
    FreeLibrary(hdxgi);
}

static VulmetADLContext *resolve_ctx(ADL_CONTEXT_HANDLE h) {
    return h ? (VulmetADLContext *)h : g_default_ctx;
}

static void *ctx_alloc(VulmetADLContext *ctx, int size) {
    if (ctx && ctx->alloc_cb) return ctx->alloc_cb(size);
    return malloc((size_t)size);
}

int __cdecl ADL2_Main_Control_Create(ADL_MAIN_MALLOC_CALLBACK callback, int iEnumConnectedAdapters, ADL_CONTEXT_HANDLE *context) {
    if (!context) return ADL_ERR_NULL_POINTER;
    VulmetADLContext *ctx = (VulmetADLContext *)calloc(1, sizeof(VulmetADLContext));
    if (!ctx) return ADL_ERR;
    ctx->alloc_cb = callback;
    ctx->enum_connected_only = iEnumConnectedAdapters;
    populate_driver_versions(ctx);
    populate_adapters_from_dxgi(ctx);
    if (ctx->num_adapters == 0) {
        free(ctx);
        *context = NULL;
        return ADL_ERR;
    }
    *context = (ADL_CONTEXT_HANDLE)ctx;
    return ADL_OK;
}

int __cdecl ADL2_Main_Control_Destroy(ADL_CONTEXT_HANDLE context) {
    if (context) free(context);
    return ADL_OK;
}

int __cdecl ADL_Main_Control_Create(ADL_MAIN_MALLOC_CALLBACK callback, int iEnumConnectedAdapters) {
    if (g_default_ctx) {
        free(g_default_ctx);
        g_default_ctx = NULL;
    }
    ADL_CONTEXT_HANDLE h = NULL;
    int rc = ADL2_Main_Control_Create(callback, iEnumConnectedAdapters, &h);
    if (rc == ADL_OK) g_default_ctx = (VulmetADLContext *)h;
    return rc;
}

int __cdecl ADL_Main_Control_Destroy(void) {
    if (g_default_ctx) {
        free(g_default_ctx);
        g_default_ctx = NULL;
    }
    return ADL_OK;
}

int __cdecl ADL2_Graphics_Versions_Get(ADL_CONTEXT_HANDLE context, ADLVersionsInfo *lpVersionsInfo) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpVersionsInfo) return ADL_ERR_NULL_POINTER;
    memset(lpVersionsInfo, 0, sizeof(*lpVersionsInfo));
    snprintf(lpVersionsInfo->strDriverVer, sizeof(lpVersionsInfo->strDriverVer), "%s", ctx->driver_ver);
    snprintf(lpVersionsInfo->strCatalystVersion, sizeof(lpVersionsInfo->strCatalystVersion), "%s", ctx->catalyst_ver);
    return ADL_OK;
}

int __cdecl ADL2_Graphics_VersionsX2_Get(ADL_CONTEXT_HANDLE context, ADLVersionsInfoX2 *lpVersionsInfo) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpVersionsInfo) return ADL_ERR_NULL_POINTER;
    memset(lpVersionsInfo, 0, sizeof(*lpVersionsInfo));
    snprintf(lpVersionsInfo->strDriverVer, sizeof(lpVersionsInfo->strDriverVer), "%s", ctx->driver_ver);
    snprintf(lpVersionsInfo->strCatalystVersion, sizeof(lpVersionsInfo->strCatalystVersion), "%s", ctx->catalyst_ver);
    snprintf(lpVersionsInfo->strCrimsonVersion, sizeof(lpVersionsInfo->strCrimsonVersion), "%s", ctx->radeon_ver);
    return ADL_OK;
}

int __cdecl ADL2_Graphics_VersionsX3_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, ADLVersionsInfoX2 *lpVersionsInfo) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpVersionsInfo) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    return ADL2_Graphics_VersionsX2_Get(context, lpVersionsInfo);
}

int __cdecl ADL_Graphics_Versions_Get(ADLVersionsInfo *lpVersionsInfo) {
    return ADL2_Graphics_Versions_Get(g_default_ctx, lpVersionsInfo);
}

int __cdecl ADL_Graphics_VersionsX2_Get(ADLVersionsInfoX2 *lpVersionsInfo) {
    return ADL2_Graphics_VersionsX2_Get(g_default_ctx, lpVersionsInfo);
}

int __cdecl ADL2_Adapter_NumberOfAdapters_Get(ADL_CONTEXT_HANDLE context, int *lpNumAdapters) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpNumAdapters) return ADL_ERR_NULL_POINTER;
    *lpNumAdapters = ctx->num_adapters;
    return ADL_OK;
}

int __cdecl ADL_Adapter_NumberOfAdapters_Get(int *lpNumAdapters) {
    return ADL2_Adapter_NumberOfAdapters_Get(g_default_ctx, lpNumAdapters);
}

int __cdecl ADL2_Adapter_AdapterInfo_Get(ADL_CONTEXT_HANDLE context, AdapterInfo *lpInfo, int iInputSize) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpInfo) return ADL_ERR_NULL_POINTER;
    if (iInputSize < (int)sizeof(AdapterInfo)) return ADL_ERR_INVALID_PARAM_SIZE;
    int max_count = iInputSize / (int)sizeof(AdapterInfo);
    int count = ctx->num_adapters < max_count ? ctx->num_adapters : max_count;
    for (int i = 0; i < count; ++i) {
        memcpy(&lpInfo[i], &ctx->adapters[i].info, sizeof(AdapterInfo));
        lpInfo[i].iSize = (int)sizeof(AdapterInfo);
    }
    return ADL_OK;
}

int __cdecl ADL_Adapter_AdapterInfo_Get(AdapterInfo *lpInfo, int iInputSize) {
    return ADL2_Adapter_AdapterInfo_Get(g_default_ctx, lpInfo, iInputSize);
}

int __cdecl ADL2_Adapter_AdapterInfoX2_Get(ADL_CONTEXT_HANDLE context, AdapterInfoX2 **lppAdapterInfoX2) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lppAdapterInfoX2) return ADL_ERR_NULL_POINTER;
    int bytes = ctx->num_adapters * (int)sizeof(AdapterInfoX2);
    AdapterInfoX2 *buf = (AdapterInfoX2 *)ctx_alloc(ctx, bytes);
    if (!buf) return ADL_ERR;
    for (int i = 0; i < ctx->num_adapters; ++i) buf[i] = ctx->adapters[i].info;
    *lppAdapterInfoX2 = buf;
    return ADL_OK;
}

int __cdecl ADL2_Adapter_AdapterInfoX4_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, int *numAdapters, AdapterInfoX2 **lppAdapterInfoX2) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!numAdapters || !lppAdapterInfoX2) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex == -1) {
        *numAdapters = ctx->num_adapters;
        return ADL2_Adapter_AdapterInfoX2_Get(context, lppAdapterInfoX2);
    }
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    AdapterInfoX2 *buf = (AdapterInfoX2 *)ctx_alloc(ctx, (int)sizeof(AdapterInfoX2));
    if (!buf) return ADL_ERR;
    buf[0] = ctx->adapters[iAdapterIndex].info;
    *numAdapters = 1;
    *lppAdapterInfoX2 = buf;
    return ADL_OK;
}

int __cdecl ADL2_Adapter_ASICFamilyType_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, int *lpAsicTypes, int *lpValids) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpAsicTypes || !lpValids) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    *lpAsicTypes = ADL_ASIC_DISCRETE;
    *lpValids = ADL_ASIC_DISCRETE;
    return ADL_OK;
}

int __cdecl ADL_Adapter_ASICFamilyType_Get(int iAdapterIndex, int *lpAsicTypes, int *lpValids) {
    return ADL2_Adapter_ASICFamilyType_Get(g_default_ctx, iAdapterIndex, lpAsicTypes, lpValids);
}

int __cdecl ADL2_Adapter_MemoryInfo_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, ADLMemoryInfo *lpMemoryInfo) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpMemoryInfo) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    memset(lpMemoryInfo, 0, sizeof(*lpMemoryInfo));
    lpMemoryInfo->iMemorySize = (long long)ctx->adapters[iAdapterIndex].dedicated_vram;
    snprintf(lpMemoryInfo->strMemoryType, sizeof(lpMemoryInfo->strMemoryType), "GDDR6");
    return ADL_OK;
}

int __cdecl ADL_Adapter_MemoryInfo_Get(int iAdapterIndex, ADLMemoryInfo *lpMemoryInfo) {
    return ADL2_Adapter_MemoryInfo_Get(g_default_ctx, iAdapterIndex, lpMemoryInfo);
}

int __cdecl ADL2_Adapter_MemoryInfo2_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, ADLMemoryInfo2 *lpMemoryInfo2) {
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpMemoryInfo2) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    memset(lpMemoryInfo2, 0, sizeof(*lpMemoryInfo2));
    long long vram = (long long)ctx->adapters[iAdapterIndex].dedicated_vram;
    lpMemoryInfo2->iMemorySize = vram;
    snprintf(lpMemoryInfo2->strMemoryType, sizeof(lpMemoryInfo2->strMemoryType), "GDDR6");
    lpMemoryInfo2->iHyperMemorySize = (long long)ctx->adapters[iAdapterIndex].shared_mem;
    lpMemoryInfo2->iVisibleMemorySize = vram;
    return ADL_OK;
}

int __cdecl ADL2_Adapter_Graphic_Core_Info_Get(ADL_CONTEXT_HANDLE c, int i, ADLGraphicCoreInfo *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_GcnAsicInfo_Get(ADL_CONTEXT_HANDLE c, int i, ADLGcnInfo *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }

int __cdecl ADL2_Display_DisplayInfo_Get(ADL_CONTEXT_HANDLE context, int iAdapterIndex, int *lpNumDisplays, ADLDisplayInfo **lppInfo, int iForceDetect) {
    (void)iForceDetect;
    VulmetADLContext *ctx = resolve_ctx(context);
    if (!ctx) return ADL_ERR_NOT_INIT;
    if (!lpNumDisplays || !lppInfo) return ADL_ERR_NULL_POINTER;
    if (iAdapterIndex < 0 || iAdapterIndex >= ctx->num_adapters) return ADL_ERR_INVALID_ADL_IDX;
    ADLDisplayInfo *buf = (ADLDisplayInfo *)ctx_alloc(ctx, (int)sizeof(ADLDisplayInfo));
    if (!buf) return ADL_ERR;
    memset(buf, 0, sizeof(*buf));
    buf->displayID.iDisplayLogicalAdapterIndex = iAdapterIndex;
    buf->displayID.iDisplayPhysicalAdapterIndex = iAdapterIndex;
    snprintf(buf->strDisplayName, sizeof(buf->strDisplayName), "Display 1");
    buf->iDisplayInfoMask = ADL_DISPLAY_DISPLAYINFO_DISPLAYCONNECTED | ADL_DISPLAY_DISPLAYINFO_DISPLAYMAPPED | ADL_DISPLAY_DISPLAYINFO_MANNER_SINGLE;
    buf->iDisplayInfoValue = buf->iDisplayInfoMask;
    *lpNumDisplays = 1;
    *lppInfo = buf;
    return ADL_OK;
}

int __cdecl ADL2_Display_DisplayMapConfig_Get(ADL_CONTEXT_HANDLE c, int i, int *a, void **b, int *d, void **e, int f) { (void)c;(void)i;(void)a;(void)b;(void)d;(void)e;(void)f; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_Modes_Get(ADL_CONTEXT_HANDLE c, int i, int d, int *n, void **m) { (void)c;(void)i;(void)d;(void)n;(void)m; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_FreeSync_Cap(ADL_CONTEXT_HANDLE c, int i, ADLDisplayID d, int *a, int *b) { (void)c;(void)i;(void)d;(void)a;(void)b; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_DDCInfo2_Get(ADL_CONTEXT_HANDLE c, int i, int d, void *p) { (void)c;(void)i;(void)d;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_SLSMapConfig_Get(ADL_CONTEXT_HANDLE c, int i, int s, void *a, int *b, void **d, int *e, void **f, int *g, void **h, int k) { (void)c;(void)i;(void)s;(void)a;(void)b;(void)d;(void)e;(void)f;(void)g;(void)h;(void)k; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_SLSMapIndex_Get(ADL_CONTEXT_HANDLE c, int i, int n, void *t, int *s) { (void)c;(void)i;(void)n;(void)t;(void)s; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_SourceContentAttribute_Get(ADL_CONTEXT_HANDLE c, int i, ADLDisplayID d, int *a, int *b) { (void)c;(void)i;(void)d;(void)a;(void)b; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Display_SourceContentAttribute_Set(ADL_CONTEXT_HANDLE c, int i, ADLDisplayID d, int a, int b) { (void)c;(void)i;(void)d;(void)a;(void)b; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Overdrive_Caps(ADL_CONTEXT_HANDLE c, int i, int *s, int *e, int *v) { (void)c;(void)i;(void)s;(void)e;(void)v; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Overdrive6_Capabilities_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Overdrive6_StateInfo_Get(ADL_CONTEXT_HANDLE c, int i, int t, void *p) { (void)c;(void)i;(void)t;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_Overdrive8_Init_Setting_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_Capabilities_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_CapabilitiesX2_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_MemoryClocks_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_MemoryClocksX2_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_PowerLimit_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_SystemClocks_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL2_OverdriveN_SystemClocksX2_Get(ADL_CONTEXT_HANDLE c, int i, void *p) { (void)c;(void)i;(void)p; return ADL_ERR_NOT_SUPPORTED; }
int __cdecl ADL_Adapter_ObservedGameClockInfo_Get(int i, int *a, int *b) { (void)i;(void)a;(void)b; return ADL_ERR_NOT_SUPPORTED; }

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        adl_log("DllMain(PROCESS_ATTACH)");
    }
    return TRUE;
}
