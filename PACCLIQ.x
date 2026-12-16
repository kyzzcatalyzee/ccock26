#import "PACC.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <notify.h>
#include <mach-o/dyld.h>

static NSString * const kPACCLIQPrefsDomain       = @"dylv.liquidassprefs";
static NSString * const kPACCLIQReloadNote        = @"dylv.liquidassprefs/Reload";
static NSString * const kPACCLIQGroupName         = @"dylv.liquidglass.sharedGroup";
static NSString * const kPACCLIQControlCenterType = @"dylv.liquidglass.cc.r2";
static const NSInteger  kPACCLIQGlassTag          = 190001;

static NSString *sPACCLIQActiveFilterType = nil;
static BOOL      sPACCLIQLiquidassFound = NO;
static BOOL      sPACCLIQLoggedProbe = NO;

#ifdef __cplusplus
extern "C" {
#endif
BOOL PACCLIQIsActive(void);
CGRect PACCFreeGlassBounds(UIView *host);
BOOL PACCFreeResizeActive(void);
BOOL PACCLIQGlassOn(void);
id PACCLIQBuildGlassFilter(void);
#ifdef __cplusplus
}
#endif

typedef id (*PACCLIQFilterFactoryFn)(Class, SEL, NSString *);

static void PACCLIQLog(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void PACCLIQLog(const char *fmt, ...) {
    FILE *f = fopen("/var/mobile/Library/Accessibility/liquidglass.log", "a");
    if (!f) return;
    fputs("[PACCLIQ] ", f);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static BOOL PACCLIQControlCenterEnabled(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kPACCLIQPrefsDomain);
    Boolean valid = false;
    Boolean value = CFPreferencesGetAppBooleanValue(
        CFSTR("ControlCenter.Enabled"),
        (__bridge CFStringRef)kPACCLIQPrefsDomain,
        &valid);
    return valid ? (BOOL)value : YES;
}

static BOOL PACCLIQContainsCI(const char *haystack, const char *needle) {
    if (!haystack || !needle) return NO;
    size_t hn = strlen(haystack);
    size_t nn = strlen(needle);
    if (nn == 0 || nn > hn) return NO;
    for (size_t i = 0; i + nn <= hn; i++) {
        size_t j = 0;
        for (; j < nn; j++) {
            char a = haystack[i + j];
            char b = needle[j];
            if (a >= 'A' && a <= 'Z') a += 32;
            if (b >= 'A' && b <= 'Z') b += 32;
            if (a != b) break;
        }
        if (j == nn) return YES;
    }
    return NO;
}

static BOOL PACCLIQProbeLiquidass(void) {
    if (sPACCLIQLiquidassFound) return YES;

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (PACCLIQContainsCI(name, "liquid") || PACCLIQContainsCI(name, "dylv")) {
            sPACCLIQLiquidassFound = YES;
            if (!sPACCLIQLoggedProbe) {
                sPACCLIQLoggedProbe = YES;
                PACCLIQLog("Liquidass found (dyld): %s", name);
            }
            return YES;
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *roots = @[
        @"/var/jb/Library/MobileSubstrate/DynamicLibraries",
        @"/Library/MobileSubstrate/DynamicLibraries",
    ];
    for (NSString *root in roots) {
        NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:root error:nil];
        for (NSString *file in files) {
            const char *n = file.UTF8String;
            if (PACCLIQContainsCI(n, "liquid") || PACCLIQContainsCI(n, "dylv")) {
                sPACCLIQLiquidassFound = YES;
                if (!sPACCLIQLoggedProbe) {
                    sPACCLIQLoggedProbe = YES;
                    PACCLIQLog("Liquidass found (disk): %s", n);
                }
                return YES;
            }
        }
    }
    return NO;
}

static BOOL PACCLIQLiquidassLive(void) {
    static CFTimeInterval lastCheck = 0;
    static BOOL lastResult = NO;
    CFTimeInterval now = CACurrentMediaTime();
    if (lastCheck > 0 && now - lastCheck < 0.5) return lastResult;
    lastCheck = now;
    lastResult = PACCLIQProbeLiquidass() && PACCLIQControlCenterEnabled();
    return lastResult;
}

static BOOL PACCLIQShouldGlass(void) {
    return YES;
}

static id PACCLIQMakeFilter(NSString *typeName) {
    Class filterCls = NSClassFromString(@"CAFilter");
    if (!filterCls) return nil;
    SEL factorySel = NSSelectorFromString(@"filterWithType:");
    if (![filterCls respondsToSelector:factorySel]) return nil;
    PACCLIQFilterFactoryFn factory = (PACCLIQFilterFactoryFn)objc_msgSend;
    return factory(filterCls, factorySel, typeName);
}

#ifdef __cplusplus
extern "C" {
#endif

BOOL PACCLIQIsActive(void) {
    return PACCLIQLiquidassLive();
}

BOOL PACCLIQGlassOn(void) {
    return PACCLIQShouldGlass();
}

id PACCLIQBuildGlassFilter(void) {
    if (!PACCLIQLiquidassLive()) return nil;
    return PACCLIQMakeFilter(kPACCLIQControlCenterType);
}

#ifdef __cplusplus
}
#endif

static id PACCLIQPref(NSString *key) {
    static NSMutableDictionary *cache;
    static CFTimeInterval stamp = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (!cache || now - stamp > 1.0) {
        cache = [NSMutableDictionary dictionary];
        stamp = now;
        CFPreferencesAppSynchronize((__bridge CFStringRef)kPACCLIQPrefsDomain);
    }
    id cached = cache[key];
    if (cached) return [cached isKindOfClass:NSNull.class] ? nil : cached;
    id v = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kPACCLIQPrefsDomain));
    cache[key] = v ?: NSNull.null;
    return v;
}

static int PACCLIQSpecularMode(void) {
    id m = PACCLIQPref(@"ControlCenter.SpecularMode");
    if ([m isKindOfClass:NSString.class]) {
        if ([m isEqualToString:@"none"]) return 0;
        if ([m isEqualToString:@"border"]) return 1;
        if ([m isEqualToString:@"glass"]) return 2;
    }
    id legacy = PACCLIQPref(@"ControlCenter.Specular.Mode");
    if ([legacy isKindOfClass:NSString.class]) {
        if ([legacy isEqualToString:@"none"]) return 0;
        if ([legacy isEqualToString:@"border"]) return 1;
        if ([legacy isEqualToString:@"glass"]) return 2;
    }
    id en = PACCLIQPref(@"ControlCenter.Specular.Enabled") ?: PACCLIQPref(@"ControlCenter.SpecularEnabled");
    if ([en respondsToSelector:@selector(boolValue)]) return [en boolValue] ? 2 : 0;
    return 2;
}

static BOOL PACCLIQSpecularIOS27(void) {
    id v = PACCLIQPref(@"Renderer.SpecularType");
    return [v isKindOfClass:NSString.class] && [v isEqualToString:@"ios27"];
}

static CGFloat PACCLIQNumPref(NSString *key, CGFloat fallback) {
    id v = PACCLIQPref(key);
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
}

extern CGFloat PACC2x2Radius(void);   // PACCEdit.xm
@interface PACCLIQGlassView : UIView {
    CAGradientLayer *_specLayer, *_darkLayer, *_fresnelLayer, *_fresnelMask;
    CAShapeLayer *_specMask, *_darkMask, *_edgeLayer, *_darkExtra;
    CAGradientLayer *_darkExtraGrad;
    CALayer *_glowLayer;   // 0.8.160: faint light glow just inside the edge
    CAShapeLayer *_glowMask;
    NSString *_appliedType;
    CGFloat _appliedScale, _appliedBlur;
    int _appliedMode;
    BOOL _appliedIOS27, _appliedWide, _suppressed;
    NSUInteger _supTok;
    CGFloat _appliedOpacity, _appliedFresnel;
    BOOL _specHidden;
    UIView *_edgeOverlay;
}
@property (nonatomic, assign) CGFloat glassCornerRadius;
@property (nonatomic, assign) CGFloat blurOverride;
- (instancetype)initWithFrame:(CGRect)frame cornerRadius:(CGFloat)radius;
- (void)applyGlassFilter;
- (void)forceReapply;
@end

@interface PACCLIQGlassView ()
- (BOOL)filterIsLive;
- (void)updateSpecularLayers;
- (void)setSpecularHidden:(BOOL)hidden fadeDuration:(CFTimeInterval)dur delay:(CFTimeInterval)delay;
@end

@implementation PACCLIQGlassView

+ (Class)layerClass {
    Class backdropCls = NSClassFromString(@"CABackdropLayer");
    return backdropCls ?: [CALayer class];
}

- (instancetype)initWithFrame:(CGRect)frame cornerRadius:(CGFloat)radius {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    _glassCornerRadius = radius;
    _blurOverride = -1.0;
    self.userInteractionEnabled = NO;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.layer.cornerRadius = radius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;
    [self applyGlassFilter];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self applyGlassFilter];
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    if (!newSuperview) { [_edgeOverlay removeFromSuperview]; _edgeOverlay = nil; }
    [super willMoveToSuperview:newSuperview];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.glassCornerRadius;
    [self applyGlassFilter];
    [self updateSpecularLayers];
    [self pacApplySpecOpacity];
}

- (NSArray<CALayer *> *)pacSpecLayers {
    NSMutableArray *a = [NSMutableArray array];
    if (_specLayer) [a addObject:_specLayer];
    if (_darkLayer) [a addObject:_darkLayer];
    if (_fresnelLayer) [a addObject:_fresnelLayer];
    if (_edgeLayer) [a addObject:_edgeLayer];
    return a;
}

- (void)pacApplySpecOpacity {
    float o = _specHidden ? 0.0f : 1.0f;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *l in [self pacSpecLayers]) l.opacity = o;
    [CATransaction commit];
}

- (void)setSpecularHidden:(BOOL)hidden fadeDuration:(CFTimeInterval)dur delay:(CFTimeInterval)delay {
    if (dur <= 0.0 && delay <= 0.0) {
        _specHidden = hidden;
        [self updateSpecularLayers];
        [self pacApplySpecOpacity];
        return;
    }
    __weak PACCLIQGlassView *wself = self;
    void (^go)(void) = ^{
        PACCLIQGlassView *g = wself;
        if (!g) return;
        g->_specHidden = hidden;
        float from = hidden ? 1.0f : 0.0f;
        float to = hidden ? 0.0f : 1.0f;
        for (CALayer *l in [g pacSpecLayers]) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            l.opacity = to;
            [CATransaction commit];
            CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
            a.fromValue = @(from);
            a.toValue = @(to);
            a.duration = dur;
            a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [l addAnimation:a forKey:@"pacSpecFade"];
        }
    };
    if (delay > 0.0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), go);
    else go();
}

- (NSString *)wantedType {
    CGSize b = self.bounds.size;
    CGFloat shortest = MIN(b.width, b.height);
    CGFloat ratio = shortest > 0 ? self.glassCornerRadius / shortest : 0;
    NSInteger step = (NSInteger)llround(MAX(0.0, MIN(0.5, ratio)) * 32.0);
    NSString *t = [NSString stringWithFormat:@"dylv.liquidglass.cc.r%ld", (long)step];
    if (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) t = [t stringByAppendingString:@".dark"];
    return t;
}

- (BOOL)filterIsLive {
    NSArray *filters = self.layer.filters;
    if (!filters.count || !_appliedType.length) return NO;
    if ([_appliedType isEqualToString:@"pacc.fallback"]) return !PACCLIQLiquidassLive();
    NSString *type = nil;
    @try { type = [filters[0] valueForKey:@"type"]; } @catch (...) {}
    return type.length && [type isEqualToString:_appliedType];
}

- (void)applyGlassFilter {
    CALayer *layer = self.layer;
    Class backdropCls = NSClassFromString(@"CABackdropLayer");
    if (!backdropCls || ![layer isKindOfClass:backdropCls]) return;

    if (!PACCLIQShouldGlass()) {
        if (layer.filters.count) layer.filters = nil;
        _appliedType = nil;
        sPACCLIQActiveFilterType = nil;
        return;
    }
    // free resize: the glass size changes on every touch, which changed the filter type (radius step) and the layer scale every time
    // and rebuilt the shader constantly (the lag). Keep the filter as it is until the resize ends.
    BOOL freeNow = PACCFreeResizeActive();

    @try {
        [layer setValue:@NO  forKey:@"layerUsesCoreImageFilters"];
        [layer setValue:@NO forKey:@"windowServerAware"];
        if (![layer valueForKey:@"groupName"]) {
            [layer setValue:[NSString stringWithFormat:@"dylv.liquidglass.pacc.%p", self] forKey:@"groupName"];
        }
        [layer setValue:@"dylv.liquidglass" forKey:@"groupNamespace"];
        [layer setValue:@YES forKey:@"ignoresScreenClip"];

        CGFloat area = self.bounds.size.width * self.bounds.size.height;
        CGFloat budget = PACCLIQNumPref(@"Global.ScaleBudget", 8000.0);
        if (!isfinite(budget)) budget = 8000.0;
        budget = MIN(32000.0, MAX(1000.0, budget));
        CGFloat scale = area <= 1.0 ? 0.75 : MIN(0.75, MAX(0.25, sqrt(budget / area)));
        if (!(freeNow && _appliedScale > 0.0) && fabs(scale - _appliedScale) > 0.02) {
            [layer setValue:@(scale) forKey:@"scale"];
            _appliedScale = scale;
        }

        if (!PACCLIQLiquidassLive()) {
            if ([_appliedType isEqualToString:@"pacc.fallback"] && layer.filters.count) return;
            id gb = PACCLIQMakeFilter(@"gaussianBlur");
            id sat = PACCLIQMakeFilter(@"colorSaturate");
            NSMutableArray *chain = [NSMutableArray array];
            if (gb) { [gb setValue:@(16.0) forKey:@"inputRadius"]; [chain addObject:gb]; }
            if (sat) { [sat setValue:@(1.8) forKey:@"inputAmount"]; [chain addObject:sat]; }
            if (chain.count) {
                layer.filters = chain;
                layer.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07].CGColor;
                _appliedType = @"pacc.fallback";
                if (!sPACCLIQActiveFilterType) PACCLIQLog("LiquidAss is off: using the built-in glass");
                sPACCLIQActiveFilterType = @"pacc.fallback";
                return;
            }
        }
        layer.backgroundColor = NULL;

        CGFloat blur = _blurOverride >= 0.0 ? _blurOverride : MAX(0.0, PACCLIQNumPref(@"ControlCenter.Blur", 1.0));
        NSString *want = [self wantedType];
        if ([self filterIsLive] && [_appliedType isEqualToString:want] && fabs(blur - _appliedBlur) < 0.01) return;
        if (freeNow && [self filterIsLive]) {
            // free resize: rebuilding the shader is the expensive part, so at most ~8 times a second
            static CFTimeInterval lastRetype;
            CFTimeInterval now = CACurrentMediaTime();
            if (now - lastRetype < 0.12) return;
            lastRetype = now;
        }

        id glassFilter = PACCLIQMakeFilter(want);
        if (glassFilter) {
            NSMutableArray *chain = [NSMutableArray arrayWithObject:glassFilter];
            if (blur > 0.01) {
                id gb = PACCLIQMakeFilter(@"gaussianBlur");
                if (gb) { [gb setValue:@(blur) forKey:@"inputRadius"]; [chain addObject:gb]; }
            }
            NSString *previous = sPACCLIQActiveFilterType;
            sPACCLIQActiveFilterType = @"dylv.liquidglass.cc";
            if (!previous) PACCLIQLog("active filter = %s", want.UTF8String);
            layer.filters = chain;
            _appliedType = want;
            _appliedBlur = blur;
            return;
        }
        if (sPACCLIQActiveFilterType) PACCLIQLog("ControlCenter filter unavailable");
        sPACCLIQActiveFilterType = nil;
        _appliedType = nil;
    } @catch (NSException *e) {
        PACCLIQLog("applyGlassFilter exception: %s", e.reason.UTF8String);
    }
}

- (void)updateSpecularLayers {
    if (CGRectIsEmpty(self.bounds)) return;
    int mode = PACCLIQSpecularMode();
    CGRect rect = self.bounds;
    CGFloat shortest = MIN(rect.size.width, rect.size.height);
    CGFloat radius = MIN(self.glassCornerRadius, shortest * 0.5);
    BOOL circle = radius >= shortest * 0.5 - 1.5;
    (void)circle;
    NSString *curve = kCACornerCurveContinuous;
    // 0.8.160: take radius + curve from the view that really clips this glass (module container), otherwise the edge line falls outside the clip at the round ends
    for (UIView *a = self.superview; a; a = a.superview) {
        if (a.layer.masksToBounds && a.layer.cornerRadius > 1.0 &&
            fabs(a.bounds.size.width - rect.size.width) < 4.0 && fabs(a.bounds.size.height - rect.size.height) < 4.0) {
            radius = MIN(a.layer.cornerRadius, shortest * 0.5);
            curve = a.layer.cornerCurve ?: kCACornerCurveContinuous;
            // 0.8.160: the container of a 2x2 module has its own (outer) radius; the glass edge uses the 2x2 radius
            if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"] && fabs(a.bounds.size.width - a.bounds.size.height) <= 3.0 && shortest > 120.0 && shortest < 190.0) radius = MIN(PACC2x2Radius(), shortest * 0.5);
            break;
        }
        if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
    }
    {   // 0.8.160bj: diagnostic: a glass edge that is cut off usually means the glass is not the same size as the module container that clips it
        static int sSpecLog = 0;
        if (sSpecLog < 40) {
            Class ccv = NSClassFromString(@"CCUIContentModuleContainerView");
            UIView *ct = self.superview;
            while (ct && ccv && ![ct isKindOfClass:ccv]) ct = ct.superview;
            if (ct) {
                CGRect cr = [self convertRect:self.bounds toView:ct];
                BOOL bad = fabs(cr.size.width - ct.bounds.size.width) > 2.0 || fabs(cr.size.height - ct.bounds.size.height) > 2.0 ||
                           fabs(cr.origin.x) > 1.5 || fabs(cr.origin.y) > 1.5 || ct.layer.masksToBounds == NO;
                if (bad) {
                    sSpecLog++;
                    PACCSizeLog([NSString stringWithFormat:@"spec mismatch: glass in container %@ vs container %@ (frame %@) clip %d r %.1f mode %d",
                                 NSStringFromCGRect(cr), NSStringFromCGRect(ct.bounds), NSStringFromCGRect(ct.frame), (int)ct.layer.masksToBounds, ct.layer.cornerRadius, mode]);
                }
            }
        }
    }
    {   // 0.8.160bo: the black edge line next to a slider was invisible: something of the slider's module draws over its neighbour's edge. Neighbours of a slider are lifted above it (not while a module is expanded)
        static int sZLog = 0;
        Class ccv = NSClassFromString(@"CCUIContentModuleContainerView");
        UIView *ct = self.superview;
        while (ct && ccv && ![ct isKindOfClass:ccv]) ct = ct.superview;
        if (ct) {
            BOOL isSlider = NO;
            NSMutableArray<UIView *> *sq = [NSMutableArray arrayWithArray:ct.subviews];
            NSUInteger sn = 0;
            while (sq.count && sn++ < 60) {
                UIView *sv = sq.firstObject; [sq removeObjectAtIndex:0];
                if ([NSStringFromClass(sv.class) containsString:@"SliderView"]) { isSlider = YES; break; }
                [sq addObjectsFromArray:sv.subviews];
            }
            ct.layer.zPosition = (!isSlider && !gCCAModuleExpanded) ? 1.0 : 0.0;
            if (sZLog < 12 && isSlider) { sZLog++; PACCSizeLog([NSString stringWithFormat:@"slider container frame %@ bounds %@ clip %d", NSStringFromCGRect(ct.frame), NSStringFromCGRect(ct.bounds), (int)ct.layer.masksToBounds]); }
        }
    }
    {   // 0.8.160bu: diagnostic: the black edge line of the modules next to a slider sits a few pt off the glass edge: log geometry of small modules (twice each: early and settled)
        static int sGeoLog = 0;
        static NSMapTable *seen = nil;
        if (!seen) seen = [NSMapTable weakToStrongObjectsMapTable];
        Class ccv2 = NSClassFromString(@"CCUIContentModuleContainerView");
        UIView *ct2 = self.superview;
        while (ct2 && ccv2 && ![ct2 isKindOfClass:ccv2]) ct2 = ct2.superview;
        CGFloat cw = ct2 ? ct2.bounds.size.width : 0, ch = ct2 ? ct2.bounds.size.height : 0;
        if (ct2 && ct2.window && sGeoLog < 30 && ((cw < 80 && ch < 80) || (cw > 160 && cw < 170 && ch < 80))) {
            double t = CACurrentMediaTime();
            NSNumber *first = [seen objectForKey:self];
            if (!first || (first.doubleValue > 0 && t - first.doubleValue > 2.0)) {
                [seen setObject:@(first ? -1.0 : t) forKey:self];
                sGeoLog++;
                CALayer *pc = ct2.layer.presentationLayer;
                CALayer *pg = self.layer.presentationLayer;
                CGRect gf = [self convertRect:self.bounds toView:ct2];
                PACCSizeLog([NSString stringWithFormat:@"edge geo ct %@ glass-in-ct %@ glassBounds %@ pos %@ anchor %@ rect %@ radius %.1f | ct anims %@ pres sx %.3f sy %.3f ty %.2f tx %.2f | glass anims %@ pres sx %.3f sy %.3f | dark %@ spec %@",
                             NSStringFromCGRect(ct2.frame), NSStringFromCGRect(gf), NSStringFromCGRect(self.layer.bounds), NSStringFromCGPoint(self.layer.position), NSStringFromCGPoint(self.layer.anchorPoint), NSStringFromCGRect(rect), radius,
                             ct2.layer.animationKeys, pc ? pc.transform.m11 : 0, pc ? pc.transform.m22 : 0, pc ? pc.transform.m42 : 0, pc ? pc.transform.m41 : 0,
                             self.layer.animationKeys, pg ? pg.transform.m11 : 0, pg ? pg.transform.m22 : 0,
                             _darkLayer ? NSStringFromCGRect(_darkLayer.frame) : @"-", _specLayer ? NSStringFromCGRect(_specLayer.frame) : @"-"]);
            }
        }
    }
    if (_suppressed) {
        _specLayer.hidden = _darkLayer.hidden = _fresnelLayer.hidden = YES;
        _edgeLayer.hidden = YES; _glowLayer.hidden = YES;
        return;
    }

    if (mode == 0 || !PACCLIQShouldGlass()) {
        _specLayer.hidden = _darkLayer.hidden = _fresnelLayer.hidden = YES;
        _edgeLayer.hidden = YES; _glowLayer.hidden = YES;
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (mode == 1) {
        _specLayer.hidden = _darkLayer.hidden = _fresnelLayer.hidden = YES; _glowLayer.hidden = YES;
        if (!_edgeLayer) { _edgeLayer = [CAShapeLayer layer]; [self.layer addSublayer:_edgeLayer]; }
        _edgeLayer.hidden = NO;
        _edgeLayer.frame = rect;
        _edgeLayer.cornerRadius = radius;
        _edgeLayer.cornerCurve = curve;
        CGFloat sc = self.window.screen.scale ?: UIScreen.mainScreen.scale;
        _edgeLayer.borderWidth = 1.0 / MAX(sc, 1.0);
        _edgeLayer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.42].CGColor;
        [CATransaction commit];
        return;
    }
    _edgeLayer.hidden = YES;

    CGFloat maxAlpha = MAX(0.0, MIN(1.0, PACCLIQNumPref(@"ControlCenter.SpecularOpacity", 0.85)));
    CGFloat fres = MAX(0.0, MIN(1.0, PACCLIQNumPref(@"Renderer.FresnelGlareStrength", 0.5)));
    CGFloat glare = MIN(1.0, fres * 0.50 * maxAlpha * (PACCLIQSpecularIOS27() ? 1.0 : 1.0));   // 0.8.160: iOS 27 mode: thin band only, so full strength is visible without fogging
    id clear = (id)UIColor.clearColor.CGColor;
    const CGFloat edgeW = 1.0, specW = 0.85, inset = 1.0;

    if (!_fresnelLayer) {
        _fresnelLayer = [CAGradientLayer layer];
        _fresnelLayer.locations = @[@0.0, @0.05, @0.13, @0.25, @0.40, @0.60, @0.75, @0.87, @0.95, @1.0];
        [self.layer insertSublayer:_fresnelLayer atIndex:0];
    }
    if (!_darkLayer) {
        _darkLayer = [CAGradientLayer layer];
        _darkLayer.locations = @[@0.0, @0.15, @0.30, @0.70, @0.85, @1.0];
        _darkMask = [CAShapeLayer layer];
        _darkMask.backgroundColor = UIColor.clearColor.CGColor;
        _darkMask.borderColor = UIColor.whiteColor.CGColor;
        _darkMask.borderWidth = edgeW;
        _darkLayer.mask = _darkMask;
        [self.layer addSublayer:_darkLayer];
    }
    if (!_specLayer) {
        _specLayer = [CAGradientLayer layer];
        _specLayer.locations = @[@0.0, @0.10, @0.24, @0.76, @0.90, @1.0];
        _specMask = [CAShapeLayer layer];
        _specMask.backgroundColor = UIColor.clearColor.CGColor;
        _specMask.borderColor = UIColor.whiteColor.CGColor;
        _specMask.borderWidth = specW;
        _specLayer.mask = _specMask;
        [self.layer addSublayer:_specLayer];
    }
    // 0.8.160: sliders have an opaque fill that covers the glass edge: draw the dark line / specular on a transparent overlay ABOVE the slider content
    {
        UIView *hostV = self.superview;
        BOOL onTop = NO;
        if (hostV) {
            NSMutableArray<UIView *> *sq = [NSMutableArray arrayWithArray:hostV.subviews];
            NSUInteger sn = 0;
            while (sq.count && sn++ < 40) {
                UIView *sv = sq.firstObject; [sq removeObjectAtIndex:0];
                if (sv == self || sv == _edgeOverlay) continue;
                if ([NSStringFromClass(sv.class) containsString:@"SliderView"]) { onTop = YES; break; }
                [sq addObjectsFromArray:sv.subviews];
            }
        }
        CALayer *parent = self.layer;   // the dark line / specular stay on the glass (below the slider content): nothing inside the slider is drawn over
        if (_edgeOverlay) { [_edgeOverlay removeFromSuperview]; _edgeOverlay = nil; }
        if (onTop && fabs(hostV.bounds.size.width - rect.size.width) < 6.0 && fabs(hostV.bounds.size.height - rect.size.height) < 6.0) {
            // only the OUTSIDE: whatever the white fill pokes out past the module outline is cut off
            hostV.layer.masksToBounds = YES;
            hostV.layer.cornerRadius = radius;
            hostV.layer.cornerCurve = curve;
        }
        if (_fresnelLayer.superlayer != parent) [parent insertSublayer:_fresnelLayer atIndex:0];
        if (_darkLayer.superlayer != parent) [parent addSublayer:_darkLayer];
        if (_specLayer.superlayer != parent) [parent addSublayer:_specLayer];
        [parent insertSublayer:_darkLayer below:_specLayer];
    }

    BOOL ios27 = PACCLIQSpecularIOS27();
    // 0.8.160: wide modules (2x1, 4x1 pills) carry the edge line at the left/right ends, not on top/bottom
    BOOL wide = rect.size.width > rect.size.height * 1.3;
    if (_appliedMode != 2 || _appliedWide != wide || _appliedIOS27 != ios27 || fabs(_appliedOpacity - maxAlpha) > 0.001 || fabs(_appliedFresnel - fres) > 0.001) {
        _appliedIOS27 = ios27; _appliedWide = wide;
        _fresnelLayer.colors = @[
            (id)[UIColor colorWithWhite:1 alpha:glare].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.55].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.22].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.06].CGColor,
            clear, clear,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.06].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.22].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare * 0.55].CGColor,
            (id)[UIColor colorWithWhite:1 alpha:glare].CGColor];
        _darkLayer.colors = @[
            (id)[UIColor colorWithWhite:0 alpha:0.36].CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.42].CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.48].CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.48].CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.42].CGColor,
            (id)[UIColor colorWithWhite:0 alpha:0.38].CGColor];
        // 0.8.160: iOS 27 glow: only a thin band (~12%) just inside the top/bottom edge, so the module body stays glass, not white
        _fresnelLayer.locations = ios27 ? @[@0.0, @0.02, @0.045, @0.08, @0.12, @0.88, @0.92, @0.955, @0.98, @1.0] : @[@0.0, @0.05, @0.13, @0.25, @0.40, @0.60, @0.75, @0.87, @0.95, @1.0];
        if (ios27) {
            // 0.8.160: the ends stay clearly visible (was 0.12), so the line follows the corner curve instead of stopping where the curve starts
            static const CGFloat stops[12] = {0.10, 0.28, 0.55, 0.80, 0.93, 0.95, 0.95, 0.93, 0.80, 0.55, 0.28, 0.10};   // 0.8.160bk: the left / right ends (the vertical sides of a module) were 0.12 = almost no line on the sides, e.g. the right edge next to a slider
            NSMutableArray *cols = [NSMutableArray array], *locs = [NSMutableArray array];
            for (int k = 0; k < 12; k++) {
                [cols addObject:(id)[UIColor colorWithWhite:1 alpha:stops[k] * maxAlpha].CGColor];
                [locs addObject:@(k / 11.0)];
            }
            _specLayer.colors = cols;
            _specLayer.locations = locs;
            // 0.8.160: the top/bottom gradient follows the specular: same left-to-right strength (bright in the middle, fading to the ends)
            if (!_fresnelMask) {
                _fresnelMask = [CAGradientLayer layer];
                _fresnelMask.startPoint = CGPointMake(0.0, 0.5);
                _fresnelMask.endPoint = CGPointMake(1.0, 0.5);
            }
            NSMutableArray *mcols = [NSMutableArray array];
            for (int k = 0; k < 12; k++) [mcols addObject:(id)[UIColor colorWithWhite:0 alpha:stops[k] / 0.95].CGColor];
            _fresnelMask.colors = mcols;
            _fresnelMask.locations = locs;
        } else {
            _specLayer.locations = @[@0.0, @0.10, @0.24, @0.76, @0.90, @1.0];
            _specLayer.colors = @[
                (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.50].CGColor,
                (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.26].CGColor,
                clear, clear,
                (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.26].CGColor,
                (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.50].CGColor];
        }
        {   // every module: dark edge line on the left/right sides
            _darkLayer.locations = @[@0.0, @0.16, @0.34, @0.66, @0.84, @1.0];
            _darkLayer.colors = @[
                (id)[UIColor colorWithWhite:0 alpha:0.85].CGColor,
                (id)[UIColor colorWithWhite:0 alpha:0.62].CGColor,
                (id)[UIColor colorWithWhite:0 alpha:0.22].CGColor,
                (id)[UIColor colorWithWhite:0 alpha:0.22].CGColor,
                (id)[UIColor colorWithWhite:0 alpha:0.62].CGColor,
                (id)[UIColor colorWithWhite:0 alpha:0.85].CGColor];
        }
        _appliedMode = 2; _appliedOpacity = maxAlpha; _appliedFresnel = fres;
    }
    CGRect sr = CGRectInset(rect, inset, inset);
    if (sr.size.width <= 0 || sr.size.height <= 0) sr = rect;
    CGFloat srad = MAX(0.0, radius - inset);
    // 0.8.160: the white edge gradient (fresnel glare) belongs to specular 27 only (thin band); specular 26 has none
    _fresnelLayer.hidden = (fres <= 0.001) || !ios27;
    _fresnelLayer.frame = rect; _fresnelLayer.cornerRadius = radius; _fresnelLayer.cornerCurve = curve; _fresnelLayer.masksToBounds = YES;
    if (ios27 && _fresnelMask) {
        _fresnelMask.frame = CGRectMake(0, 0, rect.size.width, rect.size.height);
        if (_fresnelLayer.mask != _fresnelMask) _fresnelLayer.mask = _fresnelMask;
    } else if (_fresnelLayer.mask) {
        _fresnelLayer.mask = nil;
    }
    _darkLayer.hidden = NO;
    // exactly on the glass edge (an inset left a lighter sliver of glass outside the dark line = a second line)
    {   // 0.8.160cf: the black outline is made BIGGER (not thicker): same 1 pt line, but the whole outline sits 1 pt further out, so it is no longer cut / lost at the left and right extremes of round modules
        const CGFloat ex = 1.0;
        _darkLayer.frame = CGRectInset(rect, -ex, -ex);
        _darkMask.frame = _darkLayer.bounds;
        _darkMask.cornerRadius = radius + ex; _darkMask.cornerCurve = curve;
        if (_darkExtra) { [_darkExtra removeFromSuperlayer]; _darkExtra = nil; _darkExtraGrad = nil; }
    }
    _specLayer.hidden = NO;
    _specLayer.frame = sr;
    _specMask.frame = CGRectMake(0, 0, sr.size.width, sr.size.height);
    _specMask.cornerRadius = srad; _specMask.cornerCurve = curve;
    {   // soft white glow just inside the edge: a blurred shadow of the area OUTSIDE the outline, clipped to the inside, so it fades smoothly (no concentric steps)
        if (!_glowLayer) {
            _glowLayer = [CALayer layer];
            _glowMask = [CAShapeLayer layer];
            _glowMask.fillColor = UIColor.blackColor.CGColor;
            _glowLayer.mask = _glowMask;
            CAShapeLayer *ring = [CAShapeLayer layer];
            ring.fillColor = UIColor.whiteColor.CGColor;
            ring.fillRule = kCAFillRuleEvenOdd;
            ring.shadowColor = UIColor.whiteColor.CGColor;
            ring.shadowOpacity = 0.32f;
            ring.shadowRadius = 4.0;
            ring.shadowOffset = CGSizeZero;
            [_glowLayer addSublayer:ring];
            [self.layer addSublayer:_glowLayer];
        }
        if (_glowLayer.superlayer != self.layer) [self.layer addSublayer:_glowLayer];
        _glowLayer.hidden = NO;
        _glowLayer.hidden = YES; _glowLayer.opacity = 0.0f;   // 0.8.160: replaced by the fresnel glare (same as liquidass-27 LGSpecularHighlightView)
        _glowLayer.frame = rect;
        CGRect gb = CGRectMake(0, 0, rect.size.width, rect.size.height);
        UIBezierPath *outline = [UIBezierPath bezierPathWithRoundedRect:gb cornerRadius:radius];
        _glowMask.frame = gb;
        _glowMask.path = outline.CGPath;
        UIBezierPath *ringPath = [UIBezierPath bezierPathWithRect:CGRectInset(gb, -30.0, -30.0)];
        [ringPath appendPath:outline];
        CAShapeLayer *ring = (CAShapeLayer *)_glowLayer.sublayers.firstObject;
        ring.frame = gb;
        ring.path = ringPath.CGPath;
        ring.shadowPath = ringPath.CGPath;
    }
    CGFloat dx = ios27 ? 0.0 : cos(-3.0 * M_PI / 4.0) * 0.25;
    _darkLayer.startPoint = CGPointMake(0.5 + dx, 0.0); _darkLayer.endPoint = CGPointMake(0.5 - dx, 1.0);
    _fresnelLayer.startPoint = CGPointMake(0.5 + dx * 0.4, 0.0); _fresnelLayer.endPoint = CGPointMake(0.5 - dx * 0.4, 1.0);
    if (ios27) { _specLayer.startPoint = CGPointMake(0.0, 0.5); _specLayer.endPoint = CGPointMake(1.0, 0.5); }   // 0.8.160: no glow on the specular (fresnel off in iOS 27 mode)
    else { _specLayer.startPoint = CGPointMake(0.5 + dx, 0.0); _specLayer.endPoint = CGPointMake(0.5 - dx, 1.0); }
    _darkLayer.startPoint = CGPointMake(0.0, 0.5); _darkLayer.endPoint = CGPointMake(1.0, 0.5);
    [CATransaction commit];
}

// 0.8.160: while the module is stretched by a paging swipe the edge lines (sublayers) would scale with the module transform but the glass (filter) does not: hide them until it settles
- (void)pacSuppressFor:(NSTimeInterval)dur {
    _suppressed = YES;
    NSUInteger tok = ++_supTok;
    _specLayer.hidden = _darkLayer.hidden = _fresnelLayer.hidden = YES;
    _edgeLayer.hidden = YES; _glowLayer.hidden = YES;
    __weak PACCLIQGlassView *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dur * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PACCLIQGlassView *g = ws;
        if (!g || g->_supTok != tok) return;
        g->_suppressed = NO;
        [g updateSpecularLayers];
        for (CALayer *l in @[g->_specLayer ?: (id)NSNull.null, g->_darkLayer ?: (id)NSNull.null, g->_fresnelLayer ?: (id)NSNull.null]) {
            if (![l isKindOfClass:CALayer.class] || l.hidden) continue;
            CABasicAnimation *fa = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fa.fromValue = @0.0; fa.toValue = @(l.opacity); fa.duration = 0.18;
            [l addAnimation:fa forKey:@"pac.edgefade"];
        }
    });
}

- (void)forceReapply {
    self.layer.filters = nil;
    _appliedType = nil;
    _appliedScale = 0;
    [self applyGlassFilter];
    _appliedMode = -1;
    [self updateSpecularLayers];
}

@end

static void PACCLIQRestoreBlur(UIView *mediaPlayer) {
    if (!mediaPlayer) return;
    @try {
        UIView *blur = [mediaPlayer valueForKey:@"blurView"];
        if ([blur isKindOfClass:UIView.class]) blur.hidden = NO;
    } @catch (...) {}
}

static BOOL PACCLIQHostHasLG(UIView *host) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:host.subviews];
    NSUInteger seen = 0;
    while (q.count && seen++ < 40) {
        UIView *v = q.firstObject;
        [q removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) isEqualToString:@"LGLiveBackdropView"] && !v.hidden && v.alpha > 0.01) return YES;
        [q addObjectsFromArray:v.subviews];
    }
    return NO;
}

static BOOL PACCLIQModuleHasLG(UIView *host) {
    if (PACCLIQHostHasLG(host)) return YES;
    UIView *module = nil;
    int up = 0;
    for (UIView *p = host.superview; p && up < 16; p = p.superview, up++) {
        if ([NSStringFromClass(p.class) isEqualToString:@"CCUIContentModuleContainerView"]) { module = p; break; }
    }
    if (!module) return NO;
    CGFloat mw = module.bounds.size.width;
    NSMutableArray *queue = [NSMutableArray arrayWithObject:module];
    NSUInteger seen = 0;
    while (queue.count && seen++ < 160) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0];
        if (v == host) continue;
        if ([NSStringFromClass(v.class) isEqualToString:@"LGLiveBackdropView"] && !v.hidden && v.alpha > 0.01 && v.bounds.size.width >= mw * 0.5) return YES;
        [queue addObjectsFromArray:v.subviews];
    }
    return NO;
}

static BOOL sPACCLIQForceOwn = NO;

static PACCLIQGlassView *PACCLIQInstallGlass(UIView *host, CGFloat radius) {
    if (!host) return nil;
    if (!sPACCLIQForceOwn && PACCLIQShouldGlass() && PACCLIQModuleHasLG(host)) {
        UIView *own = [host viewWithTag:kPACCLIQGlassTag];
        if (own) { own.layer.filters = nil; [own removeFromSuperview]; }
        return nil;
    }

    PACCLIQGlassView *glass = (PACCLIQGlassView *)[host viewWithTag:kPACCLIQGlassTag];

    if (!PACCLIQShouldGlass()) {
        if (glass) {
            glass.layer.filters = nil;
            glass.hidden = YES;
        }
        return nil;
    }

    if (!glass) {
        glass = [[PACCLIQGlassView alloc] initWithFrame:host.bounds cornerRadius:radius];
        glass.tag = kPACCLIQGlassTag;
        glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host insertSubview:glass atIndex:0];
    }
    glass.hidden = NO;
    {
        CGRect gb = PACCFreeGlassBounds(host);
        if (!CGRectEqualToRect(glass.frame, gb)) { glass.autoresizingMask = UIViewAutoresizingNone; glass.frame = gb; }
        else if (CGRectEqualToRect(gb, host.bounds)) glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    glass.glassCornerRadius = radius;
    if (![glass filterIsLive]) [glass forceReapply];
    [host sendSubviewToBack:glass];
    {
        static const char kRetryKey = 0;
        int tries = [objc_getAssociatedObject(host, &kRetryKey) intValue];
        if (tries < 3) {
            objc_setAssociatedObject(host, &kRetryKey, @(tries + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UIView *wh = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIView *h = wh;
                if (h.window) [h setNeedsLayout];
            });
        }
    }
    return glass;
}

void PACCLIQSetFixedBlur(UIView *host, CGFloat blur) {
    PACCLIQGlassView *glass = (PACCLIQGlassView *)[host viewWithTag:kPACCLIQGlassTag];
    if (![glass isKindOfClass:PACCLIQGlassView.class]) return;
    if (fabs(glass.blurOverride - blur) < 0.001) return;
    glass.blurOverride = blur;
    [glass forceReapply];
}

void PACCLIQSpecularFade(UIView *host, BOOL hidden, CFTimeInterval dur, CFTimeInterval delay) {
    PACCLIQGlassView *glass = (PACCLIQGlassView *)[host viewWithTag:kPACCLIQGlassTag];
    if (![glass isKindOfClass:PACCLIQGlassView.class]) return;
    [glass setSpecularHidden:hidden fadeDuration:dur delay:delay];
}

BOOL PACCLIQViewHasLG(UIView *host) {
    return host && PACCLIQShouldGlass() && PACCLIQModuleHasLG(host);
}

// the opened Connectivity (PACBigConn, tag 190200) has no panel background: no glass on any host above it
extern BOOL PACCHostInBigConnModule(UIView *host);
static BOOL PACCLIQHostHasExpandedConn(UIView *host) {
    if (PACCHostInBigConnModule(host)) {
        for (UIView *sv in [host.subviews copy]) if ([sv isKindOfClass:PACCLIQGlassView.class]) { sv.layer.filters = nil; [sv removeFromSuperview]; }
        return YES;
    }
    // only within the module that holds the visible opened Connectivity: stop at the module container (walking further up matched every module)
    int up = 0;
    for (UIView *a = host; a && up < 14; a = a.superview, up++) {
        UIView *m = [a viewWithTag:190200];
        if (m && !m.hidden && m.window) {
            for (UIView *sv in [a.subviews copy]) if ([sv isKindOfClass:PACCLIQGlassView.class]) { sv.layer.filters = nil; [sv removeFromSuperview]; }
            return YES;
        }
        if ([NSStringFromClass(a.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
    }
    return NO;
}

BOOL PACCLIQApplyGlassOwn(UIView *host, CGFloat radius) {
    if (!host) return NO;
    if (PACCLIQHostHasExpandedConn(host)) return NO;
    sPACCLIQForceOwn = YES;
    PACCLIQGlassView *glass = PACCLIQInstallGlass(host, radius);
    sPACCLIQForceOwn = NO;
    return glass && [glass filterIsLive];
}

BOOL PACCLIQApplyGlass(UIView *host, CGFloat radius) {
    if (!host) return NO;
    if (PACCLIQHostHasExpandedConn(host)) return NO;
    PACCLIQGlassView *glass = PACCLIQInstallGlass(host, radius);
    if (!glass && PACCLIQShouldGlass() && PACCLIQModuleHasLG(host)) return YES;
    return glass && [glass filterIsLive];
}

static void PACCLIQRemoveAllGlass(void) {
    UIViewController *overlay =
        OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!overlay) return;

    NSMutableArray<UIView *> *all = [NSMutableArray arrayWithObject:overlay.view];
    while (all.count) {
        UIView *v = all.firstObject;
        [all removeObjectAtIndex:0];
        PACCLIQGlassView *g = (PACCLIQGlassView *)[v viewWithTag:kPACCLIQGlassTag];
        if (g) {
            g.layer.filters = nil;
            [g removeFromSuperview];
        }
        [all addObjectsFromArray:v.subviews];
    }

    PACCLIQRestoreBlur([overlay.view viewWithTag:kMediaPlayerTag]);
    sPACCLIQActiveFilterType = nil;
}

%hook CCAMediaPlayerView
- (void)layoutSubviews {
    %orig;

    if (!PACCLIQShouldGlass()) {
        PACCLIQRestoreBlur(self);
        PACCLIQGlassView *stale = (PACCLIQGlassView *)[self viewWithTag:kPACCLIQGlassTag];
        if (stale) {
            stale.layer.filters = nil;
            [stale removeFromSuperview];
        }
        return;
    }

    PACCLIQGlassView *glass = PACCLIQInstallGlass(self, self.layer.cornerRadius);
    {   // 0.8.160 diagnostics: expanded Music glass shape (uneven corners) and flicker on play; logged only when something changes
        static NSString *lastSig;
        NSMutableString *ch = [NSMutableString string];
        int lv = 0;
        for (UIView *a = (UIView *)self; a && lv < 6; a = a.superview, lv++) {
            [ch appendFormat:@" | %@ %.0fx%.0f r%.1f m%d t%d", NSStringFromClass(a.class), a.bounds.size.width, a.bounds.size.height,
                a.layer.cornerRadius, a.layer.masksToBounds, (int)a.transform.a];
        }
        NSString *sig = [NSString stringWithFormat:@"%@ glass=%d ownR=%.1f live=%d lg=%d", ch, glass != nil,
            glass ? glass.glassCornerRadius : -1.0, glass ? (int)[glass filterIsLive] : -1, (int)PACCLIQModuleHasLG(self)];
        if (![sig isEqualToString:lastSig]) {
            lastSig = sig;
            PACCLIQLog("mediaplayer layout%s", sig.UTF8String);
        }
    }
    if (!glass) {
        if (PACCLIQModuleHasLG(self)) {
            @try { UIView *blur = [self valueForKey:@"blurView"]; if ([blur isKindOfClass:UIView.class]) blur.hidden = YES; } @catch (...) {}
        }
        return;
    }
    if ([glass filterIsLive]) {
        @try {
            UIView *blur = [self valueForKey:@"blurView"];
            if ([blur isKindOfClass:UIView.class]) blur.hidden = YES;
        } @catch (...) {}
    }
}
%end

static void PACCLIQReapplyAll(void) {
    UIViewController *overlay =
        OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    if (!overlay) return;

    UIView *mediaPlayer = [overlay.view viewWithTag:kMediaPlayerTag];
    if (!mediaPlayer) return;

    PACCLIQGlassView *glass = (PACCLIQGlassView *)[mediaPlayer viewWithTag:kPACCLIQGlassTag];
    if (glass) [glass forceReapply];

    [mediaPlayer setNeedsLayout];
}

static void PACCLIQScheduleReapply(void) {
    for (NSNumber *delay in @[ @1.5, @3.0, @5.0, @8.0, @12.0 ]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (PACCLIQProbeLiquidass()) {
                PACCLIQReapplyAll();
            } else {
                PACCLIQRemoveAllGlass();
            }
        });
    }
}

static void PACCLIQPrefsReloadCallback(CFNotificationCenterRef center,
                                       void *observer,
                                       CFStringRef name,
                                       const void *object,
                                       CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!PACCLIQProbeLiquidass()) {
            PACCLIQRemoveAllGlass();
            return;
        }
        PACCLIQReapplyAll();
    });
}

%ctor {
    @autoreleasepool {
        PACCLIQLog("PACCLIQ loaded");

        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            PACCLIQPrefsReloadCallback,
            (__bridge CFStringRef)kPACCLIQReloadNote,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce);

        PACCLIQScheduleReapply();
    }
}

BOOL PACCLIQStyleRim(CAGradientLayer *g) {
    if (!g || !PACCLIQShouldGlass()) return NO;
    int mode = PACCLIQSpecularMode();
    g.hidden = (mode == 0);
    if (mode == 0) return YES;
    CGFloat maxAlpha = MAX(0.0, MIN(1.0, PACCLIQNumPref(@"ControlCenter.SpecularOpacity", 0.85)));
    id clear = (id)UIColor.clearColor.CGColor;
    if (mode == 1) {
        id c = (id)[UIColor colorWithWhite:1.0 alpha:0.42].CGColor;
        g.colors = @[c, c]; g.locations = @[@0.0, @1.0];
        g.startPoint = CGPointMake(0.5, 0.0); g.endPoint = CGPointMake(0.5, 1.0);
        return YES;
    }
    if (PACCLIQSpecularIOS27()) {
        static const CGFloat stops[12] = {0.10, 0.28, 0.55, 0.80, 0.93, 0.95, 0.95, 0.93, 0.80, 0.55, 0.28, 0.10};
        NSMutableArray *cols = [NSMutableArray array], *locs = [NSMutableArray array];
        for (int k = 0; k < 12; k++) {
            [cols addObject:(id)[UIColor colorWithWhite:1 alpha:stops[k] * maxAlpha].CGColor];
            [locs addObject:@(k / 11.0)];
        }
        g.colors = cols; g.locations = locs;
        g.startPoint = CGPointMake(0.0, 0.5); g.endPoint = CGPointMake(1.0, 0.5);
    } else {
        CGFloat dx = cos(-3.0 * M_PI / 4.0) * 0.25;
        g.colors = @[(id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.9].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.4].CGColor,
                     clear, clear,
                     (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.4].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:maxAlpha * 0.9].CGColor];
        g.locations = @[@0.0, @0.10, @0.24, @0.76, @0.90, @1.0];
        g.startPoint = CGPointMake(0.5 + dx, 0.0); g.endPoint = CGPointMake(0.5 - dx, 1.0);
    }
    return YES;
}


BOOL PACCLIQStyleDarkEdge(CAGradientLayer *g) {
    if (!g || !PACCLIQShouldGlass()) return NO;
    int mode = PACCLIQSpecularMode();
    g.hidden = (mode != 2);
    if (mode != 2) return YES;
    g.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.52].CGColor,
                 (id)[UIColor colorWithWhite:0 alpha:0.44].CGColor,
                 (id)[UIColor colorWithWhite:0 alpha:0.22].CGColor,
                 (id)[UIColor colorWithWhite:0 alpha:0.22].CGColor,
                 (id)[UIColor colorWithWhite:0 alpha:0.44].CGColor,
                 (id)[UIColor colorWithWhite:0 alpha:0.52].CGColor];
    g.locations = @[@0.0, @0.12, @0.30, @0.70, @0.88, @1.0];
    g.startPoint = CGPointMake(0.0, 0.5); g.endPoint = CGPointMake(1.0, 0.5);
    return YES;
}

void PACCLIQSuppressEdgesIn(UIView *root, NSTimeInterval dur) {
    if (!root) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger seen = 0;
    while (q.count && seen++ < 300) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if ([v isKindOfClass:PACCLIQGlassView.class]) { [(PACCLIQGlassView *)v pacSuppressFor:dur]; }
        [q addObjectsFromArray:v.subviews];
    }
}
