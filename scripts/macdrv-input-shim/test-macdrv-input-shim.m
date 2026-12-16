/*
 * Deterministic unit test harness for libvulmet_macdrv_input.dylib
 *
 * Exercises the real DYLD-interposed libvulmet_macdrv_input.dylib against mock
 * WineApplicationController / WineConfinementClipCursorHandler / WineWindow
 * objects matching winemac.so's ObjC layout and NSMouseInRect / Retina scaling
 * without moving or hijacking the host mouse cursor.
 *
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef BOOL (*scale_devmode_fn)(uint8_t *, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, BOOL);
typedef BOOL (*scale_rcwork_fn)(int32_t[4], uint32_t, uint32_t, uint32_t, uint32_t, BOOL);
typedef uint32_t (*adj_logpixels_fn)(uint32_t, int, int, BOOL);

#define DEVMODEW_SIZE 220u
#define DEVMODEW_OFF_DMSIZE 0x44u
#define DEVMODEW_OFF_POS_X 0x4cu
#define DEVMODEW_OFF_POS_Y 0x50u
#define DEVMODEW_OFF_WIDTH 0xacu
#define DEVMODEW_OFF_HEIGHT 0xb0u
#define COMPACT_DEVMODEW_SIZE 0x74u
#define COMPACT_DEVMODEW_OFF_WIDTH 0x64u
#define COMPACT_DEVMODEW_OFF_HEIGHT 0x68u

/* Mock NSEvent carrying deterministic CGEventRef, deltaX/Y, timestamp, and button info. */
@interface MockMouseEvent : NSObject {
    CGEventRef _cgEvent;
    CGFloat _dx;
    CGFloat _dy;
    NSTimeInterval _ts;
    NSInteger _button;
    NSEventType _type;
}
- (instancetype)initWithCGPoint:(CGPoint)pt dx:(CGFloat)dx dy:(CGFloat)dy timestamp:(NSTimeInterval)ts type:(NSEventType)type button:(NSInteger)btn;
- (CGEventRef)CGEvent;
- (CGFloat)deltaX;
- (CGFloat)deltaY;
- (NSTimeInterval)timestamp;
- (NSInteger)buttonNumber;
- (NSEventType)type;
@end

@implementation MockMouseEvent
- (instancetype)initWithCGPoint:(CGPoint)pt dx:(CGFloat)dx dy:(CGFloat)dy timestamp:(NSTimeInterval)ts type:(NSEventType)type button:(NSInteger)btn {
    self = [super init];
    if (self) {
        _cgEvent = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, pt, kCGMouseButtonLeft);
        _dx = dx;
        _dy = dy;
        _ts = ts;
        _type = type;
        _button = btn;
    }
    return self;
}
- (void)dealloc {
    if (_cgEvent) CFRelease(_cgEvent);
}
- (CGEventRef)CGEvent { return _cgEvent; }
- (CGFloat)deltaX { return _dx; }
- (CGFloat)deltaY { return _dy; }
- (NSTimeInterval)timestamp { return _ts; }
- (NSInteger)buttonNumber { return _button; }
- (NSEventType)type { return _type; }
@end

@interface WineConfinementClipCursorHandler : NSObject {
    BOOL clippingCursor;
    CGRect cursorClipRect;
}
- (BOOL)clippingCursor;
- (CGRect)cursorClipRect;
- (void)setClipping:(BOOL)c rect:(CGRect)r;
@end

@implementation WineConfinementClipCursorHandler
- (BOOL)clippingCursor { return clippingCursor; }
- (CGRect)cursorClipRect { return cursorClipRect; }
- (void)setClipping:(BOOL)c rect:(CGRect)r { clippingCursor = c; cursorClipRect = r; }
@end

@interface WineApplicationController : NSObject {
    id clipCursorHandler;
    NSTimeInterval lastSetCursorPositionTime;
    CGPoint lastDeliveredLocation;
    BOOL lastEventWasDiscardedPreWarp;
    int deliveredMoveCount;
    int deliveredButtonCount;
}
@property (nonatomic, readonly) CGPoint lastDeliveredLocation;
@property (nonatomic, readonly) BOOL lastEventWasDiscardedPreWarp;
@property (nonatomic, readonly) int deliveredMoveCount;
@property (nonatomic, readonly) int deliveredButtonCount;
- (BOOL)clippingCursor;
- (NSTimeInterval)lastSetCursorPositionTime;
- (BOOL)startClippingCursor:(CGRect)rect;
- (BOOL)stopClippingCursor;
- (BOOL)setCursorPosition:(CGPoint)pos;
- (void)handleMouseMove:(NSEvent *)anEvent;
- (void)handleMouseButton:(NSEvent *)theEvent;
- (void)handleScrollWheel:(NSEvent *)theEvent;
@end

@implementation WineApplicationController
@synthesize lastDeliveredLocation, lastEventWasDiscardedPreWarp, deliveredMoveCount, deliveredButtonCount;

- (instancetype)init {
    self = [super init];
    if (self) {
        clipCursorHandler = [[WineConfinementClipCursorHandler alloc] init];
        lastSetCursorPositionTime = 0.0;
    }
    return self;
}
- (BOOL)clippingCursor { return [clipCursorHandler clippingCursor]; }
- (NSTimeInterval)lastSetCursorPositionTime { return lastSetCursorPositionTime; }
- (BOOL)startClippingCursor:(CGRect)rect {
    [clipCursorHandler setClipping:YES rect:rect];
    return YES;
}
- (BOOL)stopClippingCursor {
    [clipCursorHandler setClipping:NO rect:CGRectZero];
    return YES;
}
- (BOOL)setCursorPosition:(CGPoint)pos {
    (void)pos;
    lastSetCursorPositionTime = [[NSProcessInfo processInfo] systemUptime];
    return YES;
}
- (void)handleMouseMove:(NSEvent *)anEvent {
    lastEventWasDiscardedPreWarp = NO;
    if (lastSetCursorPositionTime > 0.0) {
        if ([anEvent timestamp] <= lastSetCursorPositionTime) {
            lastEventWasDiscardedPreWarp = YES;
            return;
        }
        lastSetCursorPositionTime = 0.0;
    }
    CGEventRef cg = [anEvent CGEvent];
    lastDeliveredLocation = CGEventGetLocation(cg);
    deliveredMoveCount++;
}
- (void)handleMouseButton:(NSEvent *)theEvent {
    CGEventRef cg = [theEvent CGEvent];
    lastDeliveredLocation = CGEventGetLocation(cg);
    deliveredButtonCount++;
}
- (void)handleScrollWheel:(NSEvent *)theEvent {
    (void)theEvent;
}
@end

static int g_failures = 0;
static void check_cond(int cond, const char *name, const char *detail) {
    if (!cond) {
        fprintf(stderr, "[FAIL] %s: %s\n", name, detail);
        g_failures++;
    } else {
        printf("[PASS] %s\n", name);
    }
}

static BOOL approx(CGFloat a, CGFloat b, CGFloat tol) {
    return fabs(a - b) <= tol;
}

int main(void) {
    @autoreleasepool {
        /*
         * Trigger the shim's hook installation after our mock WineApplicationController
         * is registered in the ObjC runtime (dyld constructor runs before main, so call
         * dlopen(NULL, ...) or inspect if hooks already attached via on_image_added).
         */
        WineApplicationController *ctrl = [[WineApplicationController alloc] init];
        NSTimeInterval t = [[NSProcessInfo processInfo] systemUptime] + 10.0;

        /* Screen 1680x945, windowed MHW clip rect (361, 224, 960, 540) -> [361..1321) x [224..764). */
        CGRect winClip = CGRectMake(361.0, 224.0, 960.0, 540.0);
        [ctrl startClippingCursor:winClip];

        /* 1. Normal unpinned mouse movement passes straight through untouched. */
        MockMouseEvent *e1 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(600.0, 400.0) dx:10.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)e1];
        check_cond(approx(ctrl.lastDeliveredLocation.x, 600.0, 0.01) && approx(ctrl.lastDeliveredLocation.y, 400.0, 0.01),
                   "normal_passthrough", "expected (600,400)");

        /* 2. Pushing outward at clipped window right edge (1320, 478) must NOT falsely enter pinned mode. */
        MockMouseEvent *eEdge1 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(1320.0, 478.0) dx:20.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eEdge1];
        MockMouseEvent *eEdge2 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(1320.0, 478.0) dx:15.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eEdge2];
        /* If shim stayed unpinned, a tiny 0.02pt move passes straight through and is not clamped to 1320.75. */
        check_cond(approx(ctrl.lastDeliveredLocation.x, 1320.0, 0.01),
                   "clip_edge_stays_unpinned_no_virtual_override", "shim falsely entered pinned mode at clipped window edge");
        MockMouseEvent *eEdgeBack = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(1310.0, 478.0) dx:-10.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eEdgeBack];
        check_cond(approx(ctrl.lastDeliveredLocation.x, 1310.0, 0.01) && approx(ctrl.lastDeliveredLocation.y, 478.0, 0.01),
                   "clip_edge_no_false_pin", "expected smooth return to (1310,478) without pinned snap");

        /* 3. Interior pinned cursor (Parsec / disassociated hidden cursor at (840, 478)): engages pinned mode and moves to right edge. */
        MockMouseEvent *eCenter = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(840.0, 478.0) dx:0.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eCenter];
        MockMouseEvent *ePin1 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(840.0, 478.0) dx:250.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)ePin1];
        MockMouseEvent *ePin2 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(840.0, 478.0) dx:300.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)ePin2];
        check_cond(approx(ctrl.lastDeliveredLocation.x, 1320.75, 0.05) && approx(ctrl.lastDeliveredLocation.y, 478.0, 0.05),
                   "pinned_reaches_right_edge_clamped", "expected virtual clamped to 1320.75 (exact Retina & 1x right pixel)");

        /* 4. Sub-pixel rawPt jitter near right edge (840.00 -> 840.35) MUST NOT exit pinned mode or snap back to 840! */
        MockMouseEvent *eJitter = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(840.35, 478.20) dx:5.0 dy:2.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eJitter];
        check_cond(ctrl.lastDeliveredLocation.x > 1315.0 && approx(ctrl.lastDeliveredLocation.y, 480.0, 0.5),
                   "pinned_subpixel_jitter_no_snapback", "cursor snapped back toward rawPt instead of staying at edge!");

        /* 5. Opposite-direction single rawPt blip (840.35 -> 835.0 while dx=+10) MUST NOT snap back! */
        MockMouseEvent *eBlip = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(835.0, 478.20) dx:10.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eBlip];
        check_cond(ctrl.lastDeliveredLocation.x > 1315.0,
                   "pinned_incoherent_blip_no_snapback", "incoherent rawPt blip snapped cursor back!");

        /* 6. Top edge clamping (y -> minY + 0.25 = 224.25): passes BOTH CGRectContainsPoint AND flipped NSMouseInRect! */
        MockMouseEvent *eTop = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(835.0, 478.20) dx:0.0 dy:-400.0 timestamp:(t += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eTop];
        CGPoint topPt = ctrl.lastDeliveredLocation;
        CGFloat screenH = 945.0;
        NSRect nsContent = NSMakeRect(361.0, screenH - (224.0 + 540.0), 960.0, 540.0);
        NSPoint flippedTop = NSMakePoint(topPt.x, screenH - topPt.y);
        BOOL inCG = CGRectContainsPoint(winClip, topPt);
        BOOL inNS = NSMouseInRect(flippedTop, nsContent, NO);
        int win32Top1x = (int)floor(topPt.y);
        int win32Top2x = (int)floor(topPt.y * 2.0);
        check_cond(inCG && inNS && win32Top1x == 224 && win32Top2x == 448,
                   "top_edge_retina_and_nsmouseinrect", "top edge failed CGRectContainsPoint/NSMouseInRect or pixel rounding");

        /* 7. Mouse click at edge while rawPt drifted by 1.2pt MUST keep virtualPt at edge (no snap-back). */
        MockMouseEvent *eClick = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(836.2, 478.5) dx:0.0 dy:0.0 timestamp:(t += 0.01) type:NSEventTypeLeftMouseDown button:0];
        [ctrl handleMouseButton:(NSEvent *)eClick];
        check_cond(ctrl.lastDeliveredLocation.x > 1315.0 && approx(ctrl.lastDeliveredLocation.y, 224.25, 0.05),
                   "pinned_edge_click_no_snapback", "edge click snapped back to rawPt!");

        /* 8. setCursorPosition: followed by stale pre-warp NSEvent MUST NOT corrupt pinned state or snap back. */
        NSTimeInterval staleTs = [[NSProcessInfo processInfo] systemUptime] - 0.05;
        [ctrl setCursorPosition:CGPointMake(900.0, 500.0)];
        MockMouseEvent *eStale = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(400.0, 300.0) dx:1.0 dy:0.0 timestamp:staleTs type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eStale];
        check_cond(ctrl.lastEventWasDiscardedPreWarp,
                   "stale_pre_warp_event_ignored", "pre-warp event was not passed cleanly for discard");
        NSTimeInterval postWarpTs = [[NSProcessInfo processInfo] systemUptime] + 1.0;
        MockMouseEvent *ePostWarp = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(900.0, 500.0) dx:25.0 dy:-10.0 timestamp:postWarpTs type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)ePostWarp];
        check_cond(approx(ctrl.lastDeliveredLocation.x, 925.0, 0.1) && approx(ctrl.lastDeliveredLocation.y, 490.0, 0.1),
                   "post_warp_pinned_continues_cleanly", "post-warp pinned move did not integrate from warped position");

        /* 9. Two consecutive coherent OS pointer moves genuinely exit pinned mode smoothly. */
        MockMouseEvent *eUnpin1 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(910.0, 505.0) dx:10.0 dy:5.0 timestamp:(postWarpTs += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eUnpin1];
        MockMouseEvent *eUnpin2 = [[MockMouseEvent alloc] initWithCGPoint:CGPointMake(920.0, 510.0) dx:10.0 dy:5.0 timestamp:(postWarpTs += 0.01) type:NSEventTypeMouseMoved button:0];
        [ctrl handleMouseMove:(NSEvent *)eUnpin2];
        check_cond(approx(ctrl.lastDeliveredLocation.x, 920.0, 0.05) && approx(ctrl.lastDeliveredLocation.y, 510.0, 0.05),
                   "coherent_unpin_exits_smoothly", "two coherent OS pointer moves did not cleanly exit pinned mode");

        /* 10. Per-process RetinaMode DEVMODEW / rc_work / LogPixels scaling helpers */
        scale_devmode_fn scaleDevMode = (scale_devmode_fn)dlsym(RTLD_DEFAULT, "vulmet_scale_devmode_if_retina_oversized");
        scale_rcwork_fn scaleRcWork = (scale_rcwork_fn)dlsym(RTLD_DEFAULT, "vulmet_scale_rcwork_if_retina_oversized");
        adj_logpixels_fn adjLogPixels = (adj_logpixels_fn)dlsym(RTLD_DEFAULT, "vulmet_adjusted_logpixels_for_override");
        check_cond(scaleDevMode != NULL && scaleRcWork != NULL && adjLogPixels != NULL,
                   "retina_override_helpers_exported", "expected helper symbols from libvulmet_macdrv_input.dylib");

        if (scaleDevMode && scaleRcWork && adjLogPixels) {
            uint8_t dm[DEVMODEW_SIZE];
            memset(dm, 0, sizeof(dm));
            uint16_t dmSize = DEVMODEW_SIZE;
            uint32_t w = 3360, h = 1890;
            int32_t px = 0, py = 0;
            memcpy(dm + DEVMODEW_OFF_DMSIZE, &dmSize, 2);
            memcpy(dm + DEVMODEW_OFF_WIDTH, &w, 4);
            memcpy(dm + DEVMODEW_OFF_HEIGHT, &h, 4);
            memcpy(dm + DEVMODEW_OFF_POS_X, &px, 4);
            memcpy(dm + DEVMODEW_OFF_POS_Y, &py, 4);

            BOOL didScale = scaleDevMode(dm, DEVMODEW_SIZE, 1680, 945, 3360, 1890, NO);
            memcpy(&w, dm + DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h, dm + DEVMODEW_OFF_HEIGHT, 4);
            check_cond(didScale && w == 1680 && h == 945,
                       "devmode_retina_3360x1890_halved_to_1680x945", "expected 3360x1890 -> 1680x945");

            /* Compact 116-byte Wine registry Current/Physical/Registry DEVMODEW slice. */
            uint8_t compactDm[COMPACT_DEVMODEW_SIZE];
            memset(compactDm, 0, sizeof(compactDm));
            w = 3360; h = 1890;
            memcpy(compactDm + COMPACT_DEVMODEW_OFF_WIDTH, &w, 4);
            memcpy(compactDm + COMPACT_DEVMODEW_OFF_HEIGHT, &h, 4);
            BOOL didScaleCompact = scaleDevMode(compactDm, COMPACT_DEVMODEW_SIZE, 1680, 945, 3360, 1890, NO);
            memcpy(&w, compactDm + COMPACT_DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h, compactDm + COMPACT_DEVMODEW_OFF_HEIGHT, 4);
            check_cond(didScaleCompact && w == 1680 && h == 945,
                       "compact_devmode_retina_3360x1890_halved_to_1680x945", "expected compact 3360x1890 -> 1680x945");

            /* Compact 148-byte (0x94) Wine registry DEVMODEW slice (full tail starting at dmFields). */
            uint8_t compactDm148[0x94];
            memset(compactDm148, 0, sizeof(compactDm148));
            w = 3360; h = 1890;
            memcpy(compactDm148 + COMPACT_DEVMODEW_OFF_WIDTH, &w, 4);
            memcpy(compactDm148 + COMPACT_DEVMODEW_OFF_HEIGHT, &h, 4);
            BOOL didScaleCompact148 = scaleDevMode(compactDm148, sizeof(compactDm148), 1680, 945, 3360, 1890, NO);
            memcpy(&w, compactDm148 + COMPACT_DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h, compactDm148 + COMPACT_DEVMODEW_OFF_HEIGHT, 4);
            check_cond(didScaleCompact148 && w == 1680 && h == 945,
                       "compact_devmode_148b_retina_3360x1890_halved_to_1680x945", "expected 148b compact 3360x1890 -> 1680x945");

            /* Already logical 1680x945 must NOT be double-halved. */
            BOOL didScaleAgain = scaleDevMode(dm, DEVMODEW_SIZE, 1680, 945, 3360, 1890, NO);
            memcpy(&w, dm + DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h, dm + DEVMODEW_OFF_HEIGHT, 4);
            check_cond(!didScaleAgain && w == 1680 && h == 945,
                       "devmode_logical_1680x945_not_double_halved", "1680x945 must stay 1680x945");

            /* Non-HiDPI 1x display (1920x1080 logical & pixel) must be untouched. */
            w = 1920; h = 1080;
            memcpy(dm + DEVMODEW_OFF_WIDTH, &w, 4);
            memcpy(dm + DEVMODEW_OFF_HEIGHT, &h, 4);
            BOOL didScale1x = scaleDevMode(dm, DEVMODEW_SIZE, 1920, 1080, 1920, 1080, YES);
            check_cond(!didScale1x, "devmode_1x_display_untouched", "1x display must not be halved");

            /* rc_work (0, 50)-(3360, 1890) scales to (0, 25)-(1680, 945). */
            int32_t rc[4] = {0, 50, 3360, 1890};
            BOOL didScaleRc = scaleRcWork(rc, 1680, 945, 3360, 1890, YES);
            check_cond(didScaleRc && rc[0] == 0 && rc[1] == 25 && rc[2] == 1680 && rc[3] == 945,
                       "rcwork_retina_halved_cleanly", "expected (0,25)-(1680,945)");

            /* LogPixels drops >=144 -> 96 only when per-process override switches Retina Y -> N. */
            check_cond(adjLogPixels(144, 1, 0, YES) == 96 &&
                       adjLogPixels(192, 1, 0, YES) == 96 &&
                       adjLogPixels(120, 1, 0, YES) == 120 &&
                       adjLogPixels(144, 1, 1, NO) == 144 &&
                       adjLogPixels(144, 0, 0, NO) == 144,
                       "logpixels_per_process_override_semantics", "unexpected LogPixels adjustment");
        }

        printf("Total failures: %d\n", g_failures);
        return g_failures == 0 ? 0 : 1;
    }
}
