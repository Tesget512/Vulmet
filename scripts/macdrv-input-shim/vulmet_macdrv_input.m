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

/* Original IMPs */
static void (*g_origHandleMouseMove)(id, SEL, NSEvent *) = NULL;
static void (*g_origHandleMouseButton)(id, SEL, NSEvent *) = NULL;
static void (*g_origHandleScrollWheel)(id, SEL, NSEvent *) = NULL;
static BOOL (*g_origSetCursorPosition)(id, SEL, CGPoint) = NULL;
static NSPoint (*g_origMouseLocation)(id, SEL) = NULL;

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

static CGFloat primary_screen_height(void) {
    NSArray<NSScreen *> *screens = [NSScreen screens];
    if (screens.count > 0) {
        return screens[0].frame.size.height;
    }
    return (CGFloat)CGDisplayPixelsHigh(CGMainDisplayID());
}

static CGPoint cgpoint_from_nspoint(NSPoint nsPt) {
    return CGPointMake(nsPt.x, primary_screen_height() - nsPt.y);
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

static CGPoint clamp_point_to_rect(CGPoint pt, CGRect rect) {
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) return pt;
    CGFloat minX = CGRectGetMinX(rect);
    CGFloat minY = CGRectGetMinY(rect);
    CGFloat maxX = CGRectGetMaxX(rect) - 1.0;
    CGFloat maxY = CGRectGetMaxY(rect) - 1.0;
    if (maxX < minX) maxX = minX;
    if (maxY < minY) maxY = minY;
    if (pt.x < minX) pt.x = minX;
    if (pt.x > maxX) pt.x = maxX;
    if (pt.y < minY) pt.y = minY;
    if (pt.y > maxY) pt.y = maxY;
    return pt;
}

static CGPoint clamp_virtual_point(id controller, CGPoint pt, CGPoint fallbackRef) {
    SEL clipSel = NSSelectorFromString(@"clippingCursor");
    if ([controller respondsToSelector:clipSel]) {
        BOOL clipping = ((BOOL (*)(id, SEL))objc_msgSend)(controller, clipSel);
        if (clipping) {
            Ivar handlerIvar = class_getInstanceVariable([controller class], "clipCursorHandler");
            if (handlerIvar) {
                id handler = object_getIvar(controller, handlerIvar);
                SEL rectSel = NSSelectorFromString(@"cursorClipRect");
                if (handler && [handler respondsToSelector:rectSel]) {
#if defined(__x86_64__)
                    CGRect clipRect = ((CGRect (*)(id, SEL))objc_msgSend_stret)(handler, rectSel);
#else
                    CGRect clipRect = ((CGRect (*)(id, SEL))objc_msgSend)(handler, rectSel);
#endif
                    if (!CGRectIsEmpty(clipRect) && !CGRectIsInfinite(clipRect)) {
                        return clamp_point_to_rect(pt, clipRect);
                    }
                }
            }
        }
    }
    return clamp_point_to_rect(pt, desktop_cg_bounds_for_point(fallbackRef));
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
    { (const void *)vulmet_dlopen, (const void *)dlopen }
};

static NSPoint swizzled_mouseLocation(id self, SEL _cmd) {
    if (g_pinnedMode && [NSThread isMainThread]) {
        return nspoint_from_cgpoint(g_virtualPt);
    }
    return g_origMouseLocation(self, _cmd);
}

static BOOL swizzled_setCursorPosition(id self, SEL _cmd, CGPoint pos) {
    BOOL ok = g_origSetCursorPosition(self, _cmd, pos);
    if (ok && [NSThread isMainThread]) {
        g_virtualPt = pos;
        if (g_origMouseLocation) {
            NSPoint ns = g_origMouseLocation([NSEvent class], @selector(mouseLocation));
            g_lastRawPt = cgpoint_from_nspoint(ns);
            g_hasLastRawPt = YES;
        } else {
            g_lastRawPt = pos;
            g_hasLastRawPt = YES;
        }
        if (g_logCount < 60) {
            g_logCount++;
            shim_log("setCursorPosition=(%.2f,%.2f) synced raw=(%.2f,%.2f) pinned=%d",
                     pos.x, pos.y, g_lastRawPt.x, g_lastRawPt.y, (int)g_pinnedMode);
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
    CGPoint rawPt = CGEventGetLocation(cg);
    CGFloat dx = [anEvent deltaX];
    CGFloat dy = [anEvent deltaY];
    BOOL hasDelta = (fabs(dx) > 0.001 || fabs(dy) > 0.001);
    BOOL rawMoved = !g_hasLastRawPt ||
                    (fabs(rawPt.x - g_lastRawPt.x) >= 0.01) ||
                    (fabs(rawPt.y - g_lastRawPt.y) >= 0.01);

    if (rawMoved) {
        if (g_pinnedMode) {
            shim_log("exiting pinned-cursor mode: raw moved (%.2f,%.2f)->(%.2f,%.2f)",
                     g_lastRawPt.x, g_lastRawPt.y, rawPt.x, rawPt.y);
        }
        g_pinnedMode = NO;
        g_lastRawPt = rawPt;
        g_hasLastRawPt = YES;
        g_virtualPt = rawPt;
        g_origHandleMouseMove(self, _cmd, anEvent);
        return;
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

    /* Ignore standard screen-edge pinning when cursor is already on the boundary and pushing outward
     * if we are not already in interior pinned mode (stock winemac.drv handles edge pinning natively). */
    if (!g_pinnedMode) {
        CGRect bounds = desktop_cg_bounds_for_point(rawPt);
        CGPoint step = CGPointMake(rawPt.x + (dx > 0.001 ? 1.0 : (dx < -0.001 ? -1.0 : 0.0)),
                                   rawPt.y + (dy > 0.001 ? 1.0 : (dy < -0.001 ? -1.0 : 0.0)));
        if (!CGRectContainsPoint(bounds, step)) {
            g_origHandleMouseMove(self, _cmd, anEvent);
            return;
        }
        g_pinnedMode = YES;
        g_virtualPt = rawPt;
        shim_log("entering pinned-cursor mode at raw=(%.2f,%.2f) first delta=(%.2f,%.2f)",
                 rawPt.x, rawPt.y, dx, dy);
    }

    CGPoint nextPt = CGPointMake(g_virtualPt.x + dx, g_virtualPt.y + dy);
    g_virtualPt = clamp_virtual_point(self, nextPt, rawPt);

    if (g_logCount < 60) {
        g_logCount++;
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
    BOOL rawMoved = !g_hasLastRawPt ||
                    (fabs(rawPt.x - g_lastRawPt.x) >= 0.5) ||
                    (fabs(rawPt.y - g_lastRawPt.y) >= 0.5);

    if (rawMoved) {
        g_pinnedMode = NO;
        g_lastRawPt = rawPt;
        g_hasLastRawPt = YES;
        g_virtualPt = rawPt;
        g_origHandleMouseButton(self, _cmd, theEvent);
        return;
    }

    if (g_pinnedMode) {
        if (g_logCount < 60) {
            g_logCount++;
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
    if (mMouseLoc) {
        g_origMouseLocation = (NSPoint (*)(id, SEL))method_setImplementation(mMouseLoc, (IMP)swizzled_mouseLocation);
    }

    g_hooksInstalled = (g_origHandleMouseMove != NULL);
    shim_log("installed winemac.drv hooks: move=%p btn=%p scroll=%p setPos=%p mouseLoc=%p",
             (void *)g_origHandleMouseMove, (void *)g_origHandleMouseButton,
             (void *)g_origHandleScrollWheel, (void *)g_origSetCursorPosition,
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
