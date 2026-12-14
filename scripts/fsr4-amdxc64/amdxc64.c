/*
 * Vulmet open-source amdxc64.dll FSR 4 shim for macOS AccelVK + vkd3d-proton
 *
 * Based on CachyOS/wine-cachyos dlls/amdxc64/main.c & GloriousEggroll/proton-ge-custom
 * FSR 4 patches (Copyright 2023-2025 Etaash Mathamsetty; Copyright 2016-2025 AMD).
 * Extended with a strictly module-scoped IAT hook on amdxcffx64.dll (and
 * amd_fidelityfx_upscaler_dx12.dll when calling AmdExtD3DCreateInterface) to
 * answer KMTQAITYPE_UMDRIVERPRIVATE (0x260 / 0x4360) without modifying WineCX win32u.so.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 */

#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <initguid.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* --------------------------------------------------------------------------
 * Logging helper (controlled by VULMET_AMDXC_LOG=1)
 * -------------------------------------------------------------------------- */
static int g_amdxc_log = -1;

static int amdxc_log_enabled(void)
{
    if (g_amdxc_log < 0)
    {
        const char *e = getenv("VULMET_AMDXC_LOG");
        g_amdxc_log = (e && e[0] == '1') ? 1 : 0;
    }
    return g_amdxc_log;
}

#define AMDXC_LOG(fmt, ...) do { \
    if (amdxc_log_enabled()) { \
        fprintf(stderr, "[vulmet-amdxc64] " fmt "\n", ##__VA_ARGS__); \
        fflush(stderr); \
    } \
} while (0)

/* --------------------------------------------------------------------------
 * Exact GUIDs & COM interfaces from vkd3d-proton v3.2 and AMD FFX/AGS headers
 * -------------------------------------------------------------------------- */

/* vkd3d-proton ID3D12DeviceExt3 */
DEFINE_GUID(IID_ID3D12DeviceExt3,
    0x3aefa75c, 0xc9f3, 0x4b7f, 0xa1, 0x80, 0x5d, 0xf6, 0x95, 0xd0, 0x83, 0xbf);

/* vkd3d-proton ID3D12DXVKInteropDevice */
DEFINE_GUID(IID_ID3D12DXVKInteropDevice,
    0x39da4e09, 0xbd1c, 0x4198, 0x9f, 0xae, 0x86, 0xbb, 0xe3, 0xbe, 0x41, 0xfd);

/* AMD Extension GUIDs */
DEFINE_GUID(IID_IAmdExtFfxApi,
    0xb58d6601, 0x7401, 0x4234, 0x81, 0x80, 0x6f, 0xeb, 0xfc, 0x0e, 0x48, 0x4c);
DEFINE_GUID(IID_IAmdExtAntiLagApi,
    0x44085fbe, 0xe839, 0x40c5, 0xbf, 0x38, 0x0e, 0xbc, 0x5a, 0xb4, 0xd0, 0xa6);
DEFINE_GUID(IID_IAmdExtD3DFactory,
    0x014937ec, 0x9288, 0x446f, 0xa9, 0xac, 0xd7, 0x5a, 0x8e, 0x3a, 0x98, 0x4f);
DEFINE_GUID(IID_IAmdExtD3DShaderIntrinsics,
    0xba019d53, 0xccab, 0x4cbd, 0xb5, 0x6a, 0x72, 0x30, 0xed, 0x43, 0x30, 0xad);
DEFINE_GUID(IID_IAmdExtD3DDevice,
    0x8104c0fc, 0x7413, 0x410f, 0x8e, 0x83, 0xaa, 0x61, 0x7e, 0x90, 0x86, 0x48);
DEFINE_GUID(IID_IAmdExtD3DDevice1,
    0x4bbcaf68, 0xeaf7, 0x4fa4, 0xb6, 0x53, 0xcb, 0x45, 0x8c, 0x33, 0x4a, 0x4e);
DEFINE_GUID(IID_IAmdExtD3DDevice8,
    0xf714e11a, 0xb54e, 0x4e0f, 0xab, 0xc5, 0xdf, 0x58, 0xb1, 0x81, 0x33, 0xd1);
DEFINE_GUID(IID_IAmdExtD3DCreateDevice,
    0xc4200955, 0xfd57, 0x481a, 0xbd, 0x22, 0x94, 0x71, 0x74, 0xc6, 0xc6, 0x98);

typedef enum D3D12_AGS_EXTENSION
{
    D3D12_AGS_EXTENSION_INTRINSICS_16 = 0,
    D3D12_AGS_EXTENSION_INTRINSICS_17 = 1,
    D3D12_AGS_EXTENSION_USER_MARKERS = 2,
    D3D12_AGS_EXTENSION_APP_REGISTRATION = 3,
    D3D12_AGS_EXTENSION_UAV_BIND_SLOT = 4,
    D3D12_AGS_EXTENSION_INTRINSICS_19 = 5,
    D3D12_AGS_EXTENSION_BASE_VERTEX = 6,
    D3D12_AGS_EXTENSION_BASE_INSTANCE = 7,
    D3D12_AGS_EXTENSION_GET_WAVE_SIZE = 8,
    D3D12_AGS_EXTENSION_FLOAT_CONVERSION = 9,
    D3D12_AGS_EXTENSION_READ_LANE_AT = 10,
    D3D12_AGS_EXTENSION_RAY_HIT_TOKEN = 11,
    D3D12_AGS_EXTENSION_SHADER_CLOCK = 12,
    D3D12_AGS_EXTENSION_WMMA_FP8 = 100,
    D3D12_AGS_EXTENSION_WMMA_FP8_NATIVE = 101
} D3D12_AGS_EXTENSION;

/* Minimal COM vtable layouts matching vkd3d_device_vkd3d_ext.idl */
typedef struct ID3D12DeviceExt3 ID3D12DeviceExt3;
typedef struct ID3D12DeviceExt3Vtbl
{
    /* IUnknown (slots 0..2) */
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ID3D12DeviceExt3 *This, REFIID riid, void **ppvObject);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ID3D12DeviceExt3 *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ID3D12DeviceExt3 *This);
    /* ID3D12DeviceExt (slots 3..9) */
    HRESULT (STDMETHODCALLTYPE *GetVulkanHandles)(ID3D12DeviceExt3 *This, void **vk_inst, void **vk_phys, void **vk_dev);
    BOOL    (STDMETHODCALLTYPE *GetExtensionSupport)(ID3D12DeviceExt3 *This, UINT ext);
    void   *CreateCubinComputeShaderWithName;
    void   *DestroyCubinComputeShader;
    void   *GetCudaTextureObject;
    void   *GetCudaSurfaceObject;
    void   *CaptureUAVInfo;
    /* ID3D12DeviceExt1 (slots 10..11) */
    void   *CreateResourceFromBorrowedHandle;
    void   *GetVulkanQueueInfoEx;
    /* ID3D12DeviceExt2 (slots 12..15) */
    void   *SupportsCubin64bit;
    void   *CreateCubinComputeShaderExV2;
    void   *GetCudaMergedTextureSamplerObject;
    void   *GetCudaIndependentDescriptorObject;
    /* ID3D12DeviceExt3 (slots 16..17) */
    BOOL    (STDMETHODCALLTYPE *SupportsAGSExtension)(ID3D12DeviceExt3 *This, D3D12_AGS_EXTENSION agsExtension);
    HRESULT (STDMETHODCALLTYPE *SetAGSUAVSlot)(ID3D12DeviceExt3 *This, UINT uavSlot);
} ID3D12DeviceExt3Vtbl;
struct ID3D12DeviceExt3 { const ID3D12DeviceExt3Vtbl *lpVtbl; };

typedef struct ID3D12DXVKInteropDevice ID3D12DXVKInteropDevice;
typedef struct ID3D12DXVKInteropDeviceVtbl
{
    /* IUnknown (slots 0..2) */
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(ID3D12DXVKInteropDevice *This, REFIID riid, void **ppvObject);
    ULONG   (STDMETHODCALLTYPE *AddRef)(ID3D12DXVKInteropDevice *This);
    ULONG   (STDMETHODCALLTYPE *Release)(ID3D12DXVKInteropDevice *This);
    /* ID3D12DXVKInteropDevice (slots 3..12) */
    HRESULT (STDMETHODCALLTYPE *GetDXGIAdapter)(ID3D12DXVKInteropDevice *This, REFIID iid, void **object);
    HRESULT (STDMETHODCALLTYPE *GetInstanceExtensions)(ID3D12DXVKInteropDevice *This, UINT *count, const char **exts);
    HRESULT (STDMETHODCALLTYPE *GetDeviceExtensions)(ID3D12DXVKInteropDevice *This, UINT *count, const char **exts);
    HRESULT (STDMETHODCALLTYPE *GetDeviceFeatures)(ID3D12DXVKInteropDevice *This, const void **features);
    HRESULT (STDMETHODCALLTYPE *GetVulkanHandles)(ID3D12DXVKInteropDevice *This, void **vk_inst, void **vk_phys, void **vk_dev);
    void   *GetVulkanQueueInfo;
    void   *GetVulkanImageLayout;
    void   *GetVulkanResourceInfo;
    void   *LockCommandQueue;
    void   *UnlockCommandQueue;
} ID3D12DXVKInteropDeviceVtbl;
struct ID3D12DXVKInteropDevice { const ID3D12DXVKInteropDeviceVtbl *lpVtbl; };

/* --------------------------------------------------------------------------
 * AMD Extension COM Interfaces
 * -------------------------------------------------------------------------- */

typedef struct IAmdExtFfxApi IAmdExtFfxApi;
typedef struct IAmdExtFfxApiVtbl
{
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IAmdExtFfxApi *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IAmdExtFfxApi *This);
    ULONG   (STDMETHODCALLTYPE *Release)(IAmdExtFfxApi *This);
    HRESULT (STDMETHODCALLTYPE *UpdateFfxApiProvider)(IAmdExtFfxApi *This, void *pData, unsigned int dataSizeInBytes);
} IAmdExtFfxApiVtbl;
struct IAmdExtFfxApi { const IAmdExtFfxApiVtbl *lpVtbl; };

typedef struct
{
    unsigned int waveSize;
    unsigned int minWaveSize;
    unsigned int maxWaveSize;
    unsigned int reserved[5];
} AmdExtD3DShaderIntrinsicsInfo;

typedef enum
{
    AmdExtD3DShaderIntrinsicsSupport_Readfirstlane        = 0x1,
    AmdExtD3DShaderIntrinsicsSupport_Barycentrics         = 0x8,
    AmdExtD3DShaderIntrinsicsSupport_WaveReduce           = 0x9,
    AmdExtD3DShaderIntrinsicsSupport_WaveScan             = 0xA,
    AmdExtD3DShaderIntrinsicsSupport_DrawIndex            = 0xE,
    AmdExtD3DShaderIntrinsicsSupport_AtomicU64            = 0xF,
    AmdExtD3DShaderIntrinsicsSupport_BaseInstance         = 0x10,
    AmdExtD3DShaderIntrinsicsSupport_BaseVertex           = 0x11,
    AmdExtD3DShaderIntrinsicsSupport_FloatConversion      = 0x12,
    AmdExtD3DShaderIntrinsicsSupport_GetWaveSize          = 0x13,
    AmdExtD3DShaderIntrinsicsSupport_ReadlaneAt           = 0x14,
    AmdExtD3DShaderIntrinsicsSupport_RayTraceHitToken     = 0x15,
    AmdExtD3DShaderIntrinsicsSupport_ShaderClock          = 0x16,
    AmdExtD3DShaderIntrinsicsSupport_ShaderRealtimeClock  = 0x17,
    AmdExtD3DShaderIntrinsicsSupport_WaveMatrix           = 0x1F,
    AmdExtD3DShaderIntrinsicsSupport_Float8Conversion     = 0x20,
} AmdExtD3DShaderIntrinsicsSupport;

typedef struct IAmdExtD3DShaderIntrinsics IAmdExtD3DShaderIntrinsics;
typedef struct IAmdExtD3DShaderIntrinsicsVtbl
{
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IAmdExtD3DShaderIntrinsics *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IAmdExtD3DShaderIntrinsics *This);
    ULONG   (STDMETHODCALLTYPE *Release)(IAmdExtD3DShaderIntrinsics *This);
    HRESULT (STDMETHODCALLTYPE *GetInfo)(IAmdExtD3DShaderIntrinsics *This, AmdExtD3DShaderIntrinsicsInfo *pInfo);
    HRESULT (STDMETHODCALLTYPE *CheckSupport)(IAmdExtD3DShaderIntrinsics *This, AmdExtD3DShaderIntrinsicsSupport opcode);
    HRESULT (STDMETHODCALLTYPE *Enable)(IAmdExtD3DShaderIntrinsics *This);
} IAmdExtD3DShaderIntrinsicsVtbl;
struct IAmdExtD3DShaderIntrinsics { const IAmdExtD3DShaderIntrinsicsVtbl *lpVtbl; };

typedef enum
{
    AMD_EXT_WMMA_TYPE_NONE = 0,
    AMD_EXT_WMMA_TYPE_FP8 = 6,
    AMD_EXT_WMMA_TYPE_FP32 = 2
} AmdExtWaveMatrixType;

typedef struct
{
    UINT m;
    UINT n;
    UINT k;
    AmdExtWaveMatrixType aType;
    AmdExtWaveMatrixType bType;
    AmdExtWaveMatrixType cType;
    AmdExtWaveMatrixType dType;
    BOOL saturatingAccumulation;
} AmdExtWaveMatrixProperties;

typedef struct IAmdExtD3DDevice8 IAmdExtD3DDevice8;
typedef struct IAmdExtD3DDevice8Vtbl
{
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IAmdExtD3DDevice8 *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IAmdExtD3DDevice8 *This);
    ULONG   (STDMETHODCALLTYPE *Release)(IAmdExtD3DDevice8 *This);
    HRESULT (STDMETHODCALLTYPE *CreateGraphicsPipelineState)(IAmdExtD3DDevice8 *This, const void *pInfo, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *pDesc, REFIID iid, void **ppPSO);
    void    (STDMETHODCALLTYPE *PushMarker)(IAmdExtD3DDevice8 *This, ID3D12GraphicsCommandList *pCmd, const char *pData);
    void    (STDMETHODCALLTYPE *PopMarker)(IAmdExtD3DDevice8 *This, ID3D12GraphicsCommandList *pCmd);
    void    (STDMETHODCALLTYPE *SetMarker)(IAmdExtD3DDevice8 *This, ID3D12GraphicsCommandList *pCmd, const char *pData);
    HRESULT (STDMETHODCALLTYPE *CheckExtFeatureSupport)(IAmdExtD3DDevice8 *This, UINT type, void *pData, SIZE_T size);
    HRESULT (STDMETHODCALLTYPE *CreateComputePipelineState)(IAmdExtD3DDevice8 *This, const void *pInfo, const D3D12_COMPUTE_PIPELINE_STATE_DESC *pDesc, REFIID iid, void **ppPSO);
    HRESULT (STDMETHODCALLTYPE *CreatePipelineState)(IAmdExtD3DDevice8 *This, const void *pInfo, const D3D12_PIPELINE_STATE_STREAM_DESC *pDesc, REFIID iid, void **ppPSO);
    void    (STDMETHODCALLTYPE *SetPrimitiveTopology)(IAmdExtD3DDevice8 *This, ID3D12GraphicsCommandList *pCmd, UINT topo);
    HRESULT (STDMETHODCALLTYPE *CreateComputePipelineFromElf)(IAmdExtD3DDevice8 *This, void *pInfo, REFIID iid, void **ppPSO);
    void    (STDMETHODCALLTYPE *SetKernelArguments)(IAmdExtD3DDevice8 *This, ID3D12GraphicsCommandList *pCmd, ULONG first, ULONG count, const void *ppValues);
    void    (STDMETHODCALLTYPE *GetGpuRtInterfaceVersion)(IAmdExtD3DDevice8 *This, void *pVer);
    void    (STDMETHODCALLTYPE *GetGpuRtBinaryVersion)(IAmdExtD3DDevice8 *This, void *pVer);
    HRESULT (STDMETHODCALLTYPE *CreateComputePipelineCrossCompile)(IAmdExtD3DDevice8 *This, const void *pInfo, REFIID iid, void **ppPSO);
    HRESULT (STDMETHODCALLTYPE *GetWaveMatrixProperties)(IAmdExtD3DDevice8 *This, SIZE_T *pCount, AmdExtWaveMatrixProperties *pProps);
} IAmdExtD3DDevice8Vtbl;
struct IAmdExtD3DDevice8 { const IAmdExtD3DDevice8Vtbl *lpVtbl; };

typedef struct IAmdExtD3DFactory IAmdExtD3DFactory;
typedef struct IAmdExtD3DFactoryVtbl
{
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IAmdExtD3DFactory *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IAmdExtD3DFactory *This);
    ULONG   (STDMETHODCALLTYPE *Release)(IAmdExtD3DFactory *This);
    HRESULT (STDMETHODCALLTYPE *CreateInterface)(IAmdExtD3DFactory *This, IUnknown *outer, REFIID iid, void **out);
} IAmdExtD3DFactoryVtbl;
struct IAmdExtD3DFactory { const IAmdExtD3DFactoryVtbl *lpVtbl; };

typedef struct IAmdExtD3DCreateDevice IAmdExtD3DCreateDevice;
typedef struct IAmdExtD3DCreateDeviceVtbl
{
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(IAmdExtD3DCreateDevice *This, REFIID riid, void **ppv);
    ULONG   (STDMETHODCALLTYPE *AddRef)(IAmdExtD3DCreateDevice *This);
    ULONG   (STDMETHODCALLTYPE *Release)(IAmdExtD3DCreateDevice *This);
    HRESULT (STDMETHODCALLTYPE *AmdD3D12CreateDevice)(IAmdExtD3DCreateDevice *This, IDXGIAdapter *adapter, D3D_FEATURE_LEVEL minLevel, REFIID iid, void **device, void *ext);
} IAmdExtD3DCreateDeviceVtbl;
struct IAmdExtD3DCreateDevice { const IAmdExtD3DCreateDeviceVtbl *lpVtbl; };

/* --------------------------------------------------------------------------
 * Scoped D3DKMTQueryAdapterInfo (KMTQAITYPE_UMDRIVERPRIVATE 0x260 / 0x4360)
 * Strictly scoped to amdxcffx64.dll / amd_fidelityfx_upscaler_dx12.dll via
 * per-module IAT hook on KERNEL32!GetProcAddress (never modifies WineCX win32u.so).
 * -------------------------------------------------------------------------- */

#define STATUS_SUCCESS_VAL          ((LONG)0x00000000L)
#define STATUS_BUFFER_TOO_SMALL_VAL ((LONG)0xC0000023L)
#define KMTQAITYPE_UMDRIVERPRIVATE  0

typedef struct _D3DKMT_QUERYADAPTERINFO
{
    UINT  hAdapter;
    UINT  Type;
    void *pPrivateDriverData;
    UINT  PrivateDriverDataSize;
} D3DKMT_QUERYADAPTERINFO;

typedef struct
{
    UINT32 reserved1[2];   /* 0x000 */
    UINT32 numInfo;        /* 0x008 */
    USHORT vendorID;       /* 0x00C */
    BYTE   reserved2[6];   /* 0x00E */
    USHORT deviceID;       /* 0x014 */
    BYTE   reserved3[0x94a];
    struct
    {
        BYTE   reserved1[0x894]; /* 0x000 */
        UINT32 pciInfo;          /* 0x894 */
        BYTE   reserved2[0x16c]; /* 0x898 */
        UINT32 adapterFamily;    /* 0xA04 */
        UINT32 adapterRevision;  /* 0xA08 */
        BYTE   reserved3[0x238]; /* 0xA0C */
        UINT32 unkFeature;       /* 0xC44 */
        UINT32 unkROP1;          /* 0xC48 */
        UINT32 unkROP2;          /* 0xC4C */
        BYTE   reserved4[0x2DB0];
    } info[1];
} AMDLargeDriverPrivate;

_Static_assert(sizeof(AMDLargeDriverPrivate) == 0x4360, "AMDLargeDriverPrivate size mismatch");

typedef LONG (WINAPI *PFN_D3DKMTQueryAdapterInfo)(const D3DKMT_QUERYADAPTERINFO *);
typedef FARPROC (WINAPI *PFN_GetProcAddress)(HMODULE, LPCSTR);

static PFN_D3DKMTQueryAdapterInfo g_orig_D3DKMTQueryAdapterInfo = NULL;
static PFN_GetProcAddress g_orig_GetProcAddress = NULL;
static USHORT g_cached_vendor_id = 0x1002;
static USHORT g_cached_device_id = 0;
static BOOL g_cached_fp8 = FALSE;
static BOOL g_cached_wmma = FALSE;
static BOOL g_cached_rdna2 = FALSE;

static const char *get_fsr4_model_env(void)
{
    const char *e = getenv("FSR4_MODEL");
    if (!e || !*e) e = getenv("PROTON_FSR4_MODEL");
    return (e && *e) ? e : NULL;
}

static BOOL fsr4_model_is_int8(void)
{
    const char *e = get_fsr4_model_env();
    return e && (!strcmp(e, "int8") || !strcmp(e, "int8_lite") || !strcmp(e, "int8_rdna2"));
}

static void resolve_adl_family_revision(UINT32 *out_family, UINT32 *out_rev)
{
    const char *e = get_fsr4_model_env();
    if (e)
    {
        if (!strcmp(e, "fp8"))             { *out_family = 0x98; *out_rev = 0x51; return; }
        if (!strcmp(e, "int8"))            { *out_family = 0x91; *out_rev = 0x01; return; }
        if (!strcmp(e, "int8_lite"))       { *out_family = 0x96; *out_rev = 0x01; return; }
        if (!strcmp(e, "int8_rdna2"))      { *out_family = 0x8f; *out_rev = 0x28; return; }
    }
    /* Capability-driven automatic fallback matching CachyOS/GE-Proton d3dkmt.c */
    if (g_cached_fp8 && g_cached_wmma)
    {
        *out_family = 0x98; *out_rev = 0x51; /* GFX12 / RDNA 4 FP8 */
    }
    else if (g_cached_wmma)
    {
        *out_family = 0x91; *out_rev = 0x01; /* GFX11 / RDNA 3 INT8 */
    }
    else if (g_cached_rdna2)
    {
        *out_family = 0x8f; *out_rev = 0x28; /* GFX10.3 / RDNA 2 INT8 */
    }
    else
    {
        *out_family = 0x8f; *out_rev = 0x02; /* RDNA 1 fallback (not FSR4-enabled) */
    }
}

static LONG WINAPI vulmet_D3DKMTQueryAdapterInfo(const D3DKMT_QUERYADAPTERINFO *desc)
{
    if (desc && desc->Type == KMTQAITYPE_UMDRIVERPRIVATE && g_cached_vendor_id == 0x1002)
    {
        if (desc->PrivateDriverDataSize == 0x260)
        {
            AMDXC_LOG("D3DKMTQueryAdapterInfo(UMDRIVERPRIVATE, 0x260) -> STATUS_BUFFER_TOO_SMALL");
            return STATUS_BUFFER_TOO_SMALL_VAL;
        }
        if (desc->PrivateDriverDataSize == 0x4360 && desc->pPrivateDriverData)
        {
            AMDLargeDriverPrivate *data = (AMDLargeDriverPrivate *)desc->pPrivateDriverData;
            UINT32 fam = 0x8f, rev = 0x28;
            resolve_adl_family_revision(&fam, &rev);
            memset(data, 0, sizeof(*data));
            data->vendorID = g_cached_vendor_id;
            data->deviceID = g_cached_device_id;
            data->numInfo = 1;
            data->info[0].pciInfo = 0;
            data->info[0].adapterFamily = fam;
            data->info[0].adapterRevision = rev;
            data->info[0].unkFeature = 1;
            data->info[0].unkROP1 = 4;
            data->info[0].unkROP2 = 4;
            AMDXC_LOG("D3DKMTQueryAdapterInfo(UMDRIVERPRIVATE, 0x4360) -> family=0x%x rev=0x%x dev=0x%x",
                      fam, rev, g_cached_device_id);
            return STATUS_SUCCESS_VAL;
        }
    }

    if (g_orig_D3DKMTQueryAdapterInfo)
        return g_orig_D3DKMTQueryAdapterInfo(desc);
    return (LONG)0xC0000002L; /* STATUS_NOT_IMPLEMENTED */
}

static FARPROC WINAPI vulmet_scoped_GetProcAddress(HMODULE hMod, LPCSTR lpProcName)
{
    FARPROC orig = g_orig_GetProcAddress ? g_orig_GetProcAddress(hMod, lpProcName) : NULL;
    if (lpProcName && ((ULONG_PTR)lpProcName > 0xFFFF) && strcmp(lpProcName, "D3DKMTQueryAdapterInfo") == 0)
    {
        if (orig && !g_orig_D3DKMTQueryAdapterInfo)
            g_orig_D3DKMTQueryAdapterInfo = (PFN_D3DKMTQueryAdapterInfo)orig;
        AMDXC_LOG("Intercepted scoped GetProcAddress(D3DKMTQueryAdapterInfo)");
        return (FARPROC)(void *)vulmet_D3DKMTQueryAdapterInfo;
    }
    return orig;
}

static BOOL install_scoped_iat_hook(HMODULE target_mod)
{
    if (!target_mod) return FALSE;
    BYTE *base = (BYTE *)target_mod;
    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return FALSE;
    IMAGE_NT_HEADERS64 *nt = (IMAGE_NT_HEADERS64 *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return FALSE;

    IMAGE_DATA_DIRECTORY *impDir = &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!impDir->VirtualAddress || !impDir->Size) return FALSE;

    if (!g_orig_GetProcAddress)
        g_orig_GetProcAddress = GetProcAddress;

    IMAGE_IMPORT_DESCRIPTOR *desc = (IMAGE_IMPORT_DESCRIPTOR *)(base + impDir->VirtualAddress);
    BOOL patched = FALSE;
    for (; desc->Name; desc++)
    {
        const char *dllName = (const char *)(base + desc->Name);
        if (_stricmp(dllName, "KERNEL32.dll") != 0 && _stricmp(dllName, "api-ms-win-core-libraryloader-l1-2-0.dll") != 0)
            continue;
        if (!desc->OriginalFirstThunk || !desc->FirstThunk)
            continue;

        IMAGE_THUNK_DATA64 *origThunk = (IMAGE_THUNK_DATA64 *)(base + desc->OriginalFirstThunk);
        IMAGE_THUNK_DATA64 *iatThunk  = (IMAGE_THUNK_DATA64 *)(base + desc->FirstThunk);
        for (; origThunk->u1.AddressOfData; origThunk++, iatThunk++)
        {
            if (IMAGE_SNAP_BY_ORDINAL64(origThunk->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *ibn = (IMAGE_IMPORT_BY_NAME *)(base + origThunk->u1.AddressOfData);
            if (strcmp((const char *)ibn->Name, "GetProcAddress") == 0)
            {
                if ((void *)(ULONG_PTR)iatThunk->u1.Function == (void *)vulmet_scoped_GetProcAddress)
                {
                    patched = TRUE;
                    continue;
                }
                DWORD oldProt = 0;
                if (VirtualProtect(&iatThunk->u1.Function, sizeof(iatThunk->u1.Function), PAGE_READWRITE, &oldProt))
                {
                    iatThunk->u1.Function = (ULONGLONG)(ULONG_PTR)vulmet_scoped_GetProcAddress;
                    VirtualProtect(&iatThunk->u1.Function, sizeof(iatThunk->u1.Function), oldProt, &oldProt);
                    patched = TRUE;
                    AMDXC_LOG("Installed scoped IAT GetProcAddress hook on module %p", (void *)target_mod);
                }
            }
        }
    }
    return patched;
}

/* --------------------------------------------------------------------------
 * TLS frame-generation context tracking (proton-ge fsr4-model-int8 patch)
 * -------------------------------------------------------------------------- */
#define FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION 0x00020001
static DWORD g_provider_type_tls = TLS_OUT_OF_INDEXES;

static BOOL creating_frame_generation(void)
{
    DWORD err = GetLastError();
    BOOL ret = (g_provider_type_tls != TLS_OUT_OF_INDEXES) &&
               ((ULONG_PTR)TlsGetValue(g_provider_type_tls) == FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION);
    SetLastError(err);
    return ret;
}

/* --------------------------------------------------------------------------
 * Capability probing via vkd3d-proton ID3D12DeviceExt3 & ID3D12DXVKInteropDevice
 * (Zero hardcoded device_id!)
 * -------------------------------------------------------------------------- */
static void check_intrinsic_support(ID3D12Device *device, BOOL *fp8, BOOL *p_wmma, ULONG *intrinsics,
                                    BOOL for_frame_generation)
{
    ID3D12DeviceExt3 *ext = NULL;
    const char *e;
    BOOL wmma = FALSE;
    BOOL native_fp8 = FALSE;

    if (fp8) *fp8 = FALSE;
    if (p_wmma) *p_wmma = FALSE;
    if (intrinsics) *intrinsics = 0;
    if (!device) return;

    if (FAILED(ID3D12Device_QueryInterface(device, &IID_ID3D12DeviceExt3, (void **)&ext)) || !ext)
        return;

    wmma = ext->lpVtbl->SupportsAGSExtension(ext, D3D12_AGS_EXTENSION_WMMA_FP8);
    native_fp8 = ext->lpVtbl->SupportsAGSExtension(ext, D3D12_AGS_EXTENSION_WMMA_FP8_NATIVE);
    g_cached_wmma = wmma;
    g_cached_fp8 = native_fp8;

    BOOL reported_fp8 = native_fp8;
    if ((e = getenv("DXIL_SPIRV_CONFIG")) && strstr(e, "wmma_rdna3_workaround"))
    {
        if (fsr4_model_is_int8() && !for_frame_generation)
        {
            AMDXC_LOG("FSR4_MODEL asks for INT8; hiding emulated FP8 from upscaler");
        }
        else if (wmma)
        {
            reported_fp8 = TRUE;
        }
    }

    if (fp8) *fp8 = reported_fp8;
    if (p_wmma) *p_wmma = wmma;

    if (intrinsics)
    {
        for (int i = D3D12_AGS_EXTENSION_INTRINSICS_16; i <= D3D12_AGS_EXTENSION_SHADER_CLOCK; i++)
        {
            if (ext->lpVtbl->SupportsAGSExtension(ext, (D3D12_AGS_EXTENSION)i))
                *intrinsics |= (1u << i);
        }
    }

    ext->lpVtbl->Release(ext);
}

static BOOL probe_rdna2_plus_capability(ID3D12Device *device)
{
    ID3D12DXVKInteropDevice *interop = NULL;
    IDXGIAdapter *adapter = NULL;
    const char **extensions = NULL;
    UINT ext_count = 0;
    BOOL has_vrs = FALSE;
    BOOL has_dot = FALSE;
    BOOL has_f16_i8 = FALSE;
    BOOL ret = FALSE;

    if (!device) return FALSE;
    if (FAILED(ID3D12Device_QueryInterface(device, &IID_ID3D12DXVKInteropDevice, (void **)&interop)) || !interop)
        return FALSE;

    if (SUCCEEDED(interop->lpVtbl->GetDXGIAdapter(interop, &IID_IDXGIAdapter, (void **)&adapter)) && adapter)
    {
        DXGI_ADAPTER_DESC desc;
        if (SUCCEEDED(IDXGIAdapter_GetDesc(adapter, &desc)))
        {
            g_cached_vendor_id = (USHORT)desc.VendorId;
            g_cached_device_id = (USHORT)desc.DeviceId;
        }
        IDXGIAdapter_Release(adapter);
    }

    if (g_cached_vendor_id != 0x1002)
        goto done;

    if (SUCCEEDED(interop->lpVtbl->GetDeviceExtensions(interop, &ext_count, NULL)) && ext_count > 0)
    {
        extensions = (const char **)malloc(sizeof(*extensions) * ext_count);
        if (extensions && SUCCEEDED(interop->lpVtbl->GetDeviceExtensions(interop, &ext_count, extensions)))
        {
            for (UINT i = 0; i < ext_count; i++)
            {
                if (!extensions[i]) continue;
                if (!strcmp(extensions[i], "VK_KHR_fragment_shading_rate")) has_vrs = TRUE;
                else if (!strcmp(extensions[i], "VK_KHR_shader_integer_dot_product")) has_dot = TRUE;
                else if (!strcmp(extensions[i], "VK_KHR_shader_float16_int8")) has_f16_i8 = TRUE;
            }
        }
        free(extensions);
    }

    /* RDNA 2+ capability gate: VRS (GFX10.3+) + DP4A + FP16/INT8 (zero device_id hardcoding) */
    ret = (has_vrs && has_dot && has_f16_i8);
    g_cached_rdna2 = ret;
    AMDXC_LOG("probe_rdna2_plus_capability: vendor=0x%04x vrs=%d dot=%d f16_i8=%d -> %d",
              g_cached_vendor_id, has_vrs, has_dot, has_f16_i8, ret);

done:
    interop->lpVtbl->Release(interop);
    return ret;
}

/* --------------------------------------------------------------------------
 * IAmdExtFfxApi implementation
 * -------------------------------------------------------------------------- */
typedef HRESULT (STDMETHODCALLTYPE *updateffxapi_pfn)(void *, unsigned int);
typedef HRESULT (STDMETHODCALLTYPE *updateffxapi_pfn_ex)(void *, unsigned int, void *);

struct ffxExternalProvider
{
    ULONG   structVersion;
    ULONG64 descType;
    ULONG64 versionId;
    const char *versionName;
    void *canProvide;
    void *createContext;
    void *destroyContext;
    void *configure;
    void *query;
    void *dispatch;
};

static updateffxapi_pfn_ex g_pUpdateFfxApiProviderEx = NULL;
static updateffxapi_pfn    g_pUpdateFfxApiProvider = NULL;
static HMODULE             g_amdffx = NULL;
static INIT_ONCE           g_init_once = INIT_ONCE_STATIC_INIT;
static BOOL                g_fsr4_env_present = FALSE;
static BOOL                g_fsr4_env_enabled = FALSE;
static BOOL                g_mlfg_env_present = FALSE;
static BOOL                g_mlfg_env_enabled = FALSE;
static BOOL                g_prefer_ffx_240 = FALSE;

static BOOL CALLBACK init_provider_once(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
    (void)once; (void)param; (void)ctx;
    const char *env;

    env = getenv("FSR4_UPGRADE");
    g_fsr4_env_present = (env != NULL);
    g_fsr4_env_enabled = (env && strcmp(env, "1") == 0);

    env = getenv("MLFG_UPGRADE");
    g_mlfg_env_present = (env != NULL);
    g_mlfg_env_enabled = (env && strcmp(env, "1") == 0);

    env = getenv("VULMET_FSR4_PREFER_FFX_240");
    g_prefer_ffx_240 = (env && strcmp(env, "1") == 0);

    const char *custom_path = getenv("VULMET_AMDXCFFX64_PATH");
    if (custom_path && *custom_path)
    {
        g_amdffx = LoadLibraryA(custom_path);
        AMDXC_LOG("LoadLibraryA(VULMET_AMDXCFFX64_PATH='%s') -> %p", custom_path, (void *)g_amdffx);
    }
    if (!g_amdffx && !g_prefer_ffx_240)
    {
        g_amdffx = LoadLibraryA("amdxcffx64.dll");
        AMDXC_LOG("LoadLibraryA('amdxcffx64.dll') -> %p", (void *)g_amdffx);
    }
    if (!g_amdffx)
    {
        if (g_prefer_ffx_240)
        {
            HMODULE ffxUp = GetModuleHandleA("amd_fidelityfx_upscaler_dx12.dll");
            if (ffxUp)
                install_scoped_iat_hook(ffxUp);
            AMDXC_LOG("VULMET_FSR4_PREFER_FFX_240=1: skipping legacy amdxcffx64.dll fallback (upscaler=%p)", (void *)ffxUp);
        }
        return TRUE;
    }

    install_scoped_iat_hook(g_amdffx);

    g_pUpdateFfxApiProviderEx = (updateffxapi_pfn_ex)GetProcAddress(g_amdffx, "UpdateFfxApiProviderEx");
    g_pUpdateFfxApiProvider   = (updateffxapi_pfn)GetProcAddress(g_amdffx, "UpdateFfxApiProvider");
    AMDXC_LOG("amdxcffx64 exports: Ex=%p Legacy=%p", (void *)g_pUpdateFfxApiProviderEx, (void *)g_pUpdateFfxApiProvider);
    return TRUE;
}

struct AMDFSR4FFX
{
    IAmdExtFfxApi IAmdExtFfxApi_iface;
    LONG ref;
    BOOL fp8_supported;
    BOOL fg_fp8_supported;
    BOOL rdna2;
};

static struct AMDFSR4FFX *impl_from_ffx(IAmdExtFfxApi *iface)
{
    return CONTAINING_RECORD(iface, struct AMDFSR4FFX, IAmdExtFfxApi_iface);
}

static HRESULT STDMETHODCALLTYPE AMDFSR4FFX_QueryInterface(IAmdExtFfxApi *iface, REFIID iid, void **obj)
{
    (void)iface; (void)iid;
    if (obj) *obj = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE AMDFSR4FFX_AddRef(IAmdExtFfxApi *iface)
{
    return (ULONG)InterlockedIncrement(&impl_from_ffx(iface)->ref);
}

static ULONG STDMETHODCALLTYPE AMDFSR4FFX_Release(IAmdExtFfxApi *iface)
{
    struct AMDFSR4FFX *self = impl_from_ffx(iface);
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (!r) free(self);
    return r;
}

static HRESULT STDMETHODCALLTYPE AMDFSR4FFX_UpdateFfxApiProvider(IAmdExtFfxApi *iface, void *_data, unsigned int size)
{
    struct AMDFSR4FFX *self = impl_from_ffx(iface);
    struct ffxExternalProvider *data = (struct ffxExternalProvider *)_data;
    struct unk_data { int unk[4]; struct unk_data *next; };
    struct unk_data unk_data[1] = {{{0, 1, 0, 0}, NULL}};

    if (!data) return E_INVALIDARG;

    if (g_provider_type_tls != TLS_OUT_OF_INDEXES)
        TlsSetValue(g_provider_type_tls, (void *)(ULONG_PTR)data->descType);

    InitOnceExecuteOnce(&g_init_once, init_provider_once, NULL, NULL);

    if (self->fp8_supported ||
        (self->fg_fp8_supported && data->descType == FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION) ||
        g_mlfg_env_enabled)
    {
        unk_data->unk[2] = (!g_mlfg_env_present || g_mlfg_env_enabled) ? 1 : 0;
    }

    if (!g_fsr4_env_enabled && !self->rdna2) return E_NOTIMPL;
    if (g_fsr4_env_present && !g_fsr4_env_enabled) return E_NOTIMPL;
    if (!g_amdffx)
    {
        if (g_prefer_ffx_240)
        {
            AMDXC_LOG("UpdateFfxApiProvider(descType=0x%llx) -> E_NOTIMPL (keeping official GPUOpen FFX 2.4.0 4.1.2 provider)",
                      (unsigned long long)data->descType);
            return E_NOTIMPL;
        }
        return E_NOINTERFACE;
    }

    if (g_pUpdateFfxApiProviderEx)
    {
        HRESULT ret = g_pUpdateFfxApiProviderEx(data, size, unk_data);
        AMDXC_LOG("UpdateFfxApiProviderEx(descType=0x%llx) -> 0x%lx (ver=%s)",
                  (unsigned long long)data->descType, (unsigned long)ret,
                  data->versionName ? data->versionName : "(null)");
        return ret;
    }

    if (g_pUpdateFfxApiProvider)
    {
        if (!self->fp8_supported) return E_NOINTERFACE;
        if (!g_fsr4_env_enabled) return E_NOINTERFACE;
        HRESULT ret = g_pUpdateFfxApiProvider(data, size);
        AMDXC_LOG("UpdateFfxApiProvider(descType=0x%llx) -> 0x%lx",
                  (unsigned long long)data->descType, (unsigned long)ret);
        return ret;
    }

    return E_NOINTERFACE;
}

static const IAmdExtFfxApiVtbl AMDFSR4FFX_vtable = {
    AMDFSR4FFX_QueryInterface,
    AMDFSR4FFX_AddRef,
    AMDFSR4FFX_Release,
    AMDFSR4FFX_UpdateFfxApiProvider
};

/* --------------------------------------------------------------------------
 * IAmdExtD3DShaderIntrinsics implementation
 * -------------------------------------------------------------------------- */
struct AmdExtD3DShaderIntrinsicsImpl
{
    IAmdExtD3DShaderIntrinsics iface;
    LONG ref;
    BOOL supports_wmma;
    BOOL supports_fp8;
    ULONG intrinsics;
};

static struct AmdExtD3DShaderIntrinsicsImpl *impl_from_intr(IAmdExtD3DShaderIntrinsics *iface)
{
    return CONTAINING_RECORD(iface, struct AmdExtD3DShaderIntrinsicsImpl, iface);
}

static HRESULT STDMETHODCALLTYPE Intr_QueryInterface(IAmdExtD3DShaderIntrinsics *iface, REFIID iid, void **out)
{
    (void)iface; (void)iid;
    if (out) *out = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE Intr_AddRef(IAmdExtD3DShaderIntrinsics *iface)
{
    return (ULONG)InterlockedIncrement(&impl_from_intr(iface)->ref);
}

static ULONG STDMETHODCALLTYPE Intr_Release(IAmdExtD3DShaderIntrinsics *iface)
{
    struct AmdExtD3DShaderIntrinsicsImpl *self = impl_from_intr(iface);
    ULONG r = (ULONG)InterlockedDecrement(&self->ref);
    if (!r) free(self);
    return r;
}

static HRESULT STDMETHODCALLTYPE Intr_GetInfo(IAmdExtD3DShaderIntrinsics *iface, AmdExtD3DShaderIntrinsicsInfo *info)
{
    (void)iface;
    if (info)
    {
        memset(info, 0, sizeof(*info));
        info->waveSize = 32;
        info->minWaveSize = 32;
        info->maxWaveSize = 64;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE Intr_CheckSupport(IAmdExtD3DShaderIntrinsics *iface, AmdExtD3DShaderIntrinsicsSupport op)
{
    struct AmdExtD3DShaderIntrinsicsImpl *self = impl_from_intr(iface);
    if (op == AmdExtD3DShaderIntrinsicsSupport_Float8Conversion && self->supports_fp8) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_WaveMatrix && self->supports_wmma) return S_OK;
    if (op >= AmdExtD3DShaderIntrinsicsSupport_Readfirstlane && op <= AmdExtD3DShaderIntrinsicsSupport_Barycentrics &&
        (self->intrinsics & (1u << D3D12_AGS_EXTENSION_INTRINSICS_16))) return S_OK;
    if (op >= AmdExtD3DShaderIntrinsicsSupport_WaveReduce && op <= AmdExtD3DShaderIntrinsicsSupport_WaveScan &&
        (self->intrinsics & (1u << D3D12_AGS_EXTENSION_INTRINSICS_17))) return S_OK;
    if (op >= AmdExtD3DShaderIntrinsicsSupport_DrawIndex && op <= AmdExtD3DShaderIntrinsicsSupport_AtomicU64 &&
        (self->intrinsics & (1u << D3D12_AGS_EXTENSION_INTRINSICS_19))) return S_OK;
    if (op >= AmdExtD3DShaderIntrinsicsSupport_ShaderClock && op <= AmdExtD3DShaderIntrinsicsSupport_ShaderRealtimeClock &&
        (self->intrinsics & (1u << D3D12_AGS_EXTENSION_SHADER_CLOCK))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_BaseInstance && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_BASE_INSTANCE))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_BaseVertex && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_BASE_VERTEX))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_GetWaveSize && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_GET_WAVE_SIZE))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_FloatConversion && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_FLOAT_CONVERSION))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_ReadlaneAt && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_READ_LANE_AT))) return S_OK;
    if (op == AmdExtD3DShaderIntrinsicsSupport_RayTraceHitToken && (self->intrinsics & (1u << D3D12_AGS_EXTENSION_RAY_HIT_TOKEN))) return S_OK;
    return E_NOTIMPL;
}

static HRESULT STDMETHODCALLTYPE Intr_Enable(IAmdExtD3DShaderIntrinsics *iface)
{
    (void)iface;
    return S_OK;
}

static const IAmdExtD3DShaderIntrinsicsVtbl Intr_vtable = {
    Intr_QueryInterface,
    Intr_AddRef,
    Intr_Release,
    Intr_GetInfo,
    Intr_CheckSupport,
    Intr_Enable
};

/* --------------------------------------------------------------------------
 * IAmdExtD3DDevice8 implementation
 * -------------------------------------------------------------------------- */
struct AmdExtD3DDevice8Impl
{
    IAmdExtD3DDevice8 iface;
    LONG ref;
    BOOL fp8_supported;
};

static struct AmdExtD3DDevice8Impl *impl_from_dev8(IAmdExtD3DDevice8 *iface)
{
    return CONTAINING_RECORD(iface, struct AmdExtD3DDevice8Impl, iface);
}

static HRESULT STDMETHODCALLTYPE Dev8_QI(IAmdExtD3DDevice8 *iface, REFIID iid, void **out) { (void)iface; (void)iid; if (out) *out = NULL; return E_NOINTERFACE; }
static ULONG STDMETHODCALLTYPE Dev8_AddRef(IAmdExtD3DDevice8 *iface) { return (ULONG)InterlockedIncrement(&impl_from_dev8(iface)->ref); }
static ULONG STDMETHODCALLTYPE Dev8_Release(IAmdExtD3DDevice8 *iface) { struct AmdExtD3DDevice8Impl *s = impl_from_dev8(iface); ULONG r = (ULONG)InterlockedDecrement(&s->ref); if (!r) free(s); return r; }
static HRESULT STDMETHODCALLTYPE Dev8_CreateGfxPSO(IAmdExtD3DDevice8 *i, const void *a, const D3D12_GRAPHICS_PIPELINE_STATE_DESC *b, REFIID c, void **d) { (void)i;(void)a;(void)b;(void)c;(void)d; return E_NOTIMPL; }
static void STDMETHODCALLTYPE Dev8_PushMarker(IAmdExtD3DDevice8 *i, ID3D12GraphicsCommandList *a, const char *b) { (void)i;(void)a;(void)b; }
static void STDMETHODCALLTYPE Dev8_PopMarker(IAmdExtD3DDevice8 *i, ID3D12GraphicsCommandList *a) { (void)i;(void)a; }
static void STDMETHODCALLTYPE Dev8_SetMarker(IAmdExtD3DDevice8 *i, ID3D12GraphicsCommandList *a, const char *b) { (void)i;(void)a;(void)b; }
static HRESULT STDMETHODCALLTYPE Dev8_CheckExt(IAmdExtD3DDevice8 *i, UINT a, void *b, SIZE_T c) { (void)i;(void)a;(void)b;(void)c; return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE Dev8_CreateCompPSO(IAmdExtD3DDevice8 *i, const void *a, const D3D12_COMPUTE_PIPELINE_STATE_DESC *b, REFIID c, void **d) { (void)i;(void)a;(void)b;(void)c;(void)d; return E_NOTIMPL; }
static HRESULT STDMETHODCALLTYPE Dev8_CreatePSO(IAmdExtD3DDevice8 *i, const void *a, const D3D12_PIPELINE_STATE_STREAM_DESC *b, REFIID c, void **d) { (void)i;(void)a;(void)b;(void)c;(void)d; return E_NOTIMPL; }
static void STDMETHODCALLTYPE Dev8_SetTopo(IAmdExtD3DDevice8 *i, ID3D12GraphicsCommandList *a, UINT b) { (void)i;(void)a;(void)b; }
static HRESULT STDMETHODCALLTYPE Dev8_CreateElf(IAmdExtD3DDevice8 *i, void *a, REFIID b, void **c) { (void)i;(void)a;(void)b;(void)c; return E_NOTIMPL; }
static void STDMETHODCALLTYPE Dev8_SetKArgs(IAmdExtD3DDevice8 *i, ID3D12GraphicsCommandList *a, ULONG b, ULONG c, const void *d) { (void)i;(void)a;(void)b;(void)c;(void)d; }
static void STDMETHODCALLTYPE Dev8_GetRtIface(IAmdExtD3DDevice8 *i, void *a) { (void)i;(void)a; }
static void STDMETHODCALLTYPE Dev8_GetRtBin(IAmdExtD3DDevice8 *i, void *a) { (void)i;(void)a; }
static HRESULT STDMETHODCALLTYPE Dev8_CreateCross(IAmdExtD3DDevice8 *i, const void *a, REFIID b, void **c) { (void)i;(void)a;(void)b;(void)c; return E_NOTIMPL; }

static HRESULT STDMETHODCALLTYPE Dev8_GetWaveMatrixProps(IAmdExtD3DDevice8 *iface, SIZE_T *pCount, AmdExtWaveMatrixProperties *pProps)
{
    struct AmdExtD3DDevice8Impl *self = impl_from_dev8(iface);
    static const AmdExtWaveMatrixProperties prop[1] = {
        { 16, 16, 16, AMD_EXT_WMMA_TYPE_FP8, AMD_EXT_WMMA_TYPE_FP8, AMD_EXT_WMMA_TYPE_FP32, AMD_EXT_WMMA_TYPE_FP32, FALSE }
    };
    if (!pCount) return E_INVALIDARG;
    if (!self->fp8_supported) { *pCount = 0; return S_OK; }
    if (*pCount >= 1)
    {
        *pCount = 1;
        if (pProps) memcpy(pProps, prop, sizeof(prop));
        return S_OK;
    }
    return HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
}

static const IAmdExtD3DDevice8Vtbl Dev8_vtable = {
    Dev8_QI, Dev8_AddRef, Dev8_Release,
    Dev8_CreateGfxPSO, Dev8_PushMarker, Dev8_PopMarker, Dev8_SetMarker,
    Dev8_CheckExt, Dev8_CreateCompPSO, Dev8_CreatePSO, Dev8_SetTopo,
    Dev8_CreateElf, Dev8_SetKArgs, Dev8_GetRtIface, Dev8_GetRtBin,
    Dev8_CreateCross, Dev8_GetWaveMatrixProps
};

/* --------------------------------------------------------------------------
 * IAmdExtD3DFactory & IAmdExtD3DCreateDevice
 * -------------------------------------------------------------------------- */
static HRESULT STDMETHODCALLTYPE Factory_QI(IAmdExtD3DFactory *i, REFIID iid, void **out) { (void)i;(void)iid; if (out) *out = NULL; return E_NOINTERFACE; }
static ULONG STDMETHODCALLTYPE Factory_AddRef(IAmdExtD3DFactory *i) { (void)i; return 2; }
static ULONG STDMETHODCALLTYPE Factory_Release(IAmdExtD3DFactory *i) { (void)i; return 1; }
static HRESULT STDMETHODCALLTYPE Factory_CreateInterface(IAmdExtD3DFactory *i, IUnknown *outer, REFIID iid, void **out)
{
    (void)i;
    if (!out) return E_INVALIDARG;
    *out = NULL;
    if (IsEqualGUID(iid, &IID_IAmdExtD3DShaderIntrinsics))
    {
        struct AmdExtD3DShaderIntrinsicsImpl *s = (struct AmdExtD3DShaderIntrinsicsImpl *)calloc(1, sizeof(*s));
        if (!s) return E_OUTOFMEMORY;
        s->iface.lpVtbl = &Intr_vtable;
        s->ref = 1;
        check_intrinsic_support((ID3D12Device *)outer, &s->supports_fp8, &s->supports_wmma, &s->intrinsics, creating_frame_generation());
        *out = &s->iface;
        return S_OK;
    }
    if (IsEqualGUID(iid, &IID_IAmdExtD3DDevice8))
    {
        struct AmdExtD3DDevice8Impl *s = (struct AmdExtD3DDevice8Impl *)calloc(1, sizeof(*s));
        if (!s) return E_OUTOFMEMORY;
        s->iface.lpVtbl = &Dev8_vtable;
        s->ref = 1;
        check_intrinsic_support((ID3D12Device *)outer, &s->fp8_supported, NULL, NULL, creating_frame_generation());
        *out = &s->iface;
        return S_OK;
    }
    if (IsEqualGUID(iid, &IID_IAmdExtD3DDevice) || IsEqualGUID(iid, &IID_IAmdExtD3DDevice1))
        return E_NOINTERFACE;
    return E_NOINTERFACE;
}

static const IAmdExtD3DFactoryVtbl Factory_vtable = {
    Factory_QI, Factory_AddRef, Factory_Release, Factory_CreateInterface
};
static IAmdExtD3DFactory g_factory = { &Factory_vtable };

static HRESULT STDMETHODCALLTYPE CreateDev_QI(IAmdExtD3DCreateDevice *i, REFIID iid, void **out) { (void)i;(void)iid; if (out) *out = NULL; return E_NOTIMPL; }
static ULONG STDMETHODCALLTYPE CreateDev_AddRef(IAmdExtD3DCreateDevice *i) { (void)i; return 2; }
static ULONG STDMETHODCALLTYPE CreateDev_Release(IAmdExtD3DCreateDevice *i) { (void)i; return 1; }
static HRESULT STDMETHODCALLTYPE CreateDev_Create(IAmdExtD3DCreateDevice *i, IDXGIAdapter *adapter, D3D_FEATURE_LEVEL minLevel, REFIID iid, void **device, void *ext)
{
    (void)i; (void)ext;
    HMODULE d3d12 = LoadLibraryW(L"d3d12.dll");
    if (!d3d12) return E_FAIL;
    typedef HRESULT (WINAPI *PFN_D3D12CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);
    PFN_D3D12CreateDevice pCreate = (PFN_D3D12CreateDevice)GetProcAddress(d3d12, "D3D12CreateDevice");
    HRESULT hr = pCreate ? pCreate((IUnknown *)adapter, minLevel, iid, device) : E_FAIL;
    FreeLibrary(d3d12);
    return hr;
}

static const IAmdExtD3DCreateDeviceVtbl CreateDev_vtable = {
    CreateDev_QI, CreateDev_AddRef, CreateDev_Release, CreateDev_Create
};
static IAmdExtD3DCreateDevice g_create_dev = { &CreateDev_vtable };

/* --------------------------------------------------------------------------
 * Exported entry points
 * -------------------------------------------------------------------------- */
HRESULT __cdecl AmdExtD3DCreateInterface(IUnknown *outer, REFIID iid, void **obj)
{
    if (!obj) return E_INVALIDARG;
    *obj = NULL;

    /* If amd_fidelityfx_upscaler_dx12.dll or amdxcffx64.dll is calling us, install our scoped IAT hook on it */
    HMODULE callerMod = NULL;
    if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           (LPCSTR)__builtin_return_address(0), &callerMod) && callerMod)
    {
        char modPath[MAX_PATH] = {0};
        if (GetModuleFileNameA(callerMod, modPath, MAX_PATH) > 0)
        {
            const char *base = strrchr(modPath, '\\');
            base = base ? base + 1 : modPath;
            if (_stricmp(base, "amdxcffx64.dll") == 0 ||
                _stricmp(base, "amd_fidelityfx_upscaler_dx12.dll") == 0 ||
                _stricmp(base, "amd_fidelityfx_dx12.dll") == 0)
            {
                install_scoped_iat_hook(callerMod);
            }
        }
    }
    {
        HMODULE ffxUp = GetModuleHandleA("amd_fidelityfx_upscaler_dx12.dll");
        if (ffxUp && ffxUp != callerMod)
            install_scoped_iat_hook(ffxUp);
    }

    if (IsEqualGUID(iid, &IID_IAmdExtFfxApi))
    {
        struct AMDFSR4FFX *ffx = (struct AMDFSR4FFX *)calloc(1, sizeof(*ffx));
        if (!ffx) return E_OUTOFMEMORY;
        ffx->IAmdExtFfxApi_iface.lpVtbl = &AMDFSR4FFX_vtable;
        ffx->ref = 1;
        ffx->rdna2 = probe_rdna2_plus_capability((ID3D12Device *)outer);
        check_intrinsic_support((ID3D12Device *)outer, &ffx->fp8_supported, NULL, NULL, FALSE);
        check_intrinsic_support((ID3D12Device *)outer, &ffx->fg_fp8_supported, NULL, NULL, TRUE);
        *obj = &ffx->IAmdExtFfxApi_iface;
        return S_OK;
    }
    if (IsEqualGUID(iid, &IID_IAmdExtAntiLagApi))
    {
        return outer ? ID3D12Device_QueryInterface((ID3D12Device *)outer, &IID_IAmdExtAntiLagApi, obj) : E_INVALIDARG;
    }
    if (IsEqualGUID(iid, &IID_IAmdExtD3DFactory))
    {
        *obj = &g_factory;
        return S_OK;
    }
    if (IsEqualGUID(iid, &IID_IAmdExtD3DCreateDevice))
    {
        *obj = &g_create_dev;
        return S_OK;
    }
    return E_NOINTERFACE;
}

HMODULE WINAPI AmdGetDxcModuleHandle(void)
{
    return GetModuleHandleA(NULL);
}

HRESULT WINAPI GetSettingsBlobsAll(void) { return E_NOTIMPL; }
HRESULT WINAPI OpenAdapter12(void *pOpenData) { (void)pOpenData; return E_NOTIMPL; }
HRESULT WINAPI OpenShimInterface(void *pData) { (void)pData; return E_NOTIMPL; }

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    (void)inst; (void)reserved;
    if (reason == DLL_PROCESS_ATTACH)
    {
        g_provider_type_tls = TlsAlloc();
        const char *env = getenv("FSR_WATERMARK");
        const char *ind = getenv("PROTON_FSR4_INDICATOR");
        if ((env && strcmp(env, "1") == 0) || (ind && strcmp(ind, "1") == 0))
            _putenv("MLSR-WATERMARK=1");
        env = getenv("FSR_FG_WATERMARK");
        if (env && strcmp(env, "1") == 0)
            _putenv("MLFI-WATERMARK=1");
        AMDXC_LOG("DllMain(ATTACH) FSR4_UPGRADE=%s FSR4_MODEL=%s MLSR-WATERMARK=%s",
                  getenv("FSR4_UPGRADE") ? getenv("FSR4_UPGRADE") : "(unset)",
                  get_fsr4_model_env() ? get_fsr4_model_env() : "(auto)",
                  getenv("MLSR-WATERMARK") ? getenv("MLSR-WATERMARK") : "(unset)");
    }
    else if (reason == DLL_PROCESS_DETACH)
    {
        if (g_provider_type_tls != TLS_OUT_OF_INDEXES)
        {
            TlsFree(g_provider_type_tls);
            g_provider_type_tls = TLS_OUT_OF_INDEXES;
        }
    }
    return TRUE;
}
