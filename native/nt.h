// Shared by the parts of the macOS bridge. Everything here runs on the main thread.
#pragma once
#import <AppKit/AppKit.h>

/// Queues an event for Blood; see `event` in main.blood for the names. Safe from any thread.
void push_event(NSString *event);
NSString *json_text(id object);
/// Path of a file inside the app; next to the sources when run from a build.
NSString *resource_path(NSString *name);

/// The screen the notch lives on, and the panel that hangs from it.
NSScreen *notch_screen(void);
NSPanel *notch_panel(void);

/// Keeps `image` as RGBA for `nt_picture`, `side` pixels square. `fill` crops it, otherwise it fits.
void keep_picture(uint64_t number, CGImageRef image, size_t side, BOOL fill);
/// The same picture as plain bytes, for keeping on disk.
NSData *picture_bytes(uint64_t number);
void keep_picture_bytes(uint64_t number, NSData *bytes);

void media_run(BOOL on);
/// Sends "toggle", "next", "previous" or "seek <seconds>" to the player. NO when nobody listens.
BOOL media_command(NSString *line);

void sound_run(BOOL keys, BOOL devices);
/// Takes the volume and brightness keys as soon as Accessibility allows it.
void sound_retry(void);
void sound_set_volume(double volume);
void sound_set_output(uint32_t device);

void day_run(BOOL events, BOOL reminders);
void day_ask(BOOL reminders);
void day_done(NSString *identifier);

void shelf_run(BOOL on);
void shelf_thumb(uint64_t number, NSString *path);
void shelf_forget(uint64_t number);
void shelf_carry(uint64_t number, NSString *path);
void shelf_airdrop(NSArray<NSString *> *paths);
/// Whether a file from the shelf is being dragged out.
BOOL shelf_carrying(void);

/// Shows the camera in `frame` (screen coordinates), or stops it when `frame` is empty.
void mirror_show(NSRect frame);
