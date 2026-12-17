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
@property (nonatomic, assign) NSUInteger holdToken;
@property (nonatomic, strong) UIPanGestureRecognizer *panRecognizer;
@property (nonatomic, assign) CATransform3D baseCollectionSublayerTransform;
@property (nonatomic, assign) BOOL suspendedForLandscape;
@property (nonatomic, strong) NSMutableArray<UIView *> *scrubHidden;
@property (nonatomic, assign) BOOL heldEntering;
@property (nonatomic, assign) CGFloat heldTX;
@property (nonatomic, assign) CGFloat heldTY;
@property (nonatomic, assign) BOOL heldHaveT;
@end

// 0.8.160: a page icon is held / was just released: the page teleports and the grid scales, which must not feed the squeeze driver
static BOOL gPACCIconScrub = NO;
#define kPACCPullFollow 0   // 0.8.160v: off for good - no motion of our own when pulling from the status bar, only stock iOS + the squeeze
NSInteger PACCPresentationStateExt(void);
BOOL PACCClosingNowExt(void);   // 0.8.160am: declared here too (does not depend on PACC.h being copied)
// 0.8.160an: 'closing' in the log also covers state 2 (finger on the sheet, e.g. a page swipe); only state 3 is the real close animation
__attribute__((unused)) static BOOL PACCSqueezeClosing(void) { return PACCClosingNowExt() && PACCPresentationStateExt() == 3; }
static BOOL sPACCFingerDown = NO;   // 0.8.160aj: finger is on the CC pull -> the squeeze is held while the finger rests
static CGFloat sPullBaseOY = 0.0; static BOOL sPullBaseSet = NO, sPullStock = NO;   // 0.8.160u: does the stock iOS sheet already move with the finger?
static CGFloat sPACCHeldT = 0.0, sPACCHeldBoxMid = 0.0, sPACCHeldSy = 1.0; static BOOL sPACCHeldHaveBox = NO;   // 0.8.160cv: closed-loop correction of the held position
static CGFloat gPACCHeldRestC = 0.0;   // 0.8.160s: the page's resting centre (overlay y), taken before the hold changes anything


// 0.8.160c: bounding box (in the overlay's coordinates, with the layer transforms as they are right now) of the visible content of the page grid
static BOOL PACCHeldContentBox(UIView *cvv, UIView *ov, CGRect *out) {
    CGFloat H = ov.bounds.size.height;
    CGRect box = CGRectNull;
    NSMutableArray<NSDictionary *> *q = [NSMutableArray arrayWithObject:@{@"v": cvv, @"d": @0}];
    NSUInteger seen = 0;
    while (q.count && seen++ < 600) {
        NSDictionary *e = q.firstObject; [q removeObjectAtIndex:0];
        UIView *x = e[@"v"]; int d = [e[@"d"] intValue];
        for (UIView *v in x.subviews) {
            if (v.hidden || v.alpha < 0.05 || v.tag == kPageIndicatorTag || v.tag == kQuickAccessTag) continue;
            CGSize z = v.bounds.size;
            if (z.width >= 40.0 && z.height >= 40.0 && z.width <= 480.0 && z.height <= 700.0) {
                CGRect r = [v convertRect:v.bounds toView:ov];
                CGFloat mid = CGRectGetMidY(r);
                if (mid >= 0.0 && mid <= H && CGRectGetMidX(r) >= 0.0 && CGRectGetMidX(r) <= ov.bounds.size.width) box = CGRectUnion(box, r);
                continue;   // do not descend into a counted view
            }
            if (d < 5) [q addObject:@{@"v": v, @"d": @(d + 1)}];
        }
    }
    if (CGRectIsNull(box)) return NO;
    if (out) *out = box;
    return YES;
}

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
    if ([name isEqualToString:@"circle.fill"]) {   // 0.8.160cn: same diameter as the hollow "circle" of the add-page button (12.5pt at point size 12)
        CGFloat d = round(pointSize * 1.04 * 2.0) / 2.0;
        UIGraphicsImageRenderer *cr = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(d, d)];
        UIImage *dot = [cr imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [UIColor.whiteColor setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, d, d)] fill];
        }];
        dot.accessibilityIdentifier = @"pacc.dot";
        return [dot imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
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
    spring.damping = 21.5;   // 0.8.160: under-damped (zeta ~0.83): ~1% overshoot past the final position, then settles
    spring.initialVelocity = 0.0;
    spring.duration = spring.settlingDuration;
    spring.fillMode = kCAFillModeBackwards;
    [layer addAnimation:spring forKey:key];
}

static CGFloat sSwipeStretch = 0.0;
static CGFloat sSwipeSpeedNorm = 0.0;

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
    // 0.8.160: eases in a little slower, stays squashed for the slide and comes back quickly.
    CAKeyframeAnimation *ky = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
    ky.values = @[@1.0, @(1.0 + amount), @(1.0 + amount), @1.0];
    CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
    kx.values = @[@1.0, @(1.0 - amount * 1.1), @(1.0 - amount * 1.1), @1.0];
    for (CAKeyframeAnimation *k in @[ky, kx]) {
        k.keyTimes = @[@0.0, @0.28, @0.42, @1.0];
        k.timingFunctions = @[[CAMediaTimingFunction functionWithControlPoints:0.35 :0.0 :0.55 :1.0],
                              [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                              [CAMediaTimingFunction functionWithControlPoints:0.3 :0.0 :0.2 :1.0]];
    }
    CAAnimationGroup *g = [CAAnimationGroup animation];
    g.animations = @[ky, kx];
    g.duration = 0.85;
    [layer addAnimation:g forKey:@"PAnimJelly"];
}

// 0.8.160: after a swipe the squash is HELD while the page slides in and only then comes back to normal, slowly
static void PACCAddHeldSquash(CALayer *layer, CGFloat fromX, CGFloat fromY) {
    CAKeyframeAnimation *ky = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
    ky.values = @[@(fromY), @(fromY), @1.0];
    CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
    kx.values = @[@(fromX), @(fromX), @1.0];
    for (CAKeyframeAnimation *k in @[ky, kx]) {
        k.keyTimes = @[@0.0, @0.42, @1.0];
        k.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                              [CAMediaTimingFunction functionWithControlPoints:0.3 :0.0 :0.2 :1.0]];
    }
    CAAnimationGroup *g = [CAAnimationGroup animation];
    g.animations = @[ky, kx];
    g.duration = 0.85;
    [layer addAnimation:g forKey:@"PAnimJelly"];
}

// 0.8.160: swipe squash like the reference video: every module is stretched on its OWN centre (taller, a little narrower), so the gaps
// between modules close while dragging, and on release they bounce back (small overshoot) instead of scaling the whole grid.
static NSArray<UIView *> *PACCSwipeModuleViews(UIView *cv) {
    NSMutableArray<UIView *> *a = [NSMutableArray array];
    for (UIView *v in cv.subviews) {
        if (v.hidden || CGRectGetHeight(v.bounds) < 8.0 || CGRectGetWidth(v.bounds) < 8.0) continue;
        [a addObject:v];
    }
    return a;
}

// 0.8.160: every module grows around its own centre, so the growth per side must stay below half the row gap or neighbouring rows touch
// (a tall module like Music grew 12pt per side and overlapped the 1x1 row above it). Cap the growth per side at 12pt.
// 0 = no cap (stretch exactly as requested). Set to e.g. 8.0 to keep neighbouring rows from touching.
static const CGFloat kPACCMaxGrowthPerSide = 12.0;      // all modules grow at most 12pt per side
static const CGFloat kPACCMaxGrowthTall = 1.0e6;        // tall modules (Music 4x7, height > 300pt): no cap, like the old version

// the unclamped request of the stretch in progress: our own 4x7 modules (height > 300) keep it, the stock modules use the page-clamped one
static CGFloat sPACCRawSx = 1.0, sPACCRawSy = 1.0;
static void PACCCapStretch(UIView *v, CGFloat sx, CGFloat sy, CGFloat *ox, CGFloat *oy) {
    if (CGRectGetHeight(v.bounds) > 300.0 && sPACCRawSy > 1.0001) { sx = sPACCRawSx; sy = sPACCRawSy; }
    CGFloat a = sy - 1.0, h = CGRectGetHeight(v.bounds);
    CGFloat k = 1.0;
    if (a > 0.0001 && h > 1.0) k = MIN(1.0, (((h > 300.0) ? kPACCMaxGrowthTall : kPACCMaxGrowthPerSide) * 2.0 / h) / a);
    *oy = 1.0 + a * k;
    *ox = 1.0 - (1.0 - sx) * k;
}

// 0.8.160: rows are pushed apart so that, whatever the modules grow to (Music 4x7, Connectivity...), the clear gap between a module and
// the module above it (that overlaps it horizontally) is at least kPACCStretchGap while stretched (kPACCBaseGap at rest, eased by the stretch amount).
static const BOOL kPACCRowGapAnim = YES;
__attribute__((unused)) static const CGFloat kPACCBaseGap = 16.0;
__attribute__((unused)) static const CGFloat kPACCStretchGap = 18.0;   // row gap while paging: 16 -> 18pt
static NSInteger PACCStretchPage(UIView *v) {
    CGFloat stride = PageSpan();
    return stride > 1.0 ? (NSInteger)floor(v.center.y / stride) : 0;
}
// returns {view pointer -> ty}
static NSDictionary<NSNumber *, NSNumber *> *PACCStretchShifts(UIView *cv, CGFloat sy) {
    NSMutableDictionary<NSNumber *, NSNumber *> *out = [NSMutableDictionary dictionary];
    if (!kPACCRowGapAnim) return out;   // row-gap animation removed: modules only stretch in place (12pt per side)
    // the whole page stretches lengthways as one block (every module and every gap grows by the same factor about the page centre);
    // the narrowing (sx) is applied per module around its own centre in PACCCapStretch
    CGFloat grow = sy - 1.0;
    NSMutableDictionary<NSNumber *, NSMutableArray<UIView *> *> *pages = [NSMutableDictionary dictionary];
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        NSNumber *pg = @(PACCStretchPage(v));
        if (!pages[pg]) pages[pg] = [NSMutableArray array];
        [pages[pg] addObject:v];
    }
    for (NSNumber *pg in pages) {
        CGFloat top = CGFLOAT_MAX, bot = -CGFLOAT_MAX;
        for (UIView *v in pages[pg]) {
            top = MIN(top, v.center.y - CGRectGetHeight(v.bounds) * 0.5);
            bot = MAX(bot, v.center.y + CGRectGetHeight(v.bounds) * 0.5);
        }
        CGFloat mid = (top + bot) * 0.5;
        for (UIView *v in pages[pg]) out[@((uintptr_t)(__bridge void *)v)] = @((v.center.y - mid) * grow);
    }
    return out;
}
static CGFloat PACCStretchTy(UIView *v, NSDictionary<NSNumber *, NSNumber *> *shifts, CGFloat sy) {
    (void)sy;
    return shifts[@((uintptr_t)(__bridge void *)v)].doubleValue;
}



// 0.8.160: the stretched page must stay inside its own page: it may only grow a few points past its resting top / bottom edge
// (otherwise it runs into the status bar and into the next page). The stretch factor is clamped to what fits.
static const CGFloat kPACCPageOverrun = 18.0;
static void PACCClampStretch(UIView *cv, CGFloat *sx, CGFloat *sy) {
    sPACCRawSx = *sx; sPACCRawSy = *sy;
    CGFloat a = *sy - 1.0;
    if (a <= 0.0001) return;
    NSMutableDictionary<NSNumber *, NSValue *> *ext = [NSMutableDictionary dictionary];
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        NSNumber *pg = @(PACCStretchPage(v));
        CGFloat t = v.center.y - CGRectGetHeight(v.bounds) * 0.5, b = v.center.y + CGRectGetHeight(v.bounds) * 0.5;
        CGPoint e = ext[pg] ? ext[pg].CGPointValue : CGPointMake(CGFLOAT_MAX, -CGFLOAT_MAX);
        ext[pg] = [NSValue valueWithCGPoint:CGPointMake(MIN(e.x, t), MAX(e.y, b))];
    }
    CGFloat maxA = a;
    for (NSNumber *pg in ext) {
        CGPoint e = ext[pg].CGPointValue;
        CGFloat h = e.y - e.x;
        if (h > 40.0) maxA = MIN(maxA, MAX(kPACCPageOverrun, MIN(h * 0.05, 32.0)) * 2.0 / h);   // 0.8.160cm: tall pages (full screen) may overrun more so the stretch reaches the full 10%
    }
    if (maxA < a) {
        CGFloat k = maxA / a;
        *sx = 1.0 - (1.0 - *sx) * k;
        *sy = 1.0 + maxA;
    }
}

// 0.8.160: the Connectivity 4x7 card: the card itself only gets longer, its boxes and pills narrow on their own (each around its own centre)
static BOOL PACCIsConn(UIView *v) { return [NSStringFromClass(v.class) hasSuffix:@"PACBigConn"]; }
static NSArray<UIView *> *PACCInnerViews(UIView *v) {
    NSMutableArray<UIView *> *a = [NSMutableArray array];
    for (UIView *c in v.subviews) if (!c.hidden && CGRectGetWidth(c.bounds) > 8.0 && CGRectGetHeight(c.bounds) > 8.0) [a addObject:c];
    return a;
}
static void PACCInnerSet(UIView *v, CGFloat sx) {
    for (UIView *c in PACCInnerViews(v)) c.layer.transform = fabs(sx - 1.0) < 0.0005 ? CATransform3DIdentity : CATransform3DMakeScale(sx, 1.0, 1.0);
}
static void PACCInnerAnimX(UIView *v, CGFloat to, CFTimeInterval dur) {
    for (UIView *c in PACCInnerViews(v)) {
        CALayer *pres = (CALayer *)c.layer.presentationLayer;
        CGFloat cur = pres ? pres.transform.m11 : 1.0;
        if (cur < 0.5 || cur > 1.5) cur = 1.0;
        CABasicAnimation *ax = [CABasicAnimation animationWithKeyPath:@"transform.scale.x"];
        ax.fromValue = @(cur); ax.toValue = @(to);
        ax.duration = dur; ax.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        ax.fillMode = kCAFillModeForwards; ax.removedOnCompletion = NO;
        [c.layer addAnimation:ax forKey:@"PAnimJelly"];
    }
}
static void PACCInnerKeyX(UIView *v, NSArray *values, NSArray *times, NSArray *funcs, CFTimeInterval dur) {
    for (UIView *c in PACCInnerViews(v)) {
        CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        kx.values = values; kx.keyTimes = times; kx.timingFunctions = funcs; kx.duration = dur;
        [c.layer addAnimation:kx forKey:@"PAnimJelly"];
    }
}

__attribute__((unused)) static void PACCSetModuleStretch(UIView *cv, CGFloat sx, CGFloat sy) {
    PACCClampStretch(cv, &sx, &sy);
    CATransform3D t = (fabs(sx - 1.0) < 0.0005 && fabs(sy - 1.0) < 0.0005) ? CATransform3DIdentity : CATransform3DMakeScale(sx, sy, 1.0);
    NSDictionary<NSNumber *, NSNumber *> *midY = PACCStretchShifts(cv, sy);
    for (UIView *v in PACCSwipeModuleViews(cv)) { CGFloat ex, ey; PACCCapStretch(v, sx, sy, &ex, &ey); if (PACCIsConn(v)) { PACCInnerSet(v, CATransform3DIsIdentity(t) ? 1.0 : ex); ex = 1.0; } v.layer.transform = (CATransform3DIsIdentity(t) ? t : CATransform3DConcat(CATransform3DMakeScale(ex, ey, 1.0), CATransform3DMakeTranslation(0, PACCStretchTy(v, midY, sy), 0))); }
}

// Live stretch while dragging is driven by a few short animations instead of a model transform on every touch event: glass (filter)
// cards did not follow a model transform (text stretched, the box did not) and ~30 layers per touch event made the drag lag.
static CGFloat sSwipeAppliedStretch = 0.0;
__attribute__((unused)) static void PACCAnimateModuleStretch(UIView *cv, CGFloat sx, CGFloat sy) {
    PACCClampStretch(cv, &sx, &sy);
    NSDictionary<NSNumber *, NSNumber *> *midY = PACCStretchShifts(cv, sy);
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        CALayer *pres = (CALayer *)v.layer.presentationLayer;
        CGFloat cx = pres ? pres.transform.m11 : 1.0, cy = pres ? pres.transform.m22 : 1.0;
        if (cx < 0.5 || cx > 1.5) cx = 1.0;
        if (cy < 0.5 || cy > 1.5) cy = 1.0;
        CGFloat tx, ty; PACCCapStretch(v, sx, sy, &tx, &ty);
        if (PACCIsConn(v)) { PACCInnerAnimX(v, tx, 0.14); tx = 1.0; cx = 1.0; }
        CABasicAnimation *ay = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
        ay.fromValue = @(cy); ay.toValue = @(ty);
        CABasicAnimation *ax = [CABasicAnimation animationWithKeyPath:@"transform.scale.x"];
        ax.fromValue = @(cx); ax.toValue = @(tx);
        CABasicAnimation *at = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        CGFloat curT = pres ? pres.transform.m42 : 0.0;
        if (fabs(curT) > 400.0) curT = 0.0;
        at.fromValue = @(curT); at.toValue = @(PACCStretchTy(v, midY, sy));
        CAAnimationGroup *g = [CAAnimationGroup animation];
        g.animations = @[ay, ax, at];
        g.duration = 0.14;
        g.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        g.fillMode = kCAFillModeForwards;
        g.removedOnCompletion = NO;
        [v.layer addAnimation:g forKey:@"PAnimJelly"];
    }
}

static void PACCClearModuleBounce(UIView *cv) {
    for (UIView *v in cv.subviews) {
        [v.layer removeAnimationForKey:@"PAnimJelly"];
        if ([NSStringFromClass(v.class) hasSuffix:@"PACBigConn"]) for (UIView *c in v.subviews) [c.layer removeAnimationForKey:@"PAnimJelly"];
    }
}

__attribute__((unused)) static void PACCAddModuleBounce(UIView *cv, CGFloat fromX, CGFloat fromY) {
    PACCClampStretch(cv, &fromX, &fromY);
    // 0.8.160: no bounce. The stretch is held while the page slides in and only goes back to normal slowly once the next page has arrived.
    NSDictionary<NSNumber *, NSNumber *> *midY = PACCStretchShifts(cv, fromY);
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        CGFloat bx, by; PACCCapStretch(v, fromX, fromY, &bx, &by);
        if (PACCIsConn(v)) {
            PACCInnerKeyX(v, @[@(bx), @(bx), @1.0], @[@0.0, @0.34, @1.0],
                          @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear], [CAMediaTimingFunction functionWithControlPoints:0.4 :0.0 :0.2 :1.0]], 0.70);
            bx = 1.0;
        }
        CGFloat bty = PACCStretchTy(v, midY, fromY);
        CAKeyframeAnimation *kt = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
        kt.values = @[@(bty), @(bty), @0.0];
        CAKeyframeAnimation *ky = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        ky.values = @[@(by), @(by), @1.0];
        CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        kx.values = @[@(bx), @(bx), @1.0];
        for (CAKeyframeAnimation *k in @[ky, kx, kt]) {
            k.keyTimes = @[@0.0, @0.34, @1.0];
            k.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                                  [CAMediaTimingFunction functionWithControlPoints:0.4 :0.0 :0.2 :1.0]];
        }
        CAAnimationGroup *g = [CAAnimationGroup animation];
        g.animations = @[ky, kx, kt];
        g.duration = 0.70;
        [v.layer addAnimation:g forKey:@"PAnimJelly"];
    }
}


// 0.8.160: gesture-driven squeeze (values from the reference tweak). Used for BOTH opening / closing Control Center and swiping between pages.
// A CADisplayLink watches how far the module grid moves on screen; the distance moved gives the squeeze amount p (0..1), smoothed with an
// exponential filter (fast attack, slower return). Every module gets scale(1 - 0.05p, 1 + 0.10p) plus a vertical shift that keeps it anchored.
static const CGFloat kStretchRange = 220.0;              // finger distance (pt) for the full squeeze
static const CGFloat kStretchUp = 0.10;                  // up to 10% taller
static const CGFloat kStretchIn = 0.05;                  // up to 5% narrower
static CFTimeInterval sPACCSqResyncUntil = 0.0;   // 0.8.160bq: the squeeze signal follows tile opacity: after hiding the old page the signal jumps, which looked like a second squeeze; restart the signal while this is set
static const CGFloat kDragJitter = 4.0;                  // pt per frame that counts as real movement
static const NSInteger kIdleFramesToReturn = 4;         // still frames before the tiles start returning
static const CGFloat kAttackTau = 0.10 / 1.1;
static const CGFloat kReturnTau = 0.05 / 1.1;

@interface PACCSqueezeDriver : NSObject {
    CADisplayLink *_link;
    __weak UIView *_cv;
    CGFloat _p, _target, _lastSig, _anchor;
    BOOL _haveSig, _moving;
    NSInteger _idle;
    CFTimeInterval _lastT, _forceUntil, _aliveUntil, _extT;
    CGFloat _ext;
    BOOL _usingExt;
    CGFloat _force;
    NSInteger _noWin;
    BOOL _logged;
    NSInteger _dbg;
    NSArray<NSDictionary *> *_tiles;   // {v, leaves} cached while a squeeze is on
    CGFloat _applied, _dir, _appliedDir, _pullShift;
    BOOL _pulling, _releasing, _softReturn;
    CGFloat _relHold;
    BOOL _relArmed, _postRelease, _relNatural, _lastFeedFollow;
    CGFloat _lastFeedY;
    CFTimeInterval _lastFeedT;
    CGFloat _relFrom, _relTo;
    CFTimeInterval _relT;
}
+ (instancetype)shared;
- (void)releaseKick:(UIView *)cv from:(CGFloat)from to:(CGFloat)to;
- (void)boostHold:(CGFloat)v;
- (void)tapKick:(UIView *)cv from:(CGFloat)from to:(CGFloat)to;
- (void)kick:(UIView *)cv;
- (void)pulse:(UIView *)cv opening:(BOOL)opening;
- (void)kickLong:(UIView *)cv;
- (void)feed:(CGFloat)y cv:(UIView *)cv follow:(BOOL)follow;
- (void)letGo;
@end

@implementation PACCSqueezeDriver
+ (instancetype)shared {
    static PACCSqueezeDriver *d; static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [PACCSqueezeDriver new]; });
    return d;
}
// the page slide after a release: the squeeze follows the slide's SPEED, so it fades smoothly and is gone exactly when the page arrives
- (void)releaseKick:(UIView *)cv from:(CGFloat)from to:(CGFloat)to { _relFrom = from; _relTo = to; _releasing = YES; _softReturn = NO; _postRelease = NO; _relNatural = NO; _relArmed = NO; _relT = CACurrentMediaTime(); _relHold = MAX(_p, _target); [self kick:cv]; }
// tapping a page icon: nobody drags, so the squeeze follows the slide itself and is let go at the same point as after a swipe
- (void)boostHold:(CGFloat)v { if (_releasing) _relHold = MAX(_relHold, MIN(1.0, MAX(0.0, v))); }   // 0.8.160bu: a fast swipe ends before the squeeze had time to build up: hold at least this much while the page slides
- (void)tapKick:(UIView *)cv from:(CGFloat)from to:(CGFloat)to { [self releaseKick:cv from:from to:to]; _relNatural = YES; }
- (void)kick:(UIView *)cv {
    if (!cv) return;
    _cv = cv;
    _idle = 0;
    _aliveUntil = MAX(_aliveUntil, CACurrentMediaTime() + 0.15);
    if (_link) return;
    _haveSig = NO; _moving = NO; _lastT = 0.0;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _logged = NO; _dbg = 0; _dir = 1.0; _appliedDir = 1.0;
    PACCSizeLog([NSString stringWithFormat:@"squeeze start window %d subviews %lu", cv.window ? 1 : 0, (unsigned long)cv.subviews.count]);
}
// open / close of Control Center on every device (also home-button iPhones, where the grid may not move on screen): the squeeze is timed instead of
// following movement. open: starts fully squeezed and eases back; close: squeezes while the sheet goes away.
- (void)pulse:(UIView *)cv opening:(BOOL)opening {
    [self kick:cv];
    if (opening) { _p = 1.0; _target = 0.0; _force = 0.0; _forceUntil = 0.0; _idle = kIdleFramesToReturn; _moving = NO; }
    else { _force = 1.0; _forceUntil = CACurrentMediaTime() + 0.45; }
    _logged = NO;
}
// CC open / close: the stock animation starts a moment after the state change, so wait up to 1 s for it to begin moving
- (void)kickLong:(UIView *)cv { [self kick:cv]; _aliveUntil = CACurrentMediaTime() + 1.0; }
// finger position of the Control Center pull / dismissal gesture itself (hooked in tweak.xm): used instead of the measured grid movement while it is fresh
// 0.8.160aq: the finger lifted from the CC pull: return to normal right now (no waiting for idle frames), and ignore the slide that follows
- (void)letGo {
    if (_p < 0.0005 && _target < 0.0005) return;
    _target = 0.0; _moving = NO; _releasing = NO; _force = 0.0; _forceUntil = 0.0;
    _postRelease = YES; _softReturn = YES; _idle = 0;
}
- (void)feed:(CGFloat)y cv:(UIView *)cv follow:(BOOL)follow {
    CFTimeInterval nowF = CACurrentMediaTime();
    // several hooks report the same touch event: ignore the repeats (they doubled the work and made the pull lag)
    if (fabs(y - _lastFeedY) < 0.5 && nowF - _lastFeedT < 0.012 && follow == _lastFeedFollow) return;
    _lastFeedY = y; _lastFeedT = nowF; _lastFeedFollow = follow;
    _ext = y; _extT = nowF;
    [self kick:cv];
}
- (void)endPull:(UIView *)cv {
    sPullBaseSet = NO; sPullStock = NO;
    if (!_pulling) return;
    _pulling = NO;
    CALayer *pl = (CALayer *)cv.layer.presentationLayer ?: cv.layer;
    CGFloat from = pl.transform.m42;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    cv.layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    CASpringAnimation *a = [CASpringAnimation animationWithKeyPath:@"transform.translation.y"];
    a.fromValue = @(from); a.toValue = @0.0;
    a.mass = 1.0; a.stiffness = 170.0; a.damping = 20.0;
    a.duration = a.settlingDuration;
    [cv.layer addAnimation:a forKey:@"pacPullBack"];
    _pullShift = 0.0;
}
- (void)stop {
    PACCSizeLog(@"squeeze stop");
    [_link invalidate]; _link = nil; _p = 0.0; _target = 0.0; _haveSig = NO; _moving = NO;
}
- (CGFloat)signalFor:(UIView *)cv {
    CALayer *pres = (CALayer *)cv.layer.presentationLayer ?: cv.layer;
    // presentation layer -> presentation window layer (a presentation layer and a model layer share no ancestor, so the old conversion never saw the CC close / pull animation)
    CALayer *winL = cv.window ? ((CALayer *)cv.window.layer.presentationLayer ?: cv.window.layer) : nil;
    CGPoint o = [pres convertPoint:CGPointZero toLayer:nil];   // root of the same (presentation) tree, no model/presentation mixing
    (void)winL;
    // home-button / gesture-tweak pulls often fade or scale the sheet instead of moving it: follow opacity and scale along the view chain too
    CGFloat al = 1.0, sc = 1.0;
    int lvl = 0;
    for (UIView *v = cv; v && lvl < 5; v = v.superview, lvl++) {
        CALayer *l = (CALayer *)v.layer.presentationLayer ?: v.layer;   // fades / scales of the CC sheet only show on presentation layers
        al *= l.opacity;
        sc *= l.transform.m11;
    }
    // the pull of Control Center may move the whole window / its layer instead of the grid inside it
    CALayer *wl = cv.window ? ((CALayer *)cv.window.layer.presentationLayer ?: cv.window.layer) : nil;
    CGFloat wy = wl ? (wl.position.y + wl.transform.m42 + wl.bounds.origin.y) : 0.0;
    // the stock open / close of CC moves or fades the module tiles themselves (the grid view stays put): follow a few tiles (position and
    // opacity only: our own squeeze changes the tile transform, which would feed back)
    CGFloat ty = 0.0; int n = 0;
    for (UIView *t in cv.subviews) {
        if (t.hidden || CGRectGetHeight(t.bounds) < 8.0 || CGRectGetWidth(t.bounds) < 8.0) continue;
        CALayer *tl = (CALayer *)t.layer.presentationLayer ?: t.layer;
        ty += tl.position.y + tl.opacity * 300.0;
        if (++n >= 3) break;
    }
    return o.y + pres.sublayerTransform.m42 + wy + (al + sc) * 300.0 + ty;
}
// 0.8.160: the squeeze is applied as a short, held animation on each tile (replaced every frame) instead of a model transform: the glass
// (filter) cards follow it, the main thread does no layout work and the grid stays cheap to drag. Text / artwork on the tall cards
// (Connectivity, Music 4x7) get the inverse scale so only the box stretches, the material inside keeps its shape.
__attribute__((unused)) static void PACCSqueezeLeaves(UIView *root, CGSize cs, NSMutableArray *out, int depth) {
    for (UIView *c in root.subviews) {
        if (c.hidden || c.alpha < 0.01) continue;
        if ([c isKindOfClass:UILabel.class] || [c isKindOfClass:UIImageView.class]) {
            CGSize z = c.bounds.size;
            if (z.width < cs.width * 0.9 || z.height < cs.height * 0.9) [out addObject:c];
        } else if (depth < 4) PACCSqueezeLeaves(c, cs, out, depth + 1);
    }
}
// 0.8.160ae: no animation at all. The squeeze is a plain value set on the module's CONTENT (sublayerTransform, about the module's own centre), so it never
// touches the module's own transform that stock iOS moves/animates (the downward move of a pulled CC stays untouched). Inner boxes use their own transform.
static void PACCSqueezeSet(CALayer *l, CATransform3D t) { l.transform = t; }
// 0.8.160av: sublayerTransform only squeezed the module's CONTENT, so the card itself (material / mask) stayed and the content was cut off. The squeeze is now an ADDITIVE
// transform animation on the module's own layer: it is laid ON TOP of whatever transform stock iOS gives the module (its downward move of a pulled CC keeps working).
static void PACCSqueezeSetModule(CALayer *l, CATransform3D t) {
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform"];
    NSValue *val = [NSValue valueWithCATransform3D:t];
    a.fromValue = val; a.toValue = val;
    a.additive = YES;
    a.duration = 0.5;
    a.fillMode = kCAFillModeForwards;
    a.removedOnCompletion = NO;
    [l addAnimation:a forKey:@"pacSq"];
}
// 0.8.160ag: the PAGE SWIPE / page icon tap squeeze is back to the old way (absolute transform animation on the module), only the CC pull squeeze is plain
static void PACCSqueezeSetSwipe(CALayer *l, CATransform3D t) {
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform"];
    NSValue *val = [NSValue valueWithCATransform3D:t];
    a.fromValue = val; a.toValue = val;
    a.duration = 0.5;
    a.fillMode = kCAFillModeForwards;
    a.removedOnCompletion = NO;
    [l addAnimation:a forKey:@"pacSq"];
}
- (void)applyTo:(UIView *)cv {
    BOOL off = (_p < 0.0005);
    if (!off && fabs(_p - _applied) < 0.004 && _dir == _appliedDir) return;
    CFTimeInterval tA0 = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (off) {
        for (NSDictionary *d in _tiles) {
            UIView *v = d[@"v"];
            v.layer.sublayerTransform = CATransform3DIdentity;
            [v.layer removeAnimationForKey:@"pacSq"];
            for (UIView *l in d[@"inner"]) { l.layer.transform = CATransform3DIdentity; [l.layer removeAnimationForKey:@"pacSq"]; }
        }
        _tiles = nil; _applied = 0.0;
        [CATransaction commit];
        return;
    }
    if (!_tiles) {
        NSMutableArray *t = [NSMutableArray array];
        for (UIView *v in PACCSwipeModuleViews(cv)) {
            [t addObject:@{@"v": v, @"inner": PACCIsConn(v) ? PACCInnerViews(v) : @[]}];
        }
        _tiles = t;
    }
    _applied = _p; _appliedDir = _dir;
    CGFloat sy = 1.0 + kStretchUp * _p, sx = 1.0 - kStretchIn * _p;
    if (_usingExt) {
        // CC pulled / closed from the status bar: every module squeezes on its own (row gaps stay), it grows from the edge away from the drag,
        // tall cards (Connectivity / Music 4x7) grow symmetrically about their own centre. Connectivity narrows its inner boxes instead of the card.
        sPACCRawSx = sx; sPACCRawSy = sy;
        for (NSDictionary *d in _tiles) {
            UIView *v = d[@"v"];
            CGFloat h = CGRectGetHeight(v.bounds);
            CGFloat ex, ey; PACCCapStretch(v, sx, sy, &ex, &ey);
            CGFloat ty = (h > 300.0) ? 0.0 : (_dir >= 0.0 ? -1.0 : 1.0) * (ey - 1.0) * h * 0.5;
            if (PACCIsConn(v)) {
                for (UIView *c in d[@"inner"]) PACCSqueezeSet(c.layer, CATransform3DMakeScale(ex, 1.0, 1.0));
                ex = 1.0;
            }
            PACCSqueezeSetModule(v.layer, CATransform3DConcat(CATransform3DMakeScale(ex, ey, 1.0), CATransform3DMakeTranslation(0, ty, 0)));
        }
    } else {
        // page swipe / page icon tap: the page grows lengthways as one block (modules and gaps), clamped to the page
        PACCClampStretch(cv, &sx, &sy);
        CGFloat grow = sy - 1.0;
        NSMutableDictionary<NSNumber *, NSValue *> *ext = [NSMutableDictionary dictionary];
        for (NSDictionary *d in _tiles) {
            UIView *v = d[@"v"];
            NSNumber *pg = @(PACCStretchPage(v));
            CGFloat t = v.center.y - CGRectGetHeight(v.bounds) * 0.5, b2 = v.center.y + CGRectGetHeight(v.bounds) * 0.5;
            CGPoint e = ext[pg] ? ext[pg].CGPointValue : CGPointMake(CGFLOAT_MAX, -CGFLOAT_MAX);
            ext[pg] = [NSValue valueWithCGPoint:CGPointMake(MIN(e.x, t), MAX(e.y, b2))];
        }
        for (NSDictionary *d in _tiles) {
            UIView *v = d[@"v"];
            CGPoint e = ext[@(PACCStretchPage(v))].CGPointValue;
            CGFloat ref = (_dir >= 0.0) ? e.y : e.x;
            CGFloat ty = (v.center.y - ref) * grow;
            if (CGRectGetHeight(v.bounds) > 300.0) ty = 0.0;
            CGFloat ex, ey; PACCCapStretch(v, sx, sy, &ex, &ey);
            if (PACCIsConn(v)) {
                for (UIView *c in d[@"inner"]) PACCSqueezeSetSwipe(c.layer, CATransform3DMakeScale(ex, 1.0, 1.0));
                ex = 1.0;
            }
            PACCSqueezeSetSwipe(v.layer, CATransform3DConcat(CATransform3DMakeScale(ex, ey, 1.0), CATransform3DMakeTranslation(0, ty, 0)));
        }
    }
    [CATransaction commit];
    { static int sApLog = 0; CFTimeInterval dtA = (CACurrentMediaTime() - tA0) * 1000.0;
      if (sApLog < 60 && (dtA > 3.0 || sApLog < 6)) { sApLog++; PACCSizeLog([NSString stringWithFormat:@"squeeze apply %.1f ms p %.2f modules %lu ext %d", dtA, _p, (unsigned long)_tiles.count, (int)_usingExt]); } }
}
- (void)tick:(CADisplayLink *)link {
    UIView *cv = _cv;
    if (cv && !cv.window && gEnabled && !gEditModeActive && ++_noWin < 40) return;   // opening: the grid may not be in the window yet
    if (!cv || !cv.window || !gEnabled || gEditModeActive) {
        if (cv) { _p = 0.0; [self applyTo:cv]; if (_pulling) [self endPull:cv]; }
        [self stop];
        return;
    }
    _noWin = 0;
    if (CACurrentMediaTime() < sPACCSqResyncUntil) _haveSig = NO;
    if (gPACCIconScrub) {   // page icon held: no squeeze from the teleport / scale of the grid; restart the signal afterwards
        _haveSig = NO; _moving = NO; _target = 0.0; _idle = 0; _lastT = 0.0;
        if (_p > 0.0) { _p = 0.0; [self applyTo:cv]; }
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat dt = _lastT > 0.0 ? MIN(0.05, MAX(0.001, now - _lastT)) : (1.0 / 60.0);
    _lastT = now;
    CGFloat sig;
    BOOL ext = ((now - _extT) < 0.12) || (_usingExt && _p > 0.0005);   // 0.8.160ai: stay in the CC-pull mode until the squeeze has faded, never fall into the page-swipe branch (it shifted the modules up by itself)
    if (ext) sig = _ext; else sig = [self signalFor:cv];
    if (_pulling && !ext) [self endPull:cv];
    if (ext != _usingExt) { _usingExt = ext; _haveSig = NO; }   // the two signals live in different coordinates: restart the distance
    if (!_haveSig) { _lastSig = sig; _anchor = sig; _haveSig = YES; }
    CGFloat prev = _lastSig;
    _lastSig = sig;
    CGFloat step60 = fabs(sig - prev) / (dt * 60.0);   // movement per 60 Hz frame
    if (_postRelease) {
        // the slide is still finishing after the squeeze was let go: do not squeeze again from its remaining motion
        if (step60 > kDragJitter) _idle = 0; else _idle++;
        _target = 0.0; _moving = NO;
        if (_idle >= kIdleFramesToReturn) _postRelease = NO;
    } else if (step60 > kDragJitter) {
        if (!_moving) { _moving = YES; _anchor = prev; }
        _idle = 0;
        _target = MIN(1.0, fabs(sig - _anchor) / (ext ? kStretchRange : 114.0));   // 0.8.160br: page swipes reach the full squeeze after ~120pt (was 220: a normal swipe only squeezed a little)
        if (fabs(sig - _anchor) > 2.0) _dir = ((sig >= _anchor) == !ext) ? 1.0 : -1.0;   // CC pull from the status bar: pull down grows DOWN (top edge stays below the status bar); page swipes grow against the drag   // screen y grows downward
    } else {
        if (ext && sPACCFingerDown && _target > 0.0) _idle = 0;   // finger rests while the CC is pulled: keep the squeeze until release or pulled back up
        else _idle++;
        if (_idle >= kIdleFramesToReturn) { _moving = NO; _target = 0.0; }
    }
    CGFloat goal = _target;
    if (_releasing) {
        // after a release the squeeze is held while the page slides and only lets go when the slide is about to arrive
        // let go when the slide has covered ~93% of its way (direction independent: up or down); timeout as a safety net
        CALayer *cpl = (CALayer *)cv.layer.presentationLayer;
        CGFloat total = fabs(_relTo - _relFrom), rem = cpl ? fabs(cpl.sublayerTransform.m42 - _relTo) : 0.0;
        BOOL nearly = (total < 1.0) || (cpl && _relArmed && rem < total * 0.07);
        if (!_relArmed && cpl && fabs(cpl.sublayerTransform.m42 - _relFrom) > 2.0) _relArmed = YES;   // the slide has started
        if (nearly || (now - _relT) > 0.45) { _releasing = NO; _postRelease = YES; _softReturn = YES; _target = 0.0; _moving = NO; _idle = kIdleFramesToReturn; goal = 0.0; }
        else if (!_relNatural) { goal = _relHold; _idle = 0; }
        else _idle = 0;
    }
    if (_dbg < 3 || (_dbg < 14 && step60 > 1.0)) { _dbg++; PACCSizeLog([NSString stringWithFormat:@"squeeze tick sig %.1f step60 %.1f target %.2f p %.2f", sig, step60, _target, _p]); }
    if (_force > 0.0 && now < _forceUntil) goal = MAX(goal, _force);
    if (!_logged && goal > 0.05) { _logged = YES; PACCSizeLog([NSString stringWithFormat:@"squeeze active p %.2f goal %.2f sig %.1f", _p, goal, sig]); }
    CGFloat tau = MAX(0.02, (goal > _p) ? kAttackTau : (_softReturn ? 0.06 : kReturnTau));   // tau 0 = no smoothing at all (jumps straight to the goal)
    _p += (goal - _p) * (1.0 - exp(-dt / tau));
    [self applyTo:cv];
    // wait the idle frames, or the link dies on its first tick (every pan event restarted it)
    NSInteger ps = PACCPresentationStateExt();
    // CC is being pulled / closed (state 2/3): stay alive while the finger holds still
    if (_p < 0.002) _softReturn = NO;
    if (_p < 0.002 && goal == 0.0 && !_moving && _idle >= kIdleFramesToReturn && ps != 2 && ps != 3 && now >= _aliveUntil && !_pulling) { _p = 0.0; [self applyTo:cv]; [self stop]; }
}
@end

// 0.8.160cb: the pages of the clone cards (Connectivity / Music big cards) are separate views (tag 182200): while a page swipe is held they must be fully visible too
static void PACCRevealCloneViews(UIView *root, BOOL log) {
    if (!root) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    int seen = 0, forced = 0;
    while (q.count && seen < 400) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0]; seen++;
        if (v.tag == 182200) {
            CGFloat prod = 1.0; for (UIView *u = v; u; u = u.superview) prod *= u.alpha;
            if (log) PACCSizeLog([NSString stringWithFormat:@"drag held: clone %@ alpha %.2f hidden %d chain %.2f super %@", NSStringFromCGRect(v.frame), v.alpha, (int)v.hidden, prod, NSStringFromClass(v.superview.class)]);
            if (!v.hidden && v.alpha < 0.99) { v.alpha = 1.0; forced++; }
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
    if (log && forced) PACCSizeLog([NSString stringWithFormat:@"drag held: %d clone views were below alpha 1 and are forced to 1", forced]);
}
static void PACCSqueezeKick(UIView *cv) { [[PACCSqueezeDriver shared] kick:cv]; }
static void PACCSqueezeTapSlide(UIView *cv) {
    CALayer *pl = (CALayer *)cv.layer.presentationLayer;
    CGFloat from = pl ? pl.sublayerTransform.m42 : cv.layer.sublayerTransform.m42;
    [[PACCSqueezeDriver shared] tapKick:cv from:from to:cv.layer.sublayerTransform.m42];
}
static void PACCSqueezeReleaseTo(UIView *cv, CGFloat from, CGFloat to) { [[PACCSqueezeDriver shared] releaseKick:cv from:from to:to]; }
void PACCSqueezeFeed(UIViewController *overlay, CGFloat y) {
    if (!overlay) return;
    UIView *cv = ModuleCollection(overlay).view;
    if (cv) [[PACCSqueezeDriver shared] feed:y cv:cv follow:NO];
}
void PACCSqueezePull(UIViewController *overlay, CGFloat y, NSInteger gstate) {
    if (!overlay) return;
    UIView *cv = ModuleCollection(overlay).view;
    if (!cv) return;
    { BOOL was = sPACCFingerDown; sPACCFingerDown = (gstate == 1 || gstate == 2); if (was && !sPACCFingerDown) [[PACCSqueezeDriver shared] letGo]; }
    if (gstate >= 3) { [[PACCSqueezeDriver shared] endPull:cv]; return; }
    if (gstate == 1) { sPullBaseSet = NO; sPullStock = NO; }
    [[PACCSqueezeDriver shared] feed:y cv:cv follow:YES];
}
// 0.8.160ap: the pull that OPENS Control Center only goes through begin/update/endPresentation (no dismissal pan states), so tweak.xm tells us when the finger is down
void PACCSqueezeFingerDown(BOOL down) { BOOL was = sPACCFingerDown; sPACCFingerDown = down; if (was && !down) [[PACCSqueezeDriver shared] letGo]; }
static void PACCSqueezeKickLong(UIView *cv) { [[PACCSqueezeDriver shared] kickLong:cv]; }
__attribute__((unused)) static void PACCSqueezePulse(UIView *cv, BOOL opening) { [[PACCSqueezeDriver shared] pulse:cv opening:opening]; }

// tapping a page icon: same look as the swipe release (every module stretches on its own centre, held while sliding, then back to normal)
static void PACCAddModuleTapSquash(UIView *cv, CGFloat amount) {
    PACCSqueezeTapSlide(cv); (void)amount; return;   // 0.8.160: replaced by the gesture-driven squeeze; lets go when the slide is nearly there
    CGFloat sy = 1.0 + amount, sx = 1.0 - amount * 0.4;   // same ratio as the swipe stretch
    PACCClampStretch(cv, &sx, &sy);
    NSDictionary<NSNumber *, NSNumber *> *midY = PACCStretchShifts(cv, sy);
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        CGFloat tsx, tsy; PACCCapStretch(v, sx, sy, &tsx, &tsy);
        if (PACCIsConn(v)) {
            PACCInnerKeyX(v, @[@1.0, @(tsx), @(tsx), @1.0], @[@0.0, @0.12, @0.34, @1.0],
                          @[[CAMediaTimingFunction functionWithControlPoints:0.2 :0.6 :0.3 :1.0], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                            [CAMediaTimingFunction functionWithControlPoints:0.4 :0.0 :0.2 :1.0]], 0.70);
            tsx = 1.0;
        }
        CGFloat tty = PACCStretchTy(v, midY, sy);
        CAKeyframeAnimation *kt = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
        kt.values = @[@0.0, @(tty), @(tty), @0.0];
        CAKeyframeAnimation *ky = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        ky.values = @[@1.0, @(tsy), @(tsy), @1.0];
        CAKeyframeAnimation *kx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        kx.values = @[@1.0, @(tsx), @(tsx), @1.0];
        for (CAKeyframeAnimation *k in @[ky, kx, kt]) {
            k.keyTimes = @[@0.0, @0.12, @0.34, @1.0];   // quick stretch-in (like the drag), held, then back like the swipe release
            k.timingFunctions = @[[CAMediaTimingFunction functionWithControlPoints:0.2 :0.6 :0.3 :1.0],
                                  [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                                  [CAMediaTimingFunction functionWithControlPoints:0.4 :0.0 :0.2 :1.0]];
        }
        CAAnimationGroup *g = [CAAnimationGroup animation];
        g.animations = @[ky, kx, kt];
        g.duration = 0.70;
        [v.layer addAnimation:g forKey:@"PAnimJelly"];
    }
}

// 0.8.160: Control Center open / close: ONLY the squash (stretch) on every module, no extra slide / hold / bounce.
// open: starts stretched and eases to normal while the stock animation runs. close: eases from normal to stretched.
__attribute__((unused)) static void PACCAddModuleOneWay(UIView *cv, CGFloat amount, BOOL opening) {
    CGFloat sy = 1.0 + amount, sx = 1.0 - amount * 0.4;
    PACCClampStretch(cv, &sx, &sy);
    NSDictionary<NSNumber *, NSNumber *> *midY = PACCStretchShifts(cv, sy);
    CFTimeInterval dur = opening ? 0.40 : 0.28;
    CAMediaTimingFunction *fn = opening ? [CAMediaTimingFunction functionWithControlPoints:0.2 :0.6 :0.3 :1.0]
                                        : [CAMediaTimingFunction functionWithControlPoints:0.4 :0.0 :0.7 :1.0];
    for (UIView *v in PACCSwipeModuleViews(cv)) {
        CGFloat tsx, tsy; PACCCapStretch(v, sx, sy, &tsx, &tsy);
        CGFloat tty = PACCStretchTy(v, midY, sy);
        if (PACCIsConn(v)) {
            PACCInnerKeyX(v, opening ? @[@(tsx), @1.0] : @[@1.0, @(tsx)], @[@0.0, @1.0], @[fn], dur);
            tsx = 1.0;
        }
        CABasicAnimation *ay = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
        CABasicAnimation *ax = [CABasicAnimation animationWithKeyPath:@"transform.scale.x"];
        CABasicAnimation *at = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        ay.fromValue = opening ? @(tsy) : @1.0;  ay.toValue = opening ? @1.0 : @(tsy);
        ax.fromValue = opening ? @(tsx) : @1.0;  ax.toValue = opening ? @1.0 : @(tsx);
        at.fromValue = opening ? @(tty) : @0.0;  at.toValue = opening ? @0.0 : @(tty);
        CAAnimationGroup *g = [CAAnimationGroup animation];
        g.animations = @[ay, ax, at];
        g.duration = dur;
        g.timingFunction = fn;
        g.fillMode = opening ? kCAFillModeBackwards : kCAFillModeForwards;
        g.removedOnCompletion = opening;
        [v.layer addAnimation:g forKey:@"PAnimJelly"];
    }
}

// open / close of the Control Center: start the gesture-driven squeeze (it only squeezes if the grid actually moves)
void PACCCloseSquash(UIViewController *overlay) { if (overlay) PACCSqueezeKickLong(ModuleCollection(overlay).view); }
void PACCOpenSquash(UIViewController *overlay) { if (overlay) PACCSqueezeKickLong(ModuleCollection(overlay).view); }

__attribute__((unused)) static void PACCAddBounceSlide(CALayer *layer, CATransform3D from, CATransform3D to, NSString *key) {
    // arrives, goes ~5pt past the resting position in the direction it was travelling, then settles back
    CGFloat dir = (to.m42 > from.m42) ? 1.0 : -1.0;
    CAKeyframeAnimation *ka = [CAKeyframeAnimation animationWithKeyPath:@"sublayerTransform.translation.y"];
    ka.values = @[@(from.m42), @(to.m42 + dir * 5.0), @(to.m42)];
    ka.keyTimes = @[@0.0, @0.62, @1.0];
    ka.timingFunctions = @[[CAMediaTimingFunction functionWithControlPoints:0.2 :0.8 :0.3 :1.0],
                           [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    ka.duration = 0.5;
    ka.fillMode = kCAFillModeBackwards;
    [layer addAnimation:ka forKey:key];
}

static void PACCAddCascade(UIView *cv, NSInteger fromPage, NSInteger toPage) {
    if (!gPageCascade || !cv || fromPage == toPage || toPage < fromPage) return;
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

static void PACCLockNativeScroll(UIViewController *overlay) {
    id sv = nil;
    @try { sv = [(id)overlay valueForKey:@"overlayScrollView"]; } @catch (__unused NSException *e) {}
    UIView *cv = ModuleCollection(overlay).view;
    for (id o in @[sv ?: NSNull.null, cv ?: NSNull.null]) {
        if (![o isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *u = (UIScrollView *)o;
        if (u.scrollEnabled) u.scrollEnabled = NO;
        u.alwaysBounceVertical = NO;
        CGFloat rest0 = -u.adjustedContentInset.top;
        if (u.contentOffset.y != rest0) u.contentOffset = CGPointMake(u.contentOffset.x, rest0);
    }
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
    PACCLockNativeScroll(self.overlay);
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
        PACCClearModuleBounce(cv);
        sSwipeAppliedStretch = 0.0;
        [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:NO];
    }
    if (!self.dragging) return;

    CGFloat rest = -(CGFloat)self.dragStartPage * span;
    CGFloat y = rest + ty;
    CGFloat top = 0.0, bottom = -(CGFloat)maxPage * span;
    // 0.8.160: stock-like rubber band when the grid is pulled past the first / last page: it follows the finger (damped) instead of barely moving
    if (y > top) { CGFloat d = y - top; y = top + 0.5 * d / (1.0 + d / 450.0); }
    else if (y < bottom) { CGFloat d = bottom - y; y = bottom - 0.5 * d / (1.0 + d / 450.0); }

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
        [CATransaction commit];
        (void)stretch;
        {   // 0.8.160bx: diagnostic: while a swipe is held, log every module container: page, own alpha, hidden, layer opacity and the product of alpha up the chain (once per swipe, after 0.25 s)
            static CFTimeInterval sDragT0 = 0.0; static BOOL sDragLogged = NO; static int sDragLines = 0;
            CFTimeInterval nd = CACurrentMediaTime();
            if (g.state == UIGestureRecognizerStateBegan) { sDragT0 = nd; sDragLogged = NO; }
            else if (!sDragLogged && sDragLines < 120 && nd - sDragT0 > 0.25) {
                sDragLogged = YES;
                Class ccv3 = NSClassFromString(@"CCUIContentModuleContainerView");
                NSMutableArray<UIView *> *q3 = [NSMutableArray arrayWithObject:cv];
                int n3 = 0;
                PACCSizeLog([NSString stringWithFormat:@"drag held: ty %.0f reveal %d page %ld", ty, (int)gPACCRevealAll, (long)self.currentPage]);
                PACCRevealCloneViews(cv, YES);
                while (q3.count && n3 < 40) {
                    UIView *v3 = q3.firstObject; [q3 removeObjectAtIndex:0];
                    if (ccv3 && [v3 isKindOfClass:ccv3]) {
                        CGFloat prod = 1.0; for (UIView *u = v3; u; u = u.superview) prod *= u.alpha;
                        CALayer *pl3 = v3.layer.presentationLayer;
                        PACCSizeLog([NSString stringWithFormat:@"drag held: ct %@ alpha %.2f hidden %d layerOp %.2f presOp %.2f chain %.2f", NSStringFromCGRect(v3.frame), v3.alpha, (int)v3.hidden, v3.layer.opacity, pl3 ? pl3.opacity : -1.0, prod]);
                        sDragLines++; n3++;
                        continue;
                    }
                    [q3 addObjectsFromArray:v3.subviews];
                }
            }
        }
        {   // 0.8.160bw: the next page was still at alpha 0 while the finger held the swipe and only faded in after the release (video): keep everything revealed while dragging
            static CFTimeInterval sRevealLast = 0.0;
            CFTimeInterval nr = CACurrentMediaTime();
            if (g.state == UIGestureRecognizerStateChanged && nr - sRevealLast > 0.08) {
                sRevealLast = nr;
                gPACCRevealAll = YES;
                [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:NO];
                PACCRevealCloneViews(cv, NO);
            }
        }
        PACCSqueezeKick(cv);   // 0.8.160: new gesture-driven squeeze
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
    gPACCRevealAll = YES;   // 0.8.160bn: keep BOTH pages visible while the slide runs (the old page used to fade out at once on release); hidden again after the slide below
    gPagerScrubbing = NO;
    self.currentPage = (NSUInteger)target;
    gCurrentPage = target;

    CGFloat jellyX = 1.0 - sSwipeAppliedStretch * 0.4, jellyY = 1.0 + sSwipeAppliedStretch;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    cv.layer.sublayerTransform = toSub;
    cv.layer.transform = CATransform3DIdentity;
    [CATransaction commit];

    PACCAddSmoothSlide(cv.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(cv, @"swipe", fromSub, toSub);

    (void)endStretch;
    (void)jellyX; (void)jellyY;   // 0.8.160: the squeeze driver returns the tiles itself
    PACCSqueezeReleaseTo(cv, fromSub.m42, toSub.m42);
    if (target != (NSInteger)self.dragStartPage) [[PACCSqueezeDriver shared] boostHold:MAX(fabs(vy) / 855.0, fabs(ty) / 133.0)];
    sSwipeAppliedStretch = 0.0;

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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CCAPageIndicator *strong = weakSelf;
        if (!strong || strong.animationToken != token || strong.dragging || gPagerScrubbing) return;
        sPACCSqResyncUntil = CACurrentMediaTime() + 0.25;
        gPACCRevealAll = NO;
        [PACC.shared syncModuleVisibilityForOverlay:strong.overlay animated:NO];
    });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gr shouldReceiveTouch:(UITouch *)touch {
    if (gr == objc_getAssociatedObject(self, kPACCSwipeRecKey) && self.overlay.view) {
        UIView *host = self.overlay.view;
        PACCBindOtherPans(self.overlay, gr);
        PACCLockNativeScroll(self.overlay);
        CGPoint p = [touch locationInView:self.overlay.view];
        CGFloat topCut = PACCIndicatorIsLandscape() ? 44.0 : 60.0;
        CGFloat bottomCut = PACCIndicatorIsLandscape() ? 24.0 : 34.0;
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
        [button addTarget:self action:@selector(buttonReleased:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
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

    CGFloat step = scrubbing ? 73.0 : 50.0;
    CGFloat hostH = step * (CGFloat)self.pageCount;

    // 0.8.160co: the icons were snapping back when a hold ended: remember how they look right now, animate from there once the rest layout is applied
    static void *kPACCWasScrubKey = &kPACCWasScrubKey;
    BOOL wasScrub = [objc_getAssociatedObject(self, kPACCWasScrubKey) boolValue];
    objc_setAssociatedObject(self, kPACCWasScrubKey, @(scrubbing), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL animOut = (!scrubbing && wasScrub);
    NSMutableArray<NSDictionary *> *oldState = nil;
    CGPoint oldSelfPos = CGPointZero; CGRect oldSelfBounds = CGRectZero;
    if (animOut) {
        CALayer *sp = (CALayer *)self.layer.presentationLayer ?: self.layer;
        oldSelfPos = sp.position; oldSelfBounds = sp.bounds;
        oldState = [NSMutableArray array];
        for (UIView *bv in self.subviews) {
            CALayer *pl = (CALayer *)bv.layer.presentationLayer ?: bv.layer;
            UIImageView *iv = [bv isKindOfClass:UIButton.class] ? ((UIButton *)bv).imageView : nil;
            CGSize isz = iv.image.size;
            [oldState addObject:@{@"pos": [NSValue valueWithCGPoint:pl.position], @"bounds": [NSValue valueWithCGRect:pl.bounds],
                                  @"op": @(pl.opacity), @"img": [NSValue valueWithCGSize:isz]}];
        }
    }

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
            CGFloat proximity = 1.0 - fabs(touchY - centerY) / 93.0;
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
                if ([image.accessibilityIdentifier isEqualToString:@"pacc.dot"]) side = pointSize * 1.04 * 0.8;   // 0.8.160cv: only the held dot, 20% smaller than the ring size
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

    if (animOut && oldState.count == self.subviews.count) {
        CAMediaTimingFunction *tf = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];
        CFTimeInterval dur = 0.32;
        if (!CGPointEqualToPoint(oldSelfPos, self.layer.position) || !CGRectEqualToRect(oldSelfBounds, self.layer.bounds)) {
            CABasicAnimation *ap = [CABasicAnimation animationWithKeyPath:@"position"];
            ap.fromValue = [NSValue valueWithCGPoint:oldSelfPos]; ap.toValue = [NSValue valueWithCGPoint:self.layer.position];
            CABasicAnimation *ab = [CABasicAnimation animationWithKeyPath:@"bounds"];
            ab.fromValue = [NSValue valueWithCGRect:oldSelfBounds]; ab.toValue = [NSValue valueWithCGRect:self.layer.bounds];
            for (CABasicAnimation *a in @[ap, ab]) { a.duration = dur; a.timingFunction = tf; }
            [self.layer addAnimation:ap forKey:@"paccRelPos"];
            [self.layer addAnimation:ab forKey:@"paccRelBounds"];
        }
        NSUInteger bi = 0;
        for (UIView *bv in self.subviews) {
            NSDictionary *st = oldState[bi++];
            CABasicAnimation *ap = [CABasicAnimation animationWithKeyPath:@"position"];
            ap.fromValue = st[@"pos"]; ap.toValue = [NSValue valueWithCGPoint:bv.layer.position];
            CABasicAnimation *ab = [CABasicAnimation animationWithKeyPath:@"bounds"];
            ab.fromValue = st[@"bounds"]; ab.toValue = [NSValue valueWithCGRect:bv.layer.bounds];
            CABasicAnimation *ao = [CABasicAnimation animationWithKeyPath:@"opacity"];
            ao.fromValue = st[@"op"]; ao.toValue = @(bv.layer.opacity);
            for (CABasicAnimation *a in @[ap, ab, ao]) { a.duration = dur; a.timingFunction = tf; }
            [bv.layer addAnimation:ap forKey:@"paccRelPos"];
            [bv.layer addAnimation:ab forKey:@"paccRelBounds"];
            [bv.layer addAnimation:ao forKey:@"paccRelOp"];
            if ([bv isKindOfClass:UIButton.class]) {
                UIImageView *iv = ((UIButton *)bv).imageView;
                CGSize o2 = [st[@"img"] CGSizeValue], n2 = iv.image.size;
                if (o2.width > 1.0 && n2.width > 1.0 && fabs(o2.width - n2.width) > 0.5) {
                    CABasicAnimation *as = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
                    as.fromValue = @(o2.width / n2.width); as.toValue = @1.0;
                    as.duration = dur; as.timingFunction = tf;
                    [iv.layer addAnimation:as forKey:@"paccRelScale"];
                }
            }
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
    // 0.8.160: page held with the icon: the new page appears at once (no slide), same as the reference tweak
    [collection.view.layer removeAnimationForKey:@"PAnimScrubSlide"];
    if (self.scrubbingActive) {
        collection.view.alpha = self.heldAlphaFactor;
        collection.view.layer.transform = CATransform3DIdentity;
        UIView *ov = self.overlay.view;
        UIView *cvv = collection.view;
        CGFloat H = ov.bounds.size.height;
        CGFloat minY = CGFLOAT_MAX, maxY = -CGFLOAT_MAX, minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX;
        if (!self.scrubHidden) self.scrubHidden = [NSMutableArray array];
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:cvv];
        NSUInteger seen = 0;
        while (q.count && seen++ < 400) {
            UIView *x = q.firstObject; [q removeObjectAtIndex:0];
            for (UIView *v in x.subviews) {
                NSString *n = NSStringFromClass(v.class);
                BOOL target = [n isEqualToString:@"CCUIContentModuleContainerView"] || [n isEqualToString:@"CCAConnectivityTile"] ||
                              v.tag == kMediaPlayerTag || v.tag == kPromoPageTag;
                if (!target) { if (v.tag != kPageIndicatorTag && v.tag != kQuickAccessTag) [q addObject:v]; continue; }
                if (v.bounds.size.height < 1.0) continue;
                BOOL mine = [self.scrubHidden containsObject:v];
                if (mine) { v.hidden = NO; [self.scrubHidden removeObject:v]; }
                CGRect r = [v convertRect:v.bounds toView:ov];
                if (CGRectGetMaxY(r) < 40.0 || CGRectGetMinY(r) > H - 40.0) {   // 0.8.160h: neighbour pages start right at the screen edge and show once the grid is shrunk
                    if (!v.hidden) {
                        v.hidden = YES; [self.scrubHidden addObject:v];
                        static int sHideLog;
                        if (sHideLog++ < 40) PACCSizeLog([NSString stringWithFormat:@"scrub hide %@ rect %@ alpha %.2f page %ld", n, NSStringFromCGRect(r), v.alpha, (long)gCurrentPage]);
                    }
                    continue;
                }
                if (v.alpha > 0.05 && !v.hidden) { minY = MIN(minY, CGRectGetMinY(r)); maxY = MAX(maxY, CGRectGetMaxY(r)); minX = MIN(minX, CGRectGetMinX(r)); maxX = MAX(maxX, CGRectGetMaxX(r)); }
            }
        }
        // 0.8.160i: position from the layer's real anchor, no measurement for x: scaling about the anchor ap moves a point p to ap + s (p - ap);
        // the content is centred on the screen at rest (x = W/2), so tx = (1 - s)(W/2 - ap.x); y: the content's resting centre (measured, clamped)
        // goes to the screen's centre line (equal gap above and below).
        CGFloat ty = 0.0, tx = 0.0;
        {
            CGFloat W = ov.bounds.size.width;
            CGPoint ap = [cvv.superview convertPoint:cvv.layer.position toView:ov];
            CGRect box0 = CGRectNull;
            BOOL ok0 = PACCHeldContentBox(cvv, ov, &box0);   // layer transform is identity here
            CGFloat c0y = ok0 ? CGRectGetMidY(box0) : (H * 0.5 + 24.0);
            if (c0y < H * 0.35 || c0y > H * 0.65) c0y = H * 0.5 + 24.0;
            if (gPACCHeldRestC > 0.0) c0y = gPACCHeldRestC;   // 0.8.160s: same vertical place on every page (the page's resting grid centre), not the height of its content
            CGFloat sx = self.jelloScaleX, sy = self.jelloScaleY;
            tx = (1.0 - sx) * (W * 0.5 - ap.x);
            {   // 0.8.160p: log (414pt, pstate 1->2 while holding) shows the grid inside the 552pt layout sitting ~60pt left of the centre: centre it from the measured content box
                static CGFloat sLastTX = 0.0; static BOOL sHaveTX = NO;
                if (self.heldEntering) sHaveTX = NO;
                CGFloat cx0 = ok0 ? CGRectGetMidX(box0) : -1.0;
                if (ok0 && cx0 > W * 0.2 && cx0 < W * 0.8) {
                    tx = W * 0.5 - ap.x - sx * (cx0 - ap.x);
                    sLastTX = tx; sHaveTX = YES;
                } else if (sHaveTX) tx = sLastTX;
            }
            sPACCHeldT = c0y; sPACCHeldSy = sy; sPACCHeldHaveBox = ok0; sPACCHeldBoxMid = ok0 ? CGRectGetMidY(box0) : 0.0;
            ty = (1.0 - sy) * (c0y - ap.y);   // 0.8.160cp: the grid shrinks about its own resting centre: the held position is the normal position, just smaller (was: centred on the screen, which landed too high when the measurement was off)
            collection.view.layer.transform = CATransform3DConcat(CATransform3DMakeScale(sx, sy, 1.0), CATransform3DMakeTranslation(tx, ty, 0.0));
            static int sBoxLog;
            if (sBoxLog++ < 40) PACCSizeLog([NSString stringWithFormat:@"held pos ok %d box0 %@ anchor %@ c0y %.1f tx %.1f ty %.1f", (int)ok0, NSStringFromCGRect(box0), NSStringFromCGPoint(ap), c0y, tx, ty]);
        }
        {
            static int sHeldLog;
            if (self.heldEntering) sHeldLog = 0;
            if (sHeldLog++ < 6)
                PACCSizeLog([NSString stringWithFormat:@"held apply v0.8.160i scale %.2f/%.2f tx %.1f ty %.1f content x %.0f..%.0f y %.0f..%.0f hiddenByScrub %lu cvFrame %@ anchor %@",
                             self.jelloScaleX, self.jelloScaleY, tx, ty, minX, maxX, minY, maxY, (unsigned long)self.scrubHidden.count,
                             NSStringFromCGRect(cvv.frame), NSStringFromCGPoint([cvv.superview convertPoint:cvv.center toView:ov])]);
        }
        CATransform3D held = CATransform3DConcat(CATransform3DMakeScale(self.jelloScaleX, self.jelloScaleY, 1.0), CATransform3DMakeTranslation(tx, ty, 0.0));
        CGFloat fromAlpha = cvv.layer.opacity;
        collection.view.layer.transform = held;
        if (sPACCHeldHaveBox) {   // 0.8.160cv: measure where the content really landed and nudge it onto the wanted spot (something else shifted it up by ~65pt in the 160cu video)
            CGRect boxH = CGRectNull;
            if (PACCHeldContentBox(cvv, ov, &boxH)) {
                CGFloat want = sPACCHeldT + sPACCHeldSy * (sPACCHeldBoxMid - sPACCHeldT);
                CGFloat delta = want - CGRectGetMidY(boxH);
                static int sFixLog;
                if (sFixLog++ < 60) PACCSizeLog([NSString stringWithFormat:@"held fix want %.1f got %.1f delta %.1f ty %.1f box0mid %.1f T %.1f", want, CGRectGetMidY(boxH), delta, ty, sPACCHeldBoxMid, sPACCHeldT]);
                if (fabs(delta) > 1.5 && fabs(delta) < 160.0) {
                    ty += delta;
                    held = CATransform3DConcat(CATransform3DMakeScale(self.jelloScaleX, self.jelloScaleY, 1.0), CATransform3DMakeTranslation(tx, ty, 0.0));
                    collection.view.layer.transform = held;
                }
            }
        }
        if (self.heldEntering) {
            // 0.8.160: small effect on touch: the grid shrinks and dims into the held state (ramp, not a jump)
            self.heldEntering = NO;
            CABasicAnimation *es = [CABasicAnimation animationWithKeyPath:@"transform"];
            es.fromValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
            es.toValue = [NSValue valueWithCATransform3D:held];
            es.duration = 0.26; es.fillMode = kCAFillModeBackwards;
            es.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];
            [collection.view.layer addAnimation:es forKey:@"PAnimHeldIn"];
            CABasicAnimation *ea = [CABasicAnimation animationWithKeyPath:@"opacity"];
            ea.fromValue = @1.0; ea.toValue = @(self.heldAlphaFactor);
            ea.duration = 0.26; ea.fillMode = kCAFillModeBackwards;
            [collection.view.layer addAnimation:ea forKey:@"PAnimHeldInAlpha"];
        }
        (void)fromAlpha;
    } else {
        if (self.scrubHidden.count) { for (UIView *v in self.scrubHidden) v.hidden = NO; [self.scrubHidden removeAllObjects]; }
        collection.view.layer.transform = CATransform3DIdentity;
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
    {
        CGFloat hh = CGRectGetHeight(self.overlay.view.bounds);
        CGFloat t0 = PACCGridTopY(self.overlay);
        CGFloat rowsH0 = (8.0 * PACCGridCell() + 7.0 * PACCGridGap()) * (PACCLandscapeNow() ? 1.0 : gPACCPortScale);
        CGFloat c = t0 + rowsH0 * 0.5;
        static CGFloat sGoodRestC = 0.0;   // 0.8.160cp: last resting centre that measured fine: used when a measurement fails (status bar / state change), so the held grid never lands somewhere else
        BOOL okc = (t0 > 20.0 && t0 < hh * 0.4 && c > hh * 0.30 && c < hh * 0.70);
        if (okc) sGoodRestC = c;
        gPACCHeldRestC = okc ? c : sGoodRestC;
        PACCSizeLog([NSString stringWithFormat:@"held rest centre t0 %.1f c %.1f ok %d used %.1f H %.0f", t0, c, (int)okc, gPACCHeldRestC, hh]);
    }
    gPACCIconScrub = YES;
    self.heldEntering = YES;
    self.heldHaveT = NO;
    {
        // 0.8.160g: the first applies run before the other pages are hidden / the layout settles: re-place the held grid a few times during the first second
        __weak CCAPageIndicator *wself = self;
        for (NSNumber *dl in @[@0.04, @0.10, @0.20, @0.35, @0.55, @0.8, @1.1]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dl.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CCAPageIndicator *ss = wself;
                if (ss && ss.scrubbingActive && ss.transitionActive) [ss applyPageTransform];
            });
        }
    }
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
    (void)pageTension;

    self.previousRawProgress = physicsProgress;
    self.lastSampleTime = now;
    self.interactiveProgress = MIN(maxProgress, MAX(0.0, progress));
    self.currentPage = candidate;
    gCurrentPage = (NSInteger)candidate;

    CGFloat overlayHeight = CGRectGetHeight(self.overlay.view.bounds);
    CGFloat scrubHostHeight = 73.0 * self.pageCount;
    CGFloat scrubHostMinY = floor((overlayHeight - scrubHostHeight) * 0.5);
    CGFloat fingerY = scrubHostMinY + touchY;

    CGFloat translationTarget = 0.0;
    BOOL endpointPull = NO;
    if (progress < 0.0) {
        CGFloat firstIconY = scrubHostMinY + 73.0 * 0.5;
        CGFloat upperLimitY = overlayHeight * 0.10;
        CGFloat pull = MIN(1.0, MAX(0.0, (firstIconY - fingerY) / MAX(1.0, firstIconY - upperLimitY)));
        CGFloat eased = 1.0 - pow(1.0 - pull, 1.35);
        translationTarget = -MIN(100.0, overlayHeight * 0.12) * eased;
        endpointPull = YES;
    } else if (progress > maxProgress) {
        CGFloat lastIconY = scrubHostMinY + ((CGFloat)self.pageCount - 0.5) * 73.0;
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

    // 0.8.160: holding the icon: the grid is at its held size at once (0.75, no small-to-big ramp), no jello, no up / down drift
    self.interactiveTranslation = 0.0;
    self.heldScale = 0.75;
    self.heldAlphaFactor = 0.70;
    self.jelloScaleX = self.heldScale;
    self.jelloScaleY = self.heldScale;

    [self applyPageTransform];
    if (changedPage) {
        // 0.8.160: held icon: the other pages vanish at once (a 0.35 s fade left the neighbouring pages visible around the shrunk grid)
        [PACC.shared syncModuleVisibilityForOverlay:self.overlay animated:NO];
        [self applyPageTransform];   // re-measure with the new page visible
        {
            // 0.8.160: the new page pops in a little smaller and fades in, then settles at the held size
            CALayer *cl = collection.view.layer;
            CATransform3D model = cl.transform;
            CABasicAnimation *pt = [CABasicAnimation animationWithKeyPath:@"transform"];
            UIView *ovp = self.overlay.view;
            CGPoint apn = [collection.view.superview convertPoint:cl.position toView:ovp];
            CGPoint qn = CGPointMake(ovp.bounds.size.width * 0.5 - apn.x, ovp.bounds.size.height * 0.5 - apn.y);
            CATransform3D popAbout = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-qn.x, -qn.y, 0.0), CATransform3DMakeScale(0.86, 0.86, 1.0)), CATransform3DMakeTranslation(qn.x, qn.y, 0.0));
            pt.fromValue = [NSValue valueWithCATransform3D:CATransform3DConcat(model, popAbout)];
            pt.toValue = [NSValue valueWithCATransform3D:model];
            pt.duration = 0.30; pt.fillMode = kCAFillModeBackwards;
            pt.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];
            [cl removeAnimationForKey:@"PAnimPageIn"];
            [cl addAnimation:pt forKey:@"PAnimPageIn"];
            CABasicAnimation *pa = [CABasicAnimation animationWithKeyPath:@"opacity"];
            pa.fromValue = @0.0; pa.toValue = @(cl.opacity);
            pa.duration = 0.22; pa.fillMode = kCAFillModeBackwards;
            [cl removeAnimationForKey:@"PAnimPageInAlpha"];
            [cl addAnimation:pa forKey:@"PAnimPageInAlpha"];
        }
        CCAMediaPlayerView *player = (CCAMediaPlayerView *)[collection.view viewWithTag:kMediaPlayerTag];
        if (player) {
            CGFloat targetAlpha = ((NSInteger)candidate == PACCMediaPageIndex()) ? 1.0 : 0.0;
            if (fabs(player.alpha - targetAlpha) > 0.01) {
                player.alpha = targetAlpha;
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
    CGFloat fromAlpha = pres ? pres.opacity : collection.view.alpha;

    [collection.view.layer removeAnimationForKey:@"PAnimPageSlide"];
    [collection.view.layer removeAnimationForKey:@"PAnimScrubTransform"];
    [collection.view.layer removeAnimationForKey:@"PAnimScrubOpacity"];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    collection.view.layer.sublayerTransform = toSub;
    collection.view.layer.transform = CATransform3DIdentity;
    collection.view.alpha = 1.0;
    [CATransaction commit];

    CAMediaTimingFunction *curve = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];

    PACCAddSmoothSlide(collection.view.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(collection.view, @"scrub", fromSub, toSub);

    // ending a hold: the slide, the spring from the held size back to 1.0 and the fade back to full opacity (no squeeze, no cascade)
    (void)cascadeFrom;
    if (self.scrubHidden.count) { for (UIView *hv in self.scrubHidden) hv.hidden = NO; [self.scrubHidden removeAllObjects]; }
    // 0.8.160: released: the grid grows back from the held size (spring) and fades back to full opacity; no squeeze
    CGFloat heldX = fromTrans.m11, heldY = fromTrans.m22;
    [collection.view.layer removeAnimationForKey:@"PAnimHeldIn"];
    [collection.view.layer removeAnimationForKey:@"PAnimHeldInAlpha"];
    [collection.view.layer removeAnimationForKey:@"PAnimPageIn"];
    [collection.view.layer removeAnimationForKey:@"PAnimPageInAlpha"];
    [collection.view.layer removeAnimationForKey:@"PAnimJelly"];
    PACCClearModuleBounce(collection.view);
    [collection.view.layer removeAnimationForKey:@"PAnimScrubSlide"];
    (void)heldX; (void)heldY;
    {
        // 0.8.160h: grow back from the real held transform (scale + the centring shift), so it no longer jumps up first
        CABasicAnimation *sp = [CABasicAnimation animationWithKeyPath:@"transform"];
        sp.fromValue = [NSValue valueWithCATransform3D:fromTrans];
        sp.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
        sp.duration = 0.32;
        sp.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.18 :0.88 :0.20 :1.0];   // no overshoot: an overshoot about the far anchor drifted the grid down
        [collection.view.layer addAnimation:sp forKey:@"PAnimJelly"];
    }
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(fromAlpha);
    fade.toValue = @1.0;
    fade.duration = 0.30;
    fade.timingFunction = curve;
    [collection.view.layer addAnimation:fade forKey:@"PAnimScrubOpacity"];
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
        gPACCIconScrub = NO;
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
    CGFloat scrubStep = 73.0;
    CGFloat scrubHostH = scrubStep * (CGFloat)self.pageCount;
    CGFloat scrubHostMinY = floor((overlayH - scrubHostH) * 0.5);

    CGPoint location = [gesture locationInView:self.superview];
    CGFloat touchY = location.y - scrubHostMinY;
    CGFloat progress = (touchY - scrubStep * 0.5) / scrubStep;
    CGFloat maxProgress = (CGFloat)self.pageCount - 1.0;
    progress = MIN(maxProgress + 0.9, MAX(-0.9, progress));

    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.holdToken++;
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

// 0.8.160: hold starts on touch-down again (as before)
- (void)buttonTouchDown:(UIButton *)sender {
    if (!gExperimentalPagingEnabled) return;
    if (!self.overlay || !gPagingEnabled || self.pageCount <= 1) return;
    self.holdToken++;
    [self startHoldFromButton:sender];   // 0.8.160cs: hold starts on touch-down again (0.8.160cr made it too hard to enter)
}
- (void)startHoldFromButton:(UIButton *)sender {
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
        gPACCIconScrub = NO;
    }

    [self beginInteractiveTransitionWithStartPage:self.currentPage];

    CGFloat touchY = ((CGFloat)targetPage + 0.5) * 73.0;
    [self updateInteractiveTransitionWithProgress:(CGFloat)targetPage touchY:touchY];
}
// the finger left the icon (or the touch was cancelled): end a hold that already started
- (void)buttonReleased:(UIButton *)sender {
    self.holdToken++;
    // 0.8.160cs: the scrub pan cancelling this touch also lands here, with the pan already Began / Changed: that is not the end of the hold (it left the icon stuck)
    UIGestureRecognizerState ps = self.panRecognizer.state;
    if (ps == UIGestureRecognizerStateBegan || ps == UIGestureRecognizerStateChanged) return;
    if (self.transitionActive && self.scrubbingActive && !self.dragging) [self finishInteractiveTransitionWithTargetPage:self.currentPage];
}

- (void)buttonTapped:(UIButton *)sender {
    self.holdToken++;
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
    PACCClearModuleBounce(collection.view);
    PACCAddModuleTapSquash(collection.view, 0.12);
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

    PACCAddSmoothSlide(collection.view.layer, fromSub, toSub, @"PAnimPageSlide");
    PACCLogSlide(collection.view, @"page", fromSub, toSub);
    [collection.view.layer removeAnimationForKey:@"PAnimJelly"];
    PACCClearModuleBounce(collection.view);
    PACCAddModuleTapSquash(collection.view, 0.12);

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
        // 0.8.160: a pull DOWN on the first page now begins the pan too (rubber band like stock iOS); it used to be rejected, so the grid never moved
        if (!why) {
            UIView *hit = [host hitTest:[pan locationInView:host] withEvent:nil];
            for (UIView *s = hit; s && s != host; s = s.superview) {
                if ([NSStringFromClass(s.class) containsString:@"Slider"]) { why = "slider"; break; }
            }
        }
        PACCSizeLog([NSString stringWithFormat:@"swipe begin page %ld/%lu vy %.0f: %s", (long)self.currentPage, (unsigned long)self.pageCount, v.y, why ?: "yes"]);
        PACCCrashLog([NSString stringWithFormat:@"swipe begin page %ld/%lu vy %.0f: %s", (long)self.currentPage,
                      (unsigned long)self.pageCount, v.y, why ?: "yes"]);
        return why == NULL;
    }
    if (!gExperimentalPagingEnabled) return NO;
    if (gestureRecognizer == self.panRecognizer) {
        if (!gPagingEnabled || self.pageCount <= 1) return NO;
        UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gestureRecognizer;
        if (self.transitionActive && self.scrubbingActive) return YES;   // 0.8.160cs: a hold is active: follow the finger in any direction (a failed pan is never retried)
        CGPoint velocity = [pan velocityInView:self];
        return fabs(velocity.y) > fabs(velocity.x);
    }
    return YES;
}

@end