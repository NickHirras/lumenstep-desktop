// SPDX-License-Identifier: GPL-2.0-or-later
// Private bus, production Recorder controller, synthetic WAVs and no devices.
#import "LNAudio.h"
#import "LNLibrary.h"
#import "../recorder/LRViews.h"
#include <gio/gio.h>
#include <math.h>
#include <unistd.h>

#define CHECK(...) do { if (!(__VA_ARGS__)) { \
    fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#__VA_ARGS__); exit(1); } } while (0)
static NSString *meeting = @"lumen-recording:demo-meeting-wayland-sync";
static NSString *memo = @"lumen-recording:demo-memo-release-notes";

static void anchors(NSString *dir) {
    NSDictionary *blank=LNBlank(@"Notebook",[NSArray array]);
    NSString *key=[blank objectForKey:@"id"];
    NSArray *library=[NSArray arrayWithObject:blank];
    NSArray *a=[NSArray arrayWithObject:@"a"], *b=[NSArray arrayWithObject:@"b"];
    NSArray *both=[a arrayByAddingObjectsFromArray:b];
    NSDictionary *first=[NSDictionary dictionaryWithObjectsAndKeys:@"a",@"id",@"ink",@"type",nil];
    NSDictionary *second=[NSDictionary dictionaryWithObjectsAndKeys:@"b",@"id",@"ink",@"type",nil];
    library=LNEdit(library,key,[NSArray arrayWithObjects:first,second,nil]);
    CHECK(LNLinkAudio(library,key,a,1)==library);
    library=LNChange(library,key,@"capture",[NSDictionary dictionaryWithObject:meeting forKey:@"uri"]);
    library=LNChange(library,key,@"shared",[NSNumber numberWithBool:YES]);
    CHECK(LNLinkAudio(library,key,a,NAN)==library && LNLinkAudio(library,key,b,-1)==library);
    CHECK(LNLinkAudio(library,key,[a arrayByAddingObject:@"gone"],1)==library);
    NSArray *linked=LNLinkAudio(LNLinkAudio(library,key,a,12.25),key,b,0);
    NSDictionary *note=LNFind(linked,key);
    CHECK(LNAudioMoment(note,both)==0 && LNAudioMoment(note,a)==12.25);
    CHECK(LNAudioMoment(LNFind(library,key),a)<0 && LNLinkAudio(linked,key,b,0)==linked);
    CHECK(![first objectForKey:@"audio"] && ![[[LNKeep(linked,key,a) firstObject] allKeys] containsObject:@"audio"]);
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",key,@"id",
        [NSNumber numberWithBool:YES],@"agent",nil];
    NSDictionary *read=[LNRead(linked,request) objectForKey:@"note"];
    CHECK(read && ![read objectForKey:@"audio"] && ![read objectForKey:@"capture"]);
    CHECK([[read objectForKey:@"objects"] isEqual:[note objectForKey:@"objects"]]);
    NSArray *erased=LNEdit(linked,key,[NSArray arrayWithObject:first]);
    CHECK(LNAudioMoment(LNFind(erased,key),b)<0);
    CHECK(LNAudioMoment(LNFind(LNReissue(linked,erased),key),b)==0);
    NSArray *replaced=LNChange(linked,key,@"capture",[NSDictionary dictionaryWithObject:memo forKey:@"uri"]);
    CHECK(LNAudioMoment(LNFind(replaced,key),a)<0);
    CHECK(LNAudioMoment(LNFind(LNChange(linked,key,@"audio",@"bad"),key),a)<0);
    NSString *path=[dir stringByAppendingPathComponent:@"notes.sqlite3"];
    LNWriter *writer=[[LNWriter alloc] initWithPath:path library:[NSArray array] target:nil];
    [writer save:linked];
    CHECK([writer flush]);
    [writer release];
    CHECK(LNAudioMoment(LNFind(LNLoad(path),key),a)==12.25);
}

// Mirror LumenMenus' JSON envelope, giving each real call to the controller
// on this thread while Notes' run loop handles the asynchronous reply.
static void receive(GDBusConnection *bus, const gchar *sender, const gchar *path,
                    const gchar *interface, const gchar *method, GVariant *args,
                    GDBusMethodInvocation *reply, gpointer controller) {
    const gchar *operation, *json;
    g_variant_get(args,"(&s&s)",&operation,&json);
    CHECK(!strcmp(operation,"recording_playback"));
    id command=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)]
        options:0 error:NULL];
    NSDictionary *result=[(LRRecorderController *)controller lumenMCPPerform:
        [NSString stringWithUTF8String:operation] arguments:command];
    NSData *data=[NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    NSString *text=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    g_dbus_method_invocation_return_value(reply,g_variant_new("(s)",[text UTF8String]));
}

static GDBusConnection *serve(LRRecorderController *controller) {
    GDBusConnection *bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    CHECK(bus);
    GDBusNodeInfo *node=g_dbus_node_info_new_for_xml("<node><interface name='org.lumenstep.MCP'>"
        "<method name='Perform'><arg type='s' direction='in'/><arg type='s' direction='in'/>"
        "<arg type='s' direction='out'/></method></interface></node>",NULL);
    static const GDBusInterfaceVTable vtable={.method_call=receive};
    CHECK(g_dbus_connection_register_object(bus,"/org/lumenstep/recorder",node->interfaces[0],
        &vtable,controller,NULL,NULL));
    GVariant *reply=g_dbus_connection_call_sync(bus,"org.freedesktop.DBus","/org/freedesktop/DBus",
        "org.freedesktop.DBus","RequestName",g_variant_new("(su)","org.lumenstep.recorder",4u),
        G_VARIANT_TYPE("(u)"),G_DBUS_CALL_FLAGS_NONE,1500,NULL,NULL);
    CHECK(reply);
    guint code;
    g_variant_get(reply,"(u)",&code);
    CHECK(code==1);
    g_variant_unref(reply);
    g_dbus_node_info_unref(node);
    return bus;
}

static NSUInteger messages;
@interface Listener : NSObject
@end
@implementation Listener
- (void)jobMessage:(NSString *)message {
    CHECK([NSThread isMainThread]);
    messages++;
}
@end

static void turn(void) {
    while (g_main_context_iteration(NULL,FALSE)) {}
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}
#define WAIT_FOR(...) do { gint64 deadline=g_get_monotonic_time()+3000000; \
    while (!(__VA_ARGS__) && g_get_monotonic_time()<deadline) turn(); CHECK(__VA_ARGS__); } while (0)

static void playback(LRRecorderController *controller) {
    GDBusConnection *bus=serve(controller);
    Listener *listener=[Listener new];
    LNAudio *audio=[[LNAudio alloc] initWithOwner:listener];
    LRPlayer *player=[controller player];
    [audio playURI:meeting at:12.25];
    WAIT_FOR([audio isPlaying]);
    CHECK([player isPlaying] && [audio positionForURI:meeting]>=12.25 && [audio positionForURI:memo]<0);
    WAIT_FOR([audio positionForURI:meeting]>=12.45);
    [audio pause];
    WAIT_FOR(![audio isPlaying] && ![player isPlaying]);
    double paused=[audio positionForURI:meeting];
    CHECK(paused>=12.4 && fabs(paused-[player positionSeconds])<0.001);
    [audio skip:-5];
    WAIT_FOR(fabs([audio positionForURI:meeting]-(paused-5))<0.001);
    CHECK(![player isPlaying]);
    [audio playURI:meeting at:-1];
    WAIT_FOR([audio isPlaying]);
    CHECK([audio positionForURI:meeting]>=paused-5);
    [player seekToSeconds:2.5];
    WAIT_FOR([audio positionForURI:meeting]<5 && [audio positionForURI:meeting]>=2.5);
    // A change in Recorder must never let the stale controller pause or
    // skip the newly selected recording.
    [controller applyCommandLineArguments:[NSArray arrayWithObjects:@"Recorder",memo,nil]];
    [player play];
    NSUInteger changed=messages;
    [audio skip:5];
    WAIT_FOR(messages>changed && [audio positionForURI:meeting]<0);
    CHECK([player isPlaying] && [player positionSeconds]<4);
    NSUInteger before=messages;
    [audio playURI:@"lumen-recording:Design" at:1]; // title prefix, never an ID
    WAIT_FOR(messages>before);
    CHECK([player isPlaying] && [[player loadedRecordingId] isEqual:@"demo-memo-release-notes"]);
    [audio playURI:meeting at:6];
    WAIT_FOR([audio isPlaying]);
    [audio stop];
    CHECK([audio positionForURI:meeting]<0);
    WAIT_FOR(![player isPlaying]);
    setenv("LUMEN_MCP_SESSION_TOKEN","fake",1);
    [audio playURI:meeting at:0];
    CHECK(![audio isPlaying] && ![player isPlaying]);
    unsetenv("LUMEN_MCP_SESSION_TOKEN");
    [audio release];
    [listener release];
    g_object_unref(bus);
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    char folder[]="/tmp/notes-audio-XXXXXX";
    CHECK(mkdtemp(folder));
    NSString *dir=[NSString stringWithUTF8String:folder];
    setenv("LUMEN_RECORDER_TEST","1",1);
    setenv("LUMEN_RECORDER_DEMO","1",1);
    GTestDBus *bus=g_test_dbus_new(G_TEST_DBUS_NONE);
    g_test_dbus_up(bus);
    anchors(dir);
    LRStore *store=[[LRStore alloc] initWithDataDirectory:dir];
    LRRecorderController *controller=[[LRRecorderController alloc] initWithStore:store headless:YES];
    playback(controller);
    [controller release];
    [store release];
    g_test_dbus_down(bus);
    g_object_unref(bus);
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
    [pool drain];
    puts("Private recording moments, exact playback, pause, seek and recovery passed.");
    return 0;
}
