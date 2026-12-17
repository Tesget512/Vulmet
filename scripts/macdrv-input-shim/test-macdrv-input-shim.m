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
typedef uint32_t (*adj_logpixels_display_fn)(uint32_t, int, int, BOOL, BOOL);
typedef uint32_t (*adj_monitor_dpi_display_fn)(uint32_t, uint32_t, int, int, BOOL, BOOL);
typedef CGRect (*clamp_window_frame_fn)(CGRect, CGRect, CGRect, CGFloat, CGFloat, BOOL, BOOL);
typedef BOOL (*is_decorated_windowed_fn)(BOOL, BOOL, BOOL, uint32_t);
typedef BOOL (*display_mode_is_hidpi_fn)(uint32_t, uint32_t, uint32_t, uint32_t);
typedef BOOL (*parse_init_mode_unit_fn)(const uint16_t *, size_t, uint32_t *);
typedef int (*decide_init_mode_action_fn)(uint32_t, uint32_t, uint32_t, uint32_t, BOOL, uint32_t, uint32_t, uint32_t, uint32_t);
typedef int32_t (*write_partial_dword_fn)(void *, uint32_t, uint32_t, uint32_t *);
typedef int32_t (*write_partial_sz_fn)(void *, uint32_t, const uint16_t *, size_t, uint32_t *);

#define INIT_MODE_PASSTHROUGH     0
#define INIT_MODE_SUPPRESS        1
#define INIT_MODE_SYNTHESIZE_LIVE 2
#define TEST_STATUS_SUCCESS         ((int32_t)0)
#define TEST_STATUS_BUFFER_OVERFLOW ((int32_t)0x80000005u)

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
    int setRetinaModeCalls;
    BOOL lastRetinaModeValue;
    int reconfigCallbackCalls;
}
@property (nonatomic, readonly) CGPoint lastDeliveredLocation;
@property (nonatomic, readonly) BOOL lastEventWasDiscardedPreWarp;
@property (nonatomic, readonly) int deliveredMoveCount;
@property (nonatomic, readonly) int deliveredButtonCount;
@property (nonatomic, readonly) int setRetinaModeCalls;
@property (nonatomic, readonly) BOOL lastRetinaModeValue;
@property (nonatomic, readonly) int reconfigCallbackCalls;
+ (instancetype)sharedController;
- (BOOL)clippingCursor;
- (NSTimeInterval)lastSetCursorPositionTime;
- (BOOL)startClippingCursor:(CGRect)rect;
- (BOOL)stopClippingCursor;
- (BOOL)setCursorPosition:(CGPoint)pos;
- (void)setRetinaMode:(BOOL)mode;
- (void)cgDisplay:(CGDirectDisplayID)display wasReconfiguredWithFlags:(CGDisplayChangeSummaryFlags)flags;
- (void)handleMouseMove:(NSEvent *)anEvent;
- (void)handleMouseButton:(NSEvent *)theEvent;
- (void)handleScrollWheel:(NSEvent *)theEvent;
@end

@implementation WineApplicationController
@synthesize lastDeliveredLocation, lastEventWasDiscardedPreWarp, deliveredMoveCount, deliveredButtonCount,
            setRetinaModeCalls, lastRetinaModeValue, reconfigCallbackCalls;

+ (instancetype)sharedController {
    static WineApplicationController *s_ctrl = nil;
    if (!s_ctrl) {
        s_ctrl = [[WineApplicationController alloc] init];
    }
    return s_ctrl;
}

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
- (void)setRetinaMode:(BOOL)mode {
    setRetinaModeCalls++;
    lastRetinaModeValue = mode;
}
- (void)cgDisplay:(CGDirectDisplayID)display wasReconfiguredWithFlags:(CGDisplayChangeSummaryFlags)flags {
    (void)display;
    (void)flags;
    reconfigCallbackCalls++;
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
        adj_logpixels_display_fn adjLogPixelsDisp = (adj_logpixels_display_fn)dlsym(RTLD_DEFAULT, "vulmet_adjusted_logpixels_for_display");
        adj_monitor_dpi_display_fn adjMonitorDpiDisp = (adj_monitor_dpi_display_fn)dlsym(RTLD_DEFAULT, "vulmet_adjusted_monitor_dpi_for_display");
        clamp_window_frame_fn clampFrame = (clamp_window_frame_fn)dlsym(RTLD_DEFAULT, "vulmet_clamp_window_frame_for_logical_screen");
        is_decorated_windowed_fn isDecoratedWindowed = (is_decorated_windowed_fn)dlsym(RTLD_DEFAULT, "vulmet_window_is_decorated_windowed");
        check_cond(scaleDevMode != NULL && scaleRcWork != NULL && adjLogPixels != NULL &&
                   adjLogPixelsDisp != NULL && adjMonitorDpiDisp != NULL &&
                   clampFrame != NULL && isDecoratedWindowed != NULL,
                   "retina_override_helpers_exported", "expected helper symbols from libvulmet_macdrv_input.dylib");

        if (scaleDevMode && scaleRcWork && adjLogPixels && clampFrame) {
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

            /* Already-logical rc_work (0, 30)-(1680, 878) MUST NOT be double-halved even if explorerPublishedRetina=YES. */
            int32_t rcLogical[4] = {0, 30, 1680, 878};
            BOOL didDoubleScaleRc = scaleRcWork(rcLogical, 1680, 945, 3360, 1890, YES);
            check_cond(!didDoubleScaleRc && rcLogical[0] == 0 && rcLogical[1] == 30 && rcLogical[2] == 1680 && rcLogical[3] == 878,
                       "rcwork_logical_not_double_halved", "logical rc_work must never be halved again");

            /* Fractional HiDPI scale (e.g. 1.5x: 1600x900 logical / 2400x1350 physical) scales dynamically. */
            uint8_t dm15[DEVMODEW_SIZE];
            memset(dm15, 0, sizeof(dm15));
            uint16_t dm15Size = DEVMODEW_SIZE;
            uint32_t w15 = 2400, h15 = 1350;
            memcpy(dm15 + DEVMODEW_OFF_DMSIZE, &dm15Size, 2);
            memcpy(dm15 + DEVMODEW_OFF_WIDTH, &w15, 4);
            memcpy(dm15 + DEVMODEW_OFF_HEIGHT, &h15, 4);
            BOOL didScale15 = scaleDevMode(dm15, DEVMODEW_SIZE, 1600, 900, 2400, 1350, NO);
            memcpy(&w15, dm15 + DEVMODEW_OFF_WIDTH, 4);
            memcpy(&h15, dm15 + DEVMODEW_OFF_HEIGHT, 4);
            check_cond(didScale15 && w15 == 1600 && h15 == 900,
                       "devmode_dynamic_1_5x_scale", "expected 2400x1350 -> 1600x900 on 1.5x display");

            /* Modes array oversized mode (e.g. 2560x1440 on 1680x945 2x) scales cleanly with forceHalve=YES. */
            uint32_t wMode = 2560, hMode = 1440;
            memcpy(dm + DEVMODEW_OFF_WIDTH, &wMode, 4);
            memcpy(dm + DEVMODEW_OFF_HEIGHT, &hMode, 4);
            BOOL didScaleOversizedMode = scaleDevMode(dm, DEVMODEW_SIZE, 1680, 945, 3360, 1890, YES);
            memcpy(&wMode, dm + DEVMODEW_OFF_WIDTH, 4);
            memcpy(&hMode, dm + DEVMODEW_OFF_HEIGHT, 4);
            check_cond(didScaleOversizedMode && wMode == 1280 && hMode == 720,
                       "modes_array_oversized_2560x1440_scaled_to_1280x720", "expected 2560x1440 -> 1280x720");

            /* LogPixels drops >=144 -> 96 only when per-process override switches Retina Y -> N. */
            check_cond(adjLogPixels(144, 1, 0, YES) == 96 &&
                       adjLogPixels(192, 1, 0, YES) == 96 &&
                       adjLogPixels(120, 1, 0, YES) == 120 &&
                       adjLogPixels(144, 1, 1, NO) == 144 &&
                       adjLogPixels(144, 0, 0, NO) == 144,
                       "logpixels_per_process_override_semantics", "unexpected LogPixels adjustment");

            if (adjLogPixelsDisp && adjMonitorDpiDisp) {
                /* 1x non-HiDPI + RetinaMode=Y container drops >=144 -> 96 (matching 100% DPI),
                 * while leaving <144 (e.g. 96, 120) untouched. */
                check_cond(adjLogPixelsDisp(144, 1, 1, NO, NO) == 96 &&
                           adjLogPixelsDisp(192, 1, 1, NO, NO) == 96 &&
                           adjLogPixelsDisp(120, 1, 1, NO, NO) == 120 &&
                           adjLogPixelsDisp(96, 1, 1, NO, NO) == 96 &&
                           adjLogPixelsDisp(144, 1, 1, YES, NO) == 96,
                           "logpixels_1x_non_hidpi_retina_y_drops_to_96",
                           "expected 1x non-HiDPI + RetinaMode=Y to fall back >=144 -> 96");

                /* True 2x HiDPI + RetinaMode=Y preserves 144 / 192 untouched. */
                check_cond(adjLogPixelsDisp(144, 1, 1, NO, YES) == 144 &&
                           adjLogPixelsDisp(192, 1, 1, NO, YES) == 192 &&
                           adjLogPixelsDisp(96, 1, 1, NO, YES) == 96 &&
                           adjLogPixelsDisp(144, 1, 1, YES, YES) == 144,
                           "logpixels_2x_hidpi_retina_y_preserves_144",
                           "expected true 2x HiDPI + RetinaMode=Y to preserve 144/192");

                /* RetinaMode=N container NEVER interferes with user-configured LogPixels on 1x or 2x. */
                check_cond(adjLogPixelsDisp(144, 0, 0, NO, NO) == 144 &&
                           adjLogPixelsDisp(192, 0, 0, NO, NO) == 192 &&
                           adjLogPixelsDisp(144, 0, 0, NO, YES) == 144 &&
                           adjLogPixelsDisp(144, 0, 1, YES, NO) == 144 &&
                           adjLogPixelsDisp(144, 1, 0, YES, YES) == 96 &&
                           adjLogPixelsDisp(144, 1, 0, YES, NO) == 96,
                           "logpixels_retina_n_container_untouched_and_override_preserved",
                           "RetinaMode=N container custom DPI must stay untouched and AppDefaults override must work");

                /* Display-cache "Dpi" (used by GetDpiForMonitor) tracks live 1x/2x transitions:
                 * - 2x -> 1x: stale Dpi=144 drops to 96.
                 * - 1x -> 2x: stale Dpi=96 reconciles to processLogPixels=144 on 2x, while
                 *   preserving genuine 96-DPI prefix (processLogPixels=96) and RetinaMode=N containers. */
                check_cond(adjMonitorDpiDisp(144, 96, 1, 1, NO, NO) == 96 &&
                           adjMonitorDpiDisp(96, 144, 1, 1, NO, YES) == 144 &&
                           adjMonitorDpiDisp(96, 96, 1, 1, NO, YES) == 96 &&
                           adjMonitorDpiDisp(144, 144, 1, 1, NO, YES) == 144 &&
                           adjMonitorDpiDisp(144, 144, 0, 0, NO, NO) == 144 &&
                           adjMonitorDpiDisp(144, 96, 1, 0, YES, YES) == 96,
                           "monitor_dpi_cache_1x_2x_reconciliation",
                           "unexpected display-cache Dpi adjustment across 1x/2x or RetinaMode=N");
            }

            /* Window frame clamping on 1680x945 logical screen (30pt menu bar, 67pt Dock -> visibleFrame 1680x848). */
            CGRect scr = CGRectMake(0, 0, 1680, 945);
            CGRect vis = CGRectMake(0, 67, 1680, 848);

            /* 1) Oversized borderless window (3360x1890 or 1920x1080) snaps flush to 1680x945. */
            CGRect b1 = clampFrame(CGRectMake(0, 0, 3360, 1890), scr, vis, 0, 0, NO, NO);
            CGRect b2 = clampFrame(CGRectMake(0, -135, 1920, 1080), scr, vis, 0, 0, NO, NO);
            check_cond(CGRectEqualToRect(b1, scr) && CGRectEqualToRect(b2, scr),
                       "borderless_oversized_snaps_flush_to_logical_screen", "expected flush (0,0,1680,945)");

            /* 2) Exact borderless 1680x945 stays flush at (0,0,1680,945). */
            CGRect b3 = clampFrame(CGRectMake(0, 0, 1680, 945), scr, vis, 0, 0, NO, NO);
            check_cond(CGRectEqualToRect(b3, scr),
                       "borderless_exact_1680x945_stays_flush", "expected exact (0,0,1680,945)");

            /* 3) Legacy oversized titled windowed config (1920x1080 + 6x32 chrome = 1926x1112) fits visibleFrame preserving 16:9 and centered. */
            CGRect w1 = clampFrame(CGRectMake(40, -197, 1926, 1112), scr, vis, 6, 32, YES, NO);
            CGFloat w1ClientW = w1.size.width - 6.0;
            CGFloat w1ClientH = w1.size.height - 32.0;
            double aspectErr = fabs((w1ClientW / w1ClientH) - (16.0 / 9.0));
            check_cond(w1.origin.x >= vis.origin.x && CGRectGetMaxX(w1) <= CGRectGetMaxX(vis) &&
                       w1.origin.y >= vis.origin.y && CGRectGetMaxY(w1) <= CGRectGetMaxY(vis) &&
                       aspectErr < 0.02 && w1ClientW >= 1400.0,
                       "titled_oversized_1920x1080_fits_visible_preserving_aspect",
                       "expected proportional centered fit inside 1680x848 visibleFrame");

            /* 4) Normal titled window (1280x720 + 6x32 = 1286x752) preserves exact size and stays inside visibleFrame. */
            CGRect w2 = clampFrame(CGRectMake(500, 100, 1286, 752), scr, vis, 6, 32, YES, NO);
            check_cond(fabs(w2.size.width - 1286.0) < 0.5 && fabs(w2.size.height - 752.0) < 0.5 &&
                       CGRectGetMaxX(w2) <= CGRectGetMaxX(vis) && w2.origin.y >= vis.origin.y,
                       "titled_1280x720_preserves_size_and_shifts_in_bounds",
                       "expected exact 1286x752 shifted within visibleFrame");

            /* 5) Native macOS fullscreen is never modified. */
            CGRect fsReq = CGRectMake(0, 0, 1920, 1080);
            CGRect fsOut = clampFrame(fsReq, scr, vis, 0, 0, NO, YES);
            check_cond(CGRectEqualToRect(fsOut, fsReq),
                       "fullscreen_frame_passthrough", "fullscreen window must pass through untouched");

            /* 6) Secondary monitor at x=1680 (1920x1080 1x) clamps to secondary monitor bounds. */
            CGRect scr2 = CGRectMake(1680, 0, 1920, 1080);
            CGRect vis2 = CGRectMake(1680, 0, 1920, 1050);
            CGRect bSec = clampFrame(CGRectMake(1680, 0, 2560, 1440), scr2, vis2, 0, 0, NO, NO);
            check_cond(CGRectEqualToRect(bSec, scr2),
                       "secondary_monitor_borderless_snaps_to_secondary_screen",
                       "expected flush snap to secondary monitor (1680,0,1920,1080)");

            /* 7) Win32-decorated windowed mode (WS_CAPTION / WS_THICKFRAME) inside borderless NSWindow
             * with hasShadow=NO (unmanaged Win32 chrome, e.g. MHW windowed) must classify as windowed,
             * while pure WS_POPUP borderless fullscreen must classify as borderless. */
            if (isDecoratedWindowed) {
                BOOL mhwWindowed = isDecoratedWindowed(NO, NO, YES, 0x14CA0000u); /* WS_VISIBLE|WS_CLIPSIBLINGS|WS_CAPTION|WS_SYSMENU|WS_MINIMIZEBOX */
                BOOL thickWindowed = isDecoratedWindowed(NO, NO, YES, 0x90040000u); /* WS_POPUP|WS_VISIBLE|WS_THICKFRAME */
                BOOL nativeTitled = isDecoratedWindowed(YES, YES, NO, 0u);
                BOOL popupBorderless = isDecoratedWindowed(NO, NO, YES, 0x96000000u); /* WS_POPUP|WS_VISIBLE|WS_CLIPCHILDREN|WS_CLIPSIBLINGS */
                BOOL popupBareBorder = isDecoratedWindowed(NO, NO, YES, 0x90800000u); /* WS_POPUP|WS_VISIBLE|WS_BORDER */
                check_cond(mhwWindowed && thickWindowed && nativeTitled && !popupBorderless && !popupBareBorder,
                           "win32_decorated_windowed_vs_popup_borderless_classification",
                           "unexpected decorated windowed vs WS_POPUP borderless classification");
            }

            /* 8) 1600x900 + 6x32 Win32 chrome (1606x932) exceeds 1680x848 visibleFrame vertically:
             * must fit cleanly inside visibleFrame (no Menu Bar / Dock overlap) preserving 16:9. */
            CGRect w1600 = clampFrame(CGRectMake(200, -99, 1606, 932), scr, vis, 6, 32, YES, NO);
            CGFloat w1600CW = w1600.size.width - 6.0;
            CGFloat w1600CH = w1600.size.height - 32.0;
            double aspectErr1600 = fabs((w1600CW / w1600CH) - (16.0 / 9.0));
            check_cond(w1600.origin.x >= vis.origin.x && CGRectGetMaxX(w1600) <= CGRectGetMaxX(vis) &&
                       w1600.origin.y >= vis.origin.y && CGRectGetMaxY(w1600) <= CGRectGetMaxY(vis) &&
                       aspectErr1600 < 0.02,
                       "win32_1600x900_windowed_fits_visible_without_menubar_or_dock_overlap",
                       "expected 1606x932 windowed frame to fit inside 1680x848 visibleFrame");
        }

        /* 10. v1.4.0 1x non-HiDPI anti-mis-doubling & dynamic 1x <-> 2x Initial Display Mode guard. */
        display_mode_is_hidpi_fn isHiDPI =
            (display_mode_is_hidpi_fn)dlsym(RTLD_DEFAULT, "vulmet_display_mode_is_hidpi");
        parse_init_mode_unit_fn parseUnit =
            (parse_init_mode_unit_fn)dlsym(RTLD_DEFAULT, "vulmet_parse_initial_display_mode_unit");
        decide_init_mode_action_fn decideAction =
            (decide_init_mode_action_fn)dlsym(RTLD_DEFAULT, "vulmet_decide_initial_display_mode_action");
        write_partial_dword_fn writeDword =
            (write_partial_dword_fn)dlsym(RTLD_DEFAULT, "vulmet_write_partial_reg_dword");
        write_partial_sz_fn writeSz =
            (write_partial_sz_fn)dlsym(RTLD_DEFAULT, "vulmet_write_partial_reg_sz_utf16");
        check_cond(isHiDPI != NULL && parseUnit != NULL && decideAction != NULL &&
                   writeDword != NULL && writeSz != NULL,
                   "v140_initial_mode_guard_helpers_exported",
                   "expected v1.4.0 1x guard helper symbols from libvulmet_macdrv_input.dylib");

        if (isHiDPI && parseUnit && decideAction && writeDword && writeSz) {
            /* 1x vs HiDPI classification. */
            check_cond(!isHiDPI(1920, 1080, 1920, 1080) &&
                       !isHiDPI(1680, 944, 1680, 944) &&
                       !isHiDPI(0, 1080, 1920, 1080) &&
                       !isHiDPI(1920, 1080, 0, 0) &&
                       isHiDPI(1680, 945, 3360, 1890) &&
                       isHiDPI(1600, 900, 2400, 1350),
                       "hidpi_vs_1x_classification",
                       "1x and zero modes must return NO; 2x and 1.5x HiDPI modes must return YES");

            /* Registry path parsing for Initial Display Mode\Display 0x<hex>. */
            const char *p0 = "\\Registry\\Machine\\Software\\Wine\\Mac Driver\\Initial Display Mode\\Display 0x00000000";
            const char *p1 = "\\registry\\machine\\software\\wine\\mac driver\\initial display mode\\display 0x0000001A";
            const char *pRel = "Initial Display Mode\\Display 0x3";
            const char *pOther = "\\Registry\\Machine\\Software\\Wine\\Mac Driver";
            const char *pBadHex = "\\Registry\\Machine\\Software\\Wine\\Mac Driver\\Initial Display Mode\\Display 0x12G4";
            const char *pEmptyHex = "\\Registry\\Machine\\Software\\Wine\\Mac Driver\\Initial Display Mode\\Display 0x";
            const char *pTooLong = "\\Registry\\Machine\\Software\\Wine\\Mac Driver\\Initial Display Mode\\Display 0x123456789";
            uint16_t w0[128], w1[128], wRel[64], wOther[64], wBad[128], wEmpty[128], wLong[128];
            size_t l0 = strlen(p0), l1 = strlen(p1), lRel = strlen(pRel), lOther = strlen(pOther),
                   lBad = strlen(pBadHex), lEmpty = strlen(pEmptyHex), lLong = strlen(pTooLong);
            for (size_t i = 0; i < l0; i++) w0[i] = (uint16_t)(unsigned char)p0[i];
            for (size_t i = 0; i < l1; i++) w1[i] = (uint16_t)(unsigned char)p1[i];
            for (size_t i = 0; i < lRel; i++) wRel[i] = (uint16_t)(unsigned char)pRel[i];
            for (size_t i = 0; i < lOther; i++) wOther[i] = (uint16_t)(unsigned char)pOther[i];
            for (size_t i = 0; i < lBad; i++) wBad[i] = (uint16_t)(unsigned char)pBadHex[i];
            for (size_t i = 0; i < lEmpty; i++) wEmpty[i] = (uint16_t)(unsigned char)pEmptyHex[i];
            for (size_t i = 0; i < lLong; i++) wLong[i] = (uint16_t)(unsigned char)pTooLong[i];

            uint32_t u0 = 99u, u1 = 0u, uRel = 0u, uTmp = 0u;
            check_cond(parseUnit(w0, l0, &u0) && u0 == 0u &&
                       parseUnit(w1, l1, &u1) && u1 == 0x1au &&
                       parseUnit(wRel, lRel, &uRel) && uRel == 3u &&
                       !parseUnit(wOther, lOther, &uTmp) &&
                       !parseUnit(wBad, lBad, &uTmp) &&
                       !parseUnit(wEmpty, lEmpty, &uTmp) &&
                       !parseUnit(wLong, lLong, &uTmp),
                       "parse_initial_display_mode_unit_cases",
                       "Initial Display Mode unit parser mishandled valid or malformed paths");

            /* Policy matrix:
             * 1) 1x 1920x1080 at startup -> SUPPRESS (prevents 3840x2160 fabrication & keeps 1920x1080 Safe).
             * 2) 1x 1680x944 after 2x -> 1x switch -> SUPPRESS (prevents 3360x1888 fabrication).
             * 3) True 2x 1680x945/3360x1890 matching stored 2x -> PASSTHROUGH untouched.
             * 4) Dynamic 1x -> 2x switch (stored 1920x1080/1920x1080, live 1680x945/3360x1890) -> SYNTHESIZE_LIVE.
             * 5) Dynamic 2x -> different 2x switch -> SYNTHESIZE_LIVE.
             * 6) True 2x live with missing stored values -> SYNTHESIZE_LIVE.
             * 7) Zero/invalid live dims -> PASSTHROUGH (fail-safe). */
            int a1xStart = decideAction(1920, 1080, 1920, 1080, YES, 1920, 1080, 1920, 1080);
            int a2xTo1x  = decideAction(1680, 944, 1680, 944, YES, 1680, 945, 3360, 1890);
            int a2xMatch = decideAction(1680, 945, 3360, 1890, YES, 1680, 945, 3360, 1890);
            int a1xTo2x  = decideAction(1680, 945, 3360, 1890, YES, 1920, 1080, 1920, 1080);
            int a2xTo2x  = decideAction(1440, 810, 2880, 1620, YES, 1680, 945, 3360, 1890);
            int a2xNoReg = decideAction(1680, 945, 3360, 1890, NO, 0, 0, 0, 0);
            int aInvalid = decideAction(0, 0, 0, 0, YES, 1680, 945, 3360, 1890);
            check_cond(a1xStart == INIT_MODE_SUPPRESS &&
                       a2xTo1x  == INIT_MODE_SUPPRESS &&
                       a2xMatch == INIT_MODE_PASSTHROUGH &&
                       a1xTo2x  == INIT_MODE_SYNTHESIZE_LIVE &&
                       a2xTo2x  == INIT_MODE_SYNTHESIZE_LIVE &&
                       a2xNoReg == INIT_MODE_SYNTHESIZE_LIVE &&
                       aInvalid == INIT_MODE_PASSTHROUGH,
                       "initial_display_mode_policy_matrix",
                       "unexpected Initial Display Mode decision for 1x, 2x, dynamic switch, or invalid dims");

            /* KEY_VALUE_PARTIAL_INFORMATION encoding & buffer-overflow checks. */
            uint8_t dwBuf[32];
            memset(dwBuf, 0xaa, sizeof(dwBuf));
            uint32_t resLen = 0;
            int32_t stShort = writeDword(dwBuf, 12u, 3360u, &resLen);
            int32_t stOk = writeDword(dwBuf, sizeof(dwBuf), 3360u, &resLen);
            uint32_t typeOut = 0, dataLenOut = 0, valOut = 0;
            memcpy(&typeOut, dwBuf + 4, 4);
            memcpy(&dataLenOut, dwBuf + 8, 4);
            memcpy(&valOut, dwBuf + 12, 4);
            check_cond(stShort == TEST_STATUS_BUFFER_OVERFLOW &&
                       stOk == TEST_STATUS_SUCCESS && resLen == 16u &&
                       typeOut == 4u && dataLenOut == 4u && valOut == 3360u,
                       "partial_reg_dword_encoding_and_overflow",
                       "REG_DWORD partial info encoding or overflow status mismatch");

            const uint16_t encW[4] = {'R','G','B','A'};
            uint8_t szBuf[32];
            memset(szBuf, 0xbb, sizeof(szBuf));
            uint32_t szRes = 0;
            int32_t szShort = writeSz(szBuf, 20u, encW, 4u, &szRes);
            int32_t szOk = writeSz(szBuf, sizeof(szBuf), encW, 4u, &szRes);
            uint32_t szType = 0, szDataLen = 0;
            uint16_t szTail = 0xffffu;
            memcpy(&szType, szBuf + 4, 4);
            memcpy(&szDataLen, szBuf + 8, 4);
            memcpy(&szTail, szBuf + 12 + 8, 2);
            check_cond(szShort == TEST_STATUS_BUFFER_OVERFLOW && szRes == 22u &&
                       szOk == TEST_STATUS_SUCCESS && szType == 1u &&
                       szDataLen == 10u && szTail == 0u,
                       "partial_reg_sz_utf16_encoding_and_overflow",
                       "REG_SZ UTF-16 partial info encoding or NUL termination mismatch");

            /* Swizzled sharedController & cgDisplay:wasReconfiguredWithFlags: forward cleanly. */
            WineApplicationController *shared = [WineApplicationController sharedController];
            [shared cgDisplay:CGMainDisplayID() wasReconfiguredWithFlags:kCGDisplaySetModeFlag];
            check_cond(shared != nil && shared.reconfigCallbackCalls == 1,
                       "swizzled_shared_controller_and_reconfig_forward_cleanly",
                       "swizzled sharedController or cgDisplay:wasReconfiguredWithFlags: failed to forward");
        }

        printf("Total failures: %d\n", g_failures);
        return g_failures == 0 ? 0 : 1;
    }
}
