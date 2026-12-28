// SPDX-License-Identifier: GPL-2.0-or-later
// A reminder as a desktop notification, through org.freedesktop.Notifications. The shell
// decides how and when it shows: per-app settings, Do Not Disturb and the lock screen are its.
#include <gio/gio.h>

#define NOTIFY_NAME "org.freedesktop.Notifications"
#define NOTIFY_PATH "/org/freedesktop/Notifications"

// The bus may answer late, so all of it is on one thread that sleeps until there is something
// to do. The answer to a notification reaches the target on the main thread:
//   - (void)reminderAnswered:(NSDictionary *)answer;   token, action: open, snooze or dismiss
@interface AgendaNotifier : NSObject {
    id target;
    GMainContext *context;
    GDBusConnection *bus;           // the thread's own from here on
    NSMutableDictionary *tokens;    // the shell's number for a notification: our token
}
- (id)initWithTarget:(id)owner;
- (void)postToken:(NSString *)token title:(NSString *)title body:(NSString *)body;
- (void)withdrawToken:(NSString *)token;
@end

@implementation AgendaNotifier
- (id)initWithTarget:(id)owner {
    if ((self=[super init])) {
        target=owner;
        tokens=[NSMutableDictionary new];
        context=g_main_context_new();
        [NSThread detachNewThreadSelector:@selector(listen) toTarget:self withObject:nil];
    }
    return self;
}

- (void)answer:(guint32)number action:(NSString *)action {
    NSNumber *key=[NSNumber numberWithUnsignedInt:number];
    NSString *token=[[[tokens objectForKey:key] retain] autorelease];
    if (!token) return;
    [tokens removeObjectForKey:key];
    if (action) [target performSelectorOnMainThread:@selector(reminderAnswered:) withObject:
        [NSDictionary dictionaryWithObjectsAndKeys:token,@"token",action,@"action",nil] waitUntilDone:NO];
}

static void reminderSignal(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                           const gchar *name,GVariant *params,gpointer data) {
    guint32 number=0, reason=0;
    const gchar *action=NULL;
    if (!strcmp(name,"ActionInvoked") && g_variant_is_of_type(params,G_VARIANT_TYPE("(us)"))) {
        g_variant_get(params,"(u&s)",&number,&action);
        [(AgendaNotifier *)data answer:number action:!strcmp(action,"snooze")?@"snooze":@"open"];
    } else if (!strcmp(name,"NotificationClosed") && g_variant_is_of_type(params,G_VARIANT_TYPE("(uu)"))) {
        g_variant_get(params,"(uu)",&number,&reason);
        // Only a person's dismissal is an answer. An alert the shell turned away or dropped
        // because of its settings still waits in Calendar's window.
        [(AgendaNotifier *)data answer:number action:reason==2?@"dismiss":nil];
    }
}

- (void)listen {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    g_main_context_push_thread_default(context);
    // Without a session bus GLib would try to start one.
    if (getenv("DBUS_SESSION_BUS_ADDRESS")) bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus,FALSE);
        g_dbus_connection_signal_subscribe(bus,NOTIFY_NAME,NOTIFY_NAME,NULL,NOTIFY_PATH,NULL,
            G_DBUS_SIGNAL_FLAGS_NONE,reminderSignal,self,NULL);
    }
    for (;;) {
        g_main_context_iteration(context,TRUE);
        [pool release]; pool=[NSAutoreleasePool new];
    }
}

- (void)send:(NSArray *)job {
    if (!bus) return;
    NSString *token=[job objectAtIndex:0];
    for (NSNumber *number in [tokens allKeysForObject:token]) {
        g_dbus_connection_call(bus,NOTIFY_NAME,NOTIFY_PATH,NOTIFY_NAME,"CloseNotification",
            g_variant_new("(u)",[number unsignedIntValue]),NULL,G_DBUS_CALL_FLAGS_NO_AUTO_START,2000,NULL,NULL,NULL);
        [tokens removeObjectForKey:number];
    }
    if ([job count]<3) return;
    GVariantBuilder actions, hints;
    g_variant_builder_init(&actions,G_VARIANT_TYPE_STRING_ARRAY);
    g_variant_builder_add(&actions,"s","default"); g_variant_builder_add(&actions,"s","Open");
    g_variant_builder_add(&actions,"s","snooze"); g_variant_builder_add(&actions,"s","Snooze 5 Minutes");
    g_variant_builder_init(&hints,G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&hints,"{sv}","desktop-entry",g_variant_new_string("org.lumenstep.calendar"));
    g_variant_builder_add(&hints,"{sv}","x-lumenstep-reminder",g_variant_new_string([token UTF8String]));
    GError *error=NULL;
    GVariant *reply=g_dbus_connection_call_sync(bus,NOTIFY_NAME,NOTIFY_PATH,NOTIFY_NAME,"Notify",
        g_variant_new("(susssasa{sv}i)","Calendar",0,"",[[job objectAtIndex:1] UTF8String],
            [[job objectAtIndex:2] UTF8String],&actions,&hints,-1),
        G_VARIANT_TYPE("(u)"),G_DBUS_CALL_FLAGS_NO_AUTO_START,5000,NULL,&error);
    if (!reply) {
        NSLog(@"Calendar reminder is shown in its window only: %s",error->message);
        g_error_free(error);
        return;
    }
    guint32 number=0;
    g_variant_get(reply,"(u)",&number);
    g_variant_unref(reply);
    [tokens setObject:token forKey:[NSNumber numberWithUnsignedInt:number]];
}

typedef struct { AgendaNotifier *notifier; NSArray *job; } ReminderJob;
static gboolean reminderJob(gpointer data) {
    ReminderJob *work=data;
    [work->notifier send:work->job];
    return G_SOURCE_REMOVE;
}
static void reminderJobDone(gpointer data) {
    [((ReminderJob *)data)->job release];
    g_free(data);
}
- (void)run:(NSArray *)job {
    ReminderJob *work=g_new0(ReminderJob,1);
    work->notifier=self; work->job=[job retain];
    // Not g_main_context_invoke, which would run a job on this thread before the other one is ready.
    GSource *source=g_idle_source_new();
    g_source_set_priority(source,G_PRIORITY_DEFAULT);
    g_source_set_callback(source,reminderJob,work,reminderJobDone);
    g_source_attach(source,context);
    g_source_unref(source);
}

- (void)postToken:(NSString *)token title:(NSString *)title body:(NSString *)body {
    [self run:[NSArray arrayWithObjects:token,title,body,nil]];
}
- (void)withdrawToken:(NSString *)token { [self run:[NSArray arrayWithObject:token]]; }
@end
