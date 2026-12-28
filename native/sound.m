// Volume, brightness and audio devices. The keys are taken before the system sees them, so its own
// panel stays away and the level shows in the notch.

#import "nt.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/hidsystem/ev_keymap.h>
#include <dlfcn.h>

static const AudioObjectPropertySelector VOLUME = kAudioHardwareServiceDeviceProperty_VirtualMainVolume;

static BOOL g_keys, g_devices, g_listening;
static AudioDeviceID g_output;
static NSString *g_sound_last;
static CFMachPortRef g_tap;
static AudioObjectPropertyListenerBlock g_changed;

static AudioObjectPropertyAddress global(AudioObjectPropertySelector s) { return (AudioObjectPropertyAddress){ s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain }; }
static AudioObjectPropertyAddress playing(AudioObjectPropertySelector s) { return (AudioObjectPropertyAddress){ s, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain }; }

static BOOL read_value(AudioObjectID o, AudioObjectPropertyAddress a, void *out, UInt32 size) {
    return AudioObjectHasProperty(o, &a) && AudioObjectGetPropertyData(o, &a, 0, NULL, &size, out) == noErr;
}

static BOOL settable(AudioObjectID o, AudioObjectPropertyAddress a) {
    Boolean yes = false;
    return AudioObjectHasProperty(o, &a) && AudioObjectIsPropertySettable(o, &a, &yes) == noErr && yes;
}

static AudioDeviceID current_output(void) {
    AudioDeviceID d = kAudioObjectUnknown;
    read_value(kAudioObjectSystemObject, global(kAudioHardwarePropertyDefaultOutputDevice), &d, sizeof d);
    return d;
}

static double volume_of(AudioDeviceID d) { Float32 v = 0; read_value(d, playing(VOLUME), &v, sizeof v); return v; }
static BOOL muted(AudioDeviceID d) { UInt32 m = 0; read_value(d, playing(kAudioDevicePropertyMute), &m, sizeof m); return m != 0; }

static void set_muted(AudioDeviceID d, BOOL on) {
    AudioObjectPropertyAddress a = playing(kAudioDevicePropertyMute);
    UInt32 m = on ? 1 : 0;
    if (settable(d, a)) AudioObjectSetPropertyData(d, &a, 0, NULL, sizeof m, &m);
}

static void set_volume(AudioDeviceID d, double to) {
    AudioObjectPropertyAddress a = playing(VOLUME);
    Float32 v = (Float32)MIN(1, MAX(0, to));
    AudioObjectSetPropertyData(d, &a, 0, NULL, sizeof v, &v);
}

static NSString *name_of(AudioDeviceID d) {
    CFStringRef name = NULL;
    return read_value(d, global(kAudioObjectPropertyName), &name, sizeof name) && name ? CFBridgingRelease(name) : @"";
}

static NSString *kind_of(AudioDeviceID d) {
    UInt32 t = 0;
    read_value(d, global(kAudioDevicePropertyTransportType), &t, sizeof t);
    switch (t) {
        case kAudioDeviceTransportTypeBuiltIn: return @"builtin";
        case kAudioDeviceTransportTypeBluetooth:
        case kAudioDeviceTransportTypeBluetoothLE: return @"bluetooth";
        case kAudioDeviceTransportTypeAirPlay: return @"airplay";
        case kAudioDeviceTransportTypeHDMI:
        case kAudioDeviceTransportTypeDisplayPort: return @"display";
        default: return @"other";
    }
}

static NSDictionary *describe(AudioDeviceID d) { return @{ @"id" : @(d), @"name" : name_of(d), @"kind" : kind_of(d), @"current" : @(d == g_output) }; }

static NSArray *outputs(void) {
    AudioObjectPropertyAddress a = global(kAudioHardwarePropertyDevices);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr || size == 0) return @[];
    NSMutableData *ids = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids.mutableBytes) != noErr) return @[];
    NSMutableArray *out = [NSMutableArray array];
    const AudioDeviceID *d = ids.bytes;
    for (UInt32 i = 0; i < size / sizeof *d; i++) {
        UInt32 can = 0;
        read_value(d[i], playing(kAudioDevicePropertyDeviceCanBeDefaultDevice), &can, sizeof can);
        if (!can) continue;
        // The one in use comes first.
        [out insertObject:describe(d[i]) atIndex:d[i] == g_output ? 0 : out.count];
    }
    return out;
}

static void send_sound(void) {
    NSString *j = json_text(@{ @"volume" : @(volume_of(g_output)), @"muted" : @(muted(g_output)), @"outputs" : outputs() });
    if ([j isEqual:g_sound_last]) return;
    g_sound_last = j;
    push_event([@"sound:" stringByAppendingString:j]);
}

static void listen_to(AudioDeviceID d, BOOL on) {
    const AudioObjectPropertySelector what[] = { VOLUME, kAudioDevicePropertyMute };
    for (int i = 0; i < 2; i++) {
        AudioObjectPropertyAddress a = playing(what[i]);
        if (!AudioObjectHasProperty(d, &a)) continue;
        if (on) AudioObjectAddPropertyListenerBlock(d, &a, dispatch_get_main_queue(), g_changed);
        else AudioObjectRemovePropertyListenerBlock(d, &a, dispatch_get_main_queue(), g_changed);
    }
}

static void output_changed(void) {
    AudioDeviceID now = current_output();
    if (now != g_output) {
        AudioDeviceID was = g_output;
        if (was) listen_to(was, NO);
        g_output = now;
        if (now) listen_to(now, YES);
        if (was && now && g_devices) push_event([@"device:" stringByAppendingString:json_text(describe(now))]);
    }
    send_sound();
}

void sound_set_volume(double volume) {
    if (muted(g_output)) set_muted(g_output, NO);
    set_volume(g_output, volume);
}

void sound_set_output(uint32_t device) {
    AudioObjectPropertyAddress a = global(kAudioHardwarePropertyDefaultOutputDevice);
    AudioDeviceID d = device;
    AudioObjectSetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, sizeof d, &d);
}

// ---------------------------------------------------------------- keys

static int (*get_brightness)(CGDirectDisplayID, float *);
static int (*put_brightness)(CGDirectDisplayID, float);
static bool (*can_brighten)(CGDirectDisplayID);

/// The display whose brightness the keys change: the one under the pointer, else the built-in one.
static CGDirectDisplayID bright_display(void) {
    if (!get_brightness || !put_brightness || !can_brighten) return kCGNullDirectDisplay;
    CGDirectDisplayID under = [notch_screen().deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    if (under && can_brighten(under)) return under;
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    CGGetOnlineDisplayList(16, ids, &n);
    for (uint32_t i = 0; i < n; i++) if (CGDisplayIsBuiltin(ids[i]) && can_brighten(ids[i])) return ids[i];
    return kCGNullDirectDisplay;
}

static void show_level(NSString *kind, double value, BOOL off) {
    push_event([@"level:" stringByAppendingString:json_text(@{ @"kind" : kind, @"value" : @(value), @"muted" : @(off) })]);
}

/// The soft tick some people keep on for volume changes.
static void tick(void) {
    static NSSound *sound;
    id wanted = [NSUserDefaults.standardUserDefaults persistentDomainForName:NSGlobalDomain][@"com.apple.sound.beep.feedback"];
    if (![wanted boolValue]) return;
    if (!sound) sound = [[NSSound alloc] initWithContentsOfFile:@"/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff" byReference:YES];
    [sound stop];
    [sound play];
}

/// One press away from `now`, on whole steps, so repeated presses land on the system's own marks.
static double stepped(double now, double step, BOOL up) { return MIN(1, MAX(0, round(now / step) * step + (up ? step : -step))); }

/// Handles one press. NO leaves it to the system.
static BOOL press(int key, double step) {
    if (key == NX_KEYTYPE_BRIGHTNESS_UP || key == NX_KEYTYPE_BRIGHTNESS_DOWN) {
        CGDirectDisplayID display = bright_display();
        float now = 0;
        if (!display || get_brightness(display, &now) != 0) return NO;
        float to = (float)stepped(now, step, key == NX_KEYTYPE_BRIGHTNESS_UP);
        if (put_brightness(display, to) != 0) return NO;
        show_level(@"brightness", to, NO);
        return YES;
    }
    // A display or an amplifier may keep its volume to itself.
    if (!settable(g_output, playing(VOLUME))) return NO;
    double now = volume_of(g_output);
    BOOL off = muted(g_output);
    if (key == NX_KEYTYPE_MUTE) {
        off = !off;
        set_muted(g_output, off);
    } else {
        now = stepped(now, step, key == NX_KEYTYPE_SOUND_UP);
        // Nothing left to hear counts as muted, as it does for the system.
        off = now <= 0;
        set_muted(g_output, off);
        set_volume(g_output, now);
    }
    show_level(@"volume", now, off);
    return YES;
}

static CGEventRef on_media_key(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    (void)proxy; (void)ctx;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) { CGEventTapEnable(g_tap, true); return event; }
    if (!g_keys || type != (CGEventType)NSEventTypeSystemDefined) return event;
    NSEvent *e = [NSEvent eventWithCGEvent:event];
    if (e.subtype != 8) return event;
    int key = (int)((e.data1 & 0xffff0000) >> 16);
    BOOL down = ((e.data1 & 0xff00) >> 8) == 0xa;
    if (key != NX_KEYTYPE_SOUND_UP && key != NX_KEYTYPE_SOUND_DOWN && key != NX_KEYTYPE_MUTE && key != NX_KEYTYPE_BRIGHTNESS_UP && key != NX_KEYTYPE_BRIGHTNESS_DOWN) return event;
    NSEventModifierFlags m = e.modifierFlags;
    // Option alone opens System Settings, as everywhere; with Shift it makes the steps finer.
    if ((m & NSEventModifierFlagOption) && !(m & NSEventModifierFlagShift)) return event;
    static BOOL took[128];
    if (!down) {
        if (key == NX_KEYTYPE_SOUND_UP || key == NX_KEYTYPE_SOUND_DOWN) { if (took[key]) tick(); }
        return took[key] ? NULL : event;
    }
    took[key] = press(key, (m & NSEventModifierFlagOption) ? 1.0 / 64 : 1.0 / 16);
    return took[key] ? NULL : event;
}

void sound_retry(void) {
    if (!g_keys || g_tap || !AXIsProcessTrusted()) return;
    g_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, CGEventMaskBit(NSEventTypeSystemDefined), on_media_key, NULL);
    if (!g_tap) return;
    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(NULL, g_tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopCommonModes);
    CFRelease(src);
}

void sound_run(BOOL keys, BOOL devices) {
    g_keys = keys;
    g_devices = devices;
    if (keys && !get_brightness) {
        void *ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
        if (ds) {
            get_brightness = dlsym(ds, "DisplayServicesGetBrightness");
            put_brightness = dlsym(ds, "DisplayServicesSetBrightness");
            can_brighten = dlsym(ds, "DisplayServicesCanChangeBrightness");
        }
    }
    if (g_tap) CGEventTapEnable(g_tap, keys);
    sound_retry();
    if (g_listening) return;
    g_listening = YES;
    g_changed = ^(UInt32 n, const AudioObjectPropertyAddress *a) { (void)n; (void)a; send_sound(); };
    const AudioObjectPropertySelector what[] = { kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices };
    for (int i = 0; i < 2; i++) {
        AudioObjectPropertyAddress a = global(what[i]);
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), ^(UInt32 n, const AudioObjectPropertyAddress *x) { (void)n; (void)x; output_changed(); });
    }
    output_changed();
}
