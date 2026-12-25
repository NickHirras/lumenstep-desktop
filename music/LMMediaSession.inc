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

static void sleeve(NSRect rect, LMTrack *t, CGFloat radius);

static NSString *sessionTrack(LMMusicController *c) {
    return [NSString stringWithFormat:@"/org/mpris/MediaPlayer2/track/t%lu",(unsigned long)c->generation];
}
static NSString *sessionArtwork(LMTrack *track) {
    static NSString *last, *uri;
    if (![[track path] isEqual:last]) {
        [last release]; last=[[track path] copy];
        NSImage *image=[[NSImage alloc] initWithSize:NSMakeSize(128,128)];
        [image lockFocus];
        sleeve(NSMakeRect(0,0,128,128),track,0);
        NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithFocusedViewRect:NSMakeRect(0,0,128,128)];
        [image unlockFocus]; [image release];
        NSData *png=[rep representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
        [rep release]; [uri release];
        uri=png?[[@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]] copy]:nil;
    }
    return uri;
}
static GVariant *property(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                          const gchar *name,GError **error,gpointer data) {
    LMMusicController *c=data;
    LMAudioEngine *engine=c->engine;
    LMTrack *track=[engine currentTrack];
    if (!strcmp(name,"Identity")) return g_variant_new_string("Listen");
    if (!strcmp(name,"PlaybackStatus")) return g_variant_new_string([engine isPlaying]?"Playing":[engine isPaused]?"Paused":"Stopped");
    if (!strcmp(name,"Position")) return g_variant_new_int64([engine positionSeconds]*G_USEC_PER_SEC);
    if (!strcmp(name,"CanSeek")) return g_variant_new_boolean(track && ![track isStation] && [engine durationSeconds]>0);
    if (!strcmp(name,"Metadata")) {
        GVariantBuilder meta;
        g_variant_builder_init(&meta,G_VARIANT_TYPE_VARDICT);
        if (track) {
            g_variant_builder_add(&meta,"{sv}","mpris:trackid",g_variant_new_object_path([sessionTrack(c) UTF8String]));
            if ([engine durationSeconds]>0)
                g_variant_builder_add(&meta,"{sv}","mpris:length",g_variant_new_int64([engine durationSeconds]*G_USEC_PER_SEC));
            NSString *art=sessionArtwork(track);
            if (art) g_variant_builder_add(&meta,"{sv}","mpris:artUrl",g_variant_new_string([art UTF8String]));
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
static void announceSeek(MusicSession *session,double seconds) {
    if (session) g_dbus_connection_emit_signal(session->connection,NULL,MPRIS_PATH,PLAYER_IFACE,"Seeked",
        g_variant_new("(x)",(gint64)(seconds*G_USEC_PER_SEC)),NULL);
}
static void method(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                   const gchar *name,GVariant *params,GDBusMethodInvocation *call,gpointer data) {
    LMMusicController *c=data;
    if (!strcmp(name,"Raise")) [c raisePlayer:nil];
    else if (!strcmp(name,"SetPosition") || !strcmp(name,"Seek")) {
        const gchar *key=NULL;
        gint64 usec;
        if (!strcmp(name,"Seek")) g_variant_get(params,"(x)",&usec);
        else g_variant_get(params,"(&ox)",&key,&usec);
        double position=(double)usec/G_USEC_PER_SEC;
        if (!key) position=MAX(0,position+[c->engine positionSeconds]);
        if ((!key || !strcmp(key,[sessionTrack(c) UTF8String])) && ![[c->engine currentTrack] isStation] &&
            position>=0 && position<[c->engine durationSeconds]) [c seekTo:position];
    }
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
    const char *names[]={"PlaybackStatus","Metadata","CanGoNext","CanGoPrevious","CanPlay","CanPause","CanSeek",NULL};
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
        "<method name='SetPosition'><arg type='o' direction='in'/><arg type='x' direction='in'/></method>"
        "<method name='Seek'><arg type='x' direction='in'/></method><signal name='Seeked'><arg type='x'/></signal>"
        "<property name='Position' type='x' access='read'/>"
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
static void pumpSession(void) {
    for (int n=0;n<32 && g_main_context_iteration(NULL,FALSE);n++) {}
}
static void endSession(MusicSession *s) {
    if (!s) return;
    g_bus_unown_name(s->owner);
    g_dbus_connection_unregister_object(s->connection,s->root);
    g_dbus_connection_unregister_object(s->connection,s->player);
    g_dbus_node_info_unref(s->info);
    g_object_unref(s->connection); g_free(s);
}
