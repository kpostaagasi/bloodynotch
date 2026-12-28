// The camera, shown over its box in the panel only while that box is on screen.

#import "nt.h"
#import <AVFoundation/AVFoundation.h>

static NSPanel *g_glass;
static AVCaptureSession *g_session;
static BOOL g_showing;

static dispatch_queue_t camera_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("bloodynotch.camera", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static void start(NSRect frame) {
    AVCaptureDevice *camera = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    AVCaptureDeviceInput *input = camera ? [AVCaptureDeviceInput deviceInputWithDevice:camera error:nil] : nil;
    if (!input) { push_event(@"nocamera"); return; }
    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    if ([session canSetSessionPreset:AVCaptureSessionPresetMedium]) session.sessionPreset = AVCaptureSessionPresetMedium;
    if ([session canAddInput:input]) [session addInput:input];
    g_session = session;

    NSPanel *p = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.ignoresMouseEvents = YES;
    p.hidesOnDeactivate = NO;
    p.releasedWhenClosed = NO;
    p.level = NSStatusWindowLevel + 3;
    p.collectionBehavior = notch_panel().collectionBehavior;
    AVCaptureVideoPreviewLayer *picture = [AVCaptureVideoPreviewLayer layerWithSession:session];
    picture.videoGravity = AVLayerVideoGravityResizeAspectFill;
    picture.cornerRadius = 14;
    picture.cornerCurve = kCACornerCurveContinuous;
    picture.masksToBounds = YES;
    if (picture.connection.supportsVideoMirroring) {
        picture.connection.automaticallyAdjustsVideoMirroring = NO;
        picture.connection.videoMirrored = YES;
    }
    p.contentView.layer = picture;
    p.contentView.wantsLayer = YES;
    p.alphaValue = 0;
    g_glass = p;
    dispatch_async(camera_queue(), ^{
        [session startRunning];
        // By now the panel has grown to its full size as well.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (g_glass != p) return;
            [p orderFrontRegardless];
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.25; p.animator.alphaValue = 1; }];
        });
    });
}

void mirror_show(NSRect frame) {
    g_showing = frame.size.width > 0;
    if (!g_showing) {
        AVCaptureSession *session = g_session;
        g_session = nil;
        [g_glass orderOut:nil];
        g_glass = nil;
        if (session) dispatch_async(camera_queue(), ^{ [session stopRunning]; });
        return;
    }
    if (g_session) return;
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusAuthorized) { start(frame); return; }
    if (status != AVAuthorizationStatusNotDetermined) { push_event(@"nocamera"); return; }
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!granted) push_event(@"nocamera");
            else if (g_showing && !g_session) start(frame);
        });
    }];
}
