#import "PACC.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <sys/utsname.h>
#import <objc/runtime.h>

void PACCNoteExpandedModule(id module, BOOL open, UIViewController *ov);
void PACCLogCloseSamples(id module, UIViewController *ov);
void PACCLandBeginPass(UIView *cv);
void PACCLandEndPass(UIView *cv);
void PACCFreeResizeApplyFrame(void);
extern CFTimeInterval gPACCExpandQuietUntil;
extern void PACCFocusExpandedChanged(UIViewController *vc, BOOL ex);

BOOL gPagerScrubbing = NO;

// 0.8.160: 2x2 module radius, done the way the reference (Controlcenter26) does it: the radius is replaced at the moment it is WRITTEN
// (setCornerRadius:, the stock open animation of cornerRadius, and when a layer gets its size), so the stock radius never shows or snaps.
// Change the 2x2 radius here.
extern "C" CGFloat PACC2x2Radius(void);   // defined in PACCEdit.xm
extern "C" void PACCOverrideLGDesired(CALayer *l, CGFloat r);   // defined in PACCEdit.xm
extern "C" void PACCSyncModuleRadii(UIView *mod);   // defined in PACCEdit.xm
#define kPACC2x2Radius PACC2x2Radius()
// the OUTER module container (CCUIContentModuleContainerView itself) of a 2x2 module: its own radius; everything inside it uses kPACC2x2Radius
static const CGFloat kPACC2x2ContainerRadius = 28.0;
extern "C" BOOL PACCLayerIn2x2Module(CALayer *layer, CGFloat *outRadius);
extern "C" void PACCSqueezePull(UIViewController *overlay, CGFloat y, NSInteger gstate);
extern "C" void PACCSqueezeFeed(UIViewController *overlay, CGFloat y);
extern "C" void PACCSqueezeFingerDown(BOOL down);
BOOL PACCLayerIn2x2Module(CALayer *layer, CGFloat *outRadius) {
    CGSize sz = layer.bounds.size;
    CGFloat m = MIN(sz.width, sz.height);
    if (fabs(sz.width - sz.height) > 3.0 || m <= 120.0 || m >= 190.0) return NO;
    if (!gEnabled || !PACCLIQIsActive()) return NO;
    id d = layer.delegate;
    if (![d isKindOfClass:UIView.class]) d = layer.superlayer.delegate;
    UIView *v = [d isKindOfClass:UIView.class] ? (UIView *)d : nil;
    int guard = 0;
    while (v && guard++ < 7) {
        if ([NSStringFromClass(v.class) isEqualToString:@"CCUIContentModuleContainerView"]) {
            // only when the MODULE itself is 2x2 (square): a square piece inside a bigger module (the Music artwork of 4x2) must keep its own radius
            CGSize cs = v.bounds.size;
            if (fabs(cs.width - cs.height) > 3.0 || MIN(cs.width, cs.height) <= 120.0 || MIN(cs.width, cs.height) >= 190.0) return NO;
            if (outRadius) *outRadius = ((id)layer.delegate == (id)v) ? kPACC2x2ContainerRadius : kPACC2x2Radius;
            return YES;
        }
        v = v.superview;
    }
    return NO;
}

%hook CALayer
- (void)setCornerRadius:(CGFloat)radius {
    CGFloat r2 = 0.0;
    BOOL in2 = (radius > 12.0 && PACCLayerIn2x2Module((CALayer *)self, &r2));
    // DIAGNOSTIC: who writes into the 2x2 container layer (first 12 writes): wanted value, and the caller
    static int gContWrites = 0;
    if (gContWrites < 12 && [NSStringFromClass([(id)self.delegate class]) isEqualToString:@"CCUIContentModuleContainerView"]) {
        CGSize bs = self.bounds.size;
        if (fabs(bs.width - bs.height) <= 3.0 && bs.width > 120.0 && bs.width < 190.0) {
            gContWrites++;
            NSArray *cs = [NSThread callStackSymbols];
            PACCSizeLog([NSString stringWithFormat:@"r2x2write container radius %.1f in2=%d -> %.1f | %@ | %@", radius, (int)in2, in2 ? r2 : radius,
                         cs.count > 2 ? cs[2] : @"-", cs.count > 3 ? cs[3] : @"-"]);
        }
    }
    if (in2) { radius = r2; PACCOverrideLGDesired((CALayer *)self, r2); }   // liquidass would otherwise replace it with its own 38
    %orig(radius);
}
- (void)setBounds:(CGRect)bounds {
    %orig(bounds);
    CGFloat r2 = 0.0;
    if (self.cornerRadius > 12.0 && PACCLayerIn2x2Module((CALayer *)self, &r2) && fabs(self.cornerRadius - r2) > 0.5) self.cornerRadius = r2;
}
- (CGFloat)cornerRadius {
    CGFloat radius = %orig;
    if ([self.superlayer.delegate
         isKindOfClass:NSClassFromString(@"CCUIButtonModuleView")]) {
        // 0.8.160: inside a 2x2 module the stock code reads the 2x2 radius here instead of the calculated one. Only this branch changes the READ value:
        // every other read must stay truthful (the fixes compare the real radius with the wanted one)
        CGFloat r2 = 0.0;
        radius = PACCLayerIn2x2Module((CALayer *)self, &r2) ? r2 : calculatedRadius(self.visibleRect, radius);
    }
    return radius;
}
%end

%hook MTMaterialLayer
// 0.8.160: MTMaterialLayer keeps its own radius (the getter above only changes what is READ): the stock press highlight writes 38 into it, which showed
// behind the shrunk tile. Replace it at the moment it is written, the way the reference tweak does.
- (void)setCornerRadius:(CGFloat)radius {
    CGFloat r2 = 0.0;
    if (radius > 12.0 && PACCLayerIn2x2Module((CALayer *)self, &r2)) radius = r2;
    %orig(radius);
}
- (CGFloat)cornerRadius {
    CGFloat radius = %orig;
    NSArray<NSString *> *titles = @[@"modules", @"moduleFill.highlight.generatedRecipe"];
    if ([titles containsObject:self.recipeName]) {
        CGFloat r2 = 0.0;
        radius = PACCLayerIn2x2Module((CALayer *)self, &r2) ? r2 : calculatedRadius(self.visibleRect, radius);
    }
    return radius;
}
%end

static const CGFloat kPACCHomeButtonStatusRaise = 5.0; // extra raise of the CC status bar on home-button resolutions
static BOOL PACCStatusKeepVisible(void);
%hook CCUIStatusBar
// 0.8.160: tapping Wi-Fi/Bluetooth shows the stock status text ("Searching for Wi-Fi Networks") and fades the status bar out for it.
// The text is hidden below; the bar stays.
- (void)setAlpha:(CGFloat)a {
    if (a < 1.0 && PACCStatusKeepVisible()) a = 1.0;
    %orig(a);
}
- (void)setHidden:(BOOL)h {
    if (h && PACCStatusKeepVisible()) h = NO;
    %orig(h);
}
- (void)setFrame:(CGRect)frame {
    CGRect sb = UIScreen.mainScreen.bounds;
    if (gEnabled && kPACPortScaleOn && !PACCLandscapeNow() && CGRectGetHeight(sb) < 800.0) {
        frame.origin.y -= 43.0 + kPACCHomeButtonStatusRaise; // home-button phones only (screen height < 800)
    } else if (gEnabled && kPACPortScaleOn && PACCLandscapeNow()) {
        frame.origin.y -= 30.0; // landscape: portrait method, same height as the old raise, all resolutions
    }
    %orig(frame);
}
// 0.8.160: the raised status bar / its material overlapped the first row of modules and swallowed their touches
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (gEnabled && kPACPortScaleOn) return NO;
    return %orig;
}
%end

// 0.8.160: touches on the first row of modules were swallowed by the status bar / its material. Find the module grid and give it the touch
// when the hit view is status bar / material / header chrome (never a control: the + and power buttons keep working).
static UIView *PACCFindModuleGrid(UIView *root) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (q.count && n++ < 200) {
        UIView *x = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(x.class) isEqualToString:@"CCUIModuleCollectionView"]) return x;
        [q addObjectsFromArray:x.subviews];
    }
    return nil;
}
%hook SBControlCenterWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = %orig;
    if (!gEnabled || !kPACPortScaleOn || !hit || gCCAModuleExpanded) return hit;
    // log (0.8.160): the first row is shifted up by the grid transform, so the stock hit test (model frames) misses it and the scroll view
    // (or the collection view) gets the touch. Look for the module (stock container or our clone, also on the extra pages) by its ON-SCREEN rect.
    BOOL ctrl = NO, inModule = NO, grid0 = NO;
    NSMutableString *chain = [NSMutableString string];
    for (UIView *v = hit; v; v = v.superview) {
        NSString *cn = NSStringFromClass(v.class);
        if ([v isKindOfClass:UIControl.class]) ctrl = YES;
        if ([cn containsString:@"ContentModuleContainerView"] || v.tag == 182200) inModule = YES;
        if ([cn isEqualToString:@"CCUIScrollView"] || [cn isEqualToString:@"CCUIModuleCollectionView"]) grid0 = YES;
        if (chain.length < 260) [chain appendFormat:@"%@<", cn];
    }
    if (ctrl || inModule || !grid0) return hit;
    UIView *grid = PACCFindModuleGrid((UIView *)self);
    if (!grid) return hit;
    UIWindow *win = (UIWindow *)(id)self;
    for (UIView *m in grid.subviews) {
        if (m.hidden || m.alpha < 0.05) continue;
        if (!([NSStringFromClass(m.class) containsString:@"ContentModuleContainerView"] || m.tag == 182200)) continue;
        CGRect r = [m.layer convertRect:m.bounds toLayer:win.layer];
        if (!CGRectContainsPoint(r, point)) continue;
        CGPoint lp = [m.layer convertPoint:point fromLayer:win.layer];
        UIView *alt = [m hitTest:lp withEvent:event];
        static NSString *lastLog;
        NSString *line = [NSString stringWithFormat:@"hit redirect %@ tag %ld r%@ -> %@", chain, (long)m.tag, NSStringFromCGRect(r), alt ? NSStringFromClass(alt.class) : @"nil"];
        if (![line isEqualToString:lastLog]) { lastLog = line; PACCSizeLog(line); }
        if (alt) return alt;
    }
    static NSUInteger misses;
    if (point.y < 220.0 && misses++ < 25) PACCSizeLog([NSString stringWithFormat:@"hit miss y%.0f x%.0f %@", point.y, point.x, chain]);
    return hit;
}
%end

// the Control Center status bar (inside SBControlCenterWindow) must not swallow touches meant for the first row of modules
%hook UIStatusBar_Modern
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (gEnabled && kPACPortScaleOn && [NSStringFromClass(((UIView *)(id)self).window.class) containsString:@"ControlCenter"]) return NO;
    return %orig;
}
%end

%hook _UIStatusBar
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (gEnabled && kPACPortScaleOn && [NSStringFromClass(((UIView *)(id)self).window.class) containsString:@"ControlCenter"]) return NO;
    return %orig;
}
%end

// 0.8.160: the privacy / location attribution pill ("Weather >") sits on the row of the + and power buttons (like iOS 26) and, while it is shown,
// the black grabber chevron at the top is hidden.
static const void *kPACCAttrHiddenKey = &kPACCAttrHiddenKey;
static void PACCAttrSetGrabberHiddenIn(UIWindow *win, UIView *attr, BOOL hide) {
    if (!win) return;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:win];
    NSUInteger n = 0;
    static NSString *lastLog;
    NSMutableString *seen = [NSMutableString string];
    while (q.count && n++ < 500) {
        UIView *x = q.lastObject; [q removeLastObject];
        if (x == attr) continue;
        NSString *cn = NSStringFromClass(x.class);
        if (!x.subviews.count && !x.hidden && hide) {
            CGRect r = [x.layer convertRect:x.bounds toLayer:win.layer];
            BOOL top = CGRectGetMaxY(r) < 56.0 && CGRectGetMidX(r) > CGRectGetWidth(win.bounds) * 0.3 && CGRectGetMidX(r) < CGRectGetWidth(win.bounds) * 0.7 && CGRectGetWidth(r) < 90.0;
            if (top && seen.length < 400) [seen appendFormat:@"%@%@ ", cn, NSStringFromCGRect(CGRectIntegral(r))];
        }
        // log: the chevron is two plain UIView leaves of 22x12 at the top centre ({188,26} and {204,26})
        BOOL chevLeaf = NO;
        if (!x.subviews.count && [cn isEqualToString:@"UIView"]) {
            CGRect cr = [x.layer convertRect:x.bounds toLayer:win.layer];
            chevLeaf = fabs(CGRectGetWidth(cr) - 22.0) < 2.5 && fabs(CGRectGetHeight(cr) - 12.0) < 2.5 && CGRectGetMinY(cr) > 8.0 && CGRectGetMaxY(cr) < 50.0 &&
                       fabs(CGRectGetMidX(cr) - CGRectGetMidX(win.bounds)) < 30.0;
        }
        if (chevLeaf || [cn containsString:@"Grabber"] || [cn containsString:@"Chevron"] || [cn containsString:@"Handle"]) {
            if (hide) { if (!x.hidden) { objc_setAssociatedObject(x, kPACCAttrHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = YES; } }
            else if ([objc_getAssociatedObject(x, kPACCAttrHiddenKey) boolValue]) { objc_setAssociatedObject(x, kPACCAttrHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); x.hidden = NO; }
        }
        [q addObjectsFromArray:x.subviews];
    }
    if (hide && seen.length && ![seen isEqualToString:lastLog]) { lastLog = [seen copy]; PACCSizeLog([NSString stringWithFormat:@"attribution: top leaves %@", seen]); }
}
static void PACCAttrSetGrabberHidden(UIView *attr, BOOL hide) { PACCAttrSetGrabberHiddenIn(attr.window, attr, hide); }
// the pill only exists visually while an app uses location / camera / mic: it must be in a window, non-empty and visible all the way up
static BOOL PACCAttrReallyShown(UIView *v) {
    if (!v.window) return NO;
    if (CGRectGetWidth(v.bounds) < 20.0 || CGRectGetHeight(v.bounds) < 10.0) return NO;
    for (UIView *x = v; x && x != v.window; x = x.superview) {
        if (x.hidden || x.alpha < 0.05) return NO;
    }
    return YES;
}
static const void *kPACCAttrDYKey = &kPACCAttrDYKey;
static const void *kPACCAttrPendKey = &kPACCAttrPendKey;
// computes the offset ONCE per layout pass, outside of layoutSubviews (changing the transform inside it re-dirtied the layout forever -> watchdog hang)
static void PACCAttrUpdate(UIView *v) {
    if (!gEnabled || !kPACPortScaleOn || PACCLandscapeNow() || !v.window || !v.superview) return;
    UIWindow *w = v.window;
    if (CGRectGetWidth(v.bounds) < 20.0) { PACCAttrSetGrabberHidden(v, NO); return; } // no pill right now: nothing to move, chevron stays
    UIView *plus = nil;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
    NSUInteger n = 0;
    while (q.count && n++ < 400) {
        UIView *x = q.lastObject; [q removeLastObject];
        if (x.tag == 181001) { plus = x; break; }
        [q addObjectsFromArray:x.subviews];
    }
    {
        CGFloat targetY = plus ? [plus.layer convertPoint:CGPointMake(CGRectGetMidX(plus.bounds), CGRectGetMidY(plus.bounds)) toLayer:w.layer].y : 22.0;
        CGPoint c0 = [v.superview.layer convertPoint:v.center toLayer:w.layer];
        CGPoint c1 = [v.superview.layer convertPoint:CGPointMake(v.center.x, v.center.y + 1.0) toLayer:w.layer];
        CGFloat scale = fabs(c1.y - c0.y); if (scale < 0.1) scale = 1.0;
        CGFloat dy = (targetY - c0.y) / scale;
        CGFloat old = [objc_getAssociatedObject(v, kPACCAttrDYKey) doubleValue];
        static NSString *lastLog;
        NSString *line = [NSString stringWithFormat:@"attribution: plus %d win %@ targetY %.1f c0 %.1f scale %.2f dy %.1f old %.1f frame %@ ty %.1f", plus != nil, NSStringFromClass(w.class), targetY, c0.y, scale, dy, old, NSStringFromCGRect(v.frame), v.transform.ty];
        if (![line isEqualToString:lastLog]) { lastLog = line; PACCSizeLog(line); }
        if (v.frame.origin.y < 150.0 && fabs(dy) < 200.0 && fabs(dy - old) > 0.5) { // frame.y 600+ = the open/close slide animation of the header: ignore
            objc_setAssociatedObject(v, kPACCAttrDYKey, @(dy), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            v.transform = CGAffineTransformIdentity; // the setTransform hook adds dy
        }
    }
    PACCAttrSetGrabberHidden(v, PACCAttrReallyShown(v));
}
static void PACCAttrSchedule(UIView *v) {
    if ([objc_getAssociatedObject(v, kPACCAttrPendKey) boolValue]) return;
    objc_setAssociatedObject(v, kPACCAttrPendKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *wv = v;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *sv = wv;
        if (!sv) return;
        objc_setAssociatedObject(sv, kPACCAttrPendKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        @try { PACCAttrUpdate(sv); } @catch (__unused NSException *e) {}
    });
}
%hook CCUISensorAttributionCompactControl
- (void)setHidden:(BOOL)h { %orig; PACCAttrSchedule((UIView *)(id)self); }
- (void)setAlpha:(CGFloat)a { %orig; PACCAttrSchedule((UIView *)(id)self); }
- (void)setTransform:(CGAffineTransform)t {
    CGFloat dy = [objc_getAssociatedObject((id)self, kPACCAttrDYKey) doubleValue];
    if (gEnabled && dy != 0.0) t.ty += dy;
    %orig(t);
}
- (void)layoutSubviews {
    %orig;
    UIView *v = (UIView *)(id)self;
    if ([objc_getAssociatedObject(v, kPACCAttrPendKey) boolValue]) return;
    objc_setAssociatedObject(v, kPACCAttrPendKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *wv = v;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *sv = wv;
        if (!sv) return;
        objc_setAssociatedObject(sv, kPACCAttrPendKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        @try { PACCAttrUpdate(sv); } @catch (__unused NSException *e) {}
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *s2 = wv;
            if (s2) { @try { PACCAttrUpdate(s2); } @catch (__unused NSException *e) {} }
        });
    });
}
- (void)didMoveToWindow {
    UIWindow *old = ((UIView *)(id)self).window;
    %orig;
    if (!((UIView *)(id)self).window && old) PACCAttrSetGrabberHiddenIn(old, nil, NO);
}
%end

%hook CCUIHeaderPocketView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (gEnabled && kPACPortScaleOn) return NO;
    return %orig;
}
%end

// Status bar items aligned to the grid: the left items start 6pt inside the left edge of the modules and the right items end 6pt
// inside their right edge (measured live from the module containers in window coordinates, so the 0.91 grid scale is accounted for).
static const CGFloat kPACCStatusInset = 6.0;
static void PACCStatusLeafExtent(UIView *root, UIWindow *win, CGFloat *minX, CGFloat *maxX) {
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (q.count && n++ < 120) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if (v.hidden || v.alpha < 0.01) continue;
        if (v.subviews.count == 0) {
            CGRect b = v.bounds;
            if (CGRectGetWidth(b) < 1.0) continue;
            // only what is really drawn: log/photo showed invisible leaves (empty carrier / signal items in airplane mode) pushing the
            // left group 13pt outside the grid
            BOOL drawn;
            if ([v isKindOfClass:UIImageView.class]) drawn = ((UIImageView *)v).image != nil || ((UIImageView *)v).highlightedImage != nil;
            else if ([v isKindOfClass:UILabel.class]) drawn = ((UILabel *)v).text.length > 0 || ((UILabel *)v).attributedText.length > 0;
            else drawn = v.layer.contents != nil || v.layer.sublayers.count > 0 ||
                         (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor) > 0.01);
            if (!drawn) continue;
            CGRect r = [v.layer convertRect:b toLayer:win.layer];
            if (CGRectGetMinX(r) < *minX) *minX = CGRectGetMinX(r);
            if (CGRectGetMaxX(r) > *maxX) *maxX = CGRectGetMaxX(r);
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
}
static BOOL PACCGridEdges(UIWindow *win, CGFloat *left, CGFloat *right) {
    CGFloat ww = CGRectGetWidth(win.bounds), lo = 1e9, hi = -1e9;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:win];
    NSUInteger n = 0;
    while (q.count && n++ < 900) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) containsString:@"ContentModuleContainerView"]) {
            CGRect r = [v.layer convertRect:v.bounds toLayer:win.layer];
            if (CGRectGetMinX(r) >= 0.0 && CGRectGetMaxX(r) <= ww && CGRectGetWidth(r) > 40.0) {
                lo = MIN(lo, CGRectGetMinX(r)); hi = MAX(hi, CGRectGetMaxX(r));
            }
            continue;
        }
        [q addObjectsFromArray:v.subviews];
    }
    if (hi < lo) return NO;
    *left = lo; *right = hi;
    return YES;
}
static BOOL PACCIsClosingNow(void);
static CGFloat gPACCStatusLand = 0.0; // 0 = bar still sliding in from below, 1 = landed on top of the real status bar
static void PACCRelayoutStatusBars(void);
static BOOL gPACCStatusSettling = NO;
%hook _UIStatusBarForegroundView
- (void)layoutSubviews {
    %orig;
    UIView *me = (UIView *)self;
    BOOL inCC = NO;
    for (UIView *p = me.superview; p; p = p.superview) {
        if ([NSStringFromClass(p.class) isEqualToString:@"CCUIStatusBar"]) { inCC = YES; break; }
    }
    UIWindow *win = me.window;
    if (!inCC || !win) return;
    BOOL on = gEnabled && !PACCLandscapeNow();
    BOOL closing = PACCIsClosingNow();
    CGFloat w = CGRectGetWidth(me.bounds);
    CGFloat gl = 0, gr = 0;
    BOOL haveGrid = on && PACCGridEdges(win, &gl, &gr);
    static NSString *lastDump;
    NSMutableString *dump = [NSMutableString string];
    // 1st pass: extent of ALL items of each side together (the battery view is its own subview next to the percentage label: moving
    // each one by its own dx made the battery land on top of the percentage)
    CGFloat sideMin[2] = {1e9, 1e9}, sideMax[2] = {-1e9, -1e9};
    NSArray<UIView *> *subs = me.subviews;
    NSUInteger ns = MIN(subs.count, (NSUInteger)24);
    CGFloat eMin[24], eMax[24];
    BOOL eOk[24];
    for (NSUInteger i = 0; i < 24; i++) { eMin[i] = 1e9; eMax[i] = -1e9; eOk[i] = NO; }
    if (on) {
        for (NSUInteger i = 0; i < ns; i++) {
            UIView *r = subs[i];
            CGFloat rw = CGRectGetWidth(r.bounds);
            if (rw < 1.0 || rw > w * 0.8) continue;
            int side = r.center.x < w * 0.5 ? 1 : 0;
            CGFloat mn = 1e9, mx = -1e9;
            PACCStatusLeafExtent(r, win, &mn, &mx);
            if (mx < mn) continue;
            eMin[i] = mn - r.transform.tx; eMax[i] = mx - r.transform.tx; eOk[i] = YES;
            sideMin[side] = MIN(sideMin[side], eMin[i]);
            sideMax[side] = MAX(sideMax[side], eMax[i]);
        }
    }
    // dx per item: the side is moved as one group onto the grid edge, then items that would still touch each other (Wi-Fi icon on the
    // network name after Wi-Fi is switched off and on, battery on the percentage) are pushed apart so nothing overlaps
    CGFloat itemDx[24];
    for (NSUInteger i = 0; i < 24; i++) itemDx[i] = 0.0;
    if (on) {
        for (int side = 0; side < 2; side++) {
            BOOL leftSide = side == 1;
            if (sideMax[side] < sideMin[side]) continue;
            CGFloat dx0;
            if (haveGrid) dx0 = leftSide ? (gl + kPACCStatusInset - sideMin[side]) : (gr - kPACCStatusInset - sideMax[side]);
            else dx0 = leftSide ? 34.0 : -34.0;
            dx0 = MAX(-120.0, MIN(120.0, dx0));
            if (closing && !leftSide) dx0 *= (1.0 - gPACCStatusLand);
            // items of this side ordered by x
            // plain insertion sort (a block cannot capture the C arrays)
            NSUInteger ord[24]; NSUInteger oc = 0;
            for (NSUInteger i = 0; i < ns; i++) {
                if (!eOk[i]) continue;
                if (((subs[i].center.x < w * 0.5) ? 1 : 0) != side) continue;
                NSUInteger j = oc++;
                while (j > 0 && eMin[ord[j - 1]] > eMin[i]) { ord[j] = ord[j - 1]; j--; }
                ord[j] = i;
            }
            const CGFloat kGap = 2.0;
            if (leftSide) {
                CGFloat edge = -1e9;
                for (NSUInteger oi = 0; oi < oc; oi++) {
                    NSUInteger i = ord[oi];
                    CGFloat d = dx0;
                    if (eMin[i] + d < edge + kGap) d = edge + kGap - eMin[i];
                    itemDx[i] = d;
                    edge = MAX(edge, eMax[i] + d);
                }
            } else {
                CGFloat edge = 1e9;
                for (NSUInteger oi = oc; oi > 0; oi--) {
                    NSUInteger i = ord[oi - 1];
                    CGFloat d = dx0;
                    if (eMax[i] + d > edge - kGap) d = edge - kGap - eMax[i];
                    itemDx[i] = d;
                    edge = MIN(edge, eMin[i] + d);
                }
            }
            [dump appendFormat:@"side%d content %.1f..%.1f grid %.1f..%.1f dx %.1f items %lu | ", side, sideMin[side], sideMax[side], haveGrid ? gl : -1, haveGrid ? gr : -1, dx0, (unsigned long)oc];
        }
    }
    for (NSUInteger i = 0; i < subs.count; i++) {
        UIView *r = subs[i];
        CGFloat rw = CGRectGetWidth(r.bounds);
        if (rw < 1.0 || rw > w * 0.8) { if (!CGAffineTransformIsIdentity(r.transform)) r.transform = CGAffineTransformIdentity; continue; }
        CGFloat dx = i < 24 ? itemDx[i] : 0.0;
        CGAffineTransform t = CGAffineTransformMakeTranslation(dx, 0);
        if (!CGAffineTransformEqualToTransform(r.transform, t)) r.transform = t;
    }
    // stock items slide/fade in after Wi-Fi etc. change: measure once more when they have settled. ONE pending pass at a time and no
    // scheduling from inside that pass (the first version shared one signature between several bars: they kept changing it for each other,
    // every layout queued two more relayouts and SpringBoard never came back = watchdog hang)
    {
        static BOOL pending = NO;
        static NSString *lastSig;
        NSString *sig = [NSString stringWithFormat:@"%.0f/%.0f/%.0f/%.0f", sideMin[0], sideMax[0], sideMin[1], sideMax[1]];
        if (!gPACCStatusSettling && !pending && !closing && ![sig isEqualToString:lastSig]) {
            lastSig = sig;
            pending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                pending = NO;
                gPACCStatusSettling = YES;
                PACCRelayoutStatusBars();
                gPACCStatusSettling = NO;
            });
        }
    }
    if (dump.length && ![dump isEqualToString:lastDump]) { lastDump = [dump copy]; PACCSizeLog([@"statusbar fg: " stringByAppendingString:dump]); }
}
%end

// While Control Center closes, the stock close slides the CCUIStatusBar up (y 70 -> 0, log "sbdiag") until it sits right on top of the
// real status bar. Read that stock on-screen position every frame and turn it into gPACCStatusLand (0 = bar still below the real
// status bar, 1 = on top of it) so the right items avoid the real Wi-Fi/network items in step with the stock motion.
static CADisplayLink *gPACCSBDiagLink = nil;
static CFTimeInterval gPACCSBDiagStart = 0.0;
@interface PACCSBDiag : NSObject
+ (void)tick:(CADisplayLink *)l;
@end
@implementation PACCSBDiag
+ (void)tick:(CADisplayLink *)l {
    CFTimeInterval now = CACurrentMediaTime();
    if (!PACCIsClosingNow() || now - gPACCSBDiagStart > 2.0) {
        [l invalidate]; gPACCSBDiagLink = nil;
        if (!PACCIsClosingNow()) { gPACCStatusLand = 0.0; PACCRelayoutStatusBars(); }
        return;
    }
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (q.count && n++ < 500) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:@"CCUIStatusBar"]) {
                CALayer *pl = v.layer.presentationLayer ?: v.layer;
                CGRect pr = [pl convertRect:pl.bounds toLayer:w.layer];
                // no gradual movement: the right items step aside once, as soon as the stock slide has brought the bar over the real
                // status bar (on-screen y within the bar's own height), and step back if the close is cancelled
                CGFloat land = (CGRectGetMinY(pr) < CGRectGetHeight(pr) * 0.5) ? 1.0 : 0.0;
                if (fabs(land - gPACCStatusLand) > 0.001) { gPACCStatusLand = land; PACCRelayoutStatusBars(); }
                static CFTimeInterval last = 0;
                if (now - last > 0.06) { last = now; PACCSizeLog([NSString stringWithFormat:@"statusland y %.1f land %.2f", CGRectGetMinY(pr), land]); }
                return;
            }
            [q addObjectsFromArray:v.subviews];
        }
    }
}
@end
static void PACCStartSBDiag(void) {
    if (gPACCSBDiagLink) return;
    gPACCSBDiagStart = CACurrentMediaTime();
    gPACCSBDiagLink = [CADisplayLink displayLinkWithTarget:PACCSBDiag.class selector:@selector(tick:)];
    [gPACCSBDiagLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

// Diagnostics only: structure and on-screen frames of the REAL status bar items (outside Control Center) and of the CC bar items,
// sampled while Control Center opens, to see which real item (Wi-Fi, signal...) the CC items run into.
__attribute__((unused)) static void PACCDumpBarItems(NSString *tag) {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        BOOL ccw = [NSStringFromClass(w.class) containsString:@"ControlCenter"];
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (q.count && n++ < 700) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:@"_UIStatusBarForegroundView"]) {
                NSMutableString *d = [NSMutableString string];
                NSMutableArray<UIView *> *q2 = [NSMutableArray arrayWithArray:v.subviews];
                NSUInteger m = 0;
                while (q2.count && m++ < 80) {
                    UIView *x = q2.firstObject; [q2 removeObjectAtIndex:0];
                    CGRect r = [x.layer convertRect:x.bounds toLayer:w.layer];
                    if (x.subviews.count == 0 && !x.hidden && x.alpha > 0.01 && CGRectGetWidth(r) > 1.0)
                        [d appendFormat:@"%@ x%.0f..%.0f y%.0f a%.2f | ", NSStringFromClass(x.class), CGRectGetMinX(r), CGRectGetMaxX(r), CGRectGetMinY(r), x.alpha];
                    [q2 addObjectsFromArray:x.subviews];
                }
                NSMutableString *chain = [NSMutableString string];
                CGFloat eff = 1.0;
                for (UIView *a = v; a && a != w; a = a.superview) { eff *= a.alpha; [chain appendFormat:@"%@(a%.2f%@) < ", NSStringFromClass(a.class), a.alpha, a.hidden ? @" H" : @""]; }
                PACCSizeLog([NSString stringWithFormat:@"baritems %@ %@ win %@ eff %.2f chain %@ items: %@", tag, ccw ? @"CC" : @"REAL", NSStringFromClass(w.class), eff, chain, d]);
                continue;
            }
            [q addObjectsFromArray:v.subviews];
        }
    }
}
// Open side: while the Control Center bar slides down over the real status bar (CC bar on-screen y between -14 and 30) the
// real bar's trailing items (signal/Wi-Fi/battery, x 321..367 in the log) sit under the CC battery. They step aside to the left by
// kPACCOpenWifiDodge in one step while the CC bar is over them, and are put back as soon as it has passed. The CC bar's own position
// is only read; nothing is timed or eased by the tweak.
static const CGFloat kPACCOpenWifiDodge = 42.0;
static CADisplayLink *gPACCOpenLink = nil;
static CFTimeInterval gPACCOpenStart = 0.0;
static void PACCSetRealTrailingShift(CGFloat tx) {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (q.count && n++ < 700) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:@"_UIStatusBarForegroundView"]) {
                BOOL inCCBar = NO;
                for (UIView *a = v.superview; a; a = a.superview) if ([NSStringFromClass(a.class) isEqualToString:@"CCUIStatusBar"]) { inCCBar = YES; break; }
                if (!inCCBar) {
                    CGFloat fw = CGRectGetWidth(v.bounds);
                    for (UIView *r in v.subviews) {
                        if (CGRectGetWidth(r.bounds) < 20.0 || CGRectGetWidth(r.bounds) > fw * 0.8 || r.center.x < fw * 0.5) continue;
                        CGAffineTransform t = CGAffineTransformMakeTranslation(tx, 0);
                        if (!CGAffineTransformEqualToTransform(r.transform, t)) r.transform = t;
                    }
                }
                continue;
            }
            [q addObjectsFromArray:v.subviews];
        }
    }
}
@interface PACCOpenAvoid : NSObject
+ (void)tick:(CADisplayLink *)l;
@end
@implementation PACCOpenAvoid
+ (void)tick:(CADisplayLink *)l {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - gPACCOpenStart > 1.4) { [l invalidate]; gPACCOpenLink = nil; PACCSetRealTrailingShift(0.0); return; }
    // 0.8.144: the CC status bar items are aligned to the grid in layoutSubviews only; while the grid is still scaling in (bottom-swipe
    // opening) that measurement is stale and stays wrong. Re-measure every frame while opening (position only, no animation).
    if (!PACCIsClosingNow()) PACCRelayoutStatusBars();
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (q.count && n++ < 500) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:@"CCUIStatusBar"]) {
                CALayer *pl = v.layer.presentationLayer ?: v.layer;
                CGRect pr = [pl convertRect:pl.bounds toLayer:w.layer];
                // only while the CC items really sit over the real ones: the CC bar starts above the screen (y -31 in the log) and
                // reaches the real items' row (y ~7..27) a little later, so nothing moves before that
                CGFloat by = CGRectGetMinY(pr);
                BOOL over = (by > -14.0 && by < 30.0);
                PACCSetRealTrailingShift(over ? -kPACCOpenWifiDodge : 0.0);
                static BOOL lastOver = NO;
                if (over != lastOver) { lastOver = over; PACCSizeLog([NSString stringWithFormat:@"openavoid y %.1f over %d", CGRectGetMinY(pr), (int)over]); }
                return;
            }
            [q addObjectsFromArray:v.subviews];
        }
    }
}
@end
static void PACCStartOpenAvoid(void) {
    if (!gEnabled || gPACCOpenLink) return;
    gPACCOpenStart = CACurrentMediaTime();
    gPACCOpenLink = [CADisplayLink displayLinkWithTarget:PACCOpenAvoid.class selector:@selector(tick:)];
    [gPACCOpenLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

static void PACCDumpBarItemsOpening(void) {
    PACCStartOpenAvoid();   // 0.8.160k: the status-bar dumps (5 view walks + log lines at open) are gone, they ran on the main thread while CC opened
}

static void PACCRelayoutStatusBars(void) {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
        NSUInteger n = 0;
        while (q.count && n++ < 400) {
            UIView *v = q.firstObject; [q removeObjectAtIndex:0];
            if ([NSStringFromClass(v.class) isEqualToString:@"_UIStatusBarForegroundView"]) { [v setNeedsLayout]; [v layoutIfNeeded]; continue; }
            [q addObjectsFromArray:v.subviews];
        }
    }
}

extern "C" void PACCRelayoutStatusBarsExt(void) { PACCRelayoutStatusBars(); }

%hook CCUIStatusLabelViewContainerView
- (void)setAlpha:(CGFloat)a { %orig(gEnabled ? 0.0 : a); }
- (void)setHidden:(BOOL)h { %orig(gEnabled ? YES : h); }
- (void)layoutSubviews { %orig; if (gEnabled && !((UIView *)self).hidden) ((UIView *)self).hidden = YES; }
%end

%hook CCUIModuleCollectionView
- (void)setFrame:(CGRect)frame {
    if (gEnabled && kPACPortScaleOn && !PACCLandscapeNow() && CGRectGetHeight(UIScreen.mainScreen.bounds) < 800.0) {
        frame.origin.y -= 74.0;
    }
    %orig(frame);
}
- (void)didMoveToWindow {
    %orig;
    if (!gEnabled) return;
    if (self.window) {
        [PACC.shared installMediaPlayerOnCollectionView:(UIScrollView *)self];
        [PACC.shared installPromoPageOnCollectionView:(UIScrollView *)self];
    }
}

- (void)layoutSubviews {
    static void *kPACCInLayoutKey = &kPACCInLayoutKey;

    if (objc_getAssociatedObject(self, kPACCInLayoutKey)) {
        %orig;
        return;
    }

    objc_setAssociatedObject(self, kPACCInLayoutKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    PACCLandBeginPass((UIView *)(id)self);
    %orig;
    PACCLandEndPass((UIView *)(id)self);
    PACCFreeResizeApplyFrame();
    if (!gEnabled) {
        objc_setAssociatedObject(self, kPACCInLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    UIScrollView *scroll = (UIScrollView *)(id)self;

    [PACC.shared layoutMediaPlayerForCollectionView:scroll];
    [PACC.shared layoutPromoPageForCollectionView:scroll];
    PACCClonesRelayout(scroll);

    if (fabs(scroll.contentOffset.x) > 0.25 || fabs(scroll.contentOffset.y) > 0.25) {
        [scroll setContentOffset:CGPointZero animated:NO];
    }

    BOOL notched = (CGRectGetHeight(UIScreen.mainScreen.bounds) >= 800.0);
    if (!notched && !gPagerScrubbing) {
        CGFloat span = PageSpan();
        if (span > 0.0) {
            CATransform3D t = self.layer.sublayerTransform;
            CATransform3D wantT = PACCDesiredTransform(t, (UIView *)(id)self, PACCLandShiftNow(), -(CGFloat)gCurrentPage * span);
            if (!PACCTransformClose(t, wantT)) self.layer.sublayerTransform = wantT;
        }
    }

    objc_setAssociatedObject(self, kPACCInLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

#define kPACCCloseLandDrop 170.0

// Home-button iPhones: Control Center opens from the bottom edge and closes downwards.
// Decided from the hardware model, not the screen height (the fullscreen resolution hack
// makes a home-button phone look like a notched one).
static BOOL PACCHomeButtonDevice(void) {
    static BOOL cached = NO, value = NO;
    if (cached) return value;
    struct utsname u; uname(&u);
    NSString *m = [NSString stringWithUTF8String:u.machine];
    int major = 0, minor = 0;
    if ([m hasPrefix:@"iPhone"] && sscanf(m.UTF8String, "iPhone%d,%d", &major, &minor) == 2) {
        if (major < 10) value = YES;
        else if (major == 10) value = (minor == 1 || minor == 2 || minor == 4 || minor == 5);
        else if (major == 12) value = (minor == 8);
        else if (major == 14) value = (minor == 6);
    }
    cached = YES;
    return value;
}
static void PACCApplyExpandShiftEx(BOOL animated);
static NSUInteger gPACCDismissToken = 0;
static NSInteger gPACCPState = -1;
static CGFloat gPACCDismissDir = 0.0;

// Which way is the overlay content moving right now? > 0 = down, < 0 = up. Compares a module
// container's on-screen (presentation) position with its model position, so it follows the real
// gesture (also with tweaks that bring Control Center in from the top).
static CGFloat PACCSampleCloseDirection(UIViewController *ov) {
    UIViewController *col = ov ? ModuleCollection(ov) : nil;
    Class cc = NSClassFromString(@"CCUIContentModuleContainerView");
    if (!col.view || !cc) return 0.0;
    for (UIView *v in col.view.subviews) {
        if (![v isKindOfClass:cc] || v.hidden || !v.window) continue;
        CALayer *pl = v.layer.presentationLayer;
        if (!pl) continue;
        CGRect pr = [pl convertRect:pl.bounds toLayer:nil];
        CGRect mr = [v convertRect:v.bounds toView:nil];
        return CGRectGetMidY(pr) - CGRectGetMidY(mr);
    }
    return 0.0;
}

static BOOL PACCPanActive(UIViewController *ov) {
    for (UIView *v = ov.view; v; v = v.superview) {
        for (UIGestureRecognizer *gr in v.gestureRecognizers) {
            if (![gr isKindOfClass:UIPanGestureRecognizer.class] && ![gr isKindOfClass:UILongPressGestureRecognizer.class]) continue;
            if (gr.state == UIGestureRecognizerStateBegan || gr.state == UIGestureRecognizerStateChanged) return YES;
        }
    }
    return NO;
}

static void PACCDumpOverlayMethods(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    unsigned int n = 0;
    Class *all = objc_copyClassList(&n);
    for (unsigned int i = 0; i < n; i++) {
        const char *cn = class_getName(all[i]);
        if (strncmp(cn, "CCUIContentModule", 17) != 0 && strncmp(cn, "CCUIModuleCollection", 20) != 0 && strncmp(cn, "CCUIExpand", 10) != 0 && strncmp(cn, "CCUIMenuModule", 14) != 0 && strncmp(cn, "CCUIOverlay", 11) != 0 && strncmp(cn, "CCUIModularControlCenterOverlay", 31) != 0) continue;
        NSMutableString *line = [NSMutableString stringWithFormat:@"methods %s (super %s):", cn, class_getSuperclass(all[i]) ? class_getName(class_getSuperclass(all[i])) : "-"];
        unsigned int mc = 0;
        Method *ms = class_copyMethodList(all[i], &mc);
        for (unsigned int j = 0; j < mc; j++) [line appendFormat:@" %s", sel_getName(method_getName(ms[j]))];
        free(ms);
        PACCSizeLog(line);
    }
    free(all);
}

static NSInteger gPACCLastStable = 0;
static BOOL gPACCClosingNow = NO;
static BOOL PACCIsClosingNow(void) { return gPACCClosingNow; }
static BOOL PACCStatusKeepVisible(void) {
    return gEnabled && gPACCLastStable == 1 && !gPACCClosingNow && !gEditModeActive && !gCCAModuleExpanded;
}
extern "C" BOOL PACCClosingNowExt(void);
BOOL PACCClosingNowExt(void) { return gPACCClosingNow; }
NSInteger PACCPresentationStateExt(void) { return gPACCPState; }   // 0.8.160: squeeze driver stays alive while CC is being pulled (2/3)

#define kPACCLandExtra 420.0
#define kPACCLandExtraLandscape 140.0 // landscape screen is only ~375pt tall, so a smaller extra drop is enough

static CGAffineTransform (*PACCOrigSlideTransform)(id, SEL, id, CGFloat) = NULL;
static NSUInteger gPACCTfLogCount = 0;

// Real hook: CCUIOverlaySlideUpPresentationProvider (the bottom-up Control Center) computes the
// container transform from the transition state. While the CC is closing we add extra downward
// translation proportional to (1 - presentationProgress), so the stock animation itself lands lower.
static CGAffineTransform PACCSlideTransformHook(id self, SEL _cmd, id state, CGFloat h) {
    CGAffineTransform t = PACCOrigSlideTransform(self, _cmd, state, h);
    {   // 0.8.160w: diagnostic only - what the stock provider returns while the CC moves (to see whether it moves with the finger when pulled from the status bar)
        static NSUInteger sStockLog = 0;
        double pp = 1.0;
        SEL pps = NSSelectorFromString(@"presentationProgress");
        if (state && [state respondsToSelector:pps]) pp = ((double (*)(id, SEL))objc_msgSend)(state, pps);
        if (sStockLog < 0) {
            sStockLog++;
            if (sStockLog == 1 && state) {   // once: which selectors the state object has (the progress selector may be named differently on this iOS)
                NSMutableString *ms = [NSMutableString stringWithFormat:@"stock slide state %@:", NSStringFromClass([state class])];
                unsigned int mc = 0; Method *mm = class_copyMethodList([state class], &mc);
                for (unsigned int j = 0; j < mc; j++) [ms appendFormat:@" %s", sel_getName(method_getName(mm[j]))];
                free(mm);
                PACCSizeLog(ms);
            }
            PACCSizeLog([NSString stringWithFormat:@"stock slide p %.3f ty %.1f h %.1f tx %.1f a %.3f d %.3f", pp, t.ty, h, t.tx, t.a, t.d]);
        }
    }
    volatile BOOL extraDropOn = YES;   // 0.8.160aa: back on (bottom-up CC = SlideUp provider only; the iOS 16 StatusBar provider is not hooked, so it stays stock)
    if (!extraDropOn || !gEnabled) return t;   // 0.8.160m: opening gets the same extra drop as closing, so it starts exactly where the close landed (no hold at the stock position)
    BOOL land = PACCLandscapeNow();
    double p = 1.0;
    SEL ps = NSSelectorFromString(@"presentationProgress");
    if (state && [state respondsToSelector:ps]) p = ((double (*)(id, SEL))objc_msgSend)(state, ps);
    if (p >= 0.999) return t;
    if (p < 0.0) p = 0.0;
    CGFloat extra = (CGFloat)((1.0 - p) * (land ? kPACCLandExtraLandscape : kPACCLandExtra));
    {   // 0.8.160ab: one line per distinct progress (the provider is asked once per module), so a whole pull / close fits in the log
        static double sLastP = -9.0;
        if (gPACCTfLogCount < 300 && fabs(p - sLastP) > 0.004) {
            gPACCTfLogCount++; sLastP = p;
            PACCSizeLog([NSString stringWithFormat:@"slideTransform%@ p %.3f ty %.1f + %.1f h %.1f", land ? @"(land)" : @"", p, t.ty, extra, h]);
        }
    }
    t.ty += extra;
    return t;
}

// 0.8.160y: log-only hooks on the iOS 16 presentation providers: which one is active and what progress / transform it asks for
#define PACC_PROV_LOG(NAME) \
static id (*PACCOrigBatch_##NAME)(id, SEL, id, id) = NULL; \
static id PACCHookBatch_##NAME(id self, SEL _cmd, id st, id prev) { \
    static NSUInteger n = 0; \
    if (n < 0) { n++; double pp = -1, pv = -1; SEL ps = NSSelectorFromString(@"presentationProgress"); \
        if (st && [st respondsToSelector:ps]) pp = ((double (*)(id, SEL))objc_msgSend)(st, ps); \
        if (prev && [prev respondsToSelector:ps]) pv = ((double (*)(id, SEL))objc_msgSend)(prev, ps); \
        PACCSizeLog([NSString stringWithFormat:@"provider " #NAME " batch p %.3f prev %.3f", pp, pv]); } \
    return PACCOrigBatch_##NAME(self, _cmd, st, prev); \
}
PACC_PROV_LOG(SlideUp)
PACC_PROV_LOG(StatusBar)
PACC_PROV_LOG(ScaleFade)
static CGAffineTransform (*PACCOrigSBTransform)(id, SEL, id, CGFloat) = NULL;
static CGAffineTransform PACCSBTransformHook(id self, SEL _cmd, id state, CGFloat h) {
    CGAffineTransform t = PACCOrigSBTransform(self, _cmd, state, h);
    static NSUInteger n = 0;
    if (n < 0) { n++; double pp = -1; SEL ps = NSSelectorFromString(@"presentationProgress");
        if (state && [state respondsToSelector:ps]) pp = ((double (*)(id, SEL))objc_msgSend)(state, ps);
        PACCSizeLog([NSString stringWithFormat:@"statusbar provider transform p %.3f ty %.1f h %.1f", pp, t.ty, h]); }
    return t;
}
static void PACCInstallProviderLogHooks(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    SEL bs = NSSelectorFromString(@"animationBatchForTransitionState:previousTransitionState:");
    struct { const char *cn; IMP hook; IMP *orig; } L[] = {
        { "CCUIOverlaySlideUpPresentationProvider", (IMP)PACCHookBatch_SlideUp, (IMP *)&PACCOrigBatch_SlideUp },
        { "CCUIOverlayStatusBarPresentationProvider", (IMP)PACCHookBatch_StatusBar, (IMP *)&PACCOrigBatch_StatusBar },
        { "CCUIOverlayScaleFadePresentationProvider", (IMP)PACCHookBatch_ScaleFade, (IMP *)&PACCOrigBatch_ScaleFade },
    };
    for (int i = 0; i < 3; i++) {
        Class c = NSClassFromString([NSString stringWithUTF8String:L[i].cn]);
        Method m = c ? class_getInstanceMethod(c, bs) : NULL;
        if (!m || method_getNumberOfArguments(m) != 4) { PACCSizeLog([NSString stringWithFormat:@"provider log hook: %s batch method missing", L[i].cn]); continue; }
        char *rt = method_copyReturnType(m); BOOL okRet = rt && rt[0] == '@'; free(rt);
        if (!okRet) continue;
        *L[i].orig = method_getImplementation(m);
        method_setImplementation(m, L[i].hook);
    }
    Class sb = NSClassFromString(@"CCUIOverlayStatusBarPresentationProvider");
    Method tm = sb ? class_getInstanceMethod(sb, NSSelectorFromString(@"_transformForTransitionState:rubberBandingHeight:")) : NULL;
    if (tm) {
        char *rt = method_copyReturnType(tm); BOOL ok = rt && strncmp(rt, "{CGAffineTransform", 18) == 0 && method_getNumberOfArguments(tm) == 4; free(rt);
        if (ok) { PACCOrigSBTransform = (CGAffineTransform (*)(id, SEL, id, CGFloat))method_getImplementation(tm); method_setImplementation(tm, (IMP)PACCSBTransformHook); }
    }
}

static void PACCInstallProviderHook(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    Class c = NSClassFromString(@"CCUIOverlaySlideUpPresentationProvider");
    SEL sel = NSSelectorFromString(@"_transformForTransitionState:rubberBandingHeight:");
    Method m = c ? class_getInstanceMethod(c, sel) : NULL;
    if (!m) { PACCSizeLog(@"provider hook: method not found"); return; }
    char *rt = method_copyReturnType(m);
    BOOL okRet = rt && strncmp(rt, "{CGAffineTransform", 18) == 0;
    NSString *rts = rt ? [NSString stringWithUTF8String:rt] : @"?";
    free(rt);
    char *a3 = method_copyArgumentType(m, 3);
    BOOL okArg = method_getNumberOfArguments(m) == 4 && a3 && (a3[0] == 'd' || a3[0] == 'f');
    NSString *a3s = a3 ? [NSString stringWithUTF8String:a3] : @"?";
    free(a3);
    PACCSizeLog([NSString stringWithFormat:@"provider hook: ret %@ arg3 %@ enc %s ok %d", rts, a3s, method_getTypeEncoding(m), (int)(okRet && okArg)]);
    if (!(okRet && okArg)) return;
    PACCOrigSlideTransform = (CGAffineTransform (*)(id, SEL, id, CGFloat))method_getImplementation(m);
    method_setImplementation(m, (IMP)PACCSlideTransformHook);
}

// Diagnostics for the hold-to-expand / close animation position: log what the stock frame
// providers return (only installed if the return type is really a CGRect and there are no args).
#define PACC_RECT_LOG_HOOK(NAME, CLS, SELNAME) \
static CGRect (*PACCOrig_##NAME)(id, SEL) = NULL; \
static NSUInteger gPACCCnt_##NAME = 0; \
static CGRect PACCHook_##NAME(id self, SEL _cmd) { \
    CGRect r = PACCOrig_##NAME(self, _cmd); \
    if (gPACCCnt_##NAME < 24) { gPACCCnt_##NAME++; \
        PACCSizeLog([NSString stringWithFormat:@"rect " SELNAME " %@ cls %@", NSStringFromCGRect(r), NSStringFromClass([self class])]); } \
    return r; \
}
PACC_RECT_LOG_HOOK(cfe, 0, "_containerFrameForExpandedState")
PACC_RECT_LOG_HOOK(pfe, 0, "_presentationFrameForExpandedState")
static char kPACCExpRectKeyStorage;
static CGRect (*PACCOrig_contfe)(id, SEL) = NULL;
static NSUInteger gPACCCnt_contfe = 0;
static CGFloat gPACCExpW = 414.0;
static CGRect PACCHook_contfe(id self, SEL _cmd) {
    CGRect r = PACCOrig_contfe(self, _cmd);
    if (r.size.width > 200.0) gPACCExpW = r.size.width;
    if (!CGRectIsEmpty(r)) objc_setAssociatedObject(self, &kPACCExpRectKeyStorage, [NSValue valueWithCGRect:r], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (gPACCCnt_contfe < 24) { gPACCCnt_contfe++; PACCSizeLog([NSString stringWithFormat:@"rect _contentFrameForExpandedState %@ cls %@", NSStringFromCGRect(r), NSStringFromClass([self class])]); }
    return r;
}

// The stock expand/collapse animation starts from / lands on the module's RAW rest frame, but on
// home-button phones the module grid is shown scaled (0.91) and shifted by cv.layer.sublayerTransform,
// so the animation ended ~15pt/33pt away from the visible tile. Map the raw rect through that transform.
static CGRect PACCVisualRect(CGRect R) {
    if (!gEnabled || CGRectIsEmpty(R) || CGRectIsNull(R)) return R;
    UIViewController *ov = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    UIView *cv = ov ? ModuleCollection(ov).view : nil;
    if (!cv) return R;
    CGAffineTransform at = CATransform3DGetAffineTransform(cv.layer.sublayerTransform);
    if (CGAffineTransformIsIdentity(at)) return R;
    CGRect Rc = [cv convertRect:R fromView:nil];
    CGFloat cx = CGRectGetMidX(cv.bounds), cy = CGRectGetMidY(cv.bounds);
    CGFloat xs[2] = { CGRectGetMinX(Rc), CGRectGetMaxX(Rc) }, ys[2] = { CGRectGetMinY(Rc), CGRectGetMaxY(Rc) };
    CGFloat minX = CGFLOAT_MAX, minY = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
    for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++) {
        CGFloat dx = xs[i] - cx, dy = ys[j] - cy;
        CGFloat px = cx + at.a * dx + at.c * dy + at.tx;
        CGFloat py = cy + at.b * dx + at.d * dy + at.ty;
        minX = MIN(minX, px); maxX = MAX(maxX, px); minY = MIN(minY, py); maxY = MAX(maxY, py);
    }
    return [cv convertRect:CGRectMake(minX, minY, maxX - minX, maxY - minY) toView:nil];
}

static CGRect (*PACCOrig_cfr)(id, SEL) = NULL;
static CGRect (*PACCOrig_cro)(id, SEL) = NULL;
static NSUInteger gPACCCnt_restfix = 0;
// ---------------------------------------------------------------------------------------------
// Hold-to-expand / close landing on the visible (scaled) tile WITHOUT touching the rects stock reads.
// (Returning a corrected _contentFrameForRestState made FCUIActivityListContentView of Focus grow
// +15pt and its round button sink 3.5pt on every cycle - log v0.8.57/58.) Stock animates the content
// wrapper between the raw rest rect and the expanded rect (full screen). Instead we leave stock alone
// and, every frame, give that wrapper a layer transform that maps raw -> visual rect, blended by the
// animation progress p = (expandedW - w) / (expandedW - restW): p = 1 at rest, 0 when expanded.
// ---------------------------------------------------------------------------------------------
static const void *kPACCRawRestKey = &kPACCRawRestKey;
static const void *kPACCFixedKey = &kPACCFixedKey;
static const void *kPACCBigHiddenKey = &kPACCBigHiddenKey;
static CFTimeInterval gPACCFixUntil = 0.0;
static NSHashTable<UIViewController *> *gPACCSeenVCs;
static NSInteger gPACCFixLog = 160;

static UIView *PACCFindWrapper(UIView *root) {
    static Class wc;
    if (!wc) wc = NSClassFromString(@"CCUIContentModuleContentContainerView");
    if (!wc) return nil;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
    NSUInteger n = 0;
    while (q.count && n < 40) {
        UIView *v = q.firstObject; [q removeObjectAtIndex:0]; n++;
        if ([v isKindOfClass:wc]) return v;
        [q addObjectsFromArray:v.subviews];
    }
    return nil;
}

static BOOL PACCInTransitionView(UIView *v) {
    for (UIView *a = v; a; a = a.superview) if ([NSStringFromClass(a.class) containsString:@"TransitionView"]) return YES;
    return NO;
}

// The landing correction is applied as a PRESENTATION-ONLY animation (from == to), never as
// layer.transform: a real transform changes view.frame, stock reads that frame while the module is in
// transition, and the Focus list grew +16pt / its round button sank ~4pt every cycle (log 38bbb1df).
static NSString *const kPACCLandAnimKey = @"PACLandFix";
static void PACCResetRestFixOn(UIView *wr) {
    [wr.layer removeAnimationForKey:kPACCLandAnimKey];
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    wr.layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    objc_setAssociatedObject(wr, kPACCFixedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Drop every landing transform we may still hold (CC dismissed / re-presented, module closed). A stale
// transform left on a module's content wrapper shifted Focus / Flashlight / Mirroring content down and
// clipped it (screenshot IMG_3945) because the display link had paused before the module left the
// transition view.
void PACCResetRestFixAll(void) {
    for (UIViewController *m in [gPACCSeenVCs allObjects]) {
        if (!m.view) continue;
        UIView *wr = PACCFindWrapper(m.view);
        if (wr && objc_getAssociatedObject(wr, kPACCFixedKey)) PACCResetRestFixOn(wr);
    }
}

@interface PACCRestFixer : NSObject
@property (nonatomic, strong) CADisplayLink *link;
- (void)tick:(CADisplayLink *)l;
@end
static PACCRestFixer *sPACCFixer;

@implementation PACCRestFixer
- (void)tick:(CADisplayLink *)l {
    BOOL active = NO;
    if (gEnabled) { // portrait AND landscape: the rect is mapped through the collection view's own sublayerTransform
        // The expanded module is no longer in the overlay's child tree during the transition, so
        // iterate the module VCs seen by the rest-frame hook instead of walking the overlay.
        for (UIViewController *m in [gPACCSeenVCs allObjects]) {
            UIView *view = m.view;
            if (!view) continue;
            NSValue *rawV = objc_getAssociatedObject(m, kPACCRawRestKey);
            UIView *wr = rawV ? PACCFindWrapper(view) : nil;
            if (!wr) continue;
            BOOL ours = objc_getAssociatedObject(wr, kPACCFixedKey) != nil;
            if (!view.window) {
                if (ours) PACCResetRestFixOn(wr);
                continue;
            }
            if (!PACCInTransitionView(view)) {
                // Right after the module is put back into the grid, the container view's presentation
                // layer still has the full expanded size (log: pwin {378,671} vs model {152,70}) and
                // shrinks to the tile for ~0.3s. Our tall "big module" material (tag 182100) is a child of
                // that container, so it showed as a huge blob collapsing onto the tile. Hide it meanwhile.
                UIView *bigv = [view viewWithTag:182100];
                if (bigv) {
                    CALayer *vp = view.layer.presentationLayer;
                    BOOL mism = vp && (fabs(vp.bounds.size.width - view.bounds.size.width) > 2.0 ||
                                       fabs(vp.bounds.size.height - view.bounds.size.height) > 2.0);
                    BOOL hid = objc_getAssociatedObject(bigv, kPACCBigHiddenKey) != nil;
                    if (mism) {
                        active = YES;
                        if (!hid) {
                            [CATransaction begin]; [CATransaction setDisableActions:YES];
                            bigv.layer.opacity = 0.0;
                            [CATransaction commit];
                            objc_setAssociatedObject(bigv, kPACCBigHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            PACCSizeLog([NSString stringWithFormat:@"landfix hide big material (container presentation %@ vs model %@)", NSStringFromCGSize(vp.bounds.size), NSStringFromCGSize(view.bounds.size)]);
                        }
                    } else if (hid) {
                        [CATransaction begin]; [CATransaction setDisableActions:YES];
                        bigv.layer.opacity = 1.0;
                        [CATransaction commit];
                        objc_setAssociatedObject(bigv, kPACCBigHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                }
                if (ours) PACCResetRestFixOn(wr);
                continue;
            }
            active = YES;
            CGRect R = rawV.CGRectValue;
            CGRect V = PACCVisualRect(R);
            if (CGRectIsEmpty(R) || CGRectIsEmpty(V) || R.size.width < 1.0) continue;
            CALayer *pl = wr.layer.presentationLayer ?: wr.layer;
            CGFloat w = pl.bounds.size.width;
            // Expanded size differs per module (Focus/Connectivity: full screen 414x736, Flashlight:
            // {146,390}); using one global width left p at ~0.8 for narrow modules, i.e. the expanded
            // content stayed shifted/scaled ("sometimes the position is off").
            NSValue *ev = objc_getAssociatedObject(m, &kPACCExpRectKeyStorage);
            CGSize E = ev ? ev.CGRectValue.size : (view.window ? view.window.bounds.size : CGSizeMake(gPACCExpW, 736.0));
            CGFloat h = pl.bounds.size.height;
            CGFloat spanW = E.width - R.size.width, spanH = E.height - R.size.height;
            CGFloat cur, exp0, rest0, span;
            if (spanW >= spanH || spanW > 30.0) { cur = w; exp0 = E.width; rest0 = R.size.width; span = spanW; }
            else { cur = h; exp0 = E.height; rest0 = R.size.height; span = spanH; }
            if (span < 1.0) continue;
            CGFloat p = MAX(0.0, MIN(1.0, (exp0 - cur) / span));
            (void)rest0;
            CGFloat s = V.size.width / R.size.width;
            CGFloat A = 1.0 + (s - 1.0) * p;
            CGPoint Rc = CGPointMake(CGRectGetMidX(R), CGRectGetMidY(R));
            CGPoint Vc = CGPointMake(CGRectGetMidX(V), CGRectGetMidY(V));
            CGFloat tx = (Vc.x - s * Rc.x) * p, ty = (Vc.y - s * Rc.y) * p;
            CGPoint C = pl.position;
            CGFloat dx = (A - 1.0) * C.x + tx, dy = (A - 1.0) * C.y + ty;
            CATransform3D T = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0.0), A, A, 1.0);
            {
                CABasicAnimation *la = [CABasicAnimation animationWithKeyPath:@"transform"];
                NSValue *tv = [NSValue valueWithCATransform3D:T];
                la.fromValue = tv; la.toValue = tv;
                la.duration = 1.0; la.removedOnCompletion = NO; la.fillMode = kCAFillModeBoth;
                [CATransaction begin]; [CATransaction setDisableActions:YES];
                [wr.layer addAnimation:la forKey:kPACCLandAnimKey];
                [CATransaction commit];
            }
            objc_setAssociatedObject(wr, kPACCFixedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (gPACCFixLog > 0 && p > 0.005 && !(p > 0.995 && fabs(w - R.size.width) < 0.3)) {
                gPACCFixLog--;
                PACCSizeLog([NSString stringWithFormat:@"landfix w %.1f pos %@ p %.2f A %.3f d %.1f,%.1f raw %@ vis %@", w, NSStringFromCGPoint(C), p, A, dx, dy, NSStringFromCGRect(R), NSStringFromCGRect(V)]);
            }
        }
    }
    if (!active && CACurrentMediaTime() > gPACCFixUntil) l.paused = YES;
}
@end

static void PACCKickRestFixer(void) {
    gPACCFixUntil = CACurrentMediaTime() + 2.5;
    if (!sPACCFixer) {
        sPACCFixer = [PACCRestFixer new];
        sPACCFixer.link = [CADisplayLink displayLinkWithTarget:sPACCFixer selector:@selector(tick:)];
        [sPACCFixer.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    sPACCFixer.link.paused = NO;
}

static NSUInteger gPACCRestCycle = 0;
// _contentFrameForRestState / contentRestOverrideFrame are only OBSERVED now (raw rect stored per module).
static CGRect PACCHook_cfr(id self, SEL _cmd) {
    CGRect r = PACCOrig_cfr(self, _cmd);
    if ([(id)self isKindOfClass:UIViewController.class] && !CGRectIsEmpty(r)) {
        if (!gPACCSeenVCs) gPACCSeenVCs = [NSHashTable weakObjectsHashTable];
        [gPACCSeenVCs addObject:(UIViewController *)self];
    }
    if ([(id)self isKindOfClass:UIViewController.class] && !CGRectIsEmpty(r))
        objc_setAssociatedObject(self, kPACCRawRestKey, [NSValue valueWithCGRect:r], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PACCKickRestFixer();
    if (gPACCCnt_restfix < 40) {
        gPACCCnt_restfix++;
        PACCSizeLog([NSString stringWithFormat:@"restfix #%lu rest %@ (observed)", (unsigned long)gPACCRestCycle++, NSStringFromCGRect(r)]);
    }
    return r;
}
static CGRect PACCHook_cro(id self, SEL _cmd) {
    CGRect r = PACCOrig_cro(self, _cmd);
    PACCKickRestFixer();
    return r;
}

static void PACCInstallRectLog(const char *cls, const char *sel, IMP hook, IMP *orig) {
    Class c = objc_getClass(cls);
    Method m = c ? class_getInstanceMethod(c, sel_registerName(sel)) : NULL;
    if (!m) { PACCSizeLog([NSString stringWithFormat:@"rectlog %s: not found", sel]); return; }
    char *rt = method_copyReturnType(m);
    BOOL ok = rt && strncmp(rt, "{CGRect", 7) == 0 && method_getNumberOfArguments(m) == 2;
    free(rt);
    if (!ok) { PACCSizeLog([NSString stringWithFormat:@"rectlog %s: type mismatch %s", sel, method_getTypeEncoding(m)]); return; }
    *orig = method_getImplementation(m);
    method_setImplementation(m, hook);
}

static void PACCInstallRectLogs(void) {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    PACCInstallRectLog("CCUIContentModuleContainerViewController", "_containerFrameForExpandedState", (IMP)PACCHook_cfe, (IMP *)&PACCOrig_cfe);
    PACCInstallRectLog("CCUIContentModuleContainerViewController", "_presentationFrameForExpandedState", (IMP)PACCHook_pfe, (IMP *)&PACCOrig_pfe);
    PACCInstallRectLog("CCUIContentModuleContainerViewController", "_contentFrameForExpandedState", (IMP)PACCHook_contfe, (IMP *)&PACCOrig_contfe);
    PACCInstallRectLog("CCUIContentModuleContainerViewController", "_contentFrameForRestState", (IMP)PACCHook_cfr, (IMP *)&PACCOrig_cfr);
    PACCInstallRectLog("CCUIContentModuleContainerTransition", "contentRestOverrideFrame", (IMP)PACCHook_cro, (IMP *)&PACCOrig_cro);
}

static CGFloat gPACCCloseExtra = 0.0;
static CGFloat gPACCCloseBase = 0.0;
static CFTimeInterval gPACCCloseRelease = 0.0;
static CFTimeInterval gPACCCloseStart = 0.0;
static CADisplayLink *gPACCCloseLink = nil;
static __weak UIViewController *gPACCCloseOverlay = nil;
#define kPACCCloseLandGain 7.0
#define kPACCCloseLandMax 900.0

static void PACCStopCloseTicker(void) {
    [gPACCCloseLink invalidate];
    gPACCCloseLink = nil;
}

@interface PACCCloseTicker : NSObject
+ (void)tick:(CADisplayLink *)l;
@end
@implementation PACCCloseTicker
// Amplifies the stock close motion so it lands lower: after the finger is released the grid
// is pushed down by (gain-1) x the stock displacement, latched so it never springs back.
+ (void)tick:(CADisplayLink *)l {
    UIViewController *o = gPACCCloseOverlay;
    CFTimeInterval now = CACurrentMediaTime();
    if (!o || gPACCPState != 3 || now - gPACCCloseStart > 3.0) {
        PACCSizeLog([NSString stringWithFormat:@"closetick stop state %ld t %.2f extra %.1f dir %.1f", (long)gPACCPState, now - gPACCCloseStart, gPACCCloseExtra, gPACCDismissDir]);
        PACCStopCloseTicker();
        return;
    }
    CGFloat d = PACCSampleCloseDirection(o);
    if (fabs(d) > 3.0) gPACCDismissDir = d;
    BOOL pan = PACCPanActive(o);
    static CFTimeInterval lastLog = 0;
    if (now - lastLog > 0.08) {
        lastLog = now;
        PACCSizeLog([NSString stringWithFormat:@"closetick t %.2f d %.1f dir %.1f pan %d extra %.1f", now - gPACCCloseStart, d, gPACCDismissDir, (int)pan, gPACCCloseExtra]);
    }
    if (pan) { gPACCCloseRelease = 0.0; return; }
    if (gPACCCloseRelease == 0.0) gPACCCloseRelease = now;
    BOOL down = (gPACCDismissDir > 0.0);
    if (!down) return;
    CGFloat ramp = MIN(1.0, (now - gPACCCloseRelease) / 0.15);
    CGFloat want = MIN(kPACCCloseLandMax, (kPACCCloseLandGain - 1.0) * MAX(d, 0.0)) * ramp;
    if (want > gPACCCloseExtra) {
        gPACCCloseExtra = want;
        gPACCExpandShift = gPACCCloseBase + gPACCCloseExtra;
        PACCApplyExpandShiftEx(NO);
    }
}
@end

__attribute__((unused)) static void PACCStartCloseTicker(UIViewController *ov) {
    PACCStopCloseTicker();
    gPACCCloseOverlay = ov;
    gPACCCloseBase = gPACCExpandShift;
    gPACCCloseExtra = 0.0;
    gPACCCloseRelease = 0.0;
    gPACCCloseStart = CACurrentMediaTime();
    gPACCCloseLink = [CADisplayLink displayLinkWithTarget:PACCCloseTicker.class selector:@selector(tick:)];
    [gPACCCloseLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

// Fade the overlay leftovers only once the close is really happening: the
// presentation state is still 3 and no finger is dragging any more. A pull that
// is cancelled (state back to 1) bumps the token and nothing fades.
static void PACCPollDismiss(UIViewController *ov, NSUInteger token, double elapsed) {
    __weak UIViewController *wov = ov;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *o = wov;
        if (!o || token != gPACCDismissToken || gPACCPState != 3) return;
        double el = elapsed + 0.05;
        { CGFloat d = PACCSampleCloseDirection(o); if (fabs(d) > 3.0) gPACCDismissDir = d; }
        if (el >= 0.3 && !PACCPanActive(o)) {
            gPACCDismissing = YES;
            PACCSizeLog([NSString stringWithFormat:@"close landing: direction %.1f extra %.1f after %.2fs", gPACCDismissDir, gPACCCloseExtra, el]);
            return;
        }
        if (el < 2.5) PACCPollDismiss(o, token, el);
    });
}

static void PACCProbeArm(void);
%hook CCUIModularControlCenterOverlayViewController
- (void)moduleCollectionViewController:(id)collection willOpenExpandedModule:(id)module {
    PACCProbeArm();
    PACCNoteExpandedModule(module, YES, nil);
    gCCAModuleExpanded = YES;
    UIViewController *overlay = (UIViewController *)(id)self;
    if (gPACCExpandTop < 0.0 && !PACCLandscapeNow()) gPACCExpandTop = PACCGridTopY(overlay) - gPACCExpandShift;
    UIView *indicator = [overlay.view viewWithTag:kPageIndicatorTag];
    [UIView animateWithDuration:0.2 animations:^{
        indicator.alpha = 0.0;
    } completion:^(BOOL finished) {
        indicator.hidden = YES;
    }];
    %orig;
    (void)collection; (void)module;
}

- (void)setOverlayStatusBarHidden:(BOOL)hidden {
    if (hidden && PACCStatusKeepVisible()) hidden = NO;
    %orig(hidden);
}

- (void)moduleCollectionViewController:(id)collection didCloseExpandedModule:(id)module {
    %orig;
    gCCAModuleExpanded = NO;
    gPACCExpandQuietUntil = CACurrentMediaTime() + 1.5;
    PACCKickRestFixer();
    UIViewController *overlay = (UIViewController *)(id)self;
    PACCNoteExpandedModule(module, NO, overlay);
    dispatch_async(dispatch_get_main_queue(), ^{
        [PACC.shared layoutPageIndicatorForOverlay:overlay];
        [PACC.shared installPageIndicatorOnOverlay:overlay];
        UIView *indicator = [overlay.view viewWithTag:kPageIndicatorTag];
        indicator.hidden = NO;
        indicator.alpha = 0.0;
        indicator.transform = CGAffineTransformIdentity;
        [UIView animateWithDuration:0.35 delay:0.05 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
            indicator.alpha = 1.0;
        } completion:nil];
    });
    (void)collection; (void)module;
}

// 0.8.160: the finger-driven pull / dismissal of Control Center feeds the squeeze (like the reference: it follows the gesture updates)
- (void)beginPresentationWithLocation:(CGPoint)loc translation:(CGPoint)tr velocity:(CGPoint)vel {
    %orig;
    PACCSqueezeFingerDown(YES);
    {   // 0.8.160ay: diagnostic: where are the +/power buttons and the page indicator while the CC is pulled?
        static int sBtnLog = 0;
        if (sBtnLog < 40) {
            UIViewController *ovd = (UIViewController *)(id)self;
            UIView *qh = [ovd.view viewWithTag:kQuickAccessTag], *pi = [ovd.view viewWithTag:kPageIndicatorTag];
            sBtnLog++;
            PACCSizeLog([NSString stringWithFormat:@"pull btn: host %@ a %.2f hid %d fr %@ sup %d | ind %@ a %.2f hid %d | pstate %ld stable %ld ovA %.2f",
                         qh ? @"yes" : @"NO", qh.alpha, (int)qh.hidden, qh ? NSStringFromCGRect(qh.frame) : @"-", (int)(qh.superview != nil),
                         pi ? @"yes" : @"NO", pi.alpha, (int)pi.hidden, (long)gPACCPState, (long)gPACCLastStable, ovd.view.alpha]);
        }
    }
    if (gEnabled && !gEditModeActive) PACCSqueezeFeed((UIViewController *)(id)self, tr.y);
}
- (void)updatePresentationWithLocation:(CGPoint)loc translation:(CGPoint)tr velocity:(CGPoint)vel {
    %orig;
    { static NSUInteger sUpLog = 0; if (sUpLog < 150) { sUpLog++; PACCSizeLog([NSString stringWithFormat:@"updatePresentation tr %.1f,%.1f vel %.1f,%.1f", tr.x, tr.y, vel.x, vel.y]); } }
    PACCSqueezeFingerDown(YES);
    if (gEnabled && !gEditModeActive) PACCSqueezeFeed((UIViewController *)(id)self, tr.y);
}
- (void)_handleDismissalPanGestureRecognizer:(UIPanGestureRecognizer *)g {
    %orig;
    if (gEnabled && !gEditModeActive && [g isKindOfClass:UIPanGestureRecognizer.class]) PACCSqueezePull((UIViewController *)(id)self, [g translationInView:g.view].y, (NSInteger)g.state);
}

// 0.8.160: the same gesture hooks the reference tweak (imsojelly-cc18) uses: on the device's iOS the CC pull / close goes through
// _dismissalPanGestureRecognizerBegan/Changed/Ended/Cancelled and endPresentationWithLocation, not only through _handleDismissalPanGestureRecognizer
- (void)_dismissalPanGestureRecognizerBegan:(UIPanGestureRecognizer *)g {
    %orig;
    if (gEnabled && !gEditModeActive && [g isKindOfClass:UIPanGestureRecognizer.class]) PACCSqueezePull((UIViewController *)(id)self, [g translationInView:g.view].y, 1);
}
- (void)_dismissalPanGestureRecognizerChanged:(UIPanGestureRecognizer *)g {
    %orig;
    if (gEnabled && !gEditModeActive && [g isKindOfClass:UIPanGestureRecognizer.class]) PACCSqueezePull((UIViewController *)(id)self, [g translationInView:g.view].y, 2);
}
- (void)_dismissalPanGestureRecognizerEnded:(UIPanGestureRecognizer *)g {
    %orig;
    if (gEnabled && !gEditModeActive) PACCSqueezePull((UIViewController *)(id)self, 0.0, 3);
}
- (void)_dismissalPanGestureRecognizerCancelled:(UIPanGestureRecognizer *)g {
    %orig;
    if (gEnabled && !gEditModeActive) PACCSqueezePull((UIViewController *)(id)self, 0.0, 4);
}
- (void)endPresentationWithLocation:(CGPoint)loc translation:(CGPoint)tr velocity:(CGPoint)vel {
    %orig;
    PACCSqueezeFingerDown(NO);
    if (gEnabled && !gEditModeActive) PACCSqueezeFeed((UIViewController *)(id)self, tr.y);
}

- (void)setPresentationState:(NSInteger)state {
    %orig;
    UIViewController *overlay = (UIViewController *)(id)self;
    if (!overlay.view) return;

    static void *kLastPresentationStateKey = &kLastPresentationStateKey;
    NSNumber *lastState = objc_getAssociatedObject(overlay, kLastPresentationStateKey);
    BOOL stateChanged = !lastState || lastState.integerValue != state;
    objc_setAssociatedObject(overlay, kLastPresentationStateKey, @(state), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (stateChanged) PACCSizeLog([NSString stringWithFormat:@"pstate %ld -> %ld alpha %.2f", (long)(lastState ? lastState.integerValue : -1), (long)state, overlay.view.alpha]);
    BOOL closing = (state == 3 && gPACCLastStable == 1 && !(lastState && lastState.integerValue == 3));
    gPACCClosingNow = ((state == 2 || state == 3) && gPACCLastStable == 1);
    if (stateChanged) PACCRelayoutStatusBars();
    // opening shows up as 0 -> 1 in the log (pstate 0 -> 1), or as 2/3 while the user pulls it open
    if (stateChanged && (((state == 2 || state == 3) && gPACCLastStable == 0) || (state == 1 && lastState && lastState.integerValue == 0))) PACCDumpBarItemsOpening();
    {   // 0.8.160: opening / pulling Control Center plays the module squash (once per open)
        static BOOL sOpenSquashed = NO;
        BOOL opening = stateChanged && (((state == 2 || state == 3) && gPACCLastStable == 0) || (state == 1 && lastState && lastState.integerValue == 0));
        if (opening && !sOpenSquashed && gEnabled && !gEditModeActive) {
            sOpenSquashed = YES;
            __weak UIViewController *wov = overlay;
            dispatch_async(dispatch_get_main_queue(), ^{ UIViewController *o = wov; if (o) PACCOpenSquash(o); });
        }
        if (state == 0 || state == 1) sOpenSquashed = NO;
        static BOOL sCloseSquashed = NO;
        if (gPACCClosingNow && !sCloseSquashed && gEnabled && !gEditModeActive) {
            sCloseSquashed = YES;
            __weak UIViewController *wcv = overlay;
            dispatch_async(dispatch_get_main_queue(), ^{ UIViewController *o = wcv; if (o) PACCCloseSquash(o); });
        }
        if (state == 0 || state == 1) sCloseSquashed = NO;
    }
    if (gPACCClosingNow) PACCStartSBDiag();
    if (state == 0 || state == 1) PACCResetRestFixAll();
    if (state == 0 || state == 1) { gPACCLastStable = state; gPACCClosingNow = NO; gPACCTfLogCount = 0; gPACCStatusLand = 0.0; }
    gPACCPState = state;
    PACCDumpOverlayMethods();
    PACCInstallProviderHook();
    PACCInstallProviderLogHooks();
    PACCInstallRectLogs();

    BOOL notched = (CGRectGetHeight(UIScreen.mainScreen.bounds) >= 800.0);
    CCAMediaPlayerView *player = (CCAMediaPlayerView *)[overlay.view viewWithTag:kMediaPlayerTag];

    if (state == 1) {
        gPACCDismissToken++;
        PACCStopCloseTicker();
        if (fabs(gPACCExpandShift) > 0.01 && !gCCAModuleExpanded) { gPACCExpandShift = 0.0; PACCApplyExpandShiftEx(NO); }
        if (gPACCDismissing) { gPACCDismissing = NO; PACCResetClonesAfterDismiss(overlay); }
        if (overlay.view.alpha < 0.999) {
            [overlay.view.layer removeAnimationForKey:@"opacity"];
            [UIView performWithoutAnimation:^{ overlay.view.alpha = 1.0; }];
        }
        if (stateChanged && gCurrentPage != 0 && !gEditModeActive && gPagingEnabled && !PACCLandscapeNow()) {
            UIView *rind = [overlay.view viewWithTag:kPageIndicatorTag];
            UIViewController *rcol = ModuleCollection(overlay);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (rcol.view) {
                [rcol.view.layer removeAllAnimations];
                [PACC.shared snapToFirstPageForOverlay:overlay];
            } else {
                gCurrentPage = 0;
            }
            if ([rind isKindOfClass:CCAPageIndicator.class]) {
                ((CCAPageIndicator *)rind).currentPage = 0;
                [(CCAPageIndicator *)rind layoutButtons];
            }
            gPageAnimating = NO;
            [PACC.shared applyHeaderMaterialHidden:NO forOverlay:overlay];
            [PACC.shared adjustStatusBarForOverlay:overlay];
            [PACC.shared syncModuleVisibilityForOverlay:overlay animated:NO];
            [CATransaction commit];
            PACCSizeLog(@"reset to main page on present (teleport)");
        }
        if (!notched) {
            UIViewController *collection = ModuleCollection(overlay);
            if (collection && collection.view) {
                CGFloat span = PageSpan();
                if (span > 0.0) {
                    CATransform3D t = collection.view.layer.sublayerTransform;
                    CATransform3D wantT2 = PACCDesiredTransform(t, collection.view, PACCLandShiftNow(), -(CGFloat)gCurrentPage * span);
                    if (!PACCTransformClose(t, wantT2)) collection.view.layer.sublayerTransform = wantT2;
                }
            }
        }

        PACCEnsureEditGestures(overlay);
        [PACC.shared updateQuickAccessButtonsForOverlay:overlay];
        [PACC.shared installPageIndicatorOnOverlay:overlay];
        [PACC.shared animateElementsInForOverlay:overlay];
        [PACC.shared adjustStatusBarForOverlay:overlay];
        [PACC.shared syncModuleVisibilityForOverlay:overlay];
        [PACC.shared applyHeaderMaterialHidden:(gCurrentPage == PACCMediaPageIndex()) forOverlay:overlay];

        if (player && stateChanged) {
            [player resetForPresentation];
            if (notched && gCurrentPage == PACCMediaPageIndex()) [player fadeIn];
        }
    } else if (state == 2) {
        // 0.8.160aw: while Control Center is being pulled (open or close drag) the +/power buttons and the page indicator are already there
        [PACC.shared updateQuickAccessButtonsForOverlay:overlay];
        [PACC.shared installPageIndicatorOnOverlay:overlay];
        [PACC.shared animateElementsInForOverlay:overlay];
    } else if (state == 3) {
        PACCSizeLog([NSString stringWithFormat:@"state3 closing %d last %ld", (int)closing, (long)(lastState ? lastState.integerValue : -1)]);
        if (closing) { gPACCDismissDir = 0.0; PACCPollDismiss(overlay, ++gPACCDismissToken, 0.0); }
        // 0.8.160as: the +/power buttons and the page indicator vanish right when Control Center CLOSES (not while it is pulled open)
        if (gPACCClosingNow) [PACC.shared animateElementsOutForOverlay:overlay];
        else [PACC.shared animateElementsInForOverlay:overlay];

        if (player && stateChanged && gCurrentPage == PACCMediaPageIndex() && notched) {
            [player fadeOut];
        }

        NSInteger savedPage = gCurrentPage;
        gCurrentPage = 0;
        [PACC.shared adjustStatusBarForOverlay:overlay];
        gCurrentPage = savedPage;

    }
}

- (void)viewDidLayoutSubviews {
    static void *kPACCInOverlayLayoutKey = &kPACCInOverlayLayoutKey;
    if (objc_getAssociatedObject(self, kPACCInOverlayLayoutKey)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kPACCInOverlayLayoutKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    %orig;
    if (gEnabled) {
        UIViewController *overlay = (UIViewController *)(id)self;
        [PACC.shared layoutPageIndicatorForOverlay:overlay];
        if (gPagingEnabled && !gCCAModuleExpanded && !PACCLandscapeNow()) {
            UIView *pind = [overlay.view viewWithTag:kPageIndicatorTag];
            if (!pind) {
                [PACC.shared installPageIndicatorOnOverlay:overlay];
                pind = [overlay.view viewWithTag:kPageIndicatorTag];
            }
            if (pind && (pind.hidden || pind.alpha < 0.99) && pind.layer.animationKeys.count == 0) {
                pind.hidden = NO;
                pind.alpha = 1.0;
                pind.transform = CGAffineTransformIdentity;
            }
        }
        [PACC.shared adjustStatusBarForOverlay:overlay];
        {
            static void *kPACCLandShiftKey = &kPACCLandShiftKey;
            CGSize ovs = overlay.view.bounds.size;
            BOOL land = ovs.width > ovs.height;
            UIView *qh = [overlay.view viewWithTag:kQuickAccessTag];
            for (UIView *qb in qh.subviews) {
                if (qb.tag == 181001 || qb.tag == 181002) qb.hidden = land;
            }
            (void)kPACCLandShiftKey;
            if (land) {
                static NSTimer *landTimer = nil;
                if (!landTimer) {
                    __weak UIViewController *wov = overlay;
                    landTimer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
                        UIViewController *ov2 = wov;
                        if (!ov2 || !ov2.view.window || ov2.view.window.hidden || !PACCLandscapeNow()) {
                            [t invalidate];
                            landTimer = nil;
                            return;
                        }
                        [PACC.shared adjustStatusBarForOverlay:ov2];
                        [PACC.shared hideHairlinesForOverlay:ov2];
                        PACCLandscapeRefresh(ov2);
                    }];
                }
                [PACC.shared hideHairlinesForOverlay:overlay];
                PACCLandscapeRefresh(overlay);
            }
            UIViewController *lcol = ModuleCollection(overlay);
            UIView *lv = lcol.view;
            if (lv && !gPagerScrubbing) {
                CATransform3D lt = lv.layer.sublayerTransform;
                CATransform3D lwant = PACCDesiredTransform(lt, lv, PACCLandShiftNow(), -(CGFloat)gCurrentPage * PageSpan());
                if (!PACCTransformClose(lt, lwant)) lv.layer.sublayerTransform = lwant;
            }
        }
    }

    objc_setAssociatedObject(self, kPACCInOverlayLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

%hook MRUNowPlayingView
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    PACCConfigureMedia((UIView *)(id)self);
}
%end

%hook MRUArtworkView
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    UIView *view = (UIView *)(id)self;
    if (!PACCMediaMode(view)) return;
    CGFloat radius = view.layer.cornerRadius;
    for (UIView *child in view.subviews) {
        if (fabs(CGRectGetWidth(child.bounds) - CGRectGetWidth(view.bounds)) > 1.0 ||
            fabs(CGRectGetHeight(child.bounds) - CGRectGetHeight(view.bounds)) > 1.0) continue;
        child.layer.cornerRadius = radius;
        child.layer.cornerCurve = kCACornerCurveContinuous;
        child.layer.masksToBounds = YES;
    }
    UIView *backing = view.subviews.firstObject;
    NSArray *filters = PACCMediaMaterialFilters(view);
    if (backing && filters.count) { backing.backgroundColor = UIColor.whiteColor; backing.layer.filters = filters; }
}
%end

%hook MRUNowPlayingHeaderView
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    UIView *view = (UIView *)(id)self;
    NSString *mode = PACCMediaMode(view);
    if (!mode) return;

    UIView *routing = PACCViewIvar(self, "_routingButton");
    UIView *label = PACCViewIvar(self, "_labelView");
    UIView *headerTransport = PACCViewIvar(self, "_transportButton");

    CGFloat width = CGRectGetWidth(view.bounds);
    CGFloat side = 40.0;

    UIView *nowPlaying = PACCAncestor(view, @"MRUNowPlayingView");
    UIView *artwork = PACCViewIvar(nowPlaying, "_artworkView");
    UIView *transport = PACCViewIvar(nowPlaying, "_transportControlsView");

    NSArray *filters = PACCMediaMaterialFilters(view);
    CGFloat labelHeight = 34.0;
    CGFloat labelY = (artwork && transport ? (CGRectGetMaxY(artwork.frame) + CGRectGetMinY(transport.frame) - labelHeight) * 0.5 : 64.0) + 6.5;

    CGRect routingFrame = CGRectMake(width - 54, 14, side, side);
    CGRect labelFrame = CGRectMake(14, labelY, width - 28, labelHeight);

    [UIView performWithoutAnimation:^{
        if (headerTransport) headerTransport.hidden = YES;

        if (routing) {
            routing.frame = routingFrame;
            routing.hidden = NO;
            routing.alpha = 1;
            routing.backgroundColor = UIColor.clearColor;
            routing.tintColor = UIColor.whiteColor;
            routing.layer.filters = nil;
            routing.layer.cornerRadius = side / 2;
            routing.layer.masksToBounds = YES;

            UIView *material = [routing viewWithTag:PACCTagMediaButtonMaterial];
            if (!material) {
                material = [UIView new];
                material.tag = PACCTagMediaButtonMaterial;
                material.userInteractionEnabled = NO;
                [routing insertSubview:material atIndex:0];
            }
            material.frame = routing.bounds;
            if (filters.count) {
                material.backgroundColor = UIColor.whiteColor;
                material.layer.filters = filters;
            } else {
                material.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
                material.layer.filters = nil;
            }
            material.layer.cornerRadius = side / 2;
            material.layer.masksToBounds = YES;

            PACCResizeMediaRoutingGlyph(routing);
        }

        if (label) {
            label.frame = labelFrame;
            label.hidden = NO;
            label.alpha = 1;
        }
    }];
}
%end

%hook MRUNowPlayingLabelView
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;

    UIView *view = (UIView *)self;
    if (!PACCMediaMode(view)) return;

    UIView *title       = PACCViewIvar(self, "_titleMarqueeView")       ?: PACCViewIvar(self, "_titleLabel");
    UIView *subtitle    = PACCViewIvar(self, "_subtitleMarqueeView")    ?: PACCViewIvar(self, "_subtitleLabel");
    UIView *placeholder = PACCViewIvar(self, "_placeholderMarqueeView");
    NSArray *filters    = PACCMediaMaterialFilters(view);

    view.layer.filters = nil;
    PACCViewIvar(self, "_routeLabel").hidden = YES;

    if ([self respondsToSelector:@selector(setTextAlignment:)]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(setTextAlignment:), NSTextAlignmentLeft);
    }

    for (UIView *line in @[title ?: (id)NSNull.null,
                           subtitle ?: (id)NSNull.null,
                           placeholder ?: (id)NSNull.null]) {
        if ((id)line == NSNull.null) continue;
        if ([line respondsToSelector:@selector(setTextAlignment:)]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(line, @selector(setTextAlignment:), NSTextAlignmentLeft);
        }
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:line];
        while (queue.count) {
            UIView *child = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([child isKindOfClass:UILabel.class] && filters.count) {
                ((UILabel *)child).textColor = UIColor.whiteColor;
                child.layer.filters = filters;
            }
            [queue addObjectsFromArray:child.subviews];
        }
    }

    if (placeholder && !placeholder.hidden) {
        CGFloat height = CGRectGetHeight(placeholder.bounds);
        placeholder.frame = CGRectMake(0.0,
                                       floor((CGRectGetHeight(view.bounds) - height) * 0.5),
                                       CGRectGetWidth(view.bounds),
                                       height);
    }

    if (!title || !subtitle) return;

    CGFloat width = CGRectGetWidth(view.bounds);
    CGFloat start = MAX(0, (CGRectGetHeight(view.bounds) - 31) / 2);

    title.frame    = CGRectMake(0, start,      width, 16);
    subtitle.frame = CGRectMake(0, start + 17, width, 14);

    for (UIView *line in @[title, subtitle]) {
        line.alpha = 1;
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:line.subviews];
        while (queue.count) {
            UIView *child = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([child isKindOfClass:UILabel.class]) {
                ((UILabel *)child).font = [UIFont systemFontOfSize:13
                                                          weight:(line == title
                                                                  ? UIFontWeightSemibold
                                                                  : UIFontWeightRegular)];
                ((UILabel *)child).textAlignment = NSTextAlignmentLeft;
            }
            [queue addObjectsFromArray:child.subviews];
        }
    }
}
%end

%hook MRUTransportButton
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    PACCResizeMediaRoutingGlyph((UIView *)(id)self);
}
%end

%hook MRUNowPlayingTransportControlsView
- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    UIView *view = (UIView *)(id)self;
    NSString *mode = PACCMediaMode(view);
    if (!mode) return;

    UIView *left = PACCViewIvar(self, "_leftButton");
    UIView *center = PACCViewIvar(self, "_centerButton");
    UIView *right = PACCViewIvar(self, "_rightButton");

    if (!left || !center || !right) return;

    CGFloat width = CGRectGetWidth(view.bounds);
    CGFloat y = CGRectGetHeight(view.bounds) / 2;
    CGFloat spacing = width * 0.29 + 6.0;   // 0.8.160: prev/next 6 pt further from play
    CGAffineTransform big = CGAffineTransformMakeScale(1.28, 1.28);
    left.transform = big; center.transform = big; right.transform = big;

    left.hidden = NO;
    center.center = CGPointMake(width / 2, y);
    left.center = CGPointMake(width / 2 - spacing, y);
    right.center = CGPointMake(width / 2 + spacing, y);

    PACCViewIvar(self, "_leadingButton").hidden = YES;
    PACCViewIvar(self, "_routingButton").hidden = YES;
}
%end

%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (gEnabled && [NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        [PACC.shared installOnOverlay:(UIViewController *)self];
    }
}
- (void)viewDidLayoutSubviews {
    static void *kPACCInVCLayoutKey = &kPACCInVCLayoutKey;
    if (objc_getAssociatedObject(self, kPACCInVCLayoutKey)) {
        %orig;
        return;
    }
    objc_setAssociatedObject(self, kPACCInVCLayoutKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    %orig;
    if (gEnabled && [NSStringFromClass(self.class) containsString:@"ControlCenterOverlayViewController"]) {
        [PACC.shared updateQuickAccessButtonsForOverlay:(UIViewController *)self];
        [PACC.shared layoutPageIndicatorForOverlay:(UIViewController *)self];
    }
    if ([NSStringFromClass(self.class) isEqualToString:@"CCUIConnectivityModuleViewController"]) {
        UIViewController *controller = (UIViewController *)(id)self;
        PACCConfigureConnectivity(controller);
        __weak UIViewController *weakController = controller;
        dispatch_async(dispatch_get_main_queue(), ^{ if (weakController) PACCConfigureConnectivity(weakController); });
    }

    objc_setAssociatedObject(self, kPACCInVCLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

// Drop the landing animation the instant the module leaves the transition view. The display link only
// noticed on its next tick, so for a few frames the (window-space) correction was still applied to a
// module that was already back in the scaled grid: it flashed ~28pt too high / low (log 005b571c).
static void PACCDropLandFixIfLeft(UIView *container) {
    if (!container || PACCInTransitionView(container)) return;
    UIView *wr = PACCFindWrapper(container);
    if (wr && objc_getAssociatedObject(wr, kPACCFixedKey)) PACCResetRestFixOn(wr);
}

%hook CCUIContentModuleContainerView
- (void)didMoveToSuperview {
    %orig;
    PACCDropLandFixIfLeft((UIView *)self);
}
- (void)layoutSubviews {
    %orig;
    PACCDropLandFixIfLeft((UIView *)self);
    if (gEnabled) PACCBigStripContainer((UIView *)self);
    // 0.8.160: after a resize (1x1 -> 2x2) the container can keep the old/stock radius (38): put the 2x2 radius back, and its children with it
    CGFloat r2 = 0.0;
    CALayer *cl = ((UIView *)self).layer;
    if (PACCLayerIn2x2Module(cl, &r2) && fabs(cl.cornerRadius - r2) > 0.5) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        cl.cornerRadius = r2;
        PACCSyncModuleRadii((UIView *)self);
        [CATransaction commit];
    }
}
%end

static void PACCTrackExpansion(UIViewController *vc) {
    __weak UIViewController *wv = vc;
    CFTimeInterval t0 = CACurrentMediaTime();
    NSString *mid = @"?";
    @try { id v = [vc valueForKey:@"moduleIdentifier"]; if ([v isKindOfClass:NSString.class]) mid = v; } @catch (__unused NSException *e) {}
    NSString *midCopy = [mid copy];
    __block NSString *lastLine = @"";
    for (int i = 1; i <= 90; i++) {
        double d = i * 0.05;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *m = wv;
            if (!m || !m.view) return;
            SEL es = NSSelectorFromString(@"isExpanded");
            BOOL ex = [m respondsToSelector:es] ? ((BOOL (*)(id, SEL))objc_msgSend)(m, es) : NO;
            CALayer *pl = (CALayer *)m.view.layer.presentationLayer;
            CGRect inWin = [m.view convertRect:m.view.bounds toView:nil];
            CGRect pw = pl ? [pl convertRect:pl.bounds toLayer:nil] : CGRectZero;
            NSString *line = [NSString stringWithFormat:@"%@ ex %d super %@ win %@ pwin %@ alpha %.2f",
                              midCopy, (int)ex, NSStringFromClass(m.view.superview.class),
                              NSStringFromCGRect(CGRectIntegral(inWin)), NSStringFromCGRect(CGRectIntegral(pw)), m.view.alpha];
            if (![line isEqualToString:lastLine]) {
                lastLine = line;
                PACCSizeLog([NSString stringWithFormat:@"track t+%.2f %@", CACurrentMediaTime() - t0, line]);
            }
        });
    }
}

static void PACCApplyExpandShiftEx(BOOL animated) {
    UIViewController *ovc = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
    UIViewController *col = ovc ? ModuleCollection(ovc) : nil;
    if (!col.view) return;
    CATransform3D t = col.view.layer.sublayerTransform;
    CATransform3D w = PACCDesiredTransform(t, col.view, PACCLandShiftNow(), -(CGFloat)gCurrentPage * PageSpan());
    if (PACCTransformClose(t, w)) return;
    if (!animated) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        col.view.layer.sublayerTransform = w;
        [CATransaction commit];
        return;
    }
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction animations:^{
        col.view.layer.sublayerTransform = w;
    } completion:nil];
}
static void PACCApplyExpandShift(void) { PACCApplyExpandShiftEx(YES); }

// On tall (notched / fullscreen) resolutions the stock layout parks the expanded
// card off-position (Music hit the bottom edge). Align its top with the first row.
static void PACCCenterExpanded(UIViewController *vc, int attempt) {
    if (!gEnabled || !vc || !vc.view.window) return;
    if (CGRectGetHeight(UIScreen.mainScreen.bounds) < 800.0 || PACCLandscapeNow()) return;
    SEL es = NSSelectorFromString(@"isExpanded");
    BOOL ex = [vc respondsToSelector:es] ? ((BOOL (*)(id, SEL))objc_msgSend)(vc, es) : NO;
    if (ex) {
        UIViewController *content = nil;
        SEL cs = NSSelectorFromString(@"contentViewController");
        if ([vc respondsToSelector:cs]) content = ((id (*)(id, SEL))objc_msgSend)(vc, cs);
        UIView *wrap = content.view.superview;
        if (wrap && wrap.window) {
            CGRect r = [wrap convertRect:wrap.bounds toView:nil];
            // A full-height expanded card (Focus / Brightness on the 375x812 fullscreen: rect {{0,0},{375,812}}) cannot be moved by
            // the grid shift, so dy stayed 125 on every retry and piled up to 625 (grid pushed off-screen until the close ended).
            if (r.size.height > 300.0 && r.size.height < CGRectGetHeight(wrap.window.bounds) - 2.0) {
                if (gPACCExpandTop < 0.0) {
                    UIViewController *ov0 = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
                    gPACCExpandTop = PACCGridTopY(ov0) - gPACCExpandShift;
                }
                CGFloat top0 = gPACCExpandTop;
                if (top0 < 20.0 || top0 > CGRectGetHeight(wrap.window.bounds) * 0.5) return;
                CGFloat dy = top0 - CGRectGetMinY(r);
                // A card that does not move with the grid shift (log: rect {{27,226},{321,360}} stayed put, dy -101 twice = grid pushed up
                // by 202): if the last shift changed nothing, take it back and stop for this expansion.
                static CGFloat sPrevMinY = -1e9, sApplied = 0.0;
                static BOOL sGaveUp = NO;
                if (attempt == 0 && sPrevMinY > -1e8 && fabs(gPACCExpandShift) < 0.01) { sPrevMinY = -1e9; sApplied = 0.0; sGaveUp = NO; }
                if (sGaveUp) return;
                if (sPrevMinY > -1e8 && fabs(sApplied) > 1.0 && fabs(CGRectGetMinY(r) - sPrevMinY) < 1.0) {
                    gPACCExpandShift -= sApplied; sApplied = 0.0; sGaveUp = YES;
                    PACCSizeLog([NSString stringWithFormat:@"center expanded: shift had no effect, undone (total %.1f)", gPACCExpandShift]);
                    PACCApplyExpandShift();
                    return;
                }
                if (fabs(dy) > 1.0 && fabs(gPACCExpandShift + dy) < 300.0) {
                    sPrevMinY = CGRectGetMinY(r); sApplied += dy;
                    gPACCExpandShift += dy;
                    PACCSizeLog([NSString stringWithFormat:@"center expanded dy %.1f total %.1f rect %@", dy, gPACCExpandShift, NSStringFromCGRect(r)]);
                    PACCApplyExpandShift();
                }
            }
        }
    }
    if (attempt < 4) {
        __weak UIViewController *wv = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PACCCenterExpanded(wv, attempt + 1);
        });
    }
}

%hook CCUIContentModuleContainerViewController
- (void)viewDidLayoutSubviews {
    %orig;
    @try {
        static __weak UIViewController *sExpandedVC = nil;
        UIViewController *vc0 = (UIViewController *)self;
        SEL es0 = NSSelectorFromString(@"isExpanded");
        BOOL exp0 = [vc0 respondsToSelector:es0] ? ((BOOL (*)(id, SEL))objc_msgSend)(vc0, es0) : NO;
        if (exp0 && sExpandedVC != vc0) {
            sExpandedVC = vc0;
            PACCNoteExpandedModule(vc0, YES, nil);
            gCCAModuleExpanded = YES;
            PACCFocusExpandedChanged(vc0, YES);
            PACCSizeLog(@"expanded module opened (container layout)");
            PACCTrackExpansion(vc0);
            PACCCenterExpanded(vc0, 0);
        } else if (!exp0 && sExpandedVC == vc0) {
            sExpandedVC = nil;
            gCCAModuleExpanded = NO;
            gPACCExpandQuietUntil = CACurrentMediaTime() + 1.5;
            UIViewController *ovc = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
            PACCNoteExpandedModule(vc0, NO, ovc);
            PACCFocusExpandedChanged(vc0, NO);
            PACCSizeLog(@"expanded module closed (container layout)");
            gPACCExpandTop = -1.0;
            if (fabs(gPACCExpandShift) > 0.01) { gPACCExpandShift = 0.0; PACCApplyExpandShift(); }
        }
    } @catch (__unused NSException *e) {}
    @try {
        UIViewController *me = (UIViewController *)self;
        UIViewController *content = nil;
        SEL cs = NSSelectorFromString(@"contentViewController");
        if ([me respondsToSelector:cs]) content = ((id (*)(id, SEL))objc_msgSend)(me, cs);
        if (![NSStringFromClass(content.class) containsString:@"Connectivity"]) return;
        double pref = -1;
        SEL ps = NSSelectorFromString(@"preferredExpandedContentHeight");
        if ([content respondsToSelector:ps]) pref = ((double (*)(id, SEL))objc_msgSend)(content, ps);
        BOOL exp = NO;
        SEL es = NSSelectorFromString(@"isExpanded");
        if ([me respondsToSelector:es]) exp = ((BOOL (*)(id, SEL))objc_msgSend)(me, es);
        UIView *cv = content.view;
        UIView *wrap = cv.superview;
        CGFloat kWr = PACCConnScale();   // 0.8.160s: grid-width based, same as the page card
        if (me.view.bounds.size.width > me.view.bounds.size.height) kWr = 1.0;
        const CGFloat kWant = 600.0 * kWr;
        const CGFloat kWantW = 342.0 * kWr;
        if (gEnabled && exp && wrap && wrap != me.view && CGAffineTransformIsIdentity(wrap.transform) &&
            me.view.bounds.size.width < me.view.bounds.size.height &&
            wrap.bounds.size.height > 300.0 &&
            (wrap.bounds.size.height < kWant - 0.5 || wrap.bounds.size.width > kWantW + 0.5)) {
            CGRect f = wrap.frame;
            if (f.size.height < kWant - 0.5) {
                CGFloat dh = kWant - f.size.height;
                f.origin.y -= dh * 0.5;
                f.size.height = kWant;
            }
            {
                CGFloat nw = MIN(f.size.width, kWantW);
                f.origin.x += (f.size.width - nw) * 0.5;
                f.size.width = nw;
            }
            CGFloat maxH = me.view.bounds.size.height;
            if (f.origin.y < 10.0) f.origin.y = 10.0;
            if (CGRectGetMaxY(f) > maxH - 10.0) f.origin.y = maxH - 10.0 - f.size.height;
            wrap.frame = f;
            cv.frame = wrap.bounds;
        }
        if (gEnabled && exp && wrap && wrap != me.view && CGAffineTransformIsIdentity(wrap.transform) &&
            me.view.bounds.size.width > me.view.bounds.size.height) {
            CGFloat wantW = MIN(620.0, me.view.bounds.size.width - 60.0);
            if (wrap.frame.size.width < wantW - 0.5) {
                CGRect lf = wrap.frame;
                lf.origin.x -= (wantW - lf.size.width) * 0.5;
                lf.size.width = wantW;
                wrap.frame = lf;
                cv.frame = wrap.bounds;
            }
        }
        static NSString *lastNote;
        NSString *note = [NSString stringWithFormat:@"container %@ view %@ content %@ wrap %@ %@ pref %.1f expanded %d",
                          NSStringFromClass(me.class), NSStringFromCGRect(me.view.frame),
                          NSStringFromCGRect(cv.frame), NSStringFromClass(wrap.class), NSStringFromCGRect(wrap.frame), pref, (int)exp];
        if (![note isEqualToString:lastNote]) { lastNote = note; PACCSizeLog(note); }
    } @catch (__unused NSException *e) {}
}
%end

%hook CCUIConnectivityModuleViewController
- (CGFloat)preferredExpandedContentHeight {
    CGFloat orig = %orig;
    PACCSizeLog([NSString stringWithFormat:@"hook height called: orig %.1f enabled %d", orig, (int)gEnabled]);
    if (!gEnabled) return orig;
    static NSString *lastNote;
    NSString *note = [NSString stringWithFormat:@"expanded height: orig %.1f -> 600, screen %.1f", orig, [UIScreen mainScreen].bounds.size.height];
    if (![note isEqualToString:lastNote]) { lastNote = note; PACCSizeLog(note); }
    return 600.0;
}
- (BOOL)providesOwnPlatter {
    if (gEnabled) {
        UIViewController *vc = (UIViewController *)self;
        CGSize size = vc.isViewLoaded ? vc.view.bounds.size : CGSizeZero;
        BOOL expanded = size.width >= 190.0 || size.height >= 190.0;
        if (!expanded) {
            @try {
                id parent = vc.parentViewController;
                if ([parent respondsToSelector:NSSelectorFromString(@"isExpanded")])
                    expanded = ((BOOL (*)(id, SEL))objc_msgSend)(parent, NSSelectorFromString(@"isExpanded"));
            } @catch (__unused NSException *e) {}
        }
        if (expanded) return YES;
    }
    return %orig;
}
%end

@interface PACCSpring : NSObject
@property (nonatomic, weak) UIView *view;
@property (nonatomic) CGFloat x, y, sx, sy, vx, vy, vsx, vsy;
@property (nonatomic) CGFloat tx, ty, tsx, tsy;
@property (nonatomic) CGFloat angle;
@property (nonatomic) CGFloat k, c;
@end

@implementation PACCSpring
- (instancetype)init {
    if ((self = [super init])) { _sx = _sy = _tsx = _tsy = 1; _k = 320; _c = 24; }
    return self;
}
- (BOOL)settled {
    return fabs(_x - _tx) < 0.02 && fabs(_y - _ty) < 0.02 && fabs(_sx - _tsx) < 0.0005 && fabs(_sy - _tsy) < 0.0005 &&
           fabs(_vx) < 0.05 && fabs(_vy) < 0.05 && fabs(_vsx) < 0.002 && fabs(_vsy) < 0.002;
}
- (void)step:(CGFloat)dt {
    int n = 4;
    CGFloat h = dt / n;
    for (int i = 0; i < n; i++) {
        _vx += (-_k * (_x - _tx) - _c * _vx) * h;     _x += _vx * h;
        _vy += (-_k * (_y - _ty) - _c * _vy) * h;     _y += _vy * h;
        _vsx += (-_k * (_sx - _tsx) - _c * _vsx) * h; _sx += _vsx * h;
        _vsy += (-_k * (_sy - _tsy) - _c * _vsy) * h; _sy += _vsy * h;
    }
}
- (CGAffineTransform)transform {
    CGAffineTransform t = CGAffineTransformMakeTranslation(_x, _y);
    t = CGAffineTransformRotate(t, _angle);
    t = CGAffineTransformScale(t, _sx, _sy);
    return CGAffineTransformRotate(t, -_angle);
}
@end

static const void *kPACCSpring = &kPACCSpring;
static NSHashTable *gPACCActiveSprings;
static CADisplayLink *gPACCSpringLink;

@interface PACCSpringTicker : NSObject
+ (instancetype)shared;
@end

@implementation PACCSpringTicker
+ (instancetype)shared {
    static PACCSpringTicker *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [PACCSpringTicker new]; });
    return t;
}
- (void)step:(CADisplayLink *)link {
    CGFloat dt = link.targetTimestamp - link.timestamp;
    if (dt <= 0 || dt > 0.05) dt = 1.0 / 120.0;
    for (PACCSpring *s in [gPACCActiveSprings allObjects]) {
        UIView *v = s.view;
        if (!v) { [gPACCActiveSprings removeObject:s]; continue; }
        [s step:dt];
        if ([s settled]) {
            s.x = s.tx; s.y = s.ty; s.sx = s.tsx; s.sy = s.tsy; s.vx = s.vy = s.vsx = s.vsy = 0;
            [gPACCActiveSprings removeObject:s];
        }
        v.transform = [s transform];
    }
    if (!gPACCActiveSprings.count) { [gPACCSpringLink invalidate]; gPACCSpringLink = nil; }
}
@end

__attribute__((unused)) static PACCSpring *PACCSpringFor(UIView *v) {
    PACCSpring *s = objc_getAssociatedObject(v, kPACCSpring);
    if (!s) {
        s = [PACCSpring new];
        s.view = v;
        objc_setAssociatedObject(v, kPACCSpring, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return s;
}

__attribute__((unused)) static void PACCWakeSpring(PACCSpring *s) {
    if (!gPACCActiveSprings) gPACCActiveSprings = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory];
    [gPACCActiveSprings addObject:s];
    if (!gPACCSpringLink) {
        gPACCSpringLink = [CADisplayLink displayLinkWithTarget:[PACCSpringTicker shared] selector:@selector(step:)];
        if (@available(iOS 15.0, *)) gPACCSpringLink.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
        [gPACCSpringLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
}

static BOOL PACCInControlCenter(UIView *v) {
    int d = 0;
    for (UIView *p = v; p && d < 40; p = p.superview, d++) {
        NSString *n = NSStringFromClass([p class]);
        if ([n hasPrefix:@"CCUI"] || [n containsString:@"ControlCenter"]) return YES;
    }
    return NO;
}

static UIView *PACCSliderShell(UIView *slider) {
    UIView *best = slider, *p = slider.superview;
    for (int d = 0; p && d < 6; d++, p = p.superview) {
        if (fabs(p.bounds.size.width - slider.bounds.size.width) <= 6 && fabs(p.bounds.size.height - slider.bounds.size.height) <= 6) best = p;
        else if (p.bounds.size.width > slider.bounds.size.width + 6 || p.bounds.size.height > slider.bounds.size.height + 6) break;
    }
    return best;
}

// 0.8.160: own light weight slider stretch (no per-frame spring / display link, it lagged): while the finger is past the end of a full
// (or empty) slider the module gets one direct layer transform per touch event; on release one spring animation brings it back.
static const void *kPACCStretchOn = &kPACCStretchOn;

static void PACCReleaseStretch(UIView *slider) {
    UIView *v = PACCSliderShell(slider);
    if (!objc_getAssociatedObject(v, kPACCStretchOn)) return;
    objc_setAssociatedObject(v, kPACCStretchOn, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CALayer *pres = (CALayer *)v.layer.presentationLayer;
    CATransform3D cur = pres ? pres.transform : v.layer.transform;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    v.layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    CASpringAnimation *a = [CASpringAnimation animationWithKeyPath:@"transform"];
    a.fromValue = [NSValue valueWithCATransform3D:cur];
    a.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    a.mass = 1.2; a.stiffness = 150.0; a.damping = 17.0;
    a.duration = a.settlingDuration;
    [v.layer addAnimation:a forKey:@"PACCSliderRelease"];
}

static void PACCApplyStretch(UIView *slider, CGFloat over, int dir) {
    UIView *v = PACCSliderShell(slider);
    CGFloat H = v.bounds.size.height;
    if (H < 1) return;
    if (!gSliderBounceEnabled || over <= 0) { PACCReleaseStretch(slider); return; }
    CGFloat stretch = MIN((1.0 - 1.0 / (over * 0.30 / H + 1.0)) * H, H * 0.07);   // heavier (needs a longer pull) and shorter (max 7 percent)
    CGFloat r = stretch / H;
    objc_setAssociatedObject(v, kPACCStretchOn, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [v.layer removeAnimationForKey:@"PACCSliderRelease"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    v.layer.transform = CATransform3DConcat(CATransform3DMakeScale(1.0 - r * 0.35, 1.0 + r, 1.0),
                                            CATransform3DMakeTranslation(0, -dir * stretch / 2.0, 0));
    [CATransaction commit];
}

// v0.8.71b: the stretch effect used to be a UIPanGestureRecognizer on every Brightness/Volume slider, and it
// could compete with the hold-to-expand gesture (one of the two modules sometimes could not be held).
// It is now a passive observer: it never recognizes (stays Possible), so it cannot steal or delay the hold,
// and it only reads touch positions. Off while a module is held/expanded, on again after it closes.
@interface PACCStretchObserver : UIGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation PACCStretchObserver
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)b { return NO; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)b { return NO; }
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UIView *v = self.view;
    UITouch *t = touches.anyObject;
    if (!v || !v.superview || !t || !gEnabled || !gSliderBounceEnabled) return;
    if (gCCAModuleExpanded) { PACCReleaseStretch(v); return; }
    CGFloat H = v.bounds.size.height;
    if (H < 1) return;
    CGFloat over = 0;
    int dir = 0;
    CGFloat top = v.center.y - H / 2, bottom = v.center.y + H / 2;
    CGFloat y = [t locationInView:v.superview].y;
    if (y < top) { over = top - y; dir = 1; }
    else if (y > bottom) { over = y - bottom; dir = -1; }
    PACCApplyStretch(v, over, dir);   // melar hanya saat jari sudah keluar dari ujung slider (putih penuh / habis)
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.view) PACCReleaseStretch(self.view);
    self.state = UIGestureRecognizerStateFailed;
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.view) PACCReleaseStretch(self.view);
    self.state = UIGestureRecognizerStateFailed;
}
@end

static const void *kPACCPanAdded = &kPACCPanAdded;

static void PACCAddBounce(UIView *slider) {
    if (objc_getAssociatedObject(slider, kPACCPanAdded)) return;
    objc_setAssociatedObject(slider, kPACCPanAdded, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PACCStretchObserver *obs = [[PACCStretchObserver alloc] initWithTarget:nil action:NULL];
    obs.delegate = obs;
    obs.cancelsTouchesInView = NO;
    obs.delaysTouchesBegan = NO;
    obs.delaysTouchesEnded = NO;
    [slider addGestureRecognizer:obs];
}

// 0.8.160: the stretch is driven by the slider's own gesture recognizers (an extra target on them, no behaviour change), so it fires on every
// drag event even when the passive observer did not get the touches.
@interface PACCSliderTarget : NSObject
+ (instancetype)shared;
- (void)handle:(UIGestureRecognizer *)gr;
@end

@implementation PACCSliderTarget
+ (instancetype)shared {
    static PACCSliderTarget *t; static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [PACCSliderTarget new]; });
    return t;
}
- (void)handle:(UIGestureRecognizer *)gr {
    UIView *v = gr.view;
    if (!v || !v.superview || !gEnabled || !gSliderBounceEnabled) return;
    UIGestureRecognizerState st = gr.state;
    if (st == UIGestureRecognizerStateEnded || st == UIGestureRecognizerStateCancelled || st == UIGestureRecognizerStateFailed) { PACCReleaseStretch(v); return; }
    if (st != UIGestureRecognizerStateBegan && st != UIGestureRecognizerStateChanged) return;
    if (gCCAModuleExpanded) { PACCReleaseStretch(v); return; }
    CGFloat H = v.bounds.size.height;
    if (H < 1) return;
    CGFloat top = v.center.y - H / 2, bottom = v.center.y + H / 2;
    CGFloat y = [gr locationInView:v.superview].y;
    CGFloat over = 0; int dir = 0;
    if (y < top) { over = top - y; dir = 1; }
    else if (y > bottom) { over = y - bottom; dir = -1; }
    PACCApplyStretch(v, over, dir);
}
@end

static const void *kPACCTargetAdded = &kPACCTargetAdded;
static void PACCAttachStretchTargets(UIView *sv) {
    for (UIGestureRecognizer *gr in [sv.gestureRecognizers copy]) {
        if ([gr isKindOfClass:PACCStretchObserver.class]) continue;
        if (objc_getAssociatedObject(gr, kPACCTargetAdded)) continue;
        objc_setAssociatedObject(gr, kPACCTargetAdded, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [gr addTarget:PACCSliderTarget.shared action:@selector(handle:)];
    }
}

%hook CCUIBaseSliderView
- (void)didMoveToWindow {
    %orig;
    UIView *sv = (UIView *)(id)self;
    if (sv.window && gEnabled && PACCInControlCenter(sv)) { PACCAddBounce(sv); PACCAttachStretchTargets(sv); }
}
- (void)layoutSubviews {
    %orig;
    UIView *sv = (UIView *)(id)self;
    if (sv.window && gEnabled && gSliderBounceEnabled) PACCAttachStretchTargets(sv);
}
%end

%hook CCUISliderModuleViewController
- (void)viewDidLayoutSubviews {
    %orig;
    if (!gEnabled) return;

    UIViewController *vc = (UIViewController *)self;
    NSString *className = NSStringFromClass(vc.class);
    UIColor *tintColor = nil;

    if ([className containsString:@"Brightness"]) {
        tintColor = [UIColor colorWithRed:1.0 green:0.85 blue:0.0 alpha:1.0];
    } else if ([className containsString:@"Volume"]) {
        tintColor = [UIColor colorWithRed:0.0 green:0.8 blue:1.0 alpha:1.0];
    }

    if (tintColor) {
        for (UIView *sub in vc.view.subviews) {
            if ([sub isKindOfClass:[UISlider class]]) {
                UISlider *slider = (UISlider *)sub;
                slider.tintColor = tintColor;
                slider.minimumTrackTintColor = tintColor;
            }
            if ([NSStringFromClass(sub.class) containsString:@"Slider"]) {
                sub.tintColor = tintColor;
                for (UIView *child in sub.subviews) {
                    child.tintColor = tintColor;
                }
            }
        }
    }
}
%end


// 0.8.160cz: LOG-ONLY probe. Which iOS 16 animation opens/closes a module? While a module is opening or closing (about 1.2 s window) every UIView / UIViewPropertyAnimator animation that
// is created is logged with its duration, damping and the calling methods ("anim probe: ..."). Nothing is changed.
static CFTimeInterval gPACCProbeUntil = 0.0;
static void PACCProbeArm(void) { gPACCProbeUntil = CACurrentMediaTime() + 1.2; }
static void PACCProbeLog(NSString *what) {
    if (!gCCAModuleExpanded && CACurrentMediaTime() > gPACCProbeUntil) return;
    static int sCount;
    if (sCount >= 80) return;
    sCount++;
    NSArray<NSString *> *st = NSThread.callStackSymbols;
    NSMutableArray<NSString *> *keep = [NSMutableArray array];
    for (NSUInteger i = 2; i < st.count && keep.count < 7; i++) {
        NSString *l = st[i];
        NSRange r = [l rangeOfString:@" 0x"];
        NSString *t = r.location != NSNotFound ? [l substringFromIndex:r.location + 1] : l;
        NSRange pl = [t rangeOfString:@" + "];
        if (pl.location != NSNotFound) t = [t substringToIndex:pl.location];
        [keep addObject:t];
    }
    PACCSizeLog([NSString stringWithFormat:@"anim probe: %@ | %@", what, [keep componentsJoinedByString:@" < "]]);
}

%hook UIView
+ (void)animateWithDuration:(NSTimeInterval)d delay:(NSTimeInterval)delay usingSpringWithDamping:(CGFloat)damp initialSpringVelocity:(CGFloat)vel options:(UIViewAnimationOptions)o animations:(id)a completion:(id)c {
    PACCProbeLog([NSString stringWithFormat:@"UIView spring dur %.3f delay %.3f damping %.3f vel %.2f opt %lu", d, delay, damp, vel, (unsigned long)o]);
    %orig;
}
+ (void)animateWithDuration:(NSTimeInterval)d delay:(NSTimeInterval)delay options:(UIViewAnimationOptions)o animations:(id)a completion:(id)c {
    PACCProbeLog([NSString stringWithFormat:@"UIView plain dur %.3f delay %.3f opt %lu", d, delay, (unsigned long)o]);
    %orig;
}
+ (void)animateWithDuration:(NSTimeInterval)d animations:(id)a {
    PACCProbeLog([NSString stringWithFormat:@"UIView simple dur %.3f", d]);
    %orig;
}
%end

%hook UIViewPropertyAnimator
- (id)initWithDuration:(NSTimeInterval)d dampingRatio:(CGFloat)r animations:(id)a {
    PACCProbeLog([NSString stringWithFormat:@"PropertyAnimator spring dur %.3f ratio %.3f", d, r]);
    return %orig;
}
- (id)initWithDuration:(NSTimeInterval)d curve:(NSInteger)c animations:(id)a {
    PACCProbeLog([NSString stringWithFormat:@"PropertyAnimator curve dur %.3f curve %ld", d, (long)c]);
    return %orig;
}
- (id)initWithDuration:(NSTimeInterval)d timingParameters:(id)tp {
    PACCProbeLog([NSString stringWithFormat:@"PropertyAnimator timing dur %.3f params %@", d, NSStringFromClass([tp class])]);
    return %orig;
}
%end

static void PrefsChanged(__unused CFNotificationCenterRef center, __unused void *observer, __unused CFStringRef name, __unused const void *object, __unused CFDictionaryRef userInfo) {
    LoadPrefs();
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *overlay = OverlayIn(UIApplication.sharedApplication.keyWindow.rootViewController);
        if (overlay) [PACC.shared installOnOverlay:overlay];
    });
}

%ctor {
    @autoreleasepool {
        LoadPrefs();
        if (gEnabled) %init(_ungrouped); // master switch: no hooks at all while "Enabled" is off (respring to apply)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, PrefsChanged,
                                        (__bridge CFStringRef)kReloadNotification, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}