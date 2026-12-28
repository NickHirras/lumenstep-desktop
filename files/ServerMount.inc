// SPDX-License-Identifier: GPL-2.0-or-later
// GIO owns the session mount, including keyring and SSH agent integration.
// Run its event loop on a worker. Only a prompt or the result crosses to AppKit.
#import "ServerAddress.inc"

@class FilesServer;
@protocol FilesServerOwner
- (void)serverPrompt:(FilesServer *)server;
- (void)serverFinished:(FilesServer *)server;
@end

@interface FilesServer : NSObject {
@public
    NSString *address, *host, *path, *failure;
    FilesTab *tab;
    NSString *origin;
    BOOL remember, browse;
    GMountOperation *operation;
    GAskPasswordFlags flags;
    NSString *message, *user, *domain;
    NSArray *choices, *shares;
    BOOL retry, useServerLogin;
@private
    id<FilesServerOwner> owner;
    GCancellable *cancel;
    NSCondition *condition;
    BOOL answered, accepted, done;
}
- (void)start:(id)target;
- (void)stop;
- (void)answer:(BOOL)allow;
@end

@implementation FilesServer
- (void)dealloc
{
    [address release]; [host release]; [path release]; [failure release];
    [tab release]; [origin release]; [condition release];
    [message release]; [user release]; [domain release]; [choices release]; [shares release];
    if (operation) g_object_unref(operation);
    if (cancel) g_object_unref(cancel);
    [super dealloc];
}

- (void)ask
{
    if (!g_cancellable_is_cancelled(cancel)) [owner serverPrompt:self];
}

- (void)answer:(BOOL)allow
{
    [condition lock];
    answered = YES;
    accepted = allow;
    [condition signal];
    [condition unlock];
}

- (void)stop
{
    owner = nil;
    if (!cancel) return;
    g_cancellable_cancel(cancel);
    [self answer:NO];
}

- (void)prompt
{
    [condition lock];
    answered = NO;
    [self performSelectorOnMainThread:@selector(ask) withObject:nil waitUntilDone:NO];
    while (!answered && !g_cancellable_is_cancelled(cancel)) [condition wait];
    BOOL allow = accepted && !g_cancellable_is_cancelled(cancel);
    [condition unlock];
    g_mount_operation_reply(operation, allow ? G_MOUNT_OPERATION_HANDLED : G_MOUNT_OPERATION_ABORTED);
}

static void askServerPassword(GMountOperation *op, const char *message, const char *user,
                              const char *domain, GAskPasswordFlags flags, gpointer data)
{
    FilesServer *server = data;
    // Browsing an SMB computer and opening the chosen share are separate
    // GVfs mounts. Offer the same login once, only for that share on this host.
    if (server->useServerLogin) {
        server->useServerLogin = NO;
        g_mount_operation_reply(op, G_MOUNT_OPERATION_HANDLED);
        return;
    }
    server->retry = server->user != nil;
    server->flags = flags;
    [server->user release]; server->user = [[NSString alloc] initWithUTF8String:user ?: ""];
    [server->domain release]; server->domain = [[NSString alloc] initWithUTF8String:domain ?: ""];
    [server->message release]; server->message = [[NSString alloc] initWithUTF8String:message ?: ""];
    [server->choices release]; server->choices = nil;
    [server prompt];
}

static void askServerQuestion(GMountOperation *op, const char *message, const char **options, gpointer data)
{
    FilesServer *server = data;
    [server->message release]; server->message = [[NSString alloc] initWithUTF8String:message ?: ""];
    NSMutableArray *titles = [NSMutableArray array];
    for (int i = 0; options[i]; i++) [titles addObject:[NSString stringWithUTF8String:options[i]]];
    [server->choices release]; server->choices = [titles copy];
    [server prompt];
}

static void serverMounted(GObject *source, GAsyncResult *result, gpointer data)
{
    FilesServer *server = data;
    GError *error = NULL;
    if (!g_file_mount_enclosing_volume_finish(G_FILE(source), result, &error) &&
        !g_error_matches(error, G_IO_ERROR, G_IO_ERROR_ALREADY_MOUNTED)) {
        if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_PERMISSION_DENIED))
            server->failure = @"Check your user name, password and permission to open this folder.";
        else if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_NOT_SUPPORTED))
            server->failure = @"This computer can’t connect to that kind of server. Try another connection type.";
        else
            server->failure = @"Check the server address, shared folder and network connection, then try again.";
    }
    g_clear_error(&error);
    server->done = YES;
}

- (void)finish
{
    [owner serverFinished:self];
}

// A server alone is a GVfs browser without a FUSE path. Take only folder
// names from it. Never follow an advertised address to a different host.
- (void)listShares:(GFile *)file
{
    GFileEnumerator *list = g_file_enumerate_children(file, G_FILE_ATTRIBUTE_STANDARD_NAME,
        G_FILE_QUERY_INFO_NOFOLLOW_SYMLINKS, cancel, NULL);
    NSMutableArray *names = [NSMutableArray array];
    if (list) {
        GFileInfo *info;
        while ((info = g_file_enumerator_next_file(list, cancel, NULL))) {
            NSString *name = [NSString stringWithUTF8String:g_file_info_get_name(info)];
            if ([name length] && ![name hasSuffix:@"$"] && ![name isEqual:@"."] && ![name isEqual:@".."] &&
                ![name containsString:@"/"] && ![name containsString:@"\\"] &&
                [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound)
                [names addObject:name];
            g_object_unref(info);
        }
        g_object_unref(list);
    }
    if ([names count]) shares = [[names sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)] retain];
    else failure = @"No shared folders were listed. Try entering the full address, such as office/Shared.";
}

- (void)mount
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    GMainContext *context = g_main_context_new();
    g_main_context_push_thread_default(context);
    GFile *file = g_file_new_for_uri([address UTF8String]);
    if (!operation) operation = g_mount_operation_new();
    g_signal_connect(operation, "ask-password", G_CALLBACK(askServerPassword), self);
    g_signal_connect(operation, "ask-question", G_CALLBACK(askServerQuestion), self);
    g_file_mount_enclosing_volume(file, G_MOUNT_MOUNT_NONE, operation, cancel, serverMounted, self);
    while (!done) g_main_context_iteration(context, TRUE);
    g_signal_handlers_disconnect_by_data(operation, self);
    if (!failure && browse && !g_cancellable_is_cancelled(cancel)) {
        [self listShares:file];
    } else if (!failure && !g_cancellable_is_cancelled(cancel)) {
        // The FUSE export may follow the mount reply by a few moments.
        for (int i = 0; i < 30 && !g_cancellable_is_cancelled(cancel); i++) {
            gchar *local = g_file_get_path(file);
            if (local) {
                path = [[NSString alloc] initWithUTF8String:local];
                g_free(local);
                break;
            }
            g_usleep(100000);
        }
        if (!path) failure = @"The server answered, but its folder can’t be shown here. Try again, or restart the computer.";
        else if (g_file_query_file_type(file, G_FILE_QUERY_INFO_NONE, cancel) != G_FILE_TYPE_DIRECTORY)
            failure = @"The server connected. Check the folder name and your permission to open it.";
    }
    g_object_unref(file);
    g_main_context_pop_thread_default(context);
    g_main_context_unref(context);
    [self performSelectorOnMainThread:@selector(finish) withObject:nil waitUntilDone:NO];
    [pool drain];
}

- (void)start:(id)target
{
    owner = target;
    condition = [NSCondition new];
    cancel = g_cancellable_new();
    [NSThread detachNewThreadSelector:@selector(mount) toTarget:self withObject:nil];
}
@end
