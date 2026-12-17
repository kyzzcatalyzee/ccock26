#import "PACC.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>

#ifdef __cplusplus
extern "C" {
#endif
BOOL PACCLIQIsActive(void);
BOOL PACCLayerIn2x2Module(CALayer *layer, CGFloat *outRadius);   // defined in tweak.xm
id PACCLIQBuildGlassFilter(void);
#ifdef __cplusplus
}
#endif

typedef struct CCUILayoutSize  { NSUInteger width;  NSUInteger height; } CCUILayoutSize;
typedef struct CCUILayoutPoint { NSUInteger x;      NSUInteger y;      } CCUILayoutPoint;
typedef struct CCUILayoutRect  { CCUILayoutPoint origin; CCUILayoutSize size; } CCUILayoutRect;
typedef struct { NSUInteger c, r, w, h; } PACRect;

static NSUInteger kPACCols = 4;
static NSUInteger kPACRows = 8;
static NSUInteger kPACStride = 8;
static NSUInteger gPACPortraitStride = 0;
static NSUInteger gPACEditEpoch = 0;
static CFTimeInterval gEditModeEnteredAt = 0;
static NSInteger gPACLastPresentationState = 1;
static CGFloat    kPACCell = 67.0;
static CGFloat    kPACgap  = 12.0;
static CGFloat    kPACStep = 79.0;

BOOL gEditModeEnabled = YES;
BOOL gEditModeActive  = NO;

static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *gEditOrigins;
static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *gEditSizes;
static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *gEditBaseSizes;

static NSString *gPACPendingResizeID = nil;
static CCUILayoutSize gPACPendingResizeSize = {0, 0};
static NSTimeInterval gPACPendingResizeLastTouch = 0;

static Class kClsCCUIButtonModuleView;
static Class kClsCCUICAPackageView;
static Class kClsCABackdropLayer;

static const NSInteger kPACBorderTag       = 182000;
static const NSInteger kPACRemoveTag       = 182001;
static const NSInteger kPACResizeTag       = 182002;
static const NSInteger kPACHintTag         = 182003;
static const NSInteger kPACProxyTag        = 182004;
static const NSInteger kPACResetTag        = 182005;
static const NSInteger kPACShieldTag       = 182006;
static const NSInteger kPACProxyShadowTag  = 182007;
static const NSInteger kPACAddTag          = 182008;
static const NSInteger kPACPickerTag       = 182009;
static const NSInteger kPACToastTag        = 182010;
static const NSInteger kPACPageAddTag      = 182011;
static const NSInteger kPACLayersTag       = 182012;
static const NSInteger kPACSlotTag         = 182060;

static const void *kPACBorderKey   = &kPACBorderKey;
static const void *kPACRemoveKey   = &kPACRemoveKey;
static const void *kPACResizeKey   = &kPACResizeKey;
static const void *kPACFreeStartKey = &kPACFreeStartKey;
static const void *kPACPresKey     = &kPACPresKey;
static __weak UIView *gPACFreeView = nil;
static CGRect gPACFreeFrame;
static BOOL gPACFreeActive = NO;
static __weak UIView *gPACFreeBlurHost = nil;

static __weak UIViewController *gPACFreeVC = nil;
static NSString *gPACFreeMid = nil;
static NSUInteger gPACFreeCandW = 0, gPACFreeCandH = 0;

static __weak UIView *gPACGhost = nil;
static NSMutableArray<UIView *> *gPACGhostHidden = nil;

static BOOL PACGhostBigSize(int kind, NSUInteger w, NSUInteger h) {
    if (kind == 1) return (w >= 4 && h >= 4);
    if (kind == 2) return (w >= 2 && h >= 2 && !(w == 2 && h == 2));
    return NO;
}

static void PACGhostRestoreNative(void) {
    for (UIView *sv in gPACGhostHidden) sv.alpha = 1.0;
    gPACGhostHidden = nil;
}

static void PACGhostDrop(void) {
    UIView *g = gPACGhost;
    if (g) { [g.layer removeAllAnimations]; [g removeFromSuperview]; }
    gPACGhost = nil;
    PACGhostRestoreNative();
}

static UIView *PACModuleButtonView(UIView *moduleView);
static BOOL gPACFreeBlurOn = NO;
static __weak UIView *gPACFreeMV = nil;
static UIViewAutoresizing gPACFreeMVMask = 0;
// blur the module content only while the dragged frame is between sizes; it is gone as soon as the frame is exactly a valid size (2x1, 2x2 ...)
static void PACFreeUpdateBlur(UIViewController *vc) {
    UIView *cb = PACModuleButtonView(vc.view);
    if (!cb) return;
    CGFloat cw = ((CGFloat)gPACFreeCandW * kPACStep - kPACgap);
    CGFloat ch = ((CGFloat)gPACFreeCandH * kPACStep - kPACgap);
    CGFloat d = MAX(fabs(gPACFreeFrame.size.width - cw), fabs(gPACFreeFrame.size.height - ch));
    BOOL want = gPACFreeBlurOn ? (d > 3.0) : (d > 8.0);
    if (want == gPACFreeBlurOn && gPACFreeBlurHost == cb) return;
    if (gPACFreeBlurHost && gPACFreeBlurHost != cb) PACCBigBlurView(gPACFreeBlurHost, 5.0, 0.0, 0.1, YES);
    gPACFreeBlurHost = cb;
    if (want != gPACFreeBlurOn) {
        if (want) PACCBigBlurView(cb, 0.0, 5.0, 0.12, NO);
        else PACCBigBlurView(cb, 5.0, 0.0, 0.12, NO);
        gPACFreeBlurOn = want;
    }
}

static UIView *PACFreeGlassHost(UIView *root) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:root.subviews];
    NSUInteger n = 0;
    while (q.count && n++ < 80) {
        UIView *x = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) isEqualToString:@"PACCLIQGlassView"]) return x.superview;
        [q addObjectsFromArray:x.subviews];
    }
    return nil;
}

// PACCLIQ asks where its glass should be: the whole free frame while a free resize is running, else the host bounds
extern "C" BOOL PACCFreeResizeActive(void) { return gPACFreeActive; }
extern "C" CGRect PACCFreeGlassBounds(UIView *host) {
    if (gPACFreeActive && gPACFreeView && host && [host isDescendantOfView:gPACFreeView] && host != gPACFreeView) {
        return CGRectMake(0, 0, gPACFreeFrame.size.width, gPACFreeFrame.size.height);
    }
    return host.bounds;
}

static CGFloat PACRadiusForSize(NSUInteger w, NSUInteger h);

void PACCFreeResizeApplyFrame(void) {
    UIView *v = gPACFreeView;
    if (!gPACFreeActive || !v) return;
    if (!CGRectEqualToRect(v.frame, gPACFreeFrame)) v.frame = gPACFreeFrame;
    UIViewController *vc = gPACFreeVC;
    if (!vc || !gPACFreeMid.length) return;
    int kind = PACCBigKind(gPACFreeMid);
    static __weak UIView *sPACLGSwept;
    if (!kind && PACCLIQGlassOn() && sPACLGSwept != v) {
        sPACLGSwept = v;
        // the stock material (LGLiveBackdropView) must never show while the free frame is dragged: the glass is our own
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:v];
        NSUInteger seen = 0;
        while (q.count && seen++ < 80) {
            UIView *x = q.firstObject; [q removeObjectAtIndex:0];
            NSString *cn = NSStringFromClass(x.class);
            if ([cn hasPrefix:@"LGLive"] || [cn containsString:@"LGLiveBackdrop"]) { [x removeFromSuperview]; continue; }
            [q addObjectsFromArray:x.subviews];
        }
    }
    if (!kind) {
        // content (icon / label) stays laid out at the candidate size, top-left; only the glass follows the finger
        static __weak UIView *sHostCache;
        UIView *host = sHostCache;
        if (!host || ![host isDescendantOfView:v]) { host = PACFreeGlassHost(v); sHostCache = host; }
        if (host) {
            CGFloat cw = ((CGFloat)gPACFreeCandW * kPACStep - kPACgap);
            CGFloat ch = ((CGFloat)gPACFreeCandH * kPACStep - kPACgap);
            host.clipsToBounds = NO;
            host.layer.masksToBounds = NO;
            // move only the glass per touch (no layout cascade through the module content): its frame is the whole free frame
            for (UIView *gv in host.subviews) {
                if (![NSStringFromClass(gv.class) isEqualToString:@"PACCLIQGlassView"]) continue;
                CGRect gf = CGRectMake(0, 0, gPACFreeFrame.size.width, gPACFreeFrame.size.height);
                if (!CGRectEqualToRect(gv.frame, gf)) { gv.autoresizingMask = UIViewAutoresizingNone; gv.frame = gf; }
                // same corner radius as a normal module at every size (it was keeping a stale, much bigger radius -> round blob at 2x2)
                CGFloat gr = MIN(PACRadiusForSize(gPACFreeCandW, gPACFreeCandH), MIN(gf.size.width, gf.size.height) * 0.5);
                if (fabs([[gv valueForKey:@"glassCornerRadius"] doubleValue] - gr) > 0.1) { [gv setValue:@(gr) forKey:@"glassCornerRadius"]; gv.layer.cornerRadius = gr; [gv setNeedsLayout]; }
                break;
            }
            PACFreeUpdateBlur(vc);
            if (fabs(host.frame.size.width - cw) > 0.5 || fabs(host.frame.size.height - ch) > 0.5 || host.frame.origin.x != 0 || host.frame.origin.y != 0)
                host.frame = CGRectMake(0, 0, cw, ch);
        }
    }
    // outline + resize handle follow the free frame immediately (same radius as the glass, handle stays on the finger)
    {
        UIView *bd = objc_getAssociatedObject(vc.view, kPACBorderKey);
        UIButton *rzb = objc_getAssociatedObject(vc.view, kPACResizeKey);
        UIView *ref = bd.superview ?: rzb.superview;
        if (ref && v.superview) {
            CGRect raw = gPACFreeFrame;
            raw = PACCSubRect(v.superview, v.superview.layer.sublayerTransform, raw);
            CGRect br = [v.superview convertRect:raw toView:ref];
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (bd && bd.superview) {
                CGFloat ins = PACCLIQIsActive() ? 0.0 : 3.5;
                bd.frame = CGRectInset(br, -ins, -ins);
                bd.layer.cornerRadius = MIN(PACRadiusForSize(gPACFreeCandW, gPACFreeCandH), MIN(gPACFreeFrame.size.width, gPACFreeFrame.size.height) * 0.5) * (br.size.width / MAX(1.0, gPACFreeFrame.size.width)) + ins;
            }
            if (rzb && rzb.superview) rzb.frame = CGRectMake(CGRectGetMaxX(br) - 42.0 + 2.0, CGRectGetMaxY(br) - 42.0 + 2.0, 42.0, 42.0);
            [CATransaction commit];
        }
    }
    UIView *cv = v.superview;
    if (kind && cv && PACGhostBigSize(kind, gPACFreeCandW, gPACFreeCandH)) {
        UIView *g = gPACGhost;
        if (!g || g.superview != cv) {
            PACGhostDrop();
            [[v viewWithTag:182100] removeFromSuperview];
            g = PACCBigNewClone(kind);
            g.tag = 182101;
            g.clipsToBounds = YES;
            g.userInteractionEnabled = NO;
            g.alpha = 0.0;
            [cv addSubview:g];
            gPACGhost = g;
            gPACGhostHidden = [NSMutableArray array];
            for (UIView *sv in v.subviews) {
                if (sv.alpha > 0.01) { [gPACGhostHidden addObject:sv]; sv.alpha = 0.0; }
            }
            [UIView animateWithDuration:0.22 animations:^{ g.alpha = 1.0; }];
        }
        if (!CGRectEqualToRect(g.frame, gPACFreeFrame)) g.frame = gPACFreeFrame;
        g.layer.cornerRadius = MIN(40.0, MIN(gPACFreeFrame.size.width, gPACFreeFrame.size.height) * 0.22);
        g.layer.cornerCurve = kCACornerCurveContinuous;
        [cv bringSubviewToFront:g];
        PACCBigConfigureClone(g, kind, gPACFreeCandW, gPACFreeCandH, v);
        [g layoutIfNeeded];
    } else {
        if (gPACGhost) PACGhostDrop();
        PACCBigStyle(vc, gPACFreeMid, gPACFreeCandW, gPACFreeCandH, NO);
    }
}
static const void *kPACMidKey      = &kPACMidKey;
static const void *kPACStartSzKey  = &kPACStartSzKey;
static const void *kPACCloneSigKey = &kPACCloneSigKey;
static const void *kPACGestKey     = &kPACGestKey;
static const void *kPACDragSrcKey  = &kPACDragSrcKey;
static const void *kPACDragProxyKey= &kPACDragProxyKey;
static const void *kPACDragGrabKey = &kPACDragGrabKey;
static const void *kPACOwnGestureKey = &kPACOwnGestureKey;
static const void *kPACDisabledGesturesKey = &kPACDisabledGesturesKey;
static const void *kPACResizedSetKey = &kPACResizedSetKey;
static const void *kPACLastCellKey     = &kPACLastCellKey;
static const void *kPACOrigLayoutKey   = &kPACOrigLayoutKey;
static const void *kPACLastRadiusKey   = &kPACLastRadiusKey;
static const void *kPACLastPresKey     = &kPACLastPresKey;
static const void *kPACOrigRadiiKey    = &kPACOrigRadiiKey;
static const void *kPACLandscapeCleanKey = &kPACLandscapeCleanKey;
static const void *kPACIconPinKey = &kPACIconPinKey;
static const CGFloat kPACBorderWidth = 4.0;
static const CGFloat kPACBorderInset = 3.5;
static CFTimeInterval gPACRotationQuietUntil = 0;

static NSString *PACMid(UIViewController *vc);
static CGRect PACVisibleFrame(UIViewController *m, UIViewController *overlay);
static UIViewController *PACModuleAtPoint(CGPoint pt, UIViewController *overlay);
static CGPoint PACGridBase(UIViewController *overlay);
static NSUInteger PACVisibleRowCap(UIViewController *ov);
static NSArray<NSNumber *> *PACKnownBaseSize(NSString *mid);
static void PACEnsureBaseSize(UIViewController *m, UIViewController *ov);
static void PACEffectiveSize(NSString *mid, NSUInteger *w, NSUInteger *h);
static void PACPresentationSize(NSString *mid, NSUInteger *w, NSUInteger *h);
static BOOL PACModuleSupportsResizing(NSString *mid);
static CCUILayoutSize PACResizeCandidate(NSString *mid, NSUInteger startW, NSUInteger startH, CGPoint translation);
static BOOL PACSizeAllowed(NSUInteger w, NSUInteger h);
static BOOL PACSizeAllowedFor(NSString *mid, NSUInteger w, NSUInteger h);
static BOOL PACDragSizeAllowedForModule(NSString *mid, NSUInteger w, NSUInteger h);
static NSString *PACPrettyNameForModule(UIViewController *m);
static BOOL PACRectsOverlap(PACRect a, PACRect b);
static BOOL PACFindFreeCellFor(NSDictionary<NSString *, NSValue *> *occupied,
                                NSUInteger preferCol, NSUInteger preferRow,
                                NSUInteger w, NSUInteger h,
                                NSUInteger maxRow,
                                NSUInteger *outCol, NSUInteger *outRow);
static id PACSettingsProvider(void);
static NSArray<NSString *> *PACProviderOrderedIdentifiers(void);
static UIView *PACModuleButtonView(UIView *moduleView);
static NSArray<UIView *> *PACCompactGlyphHosts(UIView *view);
static void PACEnforceCC18Glyph(UIViewController *m);
static void PACStartLGSweeper(void);
static CGFloat PACOwnGlassRadius(UIView *host, CGFloat fallback);
extern "C" BOOL PACCHostInBigConnModule(UIView *host);
static BOOL PACHostHasBigConn(UIView *host);
static void PACLayoutModuleIcon(UIViewController *m);
static void PACRestoreModuleIcon(UIViewController *m);
static CGFloat PACRadiusForSize(NSUInteger w, NSUInteger h);
static CGFloat PACRadiusForMid(NSString *mid, NSUInteger w, NSUInteger h);
static void PACApplyRadiusToModule(UIViewController *m);
static void PACRefreshPresentation(UIViewController *m, UIViewController *ov);
static BOOL PACWasResizedFromOneByOne(NSString *mid);
static void PACApplyChrome(UIViewController *m, UIViewController *ov);
static void PACStripChrome(UIViewController *m);
static void PACRestoreModuleRadius(UIViewController *m);
static void PACInstallGestures(UIViewController *ov);
static BOOL PACEditAllowed(void);
static BOOL PACIsLandscape(void);
static void PACTearDownModule(UIViewController *m);
static void PACTearDownAllModules(UIViewController *ov);
static void PACScheduleRotationRefresh(void);

static void PACInitCachedClasses(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kClsCCUIButtonModuleView = NSClassFromString(@"CCUIButtonModuleView");
        kClsCCUICAPackageView    = NSClassFromString(@"CCUICAPackageView");
        kClsCABackdropLayer      = NSClassFromString(@"CABackdropLayer");
    });
}

static NSUInteger gPACUserPages = 0;
static BOOL gPACUserPagesLoaded = NO;
static const NSUInteger kPACMaxPages = 6;

static NSUInteger PACBasePageCount(void) { return PACCBasePageCount(); }

static void PACSeedDefaultPages(void);

static void PACEnsureUserPages(void) {
    PACSeedDefaultPages();
    if (gPACUserPagesLoaded) return;
    gPACUserPagesLoaded = YES;
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("EditUserPages"), CFSTR("pawxed.ccock26.preferences"));
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) gPACUserPages = [(__bridge NSNumber *)v unsignedIntegerValue];
    if (v) CFRelease(v);
    NSUInteger room = kPACMaxPages > PACBasePageCount() ? kPACMaxPages - PACBasePageCount() : 0;
    if (gPACUserPages > room) gPACUserPages = room;
}

static void PACSaveUserPages(void) {
    CFPreferencesSetAppValue(CFSTR("EditUserPages"), (__bridge CFPropertyListRef)@(gPACUserPages), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static BOOL PACIsUserPage(NSUInteger page) {
    PACEnsureUserPages();
    return page >= PACBasePageCount() && page < PACBasePageCount() + gPACUserPages;
}

static void PACRefreshGridConstants(void);

static NSUInteger PACOldBasePages(void) {
    CFPropertyListRef p = CFPreferencesCopyAppValue(CFSTR("PromoPageEnabled"), CFSTR("pawxed.ccock26.preferences"));
    BOOL promo = YES;
    if (p && CFGetTypeID(p) == CFBooleanGetTypeID()) promo = CFBooleanGetValue((CFBooleanRef)p);
    if (p) CFRelease(p);
    return promo ? 3 : 2;
}

static BOOL PACFlagIsSet(CFStringRef key) {
    CFPropertyListRef f = CFPreferencesCopyAppValue(key, CFSTR("pawxed.ccock26.preferences"));
    BOOL on = (f && CFGetTypeID(f) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)f));
    if (f) CFRelease(f);
    return on;
}

static void PACSetFlag(CFStringRef key) {
    CFPreferencesSetAppValue(key, kCFBooleanTrue, CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static int sPACHiddenFlag[2] = {-1, -1};

static int PACHiddenSlot(NSString *mid) {
    if ([mid isEqualToString:@"com.apple.control-center.ConnectivityModule"]) return 0;
    if ([mid isEqualToString:@"com.apple.mediaremote.controlcenter.nowplaying"]) return 1;
    return -1;
}

static BOOL PACConnHiddenFor(NSString *mid) {
    int slot = PACHiddenSlot(mid);
    if (slot < 0) return NO;
    if (sPACHiddenFlag[slot] < 0) sPACHiddenFlag[slot] = PACFlagIsSet(slot == 0 ? CFSTR("ConnHidden") : CFSTR("MusicHidden")) ? 1 : 0;
    if (sPACHiddenFlag[slot] != 1) return NO;
    return YES;
}

static BOOL PACConnExplicitHidden(NSString *mid) {
    return PACConnHiddenFor(mid);
}

static void PACSetHiddenFor(NSString *mid, BOOL on) {
    int slot = PACHiddenSlot(mid);
    if (slot < 0) return;
    sPACHiddenFlag[slot] = on ? 1 : 0;
    CFPreferencesSetAppValue(slot == 0 ? CFSTR("ConnHidden") : CFSTR("MusicHidden"), on ? kCFBooleanTrue : NULL, CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static CCUILayoutRect PACHiddenLayoutRect(CCUILayoutRect r) {
    CCUILayoutPoint p = {0, 60};
    r.origin = p;
    return r;
}

static BOOL PACPrefKeyExists(CFStringRef key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue(key, CFSTR("pawxed.ccock26.preferences"));
    BOOL has = (v != NULL);
    id o = (__bridge id)v;
    if ([o isKindOfClass:NSDictionary.class] || [o isKindOfClass:NSArray.class]) has = [(id)o count] > 0;
    else if ([o isKindOfClass:NSNumber.class]) has = [(NSNumber *)o integerValue] > 0;
    if (v) CFRelease(v);
    return has;
}

static void PACSeedDefaultPages(void) {
    static BOOL done = NO;
    if (done) return;
    if (PACFlagIsSet(CFSTR("DefaultPagesSeeded2"))) { done = YES; return; }
    if (PACIsLandscape()) return;
    done = YES;
    BOOL fresh = !PACPrefKeyExists(CFSTR("EditUserPages")) && !PACPrefKeyExists(CFSTR("EditClones")) &&
                 !PACPrefKeyExists(CFSTR("EditGridOrigins"));
    if (!fresh) {
        CFPropertyListRef ec = CFPreferencesCopyAppValue(CFSTR("EditClones"), CFSTR("pawxed.ccock26.preferences"));
        BOOL onlySeed = NO;
        if (ec && CFGetTypeID(ec) == CFArrayGetTypeID() && CFArrayGetCount((CFArrayRef)ec) > 0) {
            onlySeed = YES;
            for (id d in (__bridge NSArray *)ec) {
                NSString *cid = [d isKindOfClass:NSDictionary.class] ? d[@"id"] : nil;
                if (![cid isKindOfClass:NSString.class] || ![cid hasPrefix:@"seed"]) { onlySeed = NO; break; }
            }
        }
        if (ec) CFRelease(ec);
        fresh = onlySeed;
        if (onlySeed) CFPreferencesSetAppValue(CFSTR("EditClones"), NULL, CFSTR("pawxed.ccock26.preferences"));
    }
    PACSetFlag(CFSTR("DefaultPagesSeeded2"));
    if (!fresh) return;
    PACSetFlag(CFSTR("SeedClonesPending"));
    CFPreferencesSetAppValue(CFSTR("EditUserPages"), (__bridge CFPropertyListRef)@(2), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("BuiltinPagesGone"), kCFBooleanTrue, CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("BuiltinPagesGoneClones"), kCFBooleanTrue, CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static NSString *PACResKey(void) {
    CGSize s = UIScreen.mainScreen.bounds.size;
    return [NSString stringWithFormat:@"%.0fx%.0f@%.2f", MIN(s.width, s.height), MAX(s.width, s.height), UIScreen.mainScreen.scale];
}
static BOOL gPACMetricsAuth = NO;
static void PACMigrateAnchorsForStride(void);

static void PACEnsureStore(void) {
    PACSeedDefaultPages();
    static BOOL metricsLoaded = NO;
    if (!metricsLoaded) {
        metricsLoaded = YES;
        CFPropertyListRef c = CFPreferencesCopyAppValue(CFSTR("GridCell"), CFSTR("pawxed.ccock26.preferences"));
        CFPropertyListRef g = CFPreferencesCopyAppValue(CFSTR("GridGap"),  CFSTR("pawxed.ccock26.preferences"));
        CFPropertyListRef rk = CFPreferencesCopyAppValue(CFSTR("GridResKey"), CFSTR("pawxed.ccock26.preferences"));
        NSString *curKey = PACResKey();
        NSString *savedKey = (rk && CFGetTypeID(rk) == CFStringGetTypeID()) ? (__bridge NSString *)rk : nil;
        if (c && g && CFGetTypeID(c) == CFNumberGetTypeID() && CFGetTypeID(g) == CFNumberGetTypeID()) {
            if (!savedKey || [savedKey isEqualToString:curKey]) {
                PACCSetGridMetrics([(__bridge NSNumber *)c doubleValue], [(__bridge NSNumber *)g doubleValue]);
                gPACMetricsAuth = YES;
                if (!savedKey) {
                    CFPreferencesSetAppValue(CFSTR("GridResKey"), (__bridge CFPropertyListRef)curKey, CFSTR("pawxed.ccock26.preferences"));
                }
            } else {
                PACCSizeLog([NSString stringWithFormat:@"resolution changed %@ -> %@, grid metrics will be re-measured", savedKey, curKey]);
            }
        } else if (!c && !g) {
            PACCSizeLog([NSString stringWithFormat:@"resolution %@ (no saved grid metrics)", curKey]);
        }
        if (rk) CFRelease(rk);
        if (c) CFRelease(c);
        if (g) CFRelease(g);
        {
            CFPropertyListRef as = CFPreferencesCopyAppValue(CFSTR("AnchorStride"), CFSTR("pawxed.ccock26.preferences"));
            CFPropertyListRef ak = CFPreferencesCopyAppValue(CFSTR("AnchorResKey"), CFSTR("pawxed.ccock26.preferences"));
            NSString *aks = (ak && CFGetTypeID(ak) == CFStringGetTypeID()) ? (__bridge NSString *)ak : nil;
            if (as && CFGetTypeID(as) == CFNumberGetTypeID() && (!aks || [aks isEqualToString:curKey])) {
                NSUInteger ps = [(__bridge NSNumber *)as unsignedIntegerValue];
                if (ps >= 8 && ps <= 40) gPACPinnedStride = ps;
            }
            if (as) CFRelease(as);
            if (ak) CFRelease(ak);
        }
    }
    if (!gEditOrigins) {
        CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("EditGridOrigins"), CFSTR("pawxed.ccock26.preferences"));
        gEditOrigins = [(__bridge NSDictionary *)v mutableCopy] ?: [NSMutableDictionary dictionary];
        if (v) CFRelease(v);
    }
    static BOOL pagesMigrated = NO;
    if (!pagesMigrated && !PACIsLandscape()) {
        pagesMigrated = YES;
        if (!PACFlagIsSet(CFSTR("BuiltinPagesGone"))) {
            PACRefreshGridConstants();
            NSUInteger old = PACOldBasePages();
            NSUInteger stride = kPACStride;
            for (NSString *key in [gEditOrigins.allKeys copy]) {
                if (![key hasPrefix:@"P|"]) continue;
                NSArray<NSNumber *> *o = gEditOrigins[key];
                if (o.count < 2) continue;
                NSUInteger a = o[1].unsignedIntegerValue;
                if (a / stride >= old) gEditOrigins[key] = @[o[0], @(a - (old - 1) * stride)];
            }
            CFPreferencesSetAppValue(CFSTR("EditGridOrigins"), (__bridge CFPropertyListRef)[gEditOrigins copy], CFSTR("pawxed.ccock26.preferences"));
            PACSetFlag(CFSTR("BuiltinPagesGone"));
        }
    }
    if (!gEditSizes) {
        CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("EditGridSizes"), CFSTR("pawxed.ccock26.preferences"));
        gEditSizes = [(__bridge NSDictionary *)v mutableCopy] ?: [NSMutableDictionary dictionary];
        if (v) CFRelease(v);
        for (NSString *k in [gEditSizes.allKeys copy]) {
            id sz = gEditSizes[k];
            if ([k isKindOfClass:NSString.class] && (PACCBigKind(k) == 1 || PACCBigKind(k) == 2) && [sz isKindOfClass:NSArray.class] && [sz count] == 2 &&
                [sz[0] unsignedIntegerValue] == 4 && [sz[1] unsignedIntegerValue] == 6) gEditSizes[k] = @[@4, @7];
        }
    }
    if (!gEditBaseSizes) {
        CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("EditBaseSizes"), CFSTR("pawxed.ccock26.preferences"));
        gEditBaseSizes = [(__bridge NSDictionary *)v mutableCopy] ?: [NSMutableDictionary dictionary];
        if (v) CFRelease(v);
    }
    PACMigrateAnchorsForStride();
}

static void PACSaveStore(void) {
    PACEnsureStore();
    CFPreferencesSetAppValue(CFSTR("EditGridOrigins"), (__bridge CFPropertyListRef)[gEditOrigins copy], CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("EditGridSizes"),   (__bridge CFPropertyListRef)[gEditSizes copy],   CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("EditBaseSizes"),   (__bridge CFPropertyListRef)[gEditBaseSizes copy], CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static BOOL PACIsNotchedDevice(void) {
    UIWindow *w = UIApplication.sharedApplication.keyWindow;
    if (w && w.safeAreaInsets.bottom >= 1.0) return YES;
    return NO;
}

static BOOL PACIsLandscape(void) {
    UIWindow *win = UIApplication.sharedApplication.keyWindow;
    if (win) {
        CGSize sz = win.bounds.size;
        if (sz.width > 1.0 && sz.height > 1.0) return sz.width > sz.height;
    }
    CGSize sz = UIScreen.mainScreen.bounds.size;
    return sz.width > sz.height;
}

static BOOL PACIsNonNotchedDevice(void) {
    CGSize size = UIScreen.mainScreen.bounds.size;
    if (MAX(size.width, size.height) >= 800.0) return NO;
    UIWindow *window = UIApplication.sharedApplication.keyWindow;
    if (window && window.safeAreaInsets.bottom >= 1.0) return NO;
    return YES;
}

static void PACRefreshGridConstants(void) {
    BOOL landscape = PACIsLandscape();
    kPACCols = landscape ? 8 : 4;
    kPACRows = landscape ? 4 : 8;
    {
        CGFloat spanRows = landscape ? 0.0 : PageSpan() / (PACCGridCell() + PACCGridGap());
        kPACStride = MAX(kPACRows, (NSUInteger)llround(spanRows));
    }
    if (!landscape) gPACPortraitStride = kPACStride;
    kPACCell = PACCGridCell();
    kPACgap  = PACCGridGap();
    kPACStep = kPACCell + kPACgap;
}

static NSUInteger PACPageDivisor(void) {
    if (!PACIsLandscape()) return kPACStride;
    return gPACPortraitStride ? gPACPortraitStride : 8;
}

static BOOL PACEditAllowed(void) {
    if (!gEnabled || !gEditModeEnabled) return NO;
    if (PACIsLandscape()) return NO;
    return YES;
}

static NSString *PACGridKey(NSString *mid) {
    if (!mid.length) return mid;
    return PACIsLandscape() ? [@"L|" stringByAppendingString:mid]
                            : [@"P|" stringByAppendingString:mid];
}

static NSArray<NSNumber *> *PACGetOrigin(NSString *mid) {
    if (!mid.length) return nil;
    PACEnsureStore();
    NSString *key = PACGridKey(mid);
    NSArray<NSNumber *> *v = gEditOrigins[key];
    if (v) return v;
    if (!PACIsLandscape()) return gEditOrigins[mid];
    return nil;
}

static void PACSetOrigin(NSString *mid, NSArray<NSNumber *> *value) {
    if (!mid.length) return;
    PACEnsureStore();
    NSString *key = PACGridKey(mid);
    NSArray<NSNumber *> *prev = gEditOrigins[key];
    if (value) gEditOrigins[key] = value;
    else       [gEditOrigins removeObjectForKey:key];
    // 0.8.160: landscape cannot be edited, it is derived from portrait. Every portrait origin that really changes (also the modules that
    // were only pushed aside by a move / resize) must drop the cached landscape origin, otherwise landscape keeps the old position.
    if (!PACIsLandscape() && ((prev || value) && ![prev isEqualToArray:value ?: @[]])) {
        [gEditOrigins removeObjectForKey:[@"L|" stringByAppendingString:mid]];
    }
}

static void PACInvalidateOtherOrientationOriginForModule(NSString *mid) {
    if (!mid.length) return;
    PACEnsureStore();
    BOOL landscape = PACIsLandscape();
    NSString *otherPrefix = landscape ? @"P|" : @"L|";
    NSString *key = [otherPrefix stringByAppendingString:mid];
    [gEditOrigins removeObjectForKey:key];
    if (!landscape) {
        [gEditOrigins removeObjectForKey:mid];
    }
}

static NSArray<NSNumber *> *PACSourceOriginForRotation(NSString *mid, BOOL toLandscape) {
    if (!mid.length) return nil;
    NSString *fromPrefix = toLandscape ? @"P|" : @"L|";
    NSArray *v = gEditOrigins[[fromPrefix stringByAppendingString:mid]];
    if (v) return v;
    if (toLandscape) return gEditOrigins[mid];
    return nil;
}

static NSArray<NSNumber *> *PACTargetOriginForRotation(NSString *mid, BOOL toLandscape) {
    if (!mid.length) return nil;
    NSString *toPrefix = toLandscape ? @"L|" : @"P|";
    return gEditOrigins[[toPrefix stringByAppendingString:mid]];
}

static void PACMigrateMissingOrigins(UIViewController *ov) {
    if (!ov) return;
    PACEnsureStore();
    PACRefreshGridConstants();

    BOOL toLandscape = PACIsLandscape();
    NSUInteger fromCols = toLandscape ? 4 : 8;
    NSUInteger fromRows = toLandscape ? 8 : 4;
    NSUInteger toCols   = toLandscape ? 8 : 4;
    NSUInteger toRows   = toLandscape ? 4 : 8;
    NSString *toPrefix = toLandscape ? @"L|" : @"P|";

    NSMutableArray<NSDictionary *> *toMigrate = [NSMutableArray array];
    NSMutableArray<NSString *>     *already   = [NSMutableArray array];

    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        if (PACConnHiddenFor(mid)) continue;

        if (PACTargetOriginForRotation(mid, toLandscape)) {
            [already addObject:mid];
            continue;
        }
        NSArray<NSNumber *> *src = PACSourceOriginForRotation(mid, toLandscape);
        if (src.count < 2) continue;

        NSUInteger c = src[0].unsignedIntegerValue;
        NSUInteger a = src[1].unsignedIntegerValue;
        NSUInteger page = a / fromRows;
        NSUInteger r    = a % fromRows;

        NSUInteger w = 1, h = 1;
        NSArray<NSNumber *> *sz = gEditSizes[mid];
        if (sz.count < 2) sz = gEditBaseSizes[mid];
        if (sz.count >= 2) {
            w = sz[0].unsignedIntegerValue;
            h = sz[1].unsignedIntegerValue;
        }
        if (w > toCols) w = toCols;
        if (h > toRows) h = toRows;
        if (!PACDragSizeAllowedForModule(mid, w, h)) { w = 1; h = 1; }

        [toMigrate addObject:@{
            @"mid":  mid,
            @"c":    @(c),
            @"r":    @(r),
            @"page": @(page),
            @"w":    @(w),
            @"h":    @(h),
        }];
    }

    if (!toMigrate.count) return;

    [toMigrate sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        for (NSString *k in @[@"page", @"r", @"c"]) {
            NSInteger va = [a[k] integerValue];
            NSInteger vb = [b[k] integerValue];
            if (va != vb) return va < vb ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a[@"mid"] compare:b[@"mid"]];
    }];

    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSString *, NSValue *> *> *pages =
        [NSMutableDictionary dictionary];

    for (NSString *mid in already) {
        NSArray<NSNumber *> *o = PACTargetOriginForRotation(mid, toLandscape);
        if (o.count < 2) continue;
        NSUInteger c = o[0].unsignedIntegerValue;
        NSUInteger a = o[1].unsignedIntegerValue;
        NSUInteger page = a / toRows;
        NSUInteger r    = a % toRows;

        NSUInteger w = 1, h = 1;
        NSArray<NSNumber *> *sz = gEditSizes[mid];
        if (sz.count < 2) sz = gEditBaseSizes[mid];
        if (sz.count >= 2) {
            w = sz[0].unsignedIntegerValue;
            h = sz[1].unsignedIntegerValue;
        }
        if (w > toCols) w = toCols;
        if (h > toRows) h = toRows;

        NSMutableDictionary *map = pages[@(page)];
        if (!map) { map = [NSMutableDictionary dictionary]; pages[@(page)] = map; }
        PACRect pr = {c, r, w, h};
        map[mid] = [NSValue value:&pr withObjCType:@encode(PACRect)];
    }

    for (NSDictionary *e in toMigrate) {
        NSString *mid = e[@"mid"];
        NSUInteger srcC = [e[@"c"]    unsignedIntegerValue];
        NSUInteger srcR = [e[@"r"]    unsignedIntegerValue];
        NSUInteger page = [e[@"page"] unsignedIntegerValue];
        NSUInteger w    = [e[@"w"]    unsignedIntegerValue];
        NSUInteger h    = [e[@"h"]    unsignedIntegerValue];

        NSUInteger prefC = (NSUInteger)llround(((double)srcC / (double)fromCols) * (double)toCols);
        NSUInteger prefR = (NSUInteger)llround(((double)srcR / (double)fromRows) * (double)toRows);
        if (prefC + w > toCols) prefC = (toCols >= w) ? (toCols - w) : 0;
        if (prefR + h > toRows) prefR = (toRows >= h) ? (toRows - h) : 0;

        NSMutableDictionary<NSString *, NSValue *> *placed = pages[@(page)];
        if (!placed) { placed = [NSMutableDictionary dictionary]; pages[@(page)] = placed; }

        NSUInteger maxRow = (toRows >= h) ? (toRows - h) : 0;
        NSUInteger outC = prefC, outR = prefR;
        BOOL ok = PACFindFreeCellFor(placed, prefC, prefR, w, h, maxRow, &outC, &outR);

        if (!ok) {
            NSUInteger p = page + 1;
            while (p < 8) {
                NSMutableDictionary *next = pages[@(p)];
                if (!next) { next = [NSMutableDictionary dictionary]; pages[@(p)] = next; }
                if (PACFindFreeCellFor(next, 0, 0, w, h, maxRow, &outC, &outR)) {
                    placed = next; page = p; ok = YES; break;
                }
                p++;
            }
        }
        if (!ok) continue;

        PACRect pr = {outC, outR, w, h};
        placed[mid] = [NSValue value:&pr withObjCType:@encode(PACRect)];
        gEditOrigins[[toPrefix stringByAppendingString:mid]] =
            @[@(outC), @(page * toRows + outR)];
    }

    PACSaveStore();
}

static NSString *PACMid(UIViewController *vc) {
    if (!vc) return nil;
    for (NSString *key in @[@"moduleIdentifier", @"_moduleIdentifier"]) {
        @try { id v = [vc valueForKey:key];
            if ([v isKindOfClass:NSString.class] && [v length]) return v; }
        @catch (__unused NSException *e) {}
    }
    return nil;
}

static BOOL PACRawFrame(UIViewController *m, UIViewController *overlay, CGRect *out) {
    UIViewController *col = ModuleCollection(overlay);
    UIView *cv = col.view;
    UIView *v = m.view;
    if (!cv || !v) return NO;
    CGRect r = v.bounds;
    while (v && v != cv) {
        UIView *sv = v.superview;
        if (!sv) return NO;
        CGPoint c = v.center;
        CGRect b = v.bounds;
        r.origin.x += c.x - b.size.width * 0.5 - b.origin.x;
        r.origin.y += c.y - b.size.height * 0.5 - b.origin.y;
        v = sv;
    }
    if (v != cv) return NO;
    *out = r;
    return YES;
}

static CGRect PACVisibleFrame(UIViewController *m, UIViewController *overlay) {
    if (!m.view || !overlay.view) return CGRectZero;
    UIViewController *col = ModuleCollection(overlay);
    CGRect raw;
    if (col.view && PACRawFrame(m, overlay, &raw)) {
        CATransform3D sub = col.view.layer.sublayerTransform;
        raw = PACCSubRect(col.view, sub, raw);
        return [col.view convertRect:raw toView:overlay.view];
    }
    return [m.view convertRect:m.view.bounds toView:overlay.view];
}

static void PACUpdateGridMetrics(UIViewController *ov) {
    if (!ov || PACIsLandscape() || gPACPendingResizeID || gPageAnimating) return;
    static CFTimeInterval last = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - last < 0.5) return;
    last = now;
    PACEnsureStore();

    CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX, minW = CGFLOAT_MAX;
    NSInteger cA = 0, cB = 0, rA = 0, rB = 0;
    BOOL anyX = NO, anyY = NO;
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        NSArray<NSNumber *> *o = mid.length ? PACGetOrigin(mid) : nil;
        CGRect raw;
        if (o.count < 2 || !PACRawFrame(m, ov, &raw) || CGRectIsEmpty(raw)) continue;
        NSInteger c = (NSInteger)o[0].unsignedIntegerValue, a = (NSInteger)o[1].unsignedIntegerValue;
        if (raw.origin.x < minX) { minX = raw.origin.x; cA = c; anyX = YES; }
        if (raw.origin.x > maxX) { maxX = raw.origin.x; cB = c; }
        if (raw.origin.y < minY) { minY = raw.origin.y; rA = a; anyY = YES; }
        if (raw.origin.y > maxY) { maxY = raw.origin.y; rB = a; }
        minW = MIN(minW, raw.size.width);
    }
    if (!anyX || !anyY) return;
    CGFloat stepX = (cB != cA) ? (maxX - minX) / (CGFloat)(cB - cA) : 0.0;
    CGFloat stepY = (rB != rA) ? (maxY - minY) / (CGFloat)(rB - rA) : 0.0;
    CGFloat step = 0.0;
    if (stepX > 0.0 && stepY > 0.0) {
        if (fabs(stepX - stepY) > 1.0) return;
        step = (stepX + stepY) * 0.5;
    } else {
        step = MAX(stepX, stepY);
    }
    if (step < 55.0 || step > 130.0 || minW < 45.0 || minW > 120.0) return;
    CGFloat cell = floor(minW * 2.0 + 0.5) / 2.0;
    step = floor(step * 2.0 + 0.5) / 2.0;
    CGFloat gap = step - cell;
    if (gap < 4.0 || gap > 40.0) return;
    if (fabs(cell - PACCGridCell()) < 0.4 && fabs(gap - PACCGridGap()) < 0.4) {
        NSString *rk0 = PACResKey();
        CFPropertyListRef sk = CFPreferencesCopyAppValue(CFSTR("GridResKey"), CFSTR("pawxed.ccock26.preferences"));
        BOOL same = sk && CFGetTypeID(sk) == CFStringGetTypeID() && [(__bridge NSString *)sk isEqualToString:rk0];
        if (sk) CFRelease(sk);
        if (!same) {
            CFPreferencesSetAppValue(CFSTR("GridCell"), (__bridge CFPropertyListRef)@(cell), CFSTR("pawxed.ccock26.preferences"));
            CFPreferencesSetAppValue(CFSTR("GridGap"),  (__bridge CFPropertyListRef)@(gap),  CFSTR("pawxed.ccock26.preferences"));
            CFPreferencesSetAppValue(CFSTR("GridResKey"), (__bridge CFPropertyListRef)rk0, CFSTR("pawxed.ccock26.preferences"));
            CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
        }
        gPACMetricsAuth = YES;
        PACRefreshGridConstants();
        PACMigrateAnchorsForStride();
        return;
    }

    PACCSetGridMetrics(cell, gap);
    CFPreferencesSetAppValue(CFSTR("GridCell"), (__bridge CFPropertyListRef)@(cell), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("GridGap"),  (__bridge CFPropertyListRef)@(gap),  CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("GridResKey"), (__bridge CFPropertyListRef)PACResKey(), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
    gPACMetricsAuth = YES;
    PACRefreshGridConstants();
    PACMigrateAnchorsForStride();
    PACCSizeLog([NSString stringWithFormat:@"grid metrics measured for %@: cell %.1f gap %.1f stride %lu", PACResKey(), cell, gap, (unsigned long)kPACStride]);
    [ov.view setNeedsLayout];
}

static UIViewController *PACModuleAtPoint(CGPoint pt, UIViewController *overlay) {
    UIViewController *best = nil;
    CGFloat bestD = CGFLOAT_MAX;
    for (UIViewController *m in ModuleControllers(overlay)) {
        CGRect f = PACVisibleFrame(m, overlay);
        if (CGRectIsEmpty(f)) continue;
        if (CGRectContainsPoint(f, pt)) {
            CGFloat d = hypot(CGRectGetMidX(f) - pt.x, CGRectGetMidY(f) - pt.y);
            if (d < bestD) { bestD = d; best = m; }
        }
    }
    return best;
}

CGFloat PACCGridTopY(UIViewController *ov) {
    return ov ? PACGridBase(ov).y : 0.0;
}

static CGPoint PACGridBase(UIViewController *overlay) {
    PACRefreshGridConstants();
    PACEnsureStore();
    CGFloat bx = CGFLOAT_MAX, by = CGFLOAT_MAX;
    NSInteger page = MAX((NSInteger)0, gCurrentPage);
    for (UIViewController *m in ModuleControllers(overlay)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        NSArray<NSNumber *> *o = PACGetOrigin(mid);
        if (o.count < 2) continue;
        NSUInteger c = o[0].unsignedIntegerValue;
        NSUInteger a = o[1].unsignedIntegerValue;
        NSInteger lr = (NSInteger)a - page * (NSInteger)kPACStride;
        if (lr < 0 || lr > (NSInteger)kPACStride * 2) continue;
        CGRect f = PACVisibleFrame(m, overlay);
        if (CGRectIsEmpty(f)) continue;
        CGFloat x = CGRectGetMinX(f) - (CGFloat)c * kPACStep * PACSS();
        CGFloat y = CGRectGetMinY(f) - (CGFloat)lr * kPACStep * PACSS();
        if (x < bx) bx = x;
        if (y < by) by = y;
    }
    if (bx == CGFLOAT_MAX) {
        CGFloat w = CGRectGetWidth(overlay.view.bounds);
        CGFloat gw = (kPACCols * kPACCell + (kPACCols - 1) * kPACgap) * PACSS();
        bx = (w - gw) * 0.5;
        CGFloat top = CGFLOAT_MAX;
        for (UIViewController *m in ModuleControllers(overlay)) {
            NSString *mid = PACMid(m);
            if (!mid.length) continue;
            NSArray<NSNumber *> *o = PACGetOrigin(mid);
            if (o.count < 2) continue;
            CGRect f = PACVisibleFrame(m, overlay);
            if (CGRectIsEmpty(f)) continue;
            NSUInteger lr = o[1].unsignedIntegerValue % kPACStride;
            CGFloat y = CGRectGetMinY(f) - (CGFloat)lr * kPACStep * PACSS();
            if (y < top) top = y;
        }
        by = (top == CGFLOAT_MAX) ? 157.0 : top;
    }
    return CGPointMake(bx, by);
}

static NSUInteger PACVisibleRowCap(UIViewController *ov) {
    if (!ov || !ov.view) return kPACRows - 1;
    CGPoint base = PACGridBase(ov);
    CGFloat overlayH = CGRectGetHeight(ov.view.bounds);
    CGFloat safeBottom = ov.view.safeAreaInsets.bottom;
    if (safeBottom < 1.0) safeBottom = 20.0;
    CGFloat usableBottom = overlayH - safeBottom - 8.0;
    CGFloat usableH = usableBottom - base.y;
    if (!PACIsLandscape() && CGRectGetHeight(UIScreen.mainScreen.bounds) < 800.0) {
        usableH = overlayH - 4.0 - base.y + kPACgap * PACSS();
    }
    if (usableH < kPACStep * PACSS()) return 0;
    NSInteger rows = (NSInteger)floor(usableH / (kPACStep * PACSS()));
    if (rows <= 0) rows = 1;
    NSUInteger cap = (NSUInteger)MAX(0, MIN((NSInteger)kPACRows - 1, rows - 1));
    return cap;
}

static NSArray<NSNumber *> *PACKnownBaseSize(NSString *mid) {
    if (!mid.length) return nil;
    NSString *lower = mid.lowercaseString;
    NSArray<NSArray<NSString *> *> *entries = @[
        @[@"control-center.connectivitymodule", @"2", @"2"],
        @[@"connectivitymodule", @"2", @"2"],
        @[@"mediaremote.controlcenter.nowplaying", @"2", @"2"],
        @[@"mediaremote.controlcenter.audio", @"1", @"2"],
        @[@"control-center.displaymodule", @"1", @"2"],
        @[@"control-center.focusui", @"2", @"1"],
        @[@"focusui", @"2", @"1"],
        @[@"donotdisturb", @"2", @"1"],
    ];
    for (NSArray *entry in entries) {
        if ([lower containsString:entry[0]]) {
            return @[@([entry[1] integerValue]), @([entry[2] integerValue])];
        }
    }
    return nil;
}

static void PACEnsureBaseSize(UIViewController *m, UIViewController *ov) {
    NSString *mid = PACMid(m);
    if (!mid.length) return;

    NSArray<NSNumber *> *known = PACKnownBaseSize(mid);
    if (known.count == 2) {
        if (![gEditBaseSizes[mid] isEqualToArray:known]) {
            gEditBaseSizes[mid] = known;
            PACSaveStore();
        }
        return;
    }

    if (gEditSizes[mid]) {
        if (![gEditBaseSizes[mid] isEqualToArray:@[@1, @1]]) {
            gEditBaseSizes[mid] = @[@1, @1];
            PACSaveStore();
        }
        return;
    }

    NSArray<NSNumber *> *existing = gEditBaseSizes[mid];
    if (existing.count >= 2 &&
        (existing[0].integerValue != 1 || existing[1].integerValue != 1)) {
        gEditBaseSizes[mid] = @[@1, @1];
        PACSaveStore();
        return;
    }
    if (existing) return;

    CGRect f = PACVisibleFrame(m, ov);
    if (CGRectIsEmpty(f)) return;
    NSUInteger w = (NSUInteger)MAX(1, MIN((NSInteger)kPACCols, (NSInteger)llround((CGRectGetWidth(f) / PACSS() + kPACgap) / kPACStep)));
    NSUInteger h = (NSUInteger)MAX(1, MIN((NSInteger)kPACRows, (NSInteger)llround((CGRectGetHeight(f) / PACSS() + kPACgap) / kPACStep)));
    gEditBaseSizes[mid] = @[@(w), @(h)];
    PACSaveStore();
}

static void PACEffectiveSize(NSString *mid, NSUInteger *w, NSUInteger *h) {
    PACEnsureStore();
    NSArray<NSNumber *> *s = gEditSizes[mid];
    if (!s) s = gEditBaseSizes[mid];
    *w = s.count >= 2 ? s[0].unsignedIntegerValue : 1;
    *h = s.count >= 2 ? s[1].unsignedIntegerValue : 1;
}

static void PACPresentationSize(NSString *mid, NSUInteger *w, NSUInteger *h) {
    if (gPACPendingResizeID && [gPACPendingResizeID isEqualToString:mid] &&
        gPACPendingResizeSize.width && gPACPendingResizeSize.height) {
        *w = gPACPendingResizeSize.width;
        *h = gPACPendingResizeSize.height;
        return;
    }
    PACEffectiveSize(mid, w, h);
}

typedef struct { NSTimeInterval duration; CGFloat c1x, c1y, c2x, c2y; } PACAnimSpec;

static PACAnimSpec PACResizeSpec(void) {
    if (gExperimentalPagingEnabled) return (PACAnimSpec){0.58, 0.32, 0.72, 0.0, 1.0};
    return (PACAnimSpec){0.25, 0.25, 0.10, 0.25, 1.0};
}

static CAMediaTimingFunction *PACResizeTiming(PACAnimSpec sp) {
    return [CAMediaTimingFunction functionWithControlPoints:(float)sp.c1x :(float)sp.c1y :(float)sp.c2x :(float)sp.c2y];
}

static BOOL PACAnimationsAllowed(void) {
    return CACurrentMediaTime() >= gPACRotationQuietUntil;
}

static BOOL PACModuleSupportsResizing(NSString *mid) {
    if (!mid.length) return NO;
    NSString *lower = mid.lowercaseString;
    if ([lower isEqualToString:@"com.apple.control-center.displaymodule"]) return NO;
    if ([lower containsString:@"mediaremote.controlcenter.audio"]) return NO;
    NSArray<NSNumber *> *base = gEditBaseSizes[mid];
    if (!base) base = PACKnownBaseSize(mid);
    if (base.count < 2) return NO;
    NSUInteger w = base[0].unsignedIntegerValue;
    NSUInteger h = base[1].unsignedIntegerValue;
    if (w == 1 && h == 1) return YES;
    if (w == 2 && h == 2) return YES;
    if (w == 2 && h == 1) return YES;
    return NO;
}

static BOOL PACSizeAllowed(NSUInteger w, NSUInteger h) {
    if (w == 0 || h == 0) return NO;
    if (w > kPACCols || h > kPACRows) return NO;
    if (w > 4 || h > 4) return NO;
    return YES;
}

static BOOL PACSizeAllowedFor(NSString *mid, NSUInteger w, NSUInteger h) {
    if (PACCBigKind(mid)) return PACCBigSizeAllowed(mid, w, h) && w <= kPACCols && h <= kPACRows;
    return PACSizeAllowed(w, h);
}

static BOOL PACDragSizeAllowedForModule(NSString *mid, NSUInteger w, NSUInteger h) {
    if (PACSizeAllowedFor(mid, w, h)) return YES;
    if (PACModuleSupportsResizing(mid)) return NO;
    NSUInteger bw = 1, bh = 1;
    PACEffectiveSize(mid, &bw, &bh);
    return (w == bw && h == bh);
}

static CCUILayoutSize PACResizeCandidate(NSString *mid, NSUInteger startW, NSUInteger startH, CGPoint translation) {
    if (!PACCBigKind(mid)) {
        // 0.8.160: free drag in any direction; the candidate is always the allowed size closest to where the finger is (no "stuck" at a size limit).
        // A module whose base size is 1x1 can only be 1x1, 2x1 or 2x2.
        CGFloat step = kPACStep * PACSS();
        CGFloat wantW = (CGFloat)startW + translation.x / step, wantH = (CGFloat)startH + translation.y / step;
        NSArray<NSNumber *> *base = gEditBaseSizes[mid];
        if (!base) base = PACKnownBaseSize(mid);
        BOOL oneByOne = (base.count >= 2 && base[0].unsignedIntegerValue == 1 && base[1].unsignedIntegerValue == 1);
        NSUInteger oneCands[][2] = { {1, 1}, {2, 1}, {2, 2} };
        CGFloat best = CGFLOAT_MAX; NSUInteger bw = startW, bh = startH;
        for (NSUInteger w = 1; w <= 4; w++) {
            for (NSUInteger h = 1; h <= 4; h++) {
                if (!PACSizeAllowed(w, h)) continue;
                if (oneByOne) {
                    BOOL ok = NO;
                    for (int i = 0; i < 3; i++) if (oneCands[i][0] == w && oneCands[i][1] == h) ok = YES;
                    if (!ok) continue;
                }
                CGFloat dw = (CGFloat)w - wantW, dh = (CGFloat)h - wantH, d = dw * dw + dh * dh;
                if (d < best) { best = d; bw = w; bh = h; }
            }
        }
        return (CCUILayoutSize){bw, bh};
    }
    NSInteger dc = (NSInteger)floor(translation.x / (kPACStep * PACSS()) + 0.5);
    NSInteger dr = (NSInteger)floor(translation.y / (kPACStep * PACSS()) + 0.5);
    NSInteger nw = MAX(1, MIN(4, (NSInteger)startW + dc));
    NSInteger nh = MAX(1, MIN(4, (NSInteger)startH + dr));
    if (PACCBigKind(mid)) {
        nh = MAX(1, MIN(8, (NSInteger)startH + dr));
        NSUInteger sw = 2, sh = 2;
        PACCBigSnapSize(mid, nw, nh, &sw, &sh);
        return (CCUILayoutSize){sw, sh};
    }
    return (CCUILayoutSize){(NSUInteger)nw, (NSUInteger)nh};
}

static NSString *PACBundleDisplayName(NSBundle *bundle) {
    if (!bundle) return nil;
    static NSSet<NSString *> *ignored = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ignored = [NSSet setWithArray:@[
            @"ControlCenter", @"ControlCenterSettings", @"ControlCenterUIKit",
            @"ControlCenterServices", @"ControlCenterUI", @"ControlCenterSettingsBundles",
            @"CCSupport", @"SpringBoard", @"Preferences", @"UIKit", @"Foundation"]];
    });
    NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    if (!name.length) name = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
    if (!name.length) return nil;
    if ([ignored containsObject:name]) return nil;
    return name;
}

static NSString *PACPrettyNameForModule(UIViewController *m) {
    if (!m) return @"Control";

    NSString *mid = PACMid(m);
    NSString *lower = mid.lowercaseString;

    if ([lower containsString:@"screencapture"]) return @"Screen Recording";
    if ([lower containsString:@"control-center.displaymodule"] ||
        [lower isEqualToString:@"displaymodule"]) return @"Brightness";
    if ([lower containsString:@"controlcenter.audio"]) return @"Volume";
    if ([lower containsString:@"accessibility"]) return @"Accessibility Shortcuts";

    id contentModule = nil;
    @try { contentModule = [m valueForKey:@"module"]; } @catch (__unused NSException *e) {}
    for (NSString *key in @[@"displayName", @"title"]) {
        @try {
            id v = [contentModule valueForKey:key];
            if ([v isKindOfClass:NSString.class] && [v length]) return v;
        } @catch (__unused NSException *e) {}
    }

    id prov = PACSettingsProvider();
    if (prov) {
        id meta = nil;
        SEL metaSel = NSSelectorFromString(@"moduleMetadataForModuleIdentifier:");
        if ([prov respondsToSelector:metaSel]) {
            meta = ((id (*)(id, SEL, id))objc_msgSend)(prov, metaSel, mid);
        }
        if (!meta) {
            @try {
                NSDictionary *all = [prov valueForKey:@"moduleMetadata"];
                if ([all isKindOfClass:NSDictionary.class]) meta = all[mid];
            } @catch (__unused NSException *e) {}
        }
        for (NSString *key in @[@"displayName", @"name", @"title", @"localizedName"]) {
            @try {
                id v = [meta valueForKey:key];
                if ([v isKindOfClass:NSString.class] && [v length]) return v;
            } @catch (__unused NSException *e) {}
        }
        NSURL *bundleURL = nil;
        NSString *bundlePath = nil;
        @try { id v = [meta valueForKey:@"bundleURL"];
            if ([v isKindOfClass:NSURL.class]) bundleURL = v; } @catch (__unused NSException *e) {}
        @try { id v = [meta valueForKey:@"bundlePath"];
            if ([v isKindOfClass:NSString.class]) bundlePath = v; } @catch (__unused NSException *e) {}
        NSBundle *bundle = bundleURL ? [NSBundle bundleWithURL:bundleURL]
                      : bundlePath ? [NSBundle bundleWithPath:bundlePath] : nil;
        NSString *metaBundleName = PACBundleDisplayName(bundle);
        if (metaBundleName.length) return metaBundleName;
    }

    if (contentModule) {
        NSString *classBundleName = PACBundleDisplayName([NSBundle bundleForClass:[contentModule class]]);
        if (classBundleName.length) return classBundleName;
    }

    NSString *label = m.view.accessibilityLabel;
    if (label.length) return label;
    UIView *pres = objc_getAssociatedObject(m.view, kPACPresKey);
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:m.view.subviews];
    while (queue.count) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (pres && v == pres) continue;
        if (v.accessibilityLabel.length) { label = v.accessibilityLabel; break; }
        [queue addObjectsFromArray:v.subviews];
    }
    if (label.length) return label;

    if (!mid.length) return @"Control";
    NSString *last = [mid componentsSeparatedByString:@"."].lastObject;
    if ([last hasSuffix:@"Module"] && last.length > 6) last = [last substringToIndex:last.length - 6];
    if (!last.length) return @"Control";
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < last.length; i++) {
        unichar c = [last characterAtIndex:i];
        if (i > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:c]) {
            [result appendString:@" "];
        }
        [result appendFormat:@"%C", c];
    }
    return result.length ? result : @"Control";
}

static BOOL PACRectsOverlap(PACRect a, PACRect b) {
    return (a.c < b.c + b.w && b.c < a.c + a.w &&
            a.r < b.r + b.h && b.r < a.r + a.h);
}

static BOOL PACFindFreeCellFor(NSDictionary<NSString *, NSValue *> *occupied,
                                NSUInteger preferCol, NSUInteger preferRow,
                                NSUInteger w, NSUInteger h,
                                NSUInteger maxRow,
                                NSUInteger *outCol, NSUInteger *outRow) {
    if (w == 0 || h == 0 || w > kPACCols || h > kPACRows) return NO;
    NSInteger maxC = (NSInteger)kPACCols - (NSInteger)w;
    NSInteger maxR = MIN((NSInteger)maxRow, (NSInteger)kPACRows - (NSInteger)h);
    if (maxC < 0 || maxR < 0) return NO;

    BOOL found = NO;
    NSInteger bestScore = NSIntegerMax;
    NSUInteger bestCol = 0, bestRow = 0;

    for (NSInteger r = 0; r <= maxR; r++) {
        for (NSInteger c = 0; c <= maxC; c++) {
            PACRect t = {(NSUInteger)c, (NSUInteger)r, w, h};
            BOOL ok = YES;
            for (NSValue *v in occupied.allValues) {
                PACRect o = {};
                [v getValue:&o];
                if (PACRectsOverlap(t, o)) { ok = NO; break; }
            }
            if (!ok) continue;
            NSInteger dx = c - (NSInteger)preferCol;
            NSInteger dy = r - (NSInteger)preferRow;
            NSInteger score = labs((long)dx) + labs((long)dy);
            if (score < bestScore ||
                (score == bestScore && (r < (NSInteger)bestRow ||
                 (r == (NSInteger)bestRow && c < (NSInteger)bestCol)))) {
                bestScore = score;
                bestCol = (NSUInteger)c;
                bestRow = (NSUInteger)r;
                found = YES;
            }
        }
    }
    if (found) { *outCol = bestCol; *outRow = bestRow; }
    return found;
}

static id PACSettingsProvider(void) {
    Class c = NSClassFromString(@"CCSModuleSettingsProvider");
    SEL s = NSSelectorFromString(@"sharedProvider");
    return (c && [c respondsToSelector:s]) ? ((id (*)(id, SEL))objc_msgSend)(c, s) : nil;
}

static NSArray<NSString *> *PACProviderOrderedIdentifiers(void) {
    id prov = PACSettingsProvider();
    SEL sel = NSSelectorFromString(@"orderedUserEnabledModuleIdentifiers");
    if (!prov || ![prov respondsToSelector:sel]) return nil;
    id list = ((id (*)(id, SEL))objc_msgSend)(prov, sel);
    return [list isKindOfClass:NSArray.class] ? (NSArray<NSString *> *)list : nil;
}

static UIView *PACModuleButtonView(UIView *moduleView) {
    if (!moduleView) return moduleView;
    if (kClsCCUIButtonModuleView && [moduleView isKindOfClass:kClsCCUIButtonModuleView]) return moduleView;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:moduleView.subviews];
    while (queue.count) {
        UIView *v = queue.lastObject;
        [queue removeLastObject];
        if (kClsCCUIButtonModuleView && [v isKindOfClass:kClsCCUIButtonModuleView]) return v;
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
    return moduleView;
}

static NSArray<UIView *> *PACCompactGlyphHosts(UIView *view) {
    if (!view) return @[];
    NSMutableArray<UIView *> *hosts = [NSMutableArray array];
    for (NSString *key in @[@"_glyphImageView", @"glyphImageView", @"_glyphPackageView", @"glyphPackageView"]) {
        @try {
            id cand = [view valueForKey:key];
            if ([cand isKindOfClass:UIView.class] && ![hosts containsObject:cand]) [hosts addObject:cand];
        } @catch (__unused NSException *e) {}
    }
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:view.subviews];
    while (queue.count) {
        UIView *v = queue.lastObject;
        [queue removeLastObject];
        if (v.tag == 9101 || v.tag == 9102) continue;
        BOOL hit = kClsCCUICAPackageView && [v isKindOfClass:kClsCCUICAPackageView];
        if (!hit) {
            NSString *cls = NSStringFromClass(v.class);
            hit = [cls isEqualToString:@"CCUICAPackageView"] || [cls containsString:@"CAPackage"];
        }
        if (!hit && [v isKindOfClass:UIImageView.class]) {
            UIImageView *iv = (UIImageView *)v;
            CGFloat mn = MIN(CGRectGetWidth(v.bounds), CGRectGetHeight(v.bounds));
            hit = iv.image != nil && mn >= 16.0 && !v.hidden && v.alpha > 0.01;
        }
        if (hit && ![hosts containsObject:v]) [hosts addObject:v];
        if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
    }
    return hosts;
}

static BOOL PACIsGeometryKeyPath(NSString *keyPath) {
    return [keyPath hasPrefix:@"position"] ||
           [keyPath hasPrefix:@"bounds"] ||
           [keyPath hasPrefix:@"transform"] ||
           [keyPath hasPrefix:@"anchorPoint"];
}

static BOOL PACViewIsPinnedGlyph(UIView *view) {
    BOOL glyphSeen = NO;
    UIView *a = view;
    for (NSUInteger i = 0; a && i < 8; i++, a = a.superview) {
        if (objc_getAssociatedObject(a, kPACIconPinKey)) return glyphSeen;
        NSString *cls = NSStringFromClass(a.class);
        if ([a isKindOfClass:UIImageView.class] || [cls containsString:@"CAPackage"]) glyphSeen = YES;
    }
    return NO;
}

static BOOL PACShouldBlockGlyphAnimation(CALayer *layer, CAAnimation *anim) {
    if (![anim isKindOfClass:CAPropertyAnimation.class]) return NO;
    if (!PACIsGeometryKeyPath(((CAPropertyAnimation *)anim).keyPath)) return NO;
    CALayer *l = layer;
    for (NSUInteger i = 0; l && i < 8; i++, l = l.superlayer) {
        id d = l.delegate;
        if ([d isKindOfClass:UIView.class]) return PACViewIsPinnedGlyph((UIView *)d);
    }
    return NO;
}

static void PACLayoutModuleIcon(UIViewController *m) {
    if (!m || !m.view) return;
    UIView *buttonView = PACModuleButtonView(m.view);
    NSArray<UIView *> *glyphs = PACCompactGlyphHosts(buttonView);
    CGPoint targetInButton = CGPointMake(kPACCell * 0.5, kPACCell * 0.5);
    CGSize pacBs = buttonView.bounds.size;
    if (pacBs.width > kPACCell * 1.5 && pacBs.height > kPACCell * 1.5) targetInButton = CGPointMake(kPACCell * 0.5, kPACCell * 0.5);
    objc_setAssociatedObject(buttonView, kPACIconPinKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (UIView *glyph in glyphs) {
        UIView *host = glyph.superview;
        if (!host) continue;
        CGPoint target = [buttonView convertPoint:targetInButton toView:host];

        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            for (NSString *k in [glyph.layer.animationKeys copy]) {
                CAAnimation *a = [glyph.layer animationForKey:k];
                if ([a isKindOfClass:CAPropertyAnimation.class] &&
                    PACIsGeometryKeyPath(((CAPropertyAnimation *)a).keyPath)) {
                    [glyph.layer removeAnimationForKey:k];
                }
            }
            glyph.layer.transform = CATransform3DIdentity;
            glyph.center = target;
            [CATransaction commit];
        }];
    }
}

static void PACRestoreModuleIcon(UIViewController *m) {
    if (!m || !m.view) return;
    UIView *buttonView = PACModuleButtonView(m.view);
    NSArray<UIView *> *glyphs = PACCompactGlyphHosts(buttonView);
    for (UIView *glyph in glyphs) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [glyph.layer removeAnimationForKey:@"pac.glide"];
        glyph.transform = CGAffineTransformIdentity;
        [CATransaction commit];
    }
}

static CGFloat PACRadiusForSize(NSUInteger w, NSUInteger h) {
    if (w == 0 || h == 0) return 22.0;
    if (w == 2 && h == 2) return 33.0;   // 0.8.160: 2x2 = same radius as the Connectivity 4x7 boxes

    CGFloat widthPt  = (CGFloat)w * kPACCell + ((CGFloat)w - 1.0) * kPACgap;
    CGFloat heightPt = (CGFloat)h * kPACCell + ((CGFloat)h - 1.0) * kPACgap;
    if (widthPt <= 0.0 || heightPt <= 0.0) return 22.0;

    if (PACCLIQIsActive()) {
        CGFloat mn = MIN(widthPt, heightPt), mx = MAX(widthPt, heightPt);
        (void)mx;
        return MIN(floor(kPACCell * 0.5), floor(mn * 0.5));
    }

    return calculatedRadius(CGRectMake(0.0, 0.0, widthPt, heightPt), 22.0);
}

// 0.8.160: the radius PACCEdit gives a 2x2 module; tweak.xm uses it for the CALayer-level hook so every layer of the tile has the SAME radius
extern "C" CGFloat PACC2x2Radius(void);
extern "C" CGFloat PACC2x2Radius(void) { return PACRadiusForSize(2, 2); }

// 0.8.160: LiquidAss (liquidass.dylib) rounds every module container to 38 (half of a 1x1) and its CALayer setCornerRadius: hook REPLACES any
// value written there with that "desired" radius, kept as an associated NSNumber under a private static key. Our 28/33 never stuck (read back 38).
// The key is "static void *k = &k" in liquidass' __DATA,__data: find every self-pointing word there and, on a 2x2 layer, replace the desired radius.
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <strings.h>
static NSArray<NSValue *> *PACLGDesiredKeys(void) {
    static NSArray<NSValue *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSValue *> *a2 = [NSMutableArray array];
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *nm = _dyld_get_image_name(i);
            if (!nm || !strcasestr(nm, "liquidass")) continue;
            const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(i);
            unsigned long sz = 0;
            uint8_t *d = getsectiondata(h, "__DATA", "__data", &sz);
            if (!d) continue;
            for (unsigned long o = 0; o + sizeof(void *) <= sz && a2.count < 200; o += sizeof(void *)) {
                void **p = (void **)(d + o);
                if (*p == (void *)p) [a2 addObject:[NSValue valueWithPointer:p]];
            }
        }
        keys = a2;
        PACCSizeLog([NSString stringWithFormat:@"r2x2lgkeys candidates=%lu", (unsigned long)a2.count]);
    });
    return keys;
}
extern "C" void PACCOverrideLGDesired(CALayer *l, CGFloat r);
extern "C" void PACCOverrideLGDesired(CALayer *l, CGFloat r) {
    for (NSValue *kv in PACLGDesiredKeys()) {
        const void *k = kv.pointerValue;
        id o = objc_getAssociatedObject(l, k);
        if ([o isKindOfClass:NSNumber.class]) {
            double v = [o doubleValue];
            if (v > 12.0 && v < 60.0 && fabs(v - r) > 0.5) {
                objc_setAssociatedObject(l, k, @(r), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                static int gOvLogs = 0;
                if (gOvLogs++ < 8) PACCSizeLog([NSString stringWithFormat:@"r2x2lgdesired %.1f -> %.1f", v, r]);
            }
        }
    }
}

static CGFloat PACRadiusForMid(NSString *mid, NSUInteger w, NSUInteger h) {
    if (w == 4 && h == 2 && PACCBigKind(mid) == 2) return 30.0;
    return PACRadiusForSize(w, h);
}


static void PACLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

// 0.8.160: LiquidAss applyFilters returns early once a filter is attached, so the shader keeps the radius step it was first built with.
// When our radius fix changes the corner radius (or the card is resized) the glass must be rebuilt, otherwise Music 4x2 stays pill-shaped.
static void PACLGRefilterIfNeeded(UIView *g) {
    static const char kStep = 0;
    CGFloat shortest = MIN(g.bounds.size.width, g.bounds.size.height);
    if (shortest < 1.0) return;
    NSInteger step = (NSInteger)llround(MAX(0.0, MIN(0.5, g.layer.cornerRadius / shortest)) * 32.0);
    NSNumber *old = objc_getAssociatedObject(g, &kStep);
    if (old && labs(old.integerValue - step) < 1) return;
    objc_setAssociatedObject(g, &kStep, @(step), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SEL inv = NSSelectorFromString(@"lgInvalidateFilterContents");
    if ([g respondsToSelector:inv]) ((void (*)(id, SEL))objc_msgSend)(g, inv);
}

void PACBigFixLGRadius(UIView *g, CGFloat r) {
    if (PACCLIQGlassOn()) { g.hidden = YES; [g removeFromSuperview]; return; }
    BOOL changed = fabs(g.layer.cornerRadius - r) > 0.5;
    if (changed) g.layer.cornerRadius = r;
    @try {
        CGRect sr = [[g valueForKey:@"lgShapeRect"] CGRectValue];
        if (!CGRectIsEmpty(sr) && fabs([[g valueForKey:@"lgShapeCornerRadius"] doubleValue] - r) > 0.5) {
            [g setValue:@(r) forKey:@"lgShapeCornerRadius"];
            changed = YES;
        }
        // 0.8.160: the shape LiquidAss draws must cover exactly the glass view; a stale rect (card resized after the glass was made) gives uneven corners
        if (!CGRectIsEmpty(sr) && !CGRectEqualToRect(sr, g.bounds)) {
            [g setValue:[NSValue valueWithCGRect:g.bounds] forKey:@"lgShapeRect"];
            changed = YES;
        }
        static NSString *lastBig;
        NSString *bs = [NSString stringWithFormat:@"bounds %@ shape %@ r %.1f layerR %.1f curve %@ cls %@", NSStringFromCGRect(g.bounds), NSStringFromCGRect(sr), r, g.layer.cornerRadius, g.layer.cornerCurve, NSStringFromClass(g.class)];
        if (![bs isEqualToString:lastBig]) { lastBig = bs; PACCSizeLog([NSString stringWithFormat:@"glass bigcard %@", bs]); }
    } @catch (__unused NSException *ex) {}
    if (changed) {
        g.layer.cornerCurve = kCACornerCurveContinuous;
        if ([g respondsToSelector:NSSelectorFromString(@"updateSpecular")]) ((void (*)(id, SEL))objc_msgSend)(g, NSSelectorFromString(@"updateSpecular"));
    }
    PACLGRefilterIfNeeded(g);
}

void PACBigRefreshLG(UIView *root) {
    if (!root) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:root.subviews];
    NSUInteger seen = 0;
    while (q.count && seen++ < 60) {
        UIView *v = q.firstObject;
        [q removeObjectAtIndex:0];
        NSString *cn = NSStringFromClass(v.class);
        if ([cn hasPrefix:@"LG"] && [cn containsString:@"Backdrop"]) {
            if ([v respondsToSelector:NSSelectorFromString(@"updateSpecular")]) ((void (*)(id, SEL))objc_msgSend)(v, NSSelectorFromString(@"updateSpecular"));
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
    [root setNeedsLayout];
}

static void PACFixGlassRadius(UIView *g) {
    if (!PACCLIQIsActive()) return;
    PACStartLGSweeper();
    for (UIView *a = g.superview; a; a = a.superview) {
        NSString *an = NSStringFromClass(a.class);
        if ([an isEqualToString:@"PACBigCard"] || [an isEqualToString:@"PACBigMusic"] || [an isEqualToString:@"PACBigConn"] || [an isEqualToString:@"PACBigToggle"]) { PACBigFixLGRadius(g, a.layer.cornerRadius); return; }
        if ([an isEqualToString:@"CCUIContentModuleContainerView"]) break;
    }
    UIView *module = nil;
    NSMutableString *chain = [NSMutableString string];
    for (UIView *a = g.superview; a; a = a.superview) {
        NSString *n = NSStringFromClass(a.class);
        [chain appendFormat:@"%@ > ", n];
        if ([n isEqualToString:@"CCUIContentModuleContainerView"]) { module = a; break; }
    }
    if (module && PACCLIQGlassOn()) {
        // the stock material is removed for good; make sure our own glass sits in its host first
        UIView *lgHost = g.superview;
        if (lgHost && lgHost.bounds.size.width > 30.0 && lgHost.bounds.size.height > 30.0 && !PACHostHasBigConn(lgHost))
            PACCLIQApplyGlassOwn(lgHost, PACOwnGlassRadius(lgHost, floor(kPACCell * 0.5)));
        g.hidden = YES; [g removeFromSuperview];
        return;
    }
    CGSize gs = g.bounds.size;
    {
        // diagnostics: every distinct LiquidAss glass view seen under a module (why is the stock LG still there / why is no own glass made)
        static NSMutableSet<NSString *> *seenLG;
        if (!seenLG) seenLG = [NSMutableSet set];
        NSString *ls = [NSString stringWithFormat:@"glass seen g=%@ r=%.1f hidden=%d alpha=%.2f host=%@ hostB=%@ module=%@ chain=%@", NSStringFromCGRect(g.frame), g.layer.cornerRadius, (int)g.hidden, g.alpha,
                        NSStringFromClass(g.superview.class), NSStringFromCGSize(g.superview.bounds.size), module ? NSStringFromCGSize(module.bounds.size) : @"-", chain];
        if (![seenLG containsObject:ls] && seenLG.count < 40) { [seenLG addObject:ls]; PACCSizeLog(ls); }
    }
    BOOL wide = gs.width > 200 && g.layer.cornerRadius > 50;
    static int skipLogged = 0, skipLogged2 = 0;
    BOOL panel = !module && g.superview && [NSStringFromClass(g.superview.class) hasPrefix:@"CCUIContentModuleContentContainer"]
                 && gs.width > 300 && gs.height > 300;
    if (!module && !panel && PACCLIQGlassOn()) {
        // expanded module panels (Calculator ...): the LiquidAss view is removed here too, our own glass takes its place
        BOOL inCC = NO;
        for (UIView *a = g.superview; a; a = a.superview) { NSString *n = NSStringFromClass(a.class); if ([n hasPrefix:@"CCUI"]) { inCC = YES; break; } }
        UIView *ph = g.superview;
        if (inCC && ph && ph.bounds.size.width > 30.0 && ph.bounds.size.height > 30.0 && !PACHostHasBigConn(ph)) {
            CGFloat pr = g.layer.cornerRadius > 1.0 ? g.layer.cornerRadius : 30.0;
            PACCLIQApplyGlassOwn(ph, MIN(pr, MIN(ph.bounds.size.width, ph.bounds.size.height) * 0.5));
            g.hidden = YES; [g removeFromSuperview];
            return;
        }
    }
    if (!module && !panel) { if (wide && skipLogged++ < 6) PACCSizeLog([NSString stringWithFormat:@"glass skip (no module) %@ size=%@ r=%.1f", chain, NSStringFromCGSize(gs), g.layer.cornerRadius]); return; }
    CGSize ms = panel ? gs : module.bounds.size;
    if (gs.width < 30 || gs.height < 30) return;
    if (gs.width < ms.width * 0.8 && gs.height < ms.height * 0.8) {
        if (wide && skipLogged2++ < 6) PACCSizeLog([NSString stringWithFormat:@"glass skip (size) %@ module=%@ %@", NSStringFromCGSize(gs), NSStringFromCGSize(ms), chain]);
        return;
    }
    CGFloat r = MIN(floor(kPACCell * 0.5), MIN(gs.width, gs.height) * 0.5);
    // 0.8.160: every module uses our own PACCLIQ glass instead of the LiquidAss LGLiveBackdropView: it follows the frame live (free resize)
    // and has no stale radius step. The LG view is only hidden, never removed.
    if (!panel && PACCLIQGlassOn() && g.superview &&
        fabs(g.frame.origin.x) < 2.0 && fabs(g.frame.origin.y) < 2.0 &&
        fabs(g.frame.size.width - g.superview.bounds.size.width) < 3.0 && fabs(g.frame.size.height - g.superview.bounds.size.height) < 3.0) {
        BOOL live = PACCLIQApplyGlassOwn(g.superview, PACOwnGlassRadius(g.superview, r));
        if (!g.hidden) g.hidden = YES;
        if (g.alpha > 0.01) g.alpha = 0.0;
        {
            static NSMutableSet<NSString *> *seen;
            if (!seen) seen = [NSMutableSet set];
            NSString *ln = [NSString stringWithFormat:@"glass own live=%d lgHidden=%d g=%@ host=%@(%@) module=%@ free=%d", (int)live, (int)g.hidden, NSStringFromCGRect(g.frame),
                            NSStringFromClass(g.superview.class), NSStringFromCGSize(g.superview.bounds.size), NSStringFromCGSize(module.bounds.size), (int)gPACFreeActive];
            if (![seen containsObject:ln] && seen.count < 60) { [seen addObject:ln]; PACCSizeLog(ln); }
        }
        return;
    }
    BOOL changed = fabs(g.layer.cornerRadius - r) > 0.5;
    if (changed) g.layer.cornerRadius = r;
    @try {
        CGRect sr = [[g valueForKey:@"lgShapeRect"] CGRectValue];
        if (!CGRectIsEmpty(sr) && fabs([[g valueForKey:@"lgShapeCornerRadius"] doubleValue] - r) > 0.5) {
            [g setValue:@(r) forKey:@"lgShapeCornerRadius"];
            changed = YES;
        }
        // 0.8.160: expanded module panel (Music): the shape rect LiquidAss draws must be the whole glass view, else the corners come out uneven (tight top, wide bottom)
        if (panel && !CGRectIsEmpty(sr) && !CGRectEqualToRect(sr, g.bounds)) {
            [g setValue:[NSValue valueWithCGRect:g.bounds] forKey:@"lgShapeRect"];
            changed = YES;
        }
        if (panel) {
            static NSString *lastPanel;
            NSString *ps = [NSString stringWithFormat:@"bounds %@ shape %@ r %.1f layerR %.1f curve %@", NSStringFromCGRect(g.bounds), NSStringFromCGRect(sr), r, g.layer.cornerRadius, g.layer.cornerCurve];
            if (![ps isEqualToString:lastPanel]) { lastPanel = ps; PACCSizeLog([NSString stringWithFormat:@"glass panel %@", ps]); }
        }
    } @catch (__unused NSException *e) {}
    if (changed) {
        g.layer.cornerCurve = kCACornerCurveContinuous;
        if ([g respondsToSelector:NSSelectorFromString(@"updateSpecular")]) ((void (*)(id, SEL))objc_msgSend)(g, NSSelectorFromString(@"updateSpecular"));
        if ([g respondsToSelector:NSSelectorFromString(@"applyFilters")]) ((void (*)(id, SEL))objc_msgSend)(g, NSSelectorFromString(@"applyFilters"));
        PACLGRefilterIfNeeded(g);
        static int logged = 0;
        if (logged++ < 8) PACCSizeLog([NSString stringWithFormat:@"glass fix %@ size=%@ module=%@ r=%.1f", NSStringFromClass(g.class), NSStringFromCGSize(gs), NSStringFromCGSize(ms), r]);
    }
}

static void PACFixGlassIn(UIView *container) {
    if (!PACCLIQIsActive()) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:container.subviews];
    NSUInteger n = 0;
    while (q.count && n++ < 60) {
        UIView *v = q.lastObject; [q removeLastObject];
        if ([NSStringFromClass(v.class) hasPrefix:@"LG"] && [NSStringFromClass(v.class) containsString:@"Backdrop"]) {
            PACFixGlassRadius(v);
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
}

static void PACSwizzleAfter(Class c, SEL sel, void (^after)(UIView *)) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    __block IMP orig = method_getImplementation(m);
    IMP repl = imp_implementationWithBlock(^(UIView *self_) {
        ((void (*)(id, SEL))orig)(self_, sel);
        after(self_);
    });
    if (!class_addMethod(c, sel, repl, method_getTypeEncoding(m))) method_setImplementation(m, repl);
}

// 0.8.160: reject the LiquidAss material at the source: an LGLiveBackdropView that is added anywhere inside the Control Center is neutralised right
// away (own PACCLIQ glass takes its host, the view is hidden at once and removed), so it never has a chance to be drawn.
// the opened Connectivity (our PACBigConn, tag 190200) has no panel background: never put own glass on the host of such a view
// 0.8.160: host lies in an opened (big) Connectivity module: no glass / background at all (works before BigConn exists too)
extern "C" BOOL PACCHostInBigConnModule(UIView *host) {
    int up = 0;
    for (UIView *a = host; a && up < 16; a = a.superview, up++) {
        if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) {
            id r = a.nextResponder;
            if (![r isKindOfClass:UIViewController.class]) return NO;
            NSString *mid = PACMid((UIViewController *)r);
            return mid && PACCBigKind(mid) == 1 && a.bounds.size.height > 300.0;
        }
    }
    return NO;
}

static BOOL PACHostHasBigConn(UIView *host) {
    if (PACCHostInBigConnModule(host)) return YES;
    int up = 0;
    for (UIView *a = host; a && up < 14; a = a.superview, up++) {
        UIView *m = [a viewWithTag:190200];
        if (m && !m.hidden && m.window) return YES;
        if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
    }
    return NO;
}

// 0.8.160: a LiquidAss view that spans the screen is the Control Center backdrop itself, not a module material: leave it alone
static BOOL PACLGIsScreenBackground(UIView *v) {
    CGSize sc = UIScreen.mainScreen.bounds.size;
    CGSize sz = v.bounds.size;
    return sz.width >= sc.width * 0.9 && sz.height >= sc.height * 0.4;
}

static void PACRejectLG(UIView *v) {
    if (!v.superview || !PACCLIQGlassOn()) return;
    if (PACIsLandscape()) return;   // landscape: leave the stock LiquidAss glass alone (our own glass rendered transparent there)
    if (PACLGIsScreenBackground(v)) return;
    BOOL inCC = NO;
    for (UIView *a = v.superview; a; a = a.superview) {
        NSString *n = NSStringFromClass(a.class);
        if ([n hasPrefix:@"CC"] || [n hasPrefix:@"PAC"] || [n containsString:@"ControlCenter"]) { inCC = YES; break; }
    }
    {
        // diagnostics: where the LiquidAss view was added (distinct chains only)
        static NSMutableSet<NSString *> *seenR;
        if (!seenR) seenR = [NSMutableSet set];
        NSMutableString *ch = [NSMutableString string];
        int up = 0;
        for (UIView *a = v.superview; a && up < 14; a = a.superview, up++) [ch appendFormat:@"%@ > ", NSStringFromClass(a.class)];
        NSString *ln = [NSString stringWithFormat:@"lg reject inCC=%d size=%@ chain=%@", (int)inCC, NSStringFromCGSize(v.bounds.size), ch];
        if (![seenR containsObject:ln] && seenR.count < 40) { [seenR addObject:ln]; PACCSizeLog(ln); }
    }
    if (!inCC) return;
    PACStartLGSweeper();
    UIView *host = v.superview;
    if (host.bounds.size.width > 30.0 && host.bounds.size.height > 30.0 && !PACHostHasBigConn(host))
        PACCLIQApplyGlassOwn(host, PACOwnGlassRadius(host, floor(kPACCell * 0.5)));
    v.hidden = YES; v.alpha = 0.0;
    __weak UIView *wv = v;
    dispatch_async(dispatch_get_main_queue(), ^{ [wv removeFromSuperview]; });
}

static void PACInstallGlassFix(void) {
    static BOOL done = NO;
    if (done) return;
    Class glass = NSClassFromString(@"LGLiveBackdropView");
    if (!glass) {
        unsigned int cnt = 0;
        Class *list = objc_copyClassList(&cnt);
        for (unsigned int i = 0; i < cnt && !glass; i++) if ([NSStringFromClass(list[i]) hasSuffix:@"LGLiveBackdropView"]) glass = list[i];
        free(list);
    }
    if (!glass) {
        static BOOL noted;
        if (!noted) { noted = YES; PACCSizeLog(@"glass fix: LGLiveBackdropView class not found yet"); }
        return;
    }
    done = YES;
    PACCSizeLog([NSString stringWithFormat:@"glass fix installed on %@", NSStringFromClass(glass)]);
    PACSwizzleAfter(glass, @selector(layoutSubviews), ^(UIView *v) { PACFixGlassRadius(v); });
    PACSwizzleAfter(glass, NSSelectorFromString(@"updateSpecular"), ^(UIView *v) { PACFixGlassRadius(v); });
    PACSwizzleAfter(glass, @selector(didMoveToWindow), ^(UIView *v) { if (v.window) PACFixGlassRadius(v); });
    // 0.8.160: a module that is held and released: LiquidAss shows its (screen-sized, so left alone) backdrop and shrinks it back to the module; reject it the moment it is module-sized again
    PACSwizzleAfter(glass, @selector(layoutSubviews), ^(UIView *v) { PACRejectLG(v); });
    PACSwizzleAfter(glass, NSSelectorFromString(@"updateSpecular"), ^(UIView *v) { PACRejectLG(v); });
    PACSwizzleAfter(glass, @selector(didMoveToSuperview), ^(UIView *v) { PACRejectLG(v); });
    PACSwizzleAfter(glass, @selector(didMoveToWindow), ^(UIView *v) { PACRejectLG(v); });
    for (NSString *cn in @[@"CCUIContentModuleContentContainerView", @"CCUIContentModuleContentContainer"]) {
        Class c = NSClassFromString(cn);
        if (c) PACSwizzleAfter(c, @selector(layoutSubviews), ^(UIView *v) { PACFixGlassIn(v); });
    }
}

static void PACRememberLayerState(UIView *v, NSMapTable<UIView *, NSDictionary *> *table) {
    if (!v || [table objectForKey:v]) return;
    [table setObject:@{ @"r":     @(v.layer.cornerRadius),
                        @"curve": v.layer.cornerCurve ?: kCACornerCurveCircular,
                        @"mask":  @(v.layer.masksToBounds) }
              forKey:v];
}

static NSString *gPACExpandedMid = nil;

static BOOL PACModuleIsExpanded(UIViewController *m) {
    if (gCCAModuleExpanded) {
        if (!gPACExpandedMid.length) return YES;
        NSString *pm = PACMid(m);
        if (pm.length && [pm isEqualToString:gPACExpandedMid]) return YES;
    }
    SEL sel = NSSelectorFromString(@"isExpanded");
    if ([m respondsToSelector:sel] && ((BOOL (*)(id, SEL))objc_msgSend)(m, sel)) return YES;
    UIView *root = m.view;
    if (!root) return NO;
    CGSize ms = root.bounds.size;

    NSString *mid = PACMid(m);
    if (mid.length && ms.width > 1.0 && ms.height > 1.0) {
        NSUInteger w = 1, h = 1;
        PACPresentationSize(mid, &w, &h);
        CGFloat ew = (CGFloat)w * kPACCell + ((CGFloat)w - 1.0) * kPACgap;
        CGFloat eh = (CGFloat)h * kPACCell + ((CGFloat)h - 1.0) * kPACgap;
        if (ms.width > ew * 1.35 + 8.0 || ms.height > eh * 1.35 + 8.0) return YES;
    }

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:root.subviews];
    NSUInteger visited = 0;
    while (queue.count && visited++ < 80) {
        UIView *v = queue.lastObject;
        [queue removeLastObject];
        NSString *cls = NSStringFromClass(v.class);
        if (([cls containsString:@"CCUIContentModuleContentContainer"] || [cls containsString:@"SliderView"]) &&
            (CGRectGetWidth(v.bounds) > ms.width + 14.0 || CGRectGetHeight(v.bounds) > ms.height + 14.0)) {
            return YES;
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return NO;
}

static void PACSetRadius(CALayer *layer, CGFloat radius, BOOL animate) {
    if (PACCLIQIsActive()) {
        animate = NO;
        [layer removeAnimationForKey:@"pac.radius"];
    }
    CGFloat from = radius;
    if (animate) {
        CALayer *pl = layer.presentationLayer;
        from = pl ? pl.cornerRadius : layer.cornerRadius;
    }
    layer.cornerRadius = radius;
    layer.cornerCurve = kCACornerCurveContinuous;
    layer.masksToBounds = YES;
    CABasicAnimation *running = (CABasicAnimation *)[layer animationForKey:@"pac.radius"];
    BOOL sameGoal = running && [running.toValue isKindOfClass:NSNumber.class] &&
                    fabs([running.toValue doubleValue] - radius) < 0.01;
    if (animate && !sameGoal && fabs(from - radius) > 0.5) {
        PACAnimSpec sp = PACResizeSpec();
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"cornerRadius"];
        a.fromValue = @(from);
        a.toValue = @(radius);
        a.duration = sp.duration;
        a.timingFunction = PACResizeTiming(sp);
        [layer addAnimation:a forKey:@"pac.radius"];
    }
}

static void PACLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void PACResyncGlass(UIViewController *m) {
    if (!m.view || !PACCLIQIsActive()) return;
    UIView *root = m.view.superview ?: m.view;
    [UIView performWithoutAnimation:^{
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
        NSUInteger n = 0;
        while (q.count && n++ < 300) {
            UIView *v = q.lastObject;
            [q removeLastObject];
            [v setNeedsLayout];
            [q addObjectsFromArray:v.subviews];
        }
        [root layoutIfNeeded];
    }];
    PACFixGlassIn(root);
    static int diag = 0;
    if (diag < 6) {
        NSMutableString *d = [NSMutableString string];
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
        NSUInteger n = 0;
        while (q.count && n++ < 300) {
            UIView *v = q.lastObject; [q removeLastObject];
            if ([NSStringFromClass(v.class) hasPrefix:@"LG"] && [NSStringFromClass(v.class) containsString:@"Backdrop"] && v.bounds.size.width > 200)
                [d appendFormat:@" %@ r=%.0f |", NSStringFromCGSize(v.bounds.size), v.layer.cornerRadius];
            [q addObjectsFromArray:v.subviews];
        }
        if (d.length) { diag++; PACLog(@"resync glass after fix:%@ root=%@", d, NSStringFromClass(root.class)); }
    }
}

static void PACLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void PACDumpGlassTree(UIViewController *ov, NSString *mid) {
    static int count = 0;
    if (count >= 8 || !PACCLIQIsActive()) return;
    count++;
    NSMutableString *out = [NSMutableString stringWithFormat:@"glass dump after resize of %@", mid];
    for (UIViewController *m in ModuleControllers(ov)) {
        UIView *mv = m.view;
        if (!mv || mv.hidden || mv.alpha < 0.05) continue;
        [out appendFormat:@"\n%@ f=%@ r=%.1f curve=%@ mask=%d xf=%@", PACMid(m), NSStringFromCGRect(mv.frame), mv.layer.cornerRadius,
            mv.layer.cornerCurve, mv.layer.masksToBounds, NSStringFromCGAffineTransform(mv.transform)];
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:mv.subviews];
        NSUInteger n = 0;
        while (q.count && n++ < 60) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            NSString *c = NSStringFromClass(v.class);
            BOOL glass = [c hasPrefix:@"LG"] || [c containsString:@"LiquidGlass"] || [c containsString:@"Material"] ||
                         [c containsString:@"ContentContainer"] || [c containsString:@"Background"] || [c containsString:@"ButtonModuleView"];
            if (glass) {
                [out appendFormat:@"\n    %@ f=%@ r=%.1f curve=%@ mask=%d a=%.2f h=%d xf=%@", c, NSStringFromCGRect(v.frame), v.layer.cornerRadius,
                    v.layer.cornerCurve, v.layer.masksToBounds, v.alpha, v.hidden, NSStringFromCGAffineTransform(v.transform)];
            }
            [q addObjectsFromArray:v.subviews];
        }
    }
    PACLog(@"%@", out);
}

static NSInteger gPACGlassHoldToken = 0;

@interface PACGlassHolder : NSObject
@property (nonatomic, weak) UIViewController *ov;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic) CFTimeInterval until;
@property (nonatomic) NSInteger token;
@property (nonatomic) BOOL keeper;
@end
@implementation PACGlassHolder
- (void)tick:(CADisplayLink *)l {
    UIViewController *ov = self.ov;
    if ((!self.keeper && self.token != gPACGlassHoldToken) || !ov || CACurrentMediaTime() > self.until) { [l invalidate]; return; }
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:ov.view];
    NSUInteger n = 0;
    while (q.count && n++ < 900) {
        UIView *v = q.lastObject; [q removeLastObject];
        NSString *c = NSStringFromClass(v.class);
        if ([c hasPrefix:@"LG"] && [c containsString:@"Backdrop"]) { PACFixGlassRadius(v); continue; }
        [q addObjectsFromArray:v.subviews];
    }
}
@end

static PACGlassHolder *gPACGlassHolder;
static PACGlassHolder *gPACGlassKeeper;

static void PACKeepGlassLocked(UIViewController *ov, BOOL on) {
    [gPACGlassKeeper.link invalidate];
    gPACGlassKeeper = nil;
    if (!on || !ov || !ov.view || !PACCLIQIsActive()) return;
    PACGlassHolder *h = [PACGlassHolder new];
    h.ov = ov;
    h.keeper = YES;
    h.until = CACurrentMediaTime() + 86400.0;
    h.link = [CADisplayLink displayLinkWithTarget:h selector:@selector(tick:)];
    h.link.preferredFramesPerSecond = 30;
    [h.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    gPACGlassKeeper = h;
}

static void PACHoldAllGlass(UIViewController *ov, NSTimeInterval hold) {
    if (!ov || !ov.view || !PACCLIQIsActive()) return;
    [gPACGlassHolder.link invalidate];
    PACGlassHolder *h = [PACGlassHolder new];
    h.ov = ov;
    h.token = ++gPACGlassHoldToken;
    h.until = CACurrentMediaTime() + hold;
    h.link = [CADisplayLink displayLinkWithTarget:h selector:@selector(tick:)];
    [h.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    gPACGlassHolder = h;
}

static void PACSpringRelayout(UIViewController *ov, void (^extra)(void)) {
    UIViewController *colvc = ModuleCollection(ov);
    Class IM = NSClassFromString(@"CCUIModuleInstanceManager");
    id im = [IM respondsToSelector:NSSelectorFromString(@"sharedInstance")]
        ? ((id (*)(id, SEL))objc_msgSend)(IM, NSSelectorFromString(@"sharedInstance")) : nil;
    SEL lay = NSSelectorFromString(@"moduleInstancesLayoutChangedForModuleInstanceManager:");
    SEL ref = NSSelectorFromString(@"_refreshPositionProviders");
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        @try {
            if (extra) extra();
            if ([ov respondsToSelector:lay]) ((void (*)(id, SEL, id))objc_msgSend)(ov, lay, im);
            else if ([colvc respondsToSelector:lay]) ((void (*)(id, SEL, id))objc_msgSend)(colvc, lay, im);
            if ([colvc respondsToSelector:ref]) ((void (*)(id, SEL))objc_msgSend)(colvc, ref);
            [colvc.view setNeedsLayout]; [colvc.view layoutIfNeeded];
            [ov.view setNeedsLayout]; [ov.view layoutIfNeeded];
        } @catch (__unused NSException *e) {}
        [CATransaction commit];
    }];
}

static void PACRunMaybeWithoutAnimation(void (^block)(void)) {
    if (CACurrentMediaTime() < gPACRotationQuietUntil) {
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            block();
            [CATransaction commit];
        }];
    } else {
        block();
    }
}

static void PACApplyRadiusToModule(UIViewController *m) {
    if (!m || !m.view) return;
    if (PACIsLandscape()) return;
    objc_setAssociatedObject(m.view, kPACLandscapeCleanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSString *mid = PACMid(m);
    if (!mid.length) return;

    // 0.8.160: a module that is 2x2 now (e.g. just resized from 1x1) gets the 2x2 radius on its container at once
    for (UIView *cv = m.view; cv; cv = cv.superview) {
        if ([NSStringFromClass(cv.class) isEqualToString:@"CCUIContentModuleContainerView"]) {
            CGFloat r2 = 0.0;
            if (PACCLayerIn2x2Module(cv.layer, &r2) && fabs(cv.layer.cornerRadius - r2) > 0.5) {
                [CATransaction begin]; [CATransaction setDisableActions:YES];
                cv.layer.cornerRadius = r2;
                [CATransaction commit];
            }
            break;
        }
    }

    if (PACCLIQIsActive()) {
        if (objc_getAssociatedObject(m.view, kPACLastRadiusKey)) PACRestoreModuleRadius(m);
        return;
    }

    if (PACModuleIsExpanded(m)) {
        if (objc_getAssociatedObject(m.view, kPACLastRadiusKey)) PACRestoreModuleRadius(m);
        return;
    }

    NSUInteger w = 1, h = 1;
    PACEffectiveSize(mid, &w, &h);
    CGFloat radius = PACRadiusForMid(mid, w, h);

    CGSize moduleSize = m.view.bounds.size;
    if (moduleSize.width < 1.0 || moduleSize.height < 1.0) return;

    NSValue *last = objc_getAssociatedObject(m.view, kPACLastRadiusKey);
    BOOL animateRadius = last != nil && PACAnimationsAllowed();
    BOOL resizeSettling = gPACPendingResizeID != nil ||
                          (CACurrentMediaTime() - gPACPendingResizeLastTouch) < 1.4;
    if (last && !resizeSettling) {
        NSMapTable<UIView *, NSDictionary *> *styled = objc_getAssociatedObject(m.view, kPACOrigRadiiKey);
        for (UIView *v in styled.keyEnumerator.allObjects) {
            if (!v.window || !v.layer.masksToBounds) continue;
            BOOL sameSizeAsModule = fabs(CGRectGetWidth(v.bounds) - moduleSize.width) < 8.0 &&
                                    fabs(CGRectGetHeight(v.bounds) - moduleSize.height) < 8.0;
            if (sameSizeAsModule && fabs(v.layer.cornerRadius - radius) > 0.5) {
                last = nil;
                break;
            }
        }
    }
    if (last && !resizeSettling) {
        CGSize ls = last.CGSizeValue;
        if (fabs(ls.width  - moduleSize.width)  < 0.5 &&
            fabs(ls.height - moduleSize.height) < 0.5 &&
            fabs(m.view.layer.cornerRadius - radius) < 0.5) {
            return;
        }
    }
    objc_setAssociatedObject(m.view, kPACLastRadiusKey,
                             [NSValue valueWithCGSize:moduleSize],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSMapTable<UIView *, NSDictionary *> *orig = objc_getAssociatedObject(m.view, kPACOrigRadiiKey);
    if (!orig) {
        orig = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(m.view, kPACOrigRadiiKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    PACRunMaybeWithoutAnimation(^{
        PACRememberLayerState(m.view, orig);
        PACSetRadius(m.view.layer, radius, animateRadius);

        UIView *buttonView = PACModuleButtonView(m.view);
        if (buttonView) {
            PACRememberLayerState(buttonView, orig);
            PACSetRadius(buttonView.layer, radius, animateRadius);
        }

        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:m.view.subviews];
        while (queue.count) {
            UIView *v = queue.lastObject;
            [queue removeLastObject];
            BOOL isPillName = (kClsCCUIButtonModuleView && [v isKindOfClass:kClsCCUIButtonModuleView]);
            if (!isPillName) {
                NSString *cls = NSStringFromClass(v.class);
                isPillName = [cls containsString:@"CCUIButtonModuleView"] ||
                             [cls containsString:@"CCUIContentModuleContentContainer"];
            }
            NSString *vcls = NSStringFromClass(v.class);
            if ([vcls hasPrefix:@"LG"] || [vcls containsString:@"LiquidGlass"]) {
                if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
                continue;
            }
            CGFloat vw = CGRectGetWidth(v.bounds);
            CGFloat vh = CGRectGetHeight(v.bounds);
            BOOL fills = (fabs(vw - moduleSize.width)  < 8.0) &&
                         (fabs(vh - moduleSize.height) < 8.0);
            if (isPillName || fills) {
                PACRememberLayerState(v, orig);
                PACSetRadius(v.layer, radius, animateRadius);
            }
            if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
        }
    });
}

static void PACRestoreModuleRadius(UIViewController *m) {
    if (!m || !m.view) return;
    objc_setAssociatedObject(m.view, kPACLastRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMapTable<UIView *, NSDictionary *> *orig = objc_getAssociatedObject(m.view, kPACOrigRadiiKey);
    if (!orig) return;

    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (UIView *v in orig.keyEnumerator.allObjects) {
            NSDictionary *st = [orig objectForKey:v];
            if (!st) continue;
            CGFloat vw = CGRectGetWidth(v.bounds);
            CGFloat vh = CGRectGetHeight(v.bounds);
            BOOL smallSquare = vw > 1.0 && vh > 1.0 && fabs(vw - vh) < 1.5 && MIN(vw, vh) <= 76.0;
            if (smallSquare) {
                v.layer.cornerRadius = MIN(vw, vh) * 0.5;
                v.layer.cornerCurve  = kCACornerCurveContinuous;
            } else {
                v.layer.cornerRadius = [st[@"r"] doubleValue];
                v.layer.cornerCurve  = st[@"curve"] ?: kCACornerCurveCircular;
            }
            v.layer.masksToBounds = [st[@"mask"] boolValue];
        }
        [CATransaction commit];
    }];
}

// Stock-size Focus (2x1 "Do Not Disturb / On"): smaller circle behind the glyph, text a little closer, and the up/down chevron beside the name.
// The stock code resets the label text/frame after every open/close, so the labels are flagged and the UILabel hooks below re-apply the chevron/shift.
static const void *kPACFocusLabelKey = &kPACFocusLabelKey;
static BOOL gPACFocusInStyle = NO;
static BOOL gPACFocusCompact = NO; // 0.8.160: Focus resized to 1x1 (shown like the other 1x1 modules: one full circle, no labels)
static BOOL PACCIsFocusLabel(UILabel *l) { return [objc_getAssociatedObject(l, kPACFocusLabelKey) boolValue]; }
static NSInteger PACCFocusRole(UILabel *l) { return [objc_getAssociatedObject(l, kPACFocusLabelKey) integerValue]; }
static BOOL PACCFocusIsStatusLabel(UILabel *l) {
    if (!gEnabled || PACCFocusRole(l) != 1) return NO;
    NSString *t = l.text.lowercaseString;
    return [t isEqualToString:@"on"] || [t isEqualToString:@"off"];
}
// role 1 = other label of the stock layout, 2 = stock title, 3 = label of the Focus mode carousel (278/190pt wide, the one at the lowest y is the current mode)
static BOOL PACCIsFocusTitle(UILabel *l) { NSInteger r = PACCFocusRole(l); return r >= 1 && r <= 3; }
// The chevron is a separate image view living inside the title label (so a reset of the label text can never remove it) and placed
// right after the end of the title text; the stock text/attributed text is left untouched.
static const NSInteger kPACFocusChevronTag = 0xF0C5;
static const void *kPACFocusChevronKey = &kPACFocusChevronKey;
static UIImage *PACCFocusChevronImage(void) {
    static UIImage *img;
    if (img) return img;
    // drawn instead of loaded from SF Symbols so it can never come back nil
    CGSize isz = CGSizeMake(8.0, 13.0);
    UIGraphicsImageRenderer *rd = [[UIGraphicsImageRenderer alloc] initWithSize:isz];
    img = [[rd imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIBezierPath *p = [UIBezierPath bezierPath];
        p.lineWidth = 1.8; p.lineCapStyle = kCGLineCapRound; p.lineJoinStyle = kCGLineJoinRound;
        [p moveToPoint:CGPointMake(1.2, 5.0)]; [p addLineToPoint:CGPointMake(4.0, 1.9)]; [p addLineToPoint:CGPointMake(6.8, 5.0)];
        [p moveToPoint:CGPointMake(1.2, 8.0)]; [p addLineToPoint:CGPointMake(4.0, 11.1)]; [p addLineToPoint:CGPointMake(6.8, 8.0)];
        [UIColor.blackColor setStroke]; [p stroke];
    }] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    return img;
}
// The chevron is a sibling of the title label (same container, not a subview of the label, which the log showed is not enough to
// make it visible), placed right behind the end of the title (label frame is fitted to the text) and mirroring the label's
// alpha/hidden state.
static const void *kPACFocusBaseXKey = &kPACFocusBaseXKey;
// 0.8.146 (log): the title still flipped 72 <-> 77 although setFrame/setCenter are hooked (the stock layout writes the frame by some other
// route). The stock x is remembered when the label is flagged and every hook call puts the label back on stock x - 5.
// 0.8.154: the Focus texts stay where the stock puts them (no 5pt shift to the left)
static const CGFloat kPACFocusShiftX = 0.0;
static const void *kPACFocusSeenXKey = &kPACFocusSeenXKey;
static void PACCFocusEnforceShift(UILabel *l) {
    if (!l.superview) return;
    // log 0.8.147: the title ('Zilvynn') has no stored stock x and flips 72 <-> 77, and 'New Focus' got a base of 0 (48 -> -5). The stock x of
    // a title is the biggest x it is ever seen at (77); a stored base is only trusted when it is within 12pt of the current x.
    CGFloat cx = CGRectGetMinX(l.frame);
    NSNumber *seen = objc_getAssociatedObject(l, kPACFocusSeenXKey);
    if (!seen || cx > seen.doubleValue) { seen = @(cx); objc_setAssociatedObject(l, kPACFocusSeenXKey, seen, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    NSNumber *bx = objc_getAssociatedObject(l, kPACFocusBaseXKey);
    CGFloat base = (bx && fabs(bx.doubleValue - cx) <= 12.0) ? bx.doubleValue : seen.doubleValue;
    CGFloat want = base - 5.0;
    CGRect f = l.frame;
    BOOL chg = NO;
    if (kPACFocusShiftX != 0.0 && fabs(cx - want) >= 0.5 && fabs(cx - want) <= 12.0) { f.origin.x = want; chg = YES; }
    // with the On/Off line gone the title sits in the vertical middle of its container
    CGFloat hh = CGRectGetHeight(l.superview.bounds), wy = (hh - CGRectGetHeight(f)) * 0.5;
    if (hh > 20.0 && hh <= 100.0 && fabs(f.origin.y - wy) >= 0.5 && fabs(f.origin.y - wy) <= 16.0) { f.origin.y = wy; chg = YES; }
    if (!chg) return;
    BOOL was = gPACFocusInStyle; gPACFocusInStyle = YES; l.frame = f; gPACFocusInStyle = was;
}
static __weak UIView *gPACFocusRoot;
static void PACCFocusAppendChevron(UILabel *any) {
    if (gPACFocusCompact) return;
    if (!any || !any.superview) return;
    // 0.8.138 (photos): when the Focus is Off the visible title ("Focus") is another label than the 'Zilvynn' one, so the chevron stayed
    // on the old label. The chevron now follows the VISIBLE label (alpha > 0.05, not hidden, has text, topmost) anywhere inside the
    // collapsed 2x1 module, in the same container as that label, and is hidden when the module is expanded.
    UIView *root = gPACFocusRoot;
    if (!root || ![any isDescendantOfView:root]) root = any.superview;
    BOOL collapsed = CGRectGetHeight(root.bounds) <= 100.0; // 0.8.150: also true while closing the expanded Focus if the small title label is visible
    UILabel *cur = nil;
    CGFloat curY = 0;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger seen = 0;
    while (q.count && seen++ < 300) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if (v.tag == kPACFocusChevronTag) continue;
        if ([v isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)v;
            NSString *lt = l.text.lowercaseString;
            BOOL statusLbl = [lt isEqualToString:@"on"] || [lt isEqualToString:@"off"]; // the status line under the title never gets the chevron
            if (!statusLbl && l.text.length && !l.hidden && l.alpha > 0.05 && l.window && (collapsed || CGRectGetWidth(l.frame) <= 125.0)) {
                UIView *a = l.superview; BOOL vis = YES;
                while (a && a != root.superview) { if (a.hidden || a.alpha < 0.05) { vis = NO; break; } a = a.superview; }
                CGFloat y = [l convertPoint:CGPointZero toView:root].y;
                if (vis && (!cur || y < curY)) { cur = l; curY = y; }
            }
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
    UIView *host = cur.superview ?: any.superview;
    if (cur && !collapsed) collapsed = YES; // a small (stock 2x1) title is visible: the module is (or is just returning to) 2x1
    // hide chevrons living in other containers
    NSMutableArray<UIView *> *q2 = [NSMutableArray arrayWithObject:root];
    NSUInteger seen2 = 0;
    while (q2.count && seen2++ < 300) {
        UIView *v = q2.firstObject; [q2 removeObjectAtIndex:0];
        if (v.tag == kPACFocusChevronTag) { if (!collapsed || (cur && v.superview != host)) v.hidden = YES; continue; }
        [q2 addObjectsFromArray:v.subviews];
    }
    if (!cur || !collapsed) return; // no visible title during a transition: leave the chevron where it is
    BOOL carousel = NO;
    // 0.8.154: text alignment is left as the stock sets it (centered)
    PACCFocusEnforceShift(cur);
    NSString *t = cur.attributedText.string.length ? cur.attributedText.string : cur.text;
    if (!t.length) return;
    UIImageView *iv = objc_getAssociatedObject(host, kPACFocusChevronKey);
    if (iv && iv.superview != host) { [iv removeFromSuperview]; iv = nil; }
    if (!iv) {
        iv = [[UIImageView alloc] initWithImage:PACCFocusChevronImage()];
        iv.tag = kPACFocusChevronTag;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.userInteractionEnabled = NO;
        [host addSubview:iv];
        objc_setAssociatedObject(host, kPACFocusChevronKey, iv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (UIView *o in [host.subviews copy]) if (o.tag == kPACFocusChevronTag && o != iv) [o removeFromSuperview];
    }
    iv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.7];
    CGSize sz = iv.image.size;
    const CGFloat gap = 5.0;
    // 0.8.140: the label keeps its stock line count/truncation (nothing is changed on it). The end of the LAST drawn line is measured with
    // TextKit using the label's own width, font and alignment, so the chevron sits right beside the text, also when it wraps to 2 lines.
    CGFloat fw = CGRectGetWidth(cur.bounds), fh = CGRectGetHeight(cur.bounds);
    NSAttributedString *as = cur.attributedText.length ? cur.attributedText : [[NSAttributedString alloc] initWithString:t attributes:@{NSFontAttributeName: cur.font}];
    NSMutableAttributedString *mas = [as mutableCopy];
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = cur.textAlignment;
    ps.lineBreakMode = NSLineBreakByWordWrapping;
    [mas addAttribute:NSParagraphStyleAttributeName value:ps range:NSMakeRange(0, mas.length)];
    NSTextStorage *ts = [[NSTextStorage alloc] initWithAttributedString:mas];
    NSLayoutManager *lm = [NSLayoutManager new];
    NSTextContainer *tc = [[NSTextContainer alloc] initWithSize:CGSizeMake(fw, CGFLOAT_MAX)];
    tc.lineFragmentPadding = 0;
    tc.maximumNumberOfLines = cur.numberOfLines;
    tc.lineBreakMode = cur.lineBreakMode;
    [lm addTextContainer:tc]; [ts addLayoutManager:lm];
    [lm ensureLayoutForTextContainer:tc];
    NSRange gr = [lm glyphRangeForTextContainer:tc];
    CGRect lastUsed = CGRectZero, allUsed = [lm usedRectForTextContainer:tc];
    if (gr.length) lastUsed = [lm lineFragmentUsedRectForGlyphAtIndex:NSMaxRange(gr) - 1 effectiveRange:NULL];
    CGFloat vOff = MAX(0.0, (fh - allUsed.size.height) * 0.5);
    (void)lastUsed;
    // 0.8.151: right of the longest line, vertically in the middle of the whole text block (the gap between 2 lines), so it stays put
    CGFloat endX = CGRectGetMinX(cur.frame) + CGRectGetMaxX(allUsed);
    CGFloat midY = CGRectGetMinY(cur.frame) + vOff + CGRectGetMidY(allUsed);
    CGFloat ix = MIN(endX + gap, CGRectGetWidth(host.bounds) - sz.width - 2.0);
    CGRect cf = CGRectMake(ix, midY - sz.height * 0.5, sz.width, sz.height);
    if (!CGRectEqualToRect(iv.frame, cf)) iv.frame = cf;
    iv.alpha = cur.alpha;
    iv.hidden = cur.hidden;
    [host bringSubviewToFront:iv];
    static NSString *lastCh;
    NSString *chl = [NSString stringWithFormat:@"focus chevron v4 %@ '%@' label %@ iv %@ hidden %d alpha %.2f host %@ hostclip %d", carousel ? @"carousel" : @"stock", t, NSStringFromCGRect(cur.frame), NSStringFromCGRect(iv.frame), (int)iv.hidden, iv.alpha, NSStringFromClass(host.class), (int)host.clipsToBounds];
    if (![chl isEqualToString:lastCh]) { lastCh = chl; PACCSizeLog(chl); }
}
static const void *kPACFocusRBKey = &kPACFocusRBKey;
static const void *kPACFocusCompactKey = &kPACFocusCompactKey;
static const void *kPACFocusHiddenKey = &kPACFocusHiddenKey;
static const void *kPACFocusDiscHiddenKey = &kPACFocusDiscHiddenKey;
static __weak UIView *gPACFocusCompactRoot;
static BOOL gPACFocusInSetT = NO;
static BOOL gPACFocusExpanded = NO; // the Focus module is expanded (long press): the compact 1x1 style must not touch the expanded card
static void PACCFocusHideLabels(UIView *start, BOOL hide) {
    if (!start) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:start];
    NSUInteger n = 0;
    while (q.count && n++ < 80) {
        UIView *x = q.lastObject; [q removeLastObject];
        if ([x isKindOfClass:UILabel.class] || x.tag == kPACFocusChevronTag) {
            if (hide) { if (!x.hidden) { objc_setAssociatedObject(x, kPACFocusHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = YES; } }
            else if ([objc_getAssociatedObject(x, kPACFocusHiddenKey) boolValue]) { objc_setAssociatedObject(x, kPACFocusHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = NO; }
        }
        [q addObjectsFromArray:x.subviews];
    }
}
static UIView *PACCFocusCircle(UIView *rb) {
    for (UIView *sv in rb.subviews) if ([NSStringFromClass(sv.class) isEqualToString:@"CCUIRoundButton"]) return sv;
    return nil;
}
// 0.8.160: the whole module (container) the compact Focus lives in: labels / outer material are looked for there
static UIView *PACCFocusScope(UIView *root) {
    UIView *v = root;
    for (int i = 0; v && i < 8; i++) {
        if ([NSStringFromClass(v.class) isEqualToString:@"CCUIContentModuleContainerView"]) return v;
        v = v.superview;
    }
    return root.superview ?: root;
}
// live "is the module this view belongs to expanded" (the stock un-hides the carousel labels BEFORE our open event arrives)
static BOOL PACCFocusViewExpandedLive(UIView *v) {
    UIResponder *r = v;
    for (int i = 0; r && i < 40; i++, r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class] && [NSStringFromClass(r.class) containsString:@"ContentModuleContainerViewController"]) {
            SEL es = NSSelectorFromString(@"isExpanded");
            return [r respondsToSelector:es] ? ((BOOL (*)(id, SEL))objc_msgSend)(r, es) : NO;
        }
    }
    return NO;
}
static BOOL PACCFocusLabelInCompact(UIView *l) {
    UIView *root = gPACFocusCompactRoot;
    if (!gPACFocusCompact || gPACFocusExpanded || !root) return NO;
    if (PACCFocusViewExpandedLive(root)) return NO;
    UIView *scope = root;
    return scope && [l isDescendantOfView:scope];
}
// hide (or restore) the OUTER module material / glass (everything in the module that is not the round button's branch)
static void PACCFocusHideOuter(UIView *root, UIView *rb, BOOL hide) {
    if (!root) return;
    UIView *scope = PACCFocusScope(root);
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:scope];
    NSUInteger n = 0;
    while (q.count && n++ < 120) {
        UIView *x = q.lastObject; [q removeLastObject];
        for (UIView *sv in x.subviews) {
            if (rb && sv == rb) continue; // the round button (disc + glyph) stays untouched
            if (rb && [rb isDescendantOfView:sv]) { [q addObject:sv]; continue; }
            NSString *cls = NSStringFromClass(sv.class);
            BOOL mat = sv.tag == 190001 || [cls containsString:@"MTMaterial"] || [cls containsString:@"MaterialView"] ||
                       [cls containsString:@"Backdrop"] || [sv isKindOfClass:UIVisualEffectView.class] ||
                       (kClsCABackdropLayer && [sv.layer isKindOfClass:kClsCABackdropLayer]);
            if (mat) {
                if (hide) { if (!sv.hidden) { objc_setAssociatedObject(sv, kPACFocusDiscHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); sv.hidden = YES; } }
                else if ([objc_getAssociatedObject(sv, kPACFocusDiscHiddenKey) boolValue]) { objc_setAssociatedObject(sv, kPACFocusDiscHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); sv.hidden = NO; }
            } else [q addObject:sv];
        }
    }
    for (NSString *key in @[@"moduleMaterialView", @"backgroundView", @"_backgroundView"]) {
        for (UIView *h in @[root, scope]) {
            @try {
                id bg = [h valueForKey:key];
                if ([bg isKindOfClass:UIView.class]) {
                    UIView *b = bg;
                    if (hide) { if (!b.hidden) { objc_setAssociatedObject(b, kPACFocusDiscHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); b.hidden = YES; } }
                    else if ([objc_getAssociatedObject(b, kPACFocusDiscHiddenKey) boolValue]) { objc_setAssociatedObject(b, kPACFocusDiscHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); b.hidden = NO; }
                }
            } @catch (__unused NSException *e) {}
        }
    }
}
// the transform the round button must have right now (the stock layout resets it, which made the logo jump big / small while resizing)
static CGAffineTransform PACCFocusDesiredTransform(UIView *rb) {
    UIView *host = rb.superview;
    if ([objc_getAssociatedObject(rb, kPACFocusCompactKey) boolValue]) {
        UIView *root = gPACFocusCompactRoot;
        if (!root || !host) return CGAffineTransformIdentity;
        CGPoint want = [root convertPoint:CGPointMake(CGRectGetMidX(root.bounds), CGRectGetMidY(root.bounds)) toView:host];
        // the 60pt disc grows to fill the 1x1 pill (like the other 1x1 modules)
        CGFloat k = MIN(CGRectGetWidth(root.bounds), CGRectGetHeight(root.bounds)) / 60.0;
        if (k < 0.5 || k > 3.0) k = 1.0;
        return CGAffineTransformMake(k, 0, 0, k, want.x - rb.center.x, want.y - rb.center.y);
    }
    CGFloat ty = 0.0;
    if (host) ty = CGRectGetHeight(host.bounds) * 0.5 - rb.center.y;
    if (fabs(ty) > 6.0) ty = 0.0;
    return CGAffineTransformMake(0.82, 0, 0, 0.82, 0, ty);
}
static void PACCFocusApplyRB(UIView *rb) {
    BOOL compact = [objc_getAssociatedObject(rb, kPACFocusCompactKey) boolValue];
    UIView *circle = PACCFocusCircle(rb);
    if (circle) {
        // the round button flips between 53.5 and 60pt while the module is resized: keep it at 60, centred
        CGPoint c = CGPointMake(CGRectGetMidX(rb.bounds), CGRectGetMidY(rb.bounds));
        if (fabs(CGRectGetWidth(circle.bounds) - 60.0) > 0.5) circle.bounds = CGRectMake(0, 0, 60.0, 60.0);
        if (fabs(circle.center.x - c.x) > 0.5 || fabs(circle.center.y - c.y) > 0.5) circle.center = c;
        for (UIView *g in PACCompactGlyphHosts(circle)) {
            // stock mode: only the glyph is bigger (1.5x), the disc stays; compact: glyph at its natural size
            // compact: rb is scaled by k to fill the pill, so the glyph gets 1.23 / k to look as big as the 2x1 one (1.5 * 0.82)
            CGFloat gs = 1.5;
            if (compact) {
                UIView *root = gPACFocusCompactRoot;
                CGFloat k = root ? MIN(CGRectGetWidth(root.bounds), CGRectGetHeight(root.bounds)) / 60.0 : 1.0;
                if (k < 0.5 || k > 3.0) k = 1.0;
                gs = 1.23 / k;
            }
            CGAffineTransform gt = CGAffineTransformMakeScale(gs, gs);
            if (!CGAffineTransformEqualToTransform(g.transform, gt)) g.transform = gt;
        }
    }
    if (compact && !gPACFocusExpanded && !PACCFocusViewExpandedLive(rb)) {
        UIView *scope = gPACFocusCompactRoot ?: rb.superview;
        PACCFocusHideLabels(scope, YES);
        PACCFocusHideOuter(gPACFocusCompactRoot ?: rb, rb, YES);
    }
    CGAffineTransform t = PACCFocusDesiredTransform(rb);
    if (!CGAffineTransformEqualToTransform(rb.transform, t)) { gPACFocusInSetT = YES; rb.transform = t; gPACFocusInSetT = NO; }
}
static BOOL PACCDeviceIsUILocked(void) {
    Class M = NSClassFromString(@"SBLockScreenManager");
    id mgr = (M && [M respondsToSelector:NSSelectorFromString(@"sharedInstance")]) ? ((id (*)(id, SEL))objc_msgSend)(M, NSSelectorFromString(@"sharedInstance")) : nil;
    SEL sel = NSSelectorFromString(@"isUILocked");
    return (mgr && [mgr respondsToSelector:sel]) ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel) : NO;
}
static void PACCLIQRemoveGlassFrom(UIView *host) {
    UIView *g = [host viewWithTag:190001];
    if (g) { g.layer.filters = nil; [g removeFromSuperview]; }
}

static UIView *PACCFocusFindRB(UIView *root);
// expansion (long press) of the compact Focus: give the stock card its glass / labels back, take the compact style again when it closes
static void PACCFocusSyncExpanded(UIViewController *module) {
    if (!gEnabled || !gPACFocusCompactRoot) return;
    NSString *mid = PACMid(module).lowercaseString;
    if (!([mid containsString:@"donotdisturb"] || [mid containsString:@"focus"])) return;
    SEL es = NSSelectorFromString(@"isExpanded");
    BOOL ex = [module respondsToSelector:es] ? ((BOOL (*)(id, SEL))objc_msgSend)(module, es) : NO;
    if (ex == gPACFocusExpanded) return;
    gPACFocusExpanded = ex;
    UIView *root = gPACFocusCompactRoot;
    UIView *rb = PACCFocusFindRB(root);
    if (ex) {
        PACCFocusHideOuter(root, rb, NO);
        PACCFocusHideLabels(PACCFocusScope(root), NO);
    }
}

// called from tweak.xm when a module opens / closes (container layout): the compact style must not touch an expanded Focus card
void PACCFocusExpandedChanged(UIViewController *vc, BOOL ex);
void PACCFocusExpandedChanged(UIViewController *vc, BOOL ex) {
    if (!gEnabled || !vc) return;
    NSString *mid = PACMid(vc).lowercaseString;
    if (!([mid containsString:@"donotdisturb"] || [mid containsString:@"focus"])) return;
    gPACFocusExpanded = ex;
    if (ex) {
        // diagnostics: who receives a touch on the first row of the expanded Focus list
        __weak UIViewController *wv = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *v2 = wv;
            UIWindow *w = v2.view.window;
            if (!w) return;
            for (NSNumber *yy in @[@95, @125, @150]) {
                UIView *hit = [w hitTest:CGPointMake(CGRectGetMidX(w.bounds), yy.doubleValue) withEvent:nil];
                NSMutableString *chain = [NSMutableString string];
                for (UIView *h = hit; h && chain.length < 600; h = h.superview) [chain appendFormat:@"%@ < ", NSStringFromClass(h.class)];
                PACCSizeLog([NSString stringWithFormat:@"hit y%@ win %@ -> %@", yy, NSStringFromClass(w.class), chain]);
            }
        });
    }
    if (!ex) return;
    // give back everything the compact style hid anywhere in this module (carousel labels, glass of the rows)
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:vc.view];
    NSUInteger n = 0;
    while (q.count && n++ < 600) {
        UIView *x = q.lastObject; [q removeLastObject];
        if ([objc_getAssociatedObject(x, kPACFocusHiddenKey) boolValue]) { objc_setAssociatedObject(x, kPACFocusHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = NO; }
        if ([objc_getAssociatedObject(x, kPACFocusDiscHiddenKey) boolValue]) { objc_setAssociatedObject(x, kPACFocusDiscHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = NO; }
        [q addObjectsFromArray:x.subviews];
    }
}

%hook CCUILabeledRoundButton
- (void)setTransform:(CGAffineTransform)t {
    if (gEnabled && !gPACFocusInSetT && [objc_getAssociatedObject(self, kPACFocusRBKey) boolValue]) t = PACCFocusDesiredTransform((UIView *)self);
    %orig(t);
}
- (void)layoutSubviews {
    %orig;
    if (gEnabled && [objc_getAssociatedObject(self, kPACFocusRBKey) boolValue]) PACCFocusApplyRB((UIView *)self);
}
%end

static UIView *PACCFocusFindRB(UIView *root) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (q.count && n++ < 60) {
        UIView *x = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) isEqualToString:@"CCUILabeledRoundButton"]) return x;
        [q addObjectsFromArray:x.subviews];
    }
    return nil;
}
static void PACCFocusStockStyle(UIView *root, NSString *mid) {
    if (!gEnabled) return;
    NSString *midLower = mid.lowercaseString;
    if (!([midLower containsString:@"donotdisturb"] || [midLower containsString:@"focus"])) return;
    // 0.8.160: the style follows the TARGET size of the module (not the bounds that change every frame while it is resized, which made the
    // Focus jump big / small / big / small): 1x1 = compact full circle, anything else = the stock style below
    NSUInteger tw = 1, th = 1;
    PACPresentationSize(mid, &tw, &th);
    UIView *crb = PACCFocusFindRB(root);
    if (tw == 1 && th == 1) {
        if (crb) {
            gPACFocusCompact = YES;
            gPACFocusCompactRoot = root;
            objc_setAssociatedObject(crb, kPACFocusCompactKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(crb, kPACFocusRBKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            PACCFocusApplyRB(crb);
        }
        return;
    }
    if (gPACFocusCompact || (crb && [objc_getAssociatedObject(crb, kPACFocusCompactKey) boolValue])) {
        gPACFocusCompact = NO;
        if (crb) {
            objc_setAssociatedObject(crb, kPACFocusCompactKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            PACCFocusHideOuter(root, crb, NO);
        }
        PACCFocusHideLabels(root, NO);
    }
    if (CGRectGetWidth(root.bounds) < 120.0 || CGRectGetHeight(root.bounds) > 100.0) return;
    UIView *rb = nil;
    NSMutableArray<UIView *> *labels = [NSMutableArray array];
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (q.count && n++ < 60) {
        UIView *x = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) isEqualToString:@"CCUILabeledRoundButton"]) { rb = x; continue; }
        if ([x isKindOfClass:UILabel.class] && !x.hidden && x.alpha > 0.5) [labels addObject:x]; // text may still be empty right after a reopen, so no text filter
        [q addObjectsFromArray:x.subviews];
    }
    if (rb) {
        // scale about its centre and keep the circle vertically centred in the pill
        objc_setAssociatedObject(rb, kPACFocusRBKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PACCFocusApplyRB(rb);
        static NSString *lastRB;
        NSMutableString *d = [NSMutableString string];
        for (UIView *sv in rb.subviews) [d appendFormat:@"%@ %@ | ", NSStringFromClass(sv.class), NSStringFromCGRect(sv.frame)];
        NSString *line = [NSString stringWithFormat:@"focus stock rb f%@ super h%.1f ty %.1f subs %@", NSStringFromCGRect(rb.frame), rb.superview ? CGRectGetHeight(rb.superview.bounds) : 0.0, rb.transform.ty, d];
        if (![line isEqualToString:lastRB]) { lastRB = line; PACCSizeLog(line); }
    }
    [labels sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) { return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending; }];
    {
        static NSString *lastLbl;
        NSMutableString *ld = [NSMutableString string];
        for (UILabel *l in (NSArray<UILabel *> *)labels) [ld appendFormat:@"'%@' f%@ a%.2f cls %@ att%d | ", l.text ?: @"", NSStringFromCGRect(l.frame), l.alpha, NSStringFromClass(l.class), (int)(l.attributedText.length ? [l.attributedText.string containsString:@"\uFFFC"] : 0)];
        NSString *ln = [@"focus labels: " stringByAppendingString:ld];
        if (![ln isEqualToString:lastLbl]) { lastLbl = ln; PACCSizeLog(ln); }
    }
    NSArray<UIView *> *allLabels = [labels copy];
    gPACFocusRoot = root;
    {
        // The module also holds a hidden label for every Focus mode (x 68, 190/278pt wide, "Zilvynn", "Gaming"...) and, in other
        // containers, "New Focus" / "Get things done" (log: the chevron landed on those). The real title ("Focus" / the active mode name)
        // is the label that sits beside the round button in the SAME container, so only those siblings count; if there is none, nothing
        // gets a chevron rather than a wrong label.
        NSMutableArray<UIView *> *real = [NSMutableArray array];
        if (rb.superview)
            for (UIView *l in labels) if (l.superview == rb.superview && CGRectGetWidth(l.frame) <= 120.0) [real addObject:l];
        [labels setArray:real];
    }
    for (NSUInteger i = 0; i < labels.count; i++) {
        UILabel *l = (UILabel *)labels[i];
        BOOL had = PACCIsFocusLabel(l);
        // role 2 = title (top label, gets the chevron whenever its text is set), role 1 = the rest
        objc_setAssociatedObject(l, kPACFocusLabelKey, i == 0 ? @2 : @1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!had) {
            objc_setAssociatedObject(l, kPACFocusBaseXKey, @(CGRectGetMinX(l.frame)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGRect f = l.frame; f.origin.x -= kPACFocusShiftX;
            gPACFocusInStyle = YES; l.frame = f; gPACFocusInStyle = NO;
        }
    }
    for (UIView *v in allLabels) {
        UILabel *l = (UILabel *)v;
        CGFloat lh = CGRectGetHeight(l.frame);
        if (CGRectGetWidth(l.frame) >= 150.0 && lh >= 17.0 && lh <= 20.5 && PACCFocusRole(l) == 0) {
            objc_setAssociatedObject(l, kPACFocusLabelKey, @3, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(l, kPACFocusBaseXKey, @(CGRectGetMinX(l.frame)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGRect f3 = l.frame; f3.origin.x -= kPACFocusShiftX;
            gPACFocusInStyle = YES; l.frame = f3; gPACFocusInStyle = NO;
        }
    }
    for (UIView *v in allLabels) {
        UILabel *l = (UILabel *)v;
        if (PACCFocusRole(l) == 0 && l.text.length && !l.hidden && l.alpha > 0.05) {
            objc_setAssociatedObject(l, kPACFocusLabelKey, @1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(l, kPACFocusBaseXKey, @(CGRectGetMinX(l.frame)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CGRect f1 = l.frame; f1.origin.x -= kPACFocusShiftX;
            gPACFocusInStyle = YES; l.frame = f1; gPACFocusInStyle = NO;
        }
    }
    if (labels.count) PACCFocusAppendChevron((UILabel *)labels.firstObject);
    else for (UIView *v in allLabels) if (PACCFocusRole((UILabel *)v) == 3) { PACCFocusAppendChevron((UILabel *)v); break; }
}

%hook UILabel
- (void)setTextAlignment:(NSTextAlignment)a {
    // Focus 2x1 texts stay left aligned (stock sometimes sets them centered, which put the text in the middle of the module)
    // 0.8.154: no forced alignment any more
    %orig(a);
}
- (void)setCenter:(CGPoint)c {
    // log 0.8.141: the title frame flips 72 <-> 77 on every layout; the stock auto layout writes center/bounds (not setFrame), which
    // undid the 5pt shift to the left. The same shift is applied here.
    { NSInteger rl = PACCFocusRole(self); if (gEnabled && !gPACFocusInStyle && (rl == 1 || rl == 2 || rl == 3)) c.x -= kPACFocusShiftX; }
    %orig(c);
}
- (void)setFrame:(CGRect)frame {
    { NSInteger rl = PACCFocusRole(self); if (!gPACFocusInStyle && (rl == 1 || rl == 2 || rl == 3)) frame.origin.x -= kPACFocusShiftX; }
    %orig(frame);
}
- (void)setText:(NSString *)text {
    %orig;
    if (PACCFocusIsStatusLabel((UILabel *)self) && self.alpha != 0.0) self.alpha = 0.0;
    if (gEnabled && !gPACFocusInStyle && PACCIsFocusTitle(self)) PACCFocusAppendChevron(self);
}
- (void)layoutSubviews {
    %orig;
    if (gPACFocusCompact && !self.hidden && PACCFocusLabelInCompact((UIView *)self)) self.hidden = YES;
    if (PACCFocusIsStatusLabel((UILabel *)self) && self.alpha != 0.0) self.alpha = 0.0;
    if (gEnabled && !gPACFocusInStyle && PACCIsFocusTitle(self)) PACCFocusAppendChevron(self);
}
- (void)setAlpha:(CGFloat)a {
    // the "On"/"Off" status line of the Focus module is removed
    if (PACCFocusIsStatusLabel((UILabel *)self)) a = 0.0;
    %orig(a);
    if (gEnabled && !gPACFocusInStyle && PACCIsFocusTitle(self)) PACCFocusAppendChevron(self);
}
- (void)setHidden:(BOOL)h {
    if (gPACFocusCompact && !h && PACCFocusLabelInCompact((UIView *)self)) h = YES;
    %orig(h);
    if (gEnabled && !gPACFocusInStyle && PACCIsFocusTitle(self)) PACCFocusAppendChevron(self);
}
- (void)setAttributedText:(NSAttributedString *)text {
    %orig;
    if (gEnabled && !gPACFocusInStyle && PACCIsFocusTitle(self)) PACCFocusAppendChevron(self);
}
%end

static void PACRefreshPresentationImpl(UIViewController *m, UIViewController *ov);

static BOOL PACLandEligible(UIViewController *m) {
    if (!gEnabled || !gEditModeEnabled || !m || !m.view) return NO;
    NSString *mid = PACMid(m);
    if (!mid.length) return NO;
    NSString *lowMid = mid.lowercaseString;
    if ([lowMid containsString:@"control-center.displaymodule"] || [lowMid containsString:@"controlcenter.audio"]) return NO;
    if ([mid hasPrefix:@"zilvyn.ccock26.module."] || PACCBigKind(mid)) return NO;
    PACEnsureStore();
    NSArray<NSNumber *> *sv = gEditSizes[mid];
    if (sv.count < 2) return NO;
    return PACWasResizedFromOneByOne(mid);
}

static void PACTearDownModule(UIViewController *m) {
    if (!m || !m.view) return;
    UIView *view = m.view;
    CGSize sz = view.bounds.size;
    NSValue *done = objc_getAssociatedObject(view, kPACLandscapeCleanKey);
    if (done && fabs(done.CGSizeValue.width  - sz.width)  < 0.5 &&
                fabs(done.CGSizeValue.height - sz.height) < 0.5) return;
    objc_setAssociatedObject(view, kPACLandscapeCleanKey, [NSValue valueWithCGSize:sz],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];

        UIView *pres = objc_getAssociatedObject(view, kPACPresKey);
        [pres removeFromSuperview];
        objc_setAssociatedObject(view, kPACPresKey,     nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kPACLastPresKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        PACStripChrome(m);
        PACRestoreModuleIcon(m);
        PACRestoreModuleRadius(m);

        [PACModuleButtonView(view) setNeedsLayout];

        [CATransaction commit];
    }];

    if (PACIsLandscape() && PACLandEligible(m)) {
        UIViewController *lov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
        if (lov) PACRunMaybeWithoutAnimation(^{ PACRefreshPresentationImpl(m, lov); });
    }
}

static void PACTearDownAllModules(UIViewController *ov) {
    if (!ov) return;
    for (UIViewController *m in ModuleControllers(ov)) PACTearDownModule(m);
}

static BOOL PACWasResizedFromOneByOne(NSString *mid) {
    if (!mid.length) return NO;

    NSUInteger curW = 1, curH = 1;
    PACPresentationSize(mid, &curW, &curH);
    if (curW == 1 && curH == 1) return NO;

    NSArray<NSNumber *> *known = PACKnownBaseSize(mid);
    if (known.count >= 2) {
        return (known[0].integerValue == 1 && known[1].integerValue == 1);
    }

    NSMutableSet<NSString *> *resized = objc_getAssociatedObject(UIApplication.sharedApplication, kPACResizedSetKey);
    if ([resized containsObject:mid]) return YES;

    if (gEditSizes[mid]) return YES;

    NSArray<NSNumber *> *base = gEditBaseSizes[mid];
    if (base.count >= 2) {
        return (base[0].integerValue == 1 && base[1].integerValue == 1);
    }
    return NO;
}

static UIViewPropertyAnimator *PACBezierAnimator(NSTimeInterval duration,
                                                 CGFloat c1x, CGFloat c1y,
                                                 CGFloat c2x, CGFloat c2y) {
    UICubicTimingParameters *timing =
        [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(c1x, c1y)
                                                controlPoint2:CGPointMake(c2x, c2y)];
    UIViewPropertyAnimator *a = [[UIViewPropertyAnimator alloc] initWithDuration:duration
                                                                timingParameters:timing];
    a.interruptible = YES;
    a.userInteractionEnabled = YES;
    return a;
}

static void PACGlassBackdrop(UIView *host, CGFloat radius) {
    host.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
}

@interface PACGlassBorderView : UIView
@end
@implementation PACGlassBorderView {
    CAGradientLayer *_rim;
    CAGradientLayer *_glow;
    CAShapeLayer *_rimMask;
    CAShapeLayer *_glowMask;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _glow = [CAGradientLayer layer];
        _glow.startPoint = CGPointMake(0.0, 0.0); _glow.endPoint = CGPointMake(1.0, 1.0);
        _glow.hidden = YES;
        _glow.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor, (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
        _glowMask = [CAShapeLayer layer]; _glowMask.fillRule = kCAFillRuleEvenOdd;
        _glow.mask = _glowMask;
        [self.layer addSublayer:_glow];
        _rim = [CAGradientLayer layer];
        _rim.startPoint = CGPointMake(0.0, 0.0); _rim.endPoint = CGPointMake(1.0, 1.0);
        _rim.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.34].CGColor,
                        (id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor,
                        (id)[UIColor colorWithWhite:1.0 alpha:0.24].CGColor];
        _rim.locations = @[@0.0, @0.55, @1.0];
        _rimMask = [CAShapeLayer layer]; _rimMask.fillRule = kCAFillRuleEvenOdd;
        _rim.mask = _rimMask;
        [self.layer addSublayer:_rim];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat r = self.layer.cornerRadius;
    _glow.frame = b; _rim.frame = b;
    UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:b cornerRadius:r];
    UIBezierPath *glowPath = [outer copy];
    [glowPath appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 7.0, 7.0) cornerRadius:MAX(0.0, r - 7.0)]];
    _glowMask.path = glowPath.CGPath;
    UIBezierPath *rimPath = [outer copy];
    [rimPath appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(b, 3.0, 3.0) cornerRadius:MAX(0.0, r - 3.0)]];
    _rimMask.path = rimPath.CGPath;
}
@end

static inline CGFloat PACBorderInset(void) { return PACCLIQIsActive() ? 0.0 : kPACBorderInset; }

static UIView *PACMakeBorder(void) {
    UIView *v = [PACGlassBorderView new];
    v.userInteractionEnabled = NO;
    v.backgroundColor = UIColor.clearColor;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.layer.masksToBounds = NO;
    v.layer.shadowColor = UIColor.blackColor.CGColor;
    v.layer.shadowOpacity = 0.0;

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @0.85;
    pulse.toValue = @1.0;
    pulse.duration = 1.6;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [v.layer addAnimation:pulse forKey:@"PACEditPulse"];
    return v;
}

static UIButton *PACMakeRemoveButton(NSString *mid) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = kPACRemoveTag;
    b.backgroundColor = UIColor.clearColor;
    b.frame = CGRectMake(0, 0, 30, 30);
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    b.layer.cornerRadius = 15.0;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.masksToBounds = NO;
    b.layer.shadowColor = UIColor.blackColor.CGColor;
    b.layer.shadowOpacity = 0.22;
    b.layer.shadowRadius = 3.0;
    b.layer.shadowOffset = CGSizeMake(0, 2);

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
        configurationWithPointSize:15 weight:UIImageSymbolWeightBold];
    UIImageView *icon = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"minus" withConfiguration:cfg]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeCenter;
    icon.userInteractionEnabled = NO;
    icon.frame = b.bounds;
    icon.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [b addSubview:icon];
    PACGlassBackdrop(b, 15.0);
    if (PACCLIQIsActive()) {
        CAGradientLayer *dark = [CAGradientLayer layer];
        CAGradientLayer *ring = [CAGradientLayer layer];
        dark.frame = ring.frame = b.bounds;
        if (PACCLIQStyleRim(ring)) {
            PACCLIQStyleDarkEdge(dark);
            for (CAGradientLayer *g in @[dark, ring]) {
                CAShapeLayer *m = [CAShapeLayer layer];
                m.fillColor = UIColor.clearColor.CGColor;
                m.strokeColor = UIColor.blackColor.CGColor;
                m.lineWidth = (g == dark) ? 1.0 : 0.6;
                m.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(b.bounds, 0.5, 0.5)].CGPath;
                g.mask = m;
                [b.layer addSublayer:g];
            }
            b.layer.borderWidth = 0;
        }
    }

    objc_setAssociatedObject(b, kPACMidKey, mid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return b;
}

static UIButton *PACMakeResizeButton(NSString *mid) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = kPACResizeTag;
    b.backgroundColor = UIColor.clearColor;
    b.frame = CGRectMake(0, 0, 42, 42);

    UIBezierPath *cornerPath = [UIBezierPath bezierPath];
    [cornerPath moveToPoint:CGPointMake(20.29, 40.01)];
    [cornerPath addCurveToPoint:CGPointMake(40.01, 20.29)
                  controlPoint1:CGPointMake(31.20, 40.01)
                  controlPoint2:CGPointMake(40.01, 31.20)];

    CAShapeLayer *pill = [CAShapeLayer layer];
    pill.path = cornerPath.CGPath;
    pill.fillColor = UIColor.clearColor.CGColor;
    pill.strokeColor = [UIColor.whiteColor colorWithAlphaComponent:0.18].CGColor;
    pill.lineWidth = 12.5;
    pill.lineCap = kCALineCapRound;
    pill.lineJoin = kCALineJoinRound;
    [b.layer addSublayer:pill];

    CAShapeLayer *rimMask = [CAShapeLayer layer];
    rimMask.path = cornerPath.CGPath;
    rimMask.fillColor = UIColor.clearColor.CGColor;
    rimMask.strokeColor = UIColor.blackColor.CGColor;
    rimMask.lineWidth = 12.0;
    rimMask.lineCap = kCALineCapRound;
    rimMask.lineJoin = kCALineJoinRound;
    CAShapeLayer *rimEdge = [CAShapeLayer layer];
    rimEdge.path = CGPathCreateCopyByStrokingPath(cornerPath.CGPath, NULL, 12.0, kCGLineCapRound, kCGLineJoinRound, 10.0);
    rimEdge.fillColor = UIColor.clearColor.CGColor;
    rimEdge.strokeColor = UIColor.whiteColor.CGColor;
    rimEdge.lineWidth = 1.2;
    CAGradientLayer *rim = [CAGradientLayer layer];
    rim.frame = b.bounds;
    rim.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.85].CGColor,
                   (id)[UIColor colorWithWhite:1.0 alpha:0.25].CGColor,
                   (id)[UIColor colorWithWhite:0.0 alpha:0.35].CGColor];
    rim.startPoint = CGPointMake(0.0, 0.0);
    rim.endPoint = CGPointMake(1.0, 1.0);
    rim.mask = rimEdge;
    [b.layer addSublayer:rim];

    CAShapeLayer *gloss = [CAShapeLayer layer];
    gloss.path = cornerPath.CGPath;
    gloss.fillColor = UIColor.clearColor.CGColor;
    gloss.strokeColor = [UIColor.whiteColor colorWithAlphaComponent:0.30].CGColor;
    gloss.lineWidth = 2.5;
    gloss.lineCap = kCALineCapRound;
    gloss.transform = CATransform3DMakeTranslation(-1.5, -2.5, 0);
    gloss.strokeStart = 0.12;
    gloss.strokeEnd = 0.7;
    [b.layer addSublayer:gloss];

    b.layer.shadowColor = UIColor.blackColor.CGColor;
    b.layer.shadowOpacity = 0.25;
    b.layer.shadowRadius = 3.0;
    b.layer.shadowOffset = CGSizeMake(1, 3);
    b.layer.shadowPath = CGPathCreateCopyByStrokingPath(cornerPath.CGPath, NULL, 12.0, kCGLineCapRound, kCGLineJoinRound, 10.0);

    objc_setAssociatedObject(b, kPACMidKey, mid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return b;
}

static UIButton *PACMakeResetButton(void) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = kPACResetTag;
    b.backgroundColor = UIColor.clearColor;
    b.layer.cornerRadius = 20.0;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.masksToBounds = NO;

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.counterclockwise" withConfiguration:cfg]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.userInteractionEnabled = NO;
    icon.tag = 9001;

    UILabel *label = [[UILabel alloc] init];
    label.text = @"Reset Layout";
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.userInteractionEnabled = NO;
    label.tag = 9002;

    CGSize textSize = [label sizeThatFits:CGSizeMake(300, 20)];
    CGFloat iconSide = 18.0;
    CGFloat gap = 7.0;
    CGFloat padX = 16.0;
    CGFloat height = 40.0;
    CGFloat width = padX + iconSide + gap + textSize.width + padX;

    b.bounds = CGRectMake(0, 0, width, height);
    icon.frame = CGRectMake(padX, (height - iconSide) * 0.5, iconSide, iconSide);
    label.frame = CGRectMake(padX + iconSide + gap, 0, textSize.width, height);
    [b addSubview:icon];
    [b addSubview:label];
    return b;
}

static void PACAnimateChromeEntry(UIView *chrome) {
    if (!chrome) return;
    chrome.transform = CGAffineTransformMakeScale(0.82, 0.82);
    UIViewPropertyAnimator *anim = PACBezierAnimator(0.45, 0.32, 0.72, 0.0, 1.0);
    [anim addAnimations:^{
        chrome.transform = CGAffineTransformIdentity;
    }];
    [anim startAnimation];
}

static void PACAnimateChromeEntryDelayed(UIView *chrome, NSTimeInterval delay) {
    if (!chrome) return;
    chrome.transform = CGAffineTransformMakeScale(0.4, 0.4);
    chrome.alpha = 0.0;
    UIViewPropertyAnimator *anim = PACBezierAnimator(0.42, 0.32, 0.72, 0.0, 1.0);
    [anim addAnimations:^{
        chrome.transform = CGAffineTransformIdentity;
        chrome.alpha = 1.0;
    }];
    [anim startAnimationAfterDelay:delay];
}

#pragma mark - Add a Control

static void PACLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void PACLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    PACCCrashLog(msg);
    NSString *dir = @"/var/mobile/Library/CCock26";
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:@"log.txt"];
    NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    if (old.length > 20000) old = [old substringFromIndex:old.length - 10000];
    [[old stringByAppendingFormat:@"%@ %@\n", [NSDate date], msg] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static id PACModuleRepository(void) {
    Class cls = NSClassFromString(@"CCUIModuleInstanceManager");
    SEL sel = NSSelectorFromString(@"sharedInstance");
    id mgr = (cls && [cls respondsToSelector:sel]) ? ((id (*)(id, SEL))objc_msgSend)(cls, sel) : nil;
    if (!mgr) return nil;
    @try { return [mgr valueForKey:@"_repository"]; } @catch (__unused NSException *e) {}
    return nil;
}

static void PACCollectIdentifiers(id container, NSMutableOrderedSet<NSString *> *out) {
    if ([container isKindOfClass:NSDictionary.class]) {
        for (id k in [(NSDictionary *)container allKeys]) if ([k isKindOfClass:NSString.class]) [out addObject:k];
    } else if ([container isKindOfClass:NSArray.class] || [container isKindOfClass:NSSet.class] ||
               [container isKindOfClass:NSOrderedSet.class]) {
        for (id k in container) if ([k isKindOfClass:NSString.class]) [out addObject:k];
    }
}

static NSArray<NSString *> *PACAvailableModuleIdentifiers(void) {
    NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSet];
    id prov = PACSettingsProvider();
    for (NSString *name in @[@"orderedUserDisabledModuleIdentifiers", @"userDisabledModuleIdentifiers",
                             @"disabledModuleIdentifiers"]) {
        SEL sel = NSSelectorFromString(name);
        if (prov && [prov respondsToSelector:sel]) {
            PACCollectIdentifiers(((id (*)(id, SEL))objc_msgSend)(prov, sel), all);
        }
    }
    id repo = PACModuleRepository();
    if (repo) {
        for (NSString *key in @[@"moduleIdentifiers", @"allModuleIdentifiers", @"loadableModuleIdentifiers",
                                @"moduleMetadataByIdentifier", @"_moduleMetadataByIdentifier"]) {
            @try { PACCollectIdentifiers([repo valueForKey:key], all); } @catch (__unused NSException *e) {}
        }
    }
    if (!all.count) {
        NSString *dir = @"/System/Library/ControlCenter/Bundles";
        for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil]) {
            if (![file.pathExtension isEqualToString:@"bundle"]) continue;
            NSBundle *b = [NSBundle bundleWithPath:[dir stringByAppendingPathComponent:file]];
            if (b.bundleIdentifier.length) [all addObject:b.bundleIdentifier];
        }
    }
    [all addObject:@"com.apple.control-center.ConnectivityModule"];
    [all addObject:@"com.apple.mediaremote.controlcenter.nowplaying"];
    NSArray<NSString *> *enabled = PACProviderOrderedIdentifiers() ?: @[];
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    for (NSString *mid in all) {
        BOOL alwaysListed = [mid isEqualToString:@"com.apple.control-center.ConnectivityModule"] ||
                            [mid isEqualToString:@"com.apple.mediaremote.controlcenter.nowplaying"];
        if (!alwaysListed && [enabled containsObject:mid]) continue;
        if ([mid containsString:@"SilenceCalls"]) continue;
        [result addObject:mid];
    }
    return result;
}

static NSString *PACNameForIdentifier(NSString *mid) {
    if (!mid.length) return @"Control";
    NSString *lower = mid.lowercaseString;
    if ([lower containsString:@"screencapture"]) return @"Screen Recording";
    if ([lower containsString:@"control-center.displaymodule"]) return @"Brightness";
    if ([lower containsString:@"controlcenter.audio"]) return @"Volume";
    if ([lower isEqualToString:@"pacc.toggle.wifi"]) return @"Wi-Fi";
    if ([lower isEqualToString:@"pacc.toggle.cell"]) return @"Cellular Data";
    if ([lower isEqualToString:@"pacc.toggle.bt"]) return @"Bluetooth";
    if ([lower isEqualToString:@"pacc.toggle.hotspot"]) return @"Hotspot";
    if ([lower isEqualToString:@"pacc.toggle.ringer"]) return @"Silent Mode";
    if ([lower containsString:@"connectivitymodule"]) return @"Connectivity";
    if ([lower containsString:@"controlcenter.nowplaying"]) return @"Music Player";

    Class pm = NSClassFromString(@"CCSModuleProviderManager");
    if (pm && [pm respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(pm, NSSelectorFromString(@"sharedInstance"));
        SEL dn = NSSelectorFromString(@"displayNameForModuleIdentifier:");
        if (mgr && [mgr respondsToSelector:dn]) {
            id n = ((id (*)(id, SEL, id))objc_msgSend)(mgr, dn, mid);
            if ([n isKindOfClass:NSString.class] && [n length]) return n;
        }
    }

    id repo = PACModuleRepository();
    SEL ms = NSSelectorFromString(@"moduleMetadataForModuleIdentifier:");
    if (repo && [repo respondsToSelector:ms]) {
        id meta = ((id (*)(id, SEL, id))objc_msgSend)(repo, ms, mid);
        NSURL *url = nil;
        @try { id v = [meta valueForKey:@"moduleBundleURL"]; if ([v isKindOfClass:NSURL.class]) url = v; }
        @catch (__unused NSException *e) {}
        NSBundle *bundle = url ? [NSBundle bundleWithURL:url] : nil;
        NSString *name = PACBundleDisplayName(bundle);
        if (name.length) return name;
    }

    NSString *last = [mid componentsSeparatedByString:@"."].lastObject;
    if ([last hasSuffix:@"Module"] && last.length > 6) last = [last substringToIndex:last.length - 6];
    if ([last hasSuffix:@"UIModule"] && last.length > 8) last = [last substringToIndex:last.length - 8];
    if (!last.length) return @"Control";
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < last.length; i++) {
        unichar c = [last characterAtIndex:i];
        if (i > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:c]) [result appendString:@" "];
        [result appendFormat:@"%C", c];
    }
    return result.length ? result : @"Control";
}

static void PACReloadModuleRepository(void) {
    id repo = PACModuleRepository();
    if (!repo) { PACLog(@"reload: no repository"); return; }
    SEL direct = NSSelectorFromString(@"_updateAllModuleMetadata");
    SEL queued = NSSelectorFromString(@"_queue_updateAllModuleMetadata");
    if ([repo respondsToSelector:direct]) {
        ((void (*)(id, SEL))objc_msgSend)(repo, direct);
        PACLog(@"reload: _updateAllModuleMetadata");
    } else if ([repo respondsToSelector:queued]) {
        dispatch_queue_t q = nil;
        @try { q = [repo valueForKey:@"_queue"]; } @catch (__unused NSException *e) {}
        if (q) {
            dispatch_async(q, ^{ ((void (*)(id, SEL))objc_msgSend)(repo, queued); });
            PACLog(@"reload: _queue_updateAllModuleMetadata");
        } else {
            PACLog(@"reload: repository has no queue");
        }
    } else {
        PACLog(@"reload: repository has no update method");
    }
}

static void PACLogMethods(Class cls) {
    if (!cls) return;
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++) {
        NSString *s = NSStringFromSelector(method_getName(list[i]));
        NSString *l = s.lowercaseString;
        if ([l containsString:@"update"] || [l containsString:@"reload"] || [l containsString:@"refresh"] ||
            [l containsString:@"modulesettings"]) [names addObject:s];
    }
    free(list);
    PACLog(@"%@: %@", NSStringFromClass(cls), [names componentsJoinedByString:@", "]);
}


#pragma mark - copies (a second Connectivity or Music Player on another page)

static const NSInteger kPACCloneTag   = 182200;
static const NSInteger kPACCloneBgTag = 182201;
static const void *kPACCloneIDKey = &kPACCloneIDKey;
static NSMutableArray<NSMutableDictionary *> *gPACClones;

static void PACSaveClones(void);

static void PACEnsureClones(void) {
    PACSeedDefaultPages();
    if (gPACClones) return;
    gPACClones = [NSMutableArray array];
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("EditClones"), CFSTR("pawxed.ccock26.preferences"));
    if (v && CFGetTypeID(v) == CFArrayGetTypeID()) {
        for (id d in (__bridge NSArray *)v) {
            if ([d isKindOfClass:NSDictionary.class]) [gPACClones addObject:[d mutableCopy]];
        }
    }
    if (v) CFRelease(v);
    if (!PACFlagIsSet(CFSTR("SeedClones6"))) {
        for (NSMutableDictionary *cd in gPACClones) {
            NSString *cid = cd[@"id"];
            if (([cid isEqualToString:@"seedconn"] || [cid isEqualToString:@"seedmusic"]) && [cd[@"h"] unsignedIntegerValue] != 6) cd[@"h"] = @6;
        }
        PACSaveClones();
        PACSetFlag(CFSTR("SeedClones6"));
    }
    if (!PACFlagIsSet(CFSTR("ConnClones7"))) {
        for (NSMutableDictionary *cd in gPACClones) {
            NSString *cmid = cd[@"mid"];
            if ([cmid isKindOfClass:NSString.class] && PACCBigKind(cmid) == 1 && [cd[@"w"] unsignedIntegerValue] == 4 &&
                [cd[@"h"] unsignedIntegerValue] == 6) cd[@"h"] = @7;
        }
        PACSaveClones();
        PACSetFlag(CFSTR("ConnClones7"));
    }
    if (!PACFlagIsSet(CFSTR("MusicClones7"))) {
        for (NSMutableDictionary *cd in gPACClones) {
            NSString *cmid = cd[@"mid"];
            if ([cmid isKindOfClass:NSString.class] && PACCBigKind(cmid) == 2 && [cd[@"w"] unsignedIntegerValue] == 4 &&
                [cd[@"h"] unsignedIntegerValue] == 6) cd[@"h"] = @7;
        }
        PACSaveClones();
        PACSetFlag(CFSTR("MusicClones7"));
    }
    if (!PACIsLandscape() && !PACFlagIsSet(CFSTR("BuiltinPagesGoneClones"))) {
        PACRefreshGridConstants();
        NSUInteger old = PACOldBasePages();
        for (NSMutableDictionary *cd in gPACClones) {
            NSUInteger a = [cd[@"a"] unsignedIntegerValue];
            if (a / kPACStride >= old) cd[@"a"] = @(a - (old - 1) * kPACStride);
        }
        PACSaveClones();
        PACSetFlag(CFSTR("BuiltinPagesGoneClones"));
    }
}

static CCUILayoutRect sPACLandSlot[2];
static BOOL sPACLandSlotOk[2] = {NO, NO};

static BOOL PACLandPageZeroCloneExists(NSString *mid) {
    PACEnsureClones();
    int want = PACCBigKind(mid);
    if (!want) return NO;
    for (NSDictionary *d in gPACClones) {
        if (PACCBigKind(d[@"mid"] ?: @"") != want) continue;
        if ([d[@"a"] unsignedIntegerValue] / PACPageDivisor() < 1) return YES;
    }
    return NO;
}

static BOOL PACLandCloneSize(NSString *mid, NSUInteger *ow, NSUInteger *oh) {
    int want = PACCBigKind(mid);
    if (!want) return NO;
    for (NSDictionary *d in gPACClones) {
        if (PACCBigKind(d[@"mid"] ?: @"") != want) continue;
        if ([d[@"a"] unsignedIntegerValue] / PACPageDivisor() >= 1) continue;
        *ow = [d[@"w"] unsignedIntegerValue];
        *oh = [d[@"h"] unsignedIntegerValue];
        return (*ow >= 1 && *oh >= 1);
    }
    return NO;
}

static BOOL PACLandSlotFrame(UIView *cv, int kind, CGRect *out) {
    int slot = (kind == 1) ? 0 : (kind == 2 ? 1 : -1);
    if (slot < 0 || !sPACLandSlotOk[slot] || !cv) return NO;
    CGRect f = ((CGRect (*)(id, SEL, CCUILayoutRect))objc_msgSend)(cv, @selector(frameForLayoutRect:), sPACLandSlot[slot]);
    if (f.size.width < 2 || f.size.height < 2) return NO;
    *out = f;
    return YES;
}

static void PACSaveClones(void) {
    PACEnsureClones();
    CFPreferencesSetAppValue(CFSTR("EditClones"), (__bridge CFPropertyListRef)[gPACClones copy], CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
}

static void PACMigrateAnchorsForStride(void) {
    static BOOL busy = NO;
    if (busy || !gPACMetricsAuth || PACIsLandscape()) return;
    NSUInteger ns = kPACStride;
    if (ns < 8 || ns > 40) return;
    busy = YES;
    NSUInteger os = 0;
    CFPropertyListRef sv = CFPreferencesCopyAppValue(CFSTR("AnchorStride"), CFSTR("pawxed.ccock26.preferences"));
    if (sv && CFGetTypeID(sv) == CFNumberGetTypeID()) os = [(__bridge NSNumber *)sv unsignedIntegerValue];
    if (sv) CFRelease(sv);
    if (os == ns) {
        gPACPinnedStride = MAX(gPACPinnedStride, ns);
        CFPreferencesSetAppValue(CFSTR("AnchorResKey"), (__bridge CFPropertyListRef)PACResKey(), CFSTR("pawxed.ccock26.preferences"));
        busy = NO;
        return;
    }
    if (os >= 8 && os <= 40) {
        PACEnsureStore();
        PACEnsureClones();
        NSUInteger (^conv)(NSUInteger) = ^NSUInteger(NSUInteger a) {
            return (a / os) * ns + MIN(a % os, ns - 1);
        };
        NSUInteger n = 0;
        for (NSString *key in [gEditOrigins.allKeys copy]) {
            NSArray<NSNumber *> *o = gEditOrigins[key];
            if (![o isKindOfClass:NSArray.class] || o.count < 2) continue;
            NSUInteger a0 = o[1].unsignedIntegerValue, a1 = conv(a0);
            if (a1 != a0) { gEditOrigins[key] = @[o[0], @(a1)]; n++; }
        }
        NSUInteger nc = 0;
        for (NSMutableDictionary *cd in gPACClones) {
            NSUInteger a0 = [cd[@"a"] unsignedIntegerValue], a1 = conv(a0);
            if (a1 != a0) { cd[@"a"] = @(a1); nc++; }
        }
        PACSaveStore();
        PACSaveClones();
        PACCSizeLog([NSString stringWithFormat:@"page stride changed %lu -> %lu (resolution %@): migrated %lu origins, %lu clones",
                     (unsigned long)os, (unsigned long)ns, PACResKey(), (unsigned long)n, (unsigned long)nc]);
    }
    CFPreferencesSetAppValue(CFSTR("AnchorStride"), (__bridge CFPropertyListRef)@(ns), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesSetAppValue(CFSTR("AnchorResKey"), (__bridge CFPropertyListRef)PACResKey(), CFSTR("pawxed.ccock26.preferences"));
    CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
    gPACPinnedStride = ns;
    busy = NO;
}

static CGFloat gPACGridBX = 0, gPACGridBY = 0;
static BOOL gPACGridHave = NO;

static BOOL PACRawGridBase(UIViewController *ov, CGFloat *ox, CGFloat *oy) {
    PACRefreshGridConstants();
    PACEnsureStore();
    if (!gPACPendingResizeID && !gPageAnimating) {
        CGFloat bx = CGFLOAT_MAX, by = CGFLOAT_MAX;
        for (UIViewController *m in ModuleControllers(ov)) {
            NSString *mid = PACMid(m);
            NSArray<NSNumber *> *o = mid.length ? PACGetOrigin(mid) : nil;
            CGRect raw;
            if (o.count < 2 || !PACRawFrame(m, ov, &raw) || CGRectIsEmpty(raw)) continue;
            CGFloat x = raw.origin.x - (CGFloat)o[0].unsignedIntegerValue * kPACStep;
            CGFloat y = raw.origin.y - (CGFloat)o[1].unsignedIntegerValue * kPACStep;
            if (x < bx) bx = x;
            if (y < by) by = y;
        }
        if (bx != CGFLOAT_MAX) { gPACGridBX = bx; gPACGridBY = by; gPACGridHave = YES; }
    }
    if (!gPACGridHave) return NO;
    *ox = gPACGridBX; *oy = gPACGridBY;
    return YES;
}

static void PACRemoveCloneChrome(UIView *cl) {
    [objc_getAssociatedObject(cl, kPACBorderKey) removeFromSuperview];
    [objc_getAssociatedObject(cl, kPACRemoveKey) removeFromSuperview];
    [objc_getAssociatedObject(cl, kPACResizeKey) removeFromSuperview];
    objc_setAssociatedObject(cl, kPACBorderKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cl, kPACRemoveKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cl, kPACResizeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void PACCloneChromeToFront(UIViewController *ov) {
    UIView *cv = ModuleCollection(ov).view;
    for (UIView *cl in cv.subviews) {
        if (cl.tag != kPACCloneTag) continue;
        UIView *rm = objc_getAssociatedObject(cl, kPACRemoveKey);
        if (rm.superview == ov.view) [ov.view bringSubviewToFront:rm];
        UIView *rz = objc_getAssociatedObject(cl, kPACResizeKey);
        if (rz.superview == ov.view) [ov.view bringSubviewToFront:rz];
    }
}

extern "C" int PACCPageContentKind(NSUInteger page) {
    PACEnsureStore();
    PACEnsureClones();
    BOOL conn = NO, music = NO;
    for (NSString *key in gEditOrigins) {
        if (![key hasPrefix:@"P|"]) continue;
        NSArray<NSNumber *> *o = gEditOrigins[key];
        if (o.count < 2 || o[1].unsignedIntegerValue / PACPageDivisor() != page) continue;
        int k = PACCBigKind([key substringFromIndex:2]);
        if (k == 1) conn = YES; else if (k == 2) music = YES;
    }
    for (NSDictionary *d in gPACClones) {
        if ([d[@"a"] unsignedIntegerValue] / PACPageDivisor() != page) continue;
        int k = PACCBigKind(d[@"mid"]);
        if (k == 1) conn = YES; else if (k == 2) music = YES;
    }
    return conn ? 1 : (music ? 2 : 0);
}

static void PACRefreshPagerIcons(UIViewController *ov) {
    static NSString *last;
    NSMutableString *sig = [NSMutableString string];
    NSUInteger total = PACBasePageCount() + gPACUserPages;
    for (NSUInteger p = PACBasePageCount(); p < total; p++) [sig appendFormat:@"%d", PACCPageContentKind(p)];
    if ([sig isEqualToString:last]) return;
    last = sig;
    CCAPageIndicator *ind = (CCAPageIndicator *)[ov.view viewWithTag:kPageIndicatorTag];
    [ind layoutButtons];
}

static CGRect PACCloneFrame(NSDictionary *d, CGFloat bx, CGFloat by) {
    NSUInteger c = [d[@"c"] unsignedIntegerValue], a = [d[@"a"] unsignedIntegerValue];
    NSUInteger w = [d[@"w"] unsignedIntegerValue], h = [d[@"h"] unsignedIntegerValue];
    return CGRectMake(bx + (CGFloat)c * kPACStep, by + (CGFloat)a * kPACStep,
                      (CGFloat)w * kPACStep - kPACgap, (CGFloat)h * kPACStep - kPACgap);
}

static CGRect PACCloneBigFrame(NSDictionary *d, CGRect f) {
    int bk = PACCBigKind(d[@"mid"] ?: @"");
    if ((bk == 1 || bk == 2) && [d[@"h"] unsignedIntegerValue] >= 6) return PACCBigOutset(bk, f);
    return f;
}

static CGRect PACLandCloneRect(UIView *cv, NSInteger page) {
    CGSize scr = UIScreen.mainScreen.bounds.size;
    CGFloat lw = floor(scr.width * 0.86);
    CGFloat lh = floor(scr.height * 0.78);
    CGRect want = CGRectMake(floor((scr.width - lw) * 0.5), floor((scr.height - lh) * 0.5) + 8.0, lw, lh);
    return PACCLandUnmap(cv, want, page);
}

static void PACSetCloneFrame(UIView *cl, CGRect fr) {
    if (CGRectEqualToRect(cl.frame, fr)) return;
    if (gEditModeActive) { cl.frame = fr; return; }
    [UIView performWithoutAnimation:^{ cl.frame = fr; }];
    [cl.layer removeAnimationForKey:@"position"];
    [cl.layer removeAnimationForKey:@"bounds"];
}

void PACCClonesRelayout(UIView *cv) {
    if (cv && gPACClones.count && PACIsLandscape()) {
        if (!cv.window) return;
        for (UIView *cl in cv.subviews) {
            if (cl.tag != kPACCloneTag) continue;
            NSString *cid = objc_getAssociatedObject(cl, kPACCloneIDKey);
            for (NSDictionary *d in gPACClones) {
                if (![d[@"id"] isEqualToString:cid ?: @""]) continue;
                int kind = PACCBigKind(d[@"mid"] ?: @"");
                NSInteger pg = (NSInteger)([d[@"a"] unsignedIntegerValue] / PACPageDivisor());
                CGRect fr = CGRectZero;
                if (kind != 1 && kind != 2) break;
                if (pg < 1) { if (!PACLandSlotFrame(cv, kind, &fr)) break; }
                else fr = PACLandCloneRect(cv, pg);
                PACSetCloneFrame(cl, fr);
                break;
            }
        }
        return;
    }
    if (!cv || !gPACClones.count || !gPACGridHave || PACIsLandscape()) return;
    for (UIView *cl in cv.subviews) {
        if (cl.tag != kPACCloneTag) continue;
        NSString *cid = objc_getAssociatedObject(cl, kPACCloneIDKey);
        for (NSDictionary *d in gPACClones) {
            if (![d[@"id"] isEqualToString:cid ?: @""]) continue;
            CGRect f = PACCloneFrame(d, gPACGridBX, gPACGridBY);
            CGRect fr = PACCloneBigFrame(d, f);
            PACSetCloneFrame(cl, fr);
            cl.clipsToBounds = CGRectEqualToRect(fr, f);
            if (!gPACCRevealAll && !gPagerScrubbing && !gPageAnimating && !gEditModeActive &&
                (NSInteger)([d[@"a"] unsignedIntegerValue] / PACPageDivisor()) != gCurrentPage && cl.alpha > 0.01) cl.alpha = 0.0;
            break;
        }
    }
}

static BOOL PACCloneFits(UIViewController *ov, NSString *cid, NSUInteger c, NSUInteger a, NSUInteger w, NSUInteger h) {
    NSUInteger row = a % kPACStride;
    if (c + w > kPACCols || row + h > kPACRows) return NO;
    PACRect t = {c, row, w, h};
    NSUInteger page = a / kPACStride;
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *other = PACMid(m);
        NSArray<NSNumber *> *o = other.length ? PACGetOrigin(other) : nil;
        if (o.count < 2 || o[1].unsignedIntegerValue / kPACStride != page) continue;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(other, &ow, &oh);
        PACRect r = {o[0].unsignedIntegerValue, o[1].unsignedIntegerValue % kPACStride, ow, oh};
        if (PACRectsOverlap(t, r)) return NO;
    }
    for (NSDictionary *d in gPACClones) {
        if ([d[@"id"] isEqualToString:cid]) continue;
        NSUInteger oa = [d[@"a"] unsignedIntegerValue];
        if (oa / kPACStride != page) continue;
        PACRect r = {[d[@"c"] unsignedIntegerValue], oa % kPACStride, [d[@"w"] unsignedIntegerValue], [d[@"h"] unsignedIntegerValue]};
        if (PACRectsOverlap(t, r)) return NO;
    }
    return YES;
}

static NSUInteger PACCCountRoundButtons(UIView *v, int depth) {
    NSUInteger n = [NSStringFromClass(v.class) containsString:@"RoundButton"] ? 1 : 0;
    if (depth <= 0) return n;
    for (UIView *s in v.subviews) n += PACCCountRoundButtons(s, depth - 1);
    return n;
}

static UIView *PACCPrivateConnHost(UIViewController *ov) {
    static id sModule = nil;
    static UIViewController *sVC = nil;
    static UIView *sHost = nil;
    static BOOL sLoggedFail = NO;
    if (!sVC) {
        NSBundle *bn = [NSBundle bundleWithPath:@"/System/Library/ControlCenter/Bundles/ConnectivityModule.bundle"];
        if (bn && !bn.loaded) [bn load];
        Class mc = NSClassFromString(@"CCUIConnectivityModule");
        if (!mc && bn) mc = bn.principalClass;
        if (!mc) {
            if (!sLoggedFail) { sLoggedFail = YES; PACCSizeLog([NSString stringWithFormat:@"private conn: no module class (bundle %d)", (int)(bn != nil)]); }
            return nil;
        }
        @try { sModule = [[mc alloc] init]; } @catch (__unused NSException *e) { sModule = nil; }
        if (!sModule) {
            if (!sLoggedFail) { sLoggedFail = YES; PACCSizeLog(@"private conn: init failed"); }
            return nil;
        }
        id vc = nil;
        @try {
            SEL cs = NSSelectorFromString(@"contentViewController");
            if ([sModule respondsToSelector:cs]) vc = ((id (*)(id, SEL))objc_msgSend)(sModule, cs);
        } @catch (__unused NSException *e) { vc = nil; }
        if (![vc isKindOfClass:UIViewController.class]) {
            if (!sLoggedFail) { sLoggedFail = YES; PACCSizeLog([NSString stringWithFormat:@"private conn: no content VC (%@)", NSStringFromClass([sModule class])]); }
            sModule = nil;
            return nil;
        }
        sVC = vc;
        PACCSizeLog([NSString stringWithFormat:@"private conn: module %@ vc %@", NSStringFromClass([sModule class]), NSStringFromClass(sVC.class)]);
    }
    UIView *root = ov.view;
    if (!root) return nil;
    if (!sHost) {
        sHost = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 166, 166)];
        sHost.alpha = 0.0;
        sHost.userInteractionEnabled = NO;
    }
    if (sHost.superview != root) [root insertSubview:sHost atIndex:0];
    if (sVC.view.superview != sHost) {
        sVC.view.frame = sHost.bounds;
        [sHost addSubview:sVC.view];
        @try {
            if ([sVC respondsToSelector:@selector(viewWillAppear:)]) [sVC viewWillAppear:NO];
            if ([sVC respondsToSelector:@selector(viewDidAppear:)]) [sVC viewDidAppear:NO];
        } @catch (__unused NSException *e) {}
        [sVC.view setNeedsLayout];
        [sVC.view layoutIfNeeded];
        PACCSizeLog([NSString stringWithFormat:@"private conn: attached, round buttons %lu", (unsigned long)PACCCountRoundButtons(sVC.view, 8)]);
    }
    return sVC.view;
}

@interface PACCCloneMirror : NSObject
@property (nonatomic, weak) UIView *cv;
@property (nonatomic, strong) CADisplayLink *link;
- (void)tick:(CADisplayLink *)l;
@end

static PACCCloneMirror *sPACMirror;
static const void *kPACMirroredKey = &kPACMirroredKey;
static const void *kPACRestPosKey = &kPACRestPosKey;
static NSInteger sPACMirrorLogBudget = 0;
static BOOL kPACMirrorTransformCopy = NO;
static const void *kPACLastPosKey = &kPACLastPosKey;
static const void *kPACSincePosKey = &kPACSincePosKey;

@implementation PACCCloneMirror
- (void)tick:(CADisplayLink *)l {
    UIView *cv = self.cv;
    if (!cv || !cv.window || !gPACClones.count) { l.paused = YES; return; }
    if (PACIsLandscape()) return;
    // 0.8.160: with transform copy off and no log budget this tick used to rebuild arrays every frame
    // (and write a long log line per frame during close) for nothing: pause it.
    if (!kPACMirrorTransformCopy && sPACMirrorLogBudget <= 0) { l.paused = YES; return; }
    NSMutableArray<UIView *> *refs = [NSMutableArray array];
    for (UIView *v in cv.subviews) {
        if (v.tag == kPACCloneTag || v.hidden) continue;
        CGSize sz = v.layer.bounds.size;
        if (sz.width < 20.0 || sz.width > 400.0 || sz.height < 20.0) continue;
        [refs addObject:v];
    }
    if (!refs.count) return;
    if (gEditModeActive) return;
    CFTimeInterval nowT = CACurrentMediaTime();
    if (sPACMirrorLogBudget > 0) {
        NSMutableString *ml = [NSMutableString stringWithFormat:@"mirror t %.2f cvKeys %@ cvPos %@ sub %@ |", nowT, [cv.layer animationKeys] ?: @"-",
                               NSStringFromCGPoint(cv.layer.position), NSStringFromCGAffineTransform(CATransform3DGetAffineTransform(cv.layer.sublayerTransform))];
        for (UIView *v in cv.subviews) {
            if (v.hidden || v.layer.bounds.size.width < 20.0) continue;
            CALayer *pl0 = v.layer.presentationLayer ?: v.layer;
            [ml appendFormat:@" %@%@ m%.0f,%.0f p%.0f,%.0f a%.2f k%lu;", v.tag == kPACCloneTag ? @"CL" : @"M", NSStringFromClass(v.class),
             v.layer.position.x, v.layer.position.y, pl0.position.x, pl0.position.y, pl0.opacity, (unsigned long)[v.layer animationKeys].count];
        }
        PACCSizeLog(ml);
        sPACMirrorLogBudget--;
    }
    if (!kPACMirrorTransformCopy) return;
    for (UIView *r in refs) {
        CGPoint pp = (r.layer.presentationLayer ?: r.layer).position;
        NSValue *lastV = objc_getAssociatedObject(r, kPACLastPosKey);
        NSNumber *sinceN = objc_getAssociatedObject(r, kPACSincePosKey);
        BOOL moved = !lastV || hypot(pp.x - lastV.CGPointValue.x, pp.y - lastV.CGPointValue.y) > 0.05;
        if (moved) {
            objc_setAssociatedObject(r, kPACLastPosKey, [NSValue valueWithCGPoint:pp], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(r, kPACSincePosKey, @(nowT), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!objc_getAssociatedObject(r, kPACRestPosKey)) objc_setAssociatedObject(r, kPACRestPosKey, [NSValue valueWithCGPoint:pp], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (nowT - sinceN.doubleValue > 0.4) {
            objc_setAssociatedObject(r, kPACRestPosKey, [NSValue valueWithCGPoint:pp], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    for (UIView *cl in cv.subviews) {
        if (cl.tag != kPACCloneTag || cl.hidden) continue;
        CGFloat cy = cl.layer.position.y;
        UIView *best = nil;
        CGFloat bd = CGFLOAT_MAX;
        for (UIView *r in refs) {
            CGFloat d = fabs(r.layer.position.y - cy);
            if (d < bd) { bd = d; best = r; }
        }
        BOOL was = objc_getAssociatedObject(cl, kPACMirroredKey) != nil;
        BOOL onPage = NO;
        NSString *cid = objc_getAssociatedObject(cl, kPACCloneIDKey);
        for (NSDictionary *d in gPACClones) {
            if ([d[@"id"] isEqualToString:cid ?: @""]) {
                onPage = ((NSInteger)([d[@"a"] unsignedIntegerValue] / PACPageDivisor()) == gCurrentPage);
                break;
            }
        }
        if (!best || bd > 400.0 || !onPage) {
            if (was) {
                cl.layer.transform = CATransform3DIdentity;
                objc_setAssociatedObject(cl, kPACMirroredKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            continue;
        }
        CALayer *pl = best.layer.presentationLayer ?: best.layer;
        CATransform3D t = pl.transform;
        CGFloat op = pl.opacity;
        NSValue *restV = objc_getAssociatedObject(best, kPACRestPosKey);
        CGFloat pdx = restV ? pl.position.x - restV.CGPointValue.x : 0.0;
        CGFloat pdy = restV ? pl.position.y - restV.CGPointValue.y : 0.0;
        BOOL idle = CATransform3DIsIdentity(t) && op > 0.999 && fabs(pdx) < 0.05 && fabs(pdy) < 0.05;
        if (!idle) t = CATransform3DConcat(t, CATransform3DMakeTranslation(pdx, pdy, 0.0));
        if (idle && !was) continue;
        if (idle) {
            cl.layer.transform = CATransform3DIdentity;
            cl.alpha = 1.0;
            objc_setAssociatedObject(cl, kPACMirroredKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            continue;
        }
        cl.layer.transform = t;
        cl.alpha = op;
        objc_setAssociatedObject(cl, kPACMirroredKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
@end

static void PACCCloneMirrorStart(UIView *cv) {
    if (!sPACMirror) {
        sPACMirror = [PACCCloneMirror new];
        sPACMirror.link = [CADisplayLink displayLinkWithTarget:sPACMirror selector:@selector(tick:)];
        [sPACMirror.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    sPACMirror.cv = cv;
    sPACMirror.link.paused = NO;
}

static void PACCMirrorNativeAnimation(CALayer *layer, CAAnimation *anim, NSString *key) {
    id del = layer.delegate;
    if (![del isKindOfClass:UIView.class]) return;
    static Class modCls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ modCls = NSClassFromString(@"CCUIContentModuleContainerView"); });
    if (!modCls || ![del isKindOfClass:modCls]) return;
    if ([key hasPrefix:@"PAC"]) return;
    if (gPACCDismissing) return;
    if (![anim isKindOfClass:CABasicAnimation.class]) return;
    UIView *mv = (UIView *)del;
    UIView *cv = mv.superview;
    if (!cv || PACIsLandscape()) return;
    CABasicAnimation *src = (CABasicAnimation *)anim;
    NSString *kp = src.keyPath ?: @"";
    BOOL isPos = [kp isEqualToString:@"position"];
    BOOL isOk = isPos || [kp isEqualToString:@"opacity"] || [kp isEqualToString:@"transform"] || [kp hasPrefix:@"transform."];
    if (!isOk) return;
    UIView *best = nil;
    CGFloat bd = CGFLOAT_MAX;
    for (UIView *cl in cv.subviews) {
        if (cl.tag != kPACCloneTag || cl.hidden || cl.alpha < 0.01) continue;
        CGFloat d = fabs(cl.layer.position.y - layer.position.y);
        if (d < bd) { bd = d; best = cl; }
    }
    if (!best || bd > 400.0) return;
    CABasicAnimation *c = [src copy];
    if (isPos) {
        if (c.additive) {
        } else if ([c.fromValue isKindOfClass:NSValue.class] && [c.toValue isKindOfClass:NSValue.class]) {
            CGPoint a = [(NSValue *)c.fromValue CGPointValue];
            CGPoint b = [(NSValue *)c.toValue CGPointValue];
            c.additive = YES;
            c.fromValue = [NSValue valueWithCGPoint:CGPointMake(a.x - b.x, a.y - b.y)];
            c.toValue = [NSValue valueWithCGPoint:CGPointZero];
        } else {
            return;
        }
    }
    if (sPACMirrorLogBudget > 0) {
        PACCSizeLog([NSString stringWithFormat:@"mirror-anim key %@ kp %@ cls %@ dur %.2f from %@ to %@ add %d", key ?: @"-", kp, NSStringFromClass(src.class), src.duration, src.fromValue, src.toValue, (int)src.additive]);
    }
    [best.layer addAnimation:c forKey:[@"PACMir_" stringByAppendingString:key ?: kp]];
}

BOOL gPACCDismissing = NO;

void PACCFadeOutClones(UIViewController *ov) {
    if (!ov || !ov.view) return;
    UIView *cv = ModuleCollection(ov).view;
    if (!cv) return;
    for (UIViewController *m in ModuleControllers(ov)) {
        UIView *bv = m.view ? [m.view viewWithTag:182100] : nil;
        if (!bv || bv.hidden || bv.alpha < 0.01) continue;
        [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn animations:^{
            bv.transform = CGAffineTransformMakeScale(0.92, 0.92);
            bv.alpha = 0.0;
        } completion:nil];
    }
    for (UIView *sv in [cv.subviews copy]) {
        if (sv.tag != kPACCloneTag || sv.hidden || sv.alpha < 0.01) continue;
        for (NSString *k in [sv.layer.animationKeys copy]) if ([k hasPrefix:@"PACMir_"]) [sv.layer removeAnimationForKey:k];
        [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn animations:^{
            sv.transform = CGAffineTransformMakeScale(0.92, 0.92);
            sv.alpha = 0.0;
        } completion:nil];
    }
}

void PACCResetClonesAfterDismiss(UIViewController *ov) {
    UIView *cv = ov.view ? ModuleCollection(ov).view : nil;
    if (!cv) return;
    for (UIViewController *m in ModuleControllers(ov)) {
        UIView *bv = m.view ? [m.view viewWithTag:182100] : nil;
        if (!bv) continue;
        [bv.layer removeAllAnimations];
        bv.transform = CGAffineTransformIdentity;
        bv.alpha = 1.0;
    }
    for (UIView *sv in cv.subviews) {
        if (sv.tag != kPACCloneTag) continue;
        [sv.layer removeAllAnimations];
        sv.transform = CGAffineTransformIdentity;
    }
}

void PACCSyncClones(UIViewController *ov, BOOL animated) {
    PACCCrumb("PACCSyncClones");
    static BOOL busy = NO;
    if (busy || !ov || !ov.view) return;
    {   // 0.8.160: while Control Center is closing, layout storms re-ran the whole clone sync per module (slow-motion close)
        extern BOOL PACCClosingNowExt(void);
        static CFTimeInterval lastCloseSync = 0.0;
        if (PACCClosingNowExt()) {
            CFTimeInterval nt = CACurrentMediaTime();
            if (nt - lastCloseSync < 0.12) return;
            lastCloseSync = nt;
        }
    }
    PACEnsureClones();
    UIView *cv = ModuleCollection(ov).view;
    if (!cv) return;
    PACCCloneMirrorStart(cv);
    if (PACFlagIsSet(CFSTR("SeedClonesPending")) && !PACIsLandscape()) {
        CGFloat sbx = 0, sby = 0;
        if (PACRawGridBase(ov, &sbx, &sby)) {
            PACRefreshGridConstants();
            NSUInteger base = PACBasePageCount();
            [gPACClones removeAllObjects];
            [gPACClones addObject:[@{@"id": @"seedconn",  @"mid": @"com.apple.control-center.ConnectivityModule",       @"c": @0, @"a": @(base * kPACStride),       @"w": @4, @"h": @7} mutableCopy]];
            [gPACClones addObject:[@{@"id": @"seedmusic", @"mid": @"com.apple.mediaremote.controlcenter.nowplaying", @"c": @0, @"a": @((base + 1) * kPACStride), @"w": @4, @"h": @7} mutableCopy]];
            PACSaveClones();
            CFPreferencesSetAppValue(CFSTR("SeedClonesPending"), NULL, CFSTR("pawxed.ccock26.preferences"));
            CFPreferencesAppSynchronize(CFSTR("pawxed.ccock26.preferences"));
        }
    }
    // v0.8.70: the Connectivity/Music seed pages were stored with a stride one row larger than the real
    // page span (e.g. a = 9, 18 on a stride of 8), so page N landed N rows too low. Put them back on row 0
    // of their page (once; later drags are kept).
    if (gPACClones.count && gPACMetricsAuth && !PACIsLandscape() && !PACFlagIsSet(CFSTR("SeedRowHeal1"))) {
        PACRefreshGridConstants();
        BOOL healed = NO;
        for (NSMutableDictionary *cd in gPACClones) {
            NSString *hid = cd[@"id"];
            if (![hid isEqualToString:@"seedconn"] && ![hid isEqualToString:@"seedmusic"]) continue;
            NSUInteger ha = [cd[@"a"] unsignedIntegerValue];
            NSUInteger hp = ha / kPACStride, hr = ha % kPACStride;
            if (hp >= 1 && hr == hp) {
                cd[@"a"] = @(hp * kPACStride);
                healed = YES;
                PACCSizeLog([NSString stringWithFormat:@"seed row heal %@ a %lu -> %lu (stride %lu)", hid, (unsigned long)ha, (unsigned long)(hp * kPACStride), (unsigned long)kPACStride]);
            }
        }
        if (healed) PACSaveClones();
        PACSetFlag(CFSTR("SeedRowHeal1"));
    }
    if (!gPACClones.count) {
        for (UIView *sv in [cv.subviews copy]) if (sv.tag == kPACCloneTag) { PACRemoveCloneChrome(sv); [sv removeFromSuperview]; }
        return;
    }
    busy = YES;
    @try {

    NSMutableDictionary<NSString *, UIView *> *have = [NSMutableDictionary dictionary];
    for (UIView *sv in [cv.subviews copy]) {
        if (sv.tag != kPACCloneTag) continue;
        NSString *cid = objc_getAssociatedObject(sv, kPACCloneIDKey);
        NSDictionary *d = nil;
        for (NSDictionary *c in gPACClones) if ([c[@"id"] isEqualToString:cid ?: @""]) { d = c; break; }
        if (!d) { PACRemoveCloneChrome(sv); [sv removeFromSuperview]; continue; }
        have[cid] = sv;
    }

    CGFloat bx = 0, by = 0;
    BOOL land = PACIsLandscape();
    BOOL ok = land ? (cv.window != nil) : PACRawGridBase(ov, &bx, &by);
    UIView *connHost = nil;
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (mid.length && PACCBigKind(mid) == 1) { connHost = m.view; break; }
    }
    if (!connHost && gPACClones.count) connHost = PACCPrivateConnHost(ov);

    CATransform3D sub = cv.layer.sublayerTransform;
    for (NSDictionary *d in gPACClones) {
        NSString *cid = d[@"id"];
        NSString *mid = d[@"mid"];
        int kind = PACCBigKind(mid);
        UIView *cl = have[cid];
        if (!ok || !kind) { cl.hidden = YES; PACRemoveCloneChrome(cl); continue; }
        NSUInteger c = [d[@"c"] unsignedIntegerValue], a = [d[@"a"] unsignedIntegerValue];
        NSUInteger w = [d[@"w"] unsignedIntegerValue], h = [d[@"h"] unsignedIntegerValue];
        NSInteger landPage = (NSInteger)(a / PACPageDivisor());
        CGRect landSlotF = CGRectZero;
        BOOL landSlot = NO;
        if (land && (kind == 1 || kind == 2) && landPage < 1) landSlot = PACLandSlotFrame(cv, kind, &landSlotF);
        if (land && ((kind != 1 && kind != 2) || (landPage < 1 && !landSlot))) { cl.hidden = YES; PACRemoveCloneChrome(cl); continue; }

        if (!cl) {
            cl = PACCBigNewClone(kind);
            PACCBigSetToggleMid(cl, mid);
            cl.tag = kPACCloneTag;
            cl.clipsToBounds = YES;
            objc_setAssociatedObject(cl, kPACCloneIDKey, cid, OBJC_ASSOCIATION_COPY_NONATOMIC);

            [cv addSubview:cl];
        }
        cl.hidden = NO;
        CGRect f = PACCloneFrame(d, bx, by);
        CGRect fr = PACCloneBigFrame(d, f);
        if (land) {
            f = landSlot ? landSlotF : PACLandCloneRect(cv, landPage);
            fr = f;
            {
                static NSMutableSet<NSString *> *loggedC;
                if (!loggedC) loggedC = [NSMutableSet set];
                NSString *cl2 = [NSString stringWithFormat:@"landscape clone %@ kind %d page %ld frame %@ cvwin %d cvbounds %@",
                                 cid, kind, (long)landPage, NSStringFromCGRect(fr), (int)(cv.window != nil), NSStringFromCGRect(cv.bounds)];
                if (![loggedC containsObject:cl2]) { [loggedC addObject:cl2]; PACCSizeLog(cl2); }
            }
        }
        PACSetCloneFrame(cl, fr);
        cl.clipsToBounds = CGRectEqualToRect(fr, f);
        UIView *bg = [cl viewWithTag:kPACCloneBgTag];
        if (bg) { if (!CGRectEqualToRect(bg.frame, cl.bounds)) bg.frame = cl.bounds; [cl sendSubviewToBack:bg]; }
        cl.layer.cornerRadius = kPACCell * 0.5;
        cl.layer.cornerCurve = kCACornerCurveContinuous;
        cl.userInteractionEnabled = !gEditModeActive;
        PACCBigConfigureClone(cl, kind, w, h, connHost);
        {
            NSString *sig = [NSString stringWithFormat:@"kind %d frame %@ super %@ alpha %.2f hidden %d host %d subviews %lu",
                             kind, NSStringFromCGRect(cl.frame), NSStringFromClass(cl.superview.class), cl.alpha, cl.hidden,
                             connHost != nil, (unsigned long)cl.subviews.count];
            if (![sig isEqualToString:objc_getAssociatedObject(cl, kPACCloneSigKey)]) {
                objc_setAssociatedObject(cl, kPACCloneSigKey, sig, OBJC_ASSOCIATION_COPY_NONATOMIC);
                PACCCrashLog([@"clone " stringByAppendingString:sig]);
            }
        }

        BOOL onPage = ((NSInteger)(a / PACPageDivisor()) == gCurrentPage) || gPACCRevealAll;
        CGFloat alpha = onPage ? 1.0 : 0.0;
        if (gPACCDismissing) alpha = cl.alpha;
        if (fabs(cl.alpha - alpha) > 0.01) {
            if (animated) [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ cl.alpha = alpha; } completion:nil];
            else cl.alpha = alpha;
        }
        if (onPage) {
            UIView *lg = [cl viewWithTag:190002];
            if (lg && ![objc_getAssociatedObject(lg, "pac.lgvis") boolValue]) {
                objc_setAssociatedObject(lg, "pac.lgvis", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                for (NSString *sn in @[@"lgInvalidateFilterContents", @"updateSpecular"])
                    if ([lg respondsToSelector:NSSelectorFromString(sn)]) ((void (*)(id, SEL))objc_msgSend)(lg, NSSelectorFromString(sn));
                [lg setNeedsLayout];
            }
        } else {
            UIView *lg = [cl viewWithTag:190002];
            if (lg) objc_setAssociatedObject(lg, "pac.lgvis", @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        if (gEditModeActive && onPage) {
            CGRect raw = PACCloneBigFrame(d, f);
            raw = PACCSubRect(cv, sub, raw);
            CGRect vis = [cv convertRect:raw toView:ov.view];
            UIView *border = objc_getAssociatedObject(cl, kPACBorderKey);
            if (!border) {
                border = PACMakeBorder();
                objc_setAssociatedObject(cl, kPACBorderKey, border, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (border.superview != ov.view) [ov.view addSubview:border];
            border.frame = CGRectInset(vis, -PACBorderInset(), -PACBorderInset());
            border.layer.cornerRadius = kPACCell * 0.5 + PACBorderInset();
            border.hidden = NO;
            UIButton *rm = objc_getAssociatedObject(cl, kPACRemoveKey);
            if (!rm) {
                rm = PACMakeRemoveButton([@"clone:" stringByAppendingString:cid]);
                id proxy = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"PACEditProxy"), NSSelectorFromString(@"shared"));
                [rm addTarget:proxy action:NSSelectorFromString(@"removeTap:") forControlEvents:UIControlEventTouchUpInside];
                objc_setAssociatedObject(cl, kPACRemoveKey, rm, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (rm.superview != ov.view) [ov.view addSubview:rm];
            rm.frame = CGRectMake(vis.origin.x - 8.0, vis.origin.y - 8.0, 30.0, 30.0);
            rm.hidden = NO;
            UIButton *rz = objc_getAssociatedObject(cl, kPACResizeKey);
            if (!rz) {
                rz = PACMakeResizeButton([@"clone:" stringByAppendingString:cid]);
                id proxy2 = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"PACEditProxy"), NSSelectorFromString(@"shared"));
                UIPanGestureRecognizer *rp = [[UIPanGestureRecognizer alloc] initWithTarget:proxy2 action:NSSelectorFromString(@"clonePan:")];
                rp.maximumNumberOfTouches = 1;
                rp.cancelsTouchesInView = YES;
                [rz addGestureRecognizer:rp];
                objc_setAssociatedObject(cl, kPACResizeKey, rz, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (rz.superview != ov.view) [ov.view addSubview:rz];
            rz.frame = CGRectMake(CGRectGetMaxX(vis) - 42.0 + 2.0, CGRectGetMaxY(vis) - 42.0 + 2.0, 42.0, 42.0);
            rz.hidden = NO;
        } else {
            PACRemoveCloneChrome(cl);
        }
    }
    if (gEditModeActive) PACCloneChromeToFront(ov);
    } @catch (NSException *e) {
        PACLog(@"clones: %@", e);
    }
    busy = NO;
}

static BOOL PACFirstFreeCell(NSDictionary<NSString *, NSValue *> *occupied, NSUInteger w, NSUInteger h,
                             NSUInteger maxRow, NSUInteger *outCol, NSUInteger *outRow) {
    if (w == 0 || h == 0 || w > kPACCols || h > kPACRows) return NO;
    NSUInteger maxC = kPACCols - w;
    for (NSUInteger r = 0; r <= maxRow; r++) {
        for (NSUInteger c = 0; c <= maxC; c++) {
            PACRect t = {c, r, w, h};
            BOOL ok = YES;
            for (NSValue *v in occupied.allValues) {
                PACRect o = {};
                [v getValue:&o];
                if (PACRectsOverlap(t, o)) { ok = NO; break; }
            }
            if (ok) { *outCol = c; *outRow = r; return YES; }
        }
    }
    return NO;
}

static BOOL PACFindSlot(NSString *mid, NSUInteger w, NSUInteger h, UIViewController *ov,
                        NSUInteger *outCol, NSUInteger *outAbs, NSUInteger *outPage) {
    PACRefreshGridConstants();
    PACEnsureStore();
    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSString *, NSValue *> *> *pages = [NSMutableDictionary dictionary];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *other = PACMid(m);
        if (!other.length || [other isEqualToString:mid]) continue;
        if (PACConnHiddenFor(other)) continue;
        PACEnsureBaseSize(m, ov);
        NSArray<NSNumber *> *o = PACGetOrigin(other);
        if (o.count < 2) continue;
        NSUInteger c = o[0].unsignedIntegerValue;
        NSUInteger a = o[1].unsignedIntegerValue;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(other, &ow, &oh);
        PACRect pr = {c, a % kPACStride, ow, oh};
        NSNumber *pn = @(a / kPACStride);
        NSMutableDictionary *map = pages[pn];
        if (!map) { map = [NSMutableDictionary dictionary]; pages[pn] = map; }
        map[other] = [NSValue value:&pr withObjCType:@encode(PACRect)];
    }
    PACEnsureClones();
    for (NSDictionary *cd in gPACClones) {
        NSUInteger a = [cd[@"a"] unsignedIntegerValue];
        PACRect pr = {[cd[@"c"] unsignedIntegerValue], a % kPACStride, [cd[@"w"] unsignedIntegerValue], [cd[@"h"] unsignedIntegerValue]};
        NSNumber *pn = @(a / kPACStride);
        NSMutableDictionary *map = pages[pn];
        if (!map) { map = [NSMutableDictionary dictionary]; pages[pn] = map; }
        map[[@"clone:" stringByAppendingString:cd[@"id"]]] = [NSValue value:&pr withObjCType:@encode(PACRect)];
    }

    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithObject:@0];
    for (NSUInteger p = PACBasePageCount(); p < PACBasePageCount() + gPACUserPages; p++) [order addObject:@(p)];
    NSInteger cur = gCurrentPage;
    if (cur > 0 && PACIsUserPage((NSUInteger)cur)) {
        [order removeObject:@(cur)];
        [order insertObject:@(cur) atIndex:0];
    }

    NSUInteger cap = PACVisibleRowCap(ov);
    {
        NSMutableString *dbg = [NSMutableString stringWithFormat:@"find slot %@ %lux%lu res %@ stride %lu rows %lu cap %lu cur %ld base.y %.1f overlayH %.1f |",
            mid, (unsigned long)w, (unsigned long)h, PACResKey(), (unsigned long)kPACStride, (unsigned long)kPACRows, (unsigned long)cap,
            (long)gCurrentPage, PACGridBase(ov).y, CGRectGetHeight(ov.view.bounds)];
        for (NSNumber *pn in order) {
            NSDictionary *pm = pages[pn];
            [dbg appendFormat:@" p%@:", pn];
            for (NSString *k in pm) {
                PACRect q = {}; [pm[k] getValue:&q];
                [dbg appendFormat:@" %@(%lu,%lu,%lux%lu)", [k componentsSeparatedByString:@"."].lastObject, (unsigned long)q.c, (unsigned long)q.r, (unsigned long)q.w, (unsigned long)q.h];
            }
        }
        PACCSizeLog(dbg);
    }
    for (NSNumber *pn in order) {
        NSUInteger p = pn.unsignedIntegerValue;
        NSUInteger maxRow = (cap + 1 >= h) ? cap + 1 - h : 0;
        if (kPACRows >= h) maxRow = MIN(maxRow, kPACRows - h);
        NSUInteger oc = 0, orr = 0;
        if (PACFirstFreeCell(pages[pn] ?: @{}, w, h, maxRow, &oc, &orr)) {
            PACCSizeLog([NSString stringWithFormat:@"find slot -> page %lu col %lu row %lu (maxRow %lu)", (unsigned long)p, (unsigned long)oc, (unsigned long)orr, (unsigned long)maxRow]);
            if (outCol) *outCol = oc;
            if (outAbs) *outAbs = p * kPACStride + orr;
            if (outPage) *outPage = p;
            return YES;
        }
    }
    return NO;
}

static BOOL PACPlaceNewModule(NSString *mid, NSUInteger w, NSUInteger h, UIViewController *ov, NSUInteger *outPage) {
    NSUInteger oc = 0, oa = 0;
    if (!PACFindSlot(mid, w, h, ov, &oc, &oa, outPage)) return NO;
    PACSetOrigin(mid, @[@(oc), @(oa)]);
    PACInvalidateOtherOrientationOriginForModule(mid);
    return YES;
}

static void PACShowToast(UIViewController *ov, NSString *text) {
    if (!ov.view || !text.length) return;
    [[ov.view viewWithTag:kPACToastTag] removeFromSuperview];

    UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
    pill.tag = kPACToastTag;
    pill.userInteractionEnabled = NO;
    pill.layer.cornerRadius = 20.0;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.masksToBounds = YES;

    UILabel *label = [UILabel new];
    label.text = text;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    label.numberOfLines = 2;
    label.textAlignment = NSTextAlignmentCenter;
    CGFloat maxW = CGRectGetWidth(ov.view.bounds) - 64.0;
    CGSize fit = [label sizeThatFits:CGSizeMake(maxW - 32.0, 80.0)];
    CGFloat w = MIN(maxW, fit.width + 32.0), h = fit.height + 20.0;
    pill.bounds = CGRectMake(0, 0, w, h);
    label.frame = CGRectMake(16.0, 10.0, w - 32.0, fit.height);
    [pill.contentView addSubview:label];

    CGFloat safeBottom = ov.view.safeAreaInsets.bottom;
    if (safeBottom < 1.0) safeBottom = 20.0;
    pill.center = CGPointMake(CGRectGetMidX(ov.view.bounds), CGRectGetHeight(ov.view.bounds) - safeBottom - 104.0);
    pill.alpha = 0.0;
    pill.transform = CGAffineTransformMakeScale(0.8, 0.8);
    [ov.view addSubview:pill];

    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.62 initialSpringVelocity:0.6 options:0 animations:^{
        pill.alpha = 1.0;
        pill.transform = CGAffineTransformIdentity;
    } completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.25 animations:^{ pill.alpha = 0.0; } completion:^(BOOL f) { [pill removeFromSuperview]; }];
    });
}

static UIButton *PACMakeAddButton(void) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = kPACAddTag;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.masksToBounds = YES;

    b.backgroundColor = UIColor.clearColor;

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"plus.circle.fill" withConfiguration:cfg]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.userInteractionEnabled = NO;

    UILabel *label = [UILabel new];
    label.text = @"Add a Control";
    label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightBold];
    label.textColor = UIColor.whiteColor;
    label.userInteractionEnabled = NO;

    CGSize textSize = [label sizeThatFits:CGSizeMake(300, 30)];
    CGFloat height = 36.0, iconSide = 18.0, gap = 7.0, padX = 16.0;
    CGFloat width = padX + iconSide + gap + textSize.width + padX;
    b.bounds = CGRectMake(0, 0, width, height);
    b.layer.cornerRadius = height * 0.5;
    icon.frame = CGRectMake(padX, (height - iconSide) * 0.5, iconSide, iconSide);
    label.frame = CGRectMake(padX + iconSide + gap, 0, textSize.width, height);
    [b addSubview:icon];
    [b addSubview:label];
    return b;
}

static UIButton *PACMakeRoundButton(NSString *symbol, CGFloat side, CGFloat pointSize, NSInteger tag) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    b.bounds = CGRectMake(0, 0, side, side);
    b.layer.cornerRadius = side * 0.5;
    b.layer.masksToBounds = YES;

    b.backgroundColor = UIColor.clearColor;

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeCenter;
    icon.frame = b.bounds;
    icon.userInteractionEnabled = NO;
    [b addSubview:icon];
    return b;
}

static void PACPositionPageAddButton(UIViewController *ov) {
    UIView *ind = [ov.view viewWithTag:kPageIndicatorTag];
    UIView *plus = [ov.view viewWithTag:kPACPageAddTag];
    if (!ind || !plus) return;
    plus.center = CGPointMake(CGRectGetMidX(ind.frame), CGRectGetMaxY(ind.frame) + 22.0);
}

static NSTimer *gPACPageWatch = nil;
static NSInteger gPACLastPage = 0;

static __weak UIView *gPACMaskedCV = nil;

static void PACStopPageWatch(void) {
    [gPACPageWatch invalidate];
    gPACPageWatch = nil;
    if (gPACMaskedCV) {
        gPACMaskedCV.layer.mask = nil;
        gPACMaskedCV = nil;
    }
}

static void PACClipEditViewport(UIViewController *ov) {
    UIViewController *col = ModuleCollection(ov);
    UIView *cv = col.view;
    if (!cv || !gPACGridHave || PACIsLandscape() || CGRectIsEmpty(cv.bounds)) return;
    CGFloat top = gPACGridBY - 34.0;
    CGRect want = CGRectMake(-2000.0, top, 4000.0 + cv.bounds.size.width, 4000.0);
    CALayer *mk = cv.layer.mask;
    if (!mk) {
        mk = [CALayer layer];
        mk.backgroundColor = UIColor.blackColor.CGColor;
        cv.layer.mask = mk;
    }
    if (!CGRectEqualToRect(mk.frame, want)) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        mk.frame = want;
        [CATransaction commit];
    }
    gPACMaskedCV = cv;
}

#pragma mark Picker

@interface PACAddPicker : UIView
@property (nonatomic, copy) void (^onPick)(NSString *mid);
@property (nonatomic, copy) void (^onClose)(void);
- (instancetype)initWithFrame:(CGRect)frame items:(NSArray<NSDictionary *> *)items;
- (void)presentAnimated;
- (void)dismissAnimated:(void (^)(void))completion;
@end

@implementation PACAddPicker {
    NSArray<NSDictionary *> *_items;
    UIView *_dim;
    UIVisualEffectView *_sheet;
    UIScrollView *_scroll;
    UITextField *_search;
    UIView *_grabber;
    UIView *_searchBox;
    CGFloat _sheetH;
    NSString *_filter;
    CGFloat _lastBuildW;
}

static NSString *PACPickerSection(NSString *mid, NSString *name) {
    NSString *k = [[mid stringByAppendingString:name] lowercaseString];
    NSArray *conn = @[@"wifi", @"wi-fi", @"bluetooth", @"airplane", @"cellular", @"hotspot", @"airdrop", @"vpn", @"connectivity"];
    for (NSString *t in conn) if ([k containsString:t]) return @"Connectivity";
    NSArray *clock = @[@"timer", @"alarm", @"stopwatch", @"clock"];
    for (NSString *t in clock) if ([k containsString:t]) return @"Clock";
    NSArray *cap = @[@"camera", @"magnif", @"scan", @"qr", @"flashlight", @"torch"];
    for (NSString *t in cap) if ([k containsString:t]) return @"Capture";
    NSArray *media = @[@"nowplaying", @"music", @"volume", @"brightness", @"media", @"hearing", @"sound", @"airplay"];
    for (NSString *t in media) if ([k containsString:t]) return @"Media & Display";
    return @"Other";
}

static NSString *PACPickerSymbol(NSString *mid, NSString *name) {
    NSString *k = [[mid stringByAppendingString:name] lowercaseString];
    NSArray *map = @[
        @[@"airplane", @"airplane"], @[@"hotspot", @"personalhotspot"], @[@"airdrop", @"airdrop"],
        @[@"cellular", @"cellularbars"], @[@"bluetooth", @"bluetooth"], @[@"wifi", @"wifi"], @[@"wi-fi", @"wifi"],
        @[@"vpn", @"network"], @[@"connectivity", @"antenna.radiowaves.left.and.right"],
        @[@"camera", @"camera.fill"], @[@"magnif", @"plus.magnifyingglass"], @[@"scan", @"qrcode.viewfinder"], @[@"qr", @"qrcode.viewfinder"],
        @[@"flashlight", @"flashlight.off.fill"], @[@"torch", @"flashlight.off.fill"],
        @[@"stopwatch", @"stopwatch.fill"], @[@"timer", @"timer"], @[@"alarm", @"alarm.fill"],
        @[@"nowplaying", @"play.fill"], @[@"music", @"music.note"], @[@"volume", @"speaker.wave.2.fill"],
        @[@"brightness", @"sun.max.fill"], @[@"focus", @"moon.fill"], @[@"orientation", @"lock.rotation"], @[@"rotation", @"lock.rotation"],
        @[@"mirror", @"rectangle.on.rectangle"], @[@"calculator", @"plus.forwardslash.minus"], @[@"hearing", @"ear"],
        @[@"silent", @"bell.slash.fill"], @[@"mute", @"bell.slash.fill"], @[@"lowpower", @"battery.50"], @[@"power", @"battery.50"],
        @[@"notes", @"note.text"], @[@"wallet", @"wallet.pass.fill"], @[@"home", @"homekit"], @[@"darkmode", @"circle.lefthalf.filled"],
        @[@"voice", @"mic.fill"], @[@"record", @"record.circle"], @[@"accessib", @"accessibility"], @[@"textsize", @"textformat.size"]
    ];
    for (NSArray *p in map) if ([k containsString:p[0]]) return p[1];
    return @"square.grid.2x2.fill";
}

- (instancetype)initWithFrame:(CGRect)frame items:(NSArray<NSDictionary *> *)items {
    if ((self = [super initWithFrame:frame])) {
        _items = items;
        _filter = @"";
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        _dim = [[UIView alloc] initWithFrame:self.bounds];
        _dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
        _dim.alpha = 0.0;
        _dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closeTapped)]];
        [self addSubview:_dim];

        _sheet = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
        _sheet.layer.cornerRadius = 38.0;
        _sheet.layer.cornerCurve = kCACornerCurveContinuous;
        _sheet.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
        _sheet.layer.masksToBounds = YES;
        [self addSubview:_sheet];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
        [_sheet addGestureRecognizer:pan];

        _grabber = [UIView new];
        _grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
        _grabber.layer.cornerRadius = 2.5;
        [_sheet.contentView addSubview:_grabber];

        _searchBox = [UIView new];
        _searchBox.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        _searchBox.layer.cornerRadius = 14.0;
        _searchBox.layer.cornerCurve = kCACornerCurveContinuous;
        [_sheet.contentView addSubview:_searchBox];

        _search = [UITextField new];
        _search.textColor = UIColor.whiteColor;
        _search.font = [UIFont systemFontOfSize:19 weight:UIFontWeightRegular];
        _search.textAlignment = NSTextAlignmentCenter;
        _search.returnKeyType = UIReturnKeySearch;
        _search.autocorrectionType = UITextAutocorrectionTypeNo;
        _search.clearButtonMode = UITextFieldViewModeNever;
        _search.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"Search Controls"
            attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.6]}];
        UIImageView *mag = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium]]];
        mag.tintColor = [UIColor colorWithWhite:1.0 alpha:0.6];
        mag.contentMode = UIViewContentModeCenter;
        mag.frame = CGRectMake(0, 0, 30, 24);
        _search.leftView = mag;
        _search.leftViewMode = UITextFieldViewModeUnlessEditing;
        [_search addTarget:self action:@selector(searchChanged) forControlEvents:UIControlEventEditingChanged];
        [_search addTarget:self action:@selector(endEdit) forControlEvents:UIControlEventEditingDidEndOnExit];
        [_searchBox addSubview:_search];

        _scroll = [UIScrollView new];
        _scroll.alwaysBounceVertical = YES;
        _scroll.showsVerticalScrollIndicator = NO;
        _scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
        [_sheet.contentView addSubview:_scroll];
    }
    return self;
}

- (void)endEdit { [_search resignFirstResponder]; }

- (void)searchChanged {
    _filter = [_search.text lowercaseString] ?: @"";
    [self rebuild];
}

- (void)panned:(UIPanGestureRecognizer *)g {
    CGFloat ty = MAX(0.0, [g translationInView:self].y);
    if (g.state == UIGestureRecognizerStateChanged) {
        _sheet.transform = CGAffineTransformMakeTranslation(0, ty);
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        if (ty > 120.0 || [g velocityInView:self].y > 900.0) {
            [self closeTapped];
        } else {
            [UIView animateWithDuration:0.3 animations:^{ self->_sheet.transform = CGAffineTransformIdentity; }];
        }
    }
}

- (void)rebuild {
    for (UIView *v in [_scroll.subviews copy]) [v removeFromSuperview];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat pad = 24.0, tile = 54.0, labelH = 34.0;
    CGFloat avail = w - pad * 2.0;
    NSInteger cols = MAX(3, (NSInteger)floor((avail + 10.0) / (tile + 28.0)));
    CGFloat colW = avail / (CGFloat)cols;

    NSMutableArray<NSString *> *order = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (NSDictionary *it in _items) {
        NSString *name = it[@"name"] ?: @"";
        if (_filter.length && ![[name lowercaseString] containsString:_filter]) continue;
        NSString *sec = PACPickerSection(it[@"mid"], name);
        if (!groups[sec]) { groups[sec] = [NSMutableArray array]; [order addObject:sec]; }
        [groups[sec] addObject:it];
    }
    [order sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if ([a isEqualToString:@"Other"]) return NSOrderedDescending;
        if ([b isEqualToString:@"Other"]) return NSOrderedAscending;
        return [a compare:b];
    }];

    CGFloat y = 14.0;
    if (!order.count) {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(pad, 40, avail, 24)];
        empty.text = _items.count ? @"No Results" : @"All controls are already added";
        empty.textColor = [UIColor colorWithWhite:1.0 alpha:0.6];
        empty.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
        empty.textAlignment = NSTextAlignmentCenter;
        [_scroll addSubview:empty];
        y = 100.0;
    }
    NSDictionary *tints = @{@"Capture": [UIColor colorWithRed:0.04 green:0.52 blue:1.0 alpha:1.0],
                            @"Clock": [UIColor colorWithWhite:0.12 alpha:1.0],
                            @"Connectivity": [UIColor colorWithRed:0.20 green:0.78 blue:0.35 alpha:1.0],
                            @"Media & Display": [UIColor colorWithRed:1.0 green:0.27 blue:0.35 alpha:1.0],
                            @"Other": [UIColor colorWithWhite:0.45 alpha:1.0]};
    NSDictionary *secSym = @{@"Capture": @"camera.fill", @"Clock": @"clock.fill", @"Connectivity": @"antenna.radiowaves.left.and.right",
                             @"Media & Display": @"play.rectangle.fill", @"Other": @"square.grid.2x2.fill"};
    BOOL first = YES;
    for (NSString *sec in order) {
        if (!first) {
            UIView *line = [[UIView alloc] initWithFrame:CGRectMake(pad, y, avail, 1.0 / UIScreen.mainScreen.scale)];
            line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
            [_scroll addSubview:line];
            y += 22.0;
        }
        first = NO;
        UIView *badge = [[UIView alloc] initWithFrame:CGRectMake(pad, y, 34, 34)];
        badge.backgroundColor = tints[sec];
        badge.layer.cornerRadius = 8.0;
        badge.layer.cornerCurve = kCACornerCurveContinuous;
        UIImageView *bi = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:secSym[sec]
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold]]];
        bi.tintColor = UIColor.whiteColor;
        bi.contentMode = UIViewContentModeCenter;
        bi.frame = badge.bounds;
        [badge addSubview:bi];
        [_scroll addSubview:badge];
        UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(pad + 44, y, avail - 44, 34)];
        t.text = sec;
        t.textColor = UIColor.whiteColor;
        t.font = [UIFont systemFontOfSize:22 weight:UIFontWeightSemibold];
        [_scroll addSubview:t];
        y += 34.0 + 22.0;

        NSArray *list = groups[sec];
        NSInteger i = 0;
        for (NSDictionary *it in list) {
            NSInteger r = i / cols, c = i % cols;
            CGFloat cx = pad + colW * (CGFloat)c + colW * 0.5;
            CGFloat top = y + (CGFloat)r * (tile + labelH + 18.0);
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
            btn.frame = CGRectMake(cx - tile * 0.5, top, tile, tile);
            btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
            btn.layer.cornerRadius = tile * 0.5;
            btn.tintColor = UIColor.whiteColor;
            [btn setImage:[UIImage systemImageNamed:PACPickerSymbol(it[@"mid"], it[@"name"])
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:23 weight:UIImageSymbolWeightMedium]]
                 forState:UIControlStateNormal];
            btn.accessibilityLabel = it[@"name"];
            objc_setAssociatedObject(btn, "pacMid", it[@"mid"], OBJC_ASSOCIATION_COPY_NONATOMIC);
            [btn addTarget:self action:@selector(itemTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_scroll addSubview:btn];

            UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(cx - colW * 0.5 + 2, top + tile + 6, colW - 4, labelH)];
            l.text = it[@"name"];
            l.numberOfLines = 2;
            l.textAlignment = NSTextAlignmentCenter;
            l.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
            l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
            l.adjustsFontSizeToFitWidth = YES;
            l.minimumScaleFactor = 0.8;
            [_scroll addSubview:l];
            i++;
        }
        NSInteger rows = (i + cols - 1) / cols;
        y += (CGFloat)rows * (tile + labelH + 18.0) + 6.0;
    }
    CGFloat safeBottom = MAX(self.safeAreaInsets.bottom, 12.0);
    _scroll.contentSize = CGSizeMake(w, y + safeBottom + 20.0);
}

- (void)itemTapped:(UIButton *)b {
    NSString *mid = objc_getAssociatedObject(b, "pacMid");
    if (self.onPick && mid.length) self.onPick(mid);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds), H = CGRectGetHeight(self.bounds);
    _sheetH = H * 0.82;
    CGAffineTransform keep = _sheet.transform;
    _sheet.transform = CGAffineTransformIdentity;
    _sheet.frame = CGRectMake(0, H - _sheetH, w, _sheetH);
    _sheet.transform = keep;
    _grabber.frame = CGRectMake(w * 0.5 - 18, 11, 36, 5);
    _searchBox.frame = CGRectMake(24, 34, w - 48, 52);
    _search.frame = CGRectInset(_searchBox.bounds, 10, 0);
    _scroll.frame = CGRectMake(0, 96, w, _sheetH - 96);
    if (fabs(_scroll.frame.size.width - _lastBuildW) > 0.5 || !_scroll.subviews.count) {
        _lastBuildW = _scroll.frame.size.width;
        [self rebuild];
    }
}

- (void)presentAnimated {
    [self layoutIfNeeded];
    _sheet.transform = CGAffineTransformMakeTranslation(0, _sheetH + 20.0);
    [UIView animateWithDuration:0.7 delay:0.0 usingSpringWithDamping:0.82 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self->_sheet.transform = CGAffineTransformIdentity;
        self->_dim.alpha = 1.0;
    } completion:nil];
}

- (void)dismissAnimated:(void (^)(void))completion {
    [_search resignFirstResponder];
    [UIView animateWithDuration:0.28 delay:0.0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self->_sheet.transform = CGAffineTransformMakeTranslation(0, self->_sheetH + 20.0);
        self->_dim.alpha = 0.0;
    } completion:^(BOOL finished) {
        if (completion) completion();
    }];
}

- (void)closeTapped { if (self.onClose) self.onClose(); }

@end

#pragma mark - Pages added by the user

extern "C" NSUInteger PACCUserPageCount(void) {
    PACEnsureUserPages();
    return gPACUserPages;
}

extern "C" NSInteger PACCModulePageForIdentifier(NSString *mid) {
    if (!mid.length) return 0;
    PACRefreshGridConstants();
    if (PACIsLandscape()) {
        // 0.8.160: in landscape there is no landscape origin to read (PACGetOrigin looks for "L|<mid>"), so every module counted as page 0
        // and the modules of the new pages were hidden. The page is the one the user chose in portrait.
        NSArray<NSNumber *> *po = gEditOrigins[[@"P|" stringByAppendingString:mid]] ?: gEditOrigins[mid];
        if (po.count < 2) return 0;
        return (NSInteger)(po[1].unsignedIntegerValue / PACPageDivisor());
    }
    NSArray<NSNumber *> *o = PACGetOrigin(mid);
    if (o.count < 2) return 0;
    return (NSInteger)(o[1].unsignedIntegerValue / kPACStride);
}

@interface PACEditShield : UIView
@end

@implementation PACEditShield
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled) return nil;
    return self;
}
@end

@interface PACLiveGlassProxyView : UIView
@end

@implementation PACLiveGlassProxyView
+ (Class)layerClass {
    return kClsCABackdropLayer ?: [CALayer class];
}
@end

static UIImage *PACSnapshotContentOnly(UIView *src, BOOL liquidassActive) {
    CGSize sz = src.bounds.size;
    if (sz.width < 1 || sz.height < 1) return nil;

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz];

    if (!liquidassActive) {
        return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [src drawViewHierarchyInRect:CGRectMake(0, 0, sz.width, sz.height)
                     afterScreenUpdates:NO];
        }];
    }

    NSMutableArray<UIView *> *hidden = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:src.subviews];
    while (queue.count) {
        UIView *v = queue.lastObject;
        [queue removeLastObject];
        BOOL isMaterial = (kClsCABackdropLayer && [v.layer isKindOfClass:kClsCABackdropLayer]);
        if (!isMaterial) {
            NSString *cls = NSStringFromClass(v.class);
            isMaterial = [cls containsString:@"MTMaterial"] ||
                         [cls containsString:@"MaterialView"] ||
                         [cls containsString:@"Backdrop"] ||
                         [v isKindOfClass:UIVisualEffectView.class];
        }
        if (isMaterial) {
            if (!v.hidden && v.alpha > 0.01) {
                v.hidden = YES;
                [hidden addObject:v];
            }
        } else {
            if (v.subviews.count) [queue addObjectsFromArray:v.subviews];
        }
    }

    UIColor *savedBg = src.backgroundColor;
    src.backgroundColor = UIColor.clearColor;

    UIImage *result = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [src drawViewHierarchyInRect:CGRectMake(0, 0, sz.width, sz.height)
                 afterScreenUpdates:YES];
    }];

    for (UIView *v in hidden) v.hidden = NO;
    src.backgroundColor = savedBg;
    return result;
}

static NSArray<UIView *> *PACOrphanChrome(UIViewController *ov) {
    NSMutableSet<NSValue *> *owned = [NSMutableSet set];
    const void *ks[3] = {kPACBorderKey, kPACRemoveKey, kPACResizeKey};
    for (UIViewController *m in ModuleControllers(ov)) {
        for (int i = 0; i < 3; i++) {
            UIView *c = objc_getAssociatedObject(m.view, ks[i]);
            if (c) [owned addObject:[NSValue valueWithNonretainedObject:c]];
        }
    }
    for (UIView *sv in ModuleCollection(ov).view.subviews) {
        if (sv.tag != kPACCloneTag) continue;
        for (int i = 0; i < 3; i++) {
            UIView *c = objc_getAssociatedObject(sv, ks[i]);
            if (c) [owned addObject:[NSValue valueWithNonretainedObject:c]];
        }
    }
    NSMutableArray<UIView *> *orphans = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:ov.view];
    NSUInteger visited = 0;
    while (queue.count && visited < 600) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0]; visited++;
        for (UIView *sv in v.subviews) {
            BOOL chrome = (sv.tag == kPACRemoveTag || sv.tag == kPACResizeTag || [sv isKindOfClass:PACGlassBorderView.class]);
            if (chrome && ![owned containsObject:[NSValue valueWithNonretainedObject:sv]]) { [orphans addObject:sv]; continue; }
            if (!chrome) [queue addObject:sv];
        }
    }
    return orphans;
}

static void PACUpdateSlots(UIViewController *ov) {
    if (!ov || !ov.view) return;
    NSMutableArray<UIView *> *have = [NSMutableArray array];
    for (UIView *sv in ov.view.subviews) if (sv.tag == kPACSlotTag) [have addObject:sv];
    NSInteger cp = MAX((NSInteger)0, gCurrentPage);
    BOOL canHold = gEditModeActive && (cp == 0 || PACIsUserPage((NSUInteger)cp));
    if (!canHold) { for (UIView *v in have) [v removeFromSuperview]; return; }

    PACRefreshGridConstants();
    PACEnsureStore();
    NSMutableArray<NSValue *> *occ = [NSMutableArray array];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        NSArray<NSNumber *> *o = PACGetOrigin(mid);
        if (o.count < 2) continue;
        NSUInteger a = o[1].unsignedIntegerValue;
        if ((NSInteger)(a / kPACStride) != cp) continue;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(mid, &ow, &oh);
        PACRect pr = {o[0].unsignedIntegerValue, a % kPACStride, ow, oh};
        [occ addObject:[NSValue value:&pr withObjCType:@encode(PACRect)]];
    }
    PACEnsureClones();
    for (NSDictionary *cd in gPACClones) {
        NSUInteger a = [cd[@"a"] unsignedIntegerValue];
        if ((NSInteger)(a / kPACStride) != cp) continue;
        PACRect pr = {[cd[@"c"] unsignedIntegerValue], a % kPACStride, [cd[@"w"] unsignedIntegerValue], [cd[@"h"] unsignedIntegerValue]};
        [occ addObject:[NSValue value:&pr withObjCType:@encode(PACRect)]];
    }
    CGPoint base = PACGridBase(ov);
    NSUInteger maxRow = PACVisibleRowCap(ov);
    NSUInteger used = 0;
    for (NSUInteger r = 0; r <= maxRow; r++) {
        for (NSUInteger c = 0; c < kPACCols; c++) {
            PACRect t = {c, r, 1, 1};
            BOOL free = YES;
            for (NSValue *v in occ) { PACRect o = {}; [v getValue:&o]; if (PACRectsOverlap(t, o)) { free = NO; break; } }
            if (!free) continue;
            UIView *slot = used < have.count ? have[used] : nil;
            used++;
            if (!slot) {
                slot = [UIView new];
                slot.tag = kPACSlotTag;
                slot.userInteractionEnabled = NO;
                slot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
                slot.layer.borderWidth = 0.5;
                slot.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
                slot.layer.cornerCurve = kCACornerCurveContinuous;
                [ov.view addSubview:slot];
                have = [have arrayByAddingObject:slot].mutableCopy;
            }
            slot.frame = CGRectMake(base.x + (CGFloat)c * kPACStep * PACSS(), base.y + (CGFloat)r * kPACStep * PACSS(), kPACCell * PACSS(), kPACCell * PACSS());
            slot.layer.cornerRadius = kPACCell * PACSS() * 0.5;
            slot.hidden = NO;
        }
    }
    for (NSUInteger i = used; i < have.count; i++) [have[i] removeFromSuperview];
}

static void PACBringChromeToFront(UIViewController *ov) {
    if (!ov || !ov.view) return;
    PACUpdateSlots(ov);
    if (gEditModeActive) for (UIView *o in PACOrphanChrome(ov)) [o removeFromSuperview];
    UIView *shield = [ov.view viewWithTag:kPACShieldTag];
    if (shield) [ov.view bringSubviewToFront:shield];
    for (UIViewController *m in ModuleControllers(ov)) {
        UIButton *rm = objc_getAssociatedObject(m.view, kPACRemoveKey);
        UIButton *rz = objc_getAssociatedObject(m.view, kPACResizeKey);
        if (rm) [ov.view bringSubviewToFront:rm];
        if (rz) [ov.view bringSubviewToFront:rz];
        UIView *pr = objc_getAssociatedObject(m.view, kPACPresKey);
        if (pr) [ov.view bringSubviewToFront:pr];
    }
    PACCloneChromeToFront(ov);
    UIView *rp = [ov.view viewWithTag:kPACResetTag];
    if (rp) [ov.view bringSubviewToFront:rp];
    { UIView *pacI = [ov.view viewWithTag:kPageIndicatorTag]; if (pacI && gEditModeActive) [ov.view bringSubviewToFront:pacI];
      UIView *pacG = [ov.view viewWithTag:kPACPageAddTag]; if (pacG) [ov.view bringSubviewToFront:pacG];
      UIView *pacL = [ov.view viewWithTag:kPACLayersTag]; if (pacL) [ov.view bringSubviewToFront:pacL];
      UIView *pacA = [ov.view viewWithTag:kPACAddTag]; if (pacA) [ov.view bringSubviewToFront:pacA];
      UIView *pacP = [ov.view viewWithTag:kPACPickerTag]; if (pacP) [ov.view bringSubviewToFront:pacP]; }
}

static UIView *PACModuleMoverView(UIViewController *m, UIViewController *col) {
    UIView *v = m.view;
    if (!v) return nil;
    UIView *stop = col.view;
    if (!stop) return v;
    UIView *cur = v;
    while (cur.superview && cur.superview != stop) cur = cur.superview;
    return cur.superview == stop ? cur : v;
}

static NSDictionary<NSString *, NSValue *> *PACCaptureModuleFrames(UIViewController *ov, NSString *excludeMid) {
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionary];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length || [mid isEqualToString:excludeMid]) continue;
        CGRect f = PACVisibleFrame(m, ov);
        if (CGRectIsEmpty(f)) continue;
        frames[mid] = [NSValue valueWithCGRect:f];
    }
    return frames;
}

static BOOL PACSlideModules(UIViewController *ov, NSDictionary<NSString *, NSValue *> *oldFrames) {
    if (!ov || !oldFrames.count || !PACAnimationsAllowed()) return NO;
    UIViewController *col = ModuleCollection(ov);
    PACAnimSpec sp = PACResizeSpec();
    BOOL started = NO;
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        NSValue *oldValue = mid.length ? oldFrames[mid] : nil;
        if (!oldValue) continue;
        CGRect oldF = oldValue.CGRectValue;
        CGRect newF = PACVisibleFrame(m, ov);
        if (CGRectIsEmpty(newF)) continue;
        CGFloat dx = oldF.origin.x - newF.origin.x;
        CGFloat dy = oldF.origin.y - newF.origin.y;
        if (hypot(dx, dy) < 0.5) continue;

        UIView *mover = PACModuleMoverView(m, col);
        if (!mover) continue;
        if ([mover.layer animationForKey:@"position"]) continue;

        CABasicAnimation *running = (CABasicAnimation *)[mover.layer animationForKey:@"pac.slide"];
        if (running && [running.fromValue isKindOfClass:NSValue.class]) {
            CGPoint rf = [running.fromValue CGPointValue];
            if (hypot(rf.x - dx, rf.y - dy) < 0.5) continue;
        }

        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position"];
        slide.additive = YES;
        slide.fromValue = [NSValue valueWithCGPoint:CGPointMake(dx, dy)];
        slide.toValue = [NSValue valueWithCGPoint:CGPointZero];
        slide.duration = sp.duration;
        slide.timingFunction = PACResizeTiming(sp);
        [mover.layer addAnimation:slide forKey:@"pac.slide"];
        started = YES;
    }
    return started;
}

static void PACAnimateChromeRefreshExcluding(UIViewController *ov, NSString *excludeMid) {
    if (!ov || !ov.view || !gEditModeActive) return;
    PACAnimSpec sp = PACResizeSpec();
    UIViewPropertyAnimator *anim = PACBezierAnimator(sp.duration, sp.c1x, sp.c1y, sp.c2x, sp.c2y);
    [anim addAnimations:^{
        for (UIViewController *m in ModuleControllers(ov)) {
            if (excludeMid.length && [PACMid(m) isEqualToString:excludeMid]) continue;
            PACApplyChrome(m, ov);
        }
    }];
    [anim startAnimation];
    PACBringChromeToFront(ov);
}

static void PACAnimateChromeRefresh(UIViewController *ov) {
    PACAnimateChromeRefreshExcluding(ov, nil);
}

static void PACSyncChromeToPage(UIViewController *ov) {
    if (!ov || !ov.view || !gEditModeActive || gPACPendingResizeID) return;
    PACClipEditViewport(ov);
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        UIView *v = m.view;
        if (!mid.length || !v) continue;
        UIView *border = objc_getAssociatedObject(v, kPACBorderKey);
        UIButton *rm = objc_getAssociatedObject(v, kPACRemoveKey);
        UIButton *rz = objc_getAssociatedObject(v, kPACResizeKey);
        BOOL onThisPage = (PACCModulePageForIdentifier(mid) == gCurrentPage);
        if (!onThisPage) {
            border.hidden = YES; rm.hidden = YES; rz.hidden = YES;
            if (!gPageAnimating && !gPagerScrubbing && !gPACCRevealAll) {
                UIView *mv = PACModuleMoverView(m, ModuleCollection(ov));
                if (mv && mv != v && mv.alpha > 0.01) mv.alpha = 0.0;
                if (v.alpha < 0.99) v.alpha = 1.0;
            }
            continue;
        }
        if (!gPageAnimating && !gPagerScrubbing && !gPACCRevealAll) {
            UIView *mv2 = PACModuleMoverView(m, ModuleCollection(ov));
            if (mv2 && mv2.alpha < 0.99) mv2.alpha = 1.0;
            if (v.alpha < 0.99) v.alpha = 1.0;
        }
        CGRect vis = PACVisibleFrame(m, ov);
        if (CGRectIsEmpty(vis)) continue;
        {
            int bk = PACCBigKind(mid);
            NSUInteger bw = 1, bh = 1;
            PACEffectiveSize(mid, &bw, &bh);
            if ((bk == 1 || bk == 2) && bh >= 6) vis = PACCBigOutsetS(bk, vis, PACSS());
        }
        BOOL stale = !border || !rm || rm.hidden || border.hidden || rm.superview != ov.view ||
                     fabs(rm.frame.origin.x - (vis.origin.x - 8.0)) > 2.0 ||
                     fabs(rm.frame.origin.y - (vis.origin.y - 8.0)) > 2.0;
        if (!stale && PACModuleSupportsResizing(mid) && (!rz || rz.hidden || rz.superview != ov.view)) stale = YES;
        if (stale) PACApplyChrome(m, ov);
    }
    PACCSyncClones(ov, NO);
    PACRefreshPagerIcons(ov);
    PACBringChromeToFront(ov);
}

static void PACPruneEmptyPages(UIViewController *ov) {
    PACCCrumb("PACPruneEmptyPages");
    if (ov) PACCSyncClones(ov, NO);
    if (!ov || PACIsLandscape()) return;
    if (PACFlagIsSet(CFSTR("SeedClonesPending"))) return;
    PACEnsureUserPages();
    PACEnsureStore();
    PACRefreshGridConstants();
    NSUInteger base = PACBasePageCount();
    if (!gPACUserPages) return;

    NSMutableSet<NSNumber *> *used = [NSMutableSet set];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        NSArray<NSNumber *> *o = PACGetOrigin(mid);
        if (o.count >= 2) [used addObject:@(o[1].unsignedIntegerValue / kPACStride)];
    }
    PACEnsureClones();
    for (NSDictionary *cd in gPACClones) [used addObject:@([cd[@"a"] unsignedIntegerValue] / kPACStride)];

    NSInteger oldCur = gCurrentPage, newCur = gCurrentPage;
    BOOL changed = NO;
    for (NSUInteger p = base + gPACUserPages; p-- > base; ) {
        if ([used containsObject:@(p)]) continue;
        for (NSString *key in gEditOrigins.allKeys) {
            if (![key hasPrefix:@"P|"]) continue;
            NSArray<NSNumber *> *o = gEditOrigins[key];
            if (o.count < 2) continue;
            NSUInteger a = o[1].unsignedIntegerValue;
            if (a / kPACStride > p) gEditOrigins[key] = @[o[0], @(a - kPACStride)];
        }
        for (NSMutableDictionary *cd in gPACClones) {
            NSUInteger a = [cd[@"a"] unsignedIntegerValue];
            if (a / kPACStride > p) cd[@"a"] = @(a - kPACStride);
        }
        NSMutableSet *shifted = [NSMutableSet set];
        for (NSNumber *u in used) [shifted addObject:(u.unsignedIntegerValue > p ? @(u.unsignedIntegerValue - 1) : u)];
        used = shifted;
        if (newCur == (NSInteger)p) newCur = 0;
        else if (newCur > (NSInteger)p) newCur--;
        gPACUserPages--;
        changed = YES;
    }
    if (!changed) return;
    PACSaveStore();
    PACSaveClones();
    PACSaveUserPages();

    UIViewController *col = ModuleCollection(ov);
    CGFloat span = PageSpan();
    if (col.view) {
        CATransform3D t = col.view.layer.sublayerTransform;
        t.m42 += (CGFloat)(oldCur - newCur) * span * t.m22;
        col.view.layer.sublayerTransform = t;
    }
    gCurrentPage = newCur;
    [PACC.shared installPageIndicatorOnOverlay:ov];
    CCAPageIndicator *ind = (CCAPageIndicator *)[ov.view viewWithTag:kPageIndicatorTag];
    ind.currentPage = (NSUInteger)newCur;
    [ind layoutButtons];
    [PACC.shared syncModuleVisibilityForOverlay:ov animated:NO];
    id proxy = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"PACEditProxy"), NSSelectorFromString(@"shared"));
    ((void (*)(id, SEL, id))objc_msgSend)(proxy, NSSelectorFromString(@"relayout:"), ov);
}

static void PACStartPageWatch(UIViewController *ov) {
    PACStopPageWatch();
    gPACLastPage = gCurrentPage;
    __weak UIViewController *weakOv = ov;
    gPACPageWatch = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        UIViewController *o = weakOv;
        if (!o || !gEditModeActive) { [t invalidate]; if (gPACPageWatch == t) gPACPageWatch = nil; return; }
        if (gCurrentPage == gPACLastPage) { PACSyncChromeToPage(o); return; }
        gPACLastPage = gCurrentPage;
        PACAnimateChromeRefresh(o);
        PACBringChromeToFront(o);
        for (NSNumber *d in @[@0.35, @0.7]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!gEditModeActive) return;
                PACAnimateChromeRefresh(o);
                PACBringChromeToFront(o);
            });
        }
    }];
}

static void PACAdjustStatusBar(UIViewController *ov) {
    if (!ov) return;
    PACC *pacc = [PACC shared];
    if ([pacc respondsToSelector:@selector(adjustStatusBarForOverlay:)]) {
        [pacc adjustStatusBarForOverlay:ov];
    }
}

static void PACSettleEditLayoutEx(UIViewController *ov, BOOL refreshChrome) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gEditModeActive) return;
        if (refreshChrome) PACAnimateChromeRefresh(ov);
        PACAdjustStatusBar(ov);
    });
    static const double delays[] = { 0.30, 0.65 };
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!gEditModeActive) return;
            PACAdjustStatusBar(ov);
        });
    }
}

static void PACSettleEditLayout(UIViewController *ov) {
    PACSettleEditLayoutEx(ov, YES);
}

static void PACCPortraitXformRefreshEx(UIViewController *ov, BOOL animated) {
    if (!ov || PACIsLandscape()) return;
    UIViewController *c = ModuleCollection(ov);
    if (!c.view) return;
    [PACC.shared updateQuickAccessButtonsForOverlay:ov];
    [PACC.shared adjustStatusBarForOverlay:ov];
    CATransform3D t = c.view.layer.sublayerTransform;
    CATransform3D w = PACCDesiredTransform(t, c.view, PACCLandShiftNow(), -(CGFloat)gCurrentPage * PageSpan());
    if (PACCTransformClose(t, w)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    c.view.layer.sublayerTransform = w;
    [CATransaction commit];
    if (animated) {
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"sublayerTransform"];
        a.fromValue = [NSValue valueWithCATransform3D:t];
        a.toValue = [NSValue valueWithCATransform3D:w];
        a.duration = 0.45;
        a.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.22 :1.0 :0.36 :1.0];
        [c.view.layer addAnimation:a forKey:@"paccEditRise"];
    }
}

static void PACCPortraitXformRefresh(UIViewController *ov) {
    PACCPortraitXformRefreshEx(ov, NO);
}

// Edit mode: the Control Center status bar (CCUIStatusBar) is hidden while editing and shown again afterwards.
static void PACCEditStatusBarHidden(UIViewController *ov, BOOL hide) {
    if (!ov.view) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:ov.view];
    NSUInteger i = 0;
    while (i < q.count && i < 500) {
        UIView *v = q[i++];
        if ([NSStringFromClass(v.class) isEqualToString:@"CCUIStatusBar"]) {
            CGFloat a = hide ? 0.0 : 1.0;
            if (v.alpha != a) { [v.layer removeAllAnimations]; v.alpha = a; }
            return;
        }
        [q addObjectsFromArray:v.subviews];
    }
}

static void PACForceExitEdit(UIViewController *ov) {
    gEditModeActive = NO;
    PACCEditStatusBarHidden(ov, NO);
    PACCPortraitXformRefresh(ov);
    gPACEditEpoch++;
    gPACPendingResizeID = nil;
    gPACPendingResizeSize = (CCUILayoutSize){0, 0};
    gPACPendingResizeLastTouch = 0;
    if (!ov || !ov.view) return;
    PACUpdateSlots(ov);
    for (UIViewController *m in ModuleControllers(ov)) PACStripChrome(m);
    PACPruneEmptyPages(ov);
    [[ov.view viewWithTag:kPACShieldTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACResetTag] removeFromSuperview];
    PACStopPageWatch();
    [[ov.view viewWithTag:kPACAddTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACLayersTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACPageAddTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACPickerTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACToastTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACHintTag] removeFromSuperview];
    NSArray<UIGestureRecognizer *> *disabled = objc_getAssociatedObject(ov, kPACDisabledGesturesKey);
    for (UIGestureRecognizer *gr in disabled) gr.enabled = YES;
    objc_setAssociatedObject(ov, kPACDisabledGesturesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *ind = [ov.view viewWithTag:kPageIndicatorTag];
    ind.userInteractionEnabled = YES;
    ind.alpha = 1.0;
}

// 0.8.160: the module may only be pulled to sizes that really fit (same placement rules as commitResize, no side effects); a full page cannot be resized.
static BOOL gPACFreeOK[5][9];
static NSUInteger gPACFreeMaxW = 1, gPACFreeMaxH = 1;
static BOOL PACResizeFeasible(UIViewController *ov, NSString *mid, NSUInteger w, NSUInteger h) {
    NSUInteger cw = 1, ch = 1;
    PACEffectiveSize(mid, &cw, &ch);
    if (w == cw && h == ch) return YES;
    NSArray<NSNumber *> *o = PACGetOrigin(mid);
    if (o.count < 2) return NO;
    NSUInteger col = o[0].unsignedIntegerValue, absRow = o[1].unsignedIntegerValue;
    NSUInteger page = absRow / kPACStride, row = absRow % kPACStride;
    if (col + w > kPACCols || row + h > kPACRows) return NO;
    NSUInteger capR = PACVisibleRowCap(ov);
    NSMutableDictionary<NSString *, NSValue *> *snap = [NSMutableDictionary dictionary];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *oid = PACMid(m);
        if (!oid.length || [oid isEqualToString:mid]) continue;
        NSArray<NSNumber *> *oo = PACGetOrigin(oid);
        if (oo.count < 2 || oo[1].unsignedIntegerValue / kPACStride != page) continue;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(oid, &ow, &oh);
        PACRect r = {oo[0].unsignedIntegerValue, oo[1].unsignedIntegerValue % kPACStride, ow, oh};
        snap[oid] = [NSValue value:&r withObjCType:@encode(PACRect)];
    }
    if (row + h <= capR + 1) {
        PACRect target = {col, row, w, h};
        NSMutableDictionary<NSString *, NSValue *> *placed = [snap mutableCopy];
        NSMutableArray<NSString *> *hit = [NSMutableArray array];
        for (NSString *oid in snap) { PACRect ot = {}; [snap[oid] getValue:&ot]; if (PACRectsOverlap(target, ot)) [hit addObject:oid]; }
        for (NSString *oid in hit) [placed removeObjectForKey:oid];
        placed[mid] = [NSValue value:&target withObjCType:@encode(PACRect)];
        BOOL ok = YES;
        for (NSString *oid in hit) {
            PACRect orig = {}; [snap[oid] getValue:&orig];
            NSUInteger mr = (capR + 1 >= orig.h) ? (capR - orig.h + 1) : 0, nc = 0, nr = 0;
            if (!PACFindFreeCellFor(placed, orig.c, orig.r, orig.w, orig.h, mr, &nc, &nr)) { ok = NO; break; }
            PACRect np = {nc, nr, orig.w, orig.h};
            placed[oid] = [NSValue value:&np withObjCType:@encode(PACRect)];
        }
        if (ok) return YES;
    }
    return NO;
}

@interface PACEditProxy : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)bgHold:(UILongPressGestureRecognizer *)g;
- (void)enterEditOverlay:(UIViewController *)ov;
- (void)shieldPan:(UIGestureRecognizer *)g;
- (void)shieldTap:(UITapGestureRecognizer *)g;
- (void)resizePan:(UIPanGestureRecognizer *)g;
- (void)removeTap:(UIButton *)b;
- (void)resetTap:(UIButton *)b;
- (void)addControlTap:(UIButton *)b;
- (void)addPageTap:(UIButton *)b;
- (void)layersTap:(UIButton *)b;
- (void)addModule:(NSString *)mid overlay:(UIViewController *)ov;
- (void)exitEditOn:(UIViewController *)ov;
- (void)compactGridAfterRemoval:(UIViewController *)ov;
- (void)relayout:(UIViewController *)ov;
- (BOOL)computeArrangementForMid:(NSString *)mid
                             col:(NSUInteger)col
                             row:(NSUInteger)row
                               w:(NSUInteger)w
                               h:(NSUInteger)h
                         overlay:(UIViewController *)ov;
- (void)commitResize:(NSString *)mid w:(NSUInteger)w h:(NSUInteger)h overlay:(UIViewController *)ov;
@end

static BOOL PACAddCloneSized(NSString *mid, UIViewController *ov, NSUInteger reqW, NSUInteger reqH, NSString *ignoreMid) {
    int kind = PACCBigKind(mid);
    if (!kind) return NO;
    NSUInteger w = 4, h = (kind == 1) ? 4 : 2;
    if (kind == 3) { w = 1; h = 1; }
    if (reqW && reqH) { w = reqW; h = reqH; }
    NSUInteger oc = 0, oa = 0, page = 0;
    BOOL placed = PACFindSlot(ignoreMid ?: @"", w, h, ov, &oc, &oa, &page);
    if (!placed) {
        PACEnsureUserPages();
        if (PACBasePageCount() + gPACUserPages < kPACMaxPages) {
            gPACUserPages++;
            PACSaveUserPages();
            [PACC.shared installPageIndicatorOnOverlay:ov];
            PACPositionPageAddButton(ov);
            placed = PACFindSlot(@"", w, h, ov, &oc, &oa, &page);
        }
    }
    if (!placed) { PACShowToast(ov, @"No room left for another control"); return NO; }
    PACEnsureClones();
    NSString *cid = [NSString stringWithFormat:@"%llx", (unsigned long long)(CACurrentMediaTime() * 1000.0)];
    [gPACClones addObject:[@{@"id": cid, @"mid": mid, @"c": @(oc), @"a": @(oa), @"w": @(w), @"h": @(h)} mutableCopy]];
    PACSaveClones();
    PACCSyncClones(ov, NO);
    PACLog(@"add copy of %@ at page %lu", mid, (unsigned long)page);

    UIView *cl = nil;
    for (UIView *sv in ModuleCollection(ov).view.subviews) {
        if (sv.tag == kPACCloneTag && [objc_getAssociatedObject(sv, kPACCloneIDKey) isEqualToString:cid]) { cl = sv; break; }
    }
    if (cl) {
        __weak UIView *wcl = cl;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *c = wcl;
            if (!c) return;
            NSMutableString *out = [NSMutableString stringWithFormat:@"copy tree %@ f=%@ r=%.1f alpha=%.2f win=%d", NSStringFromClass(c.class), NSStringFromCGRect(c.frame), c.layer.cornerRadius, c.alpha, c.window != nil];
            NSMutableArray *q = [NSMutableArray arrayWithObject:@[c, @0]];
            NSUInteger n = 0;
            while (q.count && n++ < 40) {
                NSArray *e = q.firstObject; [q removeObjectAtIndex:0];
                UIView *v = e[0]; NSInteger d = [e[1] integerValue];
                if (d > 0) [out appendFormat:@"\n%*s%@ f=%@ r=%.1f h=%d a=%.2f", (int)d * 2, "", NSStringFromClass(v.class), NSStringFromCGRect(v.frame), v.layer.cornerRadius, v.hidden, v.alpha];
                if (d < 3) for (UIView *sv in v.subviews) [q addObject:@[sv, @(d + 1)]];
            }
            PACLog(@"%@", out);
        });
        cl.transform = CGAffineTransformMakeScale(0.4, 0.4);
        [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.8 options:0 animations:^{
            cl.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
    if (page != (NSUInteger)gCurrentPage) {
        CCAPageIndicator *pager = (CCAPageIndicator *)[ov.view viewWithTag:kPageIndicatorTag];
        [pager setCurrentPage:page forOverlay:ov];
        PACShowToast(ov, [NSString stringWithFormat:@"%@ added to page %lu", PACNameForIdentifier(mid), (unsigned long)(page + 1)]);
    }
    PACCSyncClones(ov, YES);
    return YES;
}

static void PACAddCloneOf(NSString *mid, UIViewController *ov) {
    PACAddCloneSized(mid, ov, 0, 0, nil);
}

static void PACGhostPreview(UIViewController *ov, NSString *mid, NSUInteger w, NSUInteger h) {
    int kind = PACCBigKind(mid);
    if (kind != 1) { if (gPACGhost) PACGhostDrop(); return; }
    UIViewController *rmc = nil;
    for (UIViewController *m in ModuleControllers(ov)) {
        if ([PACMid(m) isEqualToString:mid]) { rmc = m; break; }
    }
    UIView *v = rmc.view;
    UIView *cv = v.superview;
    if (!kind || !cv || !PACGhostBigSize(kind, w, h)) {
        if (gPACGhost) PACGhostDrop();
        return;
    }
    UIView *g = gPACGhost;
    BOOL fresh = NO;
    if (!g || g.superview != cv) {
        PACGhostDrop();
        g = PACCBigNewClone(kind);
        g.tag = 182101;
        g.clipsToBounds = YES;
        g.userInteractionEnabled = NO;
        g.alpha = 0.0;
        g.frame = v.frame;
        [cv addSubview:g];
        gPACGhost = g;
        gPACGhostHidden = [NSMutableArray array];
        fresh = YES;
    }
    for (UIView *sv in v.subviews) {
        if (sv.alpha > 0.01) { [gPACGhostHidden addObject:sv]; sv.alpha = 0.0; }
    }
    CGRect target = v.frame;
    g.layer.cornerCurve = kCACornerCurveContinuous;
    g.layer.cornerRadius = MIN(40.0, MIN(target.size.width, target.size.height) * 0.22);
    PACCBigConfigureClone(g, kind, w, h, v);
    [cv bringSubviewToFront:g];
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ g.frame = target; if (fresh) g.alpha = 1.0; } completion:nil];
    if (!fresh) g.alpha = 1.0;
}

@implementation PACEditProxy
+ (instancetype)shared {
    static PACEditProxy *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [self new]; });
    return s;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if ([g isKindOfClass:UILongPressGestureRecognizer.class] && objc_getAssociatedObject(g, kPACOwnGestureKey)) {   // 0.8.160ch: diagnostic: why the background hold does / does not start
        static int sHoldDiag = 0;
        if (sHoldDiag < 30) { sHoldDiag++; PACCSizeLog([NSString stringWithFormat:@"hold diag: allowed=%d enabled=%d editPref=%d land=%d root=%@ touch=%@", (int)PACEditAllowed(), (int)gEnabled, (int)gEditModeEnabled, (int)PACIsLandscape(), NSStringFromClass(UIApplication.sharedApplication.keyWindow.rootViewController.class), NSStringFromClass(touch.view.class)]); }
    }
    if (!PACEditAllowed()) return NO;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) { PACCSizeLog(@"hold diag: no overlay for the key window"); return NO; }
    if (g.view != ov.view) return YES;
    if ([g isKindOfClass:UILongPressGestureRecognizer.class]) {
        UIView *v = touch.view;
        {
            NSMutableString *ch = [NSMutableString string];
            int n = 0;
            for (UIView *a = touch.view; a && n < 10; a = a.superview, n++) [ch appendFormat:@"%@ > ", NSStringFromClass(a.class)];
            PACCSizeLog([NSString stringWithFormat:@"hold touch chain %@ edit=%d", ch, (int)gEditModeActive]);
        }
        while (v) {
            if (v.tag == kPACCloneTag) { PACCSizeLog(@"hold blocked by clone card"); return NO; }   // 0.8.160cg: the big cards (copies / Connectivity / Music) are modules too
            for (UIViewController *m in ModuleControllers(ov)) {
                if (m.view == v) { PACCSizeLog([NSString stringWithFormat:@"hold blocked by module %@", PACMid(m)]); return NO; }
            }
            if (v == ov.view) break;
            v = v.superview;
        }
    }
    return YES;
}

- (void)bgHold:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    PACCSizeLog([NSString stringWithFormat:@"bgHold began allowed=%d edit=%d shield=%d", (int)PACEditAllowed(), (int)gEditModeActive, (int)([OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController).view viewWithTag:kPACShieldTag] != nil)]);
    if (!PACEditAllowed()) return;
    PACRefreshGridConstants();
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;

    if (gEditModeActive) {
    if ([ov.view viewWithTag:kPACShieldTag].superview) return;
    PACForceExitEdit(ov);
    return;
    }

    CGPoint lp = [g locationInView:ov.view];
    UIViewController *hitM = PACModuleAtPoint(lp, ov);
    PACCSizeLog([NSString stringWithFormat:@"bgHold at %@ module=%@", NSStringFromCGPoint(lp), hitM ? PACMid(hitM) : @"none"]);
    if (hitM) return;
    {   // 0.8.160cg: holding a (clone) card never starts edit mode, only the empty background does
        UIView *ht = [ov.view hitTest:lp withEvent:nil];
        for (UIView *ha = ht; ha && ha != ov.view; ha = ha.superview) {
            if (ha.tag == kPACCloneTag) { PACCSizeLog(@"bgHold on clone card: ignored"); return; }
        }
    }
    [self enterEditOverlay:ov];
}

- (void)enterEditOverlay:(UIViewController *)ov {
    if (gEditModeActive || !ov) return;
    gEditModeActive = YES;
    PACCEditStatusBarHidden(ov, YES);
    PACCPortraitXformRefreshEx(ov, YES);
    gPACEditEpoch++;
    gEditModeEnteredAt = CACurrentMediaTime();
    gPACPendingResizeID = nil;
    gPACPendingResizeSize = (CCUILayoutSize){0, 0};
    gPACPendingResizeLastTouch = 0;
    if (gHapticsEnabled) Haptic();

    for (UIViewController *m in ModuleControllers(ov)) {
        PACEnsureBaseSize(m, ov);
        PACApplyRadiusToModule(m);
    }

    PACEditShield *shield = (PACEditShield *)[ov.view viewWithTag:kPACShieldTag];
    if (!shield) {
        shield = [[PACEditShield alloc] initWithFrame:ov.view.bounds];
        shield.tag = kPACShieldTag;
        shield.backgroundColor = UIColor.clearColor;
        shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        shield.userInteractionEnabled = YES;

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(shieldPan:)];
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = YES;

        UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(shieldPan:)];
        hold.minimumPressDuration = 0.15;
        hold.allowableMovement = 14.0;
        hold.cancelsTouchesInView = YES;

        [pan requireGestureRecognizerToFail:hold];

        [shield addGestureRecognizer:pan];
        [shield addGestureRecognizer:hold];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(shieldTap:)];
        tap.cancelsTouchesInView = NO;
        [shield addGestureRecognizer:tap];

        [ov.view addSubview:shield];
    } else if (shield.superview != ov.view) {
        [shield removeFromSuperview];
        [ov.view addSubview:shield];
    }
    shield.hidden = NO;
    shield.frame = ov.view.bounds;

    NSMutableArray<UIGestureRecognizer *> *disabled = [NSMutableArray array];
    UIView *walk = ov.view.superview;
    while (walk) {
        for (UIGestureRecognizer *gr in walk.gestureRecognizers) {
            if (!gr.enabled) continue;
            if ([gr isKindOfClass:UIPanGestureRecognizer.class] ||
                [gr isKindOfClass:UIPinchGestureRecognizer.class] ||
                [gr isKindOfClass:UISwipeGestureRecognizer.class]) {
                gr.enabled = NO;
                [disabled addObject:gr];
            }
        }
        walk = walk.superview;
    }
    objc_setAssociatedObject(ov, kPACDisabledGesturesKey, disabled, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    for (UIViewController *m in ModuleControllers(ov)) PACApplyChrome(m, ov);

    UIButton *reset = (UIButton *)[ov.view viewWithTag:kPACResetTag];
    if (!reset) {
        reset = PACMakeResetButton();
        [reset addTarget:self action:@selector(resetTap:) forControlEvents:UIControlEventTouchUpInside];
        [ov.view addSubview:reset];
    }
    reset.hidden = YES;
    reset.userInteractionEnabled = NO;
    CGFloat safeTop = ov.view.safeAreaInsets.top;
    if (safeTop < 1.0) safeTop = 20.0;
    reset.center = CGPointMake(CGRectGetMidX(ov.view.bounds), safeTop + 32.0);
    reset.alpha = 0.0;
    reset.transform = CGAffineTransformMakeTranslation(0, -8);
    UIViewPropertyAnimator *resetAnim = PACBezierAnimator(0.32, 0.32, 0.72, 0.0, 1.0);
    [resetAnim addAnimations:^{
        reset.alpha = 1.0;
        reset.transform = CGAffineTransformIdentity;
    }];
    [resetAnim startAnimationAfterDelay:0.05];
    [ov.view bringSubviewToFront:reset];

    UIButton *addButton = (UIButton *)[ov.view viewWithTag:kPACAddTag];
    if (!addButton) {
        addButton = PACMakeAddButton();
        [addButton addTarget:self action:@selector(addControlTap:) forControlEvents:UIControlEventTouchUpInside];
        [ov.view addSubview:addButton];
    }
    CGFloat addBottom = ov.view.safeAreaInsets.bottom;
    if (addBottom < 1.0) addBottom = 0.0;
    addButton.center = CGPointMake(CGRectGetMidX(ov.view.bounds), CGRectGetHeight(ov.view.bounds) - addBottom - 8.0);
    addButton.alpha = 0.0;
    addButton.transform = CGAffineTransformMakeScale(0.7, 0.7);
    [UIView animateWithDuration:0.65 delay:0.12 usingSpringWithDamping:0.58 initialSpringVelocity:0.7
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        addButton.alpha = 1.0;
        addButton.transform = CGAffineTransformIdentity;
    } completion:nil];
    [ov.view bringSubviewToFront:addButton];

    UIButton *layers = (UIButton *)[ov.view viewWithTag:kPACLayersTag];
    if (!layers) {
        layers = PACMakeRoundButton(@"square.stack.3d.up.fill", 48.0, 20.0, kPACLayersTag);
        [layers addTarget:self action:@selector(layersTap:) forControlEvents:UIControlEventTouchUpInside];
        [ov.view addSubview:layers];
    }
    layers.hidden = YES;
    layers.userInteractionEnabled = NO;
    layers.center = CGPointMake(CGRectGetMinX(addButton.frame) - 14.0 - 24.0, addButton.center.y);
    layers.alpha = 0.0;
    layers.transform = CGAffineTransformMakeScale(0.7, 0.7);
    [UIView animateWithDuration:0.65 delay:0.18 usingSpringWithDamping:0.58 initialSpringVelocity:0.7
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        layers.alpha = 1.0;
        layers.transform = CGAffineTransformIdentity;
    } completion:nil];

    UIView *ind = [ov.view viewWithTag:kPageIndicatorTag];
    ind.hidden = NO;
    ind.userInteractionEnabled = YES;
    [UIView animateWithDuration:0.2 animations:^{ ind.alpha = 1.0; }];

    UIButton *plus = (UIButton *)[ov.view viewWithTag:kPACPageAddTag];
    if (!plus) {
        plus = PACMakeRoundButton(@"circle", 34.0, 12.0, kPACPageAddTag);
        [plus addTarget:self action:@selector(addPageTap:) forControlEvents:UIControlEventTouchUpInside];
        [ov.view addSubview:plus];
    }
    PACPositionPageAddButton(ov);
    plus.alpha = 0.0;
    plus.transform = CGAffineTransformMakeScale(0.6, 0.6);
    [UIView animateWithDuration:0.6 delay:0.2 usingSpringWithDamping:0.55 initialSpringVelocity:0.8
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        plus.alpha = 1.0;
        plus.transform = CGAffineTransformIdentity;
    } completion:nil];
    [ov.view bringSubviewToFront:ind];
    [ov.view bringSubviewToFront:plus];
    [ov.view bringSubviewToFront:layers];
    [ov.view bringSubviewToFront:addButton];
    PACStartPageWatch(ov);
}

- (void)shieldTap:(UITapGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateRecognized) return;
    if (!gEditModeActive) return;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    CGPoint pt = [g locationInView:ov.view];
    if (PACModuleAtPoint(pt, ov)) return;
    [self exitEditOn:ov];
}

- (void)exitEditOn:(UIViewController *)ov {
    if (!gEditModeActive) return;
    gEditModeActive = NO;
    PACCEditStatusBarHidden(ov, NO);
    PACCPortraitXformRefreshEx(ov, YES);
    gPACEditEpoch++;
    NSUInteger epochAtExit = gPACEditEpoch;
    gPACPendingResizeID = nil;
    gPACPendingResizeSize = (CCUILayoutSize){0, 0};
    gPACPendingResizeLastTouch = 0;
    if (gHapticsEnabled) Haptic();
    PACUpdateSlots(ov);

    NSMutableArray<UIView *> *chromeViews = [NSMutableArray array];
    for (UIViewController *m in ModuleControllers(ov)) {
        UIView *v = m.view;
        if (!v) continue;
        UIView *b = objc_getAssociatedObject(v, kPACBorderKey);
        UIButton *rm = objc_getAssociatedObject(v, kPACRemoveKey);
        UIButton *rz = objc_getAssociatedObject(v, kPACResizeKey);
        if (b) [chromeViews addObject:b];
        if (rm) [chromeViews addObject:rm];
        if (rz) [chromeViews addObject:rz];
        objc_setAssociatedObject(PACModuleButtonView(v), kPACIconPinKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, kPACBorderKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, kPACRemoveKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, kPACResizeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    {
        NSMutableSet<NSValue *> *owned = [NSMutableSet set];
        for (UIView *c in chromeViews) [owned addObject:[NSValue valueWithNonretainedObject:c]];
        UIView *cvHost = ModuleCollection(ov).view;
        for (UIView *sv in cvHost.subviews) {
            if (sv.tag != kPACCloneTag) continue;
            const void *ks[3] = {kPACBorderKey, kPACRemoveKey, kPACResizeKey};
            for (int i = 0; i < 3; i++) {
                UIView *c = objc_getAssociatedObject(sv, ks[i]);
                if (c) [owned addObject:[NSValue valueWithNonretainedObject:c]];
            }
        }
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:ov.view];
        NSUInteger visited = 0;
        while (queue.count && visited < 600) {
            UIView *v = queue.firstObject; [queue removeObjectAtIndex:0]; visited++;
            for (UIView *sv in v.subviews) {
                BOOL chrome = (sv.tag == kPACRemoveTag || sv.tag == kPACResizeTag || [sv isKindOfClass:PACGlassBorderView.class]);
                if (chrome && ![owned containsObject:[NSValue valueWithNonretainedObject:sv]]) { [chromeViews addObject:sv]; continue; }
                if (!chrome) [queue addObject:sv];
            }
        }
    }
    if (chromeViews.count) {
        UIViewPropertyAnimator *exitAnim = PACBezierAnimator(0.24, 0.4, 0.0, 0.2, 1.0);
        [exitAnim addAnimations:^{
            for (UIView *v in chromeViews) {
                v.alpha = 0.0;
                v.transform = CGAffineTransformMakeScale(0.85, 0.85);
            }
        }];
        [exitAnim addCompletion:^(__unused UIViewAnimatingPosition pos) {
            if (epochAtExit != gPACEditEpoch) return;
            for (UIView *v in chromeViews) [v removeFromSuperview];
        }];
        [exitAnim startAnimation];
    }

    UIView *shield = [ov.view viewWithTag:kPACShieldTag];
    [shield removeFromSuperview];

    NSArray<UIGestureRecognizer *> *disabled = objc_getAssociatedObject(ov, kPACDisabledGesturesKey);
    for (UIGestureRecognizer *gr in disabled) gr.enabled = YES;
    objc_setAssociatedObject(ov, kPACDisabledGesturesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *reset = [ov.view viewWithTag:kPACResetTag];
    reset.tag = 0;
    UIViewPropertyAnimator *resetOut = PACBezierAnimator(0.2, 0.4, 0.0, 0.2, 1.0);
    [resetOut addAnimations:^{
        reset.alpha = 0.0;
        reset.transform = CGAffineTransformMakeTranslation(0, -8);
    }];
    [resetOut addCompletion:^(__unused UIViewAnimatingPosition pos) {
        if (epochAtExit != gPACEditEpoch) return;
        [reset removeFromSuperview];
    }];
    [resetOut startAnimation];

    [[ov.view viewWithTag:kPACHintTag] removeFromSuperview];
    [[ov.view viewWithTag:kPACPickerTag] removeFromSuperview];

    PACStopPageWatch();
    for (NSNumber *tagNum in @[@(kPACLayersTag), @(kPACPageAddTag)]) {
        UIView *extra = [ov.view viewWithTag:tagNum.integerValue];
        extra.tag = 0;
        [UIView animateWithDuration:0.2 animations:^{ extra.alpha = 0.0; extra.transform = CGAffineTransformMakeScale(0.8, 0.8); }
                         completion:^(BOOL f) { [extra removeFromSuperview]; }];
    }
    UIView *addOut = [ov.view viewWithTag:kPACAddTag];
    addOut.tag = 0;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        addOut.alpha = 0.0;
        addOut.transform = CGAffineTransformMakeScale(0.8, 0.8);
    } completion:^(BOOL finished) {
        if (epochAtExit != gPACEditEpoch) return;
        [addOut removeFromSuperview];
    }];

    PACPruneEmptyPages(ov);
    UIView *ind = [ov.view viewWithTag:kPageIndicatorTag];
    ind.userInteractionEnabled = YES;
    [UIView animateWithDuration:0.2 animations:^{ ind.alpha = 1.0; }];
}

- (BOOL)computeArrangementForMid:(NSString *)mid
                             col:(NSUInteger)col
                             row:(NSUInteger)row
                               w:(NSUInteger)w
                               h:(NSUInteger)h
                         overlay:(UIViewController *)ov {
    PACEnsureStore();
    NSUInteger page = (NSUInteger)gCurrentPage;

    if (!PACDragSizeAllowedForModule(mid, w, h)) return NO;

    NSArray<NSNumber *> *oldO = PACGetOrigin(mid);
    if (oldO.count < 2) return NO;
    NSUInteger oldCol = oldO[0].unsignedIntegerValue;
    NSUInteger oldAbs = oldO[1].unsignedIntegerValue;
    NSUInteger oldRow = oldAbs % kPACStride;

    NSUInteger oldW = 1, oldH = 1;
    PACEffectiveSize(mid, &oldW, &oldH);
    if (oldCol == col && oldRow == row && (oldAbs / kPACStride) == page &&
        oldW == w && oldH == h) {
        return NO;
    }

    NSMutableDictionary<NSString *, NSValue *> *snapshot = [NSMutableDictionary dictionary];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *oid = PACMid(m);
        if (!oid.length || [oid isEqualToString:mid]) continue;
        NSArray<NSNumber *> *o = PACGetOrigin(oid);
        if (o.count < 2) continue;
        NSUInteger oc = o[0].unsignedIntegerValue;
        NSUInteger oa = o[1].unsignedIntegerValue;
        if (oa / kPACStride != page) continue;
        NSUInteger orow = oa % kPACStride;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(oid, &ow, &oh);
        PACRect r = {oc, orow, ow, oh};
        snapshot[oid] = [NSValue value:&r withObjCType:@encode(PACRect)];
    }

    NSMutableDictionary<NSString *, NSValue *> *placed = [NSMutableDictionary dictionaryWithDictionary:snapshot];
    PACRect targetRect = {col, row, w, h};
    placed[mid] = [NSValue value:&targetRect withObjCType:@encode(PACRect)];

    NSMutableArray<NSString *> *colliders = [NSMutableArray array];
    for (NSString *oid in snapshot) {
        PACRect other = {};
        [snapshot[oid] getValue:&other];
        if (PACRectsOverlap(targetRect, other)) [colliders addObject:oid];
    }

    [colliders sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        PACRect ra = {}, rb = {};
        [snapshot[a] getValue:&ra];
        [snapshot[b] getValue:&rb];
        if (ra.r != rb.r) return ra.r < rb.r ? NSOrderedAscending : NSOrderedDescending;
        if (ra.c != rb.c) return ra.c < rb.c ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];

    NSUInteger visibleCap = PACVisibleRowCap(ov);

    BOOL pushFailed = NO;
    for (NSString *oid in colliders) {
        PACRect orig = {};
        [snapshot[oid] getValue:&orig];
        [placed removeObjectForKey:oid];
        NSUInteger maxTopRow = (visibleCap + 1 >= orig.h) ? (visibleCap - orig.h + 1) : 0;
        NSUInteger newC = 0, newR = 0;
        if (!PACFindFreeCellFor(placed, orig.c, orig.r, orig.w, orig.h, maxTopRow, &newC, &newR)) {
            pushFailed = YES;
            break;
        }
        PACRect np = {newC, newR, orig.w, orig.h};
        placed[oid] = [NSValue value:&np withObjCType:@encode(PACRect)];
    }

    if (pushFailed) {
        NSMutableDictionary<NSString *, NSValue *> *repacked = [NSMutableDictionary dictionary];
        repacked[mid] = [NSValue value:&targetRect withObjCType:@encode(PACRect)];
        NSArray<NSString *> *order = [snapshot.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            PACRect ra = {}, rb = {};
            [snapshot[a] getValue:&ra];
            [snapshot[b] getValue:&rb];
            if (ra.r != rb.r) return ra.r < rb.r ? NSOrderedAscending : NSOrderedDescending;
            if (ra.c != rb.c) return ra.c < rb.c ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];
        BOOL allPlaced = YES;
        for (NSString *oid in order) {
            PACRect orig = {};
            [snapshot[oid] getValue:&orig];
            NSUInteger maxTopRow = (visibleCap + 1 >= orig.h) ? (visibleCap - orig.h + 1) : 0;
            NSUInteger newC = 0, newR = 0;
            if (!PACFindFreeCellFor(repacked, orig.c, orig.r, orig.w, orig.h, maxTopRow, &newC, &newR)) {
                allPlaced = NO;
                break;
            }
            PACRect np = {newC, newR, orig.w, orig.h};
            repacked[oid] = [NSValue value:&np withObjCType:@encode(PACRect)];
        }
        if (!allPlaced) return NO;
        placed = repacked;
    }

    for (NSString *oid in placed) {
        PACRect r = {};
        [placed[oid] getValue:&r];
        PACSetOrigin(oid, @[@(r.c), @(page * kPACStride + r.r)]);
    }
    return YES;
}

- (void)shieldPan:(UIGestureRecognizer *)g {
    if (!PACEditAllowed()) return;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    PACRefreshGridConstants();

    if (g.state == UIGestureRecognizerStateBegan) {
        CGPoint pt = [g locationInView:ov.view];
        UIViewController *src = PACModuleAtPoint(pt, ov);
        if (!src) return;
        NSString *mid = PACMid(src);
        if (!mid.length) return;

        CGRect vis = PACVisibleFrame(src, ov);
        CGPoint grab = CGPointMake(pt.x - CGRectGetMinX(vis), pt.y - CGRectGetMinY(vis));

        UIView *shadow = [[UIView alloc] initWithFrame:vis];
        shadow.tag = kPACProxyShadowTag;
        shadow.userInteractionEnabled = NO;
        shadow.backgroundColor = UIColor.clearColor;
        shadow.layer.shadowColor = UIColor.blackColor.CGColor;
        shadow.layer.shadowOpacity = 0.35;
        shadow.layer.shadowRadius = 16.0;
        shadow.layer.shadowOffset = CGSizeMake(0, 8);
        shadow.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:shadow.bounds
                                                            cornerRadius:src.view.layer.cornerRadius].CGPath;
        [ov.view addSubview:shadow];

        BOOL liquidassActive = PACCLIQIsActive();
        CGFloat proxyRadius = src.view.layer.cornerRadius;

        UIView *proxy;
        if (liquidassActive) {
            proxy = [[PACLiveGlassProxyView alloc] initWithFrame:shadow.bounds];
        } else {
            proxy = [[UIView alloc] initWithFrame:shadow.bounds];
        }
        proxy.tag = kPACProxyTag;
        proxy.userInteractionEnabled = NO;
        proxy.layer.cornerRadius = proxyRadius;
        proxy.layer.cornerCurve = kCACornerCurveContinuous;
        proxy.layer.masksToBounds = YES;

        if (liquidassActive) {
            proxy.backgroundColor = UIColor.clearColor;
            if (kClsCABackdropLayer && [proxy.layer isKindOfClass:kClsCABackdropLayer]) {
                [proxy.layer setValue:@NO  forKey:@"layerUsesCoreImageFilters"];
                [proxy.layer setValue:@YES forKey:@"windowServerAware"];
                [proxy.layer setValue:@"dylv.liquidglass.sharedGroup" forKey:@"groupName"];
                [proxy.layer setValue:@"dylv.liquidglass" forKey:@"groupNamespace"];
                [proxy.layer setValue:@(0.5) forKey:@"scale"];
                id glassFilter = PACCLIQBuildGlassFilter();
                if (glassFilter) proxy.layer.filters = @[glassFilter];
            }
        } else {
            proxy.backgroundColor = [UIColor colorWithWhite:0.2 alpha:0.6];
        }

        UIImage *snapImage = PACSnapshotContentOnly(src.view, liquidassActive);
        if (snapImage) {
            UIImageView *snap = [[UIImageView alloc] initWithImage:snapImage];
            snap.frame = proxy.bounds;
            snap.contentMode = UIViewContentModeScaleToFill;
            snap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [proxy addSubview:snap];
        }
        [shadow addSubview:proxy];

        UIView *pres = objc_getAssociatedObject(src.view, kPACPresKey);
        [UIView animateWithDuration:0.12
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut |
                                    UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            src.view.alpha = 0.0;
            pres.alpha = 0.0;
        } completion:nil];
        for (UIViewController *m in ModuleControllers(ov)) PACStripChrome(m);

        NSDictionary *origLayout = [gEditOrigins copy] ?: @{};
        objc_setAssociatedObject(g, kPACOrigLayoutKey, origLayout, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        objc_setAssociatedObject(g, kPACLastCellKey, @[@(NSIntegerMax), @(NSIntegerMax)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        objc_setAssociatedObject(g, kPACDragSrcKey,   src,    OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(g, kPACDragProxyKey, shadow, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(g, kPACDragGrabKey,  [NSValue valueWithCGPoint:grab], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (gHapticsEnabled) Haptic();

    } else if (g.state == UIGestureRecognizerStateChanged) {
        UIViewController *src = objc_getAssociatedObject(g, kPACDragSrcKey);
        UIView *shadow = objc_getAssociatedObject(g, kPACDragProxyKey);
        NSValue *gv = objc_getAssociatedObject(g, kPACDragGrabKey);
        if (!src || !shadow || !gv) return;
        CGPoint grab = gv.CGPointValue;
        CGPoint pt = [g locationInView:ov.view];
        NSString *mid = PACMid(src);
        NSUInteger w = 1, h = 1;
        PACEffectiveSize(mid, &w, &h);
        CGPoint base = PACGridBase(ov);

        CGRect f = shadow.frame;
        f.origin = CGPointMake(pt.x - grab.x, pt.y - grab.y);
        shadow.frame = f;

        NSInteger col = (NSInteger)lround((CGRectGetMinX(f) - base.x) / (kPACStep * PACSS()));
        NSInteger row = (NSInteger)lround((CGRectGetMinY(f) - base.y) / (kPACStep * PACSS()));
        col = MAX(0, MIN((NSInteger)kPACCols - (NSInteger)w, col));
        NSUInteger cap = PACVisibleRowCap(ov);
        NSInteger maxRow = MAX(0, (NSInteger)cap - (NSInteger)h + 1);
        row = MAX(0, MIN(maxRow, row));

        NSArray<NSNumber *> *last = objc_getAssociatedObject(g, kPACLastCellKey);
        if (!last ||
            [last[0] integerValue] != col ||
            [last[1] integerValue] != row) {
            objc_setAssociatedObject(g, kPACLastCellKey, @[@(col), @(row)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if ([self computeArrangementForMid:mid
                                          col:(NSUInteger)col
                                          row:(NSUInteger)row
                                            w:w h:h
                                      overlay:ov]) {
                [self relayout:ov];
            }
        }

    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        UIViewController *src = objc_getAssociatedObject(g, kPACDragSrcKey);
        UIView *shadow = objc_getAssociatedObject(g, kPACDragProxyKey);
        __block UIViewController *heldSrc = src;

        if (g.state != UIGestureRecognizerStateEnded) {
            NSDictionary *origLayout = objc_getAssociatedObject(g, kPACOrigLayoutKey);
            if (origLayout) {
                PACEnsureStore();
                [gEditOrigins removeAllObjects];
                [gEditOrigins addEntriesFromDictionary:origLayout];
                PACSaveStore();
                [self relayout:ov];
            }
        } else {
            PACSaveStore();
        }

        if (shadow) {
            [shadow removeFromSuperview];
        }
        NSUInteger epochAtDragEnd = gPACEditEpoch;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (epochAtDragEnd != gPACEditEpoch) return;
            if (!gEditModeActive) return;
            UIViewController *releaseSrc = heldSrc;
            if (releaseSrc) {
                UIView *pres = objc_getAssociatedObject(releaseSrc.view, kPACPresKey);
                [UIView animateWithDuration:0.18
                                      delay:0.0
                                    options:UIViewAnimationOptionCurveEaseOut |
                                            UIViewAnimationOptionBeginFromCurrentState |
                                            UIViewAnimationOptionAllowUserInteraction
                                 animations:^{
                    releaseSrc.view.alpha = 1.0;
                    pres.alpha = 1.0;
                } completion:nil];
            }
            for (UIViewController *m in ModuleControllers(ov)) {
                PACApplyRadiusToModule(m);
                PACApplyChrome(m, ov);
                PACRefreshPresentation(m, ov);
            }
            UIView *shield = [ov.view viewWithTag:kPACShieldTag];
            if (shield) [ov.view bringSubviewToFront:shield];
            for (UIViewController *m in ModuleControllers(ov)) {
                UIButton *rm = objc_getAssociatedObject(m.view, kPACRemoveKey);
                UIButton *rz = objc_getAssociatedObject(m.view, kPACResizeKey);
                if (rm) [ov.view bringSubviewToFront:rm];
                if (rz) [ov.view bringSubviewToFront:rz];
                UIView *pr = objc_getAssociatedObject(m.view, kPACPresKey);
                if (pr) [ov.view bringSubviewToFront:pr];
            }
            UIView *rp = [ov.view viewWithTag:kPACResetTag];
            if (rp) [ov.view bringSubviewToFront:rp];
            { UIView *pacA = [ov.view viewWithTag:kPACAddTag]; if (pacA) [ov.view bringSubviewToFront:pacA];
              UIView *pacP = [ov.view viewWithTag:kPACPickerTag]; if (pacP) [ov.view bringSubviewToFront:pacP]; }
        });

        objc_setAssociatedObject(g, kPACDragSrcKey,   nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(g, kPACDragProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(g, kPACDragGrabKey,  nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(g, kPACLastCellKey,  nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(g, kPACOrigLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

- (void)compactGridAfterRemoval:(UIViewController *)ov {
    PACEnsureStore();
    NSUInteger page = (NSUInteger)gCurrentPage;
    NSUInteger cap  = PACVisibleRowCap(ov);

    NSMutableDictionary<NSString *, NSValue *> *placed = [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];

    PACEnsureClones();
    for (NSDictionary *cd in gPACClones) {
        NSUInteger ca = [cd[@"a"] unsignedIntegerValue];
        if (ca / kPACStride != page) continue;
        PACRect crect = {[cd[@"c"] unsignedIntegerValue], ca % kPACStride, [cd[@"w"] unsignedIntegerValue], [cd[@"h"] unsignedIntegerValue]};
        placed[[@"clone:" stringByAppendingString:cd[@"id"] ?: @""]] = [NSValue value:&crect withObjCType:@encode(PACRect)];
    }

    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        NSArray<NSNumber *> *o = PACGetOrigin(mid);
        if (o.count < 2) continue;
        NSUInteger abs = o[1].unsignedIntegerValue;
        if (abs / kPACStride != page) continue;

        NSUInteger w = 1, h = 1;
        PACEffectiveSize(mid, &w, &h);
        NSUInteger c = o[0].unsignedIntegerValue;
        NSUInteger r = abs % kPACStride;

        PACRect rect = {c, r, w, h};
        placed[mid] = [NSValue value:&rect withObjCType:@encode(PACRect)];
        [entries addObject:@{@"mid":mid, @"c":@(c), @"r":@(r), @"w":@(w), @"h":@(h)}];
    }

    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger ar = [a[@"r"] integerValue], br = [b[@"r"] integerValue];
        if (ar != br) return ar < br ? NSOrderedAscending : NSOrderedDescending;
        NSInteger ac = [a[@"c"] integerValue], bc = [b[@"c"] integerValue];
        return ac < bc ? NSOrderedAscending : (ac > bc ? NSOrderedDescending : NSOrderedSame);
    }];

    for (NSDictionary *e in entries) {
        NSString *mid = e[@"mid"];
        NSUInteger w = [e[@"w"] unsignedIntegerValue];
        NSUInteger h = [e[@"h"] unsignedIntegerValue];
        NSInteger oc = [e[@"c"] integerValue];
        NSInteger orr = [e[@"r"] integerValue];

        [placed removeObjectForKey:mid];

        NSInteger maxC = (NSInteger)kPACCols - (NSInteger)w;
        NSInteger maxR = (NSInteger)MIN(cap, kPACRows - 1) - (NSInteger)h + 1;
        NSInteger bestC = oc, bestR = orr;
        NSInteger bestScore = NSIntegerMax;
        BOOL found = NO;

        for (NSInteger r = 0; r <= maxR; r++) {
            for (NSInteger c = 0; c <= maxC; c++) {
                if (r > orr) continue;
                if (r == orr && c >= oc) continue;

                PACRect t = {(NSUInteger)c, (NSUInteger)r, w, h};
                BOOL ok = YES;
                for (NSValue *v in placed.allValues) {
                    PACRect o = {};
                    [v getValue:&o];
                    if (PACRectsOverlap(t, o)) { ok = NO; break; }
                }
                if (!ok) continue;

                NSInteger score = r * (NSInteger)kPACCols + c;
                if (score < bestScore) {
                    bestScore = score;
                    bestC = c;
                    bestR = r;
                    found = YES;
                }
            }
        }

        PACRect rect = {(NSUInteger)bestC, (NSUInteger)bestR, w, h};
        placed[mid] = [NSValue value:&rect withObjCType:@encode(PACRect)];
        if (found) {
            PACSetOrigin(mid, @[@(bestC), @(page * kPACStride + bestR)]);
        }
    }
    PACSaveStore();
}

- (void)relayout:(UIViewController *)ov {
    UIViewController *col = ModuleCollection(ov);
    if (!col) return;

    SEL providerSel = NSSelectorFromString(@"_activePositionProvider");
    id provider = [col respondsToSelector:providerSel]
        ? ((id (*)(id, SEL))objc_msgSend)(col, providerSel) : nil;
    SEL regenSel = NSSelectorFromString(@"regenerateRectsWithOrderedIdentifiers:orderedSizes:");
    if (provider && [provider respondsToSelector:regenSel]) {
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        NSMutableArray<NSValue *> *sizes = [NSMutableArray array];
        for (UIViewController *m in ModuleControllers(ov)) {
            NSString *mid = PACMid(m);
            if (!mid.length) continue;
            NSUInteger w = 1, h = 1;
            PACEffectiveSize(mid, &w, &h);
            CCUILayoutSize sz = {w, h};
            [ids addObject:mid];
            [sizes addObject:[NSValue value:&sz withObjCType:@encode(CCUILayoutSize)]];
        }
        if (ids.count) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(provider, regenSel, ids, sizes);
        }
    }

    for (UIViewController *m in ModuleControllers(ov)) [m.view setNeedsLayout];
    [col.view setNeedsLayout];

    void (^fixups)(void) = ^{
        for (UIViewController *m in ModuleControllers(ov)) {
            UIView *superview = m.view.superview;
            if (!superview || superview == col.view) continue;
            NSString *sn = NSStringFromClass(superview.class);
            if (![sn containsString:@"ContentModuleContainer"] &&
                ![sn containsString:@"ModuleWrapper"]) continue;
            CGRect target = superview.bounds;
            if (!CGRectEqualToRect(m.view.bounds, target)) {
                m.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                m.view.frame = target;
            }
        }
        for (UIViewController *m in ModuleControllers(ov)) PACApplyRadiusToModule(m);
    };

    if (gExperimentalPagingEnabled && !PACCLIQIsActive()) {
        UIViewPropertyAnimator *relayout = PACBezierAnimator(0.58, 0.32, 0.72, 0.0, 1.0);
        [relayout addAnimations:^{
            for (UIViewController *m in ModuleControllers(ov)) [m.view layoutIfNeeded];
            [col.view layoutIfNeeded];
        }];
        [relayout addCompletion:^(UIViewAnimatingPosition finalPosition) {
            if (finalPosition != UIViewAnimatingPositionEnd) return;
            fixups();
        }];
        [relayout startAnimation];
    } else {
        [UIView performWithoutAnimation:^{
            for (UIViewController *m in ModuleControllers(ov)) [m.view layoutIfNeeded];
            [col.view layoutIfNeeded];
        }];
        fixups();
    }
}

- (void)addControlTap:(UIButton *)b {
    if (!gEditModeActive) return;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov || [ov.view viewWithTag:kPACPickerTag]) return;
    if (gHapticsEnabled) Haptic();

    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    for (NSString *mid in PACAvailableModuleIdentifiers()) {
        [items addObject:@{@"mid": mid, @"name": PACNameForIdentifier(mid)}];
    }
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *c) {
        return [a[@"name"] localizedCaseInsensitiveCompare:c[@"name"]];
    }];
    PACLog(@"picker: %lu available", (unsigned long)items.count);

    PACAddPicker *picker = [[PACAddPicker alloc] initWithFrame:ov.view.bounds items:items];
    picker.tag = kPACPickerTag;
    __weak PACAddPicker *weakPicker = picker;
    __weak UIViewController *weakOv = ov;
    picker.onClose = ^{
        PACAddPicker *p = weakPicker;
        [p dismissAnimated:^{ [p removeFromSuperview]; }];
    };
    picker.onPick = ^(NSString *mid) {
        PACAddPicker *p = weakPicker;
        [p dismissAnimated:^{
            [p removeFromSuperview];
            UIViewController *o = weakOv;
            if (o) [[PACEditProxy shared] addModule:mid overlay:o];
        }];
    };
    [ov.view addSubview:picker];
    [picker presentAnimated];
}

- (void)addPageTap:(UIButton *)b {
    if (!gEditModeActive) return;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    PACEnsureUserPages();
    if (PACBasePageCount() + gPACUserPages >= kPACMaxPages) {
        PACShowToast(ov, @"You can't add more pages");
        return;
    }
    if (gHapticsEnabled) Haptic();
    gPACUserPages++;
    PACSaveUserPages();

    [PACC.shared installPageIndicatorOnOverlay:ov];
    PACPositionPageAddButton(ov);
    UIView *ind = [ov.view viewWithTag:kPageIndicatorTag];
    ind.hidden = NO;
    ind.alpha = 1.0;
    ind.userInteractionEnabled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ PACPositionPageAddButton(ov); });

    NSUInteger newPage = PACBasePageCount() + gPACUserPages - 1;
    CCAPageIndicator *indicator = (CCAPageIndicator *)ind;
    [indicator setCurrentPage:newPage forOverlay:ov];
    PACBringChromeToFront(ov);
    PACShowToast(ov, @"Page added. Tap Add a Control to fill it");
}

- (void)layersTap:(UIButton *)b {
    if (!gEditModeActive) return;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    PACEnsureUserPages();
    NSUInteger total = PACBasePageCount() + gPACUserPages;
    if (total < 2) return;
    if (gHapticsEnabled) Haptic();
    NSUInteger next = (NSUInteger)((gCurrentPage + 1) % (NSInteger)total);
    CCAPageIndicator *indicator = (CCAPageIndicator *)[ov.view viewWithTag:kPageIndicatorTag];
    [indicator setCurrentPage:next forOverlay:ov];
}

- (void)addModule:(NSString *)mid overlay:(UIViewController *)ov {
    PACCCrumb("addModule");
    if (!mid.length || !ov || !gEditModeActive) return;
    id prov = PACSettingsProvider();
    SEL get = NSSelectorFromString(@"orderedUserEnabledModuleIdentifiers");
    SEL set = NSSelectorFromString(@"setAndSaveOrderedUserEnabledModuleIdentifiers:");
    BOOL restoringConn = PACConnExplicitHidden(mid);
    if (restoringConn) PACSetHiddenFor(mid, NO);
    if (PACCBigKind(mid) == 3) { PACAddCloneOf(mid, ov); return; }
    if (PACCBigKind(mid) && !restoringConn) {
        BOOL onGrid = NO;
        for (UIViewController *m in ModuleControllers(ov)) if ([PACMid(m) isEqualToString:mid]) { onGrid = YES; break; }
        if (!onGrid && prov && [prov respondsToSelector:get]) {
            NSArray *cur = ((id (*)(id, SEL))objc_msgSend)(prov, get);
            onGrid = [cur isKindOfClass:NSArray.class] && [cur containsObject:mid];
        }
        BOOL onUserPage = (gCurrentPage > 0 && PACIsUserPage((NSUInteger)gCurrentPage));
        if (onGrid || (onUserPage && PACCBigKind(mid) == 2)) { PACAddCloneOf(mid, ov); return; }
    }
    if (!prov || ![prov respondsToSelector:get] || ![prov respondsToSelector:set]) {
        PACShowToast(ov, @"Couldn't add this control");
        PACLog(@"add %@: settings provider unavailable", mid);
        return;
    }

    PACEnsureStore();
    NSArray<NSNumber *> *known = PACKnownBaseSize(mid);
    NSUInteger w = known.count >= 2 ? known[0].unsignedIntegerValue : 1;
    NSUInteger h = known.count >= 2 ? known[1].unsignedIntegerValue : 1;
    gEditBaseSizes[mid] = known.count >= 2 ? known : @[@1, @1];
    [gEditSizes removeObjectForKey:mid];

    NSUInteger page = 0;
    BOOL placed = PACPlaceNewModule(mid, w, h, ov, &page);
    if (!placed) {
        PACEnsureUserPages();
        if (PACBasePageCount() + gPACUserPages < kPACMaxPages) {
            gPACUserPages++;
            PACSaveUserPages();
            [PACC.shared installPageIndicatorOnOverlay:ov];
            PACPositionPageAddButton(ov);
            placed = PACPlaceNewModule(mid, w, h, ov, &page);
        }
    }
    if (!placed) {
        PACShowToast(ov, @"No room left for another control");
        PACLog(@"add %@: no free cell", mid);
        return;
    }
    PACSaveStore();

    NSMutableArray *ids = [((id (*)(id, SEL))objc_msgSend)(prov, get) mutableCopy] ?: [NSMutableArray array];
    if (![ids containsObject:mid]) [ids addObject:mid];
    ((void (*)(id, SEL, id))objc_msgSend)(prov, set, ids);
    PACLog(@"add %@: saved (page %lu)", mid, (unsigned long)page);

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        PACLogMethods(NSClassFromString(@"CCUIModuleInstanceManager"));
        PACLogMethods(NSClassFromString(@"CCUIModuleCollectionViewController"));
        PACLogMethods(NSClassFromString(@"CCSModuleRepository"));
    });
    PACReloadModuleRepository();

    __weak UIViewController *weakOv = ov;
    NSString *name = PACNameForIdentifier(mid);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *o = weakOv;
        if (!o || !gEditModeActive) return;
        UIViewController *added = nil;
        for (UIViewController *m in ModuleControllers(o)) {
            if ([PACMid(m) isEqualToString:mid]) { added = m; break; }
        }
        PACLog(@"add %@: module visible = %d", mid, added != nil);
        if (!added) {
            PACShowToast(o, [NSString stringWithFormat:@"%@ added. It will appear when you reopen Control Center", name]);
            return;
        }
        [self relayout:o];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!gEditModeActive) return;
            for (UIViewController *m in ModuleControllers(o)) {
                PACApplyRadiusToModule(m);
                PACApplyChrome(m, o);
                PACRefreshPresentation(m, o);
            }
            PACBringChromeToFront(o);
            UIView *pop = added.view;
            pop.transform = CGAffineTransformMakeScale(0.4, 0.4);
            [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.8 options:0 animations:^{
                pop.transform = CGAffineTransformIdentity;
            } completion:nil];
            if (page != (NSUInteger)gCurrentPage) {
                CCAPageIndicator *pager = (CCAPageIndicator *)[o.view viewWithTag:kPageIndicatorTag];
                [pager setCurrentPage:page forOverlay:o];
                PACShowToast(o, [NSString stringWithFormat:@"%@ added to page %lu", name, (unsigned long)(page + 1)]);
            }
        });
    });
}

- (void)clonePan:(UIPanGestureRecognizer *)g {
    if (!gEditModeActive) return;
    NSString *key = objc_getAssociatedObject(g.view, kPACMidKey);
    if (![key hasPrefix:@"clone:"]) return;
    NSString *cid = [key substringFromIndex:6];
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    PACEnsureClones();
    NSMutableDictionary *cd = nil;
    for (NSMutableDictionary *c in gPACClones) if ([c[@"id"] isEqualToString:cid]) { cd = c; break; }
    if (!cd) return;
    PACRefreshGridConstants();
    if (g.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(g, kPACStartSzKey, @[cd[@"w"], cd[@"h"]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (gHapticsEnabled) Haptic();
    }
    NSArray *st = objc_getAssociatedObject(g, kPACStartSzKey);
    if (st.count < 2) return;
    if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:ov.view];
        NSInteger wantW = [st[0] integerValue] + (NSInteger)llround(t.x / (kPACStep * PACSS()));
        NSInteger wantH = [st[1] integerValue] + (NSInteger)llround(t.y / (kPACStep * PACSS()));
        NSUInteger w = 0, h = 0;
        PACCBigSnapSize(cd[@"mid"], wantW, wantH, &w, &h);
        // 0.8.160bd: a Music COPY (not merged with the original module) never goes down to 2x2: 4x1 / 4x2 is the smallest
        if (PACCBigKind(cd[@"mid"]) == 2 && w == 2 && h == 2) { w = 4; h = (wantH <= 1) ? 1 : 2; }
        if (!w || !h) return;
        if (w == [cd[@"w"] unsignedIntegerValue] && h == [cd[@"h"] unsignedIntegerValue]) return;
        if (!PACCloneFits(ov, cid, [cd[@"c"] unsignedIntegerValue], [cd[@"a"] unsignedIntegerValue], w, h)) {
            NSUInteger cc0 = [cd[@"c"] unsignedIntegerValue], ca0 = [cd[@"a"] unsignedIntegerValue];
            NSUInteger pg0 = ca0 / kPACStride, cr0 = ca0 % kPACStride;
            NSUInteger capRows = PACVisibleRowCap(ov) + 1;
            BOOL found = NO;
            NSUInteger bc = 0, br = 0;
            NSInteger best = NSIntegerMax;
            for (NSUInteger r = 0; r + h <= MIN(capRows, kPACRows); r++) {
                for (NSUInteger c = 0; c + w <= kPACCols; c++) {
                    if (!PACCloneFits(ov, cid, c, pg0 * kPACStride + r, w, h)) continue;
                    NSInteger d = labs((long)c - (long)cc0) + labs((long)r - (long)cr0);
                    if (d < best) { best = d; bc = c; br = r; found = YES; }
                }
            }
            if (!found) return;
            cd[@"c"] = @(bc);
            cd[@"a"] = @(pg0 * kPACStride + br);
        }
        cd[@"w"] = @(w);
        cd[@"h"] = @(h);
        if (gHapticsEnabled) Haptic();
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.4 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            PACCSyncClones(ov, NO);
        } completion:nil];
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        PACSaveClones();
        NSString *cmid = cd[@"mid"] ?: @"";
        int ck = PACCBigKind(cmid);
        if (g.state == UIGestureRecognizerStateEnded && (ck == 1 || ck == 2) &&
            [cd[@"w"] unsignedIntegerValue] == 2 && [cd[@"h"] unsignedIntegerValue] == 2 && PACConnHiddenFor(cmid)) {
            NSUInteger cc = [cd[@"c"] unsignedIntegerValue], ca = [cd[@"a"] unsignedIntegerValue];
            [gPACClones removeObject:cd];
            PACSaveClones();
            PACEnsureStore();
            [gEditSizes removeObjectForKey:cmid];
            PACSetOrigin(cmid, @[@(cc), @(ca)]);
            PACInvalidateOtherOrientationOriginForModule(cmid);
            PACSaveStore();
            PACSetHiddenFor(cmid, NO);
            PACCSyncClones(ov, NO);
            [self relayout:ov];
            PACSettleEditLayout(ov);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!gEditModeActive) return;
                for (UIViewController *m in ModuleControllers(ov)) {
                    PACApplyRadiusToModule(m);
                    PACApplyChrome(m, ov);
                    PACRefreshPresentation(m, ov);
                }
                PACBringChromeToFront(ov);
            });
        }
    }
}

- (void)resizePan:(UIPanGestureRecognizer *)g {
    if (!PACEditAllowed()) return;
    UIButton *btn = (UIButton *)g.view;
    NSString *mid = objc_getAssociatedObject(btn, kPACMidKey);
    if (!mid.length) return;
    PACRefreshGridConstants();
    gPACPendingResizeLastTouch = CACurrentMediaTime();
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        PACEnsureStore();
        NSUInteger sw = 1, sh = 1;
        PACEffectiveSize(mid, &sw, &sh);
        objc_setAssociatedObject(g, kPACStartSzKey, @[@(sw), @(sh)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        gPACPendingResizeID = [mid copy];
        gPACPendingResizeSize = (CCUILayoutSize){sw, sh};
        // 0.8.160: free resize - the module frame follows the finger, the grid only snaps on release
        gPACFreeActive = NO;
        for (UIViewController *fm in ModuleControllers(ov)) {
            if (![PACMid(fm) isEqualToString:mid] || !fm.view.superview) continue;
            // the collection view positions the module wrapper (the ancestor directly inside it), so that is the view that must follow the finger
            UIView *fvw = fm.view, *colv = ModuleCollection(ov).view;
            for (int up = 0; fvw.superview && fvw.superview != colv && up < 6; up++) fvw = fvw.superview;
            if (fvw.superview != colv) fvw = fm.view;
            gPACFreeVC = fm; gPACFreeView = fvw; gPACFreeMid = [mid copy];
            // the controller view must not follow the wrapper while it is dragged (it would relayout the whole module content on every touch)
            gPACFreeMV = fm.view; gPACFreeMVMask = fm.view.autoresizingMask;
            if (fm.view != fvw) fm.view.autoresizingMask = UIViewAutoresizingNone;
            gPACFreeFrame = fvw.frame;
            gPACFreeCandW = sw; gPACFreeCandH = sh;
            gPACFreeMaxW = sw; gPACFreeMaxH = sh;
            memset(gPACFreeOK, 0, sizeof(gPACFreeOK));
            for (NSUInteger fw = 1; fw <= 4; fw++) for (NSUInteger fh = 1; fh <= 8; fh++) {
                BOOL okF = PACSizeAllowedFor(mid, fw, fh) && PACResizeFeasible(ov, mid, fw, fh);
                gPACFreeOK[fw][fh] = okF;
                if (okF) { gPACFreeMaxW = MAX(gPACFreeMaxW, fw); gPACFreeMaxH = MAX(gPACFreeMaxH, fh); }
            }
            if (sw <= 4 && sh <= 8) gPACFreeOK[sw][sh] = YES;
            objc_setAssociatedObject(g, kPACFreeStartKey, [NSValue valueWithCGRect:fvw.frame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
        if (gHapticsEnabled) Haptic();

    } else if (g.state == UIGestureRecognizerStateChanged) {
        NSArray<NSNumber *> *s = objc_getAssociatedObject(g, kPACStartSzKey);
        if (s.count < 2) return;
        NSUInteger sw = s[0].unsignedIntegerValue, sh = s[1].unsignedIntegerValue;
        CGPoint t = [g translationInView:ov.view];
        CCUILayoutSize next = PACResizeCandidate(mid, sw, sh, t);
        if (!PACSizeAllowedFor(mid, next.width, next.height)) {
            next = gPACPendingResizeSize;
        }
        if (!(next.width <= 4 && next.height <= 8 && gPACFreeOK[next.width][next.height])) {
            // no room for this size: take the nearest size that fits (the current size when the page is full)
            CGFloat bestD = CGFLOAT_MAX; CCUILayoutSize bs = (CCUILayoutSize){sw, sh};
            for (NSUInteger fw = 1; fw <= 4; fw++) for (NSUInteger fh = 1; fh <= 8; fh++) {
                if (!gPACFreeOK[fw][fh]) continue;
                CGFloat dw = (CGFloat)fw - (CGFloat)next.width, dh = (CGFloat)fh - (CGFloat)next.height, d = dw * dw + dh * dh;
                if (d < bestD) { bestD = d; bs = (CCUILayoutSize){fw, fh}; }
            }
            next = bs;
        }
        NSValue *fsv = objc_getAssociatedObject(g, kPACFreeStartKey);
        if (fsv && gPACFreeView && gPACFreeView.superview) {
            CGRect f0 = fsv.CGRectValue;
            UIView *fcv = gPACFreeView.superview;
            CGFloat minS = kPACCell;
            CGFloat maxW = MAX(minS, CGRectGetWidth(fcv.bounds) - CGRectGetMinX(f0));
            // the free frame cannot grow past the biggest size this module may have (a 1x1 module stops at 2x2)
            NSUInteger capW = 4, capH = 4;
            if (PACCBigKind(mid)) { capW = 4; capH = 8; }
            else {
                NSArray<NSNumber *> *cb = gEditBaseSizes[mid];
                if (!cb) cb = PACKnownBaseSize(mid);
                if (cb.count >= 2 && cb[0].unsignedIntegerValue == 1 && cb[1].unsignedIntegerValue == 1) { capW = 2; capH = 2; }
            }
            capW = MIN(capW, gPACFreeMaxW); capH = MIN(capH, gPACFreeMaxH);
            CGFloat capWpx = ((CGFloat)capW * kPACStep - kPACgap);
            CGFloat capHpx = ((CGFloat)capH * kPACStep - kPACgap);
            CGFloat ssc = MAX(0.5, (CGFloat)PACSS());
            CGFloat nw = MAX(minS, MIN(MIN(maxW, capWpx), CGRectGetWidth(f0) + t.x / ssc));
            CGFloat nh = MAX(minS, MIN(capHpx, CGRectGetHeight(f0) + t.y / ssc));
            gPACFreeFrame = CGRectMake(f0.origin.x, f0.origin.y, nw, nh);
            gPACFreeCandW = next.width; gPACFreeCandH = next.height;
            gPACFreeActive = YES;
            if (gPACFreeView.layer.animationKeys.count) [gPACFreeView.layer removeAllAnimations];
            PACCFreeResizeApplyFrame();
        }
        if (next.width != gPACPendingResizeSize.width ||
            next.height != gPACPendingResizeSize.height) {
            gPACPendingResizeSize = next;
            // 0.8.160: the grid reflow (arrangement, glass hold, spring relayout, ghost) is heavy and the dragged frame already follows the
            // finger, so it is debounced: it only runs once the candidate size has stayed the same for a moment (and at release via commit).
            static NSUInteger sResizeToken = 0;
            NSUInteger tok = ++sResizeToken;
            NSString *midC = [mid copy];
            CCUILayoutSize nextC = next;
            __weak typeof(self) wself = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                typeof(self) self = wself;   // shadow for the moved body
                if (!self || tok != sResizeToken || !gPACPendingResizeID || ![gPACPendingResizeID isEqualToString:midC]) return;
                if (gPACPendingResizeSize.width != nextC.width || gPACPendingResizeSize.height != nextC.height) return;
                CCUILayoutSize next = nextC; NSString *mid = midC;
            NSArray<NSNumber *> *cur = PACGetOrigin(mid);
            if (cur.count >= 2) {
                NSUInteger cCol = cur[0].unsignedIntegerValue;
                NSUInteger cAbs = cur[1].unsignedIntegerValue;
                NSUInteger cRow = cAbs % kPACStride;
                [self computeArrangementForMid:mid
                                           col:cCol
                                           row:cRow
                                             w:next.width
                                             h:next.height
                                       overlay:ov];
            }

                    PACHoldAllGlass(ov, 1.0);
            if (PACCLIQIsActive()) PACSpringRelayout(ov, ^{ [self relayout:ov]; });
            else [self relayout:ov];
            PACSettleEditLayout(ov);
            PACGhostPreview(ov, mid, next.width, next.height);
            });
        }

    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        CCUILayoutSize p = gPACPendingResizeSize;
        gPACFreeActive = NO;
        if (gPACFreeBlurHost) { if (gPACFreeBlurOn) PACCBigBlurView(gPACFreeBlurHost, 5.0, 0.0, 0.2, YES); else PACCBigBlurView(gPACFreeBlurHost, 0.0, 0.0, 0.01, YES); gPACFreeBlurHost = nil; }
        gPACFreeBlurOn = NO;
        if (gPACFreeMV) { gPACFreeMV.autoresizingMask = gPACFreeMVMask; gPACFreeMV = nil; }
        {
            UIViewController *endVC = gPACFreeVC;
            for (int k = 0; k < 12; k++) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.05 + 0.12 * k) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PACEnforceCC18Glyph(endVC); });
            }
        }
        UIView *freeV = gPACFreeView; CGRect freeF = gPACFreeFrame;
        CGRect freeStart = [(NSValue *)objc_getAssociatedObject(g, kPACFreeStartKey) CGRectValue];
        gPACFreeView = nil; gPACFreeVC = nil; gPACFreeMid = nil;
        gPACPendingResizeID = nil;
        gPACPendingResizeSize = (CCUILayoutSize){0, 0};
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PACGhostDrop(); });
        if (g.state == UIGestureRecognizerStateEnded && p.width && p.height &&
            PACSizeAllowedFor(mid, p.width, p.height)) {
            int bk = PACCBigKind(mid);
            BOOL bigNow = (bk == 1 && p.width >= 4 && p.height >= 4);
            [self commitResize:mid w:p.width h:p.height overlay:ov];
            if (bigNow && !PACIsLandscape()) {
                NSUInteger wantW = p.width, wantH = p.height;
                NSUInteger epochAtCommit = gPACEditEpoch;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (epochAtCommit != gPACEditEpoch || !gEditModeActive || PACIsLandscape()) return;
                    if (PACConnHiddenFor(mid)) return;
                    NSUInteger ew = 1, eh = 1;
                    PACEffectiveSize(mid, &ew, &eh);
                    NSArray<NSNumber *> *oo = PACGetOrigin(mid);
                    if (ew != wantW || eh != wantH || oo.count < 2) return;
                    PACEnsureClones();
                    NSString *cid = [NSString stringWithFormat:@"%llx", (unsigned long long)(CACurrentMediaTime() * 1000.0)];
                    [gPACClones addObject:[@{@"id": cid, @"mid": mid, @"c": oo[0], @"a": oo[1], @"w": @(wantW), @"h": @(wantH)} mutableCopy]];
                    PACSaveClones();
                    PACEnsureStore();
                    PACSetOrigin(mid, nil);
                    [gEditSizes removeObjectForKey:mid];
                    PACInvalidateOtherOrientationOriginForModule(mid);
                    PACSaveStore();
                    PACSetHiddenFor(mid, YES);
                    PACCSyncClones(ov, NO);
                    UIView *cl = nil;
                    for (UIView *sv in ModuleCollection(ov).view.subviews) {
                        if (sv.tag == kPACCloneTag && [objc_getAssociatedObject(sv, kPACCloneIDKey) isEqualToString:cid]) { cl = sv; break; }
                    }
                    if (cl) cl.alpha = 1.0;
                    [self relayout:ov];
                    PACSettleEditLayout(ov);
                    PACCSyncClones(ov, NO);
                });
            }
        }
        objc_setAssociatedObject(g, kPACStartSzKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(g, kPACFreeStartKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self relayout:ov];
        PACSettleEditLayout(ov);
        // 0.8.160: after a free resize glide from where the finger left the frame to the snapped size
        if (freeV && freeV.superview && !CGRectIsEmpty(freeF)) {
            CGRect fin = freeV.frame;
            if (CGRectEqualToRect(fin, freeF) && p.width && p.height && !CGRectIsEmpty(freeStart)) {
                // layout did not move the module back: snap to the candidate size at the original origin
                fin = CGRectMake(freeStart.origin.x, freeStart.origin.y,
                                 ((CGFloat)p.width * kPACStep - kPACgap), ((CGFloat)p.height * kPACStep - kPACgap));
            }
            if (!CGRectEqualToRect(fin, freeF)) {
                freeV.frame = freeF;
                [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.0
                                    options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ freeV.frame = fin; [freeV layoutIfNeeded]; } completion:nil];
            }
        }
        NSUInteger epochAtResizeEnd = gPACEditEpoch;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (epochAtResizeEnd != gPACEditEpoch) return;
            if (!gEditModeActive) return;
            for (UIViewController *m in ModuleControllers(ov)) {
                PACApplyRadiusToModule(m);
                PACApplyChrome(m, ov);
                PACRefreshPresentation(m, ov);
            }
            UIView *shield = [ov.view viewWithTag:kPACShieldTag];
            if (shield) [ov.view bringSubviewToFront:shield];
            for (UIViewController *m in ModuleControllers(ov)) {
                UIButton *rm = objc_getAssociatedObject(m.view, kPACRemoveKey);
                UIButton *rz = objc_getAssociatedObject(m.view, kPACResizeKey);
                if (rm) [ov.view bringSubviewToFront:rm];
                if (rz) [ov.view bringSubviewToFront:rz];
                UIView *pr = objc_getAssociatedObject(m.view, kPACPresKey);
                if (pr) [ov.view bringSubviewToFront:pr];
            }
            UIView *rp = [ov.view viewWithTag:kPACResetTag];
            if (rp) [ov.view bringSubviewToFront:rp];
            { UIView *pacA = [ov.view viewWithTag:kPACAddTag]; if (pacA) [ov.view bringSubviewToFront:pacA];
              UIView *pacP = [ov.view viewWithTag:kPACPickerTag]; if (pacP) [ov.view bringSubviewToFront:pacP]; }
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.62 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (epochAtResizeEnd != gPACEditEpoch) return;
            if (!gEditModeActive) return;
            for (UIViewController *m in ModuleControllers(ov)) {
                PACApplyRadiusToModule(m);
                PACRefreshPresentation(m, ov);
                PACResyncGlass(m);
            }
            PACDumpGlassTree(ov, mid);
        });
    }
}

- (void)commitResize:(NSString *)mid w:(NSUInteger)w h:(NSUInteger)h overlay:(UIViewController *)ov {
    PACEnsureStore();
    if (!PACSizeAllowedFor(mid, w, h)) return;
    PACHoldAllGlass(ov, 1.0);

    NSArray<NSNumber *> *o = PACGetOrigin(mid);
    if (o.count < 2) return;
    NSUInteger col = o[0].unsignedIntegerValue;
    NSUInteger absRow = o[1].unsignedIntegerValue;
    NSUInteger page = absRow / kPACStride;
    NSUInteger row = absRow % kPACStride;
    if (col + w > kPACCols) w = kPACCols - col;
    if (row + h > kPACRows) h = kPACRows - row;
    if (!PACSizeAllowedFor(mid, w, h)) return;

    NSUInteger capR = PACVisibleRowCap(ov);

    NSMutableDictionary<NSString *, NSValue *> *snapshot = [NSMutableDictionary dictionary];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *oid = PACMid(m);
        if (!oid.length || [oid isEqualToString:mid]) continue;
        NSArray<NSNumber *> *oo = PACGetOrigin(oid);
        if (oo.count < 2) continue;
        NSUInteger oc = oo[0].unsignedIntegerValue;
        NSUInteger oa = oo[1].unsignedIntegerValue;
        if (oa / kPACStride != page) continue;
        NSUInteger orow = oa % kPACStride;
        NSUInteger ow = 1, oh = 1;
        PACEffectiveSize(oid, &ow, &oh);
        PACRect r = {oc, orow, ow, oh};
        snapshot[oid] = [NSValue value:&r withObjCType:@encode(PACRect)];
    }

    BOOL resolved = NO;

    if (row + h <= capR + 1) {
        PACRect targetRect = {col, row, w, h};

        NSMutableDictionary<NSString *, NSValue *> *placed =
            [NSMutableDictionary dictionaryWithDictionary:snapshot];

        NSMutableArray<NSString *> *colliders = [NSMutableArray array];
        for (NSString *oid in snapshot) {
            PACRect other = {};
            [snapshot[oid] getValue:&other];
            if (PACRectsOverlap(targetRect, other)) [colliders addObject:oid];
        }
        for (NSString *oid in colliders) [placed removeObjectForKey:oid];
        placed[mid] = [NSValue value:&targetRect withObjCType:@encode(PACRect)];

        [colliders sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            PACRect ra = {}, rb = {};
            [snapshot[a] getValue:&ra];
            [snapshot[b] getValue:&rb];
            if (ra.r != rb.r) return ra.r < rb.r ? NSOrderedAscending : NSOrderedDescending;
            if (ra.c != rb.c) return ra.c < rb.c ? NSOrderedAscending : NSOrderedDescending;
            return [a compare:b];
        }];

        BOOL allFit = YES;
        for (NSString *oid in colliders) {
            PACRect orig = {};
            [snapshot[oid] getValue:&orig];
            NSUInteger cMaxRow = (capR + 1 >= orig.h) ? (capR - orig.h + 1) : 0;
            NSUInteger nc = 0, nr = 0;
            if (!PACFindFreeCellFor(placed, orig.c, orig.r, orig.w, orig.h, cMaxRow, &nc, &nr)) {
                allFit = NO;
                break;
            }
            PACRect np = {nc, nr, orig.w, orig.h};
            placed[oid] = [NSValue value:&np withObjCType:@encode(PACRect)];
        }

        if (allFit) {
            resolved = YES;
            gEditSizes[mid] = @[@(w), @(h)];
            for (NSString *oid in placed) {
                PACRect r = {};
                [placed[oid] getValue:&r];
                PACSetOrigin(oid, @[@(r.c), @(page * kPACStride + r.r)]);
            }
        }
    }

    if (!resolved) {
        NSMutableDictionary<NSString *, NSValue *> *placed =
            [NSMutableDictionary dictionaryWithDictionary:snapshot];
        NSUInteger cMaxRow = (capR + 1 >= h) ? (capR - h + 1) : 0;
        NSUInteger newCol = 0, newRow = 0;
        if (!PACFindFreeCellFor(placed, col, row, w, h, cMaxRow, &newCol, &newRow)) return;
        gEditSizes[mid]   = @[@(w), @(h)];
        PACSetOrigin(mid, @[@(newCol), @(page * kPACStride + newRow)]);
    }

    PACInvalidateOtherOrientationOriginForModule(mid);
    PACSaveStore();

    NSMutableSet<NSString *> *resized = objc_getAssociatedObject(UIApplication.sharedApplication, kPACResizedSetKey);
    if (!resized) {
        resized = [NSMutableSet set];
        objc_setAssociatedObject(UIApplication.sharedApplication, kPACResizedSetKey, resized, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [resized addObject:mid];

    if (PACCLIQIsActive()) {
        PACSpringRelayout(ov, nil);
    }

    for (UIViewController *m in ModuleControllers(ov)) {
        if (![PACMid(m) isEqualToString:mid]) continue;
        id contentModule = nil;
        @try { contentModule = [m valueForKey:@"module"]; } @catch (__unused NSException *e) {}
        id ctx = nil;
        @try { ctx = [contentModule valueForKey:@"contentModuleContext"]; } @catch (__unused NSException *e) {}
        if ([ctx respondsToSelector:NSSelectorFromString(@"requestLayoutSizeUpdate")]) {
            if (PACCLIQIsActive()) {
                [UIView performWithoutAnimation:^{ ((void (*)(id, SEL))objc_msgSend)(ctx, NSSelectorFromString(@"requestLayoutSizeUpdate")); }];
            } else {
                ((void (*)(id, SEL))objc_msgSend)(ctx, NSSelectorFromString(@"requestLayoutSizeUpdate"));
            }
        }
        break;
    }
}

- (void)removeTap:(UIButton *)b {
    if (!gEditModeActive) return;
    NSString *mid = objc_getAssociatedObject(b, kPACMidKey);
    if (!mid.length) return;
    if (gHapticsEnabled) Haptic();

    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;

    if ([mid hasPrefix:@"clone:"]) {
        NSString *cid = [mid substringFromIndex:6];
        PACEnsureClones();
        for (NSMutableDictionary *cd in [gPACClones copy]) if ([cd[@"id"] isEqualToString:cid]) [gPACClones removeObject:cd];
        PACSaveClones();
        for (UIView *sv in ModuleCollection(ov).view.subviews) {
            if (sv.tag == kPACCloneTag && [objc_getAssociatedObject(sv, kPACCloneIDKey) isEqualToString:cid]) {
                PACRemoveCloneChrome(sv);
                [UIView animateWithDuration:0.24 animations:^{ sv.transform = CGAffineTransformMakeScale(0.35, 0.35); sv.alpha = 0.0; }
                                 completion:^(BOOL f) { [sv removeFromSuperview]; }];
            }
        }
        return;
    }

    UIViewController *victim = nil;
    for (UIViewController *m in ModuleControllers(ov)) {
        if ([PACMid(m) isEqualToString:mid]) { victim = m; break; }
    }
    UIView   *victimBorder = victim ? objc_getAssociatedObject(victim.view, kPACBorderKey) : nil;
    UIButton *victimRM     = victim ? objc_getAssociatedObject(victim.view, kPACRemoveKey) : nil;
    UIButton *victimRZ     = victim ? objc_getAssociatedObject(victim.view, kPACResizeKey) : nil;

    if (victim) {
        [UIView animateWithDuration:0.24
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseIn |
                                    UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            CGAffineTransform s = CGAffineTransformMakeScale(0.35, 0.35);
            victim.view.transform   = s;  victim.view.alpha   = 0.0;
            victimBorder.transform  = s;  victimBorder.alpha  = 0.0;
            victimRM.transform      = s;  victimRM.alpha      = 0.0;
            victimRZ.transform      = s;  victimRZ.alpha      = 0.0;
        } completion:nil];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.24 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id prov = PACSettingsProvider();
        SEL get = NSSelectorFromString(@"orderedUserEnabledModuleIdentifiers");
        SEL set = NSSelectorFromString(@"setAndSaveOrderedUserEnabledModuleIdentifiers:");

        NSUInteger visibleCount = 0;
        for (UIViewController *m in ModuleControllers(ov)) {
            if (PACMid(m).length) visibleCount++;
        }
        NSArray *enabledNow = [prov respondsToSelector:get] ? ((id (*)(id, SEL))objc_msgSend)(prov, get) : nil;
        NSUInteger enabledCount = [enabledNow isKindOfClass:NSArray.class] ? enabledNow.count : 0;
        BOOL slide = PACIsNonNotchedDevice() && (visibleCount == 12 || enabledCount == 12);
        NSDictionary<NSString *, NSValue *> *oldFrames = slide ? PACCaptureModuleFrames(ov, mid) : nil;

        if ([mid isEqualToString:@"com.apple.control-center.ConnectivityModule"]) {
            PACSetHiddenFor(mid, YES);
        } else if ([prov respondsToSelector:get] && [prov respondsToSelector:set]) {
            NSArray *ids = ((id (*)(id, SEL))objc_msgSend)(prov, get);
            NSMutableArray *mut = [ids mutableCopy];
            [mut removeObject:mid];
            ((void (*)(id, SEL, id))objc_msgSend)(prov, set, mut);
        }

        PACEnsureStore();
        PACSetOrigin(mid, nil);
        [gEditSizes removeObjectForKey:mid];
        PACInvalidateOtherOrientationOriginForModule(mid);
        PACSaveStore();

        if (victim) PACStripChrome(victim);
        if (victim && PACConnHiddenFor(mid)) victim.view.transform = CGAffineTransformIdentity;
        [victimBorder removeFromSuperview];
        [victimRM removeFromSuperview];
        [victimRZ removeFromSuperview];

        [self compactGridAfterRemoval:ov];
        [self relayout:ov];

        NSTimeInterval settleDelay = 0.45;
        if (slide) {
            PACSlideModules(ov, oldFrames);
            PACAnimateChromeRefreshExcluding(ov, mid);
            PACSettleEditLayoutEx(ov, NO);
            CFTimeInterval startedAt = CACurrentMediaTime();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!gEditModeActive) return;
                if (CACurrentMediaTime() - startedAt > 0.1) return;
                if (PACSlideModules(ov, oldFrames)) PACAnimateChromeRefreshExcluding(ov, mid);
            });
            settleDelay = MAX(settleDelay, PACResizeSpec().duration + 0.08);
        } else {
            PACSettleEditLayout(ov);
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(settleDelay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (!gEditModeActive) return;
            for (UIViewController *m in ModuleControllers(ov)) {
                PACApplyRadiusToModule(m);
                PACApplyChrome(m, ov);
                PACRefreshPresentation(m, ov);
            }
            UIView *shield = [ov.view viewWithTag:kPACShieldTag];
            if (shield) [ov.view bringSubviewToFront:shield];
            for (UIViewController *m in ModuleControllers(ov)) {
                UIButton *rm = objc_getAssociatedObject(m.view, kPACRemoveKey);
                UIButton *rz = objc_getAssociatedObject(m.view, kPACResizeKey);
                if (rm) [ov.view bringSubviewToFront:rm];
                if (rz) [ov.view bringSubviewToFront:rz];
                UIView *pr = objc_getAssociatedObject(m.view, kPACPresKey);
                if (pr) [ov.view bringSubviewToFront:pr];
            }
            UIView *rp = [ov.view viewWithTag:kPACResetTag];
            if (rp) [ov.view bringSubviewToFront:rp];
            { UIView *pacA = [ov.view viewWithTag:kPACAddTag]; if (pacA) [ov.view bringSubviewToFront:pacA];
              UIView *pacP = [ov.view viewWithTag:kPACPickerTag]; if (pacP) [ov.view bringSubviewToFront:pacP]; }
        });
    });
}

- (void)resetTap:(UIButton *)b {
    if (!gEditModeActive) return;
    PACRefreshGridConstants();
    gPACEditEpoch++;
    NSUInteger epochAtReset = gPACEditEpoch;
    gEditModeEnteredAt = CACurrentMediaTime();
    gPACPendingResizeID = nil;
    gPACPendingResizeSize = (CCUILayoutSize){0, 0};
    gPACPendingResizeLastTouch = 0;
    if (gHapticsEnabled) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [gen prepare];
        [gen impactOccurred];
    }

    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;

    for (UIViewController *m in ModuleControllers(ov)) {
        PACEnsureBaseSize(m, ov);
    }

    NSArray<NSString *> *ordered = PACProviderOrderedIdentifiers();

    PACEnsureStore();
    NSString *prefix = PACIsLandscape() ? @"L|" : @"P|";
    for (NSString *key in [gEditOrigins.allKeys copy]) {
        if ([key hasPrefix:prefix]) [gEditOrigins removeObjectForKey:key];
    }
    [gEditSizes removeAllObjects];
    PACEnsureClones();
    [gPACClones removeAllObjects];
    PACSaveClones();
    PACEnsureUserPages();
    gPACUserPages = MIN((NSUInteger)2, kPACMaxPages > PACBasePageCount() ? kPACMaxPages - PACBasePageCount() : (NSUInteger)0);
    PACSaveUserPages();
    PACSetFlag(CFSTR("SeedClonesPending"));
    PACCSyncClones(ov, NO);

    NSMutableDictionary<NSString *, NSValue *> *placed = [NSMutableDictionary dictionary];

    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    if (ordered.count) [ids addObjectsFromArray:ordered];
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        if (![ids containsObject:mid]) [ids addObject:mid];
    }

    NSUInteger perPage = kPACRows;
    for (NSString *mid in ids) {
        NSArray<NSNumber *> *base = gEditBaseSizes[mid];
        if (base.count < 2) base = PACKnownBaseSize(mid);
        if (base.count < 2) continue;
        NSUInteger w = base[0].unsignedIntegerValue;
        NSUInteger h = base[1].unsignedIntegerValue;
        if (w == 0 || h == 0 || w > kPACCols || h > kPACRows) continue;

        BOOL found = NO;
        for (NSUInteger page = 0; page < 4 && !found; page++) {
            NSUInteger maxR = kPACRows - h;
            NSUInteger maxC = kPACCols - w;
            for (NSUInteger r = 0; r <= maxR && !found; r++) {
                for (NSUInteger c = 0; c <= maxC; c++) {
                    PACRect t = {c, r, w, h};
                    BOOL ok = YES;
                    for (NSValue *v in placed.allValues) {
                        PACRect o = {};
                        [v getValue:&o];
                        if (PACRectsOverlap(t, o)) { ok = NO; break; }
                    }
                    if (!ok) continue;
                    PACRect copy = t;
                    placed[mid] = [NSValue value:&copy withObjCType:@encode(PACRect)];
                    PACSetOrigin(mid, @[@(c), @(page * perPage + r)]);
                    found = YES;
                    break;
                }
            }
        }
    }
    PACSaveStore();

    for (UIViewController *m in ModuleControllers(ov)) PACStripChrome(m);
    UIView *hint = [ov.view viewWithTag:kPACHintTag];
    hint.hidden = YES;

    [UIView animateWithDuration:0.10 animations:^{
        b.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(__unused BOOL f) {
        [UIView animateWithDuration:0.18 delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ b.transform = CGAffineTransformIdentity; }
                         completion:nil];
    }];

    [self relayout:ov];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (epochAtReset != gPACEditEpoch) return;
        if (!gEditModeActive) return;
        for (UIViewController *m in ModuleControllers(ov)) {
            PACApplyRadiusToModule(m);
            PACApplyChrome(m, ov);
            PACRefreshPresentation(m, ov);
        }
        UIView *shield = [ov.view viewWithTag:kPACShieldTag];
        if (shield) [ov.view bringSubviewToFront:shield];
        for (UIViewController *m in ModuleControllers(ov)) {
            UIButton *rm = objc_getAssociatedObject(m.view, kPACRemoveKey);
            UIButton *rz = objc_getAssociatedObject(m.view, kPACResizeKey);
            if (rm) [ov.view bringSubviewToFront:rm];
            if (rz) [ov.view bringSubviewToFront:rz];
            UIView *pr = objc_getAssociatedObject(m.view, kPACPresKey);
            if (pr) [ov.view bringSubviewToFront:pr];
        }
        [ov.view bringSubviewToFront:b];
    });
}

@end

static NSDictionary *PACCC18GlyphInfo(NSString *mid) {
    NSString *l = mid.lowercaseString;
    if ([l containsString:@"flashlight"]) return @{@"sf": @"flashlight.off.fill", @"sfOn": @"flashlight.on.fill"};
    if ([l containsString:@"vpn"]) return @{@"draw": @"vpn"};
    if ([l containsString:@"camera"]) return @{@"png": @"camera.fill"};
    if ([l containsString:@"calculator"]) return @{@"png": @"calculator.fill"};
    if ([l containsString:@"alarm"]) return @{@"png": @"alarm.fill"};
    if ([l containsString:@"stopwatch"]) return @{@"png": @"stopwatch"};
    if ([l containsString:@"magnifier"]) return @{@"png": @"plus.magnifyingglass"};
    if ([l containsString:@"qrcode"] || [l containsString:@"scancode"]) return @{@"png": @"qrcode.viewfinder"};
    if ([l containsString:@"wallet"]) return @{@"png": @"wallet.fill"};
    if ([l containsString:@"voicememo"]) return @{@"png": @"waveform"};
    if ([l containsString:@"appletvremote"] || [l containsString:@"tvremote"]) return @{@"png": @"appletvremote.gen4.fill"};
    if ([l containsString:@"guidedaccess"]) return @{@"png": @"lock.circle.dotted"};
    if (!gCC18Animated) return nil;
    if ([l containsString:@"lowpower"]) return @{@"pkg": @"LowPower", @"on": @"enabled", @"c": @[@1.0, @0.8, @0.0]};
    if ([l containsString:@"orientation"]) return @{@"pkg": @"OrientationLock", @"on": @"locked", @"off": @"unlocked", @"c": @[@1.0, @0.27, @0.23]};
    if ([l containsString:@"mutemodule"] || [l hasSuffix:@".mute"]) return @{@"pkg": @"Mute", @"on": @"silent", @"off": @"ringer", @"c": @[@1.0, @0.27, @0.23]};
    if ([l containsString:@"mirror"]) return @{@"pkg": @"Mirroring", @"on": @"on", @"off": @"off", @"c": @[@0.04, @0.52, @1.0]};
    if ([l containsString:@"shazam"] || [l containsString:@"musicrecognition"]) return @{@"pkg": @"Shazam", @"on": @"On", @"off": @"Off", @"c": @[@0.04, @0.52, @1.0]};
    if ([l containsString:@"screencapture"] || [l containsString:@"replaykit"]) return @{@"pkg": @"replaykit", @"on": @"recording", @"off": @"disabled", @"c": @[@1.0, @0.23, @0.19]};
    return nil;
}

static NSURL *PACCC18PackageURL(NSString *pkg) {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    Dl_info info;
    if (dladdr((const void *)&PACCC18PackageURL, &info) && info.dli_fname) {
        NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
        NSString *lib = [[dir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        [dirs addObject:[lib stringByAppendingPathComponent:@"Application Support/CCock26/Packages"]];
        NSString *full = [NSString stringWithUTF8String:info.dli_fname];
        for (NSString *marker in @[@"/Library/", @"/usr/lib/"]) {
            NSRange rg = [full rangeOfString:marker];
            if (rg.location != NSNotFound) {
                NSString *root = [full substringToIndex:rg.location];
                [dirs addObject:[root stringByAppendingString:@"/Library/Application Support/CCock26/Packages"]];
            }
        }
    }
    [dirs addObject:@"/var/jb/Library/Application Support/CCock26/Packages"];
    [dirs addObject:@"/Library/Application Support/CCock26/Packages"];
    for (NSString *d in dirs) {
        NSString *path = [d stringByAppendingPathComponent:[pkg stringByAppendingString:@".ca"]];
        if ([NSFileManager.defaultManager fileExistsAtPath:path]) return [NSURL fileURLWithPath:path isDirectory:YES];
    }
    return nil;
}

static UIView *PACCC18MakePackageView(NSString *pkg) {
    @try {
        NSURL *u = PACCC18PackageURL(pkg);
        if (!u) return nil;
        NSBundle *bundle = [NSBundle bundleWithURL:[u URLByDeletingLastPathComponent]];
        Class dc = NSClassFromString(@"CCUICAPackageDescription");
        Class vc = NSClassFromString(@"CCUICAPackageView");
        SEL ds = NSSelectorFromString(@"descriptionForPackageNamed:inBundle:");
        SEL ps = NSSelectorFromString(@"setPackageDescription:");
        if (!bundle || !dc || !vc || ![dc respondsToSelector:ds]) return nil;
        id desc = ((id (*)(id, SEL, NSString *, NSBundle *))objc_msgSend)(dc, ds, pkg, bundle);
        if (!desc) return nil;
        UIView *v = [[vc alloc] init];
        if (![v respondsToSelector:ps]) return nil;
        ((void (*)(id, SEL, id))objc_msgSend)(v, ps, desc);
        return v;
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static const void *kPACFlatSrcKey = &kPACFlatSrcKey;
static const void *kPACCC18StateKey = &kPACCC18StateKey;
static const void *kPACCC18MidKey = &kPACCC18MidKey;
static const void *kPACCC18LastMidKey = &kPACCC18LastMidKey;
static void PACApplyCC18Glyph(UIView *buttonView, NSString *mid, BOOL expanded);
static const void *kPACCC18HiddenKey = &kPACCC18HiddenKey;

static void PACCC18HideExtraGlyphs(UIView *buttonView, BOOL hide) {
    NSMutableArray<UIView *> *hid = objc_getAssociatedObject(buttonView, kPACCC18HiddenKey);
    if (!hide) {
        for (UIView *v in hid) v.alpha = 1.0;
        objc_setAssociatedObject(buttonView, kPACCC18HiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!hid) {
        hid = [NSMutableArray array];
        objc_setAssociatedObject(buttonView, kPACCC18HiddenKey, hid, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGSize bs = buttonView.bounds.size;
    CGFloat mn = MIN(bs.width, bs.height);
    for (UIView *v in buttonView.subviews) {
        if (v.tag != 0) continue;
        CGSize vs = v.bounds.size;
        if (vs.width < 8.0 || vs.height < 8.0) continue;
        if (vs.width < mn * 0.85 && vs.height < mn * 0.85) {
            v.alpha = 0.0;
            if (![hid containsObject:v]) [hid addObject:v];
        }
    }
}

// 0.8.160: the stock glyph comes back (centred) after a resize / relayout at 2x2 and bigger; keep it hidden while our CC18 icon exists.
// Every button view that carries a CC18 icon is registered; a light timer re-hides the stock glyph on the big ones.
static CGPoint PACCC18GlyphCenter(UIView *bv, NSString *mid) {
    CGSize bs = bv.bounds.size;
    BOOL resized = PACWasResizedFromOneByOne(mid);
    BOOL wideBtn = bs.width > bs.height * 1.25;
    CGPoint c = (resized || wideBtn) ? CGPointMake(MIN(bs.width, bs.height) * 0.5, bs.height * 0.5) : CGPointMake(bs.width * 0.5, bs.height * 0.5);
    if (bs.width > kPACCell * 1.5 && bs.height > kPACCell * 1.5) c = CGPointMake(kPACCell * 0.5, kPACCell * 0.5);   // 2x2 and bigger: icon always top-left
    return c;
}
static NSHashTable<UIView *> *sPACGlyphReg;
static void PACEnforceGlyphBV(UIView *bv) {
    if (!bv || !bv.window) return;
    if (PACCLIQGlassOn()) {
        // LiquidAss re-creates its LGLiveBackdropView after a module was opened and closed: remove it again (our own glass stays)
        UIView *root = bv;
        for (UIView *a = bv.superview; a; a = a.superview) { if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) { root = a; break; } }
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
        NSUInteger seen = 0;
        while (q.count && seen++ < 80) {
            UIView *x = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(x.class) hasPrefix:@"LGLive"]) {
                UIView *h = x.superview;
                if (h && h.bounds.size.width > 30.0 && h.bounds.size.height > 30.0)
                    PACCLIQApplyGlassOwn(h, PACOwnGlassRadius(h, floor(kPACCell * 0.5)));
                [x removeFromSuperview];
                continue;
            }
            [q addObjectsFromArray:x.subviews];
        }
    }
    NSString *gm = objc_getAssociatedObject(bv, kPACCC18MidKey);
    if (!gm.length) {
        // the module was expanded (Calculator ... panel) and our icon was dropped: once it is closed again, bring the CC18 icon back
        NSString *last = objc_getAssociatedObject(bv, kPACCC18LastMidKey);
        if (!last.length) return;
        UIResponder *r = bv;
        UIViewController *mod = nil;
        while (r) {
            if ([r isKindOfClass:UIViewController.class] && [NSStringFromClass(r.class) containsString:@"ContentModuleContainerViewController"]) { mod = (UIViewController *)r; break; }
            r = r.nextResponder;
        }
        if (mod && !PACModuleIsExpanded(mod)) PACApplyCC18Glyph(bv, last, NO);
        return;
    }
    UIView *ours = [bv viewWithTag:9101] ?: [bv viewWithTag:9102];
    if (!ours) return;
    // our icon follows the current size (2x1, 2x2 ...) even when the stock layout ran in between
    CGPoint want = PACCC18GlyphCenter(bv, gm);
    if (fabs(ours.center.x - want.x) > 0.5 || fabs(ours.center.y - want.y) > 0.5) ours.center = want;
    for (UIView *sg in PACCompactGlyphHosts(bv)) if (sg.alpha > 0.01 || !sg.hidden) { sg.alpha = 0.0; }
    PACCC18HideExtraGlyphs(bv, YES);
}
static void PACRegisterGlyphBV(UIView *bv) {
    PACStartLGSweeper();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sPACGlyphReg = [NSHashTable weakObjectsHashTable];
        [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
            if (PACCFreeResizeActive()) return;
            for (UIView *v in sPACGlyphReg.allObjects) PACEnforceGlyphBV(v);
        }];
    });
    [sPACGlyphReg addObject:bv];
}
// 0.8.160: safety net for modules whose LiquidAss glass is not reached by the layout hook (sliders, ...): every 0.3 s the module collection is
// scanned and every LGLiveBackdropView is removed; our own glass takes its place in the same host.
// 0.8.160: the own glass must use the radius the module itself is clipped with (PACRadiusForMid: 30 for Music 4x2, else min(37, half)); a fixed 37 gave a different specular radius on 4x2/2x4.
static CGFloat PACOwnGlassRadius(UIView *host, CGFloat fallback) {
    CGFloat r = fallback;
    for (UIView *a = host; a; a = a.superview) {
        if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) {
            if (a.layer.cornerRadius > 1.0) r = a.layer.cornerRadius;
            { CGFloat r2 = 0.0; if (PACCLayerIn2x2Module(a.layer, &r2)) r = PACC2x2Radius(); }
            break;
        }
    }
    return MIN(r, MIN(host.bounds.size.width, host.bounds.size.height) * 0.5);
}

// 0.8.160 DIAGNOSTIC (2x2 radius): for EVERY 2x2 module (each at most once per 3 s) logs only the layers whose radius is not the 2x2 radius, lines "r2x2bad"
static const void *kPACDumpTKey = &kPACDumpTKey;
__attribute__((unused)) static void PACDumpRadii2x2(UIView *mod) {
    CGSize ms = mod.bounds.size;
    if (fabs(ms.width - ms.height) > 3.0 || ms.width < 120.0 || ms.width > 190.0) return;
    CFTimeInterval now = CACurrentMediaTime();
    NSNumber *lt = objc_getAssociatedObject(mod, kPACDumpTKey);
    if (lt && now - lt.doubleValue < 3.0) return;
    objc_setAssociatedObject(mod, kPACDumpTKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat want = PACC2x2Radius();
    NSMutableString *kids = [NSMutableString string];
    NSMutableArray *q = [NSMutableArray arrayWithObject:mod];
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    NSUInteger seen = 0;
    while (q.count && seen++ < 120) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if (seen < 14) [kids appendFormat:@"%@ ", NSStringFromClass(v.class)];
        CALayer *l = v.layer;
        if (l.cornerRadius > 12.0 && fabs(l.cornerRadius - want) > 0.5) [bad addObject:[NSString stringWithFormat:@"view %@ %.0fx%.0f R=%.1f", NSStringFromClass(v.class), v.bounds.size.width, v.bounds.size.height, l.cornerRadius]];
        for (CALayer *sl in l.sublayers) {
            if (sl.delegate) continue;
            if (sl.cornerRadius > 12.0 && fabs(sl.cornerRadius - want) > 0.5) [bad addObject:[NSString stringWithFormat:@"layer %@ %.0fx%.0f R=%.1f", NSStringFromClass(sl.class), sl.bounds.size.width, sl.bounds.size.height, sl.cornerRadius]];
        }
        [q addObjectsFromArray:v.subviews];
    }
    {
        // the OUTER side: presentation radius + running animations of the container, and its ancestors (radius / mask / transform)
        CALayer *cl = mod.layer;
        NSMutableString *an = [NSMutableString string];
        for (NSString *k in cl.animationKeys) {
            CAAnimation *ca = [cl animationForKey:k];
            if ([ca isKindOfClass:CABasicAnimation.class]) { CABasicAnimation *b2 = (CABasicAnimation *)ca; [an appendFormat:@"%@:%@(%@->%@) ", k, b2.keyPath, b2.fromValue, b2.toValue]; }
            else [an appendFormat:@"%@:%@ ", k, NSStringFromClass(ca.class)];
        }
        NSMutableString *anc = [NSMutableString string];
        int up = 0;
        for (UIView *a2 = mod.superview; a2 && up < 6; a2 = a2.superview, up++) {
            [anc appendFormat:@"[%@ %.0fx%.0f R=%.1f mask=%d maskView=%@ sc=%.2f] ", NSStringFromClass(a2.class), a2.bounds.size.width, a2.bounds.size.height, a2.layer.cornerRadius, (int)a2.layer.masksToBounds, a2.maskView ? NSStringFromClass(a2.maskView.class) : @"-", a2.layer.affineTransform.a];
            for (UIView *sib in a2.subviews) {
                if (sib == mod) continue;
                if (sib.layer.cornerRadius > 12.0 && fabs(sib.bounds.size.width - mod.bounds.size.width) < 14.0 && fabs(sib.bounds.size.height - mod.bounds.size.height) < 14.0)
                    [anc appendFormat:@"{sibling %@ %.0fx%.0f R=%.1f} ", NSStringFromClass(sib.class), sib.bounds.size.width, sib.bounds.size.height, sib.layer.cornerRadius];
            }
        }
        {   // the clip that is NOT the container radius: layer.mask of the container and its ancestors, and the view controller's own maskView
            NSMutableString *mk = [NSMutableString string];
            int upm = 0;
            for (UIView *a3 = mod; a3 && upm < 5; a3 = a3.superview, upm++) {
                CALayer *m3 = a3.layer.mask;
                if (m3) [mk appendFormat:@"[layer.mask of %@: %@ %.0fx%.0f R=%.1f] ", NSStringFromClass(a3.class), NSStringFromClass(m3.class), m3.bounds.size.width, m3.bounds.size.height, m3.cornerRadius];
            }
            id nr = mod.nextResponder;
            if ([nr isKindOfClass:UIViewController.class] && [nr respondsToSelector:NSSelectorFromString(@"maskView")]) {
                @try {
                    UIView *mv = ((UIView *(*)(id, SEL))objc_msgSend)(nr, NSSelectorFromString(@"maskView"));
                    if (mv) {
                        [mk appendFormat:@"[VC maskView %@ %.0fx%.0f R=%.1f mask=%d sv=%@] ", NSStringFromClass(mv.class), mv.bounds.size.width, mv.bounds.size.height, mv.layer.cornerRadius, (int)mv.layer.masksToBounds, mv.superview ? NSStringFromClass(mv.superview.class) : @"-"];
                        if (want > 1.0 && mv.layer.cornerRadius > 12.0 && fabs(mv.layer.cornerRadius - want) > 0.5) { mv.layer.cornerRadius = want; mv.layer.cornerCurve = kCACornerCurveContinuous; }
                    }
                } @catch (__unused NSException *ex) {}
            }
            [anc appendFormat:@" MASKS: %@", mk.length ? mk : @"none"];
        }
        PACCSizeLog([NSString stringWithFormat:@"r2x2outer model R=%.1f pres R=%.1f maskView=%@ sc=%.2f anims: %@ ancestors: %@", cl.cornerRadius, cl.presentationLayer ? cl.presentationLayer.cornerRadius : -1.0, mod.maskView ? NSStringFromClass(mod.maskView.class) : @"-", cl.affineTransform.a, an, anc]);
    }
    if (bad.count) PACCSizeLog([NSString stringWithFormat:@"r2x2bad want=%.1f module R=%.1f kids: %@ || %@", want, mod.layer.cornerRadius, kids, [bad componentsJoinedByString:@" ; "]]);
    else PACCSizeLog([NSString stringWithFormat:@"r2x2ok want=%.1f module R=%.1f kids: %@", want, mod.layer.cornerRadius, kids]);
}

// 0.8.160: every view that fills a module and clips must use the module's own radius, otherwise a bigger ancestor radius cuts the corners of the card.
// 0.8.160: LGLiveBackdropView (LiquidAss glass) draws its edge / specular / fresnel with its own lgShapeCornerRadius (set by LiquidAss from the stock 38),
// so the layer radius alone is not enough. liquidass.dylib loads AFTER us, so the class does not exist at our ctor: hook it lazily, from the sweep.
static void PACInstallLGShapeHook(void) {
    static BOOL done = NO;
    if (done) return;
    Class c = objc_getClass("LGLiveBackdropView");
    if (!c) return;
    SEL sel = NSSelectorFromString(@"setLgShapeCornerRadius:");
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    done = YES;
    void (*orig)(id, SEL, CGFloat) = (void (*)(id, SEL, CGFloat))method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id self_, CGFloat r) {
        CGFloat r2 = 0.0;
        if (r > 12.0 && [self_ isKindOfClass:UIView.class] && PACCLayerIn2x2Module(((UIView *)self_).layer, &r2)) r = PACC2x2Radius();
        orig(self_, sel, r);
    }));
    PACCSizeLog(@"r2x2lgshape hook installed on LGLiveBackdropView");
}

static void PACSyncClipRadii(UIView *mod) {
    // 0.8.160k: the r2x2 radius diagnostic is off (it walked every 2x2 module and wrote log lines on the main thread while Control Center opened)
    // PACDumpRadii2x2(mod);
    PACInstallLGShapeHook();
    {   // the container of a 2x2 module has its own (outer) radius: the sweep puts it back whenever the stock (or a resize) wrote 38 again
        CGFloat rc = 0.0;
        BOOL gate = PACCLayerIn2x2Module(mod.layer, &rc);
        static CFTimeInterval lastGateLog = 0;
        CGSize gs = mod.bounds.size;
        if (fabs(gs.width - gs.height) <= 3.0 && gs.width > 120.0 && gs.width < 190.0 && CACurrentMediaTime() - lastGateLog > 5.0) {
            lastGateLog = CACurrentMediaTime();
            PACCSizeLog([NSString stringWithFormat:@"r2x2gate gate=%d active=%d enabled=%d container R=%.1f -> %.1f", (int)gate, (int)PACCLIQIsActive(), (int)gEnabled, mod.layer.cornerRadius, rc]);
        }
        if (gate && fabs(mod.layer.cornerRadius - rc) > 0.5) {
            [CATransaction begin]; [CATransaction setDisableActions:YES];
            mod.layer.cornerRadius = rc;
            [CATransaction commit];
            static int gSetLogs = 0;
            if (gSetLogs++ < 10) PACCSizeLog([NSString stringWithFormat:@"r2x2set container wanted %.1f, read back %.1f", rc, mod.layer.cornerRadius]);
        }
    }
    { CGFloat r2 = 0.0; if (PACCLayerIn2x2Module(mod.layer, &r2) && fabs(mod.layer.cornerRadius - r2) > 0.5) mod.layer.cornerRadius = r2; }
    CGFloat R = mod.layer.cornerRadius;
    { CGFloat r2 = 0.0; if (PACCLayerIn2x2Module(mod.layer, &r2)) R = PACC2x2Radius(); }   // 2x2: the container has its own radius, the children use the 2x2 radius
    if (R < 1.0) return;
    CGSize ms = mod.bounds.size;
    if (ms.width < 30.0 || ms.height < 30.0) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:mod.subviews];
    NSUInteger seen = 0;
    while (q.count && seen++ < 150) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) isEqualToString:@"LGLiveBackdropView"] && PACCLIQGlassOn() && !PACIsLandscape() && v.superview && !PACHostHasBigConn(v.superview)) {
            // 0.8.160: a module uses our own PACCLIQ glass: an LGLiveBackdropView that is still in a module (created before the reject hook was installed,
            // or re-created by LiquidAss) is removed here, from the sweep
            PACRejectLG(v);
            continue;
        }
        if ([NSStringFromClass(v.class) hasPrefix:@"LG"]) {
            // 0.8.160: the LG backdrop of a module (Music 2x2 after a resize kept 38) must use the module radius too
            double lgShapeR = -1.0;
            @try { if ([v respondsToSelector:NSSelectorFromString(@"lgShapeCornerRadius")]) lgShapeR = [[v valueForKey:@"lgShapeCornerRadius"] doubleValue]; } @catch (__unused NSException *ex) {}
            if (fabs(v.bounds.size.width - ms.width) < 8.0 && fabs(v.bounds.size.height - ms.height) < 8.0 &&
                (fabs(v.layer.cornerRadius - R) > 0.5 || (lgShapeR > 12.0 && fabs(lgShapeR - R) > 0.5))) {
                v.layer.cornerRadius = R;
                v.layer.cornerCurve = kCACornerCurveContinuous;
                @try {
                    if ([v respondsToSelector:NSSelectorFromString(@"lgShapeCornerRadius")]) [v setValue:@(R) forKey:@"lgShapeCornerRadius"];
                } @catch (__unused NSException *ex) {}
                for (CALayer *sl in v.layer.sublayers) if (!sl.delegate && sl.cornerRadius > 1.0 && fabs(sl.cornerRadius - R) > 0.5) sl.cornerRadius = R;
            }
            continue;
        }
        if ([NSStringFromClass(v.class) containsString:@"SliderView"] &&
            fabs(v.bounds.size.width - ms.width) < 14.0 && fabs(v.bounds.size.height - ms.height) < 14.0) {
            // 0.8.160: the white slider fill must never go past the module outline
            v.layer.masksToBounds = YES;
            v.layer.cornerRadius = R;
            v.layer.cornerCurve = kCACornerCurveContinuous;
        }
        if (fabs(v.bounds.size.width - ms.width) < 8.0 && fabs(v.bounds.size.height - ms.height) < 8.0 &&
            v.layer.cornerRadius > 1.0 && fabs(v.layer.cornerRadius - R) > 0.5) {
            v.layer.cornerRadius = R;
            v.layer.cornerCurve = kCACornerCurveContinuous;
        }
        [q addObjectsFromArray:v.subviews];
    }
}

extern "C" void PACCSyncModuleRadii(UIView *mod);
extern "C" void PACCSyncModuleRadii(UIView *mod) { PACSyncClipRadii(mod); }

static void PACSweepLG(void) {
    if (!PACCLIQGlassOn() || PACCFreeResizeActive()) return;
    if (PACIsLandscape()) return;
    // the CC window is not always the key window: look at every window that hosts the overlay
    NSMutableArray<UIView *> *roots = [NSMutableArray array];
    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
    UIWindow *kw = UIApplication.sharedApplication.keyWindow;
    if (kw) [wins addObject:kw];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (![wins containsObject:w]) [wins addObject:w];
#pragma clang diagnostic pop
    for (UIWindow *w in wins) {
        UIViewController *ovw = OverlayIn(w.rootViewController);
        if (ovw && ovw.view.window) [roots addObject:ovw.view];
    }
    if (!roots.count) return;
    for (UIView *rv in roots) {
        UIView *mc = [rv viewWithTag:190200];
        int up = 0;
        for (UIView *a = (mc && !mc.hidden && mc.window) ? mc.superview : nil; a && up < 14; a = a.superview, up++) {
            for (UIView *sv in [a.subviews copy]) if ([NSStringFromClass(sv.class) isEqualToString:@"PACCLIQGlassView"]) { sv.layer.filters = nil; [sv removeFromSuperview]; }
            if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
        }
    }
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:roots];
    NSUInteger seen = 0;
    while (q.count && seen++ < 8000) {
        UIView *x = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) isEqualToString:@"CCUIContentModuleContainerView"]) PACSyncClipRadii(x);
        if ([NSStringFromClass(x.class) hasPrefix:@"LGLive"] && !PACLGIsScreenBackground(x)) {
            {
                static NSMutableSet<NSString *> *seenS;
                if (!seenS) seenS = [NSMutableSet set];
                NSMutableString *ch = [NSMutableString string];
                int up = 0;
                for (UIView *a = x.superview; a && up < 14; a = a.superview, up++) [ch appendFormat:@"%@ > ", NSStringFromClass(a.class)];
                NSString *ln = [NSString stringWithFormat:@"lg sweep removed size=%@ hidden=%d alpha=%.2f chain=%@", NSStringFromCGSize(x.bounds.size), (int)x.hidden, x.alpha, ch];
                if (![seenS containsObject:ln] && seenS.count < 40) { [seenS addObject:ln]; PACCSizeLog(ln); }
            }
            UIView *h = x.superview;
            if (h && h.bounds.size.width > 30.0 && h.bounds.size.height > 30.0 && !PACHostHasBigConn(h))
                PACCLIQApplyGlassOwn(h, PACOwnGlassRadius(h, floor(kPACCell * 0.5)));
            [x removeFromSuperview];
            continue;
        }
        [q addObjectsFromArray:x.subviews];
    }
}
static void PACStartLGSweeper(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) { PACSweepLG(); }];
    });
}
static void PACEnforceCC18Glyph(UIViewController *m) {
    if (!m) return;
    PACEnforceGlyphBV(PACModuleButtonView(m.view));
}


// 0.8.160: iOS 15: the CABackdropLayer (vibrancy copy with a shape mask) of the CC18 packages renders as a ghost rectangle / nothing, leaving only
// the plain shape layers (a lone yellow bar for Low Power). Replace every backdrop layer by a plain shape layer with the mask path (white, tinted when on).
// 0.8.160l: a backdrop whose mask is a plain CALayer holding shape layers (Orientation Lock's circular arrow): copy the shapes and paint them with the flat colour
static CALayer *PACCC18CloneMaskShapes(CALayer *src, CGColorRef col) {
    CALayer *d = [src isKindOfClass:CAShapeLayer.class] ? [CAShapeLayer layer] : [CALayer layer];
    d.bounds = src.bounds;
    d.position = src.position;
    d.anchorPoint = src.anchorPoint;
    d.transform = src.transform;
    d.opacity = src.opacity;
    d.hidden = src.hidden;
    if ([src isKindOfClass:CAShapeLayer.class]) {
        CAShapeLayer *a = (CAShapeLayer *)src, *b = (CAShapeLayer *)d;
        b.path = a.path;
        b.lineWidth = a.lineWidth;
        b.lineCap = a.lineCap;
        b.lineJoin = a.lineJoin;
        b.fillRule = a.fillRule;
        b.strokeStart = a.strokeStart;
        b.strokeEnd = a.strokeEnd;
        b.fillColor = a.fillColor ? col : NULL;
        b.strokeColor = a.strokeColor ? col : NULL;
    }
    for (CALayer *c in src.sublayers) [d addSublayer:PACCC18CloneMaskShapes(c, col)];
    return d;
}

static void PACCC18FlattenBackdrops(CALayer *l, BOOL on, UIColor *tint) {
    Class bd = NSClassFromString(@"CABackdropLayer");
    if (!l || !bd) return;
    for (CALayer *sub in [l.sublayers copy]) {
        if ([sub isKindOfClass:bd]) {
            CALayer *m = sub.mask;
            NSString *nm = @"pacflat";
            CAShapeLayer *flat = nil;
            for (CALayer *o in l.sublayers) if ([o.name isEqualToString:nm] && o.zPosition == sub.zPosition && objc_getAssociatedObject(o, kPACFlatSrcKey) == sub) { flat = (CAShapeLayer *)o; break; }
            if ([m isKindOfClass:CAShapeLayer.class] && ((CAShapeLayer *)m).path) {
                CGRect sf = sub.frame;
                if (!flat) {
                    flat = [CAShapeLayer layer];
                    flat.name = nm;
                    objc_setAssociatedObject(flat, kPACFlatSrcKey, sub, OBJC_ASSOCIATION_ASSIGN);
                    flat.bounds = m.bounds;
                    flat.position = CGPointMake(sf.origin.x + m.position.x, sf.origin.y + m.position.y);
                    flat.path = ((CAShapeLayer *)m).path;
                    [l insertSublayer:flat below:sub];
                }
                CGColorRef col = (on && tint ? [tint colorWithAlphaComponent:0.9] : [UIColor colorWithWhite:1.0 alpha:0.45]).CGColor;
                flat.fillColor = col;
            }
            else if (m && m.sublayers.count) {
                CGColorRef col = (on && tint ? [tint colorWithAlphaComponent:0.9] : [UIColor colorWithWhite:1.0 alpha:0.45]).CGColor;
                CALayer *holder = nil;
                for (CALayer *o in l.sublayers) if ([o.name isEqualToString:nm] && objc_getAssociatedObject(o, kPACFlatSrcKey) == sub) { holder = o; break; }
                if (holder) {
                    for (CALayer *c in [holder.sublayers copy]) [c removeFromSuperlayer];
                } else {
                    holder = [CALayer layer];
                    holder.name = nm;
                    objc_setAssociatedObject(holder, kPACFlatSrcKey, sub, OBJC_ASSOCIATION_ASSIGN);
                    holder.bounds = sub.bounds;
                    holder.position = sub.position;
                    holder.anchorPoint = sub.anchorPoint;
                    holder.transform = sub.transform;
                    [l insertSublayer:holder below:sub];
                }
                for (CALayer *c in m.sublayers) [holder addSublayer:PACCC18CloneMaskShapes(c, col)];
            }
            sub.hidden = YES;
            sub.opacity = 0.0f;
            sub.filters = nil;
            continue;
        }
        PACCC18FlattenBackdrops(sub, on, tint);
    }
}

static void PACCC18SetState(UIView *pv, NSString *stateName) {
    if (!stateName.length) return;
    NSString *prev = objc_getAssociatedObject(pv, kPACCC18StateKey);
    if ([prev isEqualToString:stateName]) return;
    @try {
        SEL ss = NSSelectorFromString(@"setStateName:");
        if ([pv respondsToSelector:ss]) {
            ((void (*)(id, SEL, id))objc_msgSend)(pv, ss, stateName);
            objc_setAssociatedObject(pv, kPACCC18StateKey, stateName, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
    } @catch (__unused NSException *e) {}
}

static void PACCC18Log(NSString *line) {
    static NSMutableSet<NSString *> *logged;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ logged = [NSMutableSet set]; });
    if ([logged containsObject:line]) return;
    [logged addObject:line];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:@"/var/tmp/ccock26_glyph.log"];
    if (!fh) {
        [NSFileManager.defaultManager createFileAtPath:@"/var/tmp/ccock26_glyph.log" contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:@"/var/tmp/ccock26_glyph.log"];
    }
    [fh seekToEndOfFile];
    [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

static UIImage *PACCVPNGlyphImage(void) {
    // globe on a small stand (network symbol) drawn as a template image
    const CGFloat W = 48.0, H = 52.0;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H)] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        [UIColor.blackColor setStroke]; [UIColor.blackColor setFill];
        CGPoint g = CGPointMake(W * 0.5, 20.0); CGFloat r = 17.0, lw = 3.2;
        UIBezierPath *ring = [UIBezierPath bezierPathWithArcCenter:g radius:r startAngle:0 endAngle:2 * M_PI clockwise:YES];
        ring.lineWidth = lw; [ring stroke];
        UIBezierPath *mer = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(g.x - r * 0.45, g.y - r, r * 0.9, r * 2)];
        mer.lineWidth = lw * 0.8; [mer stroke];
        UIBezierPath *v = [UIBezierPath bezierPath];
        [v moveToPoint:CGPointMake(g.x, g.y - r)]; [v addLineToPoint:CGPointMake(g.x, g.y + r)];
        [v moveToPoint:CGPointMake(g.x - r, g.y)]; [v addLineToPoint:CGPointMake(g.x + r, g.y)];
        v.lineWidth = lw * 0.8; [v stroke];
        for (int k = -1; k <= 1; k += 2) {
            CGFloat dy = k * r * 0.5, hw = sqrt(r * r - dy * dy);
            UIBezierPath *lat = [UIBezierPath bezierPath];
            [lat moveToPoint:CGPointMake(g.x - hw, g.y + dy)]; [lat addLineToPoint:CGPointMake(g.x + hw, g.y + dy)];
            lat.lineWidth = lw * 0.8; [lat stroke];
        }
        UIBezierPath *stem = [UIBezierPath bezierPath];
        [stem moveToPoint:CGPointMake(g.x, g.y + r + 1.0)]; [stem addLineToPoint:CGPointMake(g.x, H - 8.0)];
        stem.lineWidth = lw; [stem stroke];
        UIBezierPath *bar = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(4.0, H - 8.0, W - 8.0, 5.0) cornerRadius:2.5];
        [bar fill];
        (void)c;
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static void PACApplyCC18Glyph(UIView *buttonView, NSString *mid, BOOL expanded) {
    if (!buttonView) return;
    UIImageView *oldImg = (UIImageView *)[buttonView viewWithTag:9101];
    UIView *oldPkg = [buttonView viewWithTag:9102];
    NSDictionary *info = (gCC18Glyphs && !expanded) ? PACCC18GlyphInfo(mid) : nil;
    BOOL sel = [buttonView isKindOfClass:UIControl.class] ? ((UIControl *)buttonView).selected : NO;
    objc_setAssociatedObject(buttonView, kPACCC18MidKey, info ? mid : nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (info) PACRegisterGlyphBV(buttonView);
    else if (expanded && gCC18Glyphs && PACCC18GlyphInfo(mid)) { objc_setAssociatedObject(buttonView, kPACCC18LastMidKey, mid, OBJC_ASSOCIATION_COPY_NONATOMIC); PACRegisterGlyphBV(buttonView); }
    if (info) objc_setAssociatedObject(buttonView, kPACCC18LastMidKey, mid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (oldPkg && info[@"pkg"]) {
        NSString *wantState = sel ? info[@"on"] : info[@"off"];
        NSString *prevState = objc_getAssociatedObject(oldPkg, kPACCC18StateKey);
        if (!wantState.length && prevState.length) {
            [oldPkg removeFromSuperview];
            oldPkg = nil;
        }
    }
    UIImage *img = nil;
    UIView *pv = nil;
    if (info[@"sf"]) {
        UIImageSymbolConfiguration *sfc = [UIImageSymbolConfiguration configurationWithPointSize:30.0 weight:UIImageSymbolWeightMedium];
        img = [[UIImage systemImageNamed:(sel ? info[@"sfOn"] : info[@"sf"]) withConfiguration:sfc] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    } else if ([info[@"draw"] isEqual:@"vpn"]) {
        img = PACCVPNGlyphImage();
    } else if (info[@"png"]) {
        img = PACCGlyphPNG([NSString stringWithFormat:@"%@_%d_all", info[@"png"], sel ? 1 : 0]);
    } else if (info[@"pkg"]) {
        pv = oldPkg ?: PACCC18MakePackageView(info[@"pkg"]);
        if (pv) PACCC18SetState(pv, sel ? info[@"on"] : info[@"off"]);
        if (pv && ![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){16, 0, 0}]) {
            NSArray *crgb = info[@"c"];
            UIColor *tc = crgb.count == 3 ? [UIColor colorWithRed:[crgb[0] doubleValue] green:[crgb[1] doubleValue] blue:[crgb[2] doubleValue] alpha:1.0] : nil;
            PACCC18FlattenBackdrops(pv.layer, sel, tc);
        }
    }
    PACCC18Log([NSString stringWithFormat:@"%@ enabled=%d expanded=%d info=%d img=%d pkg=%d\n", mid, (int)gCC18Glyphs, (int)expanded, (int)(info != nil), (int)(img != nil), (int)(pv != nil)]);
    // expanded panel: our icon is only hidden (not thrown away) and comes straight back when the module is closed
    if (!img && oldImg) { if (expanded) oldImg.alpha = 0.0; else [oldImg removeFromSuperview]; }
    if (!pv && oldPkg) { if (expanded) oldPkg.alpha = 0.0; else [oldPkg removeFromSuperview]; }
    if (!img && !pv) {
        if (oldImg || oldPkg) {
            for (UIView *g in PACCompactGlyphHosts(buttonView)) g.alpha = 1.0;
            PACCC18HideExtraGlyphs(buttonView, NO);
        }
        return;
    }
    CGPoint c = PACCC18GlyphCenter(buttonView, mid);
    CGFloat d = round(kPACCell * 0.52);
    if (img) {
        UIImageView *iv = oldImg;
        if (!iv) {
            iv = [[UIImageView alloc] init];
            iv.tag = 9101;
            iv.userInteractionEnabled = NO;
            iv.contentMode = UIViewContentModeScaleAspectFit;
            [buttonView addSubview:iv];
        }
        iv.alpha = 1.0;
        iv.image = img;
        iv.bounds = CGRectMake(0, 0, d, d);
        iv.center = c;
        NSArray *rgb = info[@"c"];
        iv.tintColor = (sel && info[@"sf"]) ? UIColor.blackColor : (sel && rgb) ? [UIColor colorWithRed:[rgb[0] doubleValue] green:[rgb[1] doubleValue] blue:[rgb[2] doubleValue] alpha:1.0] : UIColor.whiteColor;
        [buttonView bringSubviewToFront:iv];
    } else {
        if (!pv.superview) {
            pv.tag = 9102;
            pv.userInteractionEnabled = NO;
            [buttonView addSubview:pv];
        }
        CGSize isz = pv.intrinsicContentSize;
        if (isz.width < 1.0 || isz.height < 1.0) isz = [pv sizeThatFits:CGSizeMake(200.0, 200.0)];
        if (isz.width < 1.0 || isz.height < 1.0) isz = CGSizeMake(60.0, 60.0);
        CGFloat k = (kPACCell * 0.85) / MAX(isz.width, isz.height);
        pv.alpha = 1.0;
        pv.transform = CGAffineTransformIdentity;
        pv.bounds = CGRectMake(0, 0, isz.width, isz.height);
        pv.center = c;
        pv.transform = CGAffineTransformMakeScale(k, k);
        [buttonView bringSubviewToFront:pv];
    }
    for (UIView *g in PACCompactGlyphHosts(buttonView)) g.alpha = 0.0;
    if (img) PACCC18HideExtraGlyphs(buttonView, YES);
}

static BOOL PACModuleHasState(NSString *mid) {
    NSString *l = mid.lowercaseString;
    NSArray<NSString *> *none = @[@"camera", @"screencapture", @"screenrecord", @"shazam", @"musicrecognition", @"recognize",
        @"calculator", @"magnif", @"scan", @"qrcode", @"notes", @"voicememo", @"recorder", @"timer", @"stopwatch", @"alarm",
        @"clock", @"wallet", @"home", @"remote", @"accessibility", @"hearing", @"textsize", @"donotdisturb", @"focus",
        @"airplay", @"mirror", @"screenmirroring"];
    for (NSString *t in none) if ([l containsString:t]) return NO;
    return YES;
}

static void PACRefreshPresentationImpl(UIViewController *m, UIViewController *ov) {
    if (!m || !m.view) return;
    NSString *mid = PACMid(m);
    if (!mid.length) return;

    PACEnsureStore();
    PACEnsureBaseSize(m, ov);

    BOOL expandedNow = PACModuleIsExpanded(m);
    PACApplyCC18Glyph(PACModuleButtonView(m.view), mid, expandedNow);
    if (PACCBigKind(mid)) {
        NSUInteger bw = 1, bh = 1;
        PACEffectiveSize(mid, &bw, &bh);
        PACCBigStyle(m, mid, bw, bh, expandedNow);
    }
    if (expandedNow) return;

    NSUInteger curW = 1, curH = 1;
    PACPresentationSize(mid, &curW, &curH);

    UIView *buttonView = PACModuleButtonView(m.view);
    if (!buttonView) return;

    BOOL animate = PACAnimationsAllowed();
    NSUInteger radiusW = 1, radiusH = 1;
    PACEffectiveSize(mid, &radiusW, &radiusH);
    CGFloat radius = PACRadiusForMid(mid, radiusW, radiusH);
    PACSetRadius(buttonView.layer, radius, animate && objc_getAssociatedObject(m.view, kPACLastRadiusKey) != nil);

    BOOL isResizedFromOneByOne = PACWasResizedFromOneByOne(mid);

    UIView *pres = objc_getAssociatedObject(m.view, kPACPresKey);
    if ([mid hasPrefix:@"zilvyn.ccock26.module."]) {
        if (pres) {
            objc_setAssociatedObject(m.view, kPACPresKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [pres removeFromSuperview];
        }
        objc_setAssociatedObject(m.view, kPACLastPresKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!isResizedFromOneByOne) {
        if (pres) {
            objc_setAssociatedObject(m.view, kPACPresKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (animate && pres.superview) {
                [UIView animateWithDuration:0.15
                                      delay:0.0
                                    options:UIViewAnimationOptionBeginFromCurrentState |
                                            UIViewAnimationOptionAllowUserInteraction
                                 animations:^{ pres.alpha = 0.0; }
                                 completion:^(__unused BOOL finished) { [pres removeFromSuperview]; }];
            } else {
                [pres removeFromSuperview];
            }
        }
        objc_setAssociatedObject(m.view, kPACLastPresKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PACRestoreModuleIcon(m);
        PACCFocusStockStyle(buttonView, mid);
        return;
    }

    PACLayoutModuleIcon(m);

    NSString *newText = PACPrettyNameForModule(m);
    NSString *midLower = mid.lowercaseString;
    BOOL isOrient = [midLower containsString:@"orientation"] || [midLower containsString:@"rotationlock"];
    BOOL isFocus = [midLower containsString:@"donotdisturb"] || [midLower containsString:@"focus"];
    if (isOrient) newText = @"Orientation";
    CGSize bvSize = buttonView.bounds.size;
    NSUInteger sig = 1469598103934665603ULL;
    sig = (sig ^ (NSUInteger)llround(bvSize.width))  * 1099511628211ULL;
    sig = (sig ^ (NSUInteger)llround(bvSize.height)) * 1099511628211ULL;
    sig = (sig ^ curW) * 1099511628211ULL;
    sig = (sig ^ curH) * 1099511628211ULL;
    sig = (sig ^ (NSUInteger)newText.hash) * 1099511628211ULL;
    BOOL wideRow = (curW > 1 && curH == 1);
    BOOL isRecordMid = [midLower containsString:@"screencapture"] || [midLower containsString:@"replaykit"] || [midLower containsString:@"screenrecord"];
    BOOL hasState = wideRow && !isRecordMid && (isOrient || PACModuleHasState(mid));
    BOOL stateful = isOrient || isRecordMid || PACModuleHasState(mid);   // the button turns white when on
    BOOL showState = !isRecordMid && (isOrient || PACModuleHasState(mid));
    BOOL isSel = NO;
    if ([buttonView isKindOfClass:UIControl.class]) isSel = ((UIControl *)buttonView).selected;
    sig = (sig ^ (isSel ? 7ULL : 3ULL)) * 1099511628211ULL;
    sig = (sig ^ (hasState ? 11ULL : 5ULL)) * 1099511628211ULL;

    NSNumber *lastSig = objc_getAssociatedObject(m.view, kPACLastPresKey);
    if (lastSig && lastSig.unsignedIntegerValue == sig &&
        pres && pres.superview == buttonView) {
        return;
    }
    objc_setAssociatedObject(m.view, kPACLastPresKey, @(sig), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UILabel *titleLabel = nil;
    BOOL created = (!pres || pres.superview != buttonView);
    if (created) {
        [pres removeFromSuperview];
        pres = [[UIView alloc] initWithFrame:buttonView.bounds];
        pres.userInteractionEnabled = NO;
        pres.backgroundColor = UIColor.clearColor;
        pres.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        pres.clipsToBounds = YES;
        pres.alpha = animate ? 0.0 : 1.0;

        titleLabel = [[UILabel alloc] init];
        titleLabel.tag = 9001;
        titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        titleLabel.textColor = UIColor.whiteColor;
        titleLabel.numberOfLines = 2;
        titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        titleLabel.textAlignment = NSTextAlignmentLeft;
        [pres addSubview:titleLabel];

        objc_setAssociatedObject(m.view, kPACPresKey, pres, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [buttonView addSubview:pres];
    } else {
        titleLabel = (UILabel *)[pres viewWithTag:9001];
    }
    UILabel *subLabel = (UILabel *)[pres viewWithTag:9002];
    if (!subLabel) {
        subLabel = [[UILabel alloc] init];
        subLabel.tag = 9002;
        subLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        [pres addSubview:subLabel];
    }
    if (wideRow) {
        titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        titleLabel.textColor = isSel && (hasState || isRecordMid) ? UIColor.blackColor : UIColor.whiteColor;
        subLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        subLabel.text = isOrient ? (isSel ? @"Locked" : @"Unlocked") : (isSel ? @"On" : @"Off");
        subLabel.textColor = isSel ? [UIColor colorWithWhite:0 alpha:0.5] : [UIColor colorWithWhite:1 alpha:0.6];
        subLabel.hidden = !hasState;
    } else {
        titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];   // same size as the Connectivity 4x7 box titles
        titleLabel.textColor = (isSel && stateful) ? UIColor.blackColor : UIColor.whiteColor;   // on: the button turns white, so the text goes black
        subLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        subLabel.text = isOrient ? (isSel ? @"Locked" : @"Unlocked") : (isSel ? @"On" : @"Off");
        subLabel.textColor = isSel ? [UIColor colorWithWhite:0 alpha:0.5] : [UIColor colorWithWhite:1 alpha:0.6];
        subLabel.hidden = !(showState && curW > 1 && curH > 1);   // 2x2: On / Off line under the name like the 2x1 (not for Screen Recording)
    }

    if (created) {
        [UIView performWithoutAnimation:^{ pres.frame = buttonView.bounds; }];
    } else {
        pres.frame = buttonView.bounds;
    }
    pres.hidden = NO;

    titleLabel.text = newText;
    if (wideRow && isFocus) {
        // up/down chevron right beside the "Focus" name, like the custom Connectivity cards
        NSTextAttachment *att = [[NSTextAttachment alloc] init];
        UIColor *chevCol = (isSel && hasState) ? [UIColor colorWithWhite:0 alpha:0.5] : [UIColor colorWithWhite:1 alpha:0.7];
        UIImage *ci = [[UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold]] imageWithTintColor:chevCol renderingMode:UIImageRenderingModeAlwaysOriginal];
        att.image = ci;
        att.bounds = CGRectMake(0, -1.0, ci.size.width, ci.size.height);
        NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:[titleLabel.text stringByAppendingString:@"  "]
            attributes:@{NSFontAttributeName: titleLabel.font, NSForegroundColorAttributeName: titleLabel.textColor}];
        [as appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]];
        titleLabel.attributedText = as;
    }

    // Focus: a slightly smaller circle behind the glyph
    if (isFocus) {
        UIView *rb = nil;
        NSMutableArray<UIView *> *rq = [NSMutableArray arrayWithObject:buttonView];
        NSUInteger rn = 0;
        while (rq.count && rn++ < 30) {
            UIView *x = rq.firstObject; [rq removeObjectAtIndex:0];
            if ([NSStringFromClass(x.class) isEqualToString:@"CCUILabeledRoundButton"]) { rb = x; break; }
            [rq addObjectsFromArray:x.subviews];
        }
        if (rb) rb.transform = (wideRow ? CGAffineTransformMakeScale(0.82, 0.82) : CGAffineTransformIdentity);
    }

    CGFloat W = CGRectGetWidth(pres.bounds);
    CGFloat H = CGRectGetHeight(pres.bounds);
    CGFloat lineHeight = ceil(titleLabel.font.lineHeight);
    CGFloat textW;
    CGFloat textX;
    if (curW > 1 && curH == 1) {
        textX = round(H * 0.93) - (isFocus ? 6.0 : 0.0);
        textW = MAX(0.0, W - textX - round(H * 0.14));
    } else {
        textX = curW > 1 ? 21.0 : 10.0;
        textW = MAX(0.0, W - textX - (curW > 1 ? 24.0 : 10.0));
    }
    CGSize measured = [titleLabel.text boundingRectWithSize:CGSizeMake(textW, lineHeight * 2.0)
                                                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                                 attributes:@{NSFontAttributeName: titleLabel.font}
                                                    context:nil].size;
    CGFloat titleH = measured.height > lineHeight + 1.0 ? lineHeight * 2.0 : lineHeight;

    CGFloat top;
    if (curW > 1 && curH == 1) {
        CGFloat subH = hasState ? ceil(subLabel.font.lineHeight) : 0.0;
        top = round((H - titleH - subH) * 0.5);
        if (top < 2.0) top = 2.0;
        subLabel.frame = CGRectMake(textX, top + titleH, textW, subH);
    } else {
        BOOL subOn = !subLabel.hidden && !wideRow;
        CGFloat subH2 = subOn ? ceil(subLabel.font.lineHeight) : 0.0;
        top = MAX(kPACCell + 7.0, H - 17.3333 - subH2 - titleH);
        if (subOn) subLabel.frame = CGRectMake(textX, top + titleH, textW, subH2);
    }
    CGRect labelFrame = CGRectMake(textX, top, textW, titleH);
    if (created) {
        [UIView performWithoutAnimation:^{ titleLabel.frame = labelFrame; }];
    } else {
        titleLabel.frame = labelFrame;
    }
    [buttonView bringSubviewToFront:pres];
    [pres bringSubviewToFront:titleLabel];

    if (created && animate) {
        [UIView animateWithDuration:0.22
                              delay:0.08
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{ pres.alpha = 1.0; }
                         completion:nil];
    }
}

static void PACRefreshPresentation(UIViewController *m, UIViewController *ov) {
    if (!m || !m.view) return;
    if (PACIsLandscape()) {
        if (PACLandEligible(m)) PACRunMaybeWithoutAnimation(^{ PACRefreshPresentationImpl(m, ov); });
        return;
    }
    objc_setAssociatedObject(m.view, kPACLandscapeCleanKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PACRunMaybeWithoutAnimation(^{ PACRefreshPresentationImpl(m, ov); });
}

void PACCLogCloseSamples(id module, UIViewController *ov) {
    if (!ov) return;
    UIViewController *mvc = [module isKindOfClass:UIViewController.class] ? (UIViewController *)module : nil;
    NSString *mid = mvc ? (PACMid(mvc) ?: @"?") : NSStringFromClass([module class]);
    __weak UIViewController *wm = mvc;
    __weak UIViewController *wo = ov;
    for (NSNumber *d in @[@0.02, @0.15, @0.3, @0.5, @0.8, @1.2, @1.8]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *o = wo;
            if (!o) return;
            UIViewController *col = ModuleCollection(o);
            UIView *cv = col.view;
            CATransform3D st = cv.layer.sublayerTransform;
            CALayer *pl = (CALayer *)cv.layer.presentationLayer;
            CATransform3D sp = pl ? pl.sublayerTransform : st;
            UIViewController *m = wm;
            NSString *mi = @"-";
            if (m && m.view) {
                CGRect inWin = [m.view convertRect:m.view.bounds toView:nil];
                CALayer *mp = (CALayer *)m.view.layer.presentationLayer;
                mi = [NSString stringWithFormat:@"frame %@ win %@ alpha %.2f pframe %@ super %@ tf %.2f",
                      NSStringFromCGRect(m.view.frame), NSStringFromCGRect(inWin), m.view.alpha,
                      NSStringFromCGRect(mp ? mp.frame : CGRectZero), NSStringFromClass(m.view.superview.class), m.view.transform.a];
            }
            PACCSizeLog([NSString stringWithFormat:@"close %@ t+%.2f expanded %d sub m11 %.3f m41 %.1f m42 %.1f psub m41 %.1f m42 %.1f page %ld | %@",
                         mid, d.doubleValue, (int)gCCAModuleExpanded, st.m11, st.m41, st.m42, sp.m41, sp.m42, (long)gCurrentPage, mi]);
        });
    }
}

static void PACCLogGlyphTree(UIViewController *m, double t) {
    static NSInteger budget = 40;
    if (budget <= 0) return;
    budget--;
    UIView *bv = PACModuleButtonView(m.view);
    NSMutableString *o = [NSMutableString stringWithFormat:@"focusglyph t+%.2f bv %@ frame %@ |", t, NSStringFromClass(bv.class), NSStringFromCGRect(bv.frame)];
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:bv];
    NSUInteger n = 0;
    while (q.count && n < 14) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0]; n++;
        CATransform3D st = v.layer.sublayerTransform;
        [o appendFormat:@" [%@ tag%ld f%@ c%@ a%.2f t%.2f,%.2f,%.2f s%.2f,%.2f al%.2f%@]", NSStringFromClass(v.class), (long)v.tag,
         NSStringFromCGRect(v.frame), NSStringFromCGPoint(v.center), v.alpha,
         v.transform.a, v.transform.d, v.transform.ty, st.m11, st.m22, v.layer.anchorPoint.y, v.layer.animationKeys.count ? @" anim" : @""];
        [q addObjectsFromArray:v.subviews];
    }
    PACCSizeLog(o);
}

void PACCNoteExpandedModule(id module, BOOL open, UIViewController *ov) {
    if (open) {
        NSString *mid = nil;
        if ([module isKindOfClass:UIViewController.class]) mid = PACMid((UIViewController *)module);
        else if ([module respondsToSelector:NSSelectorFromString(@"moduleIdentifier")]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(module, NSSelectorFromString(@"moduleIdentifier"));
            if ([v isKindOfClass:NSString.class]) mid = v;
        }
        gPACExpandedMid = mid.length ? [mid copy] : nil;
        return;
    }
    gPACExpandedMid = nil;
    if (!ov) return;
    for (UIViewController *m in ModuleControllers(ov)) {
        if (!m.view || !PACMid(m).length) continue;
        [UIView performWithoutAnimation:^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            PACRefreshPresentationImpl(m, ov);
            [CATransaction commit];
        }];
    }
    // The stock collapse re-parents the module into the scaled grid with a transient frame
    // (log: {139,64} for a moment, then {152,70}). Re-run the normal per-module refresh once it settled.
    // (Only PACRefreshPresentationImpl: it filters eligible modules. Calling PACLayoutModuleIcon directly
    // on every module scrambled the glyphs of Connectivity / media in v0.8.55.)
    __weak UIViewController *wov = ov;
    for (NSNumber *d in @[@0.25, @0.6, @1.1, @1.8]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *o = wov;
            if (!o || gCCAModuleExpanded || gEditModeActive) return;
            for (UIViewController *m in ModuleControllers(o)) {
                if (!m.view || !PACMid(m).length) continue;
                [UIView performWithoutAnimation:^{
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    PACRefreshPresentationImpl(m, o);
                    [CATransaction commit];
                }];
                if ([PACMid(m).lowercaseString containsString:@"focus"]) PACCLogGlyphTree(m, d.doubleValue);
            }
        });
    }
}

static void PACApplyChrome(UIViewController *m, UIViewController *ov) {
    if (!gEditModeActive) return;
    if (PACIsLandscape()) return;
    UIView *view = m.view;
    if (!view) return;
    NSString *mid = PACMid(m);
    if (!mid.length) return;
    if (PACConnHiddenFor(mid)) return;
    CGRect vis = PACVisibleFrame(m, ov);
    if (CGRectIsEmpty(vis)) return;
    {
        int bk = PACCBigKind(mid);
        NSUInteger bw = 1, bh = 1;
        PACEffectiveSize(mid, &bw, &bh);
        if ((bk == 1 || bk == 2) && bh >= 6) vis = PACCBigOutsetS(bk, vis, PACSS());
    }

    PACApplyRadiusToModule(m);

    CGFloat radius = view.layer.cornerRadius;
    if (PACCLIQIsActive() && !PACModuleIsExpanded(m)) {
        NSUInteger ew = 1, eh = 1;
        PACEffectiveSize(mid, &ew, &eh);
        radius = PACRadiusForMid(mid, ew, eh);
    }
    if (radius < 1.0) radius = MIN(CGRectGetWidth(vis), CGRectGetHeight(vis)) * 0.5;

    UIView *border = objc_getAssociatedObject(view, kPACBorderKey);
    BOOL borderIsNew = (border == nil);
    if (borderIsNew) {
        border = PACMakeBorder();
        objc_setAssociatedObject(view, kPACBorderKey, border, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [ov.view addSubview:border];

    if (!(gPACFreeActive && gPACFreeVC == m)) {
    border.frame = CGRectInset(vis, -PACBorderInset(), -PACBorderInset());
    CGFloat anchorRadius = radius;
    if (anchorRadius < 1.0) {
        anchorRadius = MIN(CGRectGetWidth(vis), CGRectGetHeight(vis)) * 0.5;
    }
    border.layer.cornerRadius = anchorRadius + PACBorderInset();
    }
    border.hidden = NO;
    if (borderIsNew) PACAnimateChromeEntry(border);

    UIButton *rm = objc_getAssociatedObject(view, kPACRemoveKey);
    BOOL rmIsNew = (rm == nil);
    if (rmIsNew) {
        rm = PACMakeRemoveButton(mid);
        [rm addTarget:[PACEditProxy shared] action:@selector(removeTap:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(view, kPACRemoveKey, rm, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [ov.view addSubview:rm];
    }
    CGFloat rmSize = 30.0;
    rm.frame = CGRectMake(vis.origin.x - 8.0, vis.origin.y - 8.0, rmSize, rmSize);
    rm.hidden = NO;
    if (rmIsNew) PACAnimateChromeEntryDelayed(rm, 0.04);

    BOOL supportsResize = PACModuleSupportsResizing(mid);
    objc_setAssociatedObject(PACModuleButtonView(view), kPACIconPinKey,
                             supportsResize ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIButton *rz = objc_getAssociatedObject(view, kPACResizeKey);
    if (supportsResize) {
        BOOL rzIsNew = (rz == nil);
        if (rzIsNew) {
            rz = PACMakeResizeButton(mid);
            objc_setAssociatedObject(view, kPACResizeKey, rz, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UIPanGestureRecognizer *rp = [[UIPanGestureRecognizer alloc] initWithTarget:[PACEditProxy shared] action:@selector(resizePan:)];
            rp.maximumNumberOfTouches = 1;
            rp.cancelsTouchesInView = YES;
            [rz addGestureRecognizer:rp];
            [ov.view addSubview:rz];
        }
        CGFloat rzSize = 42.0;
        CGFloat rzOverhang = 2.0;
        rz.frame = CGRectMake(CGRectGetMaxX(vis) - rzSize + rzOverhang,
                              CGRectGetMaxY(vis) - rzSize + rzOverhang,
                              rzSize, rzSize);
        rz.hidden = NO;
        if (rzIsNew) PACAnimateChromeEntryDelayed(rz, 0.04);
    } else if (rz) {
        [rz removeFromSuperview];
        objc_setAssociatedObject(view, kPACResizeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    PACRefreshPresentation(m, ov);
}

static void PACStripChrome(UIViewController *m) {
    UIView *view = m.view;
    if (!view) return;
    objc_setAssociatedObject(PACModuleButtonView(view), kPACIconPinKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [objc_getAssociatedObject(view, kPACBorderKey) removeFromSuperview];
    [objc_getAssociatedObject(view, kPACRemoveKey) removeFromSuperview];
    [objc_getAssociatedObject(view, kPACResizeKey) removeFromSuperview];
    objc_setAssociatedObject(view, kPACBorderKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, kPACRemoveKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, kPACResizeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void PACInstallGestures(UIViewController *ov) {
    if (!ov.view) return;
    if (objc_getAssociatedObject(ov, kPACGestKey)) return;
    objc_setAssociatedObject(ov, kPACGestKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[PACEditProxy shared] action:@selector(bgHold:)];
    hold.minimumPressDuration = 0.55;
    hold.cancelsTouchesInView = NO;
    hold.delegate = [PACEditProxy shared];
    objc_setAssociatedObject(hold, kPACOwnGestureKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [ov.view addGestureRecognizer:hold];
}

void PACCEnsureEditGestures(UIViewController *ov) {   // 0.8.160ci: also installed from the presentation state (viewDidAppear alone never ran the install: log had no hold diag at all)
    static int sEnsLog = 0;
    if (!ov || !ov.view) return;
    BOOL had = objc_getAssociatedObject(ov, kPACGestKey) != nil;
    if (!PACEditAllowed()) { if (sEnsLog < 6) { sEnsLog++; PACCSizeLog([NSString stringWithFormat:@"edit gestures: not allowed (enabled %d editPref %d land %d)", (int)gEnabled, (int)gEditModeEnabled, (int)PACIsLandscape()]); } return; }
    PACInstallGestures(ov);
    if (!had && sEnsLog < 6) { sEnsLog++; PACCSizeLog([NSString stringWithFormat:@"edit gestures: installed on %@", NSStringFromClass(ov.class)]); }
}

static BOOL PACLandscapeIsSlider(NSString *mid) {
    if (!mid.length) return NO;
    NSString *l = mid.lowercaseString;
    return [l containsString:@"control-center.displaymodule"] || [l containsString:@"controlcenter.audio"];
}

typedef struct { int w, h, nc; int cx[40], cy[40]; int sel; } PACLItem;
static int PACLDFS(PACLItem *it, int n, int i, BOOL occ[12][12], int *nodes) {
    if (i == n) return 1;
    if ((*nodes)++ > 200000) return -1;
    PACLItem *p = &it[i];
    for (int c = 0; c < p->nc; c++) {
        int x = p->cx[c], y = p->cy[c];
        BOOL ok = YES;
        for (int yy = y; ok && yy < y + p->h; yy++)
            for (int xx = x; xx < x + p->w; xx++)
                if (occ[yy][xx]) { ok = NO; break; }
        if (!ok) continue;
        for (int yy = y; yy < y + p->h; yy++) for (int xx = x; xx < x + p->w; xx++) occ[yy][xx] = YES;
        p->sel = c;
        int r = PACLDFS(it, n, i + 1, occ, nodes);
        if (r != 0) return r;
        for (int yy = y; yy < y + p->h; yy++) for (int xx = x; xx < x + p->w; xx++) occ[yy][xx] = NO;
    }
    return 0;
}

static BOOL PACLFits(BOOL occ[12][12], NSUInteger cols, NSUInteger rows, NSUInteger x, NSUInteger y, NSUInteger w, NSUInteger h) {
    if (w == 0 || h == 0) return NO;
    if (x + w > cols || y + h > rows) return NO;
    for (NSUInteger yy = y; yy < y + h; yy++)
        for (NSUInteger xx = x; xx < x + w; xx++)
            if (occ[yy][xx]) return NO;
    return YES;
}

static void PACLMark(BOOL occ[12][12], NSUInteger cols, NSUInteger rows, NSUInteger x, NSUInteger y, NSUInteger w, NSUInteger h) {
    for (NSUInteger yy = y; yy < y + h && yy < rows; yy++)
        for (NSUInteger xx = x; xx < x + w && xx < cols; xx++)
            occ[yy][xx] = YES;
}

static CGFloat gPACAccMn = CGFLOAT_MAX, gPACAccMx = -CGFLOAT_MAX, gPACAccTop = CGFLOAT_MAX;

void PACCLandBeginPass(UIView *cv) {
    (void)cv;
    gPACAccMn = CGFLOAT_MAX;
    gPACAccMx = -CGFLOAT_MAX;
    gPACAccTop = CGFLOAT_MAX;
}

void PACCLandEndPass(UIView *cv) {
    // Measured in both modes: with kPACLandFrameScale 0 the same fit is applied via sublayerTransform.
    if (!gEnabled || !PACCLandscapeNow() || !cv || !cv.window) return;
    if (gCCAModuleExpanded || CACurrentMediaTime() < gPACCExpandQuietUntil) return;
    if (gPACAccMn > gPACAccMx) return;
    CGFloat W = cv.window.bounds.size.width;
    CGFloat cw = gPACAccMx - gPACAccMn;
    CGFloat avail = W - 2.0 * kPACLandMargin;
    CGFloat sc = (cw > avail && cw > 1.0) ? avail / cw : 1.0;
    CGFloat mc = (gPACAccMn + gPACAccMx) * 0.5;
    CGFloat top = gPACAccTop;
    BOOL changed = !gPACLandHave || fabs(sc - gPACLandSc) > 0.001 || fabs(mc - gPACLandMc) > 0.5 || fabs(top - gPACLandTop) > 0.5;
    if (!changed) return;
    if (!gPACLandHave) gPACLandOy0 = PACCLandOrigin(cv).y;
    gPACLandSc = sc;
    gPACLandMc = mc;
    gPACLandTop = top;
    gPACLandHave = YES;
    PACCSizeLog([NSString stringWithFormat:@"landscape frame fit mc %.1f top %.1f W %.1f scale %.3f", mc, top, W, sc]);
    __weak UIView *wcv = cv;
    dispatch_async(dispatch_get_main_queue(), ^{ [wcv setNeedsLayout]; });
}

%hook CCUIModuleCollectionView
- (CGRect)frameForLayoutRect:(CCUILayoutRect)rect {
    CGRect f = %orig;
    if (!gEnabled || !PACCLandscapeNow()) return f;
    UIView *cv = (UIView *)(id)self;
    if (!cv.window) return f;
    if (CGRectGetWidth(f) >= 2.0 && CGRectGetWidth(f) <= 360.0 && CGRectGetMinY(f) < PageSpan() * 0.9) {
        gPACAccMn = MIN(gPACAccMn, CGRectGetMinX(f));
        gPACAccMx = MAX(gPACAccMx, CGRectGetMaxX(f));
        gPACAccTop = MIN(gPACAccTop, CGRectGetMinY(f));
    }
    if (!kPACLandFrameScale || !gPACLandHave) return f;
    CGFloat W = cv.window.bounds.size.width;
    CGRect b = cv.bounds;
    CGFloat cx = b.origin.x + b.size.width * 0.5;
    CGFloat cy = b.origin.y + b.size.height * 0.5;
    CGPoint o = PACCLandOrigin(cv);
    CGFloat sc = gPACLandSc;
    CGFloat tx = W * 0.5 - o.x - cx - sc * (gPACLandMc - cx);
    CGFloat ny = gPACLandOy0 - o.y + gPACLandTop + sc * (f.origin.y - gPACLandTop) + kPACLandShift;
    (void)cy;
    return CGRectMake(cx + sc * (f.origin.x - cx) + tx, ny, f.size.width * sc, f.size.height * sc);
}
%end

// 0.8.160: pack the modules of ONE landscape page (8x4). Items: k,x,y,w,h = preferred place. Returns YES and fills result with
// k -> [x, y + yoff, w, h]. Never shrinks; modules that do not fit anywhere are put on the first free cell of that page.
static void PACLPackPage(NSArray<NSDictionary *> *itemsIn, NSUInteger yoff, NSMutableDictionary<NSString *, NSArray *> *result) {
    NSUInteger cols = 8, rows = 4;
    NSMutableArray<NSDictionary *> *all = [itemsIn mutableCopy];
    if (!all.count) return;
    [all sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSUInteger aa = [a[@"w"] unsignedIntegerValue] * [a[@"h"] unsignedIntegerValue];
        NSUInteger ba = [b[@"w"] unsignedIntegerValue] * [b[@"h"] unsignedIntegerValue];
        if (aa != ba) return aa > ba ? NSOrderedAscending : NSOrderedDescending;
        NSUInteger ay = [a[@"y"] unsignedIntegerValue], by = [b[@"y"] unsignedIntegerValue];
        if (ay != by) return ay < by ? NSOrderedAscending : NSOrderedDescending;
        NSUInteger ax = [a[@"x"] unsignedIntegerValue], bx = [b[@"x"] unsignedIntegerValue];
        return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];
    if (all.count <= 24) {
        PACLItem *items = (PACLItem *)calloc(all.count, sizeof(PACLItem));
        BOOL sane = items != NULL;
        for (NSUInteger i = 0; sane && i < all.count; i++) {
            NSDictionary *d = all[i];
            int w = (int)[d[@"w"] unsignedIntegerValue], h = (int)[d[@"h"] unsignedIntegerValue];
            int px = (int)[d[@"x"] unsignedIntegerValue], py = (int)[d[@"y"] unsignedIntegerValue];
            if (w < 1 || h < 1 || w > (int)cols || h > (int)rows) { sane = NO; break; }
            PACLItem *it = &items[i];
            it->w = w; it->h = h; it->nc = 0;
            int cost[40];
            for (int y = 0; y + h <= (int)rows; y++)
                for (int x = 0; x + w <= (int)cols; x++) {
                    if (it->nc >= 40) break;
                    int c = abs(x - px) + abs(y - py);
                    if ((x >= 4) != (px >= 4)) c += 6;
                    if (x < 4 && x + w > 4) c += 4;
                    int j = it->nc++;
                    while (j > 0 && cost[j - 1] > c) { cost[j] = cost[j - 1]; it->cx[j] = it->cx[j - 1]; it->cy[j] = it->cy[j - 1]; j--; }
                    cost[j] = c; it->cx[j] = x; it->cy[j] = y;
                }
        }
        if (sane) {
            BOOL occ[12][12];
            memset(occ, 0, sizeof(occ));
            int nodes = 0;
            if (PACLDFS(items, (int)all.count, 0, occ, &nodes) == 1) {
                for (NSUInteger i = 0; i < all.count; i++) {
                    PACLItem *it = &items[i];
                    result[all[i][@"k"]] = @[@(it->cx[it->sel]), @(it->cy[it->sel] + yoff), @(it->w), @(it->h)];
                }
                free(items);
                return;
            }
        }
        if (items) free(items);
    }
    // fallback: first free cell, full size, never leaves the page
    BOOL occ2[12][12];
    memset(occ2, 0, sizeof(occ2));
    for (NSDictionary *d in all) {
        NSUInteger w = MIN([d[@"w"] unsignedIntegerValue], cols), h = MIN([d[@"h"] unsignedIntegerValue], rows);
        BOOL placed = NO; NSUInteger px = 0, py = 0;
        for (NSUInteger sy = 0; !placed && sy + h <= rows; sy++)
            for (NSUInteger sx = 0; !placed && sx + w <= cols; sx++)
                if (PACLFits(occ2, cols, rows, sx, sy, w, h)) { px = sx; py = sy; placed = YES; }
        if (placed) PACLMark(occ2, cols, rows, px, py, w, h);
        result[d[@"k"]] = @[@(px), @(py + yoff), @(w), @(h)];
    }
}

%hook CCUIModuleCollectionViewController

- (CCUILayoutRect)layoutView:(id)layoutView layoutRectForSubview:(UIView *)subview {
    CCUILayoutRect r = %orig;
    if (gEnabled && PACIsLandscape()) {
        static BOOL busy = NO;
        if (busy) return r;
        NSDictionary *cont = nil;
        @try { cont = [(id)self valueForKey:@"moduleContainerViewByIdentifier"]; }
        @catch (__unused NSException *e) {}
        NSString *myMid = nil;
        for (NSString *key in cont) {
            id value = cont[key];
            UIView *cand = [value isKindOfClass:UIView.class] ? value
                        : ([value respondsToSelector:@selector(view)] ? [value view] : nil);
            if (cand == subview) { myMid = key; break; }
        }
        if (!myMid.length) return r;
        BOOL landHidden = PACConnHiddenFor(myMid);
        BOOL landKeepSlot = landHidden && PACLandPageZeroCloneExists(myMid);
        if (landHidden && !landKeepSlot) {
            int hs = PACHiddenSlot(myMid);
            if (hs >= 0) sPACLandSlotOk[hs] = NO;
            return PACHiddenLayoutRect(r);
        }
        {
            static NSMutableSet<NSString *> *loggedR;
            if (!loggedR) loggedR = [NSMutableSet set];
            NSString *rn = [NSString stringWithFormat:@"landscape rect %@ at %lu,%lu size %lux%lu", myMid,
                            (unsigned long)r.origin.x, (unsigned long)r.origin.y, (unsigned long)r.size.width, (unsigned long)r.size.height];
            if (![loggedR containsObject:rn]) { [loggedR addObject:rn]; PACCSizeLog(rn); }
        }
        busy = YES;
        NSMutableArray<NSDictionary *> *others = [NSMutableArray array];
        for (NSString *key in cont) {
            id value = cont[key];
            UIView *v = [value isKindOfClass:UIView.class] ? value
                      : ([value respondsToSelector:@selector(view)] ? [value view] : nil);
            if (!v) continue;
            if (PACConnHiddenFor(key) && !PACLandPageZeroCloneExists(key)) continue;
            CCUILayoutRect nr = %orig(layoutView, v);
            [others addObject:@{@"k": key, @"x": @(nr.origin.x), @"y": @(nr.origin.y), @"w": @(nr.size.width), @"h": @(nr.size.height)}];
        }
        busy = NO;

        if (gEditModeEnabled) PACEnsureStore();
        NSUInteger cols = 8, rows = 4;
        BOOL occ[12][12];
        memset(occ, 0, sizeof(occ));
        NSMutableDictionary<NSString *, NSArray *> *result = [NSMutableDictionary dictionary];
        NSMutableArray<NSMutableDictionary *> *flow = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *crossList = [NSMutableArray array];
        NSMutableArray<NSDictionary *> *anchList = [NSMutableArray array];
        NSMutableDictionary<NSNumber *, NSMutableArray<NSDictionary *> *> *pageItems = [NSMutableDictionary dictionary];

        for (NSDictionary *o in others) {
            NSString *k = o[@"k"];
            NSUInteger x = [o[@"x"] unsignedIntegerValue], y = [o[@"y"] unsignedIntegerValue];
            NSUInteger w = [o[@"w"] unsignedIntegerValue], h = [o[@"h"] unsignedIntegerValue];
            NSString *lk = k.lowercaseString;
            BOOL isSlider = PACLandscapeIsSlider(k);
            if (isSlider) { w = 1; h = 2; }
            NSUInteger nw = w, nh = h;
            if (!isSlider && gEditModeEnabled && ((nw == 1 && nh == 1) || [lk containsString:@"nowplaying"])) {
                NSArray<NSNumber *> *sv = gEditSizes[k];
                if (sv.count >= 2) {
                    NSUInteger sw = sv[0].unsignedIntegerValue, sh = sv[1].unsignedIntegerValue;
                    if (sw >= 1 && sh >= 1) {
                        w = MIN(sw, (NSUInteger)4);
                        h = MIN(sh, rows);
                    }
                }
            }
            BOOL forceAnchor = NO;
            if (!isSlider && PACConnHiddenFor(k)) {
                NSUInteger cw2 = 0, ch2 = 0;
                if (PACLandCloneSize(k, &cw2, &ch2)) { w = MIN(cw2, (NSUInteger)4); h = MIN(ch2, rows); forceAnchor = YES; }
            }
            BOOL modified = (w != nw || h != nh);
            if (!isSlider && modified && [lk containsString:@"nowplaying"]) forceAnchor = YES;
            NSInteger ax = -1, ay = -1;
            if (!modified || forceAnchor) {
                if ([lk containsString:@"connectivitymodule"]) { ax = 0; ay = 0; }
                else if ([lk containsString:@"nowplaying"]) { ax = (PACConnHiddenFor(@"com.apple.control-center.ConnectivityModule") && !PACLandPageZeroCloneExists(@"com.apple.control-center.ConnectivityModule")) ? 0 : 2; ay = 0; }
                else if ([lk containsString:@"orientationlock"]) { ax = 0; ay = 2; }
                else if ([lk containsString:@"airplaymirroring"] || [lk containsString:@"screenmirroring"]) { ax = 1; ay = 2; }
                else if ([lk containsString:@"focus"]) { ax = 0; ay = 3; }
                else if ([lk containsString:@"displaymodule"]) { ax = 2; ay = 2; }
                else if ([lk containsString:@"controlcenter.audio"]) { ax = 3; ay = 2; }
            }
            // 0.8.160: landscape follows the portrait layout the user made. Page 0 of the 4x8 portrait grid is split into two 4x4 halves:
            // portrait rows 1-2 -> left top, 3-4 -> left bottom, 5-6 -> right top, 7-8 -> right bottom. A module that crosses the
            // boundary between row 4 and 5 cannot be split, so it adjusts itself (flow, shrinking if needed).
            BOOL crossing = NO;
            NSInteger itemPage = 0;
            if (gEditModeEnabled) {
                NSArray<NSNumber *> *po = nil;
                NSUInteger cw0 = 0, ch0 = 0;
                if (forceAnchor && PACConnHiddenFor(k)) {
                    // the stock module is hidden: the clone is what the user placed in portrait
                    NSUInteger bestA = NSUIntegerMax;
                    for (NSDictionary *cd in gPACClones) {
                        if (![cd[@"mid"] isEqualToString:k]) continue;
                        NSUInteger ca = [cd[@"a"] unsignedIntegerValue];
                        if (ca < bestA) { bestA = ca; po = @[cd[@"c"] ?: @0, cd[@"a"] ?: @0]; cw0 = [cd[@"w"] unsignedIntegerValue]; ch0 = [cd[@"h"] unsignedIntegerValue]; }
                    }
                }
                if (!po) po = gEditOrigins[[@"P|" stringByAppendingString:k]] ?: gEditOrigins[k];
                NSUInteger stride = gPACPortraitStride ? gPACPortraitStride : 8;
                if (po.count >= 2 && po[1].unsignedIntegerValue / stride == 0) {
                    NSUInteger pc = po[0].unsignedIntegerValue, pr = po[1].unsignedIntegerValue % stride;
                    NSUInteger pw = w, ph = h;
                    if (cw0 && ch0) { pw = MIN(cw0, (NSUInteger)4); ph = MIN(ch0, rows); }
                    else if (!isSlider && !forceAnchor) {
                        NSArray<NSNumber *> *psz = gEditSizes[k];
                        if (psz.count >= 2) { pw = MIN(psz[0].unsignedIntegerValue, (NSUInteger)4); ph = MIN(psz[1].unsignedIntegerValue, (NSUInteger)4); }
                    }
                    NSUInteger half = pr < 4 ? 0 : 4, hr = pr < 4 ? pr : pr - 4;
                    if (pw >= 1 && ph >= 1 && pc + pw <= 4 && hr + ph <= rows) {
                        ax = (NSInteger)(half + pc); ay = (NSInteger)hr; w = pw; h = ph;
                    } else {
                        // crosses the middle: let it flow, ordered like it is in portrait
                        ax = -1; x = half + pc; y = hr; if (pw >= 1 && ph >= 1) { w = MIN(pw, (NSUInteger)4); h = MIN(ph, rows); }
                        crossing = YES;
                        if (y + h > rows) y = rows - h;
                    }
                } else if (po.count >= 2 && !forceAnchor) {
                    // a real module the user put on a NEW page in portrait: it belongs on the same page in landscape, not on top of page 0
                    NSUInteger pc = po[0].unsignedIntegerValue, pr = po[1].unsignedIntegerValue % stride;
                    NSUInteger pw = w, ph = h;
                    if (!isSlider) {
                        NSArray<NSNumber *> *psz = gEditSizes[k];
                        if (psz.count >= 2) { pw = MIN(psz[0].unsignedIntegerValue, (NSUInteger)4); ph = MIN(psz[1].unsignedIntegerValue, (NSUInteger)4); }
                    }
                    itemPage = (NSInteger)(po[1].unsignedIntegerValue / stride);
                    NSUInteger half = pr < 4 ? 0 : 4, hr = pr < 4 ? pr : pr - 4;
                    NSUInteger px0 = half + MIN(pc, (NSUInteger)3), py0 = MIN(hr, rows - 1);
                    if (pw < 1) pw = 1;
                    if (ph < 1) ph = 1;
                    pw = MIN(pw, (NSUInteger)4); ph = MIN(ph, rows);
                    NSMutableArray *pa = pageItems[@(itemPage)];
                    if (!pa) { pa = [NSMutableArray array]; pageItems[@(itemPage)] = pa; }
                    [pa addObject:@{@"k": k, @"x": @(px0), @"y": @(py0), @"w": @(pw), @"h": @(ph)}];
                }
            }
            if (itemPage >= 1) continue;
            if (crossing) {
                [crossList addObject:[@{@"k": k, @"x": @(x), @"y": @(y), @"w": @(w), @"h": @(h)} mutableCopy]];
            } else if (ax >= 0) {
                [anchList addObject:@{@"k": k, @"x": @(ax), @"y": @(ay), @"w": @(w), @"h": @(h)}];
            } else {
                [flow addObject:[@{@"k": k, @"x": @(x), @"y": @(y), @"w": @(w), @"h": @(h)} mutableCopy]];
            }
        }
        // 0.8.160: pack every module at its full size (never shrink). Each module prefers its portrait place; when the free cells
        // are scattered, the others move around until everything fits. Falls back to the greedy placement below if no packing exists.
        {
            NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
            [all addObjectsFromArray:anchList]; [all addObjectsFromArray:crossList]; [all addObjectsFromArray:flow];
            if (all.count > 0 && all.count <= 24) {
                [all sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                    NSUInteger aa = [a[@"w"] unsignedIntegerValue] * [a[@"h"] unsignedIntegerValue];
                    NSUInteger ba = [b[@"w"] unsignedIntegerValue] * [b[@"h"] unsignedIntegerValue];
                    if (aa != ba) return aa > ba ? NSOrderedAscending : NSOrderedDescending;
                    NSUInteger ax = [a[@"x"] unsignedIntegerValue], bx = [b[@"x"] unsignedIntegerValue];
                    if (ax != bx) return ax < bx ? NSOrderedAscending : NSOrderedDescending;
                    NSUInteger ay = [a[@"y"] unsignedIntegerValue], by = [b[@"y"] unsignedIntegerValue];
                    return ay < by ? NSOrderedAscending : (ay > by ? NSOrderedDescending : NSOrderedSame);
                }];
                PACLItem *items = (PACLItem *)calloc(all.count, sizeof(PACLItem));
                BOOL sane = items != NULL;
                for (NSUInteger i = 0; sane && i < all.count; i++) {
                    NSDictionary *d = all[i];
                    int w = (int)[d[@"w"] unsignedIntegerValue], h = (int)[d[@"h"] unsignedIntegerValue];
                    int px = (int)[d[@"x"] unsignedIntegerValue], py = (int)[d[@"y"] unsignedIntegerValue];
                    if (w < 1 || h < 1 || w > (int)cols || h > (int)rows) { sane = NO; break; }
                    PACLItem *it = &items[i];
                    it->w = w; it->h = h; it->nc = 0;
                    int cost[40];
                    for (int y = 0; y + h <= (int)rows; y++)
                        for (int x = 0; x + w <= (int)cols; x++) {
                            if (it->nc >= 40) break;
                            int c = abs(x - px) + abs(y - py);
                            if ((x >= 4) != (px >= 4)) c += 6;
                            if (x < 4 && x + w > 4) c += 4;
                            int j = it->nc++;
                            while (j > 0 && cost[j - 1] > c) { cost[j] = cost[j - 1]; it->cx[j] = it->cx[j - 1]; it->cy[j] = it->cy[j - 1]; j--; }
                            cost[j] = c; it->cx[j] = x; it->cy[j] = y;
                        }
                }
                if (sane) {
                    BOOL pocc[12][12];
                    memcpy(pocc, occ, sizeof(pocc));
                    int nodes = 0;
                    if (PACLDFS(items, (int)all.count, 0, pocc, &nodes) == 1) {
                        for (NSUInteger i = 0; i < all.count; i++) {
                            PACLItem *it = &items[i];
                            result[all[i][@"k"]] = @[@(it->cx[it->sel]), @(it->cy[it->sel]), @(it->w), @(it->h)];
                        }
                        memcpy(occ, pocc, sizeof(pocc));
                        [anchList removeAllObjects]; [crossList removeAllObjects]; [flow removeAllObjects];
                    } else {
                        PACCSizeLog([NSString stringWithFormat:@"landscape pack failed (%d nodes), greedy fallback", nodes]);
                    }
                }
                if (items) free(items);
            }
        }
        // modules that fit their portrait place go first and keep size and place
        for (NSDictionary *it in anchList) {
            NSUInteger ax2 = [it[@"x"] unsignedIntegerValue], ay2 = [it[@"y"] unsignedIntegerValue];
            NSUInteger w = [it[@"w"] unsignedIntegerValue], h = [it[@"h"] unsignedIntegerValue];
            if (PACLFits(occ, cols, rows, ax2, ay2, w, h)) {
                PACLMark(occ, cols, rows, ax2, ay2, w, h);
                result[it[@"k"]] = @[@(ax2), @(ay2), @(w), @(h)];
            } else {
                [flow addObject:[it mutableCopy]];   // its place was taken: it moves to a free place near the same half
            }
        }
        // 0.8.160: modules that cannot be split between the two halves (sliders crossing portrait rows 4/5) keep their full size and
        // move to the half where they fit; they are placed first, then the other modules fill the places that are left.
        // biggest first (Now Playing 4x2, clones) so they get a whole half before the thin sliders
        [crossList sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSUInteger aa = [a[@"w"] unsignedIntegerValue] * [a[@"h"] unsignedIntegerValue];
            NSUInteger ba = [b[@"w"] unsignedIntegerValue] * [b[@"h"] unsignedIntegerValue];
            if (aa != ba) return aa > ba ? NSOrderedAscending : NSOrderedDescending;
            NSUInteger ay = [a[@"y"] unsignedIntegerValue], by = [b[@"y"] unsignedIntegerValue];
            return ay < by ? NSOrderedAscending : (ay > by ? NSOrderedDescending : NSOrderedSame);
        }];
        for (NSDictionary *it in crossList) {
            NSUInteger w = [it[@"w"] unsignedIntegerValue], h = [it[@"h"] unsignedIntegerValue];
            NSUInteger wx = [it[@"x"] unsignedIntegerValue], wy = [it[@"y"] unsignedIntegerValue];
            BOOL placed = NO; NSUInteger px = 0, py = 0;
            if (PACLFits(occ, cols, rows, wx, wy, w, h)) { px = wx; py = wy; placed = YES; }
            NSUInteger firstHalf = wx >= 4 ? 4 : 0;
            for (NSUInteger pass = 0; pass < 2 && !placed; pass++) {
                NSUInteger hs = pass == 0 ? firstHalf : (firstHalf == 0 ? 4 : 0);
                for (NSUInteger sy = 0; !placed && sy < rows; sy++)
                    for (NSUInteger sx = hs; !placed && sx < hs + 4; sx++)
                        if (PACLFits(occ, cols, rows, sx, sy, w, h)) { px = sx; py = sy; placed = YES; }
            }
            if (placed) { PACLMark(occ, cols, rows, px, py, w, h); result[it[@"k"]] = @[@(px), @(py), @(w), @(h)]; }
            else [flow addObject:[it mutableCopy]];
        }
        [flow sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            NSUInteger ax = [a[@"x"] unsignedIntegerValue], bx = [b[@"x"] unsignedIntegerValue];
            if (ax != bx) return ax < bx ? NSOrderedAscending : NSOrderedDescending;
            NSUInteger ay = [a[@"y"] unsignedIntegerValue], by = [b[@"y"] unsignedIntegerValue];
            if (ay != by) return ay < by ? NSOrderedAscending : NSOrderedDescending;
            return NSOrderedSame;
        }];
        for (NSMutableDictionary *it in flow) {
            NSUInteger w = [it[@"w"] unsignedIntegerValue], h = [it[@"h"] unsignedIntegerValue];
            BOOL placed = NO;
            NSUInteger px = 0, py = 0;
            NSUInteger ownHalf = [it[@"x"] unsignedIntegerValue] >= 4 ? 4 : 0;
            for (NSUInteger pass = 0; pass < 2 && !placed; pass++) {
                NSUInteger hs = (pass == 0) ? ownHalf : (ownHalf == 0 ? 4 : 0);
                for (NSUInteger sy = 0; !placed && sy < rows; sy++) {
                    for (NSUInteger sx = hs; !placed && sx < hs + 4; sx++) {
                        if (PACLFits(occ, cols, rows, sx, sy, w, h)) {
                            px = sx; py = sy; placed = YES;
                        }
                    }
                }
            }
            // nothing free for the full size: shrink (height first, then width) so modules never pile up on top of each other
            for (NSUInteger shrink = 0; !placed && shrink < 3; shrink++) {
                if (shrink == 0 && h > 1) h = 1;
                else if (shrink == 1 && w > 1) w = 1;
                else if (shrink == 2) { w = 1; h = 1; }
                for (NSUInteger sy = 0; !placed && sy < rows; sy++)
                    for (NSUInteger sx = 4; !placed && sx < cols + 4; sx++) {
                        NSUInteger xx = sx % cols;
                        if (PACLFits(occ, cols, rows, xx, sy, w, h)) { px = xx; py = sy; placed = YES; }
                    }
            }
            if (placed) PACLMark(occ, cols, rows, px, py, w, h);
            result[it[@"k"]] = @[@(px), @(py), @(w), @(h)];
        }

        // pages >= 1: same landscape layout per page, each page offset by the landscape page stride (in grid rows)
        if (pageItems.count) {
            CGFloat stepL = PACCGridCell() + PACCGridGap();
            NSUInteger Ls = stepL > 1.0 ? (NSUInteger)llround(PageSpan() / stepL) : 5;
            if (Ls < 4) Ls = 4;
            for (NSNumber *pn in pageItems) {
                PACLPackPage(pageItems[pn], (NSUInteger)pn.integerValue * Ls, result);
            }
        }
        NSArray *mine = result[myMid];
        if (mine.count >= 4) {
            CCUILayoutPoint p = { [mine[0] unsignedIntegerValue], [mine[1] unsignedIntegerValue] };
            CCUILayoutSize s = { [mine[2] unsignedIntegerValue], [mine[3] unsignedIntegerValue] };
            r.origin = p;
            r.size = s;
        }
        if (landKeepSlot) {
            int hs = PACHiddenSlot(myMid);
            if (hs >= 0) { sPACLandSlot[hs] = r; sPACLandSlotOk[hs] = YES; }
            return PACHiddenLayoutRect(r);
        }
        return r;
    }
    if (!PACEditAllowed()) return r;
    PACRefreshGridConstants();

    NSDictionary *containers = nil;
    @try { containers = [(id)self valueForKey:@"moduleContainerViewByIdentifier"]; }
    @catch (__unused NSException *e) {}
    __block NSString *mid = nil;
    [containers enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        UIView *cand = [value isKindOfClass:UIView.class] ? value
                    : ([value respondsToSelector:@selector(view)] ? [value view] : nil);
        if (cand == subview) { mid = key; *stop = YES; }
    }];
    if (!mid.length) return r;
    if (PACConnHiddenFor(mid)) return PACHiddenLayoutRect(r);

    PACEnsureStore();

    PACMigrateMissingOrigins(OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController));

    if (!PACGetOrigin(mid) && !gEditOrigins[mid]) {
        PACSetOrigin(mid, @[@(r.origin.x), @(r.origin.y)]);
    }

    NSArray<NSNumber *> *sz = gEditSizes[mid];
    if (sz.count >= 2) {
        CCUILayoutSize s = { sz[0].unsignedIntegerValue, sz[1].unsignedIntegerValue };
        r.size = s;
    }

    BOOL pendingFresh = gPACPendingResizeID &&
                        [mid isEqualToString:gPACPendingResizeID] &&
                        gPACPendingResizeSize.width &&
                        gPACPendingResizeSize.height &&
                        (CACurrentMediaTime() - gPACPendingResizeLastTouch) < 3.0;
    if (pendingFresh) {
        r.size = gPACPendingResizeSize;
    }

    NSArray<NSNumber *> *o = PACGetOrigin(mid);
    if (!o) o = gEditOrigins[mid];
    if (o.count >= 2) {
        CCUILayoutPoint p = { o[0].unsignedIntegerValue, o[1].unsignedIntegerValue };
        r.origin = p;
    }
    return r;
}

- (CCUILayoutSize)moduleLayoutSizeForContentModuleContext:(id)context forOrientation:(NSInteger)orientation {
    CCUILayoutSize s = %orig;
    if (gEnabled && PACIsLandscape()) {
        NSString *lm = nil;
        if ([context respondsToSelector:@selector(moduleIdentifier)]) {
            lm = ((id (*)(id, SEL))objc_msgSend)(context, @selector(moduleIdentifier));
        }
        if (PACLandscapeIsSlider(lm) && s.height > 2) s.height = 2;
        if (lm.length && !PACLandscapeIsSlider(lm) && gEditModeEnabled) {
            PACEnsureStore();
            NSArray<NSNumber *> *lsz = gEditSizes[lm];
            {
                static NSMutableSet<NSString *> *loggedL;
                if (!loggedL) loggedL = [NSMutableSet set];
                NSString *ln = [NSString stringWithFormat:@"landscape size %@ native %lux%lu saved %@ orient %ld", lm,
                                (unsigned long)s.width, (unsigned long)s.height, lsz ? [lsz componentsJoinedByString:@"x"] : @"-", (long)orientation];
                if (![loggedL containsObject:ln]) { [loggedL addObject:ln]; PACCSizeLog(ln); }
            }
            if (lsz.count >= 2) {
                NSUInteger lw = lsz[0].unsignedIntegerValue, lh = lsz[1].unsignedIntegerValue;
                if (lw >= 1 && lw <= 8 && lh >= 1 && lh <= 4) {
                    CCUILayoutSize ls = { lw, lh };
                    s = ls;
                }
            }
        }
        return s;
    }
    if (!PACEditAllowed()) return s;
    NSString *mid = nil;
    if ([context respondsToSelector:@selector(moduleIdentifier)]) {
        mid = ((id (*)(id, SEL))objc_msgSend)(context, @selector(moduleIdentifier));
    }
    if (!mid.length) return s;
    PACEnsureStore();

    NSArray<NSNumber *> *sz = gEditSizes[mid];
    if (sz.count >= 2) {
        CCUILayoutSize ns = { sz[0].unsignedIntegerValue, sz[1].unsignedIntegerValue };
        s = ns;
    }

    BOOL pendingFresh = gPACPendingResizeID &&
                        [mid isEqualToString:gPACPendingResizeID] &&
                        gPACPendingResizeSize.width &&
                        gPACPendingResizeSize.height &&
                        (CACurrentMediaTime() - gPACPendingResizeLastTouch) < 3.0;
    if (pendingFresh) {
        s = gPACPendingResizeSize;
    }
    return s;
}

%end

%hook CALayer

- (void)addAnimation:(CAAnimation *)anim forKey:(NSString *)key {
    if (gEditModeActive && PACShouldBlockGlyphAnimation((CALayer *)self, anim)) return;
    // 0.8.160: the stock open animation animates cornerRadius with explicit values: rewrite them for 2x2 (see PACCLayerIn2x2Module)
    if (gEnabled && [anim isKindOfClass:CABasicAnimation.class] && [((CABasicAnimation *)anim).keyPath isEqualToString:@"cornerRadius"]) {
        CGFloat r2 = 0.0;
        if (PACCLayerIn2x2Module((CALayer *)self, &r2)) {
            CABasicAnimation *fixed = [(CABasicAnimation *)anim copy];
            if (fixed.fromValue) fixed.fromValue = @(r2);
            if (fixed.toValue) fixed.toValue = @(r2);
            if (fixed.byValue) fixed.byValue = nil;
            anim = fixed;
        }
    }
    %orig(anim, key);
    if (!gEditModeActive && gEnabled && gPACClones.count) PACCMirrorNativeAnimation((CALayer *)self, anim, key);
}

%end

static UIView *PACCFindStatusBarView(UIView *root) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger i = 0;
    while (i < q.count && i < 500) {
        UIView *v = q[i++];
        if ([NSStringFromClass(v.class) isEqualToString:@"CCUIStatusBar"]) return v;
        [q addObjectsFromArray:v.subviews];
    }
    return nil;
}

%hook UIViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (gEnabled && kPACPortScaleOn && [NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        UIView *sbv = PACCFindStatusBarView(((UIViewController *)self).view);
        if (sbv) { [sbv.layer removeAllAnimations]; sbv.alpha = 1.0; }
    }
    if (gEnabled && !gEditModeActive && [NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        __weak UIViewController *wov = (UIViewController *)self;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *ov = wov;
            if (ov && !gEditModeActive) PACCOpenSquash(ov);
        });
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    if (gEnabled && kPACPortScaleOn && !PACIsLandscape() && CGRectGetHeight(UIScreen.mainScreen.bounds) < 800.0 &&
        [NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        UIView *sbv = PACCFindStatusBarView(((UIViewController *)self).view);
        if (sbv) [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ sbv.alpha = 0.0; } completion:nil];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!PACEditAllowed()) return;
    if ([NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        PACRefreshGridConstants();
        PACInstallGestures((UIViewController *)self);
        UIViewController *selfOv = (UIViewController *)self;
        PACKeepGlassLocked(selfOv, YES);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PACUpdateGridMetrics(selfOv);
        });
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if ([NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) PACKeepGlassLocked(nil, NO);
    if (!gEditModeActive) return;
    if ([NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        [[PACEditProxy shared] exitEditOn:(UIViewController *)self];
    }
}
%end

%hook CCUIContentModuleContainerViewController

- (void)viewDidLayoutSubviews {
    %orig;
    PACCFocusSyncExpanded((UIViewController *)self);
    if (!PACEditAllowed()) {
        if (PACIsLandscape()) PACTearDownModule((UIViewController *)self);
        return;
    }
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    UIViewController *module = (UIViewController *)self;

    PACApplyRadiusToModule(module);
    PACRefreshPresentation(module, ov);

    __weak UIViewController *wm = module;
    __weak UIViewController *wo = ov;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *m2 = wm, *o2 = wo;
        if (!m2 || !o2) return;
        PACCCrumb("module layout: grid metrics");
        PACUpdateGridMetrics(o2);
        PACCSyncClones(o2, NO);
        PACCCrumb("module layout: radius + presentation");
        PACApplyRadiusToModule(m2);
        PACRefreshPresentation(m2, o2);
    });
}

%end

%hook CCUIButtonModuleView

- (void)setHighlighted:(BOOL)highlighted {
    BOOL wasHi = ((UIControl *)(id)self).highlighted;
    %orig;
    if (!gEnabled || gEditModeActive || wasHi == highlighted) return;
    UIView *bv = (UIView *)(id)self;
    CGSize bsz = bv.bounds.size;
    if (bsz.width > 100.0 || bsz.width < 30.0 || fabs(bsz.width - bsz.height) > 6.0) return;
    if (highlighted) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ bv.transform = CGAffineTransformMakeScale(0.88, 0.88); } completion:nil];
    } else {
        [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.38 initialSpringVelocity:9
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ bv.transform = CGAffineTransformIdentity; } completion:nil];
    }
}

- (void)setSelected:(BOOL)selected {
    %orig;
    UIView *selfView = (UIView *)(id)self;
    NSString *glyphMid = objc_getAssociatedObject(selfView, kPACCC18MidKey);
    if (glyphMid.length) PACApplyCC18Glyph(selfView, glyphMid, NO);
    [selfView setNeedsLayout];
}

- (void)layoutSubviews {
    %orig;
    UIView *glyphSelf = (UIView *)(id)self;
    NSString *glyphMid2 = objc_getAssociatedObject(glyphSelf, kPACCC18MidKey);
    if (glyphMid2.length) {
        if (glyphSelf.bounds.size.height <= kPACCell * 1.2) PACApplyCC18Glyph(glyphSelf, glyphMid2, NO);
        else if ([glyphSelf viewWithTag:9101] || [glyphSelf viewWithTag:9102]) {
            // bigger sizes (2x2 ...): the stock layout brings the stock glyph back (centred) - keep it hidden while our CC18 icon is there
            for (UIView *sg in PACCompactGlyphHosts(glyphSelf)) if (sg.alpha > 0.01) sg.alpha = 0.0;
            PACCC18HideExtraGlyphs(glyphSelf, YES);
        }
    }
    BOOL landscape = PACIsLandscape();
    UIResponder *r = (UIResponder *)(id)self;
    UIViewController *module = nil;
    while (r) {
        if ([r isKindOfClass:UIViewController.class] &&
            [NSStringFromClass(((UIViewController *)r).class) containsString:@"ContentModuleContainerViewController"]) {
            module = (UIViewController *)r;
            break;
        }
        r = r.nextResponder;
    }
    if (module) {
        NSString *glassMid = PACMid(module);
        if ([glassMid hasPrefix:@"zilvyn.ccock26.module."]) {
            CGFloat glassRadius = glyphSelf.layer.cornerRadius;
            if (glassRadius < 1.0) glassRadius = glyphSelf.superview.layer.cornerRadius;
            if (glassRadius < 1.0) glassRadius = MIN(glyphSelf.bounds.size.width, glyphSelf.bounds.size.height) * 0.5;
            // 0.8.160: on the lock screen the overlay window differs and the glass is not installed, so hiding the stock material left the
            // Wi-Fi / Bluetooth / Hotspot / Cellular pills empty. Keep the stock platter there, like ControlCenter26 does.
            if (PACCDeviceIsUILocked()) {
                for (NSString *key in @[@"moduleMaterialView", @"backgroundView", @"_backgroundView"]) {
                    @try {
                        id bg = [module.view valueForKey:key];
                        if ([bg isKindOfClass:UIView.class] && ((UIView *)bg).tag != 190001) ((UIView *)bg).hidden = NO;
                    } @catch (__unused NSException *e) {}
                }
                PACCLIQRemoveGlassFrom(glyphSelf);
            } else if (PACCLIQApplyGlass(glyphSelf, glassRadius)) {
                for (NSString *key in @[@"moduleMaterialView", @"backgroundView", @"_backgroundView"]) {
                    @try {
                        id bg = [module.view valueForKey:key];
                        if ([bg isKindOfClass:UIView.class] && ((UIView *)bg).tag != 190001) ((UIView *)bg).hidden = YES;
                    } @catch (__unused NSException *e) {}
                }
            }
        }
    }
    if (!landscape && !PACEditAllowed()) return;
    if (!module) return;
    if (landscape) { PACTearDownModule(module); return; }
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;

    PACApplyRadiusToModule(module);
    PACRefreshPresentation(module, ov);

    __weak UIViewController *wm = module;
    __weak UIViewController *wo = ov;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *m2 = wm, *o2 = wo;
        if (!m2 || !o2) return;
        PACApplyRadiusToModule(m2);
        PACRefreshPresentation(m2, o2);
    });
}

%end

%hook CCUIModularControlCenterOverlayViewController

%new
- (void)presentAddSheet {
    if (!PACEditAllowed()) return;
    UIViewController *ov = (UIViewController *)self;
    PACRefreshGridConstants();
    if (gEditModeActive) {
        [[PACEditProxy shared] addControlTap:nil];
        return;
    }
    [[PACEditProxy shared] enterEditOverlay:ov];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[PACEditProxy shared] addControlTap:nil];
    });
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    %orig;
    gPACRotationQuietUntil = CACurrentMediaTime() + 1.0;
    if (size.width > size.height) {
        UIViewController *ov = (UIViewController *)self;
        if (gEditModeActive) [[PACEditProxy shared] exitEditOn:ov];
        PACTearDownAllModules(ov);
    }
    [coordinator animateAlongsideTransition:nil
                                 completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
        PACScheduleRotationRefresh();
    }];
}

- (void)setPresentationState:(NSInteger)state {
    %orig;
    if (state == 1) return;
    if (!gEditModeActive) return;
    if (CACurrentMediaTime() - gEditModeEnteredAt < 1.0) return;
    [[PACEditProxy shared] exitEditOn:(UIViewController *)self];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (PACIsLandscape()) {
        PACTearDownAllModules((UIViewController *)self);
        return;
    }
    if (!PACEditAllowed()) return;
    UIViewController *ov = (UIViewController *)self;
    if (!ov.view) return;

    PACRefreshGridConstants();

    for (NSInteger i = 0; i < 8; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(i * 0.12 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *o2 = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
            if (!o2) return;
            if (!PACEditAllowed()) return;
            for (UIViewController *m in ModuleControllers(o2)) {
                PACApplyRadiusToModule(m);
                PACRefreshPresentation(m, o2);
            }
        });
    }
}

%end

static void PACPostRotationRefresh(void) {
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return;
    if (PACIsLandscape()) {
        if (gEditModeActive) [[PACEditProxy shared] exitEditOn:ov];
        PACTearDownAllModules(ov);
        return;
    }
    if (!PACEditAllowed()) return;
    PACRefreshGridConstants();
    for (UIViewController *m in ModuleControllers(ov)) {
        if (!m.view) continue;
        objc_setAssociatedObject(m.view, kPACLastPresKey,   nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(m.view, kPACLastRadiusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        PACApplyRadiusToModule(m);
        PACRefreshPresentation(m, ov);
    }
}

static void PACScheduleRotationRefresh(void) {
    gPACRotationQuietUntil = CACurrentMediaTime() + 1.0;
    static const double delays[] = { 0.0, 0.15, 0.45, 0.90 };
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ PACPostRotationRefresh(); });
    }
}

static void PACEditReload(__unused CFNotificationCenterRef c,
                          __unused void *o, __unused CFStringRef n,
                          __unused const void *obj,
                          __unused CFDictionaryRef u) {
    if (!gEditModeEnabled && gEditModeActive) {
        UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
        if (ov) [[PACEditProxy shared] exitEditOn:ov];
    }
}

%ctor {
    @autoreleasepool {
        LoadPrefs();
        PACInitCachedClasses();
        if (gEnabled) { // master switch
        %init(_ungrouped);
        PACInstallGlassFix();
        for (int i = 1; i <= 6; i++)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PACInstallGlassFix(); });
        }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, PACEditReload,
                                        (__bridge CFStringRef)kReloadNotification,
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            UIDeviceOrientation o = UIDevice.currentDevice.orientation;
            if (!UIDeviceOrientationIsPortrait(o) && !UIDeviceOrientationIsLandscape(o)) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (PACIsLandscape() && gEditModeActive) {
                    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
                    if (ov) [[PACEditProxy shared] exitEditOn:ov];
                }
                PACScheduleRotationRefresh();
            });
        }];
    }
}


@interface PACCRadioBridge : NSObject
+ (NSInteger)stateForKind:(NSInteger)kind;
+ (void)toggleKind:(NSInteger)kind;
@end

@implementation PACCRadioBridge
+ (UIControl *)buttonForKind:(NSInteger)kind {
    NSArray<NSString *> *keys = @[@"wifi", @"cell", @"bt", @"hotspot", @"air"];
    if (kind < 0 || kind >= (NSInteger)keys.count) return nil;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!ov) return nil;
    for (UIViewController *m in ModuleControllers(ov)) {
        NSString *mid = PACMid(m);
        if (mid.length && PACCBigKind(mid) == 1) return PACCBigFindRound(m.view, keys[(NSUInteger)kind]);
    }
    return nil;
}
+ (NSInteger)stateForKind:(NSInteger)kind {
    UIControl *b = [self buttonForKind:kind];
    if (!b) return -1;
    return b.isSelected ? 1 : 0;
}
+ (void)toggleKind:(NSInteger)kind {
    UIControl *b = [self buttonForKind:kind];
    if (!b) return;
    [b sendActionsForControlEvents:UIControlEventTouchUpInside];
    [b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
}
@end

static void PACCDumpLayoutMethods(UIViewController *ov) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObjects:@"CCUIModuleCollectionViewController", @"CCUILayoutView", @"CCUIModuleCollectionView", @"CCUIContentModuleContainerView", nil];
    UIViewController *col = ModuleCollection(ov);
    if (col) {
        [names addObject:NSStringFromClass(col.class)];
        [names addObject:NSStringFromClass(col.view.class)];
        for (UIView *sv in col.view.subviews) [names addObject:NSStringFromClass(sv.class)];
    }
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSArray<NSString *> *keys = @[@"etric", @"ize", @"pacing", @"adding", @"ayout", @"rid", @"ell", @"ap", @"nset", @"cale", @"olumn", @"ow"];
    for (NSString *cn in names) {
        if ([seen containsObject:cn]) continue;
        [seen addObject:cn];
        Class c = NSClassFromString(cn);
        if (!c) continue;
        for (Class k = c; k && k != UIView.class && k != UIViewController.class && k != NSObject.class; k = class_getSuperclass(k)) {
            unsigned int n = 0;
            Method *ms = class_copyMethodList(k, &n);
            NSMutableArray<NSString *> *hits = [NSMutableArray array];
            for (unsigned int i = 0; i < n; i++) {
                NSString *sn = NSStringFromSelector(method_getName(ms[i]));
                for (NSString *key in keys) if ([sn containsString:key]) { [hits addObject:sn]; break; }
            }
            free(ms);
            if (hits.count) PACCSizeLog([NSString stringWithFormat:@"methods %@ (%@): %@", NSStringFromClass(k), cn, [hits componentsJoinedByString:@" "]]);
        }
    }
}

void PACCLandscapeRefresh(UIViewController *ov) {
    if (!ov || !PACIsLandscape()) return;
    PACCDumpLayoutMethods(ov);
    PACCSyncClones(ov, NO);
    static NSMutableSet<NSString *> *loggedP;
    if (!loggedP) loggedP = [NSMutableSet set];
    for (UIViewController *m in ModuleControllers(ov)) {
        if (!m.view) continue;
        NSString *mid = PACMid(m);
        if (!mid.length) continue;
        NSUInteger cw = 1, ch = 1;
        PACPresentationSize(mid, &cw, &ch);
        BOOL el = PACLandEligible(m);
        if (cw == 1 && ch == 1 && !el) continue;
        UIView *pres = objc_getAssociatedObject(m.view, kPACPresKey);
        UIView *bv = PACModuleButtonView(m.view);
        NSString *ln = [NSString stringWithFormat:@"landscape pres %@ eligible %d pres %d saved %lux%lu bounds %@ enabled %d editEnabled %d",
                        mid, (int)el, (int)(pres != nil), (unsigned long)cw, (unsigned long)ch,
                        NSStringFromCGSize(bv.bounds.size), (int)gEnabled, (int)gEditModeEnabled];
        if (![loggedP containsObject:ln]) { [loggedP addObject:ln]; PACCSizeLog(ln); }
        if (el) PACRunMaybeWithoutAnimation(^{ PACRefreshPresentationImpl(m, ov); });
    }
}
