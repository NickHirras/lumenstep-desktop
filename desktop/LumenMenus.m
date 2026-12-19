// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <glib-unix.h>
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSDisplayServer.h>
#include <gio/gio.h>
#include <libdbusmenu-glib/server.h>
#include <libdbusmenu-glib/menuitem.h>

#include <unistd.h>

#define MENU_PATH "/org/lumenstep/MenuBar"
#define REGISTRAR "com.canonical.AppMenu.Registrar"

@interface GSDisplayServer (LumenWayland)
- (BOOL)publishMenuService:(NSString *)service path:(NSString *)path forWindow:(int)win;
@end

// Dispatch the original menu item through AppKit, including responder-chain
// actions. Don't rely on an old index after a dynamic submenu changes.
static void activateItem(DbusmenuMenuitem *wire, guint time, gpointer data) {
    NSMenuItem *item=(NSMenuItem *)data;
    NSMenu *menu=[item menu];
    [menu update];
    NSInteger idx=[menu indexOfItem:item];
    if (menu && idx>=0 && [item isEnabled]) [menu performActionForItemAtIndex:idx];
}
static void releaseItem(gpointer data) { [(id)data release]; }

// The Wayland backend maps Control to AppKit Command.
static void shortcut(NSMenuItem *item, DbusmenuMenuitem *wire) {
    if (sel_isEqual([item action], @selector(lumenPasteFromHistory:))) {
        const char *keys[] = {"Super", "v", NULL};
        GVariant *combo = g_variant_new_strv(keys, 2);
        dbusmenu_menuitem_property_set_variant(wire, "shortcut",
            g_variant_new_array(G_VARIANT_TYPE("as"), &combo, 1));
        return;
    }
    NSString *key=[item keyEquivalent];
    if ([key length]!=1 || [key characterAtIndex:0]<33 || [key characterAtIndex:0]>126) return;
    NSUInteger flags=[item keyEquivalentModifierMask];
    const char *keys[5];
    int n=0;
    if (flags & NSControlKeyMask) keys[n++]="Control";
    if (flags & NSCommandKeyMask) keys[n++]=[GSCurrentServer() respondsToSelector:@selector(publishMenuService:path:forWindow:)] ? "Control" : "Alt";
    if ((flags & NSShiftKeyMask) || ![key isEqual:[key lowercaseString]]) keys[n++]="Shift";
    keys[n++]=[[key lowercaseString] UTF8String];
    GVariant *combo=g_variant_new_strv(keys,n);
    dbusmenu_menuitem_property_set_variant(wire,"shortcut",g_variant_new_array(G_VARIANT_TYPE("as"),&combo,1));
}

// Only accept a one-shot selection from the installed seat helper. An
// abstract socket has no filesystem state. Never expose a paste action or
// the selection itself on the shared menu/session bus.
@interface NSTextView (HistoryDestination)
- (id)lumenInsertionIdentity;
- (BOOL)lumenPrivate;
@end

static BOOL privateEditor(NSTextView *view) {
    if (![view isKindOfClass:[NSTextView class]]) return NO;
    if ([view isKindOfClass:NSClassFromString(@"NSSecureTextView")] ||
        [[view delegate] isKindOfClass:[NSSecureTextField class]] ||
        ([view respondsToSelector:@selector(lumenPrivate)] && [view lumenPrivate])) return YES;
    for (NSView *v=view; v; v=[v superview])
        if ([v isKindOfClass:[NSSecureTextField class]]) return YES;
    return NO;
}

static BOOL acceptsHistory(NSTextView *view) {
    return [view isKindOfClass:[NSTextView class]] && [view isEditable] &&
           ![view hasMarkedText] && !privateEditor(view);
}

@implementation NSTextView (HistoryCommand)
- (void)lumenPasteFromHistory:(id)sender {
    if (acceptsHistory(self)) {
        const char *out = getenv("LUMEN_OUT") ?: "/out";
        char *request = g_build_filename(out, "show-clipboard", NULL);
        int fd = open(request, O_WRONLY|O_CREAT|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK, 0600);
        if (fd >= 0) close(fd);
        g_free(request);
    }
}
@end

static uint64_t textRevision;
static NSInteger keyboardFocus;
@interface LMInsertion : NSObject {
@public
    NSTextView *view;
    NSWindow *window;
    id delegate, identity;
    NSRange range;
    uint64_t revision;
}
@end
@implementation LMInsertion
- (void)dealloc {
    [view release]; [window release]; [identity release]; [super dealloc];
}
@end

static gboolean insertHistory(int fd, GIOCondition flags, gpointer context) {
    LMInsertion *request=context;
    NSTextView *view=request->view;
    char bytes[65537];
    ssize_t n=recv(fd,bytes,sizeof(bytes),MSG_DONTWAIT);
    close(fd);
    if (n > 0 && n < sizeof(bytes) && [NSApp keyWindow]==request->window &&
        keyboardFocus==[request->window windowNumber] &&
        [request->window firstResponder]==view && [view window]==request->window &&
        [view delegate]==request->delegate && textRevision==request->revision &&
        NSEqualRanges(request->range,[view selectedRange]) && acceptsHistory(view) &&
        (!request->identity || [request->identity isEqual:[view lumenInsertionIdentity]])) {
        NSString *value=[[[NSString alloc] initWithBytes:bytes length:n encoding:NSUTF8StringEncoding] autorelease];
        if ([value length]) {
            [view breakUndoCoalescing];
            [view insertText:value];
            [view breakUndoCoalescing];
        }
    }
    [request release];
    return G_SOURCE_REMOVE;
}

static gboolean captureHistory(int listener, GIOCondition flags, gpointer unused) {
    int fd=accept4(listener,NULL,NULL,SOCK_NONBLOCK|SOCK_CLOEXEC);
    if (fd<0) return G_SOURCE_CONTINUE;
    struct ucred peer;
    socklen_t size=sizeof(peer);
    char path[64];
    struct stat actual, expected;
    const char *binary=getenv("LUMEN_INSTALLED")
        ? "/usr/lib/lumenstep/opt/LumenClipboard.app/clipboard-seat" : "/opt/LumenClipboard.app/clipboard-seat";
    if (getsockopt(fd,SOL_SOCKET,SO_PEERCRED,&peer,&size) || peer.uid!=getuid()) goto reject;
    snprintf(path,sizeof(path),"/proc/%d/exe",peer.pid);
    if (stat(path,&actual) || stat(binary,&expected) ||
        actual.st_dev!=expected.st_dev || actual.st_ino!=expected.st_ino) goto reject;
    NSWindow *window=[NSApp keyWindow];
    NSTextView *view=(id)[window firstResponder];
    if (privateEditor(view)) { send(fd,"X",1,MSG_NOSIGNAL); goto reject; }
    if (!acceptsHistory(view)) goto reject;
    LMInsertion *request=[LMInsertion new];
    request->window=[window retain];
    request->view=[view retain];
    request->delegate=[view delegate];
    request->range=[view selectedRange];
    request->revision=textRevision;
    if ([view respondsToSelector:@selector(lumenInsertionIdentity)]) {
        request->identity=[[view lumenInsertionIdentity] retain];
        if (!request->identity) { [request release]; goto reject; }
    }
    if (send(fd,"P",1,MSG_NOSIGNAL)!=1) { [request release]; goto reject; }
    g_unix_fd_add(fd,G_IO_IN|G_IO_HUP|G_IO_ERR,insertHistory,request);
    return G_SOURCE_CONTINUE;
reject:
    close(fd);
    return G_SOURCE_CONTINUE;
}

static void registerHistory(void) {
    int fd=socket(AF_UNIX,SOCK_SEQPACKET|SOCK_NONBLOCK|SOCK_CLOEXEC,0);
    if (fd<0) return;
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    int n=snprintf(addr.sun_path+1,sizeof(addr.sun_path)-1,"lumen-paste-%d",getpid());
    if (bind(fd,(void *)&addr,offsetof(struct sockaddr_un,sun_path)+1+n) || listen(fd,2)) {
        close(fd);
        return;
    }
    g_unix_fd_add(fd,G_IO_IN,captureHistory,NULL);
}

static void syncMenu(NSMenu *menu, DbusmenuMenuitem *parent) {
    if ([[menu title] isEqual:@"Edit"] && [menu indexOfItemWithTarget:nil andAction:@selector(lumenPasteFromHistory:)]<0) {
        for (NSMenuItem *item in [menu itemArray]) {
            if (sel_isEqual([item action], @selector(paste:))) {
                [menu insertItemWithTitle:@"Paste from History…" action:@selector(lumenPasteFromHistory:)
                            keyEquivalent:@"" atIndex:[menu indexOfItem:item]+1];
                break;
            }
        }
    }
    [menu update];
    GList *old=dbusmenu_menuitem_get_children(parent);
    NSArray *items=[menu itemArray];
    // Preserve the remote IDs and live GTK widgets while the structure is stable.
    BOOL replace=g_list_length(old)!=[items count];
    GList *link=old;
    for (NSMenuItem *item in items) {
        if (replace || g_object_get_data(link->data,"appkit-item")!=item) { replace=YES; break; }
        link=link->next;
    }
    if (replace) {
        GList *removed=dbusmenu_menuitem_take_children(parent);
        g_list_free_full(removed,g_object_unref);
    }
    link=dbusmenu_menuitem_get_children(parent);
    for (NSMenuItem *item in items) {
        DbusmenuMenuitem *wire;
        if (replace) {
            wire=dbusmenu_menuitem_new();
            g_object_set_data_full(G_OBJECT(wire),"appkit-item",[item retain],releaseItem);
            shortcut(item,wire);
            g_signal_connect(wire,"item-activated",G_CALLBACK(activateItem),item);
        } else {
            wire=link->data;
            link=link->next;
        }
        if ([item isSeparatorItem]) {
            dbusmenu_menuitem_property_set(wire,"type","separator");
        } else {
            NSString *label=[[item title] stringByReplacingOccurrencesOfString:@"_" withString:@"__"];
            dbusmenu_menuitem_property_set(wire,"label",[label UTF8String]);
            BOOL enabled=[item isEnabled];
            if (sel_isEqual([item action], @selector(lumenPasteFromHistory:)))
                enabled=acceptsHistory((id)[[NSApp keyWindow] firstResponder]);
            dbusmenu_menuitem_property_set_bool(wire,"enabled",enabled);
            if ([item submenu]) {
                dbusmenu_menuitem_property_set(wire,"children-display","submenu");
                syncMenu([item submenu],wire);
            } else if ([item state] || dbusmenu_menuitem_property_get(wire,"toggle-type") ||
                       ([item respondsToSelector:@selector(changesState)] && [item changesState])) {
                // GNUstep can declare a checkbox before it has ever been selected.
                dbusmenu_menuitem_property_set(wire,"toggle-type","checkmark");
                dbusmenu_menuitem_property_set_int(wire,"toggle-state",[item state]);
            }
        }
        if (replace) {
            dbusmenu_menuitem_child_append(parent,wire);
            g_object_unref(wire);
        }
    }
}

// Session review never dispatches Quit, closes a window or exports content.
// Native delegates can checkpoint privately or hold the session for review.
@interface NSObject (LumenSessionReview)
- (BOOL)lumenPrepareSessionExit;
- (BOOL)lumenValidateSessionExit;
+ (id)shared;
- (NSArray *)activities;
@end

static guint64 editRevision;
static BOOL sessionDelegateReady(id delegate, BOOL prepare) {
    // Preparing can write a checkpoint. Validation only samples live blockers
    // that may change without an edit, such as a new foreground PTY job.
    if (prepare && [delegate respondsToSelector:@selector(lumenPrepareSessionExit)])
        return [delegate lumenPrepareSessionExit];
    if (!prepare && [delegate respondsToSelector:@selector(lumenValidateSessionExit)])
        return [delegate lumenValidateSessionExit];
    return YES;
}

static void prepareSession(GDBusConnection *bus, const gchar *sender, const gchar *path,
                           const gchar *interface, const gchar *method, GVariant *args,
                           GDBusMethodInvocation *reply, gpointer data) {
    BOOL ready = ![NSApp modalWindow] && ![[[NSClassFromString(@"LMLifetime") shared] activities] count];
    BOOL prepare = !strcmp(method,"Prepare");
    id app = [NSApp delegate];
    if (ready) ready = sessionDelegateReady(app, prepare);
    for (NSWindow *window in [NSApp windows]) {
        if (!ready) break;
        if (![window isVisible] && ![window isMiniaturized]) continue;
        id owner = [window delegate];
        if (owner != app && !sessionDelegateReady(owner, prepare))
            ready = NO;
        if ([window isDocumentEdited] && ![owner respondsToSelector:@selector(lumenPrepareSessionExit)]
                && ![app respondsToSelector:@selector(lumenPrepareSessionExit)])
            ready = NO;
    }
    g_dbus_method_invocation_return_value(reply,g_variant_new("(bt)",ready,editRevision));
}

static void registerSession(GDBusConnection *bus) {
    static const GDBusInterfaceVTable vtable = { .method_call = prepareSession };
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(
        "<node><interface name='org.lumenstep.Session'>"
        "<method name='Prepare'><arg type='b' direction='out'/><arg type='t' direction='out'/></method>"
        "<method name='Validate'><arg type='b' direction='out'/><arg type='t' direction='out'/></method>"
        "</interface></node>",NULL);
    if (g_dbus_connection_register_object(bus,"/org/lumenstep/Session",node->interfaces[0],
                                           &vtable,NULL,NULL,NULL)) {
        gchar *name = g_strdup_printf("org.lumenstep.Session.p%d",getpid());
        g_bus_own_name_on_connection(bus,name,G_BUS_NAME_OWNER_FLAGS_DO_NOT_QUEUE,NULL,NULL,NULL,NULL);
        g_free(name);
    }
    g_dbus_node_info_unref(node);
}

@interface LumenMenus : NSObject {
    GDBusConnection *bus;
    DbusmenuServer *server;
    DbusmenuMenuitem *root;
    unsigned int registered;
    NSUInteger ticks;
}
@end
@implementation LumenMenus
+ (void)start {
    static LumenMenus *bridge;
    if (bridge) return;
    bridge=[self new];
    bridge->bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (!bridge->bus) return;
    registerSession(bridge->bus);
    registerHistory();
    [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(focusChanged:)
        name:@"LumenKeyboardFocus" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(changedSelection:)
        name:NSTextViewDidChangeSelectionNotification object:nil];
    for (NSString *event in [NSArray arrayWithObjects:NSTextDidChangeNotification, NSControlTextDidChangeNotification,
                              NSWindowWillCloseNotification, NSWindowDidBecomeKeyNotification,
                              @"LumenSessionRevisionChanged",nil])
        [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(edited:) name:event object:nil];
    bridge->server=dbusmenu_server_new(MENU_PATH);
    bridge->root=dbusmenu_menuitem_new();
    dbusmenu_server_set_root(bridge->server,bridge->root);
    [NSTimer scheduledTimerWithTimeInterval:.04 target:bridge selector:@selector(pump:)
        userInfo:nil repeats:YES];
}
- (void)focusChanged:(NSNotification *)notice { keyboardFocus=[[notice object] integerValue]; }
- (void)changedSelection:(NSNotification *)notice { textRevision++; }
- (void)edited:(NSNotification *)notice {
    editRevision++;
    if (![[notice name] isEqual:NSWindowDidBecomeKeyNotification]) textRevision++;
}
- (void)pump:(NSTimer *)timer {
    // Dispatch GDBus callbacks on the AppKit thread without starving user input.
    for (int n=0;n<32 && g_main_context_iteration(NULL,FALSE);n++) {}
    NSWindow *window=[NSApp keyWindow];
    if (!window || ![NSApp mainMenu]) return;
    GSDisplayServer *display=GSCurrentServer();
    if ([display respondsToSelector:@selector(publishMenuService:path:forWindow:)]) {
        if (++ticks%5) return;
        syncMenu([NSApp mainMenu],root);
        NSString *service=[NSString stringWithUTF8String:g_dbus_connection_get_unique_name(bus)];
        [display publishMenuService:service path:@MENU_PATH forWindow:(int)[window windowNumber]];
        return;
    }
    unsigned int xid=(unsigned int)(uintptr_t)[window windowRef];
    if (!xid || (registered==xid && ++ticks%10)) return;
    syncMenu([NSApp mainMenu],root);
    if (registered!=xid) {
        g_dbus_connection_call(bus,REGISTRAR,"/com/canonical/AppMenu/Registrar",
            REGISTRAR,"RegisterWindow",g_variant_new("(uo)",xid,MENU_PATH),
            NULL,G_DBUS_CALL_FLAGS_NONE,2000,NULL,NULL,NULL);
        registered=xid;
    }
}
@end
