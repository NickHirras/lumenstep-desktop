// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <glib-unix.h>
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSDisplayServer.h>
#import <GNUstepGUI/GSTheme.h>
#include <linux/input-event-codes.h>
#include <gio/gio.h>
#include <libdbusmenu-glib/server.h>
#include <libdbusmenu-glib/menuitem.h>

#include <unistd.h>
#include <ctype.h>
#include <objc/runtime.h>
#import "../kit/LumenShortcut.h"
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
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args;
@end

@interface NSObject (LumenReviewCheck)
+ (id)activeIn:(NSWindow *)window;
@end

static BOOL menuBlocked(NSWindow *window) {
    return [NSApp modalWindow] || [window attachedSheet] || [window sheetParent] || LMWindowHasActiveSheet(window);
}

// Dispatch the original menu item through AppKit, including responder-chain
// actions. Don't rely on an old index after a dynamic submenu changes.
static void activateItem(DbusmenuMenuitem *wire, guint time, gpointer data) {
    NSMenuItem *item=(NSMenuItem *)data;
    NSWindow *kw=[NSApp keyWindow] ?: [NSApp mainWindow];
    if (menuBlocked(kw)) return;
    NSMenu *menu=[item menu];
    [menu update];
    NSInteger idx=[menu indexOfItem:item];
    if (menu && idx>=0 && [item isEnabled] && !menuBlocked(kw)) [menu performActionForItemAtIndex:idx];
}
static void releaseItem(gpointer data) { [(id)data release]; }

static const char *nonprintingShortcutName(unichar ch) {
    switch (ch) {
        case '\r': case '\n': case 3: return "Return";
        case '\t': return "Tab";
        case 27: return "Escape";
        case ' ': return "space";
        case 0x7f: case 0x08: return "BackSpace";
        case NSDeleteFunctionKey: return "Delete";
        case NSLeftArrowFunctionKey: return "Left";
        case NSRightArrowFunctionKey: return "Right";
        case NSUpArrowFunctionKey: return "Up";
        case NSDownArrowFunctionKey: return "Down";
        case NSHomeFunctionKey: return "Home";
        case NSEndFunctionKey: return "End";
        case NSPageUpFunctionKey: return "Page_Up";
        case NSPageDownFunctionKey: return "Page_Down";
        case NSF1FunctionKey: return "F1";
        case NSF2FunctionKey: return "F2";
        case NSF3FunctionKey: return "F3";
        case NSF4FunctionKey: return "F4";
        case NSF5FunctionKey: return "F5";
        case NSF6FunctionKey: return "F6";
        case NSF7FunctionKey: return "F7";
        case NSF8FunctionKey: return "F8";
        case NSF9FunctionKey: return "F9";
        case NSF10FunctionKey: return "F10";
        case NSF11FunctionKey: return "F11";
        case NSF12FunctionKey: return "F12";
        default: return NULL;
    }
}

// The Wayland backend maps Control to AppKit Command.
static void shortcut(NSMenuItem *item, DbusmenuMenuitem *wire, NSString *label) {
    if (label) {
        if (![label length]) { dbusmenu_menuitem_property_remove(wire,"shortcut"); return; }
        GVariantBuilder keys;
        g_variant_builder_init(&keys,G_VARIANT_TYPE("as"));
        for (NSString *part in [label componentsSeparatedByString:@"+"]) {
            NSString *key=[part isEqual:@"Ctrl"] ? @"Control" : [part isEqual:@"Esc"] ? @"Escape" :
                [part isEqual:@"/"] ? @"slash" : [part isEqual:@"."] ? @"period" :
                [part length]==1 ? [part lowercaseString] : part;
            g_variant_builder_add(&keys,"s",[key UTF8String]);
        }
        GVariant *combo=g_variant_builder_end(&keys);
        dbusmenu_menuitem_property_set_variant(wire,"shortcut",g_variant_new_array(G_VARIANT_TYPE("as"),&combo,1));
        return;
    }
    NSString *key=[item keyEquivalent];
    unichar ch=[key length]==1 ? [key characterAtIndex:0] : 0;
    const char *special=nonprintingShortcutName(ch);
    if (!special && (ch<33 || ch>126)) {
        if (dbusmenu_menuitem_property_get_variant(wire,"shortcut")) dbusmenu_menuitem_property_remove(wire,"shortcut");
        return;
    }
    NSUInteger flags=[item keyEquivalentModifierMask];
    const char *keys[5];
    int n=0;
    if (flags & NSControlKeyMask) keys[n++]="Control";
    if (flags & NSCommandKeyMask) keys[n++]=[GSCurrentServer() respondsToSelector:@selector(publishMenuService:path:forWindow:)] ? "Control" : "Alt";
    if (flags & NSAlternateKeyMask) keys[n++]="Alt";
    if ((flags & NSShiftKeyMask) || (!special && ![key isEqual:[key lowercaseString]])) keys[n++]="Shift";
    keys[n++]=special ?: [[key lowercaseString] UTF8String];
    GVariant *combo=g_variant_new_strv(keys,n);
    dbusmenu_menuitem_property_set_variant(wire,"shortcut",g_variant_new_array(G_VARIANT_TYPE("as"),&combo,1));
}

static NSString *shortcutLabelForItem(NSMenuItem *item) {
    NSString *desktop=LMMenuDesktopShortcut([item action]);
    if (desktop) return desktop;
    NSString *key=[item keyEquivalent];
    if ([key length]!=1) return @"";
    unichar ch=[key characterAtIndex:0];
    const char *special=nonprintingShortcutName(ch);
    if (!special && (ch<33 || ch>126)) return @"";
    NSMutableArray *parts=[NSMutableArray array];
    NSUInteger flags=[item keyEquivalentModifierMask];
    if (flags & (NSControlKeyMask|NSCommandKeyMask)) [parts addObject:@"Ctrl"];
    if (flags & NSAlternateKeyMask) [parts addObject:@"Alt"];
    if ((flags & NSShiftKeyMask) || (!special && ![key isEqual:[key lowercaseString]])) [parts addObject:@"Shift"];
    if (special) {
        if (!strcmp(special, "Return")) [parts addObject:@"Enter"];
        else if (!strcmp(special, "space")) [parts addObject:@"Space"];
        else if (!strcmp(special, "BackSpace")) [parts addObject:@"Backspace"];
        else if (!strcmp(special, "Escape")) [parts addObject:@"Esc"];
        else [parts addObject:[NSString stringWithUTF8String:special]];
    } else {
        [parts addObject:[[key lowercaseString] uppercaseString]];
    }
    return [parts componentsJoinedByString:@"+"];
}

// Only accept a one-shot selection from the installed seat helper. An
// abstract socket has no filesystem state. Never expose a paste action or
// the selection itself on the shared menu/session bus.
@interface NSTextView (HistoryDestination)
- (id)lumenInsertionIdentity;
- (BOOL)lumenPrivate;
- (void)lumenQuickInsert:(id)sender;
- (void)lumenShowActions:(id)sender;
@end

@interface NSObject (LumenSelectionDocument)
- (NSDictionary *)lumenConsoleSelection;
- (BOOL)lumenSelectableDocument;
- (BOOL)lumenPrivate;
@end

@interface NSApplication (LumenActionsCommand)
- (void)lumenShowActions:(id)sender;
@end

static BOOL privateEditor(id view) {
    if (!view) return NO;
    if ([view isKindOfClass:NSClassFromString(@"NSSecureTextView")] ||
        [view isKindOfClass:[NSSecureTextField class]] ||
        ([view respondsToSelector:@selector(delegate)] && [[view delegate] isKindOfClass:[NSSecureTextField class]]) ||
        ([view respondsToSelector:@selector(lumenPrivate)] && [view lumenPrivate])) return YES;
    if ([view isKindOfClass:[NSView class]]) {
        for (NSView *v=view; v; v=[v superview]) {
            if ([v isKindOfClass:[NSSecureTextField class]]) return YES;
            if ([v respondsToSelector:@selector(lumenPrivate)] && [v lumenPrivate]) return YES;
        }
    }
    return NO;
}

static BOOL privateSelectionContext(NSWindow *window, id view) {
    if (privateEditor(view)) return YES;
    NSWindow *w = window ?: ([view isKindOfClass:[NSView class]] ? [view window] : nil) ?: [NSApp keyWindow] ?: [NSApp mainWindow];
    if (w) {
        if ([w respondsToSelector:@selector(lumenPrivate)] && [w lumenPrivate]) return YES;
        NSString *title = [w title] ?: @"";
        if ([title rangeOfString:@"(Private)" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [title rangeOfString:@"Private Browsing" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [title rangeOfString:@"Incognito" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    id appDel = [NSApp delegate];
    if (appDel && [appDel respondsToSelector:@selector(lumenPrivate)] && [appDel lumenPrivate]) return YES;
    return NO;
}

static id unwrapSelectionResponder(id responder) {
    if ([responder isKindOfClass:[NSTextField class]]) {
        NSText *ed = [(NSTextField *)responder currentEditor];
        if (ed) return ed;
    }
    return responder;
}

static BOOL hasEligibleSelection(id rawView) {
    id view = unwrapSelectionResponder(rawView);
    if (!view) return NO;
    NSWindow *w = [view isKindOfClass:[NSView class]] ? [view window] : nil;
    if (privateSelectionContext(w, view)) return NO;
    if ([view isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)view;
        return [tv selectedRange].length > 0 && ![tv hasMarkedText];
    }
    if ([view respondsToSelector:@selector(lumenSelectableDocument)] &&
        [view lumenSelectableDocument] &&
        [view respondsToSelector:@selector(selectedRange)]) {
        return [view selectedRange].length > 0;
    }
    return NO;
}

static BOOL acceptsHistory(NSTextView *view) {
    return [view isKindOfClass:[NSTextView class]] && [view isEditable] &&
           ![view hasMarkedText] && !privateEditor(view);
}

// Standalone in-process Actions menu search when no desktop shell is running.
static int actionMatchRank(NSString *query, NSString *label, NSString *path, NSString *sc) {
    if (![query length]) return 0;
    NSString *q = [query lowercaseString];
    NSString *l = [(label ?: @"") lowercaseString];
    NSString *p = [(path ?: @"") lowercaseString];
    NSString *s = [(sc ?: @"") lowercaseString];
    if ([l isEqualToString:q] || [s isEqualToString:q]) return 0;
    NSArray *words = [l componentsSeparatedByCharactersInSet:
        [[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    for (NSString *w in words) {
        if ([w length] && [w hasPrefix:q]) return 1;
    }
    NSArray *pwords = [p componentsSeparatedByCharactersInSet:
        [[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    for (NSString *w in pwords) {
        if ([w length] && [w hasPrefix:q]) return 1;
    }
    if ([l rangeOfString:q].location != NSNotFound ||
        [p rangeOfString:q].location != NSNotFound ||
        [s rangeOfString:q].location != NSNotFound) return 2;
    return -1;
}

@interface LMStandaloneActionEntry : NSObject {
@public
    NSMenuItem *item;
    NSString *label;
    NSString *path;
    NSString *shortcut;
    BOOL enabled;
    NSInteger rank;
    NSUInteger order;
}
@end
@implementation LMStandaloneActionEntry
- (void)dealloc {
    [item release]; [label release]; [path release]; [shortcut release];
    [super dealloc];
}
@end

static NSComparisonResult compareStandaloneEntries(id a, id b, void *ctx) {
    LMStandaloneActionEntry *ea = a, *eb = b;
    if (ea->rank != eb->rank) return ea->rank < eb->rank ? NSOrderedAscending : NSOrderedDescending;
    if (ea->order != eb->order) return ea->order < eb->order ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}

@interface LMStandaloneActionsController : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate> {
    NSPanel *panel;
    NSTextField *search;
    NSScrollView *scroll;
    NSTableView *table;
    NSButton *clearBtn;
    NSTextField *emptyLabel;
    NSMutableArray *allEntries;
    NSMutableArray *filtered;
    NSInteger highlighted;
    NSWindow *originWindow;
    NSResponder *originResponder;
}
- (void)show;
- (void)closeAndRestore;
@end

static LMStandaloneActionsController *activeStandaloneActions = nil;

@implementation LMStandaloneActionsController
- (void)collectMenu:(NSMenu *)menu path:(NSString *)prefix {
    [menu update];
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item isSeparatorItem] || sel_isEqual([item action], @selector(lumenShowActions:))) continue;
        NSString *title = [item title] ?: @"";
        NSString *fullPath = [prefix length] ? [NSString stringWithFormat:@"%@ → %@", prefix, title] : title;
        if ([item submenu]) {
            [self collectMenu:[item submenu] path:fullPath];
        } else if ([title length]) {
            LMStandaloneActionEntry *e = [LMStandaloneActionEntry new];
            e->item = [item retain];
            e->label = [title copy];
            e->path = [prefix copy];
            e->shortcut = [shortcutLabelForItem(item) copy];
            e->enabled = [item isEnabled];
            e->order = [allEntries count];
            [allEntries addObject:e];
            [e release];
        }
    }
}
- (void)reloadQuery {
    NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [filtered removeAllObjects];
    for (LMStandaloneActionEntry *e in allEntries) {
        int r = actionMatchRank(q, e->label, e->path, e->shortcut);
        if (r >= 0) {
            e->rank = r;
            [filtered addObject:e];
        }
    }
    if ([q length]) [filtered sortUsingFunction:compareStandaloneEntries context:NULL];
    highlighted = -1;
    if ([q length]) {
        for (NSUInteger i = 0; i < [filtered count]; i++) {
            LMStandaloneActionEntry *e = [filtered objectAtIndex:i];
            if (e->enabled) { highlighted = (NSInteger)i; break; }
        }
    }
    [table reloadData];
    if (highlighted >= 0) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)highlighted] byExtendingSelection:NO];
        [table scrollRowToVisible:highlighted];
    } else {
        [table deselectAll:nil];
    }
    BOOL empty = ([filtered count] == 0);
    [scroll setHidden:empty];
    [emptyLabel setHidden:!empty];
    [clearBtn setHidden:!empty];
}
- (void)clearSearch:(id)sender {
    [search setStringValue:@""];
    [self reloadQuery];
    [panel makeFirstResponder:search];
}
- (void)activateHighlighted {
    if (highlighted < 0 || (NSUInteger)highlighted >= [filtered count]) return;
    LMStandaloneActionEntry *e = [[filtered objectAtIndex:(NSUInteger)highlighted] retain];
    if (!e->enabled) { [e release]; return; }
    [self closeAndRestore];
    NSMenu *menu = [e->item menu];
    [menu update];
    NSInteger idx = [menu indexOfItem:e->item];
    if (menu && idx >= 0 && [e->item isEnabled]) [menu performActionForItemAtIndex:idx];
    [e release];
}
- (void)closeAndRestore {
    if (activeStandaloneActions == self) activeStandaloneActions = nil;
    NSWindow *w = [originWindow retain];
    NSResponder *r = [originResponder retain];
    [panel orderOut:nil];
    if (w) {
        [w makeKeyAndOrderFront:nil];
        if (r) [w makeFirstResponder:r];
    }
    [w release];
    [r release];
    [panel autorelease]; panel = nil;
    [self autorelease];
}
- (void)show {
    originWindow = [[NSApp keyWindow] ?: [NSApp mainWindow] retain];
    originResponder = [[originWindow firstResponder] retain];
    allEntries = [NSMutableArray new];
    filtered = [NSMutableArray new];
    if ([NSApp mainMenu]) [self collectMenu:[NSApp mainMenu] path:@""];
    LMPalette p = LMPaletteCurrent();
    panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 320, 400)
        styleMask:NSTitledWindowMask | NSClosableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [panel setTitle:@"Actions"];
    [panel setDelegate:self];
    [panel setBackgroundColor:LMRawColor(p.windowBg)];
    NSView *cv = [panel contentView];
    search = [[[NSTextField alloc] initWithFrame:NSMakeRect(12, 354, 296, 32)] autorelease];
    [[search cell] setPlaceholderString:@"Find an action"];
    [search setFont:LMFont(13, NO)];
    [search setDelegate:self];
    [cv addSubview:search];

    scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12, 12, 296, 330)] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setBorderType:NSBezelBorder];
    table = [[[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 296, 330)] autorelease];
    NSTableColumn *col = [[[NSTableColumn alloc] initWithIdentifier:@"action"] autorelease];
    [col setWidth:276];
    [table addTableColumn:col];
    [table setHeaderView:nil];
    [table setRowHeight:38];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setTarget:self];
    [table setDoubleAction:@selector(tableDoubleClicked:)];
    [scroll setDocumentView:table];
    [cv addSubview:scroll];

    emptyLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 200, 280, 24)] autorelease];
    [emptyLabel setStringValue:@"No matching actions"];
    [emptyLabel setEditable:NO]; [emptyLabel setBezeled:NO]; [emptyLabel setDrawsBackground:NO];
    [emptyLabel setAlignment:NSCenterTextAlignment];
    [emptyLabel setTextColor:LMRawColor(p.muted)];
    [cv addSubview:emptyLabel];

    clearBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(100, 158, 120, 32)] autorelease];
    [clearBtn setTitle:@"Clear Search"];
    [clearBtn setTarget:self]; [clearBtn setAction:@selector(clearSearch:)];
    [cv addSubview:clearBtn];

    [self reloadQuery];
    activeStandaloneActions = self;
    [panel center];
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:search];
}
- (void)tableDoubleClicked:(id)sender {
    NSInteger r = [table clickedRow];
    if (r >= 0 && (NSUInteger)r < [filtered count] && ((LMStandaloneActionEntry *)[filtered objectAtIndex:(NSUInteger)r])->enabled) {
        highlighted = r;
        [self activateHighlighted];
    }
}
- (void)controlTextDidChange:(NSNotification *)note { [self reloadQuery]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)tv doCommandBySelector:(SEL)cmd {
    if (sel_isEqual(cmd, @selector(cancelOperation:))) {
        [self closeAndRestore];
        return YES;
    }
    if (sel_isEqual(cmd, @selector(insertNewline:))) {
        if (![tv hasMarkedText]) [self activateHighlighted];
        return YES;
    }
    if (sel_isEqual(cmd, @selector(moveDown:))) {
        for (NSInteger i = highlighted + 1; i < (NSInteger)[filtered count]; i++) {
            if (((LMStandaloneActionEntry *)[filtered objectAtIndex:(NSUInteger)i])->enabled) {
                highlighted = i;
                [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)i] byExtendingSelection:NO];
                [table scrollRowToVisible:i];
                break;
            }
        }
        return YES;
    }
    if (sel_isEqual(cmd, @selector(moveUp:))) {
        NSInteger start = highlighted >= 0 ? highlighted - 1 : (NSInteger)[filtered count] - 1;
        for (NSInteger i = start; i >= 0; i--) {
            if (((LMStandaloneActionEntry *)[filtered objectAtIndex:(NSUInteger)i])->enabled) {
                highlighted = i;
                [table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)i] byExtendingSelection:NO];
                [table scrollRowToVisible:i];
                break;
            }
        }
        return YES;
    }
    return NO;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv { return (NSInteger)[filtered count]; }
- (id)tableView:(NSTableView *)tv objectValueForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    LMStandaloneActionEntry *e = [filtered objectAtIndex:(NSUInteger)row];
    NSMutableString *s = [NSMutableString stringWithString:e->label];
    if ([e->path length]) [s appendFormat:@"  (%@)", e->path];
    if ([e->shortcut length]) [s appendFormat:@"  %@", e->shortcut];
    if (!e->enabled) [s appendString:@" — Unavailable"];
    return s;
}
- (BOOL)tableView:(NSTableView *)tv shouldSelectRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= [filtered count]) return NO;
    BOOL ok = ((LMStandaloneActionEntry *)[filtered objectAtIndex:(NSUInteger)row])->enabled;
    if (ok) highlighted = row;
    return ok;
}
- (void)windowWillClose:(NSNotification *)note {
    if (activeStandaloneActions == self) [self closeAndRestore];
}
- (void)dealloc {
    [allEntries release]; [filtered release];
    [originWindow release]; [originResponder release];
    [super dealloc];
}
@end

@implementation NSApplication (LumenActionsCommand)
- (void)lumenShowActions:(id)sender {
    BOOL shellPresent = (getenv("LUMEN_DESKTOP") || getenv("LUMEN_SESSION")) &&
                        !getenv("LUMEN_ACTIONS_STANDALONE");
    if (shellPresent) {
        const char *out = getenv("LUMEN_OUT") ?: "/out";
        char *request = g_build_filename(out, "show-actions", NULL);
        int fd = open(request, O_WRONLY|O_CREAT|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK, 0600);
        if (fd >= 0) close(fd);
        g_free(request);
        return;
    }
    if (activeStandaloneActions) {
        [activeStandaloneActions closeAndRestore];
        return;
    }
    LMStandaloneActionsController *ctrl = [[LMStandaloneActionsController alloc] init];
    [ctrl show];
}
@end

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
- (void)lumenShowActions:(id)sender {
    [NSApp lumenShowActions:sender];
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

// ============================================================================
// Private Selection Discovery & Revision-Bound Handle Socket (LumenActions)
// ============================================================================

@interface LMActionSelection : NSObject {
@public
    int fd;
    guint sourceId;
    NSWindow *window;
    id view;
    id delegate;
    id identity;
    NSRange range;
    uint64_t revision;
    NSString *originalText;
    NSString *originalFullText;
    BOOL editable;
    BOOL isDocumentView;
    BOOL consumed;
    BOOL invalidated;
}
- (void)closeChannel;
@end

@implementation LMActionSelection
- (void)closeChannel {
    if (sourceId) { g_source_remove(sourceId); sourceId = 0; }
    if (fd >= 0) { close(fd); fd = -1; }
}
- (void)dealloc {
    [self closeChannel];
    [window release]; [view release]; [identity release];
    [originalText release]; [originalFullText release];
    [super dealloc];
}
@end

static NSMutableArray *activeActionSelections = nil;
static uint64_t nextActionSelectionRevision = 0;

static void sendJSONOnFD(int fd, NSDictionary *dict) {
    if (fd < 0 || !dict) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if ([data length]) send(fd, [data bytes], [data length], MSG_NOSIGNAL);
}

// One whole message of whatever length the sender's buffer allowed, or nil when
// the other end is gone.
static NSData *receiveMessage(int fd) {
    ssize_t n = recv(fd, NULL, 0, MSG_PEEK | MSG_TRUNC | MSG_DONTWAIT);
    if (n <= 0) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)n];
    n = recv(fd, [data mutableBytes], [data length], MSG_DONTWAIT);
    return n > 0 ? data : nil;
}

// ============================================================================
// Direct Live Dictation Session Socket (\0lumen-dictation-<pid>)
// ============================================================================

@interface NSObject (LMDictationDocumentHooks)
- (BOOL)lumenHidesInput;
- (id)lumenBeginDictationSession;
- (BOOL)lumenUpdateDictationSession:(id)token text:(NSString *)text op:(NSString *)op finalize:(BOOL)done;
- (void)lumenFinalizeDictationSession:(id)token;
@end

@interface LMDictationSession : NSObject {
@public
    int fd;
    guint sourceId;
    NSWindow *window;
    NSTextView *view;
    id delegate;
    id customToken;
    NSRange initialRange;
    NSString *originalReplaced;
    NSString *appliedText;
    BOOL touched;
    BOOL finalized;
}
- (void)finishAndClose;
@end

static LMDictationSession *activeDictationSession = nil;

@implementation LMDictationSession
- (void)finishAndClose {
    if (!finalized) {
        finalized = YES;
        if (customToken && [view respondsToSelector:@selector(lumenFinalizeDictationSession:)]) {
            [(id)view lumenFinalizeDictationSession:customToken];
        } else if (touched && view) {
            [view breakUndoCoalescing];
        }
    }
    if (sourceId) { g_source_remove(sourceId); sourceId = 0; }
    if (fd >= 0) { close(fd); fd = -1; }
}
- (void)dealloc {
    [self finishAndClose];
    [window release];
    [view release];
    [customToken release];
    [originalReplaced release];
    [appliedText release];
    [super dealloc];
}
@end

static BOOL isTrustedDictationPeer(pid_t pid) {
    const char *testEnv = getenv("LUMEN_DICTATION_TEST");
    if (testEnv && !strcmp(testEnv, "1")) return YES;
    char procPath[64];
    snprintf(procPath, sizeof(procPath), "/proc/%d/cmdline", (int)pid);
    int cfd = open(procPath, O_RDONLY | O_CLOEXEC);
    if (cfd < 0) return NO;
    char buf[2048];
    ssize_t n = read(cfd, buf, sizeof(buf) - 1);
    close(cfd);
    if (n <= 0) return NO;
    buf[n] = '\0';
    ssize_t off = 0;
    while (off < n) {
        const char *arg = buf + off;
        size_t alen = strlen(arg);
        const char *suffix = "/desktop/shell.py";
        size_t slen = strlen(suffix);
        if (alen >= slen && !strcmp(arg + alen - slen, suffix)) return YES;
        off += (ssize_t)alen + 1;
    }
    return NO;
}

static BOOL applyGenericDictationUpdate(LMDictationSession *sess, NSString *rawText, NSString *op, BOOL done) {
    NSTextView *tv = sess->view;
    if (!tv || ![sess->window isVisible] || [tv window] != sess->window ||
        [tv delegate] != sess->delegate || !acceptsHistory(tv) || privateEditor(tv))
        return NO;
    if (LMWindowHasActiveSheet(sess->window))
        return NO;
    NSString *nextText = [[rawText ?: @"" stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    BOOL isCancel = [op isEqualToString:@"cancel"];
    if (isCancel && ![nextText length]) nextText = sess->originalReplaced ?: @"";
    NSString *full = [tv string] ?: @"";

    if (!sess->touched) {
        if ([nextText length] > 0 && !(isCancel && [nextText isEqualToString:sess->originalReplaced])) {
            if (NSMaxRange(sess->initialRange) > [full length] ||
                ![[full substringWithRange:sess->initialRange] isEqualToString:sess->originalReplaced])
                return NO;
            [tv breakUndoCoalescing];
            if (![tv shouldChangeTextInRange:sess->initialRange replacementString:nextText])
                return NO;
            [tv replaceCharactersInRange:sess->initialRange withString:nextText];
            [tv didChangeText];
            NSRange caret = NSMakeRange(sess->initialRange.location + [nextText length], 0);
            [tv setSelectedRange:caret];
            [tv scrollRangeToVisible:caret];
            sess->touched = YES;
            [sess->appliedText release];
            sess->appliedText = [nextText copy];
        }
    } else if (![nextText isEqualToString:sess->appliedText]) {
        NSUInteger prevLen = [sess->appliedText length], nextLen = [nextText length];
        if (sess->initialRange.location + prevLen > [full length] ||
            ![[full substringWithRange:NSMakeRange(sess->initialRange.location, prevLen)] isEqualToString:sess->appliedText])
            return NO;
        NSUInteger common = 0, lim = MIN(prevLen, nextLen);
        while (common < lim && [sess->appliedText characterAtIndex:common] == [nextText characterAtIndex:common])
            common++;
        if (common > 0 && common < prevLen && ([sess->appliedText characterAtIndex:common] & 0xfc00) == 0xdc00)
            common--;
        NSRange editRange = NSMakeRange(sess->initialRange.location + common, prevLen - common);
        NSString *repl = [nextText substringFromIndex:common];
        if (![tv shouldChangeTextInRange:editRange replacementString:repl])
            return NO;
        [tv replaceCharactersInRange:editRange withString:repl];
        [tv didChangeText];
        NSRange caret = (isCancel && [nextText isEqualToString:sess->originalReplaced])
            ? sess->initialRange
            : NSMakeRange(sess->initialRange.location + nextLen, 0);
        [tv setSelectedRange:caret];
        [tv scrollRangeToVisible:caret];
        [sess->appliedText release];
        sess->appliedText = [nextText copy];
    }
    if (done && sess->touched && !sess->finalized) {
        [tv breakUndoCoalescing];
        sess->finalized = YES;
    }
    return YES;
}

static gboolean handleDictationRequest(int fd, GIOCondition flags, gpointer context) {
    LMDictationSession *sess = (LMDictationSession *)context;
    if (flags & (G_IO_HUP | G_IO_ERR)) goto close_session;
    NSData *raw = receiveMessage(fd);
    if (!raw) goto close_session;
    NSDictionary *req = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
    if (![req isKindOfClass:[NSDictionary class]]) goto close_session;
    NSString *op = [req objectForKey:@"op"];
    if (![op isKindOfClass:[NSString class]]) op = @"set";
    NSString *text = [req objectForKey:@"text"];
    if (![text isKindOfClass:[NSString class]]) text = @"";
    BOOL done = [[req objectForKey:@"final"] boolValue];

    BOOL ok = NO;
    if (sess->customToken && [sess->view respondsToSelector:@selector(lumenUpdateDictationSession:text:op:finalize:)]) {
        ok = [(id)sess->view lumenUpdateDictationSession:sess->customToken text:text op:op finalize:done];
    } else {
        ok = applyGenericDictationUpdate(sess, text, op, done);
    }
    sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"]);
    if (!ok || done) goto close_session;
    return G_SOURCE_CONTINUE;

close_session:
    sess->sourceId = 0;
    [sess finishAndClose];
    if (activeDictationSession == sess) activeDictationSession = nil;
    [sess release];
    return G_SOURCE_REMOVE;
}

static gboolean captureDictation(int listener, GIOCondition flags, gpointer unused) {
    (void)flags; (void)unused;
    int fd = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
    if (fd < 0) return G_SOURCE_CONTINUE;
    struct ucred peer;
    socklen_t size = sizeof(peer);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) ||
        peer.uid != getuid() || !isTrustedDictationPeer(peer.pid))
        goto reject;

    NSWindow *window = nil;
    if (keyboardFocus > 0) window = [NSApp windowWithWindowNumber:keyboardFocus];
    if (!window) window = [NSApp keyWindow] ?: [NSApp mainWindow];
    if ([NSApp modalWindow] && window != [NSApp modalWindow]) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"]);
        goto reject;
    }
    BOOL seatFocused = (window != nil && keyboardFocus == [window windowNumber]);
    id responder = [window firstResponder];
    // A terminal has no password field. It knows when a program reads a password.
    if (privateEditor(responder) || ([responder respondsToSelector:@selector(lumenHidesInput)] && [responder lumenHidesInput])) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            [NSNumber numberWithBool:YES], @"private", nil]);
        goto reject;
    }
    if (!window || ![responder isKindOfClass:[NSTextView class]] || !acceptsHistory(responder)) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            [NSNumber numberWithBool:NO], @"editable", nil]);
        goto reject;
    }
    if (LMWindowHasActiveSheet(window)) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"]);
        goto reject;
    }

    NSTextView *tv = (NSTextView *)responder;
    id customToken = nil;
    if ([tv respondsToSelector:@selector(lumenBeginDictationSession)]) {
        customToken = [(id)tv lumenBeginDictationSession];
        if (!customToken) {
            sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"]);
            goto reject;
        }
    }

    if (activeDictationSession) {
        LMDictationSession *old = activeDictationSession;
        activeDictationSession = nil;
        [old finishAndClose];
        [old release];
    }

    LMDictationSession *sess = [LMDictationSession new];
    sess->fd = fd;
    sess->window = [window retain];
    sess->view = [tv retain];
    sess->delegate = [tv delegate];
    sess->customToken = [customToken retain];
    if (!customToken) {
        NSString *full = [tv string] ?: @"";
        NSRange sel = [tv selectedRange];
        if (NSMaxRange(sel) > [full length]) sel = NSMakeRange([full length], 0);
        sess->initialRange = sel;
        sess->originalReplaced = [[full substringWithRange:sel] copy];
    } else {
        sess->originalReplaced = [@"" copy];
    }
    sess->appliedText = [@"" copy];
    activeDictationSession = sess;
    sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok",
        customToken ? @"document" : @"textview", @"mode",
        [NSNumber numberWithBool:seatFocused], @"focused", nil]);
    sess->sourceId = g_unix_fd_add(fd, G_IO_IN | G_IO_HUP | G_IO_ERR, handleDictationRequest, sess);
    return G_SOURCE_CONTINUE;

reject:
    close(fd);
    return G_SOURCE_CONTINUE;
}

static void registerDictation(void) {
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return;
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    int n = snprintf(addr.sun_path + 1, sizeof(addr.sun_path) - 1, "lumen-dictation-%d", getpid());
    if (bind(fd, (void *)&addr, offsetof(struct sockaddr_un, sun_path) + 1 + n) || listen(fd, 4)) {
        close(fd);
        return;
    }
    g_unix_fd_add(fd, G_IO_IN, captureDictation, NULL);
}

static BOOL matchRegex(NSString *text, NSString *pattern) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
        options:NSRegularExpressionCaseInsensitive error:NULL];
    if (!re) return NO;
    return [re firstMatchInString:text options:0 range:NSMakeRange(0, [text length])] != nil;
}

static BOOL looksLikeDelimitedTable(NSString *raw) {
    NSArray *rawLines = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray *nonEmpty = [NSMutableArray array];
    for (NSString *ln in rawLines) {
        NSString *t = [ln stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([t length]) [nonEmpty addObject:t];
        if ([nonEmpty count] > 200) break;
    }
    if ([nonEmpty count] < 2) return NO;

    BOOL allPipes = YES, allTabs = YES, allCommas = YES, allMultiSpace = YES;
    NSUInteger firstCommas = NSNotFound;
    BOOL sameCommaCount = YES;
    BOOL allLookLikeProseSentences = YES;
    for (NSString *ln in nonEmpty) {
        if ([ln rangeOfString:@"|"].location == NSNotFound) allPipes = NO;
        if ([ln rangeOfString:@"\t"].location == NSNotFound) allTabs = NO;
        if ([ln rangeOfString:@","].location == NSNotFound) {
            allCommas = NO;
        } else {
            NSArray *parts = [ln componentsSeparatedByString:@","];
            NSUInteger cCount = [parts count] - 1;
            if (firstCommas == NSNotFound) firstCommas = cCount;
            else if (firstCommas != cCount) sameCommaCount = NO;
            NSString *first = [[parts objectAtIndex:0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            NSString *last = [[parts lastObject] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            BOOL endsPunct = [last hasSuffix:@"."] || [last hasSuffix:@"!"] || [last hasSuffix:@"?"];
            if (!(cCount == 1 && endsPunct &&
                  [first rangeOfString:@" "].location != NSNotFound &&
                  [last rangeOfString:@" "].location != NSNotFound)) {
                allLookLikeProseSentences = NO;
            }
        }
        if (!matchRegex(ln, @"\\S[ ]{2,}\\S")) allMultiSpace = NO;
    }
    if (allPipes || allTabs || allMultiSpace) return YES;
    if (allCommas && sameCommaCount && firstCommas >= 1 && (firstCommas >= 2 || !allLookLikeProseSentences)) return YES;
    return NO;
}

static NSArray *classifySelectionTypes(NSString *raw) {
    NSMutableArray *types = [NSMutableArray arrayWithObject:@"text"];
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return types;

    if (looksLikeDelimitedTable(raw)) {
        [types addObject:@"delimited_table"];
    }

    // Email address
    if ([trimmed length] <= 254 &&
        [trimmed rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location == NSNotFound &&
        matchRegex(trimmed, @"^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$")) {
        [types addObject:@"email"];
    }

    // Date or time
    if ([trimmed length] <= 80) {
        NSString *monthPat = @"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)";
        NSString *timeOpt = @"(?:[T ]+(?:at\\s+)?\\d{1,2}(?::\\d{2})?(?:\\s*(?:am|pm))?)?";
        BOOL isDate =
            matchRegex(trimmed, [NSString stringWithFormat:@"^\\d{4}-\\d{2}-\\d{2}%@$", timeOpt]) ||
            matchRegex(trimmed, [NSString stringWithFormat:@"^\\d{1,2}/\\d{1,2}/\\d{4}%@$", timeOpt]) ||
            matchRegex(trimmed, [NSString stringWithFormat:@"^%@\\s+\\d{1,2}(?:st|nd|rd|th)?(?:,?\\s*\\d{4})?%@$", monthPat, timeOpt]) ||
            matchRegex(trimmed, [NSString stringWithFormat:@"^\\d{1,2}(?:st|nd|rd|th)?\\s+%@(?:,?\\s*\\d{4})?%@$", monthPat, timeOpt]) ||
            matchRegex(trimmed, [NSString stringWithFormat:@"^(?:today|tomorrow|yesterday|monday|tuesday|wednesday|thursday|friday|saturday|sunday)%@$", timeOpt]);
        if (isDate) [types addObject:@"date"];
    }

    // Terminal / compiler / runtime error excerpt
    if (matchRegex(trimmed, @"(?:\\berror:|\\bfatal:|undefined reference|traceback \\(most recent call last\\)|segmentation fault|\\bexception:|\\bassertionerror|\\bsyntaxerror|\\btypeerror|\\bnameerror|command not found|:\\d+:\\d+:|\\bline\\s+\\d+)")) {
        [types addObject:@"terminal_error"];
    }

    // Single word or short 1-3 word phrase
    if ([trimmed length] <= 48 &&
        [trimmed rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound &&
        ![types containsObject:@"email"] &&
        ![types containsObject:@"date"] &&
        ![types containsObject:@"terminal_error"] &&
        matchRegex(trimmed, @"^[A-Za-z][A-Za-z'\\-]*(?:\\s+[A-Za-z][A-Za-z'\\-]*){0,2}$")) {
        [types addObject:@"word"];
    }

    return types;
}

static NSString *extractDocumentSelection(id view) {
    if (!view || ![view respondsToSelector:@selector(lumenSelectableDocument)] ||
        ![view lumenSelectableDocument]) return nil;
    Ivar ivar = class_getInstanceVariable([view class], "selection");
    if (!ivar) return nil;
    id val = object_getIvar(view, ivar);
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : nil;
}

static NSUInteger countLines(NSString *text) {
    NSUInteger len = [text length];
    if (!len) return 0;
    NSUInteger lines = 0;
    for (NSUInteger i = 0; i < len; lines++) {
        i = NSMaxRange([text lineRangeForRange:NSMakeRange(i, 0)]);
    }
    return lines;
}

static BOOL revalidateActionSelection(LMActionSelection *sel, BOOL requireEditable, NSString **outReason) {
    if (!sel || sel->consumed || sel->invalidated) {
        if (outReason) *outReason = @"The selection changed or is no longer active.";
        return NO;
    }
    if (privateSelectionContext(sel->window, sel->view)) {
        if (outReason) *outReason = @"Protected fields cannot be accessed by selection services.";
        return NO;
    }
    if (![sel->window isVisible]) {
        if (outReason) *outReason = @"The original window is no longer available.";
        return NO;
    }
    if (LMWindowHasActiveSheet(sel->window)) {
        if (outReason) *outReason = @"A review dialog is open in the original window.";
        return NO;
    }
    if ([sel->view window] != sel->window) {
        if (outReason) *outReason = @"The original text view was detached.";
        return NO;
    }
    id fr = unwrapSelectionResponder([sel->window firstResponder]);
    if (fr != sel->view) {
        if (outReason) *outReason = @"The active field or tab changed before the result could be applied.";
        return NO;
    }
    if (sel->isDocumentView) {
        NSString *current = extractDocumentSelection(sel->view);
        if (!current || ![current isEqualToString:sel->originalText]) {
            if (outReason) *outReason = @"The document selection changed.";
            return NO;
        }
        if (requireEditable) {
            if (outReason) *outReason = @"This selection is read-only.";
            return NO;
        }
        return YES;
    }
    NSTextView *tv = sel->view;
    if (![tv isKindOfClass:[NSTextView class]] || [tv delegate] != sel->delegate) {
        if (outReason) *outReason = @"The source editor changed.";
        return NO;
    }
    if (sel->identity && (![tv respondsToSelector:@selector(lumenInsertionIdentity)] ||
                          ![sel->identity isEqual:[tv lumenInsertionIdentity]])) {
        if (outReason) *outReason = @"The active document tab changed before the result could be applied.";
        return NO;
    }
    if (!NSEqualRanges(sel->range, [tv selectedRange])) {
        if (outReason) *outReason = @"The selection changed before the result could be applied.";
        return NO;
    }
    NSString *full = [tv string] ?: @"";
    if ((sel->originalFullText && ![full isEqualToString:sel->originalFullText]) ||
        NSMaxRange(sel->range) > [full length] ||
        ![[full substringWithRange:sel->range] isEqualToString:sel->originalText]) {
        if (outReason) *outReason = @"The source text changed before the result could be applied. Your edits were kept.";
        return NO;
    }
    if (requireEditable && !acceptsHistory(tv)) {
        if (outReason) *outReason = @"The target field is no longer editable.";
        return NO;
    }
    return YES;
}

static void invalidateTrackedSelections(BOOL forceAll, NSWindow *closingWindow) {
    if (!activeActionSelections) return;
    for (LMActionSelection *sel in [[activeActionSelections copy] autorelease]) {
        if (sel->consumed || sel->invalidated) continue;
        BOOL stale = forceAll || (closingWindow && sel->window == closingWindow) ||
                     !revalidateActionSelection(sel, NO, NULL);
        if (stale) {
            sel->invalidated = YES;
            if (sel->fd >= 0) {
                sendJSONOnFD(sel->fd, [NSDictionary dictionaryWithObject:@"invalidated" forKey:@"event"]);
            }
        }
    }
}

static gboolean handleActionSelectionRequest(int fd, GIOCondition flags, gpointer context) {
    LMActionSelection *sel = context;
    NSData *data = (flags & G_IO_IN) ? receiveMessage(fd) : nil;
    if (!data || (flags & (G_IO_HUP | G_IO_ERR))) {
        sel->sourceId = 0;
        [sel closeChannel];
        [activeActionSelections removeObjectIdenticalTo:sel];
        [sel release];
        return G_SOURCE_REMOVE;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Invalid selection request.", @"reason", nil]);
        return G_SOURCE_CONTINUE;
    }
    NSDictionary *req = obj;
    NSString *op = [req objectForKey:@"op"];
    if (![op isKindOfClass:[NSString class]]) return G_SOURCE_CONTINUE;

    if ([op isEqualToString:@"peek"] || [op isEqualToString:@"consume"]) {
        NSString *reason = nil;
        if (!revalidateActionSelection(sel, NO, &reason)) {
            sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                reason ?: @"Selection unavailable.", @"reason", nil]);
            if ([op isEqualToString:@"consume"]) goto finish;
            return G_SOURCE_CONTINUE;
        }
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            sel->originalText ?: @"", @"text",
            [NSNumber numberWithUnsignedLongLong:sel->revision], @"revision", nil]);
        if ([op isEqualToString:@"consume"]) {
            sel->consumed = YES;
            goto finish;
        }
        return G_SOURCE_CONTINUE;
    }

    if ([op isEqualToString:@"replace"] || [op isEqualToString:@"insert_below"]) {
        BOOL insertBelow = [op isEqualToString:@"insert_below"];
        id revObj = [req objectForKey:@"revision"];
        uint64_t reqRev = [revObj isKindOfClass:[NSNumber class]] ? [revObj unsignedLongLongValue] : UINT64_MAX;
        NSString *replacement = [req objectForKey:@"text"];
        NSString *reason = nil;
        if (reqRev != sel->revision) {
            reason = @"The source text changed before the result could be applied. Your edits were kept.";
            sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok", reason, @"reason", nil]);
            goto finish;
        }
        if (![replacement isKindOfClass:[NSString class]]) {
            sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Invalid replacement text.", @"reason", nil]);
            goto finish;
        }
        if (!revalidateActionSelection(sel, YES, &reason)) {
            sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                reason ?: @"The source text changed before the result could be applied. Your edits were kept.",
                @"reason", nil]);
            goto finish;
        }
        NSTextView *tv = sel->view;
        sel->consumed = YES;
        if (insertBelow) {
            NSRange afterRange = NSMakeRange(NSMaxRange(sel->range), 0);
            [tv setSelectedRange:afterRange];
            NSString *appended = [NSString stringWithFormat:@"\n\n%@", replacement];
            [tv breakUndoCoalescing];
            [tv insertText:appended];
            [tv breakUndoCoalescing];
        } else {
            [tv breakUndoCoalescing];
            [tv insertText:replacement];
            [tv breakUndoCoalescing];
        }
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"]);
        goto finish;
    }

    sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        @"Unsupported request.", @"reason", nil]);
    return G_SOURCE_CONTINUE;

finish:
    sel->sourceId = 0;
    [sel closeChannel];
    [activeActionSelections removeObjectIdenticalTo:sel];
    [sel release];
    return G_SOURCE_REMOVE;
}

// Only the launching shell can request a read-only console snapshot. An
// ordinary Python process, a replacement shell or an Actions client cannot
// opt into this path by supplying an operation name or a window number.
static NSInteger lastSeatWindow;

static BOOL consoleParent(pid_t pid) {
    if (pid <= 1 || pid != getppid()) return NO;
    char path[64];
    struct stat actual, expected;
    snprintf(path, sizeof(path), "/proc/%d/exe", pid);
    if (stat(path, &actual) || stat("/usr/bin/python3", &expected) ||
        actual.st_dev != expected.st_dev || actual.st_ino != expected.st_ino) return NO;
    snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
    gchar *args = NULL;
    gsize size = 0;
    if (!g_file_get_contents(path, &args, &size, NULL)) return NO;
    static const char installed[] = "/usr/bin/python3\0-B\0-E\0-s\0-u\0/usr/lib/lumenstep/desktop/shell.py";
    static const char nested[] = "python3\0-u\0/desktop/shell.py";
    static const char unbuffered[] = "python3\0-Bu\0/desktop/shell.py";
    BOOL ok = (size == sizeof(installed) && !memcmp(args, installed, size)) ||
              (size == sizeof(nested) && !memcmp(args, nested, size)) ||
              (size == sizeof(unbuffered) && !memcmp(args, unbuffered, size));
    g_free(args);
    return ok;
}

static NSDictionary *consoleSnapshot(void) {
    // AppKit can keep a key window after the seat moved to the console.
    // Never fall back to mainWindow, another document or an arbitrary view.
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return nil;
    NSString *directory = [NSString stringWithUTF8String:runtime];
    for (NSString *name in [NSArray arrayWithObjects:@"locked", @"sharing", @"presenting", nil]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:[directory stringByAppendingPathComponent:name]]) return nil;
    }
    NSWindow *w = lastSeatWindow ? [NSApp windowWithWindowNumber:lastSeatWindow] : nil;
    id responder = unwrapSelectionResponder([w firstResponder]);
    if (!w || keyboardFocus || ![w isVisible] || [w isMiniaturized] || [NSApp modalWindow] ||
        [w attachedSheet] || privateSelectionContext(w, responder) ||
        [NSClassFromString(@"LMReview") activeIn:w] || [NSClassFromString(@"LMPrintSheet") activeIn:w]) return nil;
    id source = [responder respondsToSelector:@selector(lumenConsoleSelection)] ? responder : [w delegate];
    if (![source respondsToSelector:@selector(lumenConsoleSelection)]) return nil;
    NSDictionary *selection = [source lumenConsoleSelection];
    if (!selection) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:selection, @"selection",
        [NSNumber numberWithInteger:lastSeatWindow], @"window",
        [NSNumber numberWithUnsignedLongLong:textRevision], @"revision", nil];
}

static gboolean captureActions(int listener, GIOCondition flags, gpointer unused) {
    int fd = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
    if (fd < 0) return G_SOURCE_CONTINUE;
    struct ucred peer;
    socklen_t size = sizeof(peer);
    char path[64];
    struct stat actual, expected;
    const char *binary = getenv("LUMEN_INSTALLED")
        ? "/usr/lib/lumenstep/opt/LumenActions.app/LumenActions"
        : "/opt/LumenActions.app/LumenActions";
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) || peer.uid != getuid()) goto reject;
    if (consoleParent(peer.pid)) {
        sendJSONOnFD(fd, consoleSnapshot() ?: [NSDictionary dictionary]);
        goto reject;
    }
    snprintf(path, sizeof(path), "/proc/%d/exe", peer.pid);
    if (stat(path, &actual) || stat(binary, &expected) ||
        actual.st_dev != expected.st_dev || actual.st_ino != expected.st_ino) goto reject;

    NSWindow *window = [NSApp keyWindow] ?: [NSApp mainWindow];
    id responder = unwrapSelectionResponder([window firstResponder]);
    if (privateSelectionContext(window, responder)) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"protected",
            [NSArray array], @"types",
            [NSNumber numberWithInt:0], @"count",
            [NSNumber numberWithBool:NO], @"editable", nil]);
        goto reject;
    }

    BOOL isDoc = NO;
    BOOL isCaret = NO;
    BOOL editable = NO;
    NSRange range = NSMakeRange(0, 0);
    NSString *selected = nil;
    id identity = nil;
    int anchor[4] = {0, 0, 0, 0};

    if ([responder isKindOfClass:[NSTextView class]]) {
        NSTextView *tv = (NSTextView *)responder;
        if (![tv hasMarkedText]) {
            range = [tv selectedRange];
            NSString *full = [tv string] ?: @"";
            if (range.length > 0 && NSMaxRange(range) <= [full length]) {
                selected = [full substringWithRange:range];
                editable = [tv isEditable];
                if ([tv respondsToSelector:@selector(lumenInsertionIdentity)]) {
                    identity = [tv lumenInsertionIdentity];
                    if (!identity) selected = nil;
                }
            } else if (range.length == 0 && range.location <= [full length] && acceptsHistory(tv)) {
                isCaret = YES;
                selected = @"";
                editable = YES;
                if ([tv respondsToSelector:@selector(lumenInsertionIdentity)]) {
                    identity = [tv lumenInsertionIdentity];
                    if (!identity) { selected = nil; isCaret = NO; }
                }
            }
            NSLayoutManager *layout = [tv layoutManager];
            NSTextContainer *container = [tv textContainer];
            if (selected != nil && layout && container) {
                NSUInteger caret = MIN(range.location, [full length]);
                NSRect r = [layout insertionPointRectForCharacterIndex:caret inTextContainer:container];
                NSPoint origin = [tv textContainerOrigin];
                r = NSOffsetRect(r, origin.x, origin.y);
                NSRect wr = [tv convertRect:r toView:nil];
                anchor[0] = (int)lround(NSMinX(wr));
                anchor[1] = (int)lround(NSMinY(wr));
                anchor[2] = (int)lround(NSWidth(wr));
                anchor[3] = (int)lround(NSHeight(wr));
            }
        }
    } else if (responder && [responder respondsToSelector:@selector(lumenSelectableDocument)] &&
               [responder lumenSelectableDocument]) {
        selected = extractDocumentSelection(responder);
        if ([selected length]) {
            isDoc = YES;
            editable = NO;
            range = NSMakeRange(0, [selected length]);
        }
    }

    const char *utf8 = selected ? [selected UTF8String] : NULL;
    if (!selected || (!isCaret && ![selected length]) || !utf8 || strlen(utf8) > 32768) {
        sendJSONOnFD(fd, [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"protected",
            [NSArray array], @"types",
            [NSNumber numberWithInt:0], @"count",
            [NSNumber numberWithBool:NO], @"editable", nil]);
        goto reject;
    }

    if (!activeActionSelections) activeActionSelections = [NSMutableArray new];
    LMActionSelection *sel = [LMActionSelection new];
    // The largest text offered, 32 KB, can take six times that once escaped.
    int room = 256 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &room, sizeof(room));
    sel->fd = fd;
    sel->window = [window retain];
    sel->view = [responder retain];
    sel->delegate = [responder respondsToSelector:@selector(delegate)] ? [responder delegate] : nil;
    sel->identity = [identity retain];
    sel->range = range;
    sel->revision = ++nextActionSelectionRevision;
    sel->originalText = [selected copy];
    if (!isDoc && [responder isKindOfClass:[NSTextView class]]) {
        sel->originalFullText = [([(NSTextView *)responder string] ?: @"") copy];
    }
    sel->editable = editable;
    sel->isDocumentView = isDoc;
    [activeActionSelections addObject:sel];

    NSArray *types = isCaret ? [NSArray arrayWithObject:@"caret"] : classifySelectionTypes(selected);
    NSDictionary *meta = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"protected",
        types, @"types",
        [NSNumber numberWithInt:1], @"count",
        [NSNumber numberWithBool:editable], @"editable",
        [NSNumber numberWithUnsignedLongLong:sel->revision], @"revision",
        [NSNumber numberWithUnsignedInteger:[selected length]], @"char_count",
        [NSNumber numberWithUnsignedInteger:(isCaret ? 0 : countLines(selected))], @"line_count",
        [NSArray arrayWithObjects:
            [NSNumber numberWithInt:anchor[0]],
            [NSNumber numberWithInt:anchor[1]],
            [NSNumber numberWithInt:anchor[2]],
            [NSNumber numberWithInt:anchor[3]], nil], @"anchor", nil];
    sendJSONOnFD(fd, meta);
    sel->sourceId = g_unix_fd_add(fd, G_IO_IN | G_IO_HUP | G_IO_ERR, handleActionSelectionRequest, sel);
    return G_SOURCE_CONTINUE;

reject:
    close(fd);
    return G_SOURCE_CONTINUE;
}

static void registerActions(void) {
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return;
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    int n = snprintf(addr.sun_path + 1, sizeof(addr.sun_path) - 1, "lumen-actions-%d", getpid());
    if (bind(fd, (void *)&addr, offsetof(struct sockaddr_un, sun_path) + 1 + n) || listen(fd, 4)) {
        close(fd);
        return;
    }
    g_unix_fd_add(fd, G_IO_IN, captureActions, NULL);
}

static IMP origAddMenuIMP, origActivateIMP;

static id lmTextMenuEditor(id self) {
    Ivar ivar = class_getInstanceVariable([self class], "editor");
    return ivar ? object_getIvar(self, ivar) : nil;
}

static BOOL menuHasAction(NSMenu *menu, SEL action) {
    for (NSMenuItem *it in [menu itemArray]) {
        if (sel_isEqual([it action], action)) return YES;
    }
    return NO;
}

static id lmQuickInsertAddMenu(id self, SEL _cmd, NSMenu *menu, NSArray *commands, NSPoint point) {
    id rawTarget = lmTextMenuEditor(self);
    if (!rawTarget) {
        rawTarget = [[NSApp keyWindow] firstResponder];
    }
    NSTextView *editor = [rawTarget isKindOfClass:[NSTextView class]] ? (NSTextView *)rawTarget : nil;
    BOOL offerActions = hasEligibleSelection(rawTarget);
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
    if (menu && offerActions && !menuHasAction(menu, @selector(lumenShowActions:))) {
        if ([menu numberOfItems] > 0 && ![[menu itemAtIndex:[menu numberOfItems] - 1] isSeparatorItem]) {
            [menu addItem:[NSMenuItem separatorItem]];
        }
        NSMenuItem *act = [[[NSMenuItem alloc] initWithTitle:@"Actions…"
            action:@selector(lumenShowActions:) keyEquivalent:@""] autorelease];
        [act setTarget:NSApp];
        [act setEnabled:YES];
        [menu addItem:act];
    }
    NSArray *patchedCommands = commands;
    if (commands) {
        NSInteger histIdx = -1;
        BOOL hasQI = NO;
        BOOL hasAct = NO;
        for (NSUInteger i = 0; i < [commands count]; i++) {
            NSMenuItem *it = [commands objectAtIndex:i];
            if (sel_isEqual([it action], @selector(lumenQuickInsert:))) hasQI = YES;
            if (sel_isEqual([it action], @selector(lumenShowActions:))) hasAct = YES;
            if (histIdx < 0 && sel_isEqual([it action], @selector(lumenPasteFromHistory:))) histIdx = (NSInteger)i;
        }
        NSMutableArray *mut = nil;
        if (!hasQI && histIdx >= 0) {
            mut = [[commands mutableCopy] autorelease];
            NSMenuItem *qi = [[[NSMenuItem alloc] initWithTitle:@"Quick Insert…"
                action:@selector(lumenQuickInsert:) keyEquivalent:@""] autorelease];
            [qi setEnabled:acceptsHistory(editor)];
            [mut insertObject:qi atIndex:(NSUInteger)(histIdx + 1)];
        }
        if (offerActions && !hasAct) {
            if (!mut) mut = [[commands mutableCopy] autorelease];
            if ([mut count] > 0 && ![[mut lastObject] isSeparatorItem]) {
                [mut addObject:[NSMenuItem separatorItem]];
            }
            NSMenuItem *act = [[[NSMenuItem alloc] initWithTitle:@"Actions…"
                action:@selector(lumenShowActions:) keyEquivalent:@""] autorelease];
            [act setTarget:NSApp];
            [act setEnabled:YES];
            [mut addObject:act];
        }
        if (mut) patchedCommands = mut;
    }
    typedef id (*AddMenuFn)(id, SEL, NSMenu *, NSArray *, NSPoint);
    return ((AddMenuFn)origAddMenuIMP)(self, _cmd, menu, patchedCommands, point);
}

static void lmQuickInsertActivate(id self, SEL _cmd, id pane, BOOL keyboard) {
    if (pane && [pane respondsToSelector:@selector(accessibilitySelectedChildren)]) {
        NSArray *sel = [pane performSelector:@selector(accessibilitySelectedChildren)];
        if ([sel count] == 1) {
            NSMenuItem *item = [sel objectAtIndex:0];
            if ([item isKindOfClass:[NSMenuItem class]] && [item isEnabled] && ![item menu]) {
                if (sel_isEqual([item action], @selector(lumenQuickInsert:))) {
                    id raw = lmTextMenuEditor(self);
                    NSTextView *editor = [raw isKindOfClass:[NSTextView class]] ? (NSTextView *)raw : nil;
                    if ([self respondsToSelector:@selector(dismiss:)]) {
                        [self performSelector:@selector(dismiss:) withObject:nil];
                    }
                    if (editor && acceptsHistory(editor)) [editor lumenQuickInsert:nil];
                    return;
                }
                if (sel_isEqual([item action], @selector(lumenShowActions:))) {
                    if ([self respondsToSelector:@selector(dismiss:)]) {
                        [self performSelector:@selector(dismiss:) withObject:nil];
                    }
                    [NSApp lumenShowActions:nil];
                    return;
                }
            }
        }
    }
    typedef void (*ActivateFn)(id, SEL, id, BOOL);
    ((ActivateFn)origActivateIMP)(self, _cmd, pane, keyboard);
}

static void installQuickInsertContextMenus(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class menuClass = NSClassFromString(@"LMTextMenu");
    if (!menuClass) return;
    Method mAdd = class_getInstanceMethod(menuClass, @selector(addMenu:commands:at:));
    Method mAct = class_getInstanceMethod(menuClass, @selector(activate:keyboard:));
    if (!mAdd || !mAct) return;
    origAddMenuIMP = method_setImplementation(mAdd, (IMP)lmQuickInsertAddMenu);
    origActivateIMP = method_setImplementation(mAct, (IMP)lmQuickInsertActivate);
    installed = YES;
}

// The archive and the running app keep their original key equivalents. Those
// are the defaults again as soon as an override disappears from the snapshot.
@interface NSObject (LumenCommandIdentity)
// Optional on the explicit target. Return a stable, app-wide identifier
// independent of the displayed title, or nil to leave this item out.
- (NSString *)lumenShortcutIdentifierForMenuItem:(NSMenuItem *)item;
- (BOOL)lumenWantsPhysicalKeys;
- (BOOL)lumenTakesKey:(NSEvent *)event;
- (void)lumenNoteInputInWindow:(NSWindow *)window;
@end

static NSString *shortcutApp;
static NSDictionary *appBindings(void) {
    id apps=[LMShortcutSnapshot() objectForKey:@"applications"];
    id bindings=shortcutApp && [apps isKindOfClass:[NSDictionary class]] ? [apps objectForKey:shortcutApp] : nil;
    return [bindings isKindOfClass:[NSDictionary class]] ? [[bindings retain] autorelease] : nil;
}

static BOOL validAppKey(NSString *key) {
    if (![key isKindOfClass:[NSString class]] || [key length]<5 || [key length]>16) return NO;
    unichar c=[key characterAtIndex:[key length]-1];
    if (!(c>='A' && c<='Z') && !(c>='0' && c<='9')) return NO;
    NSString *prefix=[key substringToIndex:[key length]-1];
    return [prefix isEqual:@"Ctrl+"] || [prefix isEqual:@"Alt+"] || [prefix isEqual:@"Ctrl+Alt+"] ||
        [prefix isEqual:@"Ctrl+Shift+"] || [prefix isEqual:@"Alt+Shift+"] || [prefix isEqual:@"Ctrl+Alt+Shift+"];
}

static NSArray *bindingForCommand(NSDictionary *bindings, NSString *command) {
    id keys=[bindings objectForKey:command];
    if (![keys isKindOfClass:[NSArray class]] || [keys count]>2) return nil;
    for (id key in keys) if (!validAppKey(key)) return nil;
    if ([keys count]==2 && [[keys firstObject] isEqual:[keys lastObject]]) return nil;
    return keys;
}

static NSString *commandName(NSMenuItem *item) {
    if (![item action] || [item isSeparatorItem] || [item submenu] || LMMenuDesktopShortcut([item action])) return nil;
    id target=[item target];
    NSString *name=[target respondsToSelector:@selector(lumenShortcutIdentifierForMenuItem:)] ?
        [target lumenShortcutIdentifierForMenuItem:item] : NSStringFromSelector([item action]);
    if (![name isKindOfClass:[NSString class]] || ![name length] || [name length]>97) return nil;
    const char *s=[name UTF8String];
    if (!s || !g_ascii_isalpha(*s)) return nil;
    size_t length=1;
    while (g_ascii_isalnum(s[length]) || s[length]=='_' || s[length]=='.' || s[length]=='-') length++;
    if (length>96 || length+(s[length]==':')!=[name length]) return nil;
    return name;
}

// Index the whole tree, including disabled and parameterized siblings. A
// selector used twice cannot identify either item, even in different menus.
static void indexMenu(NSMenu *menu, NSMutableDictionary *commands) {
    for (NSMenuItem *item in [menu itemArray]) {
        if ([item submenu]) {
            indexMenu([item submenu],commands);
            continue;
        }
        NSString *name=commandName(item);
        if (!name) continue;
        BOOL distinct=![commands objectForKey:name] && ![item representedObject] && ![item tag] &&
            ![[menu delegate] respondsToSelector:@selector(menuNeedsUpdate:)] &&
            ![[item target] isKindOfClass:[NSWindow class]] && menu!=[NSApp servicesMenu] &&
            (![[item keyEquivalent] length] || validAppKey(shortcutLabelForItem(item)));
        [commands setObject:distinct ? (id)item : (id)[NSNull null] forKey:name];
    }
}

static NSDictionary *menuCommands(void) {
    if (!shortcutApp) return nil;
    NSMutableDictionary *commands=[NSMutableDictionary dictionary];
    indexMenu([NSApp mainMenu],commands);
    return commands;
}

static void wireString(DbusmenuMenuitem *wire, const char *property, NSString *value) {
    if (value) dbusmenu_menuitem_property_set(wire,property,[value UTF8String]);
    else if (dbusmenu_menuitem_property_get(wire,property)) dbusmenu_menuitem_property_remove(wire,property);
}

static void exportShortcuts(DbusmenuMenuitem *parent, NSDictionary *commands, NSDictionary *bindings) {
    for (GList *link=dbusmenu_menuitem_get_children(parent);link;link=link->next) {
        DbusmenuMenuitem *wire=link->data;
        NSMenuItem *item=g_object_get_data(G_OBJECT(wire),"appkit-item");
        if ([item submenu]) {
            exportShortcuts(wire,commands,bindings);
            continue;
        }
        NSString *name=commands ? commandName(item) : nil;
        if (name && [commands objectForKey:name]!=item) name=nil;
        NSArray *keys=name ? bindingForCommand(bindings,name) : nil;
        wireString(wire,"x-lumen-app",name ? shortcutApp : nil);
        wireString(wire,"x-lumen-command",name);
        wireString(wire,"x-lumen-default",name ? shortcutLabelForItem(item) : nil);
        wireString(wire,"x-lumen-alternate",[keys count]>1 ? [keys lastObject] : nil);
        shortcut(item,wire,keys ? [keys firstObject] ?: @"" : LMMenuDesktopShortcut([item action]));
    }
}

// A submenu may just have rebuilt itself, changing uniqueness elsewhere.
static void publishShortcuts(DbusmenuMenuitem *wire) {
    while (dbusmenu_menuitem_get_parent(wire)) wire=dbusmenu_menuitem_get_parent(wire);
    exportShortcuts(wire,menuCommands(),appBindings());
}

static NSString *eventShortcut(NSEvent *event) {
    NSUInteger flags=[event modifierFlags];
    if (!(flags&(NSCommandKeyMask|NSAlternateKeyMask)) || (flags&NSControlKeyMask)) return nil;
    NSString *key=[event charactersIgnoringModifiers];
    if ([key length]!=1) return nil;
    // The backend delivers XKB keycodes (evdev + 8). For a shifted symbol
    // on the number row, use its digit without assuming US punctuation.
    int code=(int)[event keyCode]-8;
    if ((flags&NSShiftKeyMask) && code>=KEY_1 && code<=KEY_0 &&
        ![[NSCharacterSet alphanumericCharacterSet] characterIsMember:[key characterAtIndex:0]])
        key=[NSString stringWithFormat:@"%d",(code-KEY_1+1)%10];
    return [NSString stringWithFormat:@"%@%@%@%@",flags&NSCommandKeyMask ? @"Ctrl+" : @"",
        flags&NSAlternateKeyMask ? @"Alt+" : @"",flags&NSShiftKeyMask ? @"Shift+" : @"",[key uppercaseString]];
}

static BOOL shortcutWindowReady(NSWindow *window) {
    return window && [window windowNumber]==keyboardFocus && [NSApp keyWindow]==window && !menuBlocked(window);
}

static BOOL handleAppKey(NSEvent *event) {
    NSString *key=eventShortcut(event);
    if (!validAppKey(key)) return NO;
    NSDictionary *bindings=appBindings();
    if (![bindings count]) return NO;
    NSWindow *window=[event window];
    id focus=[window firstResponder];
    if (([focus respondsToSelector:@selector(lumenWantsPhysicalKeys)] && [focus lumenWantsPhysicalKeys]) ||
        ([focus respondsToSelector:@selector(lumenTakesKey:)] && [focus lumenTakesKey:event]) ||
        ([focus respondsToSelector:@selector(hasMarkedText)] && [focus hasMarkedText])) return NO;
    Class popup=NSClassFromString(@"LMTextMenu");
    for (NSView *view in [[window contentView] subviews])
        if ([view isKindOfClass:popup]) return NO;

    NSDictionary *commands=menuCommands();
    NSString *match=nil;
    BOOL removed=NO;
    for (NSString *name in bindings) {
        NSArray *keys=bindingForCommand(bindings,name);
        if (!keys) continue;
        NSMenuItem *item=[commands objectForKey:name];
        if ([keys containsObject:key]) {
            if (match || !item || (id)item==[NSNull null]) return YES;
            match=name;
        }
        if (item && (id)item!=[NSNull null] && [shortcutLabelForItem(item) isEqual:key]) removed=YES;
    }
    // A disabled, replaced or removed command must not fall through to a
    // second implementation of its old accelerator in a window or text view.
    if (!match) return removed;
    if ([event isARepeat] || !shortcutWindowReady(window)) return YES;
    NSMenuItem *item=[commands objectForKey:match];
    NSMenu *menu=[item menu];
    [menu update];
    if ([menuCommands() objectForKey:match]!=item || [item menu]!=menu || ![item isEnabled] ||
        !shortcutWindowReady(window) || [window firstResponder]!=focus) return YES;
    NSInteger index=[menu indexOfItem:item];
    if (index>=0) {
        id theme=[GSTheme theme];
        if ([theme respondsToSelector:@selector(lumenNoteInputInWindow:)]) [theme lumenNoteInputInWindow:window];
        [menu performActionForItemAtIndex:index];
    }
    return YES;
}

// Some apps intercept accelerators in their own NSApplication subclass,
// before the theme, NSWindow, text editing and NSMenu get a chance.
static IMP originalSendEvent;
static void sendAppEvent(id app, SEL cmd, NSEvent *event) {
    if ([event type]==NSKeyDown && handleAppKey(event)) return;
    ((void (*)(id,SEL,id))originalSendEvent)(app,cmd,event);
}

static void installAppShortcuts(void) {
    const char *name=getenv("LUMEN_APP_ID");
    if (!name || !g_application_id_is_valid(name) || !getenv("LUMEN_NATIVE")) return;
    if (!shortcutApp) shortcutApp=[[NSString alloc] initWithUTF8String:name];
    Method method=class_getInstanceMethod([NSApp class],@selector(sendEvent:));
    if (method && method_getImplementation(method)!=(IMP)sendAppEvent)
        originalSendEvent=method_setImplementation(method,(IMP)sendAppEvent);
}

static void syncMenu(NSMenu *menu, DbusmenuMenuitem *parent);
static gboolean refreshItem(DbusmenuMenuitem *wire, gpointer data) {
    syncMenu([(NSMenuItem *)data submenu], wire);
    publishShortcuts(wire);
    return FALSE;
}
static void syncMenu(NSMenu *menu, DbusmenuMenuitem *parent) {
    if (menu == [NSApp mainMenu]) {
        NSMenu *helpMenu = nil;
        for (NSMenuItem *top in [menu itemArray]) {
            if ([[top title] isEqualToString:@"Help"] && [top submenu]) {
                helpMenu = [top submenu];
                break;
            }
        }
        if (!helpMenu) {
            helpMenu = [[[NSMenu alloc] initWithTitle:@"Help"] autorelease];
            NSMenuItem *helpContainer = [[[NSMenuItem alloc] initWithTitle:@"Help" action:NULL keyEquivalent:@""] autorelease];
            [helpContainer setSubmenu:helpMenu];
            [menu addItem:helpContainer];
        }
        if (!menuHasAction(helpMenu, @selector(lumenShowActions:))) {
            NSMenuItem *act = [[[NSMenuItem alloc] initWithTitle:@"Actions…"
                action:@selector(lumenShowActions:) keyEquivalent:@""] autorelease];
            [act setTarget:NSApp];
            [helpMenu insertItem:act atIndex:0];
            if ([helpMenu numberOfItems] > 1) {
                [helpMenu insertItem:[NSMenuItem separatorItem] atIndex:1];
            }
        }
    }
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
    NSWindow *activeWin = [NSApp keyWindow] ?: [NSApp mainWindow];
    BOOL sheetOpen = activeWin && LMWindowHasActiveSheet(activeWin);
    link=dbusmenu_menuitem_get_children(parent);
    for (NSMenuItem *item in items) {
        DbusmenuMenuitem *wire;
        if (replace) {
            wire=dbusmenu_menuitem_new();
            g_object_set_data_full(G_OBJECT(wire),"appkit-item",[item retain],releaseItem);
            g_signal_connect(wire,"item-activated",G_CALLBACK(activateItem),item);
            if ([item submenu]) g_signal_connect(wire,"about-to-show",G_CALLBACK(refreshItem),item);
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
                enabled=acceptsHistory((id)[activeWin firstResponder]);
            else if (sel_isEqual([item action], @selector(lumenShowActions:)))
                enabled=![NSApp modalWindow] && !sheetOpen;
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

static const char *kMCPXML =
    "<node><interface name='org.lumenstep.MCP'>"
    "<method name='GetContext'><arg type='s' name='json' direction='out'/></method>"
    "<method name='Perform'><arg type='s' name='operation' direction='in'/><arg type='s' name='args_json' direction='in'/><arg type='s' name='json' direction='out'/></method>"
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

@interface LumenMenus : NSObject <RunLoopEvents> {
    GDBusConnection *bus;
    DbusmenuServer *server;
    DbusmenuMenuitem *root;
    unsigned int registered;
    NSMutableSet *watched;
    NSArray *modes;
    NSArray *pendingModes;      // where the update that waits was asked for
    NSTimer *timer;
    BOOL menuPending;
    NSTimeInterval lastPublished;
    NSDictionary *publishedShortcuts;
    char *appID;
    guint appNameOwner;
    guint appObjectId;
    guint appAliasObjectId;
    guint mcpObjectId;
    guint mcpAliasObjectId;
    BOOL selectionInvalidationPending;
}
- (void)registerApplication;
- (void)unregisterApplication;
- (void)pumpSoon:(NSTimeInterval)delay;
- (NSArray *)modesNow;
- (void)pump:(NSTimer *)sender;
- (void)publishMenu;
- (void)publishForReader;
- (gint)watch;
@end

// Items are validated when someone reads them. The panel and Actions ask a menu before they show it and once a second
// while it shows. A program that reads the tree itself gets it as it is then: this runs before the read is answered.
static gboolean menuRead(gpointer bridge) {
    [(LumenMenus *)bridge publishForReader];
    return G_SOURCE_REMOVE;
}
static gboolean menuShows(DbusmenuMenuitem *root, gpointer bridge) {
    [(LumenMenus *)bridge publishMenu];
    return FALSE;
}
// Runs on GDBus's own thread, before the message is handed to the main one.
static GDBusMessage *incomingMessage(GDBusConnection *bus, GDBusMessage *message, gboolean incoming, gpointer bridge) {
    if (incoming && g_dbus_message_get_message_type(message) == G_DBUS_MESSAGE_TYPE_METHOD_CALL &&
        !g_strcmp0(g_dbus_message_get_path(message), MENU_PATH) &&
        g_str_has_prefix(g_dbus_message_get_member(message) ?: "", "Get"))
        g_idle_add_full(G_PRIORITY_HIGH, menuRead, bridge, NULL);
    return message;
}

static BOOL mcpSessionLocked(void) {
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return NO;
    char lockPath[1024];
    snprintf(lockPath, sizeof(lockPath), "%s/locked", runtime);
    return access(lockPath, F_OK) == 0;
}

static BOOL mcpCallerSameUser(GDBusConnection *bus, const gchar *sender) {
    if (!bus || !sender || !*sender) return NO;
    GVariant *res = g_dbus_connection_call_sync(bus,
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
        "GetConnectionUnixUser", g_variant_new("(s)", sender),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    if (!res) return NO;
    guint32 uid = (guint32)-1;
    g_variant_get(res, "(u)", &uid);
    g_variant_unref(res);
    return uid == (guint32)getuid();
}

static NSString *mcpJSONString(NSDictionary *dict) {
    NSDictionary *safe = [dict isKindOfClass:[NSDictionary class]] ? dict
        : [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Invalid response.", @"error", nil];
    NSData *data = [NSJSONSerialization dataWithJSONObject:safe options:0 error:NULL];
    if (!data || ![data length]) return @"{\"ok\":false,\"error\":\"Serialization failed.\"}";
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] ?: @"{\"ok\":false}";
}

static void handleMCPCall(GDBusConnection *bus, const gchar *sender, const gchar *path,
                          const gchar *interface, const gchar *method, GVariant *args,
                          GDBusMethodInvocation *reply, gpointer data) {
    (void)path; (void)interface;
    const char *appID = (const char *)data;
    if (mcpSessionLocked()) {
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", "{\"ok\":false,\"error\":\"Session is locked.\"}"));
        return;
    }
    if (!mcpCallerSameUser(bus, sender)) {
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", "{\"ok\":false,\"error\":\"Unauthorized caller.\"}"));
        return;
    }
    if (!strcmp(method, "GetContext")) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        [out setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        [out setObject:[NSString stringWithUTF8String:appID ?: ""] forKey:@"app_id"];
        [out setObject:[NSNumber numberWithInt:(int)getpid()] forKey:@"pid"];
        NSWindow *kw = [NSApp keyWindow] ?: [NSApp mainWindow];
        if (kw && !privateSelectionContext(kw, nil)) {
            [out setObject:([kw title] ?: @"") forKey:@"window_title"];
        }
        id target = findActivationTarget(@selector(lumenMCPContext));
        if (target) {
            NSDictionary *ctx = [target lumenMCPContext];
            if ([ctx isKindOfClass:[NSDictionary class]]) [out addEntriesFromDictionary:ctx];
        }
        NSString *json = mcpJSONString(out);
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", [json UTF8String]));
        return;
    }
    if (!strcmp(method, "Perform")) {
        const gchar *opCStr = NULL;
        const gchar *argsCStr = NULL;
        g_variant_get(args, "(&s&s)", &opCStr, &argsCStr);
        NSString *op = opCStr ? [NSString stringWithUTF8String:opCStr] : @"";
        NSDictionary *parsedArgs = [NSDictionary dictionary];
        if (argsCStr && *argsCStr) {
            NSData *raw = [NSData dataWithBytes:argsCStr length:strlen(argsCStr)];
            id obj = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) parsedArgs = obj;
        }
        id target = findActivationTarget(@selector(lumenMCPPerform:arguments:));
        if (!target) {
            g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", "{\"ok\":false,\"error\":\"Operation unsupported by this application.\"}"));
            return;
        }
        NSDictionary *res = [target lumenMCPPerform:op arguments:parsedArgs];
        NSString *json = mcpJSONString(res);
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", [json UTF8String]));
        return;
    }
    g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", "{\"ok\":false,\"error\":\"Unknown method.\"}"));
}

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
    if ([[[NSProcessInfo processInfo] processName] isEqualToString:@"LumenActions"]) return;
    if (bridge) {
        // The theme reinstalls its NSApplication methods on appearance changes.
        if (bridge->bus) installAppShortcuts();
        return;
    }
    bridge=[self new];
    bridge->bus=g_bus_get_sync(G_BUS_TYPE_SESSION,NULL,NULL);
    if (!bridge->bus) return;
    registerSession(bridge->bus);
    registerHistory();
    registerQuickInsert();
    registerActions();
    registerDictation();
    installQuickInsertContextMenus();
    installAppShortcuts();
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
    g_signal_connect(bridge->root,"about-to-show",G_CALLBACK(menuShows),bridge);
    g_dbus_connection_add_filter(bridge->bus,incomingMessage,bridge,NULL);
    bridge->watched=[NSMutableSet new];
    bridge->modes=[[NSArray alloc] initWithObjects:NSDefaultRunLoopMode, NSEventTrackingRunLoopMode,
                                                   NSModalPanelRunLoopMode, nil];
    for (NSString *event in [NSArray arrayWithObjects:NSApplicationDidUpdateNotification,
                              NSWindowDidUpdateNotification, NSWindowDidBecomeKeyNotification,
                              NSMenuDidChangeItemNotification,
                              NSMenuDidAddItemNotification, NSMenuDidRemoveItemNotification, nil])
        [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(changedMenu:) name:event object:nil];
    // GDBus answers on another thread, which only wakes a context that has an owner.
    g_main_context_acquire(NULL);
    [bridge pump:nil];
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
    static const GDBusInterfaceVTable mcpVtable = { .method_call = handleMCPCall };
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(kApplicationXML, NULL);
    if (!node) return;
    GDBusNodeInfo *mcpNode = g_dbus_node_info_new_for_xml(kMCPXML, NULL);
    gchar *objPath = applicationObjectPath(appID);
    appObjectId = g_dbus_connection_register_object(bus, objPath, node->interfaces[0],
        &appVtable, appID, NULL, NULL);
    if (mcpNode) {
        mcpObjectId = g_dbus_connection_register_object(bus, objPath, mcpNode->interfaces[0],
            &mcpVtable, appID, NULL, NULL);
    }
    if (strcmp(objPath, "/org/lumenstep/Application") != 0) {
        appAliasObjectId = g_dbus_connection_register_object(bus, "/org/lumenstep/Application",
            node->interfaces[0], &appVtable, appID, NULL, NULL);
        if (mcpNode) {
            mcpAliasObjectId = g_dbus_connection_register_object(bus, "/org/lumenstep/Application",
                mcpNode->interfaces[0], &mcpVtable, appID, NULL, NULL);
        }
    }
    g_free(objPath);
    g_dbus_node_info_unref(node);
    if (mcpNode) g_dbus_node_info_unref(mcpNode);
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
    if (mcpObjectId) { g_dbus_connection_unregister_object(bus, mcpObjectId); mcpObjectId = 0; }
    if (mcpAliasObjectId) { g_dbus_connection_unregister_object(bus, mcpAliasObjectId); mcpAliasObjectId = 0; }
    g_dbus_connection_flush_sync(bus, NULL, NULL);
}
- (void)willTerminate:(NSNotification *)notice {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(registerApplication) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(flushSelectionInvalidations) object:nil];
    selectionInvalidationPending = NO;
    [self unregisterApplication];
}
- (void)flushSelectionInvalidations {
    selectionInvalidationPending = NO;
    invalidateTrackedSelections(NO, nil);
}
- (void)focusChanged:(NSNotification *)notice {
    keyboardFocus = [[notice object] integerValue];
    if (keyboardFocus > 0) lastSeatWindow = keyboardFocus;
    [self pumpSoon:0];
}
// Every event ends in an update, and what the person did may have changed the menus.
- (void)changedMenu:(NSNotification *)notice {
    if (![NSThread isMainThread]) return;
    // One that waits where the run loop no longer turns, such as under a sheet that just opened, is asked again.
    if (!menuPending || ![pendingModes isEqual:[self modesNow]]) [self pumpSoon:.2];
}
// Where the run loop turns now. GNUstep keeps a spent timer in a mode until that mode runs, so a timer for
// each event in a mode that is not running would pile up there.
- (NSArray *)modesNow {
    NSString *mode = [[NSRunLoop currentRunLoop] currentMode];
    BOOL modal = [NSApp modalWindow] != nil || [mode isEqual:NSModalPanelRunLoopMode];
    BOOL tracking = [mode isEqual:NSEventTrackingRunLoopMode];
    return [NSArray arrayWithObjects:NSDefaultRunLoopMode, modal ? NSModalPanelRunLoopMode
        : tracking ? NSEventTrackingRunLoopMode : nil, modal && tracking ? NSEventTrackingRunLoopMode : nil, nil];
}
- (void)pumpSoon:(NSTimeInterval)delay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pump:) object:nil];
    menuPending = YES;
    [pendingModes release];
    pendingModes = [[self modesNow] retain];
    [self performSelector:@selector(pump:) withObject:nil afterDelay:delay inModes:pendingModes];
}
- (void)changedSelection:(NSNotification *)notice {
    textRevision++;
    if (selectionInvalidationPending) return;
    selectionInvalidationPending = YES;
    NSArray *now = [NSApp modalWindow]
        ? [NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, nil]
        : [NSArray arrayWithObject:NSDefaultRunLoopMode];
    [self performSelector:@selector(flushSelectionInvalidations) withObject:nil afterDelay:0.0 inModes:now];
}
- (void)edited:(NSNotification *)notice {
    editRevision++;
    NSString *name = [notice name];
    if ([name isEqual:NSWindowWillCloseNotification]) {
        textRevision++;
        if ([[notice object] windowNumber] == lastSeatWindow) lastSeatWindow = 0;
        invalidateTrackedSelections(NO, [notice object]);
    } else if ([name isEqual:NSWindowDidBecomeKeyNotification]) {
        NSWindow *w = [notice object];
        if (activeActionSelections) {
            for (LMActionSelection *sel in [[activeActionSelections copy] autorelease]) {
                if (!sel->consumed && !sel->invalidated && sel->window != w) {
                    sel->invalidated = YES;
                    if (sel->fd >= 0) {
                        sendJSONOnFD(sel->fd, [NSDictionary dictionaryWithObject:@"invalidated" forKey:@"event"]);
                    }
                }
            }
        }
    } else if ([name isEqual:@"LumenSessionRevisionChanged"]) {
        textRevision++;
        invalidateTrackedSelections(YES, nil);
    } else {
        textRevision++;
        id obj = [notice object];
        if (activeActionSelections && obj) {
            for (LMActionSelection *sel in [[activeActionSelections copy] autorelease]) {
                if (!sel->consumed && !sel->invalidated && (obj == sel->view || obj == sel->delegate)) {
                    sel->invalidated = YES;
                    if (sel->fd >= 0) {
                        sendJSONOnFD(sel->fd, [NSDictionary dictionaryWithObject:@"invalidated" forKey:@"event"]);
                    }
                }
            }
        }
        invalidateTrackedSelections(NO, nil);
    }
}
- (void)wakeEvery:(NSTimeInterval)seconds {
    if (timer && [timer timeInterval] == seconds) return;
    [timer invalidate];
    timer = [NSTimer timerWithTimeInterval:seconds target:self selector:@selector(pump:) userInfo:nil repeats:YES];
    for (NSString *mode in modes) [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
}
- (void)pump:(NSTimer *)sender {
    installQuickInsertContextMenus();
    BOOL tracking = [activeActionSelections count] > 0;
    if (tracking) invalidateTrackedSelections(NO, nil);
    // Dispatch GDBus callbacks on the AppKit thread without starving user input.
    for (int n=0;n<32 && g_main_context_iteration(NULL,FALSE);n++) {}
    if (menuPending) [self publishMenu];
    gint timeout = [self watch];
    // What another thread adds to GLib wakes this one. What this thread adds outside of here waits for the timer.
    NSTimeInterval wait = tracking ? .1 : 5;
    [self wakeEvery:timeout < 0 ? wait : MAX(.04, MIN(wait, timeout / 1000.))];
}
// Follow what GLib waits for, and return the milliseconds to its next timer, or -1.
- (gint)watch {
    GPollFD some[16], *fds = some;
    gint capacity = 16, count, timeout = -1;
    g_main_context_prepare(NULL, NULL);
    while ((count = g_main_context_query(NULL, G_MAXINT, &timeout, fds, capacity)) > capacity) {
        if (fds != some) g_free(fds);
        fds = g_new(GPollFD, capacity = count);
    }
    NSMutableSet *current = [NSMutableSet set];
    for (gint i=0;i<count;i++)
        if (fds[i].events & G_IO_IN) [current addObject:[NSNumber numberWithInt:fds[i].fd]];
    if (fds != some) g_free(fds);
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    for (NSString *mode in modes) {
        for (NSNumber *fd in watched) if (![current containsObject:fd])
            [loop removeEvent:(void *)(intptr_t)[fd intValue] type:ET_RDESC forMode:mode all:YES];
        for (NSNumber *fd in current) if (![watched containsObject:fd])
            [loop addEvent:(void *)(intptr_t)[fd intValue] type:ET_RDESC watcher:self forMode:mode];
    }
    [watched setSet:current];
    return timeout;
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self pump:nil];
}
// Not again within the second: a menu that refills itself changes with each look, and its reader then reads again.
- (void)publishForReader {
    if (fabs([NSDate timeIntervalSinceReferenceDate] - lastPublished) > .9 ||
        publishedShortcuts!=LMShortcutSnapshot()) [self publishMenu];
}
- (void)publishMenu {
    NSDictionary *current=[LMShortcutSnapshot() retain];
    [publishedShortcuts release]; publishedShortcuts=current;
    NSWindow *window=[NSApp keyWindow];
    if ([NSApp mainMenu]) {
        GSDisplayServer *display=GSCurrentServer();
        BOOL native=[display respondsToSelector:@selector(publishMenuService:path:forWindow:)];
        unsigned int xid=native ? 0 : (unsigned int)(uintptr_t)[window windowRef];
        if (native || xid) {
            syncMenu([NSApp mainMenu],root);
            publishShortcuts(root);
        }
        if (native && window) {
            NSString *service=[NSString stringWithUTF8String:g_dbus_connection_get_unique_name(bus)];
            [display publishMenuService:service path:@MENU_PATH forWindow:(int)[window windowNumber]];
        } else if (xid && registered!=xid) {
            g_dbus_connection_call(bus,REGISTRAR,"/com/canonical/AppMenu/Registrar",
                REGISTRAR,"RegisterWindow",g_variant_new("(uo)",xid,MENU_PATH),
                NULL,G_DBUS_CALL_FLAGS_NONE,2000,NULL,NULL,NULL);
            registered=xid;
        }
    }
    // Validating the menus changes them, which is not news.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(pump:) object:nil];
    menuPending=NO;
    lastPublished=[NSDate timeIntervalSinceReferenceDate];
}
@end
