#import "Header.h"
#import <objc/runtime.h>
#import <version.h>

static __weak AVPictureInPictureController *ActivePiP;
static __weak UIView *ActiveCaptionView;
static __weak UIView *PiPVideoView;
static int PiPCaptionMode; // 0 unknown, 1 sample buffer, 2 other
static BOOL RenderScheduled;
static BOOL PiPSessionActive;

@interface YouPiPCaptionOverlay : UIView
@property (nonatomic, strong) UIImageView *imageView;
@end

@implementation YouPiPCaptionOverlay

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;
        _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        // The whole snapshot stays in the video rect. Aspect fit avoids the
        // vertical squeeze without cropping later cues out of view.
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.backgroundColor = [UIColor clearColor];
        _imageView.opaque = NO;
        [self addSubview:_imageView];
    }
    return self;
}

@end

static YouPiPCaptionOverlay *CaptionOverlay;

@interface NSObject (YouPiPCaptions)
- (UIViewController *)pictureInPictureViewController;
@end

@interface UIView (YouPiPCaptions)
- (UIView *)sbdlHostView;
@end

@interface UIViewController (YouPiPCaptions)
- (UIView *)pictureInPicturePlayerLayerView;
@end

@interface YTCaptionViewController : UIViewController
- (UIView *)captionView;
@end

extern BOOL TweakEnabled();
extern BOOL YouPiPCaptionsEnabled();

static BOOL YouPiPViewIsPiPVideo(UIView *view) {
    if (!view) return NO;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"SampleBufferDisplayLayer"]) return YES;
    if ([name isEqualToString:@"AVPictureInPicturePlayerLayerView"]) return YES;
    if ([view respondsToSelector:@selector(sbdlHostView)]) return YES;
    @try {
        id layer = [view valueForKey:@"sourceLayer"];
        if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) return YES;
    } @catch (id ex) {}
    @try {
        return [view valueForKey:@"simplePlayerLayerView"] != nil;
    } @catch (id ex) {
        return NO;
    }
}

static UIView *YouPiPFindPiPVideoView(UIView *view) {
    if (YouPiPViewIsPiPVideo(view)) return view;
    for (UIView *subview in view.subviews) {
        UIView *found = YouPiPFindPiPVideoView(subview);
        if (found) return found;
    }
    return nil;
}

static void YouPiPEnumerateWindows(void (^block)(UIWindow *window)) {
    if (IS_IOS_OR_NEWER(iOS_13_0)) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows)
                block(window);
        }
#pragma clang diagnostic pop
        return;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIWindow *window in [UIApplication sharedApplication].windows)
        block(window);
#pragma clang diagnostic pop
}

static UIView *YouPiPPiPVideoView(AVPictureInPictureController *pip) {
    id adapter = nil;
    @try {
        adapter = [pip valueForKey:@"_platformAdapter"];
    } @catch (id ex) {}
    if (!adapter) {
        @try {
            adapter = [pip valueForKey:@"platformAdapter"];
        } @catch (id ex) {}
    }

    UIViewController *pipViewController = nil;
    if ([adapter respondsToSelector:@selector(pictureInPictureViewController)])
        pipViewController = [adapter pictureInPictureViewController];
    if (!pipViewController && adapter) {
        @try {
            pipViewController = [adapter valueForKey:@"pictureInPictureViewController"];
        } @catch (id ex) {}
    }

    UIView *layerView = nil;
    if ([pipViewController respondsToSelector:@selector(pictureInPicturePlayerLayerView)])
        layerView = [pipViewController pictureInPicturePlayerLayerView];
    if (YouPiPViewIsPiPVideo(layerView)) return layerView;
    if (pipViewController.view) {
        UIView *found = YouPiPFindPiPVideoView(pipViewController.view);
        if (found) return found;
    }

    __block UIView *found = nil;
    YouPiPEnumerateWindows(^(UIWindow *window) {
        if (!found) found = YouPiPFindPiPVideoView(window);
    });
    return found;
}

static BOOL YouPiPIsSampleBufferContent(AVPictureInPictureController *pip) {
    id source = nil;
    @try {
        source = [pip valueForKey:@"contentSource"];
    } @catch (id ex) {}
    if (!source) return NO;
    @try {
        return [source valueForKey:@"sampleBufferDisplayLayer"] != nil;
    } @catch (id ex) {
        return NO;
    }
}

static UIView *YouPiPVideoHost(UIView *pipView) {
    if ([pipView respondsToSelector:@selector(sbdlHostView)]) {
        UIView *host = [pipView sbdlHostView];
        if ([host isKindOfClass:[UIView class]]) return host;
    }
    @try {
        UIView *host = [pipView valueForKey:@"sbdlHostView"];
        if ([host isKindOfClass:[UIView class]]) return host;
    } @catch (id ex) {}
    @try {
        UIView *host = [pipView valueForKey:@"simplePlayerLayerView"];
        if ([host isKindOfClass:[UIView class]]) return host;
    } @catch (id ex) {}
    return nil;
}

static CGRect YouPiPVideoRect(UIView *pipView) {
    UIView *host = YouPiPVideoHost(pipView);
    if (host && !CGRectIsEmpty(host.bounds))
        return [host convertRect:host.bounds toView:pipView];
    return pipView.bounds;
}

static void YouPiPRenderCaptions(void) {
    if (!CaptionOverlay) return;
    UIView *captionView = ActiveCaptionView;
    if (!captionView || captionView.hidden || captionView.alpha <= 0.01 || captionView.bounds.size.width <= 0 || captionView.bounds.size.height <= 0) {
        CaptionOverlay.imageView.image = nil;
        return;
    }

    CGSize size = captionView.bounds.size;
    CGFloat screenScale = UIScreen.mainScreen.scale;
    CGFloat renderScale = screenScale;
    if (size.width * screenScale > 1200)
        renderScale = 1200 / size.width;
    UIGraphicsBeginImageContextWithOptions(size, NO, renderScale);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (context)
        [captionView.layer renderInContext:context];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    CaptionOverlay.imageView.image = image;
}

static void YouPiPInstallOverlay(UIView *videoView) {
    if (!videoView) return;
    PiPVideoView = videoView;
    if (!CaptionOverlay)
        CaptionOverlay = [[YouPiPCaptionOverlay alloc] initWithFrame:CGRectZero];
    if (CaptionOverlay.superview != videoView)
        [videoView addSubview:CaptionOverlay];
    CaptionOverlay.frame = YouPiPVideoRect(videoView);
    [videoView bringSubviewToFront:CaptionOverlay];
}

static void YouPiPDetachCaptions(void) {
    [CaptionOverlay removeFromSuperview];
    CaptionOverlay.imageView.image = nil;
    PiPVideoView = nil;
}

static void YouPiPResolveMode(AVPictureInPictureController *pip) {
    if (PiPCaptionMode != 0) return;
    if (YouPiPIsSampleBufferContent(pip) || YouPiPPiPVideoView(pip))
        PiPCaptionMode = 1;
}

static void YouPiPAttachCaptions(AVPictureInPictureController *pip) {
    if (!pip) return;
    YouPiPResolveMode(pip);
    if (PiPCaptionMode != 1) return;
    UIView *videoView = PiPVideoView;
    if (!videoView)
        videoView = YouPiPPiPVideoView(pip);
    YouPiPInstallOverlay(videoView);
}

static void YouPiPScheduleRender(void) {
    if (RenderScheduled || !ActivePiP) return;
    RenderScheduled = YES;
    AVPictureInPictureController *pip = ActivePiP;
    dispatch_async(dispatch_get_main_queue(), ^{
        RenderScheduled = NO;
        if (!PiPSessionActive || ActivePiP != pip) return;
        if (!YouPiPCaptionsEnabled()) {
            YouPiPDetachCaptions();
            return;
        }
        YouPiPAttachCaptions(pip);
        if (PiPCaptionMode == 1)
            YouPiPRenderCaptions();
    });
}

static void YouPiPCaptionControllerDidUpdate(id controller) {
    if ([controller respondsToSelector:@selector(captionView)])
        ActiveCaptionView = [controller captionView];
    if (!PiPSessionActive) return;
    YouPiPScheduleRender();
}

static void YouPiPPiPDidStart(AVPictureInPictureController *pip) {
    ActivePiP = pip;
    PiPSessionActive = YES;
    YouPiPScheduleRender();
}

static void YouPiPPiPDidStop(void) {
    PiPSessionActive = NO;
    PiPCaptionMode = 0;
    ActivePiP = nil;
    YouPiPDetachCaptions();
}

%hook YTCaptionViewController

- (void)setCurrentMediaTime:(double)time {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

- (void)setCaptionsHidden:(BOOL)hidden {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

- (void)clearCaptions {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

%end

%hook YTFormat3CaptionViewController

- (void)setCurrentMediaTime:(double)time {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

- (void)updateWithMediaTime:(double)time {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

- (void)setCaptionsHidden:(BOOL)hidden {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

- (void)clearCaptions {
    %orig;
    YouPiPCaptionControllerDidUpdate(self);
}

%end

%hook AVPictureInPictureController

- (void)startPictureInPicture {
    %orig;
    ActivePiP = self;
    PiPSessionActive = YES;
    YouPiPScheduleRender();
}

%end

%hook MLPIPController

- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    %orig;
    YouPiPPiPDidStart(pictureInPictureController);
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    %orig;
    YouPiPPiPDidStop();
}

%end

%hook MLPIPControllerImpl

- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    %orig;
    YouPiPPiPDidStart(pictureInPictureController);
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    %orig;
    YouPiPPiPDidStop();
}

%end

%group PlayerLayerCaption

%hook AVPictureInPicturePlayerLayerView

- (void)layoutSubviews {
    %orig;
    if (!PiPSessionActive) return;
    if (!YouPiPCaptionsEnabled()) {
        YouPiPDetachCaptions();
        return;
    }
    // The sample-buffer subclass lays itself out and hosts a different video view.
    if ([NSStringFromClass(object_getClass(self)) containsString:@"SampleBufferDisplayLayer"]) return;
    PiPCaptionMode = 1;
    YouPiPInstallOverlay((UIView *)self);
}

%end

%end

%group SBDLCaption

%hook AVPictureInPictureSampleBufferDisplayLayerView

- (void)layoutSubviews {
    %orig;
    if (!PiPSessionActive) return;
    if (!YouPiPCaptionsEnabled()) {
        YouPiPDetachCaptions();
        return;
    }
    PiPCaptionMode = 1;
    YouPiPInstallOverlay((UIView *)self);
}

%end

%end

%ctor {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        EnabledKey: @YES,
        CaptionsKey: @YES,
    }];
    if (!TweakEnabled()) return;
    %init;
    if (objc_getClass("AVPictureInPicturePlayerLayerView"))
        %init(PlayerLayerCaption);
    if (objc_getClass("AVPictureInPictureSampleBufferDisplayLayerView"))
        %init(SBDLCaption);
}
