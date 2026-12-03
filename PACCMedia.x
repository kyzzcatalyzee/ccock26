#import "PACC.h"

@interface CCAMediaPlayerView ()
@property (nonatomic, weak) UIView *cachedSampleView;
@property (nonatomic, strong) UIView *backingView;
@property (nonatomic, strong) UIView *blurView;
@property (nonatomic, strong) UIView *artworkContainer;
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *artistLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, assign) CGFloat progressPct;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *remainingLabel;
@property (nonatomic, strong) UIButton *prevButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *nextButton;
@property (nonatomic, strong) UIView *airplayPill;
@property (nonatomic, strong) UIImageView *airplayIconView;
@property (nonatomic, strong) UILabel *airplayLabel;
@property (nonatomic, strong) NSTimer *refreshTimer;
@property (nonatomic, strong) CADisplayLink *mirrorLink;
@property (nonatomic, assign) BOOL isAnimatingIn;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, strong) UIView *volumeTrack;
@property (nonatomic, strong) UIView *volumeFill;
@property (nonatomic, strong) UIImageView *decreaseVolumeIcon;
@property (nonatomic, strong) UIImageView *increaseVolumeIcon;
@property (nonatomic, strong) NSString *lastArtworkIdentifier;
@property (nonatomic, strong) UIView *seekHit;
@property (nonatomic, strong) UIView *volumeHit;
@property (nonatomic, assign) BOOL seeking;
@property (nonatomic, assign) BOOL volumeDragging;
@property (nonatomic, assign) double durationSec;
@property (nonatomic, assign) CFTimeInterval seekHoldUntil;
@property (nonatomic, assign) float volumeValue;
@property (nonatomic, strong) NSMutableArray<UIGestureRecognizer *> *lockedGestures;
- (UIView *)findSampleModuleView;
@end

static void (*MRMediaRemoteGetNowPlayingInfo)(dispatch_queue_t queue, void (^block)(CFDictionaryRef information)) = NULL;
static void (*MRMediaRemoteSendCommand)(int command, NSDictionary *userInfo) = NULL;

static void InitMediaRemote(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (handle) {
            MRMediaRemoteGetNowPlayingInfo = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
            MRMediaRemoteSendCommand = dlsym(handle, "MRMediaRemoteSendCommand");
        }
    });
}

static id PACCMediaController(void) {
    Class c = NSClassFromString(@"SBMediaController");
    SEL s = NSSelectorFromString(@"sharedInstance");
    return (c && [c respondsToSelector:s]) ? ((id (*)(id, SEL))objc_msgSend)(c, s) : nil;
}

static id PACCAVSystemController(void) {
    Class c = NSClassFromString(@"AVSystemController");
    SEL s = NSSelectorFromString(@"sharedAVSystemController");
    return (c && [c respondsToSelector:s]) ? ((id (*)(id, SEL))objc_msgSend)(c, s) : nil;
}

static float PACCGetSystemVolume(void) {
    id mc = PACCMediaController();
    SEL getter = NSSelectorFromString(@"volume");
    if (mc && [mc respondsToSelector:getter]) {
        float v = ((float (*)(id, SEL))objc_msgSend)(mc, getter);
        return MAX(0.0f, MIN(1.0f, v));
    }
    id av = PACCAVSystemController();
    SEL g2 = NSSelectorFromString(@"getVolume:forCategory:");
    if (av && [av respondsToSelector:g2]) {
        float v = 0.0f;
        BOOL ok = ((BOOL (*)(id, SEL, float *, id))objc_msgSend)(av, g2, &v, @"Audio/Video");
        if (ok) return MAX(0.0f, MIN(1.0f, v));
    }
    return MAX(0.0f, MIN(1.0f, [[AVAudioSession sharedInstance] outputVolume]));
}

static void PACCSetSystemVolume(float value) {
    value = MAX(0.0f, MIN(1.0f, value));
    id mc = PACCMediaController();
    SEL setter = NSSelectorFromString(@"setVolume:");
    if (mc && [mc respondsToSelector:setter]) {
        ((void (*)(id, SEL, float))objc_msgSend)(mc, setter, value);
        return;
    }
    id av = PACCAVSystemController();
    SEL s2 = NSSelectorFromString(@"setVolumeTo:forCategory:");
    if (av && [av respondsToSelector:s2]) {
        ((BOOL (*)(id, SEL, float, id))objc_msgSend)(av, s2, value, @"Audio/Video");
    }
}

static NSString *PACCTimeString(double seconds, BOOL negative) {
    if (seconds < 0.0) seconds = 0.0;
    int total = (int)seconds;
    return [NSString stringWithFormat:@"%@%d:%02d", negative ? @"-" : @"", total / 60, total % 60];
}

static void PACCPlace(UIView *v, CGRect f) {
    v.bounds = CGRectMake(0.0, 0.0, f.size.width, f.size.height);
    v.center = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
}

@implementation CCAMediaPlayerView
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

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setupUI];
    }
    return self;
}

- (void)setupUI {
    self.backgroundColor = UIColor.clearColor;
    self.layer.cornerRadius = 24;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.masksToBounds = YES;

    UIView *material = nil;
    Class MTMaterialViewClass = NSClassFromString(@"MTMaterialView");

    if ([MTMaterialViewClass respondsToSelector:NSSelectorFromString(@"materialViewWithRecipe:options:initialWeight:")]) {
        material = ((id (*)(id, SEL, long long, unsigned long long, double))objc_msgSend)(
            MTMaterialViewClass,
            NSSelectorFromString(@"materialViewWithRecipe:options:initialWeight:"),
            (long long)4,
            (unsigned long long)0,
            1.0
        );
    }
    if (!material && [MTMaterialViewClass respondsToSelector:NSSelectorFromString(@"materialViewWithRecipe:")]) {
        material = ((id (*)(id, SEL, long long))objc_msgSend)(MTMaterialViewClass, NSSelectorFromString(@"materialViewWithRecipe:"), (long long)4);
    }
    if (material && [material respondsToSelector:NSSelectorFromString(@"setWeight:")]) {
        ((void (*)(id, SEL, double))objc_msgSend)(material, NSSelectorFromString(@"setWeight:"), 1.0);
    }
    if (material && [material respondsToSelector:NSSelectorFromString(@"setGroupName:")]) {
        ((void (*)(id, SEL, id))objc_msgSend)(material, NSSelectorFromString(@"setGroupName:"), @"ccMediaPlayer");
    }
    if (!material) {
        UIVisualEffectView *fallback = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark]];
        fallback.alpha = 0.92;
        material = fallback;
    }

    material.frame = self.bounds;
    material.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    material.userInteractionEnabled = NO;
    material.layer.cornerCurve = kCACornerCurveContinuous;
    material.layer.masksToBounds = YES;
    material.layer.cornerRadius = self.layer.cornerRadius;
    [self insertSubview:material atIndex:0];
    self.blurView = material;

    self.backingView = [[UIView alloc] init];
    self.backingView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.backingView.alpha = 0.0;
    self.backingView.userInteractionEnabled = NO;
    self.backingView.layer.cornerCurve = kCACornerCurveContinuous;
    self.backingView.layer.masksToBounds = YES;
    [self insertSubview:self.backingView atIndex:0];

    self.artworkContainer = [UIView new];
    self.artworkContainer.layer.cornerCurve = kCACornerCurveContinuous;
    self.artworkContainer.layer.masksToBounds = YES;
    self.artworkContainer.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [self addSubview:self.artworkContainer];

    self.artworkView = [[UIImageView alloc] init];
    self.artworkView.contentMode = UIViewContentModeScaleAspectFill;
    self.artworkView.clipsToBounds = YES;
    [self.artworkContainer addSubview:self.artworkView];

    self.titleLabel = [UILabel new];
    self.titleLabel.textColor = UIColor.whiteColor;
    self.titleLabel.textAlignment = NSTextAlignmentLeft;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:self.titleLabel];

    self.artistLabel = [UILabel new];
    self.artistLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.6];
    self.artistLabel.textAlignment = NSTextAlignmentLeft;
    self.artistLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:self.artistLabel];

    self.progressTrack = [[UIView alloc] init];
    self.progressTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    self.progressTrack.layer.masksToBounds = YES;
    self.progressTrack.userInteractionEnabled = NO;
    [self addSubview:self.progressTrack];

    self.progressFill = [[UIView alloc] init];
    self.progressFill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.85];
    self.progressFill.layer.masksToBounds = YES;
    self.progressFill.userInteractionEnabled = NO;
    [self.progressTrack addSubview:self.progressFill];

    self.elapsedLabel = [UILabel new];
    self.elapsedLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    self.elapsedLabel.text = @"–:––";
    self.elapsedLabel.textAlignment = NSTextAlignmentLeft;
    [self addSubview:self.elapsedLabel];

    self.remainingLabel = [UILabel new];
    self.remainingLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    self.remainingLabel.text = @"––:––";
    self.remainingLabel.textAlignment = NSTextAlignmentRight;
    [self addSubview:self.remainingLabel];

    self.prevButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.prevButton.tintColor = UIColor.whiteColor;
    [self.prevButton addTarget:self action:@selector(prevTapped) forControlEvents:UIControlEventTouchUpInside];

    self.playPauseButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.playPauseButton.tintColor = UIColor.whiteColor;
    self.playPauseButton.backgroundColor = UIColor.clearColor;
    [self.playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];

    self.nextButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.nextButton.tintColor = UIColor.whiteColor;
    [self.nextButton addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];

    [self addSubview:self.prevButton];
    [self addSubview:self.playPauseButton];
    [self addSubview:self.nextButton];

    self.volumeTrack = [[UIView alloc] init];
    self.volumeTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    self.volumeTrack.layer.masksToBounds = YES;
    self.volumeTrack.userInteractionEnabled = NO;
    [self addSubview:self.volumeTrack];

    self.volumeFill = [[UIView alloc] init];
    self.volumeFill.backgroundColor = UIColor.whiteColor;
    self.volumeFill.layer.masksToBounds = YES;
    self.volumeFill.userInteractionEnabled = NO;
    [self.volumeTrack addSubview:self.volumeFill];

    self.decreaseVolumeIcon = [[UIImageView alloc] init];
    self.decreaseVolumeIcon.contentMode = UIViewContentModeScaleAspectFit;
    self.decreaseVolumeIcon.tintColor = UIColor.whiteColor;
    [self addSubview:self.decreaseVolumeIcon];

    self.increaseVolumeIcon = [[UIImageView alloc] init];
    self.increaseVolumeIcon.contentMode = UIViewContentModeScaleAspectFit;
    self.increaseVolumeIcon.tintColor = UIColor.whiteColor;
    [self addSubview:self.increaseVolumeIcon];

    self.airplayPill = [UIView new];
    self.airplayPill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    self.airplayPill.layer.masksToBounds = YES;
    [self addSubview:self.airplayPill];

    self.airplayIconView = [[UIImageView alloc] init];
    self.airplayIconView.contentMode = UIViewContentModeScaleAspectFit;
    self.airplayIconView.tintColor = UIColor.whiteColor;
    [self.airplayPill addSubview:self.airplayIconView];

    self.airplayLabel = [UILabel new];
    self.airplayLabel.textColor = UIColor.whiteColor;
    self.airplayLabel.textAlignment = NSTextAlignmentLeft;
    self.airplayLabel.text = @"AirPlay";
    [self.airplayPill addSubview:self.airplayLabel];

    self.seekHit = [UIView new];
    self.seekHit.backgroundColor = UIColor.clearColor;
    UILongPressGestureRecognizer *seekGR = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(seekGesture:)];
    seekGR.minimumPressDuration = 0.0;
    seekGR.allowableMovement = CGFLOAT_MAX;
    [self.seekHit addGestureRecognizer:seekGR];
    [self addSubview:self.seekHit];

    self.volumeHit = [UIView new];
    self.volumeHit.backgroundColor = UIColor.clearColor;
    UILongPressGestureRecognizer *volGR = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(volumeGesture:)];
    volGR.minimumPressDuration = 0.0;
    volGR.allowableMovement = CGFLOAT_MAX;
    [self.volumeHit addGestureRecognizer:volGR];
    [self addSubview:self.volumeHit];

    self.volumeValue = PACCGetSystemVolume();

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:UIApplicationDidBecomeActiveNotification object:nil];

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        [weakSelf refresh];
    }];

    [self refresh];
}

- (void)dealloc {
    [self stopMirroring];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self startMirroring];
    else [self stopMirroring];
}

- (void)startMirroring {
    if (self.mirrorLink) return;
    self.mirrorLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(mirrorTick)];
    [self.mirrorLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)stopMirroring {
    [self.mirrorLink invalidate];
    self.mirrorLink = nil;
}

- (void)mirrorTick {
    BOOL notched = (CGRectGetHeight(UIScreen.mainScreen.bounds) >= 800.0);
    if (self.isAnimatingIn && !notched) return;

    UIView *sample = [self findSampleModuleView];
    if (sample) self.cachedSampleView = sample;
    else sample = self.cachedSampleView;
    if (!sample) return;

    CALayer *pres = (CALayer *)sample.layer.presentationLayer;
    if (!pres) return;

    CATransform3D pt = pres.transform;
    CGAffineTransform t = CGAffineTransformMake(pt.m11, pt.m12, pt.m21, pt.m22, pt.m41, pt.m42);

    CGAffineTransform cur = self.transform;
    if (fabs(t.tx - cur.tx) < 0.5 &&
        fabs(t.ty - cur.ty) < 0.5 &&
        fabs(t.a  - cur.a ) < 0.005 &&
        fabs(t.b  - cur.b ) < 0.005 &&
        fabs(t.c  - cur.c ) < 0.005 &&
        fabs(t.d  - cur.d ) < 0.005) {
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.transform = t;
    [CATransaction commit];
}

- (void)resetForPresentation {
    [self.layer removeAllAnimations];
    self.isAnimatingIn = NO;
    self.transform = CGAffineTransformIdentity;
    BOOL notched = (CGRectGetHeight(UIScreen.mainScreen.bounds) >= 800.0);
    self.alpha = notched ? 0.0 : 1.0;
    self.cachedSampleView = nil;
    if (self.window) [self startMirroring];
}

- (void)fadeIn {
    BOOL notched = (CGRectGetHeight(UIScreen.mainScreen.bounds) >= 800.0);
    if (notched) {
        [self.layer removeAllAnimations];
        [UIView animateWithDuration:0.30
                              delay:0.0
                            options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ self.alpha = 1.0; }
                         completion:nil];
        return;
    }
    self.isAnimatingIn = YES;
    [self.layer removeAllAnimations];
    self.alpha = 0.0;
    self.transform = CGAffineTransformMakeTranslation(0, 90);
    [UIView animateWithDuration:0.30 delay:0.0
         usingSpringWithDamping:0.85 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.alpha = 1.0;
        self.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        self.isAnimatingIn = NO;
    }];
}

- (void)fadeOut {
    [self.layer removeAllAnimations];
    [UIView animateWithDuration:0.30 delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = 0.0;
    } completion:nil];
}

- (void)setBackingVisible:(BOOL)visible {
}

- (void)slideOut {
    [self.layer removeAllAnimations];
    CGFloat screenH = CGRectGetHeight(UIScreen.mainScreen.bounds);
    [UIView animateWithDuration:0.30 delay:0.0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.transform = CGAffineTransformMakeTranslation(0, screenH * 0.5);
    } completion:^(BOOL finished) {
        self.alpha = 0.0;
        self.transform = CGAffineTransformIdentity;
    }];
}

- (void)slideOffScreen {
    self.isAnimatingIn = YES;
    [self.layer removeAllAnimations];

    CGFloat screenH = CGRectGetHeight(UIScreen.mainScreen.bounds);

    [UIView animateWithDuration:0.35
                          delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.transform = CGAffineTransformMakeTranslation(0, screenH);
        self.alpha = 0.0;
    } completion:^(BOOL finished) {
        self.isAnimatingIn = NO;
    }];
}

- (UIView *)findSampleModuleView {
    UIView *root = self;
    while (root && ![NSStringFromClass(root.class) isEqualToString:@"CCUIModuleCollectionView"]) {
        root = root.superview;
    }
    if (!root) return nil;

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (v != self &&
            [NSStringFromClass(v.class) isEqualToString:@"CCUIContentModuleContainerView"] &&
            !v.hidden && v.alpha > 0.01) {
            return v;
        }
        [queue addObjectsFromArray:v.subviews];
    }

    queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (v != self &&
            [NSStringFromClass(v.class) isEqualToString:@"CCUIContentModuleContainerView"]) {
            CALayer *pres = (CALayer *)v.layer.presentationLayer;
            if (pres && !CATransform3DIsIdentity(pres.transform)) {
                return v;
            }
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w < 1.0 || h < 1.0) return;

    self.blurView.layer.cornerRadius = self.layer.cornerRadius;
    self.backingView.frame = self.bounds;
    self.backingView.layer.cornerRadius = self.layer.cornerRadius;

    if (w > h * 1.25) {
        CGFloat lpad = h * 0.075;
        CGFloat art = h - lpad * 2.0;
        self.artworkContainer.frame = CGRectMake(lpad, lpad, art, art);
        self.artworkContainer.layer.cornerRadius = art * 0.06;
        self.artworkView.frame = self.artworkContainer.bounds;

        CGFloat rx = lpad + art + lpad;
        CGFloat rw = w - rx - lpad;
        CGFloat lTitleH = h * 0.075;
        CGFloat lArtistH = h * 0.06;
        CGFloat textW = rw - h * 0.14;
        self.titleLabel.frame = CGRectMake(rx, lpad, textW, lTitleH);
        self.titleLabel.font = [UIFont systemFontOfSize:h * 0.052 weight:UIFontWeightSemibold];
        self.artistLabel.frame = CGRectMake(rx, lpad + lTitleH, textW, lArtistH);
        self.artistLabel.font = [UIFont systemFontOfSize:h * 0.042 weight:UIFontWeightRegular];

        CGFloat lTrackH = h * 0.022;
        CGFloat seekY = h * 0.27;
        CGRect lSeek = CGRectMake(rx, seekY, rw, lTrackH);
        PACCPlace(self.progressTrack, lSeek);
        self.progressTrack.layer.cornerRadius = lTrackH * 0.5;
        PACCPlace(self.seekHit, CGRectInset(lSeek, -12.0, -18.0));
        CGFloat lPct = self.progressPct;
        if (lPct < 0.0) lPct = 0.0;
        if (lPct > 1.0) lPct = 1.0;
        self.progressFill.frame = CGRectMake(0, 0, rw * lPct, lTrackH);
        self.progressFill.layer.cornerRadius = lTrackH * 0.5;

        CGFloat lTimeH = h * 0.05;
        CGFloat timeY = seekY + lTrackH + h * 0.012;
        self.elapsedLabel.frame = CGRectMake(rx, timeY, rw * 0.3, lTimeH);
        self.remainingLabel.frame = CGRectMake(rx + rw - rw * 0.3, timeY, rw * 0.3, lTimeH);
        self.elapsedLabel.font = [UIFont systemFontOfSize:h * 0.037 weight:UIFontWeightMedium];
        self.remainingLabel.font = [UIFont systemFontOfSize:h * 0.037 weight:UIFontWeightMedium];

        CGFloat lPlay = h * 0.17;
        CGFloat lSide = h * 0.12;
        CGFloat lGap = h * 0.12;
        CGFloat lTotal = lSide * 2.0 + lPlay + lGap * 2.0;
        CGFloat lx = rx + (rw - lTotal) * 0.5;
        CGFloat ly = h * 0.505 - lPlay * 0.5;
        self.prevButton.frame = CGRectMake(lx, ly + (lPlay - lSide) * 0.5, lSide, lSide);
        self.playPauseButton.frame = CGRectMake(lx + lSide + lGap, ly, lPlay, lPlay);
        self.nextButton.frame = CGRectMake(lx + lSide + lGap + lPlay + lGap, ly + (lPlay - lSide) * 0.5, lSide, lSide);

        CGFloat lIcon = h * 0.05;
        CGFloat volCy = h * 0.76;
        self.decreaseVolumeIcon.frame = CGRectMake(rx, volCy - lIcon * 0.5, lIcon, lIcon);
        self.increaseVolumeIcon.frame = CGRectMake(rx + rw - lIcon, volCy - lIcon * 0.5, lIcon, lIcon);
        CGFloat vTrackX = rx + lIcon + h * 0.03;
        CGFloat vTrackW = rw - (lIcon + h * 0.03) * 2.0;
        CGRect lVol = CGRectMake(vTrackX, volCy - lTrackH * 0.5, vTrackW, lTrackH);
        PACCPlace(self.volumeTrack, lVol);
        self.volumeTrack.layer.cornerRadius = lTrackH * 0.5;
        PACCPlace(self.volumeHit, CGRectInset(lVol, -(lIcon + h * 0.03), -18.0));
        if (!self.volumeDragging) self.volumeValue = PACCGetSystemVolume();
        float lVolume = self.volumeValue;
        if (lVolume < 0.0) lVolume = 0.0;
        if (lVolume > 1.0) lVolume = 1.0;
        self.volumeFill.frame = CGRectMake(0, 0, vTrackW * lVolume, lTrackH);
        self.volumeFill.layer.cornerRadius = lTrackH * 0.5;
        UIImageSymbolConfiguration *lVolCfg = [UIImageSymbolConfiguration configurationWithPointSize:lIcon * 0.85 weight:UIImageSymbolWeightMedium];
        self.decreaseVolumeIcon.image = [UIImage systemImageNamed:@"speaker.wave.1.fill" withConfiguration:lVolCfg];
        self.increaseVolumeIcon.image = [UIImage systemImageNamed:@"speaker.wave.3.fill" withConfiguration:lVolCfg];

        CGFloat lPillH = h * 0.095;
        self.airplayLabel.font = [UIFont systemFontOfSize:h * 0.04 weight:UIFontWeightMedium];
        CGSize lFit = [self.airplayLabel sizeThatFits:CGSizeMake(rw, lPillH)];
        CGFloat lPillIcon = lPillH * 0.55;
        CGFloat lPillGap = h * 0.016;
        CGFloat lPillPad = lPillH * 0.36;
        CGFloat lPillW = lPillPad + lPillIcon + lPillGap + lFit.width + lPillPad;
        if (lPillW > rw) lPillW = rw;
        self.airplayPill.frame = CGRectMake(rx + (rw - lPillW) * 0.5, h * 0.88 - lPillH * 0.5, lPillW, lPillH);
        self.airplayPill.layer.cornerRadius = lPillH * 0.5;
        self.airplayIconView.frame = CGRectMake(lPillPad, (lPillH - lPillIcon) * 0.5, lPillIcon, lPillIcon);
        self.airplayLabel.frame = CGRectMake(lPillPad + lPillIcon + lPillGap, 0, lFit.width, lPillH);
        UIImageSymbolConfiguration *lAirCfg = [UIImageSymbolConfiguration configurationWithPointSize:lPillIcon * 0.95 weight:UIImageSymbolWeightSemibold];
        self.airplayIconView.image = [[UIImage systemImageNamed:@"airplayaudio"] imageByApplyingSymbolConfiguration:lAirCfg];

        UIImageSymbolConfiguration *lSideCfg = [UIImageSymbolConfiguration configurationWithPointSize:h * 0.075 weight:UIImageSymbolWeightSemibold];
        UIImageSymbolConfiguration *lPlayCfg = [UIImageSymbolConfiguration configurationWithPointSize:h * 0.105 weight:UIImageSymbolWeightSemibold];
        [self.prevButton setImage:[UIImage systemImageNamed:@"backward.fill" withConfiguration:lSideCfg] forState:UIControlStateNormal];
        [self.nextButton setImage:[UIImage systemImageNamed:@"forward.fill" withConfiguration:lSideCfg] forState:UIControlStateNormal];
        NSString *lSymbol = self.isPlaying ? @"pause.fill" : @"play.fill";
        [self.playPauseButton setImage:[UIImage systemImageNamed:lSymbol withConfiguration:lPlayCfg] forState:UIControlStateNormal];
        return;
    }

    CGFloat padding = w * 0.055;
    CGFloat contentW = w - padding * 2;

    CGFloat titleH = w * 0.070;
    CGFloat artistH = w * 0.050;
    CGFloat progressH = w * 0.012;
    CGFloat timeH = w * 0.040;
    CGFloat playSize = w * 0.155;
    CGFloat sideSize = w * 0.135;
    CGFloat airplayH = w * 0.085;

    CGFloat gapControlsVolume = w * 0.020;
    CGFloat volumeRowH = w * 0.055;
    CGFloat gapVolumeAirplay = w * 0.035;

    CGFloat gapArtTitle = w * 0.048;
    CGFloat gapTitleArtist = w * 0.004;
    CGFloat gapArtistProgress = w * 0.038;
    CGFloat gapProgressTime = w * 0.014;
    CGFloat gapTimeControls = w * 0.005;

    CGFloat nonArtH =
        padding + gapArtTitle + titleH + gapTitleArtist + artistH +
        gapArtistProgress + progressH + gapProgressTime + timeH +
        gapTimeControls + playSize + gapControlsVolume + volumeRowH +
        gapVolumeAirplay + airplayH + padding;

    CGFloat artSpace = h - nonArtH;
    CGFloat artSize = MIN(contentW, artSpace);
    if (artSize < w * 0.3) artSize = w * 0.3;

    CGFloat y = padding;
    CGFloat artX = (w - artSize) * 0.5;

    self.artworkContainer.frame = CGRectMake(artX, y, artSize, artSize);
    self.artworkContainer.layer.cornerRadius = artSize * 0.06;
    self.artworkView.frame = self.artworkContainer.bounds;
    y = CGRectGetMaxY(self.artworkContainer.frame) + gapArtTitle;

    self.titleLabel.frame = CGRectMake(padding, y, contentW, titleH);
    self.titleLabel.font = [UIFont systemFontOfSize:w * 0.055 weight:UIFontWeightBold];
    y += titleH + gapTitleArtist;

    self.artistLabel.frame = CGRectMake(padding, y, contentW, artistH);
    self.artistLabel.font = [UIFont systemFontOfSize:w * 0.038 weight:UIFontWeightRegular];
    y += artistH + gapArtistProgress;

    CGFloat progressTrackH = w * 0.022;
    CGRect seekRect = CGRectMake(padding, y, contentW, progressTrackH);
    PACCPlace(self.progressTrack, seekRect);
    self.progressTrack.layer.cornerRadius = progressTrackH * 0.5;
    PACCPlace(self.seekHit, CGRectInset(seekRect, -12.0, -18.0));

    CGFloat pct = self.progressPct;
    if (pct < 0.0) pct = 0.0;
    if (pct > 1.0) pct = 1.0;
    self.progressFill.frame = CGRectMake(0, 0, contentW * pct, progressTrackH);
    self.progressFill.layer.cornerRadius = progressTrackH * 0.5;
    y += progressH + gapProgressTime;

    self.elapsedLabel.frame = CGRectMake(padding, y, w * 0.28, timeH);
    self.remainingLabel.frame = CGRectMake(w - padding - w * 0.28, y, w * 0.28, timeH);
    self.elapsedLabel.font = [UIFont systemFontOfSize:w * 0.032 weight:UIFontWeightMedium];
    self.remainingLabel.font = [UIFont systemFontOfSize:w * 0.032 weight:UIFontWeightMedium];
    y += timeH + gapTimeControls;

    CGFloat controlsGap = w * 0.055;
    CGFloat totalW = sideSize * 2 + playSize + controlsGap * 2;
    CGFloat controlsX = (w - totalW) * 0.5;

    self.prevButton.frame = CGRectMake(controlsX, y + (playSize - sideSize) * 0.5, sideSize, sideSize);
    self.playPauseButton.frame = CGRectMake(controlsX + sideSize + controlsGap, y, playSize, playSize);
    self.nextButton.frame = CGRectMake(controlsX + sideSize + controlsGap + playSize + controlsGap, y + (playSize - sideSize) * 0.5, sideSize, sideSize);
    y += playSize + gapControlsVolume;

    CGFloat volIconSize = w * 0.085;
    CGFloat volIconGap = w * 0.035;
    CGFloat volumePadding = w * 0.075;
    self.decreaseVolumeIcon.frame = CGRectMake(volumePadding,
                                               y + (volumeRowH - volIconSize) * 0.5,
                                               volIconSize, volIconSize);
    self.increaseVolumeIcon.frame = CGRectMake(w - volumePadding - volIconSize,
                                               y + (volumeRowH - volIconSize) * 0.5,
                                               volIconSize, volIconSize);

    CGFloat trackX = volumePadding + volIconSize + volIconGap;
    CGFloat trackW = w - volumePadding * 2 - (volIconSize + volIconGap) * 2;
    CGFloat trackH = w * 0.022;
    CGFloat trackY = y + (volumeRowH - trackH) * 0.5;
    CGRect volRect = CGRectMake(trackX, trackY, trackW, trackH);
    PACCPlace(self.volumeTrack, volRect);
    self.volumeTrack.layer.cornerRadius = trackH * 0.5;
    PACCPlace(self.volumeHit, CGRectInset(volRect, -(volIconSize + volIconGap), -18.0));

    if (!self.volumeDragging) self.volumeValue = PACCGetSystemVolume();
    float currentVolume = self.volumeValue;
    if (currentVolume < 0.0) currentVolume = 0.0;
    if (currentVolume > 1.0) currentVolume = 1.0;
    CGFloat fillW = trackW * currentVolume;
    self.volumeFill.frame = CGRectMake(0, 0, fillW, trackH);
    self.volumeFill.layer.cornerRadius = trackH * 0.5;

    UIImageSymbolConfiguration *volConfig = [UIImageSymbolConfiguration configurationWithPointSize:volIconSize * 0.85 weight:UIImageSymbolWeightMedium];
    self.decreaseVolumeIcon.image = [UIImage systemImageNamed:@"speaker.wave.1.fill" withConfiguration:volConfig];
    self.increaseVolumeIcon.image = [UIImage systemImageNamed:@"speaker.wave.3.fill" withConfiguration:volConfig];

    y += volumeRowH + gapVolumeAirplay;

    UIFont *airplayFont = [UIFont systemFontOfSize:w * 0.034 weight:UIFontWeightMedium];
    self.airplayLabel.font = airplayFont;
    CGSize labelFit = [self.airplayLabel sizeThatFits:CGSizeMake(contentW, airplayH)];
    CGFloat iconSize = airplayH * 0.55;
    CGFloat iconGap = w * 0.014;
    CGFloat hPad = airplayH * 0.36;
    CGFloat pillW = hPad + iconSize + iconGap + labelFit.width + hPad;
    if (pillW > contentW) pillW = contentW;
    CGFloat pillX = (w - pillW) * 0.5;

    self.airplayPill.frame = CGRectMake(pillX, y, pillW, airplayH);
    self.airplayPill.layer.cornerRadius = airplayH * 0.5;

    self.airplayIconView.frame = CGRectMake(hPad, (airplayH - iconSize) * 0.5, iconSize, iconSize);
    self.airplayLabel.frame = CGRectMake(hPad + iconSize + iconGap, 0, labelFit.width, airplayH);

    UIImageSymbolConfiguration *airplayConfig = [UIImageSymbolConfiguration configurationWithPointSize:iconSize * 0.95 weight:UIImageSymbolWeightSemibold];
    self.airplayIconView.image = [[UIImage systemImageNamed:@"airplayaudio"] imageByApplyingSymbolConfiguration:airplayConfig];

    UIImageSymbolConfiguration *sideConfig = [UIImageSymbolConfiguration configurationWithPointSize:w * 0.068 weight:UIImageSymbolWeightSemibold];
    UIImageSymbolConfiguration *playConfig = [UIImageSymbolConfiguration configurationWithPointSize:w * 0.098 weight:UIImageSymbolWeightSemibold];
    [self.prevButton setImage:[UIImage systemImageNamed:@"backward.fill" withConfiguration:sideConfig] forState:UIControlStateNormal];
    [self.nextButton setImage:[UIImage systemImageNamed:@"forward.fill" withConfiguration:sideConfig] forState:UIControlStateNormal];
    NSString *symbol = self.isPlaying ? @"pause.fill" : @"play.fill";
    [self.playPauseButton setImage:[UIImage systemImageNamed:symbol withConfiguration:playConfig] forState:UIControlStateNormal];
}

- (void)refresh {
    InitMediaRemote();
    if (!MRMediaRemoteGetNowPlayingInfo) return;

    __weak typeof(self) weakSelf = self;
    @try {
        MRMediaRemoteGetNowPlayingInfo(dispatch_get_main_queue(), ^(CFDictionaryRef info) {
            @try {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;

                if (!info) {
                    strongSelf.titleLabel.text = @"Not Playing";
                    strongSelf.artistLabel.text = @"";
                    strongSelf.progressPct = 0.0;
                    strongSelf.elapsedLabel.text = @"–:––";
                    strongSelf.remainingLabel.text = @"––:––";
                    strongSelf.isPlaying = NO;
                    strongSelf.durationSec = 0.0;
                    strongSelf.artworkView.contentMode = UIViewContentModeCenter;
                    strongSelf.artworkView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.3];
                    strongSelf.artworkView.image = [UIImage systemImageNamed:@"music.note"
                        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:60
                                                                                       weight:UIImageSymbolWeightRegular]];
                    [strongSelf setNeedsLayout];
                    return;
                }

                NSDictionary *dict = (__bridge NSDictionary *)info;
                if (![dict isKindOfClass:NSDictionary.class]) return;

                id titleObj    = dict[@"kMRMediaRemoteNowPlayingInfoTitle"];
                id artistObj   = dict[@"kMRMediaRemoteNowPlayingInfoArtist"];
                id artworkObj  = dict[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                id elapsedObj  = dict[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
                id durationObj = dict[@"kMRMediaRemoteNowPlayingInfoDuration"];
                id rateObj     = dict[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                id stampObj    = dict[@"kMRMediaRemoteNowPlayingInfoTimestamp"];

                NSString *title  = [titleObj  isKindOfClass:NSString.class] ? titleObj  : nil;
                NSString *artist = [artistObj isKindOfClass:NSString.class] ? artistObj : nil;
                NSData  *artwork = [artworkObj isKindOfClass:NSData.class]  ? artworkObj : nil;
                double elapsed   = [elapsedObj  respondsToSelector:@selector(doubleValue)] ? [elapsedObj  doubleValue] : 0.0;
                double duration  = [durationObj respondsToSelector:@selector(doubleValue)] ? [durationObj doubleValue] : 0.0;
                double rate      = [rateObj     respondsToSelector:@selector(doubleValue)] ? [rateObj     doubleValue] : 0.0;

                strongSelf.titleLabel.text  = title.length  ? title  : @"Not Playing";
                strongSelf.artistLabel.text = artist.length ? artist : @"";
                strongSelf.isPlaying = rate > 0.0;
                strongSelf.durationSec = duration;

                if (rate > 0.0 && duration > 0 && [stampObj isKindOfClass:NSDate.class]) {
                    elapsed += [[NSDate date] timeIntervalSinceDate:(NSDate *)stampObj] * rate;
                    if (elapsed > duration) elapsed = duration;
                }

                BOOL holdProgress = strongSelf.seeking || CACurrentMediaTime() < strongSelf.seekHoldUntil;
                if (holdProgress) {
                } else if (elapsed > 0 && duration > 0) {
                    strongSelf.progressPct = elapsed / duration;
                    strongSelf.elapsedLabel.text   = [NSString stringWithFormat:@"%d:%02d", (int)elapsed / 60, (int)elapsed % 60];
                    double remaining = duration - elapsed;
                    strongSelf.remainingLabel.text = [NSString stringWithFormat:@"-%d:%02d", (int)remaining / 60, (int)remaining % 60];
                } else {
                    strongSelf.progressPct = 0.0;
                    strongSelf.elapsedLabel.text   = @"–:––";
                    strongSelf.remainingLabel.text = @"––:––";
                }

                if (artwork) {
                    UIImage *img = [UIImage imageWithData:artwork];
                    if (img) {
                        strongSelf.artworkView.contentMode = UIViewContentModeScaleAspectFill;
                        strongSelf.artworkView.tintColor = nil;
                        strongSelf.artworkView.image = img;
                    }
                } else {
                    strongSelf.artworkView.contentMode = UIViewContentModeCenter;
                    strongSelf.artworkView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.3];
                    strongSelf.artworkView.image = [UIImage systemImageNamed:@"music.note"
                        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:60
                                                                                       weight:UIImageSymbolWeightRegular]];
                }

                [strongSelf setNeedsLayout];
            } @catch (NSException *e) {
                NSLog(@"[PACCMedia] refresh block exception: %@", e.reason);
            }
        });
    } @catch (NSException *e) {
        NSLog(@"[PACCMedia] refresh call exception: %@", e.reason);
    }
}

- (void)lockAncestorGestures {
    if (self.lockedGestures) return;
    self.lockedGestures = [NSMutableArray array];
    UIView *walk = self.superview;
    while (walk) {
        for (UIGestureRecognizer *gr in walk.gestureRecognizers) {
            if (!gr.enabled) continue;
            if ([gr isKindOfClass:UIPanGestureRecognizer.class] || [gr isKindOfClass:UISwipeGestureRecognizer.class]) {
                gr.enabled = NO;
                [self.lockedGestures addObject:gr];
            }
        }
        walk = walk.superview;
    }
}

- (void)unlockAncestorGestures {
    for (UIGestureRecognizer *gr in self.lockedGestures) gr.enabled = YES;
    self.lockedGestures = nil;
}

- (void)setTrackGrown:(BOOL)grown track:(UIView *)track {
    [UIView animateWithDuration:0.45 delay:0.0 usingSpringWithDamping:0.5 initialSpringVelocity:0.9
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        track.transform = grown ? CGAffineTransformMakeScale(1.0, 2.1) : CGAffineTransformIdentity;
    } completion:nil];
}

- (void)showSeekPct:(CGFloat)pct {
    pct = MAX(0.0, MIN(1.0, pct));
    self.progressPct = pct;
    CGFloat w = CGRectGetWidth(self.progressTrack.bounds);
    CGFloat h = CGRectGetHeight(self.progressTrack.bounds);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.progressFill.frame = CGRectMake(0, 0, w * pct, h);
    [CATransaction commit];
    double elapsed = pct * self.durationSec;
    if (self.durationSec <= 0.0) {
        self.elapsedLabel.text = @"–:––";
        self.remainingLabel.text = @"––:––";
        return;
    }
    self.elapsedLabel.text = PACCTimeString(elapsed, NO);
    self.remainingLabel.text = PACCTimeString(self.durationSec - elapsed, YES);
}

- (void)seekGesture:(UILongPressGestureRecognizer *)g {
    if (self.durationSec <= 0.0) return;
    CGFloat w = CGRectGetWidth(self.progressTrack.bounds);
    if (w < 1.0) return;
    CGFloat pct = [g locationInView:self.progressTrack].x / w;
    pct = MAX(0.0, MIN(1.0, pct));

    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            self.seeking = YES;
            [self lockAncestorGestures];
            if (gHapticsEnabled) Haptic();
            [self setTrackGrown:YES track:self.progressTrack];
            [self showSeekPct:pct];
            break;
        case UIGestureRecognizerStateChanged:
            [self showSeekPct:pct];
            break;
        case UIGestureRecognizerStateEnded: {
            [self showSeekPct:pct];
            self.seeking = NO;
            [self unlockAncestorGestures];
            self.seekHoldUntil = CACurrentMediaTime() + 1.2;
            [self setTrackGrown:NO track:self.progressTrack];
            InitMediaRemote();
            if (MRMediaRemoteSendCommand) {
                MRMediaRemoteSendCommand(24, @{ @"kMRMediaRemoteOptionPlaybackPosition": @(pct * self.durationSec) });
            }
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            self.seeking = NO;
            [self unlockAncestorGestures];
            [self setTrackGrown:NO track:self.progressTrack];
            break;
        default: break;
    }
}

- (void)volumeGesture:(UILongPressGestureRecognizer *)g {
    CGFloat w = CGRectGetWidth(self.volumeTrack.bounds);
    if (w < 1.0) return;
    CGFloat v = [g locationInView:self.volumeTrack].x / w;
    v = MAX(0.0, MIN(1.0, v));

    switch (g.state) {
        case UIGestureRecognizerStateBegan:
            self.volumeDragging = YES;
            [self lockAncestorGestures];
            if (gHapticsEnabled) Haptic();
            [self setTrackGrown:YES track:self.volumeTrack];
            [self applyVolume:v];
            break;
        case UIGestureRecognizerStateChanged:
            [self applyVolume:v];
            break;
        case UIGestureRecognizerStateEnded:
            [self applyVolume:v];
            self.volumeDragging = NO;
            [self unlockAncestorGestures];
            [self setTrackGrown:NO track:self.volumeTrack];
            break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            self.volumeDragging = NO;
            [self unlockAncestorGestures];
            [self setTrackGrown:NO track:self.volumeTrack];
            break;
        default: break;
    }
}

- (void)applyVolume:(CGFloat)v {
    self.volumeValue = (float)v;
    CGFloat w = CGRectGetWidth(self.volumeTrack.bounds);
    CGFloat h = CGRectGetHeight(self.volumeTrack.bounds);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.volumeFill.frame = CGRectMake(0, 0, w * v, h);
    [CATransaction commit];
    PACCSetSystemVolume((float)v);
}

- (void)prevTapped {
    InitMediaRemote();
    if (MRMediaRemoteSendCommand) MRMediaRemoteSendCommand(5, nil);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

- (void)nextTapped {
    InitMediaRemote();
    if (MRMediaRemoteSendCommand) MRMediaRemoteSendCommand(4, nil);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}

- (void)playPauseTapped {
    InitMediaRemote();
    if (MRMediaRemoteSendCommand) MRMediaRemoteSendCommand(2, nil);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [weakSelf refresh]; });
}
@end