// The line you write in, and the ear that writes for you. The field is one of macOS, laid over the notch:
// it takes the keyboard while the app in front stays in front. Speech is turned into text on this Mac.

#import "nt.h"
#import <AVFoundation/AVFoundation.h>
#import <Carbon/Carbon.h>
#import <Speech/Speech.h>

/// A panel without a title bar that may have the keyboard.
@interface NTLine : NSPanel
@end
@implementation NTLine
- (BOOL)canBecomeKeyWindow { return YES; }
@end

/// Text with a hint while there is none.
@interface NTWords : NSTextView
@property (nonatomic, copy) NSString *hint;
@end
@implementation NTWords
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (self.string.length || !self.hint.length) return;
    NSPoint at = NSMakePoint(self.textContainerInset.width + self.textContainer.lineFragmentPadding, self.textContainerInset.height);
    [self.hint drawAtPoint:at withAttributes:@{ NSFontAttributeName : self.font, NSForegroundColorAttributeName : [NSColor colorWithSRGBRed:0.95 green:0.94 blue:0.9 alpha:0.44] }];
}
- (void)didChangeText { [super didChangeText]; self.needsDisplay = YES; }
@end

@interface NTField : NSObject <NSTextViewDelegate, NSWindowDelegate>
@property (nonatomic, strong) NTLine *panel;
@property (nonatomic, strong) NTWords *words;
@property (nonatomic, assign) BOOL shown;
@end

static NTField *g_field;

@implementation NTField
- (instancetype)init {
    if (!(self = [super init])) return nil;
    _panel = [[NTLine alloc] initWithContentRect:NSMakeRect(0, 0, 100, 40) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = NO;
    _panel.hidesOnDeactivate = NO;
    _panel.releasedWhenClosed = NO;
    _panel.title = @"BloodyNotch field";
    _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    _panel.delegate = self;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:_panel.contentView.bounds];
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = NO;
    _words = [[NTWords alloc] initWithFrame:scroll.bounds];
    _words.autoresizingMask = NSViewWidthSizable;
    _words.drawsBackground = NO;
    _words.richText = NO;
    _words.importsGraphics = NO;
    _words.allowsUndo = YES;
    _words.font = [NSFont systemFontOfSize:14];
    _words.textColor = [NSColor colorWithSRGBRed:0.953 green:0.937 blue:0.902 alpha:1];
    _words.insertionPointColor = [NSColor colorWithSRGBRed:1 green:0.26 blue:0.33 alpha:1];
    _words.textContainerInset = NSMakeSize(0, 2);
    _words.textContainer.lineFragmentPadding = 0;
    _words.delegate = self;
    [_words setAccessibilityLabel:@"Message to the agent"];
    scroll.documentView = _words;
    [_panel.contentView addSubview:scroll];
    return self;
}

- (void)textDidChange:(NSNotification *)n { (void)n; push_event([@"draft:" stringByAppendingString:self.words.string.length > 8000 ? [self.words.string substringToIndex:8000] : self.words.string]); }

- (BOOL)textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (command == @selector(insertNewline:)) {
        // Shift or Option makes a new line, as in every chat.
        if (NSApp.currentEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagOption)) { [view insertNewlineIgnoringFieldEditor:self]; return YES; }
        push_event(@"say");
        return YES;
    }
    if (command == @selector(cancelOperation:)) { push_event(@"hush"); return YES; }
    if (command == @selector(insertTab:)) { push_event(@"tab"); return YES; }
    return NO;
}

/// Somebody went on working elsewhere.
- (void)windowDidResignKey:(NSNotification *)n { (void)n; if (self.shown) push_event(@"unfield"); }
@end

/// Puts the field into `frame` (screen coordinates) and gives it the keyboard, or takes it away when
/// `frame` is empty.
void field_show(NSRect frame, NSString *hint) {
    if (NSIsEmptyRect(frame)) {
        if (!g_field.shown) return;
        g_field.shown = NO;
        [g_field.panel orderOut:nil];
        return;
    }
    if (!g_field) g_field = [[NTField alloc] init];
    NTField *f = g_field;
    f.words.hint = hint;
    f.words.needsDisplay = YES;
    f.panel.level = notch_panel().level + 1;
    if (f.shown) { [f.panel setFrame:frame display:YES]; return; }
    f.shown = YES;
    [f.panel setFrame:frame display:YES];
    // The notch opens first, then the words have a place.
    f.panel.alphaValue = 0;
    [f.panel makeKeyAndOrderFront:nil];
    [f.panel makeFirstResponder:f.words];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 110 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (!f.shown) return;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.16; f.panel.animator.alphaValue = 1; }];
    });
}

void field_set(NSString *text) {
    if (!g_field) return;
    g_field.words.string = text;
    [g_field.words setSelectedRange:NSMakeRange(text.length, 0)];
    [g_field.words scrollRangeToVisible:NSMakeRange(text.length, 0)];
    g_field.words.needsDisplay = YES;
}

// ---------------------------------------------------------------- the ear

static AVAudioEngine *g_engine;
static SFSpeechAudioBufferRecognitionRequest *g_request;
static SFSpeechRecognitionTask *g_task;
static unsigned g_turn;
static BOOL g_wants;

/// The language of the keyboard in use: people speak what they type.
static NSString *keyboard_language(void) {
    TISInputSourceRef source = TISCopyCurrentKeyboardInputSource();
    NSArray *spoken = source ? (__bridge NSArray *)TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) : nil;
    NSString *first = spoken.count ? [spoken[0] copy] : @"";
    if (source) CFRelease(source);
    return first;
}

/// The languages this Mac can turn into text by itself, among those its user speaks. That of the
/// keyboard comes first.
NSArray<NSString *> *ear_languages(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *l in [@[ keyboard_language() ] arrayByAddingObjectsFromArray:NSLocale.preferredLanguages]) {
        if (!l.length) continue;
        NSString *plain = [l componentsSeparatedByString:@"-"][0];
        NSString *kept = nil;
        // "en-TR" is English as spoken in Turkey, which nobody has a model for.
        for (NSString *name in @[ l, plain ]) {
            SFSpeechRecognizer *r = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:name]];
            if (r.supportsOnDeviceRecognition) { kept = r.locale.localeIdentifier; break; }
        }
        BOOL known = NO;
        for (NSString *o in out) if ([[o substringToIndex:MIN(2u, o.length)] isEqual:[kept substringToIndex:MIN(2u, kept.length)]]) known = YES;
        if (kept && !known && out.count < 6) [out addObject:kept];
    }
    return out;
}

static void ear_stop(void) {
    if (g_engine.running) { [g_engine.inputNode removeTapOnBus:0]; [g_engine stop]; }
    g_engine = nil;
    [g_request endAudio];
}

static void ear_start(NSString *language) {
    SFSpeechRecognizer *r = [[SFSpeechRecognizer alloc] initWithLocale:[NSLocale localeWithLocaleIdentifier:language]];
    AVAudioEngine *engine = [[AVAudioEngine alloc] init];
    AVAudioFormat *format = [engine.inputNode outputFormatForBus:0];
    if (!r.supportsOnDeviceRecognition || !r.available || format.sampleRate <= 0 || format.channelCount == 0) { push_event(@"ear:no"); return; }
    [g_task cancel];
    unsigned turn = ++g_turn;
    g_request = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    g_request.requiresOnDeviceRecognition = YES;
    g_request.shouldReportPartialResults = YES;
    g_request.addsPunctuation = YES;
    SFSpeechAudioBufferRecognitionRequest *request = g_request;
    [engine.inputNode installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *b, AVAudioTime *t) { (void)t; [request appendAudioPCMBuffer:b]; }];
    NSError *e = nil;
    if (![engine startAndReturnError:&e]) { [engine.inputNode removeTapOnBus:0]; push_event(@"ear:no"); return; }
    g_engine = engine;
    push_event(@"ear:on");
    g_task = [r recognitionTaskWithRequest:request resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (turn != g_turn) return;
            if (result) push_event([@"heard:" stringByAppendingString:result.bestTranscription.formattedString]);
            if (error || result.isFinal) { ear_stop(); g_task = nil; g_request = nil; push_event(@"ear:off"); }
        });
    }];
}

/// Listens in `language` until `ear_close`. Sends `ear:on`, `heard:` with everything so far, `ear:off`,
/// and `ear:no` when it is not allowed or not possible.
void ear_open(NSString *language) {
    g_wants = YES;
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (status != SFSpeechRecognizerAuthorizationStatusAuthorized || !granted) push_event(@"ear:no");
                else if (g_wants) ear_start(language);
                else push_event(@"ear:off");      // let go before macOS had finished asking
            });
        }];
    }];
}

void ear_close(void) {
    g_wants = NO;
    if (!g_engine) return;
    ear_stop();
    // The last words need a moment. A recognizer that never answers does not hold up the message.
    unsigned turn = g_turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (turn != g_turn || !g_task) return;
        g_turn++;
        [g_task cancel];
        g_task = nil;
        g_request = nil;
        push_event(@"ear:off");
    });
}
