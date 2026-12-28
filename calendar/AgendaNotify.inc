// SPDX-License-Identifier: GPL-2.0-or-later
// A reminder as a desktop notification, through org.freedesktop.Notifications. The shell
// decides how and when it shows: per-app settings, Do Not Disturb and the lock screen are its.
#include <gio/gio.h>

#define NOTIFY_NAME "org.freedesktop.Notifications"
#define NOTIFY_PATH "/org/freedesktop/Notifications"

// The one process that owns this name gives the alerts. The bus keeps the others in a queue and
// hands the name on when its owner leaves, however it leaves.
#define REMINDERS_NAME "org.lumenstep.calendar.Reminders"
#define REMINDERS_PATH "/org/lumenstep/calendar/Reminders"
static const char remindersInterface[]=
    "<node><interface name='" REMINDERS_NAME "'>"
    "<method name='Waiting'><arg type='s' direction='out'/></method>"
    "<method name='Answer'><arg type='s' direction='in'/><arg type='s' direction='in'/></method>"
    "<signal name='Changed'><arg type='s'/></signal></interface></node>";

// The bus may answer late, so all of it is on one thread that sleeps until there is something
// to do. What it hears reaches the target on the main thread:
//   - (void)ownsReminders:(NSNumber *)owner;          this process gives the alerts, or another does
//   - (void)remindersWaiting:(NSString *)list;        what the owner last published
//   - (void)reminderAnswered:(NSDictionary *)answer;  token or id, action: open, snooze or dismiss
//   - (void)remindersLeftBus;                         the session's bus is gone
@interface AgendaNotifier : NSObject {
    id target;
    GMainContext *context;
    GDBusConnection *bus;           // the thread's own from here on
    NSMutableDictionary *tokens;    // the shell's number for a notification: our token
    NSString *published;
    BOOL owner;
}
- (id)initWithTarget:(id)object;
- (void)postToken:(NSString *)token title:(NSString *)title body:(NSString *)body snooze:(BOOL)snooze;
- (void)withdrawToken:(NSString *)token;
- (void)publish:(NSString *)list;
- (void)answer:(NSString *)identifier action:(NSString *)action;
- (void)withdrawAll;    // before leaving: the shell can't pass an answer to a process that is gone
@end

@implementation AgendaNotifier
- (id)initWithTarget:(id)object {
    if ((self=[super init])) {
        target=object;
        tokens=[NSMutableDictionary new];
        context=g_main_context_new();
        [NSThread detachNewThreadSelector:@selector(listen) toTarget:self withObject:nil];
    }
    return self;
}

- (void)tell:(SEL)selector with:(id)object {
    [target performSelectorOnMainThread:selector withObject:object waitUntilDone:NO];
}

- (void)heard:(guint32)number action:(NSString *)action {
    NSNumber *key=[NSNumber numberWithUnsignedInt:number];
    NSString *token=[[[tokens objectForKey:key] retain] autorelease];
    if (!token) return;
    [tokens removeObjectForKey:key];
    if (action) [self tell:@selector(reminderAnswered:) with:
        [NSDictionary dictionaryWithObjectsAndKeys:token,@"token",action,@"action",nil]];
}

static void reminderSignal(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                           const gchar *name,GVariant *params,gpointer data) {
    guint32 number=0, reason=0;
    const gchar *action=NULL;
    if (!strcmp(name,"ActionInvoked") && g_variant_is_of_type(params,G_VARIANT_TYPE("(us)"))) {
        g_variant_get(params,"(u&s)",&number,&action);
        [(AgendaNotifier *)data heard:number action:!strcmp(action,"snooze")?@"snooze":@"open"];
    } else if (!strcmp(name,"NotificationClosed") && g_variant_is_of_type(params,G_VARIANT_TYPE("(uu)"))) {
        g_variant_get(params,"(uu)",&number,&reason);
        // Only a person's dismissal is an answer. An alert the shell turned away or dropped
        // because of its settings still waits in Calendar's window.
        [(AgendaNotifier *)data heard:number action:reason==2?@"dismiss":nil];
    }
}

static void remindersCall(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                          const gchar *method,GVariant *params,GDBusMethodInvocation *call,gpointer data) {
    AgendaNotifier *self=data;
    if (!strcmp(method,"Waiting")) {
        g_dbus_method_invocation_return_value(call,g_variant_new("(s)",[self->published?:@"" UTF8String]));
        return;
    }
    const gchar *identifier, *action;
    g_variant_get(params,"(&s&s)",&identifier,&action);
    [self tell:@selector(reminderAnswered:) with:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSString stringWithUTF8String:identifier],@"id",[NSString stringWithUTF8String:action],@"action",nil]];
    g_dbus_method_invocation_return_value(call,NULL);
}

static void remindersOwned(GDBusConnection *bus,const gchar *name,gpointer data) {
    AgendaNotifier *self=data;
    self->owner=YES;
    [self tell:@selector(ownsReminders:) with:[NSNumber numberWithBool:YES]];
}

static void remindersNotOwned(GDBusConnection *bus,const gchar *name,gpointer data) {
    AgendaNotifier *self=data;
    self->owner=NO;
    if (bus) [self tell:@selector(ownsReminders:) with:[NSNumber numberWithBool:NO]];
}

static void remindersChangedSignal(GDBusConnection *bus,const gchar *sender,const gchar *path,const gchar *interface,
                                   const gchar *name,GVariant *params,gpointer data) {
    AgendaNotifier *self=data;
    const gchar *list;
    if (self->owner || !g_variant_is_of_type(params,G_VARIANT_TYPE("(s)"))) return;
    g_variant_get(params,"(&s)",&list);
    [self tell:@selector(remindersWaiting:) with:[NSString stringWithUTF8String:list]];
}

static void remindersRead(GObject *source,GAsyncResult *result,gpointer data) {
    GVariant *reply=g_dbus_connection_call_finish(G_DBUS_CONNECTION(source),result,NULL);
    if (!reply) return;
    remindersChangedSignal(NULL,NULL,NULL,NULL,NULL,reply,data);
    g_variant_unref(reply);
}

// Another process has the name: what waits there is shown here too.
static void remindersAppeared(GDBusConnection *bus,const gchar *name,const gchar *unique,gpointer data) {
    if (!strcmp(unique,g_dbus_connection_get_unique_name(bus))) return;
    g_dbus_connection_call(bus,REMINDERS_NAME,REMINDERS_PATH,REMINDERS_NAME,"Waiting",NULL,G_VARIANT_TYPE("(s)"),
        G_DBUS_CALL_FLAGS_NO_AUTO_START,5000,NULL,remindersRead,data);
}

static void remindersClosed(GDBusConnection *bus,gboolean vanished,GError *error,gpointer data) {
    [(AgendaNotifier *)data tell:@selector(remindersLeftBus) with:nil];
}

- (void)listen {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    g_main_context_push_thread_default(context);
    // Without a session bus GLib would try to start one.
    if (getenv("DBUS_SESSION_BUS_ADDRESS")) bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus,FALSE);
        g_signal_connect(bus,"closed",G_CALLBACK(remindersClosed),self);
        g_dbus_connection_signal_subscribe(bus,NOTIFY_NAME,NOTIFY_NAME,NULL,NOTIFY_PATH,NULL,
            G_DBUS_SIGNAL_FLAGS_NONE,reminderSignal,self,NULL);
        g_dbus_connection_signal_subscribe(bus,REMINDERS_NAME,REMINDERS_NAME,"Changed",REMINDERS_PATH,NULL,
            G_DBUS_SIGNAL_FLAGS_NONE,remindersChangedSignal,self,NULL);
        static const GDBusInterfaceVTable calls={.method_call=remindersCall};
        GDBusNodeInfo *node=g_dbus_node_info_new_for_xml(remindersInterface,NULL);
        g_dbus_connection_register_object(bus,REMINDERS_PATH,node->interfaces[0],&calls,self,NULL,NULL);
        g_bus_own_name_on_connection(bus,REMINDERS_NAME,G_BUS_NAME_OWNER_FLAGS_NONE,remindersOwned,remindersNotOwned,self,NULL);
        g_bus_watch_name_on_connection(bus,REMINDERS_NAME,G_BUS_NAME_WATCHER_FLAGS_NONE,remindersAppeared,NULL,self,NULL);
    } else [self tell:@selector(ownsReminders:) with:[NSNumber numberWithBool:YES]];
    for (;;) {
        g_main_context_iteration(context,TRUE);
        [pool release]; pool=[NSAutoreleasePool new];
    }
}

- (void)send:(NSArray *)job {
    if (!bus) return;
    NSString *kind=[job objectAtIndex:0], *token=[job objectAtIndex:1];
    if ([kind isEqual:@"publish"]) {
        [published autorelease]; published=[token copy];
        g_dbus_connection_emit_signal(bus,NULL,REMINDERS_PATH,REMINDERS_NAME,"Changed",
            g_variant_new("(s)",[published UTF8String]),NULL);
        return;
    }
    if ([kind isEqual:@"answer"]) {
        g_dbus_connection_call(bus,REMINDERS_NAME,REMINDERS_PATH,REMINDERS_NAME,"Answer",
            g_variant_new("(ss)",[token UTF8String],[[job objectAtIndex:2] UTF8String]),NULL,
            G_DBUS_CALL_FLAGS_NO_AUTO_START,5000,NULL,NULL,NULL);
        return;
    }
    for (NSNumber *number in [tokens allKeysForObject:token]) {
        g_dbus_connection_call(bus,NOTIFY_NAME,NOTIFY_PATH,NOTIFY_NAME,"CloseNotification",
            g_variant_new("(u)",[number unsignedIntValue]),NULL,G_DBUS_CALL_FLAGS_NO_AUTO_START,2000,NULL,NULL,NULL);
        [tokens removeObjectForKey:number];
    }
    if (![kind isEqual:@"post"]) return;
    GVariantBuilder actions, hints;
    g_variant_builder_init(&actions,G_VARIANT_TYPE_STRING_ARRAY);
    g_variant_builder_add(&actions,"s","default"); g_variant_builder_add(&actions,"s","Open");
    if ([job count]>4) {
        g_variant_builder_add(&actions,"s","snooze"); g_variant_builder_add(&actions,"s","Snooze 5 Minutes");
    }
    g_variant_builder_init(&hints,G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&hints,"{sv}","desktop-entry",g_variant_new_string("org.lumenstep.calendar"));
    g_variant_builder_add(&hints,"{sv}","x-lumenstep-reminder",g_variant_new_string([token UTF8String]));
    GError *error=NULL;
    GVariant *reply=g_dbus_connection_call_sync(bus,NOTIFY_NAME,NOTIFY_PATH,NOTIFY_NAME,"Notify",
        g_variant_new("(susssasa{sv}i)","Calendar",0,"",[[job objectAtIndex:2] UTF8String],
            [[job objectAtIndex:3] UTF8String],&actions,&hints,-1),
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

- (void)postToken:(NSString *)token title:(NSString *)title body:(NSString *)body snooze:(BOOL)snooze {
    [self run:[NSArray arrayWithObjects:@"post",token,title,body,snooze?@"snooze":nil,nil]];
}
- (void)withdrawToken:(NSString *)token { [self run:[NSArray arrayWithObjects:@"withdraw",token,nil]]; }
- (void)publish:(NSString *)list { [self run:[NSArray arrayWithObjects:@"publish",list,nil]]; }
- (void)answer:(NSString *)identifier action:(NSString *)action {
    [self run:[NSArray arrayWithObjects:@"answer",identifier,action,nil]];
}

static gboolean remindersWithdraw(gpointer data) {
    void **work=data;
    AgendaNotifier *self=work[0];
    if (self->bus) {
        for (NSString *token in [NSSet setWithArray:[self->tokens allValues]])
            [self send:[NSArray arrayWithObjects:@"withdraw",token,nil]];
        g_dbus_connection_flush_sync(self->bus,NULL,NULL);
    }
    g_async_queue_push(work[1],self);
    return G_SOURCE_REMOVE;
}
- (void)withdrawAll {
    // Both live as long as the process, which is about to end. A bus that does not answer holds it for a second at most.
    void **work=g_new(void *,2);
    work[0]=self; work[1]=g_async_queue_new();
    GSource *source=g_idle_source_new();
    g_source_set_priority(source,G_PRIORITY_DEFAULT);
    g_source_set_callback(source,remindersWithdraw,work,NULL);
    g_source_attach(source,context);
    g_async_queue_timeout_pop(work[1],G_USEC_PER_SEC);
}
@end
