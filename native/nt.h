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
/// Answers `tasks:` with the open reminders, asking for access first when nobody has yet.
void day_tasks(void);
/// Sends `paid:<id>` once one of these reminders is ticked off, on whichever device.
void day_ransom(NSArray<NSString *> *identifiers);

void shelf_run(BOOL on);
void shelf_thumb(uint64_t number, NSString *path);
void shelf_forget(uint64_t number);
void shelf_carry(uint64_t number, NSString *path);
void shelf_airdrop(NSArray<NSString *> *paths);

/// Shows the camera in `frame` (screen coordinates), or stops it when `frame` is empty.
void mirror_show(NSRect frame);

/// Agents, programs that show another screen, and bundle ids of agent apps: three lists, "a,b|c,d|e".
void pulse_names(NSString *lists);
/// Reports what goes on in the terminals as `pulse:`.
void pulse_run(BOOL on);
/// Terminals and apps to report on even when no agent lives there.
void pulse_watch(NSArray<NSString *> *idents);
NSDictionary *pulse_behind(pid_t pid);
/// Opens a terminal on a session of Herdr Core, such as "oracle/t7".
void pulse_attach(NSString *address);

/// Sends `lidhere:<degrees>` at the start, `lid:<degrees>` while the lid moves and
/// `lidstill:<degrees>` once it has stopped.
void lid_run(BOOL on);

/// Sends `drain:` with the apps that use the most energy.
void drain_run(BOOL on);
/// Asks an app to quit; it may still want to save something first.
void drain_stake(pid_t pid);
/// Sends `heat:<0 to 3>` whenever the Mac's idea of its own temperature changes.
void heat_watch(void);
void find_floors(NSArray<NSNumber *> *question);
void flat_tone(void);

/// Starts looking for new versions, once a day if `daily`. Does nothing in a build without a feed.
/// Sends `update:` with "ready", "checking", "latest", "found <version>", "loading <percent>",
/// "installing" or "failed".
void update_run(BOOL daily);
void update_look(BOOL take);
