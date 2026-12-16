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
 */

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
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

    g_hooksInstalled = (g_origHandleMouseMove != NULL);
    shim_log("installed winemac.drv hooks: move=%p btn=%p scroll=%p setPos=%p startClip=%p stopClip=%p mouseLoc=%p",
             (void *)g_origHandleMouseMove, (void *)g_origHandleMouseButton,
             (void *)g_origHandleScrollWheel, (void *)g_origSetCursorPosition,
             (void *)g_origStartClippingCursor, (void *)g_origStopClippingCursor,
             (void *)g_origMouseLocation);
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
typedef int32_t (*nt_query_value_key_fn)(void *key_handle, const vulmet_unicode_string_t *value_name,
                                         uint32_t info_class, void *info, uint32_t length,
                                         uint32_t *result_length);
typedef int32_t (*nt_close_fn)(void *handle);
typedef void *(*rtl_get_current_peb_fn)(void);

#define VULMET_STATUS_SUCCESS ((int32_t)0)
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
static nt_query_value_key_fn g_origNtQueryValueKey = NULL;
static nt_close_fn g_ntClose = NULL;
static rtl_get_current_peb_fn g_rtlGetCurrentPeb = NULL;

static BOOL g_winemacRebound = NO;
static BOOL g_win32uRebound = NO;

static void *g_macdrvAppKey = NULL;
static char g_macdrvAppExe[260] = {0};
static void *g_hkcuRootHandle = NULL;

#define VULMET_RCWORK_RING_SIZE 32
static void *g_rcworkHandles[VULMET_RCWORK_RING_SIZE];
static unsigned int g_rcworkNextSlot = 0;

static BOOL g_retinaResolved = NO;
static int g_containerRetina = 0;   /* 0 or 1 */
static int g_effectiveRetina = 0;   /* 0 or 1 */
static BOOL g_retinaOverrideActive = NO;
static BOOL g_explorerPublishedRetina = NO;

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

static BOOL query_host_display_geometry(uint32_t *outLogicalW, uint32_t *outLogicalH,
                                        uint32_t *outPixelW, uint32_t *outPixelH) {
    CGDirectDisplayID mainID = CGMainDisplayID();
    CGRect bounds = CGDisplayBounds(mainID);
    if (bounds.size.width <= 0.0 || bounds.size.height <= 0.0) return NO;
    uint32_t lw = (uint32_t)llround(bounds.size.width);
    uint32_t lh = (uint32_t)llround(bounds.size.height);
    uint32_t pw = lw;
    uint32_t ph = lh;
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(mainID);
    if (mode) {
        size_t mpw = CGDisplayModeGetPixelWidth(mode);
        size_t mph = CGDisplayModeGetPixelHeight(mode);
        if (mpw > 0 && mph > 0) {
            pw = (uint32_t)mpw;
            ph = (uint32_t)mph;
        }
        CGDisplayModeRelease(mode);
    }
    if (outLogicalW) *outLogicalW = lw;
    if (outLogicalH) *outLogicalH = lh;
    if (outPixelW) *outPixelW = pw;
    if (outPixelH) *outPixelH = ph;
    return YES;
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
    if (pixelW < logicalW * 2u - 4u || pixelH < logicalH * 2u - 4u) return NO;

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

    BOOL matchesPhysical = (w >= logicalW * 2u - 4u && w <= pixelW + 4u &&
                            h >= logicalH * 2u - 4u && h <= pixelH + 4u);
    BOOL oversizedEven = (w > logicalW && h > logicalH && (w % 2u) == 0u && (h % 2u) == 0u &&
                          (w / 2u) <= logicalW && (h / 2u) <= logicalH);
    if (!matchesPhysical && !(forceHalve && oversizedEven)) {
        return NO;
    }

    w /= 2u;
    h /= 2u;
    px /= 2;
    py /= 2;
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
    if (!rect || logicalW == 0 || logicalH == 0) return NO;
    if (pixelW < logicalW * 2u - 4u || pixelH < logicalH * 2u - 4u) return NO;
    int32_t w = rect[2] - rect[0];
    int32_t h = rect[3] - rect[1];
    if (!explorerPublishedRetina && (w <= (int32_t)logicalW && h <= (int32_t)logicalH)) {
        return NO;
    }
    if (w <= 0 || h <= 0) return NO;
    rect[0] /= 2;
    rect[1] /= 2;
    rect[2] /= 2;
    rect[3] /= 2;
    return YES;
}

__attribute__((visibility("default")))
uint32_t vulmet_adjusted_logpixels_for_override(uint32_t rawDpi,
                                                int containerRetina,
                                                int effectiveRetina,
                                                BOOL overrideActive) {
    if (overrideActive && containerRetina == 1 && effectiveRetina == 0 && rawDpi >= 144u) {
        return 96u;
    }
    return rawDpi;
}

static int32_t hooked_winemac_NtOpenKeyEx(void **key_handle, uint32_t access,
                                          const vulmet_object_attributes_t *attr,
                                          uint32_t options) {
    int32_t st = g_origNtOpenKeyEx(key_handle, access, attr, options);
    if (st == VULMET_STATUS_SUCCESS && key_handle && *key_handle && attr && attr->ObjectName &&
        attr->ObjectName->Buffer && attr->ObjectName->Length > 0) {
        size_t wlen = attr->ObjectName->Length / 2;
        const uint16_t *wbuf = attr->ObjectName->Buffer;
        if (attr->RootDirectory != NULL && utf16_ends_with_ascii_ci(wbuf, wlen, "\\Mac Driver")) {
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

static int32_t hooked_winemac_NtQueryValueKey(void *key_handle,
                                              const vulmet_unicode_string_t *value_name,
                                              uint32_t info_class, void *info,
                                              uint32_t length, uint32_t *result_length) {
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
    BOOL isSingleDevMode = (vbuf && (utf16_equals_ascii_ci(vbuf, vlen, "Current") ||
                                     utf16_equals_ascii_ci(vbuf, vlen, "Physical") ||
                                     utf16_equals_ascii_ci(vbuf, vlen, "Registry")));
    BOOL isModesArray = (vbuf && utf16_equals_ascii_ci(vbuf, vlen, "Modes"));
    BOOL isRcWork = (vlen == 0 && is_rcwork_handle(key_handle));

    if (!isLogPixels && !isSingleDevMode && !isModesArray && !isRcWork) {
        return st;
    }

    if (!g_retinaResolved) {
        resolve_retina_from_hkcu_if_needed();
    }
    if (!g_retinaResolved || g_effectiveRetina != 0) {
        return st;
    }

    vulmet_kv_partial_t *kv = (vulmet_kv_partial_t *)info;

    if (isLogPixels && kv->Type == VULMET_REG_DWORD && kv->DataLength == 4) {
        uint32_t dpi = 0;
        memcpy(&dpi, kv->Data, 4);
        uint32_t adj = vulmet_adjusted_logpixels_for_override(dpi, g_containerRetina,
                                                              g_effectiveRetina, g_retinaOverrideActive);
        if (adj != dpi) {
            memcpy(kv->Data, &adj, 4);
            shim_log("per-process logicalScale LogPixels adjusted %u -> %u", dpi, adj);
        }
        return st;
    }

    uint32_t logicalW = 0, logicalH = 0, pixelW = 0, pixelH = 0;
    if (!query_host_display_geometry(&logicalW, &logicalH, &pixelW, &pixelH)) {
        return st;
    }
    if (pixelW < logicalW * 2u - 4u || pixelH < logicalH * 2u - 4u) {
        return st;
    }

    if (isSingleDevMode && kv->Type == VULMET_REG_BINARY && kv->DataLength >= VULMET_COMPACT_DEVMODEW_SIZE) {
        if (vulmet_scale_devmode_if_retina_oversized(kv->Data, kv->DataLength,
                                                     logicalW, logicalH, pixelW, pixelH, NO)) {
            g_explorerPublishedRetina = YES;
            uint32_t offW = (kv->DataLength < VULMET_DEVMODEW_SIZE)
                ? VULMET_COMPACT_DEVMODEW_OFF_WIDTH : VULMET_DEVMODEW_OFF_WIDTH;
            uint32_t offH = (kv->DataLength < VULMET_DEVMODEW_SIZE)
                ? VULMET_COMPACT_DEVMODEW_OFF_HEIGHT : VULMET_DEVMODEW_OFF_HEIGHT;
            uint32_t nw = 0, nh = 0;
            memcpy(&nw, kv->Data + offW, 4);
            memcpy(&nh, kv->Data + offH, 4);
            shim_log("per-process logicalScale scaled DEVMODE(len=%u) -> %ux%u (logical=%ux%u pixel=%ux%u)",
                     kv->DataLength, nw, nh, logicalW, logicalH, pixelW, pixelH);
        }
        return st;
    }

    if (isModesArray && kv->Type == VULMET_REG_BINARY && kv->DataLength >= VULMET_DEVMODEW_SIZE) {
        uint32_t count = kv->DataLength / VULMET_DEVMODEW_SIZE;
        BOOL anyPhysical = g_explorerPublishedRetina;
        if (!anyPhysical) {
            for (uint32_t i = 0; i < count; i++) {
                uint8_t *dm = kv->Data + (size_t)i * VULMET_DEVMODEW_SIZE;
                uint32_t w = 0, h = 0;
                memcpy(&w, dm + VULMET_DEVMODEW_OFF_WIDTH, 4);
                memcpy(&h, dm + VULMET_DEVMODEW_OFF_HEIGHT, 4);
                if (w >= logicalW * 2u - 4u && w <= pixelW + 4u &&
                    h >= logicalH * 2u - 4u && h <= pixelH + 4u) {
                    anyPhysical = YES;
                    break;
                }
            }
        }
        if (anyPhysical) {
            uint32_t scaledCount = 0;
            for (uint32_t i = 0; i < count; i++) {
                uint8_t *dm = kv->Data + (size_t)i * VULMET_DEVMODEW_SIZE;
                if (vulmet_scale_devmode_if_retina_oversized(dm, VULMET_DEVMODEW_SIZE,
                                                             logicalW, logicalH, pixelW, pixelH, YES)) {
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
        if (vulmet_scale_rcwork_if_retina_oversized(rect, logicalW, logicalH, pixelW, pixelH,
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
        };
        rebind_image_got(mh, slide, rebinds, 2);
        g_winemacRebound = YES;
        shim_log("rebound winemac.so GOT for per-process RetinaMode (origOpen=%p origQuery=%p)",
                 (void *)g_origNtOpenKeyEx, (void *)g_origNtQueryValueKey);
    } else if (!g_win32uRebound && path_has_suffix(dli.dli_fname, "/win32u.so")) {
        vulmet_rebind_entry_t rebinds[] = {
            { "_NtOpenKeyEx", (void *)hooked_win32u_NtOpenKeyEx, (void **)&g_origNtOpenKeyEx },
            { "_NtQueryValueKey", (void *)hooked_win32u_NtQueryValueKey, (void **)&g_origNtQueryValueKey },
        };
        rebind_image_got(mh, slide, rebinds, 2);
        g_win32uRebound = YES;
        shim_log("rebound win32u.so GOT for per-process display cache scaling (origOpen=%p origQuery=%p)",
                 (void *)g_origNtOpenKeyEx, (void *)g_origNtQueryValueKey);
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
