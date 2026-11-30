#import "PACC.h"

@interface CCAPageIndicator () <UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) NSUInteger dragStartPage;
@property (nonatomic, assign) NSUInteger interactiveStartPage;
@property (nonatomic, assign) CGFloat interactiveProgress;
@property (nonatomic, assign) CGFloat interactiveTranslation;
@property (nonatomic, assign) CFTimeInterval interactiveBeganTime;
@property (nonatomic, assign) CFTimeInterval lastSampleTime;
@property (nonatomic, assign) CGFloat viscousProgress;
@property (nonatomic, assign) CGFloat previousRawProgress;
@property (nonatomic, assign) CGFloat filteredVelocity;
@property (nonatomic, assign) CGFloat jelloScaleX;
@property (nonatomic, assign) CGFloat jelloScaleY;
@property (nonatomic, assign) CGFloat heldScale;
@property (nonatomic, assign) CGFloat heldAlphaFactor;
@property (nonatomic, weak) UIView *savedCollectionView;
@property (nonatomic, assign) CGRect restHostFrame;
@property (nonatomic, assign) NSUInteger animationToken;
@property (nonatomic, strong) UIPanGestureRecognizer *panRecognizer;
@property (nonatomic, assign) CATransform3D baseCollectionSublayerTransform;
@property (nonatomic, assign) BOOL suspendedForLandscape;
@end

static BOOL PACCIndicatorIsLandscape(void) {
    CGSize size = UIScreen.mainScreen.bounds.size;
    return size.width > size.height;
}

static NSArray<NSString *> *PACCIndicatorIcons(void) {
    static NSArray<NSString *> *icons;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        icons = @[@"heart.fill", @"music.note", @"pawprint.fill"];
    });
    return icons;
}

static UIImage *PACCIndicatorSymbolForPage(NSUInteger index, CGFloat pointSize) {
    NSArray<NSString *> *icons = PACCIndicatorIcons();
    NSString *name = @"circle.fill";
    if (index == 0) name = icons[0];
    else if ((NSInteger)index == PACCMediaPageIndex()) name = icons[1];
    else if ((NSInteger)index == PACCPromoPageIndex()) name = icons[2];
    else {
        int kind = PACCPageContentKind(index);
        if (kind == 1) name = @"antenna.radiowaves.left.and.right";
        else if (kind == 2) name = @"music.note";
    }

    if ([name isEqualToString:@"music.note"]) {
        UIImage *bundled = PACCBundledSymbol(@"music", UIColor.whiteColor, NO);
        if (bundled) {
            if (!bundled.symbolConfiguration) {
                UIImageSymbolConfiguration *mc = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];
                bundled = [bundled imageByApplyingSymbolConfiguration:mc] ?: bundled;
            }
            return [bundled imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    }
    if ([name isEqualToString:@"circle.fill"]) pointSize *= 0.62;
    UIImage *image = PACCBundledSymbol(name, UIColor.whiteColor, NO);
    if (!image) image = [UIImage systemImageNamed:name];
    if (!image && [name isEqualToString:@"network.connected.to.line.below.fill"]) image = [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"];
    if (!image) return nil;

    if (!image.symbolConfiguration) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:pointSize
                                                            weight:UIImageSymbolWeightSemibold];
        image = [image imageByApplyingSymbolConfiguration:cfg] ?: image;
    }
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static CATransform3D PACCScrubTarget(UIView *cv, CATransform3D base, CGFloat off) {
    if (PACCLandscapeNow()) return PACCDesiredTransform(base, cv, PACCLandShiftNow(), off);
    return PACCPageTranslate(base, off);
}

static void PACCLogSlide(UIView *cv, NSString *tag, CATransform3D fromSub, CATransform3D toSub) {
    if (!cv) return;
    PACCSizeLog([NSString stringWithFormat:@"slide %@ land %d from m11 %.3f m41 %.1f m42 %.1f to m11 %.3f m41 %.1f m42 %.1f",
                 tag, (int)PACCLandscapeNow(), fromSub.m11, fromSub.m41, fromSub.m42, toSub.m11, toSub.m41, toSub.m42]);
    __weak UIView *wcv = cv;
    for (NSNumber *d in @[@0.15, @0.4, @0.7, @1.0, @1.4]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *v = wcv;
            if (!v) return;
            CALayer *pl = (CALayer *)v.layer.presentationLayer;
            CATransform3D m = v.layer.sublayerTransform;
            CATransform3D pr = pl ? pl.sublayerTransform : m;
            PACCSizeLog([NSString stringWithFormat:@"slide %@ t+%.2f model m11 %.3f m41 %.1f m42 %.1f pres m11 %.3f m41 %.1f m42 %.1f page %ld",
                         tag, d.doubleValue, m.m11, m.m41, m.m42, pr.m11, pr.m41, pr.m42, (long)gCurrentPage]);
        });
    }
}

static void PACCAddSmoothSlide(CALayer *layer, CATransform3D from, CATransform3D to, NSString *key) {
    CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:@"sublayerTransform.translation.y"];
    spring.fromValue = @(from.m42);
    spring.toValue   = @(to.m42);
    spring.mass = 1.0;
    spring.stiffness = 170.0;
    spring.damping = 28.0;
    spring.initialVelocity = 0.0;
    spring.duration = spring.settlingDuration;
    spring.fillMode = kCAFillModeBackwards;
    [layer addAnimation:spring forKey:key];
}

// 0.8.156: the page-slide "squash" is applied to every module on its own (about its own centre) instead of to the whole collection view
static const char kPACCJellyBaseKey = 0;
static const char kPACCJellyLastKey = 1;
static BOOL PACCJellyModule(UIView *v) { return !v.hidden && CGRectGetHeight(v.bounds) >= 8.0; }
static void PACCSetJellyModules(UIView *cv, CGFloat sx, CGFloat sy) {
    if (!cv) return;
    BOOL unit = fabs(sx - 1.0) < 1e-4 && fabs(sy - 1.0) < 1e-4;
    for (UIView *v in cv.subviews) {
        if (!PACCJellyModule(v)) continue;
        NSValue *base = objc_getAssociatedObject(v, &kPACCJellyBaseKey);
        if (unit) {
            if (base) {
                CATransform3D bb = base.CATransform3DValue, tt = v.layer.transform;
                CGFloat lsx = bb.m11 != 0.0 ? tt.m11 / bb.m11 : 1.0, lsy = bb.m22 != 0.0 ? tt.m22 / bb.m22 : 1.0;
                if (fabs(lsx - 1.0) > 0.003 || fabs(lsy - 1.0) > 0.003) objc_setAssociatedObject(v, &kPACCJellyLastKey, @[@0.0, @(lsy), @(lsx)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (base) { v.layer.transform = base.CATransform3DValue; objc_setAssociatedObject(v, &kPACCJellyBaseKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            continue;
        }
        if (!base) { base = [NSValue valueWithCATransform3D:v.layer.transform]; objc_setAssociatedObject(v, &kPACCJellyBaseKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        v.layer.transform = CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1.0), base.CATransform3DValue);
    }
}
static void PACCGetJellyModules(UIView *cv, CGFloat *sx, CGFloat *sy) {
    *sx = 1.0; *sy = 1.0;
    for (UIView *v in cv.subviews) {
        if (!PACCJellyModule(v) || !objc_getAssociatedObject(v, &kPACCJellyBaseKey)) continue;
        CATransform3D b = ((NSValue *)objc_getAssociatedObject(v, &kPACCJellyBaseKey)).CATransform3DValue;
        CATransform3D t = v.layer.transform;
        *sx = b.m11 != 0.0 ? t.m11 / b.m11 : t.m11;
        *sy = b.m22 != 0.0 ? t.m22 / b.m22 : t.m22;
        return;
    }
}
static void PACCAddJellyFrom(CALayer *layer, CGFloat startX, CGFloat startY, CGFloat speedNorm);
__attribute__((unused)) static void PACCAddJellyModules(UIView *cv, CGFloat sx, CGFloat sy, CGFloat speedNorm) {
    for (UIView *v in cv.subviews) if (PACCJellyModule(v)) PACCAddJellyFrom(v.layer, sx, sy, speedNorm);
}

// 0.8.160: ControlCenter26 per-module stretch (CC26StretchDrag / CC26StretchSettleEx), additive so it composes with the module's own transform
static CGFloat sSwipeStretch = 0.0;
static CGFloat sSwipeSpeedNorm = 0.0;
static CGFloat sStretchAmp = 1.0, sStretchSpeed = 1.0, sStretchDamp = 0.0;
// big Connectivity / Music Player (hosted overlays with their own glass and artwork) only get a plain flatten, never the stretch
static const char kPACCBigCacheKey = 2;
// returns the hosted big overlay (our Connectivity / Music card) inside a module container, or nil for ordinary modules
static UIView *PACCBigOverlayOf(UIView *m) {
    if (m.tag == 182100) return m;
    NSArray *c = objc_getAssociatedObject(m, &kPACCBigCacheKey);
    CGFloat h = CGRectGetHeight(m.bounds);
    if (c && fabs([c[0] doubleValue] - h) < 0.5) {
        UIView *cached = [c[1] isKindOfClass:UIView.class] ? c[1] : nil;
        if (!cached) return nil;
        if (cached.superview) return cached;
    }
    UIView *bv = [m viewWithTag:182100];
    if (!bv) bv = [m viewWithTag:kMediaPlayerTag];
    objc_setAssociatedObject(m, &kPACCBigCacheKey, @[@(h), bv ?: (id)NSNull.null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return bv;
}
__attribute__((unused)) static BOOL PACCStretchSkip(UIView *m) {
    if (m.tag == kMediaPlayerTag || m.tag == kPromoPageTag) return YES;
    return PACCBigOverlayOf(m) != nil;
}
static BOOL PACCStretchNear(UIView *v, CGFloat span) {
    NSInteger pg = (NSInteger)floor(v.center.y / span);
    return llabs((long long)(pg - (NSInteger)gCurrentPage)) <= 1;
}
__attribute__((unused)) static CGFloat PACCStretchPosS(UIView *v, CGFloat span) {
    CGFloat t = fmod(v.center.y, span) / span;
    if (t < 0.0) t += 1.0;
    return MIN(1.0, MAX(0.0, t));
}
static void PACCStretchDrag(UIView *cv, CGFloat velocity) {
    if (!cv) return;
    CGFloat span = PageSpan();
    if (span < 1.0) return;
    CGFloat v = MIN(4500.0, MAX(-4500.0, velocity));
    CGFloat mag = MIN(0.76, fabs(v) / 3200.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (UIView *m in cv.subviews) {
        if (!PACCJellyModule(m) || !PACCStretchNear(m, span)) continue;
        NSValue *base = objc_getAssociatedObject(m, &kPACCJellyBaseKey);
        if (!base) { base = [NSValue valueWithCATransform3D:m.layer.transform]; objc_setAssociatedObject(m, &kPACCJellyBaseKey, base, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        CGFloat pos = 0.5; // old method: the same value for every module (no per-position lag)
        CGFloat lag = (v < 0.0) ? pos : (1.0 - pos);
        CATransform3D t;
        {
            CGFloat ty = MIN(80.0, MAX(-80.0, -v * 0.0250 * lag));
            CGFloat sy = 1.0 + mag * (0.45 + 0.55 * (1.0 - lag));
            t = CATransform3DMakeTranslation(0.0, ty, 0.0);
            t = CATransform3DScale(t, 1.0 - (sy - 1.0) * 0.45, sy, 1.0);
        }
        m.layer.transform = CATransform3DConcat(t, base.CATransform3DValue);
    }
    [CATransaction commit];
}
// dir: +1 next page (content moves up), -1 previous, 0 unknown. oneWay not needed here.
static void PACCStretchSettle(UIView *cv, NSInteger dir, CGFloat vy) {
    if (!cv) return;
    CGFloat kick = MIN(1.0, MAX(0.75, fabs(vy) / 1800.0));
    CGFloat amp = sStretchAmp, spd = sStretchSpeed;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat span = PageSpan();
    if (span < 1.0) return;
    for (UIView *m in cv.subviews) {
        if (!PACCJellyModule(m) || !PACCStretchNear(m, span)) continue;
        CALayer *layer = m.layer;
        NSValue *base = objc_getAssociatedObject(m, &kPACCJellyBaseKey);
        NSArray *last = objc_getAssociatedObject(m, &kPACCJellyLastKey);
        CGFloat sy0 = last ? [last[1] doubleValue] : 1.0;
        CGFloat sx0 = last ? [last[2] doubleValue] : 1.0;
        (void)base;
        CGFloat pos = 0.5; // old method: the same value for every module (no per-position lag)
        CGFloat delay = 0.0;
        if (dir != 0) {
            CGFloat lag = (dir > 0) ? pos : (1.0 - pos);
            delay = 0.0;
            if (sy0 < 1.004) {
                sy0 = MIN(2.0, 1.0 + 0.30 * amp * kick) * (0.45 + 0.55 * (1.0 - lag));
                sx0 = MAX(0.78, 1.0 - 0.13 * amp * kick);
            }
        }
        objc_setAssociatedObject(m, &kPACCJellyLastKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (fabs(sy0 - 1.0) < 0.003 && fabs(sx0 - 1.0) < 0.003) continue;
        [layer removeAnimationForKey:@"PAnimJelly"];
        [layer removeAnimationForKey:@"PACCStretchSY"];
        [layer removeAnimationForKey:@"PACCStretchSX"];
        CFTimeInterval begin = [layer convertTime:now fromLayer:nil] + delay;
        CGFloat k1 = 124.0 * spd, k2 = 132.0 * spd;
        CASpringAnimation *ay = [CASpringAnimation animationWithKeyPath:@"transform.scale.y"];
        ay.additive = YES; ay.mass = 1.0; ay.stiffness = k1;
        ay.damping = sStretchDamp > 0.0 ? sStretchDamp * 2.0 * sqrt(k1) : 5.3 * sqrt(spd);
        ay.fromValue = @(sy0 - 1.0); ay.toValue = @0.0;
        ay.beginTime = begin; ay.fillMode = kCAFillModeBackwards; ay.duration = ay.settlingDuration;
        [layer addAnimation:ay forKey:@"PACCStretchSY"];
        CASpringAnimation *ax = [CASpringAnimation animationWithKeyPath:@"transform.scale.x"];
        ax.additive = YES; ax.mass = 1.0; ax.stiffness = k2;
        ax.damping = sStretchDamp > 0.0 ? sStretchDamp * 2.0 * sqrt(k2) : 8.5 * sqrt(spd);
        ax.fromValue = @(sx0 - 1.0); ax.toValue = @0.0;
        ax.beginTime = begin; ax.fillMode = kCAFillModeBackwards; ax.duration = ax.settlingDuration;
        [layer addAnimation:ax forKey:@"PACCStretchSX"];
    }
}
static void PACCStretchSettleFinger(UIView *cv, NSInteger dir, CGFloat vy) {
    sStretchAmp = 1.7; sStretchSpeed = 2.0; sStretchDamp = 0.72;
    PACCStretchSettle(cv, dir, vy);
    sStretchAmp = 1.0; sStretchSpeed = 1.0; sStretchDamp = 0.0;
}


static void PACCAddJellyFrom(CALayer *layer, CGFloat startX, CGFloat startY, CGFloat speedNorm) {
    CGFloat stiff = 70.0 + 150.0 * MAX(0.0, MIN(1.0, speedNorm));
    CGFloat damp = 2.0 * sqrt(stiff) * 1.0;
    CASpringAnimation *jy = [CASpringAnimation animationWithKeyPath:@"transform.scale.y"];
    jy.fromValue = @(startY);
    jy.toValue = @1.0;
    CASpringAnimation *jx = [CASpringAnimation animationWithKeyPath:@"transform.scale.x"];
    jx.fromValue = @(startX);
    jx.toValue = @1.0;
    for (CASpringAnimation *sp in @[jy, jx]) {
        sp.mass = 1.0;
        sp.stiffness = stiff;
        sp.damping = damp;
        sp.initialVelocity = 0.0;
    }
    CAAnimationGroup *jelly = [CAAnimationGroup animation];
    jelly.animations = @[jy, jx];
    jelly.duration = MAX(jy.settlingDuration, jx.settlingDuration);
    [layer addAnimation:jelly forKey:@"PAnimJelly"];
}

__attribute__((unused)) static void PACCAddJelly(CALayer *layer, CGFloat endStretch) {
    PACCAddJellyFrom(layer, 1.0 - endStretch * 1.1, 1.0 + endStretch, 0.2);
}

__attribute__((unused)) static void PACCAddSlideSquash(CALayer *layer, CGFloat amount) {
    CAKeyframeAnimation *ky = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
    ky.values = @[@1.0, @(1.0 + amount), @1.0];
    CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
    kx.values = @[@1.0, @(1.0 - amount * 1.1), @1.0];
    for (CAKeyframeAnimation *k in @[ky, kx]) {
        k.keyTimes = @[@0.0, @0.38, @1.0];
        k.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                              [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    }
    CAAnimationGroup *g = [CAAnimationGroup animation];
    g.animations = @[ky, kx];
    g.duration = 0.8;
    [layer addAnimation:g forKey:@"PAnimJelly"];
}

static void PACCAddBounceSlide(CALayer *layer, CATransform3D from, CATransform3D to, NSString *key) {
    CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:@"sublayerTransform.translation.y"];
    spring.fromValue = @(from.m42);
    spring.toValue   = @(to.m42);
    spring.mass = 1.0;
    spring.stiffness = 170.0;
    spring.damping = 28.0;
    spring.initialVelocity = 0.0;
    spring.duration = spring.settlingDuration;
    spring.fillMode = kCAFillModeBackwards;
    [layer addAnimation:spring forKey:key];
}

static void PACCAddCascade(UIView *cv, NSInteger fromPage, NSInteger toPage) {
    // 0.8.160: old method = every module moves together; the per-module cascade (offset + delay by row) is off
    static const BOOL kPACCCascadeOn = NO;
    if (!kPACCCascadeOn || !gPageCascade || !cv || fromPage == toPage || toPage < fromPage) return;
    CGFloat span = PageSpan();
    if (span < 1.0) return;
    BOOL movingUp = toPage > fromPage;
    CFTimeInterval now = CACurrentMediaTime();
    for (UIView *v in cv.subviews) {
        if (v.hidden || CGRectGetHeight(v.bounds) < 8.0) continue;
        CGFloat localY = fmod(CGRectGetMidY(v.frame), span);
        if (localY < 0.0) localY += span;
        CGFloat rel = MIN(1.0, MAX(0.0, localY / span));
        CGFloat lagRel = movingUp ? rel : (1.0 - rel);
        CGFloat offset = (movingUp ? 1.0 : -1.0) * 90.0 * lagRel;
        if (fabs(offset) < 1.0) continue;
        CASpringAnimation *sp = [CASpringAnimation animationWithKeyPath:@"transform.translation.y"];
        sp.additive = YES;
        sp.fromValue = @(offset);
        sp.toValue = @0.0;
        sp.mass = 1.0;
        sp.stiffness = 150.0;
        sp.damping = 19.0;
        sp.initialVelocity = 0.0;
        sp.duration = sp.settlingDuration;
        sp.fillMode = kCAFillModeBackwards;
        sp.beginTime = [v.layer convertTime:now fromLayer:nil] + 0.11 * lagRel;
        [v.layer removeAnimationForKey:@"PACCCascade"];
        [v.layer addAnimation:sp forKey:@"PACCCascade"];
    }
}

@implementation CCAPageIndicator


- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = YES;
        self.currentPage = 0;
        self.pageCount = PACCBasePageCount() + PACCUserPageCount();
        self.heldScale = 1.0;
        self.heldAlphaFactor = 1.0;
        self.jelloScaleX = 1.0;
        self.jelloScaleY = 1.0;
        self.baseCollectionSublayerTransform = CATransform3DIdentity;

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(scrubPan:)];
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = YES;
        pan.delegate = self;
        [self addGestureRecognizer:pan];
        self.panRecognizer = pan;

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(deviceOrientationChanged:)
                                                     name:UIDeviceOrientationDidChangeNotification
                                                   object:nil];
    }
    return self;
}

- (void)deviceOrientationChanged:(NSNotification *)note {
    __weak CCAPageIndicator *weakSelf = self;
    for (NSNumber *delay in @[@0.05, @0.4, @0.9]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [weakSelf syncLandscapeState]; });
    }
}

- (void)syncLandscapeState {
    BOOL landscape = NO;
    if (landscape == self.suspendedForLandscape) return;
    self.suspendedForLandscape = landscape;

    if (landscape) {
        if (self.panRecognizer.enabled) {
            self.panRecognizer.enabled = NO;
            self.panRecognizer.enabled = YES;
        }
        if (self.currentPage != 0 && self.overlay) {
            if (gExperimentalPagingEnabled) [self experimentalSetCurrentPage:0 forOverlay:self.overlay];
            else                            [self stableSetCurrentPage:0 forOverlay:self.overlay];
        }
        self.userInteractionEnabled = NO;
        self.hidden = YES;
    } else {
        self.hidden = NO;
        self.userInteractionEnabled = YES;
        [self captureCollectionBase];
        [self layoutButtons];
    }
}

- (void)setFrame:(CGRect)frame {
    [super setFrame:frame];
    [self syncLandscapeState];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self installSwipe];
    [self syncLandscapeState];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self syncLandscapeState];
}

- (BOOL)scrubbing {
    return self.scrubbingActive;
}

- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    return NO;
}
- (id)forwardingTargetForSelector:(SEL)aSelector { return nil; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)aSelector {
    NSMethodSignature *sig = [super methodSignatureForSelector:aSelector];
    if (!sig) sig = [NSMethodSignature signatureWithObjCTypes:"v@:"];
    return sig;
}
- (void)forwardInvocation:(NSInvocation *)anInvocation { }

- (void)pulseCurrentButton {
    return;
    if (self.currentPage >= self.subviews.count) return;
    UIView *button = self.subviews[self.currentPage];
    [button.layer removeAnimationForKey:@"PACCIndicatorPulse"];
    CAKeyframeAnimation *pulse = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pulse.values = @[@1.0, @1.18, @0.95, @1.0];
    pulse.keyTimes = @[@0.0, @0.35, @0.72, @1.0];
    pulse.duration = 0.26;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [button.layer addAnimation:pulse forKey:@"PACCIndicatorPulse"];
}

static NSHashTable<UIGestureRecognizer *> *gPACCBoundPans;

static NSMutableArray<UIGestureRecognizer *> *gPACCHeldPans;

static NSArray<UIView *> *PACCOverlayScrollers(UIViewController *overlay) {
    NSMutableArray<UIView *> *out = [NSMutableArray array];
    id sv = nil;
    @try { sv = [(id)overlay valueForKey:@"overlayScrollView"]; } @catch (__unused NSException *e) {}
    if ([sv isKindOfClass:UIScrollView.class]) [out addObject:sv];
    UIView *cv = ModuleCollection(overlay).view;
    if ([cv isKindOfClass:UIScrollView.class]) [out addObject:cv];
    for (UIView *v = cv.superview; v && v != overlay.view.superview; v = v.superview) {
        if ([v isKindOfClass:UIScrollView.class] && ![out containsObject:v]) [out addObject:v];
    }
    return out;
}

static void PACCBindOtherPans(UIViewController *overlay, UIGestureRecognizer *ours) {
    UIView *host = overlay.view;
    if (!gPACCBoundPans) gPACCBoundPans = [NSHashTable weakObjectsHashTable];
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (UIView *v = host; v; v = v.superview) [views addObject:v];
    for (UIView *v in PACCOverlayScrollers(overlay)) if (![views containsObject:v]) [views addObject:v];
    for (UIView *v in views) {
        NSMutableArray<UIGestureRecognizer *> *grs = [v.gestureRecognizers mutableCopy] ?: [NSMutableArray array];
        if ([v isKindOfClass:UIScrollView.class] && ![grs containsObject:((UIScrollView *)v).panGestureRecognizer]) {
            [grs addObject:((UIScrollView *)v).panGestureRecognizer];
        }
        for (UIGestureRecognizer *gr in grs) {
            if (gr == ours || ![gr isKindOfClass:UIPanGestureRecognizer.class]) continue;
            if ([gPACCBoundPans containsObject:gr]) continue;
            [gPACCBoundPans addObject:gr];
            [gr requireGestureRecognizerToFail:ours];
            PACCCrashLog([NSString stringWithFormat:@"swipe: %@ pan on %@ now waits for the page swipe",
                          NSStringFromClass(gr.class), NSStringFromClass(v.class)]);
        }
    }
}

__attribute__((unused)) static void PACCHoldScrollPans(UIViewController *overlay, UIGestureRecognizer *ours) {
    gPACCHeldPans = [NSMutableArray array];
    for (UIView *v in PACCOverlayScrollers(overlay)) {
        UIScrollView *sv = (UIScrollView *)v;
        UIGestureRecognizer *p = sv.panGestureRecognizer;
        if (p == ours || !p.enabled) continue;
        p.enabled = NO;
        [gPACCHeldPans addObject:p];
    }
}

static void PACCReleaseScrollPans(void) {
    for (UIGestureRecognizer *p in gPACCHeldPans) p.enabled = YES;
    gPACCHeldPans = nil;
}

static const void *kPACCSwipeKey = &kPACCSwipeKey;
static const void *kPACCSwipeRecKey = &kPACCSwipeRecKey;

- (void)installSwipe {
    UIView *host = self.overlay.view;
    if (!host) return;
    UIView *target = host;
    UIGestureRecognizer *old = objc_getAssociatedObject(self, kPACCSwipeKey);
    if (old) [old.view removeGestureRecognizer:old];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(swipePan:)];
    pan.maximumNumberOfTouches = 1;
    pan.cancelsTouchesInView = NO;
    pan.delegate = self;
    [target addGestureRecognizer:pan];
    objc_setAssociatedObject(self, kPACCSwipeKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, kPACCSwipeRecKey, pan, OBJC_ASSOCIATION_ASSIGN);
}

- (void)swipePan:(UIPanGestureRecognizer *)g {
    UIView *host = self.overlay.view;
    UIViewController *collection = ModuleCollection(self.overlay);
    UIView *cv = collection.view;
    if (!host || !cv || self.pageCount <= 1) return;
    CGFloat span = PageSpan();
    if (span < 1.0) return;
    NSInteger maxPage = (NSInteger)self.pageCount - 1;
    CGFloat ty = [g translationInView:host].y;
    CGFloat vy = [g velocityInView:host].y;

    if (g.state == UIGestureRecognizerStateBegan) {
        self.dragStartPage = self.currentPage;
        self.dragging = YES;
        gPageAnimating = YES;
        gPagerScrubbing = YES;
        gPACCRevealAll = YES;
        [cv.layer removeAnimationForKey:@"PAnimPageSlide"];
        [cv.layer removeAnimationForKey:@"PAnimJelly"];
        [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:NO];
    }
    if (!self.dragging) return;

    CGFloat rest = -(CGFloat)self.dragStartPage * span;
    CGFloat y = rest + ty;
    CGFloat top = 0.0, bottom = -(CGFloat)maxPage * span;
    if (y > top) y = top + (y - top) * 0.15;
    else if (y < bottom) y = bottom + (y - bottom) * 0.15;

    if (g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged) {
        for (UIView *sv in PACCOverlayScrollers(self.overlay)) {
            if ([sv isKindOfClass:UIScrollView.class]) {
                UIScrollView *u = (UIScrollView *)sv;
                CGFloat rest0 = -u.adjustedContentInset.top;
                if (u.contentOffset.y != rest0 && u.contentOffset.y < 0.0) u.contentOffset = CGPointMake(u.contentOffset.x, rest0);
            }
        }
        static CFTimeInterval sStretchLast = 0.0;
        CFTimeInterval nowT = CACurrentMediaTime();
        if (g.state == UIGestureRecognizerStateBegan) { sStretchLast = nowT; sSwipeStretch = 0.0; sSwipeSpeedNorm = 0.0; }
        CGFloat dtS = MIN(0.05, MAX(0.0, nowT - sStretchLast));
        sStretchLast = nowT;
        CGFloat normNow = MIN(1.0, fabs(vy) / 1400.0);
        sSwipeSpeedNorm += (normNow - sSwipeSpeedNorm) * MIN(1.0, dtS * 16.0);
        CGFloat rateS = 7.0 + 45.0 * sSwipeSpeedNorm;
        CGFloat goalS = 0.15 * MIN(1.0, 0.25 + sSwipeSpeedNorm * 1.5);
        sSwipeStretch += (goalS - sSwipeStretch) * MIN(1.0, dtS * rateS);
        CGFloat stretch = sSwipeStretch;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CATransform3D sub = PACCDesiredTransform(cv.layer.sublayerTransform, cv, PACCLandShiftNow(), y);
        cv.layer.sublayerTransform = sub;
        cv.layer.transform = CATransform3DIdentity;
        (void)stretch;
        { // smoothed velocity (ControlCenter26 uses the same 0.35 filter): raw finger velocity jitters and made tall cards (music / connectivity) shake
            static CGFloat sSmoothV = 0.0;
            if (g.state == UIGestureRecognizerStateBegan) sSmoothV = 0.0;
            sSmoothV += (-vy - sSmoothV) * 0.35;
            PACCStretchDrag(cv, sSmoothV);
        }
        [CATransaction commit];
        return;
    }

    NSInteger target = (NSInteger)self.dragStartPage;
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        if (ty < -span * 0.12 || vy < -350.0) target += 1;
        else if (ty > span * 0.12 || vy > 350.0) target -= 1;
    }
    if (g.state == UIGestureRecognizerStateCancelled && target == (NSInteger)self.dragStartPage) {
        if (vy < -120.0) target += 1;
        else if (vy > 120.0) target -= 1;
    }
    target = MIN(maxPage, MAX(0, target));
    PACCCrashLog([NSString stringWithFormat:@"swipe end state %ld ty %.0f vy %.0f from %ld to %ld", (long)g.state,
                  ty, vy, (long)self.dragStartPage, (long)target]);

    CGFloat endStretch = MIN(0.045, fabs(vy) / 12000.0);
    CALayer *pres = (CALayer *)cv.layer.presentationLayer;
    CATransform3D fromSub = pres ? pres.sublayerTransform : cv.layer.sublayerTransform;
    CATransform3D toSub = PACCDesiredTransform(cv.layer.sublayerTransform, cv, PACCLandShiftNow(), -(CGFloat)target * span);

    self.dragging = NO;
    PACCReleaseScrollPans();
    gPACCRevealAll = NO;
    gPagerScrubbing = NO;
    self.currentPage = (NSUInteger)target;
    gCurrentPage = target;

    CGFloat jellyX = 1.0, jellyY = 1.0;
    PACCGetJellyModules(cv, &jellyX, &jellyY);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    cv.layer.sublayerTransform = toSub;
    cv.layer.transform = CATransform3DIdentity;
    PACCSetJellyModules(cv, 1.0, 1.0);
    [CATransaction commit];

    PACCAddSmoothSlide(cv.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(cv, @"swipe", fromSub, toSub);

    (void)endStretch;
    (void)jellyX; PACCStretchSettleFinger(cv, target > (NSInteger)self.dragStartPage ? 1 : (target < (NSInteger)self.dragStartPage ? -1 : 0), vy);

    [PACC.shared applyHeaderMaterialHidden:NO forOverlay:self.overlay];
    [PACC.shared adjustStatusBarForOverlay:self.overlay];
    [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:YES];
    [self layoutButtons];
    [self pulseCurrentButton];
    Haptic();

    NSUInteger token = ++self.animationToken;
    __weak CCAPageIndicator *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CCAPageIndicator *strong = weakSelf;
        if (!strong || strong.animationToken != token) return;
        gPageAnimating = NO;
        [strong captureCollectionBase];
    });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    if (gr == objc_getAssociatedObject(self, kPACCSwipeRecKey) && self.overlay.view) {
        UIView *host = self.overlay.view;
        PACCBindOtherPans(self.overlay, gr);
        CGPoint p = [touch locationInView:self.overlay.view];
        CGFloat topCut = PACCIndicatorIsLandscape() ? 44.0 : 60.0;
        CGFloat bottomCut = PACCIndicatorIsLandscape() ? 24.0 : 110.0;
        if (p.y < topCut || p.y > CGRectGetHeight(self.overlay.view.bounds) - bottomCut) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (gr != objc_getAssociatedObject(self, kPACCSwipeRecKey)) return NO;
    if (![other isKindOfClass:UIPanGestureRecognizer.class] || other == gr) return NO;
    UIView *host = self.overlay.view, *ov = other.view;
    if (!host || !ov) return NO;
    return [host isDescendantOfView:ov] || [ov isDescendantOfView:host];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
    return NO;
}

- (void)setOverlay:(UIViewController *)overlay {
    _overlay = overlay;
    [self installSwipe];
    [self captureCollectionBase];
    [self rebuildButtons];
    [self syncLandscapeState];
}

- (void)captureCollectionBase {
    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;
    if (self.transitionActive) return;

    CATransform3D current = collection.view.layer.sublayerTransform;
    CGFloat span = PageSpan();
    current.m42 += (CGFloat)gCurrentPage * span * current.m11;
    if (!PACCLandscapeNow() && fabs(current.m11 - 1.0) < 0.002) current.m41 = 0.0;
    current.m43 = 0.0;

    self.baseCollectionSublayerTransform = current;
}

- (void)setPageCount:(NSUInteger)pageCount {
    if (pageCount == 0) pageCount = 1;
    if (_pageCount == pageCount && self.subviews.count == pageCount) return;
    _pageCount = pageCount;
    [self rebuildButtons];
}

- (void)rebuildButtons {
    while (self.subviews.count > self.pageCount) [self.subviews.lastObject removeFromSuperview];
    while (self.subviews.count < self.pageCount) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.tintColor = UIColor.whiteColor;
        NSUInteger page = self.subviews.count;
        objc_setAssociatedObject(button, @selector(tapped:), @(page), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button addTarget:self action:@selector(buttonTouchDown:) forControlEvents:UIControlEventTouchDown];
        [button addTarget:self action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:button];
    }
    [self layoutButtons];
}

- (void)layoutButtons {
    [self layoutIndicatorsWithScrubbing:NO touchY:0.0];
}

- (void)layoutIndicatorsWithScrubbing:(BOOL)scrubbing touchY:(CGFloat)touchY {
    if (self.pageCount == 0) return;
    CGFloat overlayH = self.overlay ? CGRectGetHeight(self.overlay.view.bounds) : CGRectGetHeight(UIScreen.mainScreen.bounds);

    CGFloat step = scrubbing ? 58.0 : 50.0;
    CGFloat hostH = step * (CGFloat)self.pageCount;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (scrubbing) {
        CGFloat rightEdge = CGRectGetMaxX(self.restHostFrame);
        if (rightEdge <= 0.0) rightEdge = CGRectGetMaxX(self.frame);
        CGFloat hostX = rightEdge - 58.0;
        CGFloat hostY = floor((overlayH - hostH) * 0.5);
        self.frame = CGRectMake(hostX, hostY, 58.0, hostH);
    }

    NSArray *buttons = self.subviews;
    NSUInteger count = buttons.count;
    NSUInteger index;
    for (index = 0; index < count; index++) {
        UIView *button = buttons[index];
        BOOL selected = ((NSInteger)index == (NSInteger)self.currentPage);

        if (scrubbing) {
            CGFloat centerY = ((CGFloat)index + 0.5) * step;
            CGFloat proximity = 1.0 - fabs(touchY - centerY) / 78.0;
            if (proximity < 0.0) proximity = 0.0;
            if (proximity > 1.0) proximity = 1.0;
            CGFloat rawSize = 26.0 + 12.0 * proximity + (selected ? 4.0 : 0.0);
            CGFloat pointSize = rawSize < 44.0 ? rawSize : 44.0;
            CGFloat slideOut = 24.0 * proximity;
            CGFloat alpha = MIN(1.0, (selected ? 0.86 : 0.42) + 0.36 * proximity);
            CGFloat tintWhite = 1.0;

            button.bounds = CGRectMake(0.0, 0.0, 58.0, step);
            button.center = CGPointMake(29.0 - slideOut, centerY);
            button.transform = CGAffineTransformIdentity;
            button.alpha = alpha;
            button.tintColor = [UIColor colorWithWhite:tintWhite alpha:1.0];

            UIButton *b = (UIButton *)button;
            UIImage *image = PACCIndicatorSymbolForPage(index, pointSize);
            if (image) {
                CGFloat side = pointSize * 1.15;
                CGSize isz = image.size;
                CGFloat m = MAX(isz.width, isz.height);
                if (m > 0.5) {
                    CGSize want = CGSizeMake(ceil(isz.width / m * side), ceil(isz.height / m * side));
                    UIGraphicsImageRenderer *rend = [[UIGraphicsImageRenderer alloc] initWithSize:want];
                    UIImage *scaled = [rend imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                        [[UIColor whiteColor] setFill];
                        [image drawInRect:CGRectMake(0.0, 0.0, want.width, want.height)];
                    }];
                    if (scaled) image = [scaled imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                }
                b.imageView.transform = CGAffineTransformIdentity;
                [b setImage:image forState:UIControlStateNormal];
            }
        } else {
            CGFloat y = (CGFloat)index * step;
            button.frame = CGRectMake(0.0, y, 42.0, step);
            button.transform = CGAffineTransformIdentity;

            UIButton *b = (UIButton *)button;
            CGFloat pointSize = (index == 0) ? 16.0 : 12.0;
            UIImage *image = PACCIndicatorSymbolForPage(index, pointSize);
            b.imageView.transform = CGAffineTransformIdentity;
            if (image) [b setImage:image forState:UIControlStateNormal];
            button.alpha = selected ? 1.0 : 0.42;
            button.tintColor = UIColor.whiteColor;
        }
    }

    [CATransaction commit];
}

- (void)applyPageTransform {
    if (self.suspendedForLandscape) return;
    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    CGFloat span = PageSpan();
    CGFloat pageOffset = -(CGFloat)self.currentPage * span + self.interactiveTranslation;

    CATransform3D target = PACCScrubTarget(collection.view, self.baseCollectionSublayerTransform, pageOffset);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    collection.view.layer.sublayerTransform = target;
    if (self.scrubbingActive) {
        collection.view.layer.transform = CATransform3DIdentity;
        { CGFloat u = MIN(1.0, MIN(self.jelloScaleX, 1.0 / MAX(0.5, self.jelloScaleY))); PACCSetJellyModules(collection.view, u, u); }
        collection.view.alpha = self.heldAlphaFactor;
    } else {
        collection.view.layer.transform = CATransform3DIdentity;
        PACCSetJellyModules(collection.view, 1.0, 1.0);
        collection.view.alpha = 1.0;
    }
    [CATransaction commit];
}

- (void)beginInteractiveTransitionWithStartPage:(NSUInteger)startPage {
    if (self.suspendedForLandscape) return;
    if (!self.overlay) return;
    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    self.restHostFrame = self.frame;

    self.transitionActive = YES;
    self.scrubbingActive = YES;
    self.dragging = NO;
    self.interactiveStartPage = MIN(startPage, self.pageCount - 1);
    self.currentPage = self.interactiveStartPage;
    gCurrentPage = (NSInteger)self.interactiveStartPage;
    self.interactiveProgress = (CGFloat)self.interactiveStartPage;
    self.interactiveTranslation = 0.0;
    self.interactiveBeganTime = CACurrentMediaTime();
    self.heldScale = 1.0;
    self.heldAlphaFactor = 1.0;
    self.viscousProgress = (CGFloat)self.interactiveStartPage;
    self.previousRawProgress = (CGFloat)self.interactiveStartPage;
    self.filteredVelocity = 0.0;
    self.jelloScaleX = 1.0;
    self.jelloScaleY = 1.0;
    self.lastSampleTime = CACurrentMediaTime();

    self.savedCollectionView = collection.view;

    CALayer *pres = (CALayer *)collection.view.layer.presentationLayer;
    if (pres) {
        collection.view.layer.sublayerTransform = pres.sublayerTransform;
        collection.view.layer.transform = pres.transform;
    }
    [collection.view.layer removeAllAnimations];
}

- (void)updateInteractiveTransitionWithProgress:(CGFloat)progress touchY:(CGFloat)touchY {
    if (!self.overlay || !self.transitionActive) return;

    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    CGFloat maxProgress = (CGFloat)self.pageCount - 1.0;

    CGFloat physicsProgress = progress;
    if (progress < 0.0) physicsProgress = -log1p(-progress);
    else if (progress > maxProgress) physicsProgress = maxProgress + log1p(progress - maxProgress);

    NSUInteger previousCandidate = self.currentPage;

    CFTimeInterval now = CACurrentMediaTime();
    CGFloat dt = self.lastSampleTime > 0.0 ? (CGFloat)(now - self.lastSampleTime) : (1.0 / 60.0);
    dt = MIN(0.050, MAX(1.0 / 120.0, dt));

    CGFloat rawVelocity = (physicsProgress - self.previousRawProgress) / dt;
    rawVelocity = MIN(8.0, MAX(-8.0, rawVelocity));
    CGFloat velocityResponse = 1.0 - exp(-dt * 11.0);
    self.filteredVelocity += (rawVelocity - self.filteredVelocity) * velocityResponse;

    CGFloat dragResponse = 1.0 - exp(-dt * 9.0);
    self.viscousProgress += (physicsProgress - self.viscousProgress) * dragResponse;

    CGFloat visualProgress = self.viscousProgress;
    NSUInteger candidate = (NSUInteger)llround(MIN(maxProgress, MAX(0.0, visualProgress)));
    BOOL changedPage = (candidate != previousCandidate);
    if (changedPage) Haptic();
    CGFloat pageTension = physicsProgress - visualProgress;

    self.previousRawProgress = physicsProgress;
    self.lastSampleTime = now;
    self.interactiveProgress = MIN(maxProgress, MAX(0.0, progress));
    self.currentPage = candidate;
    gCurrentPage = (NSInteger)candidate;

    CGFloat overlayHeight = CGRectGetHeight(self.overlay.view.bounds);
    CGFloat scrubHostHeight = 58.0 * self.pageCount;
    CGFloat scrubHostMinY = floor((overlayHeight - scrubHostHeight) * 0.5);
    CGFloat fingerY = scrubHostMinY + touchY;

    CGFloat translationTarget = 0.0;
    BOOL endpointPull = NO;
    if (progress < 0.0) {
        CGFloat firstIconY = scrubHostMinY + 58.0 * 0.5;
        CGFloat upperLimitY = overlayHeight * 0.10;
        CGFloat pull = MIN(1.0, MAX(0.0, (firstIconY - fingerY) / MAX(1.0, firstIconY - upperLimitY)));
        CGFloat eased = 1.0 - pow(1.0 - pull, 1.35);
        translationTarget = -MIN(100.0, overlayHeight * 0.12) * eased;
        endpointPull = YES;
    } else if (progress > maxProgress) {
        CGFloat lastIconY = scrubHostMinY + ((CGFloat)self.pageCount - 0.5) * 58.0;
        CGFloat lowerLimitY = overlayHeight * 0.90;
        CGFloat pull = MIN(1.0, MAX(0.0, (fingerY - lastIconY) / MAX(1.0, lowerLimitY - lastIconY)));
        CGFloat eased = 1.0 - pow(1.0 - pull, 1.35);
        translationTarget = MIN(100.0, overlayHeight * 0.12) * eased;
        endpointPull = YES;
    } else {
        translationTarget = (visualProgress - (CGFloat)candidate) * 22.0;
    }

    if (endpointPull) {
        self.interactiveTranslation += (translationTarget - self.interactiveTranslation) * dragResponse;
    } else {
        self.interactiveTranslation = translationTarget;
    }

    CGFloat entrance = self.interactiveBeganTime > 0.0
        ? MIN(1.0, MAX(0.0, (CACurrentMediaTime() - self.interactiveBeganTime) / 0.26)) : 1.0;
    entrance = entrance * entrance * entrance * (entrance * (entrance * 6.0 - 15.0) + 10.0);
    self.heldScale = 1.0 - 0.30 * entrance;
    self.heldAlphaFactor = 1.0 - 0.30 * entrance;

    CGFloat jelloInput = self.filteredVelocity * 0.0030 + pageTension * 0.022;
    CGFloat jello = MIN(0.025, MAX(-0.025, jelloInput)) * entrance;
    self.jelloScaleX = (1.0 - jello * 0.42) * self.heldScale;
    self.jelloScaleY = (1.0 + jello) * self.heldScale;

    [self applyPageTransform];
    if (changedPage) {
        [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:YES];
        CCAMediaPlayerView *player = (CCAMediaPlayerView *)[collection.view viewWithTag:kMediaPlayerTag];
        if (player) {
            CGFloat targetAlpha = ((NSInteger)candidate == PACCMediaPageIndex()) ? 1.0 : 0.0;
            if (fabs(player.alpha - targetAlpha) > 0.01) {
                [UIView animateWithDuration:0.15 animations:^{ player.alpha = targetAlpha; }];
            }
        }

        CCAPromoPageView *promo = (CCAPromoPageView *)[collection.view viewWithTag:kPromoPageTag];
        if (promo && (NSInteger)candidate == PACCPromoPageIndex()) [promo refreshFact];
    }

    [self layoutIndicatorsWithScrubbing:YES touchY:touchY];
}

- (void)finishInteractiveTransitionWithTargetPage:(NSUInteger)targetPage {
    if (!self.overlay || !self.transitionActive) return;

    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    NSUInteger target = MIN(targetPage, self.pageCount - 1);
    NSInteger cascadeFrom = (NSInteger)self.interactiveStartPage;
    self.interactiveBeganTime = 0.0;
    self.scrubbingActive = NO;
    self.currentPage = target;
    gCurrentPage = (NSInteger)target;
    self.interactiveTranslation = 0.0;

    [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:YES];
    [PACC.shared applyHeaderMaterialHidden:((NSInteger)target == PACCMediaPageIndex()) forOverlay:self.overlay];
    [PACC.shared adjustStatusBarForOverlay:self.overlay];

    CCAMediaPlayerView *player = (CCAMediaPlayerView *)[collection.view viewWithTag:kMediaPlayerTag];
    if (player) {
        player.alpha = ((NSInteger)target == PACCMediaPageIndex()) ? 1.0 : 0.0;
        player.transform = CGAffineTransformIdentity;
    }

    CCAPromoPageView *promo = (CCAPromoPageView *)[collection.view viewWithTag:kPromoPageTag];
    if (promo && (NSInteger)target == PACCPromoPageIndex()) [promo refreshFact];

    CGFloat span = PageSpan();
    CATransform3D toSub = PACCScrubTarget(collection.view, self.baseCollectionSublayerTransform, -(CGFloat)target * span);

    CALayer *pres = (CALayer *)collection.view.layer.presentationLayer;
    CATransform3D fromSub = pres ? pres.sublayerTransform : collection.view.layer.sublayerTransform;
    CATransform3D fromTrans = pres ? pres.transform : collection.view.layer.transform;
    CGFloat scrubJX = 1.0, scrubJY = 1.0;
    PACCGetJellyModules(collection.view, &scrubJX, &scrubJY);
    CGFloat fromAlpha = pres ? pres.opacity : collection.view.alpha;

    [collection.view.layer removeAnimationForKey:@"PAnimPageSlide"];
    [collection.view.layer removeAnimationForKey:@"PAnimScrubTransform"];
    [collection.view.layer removeAnimationForKey:@"PAnimScrubOpacity"];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    collection.view.layer.sublayerTransform = toSub;
    collection.view.layer.transform = CATransform3DIdentity;
    PACCSetJellyModules(collection.view, 1.0, 1.0);
    collection.view.alpha = 1.0;
    [CATransaction commit];

    CAMediaTimingFunction *curve = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];

    PACCAddBounceSlide(collection.view.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(collection.view, @"scrub", fromSub, toSub);

    CGFloat heldX = 1.0, heldY = 1.0;
    (void)fromTrans;
    heldX = scrubJX; heldY = scrubJY;
    if (fabs(heldX - 1.0) < 0.004 && fabs(heldY - 1.0) < 0.004) { heldX = 0.95; heldY = 0.95; }
    for (UIView *jv in collection.view.subviews) [jv.layer removeAnimationForKey:@"PAnimJelly"];
    (void)heldX; (void)heldY; PACCStretchSettle(collection.view, (NSInteger)target > cascadeFrom ? 1 : ((NSInteger)target < cascadeFrom ? -1 : 0), 1800.0);

    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(fromAlpha);
    fade.toValue = @1.0;
    fade.duration = 0.30;
    fade.timingFunction = curve;
    [collection.view.layer addAnimation:fade forKey:@"PAnimScrubOpacity"];

    PACCAddCascade(collection.view, cascadeFrom, (NSInteger)target);
    [PACC.shared layoutPageIndicatorForOverlay:self.overlay];

    NSUInteger token = ++self.animationToken;
    __weak CCAPageIndicator *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        CCAPageIndicator *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.animationToken != token) return;

        strongSelf.transitionActive = NO;
        strongSelf.scrubbingActive = NO;
        strongSelf.dragging = NO;
        strongSelf.savedCollectionView = nil;
        strongSelf.heldScale = 1.0;
        strongSelf.heldAlphaFactor = 1.0;
        strongSelf.jelloScaleX = 1.0;
        strongSelf.jelloScaleY = 1.0;
        strongSelf.viscousProgress = (CGFloat)target;
        strongSelf.filteredVelocity = 0.0;
        strongSelf.lastSampleTime = 0.0;

        gCurrentPage = (NSInteger)target;
        [strongSelf applyPageTransform];
        [strongSelf captureCollectionBase];
        [PACC.shared syncModuleVisibilityForOverlay:strongSelf.overlay animated:NO];
        [PACC.shared layoutPageIndicatorForOverlay:strongSelf.overlay];

        [strongSelf pulseCurrentButton];
    });
}

- (void)scrubPan:(UIPanGestureRecognizer *)gesture {
    if (!gExperimentalPagingEnabled) return;
    if (!self.overlay || !gPagingEnabled || self.pageCount <= 1) return;
    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    CGFloat overlayH = CGRectGetHeight(self.overlay.view.bounds);
    CGFloat scrubStep = 58.0;
    CGFloat scrubHostH = scrubStep * (CGFloat)self.pageCount;
    CGFloat scrubHostMinY = floor((overlayH - scrubHostH) * 0.5);

    CGPoint location = [gesture locationInView:self.superview];
    CGFloat touchY = location.y - scrubHostMinY;
    CGFloat progress = (touchY - scrubStep * 0.5) / scrubStep;
    CGFloat maxProgress = (CGFloat)self.pageCount - 1.0;
    progress = MIN(maxProgress + 0.9, MAX(-0.9, progress));

    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.dragging = YES;
        self.dragStartPage = self.currentPage;
        if (!self.transitionActive) {
            [self beginInteractiveTransitionWithStartPage:self.currentPage];
        }
        [self updateInteractiveTransitionWithProgress:progress touchY:touchY];

    } else if (gesture.state == UIGestureRecognizerStateChanged) {
        if (self.transitionActive) {
            [self updateInteractiveTransitionWithProgress:progress touchY:touchY];
        }

    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        if (self.transitionActive && self.scrubbingActive) {
            NSUInteger target;
            if (gesture.state == UIGestureRecognizerStateEnded) {
                target = (NSUInteger)llround(MIN(maxProgress, MAX(0.0, progress)));
            } else {
                target = self.dragStartPage;
            }
            [self finishInteractiveTransitionWithTargetPage:target];
        }
    }
}

- (void)buttonTouchDown:(UIButton *)sender {
    if (!gExperimentalPagingEnabled) return;
    if (!self.overlay || !gPagingEnabled || self.pageCount <= 1) return;
    UIViewController *collection = ModuleCollection(self.overlay);
    if (!collection.view) return;

    NSNumber *page = objc_getAssociatedObject(sender, @selector(tapped:));
    if (!page) return;
    NSUInteger targetPage = page.unsignedIntegerValue;

    if (self.transitionActive) {
        self.animationToken++;
        self.transitionActive = NO;
        self.scrubbingActive = NO;
    }

    [self beginInteractiveTransitionWithStartPage:self.currentPage];

    CGFloat touchY = ((CGFloat)targetPage + 0.5) * 58.0;
    [self updateInteractiveTransitionWithProgress:(CGFloat)targetPage touchY:touchY];
}

- (void)buttonTapped:(UIButton *)sender {
    if (!self.overlay || !gPagingEnabled) return;
    if (self.dragging) return;

    NSNumber *page = objc_getAssociatedObject(sender, @selector(tapped:));
    if (!page) return;
    NSUInteger targetPage = page.unsignedIntegerValue;

    if (self.transitionActive) {
        Haptic();
        [self finishInteractiveTransitionWithTargetPage:targetPage];
        return;
    }

    if (targetPage == self.currentPage) return;
    Haptic();
    [self setCurrentPage:targetPage forOverlay:self.overlay];
}

- (void)setCurrentPage:(NSUInteger)page forOverlay:(UIViewController *)overlay {
    if (self.suspendedForLandscape) return;
    if (gExperimentalPagingEnabled) {
        [self experimentalSetCurrentPage:page forOverlay:overlay];
    } else {
        [self stableSetCurrentPage:page forOverlay:overlay];
    }
}

- (void)stableSetCurrentPage:(NSUInteger)page forOverlay:(UIViewController *)overlay {
    if (page >= self.pageCount) return;
    if (page == self.currentPage) return;

    NSInteger cascadeFrom = (NSInteger)self.currentPage;
    self.currentPage = page;
    gCurrentPage = (NSInteger)page;

    [PACC.shared applyHeaderMaterialHidden:((NSInteger)page == PACCMediaPageIndex()) forOverlay:overlay];
    [PACC.shared adjustStatusBarForOverlay:overlay];

    UIViewController *collection = ModuleCollection(overlay);
    if (!collection.view) return;
    CGFloat span = PageSpan();
    PACCAddCascade(collection.view, cascadeFrom, (NSInteger)page);

    CCAMediaPlayerView *player = (CCAMediaPlayerView *)[collection.view viewWithTag:kMediaPlayerTag];
    if (player) {
        if ((NSInteger)page == PACCMediaPageIndex()) [player fadeIn];
        else [player fadeOut];
    }

    CCAPromoPageView *promo = (CCAPromoPageView *)[collection.view viewWithTag:kPromoPageTag];
    if (promo && (NSInteger)page == PACCPromoPageIndex()) [promo refreshFact];

    [PACC.shared syncModuleVisibilityForOverlay:overlay animated:YES];

    CATransform3D target = PACCDesiredTransform(collection.view.layer.sublayerTransform, collection.view,
                                                PACCLandShiftNow(), -(CGFloat)page * span);

    [collection.view.layer removeAnimationForKey:@"PAnimJelly"];
    PACCStretchSettle(collection.view, (NSInteger)page > cascadeFrom ? 1 : ((NSInteger)page < cascadeFrom ? -1 : 0), 1800.0);
    gPageAnimating = YES;
    [UIView animateWithDuration:0.8 delay:0.0 usingSpringWithDamping:1.0 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        collection.view.layer.sublayerTransform = target;
    } completion:^(BOOL finished) {
        gPageAnimating = NO;
    }];

    [self layoutButtons];

    [self pulseCurrentButton];
}

- (void)experimentalSetCurrentPage:(NSUInteger)page forOverlay:(UIViewController *)overlay {
    if (page >= self.pageCount) return;
    if (self.transitionActive || self.scrubbingActive) return;
    if (page == self.currentPage) return;

    NSInteger cascadeFrom = (NSInteger)self.currentPage;
    self.currentPage = page;
    gCurrentPage = (NSInteger)page;

    [PACC.shared applyHeaderMaterialHidden:((NSInteger)page == PACCMediaPageIndex()) forOverlay:overlay];
    [PACC.shared adjustStatusBarForOverlay:overlay];

    UIViewController *collection = ModuleCollection(overlay);
    if (!collection.view) return;
    CGFloat span = PageSpan();
    PACCAddCascade(collection.view, cascadeFrom, (NSInteger)page);

    CATransform3D toSub = PACCScrubTarget(collection.view, self.baseCollectionSublayerTransform, -(CGFloat)page * span);
    CALayer *pres = (CALayer *)collection.view.layer.presentationLayer;
    CATransform3D fromSub = pres ? pres.sublayerTransform : collection.view.layer.sublayerTransform;

    [collection.view.layer removeAnimationForKey:@"PAnimPageSlide"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    collection.view.layer.sublayerTransform = toSub;
    [CATransaction commit];

    PACCAddBounceSlide(collection.view.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(collection.view, @"page", fromSub, toSub);
    [collection.view.layer removeAnimationForKey:@"PAnimJelly"];
    PACCStretchSettle(collection.view, (NSInteger)page > cascadeFrom ? 1 : ((NSInteger)page < cascadeFrom ? -1 : 0), 1800.0);

    CCAMediaPlayerView *player = (CCAMediaPlayerView *)[collection.view viewWithTag:kMediaPlayerTag];
    if (player) {
        player.alpha = ((NSInteger)page == PACCMediaPageIndex()) ? 1.0 : 0.0;
        player.transform = CGAffineTransformIdentity;
    }

    CCAPromoPageView *promo = (CCAPromoPageView *)[collection.view viewWithTag:kPromoPageTag];
    if (promo && (NSInteger)page == PACCPromoPageIndex()) [promo refreshFact];

    [PACC.shared syncModuleVisibilityForOverlay:overlay animated:YES];
    [self layoutButtons];

    [self pulseCurrentButton];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (self.suspendedForLandscape) return NO;
    if (gestureRecognizer == objc_getAssociatedObject(self, kPACCSwipeRecKey)) {
        UIView *host = self.overlay.view;
        UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gestureRecognizer;
        CGPoint v = host ? [pan velocityInView:host] : CGPointZero;
        const char *why = NULL;
        if (!host || !gPagingEnabled || self.pageCount <= 1 || gEditModeActive || self.transitionActive) why = "state";
        else if (fabs(v.y) < fabs(v.x) * 1.4) why = "not vertical";
        else if (v.y < 0.0 && self.currentPage + 1 >= self.pageCount) why = "last page";
        else if (v.y >= 0.0 && self.currentPage == 0) why = "first page (close)";
        if (!why) {
            UIView *hit = [host hitTest:[pan locationInView:host] withEvent:nil];
            for (UIView *s = hit; s && s != host; s = s.superview) {
                if ([NSStringFromClass(s.class) containsString:@"Slider"]) { why = "slider"; break; }
            }
        }
        PACCCrashLog([NSString stringWithFormat:@"swipe begin page %ld/%lu vy %.0f: %s", (long)self.currentPage,
                      (unsigned long)self.pageCount, v.y, why ?: "yes"]);
        return why == NULL;
    }
    if (!gExperimentalPagingEnabled) return NO;
    if (gestureRecognizer == self.panRecognizer) {
        if (!gPagingEnabled || self.pageCount <= 1) return NO;
        UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gestureRecognizer;
        CGPoint velocity = [pan velocityInView:self];
        return fabs(velocity.y) > fabs(velocity.x);
    }
    return YES;
}

@end