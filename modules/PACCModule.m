
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#ifndef PACC_KIND
#define PACC_KIND 0
#endif

@interface PACC_VC_CLASS : UIViewController
@end

@interface PACC_MODULE : NSObject
@property (nonatomic, strong) id contentModuleContext;
@property (nonatomic, strong) PACC_VC_CLASS *controller;
- (UIViewController *)contentViewController;
- (UIViewController *)backgroundViewController;
@end

__attribute__((unused)) static UIImage *PACCModPNG(NSString *name) {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    Dl_info info;
    if (dladdr((const void *)&PACCModPNG, &info) && info.dli_fname) {
        NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
        NSString *lib = [[[dir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        [dirs addObject:[lib stringByAppendingPathComponent:@"Application Support/CCock26/Glyphs"]];
    }
    [dirs addObject:@"/var/jb/Library/Application Support/CCock26/Glyphs"];
    [dirs addObject:@"/Library/Application Support/CCock26/Glyphs"];
    for (NSString *d in dirs) {
        NSData *data = [NSData dataWithContentsOfFile:[d stringByAppendingPathComponent:[name stringByAppendingString:@"@3x.png"]]];
        if (!data) continue;
        UIImage *img = [UIImage imageWithData:data scale:3.0];
        if (img) return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    return nil;
}

#if PACC_KIND == 0 || PACC_KIND == 1
// 0.8.160: same drawn glyphs as the opened Connectivity card (pill bars / round capped arcs with a small wedge)
static UIImage *PACCModDrawn(CGFloat pt) {
#if PACC_KIND == 1
    pt *= 1.12;   // 0.8.160: Cellular module glyph 12 percent bigger
#else
    pt *= 1.18;   // 0.8.160: Wi-Fi module glyph 18 percent bigger
#endif
#if PACC_KIND == 0
    pt += 5.0;
#endif
    CGFloat s = ceil(pt * 1.4);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s) format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [UIColor.blackColor setStroke];
        [UIColor.blackColor setFill];
#if PACC_KIND == 1
        CGFloat bw = s * 0.14, gap = s * 0.07, x0 = (s - (bw * 4.0 + gap * 3.0)) * 0.5;
        CGFloat hs[4] = {0.20, 0.31, 0.41, 0.52};
        CGFloat base = s * 0.5 + s * 0.26;
        for (int i = 0; i < 4; i++) {
            CGFloat h = s * hs[i];
            CGRect r = CGRectMake(x0 + i * (bw + gap), base - h, bw, h);
            [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:bw * 0.5] fill];
        }
#else
        CGPoint c = CGPointMake(s * 0.5, s * 0.72);
        CGFloat radii[2] = {0.27, 0.455};
        for (int i = 0; i < 2; i++) {
            CGFloat half = (i == 0) ? 40.0 : 42.0;   // 0.8.160: curve +2 degrees; the inner line is the shorter one so it fits the wedge
            UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:c radius:s * radii[i]
                                                            startAngle:(270.0 - half) * M_PI / 180.0 endAngle:(270.0 + half) * M_PI / 180.0 clockwise:YES];
            arc.lineWidth = s * 0.10; arc.lineCapStyle = kCGLineCapRound;
            [arc stroke];
        }
        UIBezierPath *wedge = [UIBezierPath bezierPath];
        CGPoint wc = CGPointMake(c.x, c.y - s * 0.01);
        [wedge moveToPoint:CGPointMake(wc.x + s * 0.012 * cos(220.0 * M_PI / 180.0), wc.y + s * 0.012 * sin(220.0 * M_PI / 180.0))];
        [wedge addArcWithCenter:wc radius:s * 0.095 startAngle:220.0 * M_PI / 180.0 endAngle:320.0 * M_PI / 180.0 clockwise:YES];
        [wedge addArcWithCenter:wc radius:s * 0.012 startAngle:320.0 * M_PI / 180.0 endAngle:220.0 * M_PI / 180.0 clockwise:NO];   // blunt end, not a sharp tip
        [wedge closePath];
        wedge.lineWidth = s * 0.06; wedge.lineJoinStyle = kCGLineJoinRound;
        [wedge fill]; [wedge stroke];
#endif
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}
#endif

static UIImage *PACCModGlyph(CGFloat pt) {
#if PACC_KIND == 0 || PACC_KIND == 1
    return PACCModDrawn(pt);
#endif
    __unused UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
#if PACC_KIND == 0
    UIImage *i = [UIImage systemImageNamed:@"wifi" withConfiguration:cfg];
#elif PACC_KIND == 1
    UIImage *i = PACCModPNG(@"cellularbars");
    if (i) {
        // the bundled bars glyph looked too small in the Cellular Data module: draw it 41.75% bigger (1.35 x 1.05, +5% in 0.8.160)
        const CGFloat k = 1.4175;
        CGSize sz = CGSizeMake(i.size.width * k, i.size.height * k);
        UIImage *src = [i imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        i = [[[UIGraphicsImageRenderer alloc] initWithSize:sz] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [src drawInRect:CGRectMake(0, 0, sz.width, sz.height)];
        }];
    }
    if (!i) i = [UIImage systemImageNamed:@"cellularbars" withConfiguration:cfg] ?:
                [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right" withConfiguration:cfg];
#elif PACC_KIND == 3
    UIImage *i = PACCModPNG(@"personalhotspot");
#elif PACC_KIND == 4
    UIImage *i = [UIImage systemImageNamed:@"airplane" withConfiguration:cfg];
#else
    UIImage *i = nil;
#endif
    if (i) return [i imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    CGFloat s = ceil(pt * 1.4);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(s, s)];
    UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [UIColor.blackColor setStroke];
        [UIColor.blackColor setFill];
#if PACC_KIND == 2
        CGPoint p[6] = {{0.22,0.30},{0.76,0.72},{0.50,0.94},{0.50,0.06},{0.76,0.28},{0.22,0.70}};
        UIBezierPath *path = [UIBezierPath bezierPath];
        for (int k = 0; k < 6; k++) {
            CGPoint q = CGPointMake(s * (0.1 + 0.8 * p[k].x), s * (0.06 + 0.88 * p[k].y));
            if (k == 0) [path moveToPoint:q]; else [path addLineToPoint:q];
        }
        path.lineWidth = s * 0.085; path.lineCapStyle = kCGLineCapRound; path.lineJoinStyle = kCGLineJoinRound;
        [path stroke];
#else
        CGPoint c = CGPointMake(s * 0.5, s * 0.5);
        UIBezierPath *ring = [UIBezierPath bezierPathWithArcCenter:c radius:s * 0.11 startAngle:0 endAngle:2 * M_PI clockwise:YES];
        ring.lineWidth = s * 0.085; [ring stroke];
        CGFloat radii[2] = {0.27, 0.43};
        for (int k = 0; k < 2; k++) {
            UIBezierPath *arc = [UIBezierPath bezierPathWithArcCenter:c radius:s * radii[k]
                                                            startAngle:125.0 * M_PI / 180.0 endAngle:415.0 * M_PI / 180.0 clockwise:YES];
            arc.lineWidth = s * 0.085; arc.lineCapStyle = kCGLineCapRound;
            [arc stroke];
        }
#endif
    }];
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIColor *PACCModOnColor(void) {
#if PACC_KIND == 1 || PACC_KIND == 3
    return [UIColor colorWithRed:0.2 green:0.78 blue:0.35 alpha:1];
#elif PACC_KIND == 4
    return [UIColor colorWithRed:1.0 green:0.584 blue:0.0 alpha:1];   // iOS 26 Airplane Mode orange
#else
    return [UIColor colorWithRed:0.25 green:0.74 blue:1.0 alpha:1];   // same blue as the Volume glyph
#endif
}

@implementation PACC_VC_CLASS {
    UIView *_fill;
    UIImageView *_glyph;
    UILabel *_title;
    UILabel *_sub;
    NSTimer *_timer;
    NSInteger _last;
}

+ (void)load {
    Protocol *p = objc_getProtocol("CCUIContentModuleContentViewController");
    if (p && !class_conformsToProtocol(self, p)) class_addProtocol(self, p);
}

- (void)loadView {
    UIView *v = [UIView new];
    v.backgroundColor = UIColor.clearColor;
    _fill = [UIView new];
    _fill.userInteractionEnabled = NO;
    _fill.alpha = 0.0;
    _fill.layer.cornerCurve = kCACornerCurveContinuous;
    _fill.layer.masksToBounds = YES;
    [v addSubview:_fill];
    _glyph = [UIImageView new];
    _glyph.contentMode = UIViewContentModeCenter;
    _glyph.tintColor = UIColor.whiteColor;
    _glyph.userInteractionEnabled = NO;
    [v addSubview:_glyph];
    _title = [UILabel new];
    _title.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _title.textColor = UIColor.whiteColor;
    _title.numberOfLines = 2;
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    _title.userInteractionEnabled = NO;
    [v addSubview:_title];
    _sub = [UILabel new];
    _sub.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    _sub.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    _sub.userInteractionEnabled = NO;
    [v addSubview:_sub];
    [v addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
    _last = -2;
#if PACC_KIND == 0
    _title.text = @"Wi-Fi";
#elif PACC_KIND == 1
    _title.text = @"Cellular Data";
#elif PACC_KIND == 2
    _title.text = @"Bluetooth";
#elif PACC_KIND == 4
    _title.text = @"Airplane Mode";
#else
    _title.text = @"Hotspot";
#endif
    self.view = v;
}

- (BOOL)isWide {
    CGSize z = self.view.bounds.size;
    return z.width > z.height * 1.4;
}

- (void)dumpTree:(UIView *)root {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d tree]\n", (int)PACC_KIND];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:@[root, @0]];
    NSUInteger n = 0;
    while (queue.count && n < 250) {
        NSArray *e = queue.firstObject; [queue removeObjectAtIndex:0]; n++;
        UIView *v = e[0]; NSInteger d = [e[1] integerValue];
        NSString *txt = [v isKindOfClass:UILabel.class] ? [NSString stringWithFormat:@" text='%@'", ((UILabel *)v).text] : @"";
        [out appendFormat:@"%*s%@ %@ hidden=%d%@%@\n", (int)d * 2, "", NSStringFromClass(v.class), NSStringFromCGRect(v.frame), v.hidden, txt,
            v == self.view ? @"  <== our view" : @""];
        for (UIView *sv in v.subviews) [queue addObject:@[sv, @(d + 1)]];
    }
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"];
    if (!h) { [@"" writeToFile:@"/var/mobile/Library/Preferences/ccock26-crash.log" atomically:NO encoding:NSUTF8StringEncoding error:nil];
              h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"]; }
    [h seekToEndOfFile];
    [h writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

- (void)hideStrayLabels {
    NSString *last = [[[NSBundle bundleForClass:self.class].bundleIdentifier componentsSeparatedByString:@"."].lastObject lowercaseString];
    UIView *root = self.view;
    for (int i = 0; i < 5 && root.superview; i++) root = root.superview;
    [self dumpTree:root];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count && visited < 400) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0]; visited++;
        if (v == _title || v == _sub) continue;
        if ([v isKindOfClass:UILabel.class]) {
            NSString *t = ((UILabel *)v).text.lowercaseString;
            if (t.length && [t isEqualToString:last] && !v.hidden) v.hidden = YES;
        }
        [queue addObjectsFromArray:v.subviews];
    }
}

- (CGFloat)hostRadius {
    UIView *v = self.view.superview;
    for (int i = 0; i < 6 && v; i++, v = v.superview) {
        if (v.layer.cornerRadius > 1.0) return v.layer.cornerRadius;
    }
    CGSize z = self.view.bounds.size;
    return MIN(MIN(z.width, z.height) * 0.5, 38.0);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    BOOL wide = [self isWide];
    CGFloat H = b.size.height;
    _fill.frame = b;
    _fill.layer.cornerRadius = [self hostRadius];
    CGRect glyphBox = b;
    if (wide) {
        CGFloat d = round(H * 0.6);
        glyphBox = CGRectMake(round(H * 0.2), round((H - d) * 0.5), d, d);
    }
#if PACC_KIND == 0
    glyphBox.origin.y += 3.0;   // 0.8.160: Wi-Fi glyph 3pt lower
#endif
    _glyph.frame = glyphBox;
    _glyph.image = PACCModGlyph(wide ? H * 0.34 : MIN(b.size.width, b.size.height) * 0.4);
    _title.hidden = !wide; _sub.hidden = !wide;
    if (wide) {
        CGFloat tx = round(H * 0.93);
        CGFloat tw = MAX(0, b.size.width - tx - round(H * 0.14));
        CGSize ts = [_title sizeThatFits:CGSizeMake(tw, CGFLOAT_MAX)];
        CGFloat th = MIN(ceil(ts.height), ceil(_title.font.lineHeight) * 2.0);
        CGFloat sh = ceil(_sub.font.lineHeight);
        CGFloat total = th + sh;
        CGFloat y = round((H - total) * 0.5);
        _title.frame = CGRectMake(tx, y, tw, th);
        _sub.frame = CGRectMake(tx, y + th, tw, sh);
    }
    _last = -2;
    [self refresh];
    if (wide) {
        [self hideStrayLabels];
        dispatch_async(dispatch_get_main_queue(), ^{ [self hideStrayLabels]; });
    }
}

- (NSInteger)state {
    Class B = NSClassFromString(@"PACCRadioBridge");
    SEL s = NSSelectorFromString(@"stateForKind:");
    if (!B || ![B respondsToSelector:s]) return -1;
    return ((NSInteger (*)(id, SEL, NSInteger))objc_msgSend)(B, s, PACC_KIND);
}

- (BOOL)deviceLocked {
    Class M = NSClassFromString(@"SBLockScreenManager");
    id mgr = (M && [M respondsToSelector:NSSelectorFromString(@"sharedInstance")]) ? ((id (*)(id, SEL))objc_msgSend)(M, NSSelectorFromString(@"sharedInstance")) : nil;
    SEL sel = NSSelectorFromString(@"isUILocked");
    return (mgr && [mgr respondsToSelector:sel]) ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel) : NO;
}

- (void)refresh {
    // 0.8.160: while the device is locked the radio bridge cannot answer (-1): show the last known state instead of "Unavailable"
    // (remembered across resprings); when unlocked, -1 still means the radio really is unavailable
    NSString *lastKey = [NSString stringWithFormat:@"CCock26LastState%d", (int)PACC_KIND];
    NSInteger st = [self state];
    if (st >= 0) {
        if (st != [[NSUserDefaults standardUserDefaults] integerForKey:lastKey] + 0 || ![[NSUserDefaults standardUserDefaults] objectForKey:lastKey])
            [[NSUserDefaults standardUserDefaults] setInteger:st forKey:lastKey];
    } else {
        // 0.8.160: never show "Unavailable": when the bridge cannot answer (locked, module not loaded yet) keep the last known state
        id v = [[NSUserDefaults standardUserDefaults] objectForKey:lastKey];
        st = v ? [v integerValue] : 0;
    }
    __unused BOOL wide = [self isWide];
    if (st == _last) return;
    _last = st;
    BOOL on = (st == 1);
    NSString *name = @"";
#if PACC_KIND == 0
    name = @"Wi-Fi";
#elif PACC_KIND == 1
    name = @"Cellular Data";
#elif PACC_KIND == 2
    name = @"Bluetooth";
#elif PACC_KIND == 4
    name = @"Airplane Mode";
#else
    name = @"Hotspot";
#endif
#if PACC_KIND == 3
    UIImage *hs = PACCModPNG(on ? @"personalhotspot" : @"personalhotspot.slash");
    if (hs) _glyph.image = hs;
#endif
    _title.text = name;
    _sub.text = (st < 0) ? @"Unavailable" : (on ? @"On" : @"Off");
    _title.textColor = on ? UIColor.blackColor : UIColor.whiteColor;
    _sub.textColor = on ? [UIColor colorWithWhite:0 alpha:0.5] : [UIColor colorWithWhite:1 alpha:0.6];
    [UIView animateWithDuration:0.2 animations:^{
        self->_fill.backgroundColor = UIColor.whiteColor;
        self->_fill.alpha = on ? 1.0 : 0.0;
        self->_glyph.tintColor = on ? PACCModOnColor() : UIColor.whiteColor;
        self->_glyph.alpha = (st < 0) ? 0.4 : 1.0;
    }];
}

- (void)tapped {
    Class B = NSClassFromString(@"PACCRadioBridge");
    SEL s = NSSelectorFromString(@"toggleKind:");
    if (!B || ![B respondsToSelector:s]) return;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(B, s, PACC_KIND);
    __weak typeof(self) ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ws refresh]; });
}

- (void)diagLock:(NSString *)why {
    static int n = 0;
    if (n++ > 30) return;
    BOOL locked = NO;
    Class M = NSClassFromString(@"SBLockScreenManager");
    id mgr = M ? ((id (*)(id, SEL))objc_msgSend)(M, NSSelectorFromString(@"sharedInstance")) : nil;
    SEL sel = NSSelectorFromString(@"isUILocked");
    if (mgr && [mgr respondsToSelector:sel]) locked = ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel);
    NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d %@ locked=%d window=%@ view=%@ alpha=%.2f hidden=%d] chain:", (int)PACC_KIND, why, locked,
        self.view.window ? NSStringFromClass(self.view.window.class) : @"nil", NSStringFromCGRect(self.view.frame), self.view.alpha, self.view.hidden];
    int i = 0;
    for (UIView *v = self.view.superview; v && i < 8; v = v.superview, i++)
        [out appendFormat:@" %@(a%.2f h%d %@)", NSStringFromClass(v.class), v.alpha, v.hidden, NSStringFromCGRect(v.frame)];
    [out appendFormat:@" | glyph a%.2f img=%d f%@ title='%@' f%@ h%d a%.2f sub='%@' f%@ fillA %.2f\n", _glyph.alpha, _glyph.image != nil, NSStringFromCGRect(_glyph.frame), _title.text, NSStringFromCGRect(_title.frame), _title.hidden, _title.alpha, _sub.text, NSStringFromCGRect(_sub.frame), _fill.alpha];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"];
    if (!h) { [@"" writeToFile:@"/var/mobile/Library/Preferences/ccock26-crash.log" atomically:NO encoding:NSUTF8StringEncoding error:nil];
              h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"]; }
    [h seekToEndOfFile];
    [h writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self diagLock:@"willAppear"];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self diagLock:@"didAppear"];
    [_timer invalidate];
    __weak typeof(self) ws = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.7 repeats:YES block:^(NSTimer *t) { [ws refresh]; }];
    [self refresh];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [_timer invalidate]; _timer = nil;
}

- (void)dealloc { [_timer invalidate]; }

// 0.8.160: UIKit hides view controllers of third-party classes while the device is locked unless they answer YES here
// (CCock18 adds this at runtime with C18AllowShowWhileLocked); without it the pills were empty on the lock screen
- (BOOL)_canShowWhileLocked { return YES; }

- (CGFloat)preferredExpandedContentHeight { return 0; }
- (CGFloat)preferredExpandedContentWidth { return 0; }
- (BOOL)providesOwnPlatter { return NO; }
- (BOOL)shouldBeginTransitionToExpandedContentModule { return NO; }
@end

@implementation PACC_MODULE
+ (void)load {
    Protocol *p = objc_getProtocol("CCUIContentModule");
    if (p && !class_conformsToProtocol(self, p)) class_addProtocol(self, p);
    NSLog(@"[CCock26] module %d loaded, protocol %d", (int)PACC_KIND, p != NULL);
}
- (BOOL)_canShowWhileLocked { return YES; }
- (UIViewController *)contentViewController {
    if (!_controller) _controller = [PACC_VC_CLASS new];
    return _controller;
}
- (UIViewController *)backgroundViewController { return nil; }
@end
