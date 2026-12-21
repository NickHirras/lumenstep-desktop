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
#include <objc/runtime.h>
#import "../kit/LumenKit.h"

#define MENU_PATH "/org/lumenstep/MenuBar"
#define REGISTRAR "com.canonical.AppMenu.Registrar"

@interface GSDisplayServer (LumenWayland)
- (BOOL)publishMenuService:(NSString *)service path:(NSString *)path forWindow:(int)win;
- (BOOL)activateWindow:(int)win token:(NSString *)token;
@end

@interface NSObject (LumenApplicationActivation)
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options;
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
    if (sel_isEqual([item action], @selector(lumenQuickInsert:))) {
        const char *keys[] = {"Super", "period", NULL};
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
- (void)lumenQuickInsert:(id)sender;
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
- (void)lumenQuickInsert:(id)sender {
    if (acceptsHistory(self)) {
        const char *out = getenv("LUMEN_OUT") ?: "/out";
        char *request = g_build_filename(out, "show-quick-insert", NULL);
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

static gboolean captureQuickInsert(int listener, GIOCondition flags, gpointer unused) {
    int fd=accept4(listener,NULL,NULL,SOCK_NONBLOCK|SOCK_CLOEXEC);
    if (fd<0) return G_SOURCE_CONTINUE;
    struct ucred peer;
    socklen_t size=sizeof(peer);
    char path[64];
    struct stat actual, expected;
    const char *binary=getenv("LUMEN_INSTALLED")
        ? "/usr/lib/lumenstep/opt/LumenQuickInsert.app/LumenQuickInsert"
        : "/opt/LumenQuickInsert.app/LumenQuickInsert";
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
    int32_t reply[5] = { (int32_t)'P', 0, 0, 0, 0 };
    NSLayoutManager *layout = [view layoutManager];
    NSTextContainer *container = [view textContainer];
    if (layout && container) {
        NSUInteger caret = MIN(request->range.location, [[view string] length]);
        NSRect r = [layout insertionPointRectForCharacterIndex:caret inTextContainer:container];
        NSPoint origin = [view textContainerOrigin];
        r = NSOffsetRect(r, origin.x, origin.y);
        NSRect wr = [view convertRect:r toView:nil];
        reply[1] = (int32_t)lround(NSMinX(wr));
        reply[2] = (int32_t)lround(NSMinY(wr));
        reply[3] = (int32_t)lround(NSWidth(wr));
        reply[4] = (int32_t)lround(NSHeight(wr));
    }
    if (send(fd,reply,sizeof(reply),MSG_NOSIGNAL)!=sizeof(reply)) { [request release]; goto reject; }
    g_unix_fd_add(fd,G_IO_IN|G_IO_HUP|G_IO_ERR,insertHistory,request);
    return G_SOURCE_CONTINUE;
reject:
    close(fd);
    return G_SOURCE_CONTINUE;
}

static void registerQuickInsert(void) {
    int fd=socket(AF_UNIX,SOCK_SEQPACKET|SOCK_NONBLOCK|SOCK_CLOEXEC,0);
    if (fd<0) return;
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    int n=snprintf(addr.sun_path+1,sizeof(addr.sun_path)-1,"lumen-quick-insert-%d",getpid());
    if (bind(fd,(void *)&addr,offsetof(struct sockaddr_un,sun_path)+1+n) || listen(fd,2)) {
        close(fd);
        return;
    }
    g_unix_fd_add(fd,G_IO_IN,captureQuickInsert,NULL);
}

static IMP origAddMenuIMP, origActivateIMP, origPaneDrawRectIMP;

static NSTextView *lmTextMenuEditor(id self) {
    Ivar ivar = class_getInstanceVariable([self class], "editor");
    id ed = ivar ? object_getIvar(self, ivar) : nil;
    return [ed isKindOfClass:[NSTextView class]] ? (NSTextView *)ed : nil;
}

static id lmQuickInsertAddMenu(id self, SEL _cmd, NSMenu *menu, NSArray *commands, NSPoint point) {
    NSTextView *editor = lmTextMenuEditor(self);
    if (!editor) {
        id fr = [[NSApp keyWindow] firstResponder];
        if ([fr isKindOfClass:[NSTextView class]]) editor = (NSTextView *)fr;
    }
    if (menu && [menu indexOfItemWithTarget:nil andAction:@selector(lumenQuickInsert:)] < 0) {
        NSInteger histIdx = -1;
        for (NSInteger i = 0; i < [menu numberOfItems]; i++) {
            NSMenuItem *it = [menu itemAtIndex:i];
            if (sel_isEqual([it action], @selector(lumenPasteFromHistory:))) {
                histIdx = i;
                break;
            }
            if (sel_isEqual([it action], @selector(lumenQuickInsert:))) {
                histIdx = -2;
                break;
            }
        }
        if (histIdx >= 0) {
            NSMenuItem *qi = [[[NSMenuItem alloc] initWithTitle:@"Quick Insert…"
                action:@selector(lumenQuickInsert:) keyEquivalent:@""] autorelease];
            [qi setEnabled:acceptsHistory(editor)];
            [menu insertItem:qi atIndex:histIdx + 1];
        }
    }
    NSArray *patchedCommands = commands;
    if (commands) {
        NSInteger histIdx = -1;
        BOOL hasQI = NO;
        for (NSUInteger i = 0; i < [commands count]; i++) {
            NSMenuItem *it = [commands objectAtIndex:i];
            if (sel_isEqual([it action], @selector(lumenQuickInsert:))) { hasQI = YES; break; }
            if (sel_isEqual([it action], @selector(lumenPasteFromHistory:))) histIdx = (NSInteger)i;
        }
        if (!hasQI && histIdx >= 0) {
            NSMutableArray *mut = [[commands mutableCopy] autorelease];
            NSMenuItem *qi = [[[NSMenuItem alloc] initWithTitle:@"Quick Insert…"
                action:@selector(lumenQuickInsert:) keyEquivalent:@""] autorelease];
            [qi setEnabled:acceptsHistory(editor)];
            [mut insertObject:qi atIndex:(NSUInteger)(histIdx + 1)];
            patchedCommands = mut;
        }
    }
    typedef id (*AddMenuFn)(id, SEL, NSMenu *, NSArray *, NSPoint);
    return ((AddMenuFn)origAddMenuIMP)(self, _cmd, menu, patchedCommands, point);
}

static void lmQuickInsertActivate(id self, SEL _cmd, id pane, BOOL keyboard) {
    if (pane && [pane respondsToSelector:@selector(accessibilitySelectedChildren)]) {
        NSArray *sel = [pane performSelector:@selector(accessibilitySelectedChildren)];
        if ([sel count] == 1) {
            NSMenuItem *item = [sel objectAtIndex:0];
            if ([item isKindOfClass:[NSMenuItem class]] && [item isEnabled] &&
                sel_isEqual([item action], @selector(lumenQuickInsert:)) && ![item menu]) {
                NSTextView *editor = lmTextMenuEditor(self);
                if ([self respondsToSelector:@selector(dismiss:)]) {
                    [self performSelector:@selector(dismiss:) withObject:nil];
                }
                if (editor && acceptsHistory(editor)) [editor lumenQuickInsert:nil];
                return;
            }
        }
    }
    typedef void (*ActivateFn)(id, SEL, id, BOOL);
    ((ActivateFn)origActivateIMP)(self, _cmd, pane, keyboard);
}

static void lmQuickInsertPaneDrawRect(id self, SEL _cmd, NSRect dirty) {
    typedef void (*DrawFn)(id, SEL, NSRect);
    ((DrawFn)origPaneDrawRectIMP)(self, _cmd, dirty);
    if (![self respondsToSelector:@selector(accessibilityChildren)] ||
        ![self respondsToSelector:@selector(rowY:)]) return;
    NSArray *items = [self performSelector:@selector(accessibilityChildren)];
    NSArray *selectedItems = [self respondsToSelector:@selector(accessibilitySelectedChildren)]
        ? [self performSelector:@selector(accessibilitySelectedChildren)] : nil;
    id selectedItem = [selectedItems count] ? [selectedItems objectAtIndex:0] : nil;
    typedef CGFloat (*RowYFn)(id, SEL, NSInteger);
    RowYFn rowY = (RowYFn)[self methodForSelector:@selector(rowY:)];
    if (!rowY) return;
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([(NSView *)self bounds]);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSInsetRect([(NSView *)self bounds], 0, 4));
    for (NSInteger i = 0; i < (NSInteger)[items count]; i++) {
        NSMenuItem *item = [items objectAtIndex:(NSUInteger)i];
        if (![item isKindOfClass:[NSMenuItem class]] ||
            !sel_isEqual([item action], @selector(lumenQuickInsert:))) continue;
        CGFloat y = rowY(self, @selector(rowY:), i);
        BOOL hot = (item == selectedItem) && [item isEnabled];
        unsigned int scColor = hot ? p.ink : ([item isEnabled] ? p.muted : p.disabledText);
        LMDrawLabel(@"Super+.", NSMakeRect(w - 72, y + 8, 66, LMTypeCaptionSize + 6),
                    LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight), LMRawColor(scColor));
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void installQuickInsertContextMenus(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class menuClass = NSClassFromString(@"LMTextMenu");
    Class paneClass = NSClassFromString(@"LMTextMenuPane");
    if (!menuClass || !paneClass) return;
    Method mAdd = class_getInstanceMethod(menuClass, @selector(addMenu:commands:at:));
    Method mAct = class_getInstanceMethod(menuClass, @selector(activate:keyboard:));
    Method mDraw = class_getInstanceMethod(paneClass, @selector(drawRect:));
    if (!mAdd || !mAct || !mDraw) return;
    origAddMenuIMP = method_setImplementation(mAdd, (IMP)lmQuickInsertAddMenu);
    origActivateIMP = method_setImplementation(mAct, (IMP)lmQuickInsertActivate);
    origPaneDrawRectIMP = method_setImplementation(mDraw, (IMP)lmQuickInsertPaneDrawRect);
    installed = YES;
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
    if ([[menu title] isEqual:@"Edit"] && [menu indexOfItemWithTarget:nil andAction:@selector(lumenQuickInsert:)]<0) {
        NSInteger afterIdx = [menu indexOfItemWithTarget:nil andAction:@selector(lumenPasteFromHistory:)];
        if (afterIdx < 0) afterIdx = [menu indexOfItemWithTarget:nil andAction:@selector(paste:)];
        if (afterIdx >= 0) {
            [menu insertItemWithTitle:@"Quick Insert…" action:@selector(lumenQuickInsert:)
                        keyEquivalent:@"" atIndex:afterIdx+1];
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
            if (sel_isEqual([item action], @selector(lumenPasteFromHistory:)) ||
                sel_isEqual([item action], @selector(lumenQuickInsert:)))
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

static const gchar * const kApplicationXML =
    "<node><interface name='org.freedesktop.Application'>"
    "<method name='Activate'><arg type='a{sv}' name='platform_data' direction='in'/></method>"
    "<method name='Open'><arg type='as' name='uris' direction='in'/><arg type='a{sv}' name='platform_data' direction='in'/></method>"
    "<method name='ActivateAction'><arg type='s' name='action_name' direction='in'/><arg type='av' name='parameter' direction='in'/><arg type='a{sv}' name='platform_data' direction='in'/></method>"
    "</interface></node>";

static gchar *applicationObjectPath(const char *appID) {
    GString *s = g_string_new("/");
    for (const char *p = appID; *p; p++) {
        if (*p == '.') g_string_append_c(s, '/');
        else if (*p == '-') g_string_append_c(s, '_');
        else g_string_append_c(s, *p);
    }
    return g_string_free(s, FALSE);
}

static id findActivationTarget(SEL sel) {
    id delegate = [NSApp delegate];
    if (delegate && [delegate respondsToSelector:sel]) return delegate;
    for (NSWindow *win in [NSApp windows]) {
        id wd = [win delegate];
        if (wd && wd != delegate && [wd respondsToSelector:sel]) return wd;
    }
    for (NSWindow *win in [NSApp windows]) {
        NSView *cv = [win contentView];
        if (cv && [cv respondsToSelector:sel]) return cv;
        for (NSView *sub in [cv subviews]) {
            if ([sub respondsToSelector:sel]) return sub;
        }
    }
    return nil;
}

static NSDictionary *parsePlatformData(GVariant *platform, NSString **outToken) {
    NSMutableDictionary *opts = [NSMutableDictionary dictionary];
    NSString *token = nil;
    if (platform && g_variant_is_of_type(platform, G_VARIANT_TYPE("a{sv}"))) {
        GVariantIter iter;
        const gchar *key = NULL;
        GVariant *val = NULL;
        g_variant_iter_init(&iter, platform);
        while (g_variant_iter_next(&iter, "{&sv}", &key, &val)) {
            if (val && g_variant_is_of_type(val, G_VARIANT_TYPE_STRING)) {
                NSString *k = [NSString stringWithUTF8String:key];
                NSString *v = [NSString stringWithUTF8String:g_variant_get_string(val, NULL)];
                if ([k length] && [v length]) {
                    [opts setObject:v forKey:k];
                    if ([k isEqualToString:@"activation-token"]) token = v;
                    else if (!token && [k isEqualToString:@"desktop-startup-id"]) token = v;
                }
            }
            if (val) g_variant_unref(val);
        }
    }
    if (outToken) *outToken = token;
    return opts;
}

static NSString *localPathFromURIOrPath(NSString *raw) {
    if (![raw length]) return nil;
    if ([raw hasPrefix:@"/"]) return raw;
    if ([[raw lowercaseString] hasPrefix:@"file:"]) {
        gchar *decoded = g_filename_from_uri([raw UTF8String], NULL, NULL);
        if (decoded) {
            NSString *res = [NSString stringWithUTF8String:decoded];
            g_free(decoded);
            return res;
        }
    }
    return nil;
}

static void raiseApplicationWindow(GDBusConnection *bus, const char *appID, NSString *token) {
    NSWindow *target = [NSApp keyWindow] ?: [NSApp mainWindow];
    if (!target || (![target isVisible] && ![target isMiniaturized])) {
        for (NSWindow *win in [NSApp windows]) {
            if (([win isVisible] || [win isMiniaturized]) && [win canBecomeKeyWindow]) {
                target = win;
                break;
            }
        }
    }
    if (!target) {
        for (NSWindow *win in [NSApp windows]) {
            if ([win isVisible] || [win isMiniaturized]) {
                target = win;
                break;
            }
        }
    }
    if (target) {
        if ([target isMiniaturized]) [target deminiaturize:nil];
        [target makeKeyAndOrderFront:nil];
    }
    [NSApp activateIgnoringOtherApps:YES];
    GSDisplayServer *display = GSCurrentServer();
    if (target && [token length] && [display respondsToSelector:@selector(activateWindow:token:)]) {
        [display activateWindow:(int)[target windowNumber] token:token];
    }
    if (bus && appID && *appID) {
        g_dbus_connection_call(bus, "org.lumenstep.Shell", "/org/lumenstep/Shell",
            "org.lumenstep.Shell", "FocusApp",
            g_variant_new("(su)", appID, (guint32)getpid()),
            NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 1000, NULL, NULL, NULL);
    }
}

@interface LumenMenus : NSObject {
    GDBusConnection *bus;
    DbusmenuServer *server;
    DbusmenuMenuitem *root;
    unsigned int registered;
    NSUInteger ticks;
    char *appID;
    guint appNameOwner;
    guint appObjectId;
    guint appAliasObjectId;
}
- (void)registerApplication;
- (void)unregisterApplication;
@end

static void handleApplicationCall(GDBusConnection *bus, const gchar *sender, const gchar *path,
                                  const gchar *interface, const gchar *method, GVariant *args,
                                  GDBusMethodInvocation *reply, gpointer data) {
    const char *appID = (const char *)data;
    NSString *token = nil;
    if (!strcmp(method, "Activate")) {
        GVariant *platform = g_variant_get_child_value(args, 0);
        NSDictionary *options = parsePlatformData(platform, &token);
        g_variant_unref(platform);
        id target = findActivationTarget(@selector(lumenActivateWithOptions:));
        if (target) {
            [target lumenActivateWithOptions:options];
        } else {
            id delegate = [NSApp delegate];
            if ([delegate respondsToSelector:@selector(applicationShouldHandleReopen:hasVisibleWindows:)]) {
                BOOL visible = NO;
                for (NSWindow *w in [NSApp windows]) {
                    if ([w isVisible] && ![w isMiniaturized]) { visible = YES; break; }
                }
                [delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:visible];
            }
        }
        raiseApplicationWindow(bus, appID, token);
        g_dbus_method_invocation_return_value(reply, NULL);
        return;
    }

    NSMutableArray *urls = [NSMutableArray array];
    NSString *action = nil;
    NSDictionary *options = nil;

    if (!strcmp(method, "Open")) {
        GVariant *urisVar = g_variant_get_child_value(args, 0);
        GVariant *platform = g_variant_get_child_value(args, 1);
        options = parsePlatformData(platform, &token);
        GVariantIter iter;
        const gchar *u = NULL;
        g_variant_iter_init(&iter, urisVar);
        while (g_variant_iter_next(&iter, "&s", &u)) {
            if (u && *u) [urls addObject:[NSString stringWithUTF8String:u]];
        }
        g_variant_unref(urisVar);
        g_variant_unref(platform);
    } else if (!strcmp(method, "ActivateAction")) {
        const gchar *actName = NULL;
        GVariant *params = g_variant_get_child_value(args, 1);
        GVariant *platform = g_variant_get_child_value(args, 2);
        g_variant_get_child(args, 0, "&s", &actName);
        if (actName && *actName) action = [NSString stringWithUTF8String:actName];
        options = parsePlatformData(platform, &token);
        GVariantIter iter;
        GVariant *boxed = NULL;
        g_variant_iter_init(&iter, params);
        while (g_variant_iter_next(&iter, "v", &boxed)) {
            if (boxed) {
                if (g_variant_is_of_type(boxed, G_VARIANT_TYPE_STRING)) {
                    const gchar *u = g_variant_get_string(boxed, NULL);
                    if (u && *u) [urls addObject:[NSString stringWithUTF8String:u]];
                } else if (g_variant_is_of_type(boxed, G_VARIANT_TYPE_STRING_ARRAY)) {
                    GVariantIter siter;
                    const gchar *u = NULL;
                    g_variant_iter_init(&siter, boxed);
                    while (g_variant_iter_next(&siter, "&s", &u)) {
                        if (u && *u) [urls addObject:[NSString stringWithUTF8String:u]];
                    }
                }
                g_variant_unref(boxed);
            }
        }
        g_variant_unref(params);
        g_variant_unref(platform);
    }

    id target = findActivationTarget(@selector(lumenOpenURLs:action:options:));
    if (target) {
        [target lumenOpenURLs:urls action:action options:options];
    } else {
        id fileTarget = findActivationTarget(@selector(application:openFile:));
        if (fileTarget) {
            for (NSString *u in urls) {
                NSString *local = localPathFromURIOrPath(u);
                if ([local length]) [fileTarget application:NSApp openFile:local];
            }
        }
    }
    raiseApplicationWindow(bus, appID, token);
    g_dbus_method_invocation_return_value(reply, NULL);
}

@implementation LumenMenus
+ (void)start {
    static LumenMenus *bridge;
    if (bridge) return;
    bridge=[self new];
    bridge->bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (!bridge->bus) return;
    registerSession(bridge->bus);
    registerHistory();
    registerQuickInsert();
    installQuickInsertContextMenus();
    [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(willTerminate:)
        name:NSApplicationWillTerminateNotification object:nil];
    if ([NSApp isRunning]) {
        [bridge performSelector:@selector(registerApplication) withObject:nil afterDelay:0.2];
    } else {
        [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(didFinishLaunching:)
            name:NSApplicationDidFinishLaunchingNotification object:nil];
    }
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
- (void)didFinishLaunching:(NSNotification *)notice {
    [self performSelector:@selector(registerApplication) withObject:nil afterDelay:0.2];
}
- (void)registerApplication {
    if (appObjectId || !bus) return;
    const char *envID = getenv("LUMEN_APP_ID");
    if (!envID || !*envID || !strchr(envID, '.') || !g_dbus_is_name(envID)) return;
    appID = g_strdup(envID);
    static const GDBusInterfaceVTable appVtable = { .method_call = handleApplicationCall };
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(kApplicationXML, NULL);
    if (!node) return;
    gchar *objPath = applicationObjectPath(appID);
    appObjectId = g_dbus_connection_register_object(bus, objPath, node->interfaces[0],
        &appVtable, appID, NULL, NULL);
    if (strcmp(objPath, "/org/lumenstep/Application") != 0) {
        appAliasObjectId = g_dbus_connection_register_object(bus, "/org/lumenstep/Application",
            node->interfaces[0], &appVtable, appID, NULL, NULL);
    }
    g_free(objPath);
    g_dbus_node_info_unref(node);
    if (appObjectId) {
        appNameOwner = g_bus_own_name_on_connection(bus, appID,
            G_BUS_NAME_OWNER_FLAGS_DO_NOT_QUEUE, NULL, NULL, NULL, NULL);
    }
}
- (void)unregisterApplication {
    if (!bus) return;
    if (appNameOwner) { g_bus_unown_name(appNameOwner); appNameOwner = 0; }
    if (appObjectId) { g_dbus_connection_unregister_object(bus, appObjectId); appObjectId = 0; }
    if (appAliasObjectId) { g_dbus_connection_unregister_object(bus, appAliasObjectId); appAliasObjectId = 0; }
    g_dbus_connection_flush_sync(bus, NULL, NULL);
}
- (void)willTerminate:(NSNotification *)notice {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(registerApplication) object:nil];
    [self unregisterApplication];
}
- (void)focusChanged:(NSNotification *)notice { keyboardFocus=[[notice object] integerValue]; }
- (void)changedSelection:(NSNotification *)notice { textRevision++; }
- (void)edited:(NSNotification *)notice {
    editRevision++;
    if (![[notice name] isEqual:NSWindowDidBecomeKeyNotification]) textRevision++;
}
- (void)pump:(NSTimer *)timer {
    installQuickInsertContextMenus();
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
