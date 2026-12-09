#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winver.h>
#include <mmsystem.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>
#include <dxgi1_6.h>
#include <d3d12.h>
#include <d3d11.h>
#include <GL/gl.h>

#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

/* ============================================================================
 * Port86 Win64 Graphics & Runtime Capability Probe (port86-gfx-probe.exe)
 *
 * Dynamically loads D3D12, DXGI, D3D11, Vulkan (winevulkan), OpenGL, and
 * Windows audio APIs inside the live Wine prefix to break the black box.
 * Outputs structured JSON (--json) and/or a human-readable summary.
 * ========================================================================== */

#define PROBE_SCHEMA_VERSION 1

/* Explicit GUIDs so we never depend on external dxguid/uuid link quirks */
static const GUID P86_IID_IDXGIFactory1 =
    { 0x770aae78, 0xf26f, 0x4dba, { 0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87 } };
static const GUID P86_IID_IDXGIDevice =
    { 0x54ec77fa, 0x1377, 0x44e6, { 0x8c, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c } };
static const GUID P86_IID_ID3D12Device =
    { 0x189819f1, 0x1db6, 0x4b57, { 0xbe, 0x54, 0x18, 0x21, 0x33, 0x9b, 0x85, 0xf7 } };
static const GUID P86_CLSID_MMDeviceEnumerator =
    { 0xbcde0395, 0xe52f, 0x467c, { 0x8e, 0x3d, 0xc4, 0x57, 0x92, 0x91, 0x69, 0x2e } };
static const GUID P86_IID_IMMDeviceEnumerator =
    { 0xa95664d2, 0x9614, 0x4f35, { 0xa7, 0x46, 0xde, 0x8d, 0xb6, 0x36, 0x17, 0xe6 } };
static const PROPERTYKEY P86_PKEY_Device_FriendlyName = {
    { 0xa45c254e, 0xdf1c, 0x4efd, { 0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0 } },
    14
};

/* ---------- Dynamic string buffer for JSON & summary output ---------- */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} StrBuf;

static void sb_init(StrBuf *sb) {
    sb->cap = 8192;
    sb->len = 0;
    sb->data = (char *)malloc(sb->cap);
    if (sb->data) sb->data[0] = '\0';
}

static void sb_free(StrBuf *sb) {
    free(sb->data);
    sb->data = NULL;
    sb->len = sb->cap = 0;
}

static void sb_reserve(StrBuf *sb, size_t extra) {
    if (!sb->data) return;
    if (sb->len + extra + 1 <= sb->cap) return;
    size_t ncap = sb->cap * 2;
    while (ncap < sb->len + extra + 1) ncap *= 2;
    char *nd = (char *)realloc(sb->data, ncap);
    if (!nd) return;
    sb->data = nd;
    sb->cap = ncap;
}

static void sb_append_n(StrBuf *sb, const char *s, size_t n) {
    if (!s || !sb->data) return;
    sb_reserve(sb, n);
    if (sb->len + n + 1 > sb->cap) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

static void sb_append(StrBuf *sb, const char *s) {
    if (!s) return;
    sb_append_n(sb, s, strlen(s));
}

static void sb_printf(StrBuf *sb, const char *fmt, ...) {
    char stack_buf[1024];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(stack_buf, sizeof(stack_buf), fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if ((size_t)n < sizeof(stack_buf)) {
        sb_append_n(sb, stack_buf, (size_t)n);
        return;
    }
    char *heap_buf = (char *)malloc((size_t)n + 1);
    if (!heap_buf) return;
    va_start(ap, fmt);
    vsnprintf(heap_buf, (size_t)n + 1, fmt, ap);
    va_end(ap);
    sb_append_n(sb, heap_buf, (size_t)n);
    free(heap_buf);
}

static void sb_json_str(StrBuf *sb, const char *s) {
    if (!s) {
        sb_append(sb, "null");
        return;
    }
    sb_append_n(sb, "\"", 1);
    for (const unsigned char *p = (const unsigned char *)s; *p; ++p) {
        unsigned char c = *p;
        switch (c) {
            case '\"': sb_append(sb, "\\\""); break;
            case '\\': sb_append(sb, "\\\\"); break;
            case '\b': sb_append(sb, "\\b"); break;
            case '\f': sb_append(sb, "\\f"); break;
            case '\n': sb_append(sb, "\\n"); break;
            case '\r': sb_append(sb, "\\r"); break;
            case '\t': sb_append(sb, "\\t"); break;
            default:
                if (c < 0x20) {
                    sb_printf(sb, "\\u%04x", (unsigned)c);
                } else {
                    sb_append_n(sb, (const char *)p, 1);
                }
                break;
        }
    }
    sb_append_n(sb, "\"", 1);
}

static void wide_to_utf8(const WCHAR *w, char *out, size_t out_cap) {
    if (!out || out_cap == 0) return;
    out[0] = '\0';
    if (!w || !w[0]) return;
    int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, out, (int)out_cap, NULL, NULL);
    if (n <= 0) out[0] = '\0';
}

/* ---------- Data structures for probe results ---------- */

typedef struct {
    char name[64];
    bool loaded;
    char path[1024];
    uint64_t file_size;
    char file_version[128];
    char product_version[128];
    char file_description[256];
    char company_name[128];
    bool is_vkd3d_proton;
    bool has_allow_fl_without_sparse;
    bool is_dxvk;
    bool is_wine_builtin;
} ModuleProbeInfo;

typedef struct {
    const char *key;
    bool present;
    char value[1024];
} EnvProbeItem;

typedef struct {
    bool ok;
    DWORD major;
    DWORD minor;
    DWORD build;
    DWORD platform_id;
    char csd_version[128];
    char wine_version[128];
    char wine_build_id[256];
} OsVersionProbe;

typedef struct {
    uint32_t index;
    char description[256];
    uint32_t vendor_id;
    uint32_t device_id;
    uint32_t subsys_id;
    uint32_t revision;
    uint64_t dedicated_video_memory;
    uint64_t dedicated_system_memory;
    uint64_t shared_system_memory;
    uint32_t flags;
    bool driver_version_ok;
    char driver_version[64];
} DxgiAdapterProbe;

typedef struct {
    bool available;
    char error[256];
    int32_t create_hr;
    uint32_t adapter_index;
    char adapter_name[256];
    uint32_t max_feature_level;
    char max_feature_level_str[32];
    uint32_t highest_shader_model;
    char highest_shader_model_str[32];
    uint32_t resource_binding_tier;
    uint32_t tiled_resources_tier;
    bool rovs_supported;
    uint32_t conservative_rasterization_tier;
    uint32_t variable_shading_rate_tier;
    uint32_t shading_rate_image_tile_size;
    bool additional_shading_rates_supported;
    uint32_t mesh_shader_tier;
    uint32_t sampler_feedback_tier;
    uint32_t raytracing_tier;
    uint32_t render_passes_tier;
    uint32_t shader_cache_flags;
    char shader_cache_flags_str[256];
    bool typed_uav_load_additional_formats;
    bool double_precision_float_ops;
} D3D12Probe;

typedef struct {
    bool available;
    char error[256];
    uint32_t api_version;
    char api_version_str[32];
    uint32_t driver_version;
    uint32_t vendor_id;
    uint32_t device_id;
    uint32_t device_type;
    char device_name[256];
    uint32_t driver_id;
    char driver_id_str[64];
    char driver_name[256];
    char driver_info[256];
    uint32_t device_extension_count;
    bool sparse_binding;
    bool sparse_residency_buffer;
    bool sparse_residency_image_2d;
    bool ext_mesh_shader;
    bool mesh_shader;
    bool task_shader;
    bool ext_fragment_shading_rate;
    bool fragment_shading_rate;
    bool ext_conservative_rasterization;
    bool conservative_rasterization;
    bool ext_fragment_shader_interlock;
    bool fragment_shader_interlock;
    bool ext_ray_query;
    bool ray_query;
    bool ext_ray_tracing_pipeline;
    bool ray_tracing_pipeline;
} VulkanProbe;

typedef struct {
    bool available;
    char error[256];
    int32_t create_hr;
    uint32_t max_feature_level;
    char max_feature_level_str[32];
} D3D11Probe;

typedef struct {
    bool available;
    char error[256];
    char vendor[256];
    char renderer[256];
    char version[256];
    char glsl_version[256];
} OpenGLProbe;

typedef struct {
    uint32_t wave_out_num_devs;
    bool mmdevapi_ok;
    int32_t mmdevapi_hr;
    uint32_t active_render_endpoints;
    char default_render_endpoint[256];
    bool xaudio29_loaded;
    bool xaudio29_has_create_export;
    bool xaudio29_ok;
    int32_t xaudio29_hr;
    char xaudio29_path[1024];
    bool xaudio27_ok;
    int32_t xaudio27_hr;
    char error[256];
} AudioProbe;

/* ---------- Helpers ---------- */

static void format_feature_level(uint32_t fl, char *buf, size_t cap) {
    switch (fl) {
        case 0xc200: snprintf(buf, cap, "12_2"); break;
        case 0xc100: snprintf(buf, cap, "12_1"); break;
        case 0xc000: snprintf(buf, cap, "12_0"); break;
        case 0xb100: snprintf(buf, cap, "11_1"); break;
        case 0xb000: snprintf(buf, cap, "11_0"); break;
        case 0xa100: snprintf(buf, cap, "10_1"); break;
        case 0xa000: snprintf(buf, cap, "10_0"); break;
        case 0x9300: snprintf(buf, cap, "9_3"); break;
        case 0x9200: snprintf(buf, cap, "9_2"); break;
        case 0x9100: snprintf(buf, cap, "9_1"); break;
        default:     snprintf(buf, cap, "0x%x", fl); break;
    }
}

static void format_shader_model(uint32_t sm, char *buf, size_t cap) {
    if (sm == 0) {
        snprintf(buf, cap, "unknown");
        return;
    }
    uint32_t major = (sm >> 4) & 0xF;
    uint32_t minor = sm & 0xF;
    snprintf(buf, cap, "%u_%u", major, minor);
}

static const char *vk_driver_id_name(uint32_t id) {
    switch (id) {
        case 1:  return "AMD_PROPRIETARY";
        case 2:  return "AMD_OPEN_SOURCE";
        case 3:  return "MESA_RADV";
        case 4:  return "NVIDIA_PROPRIETARY";
        case 5:  return "INTEL_PROPRIETARY_WINDOWS";
        case 6:  return "INTEL_OPEN_SOURCE_MESA";
        case 12: return "MOLTENVK";
        case 13: return "MESA_LLVMPIPE";
        case 20: return "MESA_VENUS";
        case 25: return "MESA_DOZEN";
        case 26: return "MESA_NVK";
        case 27: return "MESA_HONEYKRISP";
        default: return "OTHER";
    }
}

static bool file_contains_markers(
    const WCHAR *wpath,
    uint64_t *out_size,
    bool *out_vkd3d_proton,
    bool *out_allow_fl_without_sparse,
    bool *out_dxvk,
    bool *out_wine_builtin
) {
    *out_size = 0;
    *out_vkd3d_proton = false;
    *out_allow_fl_without_sparse = false;
    *out_dxvk = false;
    *out_wine_builtin = false;

    HANDLE h = CreateFileW(wpath, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return false;

    LARGE_INTEGER li;
    if (GetFileSizeEx(h, &li) && li.QuadPart >= 0) {
        *out_size = (uint64_t)li.QuadPart;
    }

    /* Read header to detect Wine builtin / placeholder DLL signatures */
    unsigned char hdr[128];
    DWORD hr = 0;
    if (ReadFile(h, hdr, sizeof(hdr), &hr, NULL) && hr >= 0x58) {
        if (memcmp(hdr + 0x40, "Wine builtin DLL", 16) == 0 ||
            memcmp(hdr + 0x40, "Wine placeholder DLL", 20) == 0) {
            *out_wine_builtin = true;
        }
    }

    /* Scan file in 256 KB chunks with 64-byte overlap for binary markers (up to 32 MB) */
    if (*out_size > 0 && *out_size <= 32ULL * 1024ULL * 1024ULL) {
        SetFilePointer(h, 0, NULL, FILE_BEGIN);
        const size_t chunk_sz = 256 * 1024;
        const size_t overlap = 64;
        unsigned char *buf = (unsigned char *)malloc(chunk_sz + overlap);
        if (buf) {
            size_t carry = 0;
            DWORD nread = 0;
            while (ReadFile(h, buf + carry, (DWORD)chunk_sz, &nread, NULL) && nread > 0) {
                size_t total = carry + (size_t)nread;
                for (size_t i = 0; i < total; ++i) {
                    if (!*out_vkd3d_proton && i + 12 <= total &&
                        memcmp(buf + i, "vkd3d-proton", 12) == 0) {
                        *out_vkd3d_proton = true;
                    }
                    if (!*out_allow_fl_without_sparse && i + 23 <= total &&
                        memcmp(buf + i, "allow_fl_without_sparse", 23) == 0) {
                        *out_allow_fl_without_sparse = true;
                    }
                    if (!*out_dxvk && i + 10 <= total &&
                        (memcmp(buf + i, "DXVK_STATE", 10) == 0 || memcmp(buf + i, "dxvk-cache", 10) == 0)) {
                        *out_dxvk = true;
                    }
                }
                if (*out_vkd3d_proton && *out_allow_fl_without_sparse && *out_dxvk) {
                    break;
                }
                carry = total >= overlap ? overlap : total;
                memmove(buf, buf + (total - carry), carry);
            }
            free(buf);
        }
    }

    CloseHandle(h);
    return true;
}

static void query_version_string(void *ver_buf, WORD lang, WORD cp, const wchar_t *field, char *out, size_t out_cap) {
    if (!out || out_cap == 0) return;
    out[0] = '\0';
    wchar_t subblock[128];
    swprintf(subblock, sizeof(subblock) / sizeof(subblock[0]),
             L"\\StringFileInfo\\%04x%04x\\%ls", lang, cp, field);
    WCHAR *val = NULL;
    UINT len = 0;
    if (VerQueryValueW(ver_buf, subblock, (LPVOID *)&val, &len) && val && len > 0) {
        wide_to_utf8(val, out, out_cap);
    }
}

static void inspect_module_handle(const char *name, HMODULE mod, ModuleProbeInfo *info) {
    memset(info, 0, sizeof(*info));
    snprintf(info->name, sizeof(info->name), "%s", name);
    if (!mod) {
        info->loaded = false;
        return;
    }
    info->loaded = true;
    WCHAR wpath[1024];
    DWORD plen = GetModuleFileNameW(mod, wpath, (DWORD)(sizeof(wpath) / sizeof(wpath[0])));
    if (plen == 0 || plen >= sizeof(wpath) / sizeof(wpath[0])) {
        return;
    }
    wide_to_utf8(wpath, info->path, sizeof(info->path));
    file_contains_markers(
        wpath,
        &info->file_size,
        &info->is_vkd3d_proton,
        &info->has_allow_fl_without_sparse,
        &info->is_dxvk,
        &info->is_wine_builtin
    );

    DWORD dummy = 0;
    DWORD vsize = GetFileVersionInfoSizeW(wpath, &dummy);
    if (vsize > 0 && vsize < 1024 * 1024) {
        void *vbuf = malloc(vsize);
        if (vbuf) {
            if (GetFileVersionInfoW(wpath, 0, vsize, vbuf)) {
                VS_FIXEDFILEINFO *ffi = NULL;
                UINT flen = 0;
                if (VerQueryValueW(vbuf, L"\\", (LPVOID *)&ffi, &flen) && ffi && flen >= sizeof(VS_FIXEDFILEINFO)) {
                    snprintf(info->file_version, sizeof(info->file_version), "%u.%u.%u.%u",
                             (unsigned)HIWORD(ffi->dwFileVersionMS),
                             (unsigned)LOWORD(ffi->dwFileVersionMS),
                             (unsigned)HIWORD(ffi->dwFileVersionLS),
                             (unsigned)LOWORD(ffi->dwFileVersionLS));
                    snprintf(info->product_version, sizeof(info->product_version), "%u.%u.%u.%u",
                             (unsigned)HIWORD(ffi->dwProductVersionMS),
                             (unsigned)LOWORD(ffi->dwProductVersionMS),
                             (unsigned)HIWORD(ffi->dwProductVersionLS),
                             (unsigned)LOWORD(ffi->dwProductVersionLS));
                }
                struct { WORD lang; WORD cp; } *trans = NULL;
                UINT tlen = 0;
                WORD lang = 0x0409, cp = 0x04b0;
                if (VerQueryValueW(vbuf, L"\\VarFileInfo\\Translation", (LPVOID *)&trans, &tlen) &&
                    trans && tlen >= sizeof(*trans)) {
                    lang = trans[0].lang;
                    cp = trans[0].cp;
                }
                char str_fv[128] = {0};
                char str_pv[128] = {0};
                query_version_string(vbuf, lang, cp, L"FileVersion", str_fv, sizeof(str_fv));
                query_version_string(vbuf, lang, cp, L"ProductVersion", str_pv, sizeof(str_pv));
                query_version_string(vbuf, lang, cp, L"FileDescription", info->file_description, sizeof(info->file_description));
                query_version_string(vbuf, lang, cp, L"CompanyName", info->company_name, sizeof(info->company_name));
                if (str_fv[0]) snprintf(info->file_version, sizeof(info->file_version), "%s", str_fv);
                if (str_pv[0]) snprintf(info->product_version, sizeof(info->product_version), "%s", str_pv);
            }
            free(vbuf);
        }
    }

    /* Reconcile DXVK vs vkd3d-proton attribution using version-info CompanyName
     * (DXVK binaries reference "vkd3d-proton" strings internally for interop checks). */
    if (_stricmp(info->company_name, "DXVK") == 0) {
        info->is_dxvk = true;
        info->is_vkd3d_proton = false;
    } else if (_stricmp(info->company_name, "vkd3d-proton") == 0) {
        info->is_vkd3d_proton = true;
        info->is_dxvk = false;
    } else if (_stricmp(name, "dxgi.dll") == 0 || _stricmp(name, "d3d11.dll") == 0) {
        info->is_vkd3d_proton = false;
    }
}

/* ---------- OS & Wine version probe ---------- */

typedef LONG (WINAPI *PFN_RtlGetVersion)(PRTL_OSVERSIONINFOW);
typedef const char *(CDECL *PFN_wine_get_version)(void);
typedef const char *(CDECL *PFN_wine_get_build_id)(void);

static void probe_os_version(OsVersionProbe *out) {
    memset(out, 0, sizeof(*out));
    HMODULE ntdll = GetModuleHandleA("ntdll.dll");
    if (!ntdll) ntdll = LoadLibraryA("ntdll.dll");
    if (!ntdll) return;

    PFN_RtlGetVersion fn_ver = (PFN_RtlGetVersion)GetProcAddress(ntdll, "RtlGetVersion");
    if (fn_ver) {
        RTL_OSVERSIONINFOW vi;
        memset(&vi, 0, sizeof(vi));
        vi.dwOSVersionInfoSize = sizeof(vi);
        if (fn_ver(&vi) == 0) {
            out->ok = true;
            out->major = vi.dwMajorVersion;
            out->minor = vi.dwMinorVersion;
            out->build = vi.dwBuildNumber;
            out->platform_id = vi.dwPlatformId;
            wide_to_utf8(vi.szCSDVersion, out->csd_version, sizeof(out->csd_version));
        }
    }

    PFN_wine_get_version fn_wine_ver = (PFN_wine_get_version)GetProcAddress(ntdll, "wine_get_version");
    if (fn_wine_ver) {
        const char *v = fn_wine_ver();
        if (v) snprintf(out->wine_version, sizeof(out->wine_version), "%s", v);
    }
    PFN_wine_get_build_id fn_wine_bid = (PFN_wine_get_build_id)GetProcAddress(ntdll, "wine_get_build_id");
    if (fn_wine_bid) {
        const char *b = fn_wine_bid();
        if (b) snprintf(out->wine_build_id, sizeof(out->wine_build_id), "%s", b);
    }
}

/* ---------- Environment probe ---------- */

static const char *kEnvKeys[] = {
    "VKD3D_CONFIG",
    "VKD3D_FEATURE_LEVEL",
    "MESA_SHADER_CACHE_DIR",
    "MESA_SHADER_CACHE_MAX_SIZE",
    "VKD3D_SHADER_CACHE_PATH",
    "DRIRC_CONFIGDIR",
    "VK_ICD_FILENAMES",
    "VK_DRIVER_FILES",
    "WINEDLLOVERRIDES",
    "WINE_D3D_CONFIG",
    "DXVK_HUD",
    "ACCELVK_WSI_STATS",
};

#define NUM_ENV_KEYS (sizeof(kEnvKeys) / sizeof(kEnvKeys[0]))

static void probe_env_vars(EnvProbeItem *items) {
    for (size_t i = 0; i < NUM_ENV_KEYS; ++i) {
        items[i].key = kEnvKeys[i];
        items[i].present = false;
        items[i].value[0] = '\0';
        WCHAR wkey[128];
        WCHAR wval[1024];
        MultiByteToWideChar(CP_UTF8, 0, kEnvKeys[i], -1, wkey, 128);
        DWORD n = GetEnvironmentVariableW(wkey, wval, 1024);
        if (n > 0 && n < 1024) {
            items[i].present = true;
            wide_to_utf8(wval, items[i].value, sizeof(items[i].value));
        } else if (GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
            items[i].present = true;
        }
    }
}

/* ---------- DXGI + D3D12 probe ---------- */

typedef HRESULT (WINAPI *PFN_CreateDXGIFactory1)(REFIID, void **);
typedef HRESULT (WINAPI *PFN_D3D12CreateDevice)(IUnknown *, D3D_FEATURE_LEVEL, REFIID, void **);

#define MAX_DXGI_ADAPTERS 16

static void format_shader_cache_flags(uint32_t flags, char *out, size_t cap) {
    out[0] = '\0';
    if (flags == 0) {
        snprintf(out, cap, "NONE");
        return;
    }
    struct { uint32_t bit; const char *name; } map[] = {
        { 0x1,  "SINGLE_PSO" },
        { 0x2,  "LIBRARY" },
        { 0x4,  "AUTOMATIC_INPROC_CACHE" },
        { 0x8,  "AUTOMATIC_DISK_CACHE" },
        { 0x10, "DRIVER_MANAGED_CACHE" },
        { 0x20, "SHADER_CONTROL_CLEAR" },
        { 0x40, "SHADER_SESSION_DELETE" },
    };
    size_t pos = 0;
    for (size_t i = 0; i < sizeof(map) / sizeof(map[0]); ++i) {
        if (flags & map[i].bit) {
            int n = snprintf(out + pos, cap - pos, "%s%s", pos ? "|" : "", map[i].name);
            if (n > 0 && pos + (size_t)n < cap) pos += (size_t)n;
        }
    }
}

static void probe_dxgi_and_d3d12(
    DxgiAdapterProbe *adapters,
    uint32_t *out_adapter_count,
    D3D12Probe *d3d12,
    HMODULE *out_dxgi_mod,
    HMODULE *out_d3d12_mod,
    HMODULE *out_d3d12core_mod
) {
    *out_adapter_count = 0;
    memset(d3d12, 0, sizeof(*d3d12));
    *out_dxgi_mod = NULL;
    *out_d3d12_mod = NULL;
    *out_d3d12core_mod = NULL;

    HMODULE dxgi_mod = LoadLibraryA("dxgi.dll");
    *out_dxgi_mod = dxgi_mod;
    IDXGIAdapter1 *primary_hw_adapter = NULL;
    uint32_t primary_hw_index = 0;

    if (dxgi_mod) {
        PFN_CreateDXGIFactory1 fn_factory =
            (PFN_CreateDXGIFactory1)GetProcAddress(dxgi_mod, "CreateDXGIFactory1");
        IDXGIFactory1 *factory = NULL;
        if (fn_factory && SUCCEEDED(fn_factory(&P86_IID_IDXGIFactory1, (void **)&factory)) && factory) {
            for (UINT i = 0; i < MAX_DXGI_ADAPTERS; ++i) {
                IDXGIAdapter1 *adapter = NULL;
                HRESULT hr = IDXGIFactory1_EnumAdapters1(factory, i, &adapter);
                if (hr == DXGI_ERROR_NOT_FOUND || FAILED(hr) || !adapter) break;

                DXGI_ADAPTER_DESC1 desc;
                memset(&desc, 0, sizeof(desc));
                IDXGIAdapter1_GetDesc1(adapter, &desc);

                DxgiAdapterProbe *slot = &adapters[*out_adapter_count];
                memset(slot, 0, sizeof(*slot));
                slot->index = i;
                wide_to_utf8(desc.Description, slot->description, sizeof(slot->description));
                slot->vendor_id = desc.VendorId;
                slot->device_id = desc.DeviceId;
                slot->subsys_id = desc.SubSysId;
                slot->revision = desc.Revision;
                slot->dedicated_video_memory = (uint64_t)desc.DedicatedVideoMemory;
                slot->dedicated_system_memory = (uint64_t)desc.DedicatedSystemMemory;
                slot->shared_system_memory = (uint64_t)desc.SharedSystemMemory;
                slot->flags = desc.Flags;

                LARGE_INTEGER umd;
                umd.QuadPart = 0;
                if (SUCCEEDED(IDXGIAdapter1_CheckInterfaceSupport(adapter, &P86_IID_IDXGIDevice, &umd))) {
                    slot->driver_version_ok = true;
                    snprintf(slot->driver_version, sizeof(slot->driver_version), "%u.%u.%u.%u",
                             (unsigned)((umd.QuadPart >> 48) & 0xFFFF),
                             (unsigned)((umd.QuadPart >> 32) & 0xFFFF),
                             (unsigned)((umd.QuadPart >> 16) & 0xFFFF),
                             (unsigned)(umd.QuadPart & 0xFFFF));
                }

                bool is_sw = (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0;
                if (!primary_hw_adapter && !is_sw) {
                    primary_hw_adapter = adapter;
                    primary_hw_index = i;
                } else {
                    IDXGIAdapter1_Release(adapter);
                }
                (*out_adapter_count)++;
            }
            IDXGIFactory1_Release(factory);
        }
    }

    HMODULE d3d12_mod = LoadLibraryA("d3d12.dll");
    *out_d3d12_mod = d3d12_mod;
    if (!d3d12_mod) {
        snprintf(d3d12->error, sizeof(d3d12->error), "LoadLibrary(d3d12.dll) failed (err=%lu)",
                 (unsigned long)GetLastError());
        if (primary_hw_adapter) IDXGIAdapter1_Release(primary_hw_adapter);
        return;
    }

    PFN_D3D12CreateDevice fn_create =
        (PFN_D3D12CreateDevice)GetProcAddress(d3d12_mod, "D3D12CreateDevice");
    if (!fn_create) {
        snprintf(d3d12->error, sizeof(d3d12->error), "D3D12CreateDevice export not found");
        if (primary_hw_adapter) IDXGIAdapter1_Release(primary_hw_adapter);
        return;
    }

    ID3D12Device *dev = NULL;
    HRESULT hr = fn_create((IUnknown *)primary_hw_adapter, D3D_FEATURE_LEVEL_11_0,
                           &P86_IID_ID3D12Device, (void **)&dev);
    if (FAILED(hr) && primary_hw_adapter != NULL) {
        /* Fallback to default adapter NULL */
        hr = fn_create(NULL, D3D_FEATURE_LEVEL_11_0, &P86_IID_ID3D12Device, (void **)&dev);
    }
    *out_d3d12core_mod = GetModuleHandleA("d3d12core.dll");
    if (!*out_d3d12core_mod) {
        *out_d3d12core_mod = LoadLibraryA("d3d12core.dll");
    }

    d3d12->create_hr = (int32_t)hr;
    if (FAILED(hr) || !dev) {
        snprintf(d3d12->error, sizeof(d3d12->error), "D3D12CreateDevice failed (HRESULT=0x%08lx)",
                 (unsigned long)hr);
        if (primary_hw_adapter) IDXGIAdapter1_Release(primary_hw_adapter);
        return;
    }

    d3d12->available = true;
    d3d12->adapter_index = primary_hw_index;
    if (primary_hw_index < *out_adapter_count) {
        snprintf(d3d12->adapter_name, sizeof(d3d12->adapter_name), "%s", adapters[primary_hw_index].description);
    }

    /* MaxSupportedFeatureLevel */
    D3D_FEATURE_LEVEL fl_list[] = {
        D3D_FEATURE_LEVEL_11_0,
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_12_0,
        D3D_FEATURE_LEVEL_12_1,
        D3D_FEATURE_LEVEL_12_2
    };
    D3D12_FEATURE_DATA_FEATURE_LEVELS fl_data;
    memset(&fl_data, 0, sizeof(fl_data));
    fl_data.NumFeatureLevels = (UINT)(sizeof(fl_list) / sizeof(fl_list[0]));
    fl_data.pFeatureLevelsRequested = fl_list;
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_FEATURE_LEVELS, &fl_data, sizeof(fl_data)))) {
        d3d12->max_feature_level = (uint32_t)fl_data.MaxSupportedFeatureLevel;
        format_feature_level(d3d12->max_feature_level, d3d12->max_feature_level_str, sizeof(d3d12->max_feature_level_str));
    }

    /* HighestShaderModel: probe downward from 6.8 (0x68) to 5.1 (0x51) */
    static const uint32_t sm_candidates[] = { 0x68, 0x67, 0x66, 0x65, 0x64, 0x63, 0x62, 0x61, 0x60, 0x51 };
    for (size_t i = 0; i < sizeof(sm_candidates) / sizeof(sm_candidates[0]); ++i) {
        D3D12_FEATURE_DATA_SHADER_MODEL sm_data;
        sm_data.HighestShaderModel = (D3D_SHADER_MODEL)sm_candidates[i];
        if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_SHADER_MODEL, &sm_data, sizeof(sm_data)))) {
            d3d12->highest_shader_model = (uint32_t)sm_data.HighestShaderModel;
            break;
        }
    }
    format_shader_model(d3d12->highest_shader_model, d3d12->highest_shader_model_str, sizeof(d3d12->highest_shader_model_str));

    /* OPTIONS */
    D3D12_FEATURE_DATA_D3D12_OPTIONS opt0;
    memset(&opt0, 0, sizeof(opt0));
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_D3D12_OPTIONS, &opt0, sizeof(opt0)))) {
        d3d12->resource_binding_tier = (uint32_t)opt0.ResourceBindingTier;
        d3d12->tiled_resources_tier = (uint32_t)opt0.TiledResourcesTier;
        d3d12->rovs_supported = opt0.ROVsSupported != FALSE;
        d3d12->conservative_rasterization_tier = (uint32_t)opt0.ConservativeRasterizationTier;
        d3d12->typed_uav_load_additional_formats = opt0.TypedUAVLoadAdditionalFormats != FALSE;
        d3d12->double_precision_float_ops = opt0.DoublePrecisionFloatShaderOps != FALSE;
    }

    /* OPTIONS5: Raytracing & RenderPasses */
    D3D12_FEATURE_DATA_D3D12_OPTIONS5 opt5;
    memset(&opt5, 0, sizeof(opt5));
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_D3D12_OPTIONS5, &opt5, sizeof(opt5)))) {
        d3d12->raytracing_tier = (uint32_t)opt5.RaytracingTier;
        d3d12->render_passes_tier = (uint32_t)opt5.RenderPassesTier;
    }

    /* OPTIONS6: Variable Shading Rate */
    D3D12_FEATURE_DATA_D3D12_OPTIONS6 opt6;
    memset(&opt6, 0, sizeof(opt6));
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_D3D12_OPTIONS6, &opt6, sizeof(opt6)))) {
        d3d12->variable_shading_rate_tier = (uint32_t)opt6.VariableShadingRateTier;
        d3d12->shading_rate_image_tile_size = (uint32_t)opt6.ShadingRateImageTileSize;
        d3d12->additional_shading_rates_supported = opt6.AdditionalShadingRatesSupported != FALSE;
    }

    /* OPTIONS7: Mesh Shaders & Sampler Feedback */
    D3D12_FEATURE_DATA_D3D12_OPTIONS7 opt7;
    memset(&opt7, 0, sizeof(opt7));
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_D3D12_OPTIONS7, &opt7, sizeof(opt7)))) {
        d3d12->mesh_shader_tier = (uint32_t)opt7.MeshShaderTier;
        d3d12->sampler_feedback_tier = (uint32_t)opt7.SamplerFeedbackTier;
    }

    /* SHADER_CACHE */
    D3D12_FEATURE_DATA_SHADER_CACHE sc;
    memset(&sc, 0, sizeof(sc));
    if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_SHADER_CACHE, &sc, sizeof(sc)))) {
        d3d12->shader_cache_flags = (uint32_t)sc.SupportFlags;
    }
    format_shader_cache_flags(d3d12->shader_cache_flags, d3d12->shader_cache_flags_str, sizeof(d3d12->shader_cache_flags_str));

    ID3D12Device_Release(dev);
    if (primary_hw_adapter) IDXGIAdapter1_Release(primary_hw_adapter);
}

/* ---------- Wine-side Vulkan probe (dynamic vulkan-1.dll, ABI-exact) ---------- */

typedef void *P86_VkInstance;
typedef void *P86_VkPhysicalDevice;
typedef uint32_t P86_VkBool32;
typedef int32_t P86_VkResult;

#define P86_VK_MAKE_API_VERSION(variant, major, minor, patch) \
    ((((uint32_t)(variant)) << 29) | (((uint32_t)(major)) << 22) | (((uint32_t)(minor)) << 12) | ((uint32_t)(patch)))
#define P86_VK_API_VERSION_MAJOR(v) (((uint32_t)(v) >> 22) & 0x7FU)
#define P86_VK_API_VERSION_MINOR(v) (((uint32_t)(v) >> 12) & 0x3FFU)
#define P86_VK_API_VERSION_PATCH(v) ((uint32_t)(v) & 0xFFFU)

typedef struct {
    uint32_t sType;
    const void *pNext;
    const char *pApplicationName;
    uint32_t applicationVersion;
    const char *pEngineName;
    uint32_t engineVersion;
    uint32_t apiVersion;
} P86_VkApplicationInfo;

typedef struct {
    uint32_t sType;
    const void *pNext;
    uint32_t flags;
    const P86_VkApplicationInfo *pApplicationInfo;
    uint32_t enabledLayerCount;
    const char *const *ppEnabledLayerNames;
    uint32_t enabledExtensionCount;
    const char *const *ppEnabledExtensionNames;
} P86_VkInstanceCreateInfo;

typedef struct {
    char extensionName[256];
    uint32_t specVersion;
} P86_VkExtensionProperties;

typedef struct {
    uint32_t apiVersion;
    uint32_t driverVersion;
    uint32_t vendorID;
    uint32_t deviceID;
    uint32_t deviceType;
    char deviceName[256];
    uint8_t pipelineCacheUUID[16];
    uint64_t _rest[200]; /* Generous headroom for VkPhysicalDeviceLimits + SparseProperties */
} P86_VkPhysicalDeviceProperties;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkPhysicalDeviceProperties properties;
} P86_VkPhysicalDeviceProperties2;

typedef struct {
    uint32_t sType;
    void *pNext;
    uint32_t driverID;
    char driverName[256];
    char driverInfo[256];
    uint8_t conformanceVersion[4];
} P86_VkPhysicalDeviceDriverProperties;

typedef struct {
    P86_VkBool32 f[55]; /* Index 44 = sparseBinding, 45 = sparseResidencyBuffer, 46 = sparseResidencyImage2D */
} P86_VkPhysicalDeviceFeatures;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkPhysicalDeviceFeatures features;
} P86_VkPhysicalDeviceFeatures2;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkBool32 taskShader;
    P86_VkBool32 meshShader;
    P86_VkBool32 multiviewMeshShader;
    P86_VkBool32 primitiveFragmentShadingRateMeshShader;
    P86_VkBool32 meshShaderQueries;
} P86_VkPhysicalDeviceMeshShaderFeaturesEXT;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkBool32 pipelineFragmentShadingRate;
    P86_VkBool32 primitiveFragmentShadingRate;
    P86_VkBool32 attachmentFragmentShadingRate;
} P86_VkPhysicalDeviceFragmentShadingRateFeaturesKHR;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkBool32 fragmentShaderSampleInterlock;
    P86_VkBool32 fragmentShaderPixelInterlock;
    P86_VkBool32 fragmentShaderShadingRateInterlock;
} P86_VkPhysicalDeviceFragmentShaderInterlockFeaturesEXT;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkBool32 rayQuery;
} P86_VkPhysicalDeviceRayQueryFeaturesKHR;

typedef struct {
    uint32_t sType;
    void *pNext;
    P86_VkBool32 rayTracingPipeline;
    P86_VkBool32 rayTracingPipelineShaderGroupHandleCaptureReplay;
    P86_VkBool32 rayTracingPipelineShaderGroupHandleCaptureReplayMixed;
    P86_VkBool32 rayTracingPipelineTraceRaysIndirect;
    P86_VkBool32 rayTraversalPrimitiveCulling;
} P86_VkPhysicalDeviceRayTracingPipelineFeaturesKHR;

typedef FARPROC (WINAPI *PFN_vkGetInstanceProcAddr)(P86_VkInstance, const char *);
typedef P86_VkResult (WINAPI *PFN_vkCreateInstance)(const P86_VkInstanceCreateInfo *, const void *, P86_VkInstance *);
typedef void (WINAPI *PFN_vkDestroyInstance)(P86_VkInstance, const void *);
typedef P86_VkResult (WINAPI *PFN_vkEnumeratePhysicalDevices)(P86_VkInstance, uint32_t *, P86_VkPhysicalDevice *);
typedef void (WINAPI *PFN_vkGetPhysicalDeviceProperties)(P86_VkPhysicalDevice, P86_VkPhysicalDeviceProperties *);
typedef void (WINAPI *PFN_vkGetPhysicalDeviceProperties2)(P86_VkPhysicalDevice, P86_VkPhysicalDeviceProperties2 *);
typedef void (WINAPI *PFN_vkGetPhysicalDeviceFeatures)(P86_VkPhysicalDevice, P86_VkPhysicalDeviceFeatures *);
typedef void (WINAPI *PFN_vkGetPhysicalDeviceFeatures2)(P86_VkPhysicalDevice, P86_VkPhysicalDeviceFeatures2 *);
typedef P86_VkResult (WINAPI *PFN_vkEnumerateDeviceExtensionProperties)(P86_VkPhysicalDevice, const char *, uint32_t *, P86_VkExtensionProperties *);

static bool has_vk_ext(const P86_VkExtensionProperties *exts, uint32_t count, const char *name) {
    for (uint32_t i = 0; i < count; ++i) {
        if (strcmp(exts[i].extensionName, name) == 0) return true;
    }
    return false;
}

static void probe_vulkan(VulkanProbe *vk, HMODULE *out_vk_mod) {
    memset(vk, 0, sizeof(*vk));
    *out_vk_mod = NULL;

    HMODULE mod = LoadLibraryA("vulkan-1.dll");
    *out_vk_mod = mod;
    if (!mod) {
        snprintf(vk->error, sizeof(vk->error), "LoadLibrary(vulkan-1.dll) failed (err=%lu)",
                 (unsigned long)GetLastError());
        return;
    }

    PFN_vkGetInstanceProcAddr p_gipa = (PFN_vkGetInstanceProcAddr)GetProcAddress(mod, "vkGetInstanceProcAddr");
    PFN_vkCreateInstance p_create = (PFN_vkCreateInstance)(p_gipa ? p_gipa(NULL, "vkCreateInstance") : GetProcAddress(mod, "vkCreateInstance"));
    if (!p_create) {
        snprintf(vk->error, sizeof(vk->error), "vkCreateInstance not found in vulkan-1.dll");
        return;
    }

    P86_VkInstance inst = NULL;
    P86_VkResult res = -1;
    static const uint32_t api_versions[] = {
        P86_VK_MAKE_API_VERSION(0, 1, 3, 0),
        P86_VK_MAKE_API_VERSION(0, 1, 2, 0),
        P86_VK_MAKE_API_VERSION(0, 1, 1, 0),
        P86_VK_MAKE_API_VERSION(0, 1, 0, 0),
    };
    for (size_t i = 0; i < sizeof(api_versions) / sizeof(api_versions[0]); ++i) {
        P86_VkApplicationInfo app;
        memset(&app, 0, sizeof(app));
        app.sType = 0; /* VK_STRUCTURE_TYPE_APPLICATION_INFO */
        app.pApplicationName = "port86-gfx-probe";
        app.applicationVersion = 1;
        app.pEngineName = "Port86";
        app.engineVersion = 1;
        app.apiVersion = api_versions[i];

        P86_VkInstanceCreateInfo ci;
        memset(&ci, 0, sizeof(ci));
        ci.sType = 1; /* VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO */
        ci.pApplicationInfo = &app;

        res = p_create(&ci, NULL, &inst);
        if (res == 0 && inst) break;
    }
    if (res != 0 || !inst) {
        snprintf(vk->error, sizeof(vk->error), "vkCreateInstance failed (VkResult=%d)", (int)res);
        return;
    }

    PFN_vkDestroyInstance p_destroy = (PFN_vkDestroyInstance)(p_gipa ? p_gipa(inst, "vkDestroyInstance") : GetProcAddress(mod, "vkDestroyInstance"));
    PFN_vkEnumeratePhysicalDevices p_enum_pd = (PFN_vkEnumeratePhysicalDevices)(p_gipa ? p_gipa(inst, "vkEnumeratePhysicalDevices") : GetProcAddress(mod, "vkEnumeratePhysicalDevices"));
    PFN_vkGetPhysicalDeviceProperties p_props = (PFN_vkGetPhysicalDeviceProperties)(p_gipa ? p_gipa(inst, "vkGetPhysicalDeviceProperties") : GetProcAddress(mod, "vkGetPhysicalDeviceProperties"));
    PFN_vkGetPhysicalDeviceProperties2 p_props2 = (PFN_vkGetPhysicalDeviceProperties2)(p_gipa ? p_gipa(inst, "vkGetPhysicalDeviceProperties2") : GetProcAddress(mod, "vkGetPhysicalDeviceProperties2"));
    PFN_vkGetPhysicalDeviceFeatures p_feats = (PFN_vkGetPhysicalDeviceFeatures)(p_gipa ? p_gipa(inst, "vkGetPhysicalDeviceFeatures") : GetProcAddress(mod, "vkGetPhysicalDeviceFeatures"));
    PFN_vkGetPhysicalDeviceFeatures2 p_feats2 = (PFN_vkGetPhysicalDeviceFeatures2)(p_gipa ? p_gipa(inst, "vkGetPhysicalDeviceFeatures2") : GetProcAddress(mod, "vkGetPhysicalDeviceFeatures2"));
    PFN_vkEnumerateDeviceExtensionProperties p_enum_ext = (PFN_vkEnumerateDeviceExtensionProperties)(p_gipa ? p_gipa(inst, "vkEnumerateDeviceExtensionProperties") : GetProcAddress(mod, "vkEnumerateDeviceExtensionProperties"));

    if (!p_enum_pd || !p_props || !p_feats) {
        snprintf(vk->error, sizeof(vk->error), "Missing core Vulkan physical device entrypoints");
        if (p_destroy) p_destroy(inst, NULL);
        return;
    }

    uint32_t pd_count = 0;
    res = p_enum_pd(inst, &pd_count, NULL);
    if (res != 0 || pd_count == 0) {
        snprintf(vk->error, sizeof(vk->error), "vkEnumeratePhysicalDevices returned %u devices (VkResult=%d)",
                 pd_count, (int)res);
        if (p_destroy) p_destroy(inst, NULL);
        return;
    }

    P86_VkPhysicalDevice pds[16];
    if (pd_count > 16) pd_count = 16;
    res = p_enum_pd(inst, &pd_count, pds);
    if (res != 0 || pd_count == 0) {
        snprintf(vk->error, sizeof(vk->error), "vkEnumeratePhysicalDevices fetch failed (VkResult=%d)", (int)res);
        if (p_destroy) p_destroy(inst, NULL);
        return;
    }

    /* Prefer discrete GPU (deviceType == 2), else integrated (1), else first */
    P86_VkPhysicalDevice chosen = pds[0];
    P86_VkPhysicalDeviceProperties chosen_props;
    memset(&chosen_props, 0, sizeof(chosen_props));
    p_props(chosen, &chosen_props);
    for (uint32_t i = 0; i < pd_count; ++i) {
        P86_VkPhysicalDeviceProperties tmp;
        memset(&tmp, 0, sizeof(tmp));
        p_props(pds[i], &tmp);
        if (tmp.deviceType == 2) { /* VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU */
            chosen = pds[i];
            chosen_props = tmp;
            break;
        }
    }

    vk->available = true;
    vk->api_version = chosen_props.apiVersion;
    snprintf(vk->api_version_str, sizeof(vk->api_version_str), "%u.%u.%u",
             P86_VK_API_VERSION_MAJOR(vk->api_version),
             P86_VK_API_VERSION_MINOR(vk->api_version),
             P86_VK_API_VERSION_PATCH(vk->api_version));
    vk->driver_version = chosen_props.driverVersion;
    vk->vendor_id = chosen_props.vendorID;
    vk->device_id = chosen_props.deviceID;
    vk->device_type = chosen_props.deviceType;
    snprintf(vk->device_name, sizeof(vk->device_name), "%s", chosen_props.deviceName);

    /* Enumerate device extensions actually visible after winevulkan filtering */
    P86_VkExtensionProperties *exts = NULL;
    uint32_t ext_count = 0;
    if (p_enum_ext && p_enum_ext(chosen, NULL, &ext_count, NULL) == 0 && ext_count > 0) {
        exts = (P86_VkExtensionProperties *)calloc(ext_count, sizeof(P86_VkExtensionProperties));
        if (exts) {
            if (p_enum_ext(chosen, NULL, &ext_count, exts) != 0) {
                ext_count = 0;
            }
        }
    }
    vk->device_extension_count = ext_count;
    vk->ext_mesh_shader = exts && has_vk_ext(exts, ext_count, "VK_EXT_mesh_shader");
    vk->ext_fragment_shading_rate = exts && has_vk_ext(exts, ext_count, "VK_KHR_fragment_shading_rate");
    vk->ext_conservative_rasterization = exts && has_vk_ext(exts, ext_count, "VK_EXT_conservative_rasterization");
    vk->conservative_rasterization = vk->ext_conservative_rasterization;
    vk->ext_fragment_shader_interlock = exts && has_vk_ext(exts, ext_count, "VK_EXT_fragment_shader_interlock");
    vk->ext_ray_query = exts && has_vk_ext(exts, ext_count, "VK_KHR_ray_query");
    vk->ext_ray_tracing_pipeline = exts && has_vk_ext(exts, ext_count, "VK_KHR_ray_tracing_pipeline");
    bool has_driver_props = (P86_VK_API_VERSION_MINOR(vk->api_version) >= 2) ||
                            (exts && has_vk_ext(exts, ext_count, "VK_KHR_driver_properties"));

    /* Driver properties via vkGetPhysicalDeviceProperties2 */
    if (p_props2 && has_driver_props) {
        P86_VkPhysicalDeviceDriverProperties dp;
        memset(&dp, 0, sizeof(dp));
        dp.sType = 1000196000; /* VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES */
        P86_VkPhysicalDeviceProperties2 p2;
        memset(&p2, 0, sizeof(p2));
        p2.sType = 1000059001; /* VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2 */
        p2.pNext = &dp;
        p_props2(chosen, &p2);
        vk->driver_id = dp.driverID;
        snprintf(vk->driver_id_str, sizeof(vk->driver_id_str), "%s", vk_driver_id_name(dp.driverID));
        snprintf(vk->driver_name, sizeof(vk->driver_name), "%s", dp.driverName);
        snprintf(vk->driver_info, sizeof(vk->driver_info), "%s", dp.driverInfo);
    }

    /* Core + extended features via vkGetPhysicalDeviceFeatures2 */
    P86_VkPhysicalDeviceFeatures core_f;
    memset(&core_f, 0, sizeof(core_f));
    p_feats(chosen, &core_f);
    vk->sparse_binding = core_f.f[44] != 0;
    vk->sparse_residency_buffer = core_f.f[45] != 0;
    vk->sparse_residency_image_2d = core_f.f[46] != 0;

    if (p_feats2) {
        P86_VkPhysicalDeviceFeatures2 f2;
        memset(&f2, 0, sizeof(f2));
        f2.sType = 1000059000; /* VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 */
        void **tail = &f2.pNext;

        P86_VkPhysicalDeviceMeshShaderFeaturesEXT f_mesh;
        memset(&f_mesh, 0, sizeof(f_mesh));
        f_mesh.sType = 1000328000;
        if (vk->ext_mesh_shader) {
            *tail = &f_mesh;
            tail = &f_mesh.pNext;
        }

        P86_VkPhysicalDeviceFragmentShadingRateFeaturesKHR f_fsr;
        memset(&f_fsr, 0, sizeof(f_fsr));
        f_fsr.sType = 1000226003;
        if (vk->ext_fragment_shading_rate) {
            *tail = &f_fsr;
            tail = &f_fsr.pNext;
        }

        P86_VkPhysicalDeviceFragmentShaderInterlockFeaturesEXT f_rov;
        memset(&f_rov, 0, sizeof(f_rov));
        f_rov.sType = 1000251000;
        if (vk->ext_fragment_shader_interlock) {
            *tail = &f_rov;
            tail = &f_rov.pNext;
        }

        P86_VkPhysicalDeviceRayQueryFeaturesKHR f_rq;
        memset(&f_rq, 0, sizeof(f_rq));
        f_rq.sType = 1000348013;
        if (vk->ext_ray_query) {
            *tail = &f_rq;
            tail = &f_rq.pNext;
        }

        P86_VkPhysicalDeviceRayTracingPipelineFeaturesKHR f_rt;
        memset(&f_rt, 0, sizeof(f_rt));
        f_rt.sType = 1000347000;
        if (vk->ext_ray_tracing_pipeline) {
            *tail = &f_rt;
            tail = &f_rt.pNext;
        }

        p_feats2(chosen, &f2);
        vk->sparse_binding = f2.features.f[44] != 0;
        vk->sparse_residency_buffer = f2.features.f[45] != 0;
        vk->sparse_residency_image_2d = f2.features.f[46] != 0;
        if (vk->ext_mesh_shader) {
            vk->task_shader = f_mesh.taskShader != 0;
            vk->mesh_shader = f_mesh.meshShader != 0;
        }
        if (vk->ext_fragment_shading_rate) {
            vk->fragment_shading_rate = (f_fsr.pipelineFragmentShadingRate ||
                                         f_fsr.primitiveFragmentShadingRate ||
                                         f_fsr.attachmentFragmentShadingRate);
        }
        if (vk->ext_fragment_shader_interlock) {
            vk->fragment_shader_interlock = (f_rov.fragmentShaderPixelInterlock ||
                                             f_rov.fragmentShaderSampleInterlock ||
                                             f_rov.fragmentShaderShadingRateInterlock);
        }
        if (vk->ext_ray_query) {
            vk->ray_query = f_rq.rayQuery != 0;
        }
        if (vk->ext_ray_tracing_pipeline) {
            vk->ray_tracing_pipeline = f_rt.rayTracingPipeline != 0;
        }
    }

    free(exts);
    if (p_destroy) p_destroy(inst, NULL);
}

/* ---------- D3D11 probe ---------- */

typedef HRESULT (WINAPI *PFN_D3D11CreateDevice)(
    IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT,
    const D3D_FEATURE_LEVEL *, UINT, UINT,
    ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **
);

static void probe_d3d11(D3D11Probe *out, HMODULE *out_d3d11_mod) {
    memset(out, 0, sizeof(*out));
    *out_d3d11_mod = NULL;

    HMODULE mod = LoadLibraryA("d3d11.dll");
    *out_d3d11_mod = mod;
    if (!mod) {
        snprintf(out->error, sizeof(out->error), "LoadLibrary(d3d11.dll) failed (err=%lu)",
                 (unsigned long)GetLastError());
        return;
    }
    PFN_D3D11CreateDevice fn = (PFN_D3D11CreateDevice)GetProcAddress(mod, "D3D11CreateDevice");
    if (!fn) {
        snprintf(out->error, sizeof(out->error), "D3D11CreateDevice not found");
        return;
    }
    static const D3D_FEATURE_LEVEL fls[] = {
        D3D_FEATURE_LEVEL_12_1,
        D3D_FEATURE_LEVEL_12_0,
        D3D_FEATURE_LEVEL_11_1,
        D3D_FEATURE_LEVEL_11_0,
        D3D_FEATURE_LEVEL_10_1,
        D3D_FEATURE_LEVEL_10_0
    };
    ID3D11Device *dev = NULL;
    ID3D11DeviceContext *ctx = NULL;
    D3D_FEATURE_LEVEL got = 0;
    HRESULT hr = fn(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
                    fls, (UINT)(sizeof(fls) / sizeof(fls[0])), D3D11_SDK_VERSION,
                    &dev, &got, &ctx);
    if (FAILED(hr)) {
        /* Retry without 12_x in case runtime rejects 12_x in D3D11CreateDevice */
        hr = fn(NULL, D3D_DRIVER_TYPE_HARDWARE, NULL, 0,
                fls + 2, (UINT)(sizeof(fls) / sizeof(fls[0]) - 2), D3D11_SDK_VERSION,
                &dev, &got, &ctx);
    }
    out->create_hr = (int32_t)hr;
    if (FAILED(hr) || !dev) {
        snprintf(out->error, sizeof(out->error), "D3D11CreateDevice failed (HRESULT=0x%08lx)",
                 (unsigned long)hr);
        return;
    }
    out->available = true;
    out->max_feature_level = (uint32_t)got;
    format_feature_level(out->max_feature_level, out->max_feature_level_str, sizeof(out->max_feature_level_str));
    if (ctx) ID3D11DeviceContext_Release(ctx);
    ID3D11Device_Release(dev);
}

/* ---------- OpenGL probe ---------- */

typedef HGLRC (WINAPI *PFN_wglCreateContext)(HDC);
typedef BOOL (WINAPI *PFN_wglMakeCurrent)(HDC, HGLRC);
typedef BOOL (WINAPI *PFN_wglDeleteContext)(HGLRC);
typedef const GLubyte *(WINAPI *PFN_glGetString)(GLenum);

#ifndef GL_SHADING_LANGUAGE_VERSION
#define GL_SHADING_LANGUAGE_VERSION 0x8B8C
#endif

static void probe_opengl(OpenGLProbe *out) {
    memset(out, 0, sizeof(*out));
    HMODULE gl = LoadLibraryA("opengl32.dll");
    if (!gl) {
        snprintf(out->error, sizeof(out->error), "LoadLibrary(opengl32.dll) failed (err=%lu)",
                 (unsigned long)GetLastError());
        return;
    }
    PFN_wglCreateContext p_create = (PFN_wglCreateContext)GetProcAddress(gl, "wglCreateContext");
    PFN_wglMakeCurrent p_current = (PFN_wglMakeCurrent)GetProcAddress(gl, "wglMakeCurrent");
    PFN_wglDeleteContext p_delete = (PFN_wglDeleteContext)GetProcAddress(gl, "wglDeleteContext");
    PFN_glGetString p_getstr = (PFN_glGetString)GetProcAddress(gl, "glGetString");
    if (!p_create || !p_current || !p_delete || !p_getstr) {
        snprintf(out->error, sizeof(out->error), "Missing WGL/GL entrypoints in opengl32.dll");
        return;
    }

    WNDCLASSA wc;
    memset(&wc, 0, sizeof(wc));
    wc.style = CS_OWNDC;
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(NULL);
    wc.lpszClassName = "Port86GfxProbeGL";
    RegisterClassA(&wc);

    HWND hwnd = CreateWindowExA(0, wc.lpszClassName, "Port86GL", WS_POPUP,
                                0, 0, 32, 32, NULL, NULL, wc.hInstance, NULL);
    if (!hwnd) {
        snprintf(out->error, sizeof(out->error), "CreateWindowExA failed (err=%lu)",
                 (unsigned long)GetLastError());
        return;
    }
    HDC hdc = GetDC(hwnd);
    PIXELFORMATDESCRIPTOR pfd;
    memset(&pfd, 0, sizeof(pfd));
    pfd.nSize = sizeof(pfd);
    pfd.nVersion = 1;
    pfd.dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER;
    pfd.iPixelType = PFD_TYPE_RGBA;
    pfd.cColorBits = 32;
    pfd.cDepthBits = 24;
    int pf = ChoosePixelFormat(hdc, &pfd);
    if (pf == 0 || !SetPixelFormat(hdc, pf, &pfd)) {
        snprintf(out->error, sizeof(out->error), "SetPixelFormat failed (err=%lu)",
                 (unsigned long)GetLastError());
        ReleaseDC(hwnd, hdc);
        DestroyWindow(hwnd);
        return;
    }
    HGLRC rc = p_create(hdc);
    if (!rc || !p_current(hdc, rc)) {
        snprintf(out->error, sizeof(out->error), "wglCreateContext/wglMakeCurrent failed (err=%lu)",
                 (unsigned long)GetLastError());
        if (rc) p_delete(rc);
        ReleaseDC(hwnd, hdc);
        DestroyWindow(hwnd);
        return;
    }

    const char *v = (const char *)p_getstr(GL_VENDOR);
    const char *r = (const char *)p_getstr(GL_RENDERER);
    const char *ver = (const char *)p_getstr(GL_VERSION);
    const char *glsl = (const char *)p_getstr(GL_SHADING_LANGUAGE_VERSION);
    out->available = true;
    if (v) snprintf(out->vendor, sizeof(out->vendor), "%s", v);
    if (r) snprintf(out->renderer, sizeof(out->renderer), "%s", r);
    if (ver) snprintf(out->version, sizeof(out->version), "%s", ver);
    if (glsl) snprintf(out->glsl_version, sizeof(out->glsl_version), "%s", glsl);

    p_current(NULL, NULL);
    p_delete(rc);
    ReleaseDC(hwnd, hdc);
    DestroyWindow(hwnd);
}

/* ---------- Audio endpoint quick probe ---------- */

static const GUID P86_CLSID_XAudio2_7 = {
    0x5a508685, 0xa254, 0x4fba, {0x9b, 0x82, 0x9a, 0x24, 0xb0, 0x03, 0x06, 0xaf}
};
static const GUID P86_IID_IXAudio2_7 = {
    0x8bcf1f58, 0x9fe7, 0x4583, {0x8a, 0xc6, 0xe2, 0xad, 0xc4, 0x65, 0xc8, 0xbb}
};
typedef HRESULT (WINAPI *PFN_XAudio2Create)(void **, UINT32, UINT32);

static void probe_audio(AudioProbe *out) {
    memset(out, 0, sizeof(*out));
    out->wave_out_num_devs = (uint32_t)waveOutGetNumDevs();
    out->xaudio29_hr = (int32_t)E_FAIL;
    out->xaudio27_hr = (int32_t)E_FAIL;

    HRESULT hr_co = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    bool co_inited = SUCCEEDED(hr_co);

    IMMDeviceEnumerator *enumerator = NULL;
    HRESULT hr = CoCreateInstance(
        &P86_CLSID_MMDeviceEnumerator,
        NULL,
        CLSCTX_ALL,
        &P86_IID_IMMDeviceEnumerator,
        (void **)&enumerator
    );
    out->mmdevapi_hr = (int32_t)hr;
    if (FAILED(hr) || !enumerator) {
        snprintf(out->error, sizeof(out->error), "MMDeviceEnumerator CoCreateInstance failed (HRESULT=0x%08lx)",
                 (unsigned long)hr);
    } else {
        out->mmdevapi_ok = true;
        IMMDeviceCollection *coll = NULL;
        if (SUCCEEDED(IMMDeviceEnumerator_EnumAudioEndpoints(enumerator, eRender, DEVICE_STATE_ACTIVE, &coll)) && coll) {
            UINT count = 0;
            if (SUCCEEDED(IMMDeviceCollection_GetCount(coll, &count))) {
                out->active_render_endpoints = (uint32_t)count;
            }
            IMMDeviceCollection_Release(coll);
        }

        IMMDevice *def_dev = NULL;
        if (SUCCEEDED(IMMDeviceEnumerator_GetDefaultAudioEndpoint(enumerator, eRender, eConsole, &def_dev)) && def_dev) {
            IPropertyStore *ps = NULL;
            if (SUCCEEDED(IMMDevice_OpenPropertyStore(def_dev, STGM_READ, &ps)) && ps) {
                PROPVARIANT pv;
                PropVariantInit(&pv);
                if (SUCCEEDED(IPropertyStore_GetValue(ps, &P86_PKEY_Device_FriendlyName, &pv))) {
                    if (pv.vt == VT_LPWSTR && pv.pwszVal) {
                        wide_to_utf8(pv.pwszVal, out->default_render_endpoint, sizeof(out->default_render_endpoint));
                    }
                    PropVariantClear(&pv);
                }
                IPropertyStore_Release(ps);
            }
            IMMDevice_Release(def_dev);
        }

        IMMDeviceEnumerator_Release(enumerator);
    }

    /* Probe XAudio2_9 (detects broken winetricks faudio xaudio2_9.dll missing XAudio2Create) */
    HMODULE mod_xa9 = LoadLibraryA("xaudio2_9.dll");
    if (mod_xa9) {
        out->xaudio29_loaded = true;
        WCHAR wpath[1024];
        DWORD plen = GetModuleFileNameW(mod_xa9, wpath, (DWORD)(sizeof(wpath) / sizeof(wpath[0])));
        if (plen > 0 && plen < sizeof(wpath) / sizeof(wpath[0])) {
            wide_to_utf8(wpath, out->xaudio29_path, sizeof(out->xaudio29_path));
        }
        PFN_XAudio2Create fn_create = (PFN_XAudio2Create)GetProcAddress(mod_xa9, "XAudio2Create");
        if (fn_create) {
            out->xaudio29_has_create_export = true;
            IUnknown *xa9 = NULL;
            HRESULT hr9 = fn_create((void **)&xa9, 0, 0xFFFFFFFF);
            out->xaudio29_hr = (int32_t)hr9;
            if (SUCCEEDED(hr9) && xa9) {
                out->xaudio29_ok = true;
                IUnknown_Release(xa9);
            }
        }
    }

    /* Probe XAudio2_7 via COM */
    IUnknown *xa7 = NULL;
    HRESULT hr7 = CoCreateInstance(&P86_CLSID_XAudio2_7, NULL, CLSCTX_INPROC_SERVER, &P86_IID_IXAudio2_7, (void **)&xa7);
    out->xaudio27_hr = (int32_t)hr7;
    if (SUCCEEDED(hr7) && xa7) {
        out->xaudio27_ok = true;
        IUnknown_Release(xa7);
    }

    if (co_inited) CoUninitialize();
}

/* ---------- JSON Serialization ---------- */

static void write_module_json(StrBuf *sb, const ModuleProbeInfo *m) {
    sb_append(sb, "{");
    sb_append(sb, "\"name\":"); sb_json_str(sb, m->name);
    sb_printf(sb, ",\"loaded\":%s", m->loaded ? "true" : "false");
    sb_append(sb, ",\"path\":"); sb_json_str(sb, m->loaded ? m->path : NULL);
    sb_printf(sb, ",\"fileSize\":%llu", (unsigned long long)m->file_size);
    sb_append(sb, ",\"fileVersion\":"); sb_json_str(sb, m->file_version[0] ? m->file_version : NULL);
    sb_append(sb, ",\"productVersion\":"); sb_json_str(sb, m->product_version[0] ? m->product_version : NULL);
    sb_append(sb, ",\"fileDescription\":"); sb_json_str(sb, m->file_description[0] ? m->file_description : NULL);
    sb_append(sb, ",\"companyName\":"); sb_json_str(sb, m->company_name[0] ? m->company_name : NULL);
    sb_printf(sb, ",\"isVkd3dProton\":%s", m->is_vkd3d_proton ? "true" : "false");
    sb_printf(sb, ",\"hasAllowFlWithoutSparse\":%s", m->has_allow_fl_without_sparse ? "true" : "false");
    sb_printf(sb, ",\"isDxvk\":%s", m->is_dxvk ? "true" : "false");
    sb_printf(sb, ",\"isWineBuiltin\":%s", m->is_wine_builtin ? "true" : "false");
    sb_append(sb, "}");
}

static void build_json_report(
    StrBuf *sb,
    const OsVersionProbe *osv,
    const EnvProbeItem *envs,
    const ModuleProbeInfo *mods,
    size_t mod_count,
    const DxgiAdapterProbe *adapters,
    uint32_t adapter_count,
    const D3D12Probe *d3d12,
    const VulkanProbe *vk,
    const D3D11Probe *d3d11,
    const OpenGLProbe *gl,
    const AudioProbe *audio
) {
    sb_append(sb, "{\n");
    sb_printf(sb, "  \"schemaVersion\": %d,\n", PROBE_SCHEMA_VERSION);

    /* OS / Wine */
    sb_append(sb, "  \"os\": {");
    sb_printf(sb, "\"ok\":%s,\"major\":%lu,\"minor\":%lu,\"build\":%lu,\"platformId\":%lu",
              osv->ok ? "true" : "false",
              (unsigned long)osv->major, (unsigned long)osv->minor,
              (unsigned long)osv->build, (unsigned long)osv->platform_id);
    sb_append(sb, ",\"csdVersion\":"); sb_json_str(sb, osv->csd_version);
    sb_append(sb, ",\"wineVersion\":"); sb_json_str(sb, osv->wine_version[0] ? osv->wine_version : NULL);
    sb_append(sb, ",\"wineBuildId\":"); sb_json_str(sb, osv->wine_build_id[0] ? osv->wine_build_id : NULL);
    sb_append(sb, "},\n");

    /* Environment */
    sb_append(sb, "  \"environment\": {\n");
    for (size_t i = 0; i < NUM_ENV_KEYS; ++i) {
        sb_append(sb, "    ");
        sb_json_str(sb, envs[i].key);
        sb_append(sb, ": ");
        sb_json_str(sb, envs[i].present ? envs[i].value : NULL);
        sb_append(sb, (i + 1 < NUM_ENV_KEYS) ? ",\n" : "\n");
    }
    sb_append(sb, "  },\n");

    /* Modules */
    sb_append(sb, "  \"modules\": [\n");
    for (size_t i = 0; i < mod_count; ++i) {
        sb_append(sb, "    ");
        write_module_json(sb, &mods[i]);
        sb_append(sb, (i + 1 < mod_count) ? ",\n" : "\n");
    }
    sb_append(sb, "  ],\n");

    /* DXGI Adapters */
    sb_append(sb, "  \"dxgiAdapters\": [\n");
    for (uint32_t i = 0; i < adapter_count; ++i) {
        const DxgiAdapterProbe *a = &adapters[i];
        sb_append(sb, "    {");
        sb_printf(sb, "\"index\":%u", a->index);
        sb_append(sb, ",\"description\":"); sb_json_str(sb, a->description);
        sb_printf(sb, ",\"vendorId\":\"0x%04x\",\"deviceId\":\"0x%04x\",\"subSysId\":\"0x%08x\",\"revision\":%u",
                  a->vendor_id, a->device_id, a->subsys_id, a->revision);
        sb_printf(sb, ",\"dedicatedVideoMemory\":%llu,\"dedicatedSystemMemory\":%llu,\"sharedSystemMemory\":%llu,\"flags\":%u",
                  (unsigned long long)a->dedicated_video_memory,
                  (unsigned long long)a->dedicated_system_memory,
                  (unsigned long long)a->shared_system_memory,
                  a->flags);
        sb_append(sb, ",\"driverVersion\":"); sb_json_str(sb, a->driver_version_ok ? a->driver_version : NULL);
        sb_append(sb, (i + 1 < adapter_count) ? "},\n" : "}\n");
    }
    sb_append(sb, "  ],\n");

    /* D3D12 */
    sb_append(sb, "  \"d3d12\": {\n");
    sb_printf(sb, "    \"available\": %s,\n", d3d12->available ? "true" : "false");
    sb_append(sb, "    \"error\": "); sb_json_str(sb, d3d12->error[0] ? d3d12->error : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"createHResult\": \"0x%08lx\",\n", (unsigned long)(uint32_t)d3d12->create_hr);
    sb_printf(sb, "    \"adapterIndex\": %u,\n", d3d12->adapter_index);
    sb_append(sb, "    \"adapterName\": "); sb_json_str(sb, d3d12->adapter_name[0] ? d3d12->adapter_name : NULL); sb_append(sb, ",\n");
    sb_append(sb, "    \"maxSupportedFeatureLevel\": "); sb_json_str(sb, d3d12->max_feature_level_str[0] ? d3d12->max_feature_level_str : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"maxSupportedFeatureLevelRaw\": %u,\n", d3d12->max_feature_level);
    sb_append(sb, "    \"highestShaderModel\": "); sb_json_str(sb, d3d12->highest_shader_model_str[0] ? d3d12->highest_shader_model_str : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"highestShaderModelRaw\": %u,\n", d3d12->highest_shader_model);
    sb_printf(sb, "    \"resourceBindingTier\": %u,\n", d3d12->resource_binding_tier);
    sb_printf(sb, "    \"tiledResourcesTier\": %u,\n", d3d12->tiled_resources_tier);
    sb_printf(sb, "    \"rovsSupported\": %s,\n", d3d12->rovs_supported ? "true" : "false");
    sb_printf(sb, "    \"conservativeRasterizationTier\": %u,\n", d3d12->conservative_rasterization_tier);
    sb_printf(sb, "    \"variableShadingRateTier\": %u,\n", d3d12->variable_shading_rate_tier);
    sb_printf(sb, "    \"shadingRateImageTileSize\": %u,\n", d3d12->shading_rate_image_tile_size);
    sb_printf(sb, "    \"additionalShadingRatesSupported\": %s,\n", d3d12->additional_shading_rates_supported ? "true" : "false");
    sb_printf(sb, "    \"meshShaderTier\": %u,\n", d3d12->mesh_shader_tier);
    sb_printf(sb, "    \"samplerFeedbackTier\": %u,\n", d3d12->sampler_feedback_tier);
    sb_printf(sb, "    \"raytracingTier\": %u,\n", d3d12->raytracing_tier);
    sb_printf(sb, "    \"renderPassesTier\": %u,\n", d3d12->render_passes_tier);
    sb_printf(sb, "    \"shaderCacheFlags\": %u,\n", d3d12->shader_cache_flags);
    sb_append(sb, "    \"shaderCacheFlagsText\": "); sb_json_str(sb, d3d12->shader_cache_flags_str[0] ? d3d12->shader_cache_flags_str : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"typedUAVLoadAdditionalFormats\": %s,\n", d3d12->typed_uav_load_additional_formats ? "true" : "false");
    sb_printf(sb, "    \"doublePrecisionFloatShaderOps\": %s\n", d3d12->double_precision_float_ops ? "true" : "false");
    sb_append(sb, "  },\n");

    /* Vulkan */
    sb_append(sb, "  \"vulkan\": {\n");
    sb_printf(sb, "    \"available\": %s,\n", vk->available ? "true" : "false");
    sb_append(sb, "    \"error\": "); sb_json_str(sb, vk->error[0] ? vk->error : NULL); sb_append(sb, ",\n");
    sb_append(sb, "    \"apiVersion\": "); sb_json_str(sb, vk->api_version_str[0] ? vk->api_version_str : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"apiVersionRaw\": %u,\n", vk->api_version);
    sb_printf(sb, "    \"vendorId\": \"0x%04x\",\n", vk->vendor_id);
    sb_printf(sb, "    \"deviceId\": \"0x%04x\",\n", vk->device_id);
    sb_append(sb, "    \"deviceName\": "); sb_json_str(sb, vk->device_name[0] ? vk->device_name : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"driverId\": %u,\n", vk->driver_id);
    sb_append(sb, "    \"driverIdName\": "); sb_json_str(sb, vk->driver_id_str[0] ? vk->driver_id_str : NULL); sb_append(sb, ",\n");
    sb_append(sb, "    \"driverName\": "); sb_json_str(sb, vk->driver_name[0] ? vk->driver_name : NULL); sb_append(sb, ",\n");
    sb_append(sb, "    \"driverInfo\": "); sb_json_str(sb, vk->driver_info[0] ? vk->driver_info : NULL); sb_append(sb, ",\n");
    sb_printf(sb, "    \"deviceExtensionCount\": %u,\n", vk->device_extension_count);
    sb_printf(sb, "    \"sparseBinding\": %s,\n", vk->sparse_binding ? "true" : "false");
    sb_printf(sb, "    \"sparseResidencyBuffer\": %s,\n", vk->sparse_residency_buffer ? "true" : "false");
    sb_printf(sb, "    \"sparseResidencyImage2D\": %s,\n", vk->sparse_residency_image_2d ? "true" : "false");
    sb_printf(sb, "    \"meshShader\": %s,\n", vk->mesh_shader ? "true" : "false");
    sb_printf(sb, "    \"taskShader\": %s,\n", vk->task_shader ? "true" : "false");
    sb_printf(sb, "    \"fragmentShadingRate\": %s,\n", vk->fragment_shading_rate ? "true" : "false");
    sb_printf(sb, "    \"conservativeRasterization\": %s,\n", vk->conservative_rasterization ? "true" : "false");
    sb_printf(sb, "    \"fragmentShaderInterlock\": %s,\n", vk->fragment_shader_interlock ? "true" : "false");
    sb_printf(sb, "    \"rayQuery\": %s,\n", vk->ray_query ? "true" : "false");
    sb_printf(sb, "    \"rayTracingPipeline\": %s,\n", vk->ray_tracing_pipeline ? "true" : "false");
    sb_printf(sb, "    \"extMeshShader\": %s,\n", vk->ext_mesh_shader ? "true" : "false");
    sb_printf(sb, "    \"extFragmentShadingRate\": %s,\n", vk->ext_fragment_shading_rate ? "true" : "false");
    sb_printf(sb, "    \"extConservativeRasterization\": %s,\n", vk->ext_conservative_rasterization ? "true" : "false");
    sb_printf(sb, "    \"extFragmentShaderInterlock\": %s,\n", vk->ext_fragment_shader_interlock ? "true" : "false");
    sb_printf(sb, "    \"extRayQuery\": %s,\n", vk->ext_ray_query ? "true" : "false");
    sb_printf(sb, "    \"extRayTracingPipeline\": %s\n", vk->ext_ray_tracing_pipeline ? "true" : "false");
    sb_append(sb, "  },\n");

    /* D3D11 */
    sb_append(sb, "  \"d3d11\": {");
    sb_printf(sb, "\"available\":%s,\"createHResult\":\"0x%08lx\"",
              d3d11->available ? "true" : "false", (unsigned long)(uint32_t)d3d11->create_hr);
    sb_append(sb, ",\"maxFeatureLevel\":"); sb_json_str(sb, d3d11->max_feature_level_str[0] ? d3d11->max_feature_level_str : NULL);
    sb_append(sb, ",\"error\":"); sb_json_str(sb, d3d11->error[0] ? d3d11->error : NULL);
    sb_append(sb, "},\n");

    /* OpenGL */
    sb_append(sb, "  \"opengl\": {");
    sb_printf(sb, "\"available\":%s", gl->available ? "true" : "false");
    sb_append(sb, ",\"vendor\":"); sb_json_str(sb, gl->vendor[0] ? gl->vendor : NULL);
    sb_append(sb, ",\"renderer\":"); sb_json_str(sb, gl->renderer[0] ? gl->renderer : NULL);
    sb_append(sb, ",\"version\":"); sb_json_str(sb, gl->version[0] ? gl->version : NULL);
    sb_append(sb, ",\"glslVersion\":"); sb_json_str(sb, gl->glsl_version[0] ? gl->glsl_version : NULL);
    sb_append(sb, ",\"error\":"); sb_json_str(sb, gl->error[0] ? gl->error : NULL);
    sb_append(sb, "},\n");

    /* Audio */
    sb_append(sb, "  \"audio\": {");
    sb_printf(sb, "\"waveOutNumDevs\":%u,\"mmdevapiOk\":%s,\"mmdevapiHResult\":\"0x%08lx\",\"activeRenderEndpoints\":%u",
              audio->wave_out_num_devs,
              audio->mmdevapi_ok ? "true" : "false",
              (unsigned long)(uint32_t)audio->mmdevapi_hr,
              audio->active_render_endpoints);
    sb_append(sb, ",\"defaultRenderEndpoint\":"); sb_json_str(sb, audio->default_render_endpoint[0] ? audio->default_render_endpoint : NULL);
    sb_printf(sb, ",\"xaudio29Loaded\":%s,\"xaudio29HasCreateExport\":%s,\"xaudio29Ok\":%s,\"xaudio29HResult\":\"0x%08lx\"",
              audio->xaudio29_loaded ? "true" : "false",
              audio->xaudio29_has_create_export ? "true" : "false",
              audio->xaudio29_ok ? "true" : "false",
              (unsigned long)(uint32_t)audio->xaudio29_hr);
    sb_append(sb, ",\"xaudio29Path\":"); sb_json_str(sb, audio->xaudio29_path[0] ? audio->xaudio29_path : NULL);
    sb_printf(sb, ",\"xaudio27Ok\":%s,\"xaudio27HResult\":\"0x%08lx\"",
              audio->xaudio27_ok ? "true" : "false",
              (unsigned long)(uint32_t)audio->xaudio27_hr);
    sb_append(sb, ",\"error\":"); sb_json_str(sb, audio->error[0] ? audio->error : NULL);
    sb_append(sb, "}\n");

    sb_append(sb, "}\n");
}

static void build_human_summary(
    StrBuf *sb,
    const OsVersionProbe *osv,
    const EnvProbeItem *envs,
    const ModuleProbeInfo *mods,
    size_t mod_count,
    const DxgiAdapterProbe *adapters,
    uint32_t adapter_count,
    const D3D12Probe *d3d12,
    const VulkanProbe *vk,
    const D3D11Probe *d3d11,
    const OpenGLProbe *gl,
    const AudioProbe *audio
) {
    sb_append(sb, "=== Port86 Win64 Graphics & Runtime Capability Probe ===\n");
    sb_printf(sb, "Windows (RtlGetVersion): %lu.%lu.%lu (%s)\n",
              (unsigned long)osv->major, (unsigned long)osv->minor,
              (unsigned long)osv->build, osv->csd_version[0] ? osv->csd_version : "no CSD");
    if (osv->wine_version[0] || osv->wine_build_id[0]) {
        sb_printf(sb, "Wine: %s (%s)\n",
                  osv->wine_version[0] ? osv->wine_version : "?",
                  osv->wine_build_id[0] ? osv->wine_build_id : "?");
    }

    sb_append(sb, "\n[Environment]\n");
    for (size_t i = 0; i < NUM_ENV_KEYS; ++i) {
        sb_printf(sb, "  %-28s = %s\n", envs[i].key, envs[i].present ? envs[i].value : "<unset>");
    }

    sb_append(sb, "\n[Loaded Graphics Modules]\n");
    for (size_t i = 0; i < mod_count; ++i) {
        const ModuleProbeInfo *m = &mods[i];
        if (!m->loaded) {
            sb_printf(sb, "  %-14s : NOT LOADED\n", m->name);
            continue;
        }
        sb_printf(sb, "  %-14s : %s (size=%llu, fileVer=%s",
                  m->name, m->path, (unsigned long long)m->file_size,
                  m->file_version[0] ? m->file_version : "-");
        if (m->is_vkd3d_proton) sb_append(sb, ", vkd3d-proton");
        if (m->has_allow_fl_without_sparse) sb_append(sb, ", port86:allow_fl_without_sparse");
        if (m->is_dxvk) sb_append(sb, ", DXVK");
        if (m->is_wine_builtin) sb_append(sb, ", Wine-builtin");
        sb_append(sb, ")\n");
    }

    sb_append(sb, "\n[DXGI Adapters]\n");
    if (adapter_count == 0) {
        sb_append(sb, "  (none)\n");
    }
    for (uint32_t i = 0; i < adapter_count; ++i) {
        const DxgiAdapterProbe *a = &adapters[i];
        sb_printf(sb, "  [%u] %s (VEN=0x%04x DEV=0x%04x, VRAM=%llu MiB, Shared=%llu MiB, Driver=%s, Flags=0x%x)\n",
                  a->index, a->description, a->vendor_id, a->device_id,
                  (unsigned long long)(a->dedicated_video_memory / (1024ULL * 1024ULL)),
                  (unsigned long long)(a->shared_system_memory / (1024ULL * 1024ULL)),
                  a->driver_version_ok ? a->driver_version : "n/a",
                  a->flags);
    }

    sb_append(sb, "\n[Direct3D 12]\n");
    if (!d3d12->available) {
        sb_printf(sb, "  UNAVAILABLE: %s\n", d3d12->error);
    } else {
        sb_printf(sb, "  Adapter                 : [%u] %s\n", d3d12->adapter_index, d3d12->adapter_name);
        sb_printf(sb, "  MaxSupportedFeatureLevel: %s (0x%x)\n", d3d12->max_feature_level_str, d3d12->max_feature_level);
        sb_printf(sb, "  HighestShaderModel      : SM %s (0x%x)\n", d3d12->highest_shader_model_str, d3d12->highest_shader_model);
        sb_printf(sb, "  ResourceBindingTier     : %u\n", d3d12->resource_binding_tier);
        sb_printf(sb, "  TiledResourcesTier      : %u\n", d3d12->tiled_resources_tier);
        sb_printf(sb, "  ROVsSupported           : %s\n", d3d12->rovs_supported ? "YES" : "NO");
        sb_printf(sb, "  ConservativeRasterTier  : %u\n", d3d12->conservative_rasterization_tier);
        sb_printf(sb, "  VariableShadingRateTier : %u (tile=%u, additional=%s)\n",
                  d3d12->variable_shading_rate_tier, d3d12->shading_rate_image_tile_size,
                  d3d12->additional_shading_rates_supported ? "YES" : "NO");
        sb_printf(sb, "  MeshShaderTier          : %u\n", d3d12->mesh_shader_tier);
        sb_printf(sb, "  RaytracingTier          : %u\n", d3d12->raytracing_tier);
        sb_printf(sb, "  ShaderCacheSupport      : 0x%x (%s)\n", d3d12->shader_cache_flags, d3d12->shader_cache_flags_str);
    }

    sb_append(sb, "\n[Vulkan (Wine-side via vulkan-1.dll / winevulkan)]\n");
    if (!vk->available) {
        sb_printf(sb, "  UNAVAILABLE: %s\n", vk->error);
    } else {
        sb_printf(sb, "  Device                  : %s (VEN=0x%04x DEV=0x%04x, API=%s)\n",
                  vk->device_name, vk->vendor_id, vk->device_id, vk->api_version_str);
        sb_printf(sb, "  Driver                  : %s [%s / id=%u] %s\n",
                  vk->driver_name[0] ? vk->driver_name : "?",
                  vk->driver_id_str[0] ? vk->driver_id_str : "?",
                  vk->driver_id,
                  vk->driver_info);
        sb_printf(sb, "  Device Extensions       : %u visible to Win64\n", vk->device_extension_count);
        sb_printf(sb, "  sparseBinding           : %s (buf=%s img2D=%s)\n",
                  vk->sparse_binding ? "YES" : "NO",
                  vk->sparse_residency_buffer ? "YES" : "NO",
                  vk->sparse_residency_image_2d ? "YES" : "NO");
        sb_printf(sb, "  meshShader / taskShader : %s / %s (ext=%s)\n",
                  vk->mesh_shader ? "YES" : "NO", vk->task_shader ? "YES" : "NO",
                  vk->ext_mesh_shader ? "YES" : "NO");
        sb_printf(sb, "  fragmentShadingRate     : %s (ext=%s)\n",
                  vk->fragment_shading_rate ? "YES" : "NO", vk->ext_fragment_shading_rate ? "YES" : "NO");
        sb_printf(sb, "  conservativeRaster      : %s (ext=%s)\n",
                  vk->conservative_rasterization ? "YES" : "NO", vk->ext_conservative_rasterization ? "YES" : "NO");
        sb_printf(sb, "  fragmentShaderInterlock : %s (ext=%s)\n",
                  vk->fragment_shader_interlock ? "YES" : "NO", vk->ext_fragment_shader_interlock ? "YES" : "NO");
        sb_printf(sb, "  rayQuery / rayTracing   : %s / %s (ext=%s/%s)\n",
                  vk->ray_query ? "YES" : "NO", vk->ray_tracing_pipeline ? "YES" : "NO",
                  vk->ext_ray_query ? "YES" : "NO", vk->ext_ray_tracing_pipeline ? "YES" : "NO");
    }

    sb_append(sb, "\n[Direct3D 11 & OpenGL]\n");
    if (d3d11->available) {
        sb_printf(sb, "  D3D11 MaxFeatureLevel   : %s\n", d3d11->max_feature_level_str);
    } else {
        sb_printf(sb, "  D3D11                   : UNAVAILABLE (%s)\n", d3d11->error);
    }
    if (gl->available) {
        sb_printf(sb, "  OpenGL                  : %s | %s | %s (GLSL %s)\n",
                  gl->version, gl->renderer, gl->vendor, gl->glsl_version);
    } else {
        sb_printf(sb, "  OpenGL                  : UNAVAILABLE (%s)\n", gl->error);
    }

    sb_append(sb, "\n[Audio (WinMM / MMDevAPI / XAudio2)]\n");
    sb_printf(sb, "  waveOutGetNumDevs       : %u\n", audio->wave_out_num_devs);
    sb_printf(sb, "  MMDevAPI Active Render  : %u (ok=%s, default=%s%s%s)\n",
              audio->active_render_endpoints,
              audio->mmdevapi_ok ? "YES" : "NO",
              audio->default_render_endpoint[0] ? audio->default_render_endpoint : "<none>",
              audio->error[0] ? ", err=" : "",
              audio->error);
    sb_printf(sb, "  XAudio2_9 (XAudio2Create): %s (loaded=%s, export=%s, hr=0x%08lx%s%s)\n",
              audio->xaudio29_ok ? "OK" : "BROKEN",
              audio->xaudio29_loaded ? "YES" : "NO",
              audio->xaudio29_has_create_export ? "YES" : "NO",
              (unsigned long)(uint32_t)audio->xaudio29_hr,
              audio->xaudio29_path[0] ? ", path=" : "",
              audio->xaudio29_path);
    sb_printf(sb, "  XAudio2_7 (COM)         : %s (hr=0x%08lx)\n",
              audio->xaudio27_ok ? "OK" : "FAILED",
              (unsigned long)(uint32_t)audio->xaudio27_hr);
}

int main(int argc, char **argv) {
    bool json_only = false;
    bool summary_only = false;
    const char *json_out_path = NULL;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--json") == 0) {
            json_only = true;
        } else if (strcmp(argv[i], "--summary") == 0) {
            summary_only = true;
        } else if (strcmp(argv[i], "--output") == 0 && i + 1 < argc) {
            json_out_path = argv[++i];
        }
    }

    OsVersionProbe osv;
    probe_os_version(&osv);

    EnvProbeItem envs[NUM_ENV_KEYS];
    probe_env_vars(envs);

    DxgiAdapterProbe adapters[MAX_DXGI_ADAPTERS];
    uint32_t adapter_count = 0;
    D3D12Probe d3d12;
    HMODULE mod_dxgi = NULL, mod_d3d12 = NULL, mod_d3d12core = NULL;
    probe_dxgi_and_d3d12(adapters, &adapter_count, &d3d12, &mod_dxgi, &mod_d3d12, &mod_d3d12core);

    VulkanProbe vk;
    HMODULE mod_vk = NULL;
    probe_vulkan(&vk, &mod_vk);

    D3D11Probe d3d11;
    HMODULE mod_d3d11 = NULL;
    probe_d3d11(&d3d11, &mod_d3d11);

    OpenGLProbe gl;
    probe_opengl(&gl);

    AudioProbe audio;
    probe_audio(&audio);

    /* Re-check loaded modules after all APIs initialized */
    if (!mod_d3d12core) mod_d3d12core = GetModuleHandleA("d3d12core.dll");
    ModuleProbeInfo mods[5];
    inspect_module_handle("d3d12.dll", mod_d3d12, &mods[0]);
    inspect_module_handle("d3d12core.dll", mod_d3d12core, &mods[1]);
    inspect_module_handle("dxgi.dll", mod_dxgi, &mods[2]);
    inspect_module_handle("d3d11.dll", mod_d3d11, &mods[3]);
    inspect_module_handle("vulkan-1.dll", mod_vk, &mods[4]);

    StrBuf json_sb, sum_sb;
    sb_init(&json_sb);
    sb_init(&sum_sb);

    build_json_report(&json_sb, &osv, envs, mods, 5, adapters, adapter_count, &d3d12, &vk, &d3d11, &gl, &audio);
    build_human_summary(&sum_sb, &osv, envs, mods, 5, adapters, adapter_count, &d3d12, &vk, &d3d11, &gl, &audio);

    if (json_out_path && json_out_path[0]) {
        FILE *fp = fopen(json_out_path, "wb");
        if (fp) {
            fwrite(json_sb.data, 1, json_sb.len, fp);
            fclose(fp);
        }
    }

    if (json_only) {
        fwrite(json_sb.data, 1, json_sb.len, stdout);
    } else if (summary_only) {
        fwrite(sum_sb.data, 1, sum_sb.len, stdout);
    } else {
        fwrite(sum_sb.data, 1, sum_sb.len, stdout);
        fputs("\n---PORT86-GFX-PROBE-JSON-BEGIN---\n", stdout);
        fwrite(json_sb.data, 1, json_sb.len, stdout);
        fputs("---PORT86-GFX-PROBE-JSON-END---\n", stdout);
    }
    fflush(stdout);

    sb_free(&json_sb);
    sb_free(&sum_sb);
    return 0;
}
