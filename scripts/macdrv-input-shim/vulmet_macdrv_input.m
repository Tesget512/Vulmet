/*
 * Vulmet macOS Wine Input & Per-Process Retina Compatibility Shim (libvulmet_macdrv_input.dylib)
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 *
 * Fixes mouse movement freeze in Wine's winemac.drv when the macOS pointer
 * position (CGEventGetLocation / +[NSEvent mouseLocation]) is pinned in place
 * while hidden or disassociated (for example under Parsec, remote desktop
 * relative mouse mode, or pointer-locked hidden cursors) while real hardware
 * deltas continue arriving via -[NSEvent deltaX] / -[NSEvent deltaY].
 *
 * When CGEventGetLocation changes normally, this shim is completely inert and
 * passes every event straight through to stock winemac.drv untouched.
 *
 * Edge & warp stability guarantees:
 * - Never enters pinned mode when pushing outward against an active cursorClipRect edge.
 * - Absorbs sub-pixel rawPt micro-jitter and stale pre-warp NSEvents while pinned so the
 *   virtual pointer never snaps back to rawPt near window edges.
 * - Keeps clamped virtual coordinates strictly inside both CG clip rects and AppKit
 *   non-flipped contentRect hit-tests (NSMouseInRect) for RetinaMode=Y and RetinaMode=N.
 *
 * Per-process RetinaMode support (AppDefaults\<exe>\Mac Driver\RetinaMode):
 * - Upstream winemac.drv reads RetinaMode only from global HKCU\Software\Wine\Mac Driver.
 * - Rebinds winemac.so and win32u.so GOT entries for NtOpenKeyEx / NtQueryValueKey so
 *   HKCU\Software\Wine\AppDefaults\<exe>\Mac Driver\RetinaMode overrides RetinaMode per
 *   process (including games spawned via Steam.exe -applaunch inside a RetinaMode=Y prefix).
 * - When a process overrides RetinaMode to N inside a RetinaMode=Y desktop, scales only
 *   that process's win32u.so display cache reads (Current/Physical/Registry/Modes/rc_work)
 *   and >=144 LogPixels down to logical 1x / 96 DPI so the window fills the HiDPI display
 *   cleanly via native macOS 2x upscaling without shifting cursor coordinates or clipping.
 *
 * 1x non-HiDPI anti-mis-doubling & dynamic 1x <-> 2x Retina synchronization (v1.4.0):
 * - Upstream winemac.drv assumes RetinaMode=Y implies a 2x Retina backing store on the
 *   display's Initial Display Mode, blindly doubling Width/Height by 2x (and initializing
 *   retina_on=1 before _check_retina_status) even when the live CGDisplayMode is 1x
 *   (pixelWidth <= width && pixelHeight <= height). On 1x displays this fabricates bogus
 *   2x resolutions (e.g. 1920x1080 -> 3840x2160) and hijacks the only Safe native mode.
 * - Guards winemac.so reads of HKLM\...\Initial Display Mode\Display 0x<unit> against
 *   each display's live CGDisplayMode: suppresses the descriptor on 1x modes, passes
 *   matching HiDPI descriptors through untouched, and serves live HiDPI metadata after a
 *   mid-session 1x -> 2x switch. Syncs WineApplicationController setRetinaMode: on
 *   initial sharedController creation and display reconfiguration before UpdateDisplayDevices.
 * - Dynamically falls back container-level high-DPI LogPixels / display-cache Dpi (>=144)
 *   to 96 when RetinaMode=Y runs on a live 1x non-HiDPI main display, while preserving
 *   144 DPI on true 2x HiDPI displays and never interfering with RetinaMode=N containers.
 */

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <ctype.h>
#include <dlfcn.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static BOOL g_hooksInstalled = NO;
static pthread_mutex_t g_installLock = PTHREAD_MUTEX_INITIALIZER;

/* Main-thread-only mouse tracking state */
static BOOL g_hasLastRawPt = NO;
static CGPoint g_lastRawPt = {0.0, 0.0};
static BOOL g_pinnedMode = NO;
static CGPoint g_virtualPt = {0.0, 0.0};
static BOOL g_overrideCGEventLocation = NO;
static CGPoint g_overridePt = {0.0, 0.0};
static unsigned long g_logCount = 0;
static int g_unpinCoherentMoves = 0;
static NSTimeInterval g_lastWarpUptime = 0.0;
static BOOL g_hasPendingWarp = NO;
static CGPoint g_pendingWarpPt = {0.0, 0.0};

/* Original IMPs */
static void (*g_origHandleMouseMove)(id, SEL, NSEvent *) = NULL;
static void (*g_origHandleMouseButton)(id, SEL, NSEvent *) = NULL;
static void (*g_origHandleScrollWheel)(id, SEL, NSEvent *) = NULL;
static BOOL (*g_origSetCursorPosition)(id, SEL, CGPoint) = NULL;
static BOOL (*g_origStartClippingCursor)(id, SEL, CGRect) = NULL;
static BOOL (*g_origStopClippingCursor)(id, SEL) = NULL;
static NSPoint (*g_origMouseLocation)(id, SEL) = NULL;
static void (*g_origSendDisplaysChanged)(id, SEL, BOOL) = NULL;
static id (*g_origSharedController)(id, SEL) = NULL;
static void (*g_origCgDisplayWasReconfigured)(id, SEL, CGDirectDisplayID, CGDisplayChangeSummaryFlags) = NULL;
static CALayer *(*g_origMetalViewMakeBackingLayer)(id, SEL) = NULL;
static BOOL (*g_origMetalViewShouldInheritScale)(id, SEL, CALayer *, CGFloat, NSWindow *) = NULL;
static NSRect (*g_origWineWindowConstrainFrameRect)(id, SEL, NSRect, NSScreen *) = NULL;

static BOOL g_initialRetinaSynced = NO;

/* Forward declarations for per-process RetinaMode state shared with AppKit/Cocoa hooks. */
static BOOL g_retinaResolved = NO;
static int g_containerRetina = 0;   /* 0 or 1 */
static int g_effectiveRetina = 0;   /* 0 or 1 */
static BOOL g_retinaOverrideActive = NO;
static BOOL is_logical_scale_override_active(void);
static void resolve_retina_from_hkcu_if_needed(void);
static BOOL lookup_hwnd_gwl_style(void *hwnd, uint32_t *styleOut);
static void sync_cocoa_retina_mode_for_main_display(id controller, const char *reason);

/* Action returned by vulmet_decide_initial_display_mode_action() for winemac.so's
 * Initial Display Mode descriptor lookup. */
#define VULMET_INIT_MODE_PASSTHROUGH     0
#define VULMET_INIT_MODE_SUPPRESS        1
#define VULMET_INIT_MODE_SYNTHESIZE_LIVE 2

__attribute__((visibility("default")))
BOOL vulmet_display_mode_is_hidpi(uint32_t logicalW, uint32_t logicalH,
                                  uint32_t pixelW, uint32_t pixelH);
__attribute__((visibility("default")))
BOOL vulmet_parse_initial_display_mode_unit(const uint16_t *wbuf, size_t wlen,
                                            uint32_t *unitOut);
__attribute__((visibility("default")))
int vulmet_decide_initial_display_mode_action(uint32_t liveLogicalW, uint32_t liveLogicalH,
                                              uint32_t livePixelW, uint32_t livePixelH,
                                              BOOL hasStored,
                                              uint32_t storedLogicalW, uint32_t storedLogicalH,
                                              uint32_t storedPixelW, uint32_t storedPixelH);
__attribute__((visibility("default")))
int32_t vulmet_write_partial_reg_dword(void *info, uint32_t length, uint32_t value, uint32_t *resultLength);
__attribute__((visibility("default")))
int32_t vulmet_write_partial_reg_sz_utf16(void *info, uint32_t length, const uint16_t *utf16, size_t charCount, uint32_t *resultLength);

#define VULMET_WS_THICKFRAME 0x00040000u
#define VULMET_WS_DLGFRAME 0x00400000u
__attribute__((visibility("default")))
CGRect vulmet_clamp_window_frame_for_logical_screen(CGRect reqFrame,
                                                    CGRect screenFrame,
                                                    CGRect visibleFrame,
                                                    CGFloat borderW,
                                                    CGFloat titleBarH,
                                                    BOOL isTitled,
                                                    BOOL isFullscreen);

static BOOL shim_log_verbose(void) {
    const char *v = getenv("VULMET_MACDRV_INPUT_LOG_VERBOSE");
    return (v && v[0] && v[0] != '0');
}

static void shim_log(const char *fmt, ...) {
    const char *path = getenv("VULMET_MACDRV_INPUT_LOG");
    if (!path || !path[0]) return;
    FILE *fp = fopen(path, "a");
    if (!fp) return;
    fprintf(fp, "[vulmet-macdrv-input pid=%d] ", (int)getpid());
    va_list ap;
    va_start(ap, fmt);
    vfprintf(fp, fmt, ap);
    va_end(ap);
    fputc('\n', fp);
    fclose(fp);
}

static BOOL shim_should_log_event(void) {
    if (shim_log_verbose()) return YES;
    if (g_logCount < 400) {
        g_logCount++;
        return YES;
    }
    return NO;
}

static CGFloat primary_screen_height(void) {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count > 0) {
        return screens[0].frame.size.height;
    }
    return (CGFloat)CGDisplayPixelsHigh(CGMainDisplayID());
}

static NSPoint nspoint_from_cgpoint(CGPoint cgPt) {
    return NSMakePoint(cgPt.x, primary_screen_height() - cgPt.y);
}

static CGRect desktop_cg_bounds_for_point(CGPoint refPt) {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    CGFloat primaryH = primary_screen_height();
    CGRect containing = CGRectNull;
    CGRect unionRect = CGRectNull;
    for (NSScreen *scr in screens) {
        NSRect f = scr.frame;
        CGRect cg = CGRectMake(f.origin.x,
                               primaryH - (f.origin.y + f.size.height),
                               f.size.width,
                               f.size.height);
        if (CGRectIsNull(unionRect)) unionRect = cg;
        else unionRect = CGRectUnion(unionRect, cg);
        if (CGRectContainsPoint(cg, refPt)) {
            containing = cg;
        }
    }
    if (!CGRectIsNull(containing)) return containing;
    if (!CGRectIsNull(unionRect)) return unionRect;
    return CGRectMake(0.0, 0.0,
                      (CGFloat)CGDisplayPixelsWide(CGMainDisplayID()),
                      (CGFloat)CGDisplayPixelsHigh(CGMainDisplayID()));
}

/*
 * Clamp into the intersection of CG CGRectContainsPoint ([minX, maxX) x [minY, maxY))
 * and AppKit NSMouseInRect(..., flipped=NO) on flipped Y (y in (minY, maxY]).
 * Using a 0.25 pt inward margin on maxX, minY, and maxY keeps floor(v) and floor(2*v)
 * exact on every boundary pixel for both RetinaMode=N (1x) and RetinaMode=Y (2x)
 * while never failing winemac.drv's NSMouseInRect top-edge hit test.
 */
static CGPoint clamp_point_to_rect(CGPoint pt, CGRect rect) {
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) return pt;
    const CGFloat eps = 0.25;
    CGFloat minX = CGRectGetMinX(rect);
    CGFloat maxX = CGRectGetMaxX(rect) - eps;
    CGFloat minY = CGRectGetMinY(rect) + eps;
    CGFloat maxY = CGRectGetMaxY(rect) - eps;
    if (maxX < minX) maxX = minX;
    if (maxY < minY) {
        CGFloat midY = CGRectGetMidY(rect);
        minY = midY;
        maxY = midY;
    }
    if (pt.x < minX) pt.x = minX;
    if (pt.x > maxX) pt.x = maxX;
    if (pt.y < minY) pt.y = minY;
    if (pt.y > maxY) pt.y = maxY;
    return pt;
}

static BOOL query_active_clip_rect(id controller, CGRect *outRect, const char **outHandlerName) {
    if (outRect) *outRect = CGRectNull;
    if (outHandlerName) *outHandlerName = "none";
    if (!controller) return NO;

    SEL clipSel = NSSelectorFromString(@"clippingCursor");
    if (![controller respondsToSelector:clipSel]) return NO;
    BOOL clipping = ((BOOL (*)(id, SEL))objc_msgSend)(controller, clipSel);
    if (!clipping) return NO;

    Ivar handlerIvar = class_getInstanceVariable([controller class], "clipCursorHandler");
    if (!handlerIvar) return NO;
    id handler = object_getIvar(controller, handlerIvar);
    if (!handler) return NO;
    if (outHandlerName) *outHandlerName = class_getName([handler class]);

    SEL rectSel = NSSelectorFromString(@"cursorClipRect");
    if (![handler respondsToSelector:rectSel]) return NO;
#if defined(__x86_64__)
    CGRect clipRect = ((CGRect (*)(id, SEL))objc_msgSend_stret)(handler, rectSel);
#else
    CGRect clipRect = ((CGRect (*)(id, SEL))objc_msgSend)(handler, rectSel);
#endif
    if (CGRectIsEmpty(clipRect) || CGRectIsInfinite(clipRect)) return NO;
    if (outRect) *outRect = clipRect;
    return YES;
}

static CGRect visible_wine_window_cg_bounds_for_point(CGPoint refPt) {
    Class wineWinCls = objc_getClass("WineWindow");
    if (!wineWinCls || !NSApp) return CGRectNull;

    CGFloat primaryH = primary_screen_height();
    CGRect unionRect = CGRectNull;
    BOOL refInsideWineWindow = NO;

    for (NSWindow *win in [NSApp windows]) {
        if (![win isVisible] || ![win isKindOfClass:wineWinCls]) continue;
        NSRect content = [win contentRectForFrameRect:[win frame]];
        if (NSIsEmptyRect(content)) continue;
        CGRect cg = CGRectMake(content.origin.x,
                               primaryH - (content.origin.y + content.size.height),
                               content.size.width,
                               content.size.height);
        CGRect expanded = CGRectInset(cg, -2.0, -2.0);
        if (CGRectContainsPoint(expanded, refPt)) {
            refInsideWineWindow = YES;
        }
        unionRect = CGRectIsNull(unionRect) ? cg : CGRectUnion(unionRect, cg);
    }

    if (refInsideWineWindow && !CGRectIsNull(unionRect)) {
        return unionRect;
    }
    return CGRectNull;
}

static BOOL is_pushing_outward_at_rect_edge(CGPoint pt, CGFloat dx, CGFloat dy, CGRect rect) {
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect) || CGRectIsInfinite(rect)) return NO;
    /*
     * macOS window confinement (setMouseConfinementRect:) and display borders can hold
     * the cursor within <= 1.5 pt of a rect edge (especially under 2x Retina rounding).
     * If the pointer is already at that edge and the motion delta pushes outward along
     * that axis, stock winemac.drv handles edge-relative motion natively; do NOT enter
     * pinned-cursor mode.
     */
    const CGFloat edgeTol = 1.5;
    CGFloat minX = CGRectGetMinX(rect);
    CGFloat maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect);
    CGFloat maxY = CGRectGetMaxY(rect);

    if (dx < -0.001 && pt.x <= minX + edgeTol) return YES;
    if (dx >  0.001 && pt.x >= maxX - edgeTol) return YES;
    if (dy < -0.001 && pt.y <= minY + edgeTol) return YES;
    if (dy >  0.001 && pt.y >= maxY - edgeTol) return YES;

    CGPoint step = CGPointMake(pt.x + (dx > 0.001 ? 1.0 : (dx < -0.001 ? -1.0 : 0.0)),
                               pt.y + (dy > 0.001 ? 1.0 : (dy < -0.001 ? -1.0 : 0.0)));
    return !CGRectContainsPoint(rect, step);
}

static CGPoint clamp_virtual_point(id controller, CGPoint pt, CGPoint fallbackRef) {
    CGRect clipRect = CGRectNull;
    if (query_active_clip_rect(controller, &clipRect, NULL)) {
        return clamp_point_to_rect(pt, clipRect);
    }
    CGRect winBounds = visible_wine_window_cg_bounds_for_point(fallbackRef);
    if (!CGRectIsNull(winBounds)) {
        return clamp_point_to_rect(pt, winBounds);
    }
    return clamp_point_to_rect(pt, desktop_cg_bounds_for_point(fallbackRef));
}

static NSTimeInterval controller_last_set_cursor_time(id controller) {
    if (!controller) return 0.0;
    SEL sel = NSSelectorFromString(@"lastSetCursorPositionTime");
    if ([controller respondsToSelector:sel]) {
        return ((NSTimeInterval (*)(id, SEL))objc_msgSend)(controller, sel);
    }
    return 0.0;
}

static BOOL is_coherent_unpin_move(CGFloat rawDx, CGFloat rawDy, CGFloat evDx, CGFloat evDy, BOOL hasDelta) {
    CGFloat rawDist = hypot(rawDx, rawDy);
    if (rawDist < 1.5) return NO;
    if (!hasDelta) {
        /* Deliberate OS pointer motion without relative delta (e.g. cursor unhidden/released). */
        return rawDist >= 2.0;
    }
    /*
     * When hardware deltas are present, genuine OS pointer release moves rawPt in the
     * same general direction as (evDx, evDy). Opposite-direction jumps or tiny drifts
     * are remote-desktop/warp artifacts and must not snap the virtual pointer back.
     */
    CGFloat dot = rawDx * evDx + rawDy * evDy;
    if (dot <= 0.0) return NO;
    CGFloat evDist = hypot(evDx, evDy);
    if (evDist > 0.001 && rawDist > evDist * 8.0 + 16.0) return NO;
    return YES;
}

/* Interposed CGWarpMouseCursorPosition: log and record warp timestamps to filter stale events. */
static CGError vulmet_CGWarpMouseCursorPosition(CGPoint newCursorPosition) {
    CGError err = CGWarpMouseCursorPosition(newCursorPosition);
    if (err == kCGErrorSuccess && [NSThread isMainThread]) {
        g_lastWarpUptime = [[NSProcessInfo processInfo] systemUptime];
        g_hasPendingWarp = YES;
        g_pendingWarpPt = newCursorPosition;
        if (shim_should_log_event()) {
            shim_log("CGWarpMouseCursorPosition=(%.2f,%.2f) pinned=%d virtual=(%.2f,%.2f)",
                     newCursorPosition.x, newCursorPosition.y, (int)g_pinnedMode,
                     g_virtualPt.x, g_virtualPt.y);
        }
    }
    return err;
}

/* Interposed CGEventGetLocation: only active while executing swizzled winemac handlers on main thread. */
static CGPoint vulmet_CGEventGetLocation(CGEventRef event) {
    if (g_overrideCGEventLocation && [NSThread isMainThread]) {
        return g_overridePt;
    }
    return CGEventGetLocation(event);
}

static void try_install_hooks(void);

/* Interposed dlopen: ensures hooks install immediately after winemac.so finishes ObjC map_images. */
static void *vulmet_dlopen(const char *path, int mode) {
    void *handle = dlopen(path, mode);
    if (handle && !g_hooksInstalled && path && strstr(path, "winemac.so") != NULL) {
        try_install_hooks();
    }
    return handle;
}

__attribute__((used)) static struct {
    const void *replacement;
    const void *original;
} g_cg_interpose[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)vulmet_CGEventGetLocation, (const void *)CGEventGetLocation },
    { (const void *)vulmet_dlopen, (const void *)dlopen },
    { (const void *)vulmet_CGWarpMouseCursorPosition, (const void *)CGWarpMouseCursorPosition }
};

static NSPoint swizzled_mouseLocation(id self, SEL _cmd) {
    if (g_pinnedMode && [NSThread isMainThread]) {
        return nspoint_from_cgpoint(g_virtualPt);
    }
    return g_origMouseLocation(self, _cmd);
}

static BOOL swizzled_startClippingCursor(id self, SEL _cmd, CGRect rect) {
    BOOL ok = g_origStartClippingCursor(self, _cmd, rect);
    if ([NSThread isMainThread] && shim_should_log_event()) {
        CGRect activeRect = CGRectNull;
        const char *handlerName = "none";
        BOOL clipping = query_active_clip_rect(self, &activeRect, &handlerName);
        shim_log("startClippingCursor req=(%.2f,%.2f,%.2f,%.2f) ok=%d clipping=%d handler=%s active=(%.2f,%.2f,%.2f,%.2f) pinned=%d",
                 rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                 (int)ok, (int)clipping, handlerName,
                 activeRect.origin.x, activeRect.origin.y, activeRect.size.width, activeRect.size.height,
                 (int)g_pinnedMode);
    }
    return ok;
}

static BOOL swizzled_stopClippingCursor(id self, SEL _cmd) {
    BOOL ok = g_origStopClippingCursor(self, _cmd);
    if ([NSThread isMainThread] && shim_should_log_event()) {
        shim_log("stopClippingCursor ok=%d pinned=%d virtual=(%.2f,%.2f)",
                 (int)ok, (int)g_pinnedMode, g_virtualPt.x, g_virtualPt.y);
    }
    return ok;
}

static BOOL swizzled_setCursorPosition(id self, SEL _cmd, CGPoint pos) {
    BOOL ok = g_origSetCursorPosition(self, _cmd, pos);
    if (ok && [NSThread isMainThread]) {
        g_virtualPt = clamp_virtual_point(self, pos, pos);
        g_lastWarpUptime = [[NSProcessInfo processInfo] systemUptime];
        g_hasPendingWarp = YES;
        g_pendingWarpPt = pos;
        g_lastRawPt = pos;
        g_hasLastRawPt = YES;
        g_unpinCoherentMoves = 0;
        if (shim_should_log_event()) {
            CGRect clipRect = CGRectNull;
            BOOL clipping = query_active_clip_rect(self, &clipRect, NULL);
            shim_log("setCursorPosition=(%.2f,%.2f) virtual=(%.2f,%.2f) clipping=%d clip=(%.1f,%.1f,%.1f,%.1f) pinned=%d",
                     pos.x, pos.y, g_virtualPt.x, g_virtualPt.y, (int)clipping,
                     clipRect.origin.x, clipRect.origin.y, clipRect.size.width, clipRect.size.height,
                     (int)g_pinnedMode);
        }
    }
    return ok;
}

static void swizzled_handleMouseMove(id self, SEL _cmd, NSEvent *anEvent) {
    if (!anEvent || ![NSThread isMainThread]) {
        g_origHandleMouseMove(self, _cmd, anEvent);
        return;
    }

    CGEventRef cg = [anEvent CGEvent];
    if (!cg) {
        g_origHandleMouseMove(self, _cmd, anEvent);
        return;
    }

    g_overrideCGEventLocation = NO;
    NSTimeInterval evTime = [anEvent timestamp];
    NSTimeInterval ctrlWarpTime = controller_last_set_cursor_time(self);
    NSTimeInterval effectiveWarpTime = (ctrlWarpTime > g_lastWarpUptime) ? ctrlWarpTime : g_lastWarpUptime;
    if (effectiveWarpTime > 0.0 && evTime > 0.0 && evTime <= effectiveWarpTime) {
        /*
         * Stale pre-warp event queued before CGWarpMouseCursorPosition / setCursorPosition:.
         * Stock winemac.drv discards these; never let them corrupt g_lastRawPt or exit g_pinnedMode.
         */
        if (shim_log_verbose()) {
            CGPoint staleRaw = CGEventGetLocation(cg);
            shim_log("ignoring stale pre-warp move evTime=%.6f<=warpTime=%.6f raw=(%.2f,%.2f) pinned=%d",
                     evTime, effectiveWarpTime, staleRaw.x, staleRaw.y, (int)g_pinnedMode);
        }
        g_origHandleMouseMove(self, _cmd, anEvent);
        return;
    }

    CGPoint rawPt = CGEventGetLocation(cg);
    CGFloat dx = [anEvent deltaX];
    CGFloat dy = [anEvent deltaY];
    BOOL hasDelta = (fabs(dx) > 0.001 || fabs(dy) > 0.001);

    if (g_hasPendingWarp) {
        /* First post-warp event: re-anchor g_lastRawPt without misinterpreting the warp jump as unpin. */
        g_hasPendingWarp = NO;
        g_lastRawPt = rawPt;
        g_hasLastRawPt = YES;
        g_unpinCoherentMoves = 0;
        if (!g_pinnedMode) {
            g_virtualPt = rawPt;
            g_origHandleMouseMove(self, _cmd, anEvent);
            return;
        }
    }

    CGFloat rawDx = g_hasLastRawPt ? (rawPt.x - g_lastRawPt.x) : 0.0;
    CGFloat rawDy = g_hasLastRawPt ? (rawPt.y - g_lastRawPt.y) : 0.0;
    CGFloat rawDist = g_hasLastRawPt ? hypot(rawDx, rawDy) : 0.0;

    if (!g_pinnedMode) {
        BOOL rawMoved = !g_hasLastRawPt || (fabs(rawDx) >= 0.01) || (fabs(rawDy) >= 0.01);
        if (rawMoved) {
            g_lastRawPt = rawPt;
            g_hasLastRawPt = YES;
            g_virtualPt = rawPt;
            if (shim_log_verbose()) {
                CGRect clipRect = CGRectNull;
                BOOL clipping = query_active_clip_rect(self, &clipRect, NULL);
                shim_log("pass-through move raw=(%.2f,%.2f) delta=(%.2f,%.2f) clipping=%d clip=(%.1f,%.1f,%.1f,%.1f)",
                         rawPt.x, rawPt.y, dx, dy, (int)clipping,
                         clipRect.origin.x, clipRect.origin.y, clipRect.size.width, clipRect.size.height);
            }
            g_origHandleMouseMove(self, _cmd, anEvent);
            return;
        }
    } else if (rawDist >= 0.01) {
        if (is_coherent_unpin_move(rawDx, rawDy, dx, dy, hasDelta)) {
            g_unpinCoherentMoves++;
            g_lastRawPt = rawPt;
            if (g_unpinCoherentMoves >= 2) {
                shim_log("exiting pinned-cursor mode after %d coherent moves: raw=(%.2f,%.2f) delta=(%.2f,%.2f) prevVirtual=(%.2f,%.2f)",
                         g_unpinCoherentMoves, rawPt.x, rawPt.y, dx, dy, g_virtualPt.x, g_virtualPt.y);
                g_pinnedMode = NO;
                g_unpinCoherentMoves = 0;
                g_virtualPt = rawPt;
                g_origHandleMouseMove(self, _cmd, anEvent);
                return;
            }
        } else {
            /* Sub-pixel micro-jitter or non-coherent blip: absorb rawPt drift without snapping virtual cursor. */
            if (shim_should_log_event()) {
                shim_log("absorbed pinned raw jitter (%.2f,%.2f)->(%.2f,%.2f) dist=%.2f delta=(%.2f,%.2f) keepVirtual=(%.2f,%.2f)",
                         g_lastRawPt.x, g_lastRawPt.y, rawPt.x, rawPt.y, rawDist, dx, dy,
                         g_virtualPt.x, g_virtualPt.y);
            }
            g_lastRawPt = rawPt;
            g_unpinCoherentMoves = 0;
        }
    } else {
        g_unpinCoherentMoves = 0;
    }

    /* rawPt is identical to g_lastRawPt. Only engage pinned-cursor tracking when real deltas exist. */
    if (!hasDelta) {
        if (g_pinnedMode) {
            /* Keep reporting g_virtualPt so zero-delta events never snap the Win32 cursor back. */
            g_overridePt = g_virtualPt;
            g_overrideCGEventLocation = YES;
            g_origHandleMouseMove(self, _cmd, anEvent);
            g_overrideCGEventLocation = NO;
        } else {
            g_origHandleMouseMove(self, _cmd, anEvent);
        }
        return;
    }

    /*
     * Ignore standard screen-edge AND cursorClipRect-edge pinning when cursor is already
     * on the boundary and pushing outward while not already in interior pinned mode
     * (stock winemac.drv handles both desktop-edge and clip-rect-edge pinning natively).
     */
    if (!g_pinnedMode) {
        CGRect clipRect = CGRectNull;
        const char *handlerName = "none";
        BOOL clipping = query_active_clip_rect(self, &clipRect, &handlerName);
        if (clipping && is_pushing_outward_at_rect_edge(rawPt, dx, dy, clipRect)) {
            if (shim_should_log_event()) {
                shim_log("clip-edge pass-through raw=(%.2f,%.2f) delta=(%.2f,%.2f) handler=%s clip=(%.1f,%.1f,%.1f,%.1f)",
                         rawPt.x, rawPt.y, dx, dy, handlerName,
                         clipRect.origin.x, clipRect.origin.y, clipRect.size.width, clipRect.size.height);
            }
            g_origHandleMouseMove(self, _cmd, anEvent);
            return;
        }
        CGRect bounds = desktop_cg_bounds_for_point(rawPt);
        if (is_pushing_outward_at_rect_edge(rawPt, dx, dy, bounds)) {
            g_origHandleMouseMove(self, _cmd, anEvent);
            return;
        }
        g_pinnedMode = YES;
        g_unpinCoherentMoves = 0;
        g_virtualPt = clamp_virtual_point(self, rawPt, rawPt);
        shim_log("entering pinned-cursor mode at raw=(%.2f,%.2f) first delta=(%.2f,%.2f) clipping=%d clip=(%.1f,%.1f,%.1f,%.1f)",
                 rawPt.x, rawPt.y, dx, dy, (int)clipping,
                 clipRect.origin.x, clipRect.origin.y, clipRect.size.width, clipRect.size.height);
    }

    CGPoint nextPt = CGPointMake(g_virtualPt.x + dx, g_virtualPt.y + dy);
    g_virtualPt = clamp_virtual_point(self, nextPt, rawPt);

    if (shim_should_log_event()) {
        shim_log("pinned move raw=(%.2f,%.2f) delta=(%.2f,%.2f) -> virtual=(%.2f,%.2f)",
                 rawPt.x, rawPt.y, dx, dy, g_virtualPt.x, g_virtualPt.y);
    }

    g_overridePt = g_virtualPt;
    g_overrideCGEventLocation = YES;
    g_origHandleMouseMove(self, _cmd, anEvent);
    g_overrideCGEventLocation = NO;
}

static void swizzled_handleMouseButton(id self, SEL _cmd, NSEvent *theEvent) {
    if (!theEvent || ![NSThread isMainThread]) {
        g_origHandleMouseButton(self, _cmd, theEvent);
        return;
    }
    CGEventRef cg = [theEvent CGEvent];
    if (!cg) {
        g_origHandleMouseButton(self, _cmd, theEvent);
        return;
    }

    g_overrideCGEventLocation = NO;
    CGPoint rawPt = CGEventGetLocation(cg);
    CGFloat rawDist = g_hasLastRawPt ? hypot(rawPt.x - g_lastRawPt.x, rawPt.y - g_lastRawPt.y) : 0.0;

    if (!g_pinnedMode) {
        if (!g_hasLastRawPt || rawDist >= 0.5) {
            g_lastRawPt = rawPt;
            g_hasLastRawPt = YES;
            g_virtualPt = rawPt;
        }
        g_origHandleMouseButton(self, _cmd, theEvent);
        return;
    }

    /* While pinned, absorb minor rawPt drift on clicks so edge clicks never snap back to rawPt. */
    if (rawDist >= 4.0 && !g_hasPendingWarp) {
        shim_log("exiting pinned-cursor mode on distant button raw=(%.2f,%.2f) dist=%.2f",
                 rawPt.x, rawPt.y, rawDist);
        g_pinnedMode = NO;
        g_unpinCoherentMoves = 0;
        g_lastRawPt = rawPt;
        g_virtualPt = rawPt;
        g_origHandleMouseButton(self, _cmd, theEvent);
        return;
    }

    if (g_pinnedMode) {
        g_lastRawPt = rawPt;
        if (shim_should_log_event()) {
            shim_log("pinned button=%ld type=%lu raw=(%.2f,%.2f) -> virtual=(%.2f,%.2f)",
                     (long)[theEvent buttonNumber], (unsigned long)[theEvent type],
                     rawPt.x, rawPt.y, g_virtualPt.x, g_virtualPt.y);
        }
        g_overridePt = g_virtualPt;
        g_overrideCGEventLocation = YES;
        g_origHandleMouseButton(self, _cmd, theEvent);
        g_overrideCGEventLocation = NO;
        return;
    }

    g_origHandleMouseButton(self, _cmd, theEvent);
}

static void swizzled_handleScrollWheel(id self, SEL _cmd, NSEvent *theEvent) {
    if (!theEvent || ![NSThread isMainThread] || !g_pinnedMode) {
        g_origHandleScrollWheel(self, _cmd, theEvent);
        return;
    }
    g_overridePt = g_virtualPt;
    g_overrideCGEventLocation = YES;
    g_origHandleScrollWheel(self, _cmd, theEvent);
    g_overrideCGEventLocation = NO;
}

static void swizzled_sendDisplaysChanged(id self, SEL _cmd, BOOL activating) {
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (is_logical_scale_override_active() && activating) {
        if (shim_should_log_event()) {
            shim_log("suppressed sendDisplaysChanged:YES in RetinaMode=N override process to protect shared display state");
        }
        return;
    }
    if (g_origSendDisplaysChanged) {
        g_origSendDisplaysChanged(self, _cmd, activating);
    }
}

/* Runs on the main thread when macdrv_start_cocoa_app creates the singleton controller,
 * strictly before its NSConditionLock releases _macdrv_init -> _init_user_driver ->
 * _macdrv_UpdateDisplayDevices. Corrects winemac.so's premature retina_on = retina_enabled
 * assignment before the first _macdrv_get_monitors call so 1x displays never double
 * rc_monitor / rc_work. */
static id swizzled_sharedController(id self, SEL _cmd) {
    id ctrl = g_origSharedController ? g_origSharedController(self, _cmd) : nil;
    if (ctrl && !g_initialRetinaSynced && [NSThread isMainThread]) {
        g_initialRetinaSynced = YES;
        sync_cocoa_retina_mode_for_main_display(ctrl, "sharedController");
    }
    return ctrl;
}

/* Runs on the main thread after CoreGraphics completes a display reconfiguration, before
 * winemac.so posts sendDisplaysChanged: -> _macdrv_UpdateDisplayDevices. Synchronizing
 * setRetinaMode: here keeps _retina_on, clipCursorHandler, WineWindow scale, and
 * _macdrv_get_monitors coherent across mid-session 1x <-> 2x transitions. */
static void swizzled_cgDisplayWasReconfigured(id self, SEL _cmd,
                                              CGDirectDisplayID display,
                                              CGDisplayChangeSummaryFlags flags) {
    if ((flags & kCGDisplayBeginConfigurationFlag) == 0 && [NSThread isMainThread]) {
        g_initialRetinaSynced = YES;
        sync_cocoa_retina_mode_for_main_display(self, "displayReconfigured");
    }
    if (g_origCgDisplayWasReconfigured) {
        g_origCgDisplayWasReconfigured(self, _cmd, display, flags);
    }
}

static CALayer *swizzled_metalView_makeBackingLayer(id self, SEL _cmd) {
    CALayer *layer = g_origMetalViewMakeBackingLayer ? g_origMetalViewMakeBackingLayer(self, _cmd) : nil;
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (layer && g_retinaResolved && g_effectiveRetina == 0 && fabs(layer.contentsScale - 1.0) > 0.01) {
        layer.contentsScale = 1.0;
    }
    return layer;
}

static BOOL swizzled_metalView_shouldInheritContentsScale(id self, SEL _cmd, CALayer *layer, CGFloat newScale, NSWindow *window) {
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (g_retinaResolved && g_effectiveRetina == 0) {
        if (layer && fabs(layer.contentsScale - 1.0) > 0.01) {
            layer.contentsScale = 1.0;
        }
        if (shim_should_log_event() && fabs(newScale - 1.0) > 0.01) {
            shim_log("blocked WineMetalView contentsScale inheritance %.2f -> kept 1.0 (RetinaMode=N)", newScale);
        }
        return NO;
    }
    if (g_origMetalViewShouldInheritScale) {
        return g_origMetalViewShouldInheritScale(self, _cmd, layer, newScale, window);
    }
    return YES;
}

static NSScreen *best_screen_for_frame(NSWindow *win, NSRect frameRect, NSScreen *hintScreen) {
    if (hintScreen) return hintScreen;
    NSArray<NSScreen *> *screens = [NSScreen screens];
    NSScreen *best = nil;
    CGFloat bestArea = -1.0;
    for (NSScreen *scr in screens) {
        NSRect inter = NSIntersectionRect(frameRect, scr.frame);
        CGFloat area = inter.size.width * inter.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = scr;
        }
    }
    if (best && bestArea > 0.0) return best;
    if (win.screen) return win.screen;
    return [NSScreen mainScreen] ?: screens.firstObject;
}

__attribute__((visibility("default")))
CGRect vulmet_clamp_window_frame_for_logical_screen(CGRect reqFrame,
                                                    CGRect screenFrame,
                                                    CGRect visibleFrame,
                                                    CGFloat borderW,
                                                    CGFloat titleBarH,
                                                    BOOL isTitled,
                                                    BOOL isFullscreen) {
    if (isFullscreen) return reqFrame;
    if (reqFrame.size.width < 64.0 || reqFrame.size.height < 64.0) return reqFrame;
    if (screenFrame.size.width < 64.0 || screenFrame.size.height < 64.0) return reqFrame;

    if (!isTitled) {
        /* Borderless / WS_POPUP window:
         * - If it exceeds logical screen bounds or is intended as borderless fullscreen,
         *   snap flush to the logical screen frame (0 overflow, native macOS 2x upscale).
         * - If smaller than the screen (e.g. borderless 1280x720), keep exact size and keep in bounds. */
        BOOL exceedsScreen = (reqFrame.size.width > screenFrame.size.width + 1.0) ||
                             (reqFrame.size.height > screenFrame.size.height + 1.0);
        BOOL nearFullscreen = (reqFrame.size.width >= screenFrame.size.width - 2.0) &&
                              (reqFrame.size.height >= screenFrame.size.height - 2.0);
        if (exceedsScreen || nearFullscreen) {
            return screenFrame;
        }
        CGRect out = reqFrame;
        if (out.origin.x + out.size.width > CGRectGetMaxX(screenFrame)) {
            out.origin.x = CGRectGetMaxX(screenFrame) - out.size.width;
        }
        if (out.origin.x < CGRectGetMinX(screenFrame)) {
            out.origin.x = CGRectGetMinX(screenFrame);
        }
        if (out.origin.y + out.size.height > CGRectGetMaxY(screenFrame)) {
            out.origin.y = CGRectGetMaxY(screenFrame) - out.size.height;
        }
        if (out.origin.y < CGRectGetMinY(screenFrame)) {
            out.origin.y = CGRectGetMinY(screenFrame);
        }
        return out;
    }

    /* Titled windowed mode: keep entirely within usable visibleFrame (below Menu Bar, above Dock). */
    CGRect usable = (visibleFrame.size.width >= 64.0 && visibleFrame.size.height >= 64.0)
        ? visibleFrame : screenFrame;
    if (borderW < 0.0) borderW = 0.0;
    if (titleBarH < 0.0) titleBarH = 0.0;

    BOOL exceedsUsable = (reqFrame.size.width > usable.size.width + 1.0) ||
                         (reqFrame.size.height > usable.size.height + 1.0);
    if (exceedsUsable) {
        /* Legacy oversized windowed config (e.g. 1920x1080 saved under RetinaMode=Y):
         * proportionally scale client content to preserve aspect ratio, then center cleanly. */
        CGFloat cw = MAX(1.0, reqFrame.size.width - borderW);
        CGFloat ch = MAX(1.0, reqFrame.size.height - titleBarH);
        CGFloat maxCW = MAX(64.0, usable.size.width - borderW);
        CGFloat maxCH = MAX(64.0, usable.size.height - titleBarH);
        CGFloat scale = MIN(maxCW / cw, maxCH / ch);
        if (scale > 1.0) scale = 1.0;
        CGFloat newCW = floor(cw * scale);
        CGFloat newCH = floor(ch * scale);
        if (newCW >= 64.0 && (((long)newCW) & 1L) != 0) newCW -= 1.0;
        if (newCH >= 64.0 && (((long)newCH) & 1L) != 0) newCH -= 1.0;
        CGFloat newW = MIN(usable.size.width, newCW + borderW);
        CGFloat newH = MIN(usable.size.height, newCH + titleBarH);
        CGFloat newX = floor(usable.origin.x + (usable.size.width - newW) * 0.5);
        CGFloat newY = floor(usable.origin.y + (usable.size.height - newH) * 0.5);
        return CGRectMake(newX, newY, newW, newH);
    }

    /* Normal resolution (<= usable bounds): preserve exact size, shift only if overflowing. */
    CGRect out = reqFrame;
    if (out.origin.x + out.size.width > CGRectGetMaxX(usable)) {
        out.origin.x = CGRectGetMaxX(usable) - out.size.width;
    }
    if (out.origin.x < CGRectGetMinX(usable)) {
        out.origin.x = CGRectGetMinX(usable);
    }
    if (out.origin.y + out.size.height > CGRectGetMaxY(usable)) {
        out.origin.y = CGRectGetMaxY(usable) - out.size.height;
    }
    if (out.origin.y < CGRectGetMinY(usable)) {
        out.origin.y = CGRectGetMinY(usable);
    }
    return out;
}

__attribute__((visibility("default")))
BOOL vulmet_window_is_decorated_windowed(BOOL cocoaTitled,
                                         BOOL cocoaHasShadow,
                                         BOOL hasWin32Style,
                                         uint32_t win32GwlStyle) {
    if (cocoaTitled || cocoaHasShadow) {
        return YES;
    }
    if (hasWin32Style) {
        /* WS_CAPTION (= WS_BORDER | WS_DLGFRAME), WS_DLGFRAME, or WS_THICKFRAME
         * denotes a decorated Win32 window even when winemac.so draws Win32 chrome
         * inside an NSWindowStyleMaskBorderless window with hasShadow=NO. */
        if ((win32GwlStyle & (VULMET_WS_DLGFRAME | VULMET_WS_THICKFRAME)) != 0u) {
            return YES;
        }
    }
    return NO;
}

static NSRect swizzled_wineWindow_constrainFrameRect(id self, SEL _cmd, NSRect frameRect, NSScreen *screen) {
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (!g_retinaResolved || g_effectiveRetina != 0) {
        return g_origWineWindowConstrainFrameRect
            ? g_origWineWindowConstrainFrameRect(self, _cmd, frameRect, screen)
            : frameRect;
    }

    NSWindow *win = (NSWindow *)self;
    /* Only bypass clamping for macOS native Spaces fullscreen. Do NOT skip based on
     * WineWindow.isFullscreen: winemac updates that flag after setFrameAndWineFrame:,
     * so it is still YES while transitioning from borderless fullscreen back to windowed. */
    BOOL isNativeFullscreen = (([win styleMask] & NSWindowStyleMaskFullScreen) != 0);
    if (isNativeFullscreen) {
        return g_origWineWindowConstrainFrameRect
            ? g_origWineWindowConstrainFrameRect(self, _cmd, frameRect, screen)
            : frameRect;
    }

    NSScreen *targetScreen = best_screen_for_frame(win, frameRect, screen);
    if (!targetScreen) {
        return g_origWineWindowConstrainFrameRect
            ? g_origWineWindowConstrainFrameRect(self, _cmd, frameRect, screen)
            : frameRect;
    }

    BOOL isTitled = (([win styleMask] & NSWindowStyleMaskTitled) != 0);
    void *hwnd = NULL;
    SEL hwndSel = NSSelectorFromString(@"hwnd");
    if ([win respondsToSelector:hwndSel]) {
        hwnd = ((void *(*)(id, SEL))objc_msgSend)(win, hwndSel);
    }
    uint32_t gwlStyle = 0;
    BOOL hasWin32Style = lookup_hwnd_gwl_style(hwnd, &gwlStyle);
    BOOL isWindowed = vulmet_window_is_decorated_windowed(isTitled, [win hasShadow],
                                                          hasWin32Style, gwlStyle);
    NSRect contentSample = [win contentRectForFrameRect:frameRect];
    CGFloat borderW = MAX(0.0, frameRect.size.width - contentSample.size.width);
    CGFloat titleBarH = MAX(0.0, frameRect.size.height - contentSample.size.height);
    if (isWindowed && !isTitled && borderW < 1.0 && titleBarH < 1.0) {
        /* Approximate Win32 non-client frame (6px borders, 32px caption) to preserve client aspect ratio. */
        borderW = 6.0;
        titleBarH = 32.0;
    }

    NSRect clamped = vulmet_clamp_window_frame_for_logical_screen(
        frameRect, targetScreen.frame, targetScreen.visibleFrame,
        borderW, titleBarH, isWindowed, NO
    );

    BOOL changed = (fabs(clamped.origin.x - frameRect.origin.x) > 0.5 ||
                    fabs(clamped.origin.y - frameRect.origin.y) > 0.5 ||
                    fabs(clamped.size.width - frameRect.size.width) > 0.5 ||
                    fabs(clamped.size.height - frameRect.size.height) > 0.5);
    if (changed && shim_should_log_event()) {
        shim_log("constrainFrameRect(%s style=0x%08x hasStyle=%d): (%.0f,%.0f %.0fx%.0f) -> (%.0f,%.0f %.0fx%.0f) screen=(%.0f,%.0f %.0fx%.0f) vis=(%.0f,%.0f %.0fx%.0f)",
                 isWindowed ? (isTitled ? "titled" : "win32-windowed") : "borderless",
                 gwlStyle, hasWin32Style ? 1 : 0,
                 frameRect.origin.x, frameRect.origin.y, frameRect.size.width, frameRect.size.height,
                 clamped.origin.x, clamped.origin.y, clamped.size.width, clamped.size.height,
                 targetScreen.frame.origin.x, targetScreen.frame.origin.y,
                 targetScreen.frame.size.width, targetScreen.frame.size.height,
                 targetScreen.visibleFrame.origin.x, targetScreen.visibleFrame.origin.y,
                 targetScreen.visibleFrame.size.width, targetScreen.visibleFrame.size.height);
    }

    if (!isWindowed) {
        /* Borderless fullscreen must remain flush with screenFrame (above Dock/Menu Bar). */
        return clamped;
    }
    if (!isTitled) {
        /* Win32-decorated borderless NSWindow: return clamped visibleFrame rect directly. */
        return clamped;
    }
    return g_origWineWindowConstrainFrameRect
        ? g_origWineWindowConstrainFrameRect(self, _cmd, clamped, screen)
        : clamped;
}

static void try_install_hooks(void) {
    pthread_mutex_lock(&g_installLock);
    if (g_hooksInstalled) {
        pthread_mutex_unlock(&g_installLock);
        return;
    }

    Class ctrlCls = objc_getClass("WineApplicationController");
    if (!ctrlCls) {
        pthread_mutex_unlock(&g_installLock);
        return;
    }

    Method mMove = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"handleMouseMove:"));
    Method mBtn = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"handleMouseButton:"));
    Method mScroll = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"handleScrollWheel:"));
    Method mSetPos = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"setCursorPosition:"));
    Method mStartClip = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"startClippingCursor:"));
    Method mStopClip = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"stopClippingCursor"));
    Method mMouseLoc = class_getClassMethod([NSEvent class], @selector(mouseLocation));
    Method mSendDisplays = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"sendDisplaysChanged:"));
    Method mSharedCtrl = class_getClassMethod(ctrlCls, NSSelectorFromString(@"sharedController"));
    Method mReconfig = class_getInstanceMethod(ctrlCls, NSSelectorFromString(@"cgDisplay:wasReconfiguredWithFlags:"));

    if (mMove) {
        g_origHandleMouseMove = (void (*)(id, SEL, NSEvent *))method_setImplementation(mMove, (IMP)swizzled_handleMouseMove);
    }
    if (mBtn) {
        g_origHandleMouseButton = (void (*)(id, SEL, NSEvent *))method_setImplementation(mBtn, (IMP)swizzled_handleMouseButton);
    }
    if (mScroll) {
        g_origHandleScrollWheel = (void (*)(id, SEL, NSEvent *))method_setImplementation(mScroll, (IMP)swizzled_handleScrollWheel);
    }
    if (mSetPos) {
        g_origSetCursorPosition = (BOOL (*)(id, SEL, CGPoint))method_setImplementation(mSetPos, (IMP)swizzled_setCursorPosition);
    }
    if (mStartClip) {
        g_origStartClippingCursor = (BOOL (*)(id, SEL, CGRect))method_setImplementation(mStartClip, (IMP)swizzled_startClippingCursor);
    }
    if (mStopClip) {
        g_origStopClippingCursor = (BOOL (*)(id, SEL))method_setImplementation(mStopClip, (IMP)swizzled_stopClippingCursor);
    }
    if (mMouseLoc) {
        g_origMouseLocation = (NSPoint (*)(id, SEL))method_setImplementation(mMouseLoc, (IMP)swizzled_mouseLocation);
    }
    if (mSendDisplays) {
        g_origSendDisplaysChanged = (void (*)(id, SEL, BOOL))method_setImplementation(mSendDisplays, (IMP)swizzled_sendDisplaysChanged);
    }
    if (mSharedCtrl) {
        g_origSharedController = (id (*)(id, SEL))method_setImplementation(mSharedCtrl, (IMP)swizzled_sharedController);
    }
    if (mReconfig) {
        g_origCgDisplayWasReconfigured = (void (*)(id, SEL, CGDirectDisplayID, CGDisplayChangeSummaryFlags))method_setImplementation(
            mReconfig, (IMP)swizzled_cgDisplayWasReconfigured);
    }

    Class metalViewCls = objc_getClass("WineMetalView");
    if (metalViewCls) {
        Method mMakeLayer = class_getInstanceMethod(metalViewCls, NSSelectorFromString(@"makeBackingLayer"));
        if (mMakeLayer) {
            g_origMetalViewMakeBackingLayer = (CALayer *(*)(id, SEL))method_setImplementation(
                mMakeLayer, (IMP)swizzled_metalView_makeBackingLayer);
        }
        SEL inheritSel = NSSelectorFromString(@"layer:shouldInheritContentsScale:fromWindow:");
        Method mInherit = class_getInstanceMethod(metalViewCls, inheritSel);
        if (mInherit) {
            g_origMetalViewShouldInheritScale = (BOOL (*)(id, SEL, CALayer *, CGFloat, NSWindow *))method_setImplementation(
                mInherit, (IMP)swizzled_metalView_shouldInheritContentsScale);
        } else {
            class_addMethod(metalViewCls, inheritSel, (IMP)swizzled_metalView_shouldInheritContentsScale, "B@:@d@");
        }
    }

    Class wineWindowCls = objc_getClass("WineWindow");
    if (wineWindowCls) {
        Method mConstrain = class_getInstanceMethod(wineWindowCls, @selector(constrainFrameRect:toScreen:));
        if (mConstrain) {
            g_origWineWindowConstrainFrameRect = (NSRect (*)(id, SEL, NSRect, NSScreen *))method_setImplementation(
                mConstrain, (IMP)swizzled_wineWindow_constrainFrameRect);
        }
    }

    g_hooksInstalled = (g_origHandleMouseMove != NULL);
    shim_log("installed winemac.drv hooks: move=%p btn=%p scroll=%p setPos=%p startClip=%p stopClip=%p mouseLoc=%p displays=%p shared=%p reconfig=%p metal=%p constrain=%p",
             (void *)g_origHandleMouseMove, (void *)g_origHandleMouseButton,
             (void *)g_origHandleScrollWheel, (void *)g_origSetCursorPosition,
             (void *)g_origStartClippingCursor, (void *)g_origStopClippingCursor,
             (void *)g_origMouseLocation, (void *)g_origSendDisplaysChanged,
             (void *)g_origSharedController, (void *)g_origCgDisplayWasReconfigured,
             (void *)g_origMetalViewMakeBackingLayer, (void *)g_origWineWindowConstrainFrameRect);
    pthread_mutex_unlock(&g_installLock);
}

/* ============================================================================
 * Per-Process AppDefaults\<exe>\Mac Driver\RetinaMode & Display Cache Scaling
 * ============================================================================ */

typedef struct {
    uint16_t Length;
    uint16_t MaximumLength;
    uint32_t _pad;
    uint16_t *Buffer;
} vulmet_unicode_string_t;

typedef struct {
    uint32_t Length;
    uint32_t _pad;
    void *RootDirectory;
    vulmet_unicode_string_t *ObjectName;
    uint32_t Attributes;
    uint32_t _pad2;
    void *SecurityDescriptor;
    void *SecurityQualityOfService;
} vulmet_object_attributes_t;

typedef struct {
    uint32_t TitleIndex;
    uint32_t Type;
    uint32_t DataLength;
    uint8_t Data[1];
} vulmet_kv_partial_t;

typedef int32_t (*nt_open_key_ex_fn)(void **key_handle, uint32_t access,
                                     const vulmet_object_attributes_t *attr, uint32_t options);
typedef int32_t (*nt_create_key_fn)(void **key_handle, uint32_t access,
                                    const vulmet_object_attributes_t *attr, uint32_t title_index,
                                    const vulmet_unicode_string_t *class_name, uint32_t create_options,
                                    uint32_t *disposition);
typedef int32_t (*nt_query_value_key_fn)(void *key_handle, const vulmet_unicode_string_t *value_name,
                                         uint32_t info_class, void *info, uint32_t length,
                                         uint32_t *result_length);
typedef int32_t (*nt_set_value_key_fn)(void *key_handle, const vulmet_unicode_string_t *value_name,
                                       uint32_t title_index, uint32_t type,
                                       const void *data, uint32_t data_size);
typedef uint32_t (*wine_server_call_fn)(void *req_ptr);
typedef uintptr_t (*ntuser_call_hwnd_param_fn)(void *hwnd, intptr_t param, uint32_t code);
typedef int32_t (*nt_close_fn)(void *handle);
typedef void *(*rtl_get_current_peb_fn)(void);

#define VULMET_STATUS_SUCCESS ((int32_t)0)
#define VULMET_STATUS_BUFFER_OVERFLOW ((int32_t)0x80000005u)
#define VULMET_STATUS_OBJECT_NAME_NOT_FOUND ((int32_t)0xC0000034u)
#define VULMET_WINE_REQ_SET_WINSTATION_MONITORS 0xafu
#define VULMET_NTUSER_GET_WINDOW_LONG 10u
#define VULMET_GWL_STYLE ((intptr_t)-16)
#define VULMET_KEY_VALUE_PARTIAL_INFO 2u
#define VULMET_REG_SZ 1u
#define VULMET_REG_BINARY 3u
#define VULMET_REG_DWORD 4u
#define VULMET_KEY_READ 0x02000000u
#define VULMET_DEVMODEW_SIZE 220u
#define VULMET_DEVMODEW_OFF_DMSIZE 0x44u
#define VULMET_DEVMODEW_OFF_POS_X 0x4cu
#define VULMET_DEVMODEW_OFF_POS_Y 0x50u
#define VULMET_DEVMODEW_OFF_WIDTH 0xacu
#define VULMET_DEVMODEW_OFF_HEIGHT 0xb0u
/* Wine stores Current/Physical/Registry as a compact 116-byte slice starting at dmFields (+0x48). */
#define VULMET_COMPACT_DEVMODEW_SIZE 0x74u
#define VULMET_COMPACT_DEVMODEW_OFF_POS_X 0x04u
#define VULMET_COMPACT_DEVMODEW_OFF_POS_Y 0x08u
#define VULMET_COMPACT_DEVMODEW_OFF_WIDTH 0x64u
#define VULMET_COMPACT_DEVMODEW_OFF_HEIGHT 0x68u

static pthread_mutex_t g_retinaLock = PTHREAD_MUTEX_INITIALIZER;
static nt_open_key_ex_fn g_origNtOpenKeyEx = NULL;
static nt_create_key_fn g_origNtCreateKey = NULL;
static nt_query_value_key_fn g_origNtQueryValueKey = NULL;
static nt_set_value_key_fn g_origNtSetValueKey = NULL;
static wine_server_call_fn g_origWineServerCall = NULL;
static ntuser_call_hwnd_param_fn g_origNtUserCallHwndParam = NULL;
static nt_close_fn g_origWinemacNtClose = NULL;
static nt_close_fn g_ntClose = NULL;
static rtl_get_current_peb_fn g_rtlGetCurrentPeb = NULL;

static BOOL g_winemacRebound = NO;
static BOOL g_win32uRebound = NO;

/* Live HiDPI mode snapshot attached to an open Initial Display Mode key handle when
 * the volatile registry entry holds a stale 1x or mismatched mode after a dynamic switch. */
typedef struct {
    BOOL valid;
    void *keyHandle;
    uint32_t unitNumber;
    uint32_t width;
    uint32_t height;
    uint32_t pixelWidth;
    uint32_t pixelHeight;
    uint32_t ioFlags;
    uint32_t refreshRateTimes100;
    uint16_t pixelEncoding[64];
    size_t pixelEncodingChars;
} vulmet_initial_mode_override_t;

#define VULMET_INITIAL_MODE_SLOTS 16u
static vulmet_initial_mode_override_t g_initialModeSlots[VULMET_INITIAL_MODE_SLOTS];
static unsigned int g_initialModeNextSlot = 0;

static void *g_macdrvAppKey = NULL;
static char g_macdrvAppExe[260] = {0};
static void *g_hkcuRootHandle = NULL;

#define VULMET_RCWORK_RING_SIZE 32
static void *g_rcworkHandles[VULMET_RCWORK_RING_SIZE];
static unsigned int g_rcworkNextSlot = 0;

#define VULMET_HWND_STYLE_CACHE_SIZE 64
typedef struct {
    void *hwnd;
    uint32_t style;
} vulmet_hwnd_style_entry_t;

static pthread_mutex_t g_hwndStyleLock = PTHREAD_MUTEX_INITIALIZER;
static vulmet_hwnd_style_entry_t g_hwndStyles[VULMET_HWND_STYLE_CACHE_SIZE];
static unsigned int g_hwndStyleNextSlot = 0;

static void record_hwnd_gwl_style(void *hwnd, uint32_t style) {
    if (!hwnd) return;
    pthread_mutex_lock(&g_hwndStyleLock);
    for (unsigned int i = 0; i < VULMET_HWND_STYLE_CACHE_SIZE; i++) {
        if (g_hwndStyles[i].hwnd == hwnd) {
            g_hwndStyles[i].style = style;
            pthread_mutex_unlock(&g_hwndStyleLock);
            return;
        }
    }
    unsigned int slot = g_hwndStyleNextSlot++ % VULMET_HWND_STYLE_CACHE_SIZE;
    g_hwndStyles[slot].hwnd = hwnd;
    g_hwndStyles[slot].style = style;
    pthread_mutex_unlock(&g_hwndStyleLock);
}

static BOOL lookup_hwnd_gwl_style(void *hwnd, uint32_t *styleOut) {
    if (!hwnd || !styleOut) return NO;
    pthread_mutex_lock(&g_hwndStyleLock);
    for (unsigned int i = 0; i < VULMET_HWND_STYLE_CACHE_SIZE; i++) {
        if (g_hwndStyles[i].hwnd == hwnd) {
            *styleOut = g_hwndStyles[i].style;
            pthread_mutex_unlock(&g_hwndStyleLock);
            return YES;
        }
    }
    pthread_mutex_unlock(&g_hwndStyleLock);
    return NO;
}

static BOOL g_explorerPublishedRetina = NO;
/* Effective LogPixels most recently delivered to win32u.so in this process (atomic).
 * Used to reconcile stale 1x display-cache "Dpi"=96 after a mid-session 1x -> 2x switch. */
static uint32_t g_processEffectiveLogPixels = 0;

static BOOL is_logical_scale_override_active(void) {
    return g_retinaResolved && g_retinaOverrideActive && g_containerRetina == 1 && g_effectiveRetina == 0;
}

static BOOL utf16_equals_ascii_ci(const uint16_t *w, size_t wlen, const char *ascii) {
    if (!w || !ascii) return NO;
    size_t alen = strlen(ascii);
    if (wlen != alen) return NO;
    for (size_t i = 0; i < alen; i++) {
        uint16_t wc = w[i];
        if (wc > 0x7f) return NO;
        if (tolower((unsigned char)wc) != tolower((unsigned char)ascii[i])) return NO;
    }
    return YES;
}

static BOOL utf16_ends_with_ascii_ci(const uint16_t *w, size_t wlen, const char *suffix) {
    if (!w || !suffix) return NO;
    size_t slen = strlen(suffix);
    if (wlen < slen) return NO;
    return utf16_equals_ascii_ci(w + (wlen - slen), slen, suffix);
}

static BOOL utf16_contains_ascii_ci(const uint16_t *w, size_t wlen, const char *needle) {
    if (!w || !needle) return NO;
    size_t nlen = strlen(needle);
    if (nlen == 0 || wlen < nlen) return NO;
    for (size_t i = 0; i + nlen <= wlen; i++) {
        if (utf16_equals_ascii_ci(w + i, nlen, needle)) return YES;
    }
    return NO;
}

static BOOL parse_retina_bool_utf16(const uint16_t *w, size_t wlen, int *outVal) {
    if (!w || wlen == 0 || !outVal) return NO;
    uint16_t c = w[0];
    if (c == 'Y' || c == 'y' || c == 'T' || c == 't' || c == '1') {
        *outVal = 1;
        return YES;
    }
    if (c == 'N' || c == 'n' || c == 'F' || c == 'f' || c == '0') {
        *outVal = 0;
        return YES;
    }
    return NO;
}

#define VULMET_MAX_DISPLAYS 16u

typedef struct {
    int32_t logicalX;
    int32_t logicalY;
    uint32_t logicalW;
    uint32_t logicalH;
    uint32_t pixelW;
    uint32_t pixelH;
    double scaleX;
    double scaleY;
    BOOL isHiDPI;
} vulmet_display_info_t;

/* Returns YES strictly when a CGDisplayMode has a higher pixel backing density than its
 * logical point dimensions (true HiDPI / Retina). 1x modes (pixel <= logical) and
 * invalid/zero dimensions return NO so they are never treated as 2x Retina. */
__attribute__((visibility("default")))
BOOL vulmet_display_mode_is_hidpi(uint32_t logicalW, uint32_t logicalH,
                                  uint32_t pixelW, uint32_t pixelH) {
    if (logicalW == 0u || logicalH == 0u || pixelW == 0u || pixelH == 0u) {
        return NO;
    }
    return (pixelW > logicalW || pixelH > logicalH) ? YES : NO;
}

/* Parses the hex CGDisplayUnitNumber suffix from Wine's volatile registry path:
 * "...\Initial Display Mode\Display 0x<hex>" (case-insensitive, 1..8 hex digits). */
__attribute__((visibility("default")))
BOOL vulmet_parse_initial_display_mode_unit(const uint16_t *wbuf, size_t wlen,
                                            uint32_t *unitOut) {
    if (!wbuf || wlen == 0 || !unitOut) return NO;
    static const char kMarker[] = "Initial Display Mode\\Display 0x";
    const size_t mlen = sizeof(kMarker) - 1;
    if (wlen <= mlen) return NO;

    size_t matchPos = (size_t)-1;
    for (size_t i = 0; i + mlen < wlen; i++) {
        /* Require path boundary before "Initial Display Mode" (either start of string or '\'). */
        if (i > 0 && wbuf[i - 1] != (uint16_t)'\\') continue;
        BOOL ok = YES;
        for (size_t j = 0; j < mlen; j++) {
            uint16_t c = wbuf[i + j];
            if (c >= 128 || tolower((unsigned char)c) != tolower((unsigned char)kMarker[j])) {
                ok = NO;
                break;
            }
        }
        if (ok) {
            matchPos = i + mlen;
            break;
        }
    }
    if (matchPos == (size_t)-1) return NO;

    size_t hexLen = wlen - matchPos;
    if (hexLen == 0 || hexLen > 8) return NO;

    uint32_t parsed = 0;
    for (size_t k = 0; k < hexLen; k++) {
        uint16_t c = wbuf[matchPos + k];
        uint32_t digit = 0;
        if (c >= '0' && c <= '9') {
            digit = (uint32_t)(c - '0');
        } else if (c >= 'a' && c <= 'f') {
            digit = 10u + (uint32_t)(c - 'a');
        } else if (c >= 'A' && c <= 'F') {
            digit = 10u + (uint32_t)(c - 'A');
        } else {
            return NO;
        }
        parsed = (parsed << 4) | digit;
    }
    *unitOut = parsed;
    return YES;
}

/* Pure decision policy for winemac.so's Initial Display Mode descriptor lookup:
 * - Invalid/zero live geometry -> PASSTHROUGH (fail safe, never hide valid state).
 * - Live mode is 1x non-HiDPI -> SUPPRESS so winemac.so treats no mode on this display
 *   as a 2x Retina initial mode, preventing 1920x1080 -> 3840x2160 hijacking.
 * - Live mode is true HiDPI and stored registry matches live -> PASSTHROUGH untouched.
 * - Live mode is true HiDPI but stored registry is 1x or stale (after dynamic switch)
 *   -> SYNTHESIZE_LIVE so winemac.so adopts the current HiDPI mode without restarting wineserver. */
__attribute__((visibility("default")))
int vulmet_decide_initial_display_mode_action(uint32_t liveLogicalW, uint32_t liveLogicalH,
                                              uint32_t livePixelW, uint32_t livePixelH,
                                              BOOL hasStored,
                                              uint32_t storedLogicalW, uint32_t storedLogicalH,
                                              uint32_t storedPixelW, uint32_t storedPixelH) {
    if (liveLogicalW == 0u || liveLogicalH == 0u || livePixelW == 0u || livePixelH == 0u) {
        return VULMET_INIT_MODE_PASSTHROUGH;
    }
    if (!vulmet_display_mode_is_hidpi(liveLogicalW, liveLogicalH, livePixelW, livePixelH)) {
        return VULMET_INIT_MODE_SUPPRESS;
    }
    if (hasStored &&
        vulmet_display_mode_is_hidpi(storedLogicalW, storedLogicalH, storedPixelW, storedPixelH) &&
        storedLogicalW == liveLogicalW && storedLogicalH == liveLogicalH &&
        storedPixelW == livePixelW && storedPixelH == livePixelH) {
        return VULMET_INIT_MODE_PASSTHROUGH;
    }
    return VULMET_INIT_MODE_SYNTHESIZE_LIVE;
}

/* Encodes a REG_DWORD KEY_VALUE_PARTIAL_INFORMATION payload following NT semantics:
 * header (12 bytes) + 4-byte DWORD = 16 bytes; returns STATUS_BUFFER_OVERFLOW if short. */
__attribute__((visibility("default")))
int32_t vulmet_write_partial_reg_dword(void *info, uint32_t length, uint32_t value,
                                       uint32_t *resultLength) {
    const uint32_t needed = 12u + 4u;
    if (resultLength) *resultLength = needed;
    if (!info || length < needed) {
        return VULMET_STATUS_BUFFER_OVERFLOW;
    }
    vulmet_kv_partial_t *kv = (vulmet_kv_partial_t *)info;
    kv->TitleIndex = 0;
    kv->Type = VULMET_REG_DWORD;
    kv->DataLength = 4u;
    memcpy(kv->Data, &value, 4u);
    return VULMET_STATUS_SUCCESS;
}

/* Encodes a NUL-terminated UTF-16LE REG_SZ KEY_VALUE_PARTIAL_INFORMATION payload. */
__attribute__((visibility("default")))
int32_t vulmet_write_partial_reg_sz_utf16(void *info, uint32_t length,
                                          const uint16_t *utf16, size_t charCount,
                                          uint32_t *resultLength) {
    uint32_t dataBytes = (uint32_t)((charCount + 1u) * 2u);
    uint32_t needed = 12u + dataBytes;
    if (resultLength) *resultLength = needed;
    if (!info || length < needed) {
        return VULMET_STATUS_BUFFER_OVERFLOW;
    }
    vulmet_kv_partial_t *kv = (vulmet_kv_partial_t *)info;
    kv->TitleIndex = 0;
    kv->Type = VULMET_REG_SZ;
    kv->DataLength = dataBytes;
    if (charCount > 0 && utf16) {
        memcpy(kv->Data, utf16, charCount * 2u);
    }
    uint16_t nul = 0;
    memcpy(kv->Data + charCount * 2u, &nul, 2u);
    return VULMET_STATUS_SUCCESS;
}

static BOOL snapshot_live_display_mode(CGDirectDisplayID displayID,
                                       vulmet_initial_mode_override_t *outSnap) {
    if (!outSnap) return NO;
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(displayID);
    if (!mode) return NO;

    memset(outSnap, 0, sizeof(*outSnap));
    outSnap->unitNumber = CGDisplayUnitNumber(displayID);
    outSnap->width = (uint32_t)CGDisplayModeGetWidth(mode);
    outSnap->height = (uint32_t)CGDisplayModeGetHeight(mode);
    outSnap->pixelWidth = (uint32_t)CGDisplayModeGetPixelWidth(mode);
    outSnap->pixelHeight = (uint32_t)CGDisplayModeGetPixelHeight(mode);
    outSnap->ioFlags = CGDisplayModeGetIOFlags(mode);
    /* Match winemac.so _init_original_display_mode: store refresh * 100 (0 stays 0, which
     * _create_original_display_mode_descriptor and _display_mode_matches_descriptor map to 60.0). */
    double hz = CGDisplayModeGetRefreshRate(mode);
    outSnap->refreshRateTimes100 = (hz > 0.0) ? (uint32_t)llround(hz * 100.0) : 0u;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CFStringRef enc = CGDisplayModeCopyPixelEncoding(mode);
#pragma clang diagnostic pop
    if (enc) {
        CFIndex clen = CFStringGetLength(enc);
        if (clen > 0) {
            size_t copyLen = (size_t)clen;
            if (copyLen >= 63u) copyLen = 63u;
            CFStringGetCharacters(enc, CFRangeMake(0, (CFIndex)copyLen), outSnap->pixelEncoding);
            outSnap->pixelEncoding[copyLen] = 0;
            outSnap->pixelEncodingChars = copyLen;
        }
        CFRelease(enc);
    }
    CGDisplayModeRelease(mode);
    return (outSnap->width > 0u && outSnap->height > 0u &&
            outSnap->pixelWidth > 0u && outSnap->pixelHeight > 0u);
}

/* Thread-safe CoreGraphics probe for whether the current main display is HiDPI (>1x).
 * Returns NO if the live display mode cannot be queried so callers can fail safe. */
static BOOL query_main_display_is_hidpi(BOOL *isHiDPIOut) {
    if (!isHiDPIOut) return NO;
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(CGMainDisplayID());
    if (!mode) return NO;
    uint32_t lw = (uint32_t)CGDisplayModeGetWidth(mode);
    uint32_t lh = (uint32_t)CGDisplayModeGetHeight(mode);
    uint32_t pw = (uint32_t)CGDisplayModeGetPixelWidth(mode);
    uint32_t ph = (uint32_t)CGDisplayModeGetPixelHeight(mode);
    CGDisplayModeRelease(mode);
    if (lw == 0u || lh == 0u || pw == 0u || ph == 0u) {
        return NO;
    }
    *isHiDPIOut = vulmet_display_mode_is_hidpi(lw, lh, pw, ph);
    return YES;
}

static BOOL find_display_id_for_unit(uint32_t unitNumber, CGDirectDisplayID *displayOut) {
    if (!displayOut) return NO;
    CGDirectDisplayID ids[VULMET_MAX_DISPLAYS];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(VULMET_MAX_DISPLAYS, ids, &count) == kCGErrorSuccess && count > 0) {
        CGDirectDisplayID mirrorFallback = kCGNullDirectDisplay;
        for (uint32_t i = 0; i < count; i++) {
            if (CGDisplayUnitNumber(ids[i]) == unitNumber) {
                if (CGDisplayMirrorsDisplay(ids[i]) == kCGNullDirectDisplay) {
                    *displayOut = ids[i];
                    return YES;
                }
                if (mirrorFallback == kCGNullDirectDisplay) {
                    mirrorFallback = ids[i];
                }
            }
        }
        if (mirrorFallback != kCGNullDirectDisplay) {
            *displayOut = mirrorFallback;
            return YES;
        }
    }
    CGDirectDisplayID mainID = CGMainDisplayID();
    if (mainID != kCGNullDirectDisplay && CGDisplayUnitNumber(mainID) == unitNumber) {
        *displayOut = mainID;
        return YES;
    }
    return NO;
}

static void sync_cocoa_retina_mode_for_main_display(id controller, const char *reason) {
    if (!controller) return;
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    /* Only adjust winemac.so's Cocoa _retina_on when RetinaMode="Y" is effective.
     * Processes explicitly overriding RetinaMode="N" keep _retina_on=0 untouched. */
    if (!g_retinaResolved || g_effectiveRetina != 1) {
        return;
    }
    vulmet_initial_mode_override_t snap;
    if (!snapshot_live_display_mode(CGMainDisplayID(), &snap)) {
        return;
    }
    BOOL mainIsHiDPI = vulmet_display_mode_is_hidpi(snap.width, snap.height,
                                                    snap.pixelWidth, snap.pixelHeight);
    SEL setRetinaSel = NSSelectorFromString(@"setRetinaMode:");
    if ([controller respondsToSelector:setRetinaSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, setRetinaSel, mainIsHiDPI);
        if (shim_should_log_event()) {
            shim_log("synced WineApplicationController setRetinaMode:%s on %s (main %ux%u logical / %ux%u pixel)",
                     mainIsHiDPI ? "YES" : "NO", reason ? reason : "unknown",
                     snap.width, snap.height, snap.pixelWidth, snap.pixelHeight);
        }
    }
}

static void record_initial_mode_override(void *keyHandle, const vulmet_initial_mode_override_t *snap) {
    if (!keyHandle || !snap) return;
    pthread_mutex_lock(&g_retinaLock);
    for (unsigned int i = 0; i < VULMET_INITIAL_MODE_SLOTS; i++) {
        if (g_initialModeSlots[i].valid && g_initialModeSlots[i].keyHandle == keyHandle) {
            g_initialModeSlots[i] = *snap;
            g_initialModeSlots[i].valid = YES;
            g_initialModeSlots[i].keyHandle = keyHandle;
            pthread_mutex_unlock(&g_retinaLock);
            return;
        }
    }
    unsigned int slot = g_initialModeNextSlot % VULMET_INITIAL_MODE_SLOTS;
    g_initialModeNextSlot++;
    g_initialModeSlots[slot] = *snap;
    g_initialModeSlots[slot].valid = YES;
    g_initialModeSlots[slot].keyHandle = keyHandle;
    pthread_mutex_unlock(&g_retinaLock);
}

static BOOL lookup_initial_mode_override(void *keyHandle, vulmet_initial_mode_override_t *outSnap) {
    if (!keyHandle || !outSnap) return NO;
    BOOL found = NO;
    pthread_mutex_lock(&g_retinaLock);
    for (unsigned int i = 0; i < VULMET_INITIAL_MODE_SLOTS; i++) {
        if (g_initialModeSlots[i].valid && g_initialModeSlots[i].keyHandle == keyHandle) {
            *outSnap = g_initialModeSlots[i];
            found = YES;
            break;
        }
    }
    pthread_mutex_unlock(&g_retinaLock);
    return found;
}

static void clear_initial_mode_override(void *keyHandle) {
    if (!keyHandle) return;
    pthread_mutex_lock(&g_retinaLock);
    for (unsigned int i = 0; i < VULMET_INITIAL_MODE_SLOTS; i++) {
        if (g_initialModeSlots[i].valid && g_initialModeSlots[i].keyHandle == keyHandle) {
            g_initialModeSlots[i].valid = NO;
            g_initialModeSlots[i].keyHandle = NULL;
        }
    }
    pthread_mutex_unlock(&g_retinaLock);
}

static BOOL query_dword_value_from_key(void *keyHandle, const char *asciiName, uint32_t *outVal) {
    if (!keyHandle || !asciiName || !outVal || !g_origNtQueryValueKey) return NO;
    size_t slen = strlen(asciiName);
    if (slen == 0 || slen >= 63) return NO;
    uint16_t nameW[64];
    for (size_t i = 0; i <= slen; i++) nameW[i] = (uint16_t)(unsigned char)asciiName[i];
    vulmet_unicode_string_t ustr = {
        .Length = (uint16_t)(slen * 2u),
        .MaximumLength = (uint16_t)((slen + 1u) * 2u),
        ._pad = 0,
        .Buffer = nameW
    };
    uint8_t buf[64];
    uint32_t resLen = 0;
    int32_t st = g_origNtQueryValueKey(keyHandle, &ustr, VULMET_KEY_VALUE_PARTIAL_INFO,
                                       buf, sizeof(buf), &resLen);
    if (st != VULMET_STATUS_SUCCESS || resLen < 16u) return NO;
    const vulmet_kv_partial_t *kv = (const vulmet_kv_partial_t *)buf;
    if (kv->Type != VULMET_REG_DWORD || kv->DataLength < 4u) return NO;
    memcpy(outVal, kv->Data, 4u);
    return YES;
}

static uint32_t query_active_displays(vulmet_display_info_t *outList, uint32_t maxCount) {
    if (!outList || maxCount == 0) return 0;
    CGDirectDisplayID ids[VULMET_MAX_DISPLAYS];
    uint32_t cap = maxCount < VULMET_MAX_DISPLAYS ? maxCount : VULMET_MAX_DISPLAYS;
    uint32_t count = 0;
    if (CGGetActiveDisplayList(cap, ids, &count) != kCGErrorSuccess || count == 0) {
        ids[0] = CGMainDisplayID();
        count = 1;
    }
    uint32_t written = 0;
    for (uint32_t i = 0; i < count && written < cap; i++) {
        CGRect bounds = CGDisplayBounds(ids[i]);
        if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) continue;
        uint32_t lw = (uint32_t)llround(bounds.size.width);
        uint32_t lh = (uint32_t)llround(bounds.size.height);
        uint32_t pw = lw;
        uint32_t ph = lh;
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(ids[i]);
        if (mode) {
            size_t mpw = CGDisplayModeGetPixelWidth(mode);
            size_t mph = CGDisplayModeGetPixelHeight(mode);
            if (mpw > 0 && mph > 0) {
                pw = (uint32_t)mpw;
                ph = (uint32_t)mph;
            }
            CGDisplayModeRelease(mode);
        }
        double sx = (lw > 0) ? ((double)pw / (double)lw) : 1.0;
        double sy = (lh > 0) ? ((double)ph / (double)lh) : 1.0;
        outList[written].logicalX = (int32_t)llround(bounds.origin.x);
        outList[written].logicalY = (int32_t)llround(bounds.origin.y);
        outList[written].logicalW = lw;
        outList[written].logicalH = lh;
        outList[written].pixelW = pw;
        outList[written].pixelH = ph;
        outList[written].scaleX = sx;
        outList[written].scaleY = sy;
        outList[written].isHiDPI = (sx > 1.05 && sy > 1.05);
        written++;
    }
    return written;
}

static const vulmet_display_info_t *match_hidpi_display_for_dims(const vulmet_display_info_t *displays,
                                                                 uint32_t count,
                                                                 int32_t posX, int32_t posY,
                                                                 uint32_t w, uint32_t h) {
    const vulmet_display_info_t *primaryHiDPI = NULL;
    const vulmet_display_info_t *dimMatch = NULL;
    for (uint32_t i = 0; i < count; i++) {
        const vulmet_display_info_t *d = &displays[i];
        if (!d->isHiDPI) continue;
        if (!primaryHiDPI) primaryHiDPI = d;
        int32_t physX = (int32_t)llround((double)d->logicalX * d->scaleX);
        int32_t physY = (int32_t)llround((double)d->logicalY * d->scaleY);
        BOOL posMatches = (abs(posX - physX) <= 8 && abs(posY - physY) <= 8) ||
                          (abs(posX - d->logicalX) <= 8 && abs(posY - d->logicalY) <= 8);
        BOOL physSizeMatches = (w + 4u >= d->pixelW && w <= d->pixelW + 4u &&
                                h + 4u >= d->pixelH && h <= d->pixelH + 4u);
        if (posMatches && physSizeMatches) return d;
        if (!dimMatch && physSizeMatches) dimMatch = d;
    }
    if (dimMatch) return dimMatch;
    /* Check if posX/posY sits inside a specific HiDPI display's physical rect. */
    for (uint32_t i = 0; i < count; i++) {
        const vulmet_display_info_t *d = &displays[i];
        if (!d->isHiDPI) continue;
        int32_t physX = (int32_t)llround((double)d->logicalX * d->scaleX);
        int32_t physY = (int32_t)llround((double)d->logicalY * d->scaleY);
        if (posX >= physX - 8 && posX < physX + (int32_t)d->pixelW + 8 &&
            posY >= physY - 8 && posY < physY + (int32_t)d->pixelH + 8) {
            return d;
        }
    }
    return primaryHiDPI;
}

static BOOL extract_current_exe_basename(uint16_t *outBuf, size_t outCap, size_t *outLen) {
    if (!outBuf || outCap < 2 || !outLen) return NO;
    if (!g_rtlGetCurrentPeb) {
        g_rtlGetCurrentPeb = (rtl_get_current_peb_fn)dlsym(RTLD_DEFAULT, "RtlGetCurrentPeb");
    }
    if (!g_rtlGetCurrentPeb) return NO;
    uint8_t *peb = (uint8_t *)g_rtlGetCurrentPeb();
    if (!peb) return NO;
    /* Match winemac.so _macdrv_init: peb->ProcessParameters (+0x20)->ImagePathName.Buffer (+0x68). */
    uint8_t *params = *(uint8_t **)(peb + 0x20);
    if (!params) return NO;
    const uint16_t *imgPath = *(const uint16_t **)(params + 0x68);
    if (!imgPath) return NO;

    const uint16_t *base = imgPath;
    for (const uint16_t *p = imgPath; *p != 0; p++) {
        if (*p == '/' || *p == '\\') {
            base = p + 1;
        }
    }
    size_t len = 0;
    while (base[len] != 0 && len + 1 < outCap) {
        outBuf[len] = base[len];
        len++;
    }
    outBuf[len] = 0;
    *outLen = len;
    return len > 0;
}

static BOOL query_retina_value_from_key(void *keyHandle, int *outRetina) {
    if (!keyHandle || !outRetina || !g_origNtQueryValueKey) return NO;
    static uint16_t kRetinaModeW[] = {'R','e','t','i','n','a','M','o','d','e',0};
    vulmet_unicode_string_t name = {
        .Length = 20,
        .MaximumLength = 22,
        ._pad = 0,
        .Buffer = kRetinaModeW
    };
    uint8_t buf[256];
    uint32_t resLen = 0;
    int32_t st = g_origNtQueryValueKey(keyHandle, &name, VULMET_KEY_VALUE_PARTIAL_INFO,
                                       buf, sizeof(buf), &resLen);
    if (st != VULMET_STATUS_SUCCESS || resLen <= 12) return NO;
    const vulmet_kv_partial_t *kv = (const vulmet_kv_partial_t *)buf;
    if (kv->DataLength < 2) return NO;
    return parse_retina_bool_utf16((const uint16_t *)kv->Data, kv->DataLength / 2, outRetina);
}

static void resolve_retina_from_hkcu_if_needed(void) {
    if (g_retinaResolved) return;
    if (!g_hkcuRootHandle || !g_origNtOpenKeyEx || !g_origNtQueryValueKey) return;
    if (!g_ntClose) {
        g_ntClose = (nt_close_fn)dlsym(RTLD_DEFAULT, "NtClose");
    }

    uint16_t exeW[260];
    size_t exeLen = 0;
    BOOL hasExe = extract_current_exe_basename(exeW, 260, &exeLen);

    /* Query global HKCU\Software\Wine\Mac Driver\RetinaMode */
    int containerVal = 0;
    {
        const char *globalSub = "Software\\Wine\\Mac Driver";
        uint16_t subW[64];
        size_t slen = strlen(globalSub);
        for (size_t i = 0; i <= slen; i++) subW[i] = (uint16_t)(unsigned char)globalSub[i];
        vulmet_unicode_string_t ustr = { (uint16_t)(slen * 2), (uint16_t)((slen + 1) * 2), 0, subW };
        vulmet_object_attributes_t oa;
        memset(&oa, 0, sizeof(oa));
        oa.Length = sizeof(oa);
        oa.RootDirectory = g_hkcuRootHandle;
        oa.ObjectName = &ustr;
        void *hGlobal = NULL;
        if (g_origNtOpenKeyEx(&hGlobal, VULMET_KEY_READ, &oa, 0) == VULMET_STATUS_SUCCESS && hGlobal) {
            (void)query_retina_value_from_key(hGlobal, &containerVal);
            if (g_ntClose) g_ntClose(hGlobal);
        }
    }

    int effectiveVal = containerVal;
    BOOL overrideActive = NO;
    if (hasExe) {
        const char *prefix = "Software\\Wine\\AppDefaults\\";
        const char *suffix = "\\Mac Driver";
        size_t plen = strlen(prefix);
        size_t sfxlen = strlen(suffix);
        if (plen + exeLen + sfxlen + 1 < 512) {
            uint16_t appSubW[512];
            size_t pos = 0;
            for (size_t i = 0; i < plen; i++) appSubW[pos++] = (uint16_t)(unsigned char)prefix[i];
            for (size_t i = 0; i < exeLen; i++) appSubW[pos++] = exeW[i];
            for (size_t i = 0; i < sfxlen; i++) appSubW[pos++] = (uint16_t)(unsigned char)suffix[i];
            appSubW[pos] = 0;
            vulmet_unicode_string_t ustr = { (uint16_t)(pos * 2), (uint16_t)((pos + 1) * 2), 0, appSubW };
            vulmet_object_attributes_t oa;
            memset(&oa, 0, sizeof(oa));
            oa.Length = sizeof(oa);
            oa.RootDirectory = g_hkcuRootHandle;
            oa.ObjectName = &ustr;
            void *hApp = NULL;
            if (g_origNtOpenKeyEx(&hApp, VULMET_KEY_READ, &oa, 0) == VULMET_STATUS_SUCCESS && hApp) {
                int appVal = 0;
                if (query_retina_value_from_key(hApp, &appVal)) {
                    effectiveVal = appVal;
                    overrideActive = YES;
                }
                if (g_ntClose) g_ntClose(hApp);
            }
        }
    }

    g_containerRetina = containerVal;
    g_effectiveRetina = effectiveVal;
    g_retinaOverrideActive = overrideActive;
    g_retinaResolved = YES;
    if (overrideActive) {
        char exeA[260];
        size_t n = exeLen < 259 ? exeLen : 259;
        for (size_t i = 0; i < n; i++) exeA[i] = (exeW[i] < 128) ? (char)exeW[i] : '?';
        exeA[n] = '\0';
        shim_log("resolved AppDefaults RetinaMode early via HKCU for %s: container=%c effective=%c",
                 exeA, containerVal ? 'Y' : 'N', effectiveVal ? 'Y' : 'N');
    }
}

static void record_rcwork_handle(void *h) {
    if (!h) return;
    pthread_mutex_lock(&g_retinaLock);
    g_rcworkHandles[g_rcworkNextSlot % VULMET_RCWORK_RING_SIZE] = h;
    g_rcworkNextSlot++;
    pthread_mutex_unlock(&g_retinaLock);
}

static BOOL is_rcwork_handle(void *h) {
    if (!h) return NO;
    BOOL found = NO;
    pthread_mutex_lock(&g_retinaLock);
    for (unsigned int i = 0; i < VULMET_RCWORK_RING_SIZE; i++) {
        if (g_rcworkHandles[i] == h) {
            found = YES;
            break;
        }
    }
    pthread_mutex_unlock(&g_retinaLock);
    return found;
}

/* Exposed helpers for deterministic unit tests (also used internally by win32u NtQueryValueKey hook). */
__attribute__((visibility("default")))
BOOL vulmet_scale_devmode_if_retina_oversized(uint8_t *dm, uint32_t dmLen,
                                              uint32_t logicalW, uint32_t logicalH,
                                              uint32_t pixelW, uint32_t pixelH,
                                              BOOL forceHalve) {
    if (!dm || dmLen < VULMET_COMPACT_DEVMODEW_SIZE || logicalW == 0 || logicalH == 0) return NO;
    double scaleX = (double)pixelW / (double)logicalW;
    double scaleY = (double)pixelH / (double)logicalH;
    if (scaleX <= 1.05 || scaleY <= 1.05) return NO;

    uint32_t offPosX = 0, offPosY = 0, offW = 0, offH = 0;
    if (dmLen >= VULMET_DEVMODEW_SIZE) {
        uint16_t dmSize = 0;
        memcpy(&dmSize, dm + VULMET_DEVMODEW_OFF_DMSIZE, sizeof(dmSize));
        if (dmSize != VULMET_DEVMODEW_SIZE) return NO;
        offPosX = VULMET_DEVMODEW_OFF_POS_X;
        offPosY = VULMET_DEVMODEW_OFF_POS_Y;
        offW = VULMET_DEVMODEW_OFF_WIDTH;
        offH = VULMET_DEVMODEW_OFF_HEIGHT;
    } else if (dmLen >= VULMET_COMPACT_DEVMODEW_SIZE && dmLen < VULMET_DEVMODEW_SIZE) {
        offPosX = VULMET_COMPACT_DEVMODEW_OFF_POS_X;
        offPosY = VULMET_COMPACT_DEVMODEW_OFF_POS_Y;
        offW = VULMET_COMPACT_DEVMODEW_OFF_WIDTH;
        offH = VULMET_COMPACT_DEVMODEW_OFF_HEIGHT;
    } else {
        return NO;
    }

    uint32_t w = 0, h = 0;
    int32_t px = 0, py = 0;
    memcpy(&w, dm + offW, sizeof(w));
    memcpy(&h, dm + offH, sizeof(h));
    memcpy(&px, dm + offPosX, sizeof(px));
    memcpy(&py, dm + offPosY, sizeof(py));

    uint32_t scaledW = (uint32_t)llround((double)w / scaleX);
    uint32_t scaledH = (uint32_t)llround((double)h / scaleY);
    BOOL matchesPhysical = (w + 4u >= pixelW && w <= pixelW + 4u &&
                            h + 4u >= pixelH && h <= pixelH + 4u);
    BOOL oversizedForLogical = (w > logicalW || h > logicalH) &&
                               (scaledW > 0u && scaledH > 0u &&
                                scaledW <= logicalW + 2u && scaledH <= logicalH + 2u);
    if (!matchesPhysical && !(forceHalve && oversizedForLogical)) {
        return NO;
    }

    w = scaledW;
    h = scaledH;
    px = (int32_t)llround((double)px / scaleX);
    py = (int32_t)llround((double)py / scaleY);
    memcpy(dm + offW, &w, sizeof(w));
    memcpy(dm + offH, &h, sizeof(h));
    memcpy(dm + offPosX, &px, sizeof(px));
    memcpy(dm + offPosY, &py, sizeof(py));
    return YES;
}

__attribute__((visibility("default")))
BOOL vulmet_scale_rcwork_if_retina_oversized(int32_t rect[4],
                                             uint32_t logicalW, uint32_t logicalH,
                                             uint32_t pixelW, uint32_t pixelH,
                                             BOOL explorerPublishedRetina) {
    (void)explorerPublishedRetina;
    if (!rect || logicalW == 0 || logicalH == 0) return NO;
    double scaleX = (double)pixelW / (double)logicalW;
    double scaleY = (double)pixelH / (double)logicalH;
    if (scaleX <= 1.05 || scaleY <= 1.05) return NO;
    int32_t w = rect[2] - rect[0];
    int32_t h = rect[3] - rect[1];
    if (w <= 0 || h <= 0) return NO;
    /* Never double-scale an already-logical work area. */
    if (w <= (int32_t)logicalW && h <= (int32_t)logicalH) {
        return NO;
    }
    rect[0] = (int32_t)llround((double)rect[0] / scaleX);
    rect[1] = (int32_t)llround((double)rect[1] / scaleY);
    rect[2] = (int32_t)llround((double)rect[2] / scaleX);
    rect[3] = (int32_t)llround((double)rect[3] / scaleY);
    return YES;
}

/* Computes the effective Win32 LogPixels DPI for a process in a Wine prefix:
 * - Per-process AppDefaults\<exe>\Mac Driver\RetinaMode="N" inside a RetinaMode="Y"
 *   container: drops >= 144 DPI to 96 so logical-1x scaling matches 100% DPI.
 * - Container RetinaMode="Y" (effectiveRetina == 1) on a live 1x non-HiDPI display
 *   (pixelWidth <= width && pixelHeight <= height): drops >= 144 DPI (configured for
 *   2x Retina backing density) to 96 so Win32/CEF UIs do not render at 150%+ on 1x.
 * - True HiDPI display (mainDisplayIsHiDPI == YES) with effectiveRetina == 1:
 *   preserves rawDpi untouched (e.g. 144 stays 144).
 * - Container RetinaMode="N" (containerRetina == 0): never modifies user-configured DPI. */
__attribute__((visibility("default")))
uint32_t vulmet_adjusted_logpixels_for_display(uint32_t rawDpi,
                                               int containerRetina,
                                               int effectiveRetina,
                                               BOOL overrideActive,
                                               BOOL mainDisplayIsHiDPI) {
    if (containerRetina != 1 || rawDpi < 144u) {
        return rawDpi;
    }
    if (overrideActive && effectiveRetina == 0) {
        return 96u;
    }
    if (effectiveRetina == 1 && !mainDisplayIsHiDPI) {
        return 96u;
    }
    return rawDpi;
}

/* Adjusts win32u.so's volatile per-source display-cache "Dpi" value (read by
 * _update_display_cache_from_registry for GetDpiForMonitor / _monitor_dpi_from_rect):
 * applies the same 1x / RetinaMode=N fallback, and if a long-lived explorer.exe started
 * on 1x (writing stale Dpi=96) before a mid-session 1x -> 2x switch, reconciles it with
 * this process's live 2x LogPixels (>= 144) without overriding a real user 96-DPI prefix. */
__attribute__((visibility("default")))
uint32_t vulmet_adjusted_monitor_dpi_for_display(uint32_t rawMonitorDpi,
                                                 uint32_t processLogPixels,
                                                 int containerRetina,
                                                 int effectiveRetina,
                                                 BOOL overrideActive,
                                                 BOOL mainDisplayIsHiDPI) {
    uint32_t adj = vulmet_adjusted_logpixels_for_display(rawMonitorDpi,
                                                         containerRetina,
                                                         effectiveRetina,
                                                         overrideActive,
                                                         mainDisplayIsHiDPI);
    if (adj == 96u && containerRetina == 1 && effectiveRetina == 1 &&
        mainDisplayIsHiDPI && processLogPixels >= 144u) {
        return processLogPixels;
    }
    return adj;
}

__attribute__((visibility("default")))
uint32_t vulmet_adjusted_logpixels_for_override(uint32_t rawDpi,
                                                int containerRetina,
                                                int effectiveRetina,
                                                BOOL overrideActive) {
    return vulmet_adjusted_logpixels_for_display(rawDpi, containerRetina,
                                                 effectiveRetina, overrideActive, YES);
}

static uintptr_t hooked_winemac_NtUserCallHwndParam(void *hwnd, intptr_t param, uint32_t code) {
    uintptr_t ret = g_origNtUserCallHwndParam ? g_origNtUserCallHwndParam(hwnd, param, code) : 0;
    if (hwnd != NULL && code == VULMET_NTUSER_GET_WINDOW_LONG && param == VULMET_GWL_STYLE) {
        record_hwnd_gwl_style(hwnd, (uint32_t)ret);
    }
    return ret;
}

static int32_t hooked_winemac_NtOpenKeyEx(void **key_handle, uint32_t access,
                                          const vulmet_object_attributes_t *attr,
                                          uint32_t options) {
    const uint16_t *wbuf = (attr && attr->ObjectName && attr->ObjectName->Buffer && attr->ObjectName->Length > 0)
        ? attr->ObjectName->Buffer : NULL;
    size_t wlen = wbuf ? (attr->ObjectName->Length / 2) : 0;

    /* Intercept winemac.so's Initial Display Mode\Display 0x<unit> descriptor reads.
     * On a live 1x display, suppressing the key makes _create_original_display_mode_descriptor
     * return NULL, preventing winemac.so from doubling 1x modes into bogus 2x resolutions and
     * preserving safe native 1x modes (e.g. 1920x1080) in EnumDisplaySettingsExW & DXGI. */
    uint32_t unitNumber = 0;
    vulmet_initial_mode_override_t liveSnap;
    BOOL isInitialModeKey = NO;
    BOOL hasLiveSnap = NO;
    if (wbuf && vulmet_parse_initial_display_mode_unit(wbuf, wlen, &unitNumber)) {
        isInitialModeKey = YES;
        CGDirectDisplayID displayID = kCGNullDirectDisplay;
        if (find_display_id_for_unit(unitNumber, &displayID) &&
            snapshot_live_display_mode(displayID, &liveSnap)) {
            hasLiveSnap = YES;
            int preAction = vulmet_decide_initial_display_mode_action(
                liveSnap.width, liveSnap.height, liveSnap.pixelWidth, liveSnap.pixelHeight,
                NO, 0, 0, 0, 0);
            if (preAction == VULMET_INIT_MODE_SUPPRESS) {
                if (key_handle) *key_handle = NULL;
                if (shim_should_log_event()) {
                    shim_log("suppressed Initial Display Mode for 1x Display 0x%08x (%ux%u logical / %ux%u pixel)",
                             unitNumber, liveSnap.width, liveSnap.height,
                             liveSnap.pixelWidth, liveSnap.pixelHeight);
                }
                return VULMET_STATUS_OBJECT_NAME_NOT_FOUND;
            }
        }
    }

    int32_t st = g_origNtOpenKeyEx(key_handle, access, attr, options);
    if (st == VULMET_STATUS_SUCCESS && key_handle && *key_handle && wbuf) {
        if (isInitialModeKey && hasLiveSnap) {
            uint32_t sw = 0, sh = 0, spw = 0, sph = 0;
            BOOL hasStored = query_dword_value_from_key(*key_handle, "Width", &sw) &&
                             query_dword_value_from_key(*key_handle, "Height", &sh) &&
                             query_dword_value_from_key(*key_handle, "PixelWidth", &spw) &&
                             query_dword_value_from_key(*key_handle, "PixelHeight", &sph);
            int action = vulmet_decide_initial_display_mode_action(
                liveSnap.width, liveSnap.height, liveSnap.pixelWidth, liveSnap.pixelHeight,
                hasStored, sw, sh, spw, sph);
            if (action == VULMET_INIT_MODE_SYNTHESIZE_LIVE) {
                record_initial_mode_override(*key_handle, &liveSnap);
                if (shim_should_log_event()) {
                    shim_log("synthesizing live HiDPI Initial Display Mode for Display 0x%08x: stored=%ux%u/%ux%u -> live=%ux%u/%ux%u",
                             unitNumber, sw, sh, spw, sph,
                             liveSnap.width, liveSnap.height, liveSnap.pixelWidth, liveSnap.pixelHeight);
                }
            }
        } else if (attr->RootDirectory != NULL && utf16_ends_with_ascii_ci(wbuf, wlen, "\\Mac Driver")) {
            pthread_mutex_lock(&g_retinaLock);
            g_macdrvAppKey = *key_handle;
            size_t exeChars = wlen - strlen("\\Mac Driver");
            size_t n = exeChars < (sizeof(g_macdrvAppExe) - 1) ? exeChars : (sizeof(g_macdrvAppExe) - 1);
            for (size_t i = 0; i < n; i++) {
                g_macdrvAppExe[i] = (wbuf[i] < 128) ? (char)wbuf[i] : '?';
            }
            g_macdrvAppExe[n] = '\0';
            pthread_mutex_unlock(&g_retinaLock);
        }
    }
    return st;
}

static int32_t hooked_winemac_NtClose(void *handle) {
    if (handle) {
        clear_initial_mode_override(handle);
    }
    return g_origWinemacNtClose ? g_origWinemacNtClose(handle) : VULMET_STATUS_SUCCESS;
}

static int32_t hooked_winemac_NtQueryValueKey(void *key_handle,
                                              const vulmet_unicode_string_t *value_name,
                                              uint32_t info_class, void *info,
                                              uint32_t length, uint32_t *result_length) {
    if (info_class == VULMET_KEY_VALUE_PARTIAL_INFO && key_handle && value_name && value_name->Buffer) {
        vulmet_initial_mode_override_t snap;
        if (lookup_initial_mode_override(key_handle, &snap)) {
            const uint16_t *vbuf = value_name->Buffer;
            size_t vlen = value_name->Length / 2;
            if (utf16_equals_ascii_ci(vbuf, vlen, "Width")) {
                return vulmet_write_partial_reg_dword(info, length, snap.width, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "Height")) {
                return vulmet_write_partial_reg_dword(info, length, snap.height, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "PixelWidth")) {
                return vulmet_write_partial_reg_dword(info, length, snap.pixelWidth, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "PixelHeight")) {
                return vulmet_write_partial_reg_dword(info, length, snap.pixelHeight, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "IOFlags")) {
                return vulmet_write_partial_reg_dword(info, length, snap.ioFlags, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "RefreshRateTimes100")) {
                return vulmet_write_partial_reg_dword(info, length, snap.refreshRateTimes100, result_length);
            }
            if (utf16_equals_ascii_ci(vbuf, vlen, "PixelEncoding") && snap.pixelEncodingChars > 0) {
                return vulmet_write_partial_reg_sz_utf16(info, length, snap.pixelEncoding,
                                                         snap.pixelEncodingChars, result_length);
            }
        }
    }
    if (info_class == VULMET_KEY_VALUE_PARTIAL_INFO && value_name && value_name->Buffer &&
        utf16_equals_ascii_ci(value_name->Buffer, value_name->Length / 2, "RetinaMode")) {
        int32_t origStatus = g_origNtQueryValueKey(key_handle, value_name, info_class,
                                                   info, length, result_length);
        int containerVal = 0;
        if (origStatus == VULMET_STATUS_SUCCESS && info && result_length && *result_length > 12) {
            const vulmet_kv_partial_t *kv = (const vulmet_kv_partial_t *)info;
            if (kv->DataLength >= 2) {
                (void)parse_retina_bool_utf16((const uint16_t *)kv->Data, kv->DataLength / 2, &containerVal);
            }
        }

        void *appKey = NULL;
        char exeCopy[260] = {0};
        pthread_mutex_lock(&g_retinaLock);
        appKey = g_macdrvAppKey;
        g_macdrvAppKey = NULL; /* Consume once during _macdrv_init */
        strlcpy(exeCopy, g_macdrvAppExe, sizeof(exeCopy));
        pthread_mutex_unlock(&g_retinaLock);

        int appVal = containerVal;
        BOOL hasOverride = NO;
        if (appKey != NULL && appKey != key_handle) {
            if (query_retina_value_from_key(appKey, &appVal)) {
                hasOverride = YES;
            }
        }

        pthread_mutex_lock(&g_retinaLock);
        g_containerRetina = containerVal;
        g_effectiveRetina = hasOverride ? appVal : containerVal;
        g_retinaOverrideActive = hasOverride;
        g_retinaResolved = YES;
        pthread_mutex_unlock(&g_retinaLock);

        if (hasOverride && info && length >= 16) {
            vulmet_kv_partial_t *kv = (vulmet_kv_partial_t *)info;
            kv->TitleIndex = 0;
            kv->Type = VULMET_REG_SZ;
            kv->DataLength = 4;
            uint16_t ch = appVal ? (uint16_t)'Y' : (uint16_t)'N';
            uint16_t nul = 0;
            memcpy(kv->Data, &ch, 2);
            memcpy(kv->Data + 2, &nul, 2);
            if (result_length) *result_length = 16;
            shim_log("AppDefaults RetinaMode override for %s: container=%c -> effective=%c",
                     exeCopy[0] ? exeCopy : "<unknown>",
                     containerVal ? 'Y' : 'N',
                     appVal ? 'Y' : 'N');
            return VULMET_STATUS_SUCCESS;
        }
        return origStatus;
    }
    return g_origNtQueryValueKey(key_handle, value_name, info_class, info, length, result_length);
}

static int32_t hooked_win32u_NtOpenKeyEx(void **key_handle, uint32_t access,
                                         const vulmet_object_attributes_t *attr,
                                         uint32_t options) {
    int32_t st = g_origNtOpenKeyEx(key_handle, access, attr, options);
    if (st == VULMET_STATUS_SUCCESS && key_handle && *key_handle && attr && attr->ObjectName &&
        attr->ObjectName->Buffer && attr->ObjectName->Length > 0) {
        size_t wlen = attr->ObjectName->Length / 2;
        const uint16_t *wbuf = attr->ObjectName->Buffer;
        /* Capture root HKCU handle (\Registry\User\S-1-5-...) for order-independent lookup. */
        if (attr->RootDirectory == NULL && g_hkcuRootHandle == NULL &&
            wlen > 17 && utf16_equals_ascii_ci(wbuf, 17, "\\Registry\\User\\S-")) {
            BOOL hasSubkey = NO;
            for (size_t i = 17; i < wlen; i++) {
                if (wbuf[i] == '\\') { hasSubkey = YES; break; }
            }
            if (!hasSubkey) {
                g_hkcuRootHandle = *key_handle;
            }
        }
        /* Capture Wine monitor rc_work property key handles. */
        if (utf16_contains_ascii_ci(wbuf, wlen, "{233a9ef3-afc4-4abd-b564-c32f21f1535b}\\0004")) {
            record_rcwork_handle(*key_handle);
        }
    }
    return st;
}

static int32_t hooked_win32u_NtCreateKey(void **key_handle, uint32_t access,
                                         const vulmet_object_attributes_t *attr, uint32_t title_index,
                                         const vulmet_unicode_string_t *class_name, uint32_t create_options,
                                         uint32_t *disposition) {
    int32_t st = g_origNtCreateKey(key_handle, access, attr, title_index, class_name, create_options, disposition);
    if (st == VULMET_STATUS_SUCCESS && key_handle && *key_handle && attr && attr->ObjectName &&
        attr->ObjectName->Buffer && attr->ObjectName->Length > 0) {
        size_t wlen = attr->ObjectName->Length / 2;
        const uint16_t *wbuf = attr->ObjectName->Buffer;
        if (utf16_contains_ascii_ci(wbuf, wlen, "{233a9ef3-afc4-4abd-b564-c32f21f1535b}\\0004")) {
            record_rcwork_handle(*key_handle);
        }
    }
    return st;
}

static int32_t hooked_win32u_NtSetValueKey(void *key_handle,
                                           const vulmet_unicode_string_t *value_name,
                                           uint32_t title_index, uint32_t type,
                                           const void *data, uint32_t data_size) {
    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (is_logical_scale_override_active()) {
        const uint16_t *vbuf = (value_name && value_name->Buffer) ? value_name->Buffer : NULL;
        size_t vlen = value_name ? (value_name->Length / 2) : 0;
        BOOL isDisplayCacheVal = (vbuf && (utf16_equals_ascii_ci(vbuf, vlen, "Current") ||
                                           utf16_equals_ascii_ci(vbuf, vlen, "Physical") ||
                                           utf16_equals_ascii_ci(vbuf, vlen, "Registry") ||
                                           utf16_equals_ascii_ci(vbuf, vlen, "Modes") ||
                                           utf16_equals_ascii_ci(vbuf, vlen, "Dpi"))) ||
                                 (vlen == 0 && is_rcwork_handle(key_handle));
        if (isDisplayCacheVal) {
            if (shim_should_log_event()) {
                shim_log("suppressed shared display registry write (type=0x%x size=%u) in RetinaMode=N override process",
                         type, data_size);
            }
            return VULMET_STATUS_SUCCESS;
        }
    }
    return g_origNtSetValueKey(key_handle, value_name, title_index, type, data, data_size);
}

static uint32_t hooked_win32u_wine_server_call(void *req_ptr) {
    if (req_ptr) {
        uint32_t reqId = 0;
        memcpy(&reqId, req_ptr, sizeof(reqId));
        if (reqId == VULMET_WINE_REQ_SET_WINSTATION_MONITORS) {
            if (!g_retinaResolved) {
                resolve_retina_from_hkcu_if_needed();
            }
            if (is_logical_scale_override_active()) {
                /* Protect wineserver's global winstation->monitors (owned by RetinaMode=Y explorer.exe)
                 * so RetinaMode=Y siblings like Steam.exe are never clamped to 1x logical bounds. */
                uint64_t zeroSerial = 0;
                memcpy((uint8_t *)req_ptr + 8, &zeroSerial, sizeof(zeroSerial));
                if (shim_should_log_event()) {
                    shim_log("suppressed REQ_set_winstation_monitors in RetinaMode=N override process");
                }
                return (uint32_t)VULMET_STATUS_SUCCESS;
            }
        }
    }
    return g_origWineServerCall(req_ptr);
}

static int32_t hooked_win32u_NtQueryValueKey(void *key_handle,
                                             const vulmet_unicode_string_t *value_name,
                                             uint32_t info_class, void *info,
                                             uint32_t length, uint32_t *result_length) {
    int32_t st = g_origNtQueryValueKey(key_handle, value_name, info_class, info, length, result_length);
    if (st != VULMET_STATUS_SUCCESS || info_class != VULMET_KEY_VALUE_PARTIAL_INFO || !info) {
        return st;
    }

    const uint16_t *vbuf = (value_name && value_name->Buffer) ? value_name->Buffer : NULL;
    size_t vlen = value_name ? (value_name->Length / 2) : 0;

    BOOL isLogPixels = (vbuf && utf16_equals_ascii_ci(vbuf, vlen, "LogPixels"));
    BOOL isMonitorDpi = (vbuf && utf16_equals_ascii_ci(vbuf, vlen, "Dpi"));
    BOOL isSingleDevMode = (vbuf && (utf16_equals_ascii_ci(vbuf, vlen, "Current") ||
                                     utf16_equals_ascii_ci(vbuf, vlen, "Physical") ||
                                     utf16_equals_ascii_ci(vbuf, vlen, "Registry")));
    BOOL isModesArray = (vbuf && utf16_equals_ascii_ci(vbuf, vlen, "Modes"));
    BOOL isRcWork = (vlen == 0 && is_rcwork_handle(key_handle));

    if (!isLogPixels && !isMonitorDpi && !isSingleDevMode && !isModesArray && !isRcWork) {
        return st;
    }

    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (!g_retinaResolved) {
        return st;
    }

    vulmet_kv_partial_t *kv = (vulmet_kv_partial_t *)info;

    /* Handle LogPixels (read by _sysparams_init for _system_dpi / GetDpiForSystem /
     * GetDeviceCaps(LOGPIXELSX/Y) and by _font_init) as well as volatile display-cache
     * "Dpi" (read by _update_display_cache_from_registry for GetDpiForMonitor).
     * Runs before the g_effectiveRetina != 0 guard so RetinaMode="Y" processes on a
     * live 1x non-HiDPI display also fall back from >=144 DPI to 96 DPI. */
    if ((isLogPixels || isMonitorDpi) && kv->Type == VULMET_REG_DWORD && kv->DataLength == 4) {
        uint32_t dpi = 0;
        memcpy(&dpi, kv->Data, 4);
        /* Fail-safe to YES so an unreadable display mode never downgrades DPI. */
        BOOL mainIsHiDPI = YES;
        if (g_containerRetina == 1 && g_effectiveRetina == 1) {
            (void)query_main_display_is_hidpi(&mainIsHiDPI);
        }
        uint32_t adj = dpi;
        if (isLogPixels) {
            adj = vulmet_adjusted_logpixels_for_display(dpi, g_containerRetina,
                                                        g_effectiveRetina,
                                                        g_retinaOverrideActive,
                                                        mainIsHiDPI);
            if (adj > 0u) {
                __atomic_store_n(&g_processEffectiveLogPixels, adj, __ATOMIC_RELAXED);
            }
        } else {
            uint32_t procLogPixels = __atomic_load_n(&g_processEffectiveLogPixels, __ATOMIC_RELAXED);
            adj = vulmet_adjusted_monitor_dpi_for_display(dpi, procLogPixels,
                                                          g_containerRetina,
                                                          g_effectiveRetina,
                                                          g_retinaOverrideActive,
                                                          mainIsHiDPI);
        }
        if (adj != dpi) {
            memcpy(kv->Data, &adj, 4);
            if (shim_should_log_event()) {
                shim_log("%s %s adjusted %u -> %u (containerRetina=%d effectiveRetina=%d override=%d mainHiDPI=%d)",
                         (g_retinaOverrideActive && g_effectiveRetina == 0) ? "per-process logicalScale" : "display-density",
                         isLogPixels ? "LogPixels" : "display-cache Dpi",
                         dpi, adj, g_containerRetina, g_effectiveRetina,
                         g_retinaOverrideActive ? 1 : 0, mainIsHiDPI ? 1 : 0);
            }
        }
        return st;
    }

    if (g_effectiveRetina != 0) {
        return st;
    }

    vulmet_display_info_t displays[VULMET_MAX_DISPLAYS];
    uint32_t displayCount = query_active_displays(displays, VULMET_MAX_DISPLAYS);
    if (displayCount == 0) {
        return st;
    }
    BOOL hasAnyHiDPI = NO;
    for (uint32_t i = 0; i < displayCount; i++) {
        if (displays[i].isHiDPI) { hasAnyHiDPI = YES; break; }
    }
    if (!hasAnyHiDPI) {
        return st;
    }

    if (isSingleDevMode && kv->Type == VULMET_REG_BINARY && kv->DataLength >= VULMET_COMPACT_DEVMODEW_SIZE) {
        uint32_t offPosX = (kv->DataLength < VULMET_DEVMODEW_SIZE)
            ? VULMET_COMPACT_DEVMODEW_OFF_POS_X : VULMET_DEVMODEW_OFF_POS_X;
        uint32_t offPosY = (kv->DataLength < VULMET_DEVMODEW_SIZE)
            ? VULMET_COMPACT_DEVMODEW_OFF_POS_Y : VULMET_DEVMODEW_OFF_POS_Y;
        uint32_t offW = (kv->DataLength < VULMET_DEVMODEW_SIZE)
            ? VULMET_COMPACT_DEVMODEW_OFF_WIDTH : VULMET_DEVMODEW_OFF_WIDTH;
        uint32_t offH = (kv->DataLength < VULMET_DEVMODEW_SIZE)
            ? VULMET_COMPACT_DEVMODEW_OFF_HEIGHT : VULMET_DEVMODEW_OFF_HEIGHT;
        int32_t px = 0, py = 0;
        uint32_t rw = 0, rh = 0;
        memcpy(&px, kv->Data + offPosX, 4);
        memcpy(&py, kv->Data + offPosY, 4);
        memcpy(&rw, kv->Data + offW, 4);
        memcpy(&rh, kv->Data + offH, 4);
        const vulmet_display_info_t *d = match_hidpi_display_for_dims(displays, displayCount, px, py, rw, rh);
        if (d && vulmet_scale_devmode_if_retina_oversized(kv->Data, kv->DataLength,
                                                          d->logicalW, d->logicalH, d->pixelW, d->pixelH, NO)) {
            g_explorerPublishedRetina = YES;
            uint32_t nw = 0, nh = 0;
            memcpy(&nw, kv->Data + offW, 4);
            memcpy(&nh, kv->Data + offH, 4);
            shim_log("per-process logicalScale scaled DEVMODE(len=%u) -> %ux%u (logical=%ux%u pixel=%ux%u)",
                     kv->DataLength, nw, nh, d->logicalW, d->logicalH, d->pixelW, d->pixelH);
        }
        return st;
    }

    if (isModesArray && kv->Type == VULMET_REG_BINARY && kv->DataLength >= VULMET_DEVMODEW_SIZE) {
        uint32_t count = kv->DataLength / VULMET_DEVMODEW_SIZE;
        const vulmet_display_info_t *matched = NULL;
        for (uint32_t i = 0; i < count; i++) {
            uint8_t *dm = kv->Data + (size_t)i * VULMET_DEVMODEW_SIZE;
            uint32_t w = 0, h = 0;
            memcpy(&w, dm + VULMET_DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h, dm + VULMET_DEVMODEW_OFF_HEIGHT, 4);
            for (uint32_t di = 0; di < displayCount; di++) {
                if (!displays[di].isHiDPI) continue;
                if (w + 4u >= displays[di].pixelW && w <= displays[di].pixelW + 4u &&
                    h + 4u >= displays[di].pixelH && h <= displays[di].pixelH + 4u) {
                    matched = &displays[di];
                    break;
                }
            }
            if (matched) break;
        }
        if (!matched && g_explorerPublishedRetina) {
            matched = match_hidpi_display_for_dims(displays, displayCount, 0, 0, 0, 0);
        }
        if (matched) {
            uint32_t scaledCount = 0;
            for (uint32_t i = 0; i < count; i++) {
                uint8_t *dm = kv->Data + (size_t)i * VULMET_DEVMODEW_SIZE;
                if (vulmet_scale_devmode_if_retina_oversized(dm, VULMET_DEVMODEW_SIZE,
                                                             matched->logicalW, matched->logicalH,
                                                             matched->pixelW, matched->pixelH, YES)) {
                    scaledCount++;
                }
            }
            if (scaledCount > 0) {
                g_explorerPublishedRetina = YES;
                shim_log("per-process logicalScale scaled %u/%u Retina mode(s) in Modes array",
                         scaledCount, count);
            }
        }
        return st;
    }

    if (isRcWork && kv->DataLength == 16) {
        int32_t rect[4];
        memcpy(rect, kv->Data, 16);
        int32_t rw = rect[2] - rect[0];
        int32_t rh = rect[3] - rect[1];
        const vulmet_display_info_t *d = match_hidpi_display_for_dims(
            displays, displayCount, rect[0], rect[1],
            rw > 0 ? (uint32_t)rw : 0u, rh > 0 ? (uint32_t)rh : 0u
        );
        if (d && vulmet_scale_rcwork_if_retina_oversized(rect, d->logicalW, d->logicalH,
                                                         d->pixelW, d->pixelH,
                                                         g_explorerPublishedRetina)) {
            memcpy(kv->Data, rect, 16);
            shim_log("per-process logicalScale scaled rc_work (type=0x%x) -> (%d,%d)-(%d,%d)",
                     kv->Type, rect[0], rect[1], rect[2], rect[3]);
        }
        return st;
    }

    return st;
}

typedef struct {
    const char *symbolName;
    void *replacement;
    void **originalOut;
} vulmet_rebind_entry_t;

static void rebind_section_ptrs(const struct section_64 *sect, intptr_t slide,
                                const struct nlist_64 *symtab, const char *strtab,
                                const uint32_t *indirectSymtab,
                                BOOL restoreReadOnly,
                                const vulmet_rebind_entry_t *rebinds, size_t rebindCount) {
    uint32_t *indirectIndices = (uint32_t *)(indirectSymtab + sect->reserved1);
    void **ptrs = (void **)((uintptr_t)sect->addr + (uintptr_t)slide);
    size_t ptrCount = (size_t)(sect->size / sizeof(void *));
    size_t pageSize = (size_t)getpagesize();

    for (size_t i = 0; i < ptrCount; i++) {
        uint32_t symIndex = indirectIndices[i];
        if (symIndex == INDIRECT_SYMBOL_ABS || symIndex == INDIRECT_SYMBOL_LOCAL ||
            symIndex == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) {
            continue;
        }
        uint32_t strOffset = symtab[symIndex].n_un.n_strx;
        const char *symName = strtab + strOffset;
        if (!symName || symName[0] == '\0') continue;

        for (size_t r = 0; r < rebindCount; r++) {
            if (strcmp(symName, rebinds[r].symbolName) == 0) {
                if (rebinds[r].originalOut && *rebinds[r].originalOut == NULL) {
                    *rebinds[r].originalOut = ptrs[i];
                }
                uintptr_t slotAddr = (uintptr_t)&ptrs[i];
                uintptr_t pageAddr = slotAddr & ~(pageSize - 1);
                kern_return_t kr = mach_vm_protect(mach_task_self(),
                                                   (mach_vm_address_t)pageAddr,
                                                   (mach_vm_size_t)pageSize,
                                                   FALSE,
                                                   VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                if (kr == KERN_SUCCESS) {
                    ptrs[i] = rebinds[r].replacement;
                    if (restoreReadOnly) {
                        (void)mach_vm_protect(mach_task_self(),
                                              (mach_vm_address_t)pageAddr,
                                              (mach_vm_size_t)pageSize,
                                              FALSE,
                                              VM_PROT_READ);
                    }
                } else {
                    shim_log("mach_vm_protect failed for %s at %p (kr=%d)", symName, (void *)slotAddr, (int)kr);
                }
                break;
            }
        }
    }
}

static void rebind_image_got(const struct mach_header *mh, intptr_t slide,
                             const vulmet_rebind_entry_t *rebinds, size_t rebindCount) {
    if (!mh || mh->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;

    const struct segment_command_64 *linkeditSeg = NULL;
    const struct symtab_command *symtabCmd = NULL;
    const struct dysymtab_command *dysymtabCmd = NULL;

    uintptr_t cur = (uintptr_t)(mh64 + 1);
    for (uint32_t i = 0; i < mh64->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkeditSeg = seg;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtabCmd = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_DYSYMTAB) {
            dysymtabCmd = (const struct dysymtab_command *)lc;
        }
        cur += lc->cmdsize;
    }
    if (!linkeditSeg || !symtabCmd || !dysymtabCmd || dysymtabCmd->nindirectsyms == 0) return;

    uintptr_t linkeditBase = (uintptr_t)slide + (uintptr_t)linkeditSeg->vmaddr - (uintptr_t)linkeditSeg->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(linkeditBase + symtabCmd->symoff);
    const char *strtab = (const char *)(linkeditBase + symtabCmd->stroff);
    const uint32_t *indirectSymtab = (const uint32_t *)(linkeditBase + dysymtabCmd->indirectsymoff);

    cur = (uintptr_t)(mh64 + 1);
    for (uint32_t i = 0; i < mh64->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            BOOL isDataConst = (strcmp(seg->segname, "__DATA_CONST") == 0);
            if (strcmp(seg->segname, SEG_DATA) == 0 || isDataConst) {
                const struct section_64 *sects = (const struct section_64 *)(seg + 1);
                for (uint32_t j = 0; j < seg->nsects; j++) {
                    uint32_t type = sects[j].flags & SECTION_TYPE;
                    if (type == S_LAZY_SYMBOL_POINTERS || type == S_NON_LAZY_SYMBOL_POINTERS) {
                        rebind_section_ptrs(&sects[j], slide, symtab, strtab, indirectSymtab,
                                            isDataConst,
                                            rebinds, rebindCount);
                    }
                }
            }
        }
        cur += lc->cmdsize;
    }
}

static BOOL path_has_suffix(const char *path, const char *suffix) {
    if (!path || !suffix) return NO;
    size_t plen = strlen(path);
    size_t slen = strlen(suffix);
    if (plen < slen) return NO;
    return strcmp(path + (plen - slen), suffix) == 0;
}

static void try_rebind_wine_image(const struct mach_header *mh, intptr_t slide) {
    Dl_info dli;
    if (dladdr(mh, &dli) == 0 || !dli.dli_fname) return;

    if (!g_winemacRebound && path_has_suffix(dli.dli_fname, "/winemac.so")) {
        vulmet_rebind_entry_t rebinds[] = {
            { "_NtOpenKeyEx", (void *)hooked_winemac_NtOpenKeyEx, (void **)&g_origNtOpenKeyEx },
            { "_NtQueryValueKey", (void *)hooked_winemac_NtQueryValueKey, (void **)&g_origNtQueryValueKey },
            { "_NtUserCallHwndParam", (void *)hooked_winemac_NtUserCallHwndParam, (void **)&g_origNtUserCallHwndParam },
            { "_NtClose", (void *)hooked_winemac_NtClose, (void **)&g_origWinemacNtClose },
        };
        rebind_image_got(mh, slide, rebinds, 4);
        g_winemacRebound = YES;
        shim_log("rebound winemac.so GOT for RetinaMode & Initial Display Mode guard (origOpen=%p origQuery=%p origHwndParam=%p origClose=%p)",
                 (void *)g_origNtOpenKeyEx, (void *)g_origNtQueryValueKey,
                 (void *)g_origNtUserCallHwndParam, (void *)g_origWinemacNtClose);
    } else if (!g_win32uRebound && path_has_suffix(dli.dli_fname, "/win32u.so")) {
        vulmet_rebind_entry_t rebinds[] = {
            { "_NtOpenKeyEx", (void *)hooked_win32u_NtOpenKeyEx, (void **)&g_origNtOpenKeyEx },
            { "_NtCreateKey", (void *)hooked_win32u_NtCreateKey, (void **)&g_origNtCreateKey },
            { "_NtQueryValueKey", (void *)hooked_win32u_NtQueryValueKey, (void **)&g_origNtQueryValueKey },
            { "_NtSetValueKey", (void *)hooked_win32u_NtSetValueKey, (void **)&g_origNtSetValueKey },
            { "_wine_server_call", (void *)hooked_win32u_wine_server_call, (void **)&g_origWineServerCall },
        };
        rebind_image_got(mh, slide, rebinds, 5);
        g_win32uRebound = YES;
        shim_log("rebound win32u.so GOT for per-process display cache scaling (origOpen=%p origCreate=%p origQuery=%p origSet=%p origServer=%p)",
                 (void *)g_origNtOpenKeyEx, (void *)g_origNtCreateKey,
                 (void *)g_origNtQueryValueKey, (void *)g_origNtSetValueKey,
                 (void *)g_origWineServerCall);
    }
}

static void on_image_added(const struct mach_header *mh, intptr_t vmaddr_slide) {
    try_rebind_wine_image(mh, vmaddr_slide);
    if (g_hooksInstalled) return;
    if (objc_getClass("WineApplicationController") != Nil) {
        try_install_hooks();
    }
}

__attribute__((constructor))
static void vulmet_macdrv_input_init(void) {
    _dyld_register_func_for_add_image(on_image_added);
}
