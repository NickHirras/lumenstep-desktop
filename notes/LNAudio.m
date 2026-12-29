// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNAudio.h"
#import "LNLibrary.h"
#import "LNRecording.h"
#include <gio/gio.h>
#include <math.h>

NSString *LNAudioURI(NSDictionary *note) {
    id capture = [note objectForKey:@"capture"];
    id source = [capture isKindOfClass:[NSDictionary class]] ? [capture objectForKey:@"uri"] : nil;
    return ![note objectForKey:@"trash"] && LNIsRecordingURI(source) ? source : nil;
}

static NSDictionary *moments(NSDictionary *note) {
    id audio = [note objectForKey:@"audio"];
    if (![audio isKindOfClass:[NSDictionary class]] || ![LNAudioURI(note) isEqual:[audio objectForKey:@"uri"]]) return nil;
    id times = [audio objectForKey:@"moments"];
    return [times isKindOfClass:[NSDictionary class]] ? times : nil;
}

static BOOL validTime(id number) {
    return [number isKindOfClass:[NSNumber class]] && strcmp([number objCType],@encode(BOOL)) &&
        isfinite([number doubleValue]) && [number doubleValue]>=0;
}

double LNAudioMoment(NSDictionary *note, NSArray *ids) {
    NSDictionary *times = moments(note);
    if (![times count] || ![ids count]) return -1;
    NSSet *wanted = [NSSet setWithArray:ids];
    double earliest = -1;
    for (NSDictionary *object in [note objectForKey:@"objects"]) {
        id key = [object objectForKey:@"id"];
        if (![wanted containsObject:key]) continue;
        id time = [times objectForKey:key];
        if (validTime(time) && (earliest<0 || [time doubleValue]<earliest)) earliest = [time doubleValue];
    }
    return earliest;
}

NSArray *LNLinkAudio(NSArray *library, NSString *key, NSArray *ids, double seconds) {
    NSDictionary *note = LNFind(library,key);
    NSString *source = LNAudioURI(note);
    if (!source || ![ids count] || !isfinite(seconds) || seconds<0 || LNLocked()) return library;
    NSSet *wanted = [NSSet setWithArray:ids];
    NSDictionary *old = moments(note);
    NSMutableDictionary *times = [NSMutableDictionary dictionary];
    NSNumber *stamp = [NSNumber numberWithDouble:seconds];
    NSUInteger matched = 0;
    // Rebuild from live IDs only. Erased objects never resolve, even before
    // the next link, and undo can recover their original times.
    for (NSDictionary *object in [note objectForKey:@"objects"]) {
        id oid = [object objectForKey:@"id"];
        if ([wanted containsObject:oid]) {
            [times setObject:stamp forKey:oid];
            matched++;
        } else if (validTime([old objectForKey:oid])) {
            [times setObject:[old objectForKey:oid] forKey:oid];
        }
    }
    if (matched!=[wanted count] || [times isEqual:old]) return library;
    return LNChange(library,key,@"audio",[NSDictionary dictionaryWithObjectsAndKeys:
        source,@"uri",times,@"moments",nil]);
}

@interface NSObject (LNAudioOwner)
- (void)jobMessage:(NSString *)message;
@end

// Only retry when the bus confirms there was no recipient. In particular,
// never launch a second Recorder or repeat a seek after a timeout.
static NSDictionary *perform(GDBusConnection *bus, NSDictionary *args, BOOL *absent) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:args options:0 error:NULL];
    NSString *json = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(bus,"org.lumenstep.recorder","/org/lumenstep/recorder",
        "org.lumenstep.MCP","Perform",g_variant_new("(ss)","recording_playback",[json UTF8String]),
        G_VARIANT_TYPE("(s)"),G_DBUS_CALL_FLAGS_NO_AUTO_START,1500,NULL,&error);
    if (!reply) {
        *absent = g_error_matches(error,G_DBUS_ERROR,G_DBUS_ERROR_NAME_HAS_NO_OWNER) ||
                  g_error_matches(error,G_DBUS_ERROR,G_DBUS_ERROR_SERVICE_UNKNOWN);
        g_clear_error(&error);
        return nil;
    }
    const gchar *response;
    g_variant_get(reply,"(&s)",&response);
    id result = strlen(response)<=4096 ? [NSJSONSerialization JSONObjectWithData:
        [NSData dataWithBytes:response length:strlen(response)] options:0 error:NULL] : nil;
    g_variant_unref(reply);
    return [result isKindOfClass:[NSDictionary class]] ? result : nil;
}

static double now(void) { return g_get_monotonic_time()/1000000.; }

@implementation LNAudio
- (id)initWithOwner:(id)target {
    if ((self=[super init])) {
        owner=target;
        position=-1;
        queue=[NSOperationQueue new];
        [queue setMaxConcurrentOperationCount:1];
    }
    return self;
}
- (void)dealloc {
    [queue release];
    [uri release];
    [super dealloc];
}
- (BOOL)isPlaying { return playing && [self positionForURI:uri]>=0; }
- (double)positionForURI:(NSString *)source {
    if (![uri isEqual:source] || position<0 || LNLocked() || getenv("LUMEN_MCP_SESSION_TOKEN")) return -1;
    if (!playing) return position;
    double elapsed=now()-sampled;
    // Don't create speculative anchors after losing contact with Recorder.
    return elapsed>2 || position+elapsed>=duration ? -1 : position+elapsed;
}
- (void)finish:(NSDictionary *)job {
    if ([[job objectForKey:@"generation"] unsignedIntegerValue]!=generation) return;
    starting=NO;
    NSDictionary *result=[job objectForKey:@"reply"];
    id time=[result objectForKey:@"position_seconds"], length=[result objectForKey:@"duration_seconds"];
    id active=[result objectForKey:@"is_playing"];
    if (LNLocked() || getenv("LUMEN_MCP_SESSION_TOKEN")) { [self stop]; return; }
    if (![[result objectForKey:@"ok"] isEqual:[NSNumber numberWithBool:YES]] ||
        ![[result objectForKey:@"uri"] isEqual:uri] || !validTime(time) || !validTime(length) ||
        [time doubleValue]>[length doubleValue] || ![active isKindOfClass:[NSNumber class]]) {
        id message=[result objectForKey:@"error"];
        if ([message isKindOfClass:[NSString class]] && [message hasPrefix:@"Unknown Recorder MCP operation"])
            message=@"Update Recorder and reopen it to play linked moments.";
        [self stop];
        [owner jobMessage:[message isKindOfClass:[NSString class]] ? message :
            @"Can’t reach Recorder. Open it and try playing the link again."];
        return;
    }
    position=[time doubleValue];
    duration=[length doubleValue];
    sampled=[[job objectForKey:@"sampled"] doubleValue];
    playing=[active boolValue];
    if (playing) [self performSelector:@selector(check:) withObject:nil afterDelay:0.5];
    if (![[[job objectForKey:@"args"] objectForKey:@"action"] isEqual:@"status"])
        [owner jobMessage:playing ? @"Playing in Recorder. Write to link new strokes." : @"Playback paused in Recorder."];
}
- (void)run:(NSMutableDictionary *)job {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSDictionary *args=[job objectForKey:@"args"];
    BOOL play=[[args objectForKey:@"action"] isEqual:@"play"];
    GDBusConnection *bus=getenv("DBUS_SESSION_BUS_ADDRESS") ? g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL) : NULL;
    for (int i=0; bus && i<=50; i++) {
        if (i) g_usleep(100000);
        if (LNLocked() || getenv("LUMEN_MCP_SESSION_TOKEN")) break;
        if (play) {
            @synchronized (self) {
                if ([[job objectForKey:@"generation"] unsignedIntegerValue]!=generation) break;
            }
        }
        BOOL absent=NO;
        NSDictionary *result=perform(bus,args,&absent);
        if (result) [job setObject:result forKey:@"reply"];
        if (!play || !absent) break;
        if (!i) {
            NSString *error=LNLaunchRecording([args objectForKey:@"uri"]);
            if (error) { [job setObject:LNError(error) forKey:@"reply"]; break; }
        }
    }
    if (bus) g_object_unref(bus);
    [job setObject:[NSNumber numberWithDouble:now()] forKey:@"sampled"];
    [self performSelectorOnMainThread:@selector(finish:) withObject:job waitUntilDone:NO];
    [pool drain];
}
- (void)send:(NSString *)action time:(NSNumber *)time {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(check:) object:nil];
    @synchronized (self) { generation++; }
    NSDictionary *args=[NSDictionary dictionaryWithObjectsAndKeys:uri,@"uri",action,@"action",time,@"seconds",nil];
    NSMutableDictionary *job=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithUnsignedInteger:generation],@"generation",args,@"args",nil];
    [queue addOperation:[[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(run:) object:job] autorelease]];
}
- (void)check:(id)sender { [self send:@"status" time:nil]; }
- (void)playURI:(NSString *)source at:(double)seconds {
    if (!LNIsRecordingURI(source) || (seconds!=-1 && (seconds<0 || !isfinite(seconds))) ||
        LNLocked() || getenv("LUMEN_MCP_SESSION_TOKEN")) {
        [owner jobMessage:@"Open a recording link in an unlocked Notes window."];
        return;
    }
    if (![uri isEqual:source]) { [self stop]; uri=[source copy]; }
    starting=YES;
    position=-1;
    [self send:@"play" time:seconds<0 ? nil : [NSNumber numberWithDouble:seconds]];
}
- (void)pause {
    if (playing || starting) [self send:@"pause" time:nil];
}
- (void)skip:(double)seconds {
    if (!uri || starting || !isfinite(seconds)) return;
    position=-1; // Never stamp a stroke with the old time during a seek.
    [self send:@"skip" time:[NSNumber numberWithDouble:seconds]];
}
- (void)stop {
    if (playing || starting) [self send:@"pause" time:nil];
    @synchronized (self) { generation++; }
    [uri release]; uri=nil;
    playing=starting=NO;
    position=-1;
}
@end
