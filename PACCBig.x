
#import "PACC.h"
#import <CFNetwork/CFNetwork.h>
#import <notify.h>
#import <dlfcn.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <time.h>
#include <dlfcn.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#include <stdio.h>

static const NSInteger kPACBigTag = 182100;
static NSString * const kPACBigMaskName = @"pac.big";

#pragma mark - small helpers

static id PACBigKV(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try { return [obj valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}

static void PACBigCollect(UIView *root, Class cls, int depth, NSMutableArray *out) {
    for (UIView *s in root.subviews) {
        if (s.tag == kPACBigTag) continue;
        if ([s isKindOfClass:cls]) [out addObject:s];
        if (depth < 10) PACBigCollect(s, cls, depth + 1, out);
    }
}

int PACCBigKind(NSString *mid) {
    NSString *l = mid.lowercaseString;
    if (!l.length) return 0;
    if ([l hasPrefix:@"pacc.toggle."]) return 3;
    if ([l containsString:@"connectivity"]) return 1;
    if ([l containsString:@"nowplaying"] || [l containsString:@"mediacontrols"]) return 2;
    return 0;
}

BOOL PACCBigSizeAllowed(NSString *mid, NSUInteger w, NSUInteger h) {
    int k = PACCBigKind(mid);
    if (k == 1) return (w == 2 && h == 2) || (w == 4 && (h == 4 || h == 7 || h == 8));
    if (k == 2) return (w == 2 && h == 2) || (w == 4 && (h == 1 || h == 2 || h == 4 || h == 7 || h == 8));   // 2x2 stays selectable: it is the ORIGINAL module (0.8.160bc)
    if (k == 3) return (w == 1 && h == 1) || (w == 2 && h == 1);
    return NO;
}

void PACCBigSnapSize(NSString *mid, NSInteger wantW, NSInteger wantH, NSUInteger *outW, NSUInteger *outH) {
    NSUInteger cands[][2] = { {1, 1}, {2, 1}, {2, 2}, {4, 1}, {4, 2}, {4, 4}, {4, 6}, {4, 7}, {4, 8} };
    NSInteger best = NSIntegerMax;
    NSUInteger bw = 2, bh = 2;
    for (size_t i = 0; i < sizeof(cands) / sizeof(cands[0]); i++) {
        if (!PACCBigSizeAllowed(mid, cands[i][0], cands[i][1])) continue;
        NSInteger d = labs((long)((NSInteger)cands[i][0] - wantW)) * 2 + labs((long)((NSInteger)cands[i][1] - wantH));
        if (d < best) { best = d; bw = cands[i][0]; bh = cands[i][1]; }
    }
    *outW = bw; *outH = bh;
}

#pragma mark - MediaRemote and volume

typedef void (*PACBigInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef Boolean (*PACBigSendFn)(int, CFDictionaryRef);

static void *PACBigMR(void) {
    static void *h; static dispatch_once_t once;
    dispatch_once(&once, ^{ h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY); });
    return h;
}

static void PACBigSend(int cmd, NSDictionary *opts) {
    void *h = PACBigMR();
    PACBigSendFn fn = h ? (PACBigSendFn)dlsym(h, "MRMediaRemoteSendCommand") : NULL;
    if (fn) fn(cmd, (__bridge CFDictionaryRef)opts);
}

static id PACBigAVSys(void) {
    Class c = NSClassFromString(@"AVSystemController");
    SEL s = NSSelectorFromString(@"sharedAVSystemController");
    return (c && [c respondsToSelector:s]) ? ((id (*)(id, SEL))objc_msgSend)(c, s) : nil;
}

static float PACBigGetVolume(void) {
    Class mc = NSClassFromString(@"SBMediaController");
    SEL sh = NSSelectorFromString(@"sharedInstance");
    id m = (mc && [mc respondsToSelector:sh]) ? ((id (*)(id, SEL))objc_msgSend)(mc, sh) : nil;
    SEL g = NSSelectorFromString(@"volume");
    if (m && [m respondsToSelector:g]) return MAX(0.f, MIN(1.f, ((float (*)(id, SEL))objc_msgSend)(m, g)));
    id av = PACBigAVSys();
    SEL g2 = NSSelectorFromString(@"getVolume:forCategory:");
    if (av && [av respondsToSelector:g2]) {
        float v = 0;
        if (((BOOL (*)(id, SEL, float *, id))objc_msgSend)(av, g2, &v, @"Audio/Video")) return MAX(0.f, MIN(1.f, v));
    }
    return MAX(0.f, MIN(1.f, [[AVAudioSession sharedInstance] outputVolume]));
}

static void PACBigSetVolume(float v) {
    v = MAX(0.f, MIN(1.f, v));
    Class mc = NSClassFromString(@"SBMediaController");
    SEL sh = NSSelectorFromString(@"sharedInstance");
    id m = (mc && [mc respondsToSelector:sh]) ? ((id (*)(id, SEL))objc_msgSend)(mc, sh) : nil;
    SEL st = NSSelectorFromString(@"setVolume:");
    if (m && [m respondsToSelector:st]) { ((void (*)(id, SEL, float))objc_msgSend)(m, st, v); return; }
    id av = PACBigAVSys();
    SEL s2 = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if (av && [av respondsToSelector:s2]) ((BOOL (*)(id, SEL, float, id))objc_msgSend)(av, s2, v, @"Audio/Video");
}

static NSString *PACBigTime(double t, BOOL negative) {
    if (t < 0) t = 0;
    int s = (int)t;
    return [NSString stringWithFormat:@"%@%d:%02d", negative ? @"-" : @"", s / 60, s % 60];
}

#pragma mark - slider

@interface PACBigBar : UIControl
@property (nonatomic) CGFloat value;
@property (nonatomic, readonly) BOOL dragging;
@property (nonatomic, copy) void (^onChange)(CGFloat v, BOOL finished);
@end

@implementation PACBigBar {
    UIView *_track, *_fill;
    NSMutableArray<UIGestureRecognizer *> *_locked;
}
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _track = [UIView new];
        _track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
        _track.userInteractionEnabled = NO;
        _track.clipsToBounds = YES;
        [self addSubview:_track];
        _fill = [UIView new];
        _fill.backgroundColor = UIColor.whiteColor;
        [_track addSubview:_fill];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = 7.0;
    _track.bounds = CGRectMake(0, 0, self.bounds.size.width, h);
    _track.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    _track.layer.cornerRadius = h * 0.5;
    [self applyFill];
}
- (void)applyFill {
    CGFloat v = MAX(0, MIN(1, _value));
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    _fill.frame = CGRectMake(0, 0, _track.bounds.size.width * v, _track.bounds.size.height);
    [CATransaction commit];
}
- (void)setValue:(CGFloat)value {
    if (_dragging) return;
    _value = value;
    [self applyFill];
}
- (void)lock {
    if (_locked) return;
    _locked = [NSMutableArray array];
    for (UIView *w = self.superview; w; w = w.superview) {
        for (UIGestureRecognizer *gr in w.gestureRecognizers) {
            if (!gr.enabled) continue;
            if ([gr isKindOfClass:UIPanGestureRecognizer.class] || [gr isKindOfClass:UISwipeGestureRecognizer.class]) {
                gr.enabled = NO;
                [_locked addObject:gr];
            }
        }
    }
}
- (void)unlock {
    for (UIGestureRecognizer *gr in _locked) gr.enabled = YES;
    _locked = nil;
}
- (void)grow:(BOOL)on {
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.8
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ self->_track.transform = on ? CGAffineTransformMakeScale(1.0, 1.9) : CGAffineTransformIdentity; }
                     completion:nil];
}
- (CGFloat)valueForTouch:(UITouch *)t {
    CGFloat w = self.bounds.size.width;
    return w > 1 ? MAX(0, MIN(1, [t locationInView:self].x / w)) : 0;
}
- (BOOL)beginTrackingWithTouch:(UITouch *)t withEvent:(UIEvent *)e {
    _dragging = YES;
    [self lock];
    [self grow:YES];
    if (gHapticsEnabled) Haptic();
    _value = [self valueForTouch:t];
    [self applyFill];
    if (self.onChange) self.onChange(_value, NO);
    return YES;
}
- (BOOL)continueTrackingWithTouch:(UITouch *)t withEvent:(UIEvent *)e {
    _value = [self valueForTouch:t];
    [self applyFill];
    if (self.onChange) self.onChange(_value, NO);
    return YES;
}
- (void)finish:(BOOL)commit {
    _dragging = NO;
    [self unlock];
    [self grow:NO];
    if (commit && self.onChange) self.onChange(_value, YES);
}
- (void)endTrackingWithTouch:(UITouch *)t withEvent:(UIEvent *)e { [self finish:YES]; }
- (void)cancelTrackingWithEvent:(UIEvent *)e { [self finish:NO]; }
@end

#pragma mark - connectivity cards

@interface PACBigCard : UIControl
@property (nonatomic, copy) NSString *key;
@property (nonatomic, weak) UIControl *target;
@property (nonatomic, weak) UIView *labeled;
@property (nonatomic, strong) UIImageView *icon;
@property (nonatomic, strong) UILabel *title;
@property (nonatomic, strong) UILabel *sub;
@property (nonatomic) BOOL isOn;
@property (nonatomic) BOOL tall;
@property (nonatomic) BOOL iconOnly;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) void (^onMenu)(PACBigCard *card);
@property (nonatomic, strong) UIView *material;
@property (nonatomic, copy) NSString *subPlain;
- (void)setOn:(BOOL)on;
- (void)setSubText:(NSString *)text;
- (void)tapped;
@end

static UIColor *PACBigOnColor(NSString *key) {
    if ([key isEqualToString:@"air"]) return [UIColor colorWithRed:1.0 green:0.62 blue:0.04 alpha:1];
    if ([key isEqualToString:@"ringeroff"]) return [UIColor colorWithRed:1.0 green:0.62 blue:0.04 alpha:1];
    if ([key isEqualToString:@"cell"] || [key isEqualToString:@"hotspot"]) return [UIColor colorWithRed:0.2 green:0.78 blue:0.35 alpha:1];
    return [UIColor colorWithRed:0.04 green:0.52 blue:1.0 alpha:1];
}

static NSString *PACBigKey(NSString *title) {
    NSString *t = title.lowercaseString;
    if ([t containsString:@"airplane"] || [t containsString:@"aeroplane"] || [t containsString:@"pesawat"]) return @"air";
    if ([t containsString:@"wi-fi"] || [t containsString:@"wifi"] || [t containsString:@"wlan"]) return @"wifi";
    if ([t containsString:@"airdrop"]) return @"airdrop";
    if ([t containsString:@"cellular"] || [t containsString:@"mobile"] || [t containsString:@"seluler"]) return @"cell";
    if ([t containsString:@"bluetooth"]) return @"bt";
    if ([t containsString:@"hotspot"]) return @"hotspot";
    return title.length ? title : @"?";
}

static UIImage *PACBigSymbol(NSArray<NSString *> *names, CGFloat pt) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
    for (NSString *n in names) {
        UIImage *i = [UIImage systemImageNamed:n withConfiguration:cfg];
        if (i) return [i imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    return nil;
}

static UIImage *PACBigDrawnRaw(NSString *kind, CGFloat pt);
// 0.8.160: drawn glyphs are cached: layout asks for them on every pass and redrawing made opening the Control Center heavy
static UIImage *PACBigDrawn(NSString *kind, CGFloat pt) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%.2f|%.1f", kind, pt, UIScreen.mainScreen.scale];
    UIImage *hit = [cache objectForKey:key];
    if (hit) return hit;
    UIImage *img = PACBigDrawnRaw(kind, pt);
    if (img) [cache setObject:img forKey:key];
    return img;
}

static UIImage *PACBigDrawnRaw(NSString *kind, CGFloat pt) {
    CGFloat s = ceil(pt * 1.4);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s) format:fmt];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [UIColor.blackColor setStroke];
        [UIColor.blackColor setFill];
        if ([kind isEqualToString:@"bt"]) {
            CGPoint p[6] = {{0.22,0.30},{0.76,0.72},{0.50,0.94},{0.50,0.06},{0.76,0.28},{0.22,0.70}};
            UIBezierPath *path = [UIBezierPath bezierPath];
            for (int i = 0; i < 6; i++) {
                CGPoint q = CGPointMake(s * (0.1 + 0.8 * p[i].x), s * (0.06 + 0.88 * p[i].y));
                if (i == 0) [path moveToPoint:q]; else [path addLineToPoint:q];
            }
            path.lineWidth = s * 0.085; path.lineCapStyle = kCGLineCapRound; path.lineJoinStyle = kCGLineJoinRound;
            [path stroke];
        } else if ([kind isEqualToString:@"cell"]) {
            // 0.8.160: four short pill bars (wider than tall) like iOS 26
            CGFloat bw = s * 0.14, gap = s * 0.07, x0 = (s - (bw * 4.0 + gap * 3.0)) * 0.5;
            CGFloat hs[4] = {0.20, 0.31, 0.41, 0.52};
            CGFloat base = s * 0.5 + s * 0.26;
            for (int i = 0; i < 4; i++) {
                CGFloat h = s * hs[i];
                CGRect r = CGRectMake(x0 + i * (bw + gap), base - h, bw, h);
                [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:bw * 0.5] fill];
            }
        } else if ([kind isEqualToString:@"wifi"]) {
            // 0.8.160: thinner and smaller, like the iOS 26 reference: two round capped arcs plus a small wedge
            CGPoint c = CGPointMake(s * 0.5, s * 0.72 + 2.0);   // 0.8.160: the whole Wi-Fi glyph sits 2pt lower
            CGFloat radii[2] = {0.27, 0.455};   // 0.8.160: rows closer together
            for (int i = 0; i < 2; i++) {
                CGFloat half = (i == 0) ? 40.0 : 42.0;   // 0.8.160: curve +2 degrees; the inner line is the shorter one so it fits the wedge
                UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:c radius:s * radii[i]
                                                                startAngle:(270.0 - half) * M_PI / 180.0 endAngle:(270.0 + half) * M_PI / 180.0 clockwise:YES];
                arc.lineWidth = s * 0.10; arc.lineCapStyle = kCGLineCapRound;
                [arc stroke];
            }
            UIBezierPath *wedge = [UIBezierPath bezierPath];
            CGPoint wc = CGPointMake(c.x, c.y - s * 0.01);   // wedge sits a little higher so it is centred under the arcs
            [wedge moveToPoint:CGPointMake(wc.x + s * 0.012 * cos(220.0 * M_PI / 180.0), wc.y + s * 0.012 * sin(220.0 * M_PI / 180.0))];
            [wedge addArcWithCenter:wc radius:s * 0.095 startAngle:220.0 * M_PI / 180.0 endAngle:320.0 * M_PI / 180.0 clockwise:YES];
            [wedge addArcWithCenter:wc radius:s * 0.012 startAngle:320.0 * M_PI / 180.0 endAngle:220.0 * M_PI / 180.0 clockwise:NO];   // blunt end, not a sharp tip
            [wedge closePath];
            wedge.lineWidth = s * 0.06; wedge.lineJoinStyle = kCGLineJoinRound;
            [wedge fill]; [wedge stroke];
        } else {
            CGPoint c = CGPointMake(s * 0.5, s * 0.56);
            CGFloat radii[3] = {0.15, 0.28, 0.41};
            for (int i = 0; i < 3; i++) {
                UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:c radius:s * radii[i]
                                                                startAngle:130.0 * M_PI / 180.0 endAngle:410.0 * M_PI / 180.0 clockwise:YES];
                arc.lineWidth = s * 0.075; arc.lineCapStyle = kCGLineCapRound;
                [arc stroke];
            }
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - s * 0.06, c.y - s * 0.06, s * 0.12, s * 0.12)] fill];
        }
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

UIImage *PACCBigDrawnGlyph(NSString *kind, CGFloat pt) { return PACBigDrawn(kind, pt); }

static UIImage *PACBigIconForKey(NSString *key, CGFloat pt) {
    if ([key isEqualToString:@"ringer"])    return PACBigSymbol(@[@"bell.fill"], pt);
    if ([key isEqualToString:@"ringeroff"]) return PACBigSymbol(@[@"bell.slash.fill"], pt);
    if ([key isEqualToString:@"air"])     return PACBigSymbol(@[@"airplane"], pt);
    if ([key isEqualToString:@"wifi"])    return PACBigDrawn(@"wifi", pt + 5.0);
    if ([key isEqualToString:@"cell"])    return PACBigDrawn(@"cell", pt);
    if ([key isEqualToString:@"bt"])      return PACBigDrawn(@"bt", pt);
    if ([key isEqualToString:@"airdrop"]) return PACBigSymbol(@[@"airdrop"], pt) ?: PACBigDrawn(@"airdrop", pt);
    if ([key isEqualToString:@"vpn"]) {
        UIImage *p = PACCBundledSymbol(@"network.connected.to.line.below.fill", UIColor.whiteColor, NO);
        if (p) {
            UIImageSymbolConfiguration *c = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
            return [[p imageByApplyingSymbolConfiguration:c] ?: p imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
        return PACBigSymbol(@[@"network", @"globe"], pt);
    }
    if ([key isEqualToString:@"hotspot"]) return PACCGlyphPNG(@"personalhotspot") ?: PACBigSymbol(@[@"personalhotspot", @"antenna.radiowaves.left.and.right.circle"], pt);
    return PACBigSymbol(@[@"circle.fill"], pt);
}

BOOL PACBigLGGlass(UIView *host, CGFloat radius);
BOOL PACBigLGGlassOwn(UIView *host, CGFloat radius);
static BOOL PACBigApplyMaterial(UIView *card, UIView *fallback, CGFloat radius);
extern BOOL PACCLIQApplyGlassOwn(UIView *host, CGFloat radius);

@implementation PACBigCard
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _material = PACCModuleMaterial();
        _material.userInteractionEnabled = NO;
        [self addSubview:_material];
        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeCenter;
        _icon.tintColor = UIColor.whiteColor;
        _icon.userInteractionEnabled = NO;
        [self addSubview:_icon];
        _title = [UILabel new];
        _title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _title.textColor = UIColor.whiteColor;
        _title.userInteractionEnabled = NO;
        [self addSubview:_title];
        _sub = [UILabel new];
        _sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        _sub.textColor = [UIColor colorWithWhite:1 alpha:0.7];
        _sub.userInteractionEnabled = NO;
        [self addSubview:_sub];
        [self addTarget:self action:@selector(tapped:forEvent:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)];
        lp.minimumPressDuration = 0.35;
        [self addGestureRecognizer:lp];
    }
    return self;
}
- (BOOL)pacMenuCapable {
    return self.onMenu && self.enabled && ([_key isEqualToString:@"wifi"] || [_key isEqualToString:@"airdrop"] || [_key isEqualToString:@"bt"]);
}
- (void)longPressed:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || ![self pacMenuCapable]) return;
    if (gHapticsEnabled) Haptic();
    self.onMenu(self);
}
- (void)tapped:(id)sender forEvent:(UIEvent *)e {
    if ([self pacMenuCapable]) {
        UITouch *t = [[e touchesForView:self] anyObject];
        CGPoint p = t ? [t locationInView:self] : CGPointZero;
        BOOL onIcon = CGRectContainsPoint(CGRectInset(_icon.frame, -10.0, -10.0), p);
        if ([_key isEqualToString:@"airdrop"] || !onIcon) {
            if (gHapticsEnabled) Haptic();
            self.onMenu(self);
            return;
        }
    }
    [self tapped];
}
- (void)pacHideLG {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:self.subviews];
    NSUInteger seen = 0;
    while (q.count && seen++ < 40) {
        UIView *v = q.firstObject;
        [q removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) isEqualToString:@"LGLiveBackdropView"]) {
            if (!v.hidden) v.hidden = YES;
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
}
- (void)didAddSubview:(UIView *)subview {
    [super didAddSubview:subview];
    [self pacHideLG];
}
- (void)layoutSubviews {
    [self pacLayoutCore];
    [self pacHideLG];
    {
        __weak PACBigCard *wc = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [wc pacHideLG];
        });
    }
    PACBigApplyMaterial(self, _material, self.layer.cornerRadius);
    {
        static const char kLGSig = 0;
        NSString *sig = [NSString stringWithFormat:@"%.1f,%.1f,%.1f", self.bounds.size.width, self.bounds.size.height, self.layer.cornerRadius];
        if (![sig isEqualToString:objc_getAssociatedObject(self, &kLGSig)]) {
            objc_setAssociatedObject(self, &kLGSig, sig, OBJC_ASSOCIATION_COPY_NONATOMIC);
            NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:self.subviews];
            NSUInteger seen = 0;
            while (q.count && seen++ < 40) {
                UIView *v = q.firstObject;
                [q removeObjectAtIndex:0];
                NSString *cn = NSStringFromClass(v.class);
                if ([cn hasPrefix:@"LG"] && [cn containsString:@"Backdrop"]) { PACBigFixLGRadius(v, self.layer.cornerRadius); continue; }
                [q addObjectsFromArray:v.subviews];
            }
        }
    }
}
- (void)pacLayoutCore {
    [super layoutSubviews];
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width;
    if (_material) {
        if (!CGRectEqualToRect(_material.frame, self.bounds)) _material.frame = self.bounds;
        [self sendSubviewToBack:_material];
    }
    _title.hidden = _iconOnly; _sub.hidden = _iconOnly;
    if (_iconOnly) {
        self.layer.cornerRadius = h * 0.5;
        _icon.frame = self.bounds;
        _icon.layer.cornerRadius = h * 0.5;
        _icon.layer.masksToBounds = YES;
        _icon.image = PACBigIconForKey(_key, h * 0.40);
        return;
    }
    if (_tall) {
        self.layer.cornerRadius = MIN(33.0, h * 0.5);   // Connectivity boxes: radius 33
        CGFloat d = 46.0;   // 0.8.160: bigger disc (was 38) and bigger glyph
        _icon.frame = CGRectMake(14.0, 14.0, d, d);
        _icon.layer.cornerRadius = d * 0.5;
        _icon.layer.masksToBounds = YES;
        _icon.image = PACBigIconForKey(_key, d * 0.50);
        _title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        _sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        CGFloat tw = MAX(0, w - 33.0);   // 0.8.160: title and the On/Off line under it are 5pt further right
        _sub.frame = CGRectMake(19.0, h - 21.0 - 15.0, tw, 15.0);
        _title.frame = CGRectMake(19.0, h - 21.0 - 15.0 - 18.0, tw, 18.0);
        return;
    }
    self.layer.cornerRadius = MIN(h * 0.5, 36.0);
    _title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    _sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    CGFloat d = MIN(h - 20.0, 52.0);
    CGFloat x = (h - d) * 0.5;
    _icon.frame = CGRectMake(x, (h - d) * 0.5, d, d);
    _icon.layer.cornerRadius = d * 0.5;
    _icon.layer.masksToBounds = YES;
    _icon.image = PACBigIconForKey(_key, d * 0.46);
    CGFloat tx = x + d + 10.0;
    CGFloat tw = MAX(0, w - tx - 10.0);
    _title.frame = CGRectMake(tx, h * 0.5 - 18.0, tw, 18.0);
    _sub.frame = CGRectMake(tx, h * 0.5 + 1.0, tw, 16.0);
}
- (void)setSubText:(NSString *)text {
    BOOL chev = _tall && ([_key isEqualToString:@"wifi"] || [_key isEqualToString:@"airdrop"] || [_key isEqualToString:@"bt"]);
    NSString *sig = [NSString stringWithFormat:@"%@|%d", text, (int)chev];
    if ([_subPlain isEqualToString:sig]) return;
    _subPlain = sig;
    if (!chev) { _sub.attributedText = nil; _sub.text = text; return; }
    NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:[text stringByAppendingString:@" "]
                                                                          attributes:@{NSFontAttributeName: _sub.font, NSForegroundColorAttributeName: _sub.textColor}];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightSemibold];
    UIImage *ci = [[UIImage systemImageNamed:@"chevron.up.chevron.down" withConfiguration:cfg] imageWithTintColor:[UIColor colorWithWhite:1 alpha:0.7] renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (ci) {
        NSTextAttachment *att = [NSTextAttachment new];
        att.image = ci;
        att.bounds = CGRectMake(0, -1.0, ci.size.width, ci.size.height);
        [as appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]];
    }
    _sub.attributedText = as;
}
- (void)setOn:(BOOL)on {
    _isOn = on;
    if (_tall) {
        _icon.backgroundColor = on ? PACBigOnColor(_key) : [UIColor colorWithWhite:1 alpha:0.2];
        _icon.tintColor = UIColor.whiteColor;
    } else {
        _icon.backgroundColor = on ? PACBigOnColor(_key) : [UIColor colorWithWhite:1 alpha:0.2];
        _icon.tintColor = UIColor.whiteColor;
    }
}
- (void)tapped {
    if (self.onTap) {
        if (gHapticsEnabled) Haptic();
        self.onTap();
        [UIView animateWithDuration:0.12 animations:^{ self.transform = CGAffineTransformMakeScale(0.95, 0.95); }
                         completion:^(BOOL f) {
            [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.4 options:0
                             animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
        }];
        return;
    }
    UIControl *round = self.target;
    if (!round) return;
    if (gHapticsEnabled) Haptic();
    [round sendActionsForControlEvents:UIControlEventTouchUpInside];
    [round sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    [UIView animateWithDuration:0.12 animations:^{ self.transform = CGAffineTransformMakeScale(0.95, 0.95); }
                     completion:^(BOOL f) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0.9 options:0
                         animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
    }];
}
@end

#pragma mark - base view

@interface PACBigView : UIView
@end

@implementation PACBigView
- (UIView *)caAnimationContainerView { return self; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    NSMethodSignature *sig = [super methodSignatureForSelector:sel];
    return sig ?: [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)inv {
    id nothing = nil;
    if (inv.methodSignature.methodReturnLength == sizeof(id)) [inv setReturnValue:&nothing];
}
@end

#pragma mark - connectivity menu

static id sPACBigAirDrop;

static id PACBigAirDropCtl(void) {
    if (!sPACBigAirDrop) {
        Class C = NSClassFromString(@"SFAirDropDiscoveryController");
        if (!C) {
            dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_LAZY);
            C = NSClassFromString(@"SFAirDropDiscoveryController");
        }
        if (C) sPACBigAirDrop = [[C alloc] init];
    }
    return sPACBigAirDrop;
}

static int PACBigAirDropMode(void) {
    id c = PACBigAirDropCtl();
    SEL s = NSSelectorFromString(@"discoverableMode");
    if (!c || ![c respondsToSelector:s]) return -1;
    NSMethodSignature *sig = [c methodSignatureForSelector:s];
    if (!sig) return -1;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = c;
    inv.selector = s;
    [inv invoke];
    if (sig.methodReturnType[0] == '@') {
        __unsafe_unretained id m = nil;
        [inv getReturnValue:&m];
        NSString *str = [m isKindOfClass:NSString.class] ? [(NSString *)m lowercaseString] : @"";
        if ([str containsString:@"every"]) return 2;
        if ([str containsString:@"contact"]) return 1;
        return 0;
    }
    long long v = 0;
    if (sig.methodReturnLength <= sizeof(v)) [inv getReturnValue:&v];
    return (int)MAX(0LL, MIN(2LL, v));
}

static BOOL PACBigSetAirDropMode(int mode) {
    id c = PACBigAirDropCtl();
    SEL s = NSSelectorFromString(@"setDiscoverableMode:");
    if (!c || ![c respondsToSelector:s]) return NO;
    NSMethodSignature *sig = [c methodSignatureForSelector:s];
    if (!sig || sig.numberOfArguments < 3) return NO;
    mode = MAX(0, MIN(2, mode));
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = c;
    inv.selector = s;
    if ([sig getArgumentTypeAtIndex:2][0] == '@') {
        NSArray *names = @[@"Off", @"ContactsOnly", @"Everyone"];
        __unsafe_unretained id arg = names[mode];
        [inv setArgument:&arg atIndex:2];
    } else {
        long long v = mode;
        [inv setArgument:&v atIndex:2];
    }
    [inv invoke];
    if (mode == 2) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (PACBigAirDropMode() == 2) PACBigSetAirDropMode(1);
        });
    }
    return YES;
}

static void PACBigOpenURLNow(NSURL *url) {
    UIApplication *app = UIApplication.sharedApplication;
    SEL sbOpen = NSSelectorFromString(@"applicationOpenURL:");
    @try {
        if ([app respondsToSelector:sbOpen]) {
            ((void (*)(id, SEL, id))objc_msgSend)(app, sbOpen, url);
            return;
        }
    } @catch (__unused NSException *e) {}
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        Class W = NSClassFromString(@"LSApplicationWorkspace");
        SEL d = NSSelectorFromString(@"defaultWorkspace");
        id ws = (W && [W respondsToSelector:d]) ? ((id (*)(id, SEL))objc_msgSend)(W, d) : nil;
        SEL o = NSSelectorFromString(@"openSensitiveURL:withOptions:");
        @try {
            if (ws && [ws respondsToSelector:o]) {
                ((BOOL (*)(id, SEL, id, id))objc_msgSend)(ws, o, url, nil);
                return;
            }
        } @catch (__unused NSException *e) {}
        dispatch_async(dispatch_get_main_queue(), ^{ [app openURL:url options:@{} completionHandler:nil]; });
    });
}

static void PACBigOpenSettings(NSString *urlStr) {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;
    Class ccc = NSClassFromString(@"SBControlCenterController");
    @try {
        id cc = nil;
        if ([ccc respondsToSelector:NSSelectorFromString(@"sharedInstanceIfExists")])
            cc = ((id (*)(Class, SEL))objc_msgSend)(ccc, NSSelectorFromString(@"sharedInstanceIfExists"));
        else if ([ccc respondsToSelector:NSSelectorFromString(@"sharedInstance")])
            cc = ((id (*)(Class, SEL))objc_msgSend)(ccc, NSSelectorFromString(@"sharedInstance"));
        SEL dismissDone = NSSelectorFromString(@"dismissAnimated:completion:");
        if (cc && [cc respondsToSelector:dismissDone]) {
            __block BOOL opened = NO;
            void (^openOnce)(void) = ^{ if (!opened) { opened = YES; PACBigOpenURLNow(url); } };
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(cc, dismissDone, YES, openOnce);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), openOnce);
            return;
        }
        SEL dismiss = NSSelectorFromString(@"dismissAnimated:");
        if (cc && [cc respondsToSelector:dismiss]) ((void (*)(id, SEL, BOOL))objc_msgSend)(cc, dismiss, YES);
    } @catch (__unused NSException *e) {}
    PACBigOpenURLNow(url);
}

// 0.8.160: is a big Connectivity card on screen right now (on the current page)? The status bar drops its carrier text then.
static NSHashTable<UIView *> *sPACBigConnViews;
void PACCRelayoutStatusBarsExt(void);
BOOL PACCBigConnShowing(void) {
    for (UIView *v in sPACBigConnViews.allObjects) {
        if (!v.window || v.hidden) continue;
        BOOL vis = YES;
        for (UIView *p = v; p && vis; p = p.superview) if (p.hidden || p.alpha < 0.5) vis = NO;
        if (vis) return YES;
    }
    return NO;
}
static void PACBigConnVisibilityPoke(void) {
    static BOOL last = NO;
    BOOL now = PACCBigConnShowing();
    if (now != last) { last = now; PACCRelayoutStatusBarsExt(); }
}

static void PACBigPop(NSArray<UIView *> *views) {
    for (UIView *v in views) {
        if (!v.layer || [v.layer animationForKey:@"PACBigPopScale"]) continue;
        CAKeyframeAnimation *sc = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        sc.values = @[@0.90, @1.025, @1.0];
        sc.keyTimes = @[@0.0, @0.68, @1.0];
        sc.duration = 0.20;
        sc.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [v.layer addAnimation:sc forKey:@"PACBigPopScale"];
        CAKeyframeAnimation *fd = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fd.values = @[@0.08, @0.86, @1.0];
        fd.keyTimes = @[@0.0, @0.62, @1.0];
        fd.duration = 0.18;
        fd.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [v.layer addAnimation:fd forKey:@"PACBigPopFade"];
    }
}

static NSDictionary *PACBigMenuItem(NSString *title, BOOL on, void (^act)(void)) {
    return @{@"t": title, @"on": @(on), @"a": [act copy]};
}

static UIColor *PACBigDyn(UIColor *dark, UIColor *light) {
    BOOL isDark = [UIScreen mainScreen].traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    return isDark ? dark : light;
}

static id PACBigMakeBlur(CGFloat r) {
    Class C = NSClassFromString(@"CAFilter");
    SEL sel = NSSelectorFromString(@"filterWithType:");
    if (!C || ![C respondsToSelector:sel]) return nil;
    id f = ((id (*)(id, SEL, id))objc_msgSend)(C, sel, @"gaussianBlur");
    if (!f) return nil;
    @try {
        [f setValue:@(r) forKey:@"inputRadius"];
        [f setValue:@"pacBlur" forKey:@"name"];
    } @catch (...) { return nil; }
    return f;
}

void PACCBigBlurView(UIView *v, CGFloat from, CGFloat to, CFTimeInterval dur, BOOL clearAtEnd);
static void PACBigAnimateBlur(UIView *v, CGFloat from, CGFloat to, CFTimeInterval dur, CFTimeInterval delay, BOOL clearAtEnd) {
    if (!v) return;
    id f = PACBigMakeBlur(to);
    if (!f) return;
    v.layer.filters = @[f];
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"filters.pacBlur.inputRadius"];
    a.fromValue = @(from);
    a.toValue = @(to);
    a.duration = dur;
    a.beginTime = CACurrentMediaTime() + delay;
    a.fillMode = kCAFillModeBackwards;
    a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [v.layer addAnimation:a forKey:@"PACBlur"];
    if (clearAtEnd) {
        __weak UIView *wv = v;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((delay + dur + 0.05) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ wv.layer.filters = nil; });
    }
}

void PACCBigBlurView(UIView *v, CGFloat from, CGFloat to, CFTimeInterval dur, BOOL clearAtEnd) { PACBigAnimateBlur(v, from, to, dur, 0.0, clearAtEnd); }

static CGPathRef PACBigBlobPath(CGSize sz, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl) {
    CGFloat w = sz.width, h = sz.height;
    CGFloat f = 1.0;
    if (tl + tr > 0.01) f = MIN(f, w / (tl + tr));
    if (bl + br > 0.01) f = MIN(f, w / (bl + br));
    if (tl + bl > 0.01) f = MIN(f, h / (tl + bl));
    if (tr + br > 0.01) f = MIN(f, h / (tr + br));
    tl *= f; tr *= f; br *= f; bl *= f;
    const CGFloat k = 0.5523;
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(tl, 0)];
    [p addLineToPoint:CGPointMake(w - tr, 0)];
    [p addCurveToPoint:CGPointMake(w, tr) controlPoint1:CGPointMake(w - tr * (1.0 - k), 0) controlPoint2:CGPointMake(w, tr * (1.0 - k))];
    [p addLineToPoint:CGPointMake(w, h - br)];
    [p addCurveToPoint:CGPointMake(w - br, h) controlPoint1:CGPointMake(w, h - br * (1.0 - k)) controlPoint2:CGPointMake(w - br * (1.0 - k), h)];
    [p addLineToPoint:CGPointMake(bl, h)];
    [p addCurveToPoint:CGPointMake(0, h - bl) controlPoint1:CGPointMake(bl * (1.0 - k), h) controlPoint2:CGPointMake(0, h - bl * (1.0 - k))];
    [p addLineToPoint:CGPointMake(0, tl)];
    [p addCurveToPoint:CGPointMake(tl, 0) controlPoint1:CGPointMake(0, tl * (1.0 - k)) controlPoint2:CGPointMake(tl * (1.0 - k), 0)];
    [p closePath];
    return CGPathCreateCopy(p.CGPath);
}

static const void *kPACMenuMF = &kPACMenuMF;

static CGPathRef PACBigBlobPathAt(CGRect r, CGPoint origin, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl) {
    CGPathRef base = PACBigBlobPath(r.size, tl, tr, br, bl);
    CGAffineTransform t = CGAffineTransformMakeTranslation(r.origin.x - origin.x, r.origin.y - origin.y);
    CGPathRef moved = CGPathCreateCopyByTransformingPath(base, &t);
    CGPathRelease(base);
    return moved;
}

// the blob bulges toward the menu: the corner that points toward it is the roundest, the opposite one the tightest
static void PACBigBulgeRadii(CGFloat dx, CGFloat dy, CGFloat base, CGFloat big, CGFloat tight, CGFloat *tl, CGFloat *tr, CGFloat *br, CGFloat *bl) {
    *tl = *tr = *br = *bl = base;
    BOOL left = dx < 0.0, up = dy < 0.0;
    if (up && left) { *tl = big; *br = tight; }
    else if (up && !left) { *tr = big; *bl = tight; }
    else if (!up && !left) { *br = big; *tl = tight; }
    else { *bl = big; *tr = tight; }
}

@interface PACBigOutsideTap : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *safeView;
@property (nonatomic, copy) void (^onTap)(void);
@end

@implementation PACBigOutsideTap
- (instancetype)initWithTarget:(id)t action:(SEL)a {
    if ((self = [super initWithTarget:t action:a])) self.delegate = self;
    return self;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    UITouch *t = touches.anyObject;
    UIView *v = self.safeView;
    if (!v || !t || [t.view isDescendantOfView:v]) { self.state = UIGestureRecognizerStateFailed; return; }
    self.state = UIGestureRecognizerStateBegan;
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) self.state = UIGestureRecognizerStateChanged;
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    if (self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged) {
        self.state = UIGestureRecognizerStateEnded;
        void (^cb)(void) = self.onTap;
        if (cb) dispatch_async(dispatch_get_main_queue(), cb);
    }
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)e {
    self.state = UIGestureRecognizerStateCancelled;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other { return YES; }
@end

static void *PACBigWiFiSym(const char *n) {
    static void *h;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ h = dlopen("/System/Library/PrivateFrameworks/MobileWiFi.framework/MobileWiFi", RTLD_LAZY); });
    return h ? dlsym(h, n) : NULL;
}

static void PACBigNoopAssoc(void *d, void *n, CFDictionaryRef r, int e, void *c) {}

static CFTypeRef sPACBigWFClient;
static NSArray<NSDictionary *> *sPACBigWFScan;
static BOOL sPACBigWFScanning;
static CFTimeInterval sPACBigWFScanTime; // when the last scan finished
static BOOL sPACBigWFScheduled;

static void PACBigWFScanCB(CFTypeRef dev, CFArrayRef results, CFTypeRef err, void *ctx) {
    CFStringRef (*ssidOf)(CFTypeRef) = PACBigWiFiSym("WiFiNetworkGetSSID");
    CFTypeRef (*prop)(CFTypeRef, CFStringRef) = PACBigWiFiSym("WiFiNetworkGetProperty");
    NSMutableDictionary *best = [NSMutableDictionary dictionary];
    if (results && ssidOf) {
        for (CFIndex i = 0; i < CFArrayGetCount(results); i++) {
            CFTypeRef n = CFArrayGetValueAtIndex(results, i);
            CFStringRef cs = n ? ssidOf(n) : NULL;
            NSString *name = cs ? [(__bridge NSString *)cs copy] : nil;
            if (!name.length) continue;
            double rssi = -200.0;
            if (prop) {
                CFTypeRef r = prop(n, CFSTR("RSSI"));
                if (r && CFGetTypeID(r) == CFNumberGetTypeID()) CFNumberGetValue(r, kCFNumberDoubleType, &rssi);
            }
            NSDictionary *old = best[name];
            if (!old || [old[@"rssi"] doubleValue] < rssi) best[name] = @{@"n": name, @"rssi": @(rssi), @"net": (__bridge id)n};
        }
    }
    NSArray *sorted = [best.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        return [y[@"rssi"] compare:x[@"rssi"]];
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        sPACBigWFScan = sorted;
        sPACBigWFScanTime = CACurrentMediaTime();
        sPACBigWFScanning = NO;
        [[NSNotificationCenter defaultCenter] postNotificationName:@"PACBigWiFiScanDone" object:nil];
    });
}

static void PACBigWiFiStartScan(void) {
    if (sPACBigWFScanning) return;
    CFTypeRef (*create)(CFAllocatorRef, int) = PACBigWiFiSym("WiFiManagerClientCreate");
    CFArrayRef (*copyDev)(CFTypeRef) = PACBigWiFiSym("WiFiManagerClientCopyDevices");
    void (*sched)(CFTypeRef, CFRunLoopRef, CFStringRef) = PACBigWiFiSym("WiFiManagerClientScheduleWithRunLoop");
    int (*scan)(CFTypeRef, CFDictionaryRef, void *, void *) = PACBigWiFiSym("WiFiDeviceClientScanAsync");
    if (!create || !copyDev || !scan) return;
    if (!sPACBigWFClient) sPACBigWFClient = create(kCFAllocatorDefault, 0);
    if (!sPACBigWFClient) return;
    if (sched && !sPACBigWFScheduled) {
        sched(sPACBigWFClient, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        sPACBigWFScheduled = YES;
    }
    CFArrayRef devs = copyDev(sPACBigWFClient);
    CFTypeRef dev = (devs && CFArrayGetCount(devs) > 0) ? CFArrayGetValueAtIndex(devs, 0) : NULL;
    if (dev) {
        sPACBigWFScanning = YES;
        scan(dev, (__bridge CFDictionaryRef)@{}, (void *)PACBigWFScanCB, NULL);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (sPACBigWFScanning) { sPACBigWFScanning = NO; if (!sPACBigWFScan) sPACBigWFScan = @[]; [[NSNotificationCenter defaultCenter] postNotificationName:@"PACBigWiFiScanDone" object:nil]; }
        });
    }
    if (devs) CFRelease(devs);
}

static NSArray<NSDictionary *> *PACBigWiFiItems(NSUInteger maxN) {
    CFTypeRef (*create)(CFAllocatorRef, int) = PACBigWiFiSym("WiFiManagerClientCreate");
    CFArrayRef (*copyDev)(CFTypeRef) = PACBigWiFiSym("WiFiManagerClientCopyDevices");
    CFArrayRef (*copyNets)(CFTypeRef) = PACBigWiFiSym("WiFiManagerClientCopyNetworks");
    CFTypeRef (*curNet)(CFTypeRef) = PACBigWiFiSym("WiFiDeviceClientCopyCurrentNetwork");
    CFStringRef (*ssidOf)(CFTypeRef) = PACBigWiFiSym("WiFiNetworkGetSSID");
    int (*assoc)(CFTypeRef, CFTypeRef, void *, void *) = PACBigWiFiSym("WiFiDeviceClientAssociateAsync");
    if (!create || !copyDev || !copyNets || !ssidOf) return @[];
    if (!sPACBigWFClient) sPACBigWFClient = create(kCFAllocatorDefault, 0);
    if (!sPACBigWFClient) return @[];
    CFArrayRef devs = copyDev(sPACBigWFClient);
    CFTypeRef dev = (devs && CFArrayGetCount(devs) > 0) ? CFArrayGetValueAtIndex(devs, 0) : NULL;
    NSString *curName = nil;
    if (dev && curNet) {
        CFTypeRef n = curNet(dev);
        if (n) {
            CFStringRef cs = ssidOf(n);
            if (cs) curName = [(__bridge NSString *)cs copy];
            CFRelease(n);
        }
    }
    id devObj = dev ? (__bridge id)dev : nil;
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    CFArrayRef nets = copyNets(sPACBigWFClient);
    for (CFIndex i = 0; nets && i < CFArrayGetCount(nets); i++) {
        CFTypeRef n = CFArrayGetValueAtIndex(nets, i);
        CFStringRef cs = n ? ssidOf(n) : NULL;
        NSString *name = cs ? [(__bridge NSString *)cs copy] : nil;
        if (name.length && !known[name]) known[name] = (__bridge id)n;
    }
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSArray *scan = sPACBigWFScan;
    NSMutableArray *names = [NSMutableArray array];
    if (scan.count) {
        for (NSDictionary *e in scan) [names addObject:e[@"n"]];
    } else {
        [names addObjectsFromArray:known.allKeys];
    }
    if (curName.length && ![names containsObject:curName]) [names insertObject:curName atIndex:0];
    for (NSString *name in names) {
        if ([seen containsObject:name]) continue;
        [seen addObject:name];
        BOOL isCur = curName && [name isEqualToString:curName];
        id knownNet = known[name];
        NSDictionary *it0 = PACBigMenuItem(name, isCur, ^{
            if (isCur) return;
            if (knownNet && assoc && devObj) assoc((__bridge CFTypeRef)devObj, (__bridge CFTypeRef)knownNet, (void *)PACBigNoopAssoc, NULL);
            else PACBigOpenSettings(@"prefs:root=WIFI");
        });
        BOOL secured = YES;
        {
            id netObj = knownNet;
            if (!netObj) for (NSDictionary *e in scan) if ([e[@"n"] isEqualToString:name]) { netObj = e[@"net"]; break; }
            BOOL (*isOpen)(CFTypeRef) = PACBigWiFiSym("WiFiNetworkIsOpen");
            if (netObj && isOpen) secured = !isOpen((__bridge CFTypeRef)netObj);
        }
        NSMutableDictionary *it = [it0 mutableCopy];
        it[@"wifi"] = @YES;
        it[@"lock"] = @(secured);
        if (isCur) [out insertObject:it atIndex:0]; else [out addObject:it];
    }
    if (devs) CFRelease(devs);
    if (nets) CFRelease(nets);
    if (out.count > maxN) [out removeObjectsInRange:NSMakeRange(maxN, out.count - maxN)];
    return out;
}

static NSArray<NSDictionary *> *PACBigBTItems(NSUInteger maxN) {
    Class C = NSClassFromString(@"BluetoothManager");
    if (!C) {
        dlopen("/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager", RTLD_LAZY);
        C = NSClassFromString(@"BluetoothManager");
    }
    SEL si = NSSelectorFromString(@"sharedInstance");
    SEL pd = NSSelectorFromString(@"pairedDevices");
    if (!C || ![C respondsToSelector:si]) return @[];
    id m = ((id (*)(id, SEL))objc_msgSend)(C, si);
    if (!m || ![m respondsToSelector:pd]) return @[];
    NSArray *devs = ((id (*)(id, SEL))objc_msgSend)(m, pd);
    if (![devs isKindOfClass:NSArray.class]) return @[];
    SEL sn = NSSelectorFromString(@"name");
    SEL sc = NSSelectorFromString(@"connected");
    SEL sCon = NSSelectorFromString(@"connect");
    SEL sDis = NSSelectorFromString(@"disconnect");
    NSMutableArray *out = [NSMutableArray array];
    for (id d in devs) {
        if (![d respondsToSelector:sn]) continue;
        NSString *name = ((id (*)(id, SEL))objc_msgSend)(d, sn);
        if (![name isKindOfClass:NSString.class] || !name.length) continue;
        BOOL conn = [d respondsToSelector:sc] ? ((BOOL (*)(id, SEL))objc_msgSend)(d, sc) : NO;
        NSDictionary *it = PACBigMenuItem(name, conn, ^{
            SEL act = conn ? sDis : sCon;
            if ([d respondsToSelector:act]) ((void (*)(id, SEL))objc_msgSend)(d, act);
        });
        if (conn) [out insertObject:it atIndex:0]; else [out addObject:it];
    }
    if (out.count > maxN) [out removeObjectsInRange:NSMakeRange(maxN, out.count - maxN)];
    return out;
}

#pragma mark - big connectivity

static BOOL PACBigVPNActive(void) {
    BOOL on = NO;
    CFDictionaryRef proxy = CFNetworkCopySystemProxySettings();
    if (proxy) {
        NSDictionary *scoped = ((__bridge NSDictionary *)proxy)[@"__SCOPED__"];
        for (NSString *k in scoped) {
            NSString *l = k.lowercaseString;
            if ([l hasPrefix:@"tap"] || [l hasPrefix:@"tun"] || [l hasPrefix:@"ppp"] || [l hasPrefix:@"ipsec"] || [l hasPrefix:@"utun"]) { on = YES; break; }
        }
        CFRelease(proxy);
    }
    return on;
}

@interface PACBigConn : PACBigView
@property (nonatomic, weak) UIView *apple;
- (void)refresh;
- (void)openMenuFromCard:(PACBigCard *)card;
- (void)closeMenu;
- (void)pacScanUpdated;
@end

@implementation PACBigConn {
    NSMutableDictionary<NSString *, PACBigCard *> *_cards;
    NSTimer *_timer;
    UIControl *_dim;
    PACBigOutsideTap *_outsideTap;
    UIView *_menu;
    PACBigCard *_menuCard;
    NSArray<NSDictionary *> *_menuItems;
}
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.tag = kPACBigTag;
        _cards = [NSMutableDictionary dictionary];
    }
    return self;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_timer invalidate]; _timer = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self name:@"PACBigWiFiScanDone" object:nil];
    if (!sPACBigConnViews) sPACBigConnViews = [NSHashTable weakObjectsHashTable];
    if (self.window) [sPACBigConnViews addObject:self]; else [sPACBigConnViews removeObject:self];
    dispatch_async(dispatch_get_main_queue(), ^{ PACBigConnVisibilityPoke(); });
    if (self.window) {
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(pacScanUpdated) name:@"PACBigWiFiScanDone" object:nil];
        PACBigWiFiStartScan();
        __weak typeof(self) ws = self;
        _timer = [NSTimer timerWithTimeInterval:0.6 repeats:YES block:^(NSTimer *t) { [ws refresh]; }];
        [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    } else if (_menu) {
        [_menu removeFromSuperview]; _menu = nil;
        [_dim removeFromSuperview]; _dim = nil;
        [_outsideTap.view removeGestureRecognizer:_outsideTap]; _outsideTap = nil;
        _menuCard.alpha = 1.0; _menuCard = nil;
    }
}
- (void)dealloc { [_timer invalidate]; [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)layoutSubviews { [super layoutSubviews]; [self refresh]; }
- (NSArray<NSDictionary *> *)menuItemsForCard:(PACBigCard *)card {
    NSString *k = card.key;
    __weak PACBigCard *wc = card;
    if ([k isEqualToString:@"airdrop"]) {
        int cur = PACBigAirDropMode();
        NSArray *names = @[@"Receiving Off", @"Contacts Only", @"Everyone for 10 Minutes"];
        NSMutableArray *out = [NSMutableArray array];
        for (int i = 0; i < 3; i++) {
            [out addObject:PACBigMenuItem(names[i], cur == i, ^{
                if (!PACBigSetAirDropMode(i)) [wc tapped];
            })];
        }
        return out;
    }
    BOOL wifi = [k isEqualToString:@"wifi"];
    NSString *name = wifi ? @"Wi-Fi" : @"Bluetooth";
    NSString *url = wifi ? @"prefs:root=WIFI" : @"prefs:root=Bluetooth";
    NSUInteger maxRows = MAX((NSUInteger)2, (NSUInteger)((self.bounds.size.height - 12.0) / 46.0));
    maxRows = MIN(maxRows, (NSUInteger)7);
    NSArray *list = wifi ? (card.isOn ? PACBigWiFiItems(maxRows - 1) : @[]) : PACBigBTItems(maxRows - 1);
    NSMutableArray *res = [NSMutableArray array];
    if (wifi && card.isOn && sPACBigWFScanning && (!list.count || !sPACBigWFScan || CACurrentMediaTime() - sPACBigWFScanTime > 20.0)) {
        // iOS 26: dim "Loading…" row with a spinner only while there is nothing to show yet; a known list stays and is swapped when the scan finds something different
        // the connected network stays on top of the "Loading…" row
        NSDictionary *cur0 = list.firstObject;
        if (cur0 && [cur0[@"on"] boolValue]) [res addObject:cur0];
        [res addObject:@{@"t": @"Loading…", @"on": @NO, @"spin": @YES}];
    } else if (list.count) [res addObjectsFromArray:list];
    else if (wifi && card.isOn) [res addObject:@{@"t": @"No networks found", @"on": @NO, @"info": @YES}];
    else [res addObject:PACBigMenuItem(name, card.isOn, ^{ [wc tapped]; })];
    [res addObject:PACBigMenuItem([name stringByAppendingString:@" Settings"], NO, ^{ PACBigOpenSettings(url); })];
    return res;
}
- (CGRect)pacMenuFrameForCount:(NSUInteger)n card:(PACBigCard *)card width:(CGFloat)mw {
    CGSize S = self.bounds.size;
    CGRect cf = card.frame;
    CGFloat mh = 12.0 + 46.0 * n;
    CGFloat mx = (CGRectGetMidX(cf) > S.width * 0.5) ? CGRectGetMaxX(cf) - mw : cf.origin.x;
    mx = MAX(0, MIN(mx, S.width - mw));
    // Wi-Fi and AirDrop open downwards (top edge on the box top), Bluetooth opens upwards (bottom edge on the box bottom)
    BOOL up = [card.key isEqualToString:@"bt"];
    CGFloat my = up ? MAX(0, MIN(CGRectGetMaxY(cf) - mh, S.height - mh)) : MAX(0, MIN(cf.origin.y, S.height - mh));
    return CGRectMake(mx, my, mw, mh);
}
- (UIView *)pacContentForItems:(NSArray<NSDictionary *> *)items width:(CGFloat)mw {
    CGFloat rowH = 46.0, padV = 6.0;
    UIView *content = [[UIView alloc] initWithFrame:CGRectMake(0, 0, mw, padV * 2.0 + rowH * items.count)];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *it = items[i];
        UIControl *row = [[UIControl alloc] initWithFrame:CGRectMake(0, padV + i * rowH, mw, rowH)];
        row.tag = (NSInteger)i;
        if ([it[@"on"] boolValue]) {
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold];
            UIImageView *ck = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark" withConfiguration:cfg]];
            ck.tintColor = PACBigDyn(UIColor.whiteColor, [UIColor colorWithWhite:0.08 alpha:1.0]);
            ck.contentMode = UIViewContentModeCenter;
            ck.frame = CGRectMake(14, 0, 22, rowH);
            ck.userInteractionEnabled = NO;
            [row addSubview:ck];
        }
        if ([it[@"spin"] boolValue]) {
            UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            sp.color = PACBigDyn(UIColor.whiteColor, [UIColor colorWithWhite:0.08 alpha:1.0]);
            sp.center = CGPointMake(25, rowH * 0.5);
            sp.userInteractionEnabled = NO;
            [sp startAnimating];
            [row addSubview:sp];
        }
        if ([it[@"spin"] boolValue] || [it[@"info"] boolValue]) row.userInteractionEnabled = NO;
        CGFloat lbX = 44.0;
        if ([it[@"wifi"] boolValue]) {
            lbX = 76.0;
            UIImageSymbolConfiguration *wcfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
            UIImageView *wi = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"wifi" withConfiguration:wcfg]];
            wi.tintColor = PACBigDyn(UIColor.whiteColor, [UIColor colorWithWhite:0.08 alpha:1.0]);
            wi.contentMode = UIViewContentModeCenter;
            wi.frame = CGRectMake(42, 0, 26, rowH);
            wi.userInteractionEnabled = NO;
            [row addSubview:wi];
            if ([it[@"lock"] boolValue]) {
                UIImageSymbolConfiguration *lcfg = [UIImageSymbolConfiguration configurationWithPointSize:8 weight:UIImageSymbolWeightBold];
                UIImageView *lk = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:lcfg]];
                lk.tintColor = wi.tintColor;
                lk.contentMode = UIViewContentModeCenter;
                lk.frame = CGRectMake(58, rowH * 0.5 + 1.0, 10, 10);
                lk.userInteractionEnabled = NO;
                [row addSubview:lk];
            }
        }
        UILabel *lb = [[UILabel alloc] initWithFrame:CGRectMake(lbX, 0, mw - lbX - 14, rowH)];
        lb.text = it[@"t"];
        if ([it[@"spin"] boolValue] || [it[@"info"] boolValue]) lb.alpha = 0.6;
        lb.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
        lb.textColor = PACBigDyn(UIColor.whiteColor, [UIColor colorWithWhite:0.08 alpha:1.0]);
        lb.userInteractionEnabled = NO;
        [row addSubview:lb];
        if (i > 0) {
            UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(44, 0, mw - 44 - 14, 0.5)];
            sep.backgroundColor = PACBigDyn([UIColor colorWithWhite:1 alpha:0.18], [UIColor colorWithWhite:0 alpha:0.14]);
            sep.userInteractionEnabled = NO;
            [row addSubview:sep];
        }
        [row addTarget:self action:@selector(menuRowDown:) forControlEvents:UIControlEventTouchDown];
        [row addTarget:self action:@selector(menuRowUp:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [row addTarget:self action:@selector(menuRowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [content addSubview:row];
    }
    return content;
}
- (void)pacSwapMenuItems:(NSArray<NSDictionary *> *)items card:(PACBigCard *)card menu:(UIView *)menu {
    if (!menu || _menu != menu || !items.count) return;
    _menuItems = items;
    CGFloat mw = menu.bounds.size.width;
    CGRect mf = [self pacMenuFrameForCount:items.count card:card width:mw];
    UIView *old = menu.subviews.lastObject;
    UIView *content = [self pacContentForItems:items width:mw];
    content.alpha = 0;
    [menu addSubview:content];
    PACBigPop(content.subviews);
    [UIView animateWithDuration:0.2 animations:^{ old.alpha = 0; content.alpha = 1; } completion:^(BOOL f) { [old removeFromSuperview]; }];
    [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ menu.frame = mf; } completion:nil];
}
- (void)pacScanUpdated {
    PACBigCard *card = _menuCard;
    UIView *menu = _menu;
    if (!menu || !card || ![card.key isEqualToString:@"wifi"]) return;
    NSArray<NSDictionary *> *items = [self menuItemsForCard:card];
    if (!items.count) return;
    BOOL same = items.count == _menuItems.count;
    for (NSUInteger i = 0; same && i < items.count; i++) {
        if (![items[i][@"t"] isEqualToString:_menuItems[i][@"t"]] || [items[i][@"on"] boolValue] != [_menuItems[i][@"on"] boolValue]) same = NO;
    }
    if (same) return;
    [self pacSwapMenuItems:items card:card menu:menu];
}
- (void)openMenuFromCard:(PACBigCard *)card {
    if (_menu || !card || !self.window) return;
    if ([card.key isEqualToString:@"wifi"]) PACBigWiFiStartScan();
    NSArray<NSDictionary *> *items = [self menuItemsForCard:card];
    if (!items.count) return;
    _menuItems = items;
    _menuCard = card;

    CGSize S = self.bounds.size;
    CGRect cf = card.frame;
    CGFloat mw = MIN(S.width, MAX(cf.size.width * 1.5, 276.0));
    CGRect mf = [self pacMenuFrameForCount:items.count card:card width:mw];
    CGFloat mh = mf.size.height;
    CGFloat endRad = 31.0;   // measured from the reference menu (31pt)

    _dim = [[UIControl alloc] initWithFrame:self.bounds];
    _dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_dim addTarget:self action:@selector(closeMenu) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_dim];
    {
        __weak typeof(self) wself = self;
        PACBigOutsideTap *ot = [[PACBigOutsideTap alloc] initWithTarget:nil action:NULL];
        ot.onTap = ^{ [wself closeMenu]; };
        [self.window addGestureRecognizer:ot];
        _outsideTap = ot;
    }

    // 160dc: the opening shape is sampled from the ControlCenter18 video (60 fps, 21 samples = 0.333 s).
    // Each edge of the box goes from the tile's edge to the menu's edge with its own curve: the vertical edge that
    // leads shoots out far past the final size within ~0.08 s (tall teardrop) and relaxes back, the horizontal edges
    // follow more slowly and overshoot by ~4%, then everything settles. No separate bounce afterwards.
    enum { kPACMenuN = 21 };
    static const CGFloat kV[kPACMenuN] = {0.0, 0.44, 1.05, 1.48, 1.70, 1.81, 1.79, 1.68, 1.51, 1.37, 1.27, 1.14, 1.05, 1.00, 0.99, 0.99, 0.99, 1.0, 1.0, 1.0, 1.0};
    static const CGFloat kH[kPACMenuN] = {0.0, 0.03, 0.19, 0.36, 0.49, 0.63, 0.73, 0.81, 0.87, 0.93, 0.97, 1.01, 1.03, 1.04, 1.04, 1.03, 1.02, 1.01, 1.005, 1.0, 1.0};
    static const CGFloat kA[kPACMenuN] = {0.0, 0.35, 0.7, 0.9, 1.0, 1.0, 1.0, 0.95, 0.85, 0.7, 0.5, 0.3, 0.15, 0.05, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0};
    const CGFloat kOverPt = 31.5;   // how far the leading vertical edge goes past the menu per 1.0 of overshoot (63 px at 2x in the reference)
    CGFloat r0m = MAX(1.0, card.layer.cornerRadius);
    NSMutableArray<NSValue *> *sampleR = [NSMutableArray arrayWithCapacity:kPACMenuN];
    CGRect U = CGRectUnion(cf, mf);
    {
        BOOL topLeads = fabs(mf.origin.y - cf.origin.y) >= fabs(CGRectGetMaxY(mf) - CGRectGetMaxY(cf));
        for (NSInteger i = 0; i < kPACMenuN; i++) {
            CGFloat v = kV[i], h = kH[i];
            CGFloat eL = cf.origin.x + (mf.origin.x - cf.origin.x) * h;
            CGFloat eR = CGRectGetMaxX(cf) + (CGRectGetMaxX(mf) - CGRectGetMaxX(cf)) * h;
            CGFloat eT, eB;
            if (topLeads) {
                CGFloat d = mf.origin.y - cf.origin.y;
                eT = cf.origin.y + d * MIN(v, 1.0) + (d < 0.0 ? -1.0 : 1.0) * MAX(v - 1.0, 0.0) * kOverPt;
                eB = CGRectGetMaxY(cf) + (CGRectGetMaxY(mf) - CGRectGetMaxY(cf)) * h;
            } else {
                CGFloat d = CGRectGetMaxY(mf) - CGRectGetMaxY(cf);
                eB = CGRectGetMaxY(cf) + d * MIN(v, 1.0) + (d < 0.0 ? -1.0 : 1.0) * MAX(v - 1.0, 0.0) * kOverPt;
                eT = cf.origin.y + (mf.origin.y - cf.origin.y) * h;
            }
            CGRect sr = CGRectMake(eL, eT, MAX(eR - eL, 1.0), MAX(eB - eT, 1.0));
            [sampleR addObject:[NSValue valueWithCGRect:sr]];
            U = CGRectUnion(U, sr);
        }
    }
    U = CGRectInset(U, -6.0, -6.0);
    CGPoint uo = U.origin;

    UIView *menu = [[UIView alloc] initWithFrame:U];
    objc_setAssociatedObject(menu, kPACMenuMF, [NSValue valueWithCGRect:mf], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    _outsideTap.safeView = menu;
    menu.clipsToBounds = NO;
    menu.layer.cornerRadius = 0.0;
    menu.layer.cornerCurve = kCACornerCurveContinuous;
    UIView *mat = PACCModuleMaterial();
    mat.userInteractionEnabled = NO;
    mat.frame = menu.bounds;
    mat.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [menu addSubview:mat];
    if (PACCLIQGlassOn()) {
        mat.hidden = PACBigLGGlass(menu, endRad);
        PACCLIQSetFixedBlur(menu, 7.0);
        PACCLIQSpecularFade(menu, YES, 0.0, 0.0);
    }
    UIView *frost = [[UIView alloc] initWithFrame:menu.bounds];
    frost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    frost.backgroundColor = PACBigDyn([UIColor colorWithWhite:0.0 alpha:0.32], [UIColor colorWithWhite:1.0 alpha:0.38]);
    frost.userInteractionEnabled = NO;
    frost.alpha = 0;
    [menu addSubview:frost];

    UIView *content = [self pacContentForItems:items width:mw];
    content.alpha = 0;
    {
        CGFloat k = 1.32;
        CGSize cs = content.bounds.size;
        content.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(k, k),
                                                    CGAffineTransformMakeTranslation(-(k - 1.0) * cs.width * 0.5, -(k - 1.0) * cs.height * 0.5));
    }
    {
        CGSize cs0 = content.bounds.size;
        content.center = CGPointMake(mf.origin.x - uo.x + cs0.width * 0.5, mf.origin.y - uo.y + cs0.height * 0.5);
    }
    [menu addSubview:content];
    UIView *snap = [card snapshotViewAfterScreenUpdates:NO];
    if (snap) {
        snap.frame = CGRectMake(cf.origin.x - uo.x, cf.origin.y - uo.y, cf.size.width, cf.size.height);
        snap.userInteractionEnabled = NO;
        [menu insertSubview:snap belowSubview:content];
    }
    [self addSubview:menu];
    _menu = menu;

    card.alpha = 0;
    {
        CAShapeLayer *mk = [CAShapeLayer layer];
        mk.frame = CGRectMake(0, 0, U.size.width, U.size.height);
        NSMutableArray *pathVals = [NSMutableArray arrayWithCapacity:kPACMenuN];
        NSMutableArray *keyTs = [NSMutableArray arrayWithCapacity:kPACMenuN];
        for (NSInteger i = 0; i < kPACMenuN; i++) {
            CGRect sr = sampleR[i].CGRectValue;
            CGFloat base = r0m + (endRad - r0m) * MIN(1.0, (CGFloat)i / 8.0);
            CGFloat oval = 0.5 * MIN(sr.size.width, sr.size.height);
            CGFloat rr = base + (oval - base) * kA[i];
            CGPathRef pp = PACBigBlobPathAt(sr, uo, rr, rr, rr, rr);
            [pathVals addObject:(__bridge id)pp];
            CGPathRelease(pp);
            [keyTs addObject:@((CGFloat)i / (CGFloat)(kPACMenuN - 1))];
        }
        CGPathRef pEnd = PACBigBlobPathAt(mf, uo, endRad, endRad, endRad, endRad);
        mk.path = pEnd;
        menu.layer.mask = mk;
        __weak typeof(self) wself = self;
        CGSize csz = content.bounds.size;
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{
            typeof(self) me = wself;
            if (!me || me->_menu != menu) return;
            menu.layer.mask = nil;
            menu.frame = mf;
            content.center = CGPointMake(csz.width * 0.5, csz.height * 0.5);
            menu.clipsToBounds = YES;
            menu.layer.cornerRadius = endRad;
        }];
        CAKeyframeAnimation *ka = [CAKeyframeAnimation animationWithKeyPath:@"path"];
        ka.values = pathVals;
        ka.keyTimes = keyTs;
        ka.duration = (CFTimeInterval)(kPACMenuN - 1) / 60.0;
        ka.calculationMode = kCAAnimationLinear;
        [mk addAnimation:ka forKey:@"pacBlob"];
        [CATransaction commit];
        CGPathRelease(pEnd);
    }
    [UIView animateWithDuration:0.18 delay:0.02 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ frost.alpha = 1; } completion:nil];
    [UIView animateWithDuration:0.1 delay:0.03 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ content.alpha = 1; } completion:nil];
    [UIView animateWithDuration:0.06 delay:0.0 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ snap.alpha = 0; } completion:^(BOOL f) { [snap removeFromSuperview]; }];
    [UIView animateWithDuration:0.28 delay:0.03 usingSpringWithDamping:0.9 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ content.transform = CGAffineTransformIdentity; } completion:nil];
    PACBigAnimateBlur(content, 7.0, 0.0, 0.2, 0.03, YES);
    PACCLIQSpecularFade(menu, NO, 0.3, 0.2);
}
- (void)menuRowDown:(UIControl *)row { row.backgroundColor = PACBigDyn([UIColor colorWithWhite:1 alpha:0.14], [UIColor colorWithWhite:0 alpha:0.08]); }
- (void)menuRowUp:(UIControl *)row { row.backgroundColor = UIColor.clearColor; }
- (void)menuRowTapped:(UIControl *)row {
    void (^act)(void) = (row.tag >= 0 && (NSUInteger)row.tag < _menuItems.count) ? _menuItems[row.tag][@"a"] : nil;
    if (gHapticsEnabled) Haptic();
    [self closeMenu];
    if (act) act();
}
- (void)closeMenu {
    UIView *menu = _menu;
    PACBigCard *card = _menuCard;
    if (!menu) return;
    UIControl *dim = _dim;
    PACBigOutsideTap *ot = _outsideTap;
    _menu = nil; _menuCard = nil; _dim = nil; _menuItems = nil; _outsideTap = nil;
    [ot.view removeGestureRecognizer:ot];
    [dim removeFromSuperview];
    UIView *content = menu.subviews.lastObject;
    menu.userInteractionEnabled = NO;
    CGRect cfr = card ? card.frame : menu.frame;
    CGFloat dmin = MIN(cfr.size.width, cfr.size.height);
    CGFloat sd = dmin * 0.9;
    CGRect circle = CGRectMake(CGRectGetMidX(cfr) - sd * 0.5, CGRectGetMidY(cfr) - sd * 0.5, sd, sd);
    CGFloat sk __attribute__((unused)) = 0.95;
    // closing ends in a bean: a little narrower and taller than the box, leaning toward the side the menu was on
    CGFloat beanDir = ([card.key isEqualToString:@"bt"]) ? 1.0 : -1.0;   // bean sits a little toward the opposite side of the menu: Wi-Fi/AirDrop up, Bluetooth down
    CGFloat beanW = cfr.size.width * 0.89;
    CGRect small = CGRectMake(CGRectGetMidX(cfr) - beanW * 0.5, cfr.origin.y + beanDir * 10.0, beanW, cfr.size.height);   // narrower than the box, same height, shifted 10pt
    CGFloat cardRad = card ? card.layer.cornerRadius : sd * 0.5; (void)cardRad;
    PACBigAnimateBlur(content, 0.0, 3.0, 0.1, 0.0, NO);
    PACCLIQSpecularFade(menu, YES, 0.1, 0.0);
    [UIView animateWithDuration:0.08 animations:^{ content.alpha = 0; }];
    [menu.layer removeAllAnimations];
    menu.transform = CGAffineTransformIdentity;
    content.transform = CGAffineTransformIdentity;
    NSValue *nv = objc_getAssociatedObject(menu, kPACMenuMF);
    CGRect mf = nv ? nv.CGRectValue : menu.frame;
    [menu.layer.mask removeAllAnimations];
    CGFloat bw = dmin * 1.15;
    CGFloat bh = dmin * 0.93;
    CGFloat pdx = CGRectGetMidX(mf) - CGRectGetMidX(cfr), pdy = CGRectGetMidY(mf) - CGRectGetMidY(cfr);
    pdy = [card.key isEqualToString:@"bt"] ? MIN(pdy, -44.0) : MAX(pdy, 44.0);   // a short menu still makes the blob travel (Wi-Fi/AirDrop down, Bluetooth up)
    CGRect pull = CGRectMake(CGRectGetMidX(cfr) + pdx * 0.5 - bw * 0.5, CGRectGetMidY(cfr) + pdy * 0.5 + (pdy < 0.0 ? -8.0 : 8.0) - bh * 0.5, bw, bh);
    CGFloat endRad = menu.layer.cornerRadius;
    if (endRad < 1.0) endRad = 31.0;
    CGRect U = CGRectInset(CGRectUnion(CGRectUnion(mf, pull), CGRectUnion(circle, cfr)), -6.0, -6.0);
    U = CGRectUnion(U, small);
    CGPoint uo = U.origin;
    CGSize csz = content.bounds.size;
    menu.clipsToBounds = NO;
    menu.layer.cornerRadius = 0.0;
    menu.frame = U;
    content.center = CGPointMake(mf.origin.x - uo.x + csz.width * 0.5, mf.origin.y - uo.y + csz.height * 0.5);
    {
        // the middle stage is a big rounded oval almost as large as the menu (like the reference), a little lower-left of the final box
        CGFloat wideW = mf.size.width * 0.95;
        CGRect smr = CGRectMake(CGRectGetMidX(mf) - wideW * 0.5 - 4.0, mf.origin.y + mf.size.height * 0.08, wideW, mf.size.height * 0.92);
        CGFloat mr = MIN(smr.size.width, smr.size.height) * 0.46;
        CGPathRef p4 = PACBigBlobPathAt(mf, uo, endRad, endRad, endRad, endRad);
        CGPathRef p3 = PACBigBlobPathAt(smr, uo, mr, mr, mr, mr);
        // the blob and the box face each other: the blob's round corner points at the box (opposite to the opening direction)
        CGFloat btl, btr, bbr, bbl; PACBigBulgeRadii(-pdx, -pdy, bh * 0.36, bh * 0.5, bh * 0.24, &btl, &btr, &bbr, &bbl);
        CGPathRef p2 = PACBigBlobPathAt(pull, uo, btl, btr, bbr, bbl);
        // neck stage: blob and box are one elongated lump that then draws into the box
        CGRect nk = CGRectUnion(cfr, pull);
        CGFloat nkw = cfr.size.width * 0.9;
        nk.origin.x += (nk.size.width - nkw) * 0.5; nk.size.width = nkw;
        CGFloat nkr = MIN(nk.size.width, nk.size.height) * 0.46;
        CGPathRef p1 = PACBigBlobPathAt(nk, uo, nkr, nkr, nkr, nkr);
        CGFloat r0c = MAX(1.0, card ? card.layer.cornerRadius : sd * 0.5);
        CGPathRef p0 = PACBigBlobPathAt(cfr, uo, r0c, r0c, r0c, r0c);   // ends exactly on the box, so lump and box are one thing
        CGPathRef pb = PACBigBlobPathAt(small, uo, r0c + 4.0, r0c + 4.0, r0c + 4.0, r0c + 4.0);   // the bean just before it
        CAShapeLayer *mk = [CAShapeLayer layer];
        mk.frame = CGRectMake(0, 0, U.size.width, U.size.height);
        mk.path = p0;
        menu.layer.mask = mk;
        CAKeyframeAnimation *ka = [CAKeyframeAnimation animationWithKeyPath:@"path"];
        // menu, big oval, blob lower than the box, lump, then the bean (narrower and a little higher than the box) which the box replaces
        ka.values = @[(__bridge id)p4, (__bridge id)p3, (__bridge id)p2, (__bridge id)p1, (__bridge id)pb, (__bridge id)p0];
        ka.keyTimes = @[@0.0, @0.22, @0.4, @0.58, @0.78, @1.0];
        ka.duration = 0.38;
        ka.calculationMode = kCAAnimationCubic;
        [mk addAnimation:ka forKey:@"pacBlobClose"];
        CGPathRelease(pb); CGPathRelease(p0); CGPathRelease(p1); CGPathRelease(p2); CGPathRelease(p3); CGPathRelease(p4);
    }
    {
        CGFloat k = 1.25;
        CGSize cs1 = content.bounds.size;
        CGAffineTransform grow = CGAffineTransformConcat(CGAffineTransformMakeScale(k, k),
                                                         CGAffineTransformMakeTranslation(-(k - 1.0) * cs1.width * 0.5, -(k - 1.0) * cs1.height * 0.5));
        [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{ content.transform = grow; } completion:nil];
    }
    [UIView animateWithDuration:0.05 delay:0.38 options:0 animations:^{ menu.alpha = 0; } completion:^(BOOL f) { [menu removeFromSuperview]; }];
    if (card) {
        // the box only fades in at the very end, exactly under the lump that has become the box: one object, like the open animation
        card.transform = CGAffineTransformIdentity;
        [UIView animateWithDuration:0.1 delay:0.3 options:0 animations:^{ card.alpha = 1.0; } completion:nil];
    }
}
- (void)refresh {
    PACCCrumb("PACBigConn refresh");
    PACBigConnVisibilityPoke();
    @try { [self refreshImpl]; } @catch (NSException *e) { NSLog(@"[CCock26] connectivity refresh: %@", e); }
}
- (void)refreshImpl {
    Class L = NSClassFromString(@"CCUILabeledRoundButton");
    if (!L || !self.apple) return;
    NSMutableArray *found = [NSMutableArray array];
    PACBigCollect(self.apple, L, 0, found);

    NSArray *order = @[@"air", @"wifi", @"airdrop", @"cell", @"bt", @"hotspot", @"vpn"];
    NSMutableDictionary<NSString *, UIView *> *byKey = [NSMutableDictionary dictionary];
    for (UIView *b in found) {
        id t = PACBigKV(b, @"title");
        NSString *title = [t isKindOfClass:NSString.class] ? t : @"";
        if (!title.length) {
            NSMutableArray *labels = [NSMutableArray array];
            PACBigCollect(b, UILabel.class, 0, labels);
            for (UILabel *lb in labels) if (lb.text.length) { title = lb.text; break; }
        }
        NSString *k = PACBigKey(title);
        if (!byKey[k]) byKey[k] = b;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    {
        static NSString *lastNote;
        NSString *note = [NSString stringWithFormat:@"connectivity overlay: %lu labeled buttons, apple host %@",
                          (unsigned long)found.count, NSStringFromClass(self.apple.class)];
        if (![note isEqualToString:lastNote]) { lastNote = note; PACCCrashLog(note); }
    }
    if (!byKey.count) return;
    for (NSString *k in order) [keys addObject:k];
    for (NSString *k in byKey) if (![keys containsObject:k]) [keys addObject:k];

    CGSize S = self.bounds.size;
    if (S.width < 40 || S.height < 40) return;
    BOOL hasTop = [keys containsObject:@"air"];
    NSMutableArray<NSString *> *bottomKeys = [NSMutableArray array];
    for (NSString *bk in @[@"hotspot", @"vpn"]) if ([keys containsObject:bk]) [bottomKeys addObject:bk];
    NSMutableArray<NSString *> *cardKeys = [keys mutableCopy];
    [cardKeys removeObject:@"air"]; [cardKeys removeObjectsInArray:bottomKeys];
    NSUInteger cardRows = (cardKeys.count + 1) / 2;
    NSUInteger pills = (hasTop ? 1 : 0) + bottomKeys.count;
    CGFloat gap = 12.0;
    CGFloat cw = (S.width - gap) / 2.0;
    CGFloat cardW = cw;   // two boxes + the 12pt gap line up with the pills
    CGFloat ph = MAX(52.0, MIN(70.0, S.height * 0.135));
    NSUInteger totalRows = cardRows + pills;
    CGFloat ch = cardRows ? (S.height - pills * ph - gap * (totalRows - 1)) / cardRows : 0;
    ch = MIN(ch, 166.0);   // Connectivity boxes: 160pt boxes drawn ~4% bigger -> 166pt, so the outer edges line up with the pills
    if (ch < 60.0) { ph = 52.0; ch = MAX(52.0, cardRows ? (S.height - pills * ph - gap * (totalRows - 1)) / cardRows : 0); }
    CGFloat usedH = ph * pills + ch * cardRows + gap * (totalRows - 1);
    CGFloat y0 = MAX(0, (S.height - usedH) * 0.5);
    NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionary];
    CGFloat yy = y0;
    if (hasTop) { frames[@"air"] = [NSValue valueWithCGRect:CGRectMake(0, yy, S.width, ph)]; yy += ph + gap; }
    for (NSUInteger i = 0; i < cardKeys.count; i++) {
        frames[cardKeys[i]] = [NSValue valueWithCGRect:CGRectMake((i % 2) ? (S.width - cardW) : 0.0, yy + (i / 2) * (ch + gap), cardW, ch)];
    }
    yy += cardRows ? cardRows * (ch + gap) : 0;
    for (NSString *bk in bottomKeys) { frames[bk] = [NSValue valueWithCGRect:CGRectMake(0, yy, S.width, ph)]; yy += ph + gap; }
    if (S.width > S.height * 1.25) {
        NSArray<NSString *> *lk = @[@"air", @"wifi", @"airdrop", @"cell"];
        NSArray<NSString *> *rk = @[@"bt", @"hotspot", @"vpn"];
        CGFloat lph = MIN(76.0, (S.height - gap * 3.0) / 4.0);
        CGFloat ty = MAX(0.0, (S.height - (lph * 4.0 + gap * 3.0)) * 0.5);
        [frames removeAllObjects];
        for (NSUInteger li = 0; li < lk.count; li++)
            frames[lk[li]] = [NSValue valueWithCGRect:CGRectMake(0, ty + li * (lph + gap), cw, lph)];
        for (NSUInteger ri = 0; ri < rk.count; ri++)
            frames[rk[ri]] = [NSValue valueWithCGRect:CGRectMake(cw + gap, ty + ri * (lph + gap), cw, lph)];
        ch = 0.0;
    }

    for (NSUInteger i = 0; i < keys.count; i++) {
        NSString *k = keys[i];
        UIView *labeled = byKey[k];
        PACBigCard *card = _cards[k];
        if (!card) {
            card = [[PACBigCard alloc] initWithFrame:CGRectZero];
            card.key = k;
            __weak typeof(self) wself = self;
            card.onMenu = ^(PACBigCard *c) { [wself openMenuFromCard:c]; };
            _cards[k] = card;
            [self addSubview:card];
        }
        BOOL tall = !([k isEqualToString:@"air"] || [k isEqualToString:@"hotspot"] || [k isEqualToString:@"vpn"]) && ch >= 100.0;
        if (card.tall != tall) { card.tall = tall; [card setNeedsLayout]; }
        NSValue *fv = frames[k];
        if (fv) card.frame = fv.CGRectValue;
        if ([k isEqualToString:@"vpn"]) {
            BOOL vpnOn = PACBigVPNActive();
            card.target = nil; card.labeled = nil;
            if (![card.title.text isEqualToString:@"VPN"]) card.title.text = @"VPN";
            NSString *vs = vpnOn ? @"Connected" : @"Not Connected";
            [card setSubText:vs];
            [card setOn:vpnOn];
            card.alpha = 1.0;
            card.enabled = NO;
            continue;
        }
        id rb = PACBigKV(labeled, @"buttonView");
        UIControl *round = [rb isKindOfClass:UIControl.class] ? rb : nil;
        if (!round) {
            NSMutableArray *all = [NSMutableArray array];
            PACBigCollect(labeled, UIControl.class, 0, all);
            for (UIControl *c in all) if ([NSStringFromClass(c.class) containsString:@"RoundButton"]) { round = c; break; }
        }
        card.target = round;
        card.labeled = labeled;
        NSString *title = PACBigKV(labeled, @"title");
        if (![title isKindOfClass:NSString.class] || !title.length) {
            title = @{@"air": @"Airplane Mode", @"wifi": @"Wi-Fi", @"cell": @"Cellular Data",
                      @"bt": @"Bluetooth", @"airdrop": @"AirDrop", @"hotspot": @"Hotspot"}[k] ?: k;
        }
        BOOL on = round.isSelected;
        NSString *sub = PACBigKV(labeled, @"subtitle");
        if (![sub isKindOfClass:NSString.class] || !sub.length || [sub isEqualToString:title]) sub = on ? @"On" : @"Off";
        if (!round) sub = @"Unavailable";
        if (![card.title.text isEqualToString:title]) card.title.text = title;
        [card setSubText:sub];
        [card setOn:on];
        if (card != _menuCard) card.alpha = round ? (round.enabled ? 1.0 : 0.5) : 0.4;
        card.enabled = round != nil && !gEditModeActive;
    }
}
@end

#pragma mark - single toggle (Wi-Fi, Cellular, Bluetooth, Hotspot, Silent Mode)

static BOOL PACBigRingerMuted(void) {
    static int token = 0; static BOOL ok = NO;
    if (!ok) ok = (notify_register_check("com.apple.springboard.ringerstate", &token) == NOTIFY_STATUS_OK);
    if (!ok) return NO;
    uint64_t st = 1;
    notify_get_state(token, &st);
    return st == 0;
}

static void PACBigSetRingerMuted(BOOL muted) {
    id app = UIApplication.sharedApplication;
    id ctl = nil;
    SEL rc = NSSelectorFromString(@"ringerControl");
    if ([app respondsToSelector:rc]) ctl = ((id (*)(id, SEL))objc_msgSend)(app, rc);
    if (!ctl) {
        Class C = NSClassFromString(@"SBRingerControl");
        SEL si = NSSelectorFromString(@"sharedInstance");
        if (C && [C respondsToSelector:si]) ctl = ((id (*)(id, SEL))objc_msgSend)(C, si);
    }
    SEL set = NSSelectorFromString(@"setRingerMuted:");
    if (ctl && [ctl respondsToSelector:set]) ((void (*)(id, SEL, BOOL))objc_msgSend)(ctl, set, muted);
    else NSLog(@"[CCock26] ringer control unavailable");
}

@interface PACBigToggle : PACBigView
@property (nonatomic, copy) NSString *key;
@property (nonatomic, weak) UIView *apple;
@end

@implementation PACBigToggle {
    PACBigCard *_card;
    NSTimer *_timer;
}
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _card = [[PACBigCard alloc] initWithFrame:CGRectZero];
        [self addSubview:_card];
    }
    return self;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_timer invalidate]; _timer = nil;
    if (self.window) {
        __weak typeof(self) ws = self;
        _timer = [NSTimer timerWithTimeInterval:0.6 repeats:YES block:^(NSTimer *t) { [ws refresh]; }];
        [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    }
}
- (void)dealloc { [_timer invalidate]; }
- (void)layoutSubviews { [super layoutSubviews]; [self refresh]; }
- (void)refresh {
    @try { [self refreshImpl]; } @catch (NSException *e) { NSLog(@"[CCock26] toggle refresh: %@", e); }
}
- (void)refreshImpl {
    CGSize S = self.bounds.size;
    if (S.width < 20 || S.height < 20 || !self.key.length) return;
    _card.frame = self.bounds;
    BOOL iconOnly = S.width < S.height * 1.4;
    if (_card.iconOnly != iconOnly) { _card.iconOnly = iconOnly; [_card setNeedsLayout]; }
    if ([self.key isEqualToString:@"ringer"]) {
        BOOL muted = PACBigRingerMuted();
        NSString *k = muted ? @"ringeroff" : @"ringer";
        if (![_card.key isEqualToString:k]) { _card.key = k; [_card setNeedsLayout]; }
        _card.onTap = ^{ PACBigSetRingerMuted(!PACBigRingerMuted()); };
        _card.target = nil; _card.labeled = nil;
        if (![_card.title.text isEqualToString:@"Silent Mode"]) _card.title.text = @"Silent Mode";
        NSString *rs = muted ? @"On" : @"Off";
        if (![_card.sub.text isEqualToString:rs]) _card.sub.text = rs;
        [_card setOn:muted];
        _card.alpha = 1.0;
        _card.enabled = !gEditModeActive;
        return;
    }
    _card.key = self.key;

    UIView *labeled = nil;
    Class L = NSClassFromString(@"CCUILabeledRoundButton");
    if (L && self.apple) {
        NSMutableArray *found = [NSMutableArray array];
        PACBigCollect(self.apple, L, 0, found);
        for (UIView *b in found) {
            id t = PACBigKV(b, @"title");
            NSString *title = [t isKindOfClass:NSString.class] ? t : @"";
            if (!title.length) {
                NSMutableArray *labels = [NSMutableArray array];
                PACBigCollect(b, UILabel.class, 0, labels);
                for (UILabel *lb in labels) if (lb.text.length) { title = lb.text; break; }
            }
            if ([PACBigKey(title) isEqualToString:self.key]) { labeled = b; break; }
        }
    }
    id rb = PACBigKV(labeled, @"buttonView");
    UIControl *round = [rb isKindOfClass:UIControl.class] ? rb : nil;
    if (!round && labeled) {
        NSMutableArray *all = [NSMutableArray array];
        PACBigCollect(labeled, UIControl.class, 0, all);
        for (UIControl *c in all) if ([NSStringFromClass(c.class) containsString:@"RoundButton"]) { round = c; break; }
    }
    _card.target = round;
    _card.labeled = labeled;
    NSString *title = PACBigKV(labeled, @"title");
    if (![title isKindOfClass:NSString.class] || !title.length) {
        title = @{@"wifi": @"Wi-Fi", @"cell": @"Cellular Data", @"bt": @"Bluetooth", @"hotspot": @"Hotspot"}[self.key] ?: self.key;
    }
    BOOL on = round.isSelected;
    NSString *sub = PACBigKV(labeled, @"subtitle");
    if (![sub isKindOfClass:NSString.class] || !sub.length || [sub isEqualToString:title]) sub = on ? @"On" : @"Off";
    if (!round) sub = @"Unavailable";
    if (![_card.title.text isEqualToString:title]) _card.title.text = title;
    if (![_card.sub.text isEqualToString:sub]) _card.sub.text = sub;
    [_card setOn:on];
    _card.alpha = round ? (round.enabled ? 1.0 : 0.5) : 0.4;
    _card.enabled = round != nil && !gEditModeActive;
}
@end

#pragma mark - big music

@interface PACBigMusic : PACBigView
@property (nonatomic) BOOL compact;
@property (nonatomic) BOOL standalone;
- (void)refresh;
@end

static UIView *PACBigMediaMaterial(void) {
    UIView *material = nil;
    Class cls = NSClassFromString(@"MTMaterialView");
    SEL full = NSSelectorFromString(@"materialViewWithRecipe:options:initialWeight:");
    if ([cls respondsToSelector:full]) {
        material = ((id (*)(id, SEL, long long, unsigned long long, double))objc_msgSend)(cls, full, (long long)4, (unsigned long long)0, 1.0);
    }
    if (!material && [cls respondsToSelector:NSSelectorFromString(@"materialViewWithRecipe:")]) {
        material = ((id (*)(id, SEL, long long))objc_msgSend)(cls, NSSelectorFromString(@"materialViewWithRecipe:"), (long long)4);
    }
    if (material && [material respondsToSelector:NSSelectorFromString(@"setWeight:")]) {
        ((void (*)(id, SEL, double))objc_msgSend)(material, NSSelectorFromString(@"setWeight:"), 1.0);
    }
    if (material && [material respondsToSelector:NSSelectorFromString(@"setGroupName:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(material, NSSelectorFromString(@"setGroupName:"), @"ccMediaPlayer");
    }
    if (!material) {
        UIVisualEffectView *fb = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
        fb.alpha = 0.92;
        material = fb;
    }
    material.layer.cornerCurve = kCACornerCurveContinuous;
    material.layer.masksToBounds = YES;
    return material;
}

static void PACBigRadiusDump(UIView *card) {
    if (![card isKindOfClass:PACBigMusic.class]) return;
    NSMutableString *o = [NSMutableString stringWithFormat:@"music radius card %.1f size %@ |", card.layer.cornerRadius, NSStringFromCGSize(card.bounds.size)];
    UIView *p = card;
    for (int i = 0; i < 5 && p; i++, p = p.superview) {
        [o appendFormat:@" [%d %@ r%.1f %@]", i, NSStringFromClass(p.class), p.layer.cornerRadius, NSStringFromCGSize(p.bounds.size)];
        if (i == 0) continue;
        for (UIView *s in p.subviews) {
            if (s == card || s.layer.cornerRadius < 1.0) continue;
            [o appendFormat:@" {%@ r%.1f %@ a%.2f}", NSStringFromClass(s.class), s.layer.cornerRadius, NSStringFromCGSize(s.bounds.size), s.alpha];
        }
    }
    static NSString *last;
    if (![o isEqualToString:last]) { last = [o copy]; PACCSizeLog(o); }
}

static BOOL PACBigApplyMaterial(UIView *card, UIView *fallback, CGFloat radius) {
    PACBigRadiusDump(card);
    // 0.8.160: the LiquidAss LGLiveBackdropView is not used any more: hide it so our own PACCLIQ glass is the card material
    if (PACCLIQGlassOn()) {
        NSMutableArray<UIView *> *lq = [NSMutableArray arrayWithArray:card.subviews];
        NSUInteger lseen = 0;
        while (lq.count && lseen++ < 80) {
            UIView *lv = lq.firstObject; [lq removeObjectAtIndex:0];
            if ([NSStringFromClass(lv.class) isEqualToString:@"LGLiveBackdropView"]) { [lv removeFromSuperview]; continue; }
            [lq addObjectsFromArray:lv.subviews];
        }
    }
    if (!PACCLIQGlassOn()) { fallback.hidden = NO; return NO; }
    if (PACCLIQViewHasLG(card)) {
        UIView *own = [card viewWithTag:190002];
        if (own) { own.layer.filters = nil; [own removeFromSuperview]; }
        fallback.hidden = YES;
        return YES;
    }
    fallback.hidden = PACBigLGGlassOwn(card, radius);
    return NO;
}

BOOL PACBigLGGlass(UIView *host, CGFloat radius) {
    UIView *stale = [host viewWithTag:190002];
    if (stale) [stale removeFromSuperview];
    return PACCLIQApplyGlass(host, radius);
}

BOOL PACBigLGGlassOwn(UIView *host, CGFloat radius) {
    UIView *stale = [host viewWithTag:190002];
    if (stale) [stale removeFromSuperview];
    return PACCLIQApplyGlassOwn(host, radius);
}

static NSString *PACBigNotPlayingText(void) {
    NSString *lang = NSLocale.preferredLanguages.firstObject ?: @"en";
    NSString *l = lang.lowercaseString;
    static NSDictionary *tbl;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tbl = @{@"id": @"Tidak Diputar", @"ms": @"Tidak Dimainkan", @"es": @"No se reproduce", @"fr": @"Aucune lecture",
                @"de": @"Keine Wiedergabe", @"pt": @"Nada Tocando", @"it": @"Non in riproduzione", @"nl": @"Niet aan het afspelen",
                @"ru": @"Не воспроизводится", @"ja": @"停止中", @"ko": @"재생 중이 아님", @"zh-hant": @"未在播放",
                @"zh": @"未在播放", @"tr": @"Çalmıyor", @"ar": @"غير قيد التشغيل", @"th": @"ไม่ได้เล่น", @"vi": @"Không phát",
                @"pl": @"Nie odtwarzane", @"uk": @"Не відтворюється", @"hi": @"चल नहीं रहा", @"sv": @"Spelas inte", @"da": @"Spiller ikke",
                @"nb": @"Spilles ikke", @"fi": @"Ei toistossa", @"cs": @"Nehraje", @"el": @"Δεν παίζει", @"he": @"לא מנגן",
                @"hu": @"Nincs lejátszás", @"ro": @"Nu se redă", @"fil": @"Hindi Nagpe-play"};
    });
    if ([l hasPrefix:@"zh-hant"] || [l hasPrefix:@"zh-tw"] || [l hasPrefix:@"zh-hk"]) return tbl[@"zh-hant"];
    NSString *key = [[l componentsSeparatedByString:@"-"] firstObject];
    NSString *v = tbl[key];
    return v ?: @"Not Playing";
}

static UIView *PACBigMakeRoutePicker(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_LAZY); });
    Class c = NSClassFromString(@"AVRoutePickerView");
    if (!c) return nil;
    UIView *v = [[c alloc] initWithFrame:CGRectZero];
    v.tintColor = [UIColor colorWithWhite:1 alpha:0.9];
    @try { [v setValue:[UIColor colorWithWhite:1 alpha:0.9] forKey:@"activeTintColor"]; } @catch (...) {}
    @try { [v setValue:@NO forKey:@"prioritizesVideoDevices"]; } @catch (...) {}
    v.backgroundColor = UIColor.clearColor;
    return v;
}

// 0.8.160az: the artwork colour is a soft glow around the artwork (radial gradient fading to nothing), not a flat tint over the whole card
@interface PACArtGlow : UIView
@property (nonatomic, strong) UIColor *glowColor;
@property (nonatomic) CGFloat radiusFrac;   // 0.8.160be: glow radius as a fraction of the width (0 = default 0.95)
@property (nonatomic) BOOL bigArt;          // 0.8.160bl: a big artwork (opened card) hides the middle of the glow: wider and stronger there
- (void)glowAroundRect:(CGRect)r;
@end
@implementation PACArtGlow
+ (Class)layerClass { return CAGradientLayer.class; }
- (UIColor *)backgroundColor { return self.glowColor; }
- (void)applyColors {
    CAGradientLayer *g = (CAGradientLayer *)self.layer;
    g.type = kCAGradientLayerRadial;
    UIColor *c = self.glowColor;
    if (!c || CGColorGetAlpha(c.CGColor) < 0.01) { g.colors = nil; return; }
    CGFloat r = 0, gg = 0, b = 0, a = 0;
    [c getRed:&r green:&gg blue:&b alpha:&a];
    CGFloat k[5] = { 1.25, 0.75, 0.45, 0.18, 0.0 };
    if (self.bigArt) { k[0] = 1.4; k[1] = 1.1; k[2] = 0.85; k[3] = 0.5; k[4] = 0.0; }
    NSMutableArray *cols = [NSMutableArray array];
    for (int n = 0; n < 5; n++) [cols addObject:(id)[UIColor colorWithRed:r green:gg blue:b alpha:MIN(1.0, a * k[n])].CGColor];
    g.colors = cols;
    g.locations = @[ @0.0, @0.25, @0.5, @0.75, @1.0 ];
}
- (void)setBackgroundColor:(UIColor *)c {
    self.glowColor = c;
    [self applyColors];
}
- (void)glowAroundRect:(CGRect)r {
    CGSize S = self.bounds.size;
    if (S.width < 1 || S.height < 1) return;
    CAGradientLayer *g = (CAGradientLayer *)self.layer;
    BOOL big = (r.size.width > S.width * 0.5);
    if (big != self.bigArt) { self.bigArt = big; [self applyColors]; }
    CGFloat cx = CGRectGetMidX(r) / S.width, cy = CGRectGetMidY(r) / S.height;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    g.startPoint = CGPointMake(cx, cy);
    CGFloat rf = self.radiusFrac > 0.0 ? self.radiusFrac : (big ? 1.2 : 0.95);
    g.endPoint = CGPointMake(cx + rf, cy + rf * S.width / MAX(S.height, 1.0));
    [CATransaction commit];
}
@end

// 0.8.160at: colour of the artwork (soft tint behind the Music card, like the reference): saturation-weighted average of a tiny copy of the image
static UIColor *PACBigArtColor(UIImage *img) {
    if (!img.CGImage) return nil;
    enum { N = 8 };
    uint8_t buf[N * N * 4];
    memset(buf, 0, sizeof(buf));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cx = CGBitmapContextCreate(buf, N, N, 8, N * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!cx) return nil;
    CGContextSetInterpolationQuality(cx, kCGInterpolationMedium);
    CGContextDrawImage(cx, CGRectMake(0, 0, N, N), img.CGImage);
    CGContextRelease(cx);
    double r = 0, g = 0, b = 0, wsum = 0;
    for (int i = 0; i < N * N; i++) {
        double pr = buf[i * 4] / 255.0, pg = buf[i * 4 + 1] / 255.0, pb = buf[i * 4 + 2] / 255.0;
        double mx = MAX(pr, MAX(pg, pb)), mn = MIN(pr, MIN(pg, pb));
        double w = 0.15 + (mx - mn);   // colourful pixels count more than grey ones
        r += pr * w; g += pg * w; b += pb * w; wsum += w;
    }
    if (wsum <= 0.0) return nil;
    r /= wsum; g /= wsum; b /= wsum;
    if (MAX(r, MAX(g, b)) < 0.30) return nil;   // 0.8.160bn: dark / black artwork or the empty placeholder gives no light (it showed as an odd black glow)
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}

@implementation PACBigMusic {
    UIView *_route;
    UIView *_blur;
    PACArtGlow *_artTint;
    UIImageView *_art;
    UILabel *_title, *_artist, *_elapsed, *_remaining;
    UIButton *_prev, *_play, *_next;
    PACBigBar *_seek, *_vol;
    UIImageView *_volLo, *_volHi;
    UIView *_airBg;
    UIImageView *_airIcon;
    UIView *_pill;
    UIImageView *_pillIcon;
    UILabel *_pillLbl;
    NSTimer *_timer;
    double _elapsedSec, _duration, _rate;
    NSDate *_stamp;
    BOOL _playing;
    NSString *_trackKey;
    CFTimeInterval _holdUntil;
    NSUInteger _artHash, _prevArtHash;   // 0.8.160au: stale-artwork guard
    CFTimeInterval _trackChangedAt;
}
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        self.tag = kPACBigTag;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.masksToBounds = YES;
        _blur = PACBigMediaMaterial();
        _blur.userInteractionEnabled = NO;
        [self addSubview:_blur];
        _artTint = [PACArtGlow new];   // 0.8.160at
        _artTint.userInteractionEnabled = NO;
        _artTint.backgroundColor = UIColor.clearColor;
        [self addSubview:_artTint];

        _art = [UIImageView new];
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.clipsToBounds = YES;
        _art.backgroundColor = [UIColor colorWithWhite:1 alpha:0.1];
        _art.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_art];

        _title = [UILabel new]; _title.textColor = UIColor.whiteColor;
        _title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
        [self addSubview:_title];
        _artist = [UILabel new]; _artist.textColor = [UIColor colorWithWhite:1 alpha:0.65];
        _artist.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        [self addSubview:_artist];

        _prev = [self transport:@"backward.fill" action:@selector(prevTap)];
        _play = [self transport:@"play.fill" action:@selector(playTap)];
        _next = [self transport:@"forward.fill" action:@selector(nextTap)];

        __weak typeof(self) ws = self;
        _seek = [[PACBigBar alloc] initWithFrame:CGRectZero];
        _seek.onChange = ^(CGFloat v, BOOL finished) {
            PACBigMusic *s = ws; if (!s) return;
            s->_holdUntil = CACurrentMediaTime() + 1.2;
            s->_elapsedSec = v * s->_duration;
            s->_stamp = [NSDate date];
            [s updateTimes];
            if (finished && s->_duration > 0) {
                PACBigSend(24, @{ @"kMRMediaRemoteOptionPlaybackPosition": @(v * s->_duration) });
            }
        };
        [self addSubview:_seek];
        _elapsed = [UILabel new]; _remaining = [UILabel new];
        for (UILabel *l in @[_elapsed, _remaining]) {
            l.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
            l.textColor = [UIColor colorWithWhite:1 alpha:0.6];
            [self addSubview:l];
        }
        _remaining.textAlignment = NSTextAlignmentRight;

        _airBg = [UIView new];
        _airBg.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14];
        _airBg.userInteractionEnabled = NO;
        _airBg.hidden = YES;
        [self addSubview:_airBg];
        _airIcon = [UIImageView new];
        _airIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.9];
        _airIcon.contentMode = UIViewContentModeCenter;
        _airIcon.hidden = YES;
        [_airBg addSubview:_airIcon];

        _pill = [UIView new];
        _pill.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        _pill.userInteractionEnabled = NO;
        _pill.hidden = YES;
        _pill.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_pill];
        _pillIcon = [UIImageView new];
        _pillIcon.tintColor = [UIColor colorWithWhite:1 alpha:0.75];
        _pillIcon.contentMode = UIViewContentModeCenter;
        UIImageSymbolConfiguration *pc = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightMedium];
        UIImage *pi = [UIImage systemImageNamed:@"airplayaudio" withConfiguration:pc] ?: [UIImage systemImageNamed:@"airplay.audio" withConfiguration:pc];
        _pillIcon.image = [pi imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        [_pill addSubview:_pillIcon];
        _pillLbl = [UILabel new];
        _pillLbl.text = @"AirPlay";
        _pillLbl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        _pillLbl.textColor = [UIColor colorWithWhite:1 alpha:0.75];
        [_pill addSubview:_pillLbl];

        _vol = [[PACBigBar alloc] initWithFrame:CGRectZero];
        _vol.onChange = ^(CGFloat v, BOOL finished) { PACBigSetVolume((float)v); };
        [self addSubview:_vol];
        _volLo = [self volIcon:@"speaker.fill"];
        _volHi = [self volIcon:@"speaker.wave.3.fill"];
    }
    return self;
}
- (UIImageView *)volIcon:(NSString *)n {
    UIImageSymbolConfiguration *c = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    UIImageView *v = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:n withConfiguration:c]];
    v.tintColor = [UIColor colorWithWhite:1 alpha:0.7];
    v.contentMode = UIViewContentModeCenter;
    [self addSubview:v];
    return v;
}
- (UIButton *)transport:(NSString *)sym action:(SEL)a {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tintColor = UIColor.whiteColor;
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}
- (void)setSymbol:(NSString *)sym size:(CGFloat)pt on:(UIButton *)b {
    UIImageSymbolConfiguration *c = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
    [b setImage:[[UIImage systemImageNamed:sym withConfiguration:c] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        UIView *lg = [self viewWithTag:190002];
        if (lg && [lg respondsToSelector:NSSelectorFromString(@"lgInvalidateFilterContents")]) ((void (*)(id, SEL))objc_msgSend)(lg, NSSelectorFromString(@"lgInvalidateFilterContents"));
    }
    [_timer invalidate]; _timer = nil;
    if (self.window) {
        [self refresh];
        __weak typeof(self) ws = self;
        _timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { [ws tick]; }];
        [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    }
}
- (void)dealloc { [_timer invalidate]; }

- (void)layoutSubviews {
    [self layoutSubviewsCore];
    _artTint.layer.cornerRadius = self.layer.cornerRadius;   // 0.8.160bd: the light follows the card's rounded corners (it showed square corners)
    _artTint.layer.cornerCurve = kCACornerCurveContinuous;
    _artTint.layer.masksToBounds = YES;
    _artTint.hidden = (self.bounds.size.width < 260.0 && self.bounds.size.height >= 120.0);   // 0.8.160ba: never any artwork light on a 2x2 tile
    [_artTint glowAroundRect:_art.frame];
}
- (void)layoutSubviewsCore {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    BOOL wide42 = (self.compact && h >= 100.0 && h <= 220.0 && w >= h * 1.3);
    self.layer.cornerRadius = wide42 ? 30.0 : ((w < 260.0 && h >= 120.0) ? 33.0 : MIN(34.0, h * 0.5));   // 2x2 tile: 33
    if (!_blur.superview) [self insertSubview:_blur atIndex:0];
    _blur.frame = self.bounds;
    _blur.layer.cornerRadius = self.layer.cornerRadius;
    _blur.layer.cornerCurve = kCACornerCurveContinuous;
    _blur.clipsToBounds = YES;
    PACBigApplyMaterial(self, _blur, self.layer.cornerRadius);
    if (_artTint.superview == self) { [self insertSubview:_artTint aboveSubview:_blur]; _artTint.frame = self.bounds; }
    if ((wide42 || (w < 260.0 && h >= 120.0)) && !self.standalone) {   // 0.8.160: 2x2 tile too: every clipping ancestor gets the card radius
        CGSize cs = self.bounds.size;
        int up = 0;
        for (UIView *p = self; p && up < 5; p = p.superview, up++) {
            if ([NSStringFromClass(p.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
            if (p != self && fabs(p.bounds.size.width - cs.width) < 1.0 && fabs(p.bounds.size.height - cs.height) < 1.0 && p.layer.cornerRadius > 1.0 && fabs(p.layer.cornerRadius - self.layer.cornerRadius) > 0.5) {
                p.layer.cornerRadius = self.layer.cornerRadius;
                p.layer.cornerCurve = kCACornerCurveContinuous;
            }
            for (UIView *s in p.subviews) {
                if (s == self || [NSStringFromClass(s.class) hasPrefix:@"LG"]) continue;
                if (fabs(s.bounds.size.width - cs.width) < 1.0 && fabs(s.bounds.size.height - cs.height) < 1.0 && s.layer.cornerRadius > 1.0 && fabs(s.layer.cornerRadius - self.layer.cornerRadius) > 0.5) {
                    s.layer.cornerRadius = self.layer.cornerRadius;
                    s.layer.cornerCurve = kCACornerCurveContinuous;
                }
            }
        }
    }
    CGFloat pad = 14.0;
    BOOL tile = (w < 260.0 && h >= 120.0);
    BOOL full = !self.compact && !tile;
    BOOL row1 = (!full && !tile && h < 100.0 && w > h * 2.4);
    BOOL wideC = (!full && !tile && !row1 && w > h * 1.3);
    _prev.hidden = row1;
    _seek.hidden = _elapsed.hidden = _remaining.hidden = !(full || wideC);
    _vol.hidden = _volLo.hidden = _volHi.hidden = !full;
    _airBg.hidden = _airIcon.hidden = !(tile || wideC || row1);
    if (!_route && (tile || wideC || row1)) { _route = PACBigMakeRoutePicker(); if (_route) [self addSubview:_route]; }
    _route.hidden = _airBg.hidden;
    if (_route) { _airIcon.hidden = YES; _route.userInteractionEnabled = !gEditModeActive; }
    _pill.hidden = !(full && h >= 400.0);
    _artist.hidden = tile && !_playing;
    if (tile) {
        CGFloat sc = w / 163.0, m = 14.0 * sc, art = round(56.0 * sc), d = round(42.0 * sc);
        _art.frame = CGRectMake(m, m, art, art);
        _art.layer.cornerRadius = 12.0 * sc;
        _airBg.frame = CGRectMake(w - m - d, m, d, d);
        _airBg.layer.cornerRadius = d * 0.5;
        UIImageSymbolConfiguration *ac = [UIImageSymbolConfiguration configurationWithPointSize:d * 0.4 weight:UIImageSymbolWeightMedium];
        UIImage *ai = [UIImage systemImageNamed:@"airplayaudio" withConfiguration:ac] ?: [UIImage systemImageNamed:@"airplay.audio" withConfiguration:ac];
        _airIcon.image = [ai imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        _airIcon.frame = _airBg.bounds;
        _route.frame = _airBg.frame;
        [self bringSubviewToFront:_route];
        UIFont *tf = [UIFont systemFontOfSize:14.5 * sc * (_playing ? 1.0 : 0.9) weight:UIFontWeightSemibold];
        UIFont *af = [UIFont systemFontOfSize:14.5 * sc weight:UIFontWeightRegular];
        _title.font = tf; _artist.font = af;
        CGFloat ty = _playing ? m + art + 7.0 * sc : m + art + 16.0 * sc;
        _title.frame = CGRectMake(m + 2.0 * sc, ty, w - 2.0 * m, ceil(tf.lineHeight));
        _artist.frame = CGRectMake(m + 2.0 * sc, ty + ceil(tf.lineHeight), w - 2.0 * m, ceil(af.lineHeight));
        CGFloat cy = round(h * 0.84), bw = round(42.0 * sc);
        _prev.frame = CGRectMake(round(w / 2 - 46.0 * sc - bw / 2), cy - bw / 2, bw, bw);
        _play.frame = CGRectMake(round(w / 2 - bw / 2), cy - bw / 2, bw, bw);
        _next.frame = CGRectMake(round(w / 2 + 46.0 * sc - bw / 2), cy - bw / 2, bw, bw);
        [self setSymbol:@"backward.fill" size:22 on:_prev];
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:30 on:_play];
        [self setSymbol:@"forward.fill" size:22 on:_next];
        _prev.alpha = _next.alpha = 1.0;
        return;
    }
    _title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    _artist.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    _prev.alpha = _next.alpha = 1.0;
    _title.textColor = UIColor.whiteColor;

    if (row1) {
        CGFloat pd = round(h * 0.15);
        CGFloat a = h - pd * 2.0;
        _art.frame = CGRectMake(pd, pd, a, a);
        _art.layer.cornerRadius = a * 0.24;
        CGFloat d = a;
        _airBg.frame = CGRectMake(w - pd - d, pd, d, d);
        _airBg.layer.cornerRadius = d * 0.5;
        _route.frame = _airBg.frame;
        [self bringSubviewToFront:_route];
        CGFloat bw = round(d * 0.95);
        CGFloat nx = CGRectGetMinX(_airBg.frame) - 4.0 - bw;
        CGFloat px = nx - bw;
        CGFloat by = (h - bw) * 0.5;
        _play.frame = CGRectMake(px, by, bw, bw);
        _next.frame = CGRectMake(nx, by, bw, bw);
        _next.alpha = _playing ? 1.0 : 0.45;
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:d * 0.5 on:_play];
        [self setSymbol:@"forward.fill" size:d * 0.42 on:_next];
        CGFloat tx = pd + a + pd * 1.2, tw = MAX(40.0, px - 6.0 - tx);
        UIFont *tf = [UIFont systemFontOfSize:MIN(17.0, MAX(13.0, h * 0.25)) weight:UIFontWeightBold];
        UIFont *af = [UIFont systemFontOfSize:MIN(15.0, MAX(12.0, h * 0.21)) weight:UIFontWeightRegular];
        _title.font = tf; _artist.font = af;
        _title.textColor = _playing ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.35];
        _artist.hidden = !_playing;
        CGFloat th = ceil(tf.lineHeight), ah = ceil(af.lineHeight);
        if (_playing) {
            CGFloat y0 = (h - th - ah) * 0.5;
            _title.frame = CGRectMake(tx, y0, tw, th);
            _artist.frame = CGRectMake(tx, y0 + th, tw, ah);
        } else {
            _title.frame = CGRectMake(tx, (h - th) * 0.5, tw, th);
        }
        _pill.hidden = YES;
        return;
    }

    if (wideC) {
        CGFloat sc = MAX(1.0, MIN(h / 165.0, 2.0));
        CGFloat wp = 14.0 * sc;
        CGFloat a = h - wp * 2.0;
        _art.frame = CGRectMake(wp, wp, a, a);
        _art.layer.cornerRadius = 14.0 * sc + 5.0;
        CGFloat x = wp + a + wp, tw = w - x - wp;
        CGFloat d = round(43.0 * sc);   // 0.8.160: iOS reference airplay button is bigger (0.125 w)
        _airBg.frame = CGRectMake(w - wp - d, round(h * 0.225 - d * 0.5), d, d);
        _airBg.layer.cornerRadius = d * 0.5;
        UIImageSymbolConfiguration *ac = [UIImageSymbolConfiguration configurationWithPointSize:d * 0.4 weight:UIImageSymbolWeightMedium];
        UIImage *ai = [UIImage systemImageNamed:@"airplayaudio" withConfiguration:ac] ?: [UIImage systemImageNamed:@"airplay.audio" withConfiguration:ac];
        _airIcon.image = [ai imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        _airIcon.frame = _airBg.bounds;
        _route.frame = _airBg.frame;
        [self bringSubviewToFront:_route];
        _title.font = [UIFont systemFontOfSize:18.0 * sc weight:UIFontWeightBold];
        _artist.font = [UIFont systemFontOfSize:14.0 * sc weight:UIFontWeightRegular];
        _artist.hidden = NO;
        CGFloat textW = tw - d - 6.0 * sc;
        // 0.8.160: title sits lower like iOS (centre at 0.27 h); artist directly below
        CGFloat tlh = ceil(_title.font.lineHeight);
        _title.frame = CGRectMake(x, round(h * 0.27 - tlh * 0.5), textW, tlh);
        _artist.frame = CGRectMake(x, CGRectGetMaxY(_title.frame), textW, 18.0 * sc);
        CGFloat seekY = h - wp - 36.0 * sc;
        _seek.frame = CGRectMake(x, seekY, tw, 24.0);
        _elapsed.frame = CGRectMake(x, seekY + 22.0, 80.0, 14.0);
        _remaining.frame = CGRectMake(x + tw - 80.0, seekY + 22.0, 80.0, 14.0);
        CGFloat bw = 38.0 * sc, pbw = 46.0 * sc;
        CGFloat cy = round(h * 0.583);   // iOS reference: transport row centre at 0.583 h
        CGFloat mx = x + tw * 0.5;
        CGFloat step = MIN(tw * 0.32, bw * 2.0);
        _prev.frame = CGRectMake(mx - step - bw * 0.5, cy - bw * 0.5, bw, bw);
        _play.frame = CGRectMake(mx - pbw * 0.5, cy - pbw * 0.5, pbw, pbw);
        _next.frame = CGRectMake(mx + step - bw * 0.5, cy - bw * 0.5, bw, bw);
        [self setSymbol:@"backward.fill" size:19.0 * sc on:_prev];
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:28.0 * sc on:_play];
        [self setSymbol:@"forward.fill" size:19.0 * sc on:_next];
        // iOS: prev/next are dimmed while nothing is playing
        _prev.alpha = _next.alpha = _playing ? 1.0 : 0.38;
        _pill.hidden = YES;
        return;
    }

    if (!full) {
        CGFloat a = h - pad * 2;
        _art.frame = CGRectMake(pad, pad, a, a);
        _art.layer.cornerRadius = 14;
        CGFloat x = pad + a + 14, tw = w - x - pad;
        _title.frame = CGRectMake(x, pad + 4, tw, 20);
        _artist.frame = CGRectMake(x, pad + 25, tw, 18);
        CGFloat bw = 44, by = h - pad - 46;
        CGFloat total = bw * 3, bx = x + (tw - total) * 0.5;
        _prev.frame = CGRectMake(bx, by, bw, 44);
        _play.frame = CGRectMake(bx + bw, by, bw, 44);
        _next.frame = CGRectMake(bx + bw * 2, by, bw, 44);
        [self setSymbol:@"backward.fill" size:20 on:_prev];
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:26 on:_play];
        [self setSymbol:@"forward.fill" size:20 on:_next];
        return;
    }

    if (w > h * 1.25 && h >= 200.0) {
        CGFloat lp = h * 0.075;
        CGFloat lart = h - lp * 2.0;
        CGFloat sc = h / 330.0;
        _art.frame = CGRectMake(lp, lp, lart, lart);
        _art.layer.cornerRadius = 14.0;
        CGFloat rx = lp + lart + lp;
        CGFloat rw = w - rx - lp;
        _title.font = [UIFont systemFontOfSize:16.0 * sc weight:UIFontWeightBold];
        _artist.font = [UIFont systemFontOfSize:14.0 * sc weight:UIFontWeightRegular];
        _title.frame = CGRectMake(rx, lp, rw, 22.0 * sc);
        _artist.frame = CGRectMake(rx, lp + 22.0 * sc, rw, 18.0 * sc);
        CGFloat lseekY = h * 0.26;
        _seek.frame = CGRectMake(rx, lseekY, rw, 24.0);
        _elapsed.frame = CGRectMake(rx, lseekY + 22.0, 80.0, 14.0);
        _remaining.frame = CGRectMake(rx + rw - 80.0, lseekY + 22.0, 80.0, 14.0);
        CGFloat lbw = 72.0 * sc, lbx = rx + (rw - lbw * 3.0) * 0.5, lcy = h * 0.505;
        _prev.frame = CGRectMake(lbx, lcy - 28.0 * sc, lbw, 56.0 * sc);
        _play.frame = CGRectMake(lbx + lbw, lcy - 28.0 * sc, lbw, 56.0 * sc);
        _next.frame = CGRectMake(lbx + lbw * 2.0, lcy - 28.0 * sc, lbw, 56.0 * sc);
        [self setSymbol:@"backward.fill" size:28.0 * sc on:_prev];
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:36.0 * sc on:_play];
        [self setSymbol:@"forward.fill" size:28.0 * sc on:_next];
        CGFloat lvy = h * 0.76 - 12.0;
        _volLo.frame = CGRectMake(rx, lvy, 22.0, 24.0);
        _volHi.frame = CGRectMake(rx + rw - 22.0, lvy, 22.0, 24.0);
        _vol.frame = CGRectMake(rx + 30.0, lvy, rw - 60.0, 24.0);
        _vol.value = PACBigGetVolume();
        CGFloat lpw = 104.0, lph = 32.0;
        _pill.hidden = NO;
        _pill.frame = CGRectMake(rx + (rw - lpw) * 0.5, h * 0.88 - lph * 0.5, lpw, lph);
        _pill.layer.cornerRadius = lph * 0.5;
        _pillIcon.frame = CGRectMake(10.0, 0.0, 22.0, lph);
        _pillLbl.frame = CGRectMake(36.0, 0.0, lpw - 40.0, lph);
        return;
    }

    if (h >= 400.0) {
        pad = 24.0;
        CGFloat a = MIN(w - pad * 2, h - 262.0 - pad);
        a = MAX(a, 120.0);
        _art.frame = CGRectMake((w - a) * 0.5, pad, a, a);
        _art.layer.cornerRadius = 14.0;
        CGFloat tcy = h - 240.0;
        _title.frame = CGRectMake(pad, tcy - 11.0, w - pad * 2, 22.0);
        _artist.frame = CGRectMake(pad, tcy + 11.0, w - pad * 2, 18.0);
        CGFloat seekY2 = h - 196.0 - 12.0;
        _seek.frame = CGRectMake(pad, seekY2, w - pad * 2, 24.0);
        _elapsed.frame = CGRectMake(pad, seekY2 + 22.0, 80.0, 14.0);
        _remaining.frame = CGRectMake(w - pad - 80.0, seekY2 + 22.0, 80.0, 14.0);
        CGFloat bw2 = 72.0, bx2 = (w - bw2 * 3) * 0.5, tcy2 = h - 137.0;
        _prev.frame = CGRectMake(bx2, tcy2 - 28.0, bw2, 56.0);
        _play.frame = CGRectMake(bx2 + bw2, tcy2 - 28.0, bw2, 56.0);
        _next.frame = CGRectMake(bx2 + bw2 * 2, tcy2 - 28.0, bw2, 56.0);
        [self setSymbol:@"backward.fill" size:28 on:_prev];
        [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:36 on:_play];
        [self setSymbol:@"forward.fill" size:28 on:_next];
        CGFloat vy2 = h - 80.0 - 12.0;
        _volLo.frame = CGRectMake(pad, vy2, 22, 24);
        _volHi.frame = CGRectMake(w - pad - 22, vy2, 22, 24);
        _vol.frame = CGRectMake(pad + 30, vy2, w - pad * 2 - 60, 24);
        _vol.value = PACBigGetVolume();
        CGFloat pw = 104.0, ph = 34.0;
        _pill.frame = CGRectMake((w - pw) * 0.5, h - 40.0 - ph * 0.5, pw, ph);
        _pill.layer.cornerRadius = ph * 0.5;
        _pillIcon.frame = CGRectMake(10.0, 0.0, 22.0, ph);
        _pillLbl.frame = CGRectMake(36.0, 0.0, pw - 40.0, ph);
        return;
    }
    pad = 18.0;
    CGFloat volY = h - pad - 24;
    CGFloat transY = volY - 8 - 56;
    CGFloat seekY = transY - 6 - 34;
    CGFloat top = pad;
    BOOL big = NO;
    if (big) {
        CGFloat a = MIN(w - pad * 2, seekY - 70 - top);
        a = MAX(a, 120);
        _art.frame = CGRectMake((w - a) * 0.5, top, a, a);
        _art.layer.cornerRadius = 18;
        _title.frame = CGRectMake(pad, CGRectGetMaxY(_art.frame) + 10, w - pad * 2, 22);
        _artist.frame = CGRectMake(pad, CGRectGetMaxY(_art.frame) + 32, w - pad * 2, 18);
    } else {
        _art.frame = CGRectMake(pad, top, 64, 64);
        _art.layer.cornerRadius = 12;
        CGFloat x = pad + 64 + 12;
        _title.frame = CGRectMake(x, top + 11, w - x - pad, 22);
        _artist.frame = CGRectMake(x, top + 33, w - x - pad, 18);
    }
    _seek.frame = CGRectMake(pad, seekY, w - pad * 2, 24);
    _elapsed.frame = CGRectMake(pad, seekY + 22, 80, 14);
    _remaining.frame = CGRectMake(w - pad - 80, seekY + 22, 80, 14);
    CGFloat bw = 64, total = bw * 3, bx = (w - total) * 0.5;
    _prev.frame = CGRectMake(bx, transY, bw, 56);
    _play.frame = CGRectMake(bx + bw, transY, bw, 56);
    _next.frame = CGRectMake(bx + bw * 2, transY, bw, 56);
    [self setSymbol:@"backward.fill" size:26 on:_prev];
    [self setSymbol:_playing ? @"pause.fill" : @"play.fill" size:34 on:_play];
    [self setSymbol:@"forward.fill" size:26 on:_next];
    _volLo.frame = CGRectMake(pad, volY, 22, 24);
    _volHi.frame = CGRectMake(w - pad - 22, volY, 22, 24);
    _vol.frame = CGRectMake(pad + 30, volY, w - pad * 2 - 60, 24);
    _vol.value = PACBigGetVolume();
}

- (void)updateTimes {
    double e = _elapsedSec;
    if (_playing && _rate > 0 && _stamp && !_seek.dragging && CACurrentMediaTime() >= _holdUntil) {
        e += [[NSDate date] timeIntervalSinceDate:_stamp] * _rate;
    }
    if (_duration > 0) e = MIN(e, _duration);
    if (_duration <= 0) {
        // 0.8.160: nothing playing: dashes like iOS instead of 0:00
        _elapsed.text = @"–:––";
        _remaining.text = @"––:––";
    } else {
        _elapsed.text = PACBigTime(e, NO);
        _remaining.text = PACBigTime(_duration - e, YES);
    }
    if (!_seek.dragging && _duration > 0) _seek.value = e / _duration;
}
- (void)tick {
    [self updateTimes];
    if (!_vol.dragging && !_vol.hidden) _vol.value = PACBigGetVolume();
    [self refresh];   // 0.8.160au: every 0.5 s (was every 1 s) so a song change shows up quickly
}
- (void)refresh {
    void *h = PACBigMR();
    PACBigInfoFn get = h ? (PACBigInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo") : NULL;
    if (!get) return;
    __weak typeof(self) ws = self;
    get(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
        PACBigMusic *s = ws; if (!s) return;
        NSDictionary *d = (__bridge NSDictionary *)info;
        if (![d isKindOfClass:NSDictionary.class]) d = @{};
        NSString *title = d[@"kMRMediaRemoteNowPlayingInfoTitle"];
        NSString *artist = d[@"kMRMediaRemoteNowPlayingInfoArtist"];
        NSData *art = d[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
        id el = d[@"kMRMediaRemoteNowPlayingInfoElapsedTime"], du = d[@"kMRMediaRemoteNowPlayingInfoDuration"];
        id ra = d[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"], ts = d[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
        BOOL has = [title isKindOfClass:NSString.class] && title.length;
        s->_title.text = has ? title : PACBigNotPlayingText();
        s->_artist.text = [artist isKindOfClass:NSString.class] ? artist : @"";
        if (CACurrentMediaTime() >= s->_holdUntil) {
            s->_elapsedSec = [el respondsToSelector:@selector(doubleValue)] ? [el doubleValue] : 0;
            s->_stamp = [ts isKindOfClass:NSDate.class] ? ts : [NSDate date];
        }
        s->_duration = [du respondsToSelector:@selector(doubleValue)] ? [du doubleValue] : 0;
        s->_rate = [ra respondsToSelector:@selector(doubleValue)] ? [ra doubleValue] : 0;
        BOOL playing = has && s->_rate > 0;
        if (playing != s->_playing) { s->_playing = playing; [s setNeedsLayout]; }
        // v0.8.70: a new track whose artwork is not delivered yet must not keep showing the previous artwork.
        id alb = d[@"kMRMediaRemoteNowPlayingInfoAlbum"];
        NSString *key = has ? [NSString stringWithFormat:@"%@|%@|%@|%.0f", title, [artist isKindOfClass:NSString.class] ? artist : @"",
                               [alb isKindOfClass:NSString.class] ? alb : @"", s->_duration] : @"";
        BOOL trackChanged = ![key isEqualToString:s->_trackKey ?: @""];
        s->_trackKey = key;
        CFTimeInterval nowA = CACurrentMediaTime();
        if (trackChanged) {
            // 0.8.160au: the old artwork must never stay on a new song: drop it (and its tint) at once, remember what the old one was
            s->_prevArtHash = s->_artHash; s->_artHash = 0; s->_trackChangedAt = nowA;
            s->_art.image = nil;
            s->_artTint.backgroundColor = UIColor.clearColor;
        }
        if ([art isKindOfClass:NSData.class] && art.length) {
            NSUInteger hsh = art.hash ^ art.length;
            // MediaRemote sometimes still delivers the PREVIOUS song's artwork for a moment after the title changed: ignore it for ~1.5 s and look again
            BOOL stale = (s->_prevArtHash != 0 && hsh == s->_prevArtHash && (nowA - s->_trackChangedAt) < 1.5);
            if (stale) {
                __weak typeof(s) w3 = s;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [w3 refresh]; });
            } else if (hsh != s->_artHash || !s->_art.image) {
                UIImage *img = [UIImage imageWithData:art];
                if (img) {
                    s->_artHash = hsh;
                    s->_art.image = img; s->_art.contentMode = UIViewContentModeScaleAspectFill;
                    UIColor *tc = PACBigArtColor(img);
                    UIColor *to = tc ? [tc colorWithAlphaComponent:0.72] : UIColor.clearColor;
                    [UIView animateWithDuration:0.35 animations:^{ s->_artTint.backgroundColor = to; }];
                }
            }
        } else if (!has) {
            s->_art.image = nil; s->_artHash = 0;
            s->_artTint.backgroundColor = UIColor.clearColor;
        } else if (trackChanged) {
            // artwork usually arrives a moment after the title: look again shortly
            for (NSNumber *dly in @[@0.4, @1.0, @2.2]) {
                __weak typeof(s) w2 = s;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([dly doubleValue] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [w2 refresh]; });
            }
        }
        [s updateTimes];
    });
}
- (void)after { __weak typeof(self) ws = self; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ws refresh]; }); }
- (void)prevTap { if (gHapticsEnabled) Haptic(); PACBigSend(5, nil); [self after]; }
- (void)nextTap { if (gHapticsEnabled) Haptic(); PACBigSend(4, nil); [self after]; }
- (void)playTap {
    if (gHapticsEnabled) Haptic();
    PACBigSend(2, nil);
    _playing = !_playing;
    [self setNeedsLayout];
    [self after];
}
@end

#pragma mark - entry point

static void PACBigMask(UIView *host, UIView *keep, BOOL hide) {
    for (UIView *v in host.subviews) {
        if (v == keep || v.tag == kPACBigTag) continue;
        BOOL masked = [v.layer.mask.name isEqualToString:kPACBigMaskName];
        if (hide && !masked) {
            CALayer *mk = [CALayer layer];
            mk.name = kPACBigMaskName;
            v.layer.mask = mk;
        } else if (!hide && masked) {
            v.layer.mask = nil;
        }
    }
}

static const char kPACPlateMask = 0;

static void PACBigMaskPlate(UIView *s, BOOL hide) {
    BOOL has = objc_getAssociatedObject(s, &kPACPlateMask) != nil;
    if (hide && !has) {
        s.layer.mask = [CALayer layer];
        objc_setAssociatedObject(s, &kPACPlateMask, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (!hide && has) {
        s.layer.mask = nil;
        objc_setAssociatedObject(s, &kPACPlateMask, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static const char kPACPlateLGHidden = 0;

static void PACBigHideModuleMaterialEx(UIView *host, BOOL hide, BOOL includeLG) {
    CGFloat screenW = UIScreen.mainScreen.bounds.size.width;
    CGRect area = [host convertRect:host.bounds toView:nil];
    UIView *child = host;
    int up = 0;
    for (UIView *p = host.superview; p && up < 8; child = p, p = p.superview, up++) {
        for (UIView *s in p.subviews) {
            if (s == child || [s isKindOfClass:PACBigView.class]) continue;
            NSString *n = NSStringFromClass(s.class);
            if (!includeLG && PACCLIQGlassOn() && ([n hasPrefix:@"LG"] || [n isEqualToString:@"MTMaterialView"])) continue;
            if (!([n containsString:@"Material"] || [n containsString:@"Backdrop"] || [n containsString:@"Background"] ||
                  [n containsString:@"Blur"] || [n containsString:@"Platter"])) continue;
            CGRect f = [s convertRect:s.bounds toView:nil];
            if (f.size.width >= screenW * 0.97 || f.size.width < area.size.width * 0.8) continue;
            if (!CGRectIntersectsRect(f, area)) continue;
            PACBigMaskPlate(s, hide);
            if (includeLG && [n hasPrefix:@"LG"]) {
                if (hide && !s.hidden) {
                    s.hidden = YES;
                    objc_setAssociatedObject(s, &kPACPlateLGHidden, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                } else if (!hide && objc_getAssociatedObject(s, &kPACPlateLGHidden)) {
                    s.hidden = NO;
                    objc_setAssociatedObject(s, &kPACPlateLGHidden, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
        }
    }
}

#pragma mark - artwork light on the ORIGINAL Music 2x2 module (0.8.160bb)

static const NSInteger kPACStockGlowTag = 190777;
static UIView *PACStockGlowContainer(UIView *host);

@interface PACStockGlow : PACArtGlow
@property (nonatomic, weak) UIView *host;
@property (nonatomic, weak) UIImage *lastImage;
- (void)scan;
@end
@implementation PACStockGlow {
    NSTimer *_t;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_t invalidate]; _t = nil;
    if (self.window) {
        __weak PACStockGlow *ws = self;
        _t = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { [ws scan]; }];
        [[NSRunLoop mainRunLoop] addTimer:_t forMode:NSRunLoopCommonModes];
        [self scan];
    }
}
- (void)dealloc { [_t invalidate]; }
- (void)scan {
    UIView *h = self.host;
    UIView *cont = h ? PACStockGlowContainer(h) : nil;
    if (!h || !cont || self.superview != h || !self.window) return;
    self.hidden = gCCAModuleExpanded;   // hidden while the module is opened (the big card is shown then)
    if (self.hidden) return;
    NSMutableArray *ivs = [NSMutableArray array];
    PACBigCollect(h, UIImageView.class, 0, ivs);
    UIImageView *best = nil;
    for (UIImageView *iv in ivs) {
        if (!iv.image || iv.superview == self) continue;
        CGFloat w = iv.bounds.size.width, hh = iv.bounds.size.height;
        if (w < 20.0 || hh < 20.0 || fabs(w - hh) > 6.0) continue;   // square artwork (the log showed its frame can sit off-screen in the 2x2 layout, so only the image is used, not its position)
        if (!best || w > best.bounds.size.width) best = iv;
    }
    [h sendSubviewToBack:self];
    self.frame = [h convertRect:cont.bounds fromView:cont];   // exactly the visible card, wherever the module view sits
    self.layer.cornerRadius = cont.layer.cornerRadius > 0.5 ? cont.layer.cornerRadius : 33.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;
    if (!best) { if (self.lastImage) { self.lastImage = nil; self.backgroundColor = UIColor.clearColor; } return; }
    CGSize S = self.bounds.size;
    [self glowAroundRect:CGRectMake(S.width * 0.09, S.height * 0.09, S.width * 0.30, S.height * 0.30)];   // top-left, where the 2x2 artwork sits
    if (best.image != self.lastImage) {
        self.lastImage = best.image;
        UIColor *c = PACBigArtColor(best.image);
        self.backgroundColor = c ? [c colorWithAlphaComponent:0.72] : UIColor.clearColor;
    }
}
@end

static UIView *PACStockGlowContainer(UIView *host) {
    Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
    UIView *c = host;
    while (c && cc && ![c isKindOfClass:cc]) c = c.superview;
    return c ?: host;
}

static void PACStockGlowSet(UIView *host, BOOL on) {
    // 0.8.160bh: the light lives in the module view (ABOVE the module's own material, which hid it in 160bg) but is sized / clipped to the visible card (the container)
    PACStockGlow *g = (PACStockGlow *)[host viewWithTag:kPACStockGlowTag];
    UIView *cont0 = PACStockGlowContainer(host);
    if (cont0 != host) [[cont0 viewWithTag:kPACStockGlowTag] removeFromSuperview];   // the 160bg placement
    if (!on) { [g removeFromSuperview]; return; }
    if (g) return;
    g = [PACStockGlow new];
    g.tag = kPACStockGlowTag;
    g.userInteractionEnabled = NO;
    g.host = host;
    g.radiusFrac = 0.45;   // the original 2x2: the light stays in the top-left, around the artwork only
    g.frame = host.bounds;
    [host insertSubview:g atIndex:0];
}

void PACCBigStyle(UIViewController *m, NSString *mid, NSUInteger w, NSUInteger h, BOOL expanded) {
    PACCCrumb("PACCBigStyle");
    UIView *host = m.view;
    if (!host) return;
    int kind = PACCBigKind(mid);
    UIView *existing = [host viewWithTag:kPACBigTag];
    BOOL big = NO;
    if (kind == 1) big = (w >= 4 && h >= 4);
    else if (kind == 2) big = (w >= 4) || (w >= 2 && h >= 2 && !(w == 2 && h == 2));
    // 0.8.151: tapping the Music module (stock expanded view) shows our own full 4x7 Music card inside it instead
    BOOL musicExp = (kind == 2 && expanded && gEnabled);
    if (musicExp) big = YES;
    // 0.8.160bb: the original Music 2x2 module gets the artwork light; every other case removes it
    if (!expanded) PACStockGlowSet(host, kind == 2 && !big && gEnabled);   // 0.8.160bm: untouched while expanded: it only hides itself, so it is back when the module closes
    if ((expanded && !musicExp) || !big || !gEnabled || PACCBigKind(mid) == 0 ||
        host.bounds.size.width < 60 || host.bounds.size.height < 40) {
        if (existing) {
            [existing removeFromSuperview];
            PACBigMask(host, nil, NO);
        }
        if (kind && !(expanded && kind == 1)) PACBigHideModuleMaterialEx(host, NO, YES);
        return;
    }
    PACBigHideModuleMaterialEx(host, YES, !(PACCLIQGlassOn() && PACCLIQViewHasLG(host)));

    UIView *bv = existing;
    Class want = (kind == 1) ? PACBigConn.class : PACBigMusic.class;
    if (bv && ![bv isKindOfClass:want]) { [bv removeFromSuperview]; bv = nil; }
    if (!bv) {
        bv = [[want alloc] initWithFrame:host.bounds];
        bv.alpha = 0;
        [host addSubview:bv];
        PACBigAnimateBlur(bv, 14.0, 0.0, 0.32, 0.12, YES);
        [UIView animateWithDuration:0.24 delay:0.12 options:UIViewAnimationOptionCurveEaseOut animations:^{ bv.alpha = 1; } completion:nil];
    }
    PACBigMask(host, bv, YES);
    if (host.subviews.lastObject != bv) [host bringSubviewToFront:bv];
    CGRect wantFrame = host.bounds;
    if ((kind == 1 || kind == 2) && h >= 6) {
        wantFrame = PACCBigOutset(kind, wantFrame);
        host.clipsToBounds = NO;
    }
    if (musicExp) {
        // the expanded host is the whole screen: the Music card is the 4x7 size (342 x 600) centred in it, not stretched over everything
        CGFloat hw = CGRectGetWidth(host.bounds), hh = CGRectGetHeight(host.bounds);
        CGFloat wr = PACCConnScale();   // 0.8.160s: same scale as the page card (grid width based)
        CGFloat cw = MIN(342.0 * wr, hw), ch = MIN(600.0 * wr, hh);
        wantFrame = CGRectMake((hw - cw) * 0.5, (hh - ch) * 0.5, cw, ch);
    }
    if (!CGRectEqualToRect(bv.frame, wantFrame)) bv.frame = wantFrame;
    bv.userInteractionEnabled = !gEditModeActive;

    if (kind == 1) {
        PACBigConn *c = (PACBigConn *)bv;
        c.apple = host;
        [c refresh];
    } else {
        PACBigMusic *p = (PACBigMusic *)bv;
        BOOL compact = (h < 4) && !musicExp;
        if (p.compact != compact) { p.compact = compact; [p setNeedsLayout]; }
    }
}

#pragma mark - stand-alone copies (a second Connectivity or Music on another page)

static void PACBigDropPlatter(UIView *root, UIView *mine) {
    for (UIView *host in @[root ?: UIView.new, mine ?: UIView.new]) {
        for (UIView *v in [host.subviews copy]) {
            if (v.tag == 190001) { v.layer.filters = nil; [v removeFromSuperview]; }
        }
    }
}

static const char kPACOuterHiddenKey = 0;

static BOOL PACBigHoldsContainer(UIView *v, int depth) {
    static Class cc; if (!cc) cc = NSClassFromString(@"CCUIContentModuleContainerView");
    if (cc && [v isKindOfClass:cc]) return YES;
    if (depth <= 0) return NO;
    for (UIView *s in v.subviews) if (PACBigHoldsContainer(s, depth - 1)) return YES;
    return NO;
}

// 0.8.160: panels (stock material, LiquidAss, our own glass) that sit OUTSIDE the module container but behind the opened Connectivity
static void PACBigOuterPlates(UIView *mine, BOOL hide) {
    if (!mine) return;
    if (hide && PACCLandscapeNow()) return;   // landscape: never touch plates (they were the whole CC backdrop)
    Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
    UIView *container = mine.superview;
    while (container && cc && ![container isKindOfClass:cc]) container = container.superview;
    if (!container) return;
    UIView *root = mine.superview ?: mine;
    CGRect mf = [root convertRect:root.bounds toView:nil];
    CGFloat screenW = UIScreen.mainScreen.bounds.size.width;
    UIView *child = container;
    int up = 0;
    for (UIView *p = container.superview; p && up < 10; child = p, p = p.superview, up++) {
        for (UIView *s in p.subviews) {
            if (s == child) continue;
            BOOL flagged = objc_getAssociatedObject(s, &kPACOuterHiddenKey) != nil;
            if (!hide) {
                if (flagged) { s.hidden = NO; objc_setAssociatedObject(s, &kPACOuterHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
                continue;
            }
            if (s.hidden) continue;
            NSString *n = NSStringFromClass(s.class);
            if (!([n containsString:@"Material"] || [n containsString:@"Backdrop"] || [n containsString:@"Background"] ||
                  [n containsString:@"Blur"] || [n containsString:@"Platter"] || [n containsString:@"Glass"] ||
                  [n hasPrefix:@"LG"] || [n containsString:@"VisualEffect"])) continue;
            CGRect f = [s convertRect:s.bounds toView:nil];
            if (f.size.width >= screenW * 0.97) continue;
            CGRect in = CGRectIntersection(f, mf);
            if (CGRectIsNull(in) || in.size.width * in.size.height < mf.size.width * mf.size.height * 0.5) continue;
            if (f.size.width * f.size.height > mf.size.width * mf.size.height * 1.8) continue;   // only panels about the size of the card, never a backdrop
            if (PACBigHoldsContainer(s, 4)) continue;
            s.hidden = YES;
            objc_setAssociatedObject(s, &kPACOuterHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static NSTimer *sPACBigPlateTimer;

static const char kPACChromeKey = 0;
static const char kPACHiddenKey = 0;

void PACCBigStripContainer(UIView *container) {
    if (!container) return;
    UIView *mine = [container viewWithTag:190200];
    BOOL strip = (mine && !mine.hidden && mine.window);
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:container];
    while (queue.count) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0];
        if (v == mine) continue;
        [queue addObjectsFromArray:v.subviews];
        CALayer *l = v.layer;
        NSDictionary *saved = objc_getAssociatedObject(l, &kPACChromeKey);
        if (strip) {
            if (!saved) {
                id bgObj = l.backgroundColor ? (__bridge id)l.backgroundColor : (id)NSNull.null;
                saved = @{@"bg": bgObj,
                          @"f": l.filters ?: NSNull.null,
                          @"bf": l.backgroundFilters ?: NSNull.null,
                          @"bw": @(l.borderWidth), @"so": @(l.shadowOpacity)};
                objc_setAssociatedObject(l, &kPACChromeKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            l.backgroundColor = NULL; l.filters = nil; l.backgroundFilters = nil; l.borderWidth = 0; l.shadowOpacity = 0;
            NSString *cn = NSStringFromClass(v.class);
            BOOL plate = [cn containsString:@"Material"] || [cn containsString:@"Backdrop"] || [cn containsString:@"LGLive"] ||
                         [cn containsString:@"Platter"] || [cn containsString:@"Background"] || [cn containsString:@"PACCLIQGlass"] ||
                         [cn hasPrefix:@"LG"] || [cn containsString:@"Specular"] || [cn containsString:@"Glass"] || [cn containsString:@"Blur"] || [cn isEqualToString:@"UIVisualEffectView"];
            if (plate && ![mine isDescendantOfView:v] && !v.hidden) {
                v.hidden = YES;
                objc_setAssociatedObject(v, &kPACHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } else {
            if (saved) {
                id bg = saved[@"bg"], f = saved[@"f"], bf = saved[@"bf"];
                l.backgroundColor = (bg == NSNull.null) ? NULL : (__bridge CGColorRef)bg;
                l.filters = (f == NSNull.null) ? nil : f;
                l.backgroundFilters = (bf == NSNull.null) ? nil : bf;
                l.borderWidth = [saved[@"bw"] doubleValue];
                l.shadowOpacity = [saved[@"so"] floatValue];
                objc_setAssociatedObject(l, &kPACChromeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (objc_getAssociatedObject(v, &kPACHiddenKey)) {
                v.hidden = NO;
                objc_setAssociatedObject(v, &kPACHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

void PACCBigConfigureExpanded(UIViewController *controller, BOOL expanded) {
    UIView *root = controller.view;
    if (!root) return;
    PACBigConn *mine = (PACBigConn *)[root viewWithTag:190200];
    Class L = NSClassFromString(@"CCUILabeledRoundButton");
    NSMutableArray *found = [NSMutableArray array];
    if (L) PACBigCollect(root, L, 0, found);
    if (!expanded) {
        if (mine && !mine.hidden) {
            PACBigHideModuleMaterialEx(root, NO, YES);
            PACBigOuterPlates(mine, NO);
            mine.hidden = YES;
            UIView *c = root.superview; Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
            while (c && cc && ![c isKindOfClass:cc]) c = c.superview;
            PACCBigStripContainer(c);
        }
        mine.hidden = YES;
        for (UIView *b in found) if (objc_getAssociatedObject(b, "pacHidden")) { b.alpha = 1.0; objc_setAssociatedObject(b, "pacHidden", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        return;
    }
    if (!mine) {
        mine = [[PACBigConn alloc] initWithFrame:CGRectZero];
        mine.tag = 190200;
        [root addSubview:mine];
    }
    BOOL pacFirstShow = (mine.hidden || !mine.window);   // 0.8.160da: the card shows up now (opening the menu): it grows in with a spring instead of appearing
    mine.apple = root;
    mine.hidden = NO;
    {
        static NSString *lastSize;
        NSString *sz = [NSString stringWithFormat:@"expanded root %@ container %@ window %.0f", NSStringFromCGRect(root.bounds),
                        NSStringFromCGRect(root.superview.bounds), root.window.bounds.size.height];
        if (![sz isEqualToString:lastSize]) { lastSize = sz; PACCSizeLog(sz); }
    }
    PACBigHideModuleMaterialEx(root, YES, YES);
    PACBigDropPlatter(root, mine);
    {
        __weak UIView *wroot = root;
        for (NSNumber *d in @[@0.15, @0.5, @1.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIView *r = wroot;
                UIView *m2 = r ? [r viewWithTag:190200] : nil;
                if (r && m2 && !m2.hidden && m2.window) { PACBigHideModuleMaterialEx(r, YES, YES); PACBigDropPlatter(r, (PACBigConn *)m2); }
            });
        }
    }
    {
        __weak PACBigConn *wm = mine;
        [sPACBigPlateTimer invalidate];
        sPACBigPlateTimer = [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *t) {
            PACBigConn *m = wm;
            if (!m || m.hidden || !m.window) { [t invalidate]; if (sPACBigPlateTimer == t) sPACBigPlateTimer = nil; return; }
            UIView *c = m.superview.superview; Class cc2 = NSClassFromString(@"CCUIContentModuleContainerView");
            while (c && cc2 && ![c isKindOfClass:cc2]) c = c.superview;
            PACCBigStripContainer(c);
            PACBigOuterPlates(m, YES);
        }];
    }
    static CFTimeInterval sPACBigOpenAnimUntil;
    BOOL pacOpening = (!pacFirstShow && CACurrentMediaTime() < sPACBigOpenAnimUntil);
    if (pacOpening) {   // 0.8.160db: the host resizes 346x451 -> 342x600 while the card springs in (log): keep the card on the host size without touching its transform
        mine.bounds = CGRectMake(0, 0, root.bounds.size.width, root.bounds.size.height);
        mine.center = CGPointMake(CGRectGetMidX(root.bounds), CGRectGetMidY(root.bounds));
    }
    if (!pacOpening) {
    mine.transform = CGAffineTransformIdentity;
    mine.frame = root.bounds;
    // 0.8.160: pages show the modules scaled (PACSS); the opened Connectivity gets the same scale so its tiles are the same size as the 4x7 page module
    CGAffineTransform pacFinal = PACCLandscapeNow() ? CGAffineTransformIdentity : CGAffineTransformMakeScale(PACSS(), PACSS());
    if (pacFirstShow) {
        // 0.8.160da: same timing as the iOS 18 tweak (expandModuleView: UIViewPropertyAnimator, 0.4 s, damping ratio 0.85): the content starts small and transparent, springs to full size
        sPACBigOpenAnimUntil = CACurrentMediaTime() + 0.45;
        mine.alpha = 0.0;
        mine.transform = CGAffineTransformScale(pacFinal, 0.55, 0.55);
        __weak PACBigConn *wmine = mine;
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ wmine.transform = pacFinal; } completion:nil];
        [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ wmine.alpha = 1.0; } completion:nil];
    } else {
        mine.alpha = 1.0;
        mine.transform = pacFinal;
    }
    }
    {
        UIView *c = root.superview; Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
        while (c && cc && ![c isKindOfClass:cc]) c = c.superview;
        PACCBigStripContainer(c);
    }
    [root bringSubviewToFront:mine];
    for (UIView *b in found) {
        if (b.alpha != 0.0) { b.alpha = 0.0; objc_setAssociatedObject(b, "pacHidden", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    }
}

UIView *PACCBigNewClone(int kind) {
    if (kind == 1) return [[PACBigConn alloc] initWithFrame:CGRectZero];
    if (kind == 3) return [[PACBigToggle alloc] initWithFrame:CGRectZero];
    PACBigMusic *m = [[PACBigMusic alloc] initWithFrame:CGRectZero];
    m.standalone = YES;
    return m;
}

UIControl *PACCBigFindRound(UIView *apple, NSString *key) {
    Class L = NSClassFromString(@"CCUILabeledRoundButton");
    if (!L || !apple) return nil;
    NSMutableArray *found = [NSMutableArray array];
    PACBigCollect(apple, L, 0, found);
    for (UIView *b in found) {
        id t = PACBigKV(b, @"title");
        NSString *title = [t isKindOfClass:NSString.class] ? t : @"";
        if (!title.length) {
            NSMutableArray *labels = [NSMutableArray array];
            PACBigCollect(b, UILabel.class, 0, labels);
            for (UILabel *lb in labels) if (lb.text.length) { title = lb.text; break; }
        }
        if (![PACBigKey(title) isEqualToString:key]) continue;
        id rb = PACBigKV(b, @"buttonView");
        UIControl *round = [rb isKindOfClass:UIControl.class] ? rb : nil;
        if (!round) {
            NSMutableArray *all = [NSMutableArray array];
            PACBigCollect(b, UIControl.class, 0, all);
            for (UIControl *c in all) if ([NSStringFromClass(c.class) containsString:@"RoundButton"]) { round = c; break; }
        }
        return round;
    }
    return nil;
}

void PACCBigSetToggleMid(UIView *v, NSString *mid) {
    if (![v isKindOfClass:PACBigToggle.class]) return;
    NSString *k = [mid substringFromIndex:MIN(mid.length, (NSUInteger)12)];
    if (![k isEqualToString:((PACBigToggle *)v).key]) ((PACBigToggle *)v).key = k;
}

void PACCBigConfigureClone(UIView *v, int kind, NSUInteger w, NSUInteger h, UIView *apple) {
    if (kind == 3 && [v isKindOfClass:PACBigToggle.class]) {
        PACBigToggle *t = (PACBigToggle *)v;
        if (t.apple != apple) t.apple = apple;
    } else if (kind == 1 && [v isKindOfClass:PACBigConn.class]) {
        PACBigConn *c = (PACBigConn *)v;
        if (c.apple != apple) c.apple = apple;
    } else if (kind == 2 && [v isKindOfClass:PACBigMusic.class]) {
        PACBigMusic *p = (PACBigMusic *)v;
        BOOL compact = (h < 4);
        if (p.compact != compact) { p.compact = compact; [p setNeedsLayout]; }
    }
    v.layer.cornerCurve = kCACornerCurveContinuous;
}


#pragma mark - 2x2 Now Playing: Apple's own views laid out like iOS 26 (as ControlCenter26 does with the MRU views)

static BOOL PACMRUTile(UIView *v, CGSize *outSize) {
    return NO;
    if (!gEnabled) return NO;
    Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
    int up = 0;
    for (UIView *p = v.superview; p && up < 16; p = p.superview, up++) {
        if (cc && [p isKindOfClass:cc]) {
            CGSize z = p.bounds.size;
            if (z.width >= 100 && z.width <= 260 && z.height >= 100 && z.height <= 260) { if (outSize) *outSize = z; return YES; }
            return NO;
        }
    }
    return NO;
}

static id PACMRUIvar(id obj, NSString *name) {
    @try { return [obj valueForKey:name]; } @catch (...) { return nil; }
}

%hook MRUNowPlayingView
- (void)layoutSubviews {
    %orig;
    CGSize z;
    if (!PACMRUTile((UIView *)self, &z)) return;
    CGRect b = ((UIView *)self).bounds;
    UIView *header = PACMRUIvar(self, @"_headerView");
    UIView *transport = PACMRUIvar(self, @"_transportControlsView");
    for (NSString *n in @[@"_timeControlsView", @"_volumeControlsView"]) {
        UIView *v = PACMRUIvar(self, n);
        if ([v isKindOfClass:UIView.class]) v.hidden = YES;
    }
    if ([header isKindOfClass:UIView.class]) header.frame = b;
    if ([transport isKindOfClass:UIView.class]) {
        CGFloat bh = floor(b.size.width * 0.22);
        transport.frame = CGRectMake(0, b.size.height * 0.82 - bh * 0.5, b.size.width, bh);
    }
}
%end

%hook MRUNowPlayingHeaderView
- (void)layoutSubviews {
    %orig;
    CGSize z;
    if (!PACMRUTile((UIView *)self, &z)) return;
    CGFloat w = ((UIView *)self).bounds.size.width, h = ((UIView *)self).bounds.size.height;
    CGFloat art = floor(w * 0.332), left = floor(w * 0.104), top = floor(h * 0.107), air = floor(w * 0.26);
    UIView *artwork = PACMRUIvar(self, @"_artworkView");
    UIView *route = PACMRUIvar(self, @"_routingButton");
    UIView *label = PACMRUIvar(self, @"_labelView");
    if ([artwork isKindOfClass:UIView.class]) {
        artwork.frame = CGRectMake(left, top, art, art);
        artwork.layer.cornerRadius = art * 0.24;
        artwork.layer.cornerCurve = kCACornerCurveContinuous;
        artwork.layer.masksToBounds = YES;
    }
    if ([route isKindOfClass:UIView.class]) {
        route.frame = CGRectMake(w - left - air, top, air, air);
        route.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14];
        route.layer.cornerRadius = air * 0.5;
        route.layer.masksToBounds = YES;
    }
    if ([label isKindOfClass:UIView.class]) {
        CGFloat tx = floor(w * 0.12);
        label.frame = CGRectMake(tx, floor(h * 0.59) - w * 0.1, w - tx - left, w * 0.2);
    }
}
%end

%hook MRUArtworkView
- (void)layoutSubviews {
    %orig;
    CGSize z;
    if (!PACMRUTile((UIView *)self, &z)) return;
    UIView *v = (UIView *)self;
    for (UIView *sub in v.subviews) {
        if (![NSStringFromClass(sub.class) hasPrefix:@"MRU"] && ![sub isKindOfClass:UIImageView.class]) continue;
        sub.frame = v.bounds;
    }
    v.layer.cornerRadius = v.bounds.size.width * 0.24;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.layer.masksToBounds = YES;
}
%end

static void PACMRUApplyTile(UIView *v) {
    CGSize z;
    if (!PACMRUTile(v, &z)) return;
    NSMutableArray<UIView *> *btns = [NSMutableArray array];
    for (UIView *sub in v.subviews) if ([NSStringFromClass(sub.class) hasPrefix:@"MRUTransportButton"] && !sub.hidden) [btns addObject:sub];
    if (btns.count != 3) return;
    [btns sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return CGRectGetMidX(a.frame) < CGRectGetMidX(b.frame) ? NSOrderedAscending : NSOrderedDescending;
    }];
    CGFloat w = v.bounds.size.width, h = v.bounds.size.height;
    CGFloat bw = floor(w * 0.26);
    NSArray<NSNumber *> *cxs = @[@(w * 0.23), @(w * 0.508), @(w * 0.77)];   // 0.8.160: prev/next 6 pt further from play
    [UIView performWithoutAnimation:^{
        for (int i = 0; i < 3; i++) {
            [btns[i].layer removeAllAnimations];
            btns[i].transform = CGAffineTransformIdentity;
            btns[i].frame = CGRectMake(cxs[i].doubleValue - bw * 0.5, (h - MIN(h, bw)) * 0.5, bw, MIN(h, bw));
            CGFloat bs2 = (i == 1) ? 0.7 : 0.4;
            btns[i].transform = CGAffineTransformMakeScale(bs2, bs2);
        }
    }];
}

%hook MRUNowPlayingTransportControlsView
- (void)layoutSubviews {
    %orig;
    UIView *v = (UIView *)self;
    PACMRUApplyTile(v);
    __weak UIView *wv = v;
    for (NSNumber *d in @[@0.05, @0.2, @0.5, @0.9]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *sv = wv;
            if (sv) PACMRUApplyTile(sv);
        });
    }
}
%end

// Master switch: when "Enabled" is off nothing of this file is hooked (takes effect after a respring).
%ctor {
    @autoreleasepool {
        LoadPrefs();
        if (gEnabled) %init(_ungrouped);
    }
}
