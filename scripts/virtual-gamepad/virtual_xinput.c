/*
 * Vulmet Virtual XInput Gamepad DLL (Clean-Room Automation Tool)
 * Copyright (C) 2026 Tesget512 / Vulmet Contributors
 * SPDX-License-Identifier: GPL-3.0-only
 *
 * Pure KERNEL32-only implementation (zero UCRT/MSVCRT/USER32 imports).
 * Reads a 24-byte VGP1 binary state file (with legacy 8-byte {seq, buttons} fallback)
 * controlled by `vulmet-cli gamepad ...`.
 */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>

#define VGP_MAGIC 0x56475031u /* 'VGP1' little-endian */

#ifndef ERROR_EMPTY
#define ERROR_EMPTY 4306L
#endif

#ifndef ERROR_DEVICE_NOT_CONNECTED
#define ERROR_DEVICE_NOT_CONNECTED 1167L
#endif

#ifndef ERROR_BAD_ARGUMENTS
#define ERROR_BAD_ARGUMENTS 160L
#endif

typedef struct {
    WORD wButtons;
    BYTE bLeftTrigger;
    BYTE bRightTrigger;
    SHORT sThumbLX;
    SHORT sThumbLY;
    SHORT sThumbRX;
    SHORT sThumbRY;
} XINPUT_GAMEPAD_S;

typedef struct {
    DWORD dwPacketNumber;
    XINPUT_GAMEPAD_S Gamepad;
} XINPUT_STATE_S;

typedef struct {
    WORD wLeftMotorSpeed;
    WORD wRightMotorSpeed;
} XINPUT_VIBRATION_S;

typedef struct {
    BYTE Type;
    BYTE SubType;
    WORD Flags;
    XINPUT_GAMEPAD_S Gamepad;
    XINPUT_VIBRATION_S Vibration;
} XINPUT_CAPABILITIES_S;

typedef struct {
    XINPUT_CAPABILITIES_S Capabilities;
    WORD VendorId;
    WORD ProductId;
    WORD ProductVersion;
    WORD unk1;
    DWORD unk2;
} XINPUT_CAPABILITIES_EX_S;

typedef struct __attribute__((packed)) {
    uint32_t magic;
    uint32_t seq;
    uint16_t buttons;
    uint8_t left_trigger;
    uint8_t right_trigger;
    int16_t thumb_lx;
    int16_t thumb_ly;
    int16_t thumb_rx;
    int16_t thumb_ry;
    uint32_t connected;
} VGP_STATE_V1;

static SRWLOCK g_lock = SRWLOCK_INIT;
static int g_initialized = 0;
static char g_state_path[512] = "Z:\\tmp\\vulmet_gamepad_state.bin";
static char g_trace_path[512] = "";
static int g_trace_enabled = 0;
static ULONGLONG g_poll_ms = 15;
static ULONGLONG g_last_poll = 0;

static DWORD g_pkt = 1;
static WORD g_buttons = 0;
static BYTE g_lt = 0;
static BYTE g_rt = 0;
static SHORT g_lx = 0;
static SHORT g_ly = 0;
static SHORT g_rx = 0;
static SHORT g_ry = 0;
static DWORD g_connected = 1;
static LONG g_calls = 0;
static void *g_seen_ra[16];
static LONG g_seen_cnt = 0;

static void zero_mem(void *ptr, SIZE_T len) {
    volatile uint8_t *p = (volatile uint8_t *)ptr;
    for (SIZE_T i = 0; i < len; ++i) {
        p[i] = 0;
    }
}

static SIZE_T cstr_len(const char *s) {
    SIZE_T n = 0;
    if (!s) return 0;
    while (s[n] != '\0') {
        ++n;
    }
    return n;
}

static char *append_str(char *dst, char *end, const char *src) {
    if (!src) return dst;
    while (*src && dst + 1 < end) {
        *dst++ = *src++;
    }
    *dst = '\0';
    return dst;
}

static char *append_uint(char *dst, char *end, uint64_t val) {
    char rev[24];
    int n = 0;
    if (val == 0) {
        rev[n++] = '0';
    } else {
        while (val > 0 && n < (int)sizeof(rev)) {
            rev[n++] = (char)('0' + (val % 10));
            val /= 10;
        }
    }
    while (n > 0 && dst + 1 < end) {
        *dst++ = rev[--n];
    }
    *dst = '\0';
    return dst;
}

static char *append_int(char *dst, char *end, int64_t val) {
    if (val < 0) {
        if (dst + 1 < end) {
            *dst++ = '-';
            *dst = '\0';
        }
        return append_uint(dst, end, (uint64_t)(-(val + 1)) + 1ULL);
    }
    return append_uint(dst, end, (uint64_t)val);
}

static char *append_hex(char *dst, char *end, uint64_t val, int width) {
    static const char hex[] = "0123456789abcdef";
    char rev[16];
    int n = 0;
    while (n < width || val > 0) {
        if (n >= (int)sizeof(rev)) break;
        rev[n++] = hex[val & 0xFULL];
        val >>= 4;
    }
    while (n > 0 && dst + 1 < end) {
        *dst++ = rev[--n];
    }
    *dst = '\0';
    return dst;
}

static void convert_posix_to_wine_path(const char *src, char *dst, SIZE_T dst_cap) {
    if (!src || !src[0] || dst_cap < 4) return;
    SIZE_T out = 0;
    if (src[0] == '/') {
        dst[out++] = 'Z';
        dst[out++] = ':';
        for (SIZE_T i = 0; src[i] != '\0' && out + 1 < dst_cap; ++i) {
            dst[out++] = (src[i] == '/') ? '\\' : src[i];
        }
    } else {
        for (SIZE_T i = 0; src[i] != '\0' && out + 1 < dst_cap; ++i) {
            dst[out++] = (src[i] == '/') ? '\\' : src[i];
        }
    }
    dst[out] = '\0';
}

static uint64_t parse_u64(const char *s, int *ok) {
    uint64_t v = 0;
    int any = 0;
    if (s) {
        while (*s == ' ' || *s == '\t') ++s;
        while (*s >= '0' && *s <= '9') {
            v = v * 10 + (uint64_t)(*s - '0');
            any = 1;
            ++s;
        }
    }
    if (ok) *ok = any;
    return v;
}

static void init_config_locked(void) {
    if (g_initialized) return;
    g_initialized = 1;

    char env_buf[512];
    DWORD len = GetEnvironmentVariableA("VULMET_GAMEPAD_STATE_FILE", env_buf, (DWORD)sizeof(env_buf));
    if (len > 0 && len < sizeof(env_buf)) {
        convert_posix_to_wine_path(env_buf, g_state_path, sizeof(g_state_path));
    }

    len = GetEnvironmentVariableA("VULMET_GAMEPAD_TRACE_FILE", env_buf, (DWORD)sizeof(env_buf));
    if (len > 0 && len < sizeof(env_buf)) {
        convert_posix_to_wine_path(env_buf, g_trace_path, sizeof(g_trace_path));
        g_trace_enabled = (g_trace_path[0] != '\0');
    }

    len = GetEnvironmentVariableA("VULMET_GAMEPAD_POLL_MS", env_buf, (DWORD)sizeof(env_buf));
    if (len > 0 && len < sizeof(env_buf)) {
        int ok = 0;
        uint64_t ms = parse_u64(env_buf, &ok);
        if (ok) {
            if (ms < 1) ms = 1;
            if (ms > 500) ms = 500;
            g_poll_ms = (ULONGLONG)ms;
        }
    }
}

static void write_trace_line(const char *msg) {
    if (!g_trace_enabled || !msg) return;
    HANDLE h = CreateFileA(
        g_trace_path,
        FILE_APPEND_DATA,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        NULL
    );
    if (h != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        WriteFile(h, msg, (DWORD)cstr_len(msg), &written, NULL);
        CloseHandle(h);
    }
}

static void log_caller_locked(const char *fn, void *ra) {
    if (!g_trace_enabled) return;
    for (LONG i = 0; i < g_seen_cnt && i < 16; ++i) {
        if (g_seen_ra[i] == ra) return;
    }
    if (g_seen_cnt < 16) {
        g_seen_ra[g_seen_cnt++] = ra;
    }

    HMODULE mod = NULL;
    char modpath[512];
    zero_mem(modpath, sizeof(modpath));
    if (GetModuleHandleExA(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            (LPCSTR)ra,
            &mod) && mod) {
        DWORD n = GetModuleFileNameA(mod, modpath, (DWORD)sizeof(modpath) - 1);
        if (n == 0) {
            append_str(modpath, modpath + sizeof(modpath), "<unknown>");
        }
    } else {
        append_str(modpath, modpath + sizeof(modpath), "<unknown>");
    }

    char line[768];
    char *p = line;
    char *end = line + sizeof(line);
    p = append_str(p, end, "CALLER fn=");
    p = append_str(p, end, fn);
    p = append_str(p, end, " ra=0x");
    p = append_hex(p, end, (uint64_t)(uintptr_t)ra, 16);
    p = append_str(p, end, " mod=");
    p = append_str(p, end, modpath);
    p = append_str(p, end, " calls=");
    p = append_int(p, end, (int64_t)g_calls);
    p = append_str(p, end, "\n");
    write_trace_line(line);
}

static void poll_state_locked(void) {
    init_config_locked();

    ULONGLONG now = GetTickCount64();
    if (g_last_poll != 0 && (now - g_last_poll) < g_poll_ms) {
        return;
    }
    g_last_poll = now;

    HANDLE h = CreateFileA(
        g_state_path,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL
    );
    if (h == INVALID_HANDLE_VALUE) {
        return;
    }

    uint8_t raw[32];
    zero_mem(raw, sizeof(raw));
    DWORD rd = 0;
    BOOL ok = ReadFile(h, raw, (DWORD)sizeof(VGP_STATE_V1), &rd, NULL);
    CloseHandle(h);
    if (!ok) {
        return;
    }

    DWORD np = g_pkt;
    WORD nb = g_buttons;
    BYTE nlt = g_lt;
    BYTE nrt = g_rt;
    SHORT nlx = g_lx;
    SHORT nly = g_ly;
    SHORT nrx = g_rx;
    SHORT nry = g_ry;
    DWORD nconn = g_connected;

    if (rd >= sizeof(VGP_STATE_V1)) {
        const VGP_STATE_V1 *v1 = (const VGP_STATE_V1 *)raw;
        if (v1->magic == VGP_MAGIC) {
            np = v1->seq ? v1->seq : 1;
            nb = (WORD)v1->buttons;
            nlt = (BYTE)v1->left_trigger;
            nrt = (BYTE)v1->right_trigger;
            nlx = (SHORT)v1->thumb_lx;
            nly = (SHORT)v1->thumb_ly;
            nrx = (SHORT)v1->thumb_rx;
            nry = (SHORT)v1->thumb_ry;
            nconn = v1->connected ? 1u : 0u;
        } else {
            const uint32_t *legacy = (const uint32_t *)raw;
            np = legacy[0] ? legacy[0] : 1;
            nb = (WORD)(legacy[1] & 0xFFFFu);
            nlt = 0;
            nrt = 0;
            nlx = 0;
            nly = 0;
            nrx = 0;
            nry = 0;
            nconn = 1;
        }
    } else if (rd >= 8) {
        const uint32_t *legacy = (const uint32_t *)raw;
        np = legacy[0] ? legacy[0] : 1;
        nb = (WORD)(legacy[1] & 0xFFFFu);
        nlt = 0;
        nrt = 0;
        nlx = 0;
        nly = 0;
        nrx = 0;
        nry = 0;
        nconn = 1;
    } else {
        return;
    }

    if (g_trace_enabled &&
        (np != g_pkt || nb != g_buttons || nlt != g_lt || nrt != g_rt ||
         nlx != g_lx || nly != g_ly || nrx != g_rx || nry != g_ry || nconn != g_connected)) {
        char line[256];
        char *p = line;
        char *end = line + sizeof(line);
        p = append_str(p, end, "POLL seq=");
        p = append_uint(p, end, np);
        p = append_str(p, end, " conn=");
        p = append_uint(p, end, nconn);
        p = append_str(p, end, " btn=0x");
        p = append_hex(p, end, nb, 4);
        p = append_str(p, end, " lt=");
        p = append_uint(p, end, nlt);
        p = append_str(p, end, " rt=");
        p = append_uint(p, end, nrt);
        p = append_str(p, end, " lx=");
        p = append_int(p, end, nlx);
        p = append_str(p, end, " ly=");
        p = append_int(p, end, nly);
        p = append_str(p, end, " rx=");
        p = append_int(p, end, nrx);
        p = append_str(p, end, " ry=");
        p = append_int(p, end, nry);
        p = append_str(p, end, " calls=");
        p = append_int(p, end, (int64_t)g_calls);
        p = append_str(p, end, "\n");
        write_trace_line(line);
    }

    g_pkt = np;
    g_buttons = nb;
    g_lt = nlt;
    g_rt = nrt;
    g_lx = nlx;
    g_ly = nly;
    g_rx = nrx;
    g_ry = nry;
    g_connected = nconn;
}

BOOL WINAPI DllMain(HINSTANCE hinst, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hinst);
        AcquireSRWLockExclusive(&g_lock);
        init_config_locked();
        ReleaseSRWLockExclusive(&g_lock);
    }
    return TRUE;
}

__declspec(dllexport) DWORD WINAPI XInputGetState(DWORD idx, XINPUT_STATE_S *state) {
    void *ra = __builtin_return_address(0);
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    if (!state) return ERROR_BAD_ARGUMENTS;

    AcquireSRWLockExclusive(&g_lock);
    ++g_calls;
    poll_state_locked();
    log_caller_locked("XInputGetState", ra);
    DWORD connected = g_connected;
    DWORD pkt = g_pkt;
    WORD buttons = g_buttons;
    BYTE lt = g_lt;
    BYTE rt = g_rt;
    SHORT lx = g_lx;
    SHORT ly = g_ly;
    SHORT rx = g_rx;
    SHORT ry = g_ry;
    ReleaseSRWLockExclusive(&g_lock);

    if (!connected) {
        return ERROR_DEVICE_NOT_CONNECTED;
    }

    zero_mem(state, sizeof(*state));
    state->dwPacketNumber = pkt;
    state->Gamepad.wButtons = buttons;
    state->Gamepad.bLeftTrigger = lt;
    state->Gamepad.bRightTrigger = rt;
    state->Gamepad.sThumbLX = lx;
    state->Gamepad.sThumbLY = ly;
    state->Gamepad.sThumbRX = rx;
    state->Gamepad.sThumbRY = ry;
    return ERROR_SUCCESS;
}

__declspec(dllexport) DWORD WINAPI XInputGetStateEx(DWORD idx, XINPUT_STATE_S *state) {
    void *ra = __builtin_return_address(0);
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    if (!state) return ERROR_BAD_ARGUMENTS;

    AcquireSRWLockExclusive(&g_lock);
    ++g_calls;
    poll_state_locked();
    log_caller_locked("XInputGetStateEx", ra);
    DWORD connected = g_connected;
    DWORD pkt = g_pkt;
    WORD buttons = g_buttons;
    BYTE lt = g_lt;
    BYTE rt = g_rt;
    SHORT lx = g_lx;
    SHORT ly = g_ly;
    SHORT rx = g_rx;
    SHORT ry = g_ry;
    ReleaseSRWLockExclusive(&g_lock);

    if (!connected) {
        return ERROR_DEVICE_NOT_CONNECTED;
    }

    zero_mem(state, sizeof(*state));
    state->dwPacketNumber = pkt;
    state->Gamepad.wButtons = buttons;
    state->Gamepad.bLeftTrigger = lt;
    state->Gamepad.bRightTrigger = rt;
    state->Gamepad.sThumbLX = lx;
    state->Gamepad.sThumbLY = ly;
    state->Gamepad.sThumbRX = rx;
    state->Gamepad.sThumbRY = ry;
    return ERROR_SUCCESS;
}

__declspec(dllexport) DWORD WINAPI XInputSetState(DWORD idx, XINPUT_VIBRATION_S *vib) {
    (void)vib;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);
    return connected ? ERROR_SUCCESS : ERROR_DEVICE_NOT_CONNECTED;
}

__declspec(dllexport) DWORD WINAPI XInputGetCapabilities(DWORD idx, DWORD flags, XINPUT_CAPABILITIES_S *caps) {
    void *ra = __builtin_return_address(0);
    (void)flags;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    if (!caps) return ERROR_BAD_ARGUMENTS;

    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    log_caller_locked("XInputGetCapabilities", ra);
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);

    if (!connected) {
        return ERROR_DEVICE_NOT_CONNECTED;
    }

    zero_mem(caps, sizeof(*caps));
    caps->Type = 0x01;
    caps->SubType = 0x01;
    caps->Gamepad.wButtons = 0xF3FF;
    caps->Gamepad.bLeftTrigger = 0xFF;
    caps->Gamepad.bRightTrigger = 0xFF;
    caps->Gamepad.sThumbLX = 0x7FFF;
    caps->Gamepad.sThumbLY = 0x7FFF;
    caps->Gamepad.sThumbRX = 0x7FFF;
    caps->Gamepad.sThumbRY = 0x7FFF;
    return ERROR_SUCCESS;
}

__declspec(dllexport) DWORD WINAPI XInputGetCapabilitiesEx(DWORD reserved, DWORD idx, DWORD flags, XINPUT_CAPABILITIES_EX_S *caps) {
    void *ra = __builtin_return_address(0);
    (void)reserved;
    (void)flags;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    if (!caps) return ERROR_BAD_ARGUMENTS;

    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    log_caller_locked("XInputGetCapabilitiesEx", ra);
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);

    if (!connected) {
        return ERROR_DEVICE_NOT_CONNECTED;
    }

    zero_mem(caps, sizeof(*caps));
    caps->Capabilities.Type = 0x01;
    caps->Capabilities.SubType = 0x01;
    caps->Capabilities.Gamepad.wButtons = 0xF3FF;
    caps->Capabilities.Gamepad.bLeftTrigger = 0xFF;
    caps->Capabilities.Gamepad.bRightTrigger = 0xFF;
    caps->Capabilities.Gamepad.sThumbLX = 0x7FFF;
    caps->Capabilities.Gamepad.sThumbLY = 0x7FFF;
    caps->Capabilities.Gamepad.sThumbRX = 0x7FFF;
    caps->Capabilities.Gamepad.sThumbRY = 0x7FFF;
    caps->VendorId = 0x045E;
    caps->ProductId = 0x028E;
    caps->ProductVersion = 0x0114;
    return ERROR_SUCCESS;
}

__declspec(dllexport) void WINAPI XInputEnable(BOOL enable) {
    void *ra = __builtin_return_address(0);
    (void)enable;
    AcquireSRWLockExclusive(&g_lock);
    init_config_locked();
    log_caller_locked("XInputEnable", ra);
    ReleaseSRWLockExclusive(&g_lock);
}

__declspec(dllexport) DWORD WINAPI XInputGetBatteryInformation(DWORD idx, BYTE devType, void *info) {
    (void)devType;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);
    if (!connected) return ERROR_DEVICE_NOT_CONNECTED;
    if (info) {
        BYTE *b = (BYTE *)info;
        b[0] = 0x01; /* BATTERY_TYPE_WIRED */
        b[1] = 0x03; /* BATTERY_LEVEL_FULL */
    }
    return ERROR_SUCCESS;
}

__declspec(dllexport) DWORD WINAPI XInputGetKeystroke(DWORD idx, DWORD reserved, void *ks) {
    (void)reserved;
    (void)ks;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);
    return connected ? ERROR_EMPTY : ERROR_DEVICE_NOT_CONNECTED;
}

__declspec(dllexport) DWORD WINAPI XInputGetDSoundAudioDeviceGuids(DWORD idx, void *g1, void *g2) {
    (void)g1;
    (void)g2;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);
    return connected ? ERROR_SUCCESS : ERROR_DEVICE_NOT_CONNECTED;
}

__declspec(dllexport) DWORD WINAPI XInputGetAudioDeviceIds(DWORD idx, LPWSTR renderId, UINT *renderCnt, LPWSTR captureId, UINT *captureCnt) {
    (void)renderId;
    (void)captureId;
    if (idx != 0) return ERROR_DEVICE_NOT_CONNECTED;
    AcquireSRWLockExclusive(&g_lock);
    poll_state_locked();
    DWORD connected = g_connected;
    ReleaseSRWLockExclusive(&g_lock);
    if (!connected) return ERROR_DEVICE_NOT_CONNECTED;
    if (renderCnt) *renderCnt = 0;
    if (captureCnt) *captureCnt = 0;
    return ERROR_SUCCESS;
}
