/*
 * Vulmet macOS Wine Input Compatibility Shim (libvulmet_macdrv_input.dylib)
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
 */

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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

static void on_image_added(const struct mach_header *mh, intptr_t vmaddr_slide) {
    (void)mh;
    (void)vmaddr_slide;
    if (g_hooksInstalled) return;
    if (objc_getClass("WineApplicationController") != Nil) {
        try_install_hooks();
    }
}

__attribute__((constructor))
static void vulmet_macdrv_input_init(void) {
    _dyld_register_func_for_add_image(on_image_added);
}
