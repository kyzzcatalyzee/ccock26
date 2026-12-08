#import "PACC.h"

static const NSInteger PACCDesignTagSliderGlyph = 18003;

%hook CCUIBaseSliderView

static NSString *PACCDesignModuleIdentifier(UIResponder *responder) {
    UIResponder *current = responder;
    while (current) {
        if ([current isKindOfClass:UIViewController.class]) {
            for (NSString *key in @[@"moduleIdentifier", @"_moduleIdentifier"]) {
                @try {
                    id value = [(id)current valueForKey:key];
                    if ([value isKindOfClass:NSString.class]) return [value lowercaseString];
                } @catch (__unused NSException *exception) {}
            }
        }
        current = [current nextResponder];
    }
    return nil;
}

// v0.8.75: no radius is changed. The expanded Brightness/Volume slider is only COVERED (masked) by the shape of
// the module background (rounded rect with the Circular Modules radius), so the white stops at the background's
// corners while its own top stays flat, like the collapsed Volume slider. The mask is removed when collapsed.
static NSString *const kPACCSliderCoverName = @"PACCSliderCover";

static void PACCDesignFixSliderRadius(UIView *slider) {
    CGSize S = slider.bounds.size;
    CALayer *cur = slider.layer.mask;
    BOOL ours = cur && [cur.name isEqualToString:kPACCSliderCoverName];
    if (S.width < 100.0 || S.height < 250.0) {
        for (UIView *a2 = slider.superview; a2; a2 = a2.superview) {
            if (a2.layer.mask && [a2.layer.mask.name isEqualToString:kPACCSliderCoverName]) { a2.layer.mask = nil; break; }
        }
        if (ours) {
            slider.layer.mask = nil;
            NSMutableArray<UIView *> *q = [NSMutableArray arrayWithArray:slider.subviews];
            while (q.count) { UIView *u = q.lastObject; [q removeLastObject]; if (u.hidden && u.tag != PACCDesignTagSliderGlyph && u.layer.cornerRadius > 20.0) u.hidden = NO; [q addObjectsFromArray:u.subviews]; }
        }
        return;
    }
    UIView *wrap = nil;
    CGFloat stock = 22.0;
    UIView *anc = slider.superview;
    for (int d = 0; anc && d < 8; d++, anc = anc.superview) {
        SEL es = NSSelectorFromString(@"expandedContinuousCornerRadius");
        if ([anc respondsToSelector:es]) {
            CGFloat rr = ((CGFloat (*)(id, SEL))objc_msgSend)(anc, es);
            if (rr > 1.0) stock = rr;
            wrap = anc;
            break;
        }
    }
    // v0.8.79: Volume's container is 346 wide (two sliders side by side), so the cover is always the slider's own
    // bounds, never the container's.
    (void)wrap;
    CGRect cover = slider.bounds;
    // v0.8.77: the expanded slider glass is a full stadium (radius = half the width, see photos IMG_3962/3963),
    // not the 38 that calculatedRadius gives; cover with that exact shape so the white follows the glass.
    CGFloat r = MIN(cover.size.width, cover.size.height) * 0.5;
    CAShapeLayer *mk = ours ? (CAShapeLayer *)cur : [CAShapeLayer layer];
    mk.name = kPACCSliderCoverName;
    mk.frame = slider.bounds;
    mk.fillColor = UIColor.blackColor.CGColor;
    mk.path = [UIBezierPath bezierPathWithRoundedRect:cover cornerRadius:r].CGPath;
    if (!ours) slider.layer.mask = mk;
    // v0.8.79: the container mask of v0.8.78 is gone; drop any left over from it.
    if (wrap && wrap.layer.mask && [wrap.layer.mask.name isEqualToString:kPACCSliderCoverName]) wrap.layer.mask = nil;
    // v0.8.76: besides the outer white there is an inner pill (inset a few points, bigger radius than the
    // background). Cover it: hide that one layer so only the white clipped by the background shape remains,
    // like the collapsed slider. Everything is logged ("sliderinner ...").
    static CFTimeInterval lastTree = 0;
    BOOL tree = CACurrentMediaTime() - lastTree > 3.0;
    if (tree) lastTree = CACurrentMediaTime();
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:slider.subviews];
    NSUInteger visited = 0;
    while (queue.count && visited++ < 30) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (v.tag == PACCDesignTagSliderGlyph) continue;
        CGRect f = v.frame;
        BOOL inner = f.origin.x >= 1.0 && f.origin.x <= 8.0 && fabs(f.size.width - (S.width - 2.0 * f.origin.x)) < 2.0 &&
                     f.size.height >= S.height * 0.85 && v.layer.cornerRadius > r + 4.0;
        if (tree) PACCSizeLog([NSString stringWithFormat:@"sliderinner %@ %@ cr %.1f a %.2f hidden %d inner %d", NSStringFromClass(v.class), NSStringFromCGRect(f), v.layer.cornerRadius, v.alpha, (int)v.hidden, (int)inner]);
        if (inner) v.hidden = YES;
        [queue addObjectsFromArray:v.subviews];
    }
    static CFTimeInterval lastLog = 0;
    if (CACurrentMediaTime() - lastLog > 3.0) {
        lastLog = CACurrentMediaTime();
        PACCSizeLog([NSString stringWithFormat:@"slidercover r %.1f stock %.1f cover %@ slider %@ wrap %@", r, stock, NSStringFromCGRect(cover), NSStringFromCGSize(S), wrap ? NSStringFromClass(wrap.class) : @"-"]);
    }
}

// 0.8.160: the brightness sun is drawn here so its rays grow with the brightness (dots at 0, long rays at 1), like iOS
static UIImage *PACCDesignSunImage(float value, UIColor *color) {
    CGFloat v = MAX(0.0f, MIN(1.0f, value));
    CGSize sz = CGSizeMake(44.0, 44.0);
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    UIGraphicsImageRenderer *rr = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [rr imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGPoint m = CGPointMake(sz.width * 0.5, sz.height * 0.5);
        [color setFill]; [color setStroke];
        CGFloat core = 6.5 + 1.0 * v;
        CGContextFillEllipseInRect(c, CGRectMake(m.x - core, m.y - core, core * 2.0, core * 2.0));
        CGFloat d0 = 11.5 + 1.5 * v;
        CGFloat len = 5.5 * v;
        // rays are a little faded compared to the core (like the iOS reference)
        [[color colorWithAlphaComponent:0.72] setStroke];
        CGContextSetLineWidth(c, 3.0);
        CGContextSetLineCap(c, kCGLineCapRound);
        for (int i = 0; i < 8; i++) {
            CGFloat a = (CGFloat)i * M_PI / 4.0;
            CGContextMoveToPoint(c, m.x + cos(a) * d0, m.y + sin(a) * d0);
            CGContextAddLineToPoint(c, m.x + cos(a) * (d0 + len), m.y + sin(a) * (d0 + len));
            CGContextStrokePath(c);
        }
    }];
}

static void PACCDesignColorSliderGlyph(UIView *slider, float value, BOOL animate) {
    NSMutableString *identity = [NSMutableString string];
    UIView *ancestor = slider;
    while (ancestor) {
        if (ancestor.accessibilityLabel.length) [identity appendFormat:@" %@", ancestor.accessibilityLabel.lowercaseString];
        ancestor = ancestor.superview;
    }
    NSString *identifier = PACCDesignModuleIdentifier(slider.nextResponder);
    if ([identity containsString:@"flashlight"] || [identifier containsString:@"flashlight"]) return;

    BOOL brightness = [identity containsString:@"brightness"] || [identifier containsString:@"displaymodule"];
    BOOL volume     = [identity containsString:@"volume"]
                   || [identifier containsString:@"controlcenter.audio"]
                   || [identifier containsString:@"volumemodule"];
    if (!brightness && !volume) return;
    PACCDesignFixSliderRadius(slider);

    for (NSString *key in @[@"_activeGlyphView", @"_glyphImageView", @"_glyphPackageView", @"_compensatingGlyphView"]) {
        @try {
            UIView *nativeGlyph = [(id)slider valueForKey:key];
            if ([nativeGlyph isKindOfClass:UIView.class]) nativeGlyph.hidden = YES;
        } @catch (__unused NSException *exception) {}
    }

    UIColor *color = value >= 0.20f
        ? (brightness ? [UIColor colorWithRed:0.965 green:0.80 blue:0.27 alpha:1.0] : [UIColor colorWithRed:0.25 green:0.74 blue:1.0 alpha:1.0])
        : UIColor.whiteColor;

    UIImageSymbolConfiguration *sizeCfg = [UIImageSymbolConfiguration configurationWithPointSize:31.0 weight:UIImageSymbolWeightRegular];
    UIImage *image;
    if (brightness) {
        image = PACCDesignSunImage(value, color);
    } else {
        NSString *name = value <= 0.001f ? @"speaker.slash.fill"
                        : value >= 0.66f  ? @"speaker.wave.3.fill"
                        : value >= 0.33f  ? @"speaker.wave.2.fill"
                        : @"speaker.wave.1.fill";
        image = [UIImage systemImageNamed:name withConfiguration:sizeCfg];
    }
    if (!brightness) image = [image imageByApplyingSymbolConfiguration:[UIImageSymbolConfiguration configurationWithHierarchicalColor:color]];

    UIImageView *glyph = (UIImageView *)[slider viewWithTag:PACCDesignTagSliderGlyph];
    if (!glyph) {
        glyph = [[UIImageView alloc] initWithFrame:CGRectMake(0.0, 0.0, 44.0, 44.0)];
        glyph.tag = PACCDesignTagSliderGlyph;
        glyph.userInteractionEnabled = NO;
        glyph.contentMode = UIViewContentModeCenter;
        [slider addSubview:glyph];
    }

    if ([slider respondsToSelector:NSSelectorFromString(@"glyphCenter")]) {
        CGPoint center = ((CGPoint (*)(id, SEL))objc_msgSend)(slider, NSSelectorFromString(@"glyphCenter"));
        glyph.center = center;
    } else {
        glyph.center = CGPointMake(CGRectGetMidX(slider.bounds), CGRectGetMidY(slider.bounds));
    }

    void (^changes)(void) = ^{ glyph.image = image; glyph.tintColor = color; glyph.alpha = 1.0; };
    if (animate && !brightness && glyph.image) {
        [UIView transitionWithView:glyph
                          duration:0.13
                           options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionBeginFromCurrentState
                        animations:changes
                        completion:nil];
    } else {
        changes();
    }
    [slider bringSubviewToFront:glyph];
}

- (void)setValue:(float)value {
    %orig;
    if (!gEnabled) return;
    PACCDesignColorSliderGlyph((UIView *)(id)self, value, YES);
}

- (void)layoutSubviews {
    %orig;
    if (!gEnabled) return;
    float value = ((float (*)(id, SEL))objc_msgSend)((id)self, @selector(value));
    PACCDesignColorSliderGlyph((UIView *)(id)self, value, NO);
}

- (void)_setActiveGlyphView:(id)view {
    %orig;
    if (!gEnabled) return;
    float value = ((float (*)(id, SEL))objc_msgSend)((id)self, @selector(value));
    PACCDesignColorSliderGlyph((UIView *)(id)self, value, NO);
}

%end

// Master switch: when "Enabled" is off nothing of this file is hooked (takes effect after a respring).
%ctor {
    @autoreleasepool {
        LoadPrefs();
        if (gEnabled) %init(_ungrouped);
    }
}
