#import "PACC.h"
#import <dlfcn.h>

const NSInteger PACCTagConnectivityCluster = 18005;
const NSInteger PACCTagMediaButtonMaterial = 18009;
const NSInteger kPageIndicatorTag = 181030;
const NSInteger kQuickAccessTag = 181000;
const NSInteger kMediaPlayerTag = 181040;
const NSInteger kPromoPageTag = 181050;

const void *PACCKeyCompactRadius = &PACCKeyCompactRadius;
const void *PACCKeyMediaMode = &PACCKeyMediaMode;
const void *PACCKeyMiniGlyphBaseSize = &PACCKeyMiniGlyphBaseSize;

static const CFStringRef kPrefsDomain = CFSTR("pawxed.ccock26.preferences");
NSString *const kReloadNotification = @"pawxed.ccock26/ReloadPrefs";

BOOL gEnabled = YES;
BOOL gQuickAccessButtonsEnabled = YES;
BOOL gSliderBounceEnabled = YES;
BOOL gCC18Glyphs = YES;
BOOL gCC18Animated = NO;
BOOL gPageCascade = YES;
BOOL gPagingEnabled = YES;
BOOL gHapticsEnabled = YES;
BOOL gExperimentalPagingEnabled = YES;
BOOL gPageAnimating = NO;
BOOL gCCAModuleExpanded = NO;
CGFloat gPACCExpandShift = 0.0;
CGFloat gPACCExpandTop = -1.0;
CFTimeInterval gPACCExpandQuietUntil = 0.0;
CGFloat gPACLandSc = 1.0;
CGFloat gPACLandMc = 0.0;
CGFloat gPACLandTop = 0.0;
BOOL gPACLandHave = NO;
CGFloat gPACLandOy0 = 0.0;
BOOL gCircularModulesEnabled = YES;
BOOL gPromoPageEnabled = NO;
BOOL gMediaPageEnabled = NO;
NSInteger gCurrentPage = 0;

static NSUInteger const kGridRows = 8;
static CGFloat const kGridCell = 67.0;
static CGFloat const kGridGap = 12.0;
#define kGridStep (kGridCell + kGridGap)
#define kPageSpan (kGridRows * kGridStep)

CGFloat calculatedRadius(CGRect visibleRect, CGFloat radius) {
    CGFloat width  = visibleRect.size.width;
    CGFloat height = visibleRect.size.height;

    if (CGSizeEqualToSize(visibleRect.size, [UIScreen mainScreen].bounds.size) ||
        width <= 60 || height <= 60) {
        return radius;
    }

    if (gCircularModulesEnabled) {
        CGFloat minimum = MIN(width, height);
        // 0.8.160: the system's own module clip (tweak.xm hooks) must also be 28 on 2x2: it used 38 here while glass / specular / own clips used 28, which cut the corners
        if (fabs(width - height) <= 3.0 && minimum > 120.0 && minimum < 190.0) return 33.0;
        CGFloat r       = minimum * 0.5;
        if (minimum >= 76.0) r = MIN(r, 38.0);
        return floor(r);
    }

    if (height >= 300 && height <= 400 && width >= 100 && width <= 200) {
        return radius;
    }
    if ((fabs(width - height) < 1.0 || width >= 250) && height <= 76) {
        return floor(MIN(width, height) / 2.0);
    }
    return 25;
}

static BOOL PrefBool(NSString *key, BOOL fallback) {
    Boolean valid = false;
    Boolean value = CFPreferencesGetAppBooleanValue((__bridge CFStringRef)key, kPrefsDomain, &valid);
    return valid ? (BOOL)value : fallback;
}

void LoadPrefs(void) {
    CFPreferencesAppSynchronize(kPrefsDomain);
    gEnabled                     = PrefBool(@"Enabled", YES);
    gQuickAccessButtonsEnabled   = PrefBool(@"QuickAccessButtonsEnabled", YES);
    gSliderBounceEnabled         = PrefBool(@"SliderBounceEnabled", YES);
    gCC18Glyphs                  = PrefBool(@"CC18GlyphsEnabled", YES);
    gCC18Animated                = PrefBool(@"CC18AnimatedGlyphsEnabled", NO);
    gPageCascade                 = PrefBool(@"PageCascadeEnabled", YES);
    gPagingEnabled               = PrefBool(@"PagingEnabled", YES);
    gHapticsEnabled              = PrefBool(@"HapticsEnabled", YES);
    gExperimentalPagingEnabled   = PrefBool(@"ExperimentalPaging", NO);
    gEditModeEnabled             = PrefBool(@"EditModeEnabled", YES);
    gCircularModulesEnabled      = PrefBool(@"CircularModules", YES);
    gPromoPageEnabled            = PrefBool(@"PromoPageEnabled", YES);
    gMediaPageEnabled            = NO;
    gPromoPageEnabled            = NO;
    if (!gEditModeEnabled) gEditModeActive = NO;
}

void Haptic(void) {
    if (!gHapticsEnabled) return;
    UIImpactFeedbackGenerator *g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g prepare];
    [g impactOccurred];
}

CGFloat gPACCPortScale = 1.0;
static CGFloat gPACCGridCell = 0.0;
static CGFloat gPACCGridGap  = 0.0;

void PACCSetGridMetrics(CGFloat cell, CGFloat gap) {
    if (cell > 40.0 && cell < 120.0 && gap >= 4.0 && gap < 40.0) {
        gPACCGridCell = cell;
        gPACCGridGap  = gap;
    }
}

CGFloat PACCGridCell(void) {
    if (gPACCGridCell > 0.0) return gPACCGridCell;
    return UIScreen.mainScreen.bounds.size.width >= 414.0 ? 74.0 : 67.0;
}

CGFloat PACCGridGap(void) {
    if (gPACCGridGap > 0.0) return gPACCGridGap;
    return UIScreen.mainScreen.bounds.size.width >= 414.0 ? 16.0 : 12.0;
}

NSInteger PACCMediaPageIndex(void) { return gMediaPageEnabled ? 1 : -1; }
NSInteger PACCPromoPageIndex(void) { return gPromoPageEnabled ? (gMediaPageEnabled ? 2 : 1) : -1; }
NSUInteger PACCBasePageCount(void) { return 1 + (gMediaPageEnabled ? 1 : 0) + (gPromoPageEnabled ? 1 : 0); }

NSUInteger gPACPinnedStride = 0;

CGFloat PageSpan(void) {
    CGSize size = UIScreen.mainScreen.bounds.size;
    BOOL landscape = size.width > size.height;
    CGFloat screenH = size.height;

    NSUInteger gridRows = landscape ? 4 : 8;
    CGFloat step = PACCGridCell() + PACCGridGap();
    CGFloat pageSpan = (CGFloat)gridRows * step;

    CGFloat extra = screenH - pageSpan;
    NSUInteger spacerRows = extra > step * 0.35 ? (NSUInteger)ceil(extra / step) : 0;
    NSUInteger total = gridRows + spacerRows;
    if (!landscape) total += 1;   // 0.8.160: one more row between pages (the stride is counted in whole rows)
    if (!landscape && gPACPinnedStride > total) total = gPACPinnedStride;
    return (CGFloat)total * step;
}

UIViewController *OverlayIn(UIViewController *root) {
    if (!root) return nil;
    NSString *name = NSStringFromClass(root.class);
    if ([name containsString:@"ControlCenterOverlayViewController"] ||
        [name isEqualToString:@"CCUIModularControlCenterOverlayViewController"]) return root;
    for (UIViewController *child in root.childViewControllers) {
        UIViewController *found = OverlayIn(child);
        if (found) return found;
    }
    if (root.presentedViewController) return OverlayIn(root.presentedViewController);
    return nil;
}

BOOL IsModuleController(UIViewController *controller) {
    return [NSStringFromClass(controller.class) containsString:@"ContentModuleContainerViewController"];
}

BOOL IsConnectivityController(UIViewController *controller) {
    return [NSStringFromClass(controller.class) isEqualToString:@"CCUIConnectivityModuleViewController"];
}

NSArray<UIViewController *> *ModuleControllers(UIViewController *root) {
    if (!root) return @[];
    NSMutableArray *result = [NSMutableArray array];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIViewController *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (candidate != root && IsModuleController(candidate)) [result addObject:candidate];
        [queue addObjectsFromArray:candidate.childViewControllers];
    }
    return result;
}

UIViewController *ModuleCollection(UIViewController *overlay) {
    NSMutableArray *queue = [NSMutableArray arrayWithObject:overlay];
    while (queue.count) {
        UIViewController *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(candidate.class) containsString:@"ModuleCollectionViewController"]) return candidate;
        [queue addObjectsFromArray:candidate.childViewControllers];
    }
    return nil;
}

UIViewController *ConnectivityChild(UIViewController *controller, NSString *className) {
    NSMutableArray *queue = [NSMutableArray arrayWithArray:controller.childViewControllers];
    while (queue.count) {
        UIViewController *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(candidate.class) isEqualToString:className]) return candidate;
        [queue addObjectsFromArray:candidate.childViewControllers];
    }
    return nil;
}

UIView *PACCViewIvar(id object, const char *name) {
    if (!object) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) return nil;
    id value = object_getIvar(object, ivar);
    return [value isKindOfClass:UIView.class] ? value : nil;
}

UIView *PACCModuleAncestor(UIView *view) {
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([NSStringFromClass(ancestor.class) isEqualToString:@"CCUIContentModuleContainerView"]) return ancestor;
    }
    return nil;
}

CGFloat PACCModuleCornerRadius(CGSize size) {
    CGFloat minimum = MIN(size.width, size.height);
    if (minimum <= 0.0) return 0.0;
    // 0.8.160: every 2x2 module (incl. Connectivity / Music 2x2) uses radius 33 (same as the Connectivity 4x7 boxes), with or without Circular Modules
    if (fabs(size.width - size.height) <= 3.0 && minimum > 120.0 && minimum < 190.0) return 33.0;

    if (gCircularModulesEnabled) {
        CGFloat r = minimum * 0.5;
        if (minimum >= 76.0) r = MIN(r, 38.0);
        return floor(r);
    }

    BOOL oneByOne = fabs(size.width - size.height) <= 3.0 && minimum <= 76.0;
    return oneByOne ? minimum * 0.5 : MIN(32.0, MAX(22.0, minimum * 0.5 - 6.0));
}

CGFloat PACCRadiusForModule(UIView *module) {
    if (!module) return 0.0;
    CGFloat width = CGRectGetWidth(module.bounds), height = CGRectGetHeight(module.bounds);
    NSNumber *cached = objc_getAssociatedObject(module, PACCKeyCompactRadius);
    if (width > 0.0 && height > 0.0 && width < 190.0 && height < 190.0) {
        CGFloat radius = PACCModuleCornerRadius(module.bounds.size);
        objc_setAssociatedObject(module, PACCKeyCompactRadius, @(radius), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return radius;
    }
    return cached ? cached.doubleValue : PACCModuleCornerRadius(module.bounds.size);
}

UIView *PACCAncestor(UIView *view, NSString *className) {
    for (; view; view = view.superview) if ([NSStringFromClass(view.class) isEqualToString:className]) return view;
    return nil;
}

static BOOL gPACCMediaTileStyle = YES;

NSString *PACCMediaMode(UIView *view) {
    if (!gPACCMediaTileStyle) return nil;
    UIView *nowPlaying = PACCAncestor(view, @"MRUNowPlayingView");
    if (!nowPlaying || !PACCAncestor(nowPlaying, @"CCUIContentModuleContentContainerView")) return nil;
    @try {
        NSInteger layout = [[nowPlaying valueForKey:@"_layout"] integerValue];
        if (layout == 1 || layout == 2) return nil;
    } @catch (__unused NSException *exception) {}
    if (CGRectGetWidth(nowPlaying.bounds) >= 230.0) return nil;
    NSString *mode = objc_getAssociatedObject(nowPlaying, PACCKeyMediaMode);
    if (mode) return mode;
    return @"compact";
}

NSArray *PACCMediaMaterialFilters(UIView *view) {
    UIView *nowPlaying = PACCAncestor(view, @"MRUNowPlayingView");
    UIView *transport = PACCViewIvar(nowPlaying, "_transportControlsView");
    for (UIView *candidate in transport.subviews) {
        if (![candidate isKindOfClass:NSClassFromString(@"MRUTransportButton")] || candidate.alpha < 0.99) continue;
        BOOL hasPackage = NO;
        for (UIView *child in candidate.subviews) if ([NSStringFromClass(child.class) isEqualToString:@"MRUCAPackageView"] && !CGRectIsEmpty(child.bounds)) { hasPackage = YES; break; }
        if (!hasPackage) continue;
        for (CALayer *layer in candidate.layer.sublayers) {
            NSArray *filters = layer.filters;
            if (filters.count == 1 && [filters.description containsString:@"vibrantDark"]) return filters;
        }
    }
    return nil;
}

void PACCResizeMediaRoutingGlyph(UIView *button) {
    if (!PACCAncestor(button, @"MRUNowPlayingHeaderView") || !PACCMediaMode(button)) return;
    CGFloat side = MIN(CGRectGetWidth(button.bounds), CGRectGetHeight(button.bounds));
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:button.subviews];
    while (queue.count) {
        UIView *child = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([child isKindOfClass:UIImageView.class] && !child.hidden && ((UIImageView *)child).image) {
            UIImageView *glyph = (UIImageView *)child;
            CGSize imageSize = glyph.image.size;
            CGFloat scale = side * (26.0 / 54.0) / MAX(imageSize.width, imageSize.height);
            CGRect target = CGRectMake((side - imageSize.width * scale) * 0.5, (side - imageSize.height * scale) * 0.5, imageSize.width * scale, imageSize.height * scale);
            glyph.contentMode = UIViewContentModeScaleAspectFit;
            child.frame = [button convertRect:target toView:child.superview];
        }
        [queue addObjectsFromArray:child.subviews];
    }
}

void PACCConfigureMedia(UIView *view) {
    NSString *mode = PACCMediaMode(view);
    UIView *artwork = PACCViewIvar(view, "_artworkView"), *header = PACCViewIvar(view, "_headerView");
    UIView *time = PACCViewIvar(view, "_timeControlsView"), *transport = PACCViewIvar(view, "_transportControlsView"), *volume = PACCViewIvar(view, "_volumeControlsView");
    UIView *wrapper = PACCAncestor(view, @"MRUControlCenterView");
    if (!mode) {
        if (!objc_getAssociatedObject(view, PACCKeyMediaMode)) return;
        objc_setAssociatedObject(view, PACCKeyMediaMode, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        for (UIView *item in @[PACCViewIvar(wrapper, "_routingButton") ?: (id)NSNull.null, PACCViewIvar(wrapper, "_moreButton") ?: (id)NSNull.null, time ?: (id)NSNull.null, volume ?: (id)NSNull.null]) {
            if ((id)item != NSNull.null) { item.hidden = NO; item.alpha = 1.0; }
        }
        if (artwork) { artwork.backgroundColor = UIColor.clearColor; artwork.layer.cornerRadius = 0.0; artwork.layer.masksToBounds = NO; }
        return;
    }
    objc_setAssociatedObject(view, PACCKeyMediaMode, mode, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!header || !transport) return;
    CGFloat width = CGRectGetWidth(view.bounds);
    CGRect artworkFrame = CGRectMake(14, 14, 50, 50);
    UIView *module = PACCModuleAncestor(view);
    (void)module;
    CGFloat artworkRadius = 15.0;
    [UIView performWithoutAnimation:^{
        view.clipsToBounds = YES;
        header.frame = view.bounds;
        for (UIView *item in @[PACCViewIvar(wrapper, "_routingButton") ?: (id)NSNull.null, PACCViewIvar(wrapper, "_moreButton") ?: (id)NSNull.null]) if ((id)item != NSNull.null) item.hidden = YES;
        if (artwork) { artwork.frame = artworkFrame; artwork.hidden = NO; artwork.alpha = 1.0; artwork.backgroundColor = UIColor.clearColor; artwork.layer.cornerRadius = artworkRadius; artwork.layer.cornerCurve = kCACornerCurveContinuous; artwork.layer.masksToBounds = YES; }
        transport.frame = CGRectMake(14, round(CGRectGetHeight(view.bounds) * 0.83) - 24.0, width - 28.0, 48); transport.hidden = NO; transport.alpha = 1.0;
        if (time) { time.hidden = YES; time.alpha = 0; }
        if (volume) { volume.hidden = YES; volume.alpha = 0; }
    }];
}

UIViewController *PACCConnectivityChild(UIViewController *controller, NSString *className) {
    NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithArray:controller.childViewControllers];
    while (queue.count) {
        UIViewController *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(candidate.class) isEqualToString:className]) return candidate;
        [queue addObjectsFromArray:candidate.childViewControllers];
    }
    return nil;
}

UIView *PACCModuleMaterial(void) {
    Class materialClass = NSClassFromString(@"MTMaterialView");
    SEL factory = NSSelectorFromString(@"materialViewWithRecipe:");
    if ([materialClass respondsToSelector:factory]) return ((id (*)(id, SEL, long long))objc_msgSend)(materialClass, factory, 4);
    return [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
}

NSArray *PACCConnectivityVibrantFilters(UIView *root) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(view.class) isEqualToString:@"CCUIRoundButton"]) {
            NSArray *filters = view.subviews.firstObject.layer.filters;
            if (filters.count) return filters;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static void PACCReplaceMiniGlyph(UIView *root, NSString *symbol, NSString *fallback, CGFloat cell, UIImage *custom) {
    UIView *button = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *v = queue.firstObject; [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(v.class) isEqualToString:@"CCUIRoundButton"]) { button = v; break; }
        [queue addObjectsFromArray:v.subviews];
    }
    if (!button) return;
    BOOL on = NO;
    @try { on = [[button valueForKey:@"selected"] boolValue]; } @catch (__unused NSException *e) {}
    UIImageView *mine = (UIImageView *)[button viewWithTag:190100];
    {   // 0.8.160: hide the stock glyph at any depth (the Wi-Fi circle keeps it inside a vibrancy container), never my own view
        NSMutableArray<UIView *> *hq = [NSMutableArray arrayWithArray:button.subviews];
        while (hq.count) {
            UIView *sub = hq.firstObject; [hq removeObjectAtIndex:0];
            if (sub == mine) continue;
            NSString *cn = NSStringFromClass(sub.class);
            if ([cn isEqualToString:@"CCUICAPackageView"] || [cn containsString:@"CAPackage"] || [cn containsString:@"Glyph"] || [sub isKindOfClass:UIImageView.class]) { sub.hidden = YES; sub.alpha = 0.0; continue; }
            [hq addObjectsFromArray:sub.subviews];
        }
    }
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:cell * 0.36 weight:UIImageSymbolWeightSemibold];
    UIImage *img = custom ?: [UIImage systemImageNamed:symbol withConfiguration:cfg] ?: [UIImage systemImageNamed:fallback withConfiguration:cfg];
    if (!img) return;
    if (!mine) {
        mine = [[UIImageView alloc] init];
        mine.tag = 190100;
        mine.contentMode = UIViewContentModeCenter;
        mine.userInteractionEnabled = NO;
        [button addSubview:mine];
    }
    if (mine.image != img && !(custom && mine.image == custom)) mine.image = custom ? custom : [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    mine.tintColor = on ? UIColor.whiteColor : [UIColor.whiteColor colorWithAlphaComponent:0.55];
    mine.frame = button.bounds;
    mine.hidden = NO;
    [button bringSubviewToFront:mine];
}

void PACCScaleMiniGlyphs(UIView *root, CGFloat scale) {
    if (!root) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:root.subviews];
    NSMutableArray<UIView *> *packages = [NSMutableArray array];
    NSMutableArray<UIView *> *images = [NSMutableArray array];
    while (queue.count) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(view.class) isEqualToString:@"CCUICAPackageView"]) [packages addObject:view];
        else if ([view isKindOfClass:UIImageView.class] && ((UIImageView *)view).image && !PACCAncestor(view, @"CCUICAPackageView")) [images addObject:view];
        [queue addObjectsFromArray:view.subviews];
    }
    for (UIView *view in packages) view.transform = CGAffineTransformMakeScale(scale, scale);
    for (UIView *view in images) {
        NSValue *stored = objc_getAssociatedObject(view, PACCKeyMiniGlyphBaseSize);
        CGSize base = stored ? stored.CGSizeValue : view.frame.size;
        if (!stored) objc_setAssociatedObject(view, PACCKeyMiniGlyphBaseSize, [NSValue valueWithCGSize:base], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGPoint center = view.center;
        view.transform = CGAffineTransformIdentity;
        view.bounds = CGRectMake(0.0, 0.0, base.width * scale, base.height * scale);
        view.center = center;
    }
}

UIImage *PACCGlyphPNG(NSString *name) {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    Dl_info info;
    if (dladdr((const void *)&PACCGlyphPNG, &info) && info.dli_fname) {
        NSString *full = [NSString stringWithUTF8String:info.dli_fname];
        NSString *dir = [full stringByDeletingLastPathComponent];
        NSString *lib = [[dir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        [dirs addObject:[lib stringByAppendingPathComponent:@"Application Support/CCock26/Glyphs"]];
        for (NSString *marker in @[@"/Library/", @"/usr/lib/"]) {
            NSRange rg = [full rangeOfString:marker];
            if (rg.location != NSNotFound) {
                NSString *root = [full substringToIndex:rg.location];
                [dirs addObject:[root stringByAppendingString:@"/Library/Application Support/CCock26/Glyphs"]];
            }
        }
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

UIImage *PACCBundledSymbol(NSString *name, UIColor *color, BOOL hierarchical) {
    static NSBundle *bundle;
    static NSMutableArray<NSBundle *> *privateBundles;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *path = @"/var/jb/Library/Application Support/CC18/CC18.bundle";
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) path = @"/Library/Application Support/CC18/CC18.bundle";
        bundle = [NSBundle bundleWithPath:path];
        NSMutableArray<NSString *> *cands = [NSMutableArray array];
        Dl_info info;
        if (dladdr((const void *)&PACCBundledSymbol, &info) && info.dli_fname) {
            NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
            NSString *lib = [[dir stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
            [cands addObject:[lib stringByAppendingPathComponent:@"Application Support/CCock26/PrivateSymbols.bundle"]];
        }
        [cands addObject:@"/var/jb/Library/Application Support/CCock26/PrivateSymbols.bundle"];
        [cands addObject:@"/Library/Application Support/CCock26/PrivateSymbols.bundle"];
        [cands addObject:[path stringByAppendingPathComponent:@"PrivateSymbols.bundle"]];
        [cands addObject:@"/var/jb/Library/Application Support/ControlCenter26/PrivateSymbols.bundle"];
        privateBundles = [NSMutableArray array];
        for (NSString *c in cands) {
            NSBundle *b = [NSFileManager.defaultManager fileExistsAtPath:c] ? [NSBundle bundleWithPath:c] : nil;
            if (b) [privateBundles addObject:b];
        }
    });
    BOOL privateSymbol = [name isEqualToString:@"calculator.fill"] || [name isEqualToString:@"music"] || [name isEqualToString:@"network.connected.to.line.below.fill"];
    UIImage *image = nil;
    if (privateSymbol) {
        for (NSBundle *b in privateBundles) {
            image = [UIImage imageNamed:name inBundle:b compatibleWithTraitCollection:nil];
            if (image) break;
        }
    } else {
        image = [UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:nil];
    }
    if (!image) image = [UIImage systemImageNamed:name];
    if (!image && [name isEqualToString:@"network.connected.to.line.below.fill"]) image = [UIImage systemImageNamed:@"network"];
    if (hierarchical) image = [image imageByApplyingSymbolConfiguration:[UIImageSymbolConfiguration configurationWithHierarchicalColor:color]];
    if (!hierarchical) image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    return image;
}

void PACCConfigureConnectivity(UIViewController *controller) {
    UIView *root = controller.view;
    CGFloat side = MIN(CGRectGetWidth(root.bounds), CGRectGetHeight(root.bounds));
    UIView *cluster = [root viewWithTag:PACCTagConnectivityCluster];
    if (side <= 0.0 || CGRectGetWidth(root.bounds) >= 190.0 || CGRectGetHeight(root.bounds) >= 190.0) {
        cluster.hidden = YES;
        for (NSString *name in @[@"CCUIConnectivityAirplaneViewController", @"CCUIConnectivityCellularDataViewController", @"CCUIConnectivityWifiViewController", @"CCUIConnectivityBluetoothViewController", @"CCUIConnectivityAirDropViewController", @"CCUIConnectivityHotspotViewController"]) {
            UIView *view = PACCConnectivityChild(controller, name).view;
            view.hidden = NO;
            view.alpha = 1.0;
            view.userInteractionEnabled = YES;
            view.transform = CGAffineTransformIdentity;
            PACCScaleMiniGlyphs(view, 1.0);
        }
        PACCBigConfigureExpanded(controller, side > 0.0);
        return;
    }
    PACCBigConfigureExpanded(controller, NO);
    CGFloat inset = MAX(6.0, round(side * 0.103));
    CGFloat gap = MAX(4.0, round(side * 0.055));
    CGFloat cell = floor((side - inset * 2.0 - gap) * 0.5);
    CGFloat originX = round((CGRectGetWidth(root.bounds) - (cell * 2.0 + gap)) * 0.5);
    CGFloat originY = round((CGRectGetHeight(root.bounds) - (cell * 2.0 + gap)) * 0.5);
    CGRect topLeft = CGRectMake(originX, originY, cell, cell);
    CGRect topRight = CGRectMake(originX + cell + gap, originY, cell, cell);
    CGRect bottomLeft = CGRectMake(originX, originY + cell + gap, cell, cell);
    CGRect bottomRight = CGRectMake(originX + cell + gap, originY + cell + gap, cell, cell);

    NSDictionary<NSString *, NSValue *> *visible = @{
        @"CCUIConnectivityAirplaneViewController": [NSValue valueWithCGRect:topLeft],
        @"CCUIConnectivityWifiViewController": [NSValue valueWithCGRect:bottomLeft],
        @"CCUIConnectivityAirDropViewController": [NSValue valueWithCGRect:topRight]
    };
    for (NSString *name in visible) {
        UIView *view = PACCConnectivityChild(controller, name).view;
        view.frame = visible[name].CGRectValue;
        view.hidden = NO;
        view.alpha = 1.0;
    }
    {   // 0.8.160: the big Wi-Fi circle uses the same drawn arcs as the opened card
        UIView *wv = PACCConnectivityChild(controller, @"CCUIConnectivityWifiViewController").view;
        if (wv) PACCReplaceMiniGlyph(wv, @"wifi", @"wifi", cell, PACCBigDrawnGlyph(@"wifi", cell * 0.36 + 5.0));
    }
    CGFloat naturalMiniCell = floor(cell * 0.444);
    CGFloat naturalMiniGap = cell - naturalMiniCell * 2.0;
    CGFloat requestedMiniGap = MAX(2.0, naturalMiniGap - 3.0);
    CGFloat miniCell = floor((cell - requestedMiniGap) * 0.5);
    CGFloat miniGap = cell - miniCell * 2.0;
    if (!cluster) {
        cluster = [[UIView alloc] initWithFrame:bottomRight];
        cluster.tag = PACCTagConnectivityCluster;
        cluster.userInteractionEnabled = NO;
        NSArray<NSString *> *symbols = @[@"cellularbars", @"bluetooth", @"personalhotspot", @"network"];
        NSArray<UIColor *> *colors = @[
            [UIColor colorWithRed:0.26 green:0.66 blue:1.0 alpha:0.48],
            [UIColor colorWithRed:0.36 green:0.20 blue:1.0 alpha:1.0],
            [UIColor.whiteColor colorWithAlphaComponent:0.30],
            [UIColor.whiteColor colorWithAlphaComponent:0.30]
        ];
        for (NSUInteger index = 0; index < symbols.count; index++) {
            UIView *tile = [UIView new];
            tile.backgroundColor = [colors[index] colorWithAlphaComponent:index == 1 ? 0.85 : 0.18];
            if (index == 3) {
                UIView *backing = [UIView new];
                backing.tag = 2;
                backing.backgroundColor = UIColor.whiteColor;
                backing.hidden = YES;
                backing.userInteractionEnabled = NO;
                [tile addSubview:backing];
            }
            UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:9.0 weight:UIImageSymbolWeightSemibold];
            UIImage *symbolImage = index == 3 ? PACCBundledSymbol(@"network.connected.to.line.below.fill", UIColor.whiteColor, NO) : ([UIImage systemImageNamed:symbols[index] withConfiguration:configuration] ?: [UIImage systemImageNamed:@"antenna.radiowaves.left.and.right" withConfiguration:configuration]);
            UIImageView *icon = [[UIImageView alloc] initWithImage:symbolImage];
            icon.tag = 1;
            icon.contentMode = UIViewContentModeCenter;
            icon.tintColor = colors[index];
            [tile addSubview:icon];
            if (index < 3) tile.hidden = YES;
            [cluster addSubview:tile];
        }
        [root addSubview:cluster];
    }
    cluster.hidden = NO;
    cluster.frame = bottomRight;
    [cluster.subviews enumerateObjectsUsingBlock:^(UIView *tile, NSUInteger index, __unused BOOL *stop) {
        CGFloat x = (index % 2) * (miniCell + miniGap), y = (index / 2) * (miniCell + miniGap);
        tile.frame = CGRectMake(x, y, miniCell, miniCell);
        tile.layer.cornerRadius = miniCell * 0.5;
        tile.layer.masksToBounds = YES;
        [tile viewWithTag:1].frame = tile.bounds;
        [tile viewWithTag:2].frame = tile.bounds;
        tile.hidden = index < 3;
    }];
    UIView *vpnTile = cluster.subviews.lastObject;
    UIView *vpnBacking = [vpnTile viewWithTag:2];
    NSArray *vibrantFilters = PACCConnectivityVibrantFilters(root);
    if (vibrantFilters.count) { vpnBacking.layer.filters = vibrantFilters; vpnBacking.hidden = NO; }
    vpnTile.backgroundColor = UIColor.clearColor;
    ((UIImageView *)[vpnTile viewWithTag:1]).tintColor = UIColor.whiteColor;
    [root bringSubviewToFront:cluster];
    NSArray<NSString *> *miniClasses = @[@"CCUIConnectivityCellularDataViewController", @"CCUIConnectivityBluetoothViewController", @"CCUIConnectivityHotspotViewController"];
    NSUInteger slot = 0;
    for (NSString *className in miniClasses) {
        UIViewController *child = PACCConnectivityChild(controller, className);
        UIView *view = child.view;
        if (!view) continue;
        view.hidden = NO;
        view.alpha = 1.0;
        view.userInteractionEnabled = NO;
        view.transform = CGAffineTransformIdentity;
        view.bounds = CGRectMake(0.0, 0.0, cell, cell);
        view.center = CGPointMake(CGRectGetMinX(bottomRight) + (slot % 2) * (miniCell + miniGap) + miniCell * 0.5,
            CGRectGetMinY(bottomRight) + (slot / 2) * (miniCell + miniGap) + miniCell * 0.5);
        view.transform = CGAffineTransformMakeScale(miniCell / cell, miniCell / cell);
        PACCScaleMiniGlyphs(view, 1.2);
        if (slot != 1) PACCReplaceMiniGlyph(view, slot == 0 ? @"cellularbars" : @"personalhotspot",
                             slot == 0 ? @"antenna.radiowaves.left.and.right" : @"personalhotspot", cell,
                             slot == 0 ? PACCBigDrawnGlyph(@"cell", cell * 0.36 + 5.0) : nil);   // 0.8.160: same pill bars as the opened card
        [root bringSubviewToFront:view];
        slot++;
    }
    vpnTile.frame = CGRectMake((slot % 2) * (miniCell + miniGap), (slot / 2) * (miniCell + miniGap), miniCell, miniCell);
    [cluster bringSubviewToFront:vpnTile];
}

CGRect PACCVisibleModuleBounds(UIViewController *overlay) {
    CGRect bounds = CGRectNull;
    NSMutableArray<UIViewController *> *queue = [NSMutableArray arrayWithArray:overlay.childViewControllers];
    while (queue.count) {
        UIViewController *controller = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(controller.class) containsString:@"ContentModuleContainerViewController"] &&
            !controller.view.hidden && controller.view.alpha > 0.01) {
            CGRect frame = [controller.view convertRect:controller.view.bounds toView:overlay.view];
            if (CGRectIntersectsRect(frame, overlay.view.bounds)) bounds = CGRectIsNull(bounds) ? frame : CGRectUnion(bounds, frame);
        }
        [queue addObjectsFromArray:controller.childViewControllers];
    }
    return bounds;
}