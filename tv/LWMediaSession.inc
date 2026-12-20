// SPDX-License-Identifier: GPL-2.0-or-later
// Dispatch MPRIS2 on AppKit's thread for Lumen Watch. No second source of player state.
#include <gio/gio.h>
#define LW_MPRIS_ROOT_IFACE "org.mpris.MediaPlayer2"
#define LW_MPRIS_PLAYER_IFACE LW_MPRIS_ROOT_IFACE ".Player"
#define LW_MPRIS_PATH "/org/mpris/MediaPlayer2"

typedef struct {
    GDBusConnection *connection;
    GDBusNodeInfo *info;
    guint root, player, owner;
    LWPlayerState previousState;
    NSUInteger previousGeneration;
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
        }
        return g_variant_builder_end(&meta);
    }
    if (!strcmp(name, "CanGoNext")) return g_variant_new_boolean([c canGoNextChannel]);
    if (!strcmp(name, "CanGoPrevious")) return g_variant_new_boolean([c canGoPreviousChannel]);
    if (!strcmp(name, "CanPause")) return g_variant_new_boolean(ch != nil || rec != nil);
    if (!strcmp(name, "CanPlay")) return g_variant_new_boolean(ch != nil || rec != nil || [c selectedChannel] != nil);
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
            [c->engine seekToSeconds:position]) {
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
        if ([c->engine isPlaying]) [c togglePlayPause:nil];
    } else if (!strcmp(name, "Play")) {
        if (![c->engine isPlaying]) [c togglePlayPause:nil];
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
    if (!stateChanged && !trackChanged) return;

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
    [session->previousProgramId release];
    session->previousProgramId = [progId copy];

    g_dbus_connection_emit_signal(session->connection, NULL, LW_MPRIS_PATH,
        "org.freedesktop.DBus.Properties", "PropertiesChanged",
        g_variant_new("(sa{sv}as)", LW_MPRIS_PLAYER_IFACE, &props, NULL), NULL);
}

static LWMediaSession *LWStartMediaSession(LWWatchController *c) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return NULL;
    static const GDBusInterfaceVTable table = {
        .method_call = LWSessionMethod,
        .get_property = LWSessionProperty
    };
    LWMediaSession *s = g_new0(LWMediaSession, 1);
    s->connection = bus;
    s->previousState = LWPlayerStopped;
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
    s->root = g_dbus_connection_register_object(bus, LW_MPRIS_PATH, s->info->interfaces[0], &table, c, NULL, NULL);
    s->player = g_dbus_connection_register_object(bus, LW_MPRIS_PATH, s->info->interfaces[1], &table, c, NULL, NULL);
    s->owner = g_bus_own_name_on_connection(bus, LW_MPRIS_ROOT_IFACE ".LumenWatch",
        G_BUS_NAME_OWNER_FLAGS_NONE, NULL, NULL, NULL, NULL);
    return s;
}

static void LWPumpMediaSession(LWMediaSession *s) {
    if (!s) return;
    for (int n = 0; n < 32 && g_main_context_iteration(NULL, FALSE); n++) {}
}

static void LWEndMediaSession(LWMediaSession *s) {
    if (!s) return;
    [s->previousProgramId release];
    g_bus_unown_name(s->owner);
    g_dbus_connection_unregister_object(s->connection, s->root);
    g_dbus_connection_unregister_object(s->connection, s->player);
    g_dbus_node_info_unref(s->info);
    g_object_unref(s->connection);
    g_free(s);
}
