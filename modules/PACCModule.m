
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#ifndef PACC_KIND
#define PACC_KIND 0
#endif

@interface PACC_VC_CLASS : UIViewController
@end

// 0.8.160: subclass the stock CCUIToggleModule (like CCScreenShot, which shows on the lock screen) instead of a bare NSObject
@interface CCUIToggleModule : NSObject
@end

@interface PACC_MODULE : CCUIToggleModule {
    PACC_VC_CLASS *_controller;
}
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

static UIImage *PACCModGlyph(CGFloat pt) {
    __unused UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
#if PACC_KIND == 0
    UIImage *i = [UIImage systemImageNamed:@"wifi" withConfiguration:cfg];
#elif PACC_KIND == 1
    UIImage *i = PACCModPNG(@"cellularbars");
    if (i) {
        // the bundled bars glyph looked too small in the Cellular Data module: draw it 35% bigger
        const CGFloat k = 1.35;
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
#else
    return [UIColor colorWithRed:0.25 green:0.74 blue:1.0 alpha:1];   // same blue as the Volume glyph
#endif
}

static NSString *PACCLockProbe(id obj, NSString *label) {
    if (!obj) return [NSString stringWithFormat:@"  %@: nil\n", label];
    NSMutableString *o = [NSMutableString stringWithFormat:@"  %@ <%@>\n", label, NSStringFromClass([obj class])];
    for (Class c = [obj class]; c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int n = 0; Method *ms = class_copyMethodList(c, &n);
        for (unsigned int i = 0; i < n; i++) {
            SEL sel = method_getName(ms[i]);
            NSString *nm = NSStringFromSelector(sel);
            if ([nm containsString:@":"] || [nm hasPrefix:@"set"] || [nm hasPrefix:@"_"]) continue;
            NSString *l = nm.lowercaseString;
            if (!([l containsString:@"lock"] || [l containsString:@"restrict"] || [l containsString:@"secure"] || [l containsString:@"passcode"] || [l containsString:@"allowed"] || [l containsString:@"available"] || [l containsString:@"enabled"] || [l containsString:@"visible"] || [l containsString:@"hidden"] || [l containsString:@"render"] || [l containsString:@"content"] || [l containsString:@"enabled"] || [l containsString:@"active"] || [l containsString:@"interactive"] || [l containsString:@"expanded"] || [l containsString:@"transition"])) continue;
            char *rt = method_copyReturnType(ms[i]);
            if (rt && (rt[0] == 'B' || rt[0] == 'c')) {
                BOOL v = ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
                [o appendFormat:@"    %@.%@ = %d\n", NSStringFromClass(c), nm, v];
            }
            free(rt);
        }
        free(ms);
    }
    return o;
}

// 0.8.160: rect of a layer inside the window as currently on screen: model chain, but position / transform / bounds / opacity read from each
// layer's presentation layer (so running animations are followed exactly)
static CGRect PACCLiveRectInWindow(CALayer *layer, CALayer *stop, CGFloat *alphaOut, BOOL *hiddenOut) {
    CGFloat al = 1.0; BOOL hid = NO;
    CGPoint pts[4];
    CGRect b0 = (layer.presentationLayer ?: layer).bounds;
    pts[0] = CGPointMake(CGRectGetMinX(b0), CGRectGetMinY(b0));
    pts[1] = CGPointMake(CGRectGetMaxX(b0), CGRectGetMinY(b0));
    pts[2] = CGPointMake(CGRectGetMinX(b0), CGRectGetMaxY(b0));
    pts[3] = CGPointMake(CGRectGetMaxX(b0), CGRectGetMaxY(b0));
    for (CALayer *l = layer; l && l != stop; l = l.superlayer) {
        CALayer *q = l.presentationLayer ?: l;
        al *= q.opacity; if (q.hidden) hid = YES;
        CGAffineTransform t = CATransform3DGetAffineTransform(q.transform);
        CGRect b = q.bounds;
        CGPoint anchor = CGPointMake(b.origin.x + q.anchorPoint.x * b.size.width, b.origin.y + q.anchorPoint.y * b.size.height);
        for (int i = 0; i < 4; i++) {
            CGPoint d = CGPointMake(pts[i].x - anchor.x, pts[i].y - anchor.y);
            CGPoint r = CGPointApplyAffineTransform(d, t);
            pts[i] = CGPointMake(q.position.x + r.x, q.position.y + r.y);
        }
        CALayer *sp = l.superlayer;
        if (sp && sp != stop) {
            CALayer *sq = sp.presentationLayer ?: sp;
            if (!CATransform3DIsIdentity(sq.sublayerTransform)) {
                CGAffineTransform st = CATransform3DGetAffineTransform(sq.sublayerTransform);
                CGRect sb = sq.bounds;
                CGPoint sa = CGPointMake(sb.origin.x + sq.anchorPoint.x * sb.size.width, sb.origin.y + sq.anchorPoint.y * sb.size.height);
                for (int i = 0; i < 4; i++) {
                    CGPoint d = CGPointMake(pts[i].x - sa.x, pts[i].y - sa.y);
                    CGPoint r = CGPointApplyAffineTransform(d, st);
                    pts[i] = CGPointMake(sa.x + r.x, sa.y + r.y);
                }
            }
        }
    }
    CGFloat x0 = pts[0].x, x1 = pts[0].x, y0 = pts[0].y, y1 = pts[0].y;
    for (int i = 1; i < 4; i++) { x0 = MIN(x0, pts[i].x); x1 = MAX(x1, pts[i].x); y0 = MIN(y0, pts[i].y); y1 = MAX(y1, pts[i].y); }
    if (alphaOut) *alphaOut = al;
    if (hiddenOut) *hiddenOut = hid;
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

@implementation PACC_VC_CLASS {
    UIView *_fill;
    UIImageView *_glyph;
    UILabel *_title;
    UILabel *_sub;
    NSTimer *_timer;
    CADisplayLink *_dl;
    UIView *_ov;
    BOOL _closing;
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

// 0.8.160: when the device is locked the LG glass next to our content did not show our pill content (it rendered fine off-screen); fall
// back to the stock platter while locked, restore the glass when unlocked
- (BOOL)deviceLocked {
    Class M = NSClassFromString(@"SBLockScreenManager");
    id mgr = (M && [M respondsToSelector:NSSelectorFromString(@"sharedInstance")]) ? ((id (*)(id, SEL))objc_msgSend)(M, NSSelectorFromString(@"sharedInstance")) : nil;
    SEL sel = NSSelectorFromString(@"isUILocked");
    return (mgr && [mgr respondsToSelector:sel]) ? ((BOOL (*)(id, SEL))objc_msgSend)(mgr, sel) : NO;
}

- (void)applyLockLook {
    // 0.8.160: the container VC can turn content rendering off (lock screen); force it on for our modules
    UIViewController *pvc = self.parentViewController;
    for (NSString *nm in @[@"contentRenderingEnabled", @"isContentRenderingEnabled"]) {
        SEL g = NSSelectorFromString(nm);
        if (pvc && [pvc respondsToSelector:g] && !((BOOL (*)(id, SEL))objc_msgSend)(pvc, g)) {
            SEL st = NSSelectorFromString(@"setContentRenderingEnabled:");
            if ([pvc respondsToSelector:st]) ((void (*)(id, SEL, BOOL))objc_msgSend)(pvc, st, YES);
        }
    }
    // 0.8.160: while locked an ancestor wrapper (scaled 0.8) is left at alpha 0 by the container, which hides the whole pill: show it
    if ([self deviceLocked]) {
        UIView *w = self.view.superview;
        for (int i = 0; i < 8 && w; i++, w = w.superview) {
            if ([NSStringFromClass(w.class) isEqualToString:@"CCUIContentModuleContainerView"]) break;
            if (w.alpha < 0.99) {
                [w.layer removeAnimationForKey:@"opacity"];
                w.alpha = 1.0;
                if (!CGAffineTransformIsIdentity(w.transform)) w.transform = CGAffineTransformIdentity;
            }
        }
    }
    return; // experiment removed: hiding the LG glass while locked made the pills vanish completely
    UIView *host = self.view.superview;
    if (!host) return;
    BOOL locked = [self deviceLocked];
    for (UIView *v in host.subviews) {
        if (v == self.view) continue;
        NSString *cn = NSStringFromClass(v.class);
        if ([cn hasPrefix:@"LG"] && [cn containsString:@"Backdrop"]) {
            if (locked && !v.hidden) { v.hidden = YES; objc_setAssociatedObject(v, @selector(applyLockLook), @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            else if (!locked && v.hidden && [objc_getAssociatedObject(v, @selector(applyLockLook)) boolValue]) { v.hidden = NO; objc_setAssociatedObject(v, @selector(applyLockLook), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        } else if ([cn isEqualToString:@"MTMaterialView"]) {
            if (locked && v.hidden) { v.hidden = NO; objc_setAssociatedObject(v, @selector(applyLockLook), @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            else if (!locked && !v.hidden && [objc_getAssociatedObject(v, @selector(applyLockLook)) boolValue]) { v.hidden = YES; objc_setAssociatedObject(v, @selector(applyLockLook), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        }
    }
}

- (void)dumpLockedTree {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    UIView *root = self.view;
    for (int i = 0; i < 6 && root.superview; i++) root = root.superview;
    NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d LOCKED tree]\n", (int)PACC_KIND];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:@[root, @0]];
    NSUInteger n = 0;
    while (queue.count && n < 250) {
        NSArray *e = queue.firstObject; [queue removeObjectAtIndex:0]; n++;
        UIView *v = e[0]; NSInteger d = [e[1] integerValue];
        NSString *txt = [v isKindOfClass:UILabel.class] ? [NSString stringWithFormat:@" text='%@'", ((UILabel *)v).text] : @"";
        [out appendFormat:@"%*s%@ %@ a%.2f h%d z%.0f filters=%lu mask=%d clip=%d tag=%ld%@%@\n", (int)d * 2, "", NSStringFromClass(v.class), NSStringFromCGRect(v.frame),
            v.alpha, v.hidden, v.layer.zPosition, (unsigned long)v.layer.filters.count, v.layer.mask != nil, v.clipsToBounds, (long)v.tag, txt,
            v == self.view ? @"  <== our view" : @""];
        for (UIView *sv in v.subviews) [queue addObject:@[sv, @(d + 1)]];
    }
    // layer chain of our view up to the root layer: is it really connected, and what does the render server copy (presentation layer) say?
    @try {
        [out appendString:@"[layer chain]\n"];
        CALayer *L = self.view.layer; int guard = 0;
        while (L && guard++ < 14) {
            CALayer *pl = L.presentationLayer;
            [out appendFormat:@"  %@ op=%.2f hid=%d z=%.0f frame=%@ pres(op=%.2f hid=%d frame=%@) mask=%d cr=%.1f clip=%d allowsGroupOpacity=%d sublayers=%lu%@\n",
                NSStringFromClass(L.class), L.opacity, L.hidden, L.zPosition, NSStringFromCGRect(L.frame),
                pl ? pl.opacity : -1.0, pl ? pl.hidden : -1, pl ? NSStringFromCGRect(pl.frame) : @"nil",
                L.mask != nil, L.cornerRadius, L.masksToBounds, L.allowsGroupOpacity, (unsigned long)L.sublayers.count,
                L.delegate == (id)self.view ? @" <== our layer" : @""];
            L = L.superlayer;
        }
        if (!L) [out appendString:@"  (reached root)\n"];
        [out appendFormat:@"  window layer = %@ level=%.0f\n", NSStringFromClass(self.view.window.layer.class), self.view.window.windowLevel];
    } @catch (__unused NSException *e) {}
    // lock-related flags of our module and the stock modules next to it
    @try {
        NSMutableString *probe = [NSMutableString stringWithString:@"[lock probe]\n"];
        UIView *cvw = self.view;
        while (cvw && ![NSStringFromClass(cvw.class) isEqualToString:@"CCUIModuleCollectionView"]) cvw = cvw.superview;
        NSMutableArray *vcs = [NSMutableArray array];
        UIResponder *rr = cvw ?: root;
        while (rr && ![NSStringFromClass(rr.class) isEqualToString:@"CCUIModuleCollectionViewController"]) rr = rr.nextResponder;
        for (UIViewController *ch in ((UIViewController *)rr).childViewControllers) { if (vcs.count < 14) [vcs addObject:ch]; }
        if (self.parentViewController && ![vcs containsObject:self.parentViewController]) [vcs insertObject:self.parentViewController atIndex:0];
        [probe appendFormat:@"self.parent=%@ children=%lu\n", NSStringFromClass(self.parentViewController.class), (unsigned long)vcs.count];
        for (id vc in vcs) {
            id inst = nil; NSString *mid = @"?";
            @try { inst = [vc valueForKey:@"moduleInstance"]; } @catch (__unused NSException *e) {}
            @try { mid = [[inst valueForKey:@"metadata"] valueForKey:@"moduleIdentifier"] ?: [vc valueForKey:@"moduleIdentifier"] ?: @"?"; } @catch (__unused NSException *e) {}
            [probe appendFormat:@"- %@\n", mid];
            [probe appendString:PACCLockProbe(vc, @"containerVC")];
            [probe appendString:PACCLockProbe(inst, @"moduleInstance")];
            @try { [probe appendString:PACCLockProbe([inst valueForKey:@"metadata"], @"metadata")]; } @catch (__unused NSException *e) {}
            @try { [probe appendString:PACCLockProbe([inst valueForKey:@"module"], @"module")]; } @catch (__unused NSException *e) {}
        }
        [out appendString:probe];
    } @catch (__unused NSException *e) {}
    // does our content actually draw? render the view's layer and count non-transparent pixels, and save the picture for inspection
    @try {
        CGSize sz = self.view.bounds.size;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
        UIImage *img = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) { [self.view.layer renderInContext:ctx.CGContext]; }];
        NSData *png = UIImagePNGRepresentation(img);
        [png writeToFile:[NSString stringWithFormat:@"/var/mobile/Library/Preferences/ccock26-locked-module%d.png", (int)PACC_KIND] atomically:NO];
        [out appendFormat:@"render of our view saved (%lu bytes), glyph image=%@ glyph.layer.contents=%d title.layer.contents=%d window=%@ screen=%@\n",
            (unsigned long)png.length, _glyph.image ? NSStringFromCGSize(_glyph.image.size) : @"nil", _glyph.layer.contents != nil, _title.layer.contents != nil,
            self.view.window ? @"yes" : @"no", NSStringFromCGRect(self.view.window.screen.bounds)];
    } @catch (__unused NSException *e) {}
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
    _glyph.frame = glyphBox;
    _glyph.layer.zPosition = 10; _title.layer.zPosition = 10; _sub.layer.zPosition = 10;
    // 0.8.160: keep the whole content above any glass / material added next to it (lock screen pills were empty)
    self.view.layer.zPosition = 1000;
    [self applyLockLook];
    if (self.view.superview && self.view.superview.subviews.lastObject != self.view) [self.view.superview bringSubviewToFront:self.view];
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

- (void)refresh {
    // 0.8.157: while the device is locked the radio bridge answers -1 (Unavailable) and the content looked empty: keep showing the last
    // known state, or Off when none is known yet, always at full opacity
    static NSInteger sLastKnown = -1;
    NSInteger st = [self state];
    if (st >= 0) sLastKnown = st;
    else st = (sLastKnown >= 0) ? sLastKnown : 0;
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
#else
    name = @"Hotspot";
#endif
#if PACC_KIND == 3
    UIImage *hs = PACCModPNG(on ? @"personalhotspot" : @"personalhotspot.slash");
    if (hs) _glyph.image = hs;
#endif
    _title.text = name;
    _sub.text = on ? @"On" : @"Off";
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
    NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d %@ locked=%d build=R12-canShowWhileLocked ov=%d window=%@ view=%@ alpha=%.2f hidden=%d] chain:", (int)PACC_KIND, why, locked, _ov != nil,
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
    if (locked && [why isEqualToString:@"didAppear"]) {
        __weak typeof(self) ws = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ws dumpLockedTree]; });
    }
}

// 0.8.160: while locked something above our content hides it (a view added to the window itself does show), so mirror the pill into
// an overlay on the window: its image is rendered from our own layer, its frame and alpha follow our view every frame
- (void)removeOverlay {
    [_ov removeFromSuperview]; _ov = nil;
}

- (void)renderOverlay {
    if (!_ov || self.view.bounds.size.width < 1) return;
    CGSize z = self.view.bounds.size;
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.opaque = NO;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:z format:f] imageWithActions:^(UIGraphicsImageRendererContext *c) {
        [self.view.layer renderInContext:c.CGContext];
    }];
    _ov.layer.contents = (__bridge id)img.CGImage;
    _ov.layer.cornerRadius = [self hostRadius];
    _ov.layer.cornerCurve = kCACornerCurveContinuous;
    _ov.layer.masksToBounds = YES;
}

- (void)scanCovers {
    static BOOL done[8];
    if (done[PACC_KIND & 7]) return;
    UIWindow *w = self.view.window;
    if (!w || self.view.bounds.size.width < 1) return;
    done[PACC_KIND & 7] = YES;
    CGRect mine = [self.view convertRect:self.view.bounds toView:w];
    NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d cover scan] mine=%@ (paint order, views overlapping the pill)\n", (int)PACC_KIND, NSStringFromCGRect(mine)];
    int idx = 0, shown = 0; BOOL after = NO;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:w];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        idx++;
        if (v == self.view) { after = YES; [out appendFormat:@"#%d ---- our view ----\n", idx]; }
        CGRect r = [v convertRect:v.bounds toView:w];
        if (v != self.view && CGRectIntersectsRect(r, mine) && !v.hidden && v.alpha > 0.01 && shown < 60) {
            shown++;
            [out appendFormat:@"#%d %@%@ %@ a%.2f clip=%d filters=%lu z=%.0f bg=%@ %@\n", idx, after ? @"AFTER " : @"before ", NSStringFromClass(v.class), NSStringFromCGRect(r), v.alpha,
                v.clipsToBounds, (unsigned long)v.layer.filters.count, v.layer.zPosition, v.backgroundColor ? @"y" : @"n", v.layer.compositingFilter ? @"compFilter" : @""];
        }
        // pre-order, paint order: first subview must be popped first
        for (UIView *sv in [v.subviews reverseObjectEnumerator]) [stack addObject:sv];
    }
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"];
    if (!h) { [@"" writeToFile:@"/var/mobile/Library/Preferences/ccock26-crash.log" atomically:NO encoding:NSUTF8StringEncoding error:nil];
              h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"]; }
    [h seekToEndOfFile];
    [h writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

// 0.8.160: scan found a full-screen MTMaterialView painted AFTER our view while locked; hide it while locked, restore when unlocked
static __weak UIView *sHiddenCover = nil;
- (void)hideCover {
    if (sHiddenCover) { sHiddenCover.hidden = NO; sHiddenCover = nil; }
    return; // 0.8.160: test showed this material is the expanded-content layer, not the cover: disabled
    UIWindow *w = self.view.window;
    BOOL locked = [self deviceLocked];
    if (!w || !locked) {
        if (sHiddenCover) { sHiddenCover.hidden = NO; sHiddenCover = nil; }
        return;
    }
    if (sHiddenCover) { if (!sHiddenCover.hidden) sHiddenCover.hidden = YES; return; }
    BOOL after = NO;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:w];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if (v == self.view) after = YES;
        else if (after && !v.hidden && v.alpha > 0.01 && [NSStringFromClass(v.class) isEqualToString:@"MTMaterialView"] &&
                 v.bounds.size.width >= w.bounds.size.width * 0.95 && v.bounds.size.height >= w.bounds.size.height * 0.95) {
            NSMutableString *out = [NSMutableString stringWithFormat:@"\n[module %d hideCover] hiding MTMaterialView %@ a%.2f chain:", (int)PACC_KIND, NSStringFromCGRect(v.frame), v.alpha];
            for (UIView *a = v.superview; a; a = a.superview) [out appendFormat:@" %@", NSStringFromClass(a.class)];
            [out appendString:@" | siblings:"];
            for (UIView *sv in v.superview.subviews) [out appendFormat:@" %@%@", NSStringFromClass(sv.class), NSStringFromCGRect(sv.frame)];
            [out appendString:@"\n"];
            NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:@"/var/mobile/Library/Preferences/ccock26-crash.log"];
            if (h) { [h seekToEndOfFile]; [h writeData:[out dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile]; }
            v.hidden = YES; sHiddenCover = v;
            return;
        }
        for (UIView *sv in [v.subviews reverseObjectEnumerator]) [stack addObject:sv];
    }
}

- (void)syncOverlay {
    UIWindow *w = self.view.window;
    if (!w || w.hidden || _closing || ![self deviceLocked]) { [self removeOverlay]; return; }
    [self scanCovers];
    [self removeOverlay];
    return; // 0.8.160: window overlay disabled (its frame went wrong during transitions); the cover is hidden instead, see hideCover
    // host = the top-most ancestor below the window (the Control Center root view), so the overlay fades / moves / blurs together with it;
    // when the chain does not end at the window, the top-most ancestor we can reach is used (never give up: the pill must stay visible)
    UIView *host = self.view;
    while (host.superview && host.superview != w) host = host.superview;
    if (host == self.view) host = self.view.superview ?: w;
    if (!_ov) {
        _ov = [UIView new];
        _ov.userInteractionEnabled = NO;
        _ov.backgroundColor = UIColor.clearColor;
        [self renderOverlay];
    }
    if (_ov.superview != host) [host addSubview:_ov];
    else if (host.subviews.lastObject != _ov) [host bringSubviewToFront:_ov];
    // follow what is on screen right now (presentation values), not the model values the running animations are heading to
    CGFloat al = 1.0; BOOL hid = NO;
    CGRect r = PACCLiveRectInWindow(self.view.layer, host.layer, &al, &hid);
    _ov.frame = r;
    _ov.alpha = al;
    _ov.hidden = hid || al < 0.01;
}

- (void)dlTick:(CADisplayLink *)l {
    if (!self.view.window) { [l invalidate]; _dl = nil; [self removeOverlay]; return; }
    [self syncOverlay];
}

- (void)startTick {
    [_timer invalidate];
    __weak typeof(self) ws = self;
    __block int n = 0;
    _timer = [NSTimer timerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *t) {
        typeof(self) ss = ws;
        if (!ss || !ss.view.window) { [t invalidate]; return; }
        [ss applyLockLook];
        if ((n++ % 6) == 0) { [ss refresh]; [ss hideCover]; }
    }];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [_dl invalidate];
    _dl = [CADisplayLink displayLinkWithTarget:self selector:@selector(dlTick:)];
    [_dl addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self diagLock:@"willAppear"];
    _closing = NO;
    // 0.8.160: while the device is locked didAppear never fires (log: only willAppear locked=1), so the fix must start here
    [self applyLockLook];
    [self startTick];
    [self hideCover];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self diagLock:@"didAppear"];
    [self applyLockLook];
    [self startTick];
    [self refresh];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // didDisappear is not reliable while locked: fade the overlay out together with the closing Control Center
    _closing = YES;
    UIView *o = _ov; _ov = nil;
    if (o) [UIView animateWithDuration:0.18 animations:^{ o.alpha = 0; } completion:^(BOOL f) { [o removeFromSuperview]; }];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [_timer invalidate]; _timer = nil;
    [_dl invalidate]; _dl = nil;
    [self removeOverlay];
}

- (void)dealloc { [_timer invalidate]; [_dl invalidate]; [_ov removeFromSuperview]; }

// 0.8.160: UIKit hides view controllers from third-party classes while the device is locked unless they answer YES here
// (this is what CCock18's C18AllowShowWhileLocked adds at runtime); this was the cause of the empty pills on the lock screen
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
