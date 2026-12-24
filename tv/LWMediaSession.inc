// SPDX-License-Identifier: GPL-2.0-or-later
// Dispatch MPRIS2 on AppKit's thread for Lumen Watch. No second source of player state.
#include <gio/gio.h>
#define LW_MPRIS_ROOT_IFACE "org.mpris.MediaPlayer2"
#define LW_MPRIS_PLAYER_IFACE LW_MPRIS_ROOT_IFACE ".Player"
#define LW_MPRIS_PATH "/org/mpris/MediaPlayer2"
#define LW_SNI_WATCHER_NAME "org.kde.StatusNotifierWatcher"
#define LW_SNI_WATCHER_PATH "/StatusNotifierWatcher"
#define LW_SNI_ITEM_IFACE "org.kde.StatusNotifierItem"
#define LW_SNI_ITEM_PATH "/StatusNotifierItem"
#define LW_DBUSMENU_IFACE "com.canonical.dbusmenu"
#define LW_DBUSMENU_PATH "/StatusNotifierMenu"

@interface LWWatchController (LWTraySupport)
- (void)stopBackgroundWork:(id)sender;
@end

typedef struct {
    GDBusConnection *connection;
    GDBusNodeInfo *info;
    GDBusNodeInfo *sniInfo;
    guint root, player, owner;
    guint sniObj, menuObj, watcherWatch;
    BOOL watcherAvailable;
    BOOL lastTrayActive;
    BOOL lastTrayRecording;
    LWPlayerState lastTrayState;
    NSString *lastTrayTitle;
    guint32 menuRevision;
    LWPlayerState previousState;
    NSUInteger previousGeneration;
    double previousMovieDuration;
    BOOL previousSeekable;
    NSString *previousProgramId;
} LWMediaSession;

static void LWDrawChannelBadgeArt(NSRect rect, LWChannel *channel, CGFloat radius);

static NSString *LWSessionTrackPath(LWWatchController *c) {
    return [NSString stringWithFormat:@"/org/mpris/MediaPlayer2/track/w%lu",
        (unsigned long)c->loadGeneration];
}

static NSString *LWSessionArtworkURI(LWChannel *channel) {
    static NSString *lastChannelKey = nil;
    static NSString *cachedURI = nil;
    if (!channel) return nil;
    NSString *key = [NSString stringWithFormat:@"%@|%lu|%@",
        [channel channelId] ?: @"",
        (unsigned long)[channel badgePaletteIndex],
        [channel monogram] ?: @""];
    if (![key isEqualToString:lastChannelKey]) {
        [lastChannelKey release];
        lastChannelKey = [key copy];
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(128.0, 128.0)];
        [image lockFocus];
        LWDrawChannelBadgeArt(NSMakeRect(0.0, 0.0, 128.0, 128.0), channel, 24.0);
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithFocusedViewRect:NSMakeRect(0.0, 0.0, 128.0, 128.0)];
        [image unlockFocus];
        [image release];
        NSData *png = [rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
        [rep release];
        [cachedURI release];
        cachedURI = png
            ? [[@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]] copy]
            : nil;
    }
    return cachedURI;
}

static GVariant *LWSessionProperty(GDBusConnection *bus, const gchar *sender, const gchar *path,
                                   const gchar *interface, const gchar *name, GError **error, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)error;
    LWWatchController *c = (LWWatchController *)data;
    LWStreamEngine *engine = c->engine;
    LWChannel *ch = [c playingChannel];
    LWRecording *rec = ch ? nil : [c playingRecording];

    if (!strcmp(name, "Identity")) return g_variant_new_string("Watch");
    if (!strcmp(name, "CanRaise")) return g_variant_new_boolean(TRUE);
    if (!strcmp(name, "CanControl")) return g_variant_new_boolean(TRUE);
    if (!strcmp(name, "PlaybackStatus")) {
        const char *status = [engine isPlaying] ? "Playing" : ([engine isPaused] ? "Paused" : "Stopped");
        return g_variant_new_string(status);
    }
    if (!strcmp(name, "Position")) {
        return g_variant_new_int64((gint64)(MAX(0.0, [engine positionSeconds]) * G_USEC_PER_SEC));
    }
    if (!strcmp(name, "CanSeek")) {
        return g_variant_new_boolean([engine isSeekable]);
    }
    if (!strcmp(name, "Metadata")) {
        GVariantBuilder meta;
        g_variant_builder_init(&meta, G_VARIANT_TYPE_VARDICT);
        if (ch) {
            g_variant_builder_add(&meta, "{sv}", "mpris:trackid",
                g_variant_new_object_path([LWSessionTrackPath(c) UTF8String]));
            NSString *art = LWSessionArtworkURI(ch);
            if ([art length]) {
                g_variant_builder_add(&meta, "{sv}", "mpris:artUrl",
                    g_variant_new_string([art UTF8String]));
            }
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            LWProgram *prog = [c->library currentProgramForChannel:ch at:now];
            NSString *title = ([prog title] && [[prog title] length])
                ? [prog title]
                : ([ch name] ?: @"Live TV");
            NSString *artist = ([prog title] && [[prog title] length])
                ? ([ch name] ?: @"Watch")
                : (([ch groupTitle] && [[ch groupTitle] length]) ? [ch groupTitle] : ([ch name] ?: @"Watch"));
            g_variant_builder_add(&meta, "{sv}", "xesam:title", g_variant_new_string([title UTF8String]));
            const char *artists[] = { [artist UTF8String], NULL };
            g_variant_builder_add(&meta, "{sv}", "xesam:artist", g_variant_new_strv(artists, -1));
        } else if (rec) {
            g_variant_builder_add(&meta, "{sv}", "mpris:trackid",
                g_variant_new_object_path([LWSessionTrackPath(c) UTF8String]));
            double lenSec = [engine durationSeconds] > 0.0 ? [engine durationSeconds] : [rec durationSeconds];
            if (lenSec > 0.0) {
                g_variant_builder_add(&meta, "{sv}", "mpris:length",
                    g_variant_new_int64((gint64)(lenSec * G_USEC_PER_SEC)));
            }
            NSString *title = ([rec programTitle] && [[rec programTitle] length])
                ? [rec programTitle]
                : ([rec channelName] ?: @"Recording");
            NSString *artist = ([rec channelName] && [[rec channelName] length])
                ? [rec channelName]
                : @"Watch";
            g_variant_builder_add(&meta, "{sv}", "xesam:title", g_variant_new_string([title UTF8String]));
            const char *artists[] = { [artist UTF8String], NULL };
            g_variant_builder_add(&meta, "{sv}", "xesam:artist", g_variant_new_strv(artists, -1));
        } else if ([c playingMovieName]) {
            g_variant_builder_add(&meta, "{sv}", "mpris:trackid",
                g_variant_new_object_path([LWSessionTrackPath(c) UTF8String]));
            g_variant_builder_add(&meta, "{sv}", "xesam:title",
                g_variant_new_string([[c playingMovieName] UTF8String]));
            if ([engine durationSeconds] > 0.0) {
                g_variant_builder_add(&meta, "{sv}", "mpris:length",
                    g_variant_new_int64((gint64)([engine durationSeconds] * G_USEC_PER_SEC)));
            }
        }
        return g_variant_builder_end(&meta);
    }
    if (!strcmp(name, "CanGoNext")) return g_variant_new_boolean([c canGoNextChannel]);
    if (!strcmp(name, "CanGoPrevious")) return g_variant_new_boolean([c canGoPreviousChannel]);
    if (!strcmp(name, "CanPause")) return g_variant_new_boolean(ch != nil || rec != nil || [c playingMovieName] != nil);
    if (!strcmp(name, "CanPlay")) return g_variant_new_boolean([c canTogglePlayback]);
    return g_variant_new_boolean(FALSE);
}

static void LWSessionMethod(GDBusConnection *bus, const gchar *sender, const gchar *path,
                            const gchar *interface, const gchar *name, GVariant *params,
                            GDBusMethodInvocation *call, gpointer data) {
    (void)sender; (void)path; (void)interface;
    LWWatchController *c = (LWWatchController *)data;
    if (!strcmp(name, "Raise")) {
        [c raisePlayer:nil];
    } else if (!strcmp(name, "SetPosition") || !strcmp(name, "Seek")) {
        const gchar *key = NULL;
        gint64 usec = 0;
        if (!strcmp(name, "Seek")) g_variant_get(params, "(x)", &usec);
        else g_variant_get(params, "(&ox)", &key, &usec);
        double position = (double)usec / G_USEC_PER_SEC;
        if (!key) position = MAX(0.0, position + [c->engine positionSeconds]);
        if ([c->engine isSeekable] &&
            (!key || !strcmp(key, [LWSessionTrackPath(c) UTF8String])) &&
            position >= 0.0 &&
            ([c->engine durationSeconds] <= 0.0 || position < [c->engine durationSeconds]) &&
            [c seekMovieOrStreamToSeconds:position]) {
            g_dbus_connection_emit_signal(bus, NULL, LW_MPRIS_PATH, LW_MPRIS_PLAYER_IFACE,
                "Seeked", g_variant_new("(x)", (gint64)(position * G_USEC_PER_SEC)), NULL);
        }
    } else if (!strcmp(name, "Next")) {
        [c nextChannel:nil];
    } else if (!strcmp(name, "Previous")) {
        [c previousChannel:nil];
    } else if (!strcmp(name, "Stop")) {
        [c stopPlayback:nil];
    } else if (!strcmp(name, "Pause")) {
        if ([c->engine isPlaying] || [c isPlaybackConnecting]) [c togglePlayPause:nil];
    } else if (!strcmp(name, "Play")) {
        if (![c->engine isPlaying] && ![c isPlaybackConnecting]) [c togglePlayPause:nil];
    } else if (!strcmp(name, "PlayPause")) {
        [c togglePlayPause:nil];
    }
    g_dbus_method_invocation_return_value(call, NULL);
}

static void LWPublishMediaSession(LWMediaSession *session, LWWatchController *c) {
    if (!session) return;
    LWStreamEngine *engine = c->engine;
    LWChannel *ch = [c playingChannel];
    LWProgram *prog = ch ? [c->library currentProgramForChannel:ch at:[[NSDate date] timeIntervalSince1970]] : nil;
    NSString *progId = [prog programId] ?: [prog title];

    BOOL stateChanged = (session->previousState != [engine state]);
    BOOL trackChanged = (session->previousGeneration != c->loadGeneration) ||
        (progId != session->previousProgramId && ![progId isEqualToString:session->previousProgramId]);
    double movieDuration = [c playingMovieName] ? [engine durationSeconds] : 0.0;
    BOOL seekable = [engine isSeekable];
    if (!stateChanged && !trackChanged && movieDuration == session->previousMovieDuration &&
        seekable == session->previousSeekable) return;

    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    const char *names[] = {
        "PlaybackStatus", "Metadata", "CanGoNext", "CanGoPrevious", "CanPlay", "CanPause", "CanSeek", NULL
    };
    for (int i = stateChanged ? 0 : 1; names[i]; i++) {
        g_variant_builder_add(&props, "{sv}", names[i],
            LWSessionProperty(NULL, NULL, NULL, NULL, names[i], NULL, c));
    }
    session->previousState = [engine state];
    session->previousGeneration = c->loadGeneration;
    session->previousMovieDuration = movieDuration;
    session->previousSeekable = seekable;
    [session->previousProgramId release];
    session->previousProgramId = [progId copy];

    g_dbus_connection_emit_signal(session->connection, NULL, LW_MPRIS_PATH,
        "org.freedesktop.DBus.Properties", "PropertiesChanged",
        g_variant_new("(sa{sv}as)", LW_MPRIS_PLAYER_IFACE, &props, NULL), NULL);
}

// ---- Background StatusNotifierItem + DBusMenu Tray Integration ----

static BOOL LWTrayShouldBeActive(LWWatchController *c) {
    if (!c) return NO;
    BOOL mainVisible = (c->mainWindow != nil && [c->mainWindow isVisible]);
    BOOL pipVisible = (c->pipWindow != nil && [c->pipWindow isVisible]);
    if (mainVisible || pipVisible || [c isMovieWindowVisible]) return NO;
    return ([c->engine isPlaying] || [c->engine isPaused] ||
            [c isPlaybackConnecting] || [c->recorder isRecording]);
}

static NSString *LWTrayStatusHeadline(LWWatchController *c) {
    LWChannel *ch = [c playingChannel];
    LWRecording *activeRec = [c->recorder activeRecording];
    LWRecording *vodRec = ch ? nil : [c playingRecording];
    NSString *subject = [[ch name] length] ? [ch name]
        : ([[vodRec programTitle] length] ? [vodRec programTitle]
        : ([[activeRec channelName] length] ? [activeRec channelName] : ([c playingMovieName] ?: @"Watch")));
    if ([c->recorder isRecording]) {
        return [NSString stringWithFormat:@"Recording: %@", subject];
    }
    if ([c->engine isPlaying]) {
        return [NSString stringWithFormat:@"Playing: %@", subject];
    }
    if ([c isPlaybackConnecting]) {
        return [NSString stringWithFormat:@"Connecting: %@", subject];
    }
    if ([c->engine isPaused]) {
        return [NSString stringWithFormat:@"Paused: %@", subject];
    }
    return @"Watch";
}

static GVariant *LWTrayIconPixmapVariant(BOOL recording, LWPlayerState st) {
    const int W = 36, H = 36;
    guint8 argb[36 * 36 * 4];
    memset(argb, 0, sizeof(argb));

    #define LW_PUT_PX(px, py, a, r, g, b) do { \
        if ((px) >= 0 && (px) < W && (py) >= 0 && (py) < H) { \
            size_t _off = ((size_t)(py) * W + (size_t)(px)) * 4; \
            argb[_off + 0] = (guint8)(a); \
            argb[_off + 1] = (guint8)(r); \
            argb[_off + 2] = (guint8)(g); \
            argb[_off + 3] = (guint8)(b); \
        } \
    } while (0)

    // Crisp symbolic white TV frame (x=4..31, y=6..25, thickness 3)
    for (int y = 6; y <= 25; y++) {
        for (int x = 4; x <= 31; x++) {
            if ((x == 4 || x == 31) && (y == 6 || y == 25)) continue;
            BOOL border = (y <= 8 || y >= 23 || x <= 6 || x >= 29);
            if (border) LW_PUT_PX(x, y, 245, 255, 255, 255);
        }
    }
    // Stand stem & base
    for (int y = 26; y <= 28; y++) {
        for (int x = 16; x <= 19; x++) LW_PUT_PX(x, y, 235, 255, 255, 255);
    }
    for (int y = 29; y <= 31; y++) {
        for (int x = 11; x <= 24; x++) LW_PUT_PX(x, y, 245, 255, 255, 255);
    }

    // Center emblem inside TV screen
    if (recording) {
        for (int y = 11; y <= 20; y++) {
            for (int x = 13; x <= 22; x++) {
                double dx = (x - 17.5), dy = (y - 15.5);
                if (dx * dx + dy * dy <= 20.0) {
                    LW_PUT_PX(x, y, 255, 239, 68, 68);
                }
            }
        }
    } else if (st == LWPlayerPaused) {
        for (int y = 12; y <= 19; y++) {
            for (int x = 14; x <= 16; x++) LW_PUT_PX(x, y, 245, 255, 255, 255);
            for (int x = 19; x <= 21; x++) LW_PUT_PX(x, y, 245, 255, 255, 255);
        }
    } else {
        // Play triangle
        for (int y = 11; y <= 20; y++) {
            int half = 5 - abs(y - 15);
            if (half < 0) continue;
            for (int x = 15; x <= 15 + half + 2; x++) {
                LW_PUT_PX(x, y, 250, 255, 255, 255);
            }
        }
        // Live green badge at upper-right corner
        for (int y = 3; y <= 11; y++) {
            for (int x = 25; x <= 33; x++) {
                double dx = (x - 29.0), dy = (y - 7.0);
                double d2 = dx * dx + dy * dy;
                if (d2 <= 12.5) {
                    LW_PUT_PX(x, y, 255, 34, 197, 94);
                } else if (d2 <= 19.0) {
                    LW_PUT_PX(x, y, 220, 17, 28, 64);
                }
            }
        }
    }
    #undef LW_PUT_PX

    GVariantBuilder arr;
    g_variant_builder_init(&arr, G_VARIANT_TYPE("a(iiay)"));
    GVariant *bytes = g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, argb, sizeof(argb), sizeof(guint8));
    g_variant_builder_add(&arr, "(ii@ay)", W, H, bytes);
    return g_variant_builder_end(&arr);
}

static GVariant *LWSNIProperty(GDBusConnection *bus, const gchar *sender, const gchar *path,
                               const gchar *interface, const gchar *name, GError **error, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)error;
    LWWatchController *c = (LWWatchController *)data;
    BOOL active = LWTrayShouldBeActive(c);
    NSString *headline = LWTrayStatusHeadline(c);
    NSString *fullTitle = [NSString stringWithFormat:@"Watch — %@", headline];

    if (!strcmp(name, "Category")) return g_variant_new_string("ApplicationStatus");
    if (!strcmp(name, "Id")) return g_variant_new_string("lumen-watch");
    if (!strcmp(name, "Title")) return g_variant_new_string([fullTitle UTF8String]);
    if (!strcmp(name, "Status")) return g_variant_new_string(active ? "Active" : "Passive");
    if (!strcmp(name, "WindowId")) return g_variant_new_uint32(0);
    if (!strcmp(name, "IconName")) return g_variant_new_string("");
    if (!strcmp(name, "OverlayIconName")) return g_variant_new_string("");
    if (!strcmp(name, "AttentionIconName")) return g_variant_new_string("");
    if (!strcmp(name, "AttentionMovieName")) return g_variant_new_string("");
    if (!strcmp(name, "ItemIsMenu")) return g_variant_new_boolean(FALSE);
    if (!strcmp(name, "Menu")) return g_variant_new_object_path(LW_DBUSMENU_PATH);
    if (!strcmp(name, "IconPixmap") || !strcmp(name, "AttentionIconPixmap")) {
        return LWTrayIconPixmapVariant([c->recorder isRecording], [c->engine state]);
    }
    if (!strcmp(name, "OverlayIconPixmap")) {
        return g_variant_new_array(G_VARIANT_TYPE("(iiay)"), NULL, 0);
    }
    if (!strcmp(name, "ToolTip")) {
        GVariant *emptyPix = g_variant_new_array(G_VARIANT_TYPE("(iiay)"), NULL, 0);
        return g_variant_new("(s@a(iiay)ss)", "", emptyPix, [fullTitle UTF8String], "Click to reopen Watch");
    }
    return NULL;
}

static void LWSNIMethod(GDBusConnection *bus, const gchar *sender, const gchar *path,
                        const gchar *interface, const gchar *name, GVariant *params,
                        GDBusMethodInvocation *call, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface;
    LWWatchController *c = (LWWatchController *)data;
    if (!strcmp(name, "Activate") || !strcmp(name, "ContextMenu")) {
        [c raisePlayer:nil];
    } else if (!strcmp(name, "SecondaryActivate")) {
        [c togglePlayPause:nil];
    } else if (!strcmp(name, "Scroll")) {
        gint delta = 0;
        const gchar *orient = NULL;
        g_variant_get(params, "(i&s)", &delta, &orient);
        if (delta > 0) [c volumeUp:nil];
        else if (delta < 0) [c volumeDown:nil];
    }
    g_dbus_method_invocation_return_value(call, NULL);
}

static GVariant *LWBuildTrayMenuProps(LWWatchController *c, gint itemId) {
    GVariantBuilder d;
    g_variant_builder_init(&d, G_VARIANT_TYPE_VARDICT);
    if (itemId == 0) {
        g_variant_builder_add(&d, "{sv}", "children-display", g_variant_new_string("submenu"));
        return g_variant_builder_end(&d);
    }
    switch (itemId) {
        case 1:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string([LWTrayStatusHeadline(c) UTF8String]));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean(FALSE));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        case 2:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string("Open Watch"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean(TRUE));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        case 3: {
            BOOL playingOrConn = ([c->engine isPlaying] || [c isPlaybackConnecting]);
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string(playingOrConn ? "Pause Stream" : "Resume Stream"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean([c canTogglePlayback]));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        }
        case 4:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string("Next Channel"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean([c canGoNextChannel]));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        case 5:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string("Previous Channel"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean([c canGoPreviousChannel]));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        case 6:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string("Stop Recording"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean([c->recorder isRecording]));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean([c->recorder isRecording]));
            break;
        case 7:
            g_variant_builder_add(&d, "{sv}", "type", g_variant_new_string("separator"));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        case 8:
            g_variant_builder_add(&d, "{sv}", "label", g_variant_new_string("Stop & Quit Watch"));
            g_variant_builder_add(&d, "{sv}", "enabled", g_variant_new_boolean(TRUE));
            g_variant_builder_add(&d, "{sv}", "visible", g_variant_new_boolean(TRUE));
            break;
        default:
            break;
    }
    return g_variant_builder_end(&d);
}

static void LWDispatchTrayMenuClick(LWWatchController *c, gint itemId) {
    switch (itemId) {
        case 2: [c raisePlayer:nil]; break;
        case 3: [c togglePlayPause:nil]; break;
        case 4: [c nextChannel:nil]; break;
        case 5: [c previousChannel:nil]; break;
        case 6: [c stopActiveRecording:nil]; break;
        case 8: [c stopBackgroundWork:nil]; break;
        default: break;
    }
}

static GVariant *LWDBusMenuProperty(GDBusConnection *bus, const gchar *sender, const gchar *path,
                                    const gchar *interface, const gchar *name, GError **error, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)error; (void)data;
    if (!strcmp(name, "Version")) return g_variant_new_uint32(3);
    if (!strcmp(name, "TextDirection")) return g_variant_new_string("ltr");
    if (!strcmp(name, "Status")) return g_variant_new_string("normal");
    if (!strcmp(name, "IconThemePath")) return g_variant_new_strv(NULL, 0);
    return NULL;
}

static void LWDBusMenuMethod(GDBusConnection *bus, const gchar *sender, const gchar *path,
                             const gchar *interface, const gchar *name, GVariant *params,
                             GDBusMethodInvocation *call, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface;
    LWWatchController *c = (LWWatchController *)data;
    LWMediaSession *s = (LWMediaSession *)c->mprisSession;
    guint32 rev = s ? s->menuRevision : 1;

    if (!strcmp(name, "GetLayout")) {
        gint parentId = 0;
        gint depth = -1;
        g_variant_get(params, "(ii^a&s)", &parentId, &depth, NULL);
        GVariantBuilder children;
        g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
        if (parentId == 0 && depth != 0) {
            static const gint kIds[] = { 1, 2, 3, 4, 5, 6, 7, 8 };
            for (size_t i = 0; i < sizeof(kIds) / sizeof(kIds[0]); i++) {
                GVariant *emptyKids = g_variant_new_array(G_VARIANT_TYPE_VARIANT, NULL, 0);
                GVariant *itemTuple = g_variant_new("(i@a{sv}@av)",
                    kIds[i], LWBuildTrayMenuProps(c, kIds[i]), emptyKids);
                g_variant_builder_add(&children, "v", itemTuple);
            }
        }
        GVariant *rootTuple = g_variant_new("(i@a{sv}@av)",
            parentId, LWBuildTrayMenuProps(c, parentId), g_variant_builder_end(&children));
        g_dbus_method_invocation_return_value(call, g_variant_new("(u@(ia{sv}av))", rev, rootTuple));
        return;
    }
    if (!strcmp(name, "GetGroupProperties")) {
        GVariantIter *idIter = NULL;
        g_variant_get(params, "(ai^a&s)", &idIter, NULL);
        GVariantBuilder out;
        g_variant_builder_init(&out, G_VARIANT_TYPE("a(ia{sv})"));
        gint itemId = 0;
        while (g_variant_iter_loop(idIter, "i", &itemId)) {
            if (itemId >= 0 && itemId <= 8) {
                g_variant_builder_add(&out, "(i@a{sv})", itemId, LWBuildTrayMenuProps(c, itemId));
            }
        }
        g_variant_iter_free(idIter);
        g_dbus_method_invocation_return_value(call, g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&out)));
        return;
    }
    if (!strcmp(name, "GetProperty")) {
        gint itemId = 0;
        const gchar *propName = NULL;
        g_variant_get(params, "(i&s)", &itemId, &propName);
        GVariant *dict = LWBuildTrayMenuProps(c, itemId);
        g_variant_ref_sink(dict);
        GVariant *val = g_variant_lookup_value(dict, propName, NULL);
        if (!val) val = g_variant_new_string("");
        g_dbus_method_invocation_return_value(call, g_variant_new("(v)", val));
        g_variant_unref(dict);
        return;
    }
    if (!strcmp(name, "Event")) {
        gint itemId = 0;
        const gchar *eventId = NULL;
        GVariant *evData = NULL;
        guint32 ts = 0;
        g_variant_get(params, "(i&svu)", &itemId, &eventId, &evData, &ts);
        if (evData) g_variant_unref(evData);
        if (eventId && !strcmp(eventId, "clicked")) {
            LWDispatchTrayMenuClick(c, itemId);
        }
        g_dbus_method_invocation_return_value(call, NULL);
        return;
    }
    if (!strcmp(name, "EventGroup")) {
        GVariantIter *iter = NULL;
        g_variant_get(params, "(a(isvu))", &iter);
        gint itemId = 0;
        const gchar *eventId = NULL;
        GVariant *evData = NULL;
        guint32 ts = 0;
        while (g_variant_iter_loop(iter, "(i&svu)", &itemId, &eventId, &evData, &ts)) {
            if (evData) { g_variant_unref(evData); evData = NULL; }
            if (eventId && !strcmp(eventId, "clicked")) {
                LWDispatchTrayMenuClick(c, itemId);
            }
        }
        g_variant_iter_free(iter);
        GVariant *emptyErrs = g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0);
        g_dbus_method_invocation_return_value(call, g_variant_new("(@ai)", emptyErrs));
        return;
    }
    if (!strcmp(name, "AboutToShow")) {
        g_dbus_method_invocation_return_value(call, g_variant_new("(b)", FALSE));
        return;
    }
    if (!strcmp(name, "AboutToShowGroup")) {
        GVariant *empty1 = g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0);
        GVariant *empty2 = g_variant_new_array(G_VARIANT_TYPE_INT32, NULL, 0);
        g_dbus_method_invocation_return_value(call, g_variant_new("(@ai@ai)", empty1, empty2));
        return;
    }
    g_dbus_method_invocation_return_value(call, NULL);
}

static void LWSyncTraySession(LWMediaSession *s, LWWatchController *c) {
    if (!s || !s->connection || !c) return;
    BOOL active = LWTrayShouldBeActive(c);
    BOOL rec = [c->recorder isRecording];
    LWPlayerState st = [c->engine state];
    NSString *title = LWTrayStatusHeadline(c);

    BOOL statusChanged = (active != s->lastTrayActive);
    BOOL iconChanged = (rec != s->lastTrayRecording) || (st != s->lastTrayState);
    BOOL titleChanged = (!s->lastTrayTitle || ![s->lastTrayTitle isEqualToString:title]);

    if (!statusChanged && !iconChanged && !titleChanged) return;

    s->lastTrayActive = active;
    s->lastTrayRecording = rec;
    s->lastTrayState = st;
    [s->lastTrayTitle release];
    s->lastTrayTitle = [title copy];
    s->menuRevision++;

    g_dbus_connection_emit_signal(s->connection, NULL, LW_DBUSMENU_PATH,
        LW_DBUSMENU_IFACE, "LayoutUpdated",
        g_variant_new("(ui)", s->menuRevision, 0), NULL);

    if (statusChanged) {
        g_dbus_connection_emit_signal(s->connection, NULL, LW_SNI_ITEM_PATH,
            LW_SNI_ITEM_IFACE, "NewStatus",
            g_variant_new("(s)", active ? "Active" : "Passive"), NULL);
    }
    if (iconChanged) {
        g_dbus_connection_emit_signal(s->connection, NULL, LW_SNI_ITEM_PATH,
            LW_SNI_ITEM_IFACE, "NewIcon", NULL, NULL);
    }
    if (titleChanged) {
        g_dbus_connection_emit_signal(s->connection, NULL, LW_SNI_ITEM_PATH,
            LW_SNI_ITEM_IFACE, "NewTitle", NULL, NULL);
        g_dbus_connection_emit_signal(s->connection, NULL, LW_SNI_ITEM_PATH,
            LW_SNI_ITEM_IFACE, "NewToolTip", NULL, NULL);
    }
}

static BOOL LWTrayHasHost(LWMediaSession *s) {
    return (s != NULL && s->watcherAvailable);
}

static void LWOnSNIWatcherAppeared(GDBusConnection *bus, const gchar *name,
                                   const gchar *nameOwner, gpointer userData) {
    (void)name; (void)nameOwner;
    LWMediaSession *s = (LWMediaSession *)userData;
    if (!s || !bus) return;
    s->watcherAvailable = YES;
    g_dbus_connection_call(bus,
        LW_SNI_WATCHER_NAME,
        LW_SNI_WATCHER_PATH,
        LW_SNI_WATCHER_NAME,
        "RegisterStatusNotifierItem",
        g_variant_new("(s)", LW_SNI_ITEM_PATH),
        NULL,
        G_DBUS_CALL_FLAGS_NO_AUTO_START,
        2000,
        NULL,
        NULL,
        NULL);
}

static void LWOnSNIWatcherVanished(GDBusConnection *bus, const gchar *name, gpointer userData) {
    (void)bus; (void)name;
    LWMediaSession *s = (LWMediaSession *)userData;
    if (s) s->watcherAvailable = NO;
}

static LWMediaSession *LWStartMediaSession(LWWatchController *c) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return NULL;
    static const GDBusInterfaceVTable table = {
        .method_call = LWSessionMethod,
        .get_property = LWSessionProperty
    };
    static const GDBusInterfaceVTable sniTable = {
        .method_call = LWSNIMethod,
        .get_property = LWSNIProperty
    };
    static const GDBusInterfaceVTable menuTable = {
        .method_call = LWDBusMenuMethod,
        .get_property = LWDBusMenuProperty
    };
    LWMediaSession *s = g_new0(LWMediaSession, 1);
    s->connection = bus;
    s->previousState = LWPlayerStopped;
    s->menuRevision = 1;
    s->info = g_dbus_node_info_new_for_xml(
        "<node>"
        "<interface name='" LW_MPRIS_ROOT_IFACE "'>"
        "<method name='Raise'/>"
        "<property name='Identity' type='s' access='read'/>"
        "<property name='CanRaise' type='b' access='read'/>"
        "</interface>"
        "<interface name='" LW_MPRIS_PLAYER_IFACE "'>"
        "<method name='Play'/>"
        "<method name='Pause'/>"
        "<method name='PlayPause'/>"
        "<method name='Stop'/>"
        "<method name='Next'/>"
        "<method name='Previous'/>"
        "<method name='SetPosition'><arg type='o' direction='in'/><arg type='x' direction='in'/></method>"
        "<method name='Seek'><arg type='x' direction='in'/></method>"
        "<signal name='Seeked'><arg type='x'/></signal>"
        "<property name='Position' type='x' access='read'/>"
        "<property name='PlaybackStatus' type='s' access='read'/>"
        "<property name='Metadata' type='a{sv}' access='read'/>"
        "<property name='CanGoPrevious' type='b' access='read'/>"
        "<property name='CanGoNext' type='b' access='read'/>"
        "<property name='CanControl' type='b' access='read'/>"
        "<property name='CanPlay' type='b' access='read'/>"
        "<property name='CanSeek' type='b' access='read'/>"
        "<property name='CanPause' type='b' access='read'/>"
        "</interface>"
        "</node>", NULL);
    s->sniInfo = g_dbus_node_info_new_for_xml(
        "<node>"
        "<interface name='" LW_SNI_ITEM_IFACE "'>"
        "<method name='ContextMenu'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
        "<method name='Activate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
        "<method name='SecondaryActivate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
        "<method name='Scroll'><arg type='i' direction='in'/><arg type='s' direction='in'/></method>"
        "<signal name='NewTitle'/>"
        "<signal name='NewIcon'/>"
        "<signal name='NewAttentionIcon'/>"
        "<signal name='NewOverlayIcon'/>"
        "<signal name='NewToolTip'/>"
        "<signal name='NewStatus'><arg type='s'/></signal>"
        "<property name='Category' type='s' access='read'/>"
        "<property name='Id' type='s' access='read'/>"
        "<property name='Title' type='s' access='read'/>"
        "<property name='Status' type='s' access='read'/>"
        "<property name='WindowId' type='u' access='read'/>"
        "<property name='IconName' type='s' access='read'/>"
        "<property name='IconPixmap' type='a(iiay)' access='read'/>"
        "<property name='OverlayIconName' type='s' access='read'/>"
        "<property name='OverlayIconPixmap' type='a(iiay)' access='read'/>"
        "<property name='AttentionIconName' type='s' access='read'/>"
        "<property name='AttentionIconPixmap' type='a(iiay)' access='read'/>"
        "<property name='AttentionMovieName' type='s' access='read'/>"
        "<property name='ToolTip' type='(sa(iiay)ss)' access='read'/>"
        "<property name='ItemIsMenu' type='b' access='read'/>"
        "<property name='Menu' type='o' access='read'/>"
        "</interface>"
        "<interface name='" LW_DBUSMENU_IFACE "'>"
        "<method name='GetLayout'>"
        "  <arg type='i' direction='in'/><arg type='i' direction='in'/><arg type='as' direction='in'/>"
        "  <arg type='u' direction='out'/><arg type='(ia{sv}av)' direction='out'/>"
        "</method>"
        "<method name='GetGroupProperties'>"
        "  <arg type='ai' direction='in'/><arg type='as' direction='in'/>"
        "  <arg type='a(ia{sv})' direction='out'/>"
        "</method>"
        "<method name='GetProperty'>"
        "  <arg type='i' direction='in'/><arg type='s' direction='in'/>"
        "  <arg type='v' direction='out'/>"
        "</method>"
        "<method name='Event'>"
        "  <arg type='i' direction='in'/><arg type='s' direction='in'/>"
        "  <arg type='v' direction='in'/><arg type='u' direction='in'/>"
        "</method>"
        "<method name='EventGroup'>"
        "  <arg type='a(isvu)' direction='in'/><arg type='ai' direction='out'/>"
        "</method>"
        "<method name='AboutToShow'><arg type='i' direction='in'/><arg type='b' direction='out'/></method>"
        "<method name='AboutToShowGroup'>"
        "  <arg type='ai' direction='in'/><arg type='ai' direction='out'/><arg type='ai' direction='out'/>"
        "</method>"
        "<signal name='ItemsPropertiesUpdated'><arg type='a(ia{sv})'/><arg type='a(ias)'/></signal>"
        "<signal name='LayoutUpdated'><arg type='u'/><arg type='i'/></signal>"
        "<signal name='ItemActivationRequested'><arg type='i'/><arg type='u'/></signal>"
        "<property name='Version' type='u' access='read'/>"
        "<property name='TextDirection' type='s' access='read'/>"
        "<property name='Status' type='s' access='read'/>"
        "<property name='IconThemePath' type='as' access='read'/>"
        "</interface>"
        "</node>", NULL);
    s->root = g_dbus_connection_register_object(bus, LW_MPRIS_PATH, s->info->interfaces[0], &table, c, NULL, NULL);
    s->player = g_dbus_connection_register_object(bus, LW_MPRIS_PATH, s->info->interfaces[1], &table, c, NULL, NULL);
    s->sniObj = g_dbus_connection_register_object(bus, LW_SNI_ITEM_PATH, s->sniInfo->interfaces[0], &sniTable, c, NULL, NULL);
    s->menuObj = g_dbus_connection_register_object(bus, LW_DBUSMENU_PATH, s->sniInfo->interfaces[1], &menuTable, c, NULL, NULL);
    s->owner = g_bus_own_name_on_connection(bus, LW_MPRIS_ROOT_IFACE ".LumenWatch",
        G_BUS_NAME_OWNER_FLAGS_NONE, NULL, NULL, NULL, NULL);
    s->watcherWatch = g_bus_watch_name_on_connection(bus, LW_SNI_WATCHER_NAME,
        G_BUS_NAME_WATCHER_FLAGS_NONE, LWOnSNIWatcherAppeared, LWOnSNIWatcherVanished, s, NULL);
    return s;
}

static void LWPumpMediaSession(LWMediaSession *s) {
    if (!s) return;
    for (int n = 0; n < 32 && g_main_context_iteration(NULL, FALSE); n++) {}
}

static void LWEndMediaSession(LWMediaSession *s) {
    if (!s) return;
    [s->previousProgramId release];
    [s->lastTrayTitle release];
    if (s->watcherWatch) g_bus_unwatch_name(s->watcherWatch);
    g_bus_unown_name(s->owner);
    if (s->sniObj) g_dbus_connection_unregister_object(s->connection, s->sniObj);
    if (s->menuObj) g_dbus_connection_unregister_object(s->connection, s->menuObj);
    g_dbus_connection_unregister_object(s->connection, s->root);
    g_dbus_connection_unregister_object(s->connection, s->player);
    if (s->sniInfo) g_dbus_node_info_unref(s->sniInfo);
    g_dbus_node_info_unref(s->info);
    g_object_unref(s->connection);
    g_free(s);
}
