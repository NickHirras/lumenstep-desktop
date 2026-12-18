// SPDX-License-Identifier: GPL-2.0-or-later
// Dispatch MPRIS on AppKit's thread. No second source of player state.
#include <gio/gio.h>
#define ROOT_IFACE "org.mpris.MediaPlayer2"
#define PLAYER_IFACE ROOT_IFACE ".Player"
#define MPRIS_PATH "/org/mpris/MediaPlayer2"
typedef struct {
    GDBusConnection *connection;
    GDBusNodeInfo *info;
    guint root, player, owner;
    LMPlaybackState previous;
} MusicSession;

static GVariant *property(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                          const gchar *name,GError **error,gpointer data) {
    LMMusicController *c=data;
    LMAudioEngine *engine=c->engine;
    LMTrack *track=[engine currentTrack];
    if (!strcmp(name,"Identity")) return g_variant_new_string("Listen");
    if (!strcmp(name,"PlaybackStatus")) return g_variant_new_string([engine isPlaying]?"Playing":[engine isPaused]?"Paused":"Stopped");
    if (!strcmp(name,"Metadata")) {
        GVariantBuilder meta;
        g_variant_builder_init(&meta,G_VARIANT_TYPE_VARDICT);
        if (track) {
            g_variant_builder_add(&meta,"{sv}","xesam:title",g_variant_new_string([([engine liveTitle]?:[track title]) UTF8String]));
            const char *artists[]={[([engine liveTitle]?[track title]:[track artist]) UTF8String],NULL};
            g_variant_builder_add(&meta,"{sv}","xesam:artist",g_variant_new_strv(artists,-1));
        }
        return g_variant_builder_end(&meta);
    }
    if (!strcmp(name,"CanGoNext")) return g_variant_new_boolean([c canNext]);
    if (!strcmp(name,"CanGoPrevious")) return g_variant_new_boolean([c allowed:@selector(previousTrack:)]);
    if (!strcmp(name,"CanPause")) return g_variant_new_boolean(track!=nil);
    if (!strcmp(name,"CanPlay")) return g_variant_new_boolean([c allowed:@selector(togglePlayPause:)]);
    return g_variant_new_boolean(strcmp(name,"CanSeek")!=0);
}
static void method(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                   const gchar *name,GVariant *params,GDBusMethodInvocation *call,gpointer data) {
    LMMusicController *c=data;
    if (!strcmp(name,"Raise")) [c raisePlayer:nil];
    else if (!strcmp(name,"Next")) [c nextTrack:nil];
    else if (!strcmp(name,"Previous")) [c previousTrack:nil];
    else if (!strcmp(name,"Stop")) [c stopPlayback:nil];
    else if (!strcmp(name,"Pause")) { if ([c->engine isPlaying]) [c->engine pause]; }
    else if (!strcmp(name,"PlayPause") || ![c->engine isPlaying]) [c togglePlayPause:nil];
    g_dbus_method_invocation_return_value(call,NULL);
}
static void publishSession(MusicSession *session,LMMusicController *c) {
    if (!session) return;
    GVariantBuilder props;
    g_variant_builder_init(&props,G_VARIANT_TYPE_VARDICT);
    const char *names[]={"PlaybackStatus","Metadata","CanGoNext","CanGoPrevious","CanPlay","CanPause",NULL};
    for (int i=session->previous==[c->engine state]?1:0;names[i];i++)
        g_variant_builder_add(&props,"{sv}",names[i],property(NULL,NULL,NULL,NULL,names[i],NULL,c));
    session->previous=[c->engine state];
    g_dbus_connection_emit_signal(session->connection,NULL,MPRIS_PATH,"org.freedesktop.DBus.Properties",
        "PropertiesChanged",g_variant_new("(sa{sv}as)",PLAYER_IFACE,&props,NULL),NULL);
}
static MusicSession *startSession(LMMusicController *c) {
    GDBusConnection *bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (!bus) return NULL;
    static const GDBusInterfaceVTable table={.method_call=method,.get_property=property};
    MusicSession *s=g_new0(MusicSession,1);
    s->connection=bus;
    s->info=g_dbus_node_info_new_for_xml("<node><interface name='" ROOT_IFACE "'>"
        "<method name='Raise'/><property name='Identity' type='s' access='read'/>"
        "<property name='CanRaise' type='b' access='read'/></interface>"
        "<interface name='" PLAYER_IFACE "'><method name='Play'/><method name='PlayPause'/>"
        "<method name='Pause'/><method name='Stop'/><method name='Next'/><method name='Previous'/>"
        "<property name='PlaybackStatus' type='s' access='read'/><property name='Metadata' type='a{sv}' access='read'/>"
        "<property name='CanGoPrevious' type='b' access='read'/><property name='CanGoNext' type='b' access='read'/>"
        "<property name='CanControl' type='b' access='read'/><property name='CanPlay' type='b' access='read'/>"
        "<property name='CanSeek' type='b' access='read'/><property name='CanPause' type='b' access='read'/>"
        "</interface></node>",NULL);
    s->root=g_dbus_connection_register_object(bus,MPRIS_PATH,s->info->interfaces[0],&table,c,NULL,NULL);
    s->player=g_dbus_connection_register_object(bus,MPRIS_PATH,s->info->interfaces[1],&table,c,NULL,NULL);
    s->owner=g_bus_own_name_on_connection(bus,ROOT_IFACE ".LumenListen",G_BUS_NAME_OWNER_FLAGS_NONE,NULL,NULL,NULL,NULL);
    return s;
}
static void pumpSession(MusicSession *s) {
    if (s) for (int n=0;n<32 && g_main_context_iteration(NULL,FALSE);n++) {}
}
static void endSession(MusicSession *s) {
    if (!s) return;
    g_bus_unown_name(s->owner);
    g_dbus_connection_unregister_object(s->connection,s->root);
    g_dbus_connection_unregister_object(s->connection,s->player);
    g_dbus_node_info_unref(s->info);
    g_object_unref(s->connection); g_free(s);
}
