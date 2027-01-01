// SPDX-License-Identifier: GPL-2.0-or-later
// LumenStep Assistant: native GNUstep / LumenKit client for subscription CLI agents & lumen-mcp.
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenTabSidebar.inc"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenDisclosureRow.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenBeside.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenMarkdown.inc"
#import "../kit/LumenLink.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "AssistantUsageCards.inc"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static NSString *const AssistantReadingZoomKey = @"AssistantReadingZoom";

static NSString *const AssistantHiddenText =
    @"Conversations are hidden while your screen is shared or recorded.\nTo show them, click Private in the panel.";

static NSString *dictStr(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    id v = [d objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static BOOL dictBool(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    id v = [d objectForKey:key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

static NSInteger dictInt(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return 0;
    id v = [d objectForKey:key];
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

// Zero for anything that is not a number, and for one that is missing. A message to nil answers a double with garbage.
static double dictNum(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return 0;
    id v = [d objectForKey:key];
    double n = [v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]] ? [v doubleValue] : 0;
    return isfinite(n) ? n : 0;
}

static NSArray *dictArr(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id v = [d objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray *)v : [NSArray array];
}

static NSDictionary *dictSub(NSDictionary *d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id v = [d objectForKey:key];
    return [v isKindOfClass:[NSDictionary class]] ? (NSDictionary *)v : nil;
}

static BOOL assistantIsLocal(NSDictionary *thread) {
    return [dictStr(thread, @"provider") isEqualToString:@"local"];
}

static NSString *assistantAttachmentType(NSDictionary *attachment) {
    NSString *kind = dictStr(attachment, @"kind");
    NSString *fileKind = dictStr(attachment, @"file_kind");
    if ([kind isEqualToString:@"image"])
        return [dictStr(attachment, @"preview_text") length] ? @"Image + OCR" : @"Image";
    NSString *source = dictStr(attachment, @"source");
    if ([kind isEqualToString:@"ocr"] || [source isEqualToString:@"ocr"]) return @"OCR text";
    if ([source isEqualToString:@"transcript"]) return @"Transcript";
    if ([kind isEqualToString:@"transcript"] || [fileKind isEqualToString:@"recording"] ||
        [fileKind isEqualToString:@"transcript"]) return @"Transcript";
    if ([fileKind isEqualToString:@"pdf"]) return @"PDF text";
    return @"Text";
}

static NSString *assistantLocalImageNotice(NSDictionary *thread) {
    if (!assistantIsLocal(thread)) return nil;
    NSUInteger images = 0;
    if (!dictBool(thread, @"local_vision")) return nil;
    for (NSDictionary *item in dictArr(thread, @"attachments"))
        if ([dictStr(item, @"kind") isEqualToString:@"image"]) images++;
    if (images > 1) return @"Send one image per message on this device. Remove the extra images.";
    return nil;
}

// A tool's chip in words: the app, then what it did, made from the tool's own name, so
// calendar_list_events reads "Calendar · list events". The stored label is left as it is.
// A tool from a server the person added keeps that server's name and its own, and so does
// any name that is not lower-case words joined by underscores.
static NSString *toolChipWords(NSString *label) {
    static NSString *const ours = @"lumen-mcp · ";
    if (![label hasPrefix:ours]) return label;
    NSString *name = [label substringFromIndex:[ours length]];
    NSArray *words = [name componentsSeparatedByString:@"_"];
    NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyz0123456789"] invertedSet];
    if ([words count] < 2) return name;
    for (NSString *word in words)
        if (![word length] || [word rangeOfCharacterFromSet:other].location != NSNotFound) return name;
    // Two letters are an abbreviation, as in VM.
    NSString *app = [words objectAtIndex:0];
    app = [app length] <= 2 ? [app uppercaseString]
        : [[[app substringToIndex:1] uppercaseString] stringByAppendingString:[app substringFromIndex:1]];
    NSArray *did = [words subarrayWithRange:NSMakeRange(1, [words count] - 1)];
    return [NSString stringWithFormat:@"%@ · %@", app, [did componentsJoinedByString:@" "]];
}

static NSString *displayFolderLabel(NSString *path) {
    if (![path length]) return @"Scratch";
    NSString *home = NSHomeDirectory();
    if ([home length] && [path isEqualToString:home]) return @"Home (~/)";
    NSString *last = [path lastPathComponent];
    return [last length] ? last : path;
}

@class AssistantWindowController;
@class AssistantAppDelegate;
@class AssistantWork;

// ============================================================================
// UNIX Socket Client to assistant_broker.py ($XDG_RUNTIME_DIR/lumen-assistant.sock)
// ============================================================================

@interface AssistantBrokerClient : NSObject <RunLoopEvents> {
@public
    int sockFD;
    NSMutableData *rxBuf;
    NSDictionary *state;
    NSDictionary *usage;           // what is left of each agent's limits, held to what can be shown (usageClean)
    AssistantAppDelegate *delegate;
}
+ (AssistantBrokerClient *)shared;
- (NSString *)socketPath;
- (BOOL)ensureConnected;
- (void)disconnect;
- (void)sendOp:(NSDictionary *)payload;
- (void)pollIncoming;
@end

@interface AssistantAppDelegate : NSObject {
@public
    NSMutableArray *controllers;
    NSTimer *clock;
    NSTimeInterval voiceStarted;
    NSInteger voiceSecond;
    BOOL forceTerminate;
    BOOL awaitingState;
    BOOL usageWatched;  // as the broker was last told
}
- (AssistantWindowController *)primaryController;
- (AssistantWindowController *)openWindowWithThreadID:(NSString *)threadID beside:(NSWindow *)sourceWin;
- (void)controllerDidClose:(AssistantWindowController *)ctrl;
- (void)brokerDidUpdateState:(NSDictionary *)newState raiseWindow:(BOOL)shouldRaise;
- (void)brokerDidReply:(NSDictionary *)reply;
- (void)updateClock;
- (void)openFirstWindow;
- (void)openSettingsActions:(id)sender;
- (void)openUsage:(id)sender;
- (void)watchUsage;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)action arguments:(NSDictionary *)args;
@end

@implementation AssistantBrokerClient
+ (AssistantBrokerClient *)shared {
    static AssistantBrokerClient *inst = nil;
    if (!inst) inst = [AssistantBrokerClient new];
    return inst;
}
- (id)init {
    if ((self = [super init])) {
        sockFD = -1;
        rxBuf = [NSMutableData new];
    }
    return self;
}
- (void)dealloc {
    [self disconnect];
    [rxBuf release];
    [state release]; [usage release];
    [super dealloc];
}
- (NSString *)socketPath {
    const char *override = getenv("LUMEN_ASSISTANT_SOCKET");
    if (override && override[0]) return [NSString stringWithUTF8String:override];
    const char *run = getenv("LUMEN_RUN");
    if (!run || !run[0]) run = getenv("XDG_RUNTIME_DIR");
    if (run && run[0]) {
        return [[NSString stringWithUTF8String:run] stringByAppendingPathComponent:@"lumen-assistant.sock"];
    }
    return [NSString stringWithFormat:@"/tmp/lumen-runtime-%d/lumen-assistant.sock", (int)getuid()];
}
- (void)disconnect {
    if (sockFD >= 0) {
        [[NSRunLoop mainRunLoop] removeEvent:(void *)(intptr_t)sockFD type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
        close(sockFD);
        sockFD = -1;
        [delegate updateClock];
    }
    [rxBuf setLength:0];
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self pollIncoming];
}
- (BOOL)ensureConnected {
    if (sockFD >= 0) return YES;
    NSString *path = [self socketPath];
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || strlen(cpath) >= sizeof(((struct sockaddr_un *)0)->sun_path)) return NO;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, cpath, sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return NO;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    sockFD = fd;
    [rxBuf setLength:0];
    [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)fd type:ET_RDESC watcher:self forMode:NSDefaultRunLoopMode];
    [delegate updateClock];
    // Messages that have not changed are left out of the next states. See stateWithKeptMessages:.
    [self sendOp:[NSDictionary dictionaryWithObject:@"keeps_messages" forKey:@"op"]];
    delegate->usageWatched = NO;  // a new connection has been told nothing. The next state tells it.
    return YES;
}
- (void)sendOp:(NSDictionary *)payload {
    if (!payload) return;
    if (![self ensureConnected]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (!data || ![data length]) return;
    NSMutableData *wire = [NSMutableData dataWithData:data];
    const char nl = '\n';
    [wire appendBytes:&nl length:1];
    const uint8_t *bytes = [wire bytes];
    size_t len = [wire length];
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(sockFD, bytes + off, len - off, MSG_NOSIGNAL);
        if (n > 0) {
            off += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            struct pollfd pfd = { .fd = sockFD, .events = POLLOUT };
            if (poll(&pfd, 1, 250) <= 0) break;
        } else {
            [self disconnect];
            return;
        }
    }
}
// Put back the messages the broker left out because this window has them.
- (NSDictionary *)stateWithKeptMessages:(NSDictionary *)msg {
    NSMutableArray *threads = nil;
    NSArray *incoming = dictArr(msg, @"threads");
    for (NSUInteger i = 0; i < [incoming count]; i++) {
        NSDictionary *t = [incoming objectAtIndex:i];
        if (!dictBool(t, @"messages_kept")) continue;
        NSString *tid = dictStr(t, @"id");
        for (NSDictionary *old in dictArr(state, @"threads")) {
            if (![dictStr(old, @"id") isEqualToString:tid]) continue;
            NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:t];
            [whole setObject:dictArr(old, @"messages") forKey:@"messages"];
            if (!threads) threads = [NSMutableArray arrayWithArray:incoming];
            [threads replaceObjectAtIndex:i withObject:whole];
            break;
        }
    }
    if (!threads) return msg;
    NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:msg];
    [whole setObject:threads forKey:@"threads"];
    return whole;
}
- (void)pollIncoming {
    if (![self ensureConnected]) return;
    char chunk[16384];
    for (;;) {
        ssize_t n = recv(sockFD, chunk, sizeof(chunk), MSG_DONTWAIT);
        if (n > 0) {
            [rxBuf appendBytes:chunk length:(NSUInteger)n];
        } else if (n == 0) {
            [self disconnect];
            break;
        } else {
            if (errno == EINTR) continue;
            if (errno != EAGAIN && errno != EWOULDBLOCK) [self disconnect];
            break;
        }
    }
    for (;;) {
        const char *bytes = [rxBuf bytes];
        NSUInteger len = [rxBuf length];
        const char *nl = len ? memchr(bytes, '\n', len) : NULL;
        if (!nl) break;
        NSUInteger lineLen = (NSUInteger)(nl - bytes);
        NSData *line = [NSData dataWithBytes:bytes length:lineLen];
        [rxBuf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
        if (!lineLen) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            NSDictionary *msg = (NSDictionary *)obj;
            if ([dictStr(msg, @"op") isEqualToString:@"state"]) {
                msg = [self stateWithKeptMessages:msg];
                [state release];
                state = [msg retain];
                [usage release];
                usage = [usageClean([msg objectForKey:@"usage"]) retain];
                BOOL shouldRaise = dictBool(msg, @"raise_window");
                [delegate brokerDidUpdateState:msg raiseWindow:shouldRaise];
            } else {
                [delegate brokerDidReply:msg];
            }
        }
    }
}
@end

// ============================================================================
// Custom Flipped Views, Composer Editor & Feed Canvas
// ============================================================================

@interface AssistantFlippedView : NSView
@end
@implementation AssistantFlippedView
- (BOOL)isFlipped { return YES; }
@end

@protocol AssistantDropTarget <NSObject>
- (BOOL)acceptDroppedPaths:(NSArray *)paths;
@end

// Files the broker can stage. It checks the contents again before attaching one.
static NSArray *assistantAttachmentTypes(void) {
    return dictArr([AssistantBrokerClient shared]->state, @"attachment_types");
}

static BOOL assistantIsDirectory(NSString *path) {
    BOOL isDir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] && isDir;
}

// Folders and supported files on a pasteboard, or nil when it offers neither.
static NSArray *assistantAttachablePaths(NSPasteboard *board) {
    if (![[board types] containsObject:NSFilenamesPboardType]) return nil;
    id raw = [board propertyListForType:NSFilenamesPboardType];
    if (![raw isKindOfClass:[NSArray class]]) return nil;
    for (id item in raw) {
        if ([item isKindOfClass:[NSString class]] &&
            (assistantIsDirectory(item) ||
             [assistantAttachmentTypes() containsObject:[[item pathExtension] lowercaseString]])) return raw;
    }
    return nil;
}

@interface AssistantRootView : AssistantFlippedView {
@public
    id<AssistantDropTarget> dropOwner;
}
@end
@implementation AssistantRootView
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill];
    NSRectFill(dirty);
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return assistantAttachablePaths([sender draggingPasteboard]) ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *paths = assistantAttachablePaths([sender draggingPasteboard]);
    return paths ? [dropOwner acceptDroppedPaths:paths] : NO;
}
@end

@interface AssistantBarView : AssistantFlippedView {
@public
    BOOL drawsBottomRule;
    BOOL drawsTopRule;
}
@end
@implementation AssistantBarView
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirty);
    [LMRawColor(p.border) setFill];
    NSRect b = [self bounds];
    if (drawsBottomRule) NSRectFill(NSMakeRect(0, NSHeight(b) - LMStrokeRule, NSWidth(b), LMStrokeRule));
    if (drawsTopRule) NSRectFill(NSMakeRect(0, 0, NSWidth(b), LMStrokeRule));
}
@end

@protocol AssistantComposerDelegate <NSObject, AssistantDropTarget>
- (void)composerDidRequestSend;
- (void)composerTextDidChange:(NSString *)text;
- (BOOL)composerHandlesKey:(unichar)key; // an open suggestion list takes its keys first
- (void)composerPasteImage;
@end

@interface AssistantComposerTextView : NSTextView {
@public
    id<AssistantComposerDelegate> composerDelegate;
    NSString *placeholder;
}
- (BOOL)pasteAttachment;
@end
@implementation AssistantComposerTextView
// Changing the folder only changes the chat list. Keep typing in this draft.
- (BOOL)lumenAllowsNavigationOutsideEditor { return YES; }
- (NSString *)accessibilityLabel { return @"Message composer"; }
- (void)dealloc {
    [placeholder release];
    [super dealloc];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar ch = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
    if ((ch == '\r' || ch == '\n') && (mods & (NSControlKeyMask | NSCommandKeyMask))) {
        [composerDelegate composerDidRequestSend];
        return;
    }
    if (!mods && ![self hasMarkedText] && [composerDelegate composerHandlesKey:ch]) return;
    [super keyDown:event];
}
// Tab types a tab here. Shift+Tab leads back to the conversation and its actions.
- (void)insertBacktab:(id)sender {
    NSWindow *win = [self window];
    [win recalculateKeyViewLoop];
    NSView *v = [self previousValidKeyView];
    while (v && v != self && [self isDescendantOf:v]) v = [v previousValidKeyView];  // our own scroll view
    if (v && v != self) [win makeFirstResponder:v];
}
// Text pastes take the standard path untouched. Copied files and images become attachments.
- (void)paste:(id)sender {
    if (![self pasteAttachment]) [super paste:sender];
}
- (BOOL)pasteAttachment {
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    if (![self isEditable] || [[board types] containsObject:NSStringPboardType]) return NO;
    NSArray *paths = assistantAttachablePaths(board);
    if (paths) [composerDelegate acceptDroppedPaths:paths];
    else [composerDelegate composerPasteImage];
    return YES;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    // NSTextView disables Paste, and with it Ctrl+V, unless the clipboard has text.
    if (sel_isEqual([item action], @selector(paste:))) return [self isEditable];
    return [super validateMenuItem:item];
}
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if (sel_isEqual([item action], @selector(paste:))) return [self isEditable];
    return [super validateUserInterfaceItem:item];
}
// Without these a file dropped on the composer would insert its path as text.
- (NSArray *)acceptableDragTypes {
    return [[super acceptableDragTypes] arrayByAddingObject:NSFilenamesPboardType];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return assistantAttachablePaths([sender draggingPasteboard]) ? NSDragOperationCopy : [super draggingEntered:sender];
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    return assistantAttachablePaths([sender draggingPasteboard]) ? NSDragOperationCopy : [super draggingUpdated:sender];
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {
    return assistantAttachablePaths([sender draggingPasteboard]) ? YES : [super prepareForDragOperation:sender];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *paths = assistantAttachablePaths([sender draggingPasteboard]);
    return paths ? [composerDelegate acceptDroppedPaths:paths] : [super performDragOperation:sender];
}
- (void)concludeDragOperation:(id<NSDraggingInfo>)sender {
    if (!assistantAttachablePaths([sender draggingPasteboard])) [super concludeDragOperation:sender];
}
- (void)didChangeText {
    [super didChangeText];
    [composerDelegate composerTextDidChange:[self string] ?: @""];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    if (![[self string] length] && [placeholder length]) {
        LMPalette p = LMPaletteCurrent();
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSPoint origin = [self textContainerOrigin];
        // The shortcut can wrap onto a second line when the sidebar takes space.
        NSRect hint = NSInsetRect([self bounds], origin.x + 5.0, origin.y + 1.0);
        [placeholder drawInRect:hint withAttributes:attrs];
    }
}
@end

// The theme handles editing shortcuts before key equivalents, and ignores Ctrl+V
// unless the clipboard has text. Offer copied files and images to the composer first.
@interface AssistantApplication : NSApplication
@end
@implementation AssistantApplication
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) {
        NSUInteger mods = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
        id focus = [[event window] firstResponder];
        if ((mods == NSControlKeyMask || mods == NSCommandKeyMask) &&
            [[[event charactersIgnoringModifiers] lowercaseString] isEqualToString:@"v"] &&
            [focus isKindOfClass:[AssistantComposerTextView class]] && [focus pasteAttachment]) return;
    }
    [super sendEvent:event];
}
@end

@protocol AssistantSuggestionOwner <NSObject>
- (void)pickSuggestion:(NSDictionary *)item;
@end

static NSDictionary *assistantSuggestion(NSString *key, NSString *name, NSString *detail, NSString *spoken) {
    return [NSDictionary dictionaryWithObjectsAndKeys:key, @"key", name, @"name", detail, @"detail", spoken, @"spoken", nil];
}

// Suggestions above the composer, for `/` playbooks and `@` context. Each row has a name and a
// muted detail. Keyboard focus never leaves the composer.
@interface AssistantSuggestionList : LMRowList {
@public
    id<AssistantSuggestionOwner> owner;
    NSArray *items;
    NSString *selectedKey;
    NSString *label;
}
- (void)showItems:(NSArray *)matches label:(NSString *)name;
- (NSDictionary *)selectedItem;
- (void)moveBy:(NSInteger)delta;
@end
@implementation AssistantSuggestionList
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        items = [NSArray new];
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc {
    [items release];
    [selectedKey release];
    [label release];
    [super dealloc];
}
- (BOOL)acceptsFirstResponder { return NO; }
- (NSString *)accessibilityLabel { return label; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    return i < [items count] ? dictStr([items objectAtIndex:i], @"spoken") : nil;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i { return [self selectRow:i]; }
- (NSRect)rectForRow:(NSUInteger)i {
    return i < [items count] ? NSMakeRect(0, i * (CGFloat)LMSizeRow, NSWidth([self bounds]), LMSizeRow) : NSZeroRect;
}
- (NSDictionary *)selectedItem {
    NSUInteger i = selectedKey ? [[items valueForKey:@"key"] indexOfObject:selectedKey] : NSNotFound;
    return i == NSNotFound ? nil : [items objectAtIndex:i];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    [selectedKey release];
    selectedKey = [dictStr([items objectAtIndex:i], @"key") copy];
    [self publishRows:[items valueForKey:@"key"] selected:selectedKey];
    [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [owner pickSuggestion:[self selectedItem]];
    return YES;
}
- (void)showItems:(NSArray *)matches label:(NSString *)name {
    if (![name isEqualToString:label ?: @""]) {
        [label release];
        label = [name copy];
    }
    [items release];
    items = [matches copy];
    if (![items count]) {
        [selectedKey release];
        selectedKey = nil;
        [self publishRows:items selected:nil];
        return;
    }
    NSUInteger i = selectedKey ? [[items valueForKey:@"key"] indexOfObject:selectedKey] : NSNotFound;
    [self selectRow:i == NSNotFound ? 0 : i];
}
- (void)moveBy:(NSInteger)delta {
    NSInteger count = (NSInteger)[items count];
    NSInteger i = (NSInteger)[[items valueForKey:@"key"] indexOfObject:selectedKey];
    if (count) [self selectRow:(NSUInteger)MIN(count - 1, MAX(0, i + delta))];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) { [self activateRow:i]; return; }
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSDictionary *nameA = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, YES), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    CGFloat nameW = 0;
    for (NSDictionary *it in items)
        nameW = MAX(nameW, ceil([dictStr(it, @"name") sizeWithAttributes:nameA].width));
    nameW = MIN(nameW, floor(NSWidth([self bounds]) * 0.45));
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSRect row = [self rectForRow:i];
        if (!NSIntersectsRect(row, dirty)) continue;
        NSDictionary *it = [items objectAtIndex:i];
        [self drawSelectionForRow:i inRect:NSInsetRect(row, LMSpace1, 2)];
        CGFloat y = NSMinY(row) + 9.0, x = LMSpace4;
        LMDrawLabel(dictStr(it, @"name"), NSMakeRect(x, y, nameW + 2, 18),
                    LMFont(LMTypeLabelSize, YES), LMRawColor(p.ink));
        x += nameW + LMSpace3;
        LMDrawLabel(dictStr(it, @"detail"), NSMakeRect(x, y, NSWidth(row) - x - LMSpace3, 18),
                    LMFont(LMTypeLabelSize, NO), LMRawColor(p.mutedStrong));
    }
}
@end

@interface AssistantOverlayView : AssistantFlippedView
@end
@implementation AssistantOverlayView
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
                                                        xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [LMRawColor(p.controlBg) setFill];
    [box fill];
    [LMRawColor(p.border) setStroke];
    [box setLineWidth:LMStrokeRule];
    [box stroke];
}
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
@end

// Drawn card descriptor inside the conversation feed
@interface AssistantPayloadButton : LMBarButton {
@public
    NSDictionary *payload;
}
@end
@implementation AssistantPayloadButton
- (void)dealloc {
    [payload release];
    [super dealloc];
}
@end

// Extend the shared review's scrollable body with an aspect-fit thumbnail and excerpt.
@interface LMReview (AssistantAttachmentLayout)
- (CGFloat)measureBody:(CGFloat)width;
- (void)refreshColors:(NSNotification *)note;
@end

@interface AssistantAttachmentReview : LMReview {
@public
    NSString *threadID, *modelID;
    BOOL localVision;
    NSDictionary *attachment;
    NSImageView *thumbnail;
    NSTextField *excerptHeading, *excerpt;
}
- (void)showAttachment:(NSDictionary *)item inThread:(NSDictionary *)thread;
- (BOOL)matchesThread:(NSDictionary *)thread;
@end

@implementation AssistantAttachmentReview
- (void)showAttachment:(NSDictionary *)item inThread:(NSDictionary *)thread {
    attachment = [item retain];
    threadID = [dictStr(thread, @"id") copy];
    modelID = [dictStr(thread, @"model") copy];
    localVision = dictBool(thread, @"local_vision");
    NSView *page = [body documentView];
    NSString *encoded = dictStr(item, @"preview_png");
    if ([encoded length] && [encoded length] <= 2 * 1024 * 1024) {
        NSData *data = [[[NSData alloc] initWithBase64EncodedString:encoded options:0] autorelease];
        NSImage *image = LMPhotoMake(data, 1024, NULL);
        if ([image isValid] && [image size].width > 0 && [image size].height > 0) {
            thumbnail = [[[NSImageView alloc] initWithFrame:NSZeroRect] autorelease];
            [thumbnail setImage:image];
            [thumbnail setImageFrameStyle:NSImageFrameNone];
            [thumbnail setImageScaling:NSImageScaleProportionallyUpOrDown];
            [page addSubview:thumbnail];
        }
    }
    NSString *text = dictStr(item, @"preview_text");
    if ([text length]) {
        NSString *type = assistantAttachmentType(item);
        NSString *label = [type isEqualToString:@"Transcript"] ? @"Transcript excerpt"
            : ([type isEqualToString:@"Image + OCR"] || [type isEqualToString:@"OCR text"])
                ? @"Recognized text excerpt" : @"Text excerpt";
        excerptHeading = LMFormLabel(page, label);
        excerpt = LMFormLabel(page, text);
        [excerpt setSelectable:YES];
    } else if (!thumbnail) {
        excerptHeading = LMFormLabel(page, @"Preview unavailable");
    }
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
}

- (BOOL)matchesThread:(NSDictionary *)thread {
    return assistantIsLocal(thread) &&
        [dictStr(thread, @"id") isEqualToString:threadID] &&
        [dictStr(thread, @"model") isEqualToString:modelID] &&
        dictBool(thread, @"local_vision") == localVision &&
        [dictArr(thread, @"attachments") containsObject:attachment];
}

- (void)setTextScale:(CGFloat)scale touch:(BOOL)coarse rightToLeft:(BOOL)rightToLeft {
    [excerptHeading setFont:LMFont(LMTypeLabelSize * scale, YES)];
    [excerpt setFont:LMFont(LMTypeBodySize * scale, NO)];
    [excerptHeading setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    [excerpt setAlignment:rightToLeft ? NSRightTextAlignment : NSLeftTextAlignment];
    [super setTextScale:scale touch:coarse rightToLeft:rightToLeft];
}

- (void)refreshColors:(NSNotification *)note {
    [super refreshColors:note];
    [excerptHeading setTextColor:LMColorInk()];
    [excerpt setTextColor:LMColorInk()];
}

- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (thumbnail) {
        NSSize size = [[thumbnail image] size];
        CGFloat height = MIN(width * size.height / size.width, LMSizeSheet / 2.0);
        [thumbnail setFrame:NSMakeRect(0, y + LMSpace3, width, height)];
        y += LMSpace3 + height;
    }
    if (excerptHeading)
        y = LMPlaceLabel(excerptHeading, 0, y + LMSpace3, width, LMTypeLabelHeight * textScale, nil);
    if (excerpt)
        y = LMPlaceLabel(excerpt, 0, y + LMSpace1, width, LMTypeBodyHeight * textScale, nil);
    return y;
}

- (void)dealloc {
    [threadID release];
    [modelID release];
    [attachment release];
    [super dealloc];
}
@end

static LMIcon assistantOutcomeIcon(NSString *name) {
    if ([name isEqualToString:@"document"]) return LMIconDocument;
    if ([name isEqualToString:@"folder"]) return LMIconFolder;
    if ([name isEqualToString:@"image"]) return LMIconImage;
    if ([name isEqualToString:@"video"]) return LMIconVideo;
    if ([name isEqualToString:@"sliders"]) return LMIconSliders;
    if ([name isEqualToString:@"list"]) return LMIconList;
    if ([name isEqualToString:@"grid"]) return LMIconGrid;
    return LMIconForward;
}

static void assistantLaunchShowNotifications(NSString *arg) {
    NSString *exe = @"/usr/lib/lumenstep/show-notifications";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:exe]) return;
    @try {
        NSTask *task = [[NSTask new] autorelease];
        [task setLaunchPath:exe];
        [task setArguments:[NSArray arrayWithObject:arg]];
        [task launch];
    } @catch (NSException *ex) {
        (void)ex;
    }
}

static void assistantSendWidgetBrokerOp(NSDictionary *opDict, NSString *fallbackArg) {
    const char *runDir = getenv("XDG_RUNTIME_DIR");
    BOOL sent = NO;
    if (runDir && runDir[0]) {
        NSString *sockPath = [[NSString stringWithUTF8String:runDir]
            stringByAppendingPathComponent:@"lumen-widgets.sock"];
        const char *cpath = [sockPath fileSystemRepresentation];
        struct sockaddr_un addr;
        memset(&addr, 0, sizeof(addr));
        if (cpath && strlen(cpath) < sizeof(addr.sun_path)) {
            int fd = socket(AF_UNIX, SOCK_STREAM, 0);
            if (fd >= 0) {
                addr.sun_family = AF_UNIX;
                memcpy(addr.sun_path, cpath, strlen(cpath));
                if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0) {
                    NSData *json = [NSJSONSerialization dataWithJSONObject:opDict options:0 error:NULL];
                    if (json && [json length] > 0) {
                        NSMutableData *wire = [NSMutableData dataWithData:json];
                        [wire appendBytes:"\n" length:1];
                        const uint8_t *bytes = (const uint8_t *)[wire bytes];
                        size_t rem = [wire length];
                        while (rem > 0) {
                            ssize_t w = send(fd, bytes, rem, MSG_NOSIGNAL);
                            if (w < 0) {
                                if (errno == EINTR) continue;
                                break;
                            }
                            bytes += w;
                            rem -= (size_t)w;
                        }
                        sent = (rem == 0);
                    }
                }
                close(fd);
            }
        }
    }
    if (!sent && [fallbackArg length]) {
        assistantLaunchShowNotifications(fallbackArg);
    }
}

// Names one version of a file, so a picture made again is read again. nil when it is no file.
static NSString *assistantPictureKey(NSString *path) {
    struct stat info;
    if (![path length] || stat([path fileSystemRepresentation], &info) != 0 || !S_ISREG(info.st_mode)
        || info.st_size > 64 * 1024 * 1024) return nil;
    return [NSString stringWithFormat:@"%lld.%ld:%lld:%@", (long long)info.st_mtim.tv_sec, (long)info.st_mtim.tv_nsec,
        (long long)info.st_size, path];
}

@interface AssistantWidgetPreviewView : NSImageView {
@public
    NSString *pictureKey;
    NSColor *borderColor;
    NSColor *bgColor;
}
@end

@implementation AssistantWidgetPreviewView
- (void)dealloc {
    [pictureKey release];
    [borderColor release];
    [bgColor release];
    [super dealloc];
}
- (BOOL)isFlipped {
    return YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect bounds = [self bounds];
    if (bounds.size.width <= 2.0 || bounds.size.height <= 2.0) return;
    NSRect cardRect = NSInsetRect(bounds, 0.5, 0.5);
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:cardRect xRadius:12.0 yRadius:12.0];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    if (bgColor) {
        [bgColor setFill];
        NSRectFill(bounds);
    }
    NSImage *img = [self image];
    if (img) {
        NSSize isz = [img size];
        if (isz.width > 0.0 && isz.height > 0.0) {
            CGFloat sx = bounds.size.width / isz.width;
            CGFloat sy = bounds.size.height / isz.height;
            CGFloat s = MIN(sx, sy);
            CGFloat dw = floor(isz.width * s);
            CGFloat dh = floor(isz.height * s);
            NSRect dst = NSMakeRect(floor((bounds.size.width - dw) * 0.5),
                                    floor((bounds.size.height - dh) * 0.5),
                                    dw, dh);
            [img drawInRect:dst
                   fromRect:NSZeroRect
                  operation:NSCompositeSourceOver
                   fraction:1.0
             respectFlipped:YES
                      hints:nil];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
    if (borderColor) {
        [borderColor setStroke];
        [clip setLineWidth:1.0];
        [clip stroke];
    }
}
@end

static CGFloat assistantTextHeight(NSString *text, NSFont *font, CGFloat width) {
    if (![text length]) return 0.0;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSRect r = [text boundingRectWithSize:NSMakeSize(width, 1e6) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs];
    return ceil(NSHeight(r));
}

// What an agent wrote, with its links and pictures, and the text size a person chose. See AssistantReading.inc.
static NSAttributedString *assistantReplyText(NSString *raw);
static CGFloat assistantReadingScale(void);
// One lane holds a conversation, centered in its pane. It has room for a command or a table.
static CGFloat assistantLaneWidth(CGFloat paneWidth, CGFloat scale) {
    return MIN(680.0 * scale, MAX(260.0, paneWidth) - 36.0);
}
// Prose inside the lane keeps to the HIG's measure of 72 characters.
static CGFloat assistantProseWidth(CGFloat laneWidth, CGFloat scale) {
    return LMReadingWidth(laneWidth, LMFont(LMTypeLabelSize * scale, NO),
        @"The dock now keeps its size when a second display is connected.");
}

@interface AssistantFeedCard : NSObject {
@public
    BOOL isUser;
    BOOL isApproval;
    BOOL isQuestion;
    BOOL isOnboarding;
    BOOL selectableBody;
    CGFloat textScale;     // of a reply. The other cards keep one size
    CGFloat ruleAbove;     // how far above an answer the line after its work log is
    CGFloat errorHeight;
    NSRect frame;
    NSRect bodyRect;
    NSRange transcriptRange;
    CGFloat bodyTopCodePad;
    CGFloat bodyBottomCodePad;
    CGFloat headerReserve; // width of the Branch and Copy buttons beside the title
    CGFloat captionHeight; // the provenance line below the title
    NSString *messageID;
    NSString *title;
    NSString *body;
    NSString *errorText;
    NSString *note; // one quiet line between the body and the buttons
    NSString *badge;
    NSString *key;  // the same for the same piece of a conversation, however often it is laid out
    NSString *reply;       // the reply it is a part of
    NSString *replyText;   // of a reply's heading: all that its agent wrote
    CGFloat replyHeight;   // and how far down from there the reply goes
    NSTextStorage *bodyStorage;
    NSLayoutManager *bodyLayout;
    NSTextContainer *bodyContainer;
    NSArray *codeBlocks;
}
- (NSSize)layoutBody:(NSString *)raw width:(CGFloat)width markdown:(BOOL)useMD caption:(BOOL)isCaption;
- (NSSize)layoutRequest:(NSString *)raw width:(CGFloat)width;
- (NSSize)layoutText:(NSAttributedString *)attr width:(CGFloat)width;
@end
@implementation AssistantFeedCard
- (void)dealloc {
    [messageID release];
    [title release];
    [body release];
    [errorText release];
    [note release];
    [badge release];
    [key release];
    [reply release];
    [replyText release];
    [bodyStorage release];
    [bodyLayout release];
    [bodyContainer release];
    [codeBlocks release];
    [super dealloc];
}
- (NSSize)layoutBody:(NSString *)raw width:(CGFloat)width markdown:(BOOL)useMD caption:(BOOL)isCaption {
    NSAttributedString *attr = useMD && [raw length] ? assistantReplyText(raw) : nil;
    if (![attr length]) {
        LMPalette pal = LMPaletteCurrent();
        NSDictionary *plainA = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont((isCaption ? LMTypeCaptionSize : LMTypeLabelSize) * (textScale ?: 1), NO), NSFontAttributeName,
            LMRawColor(isCaption ? pal.mutedStrong : pal.ink), NSForegroundColorAttributeName, nil];
        attr = [[[NSAttributedString alloc] initWithString:raw ?: @"" attributes:plainA] autorelease];
    }
    return [self layoutText:attr width:width];
}
// What an action would do, as assistant_approvals.py writes it: a label and its value on each line.
// A long value follows its label in indented lines and is set as code.
- (NSSize)layoutRequest:(NSString *)raw width:(CGFloat)width {
    LMPalette pal = LMPaletteCurrent();
    NSDictionary *value = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *label = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize, YES), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *code = [NSDictionary dictionaryWithObjectsAndKeys:markdownCodeFont(LMTypeCaptionSize), NSFontAttributeName,
        LMRawColor(pal.ink), NSForegroundColorAttributeName, nil];
    NSMutableAttributedString *text = [[NSMutableAttributedString new] autorelease];
    for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
        if ([text length]) [[text mutableString] appendString:@"\n"];
        BOOL indented = [line hasPrefix:@"    "];
        NSUInteger start = [text length];
        [text appendAttributedString:[[[NSAttributedString alloc] initWithString:line
            attributes:indented ? code : value] autorelease]];
        NSRange colon = indented ? NSMakeRange(NSNotFound, 0) : [line rangeOfString:@":"];
        if (colon.location != NSNotFound && colon.location <= 60)
            [text setAttributes:label range:NSMakeRange(start, colon.location + 1)];
    }
    return [self layoutText:text width:width];
}
- (NSSize)layoutText:(NSAttributedString *)attr width:(CGFloat)width {
    [bodyStorage release]; bodyStorage = nil;
    [bodyLayout release]; bodyLayout = nil;
    [bodyContainer release]; bodyContainer = nil;
    [codeBlocks release]; codeBlocks = nil;
    bodyTopCodePad = 0.0;
    bodyBottomCodePad = 0.0;
    if (![attr length]) return NSZeroSize;

    bodyStorage = [[NSTextStorage alloc] initWithAttributedString:attr];
    bodyLayout = [NSLayoutManager new];
    bodyContainer = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(MAX(40.0, width), 1e7)];
    [bodyContainer setLineFragmentPadding:0.0];
    [bodyLayout addTextContainer:bodyContainer];
    [bodyStorage addLayoutManager:bodyLayout];
    (void)[bodyLayout glyphRangeForTextContainer:bodyContainer];
    NSRect used = [bodyLayout usedRectForTextContainer:bodyContainer];

    NSUInteger len = [bodyStorage length];
    if (len > 0) {
        if ([bodyStorage attribute:LumenMDCode atIndex:0 effectiveRange:NULL]) bodyTopCodePad = 8.0;
        if ([bodyStorage attribute:LumenMDCode atIndex:len - 1 effectiveRange:NULL]) bodyBottomCodePad = 8.0;
        NSMutableArray *blocks = [NSMutableArray array];
        NSRange all = NSMakeRange(0, len), run;
        for (NSUInteger i = 0; i < len; i = NSMaxRange(run)) {
            NSArray *code = [bodyStorage attribute:LumenMDCode atIndex:i longestEffectiveRange:&run inRange:all];
            if (!code || !run.length) continue;
            NSString *snippet = [[[bodyStorage string] substringWithRange:run]
                stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            if ([snippet length]) {
                [blocks addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                    [NSValue valueWithRange:run], @"range",
                    snippet, @"text", nil]];
            }
        }
        if ([blocks count]) codeBlocks = [blocks retain];
    }
    return NSMakeSize(ceil(NSWidth(used)), ceil(NSHeight(used)));
}
@end

@class AssistantReading, AssistantLinkView;

@interface AssistantFeedView : AssistantFlippedView {
@public
    NSMutableArray *cards;
    NSString *emptyHeading;
    NSString *emptySubtitle;
    NSString *selection; // Named `selection` for LumenMenus Super+/ document extraction
    NSString *fullTranscript;
    NSString *threadID;
    NSRange selRange;
    NSRange anchorRange;
    NSInteger dragGranularity;
    BOOL trackingSelection;
    BOOL didDragSelection;
    NSPoint mouseDownPoint;
    NSString *contextCodeText;
    NSString *contextMessageText;
    AssistantReading *reading;
    CGFloat readingZoom;
}
- (CGFloat)readingScale;
- (NSMenu *)menuForLink:(AssistantLinkView *)link;
- (NSMenu *)menuAt:(const NSPoint *)at;   // NULL for the conversation as a whole
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event;
- (void)rebuildTranscriptAndRestoreThread:(NSString *)tid previousRange:(NSRange)prevRange;
- (void)setSelectionRange:(NSRange)range;
- (void)clearSelection;
- (NSUInteger)totalCodeBlockCount;
- (NSString *)textOfReply:(NSString *)reply;
@end
#include "AssistantReading.inc"
#include "AssistantUsageSheet.inc"
@implementation AssistantFeedView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        cards = [NSMutableArray new];
        NSNumber *savedZoom = [[NSUserDefaults standardUserDefaults] objectForKey:AssistantReadingZoomKey];
        readingZoom = [savedZoom isKindOfClass:[NSNumber class]] ? LMZoomTextScale([savedZoom doubleValue]) : 1;
        reading = [[AssistantReading alloc] initWithFeed:self];
        fullTranscript = [@"" retain];
        selRange = NSMakeRange(0, 0);
        anchorRange = NSMakeRange(0, 0);
    }
    return self;
}
- (CGFloat)readingScale { return assistantReadingScale() * readingZoom; }
- (void)dealloc {
    [reading invalidate];
    [reading release];
    [cards release];
    [emptyHeading release];
    [emptySubtitle release];
    [selection release];
    [fullTranscript release];
    [threadID release];
    [contextCodeText release];
    [contextMessageText release];
    [super dealloc];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenSelectableDocument { return [fullTranscript length] > 0; }
- (BOOL)isEditable { return NO; }
- (BOOL)isSelectable { return [fullTranscript length] > 0; }
- (NSRange)selectedRange { return selRange; }
- (NSString *)string { return fullTranscript ?: @""; }

- (NSUInteger)totalCodeBlockCount {
    NSUInteger total = 0;
    for (AssistantFeedCard *c in cards) total += [c->codeBlocks count];
    return total;
}

- (void)resetCursorRects {
    NSRect vis = [self visibleRect];
    NSCursor *ibeam = [NSCursor IBeamCursor];
    for (AssistantFeedCard *c in cards) {
        if (!c->selectableBody || ![c->bodyStorage length]) continue;
        NSRect r = NSIntersectionRect(c->bodyRect, vis);
        if (!NSIsEmptyRect(r)) [self addCursorRect:r cursor:ibeam];
    }
    for (AssistantLinkView *link in reading->order)
        for (NSValue *rect in link->spot->rects) {
            NSRect r = NSIntersectionRect([rect rectValue], vis);
            if (!NSIsEmptyRect(r)) [self addCursorRect:r cursor:[NSCursor pointingHandCursor]];
        }
}

- (NSString *)plainTextForTranscriptRange:(NSRange)range {
    NSUInteger total = [fullTranscript length];
    if (!range.length || range.location >= total) return @"";
    if (NSMaxRange(range) > total) range.length = total - range.location;
    NSMutableString *out = [NSMutableString string];
    NSUInteger at = range.location;
    for (AssistantFeedCard *c in cards) {
        NSRange part = c->transcriptRange.length ? NSIntersectionRange(range, c->transcriptRange) : NSMakeRange(0, 0);
        if (!part.length) continue;
        [out appendString:[fullTranscript substringWithRange:NSMakeRange(at, part.location - at)]];
        [out appendString:LumenMarkdownPlainText(c->bodyStorage, NSMakeRange(part.location - c->transcriptRange.location, part.length))];
        at = NSMaxRange(part);
    }
    [out appendString:[fullTranscript substringWithRange:NSMakeRange(at, NSMaxRange(range) - at)]];
    return out;
}

// What a reply shows, in order: its answer, and what was written and opened before that. All of its words when it
// shows none of them.
- (NSString *)textOfReply:(NSString *)reply {
    NSRange whole = NSMakeRange(0, 0);
    NSString *said = nil;
    for (AssistantFeedCard *c in cards) {
        if (![c->reply isEqual:reply]) continue;
        if (c->replyText) said = c->replyText;
        if (c->transcriptRange.length) whole = whole.length ? NSUnionRange(whole, c->transcriptRange) : c->transcriptRange;
    }
    return whole.length ? [self plainTextForTranscriptRange:whole] : said;
}
- (AssistantFeedCard *)replyAt:(NSPoint)p {
    for (AssistantFeedCard *c in cards)
        if (c->replyHeight > 0 && NSPointInRect(p, NSMakeRect(NSMinX(c->frame) - 8, NSMinY(c->frame), NSWidth(c->frame) + 16, c->replyHeight)))
            return c;
    return nil;
}

- (void)setSelectionRange:(NSRange)range {
    NSUInteger total = [fullTranscript length];
    if (range.location > total) range = NSMakeRange(total, 0);
    else if (NSMaxRange(range) > total) range.length = total - range.location;
    selRange = range;
    [selection release];
    selection = range.length ? [[self plainTextForTranscriptRange:range] retain] : nil;
    [self setNeedsDisplay:YES];
}

- (void)clearSelection {
    [self setSelectionRange:NSMakeRange(0, 0)];
}

- (void)rebuildTranscriptAndRestoreThread:(NSString *)tid previousRange:(NSRange)prevRange {
    BOOL sameThread = (tid && threadID && [tid isEqualToString:threadID]);
    [threadID release];
    threadID = [tid copy];

    NSMutableString *buf = [NSMutableString string];
    for (AssistantFeedCard *c in cards) {
        if (!c->selectableBody || ![c->bodyStorage length]) {
            c->transcriptRange = NSMakeRange(NSNotFound, 0);
            continue;
        }
        if ([buf length] > 0) [buf appendString:@"\n\n"];
        NSUInteger start = [buf length];
        NSString *piece = [c->bodyStorage string] ?: @"";
        [buf appendString:piece];
        c->transcriptRange = NSMakeRange(start, [piece length]);
    }
    [fullTranscript release];
    fullTranscript = [buf copy];

    if (sameThread && prevRange.length > 0 && NSMaxRange(prevRange) <= [fullTranscript length]) {
        [self setSelectionRange:prevRange];
    } else if (!sameThread) {
        anchorRange = NSMakeRange(0, 0);
        [self setSelectionRange:NSMakeRange(0, 0)];
    } else if (NSMaxRange(selRange) > [fullTranscript length]) {
        [self setSelectionRange:NSMakeRange(0, 0)];
    }
    [reading placeLinks];
    [[self window] invalidateCursorRectsForView:self];
}

- (NSUInteger)transcriptIndexAtPoint:(NSPoint)p {
    NSUInteger total = [fullTranscript length];
    if (!total) return 0;
    NSUInteger lastEnd = 0;
    for (AssistantFeedCard *c in cards) {
        if (!c->selectableBody || !c->transcriptRange.length || !c->bodyLayout) continue;
        if (p.y < NSMinY(c->bodyRect)) {
            return c->transcriptRange.location;
        }
        if (p.y <= NSMaxY(c->bodyRect)) {
            CGFloat lx = MIN(MAX(0.0, p.x - NSMinX(c->bodyRect)), MAX(0.0, NSWidth(c->bodyRect) - 0.5));
            CGFloat ly = MIN(MAX(0.0, p.y - NSMinY(c->bodyRect)), MAX(0.0, NSHeight(c->bodyRect) - 0.5));
            NSUInteger len = [c->bodyStorage length];
            if (!len) return c->transcriptRange.location;
            CGFloat frac = 0.0;
            NSUInteger glyph = [c->bodyLayout glyphIndexForPoint:NSMakePoint(lx, ly)
                                                 inTextContainer:c->bodyContainer
                                  fractionOfDistanceThroughGlyph:&frac];
            if (glyph >= [c->bodyLayout numberOfGlyphs]) return NSMaxRange(c->transcriptRange);
            NSUInteger ci = [c->bodyLayout characterIndexForGlyphAtIndex:glyph];
            if (ci >= len) return NSMaxRange(c->transcriptRange);
            NSString *s = [c->bodyStorage string];
            NSRange cluster = [s rangeOfComposedCharacterSequenceAtIndex:ci];
            NSUInteger localIdx = (frac > 0.5 && [s characterAtIndex:ci] != '\n')
                ? NSMaxRange(cluster) : cluster.location;
            return c->transcriptRange.location + MIN(localIdx, len);
        }
        lastEnd = NSMaxRange(c->transcriptRange);
    }
    return lastEnd;
}

static BOOL isWordChar(unichar ch) {
    if (ch < 128) {
        return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
               (ch >= '0' && ch <= '9') || ch == '_' || ch == '-';
    }
    return [[NSCharacterSet alphanumericCharacterSet] characterIsMember:ch];
}

- (NSRange)wordRangeAtTranscriptIndex:(NSUInteger)idx {
    NSUInteger len = [fullTranscript length];
    if (!len) return NSMakeRange(0, 0);
    if (idx >= len) idx = len - 1;
    unichar ch = [fullTranscript characterAtIndex:idx];
    if (ch == '\n' || ch == '\r') return NSMakeRange(idx, 0);
    BOOL word = isWordChar(ch);
    NSUInteger s = idx, e = idx + 1;
    if (word) {
        while (s > 0 && isWordChar([fullTranscript characterAtIndex:s - 1])) s--;
        while (e < len && isWordChar([fullTranscript characterAtIndex:e])) e++;
    } else if ([[NSCharacterSet whitespaceCharacterSet] characterIsMember:ch]) {
        while (s > 0 && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[fullTranscript characterAtIndex:s - 1]]) s--;
        while (e < len && [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[fullTranscript characterAtIndex:e]]) e++;
    }
    return NSMakeRange(s, e - s);
}

- (NSRange)lineRangeAtTranscriptIndex:(NSUInteger)idx {
    NSUInteger len = [fullTranscript length];
    if (!len) return NSMakeRange(0, 0);
    if (idx >= len) idx = len - 1;
    NSRange lr = [fullTranscript lineRangeForRange:NSMakeRange(idx, 0)];
    if (lr.length > 0 && [fullTranscript characterAtIndex:NSMaxRange(lr) - 1] == '\n') {
        lr.length -= 1;
    }
    return lr;
}

- (NSRange)expandedRangeForIndex:(NSUInteger)idx granularity:(NSInteger)gran {
    if (gran >= 2) return [self lineRangeAtTranscriptIndex:idx];
    if (gran == 1) return [self wordRangeAtTranscriptIndex:idx];
    return NSMakeRange(idx, 0);
}

- (BOOL)lumenTouchTextEnabled { return [self lumenSelectableDocument]; }

- (AssistantFeedCard *)touchCardAt:(NSPoint)p character:(NSUInteger *)index {
    if ([self hitTest:[self convertPoint:p toView:[self superview]]] != self) return nil;
    for (AssistantFeedCard *c in cards) {
        if (!c->transcriptRange.length || !NSPointInRect(p, c->bodyRect)) continue;
        NSPoint local = NSMakePoint(p.x - NSMinX(c->bodyRect), p.y - NSMinY(c->bodyRect));
        NSUInteger glyph = [c->bodyLayout glyphIndexForPoint:local inTextContainer:c->bodyContainer
                               fractionOfDistanceThroughGlyph:NULL];
        if (glyph >= [c->bodyLayout numberOfGlyphs] ||
            !NSPointInRect(local, [c->bodyLayout lineFragmentUsedRectForGlyphAtIndex:glyph effectiveRange:NULL]))
            return nil;
        NSUInteger character = [c->bodyLayout characterIndexForGlyphAtIndex:glyph];
        if (character >= c->transcriptRange.length) return nil;
        if (index) *index = c->transcriptRange.location + character;
        return c;
    }
    return nil;
}

- (AssistantFeedCard *)touchCardForIndex:(NSUInteger)index {
    for (AssistantFeedCard *c in cards) {
        if (c->transcriptRange.length && index >= c->transcriptRange.location &&
            index <= NSMaxRange(c->transcriptRange)) return c;
    }
    return nil;
}

- (BOOL)lumenTouchTextAt:(NSPoint)p { return [self touchCardAt:p character:NULL] != nil; }
- (NSRange)lumenTouchTextRange { return selRange.length ? selRange : NSMakeRange(NSNotFound, 0); }
- (NSUInteger)lumenTouchTextIndex:(NSPoint)p { return [self transcriptIndexAtPoint:p]; }

- (NSRect)lumenTouchTextCaret:(NSUInteger)index {
    AssistantFeedCard *c = [self touchCardForIndex:index];
    if (!c) return NSZeroRect;
    NSRect caret = [c->bodyLayout insertionPointRectForCharacterIndex:index - c->transcriptRange.location
                                                       inTextContainer:c->bodyContainer];
    caret.size.width = MAX(1, NSWidth(caret));
    return NSOffsetRect(caret, NSMinX(c->bodyRect), NSMinY(c->bodyRect));
}

- (void)lumenTouchTextSelect:(NSRange)range {
    NSUInteger length = [fullTranscript length];
    if (range.location >= length || !range.length) {
        [self clearSelection];
        return;
    }
    range.length = MIN(range.length, length - range.location);
    range = [fullTranscript rangeOfComposedCharacterSequencesForRange:range];
    anchorRange = NSMakeRange(range.location, 0);
    [[self window] makeFirstResponder:self];
    [self setSelectionRange:range];
}

- (void)lumenTouchTextTap:(NSPoint)p count:(NSInteger)count {
    if (count == 1) {
        if ([self hitTest:[self convertPoint:p toView:[self superview]]] != self) return;
        [[self window] makeFirstResponder:self];
        [reading hideNote];
        anchorRange = NSMakeRange([self lumenTouchTextIndex:p], 0);
        [self clearSelection];
        AssistantLinkView *link = [reading viewAt:p];
        if (link) [reading follow:link];
        return;
    }
    NSUInteger index;
    AssistantFeedCard *c = [self touchCardAt:p character:&index];
    if (!c) return;
    NSRange range = count == 2 ? [self wordRangeAtTranscriptIndex:index]
        : [fullTranscript paragraphRangeForRange:NSMakeRange(index, 0)];
    range = NSIntersectionRange(range, c->transcriptRange);
    while (range.length && [[NSCharacterSet newlineCharacterSet]
                            characterIsMember:[fullTranscript characterAtIndex:NSMaxRange(range) - 1]])
        range.length--;
    [self lumenTouchTextSelect:range];
}

- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset {
    if (offset) *offset = 0;
    AssistantFeedCard *c = [self touchCardForIndex:index];
    if (!c) return @"";
    NSUInteger local = index - c->transcriptRange.location;
    NSUInteger glyph = [c->bodyLayout glyphRangeForCharacterRange:NSMakeRange(MIN(local, c->transcriptRange.length - 1), 1)
                                             actualCharacterRange:NULL].location;
    if (glyph >= [c->bodyLayout numberOfGlyphs]) return @"";
    NSRange lineGlyphs;
    [c->bodyLayout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:&lineGlyphs];
    NSRange line = [c->bodyLayout characterRangeForGlyphRange:lineGlyphs actualGlyphRange:NULL];
    NSString *body = [c->bodyStorage string];
    NSUInteger start = MAX(line.location, local > 8 ? local - 8 : 0);
    NSUInteger end = MIN(NSMaxRange(line), local + 8);
    while (end > local && [[NSCharacterSet newlineCharacterSet] characterIsMember:[body characterAtIndex:end - 1]])
        end--;
    NSRange sample = [body rangeOfComposedCharacterSequencesForRange:NSMakeRange(start, end - start)];
    if (offset) *offset = local - sample.location;
    return [body substringWithRange:sample];
}

- (void)lumenTouchTextScroll:(NSInteger)direction {
    NSRect visible = [self visibleRect];
    visible.origin.y += direction * LMScrollWheelStep;
    [self scrollPoint:visible.origin];
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    if (![fullTranscript length]) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    mouseDownPoint = p;
    NSUInteger idx = [self transcriptIndexAtPoint:p];
    NSInteger clicks = [event clickCount];
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

    [reading hideNote];
    reading->pressed = clicks == 1 && !shift ? [reading viewAt:p] : nil;
    trackingSelection = YES;
    if (shift && (selRange.length > 0 || anchorRange.location <= [fullTranscript length])) {
        dragGranularity = 0;
        didDragSelection = YES;
        NSUInteger s = MIN(anchorRange.location, idx);
        NSUInteger e = MAX(NSMaxRange(anchorRange), idx);
        [self setSelectionRange:NSMakeRange(s, e - s)];
    } else if (clicks >= 3) {
        dragGranularity = 2;
        didDragSelection = YES;
        anchorRange = [self lineRangeAtTranscriptIndex:idx];
        [self setSelectionRange:anchorRange];
    } else if (clicks == 2) {
        dragGranularity = 1;
        didDragSelection = YES;
        anchorRange = [self wordRangeAtTranscriptIndex:idx];
        [self setSelectionRange:anchorRange];
    } else {
        dragGranularity = 0;
        didDragSelection = NO;
        anchorRange = NSMakeRange(idx, 0);
        if (selRange.length > 0) [self clearSelection];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (!trackingSelection || ![fullTranscript length]) return;
    [self autoscroll:event];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!didDragSelection && hypot(p.x - mouseDownPoint.x, p.y - mouseDownPoint.y) < 2.5) return;
    didDragSelection = YES;
    NSUInteger idx = [self transcriptIndexAtPoint:p];
    NSRange cur = [self expandedRangeForIndex:idx granularity:dragGranularity];
    NSUInteger s = MIN(anchorRange.location, cur.location);
    NSUInteger e = MAX(NSMaxRange(anchorRange), NSMaxRange(cur));
    [self setSelectionRange:NSMakeRange(s, e - s)];
}

- (void)mouseUp:(NSEvent *)event {
    trackingSelection = NO;
    // A link is followed by a click that ends on it and selects nothing.
    AssistantLinkView *link = didDragSelection ? nil : reading->pressed;
    reading->pressed = nil;
    if (link && [reading viewAt:[self convertPoint:[event locationInWindow] fromView:nil]] == link) [reading follow:link];
}

- (NSRect)selectionAnchorRect {
    NSRect vis = [self visibleRect];
    if (!selRange.length) return vis;
    for (AssistantFeedCard *c in cards) {
        if (!c->selectableBody || !c->transcriptRange.length) continue;
        NSRange inter = NSIntersectionRange(selRange, c->transcriptRange);
        if (!inter.length) continue;
        NSRange local = NSMakeRange(inter.location - c->transcriptRange.location, inter.length);
        NSUInteger rCount = 0;
        NSRectArray rects = [c->bodyLayout rectArrayForCharacterRange:local
                                         withinSelectedCharacterRange:NSMakeRange(NSNotFound, 0)
                                                      inTextContainer:c->bodyContainer
                                                            rectCount:&rCount];
        if (rCount > 0) {
            NSRect r = NSOffsetRect(rects[0], c->bodyRect.origin.x, c->bodyRect.origin.y);
            if (NSIntersectsRect(r, vis)) return r;
        }
    }
    return vis;
}

- (void)copy:(id)sender {
    (void)sender;
    if (![selection length]) return;
    LMCopyPlainText(selection, self, [self selectionAnchorRect]);
}

- (void)selectAll:(id)sender {
    (void)sender;
    if (![fullTranscript length]) return;
    anchorRange = NSMakeRange(0, 0);
    [self setSelectionRange:NSMakeRange(0, [fullTranscript length])];
}

- (void)copyContextCodeBlock:(id)sender {
    (void)sender;
    if ([contextCodeText length]) {
        LMCopyPlainText(contextCodeText, self, [self visibleRect]);
    }
}

- (void)copyContextMessage:(id)sender {
    (void)sender;
    if ([contextMessageText length]) {
        LMCopyPlainText(contextMessageText, self, [self visibleRect]);
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if (sel_isEqual(act, @selector(copy:))) return [selection length] > 0;
    if (sel_isEqual(act, @selector(selectAll:))) return [fullTranscript length] > 0;
    if (sel_isEqual(act, @selector(copyContextCodeBlock:))) return [contextCodeText length] > 0;
    if (sel_isEqual(act, @selector(copyContextMessage:))) return [contextMessageText length] > 0;
    return NO;
}

- (void)scrollByDeltaY:(CGFloat)dy {
    NSScrollView *scroll = [self enclosingScrollView];
    if (!scroll) return;
    NSClipView *clip = [scroll contentView];
    NSPoint pt = [clip bounds].origin;
    pt.y = MAX(0.0, pt.y + dy);
    [clip scrollToPoint:[clip constrainScrollPoint:pt]];
    [scroll reflectScrolledClipView:clip];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) { [super keyDown:event]; return; }
    unichar ch = [chars characterAtIndex:0];
    NSUInteger mods = [event modifierFlags];
    if (mods & (NSControlKeyMask | NSCommandKeyMask)) {
        if (ch == 'c' || ch == 'C') { [self copy:nil]; return; }
        if (ch == 'a' || ch == 'A') { [self selectAll:nil]; return; }
    } else {
        if (ch == 27 && selRange.length > 0) { [self clearSelection]; return; }
        // Not a Tab from a line or a button in it, which goes on from there.
        if ((ch == '\t' || ch == NSBackTabCharacter) && [[self window] firstResponder] == self) { [reading goOnFrom:mouseDownPoint back:ch == NSBackTabCharacter || (mods & NSShiftKeyMask)]; return; }
        if (ch == NSPageDownFunctionKey) { [self scrollByDeltaY:NSHeight([self visibleRect]) * 0.88]; return; }
        if (ch == NSPageUpFunctionKey) { [self scrollByDeltaY:-NSHeight([self visibleRect]) * 0.88]; return; }
        if (ch == NSHomeFunctionKey) { [self scrollByDeltaY:-NSHeight([self bounds])]; return; }
        if (ch == NSEndFunctionKey) { [self scrollByDeltaY:NSHeight([self bounds])]; return; }
    }
    [super keyDown:event];
}

static NSRect assistantMarkdownBlockRect(AssistantFeedCard *c, NSRange charRange) {
    if (!c->bodyLayout || !c->bodyContainer || !charRange.length) return NSZeroRect;
    NSRange glyphs = [c->bodyLayout glyphRangeForCharacterRange:charRange actualCharacterRange:NULL];
    if (!glyphs.length) return NSZeroRect;
    NSRect first = [c->bodyLayout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
    NSRect last = [c->bodyLayout lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs) - 1 effectiveRange:NULL];
    return NSMakeRect(c->bodyRect.origin.x, c->bodyRect.origin.y + NSMinY(first),
                      NSWidth(c->bodyRect), NSMaxY(last) - NSMinY(first));
}

- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    if (!event || [event type] == NSKeyDown) return [self menuAt:NULL];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    return [self menuAt:&p];
}
- (NSMenu *)menuForLink:(AssistantLinkView *)link {
    NSRect r = [link firstRect];
    NSPoint p = NSMakePoint(NSMidX(r), NSMidY(r));
    return [self menuAt:&p];
}
- (NSMenu *)menuAt:(const NSPoint *)at {
    [contextCodeText release]; contextCodeText = nil;
    [contextMessageText release]; contextMessageText = nil;

    AssistantLinkView *link = at ? [reading viewAt:*at] : nil;
    if (at) {
        NSPoint p = *at;
        for (AssistantFeedCard *c in cards) {
            if (!NSPointInRect(p, NSInsetRect(c->frame, -4.0, -4.0))) continue;
            if (!c->isApproval && !c->isQuestion && !c->isOnboarding && [c->body length]) {
                contextMessageText = (c->selectableBody && c->transcriptRange.length > 0)
                    ? [[self plainTextForTranscriptRange:c->transcriptRange] copy]
                    : [c->body copy];
            }
            for (NSDictionary *cb in c->codeBlocks) {
                NSRange run = [[cb objectForKey:@"range"] rangeValue];
                NSRect panelR = NSInsetRect(assistantMarkdownBlockRect(c, run), -4.0, -(MDCodePad + 2.0));
                if (NSPointInRect(p, panelR)) {
                    contextCodeText = [[cb objectForKey:@"text"] copy];
                    break;
                }
            }
            if (!contextCodeText && [c->codeBlocks count] == 1) {
                contextCodeText = [[[c->codeBlocks objectAtIndex:0] objectForKey:@"text"] copy];
            }
            break;
        }
        // A reply is many pieces, and one message.
        AssistantFeedCard *reply = [self replyAt:p];
        if (reply) {
            [contextMessageText release];
            contextMessageText = [[self textOfReply:reply->reply] copy];
        }
    }

    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Transcript"] autorelease];
    [menu setAutoenablesItems:NO];

    if (link) {
        NSMenuItem *open = [menu addItemWithTitle:link->spot->picture ? @"Open Picture" : @"Open Link"
                                           action:@selector(openLink:) keyEquivalent:@""];
        [open setTarget:link];
        [open setEnabled:[link->link kind] != LMLinkRefused];
        [[menu addItemWithTitle:@"Copy Link" action:@selector(copyLink:) keyEquivalent:@""] setTarget:link];
        [menu addItem:[NSMenuItem separatorItem]];
    }

    NSMenuItem *copyItem = [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [copyItem setTarget:self];
    [copyItem setEnabled:([selection length] > 0)];

    if ([contextCodeText length]) {
        NSMenuItem *codeItem = [menu addItemWithTitle:@"Copy Code Block"
                                               action:@selector(copyContextCodeBlock:)
                                        keyEquivalent:@""];
        [codeItem setTarget:self];
        [codeItem setEnabled:YES];
    }

    if ([contextMessageText length]) {
        NSMenuItem *msgItem = [menu addItemWithTitle:@"Copy Message"
                                              action:@selector(copyContextMessage:)
                                       keyEquivalent:@""];
        [msgItem setTarget:self];
        [msgItem setEnabled:YES];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *allItem = [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [allItem setTarget:self];
    [allItem setEnabled:([fullTranscript length] > 0)];
    return menu;
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self lumenContextMenuForEvent:event];
}

- (NSRect)lumenContextMenuAnchor {
    return [self selectionAnchorRect];
}

- (void)drawStyledCardBody:(AssistantFeedCard *)c palette:(LMPalette)p {
    if (!c->bodyStorage || !c->bodyLayout || ![c->bodyStorage length]) return;
    LumenMarkdownDrawUnder(c->bodyLayout, c->bodyRect.origin, NSMakeRange(0, [c->bodyStorage length]));

    // Free-form text selection highlight (single or multi-card)
    if (selRange.length > 0 && c->selectableBody && c->transcriptRange.length > 0) {
        NSRange inter = NSIntersectionRange(selRange, c->transcriptRange);
        if (inter.length > 0) {
            NSRange local = NSMakeRange(inter.location - c->transcriptRange.location, inter.length);
            NSUInteger rCount = 0;
            NSRectArray rects = [c->bodyLayout rectArrayForCharacterRange:local
                                             withinSelectedCharacterRange:NSMakeRange(NSNotFound, 0)
                                                          inTextContainer:c->bodyContainer
                                                                rectCount:&rCount];
            [[LMColorAccent() colorWithAlphaComponent:(p.dark ? 0.36 : 0.24)] setFill];
            for (NSUInteger ri = 0; ri < rCount; ri++) {
                NSRect sr = NSOffsetRect(rects[ri], c->bodyRect.origin.x, c->bodyRect.origin.y);
                NSRectFillUsingOperation(sr, NSCompositeSourceOver);
            }
        }
    }

    NSRange allGlyphs = [c->bodyLayout glyphRangeForTextContainer:c->bodyContainer];
    if (allGlyphs.length) {
        [c->bodyLayout drawGlyphsForGlyphRange:allGlyphs atPoint:c->bodyRect.origin];
    }
    LumenMarkdownDrawOver(c->bodyLayout, c->bodyRect.origin, NSMakeRange(0, [c->bodyStorage length]), YES);
}

static NSDictionary *assistantTextAttributes(CGFloat size, BOOL bold, unsigned hex) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size, bold), NSFontAttributeName,
        LMRawColor(hex), NSForegroundColorAttributeName, nil];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    if ([emptyHeading length]) {
        NSRect b = [self bounds];
        CGFloat laneW = assistantLaneWidth(NSWidth(b), [self readingScale]);
        CGFloat padX = floor((NSWidth(b) - laneW) * 0.5);
        NSDictionary *hAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeHeadingSize, YES), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        NSDictionary *sAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeLabelSize, NO), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [emptyHeading drawInRect:NSMakeRect(padX, 28.0, laneW, 30.0) withAttributes:hAttrs];
        if ([emptySubtitle length]) {
            [emptySubtitle drawInRect:NSMakeRect(padX, 60.0, laneW, 200.0) withAttributes:sAttrs];
        }
    }

    for (AssistantFeedCard *c in cards) {
        if (!NSIntersectsRect(dirty, NSInsetRect(c->frame, -12, -12))) continue;
        if (c->isUser) {
            NSBezierPath *bubble = [NSBezierPath bezierPathWithRoundedRect:c->frame xRadius:12.0 yRadius:12.0];
            [LMRawColor(p.accentSoft) setFill];
            [bubble fill];
            [[LMRawColor(p.accentBorder) colorWithAlphaComponent:0.35] setStroke];
            [bubble setLineWidth:LMStrokeRule];
            [bubble stroke];
            if ([c->badge length]) {
                NSDictionary *bAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(11.0, YES), NSFontAttributeName,
                    LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
                [c->badge drawInRect:NSMakeRect(NSMinX(c->frame) + 14.0, NSMinY(c->frame) + 10.0, NSWidth(c->frame) - 28.0, 16.0)
                      withAttributes:bAttrs];
            }
            [self drawStyledCardBody:c palette:p];
        } else if (c->isApproval || c->isQuestion || c->isOnboarding) {
            NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:c->frame xRadius:10.0 yRadius:10.0];
            [LMRawColor(p.surfaceAltBg) setFill];
            [box fill];
            unsigned rimHex = c->isApproval ? p.warning : p.accentBorder;
            [LMRawColor(rimHex) setStroke];
            [box setLineWidth:1.25];
            [box stroke];
            NSDictionary *headA = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeLabelSize, YES), NSFontAttributeName,
                LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
            [c->title drawInRect:NSMakeRect(NSMinX(c->frame) + 14.0, NSMinY(c->frame) + 12.0, NSWidth(c->frame) - 28.0, 22.0)
                  withAttributes:headA];
            if (c->bodyStorage) {
                [self drawStyledCardBody:c palette:p];
            }
            if ([c->note length]) {
                [c->note drawInRect:NSMakeRect(NSMinX(c->frame) + 14.0, NSMaxY(c->bodyRect) + 10.0, NSWidth(c->frame) - 28.0, 60.0)
                     withAttributes:assistantTextAttributes(LMTypeCaptionSize, NO, p.mutedStrong)];
            }
        } else {
            CGFloat x = NSMinX(c->frame);
            CGFloat y = NSMinY(c->frame);
            CGFloat w = NSWidth(c->frame);
            CGFloat scale = c->textScale ?: 1, line = 18.0 * scale;
            // This card's own. The next one may have another size.
            NSDictionary *nameAttrs = assistantTextAttributes(LMTypeCaptionSize * scale, YES, p.ink);
            NSDictionary *modelAttrs = assistantTextAttributes(LMTypeCaptionSize * scale, NO, p.mutedStrong);
            if (c->ruleAbove) {
                [LMRawColor(p.border) setFill];
                NSRectFill(NSMakeRect(x, floor(y - c->ruleAbove), w, LMStrokeRule));
            }
            if ([c->title length]) {
                CGFloat maxHeadW = MAX(60.0, w - c->headerReserve - 8.0);
                CGFloat tW = MIN(maxHeadW, ceil([c->title sizeWithAttributes:nameAttrs].width));
                [c->title drawInRect:NSMakeRect(x, y + 4.0, tW + 4.0, line) withAttributes:nameAttrs];
                if ([c->badge length] && (tW + 16.0 < maxHeadW)) {
                    NSString *metaStr = [@"  ·  " stringByAppendingString:c->badge];
                    [LMFit(metaStr, maxHeadW - tW, modelAttrs)
                        drawInRect:NSMakeRect(x + tW, y + 4.0, maxHeadW - tW, line)
                        withAttributes:modelAttrs];
                }
            }
            if (c->bodyStorage) {
                [self drawStyledCardBody:c palette:p];
            }
            if ([c->errorText length]) {
                NSRect er = NSMakeRect(x, NSMaxY(c->frame) - c->errorHeight - 6.0, w, c->errorHeight + 4.0);
                [c->errorText drawInRect:er withAttributes:assistantTextAttributes(LMTypeCaptionSize * scale, YES, p.critical)];
            }
        }
    }
}
@end

// ============================================================================
// Turn Checkpoint Card: changed files, unified diffs and revert (assistant_checkpoints.py)
// ============================================================================

@class AssistantCheckpointCard;
static void assistantSortViews(NSView *view);
@protocol AssistantCheckpointOwner
// Verbs: load, open (with a path), copy, revert.
- (void)checkpointCard:(AssistantCheckpointCard *)card perform:(NSString *)verb path:(NSString *)path;
- (void)checkpointCard:(AssistantCheckpointCard *)card moved:(CGFloat)delta below:(CGFloat)bottom;
- (void)checkpointCardSettled:(AssistantCheckpointCard *)card;
@end

static const CGFloat AssistantCheckpointHeader = 40.0;
static const NSUInteger AssistantCheckpointRows = 50;
static NSString *const AssistantDiffKind = @"AssistantDiffKind";  // @"+" or @"-"

static NSString *assistantFileCount(NSInteger n) {
    return n == 1 ? @"1 file" : [NSString stringWithFormat:@"%ld files", (long)n];
}

// Added and removed counts keep their sign, so color only repeats what the text says.
static NSArray *assistantCountParts(NSInteger added, NSInteger removed, LMPalette p) {
    return [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:[NSString stringWithFormat:@"+%ld", (long)added],
            LMRawColor(LMEnsureContrast(p.success, p.surfaceAltBg, p.dark, 4.5)), nil],
        [NSArray arrayWithObjects:@" / ", LMRawColor(p.mutedStrong), nil],
        [NSArray arrayWithObjects:[NSString stringWithFormat:@"−%ld", (long)removed],
            LMRawColor(LMEnsureContrast(p.critical, p.surfaceAltBg, p.dark, 4.5)), nil], nil];
}

// Selectable diff text. Washes run the full width behind added and removed lines.
@interface AssistantDiffView : NSTextView {
@public
    NSString *spoken;
}
@end
@implementation AssistantDiffView
- (void)dealloc { [spoken release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return spoken; }
- (BOOL)canBecomeKeyView { return NO; }  // Tab moves between the buttons
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:[self bounds] xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    NSTextStorage *text = [self textStorage];
    NSRange all = NSMakeRange(0, [text length]), run;
    for (NSUInteger i = 0; i < NSMaxRange(all); i = NSMaxRange(run)) {
        NSString *kind = [text attribute:AssistantDiffKind atIndex:i longestEffectiveRange:&run inRange:all];
        if (!kind) continue;
        NSRange glyphs = [[self layoutManager] glyphRangeForCharacterRange:run actualCharacterRange:NULL];
        NSRect r = [[self layoutManager] boundingRectForGlyphRange:glyphs inTextContainer:[self textContainer]];
        r = NSMakeRect(0, NSMinY(r) + [self textContainerOrigin].y, NSWidth([self bounds]), NSHeight(r));
        if (!NSIntersectsRect(r, dirty)) continue;
        [[LMRawColor([kind isEqual:@"+"] ? p.success : p.critical) colorWithAlphaComponent:p.dark ? 0.20 : 0.12] setFill];
        NSRectFillUsingOperation(r, NSCompositeSourceOver);
    }
    [super drawRect:dirty];
}
@end

static NSAttributedString *assistantDiffText(NSString *diff, CGFloat scale) {
    LMPalette p = LMPaletteCurrent();
    NSFont *font = markdownCodeFont((LMTypeCaptionSize - 1) * scale);
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle new] autorelease];
    [style setLineBreakMode:NSLineBreakByCharWrapping];
    [style setHeadIndent:[@"+" sizeWithAttributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].width];
    NSMutableAttributedString *out = [[NSMutableAttributedString new] autorelease];
    BOOL body = NO;
    for (NSString *raw in [diff componentsSeparatedByString:@"\n"]) {
        body = body || [raw hasPrefix:@"@@"] || [raw hasPrefix:@"…"];  // the row above already names the file
        if (!body || ![raw length]) continue;
        NSString *line = [raw stringByReplacingOccurrencesOfString:@"\r" withString:@""];
        NSString *kind = [line hasPrefix:@"+"] ? @"+" : [line hasPrefix:@"-"] ? @"-" : nil;
        BOOL context = [line hasPrefix:@" "];
        NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithObjectsAndKeys:font, NSFontAttributeName,
            style, NSParagraphStyleAttributeName, LMRawColor(kind || context ? p.ink : p.mutedStrong),
            NSForegroundColorAttributeName, nil];
        if (kind) [attrs setObject:kind forKey:AssistantDiffKind];
        [out appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[line stringByAppendingString:@"\n"] attributes:attrs] autorelease]];
    }
    if ([out length]) [out deleteCharactersInRange:NSMakeRange([out length] - 1, 1)];
    return out;
}

@interface AssistantCheckpointCard : AssistantFlippedView <LMTransitionLayout> {
@public
    id<AssistantCheckpointOwner> owner;  // non-owning
    NSString *messageID, *threadID, *patch;
    NSDictionary *checkpoint, *previews;
    NSArray *diffs;
    LMDisclosureRow *toggle;
    AssistantFlippedView *detail;
    NSMutableArray *actions;  // buttons, in reading order
    LMDisclosure *disclosure;
    CGFloat laidOutWidth, diffScale;
    BOOL placed, arranging, revealing;  // revealing: the user just opened it
}
- (CGFloat)showCheckpoint:(NSDictionary *)info at:(NSPoint)origin width:(CGFloat)width scale:(CGFloat)scale;
- (void)showDiffs:(NSArray *)texts patch:(NSString *)whole;
- (void)toggleDetail:(id)sender;
- (LMBarButton *)actionNamed:(NSString *)verb;
@end
@implementation AssistantCheckpointCard
- (id)initWithOwner:(id<AssistantCheckpointOwner>)receiver message:(NSString *)mid thread:(NSString *)tid {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = receiver;
        messageID = [mid copy];
        threadID = [tid copy];
        actions = [NSMutableArray new];
        disclosure = [[LMDisclosure alloc] initWithLayoutDelegate:self];
        [self setAutoresizesSubviews:NO];
        toggle = [[[LMDisclosureRow alloc] initWithFrame:NSZeroRect] autorelease];
        [toggle setTarget:self];
        [toggle setAction:@selector(toggleDetail:)];
        [self addSubview:toggle];
        detail = [[[AssistantFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
        [detail setAutoresizesSubviews:NO];
        [detail setHidden:YES];
        [self addSubview:detail];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
            name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [disclosure invalidate];
    [disclosure release];
    [messageID release];
    [threadID release];
    [patch release];
    [checkpoint release];
    [previews release];
    [diffs release];
    [actions release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
                                                        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.surfaceAltBg) setFill];
    [box fill];
    [LMRawColor(p.border) setStroke];
    [box setLineWidth:LMStrokeRule];
    [box stroke];
}
- (LMBarButton *)actionNamed:(NSString *)verb {
    for (AssistantPayloadButton *b in actions)
        if ([dictStr(b->payload, @"verb") isEqual:verb]) return b;
    return nil;
}
- (AssistantPayloadButton *)addAction:(NSString *)verb label:(NSString *)label spoken:(NSString *)spoken path:(NSString *)path {
    AssistantPayloadButton *b = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
    b->payload = [[NSDictionary alloc] initWithObjectsAndKeys:verb, @"verb", path ?: @"", @"path", nil];
    [b setOutlined:YES];
    [b setTarget:self];
    [b setAction:@selector(actionClicked:)];
    [b configure:spoken label:label selected:NO palette:LMPaletteCurrent()];
    [detail addSubview:b];
    [actions addObject:b];
    return b;
}
- (void)actionClicked:(AssistantPayloadButton *)sender {
    NSString *verb = dictStr(sender->payload, @"verb");
    if ([verb isEqual:@"copy"]) {
        LMCopyPlainText(patch, sender, [sender bounds]);
        [sender pulseSymbol];
    } else [owner checkpointCard:self perform:verb path:dictStr(sender->payload, @"path")];
}
- (NSTextField *)addLabel:(NSString *)text font:(NSFont *)font hex:(unsigned)hex frame:(NSRect)frame {
    NSTextField *f = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [f setEditable:NO];
    [f setSelectable:NO];
    [f setBezeled:NO];
    [f setDrawsBackground:NO];
    [f setFont:font];
    [f setTextColor:LMRawColor(hex)];
    [f setStringValue:text];
    [detail addSubview:f];
    return f;
}

// Lay the whole detail out at its open size. The card clips it while it moves.
- (CGFloat)buildDetail {
    LMPalette p = LMPaletteCurrent();
    NSResponder *focused = [[self window] firstResponder];
    NSUInteger focus = [actions indexOfObjectIdenticalTo:focused];
    NSMutableDictionary *oldDiffs = [NSMutableDictionary dictionary];
    for (NSView *v in [[[detail subviews] copy] autorelease]) {
        if ([v isKindOfClass:[AssistantDiffView class]]) {
            AssistantDiffView *diff = (AssistantDiffView *)v;
            if (diff->spoken) [oldDiffs setObject:diff forKey:diff->spoken];
        } else [v removeFromSuperview];
    }
    [actions removeAllObjects];
    BOOL reverted = dictBool(checkpoint, @"reverted"), expired = dictBool(checkpoint, @"expired");
    NSArray *files = dictArr(checkpoint, @"files");
    NSFont *small = LMFont(LMTypeCaptionSize, NO);
    CGFloat inner = laidOutWidth - 2 * LMSpace3, x = LMSpace3, y = LMSpace1;

    BOOL any = NO;
    for (NSDictionary *f in files) any = any || ![dictStr(f, @"status") isEqual:@"deleted"];
    [[self addAction:@"open" label:@"Open File" spoken:@"Open the first changed file" path:nil]
        setEnabled:any];
    if (!expired) {
        LMBarButton *copy = [self addAction:@"copy" label:@"Copy Patch" spoken:@"Copy the unified diff as a patch" path:nil];
        [copy setIcon:LMIconCopy];
        [copy setEnabled:[patch length] > 0];
    }
    if (!reverted && dictBool(checkpoint, @"can_revert"))
        [self addAction:@"revert" label:@"Revert Turn Changes…" spoken:@"Revert Turn Changes…" path:nil];
    for (LMBarButton *b in actions) {
        CGFloat w = MIN(inner, [b fittingSize].width);
        if (x > LMSpace3 && x + w > LMSpace3 + inner) { x = LMSpace3; y += LMSizeTarget + LMSpace2; }
        [b setFrame:NSMakeRect(x, y, w, LMSizeTarget)];
        x += w + LMSpace2;
    }
    y += LMSizeTarget + LMSpace3;

    NSString *note = expired ? @"Diffs and saved copies are kept for the latest 20 turns that changed files." : nil;
    if (note) {
        CGFloat h = LMTextHeight(note, small, inner) + LMSpace1;
        [[[self addLabel:note font:small hex:p.mutedStrong frame:NSMakeRect(LMSpace3, y, inner, h)] cell] setWraps:YES];
        y += h + LMSpace2;
    }
    NSUInteger shown = MIN([files count], AssistantCheckpointRows);
    for (NSUInteger i = 0; i < shown; i++) {
        NSDictionary *f = [files objectAtIndex:i];
        NSString *rel = dictStr(f, @"rel_path"), *status = dictStr(f, @"status");
        BOOL gone = [status isEqual:@"deleted"] || (reverted && [status isEqual:@"added"]);
        BOOL photo = dictBool(f, @"binary") && [[NSArray arrayWithObjects:@"png", @"jpeg", @"jpg", nil]
            containsObject:[[rel pathExtension] lowercaseString]];
        NSString *app = photo ? @"Preview" : @"Editor";
        AssistantPayloadButton *open = [self addAction:@"open" label:(inner < 420 ? @"Open" : [@"Open in " stringByAppendingString:app])
            spoken:[NSString stringWithFormat:@"Open %@ in %@", rel, app] path:dictStr(f, @"path")];
        [open setEnabled:!gone];
        CGFloat ow = [open fittingSize].width, tw = MAX(40, inner - ow - LMSpace2);
        [open setFrame:NSMakeRect(LMSpace3 + inner - ow, y + 2, ow, LMSizeTarget)];

        NSFont *bold = LMFont(LMTypeCaptionSize, YES);
        NSTextField *name = [self addLabel:LMFit(rel, tw - 4, [NSDictionary dictionaryWithObject:bold forKey:NSFontAttributeName])
            font:bold hex:p.ink frame:NSMakeRect(LMSpace3, y, tw, 18)];
        [name setToolTip:rel];
        NSString *what = [status isEqual:@"added"] ? @"Added" : [status isEqual:@"deleted"] ? @"Deleted" : @"Modified";
        if (dictBool(f, @"binary")) what = [what stringByAppendingString:@" · Not a text file"];
        else if (dictBool(f, @"too_large")) what = [what stringByAppendingString:@" · Changes can’t be shown"];
        NSMutableAttributedString *meta = [[[NSMutableAttributedString alloc] initWithString:what
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:small, NSFontAttributeName,
                LMRawColor(p.mutedStrong), NSForegroundColorAttributeName, nil]] autorelease];
        if (!dictBool(f, @"binary") && !dictBool(f, @"too_large")) {
            NSArray *parts = [[NSArray arrayWithObject:[NSArray arrayWithObjects:@" · ", LMRawColor(p.mutedStrong), nil]]
                arrayByAddingObjectsFromArray:assistantCountParts(dictInt(f, @"added_lines"), dictInt(f, @"removed_lines"), p)];
            for (NSArray *part in parts)
                [meta appendAttributedString:[[[NSAttributedString alloc] initWithString:[part objectAtIndex:0]
                    attributes:[NSDictionary dictionaryWithObjectsAndKeys:small, NSFontAttributeName,
                        [part objectAtIndex:1], NSForegroundColorAttributeName, nil]] autorelease]];
        }
        [[self addLabel:@"" font:small hex:p.mutedStrong frame:NSMakeRect(LMSpace3, y + 18, tw, 18)]
            setAttributedStringValue:meta];
        y += 36 + LMSpace1;

        NSArray *pair = dictArr(previews, [NSString stringWithFormat:@"%lu", (unsigned long)i]);
        if ([pair count] == 2 && !expired) {
            CGFloat half = (inner - LMSpace3) / 2, height = MIN(half, LMSizeRow * 5);
            for (NSUInteger side = 0; side < 2; side++) {
                NSString *encoded = [pair objectAtIndex:side];
                if (![encoded isKindOfClass:[NSString class]] || [encoded length] > 192 * 1024) continue;
                NSData *data = [[[NSData alloc] initWithBase64EncodedString:encoded options:0] autorelease];
                NSImage *image = LMPhotoMake(data, 320, NULL);
                if (![image isValid]) continue;
                CGFloat left = LMSpace3 + side * (half + LMSpace3);
                NSString *caption = side ? @"After" : @"Before";
                [self addLabel:caption font:bold hex:p.ink frame:NSMakeRect(left, y, half, LMTypeLabelHeight)];
                NSImageView *view = [[[NSImageView alloc] initWithFrame:
                    NSMakeRect(left, y + LMTypeLabelHeight, half, height)] autorelease];
                [view setImageScaling:NSImageScaleProportionallyUpOrDown];
                [view setImage:image];
                [view setToolTip:[NSString stringWithFormat:@"%@ · %@", rel, caption]];
                [detail addSubview:view];
            }
            y += height + LMTypeLabelHeight;
        }
        NSAttributedString *text = i < [diffs count] ? assistantDiffText([[diffs objectAtIndex:i] description], diffScale) : nil;
        if ([text length]) {
            NSString *spoken = [@"Changes in " stringByAppendingString:rel];
            AssistantDiffView *view = [oldDiffs objectForKey:spoken];
            if (view) [oldDiffs removeObjectForKey:spoken];
            else {
                view = [[[AssistantDiffView alloc] initWithFrame:NSZeroRect] autorelease];
                view->spoken = [spoken copy];
                [view setEditable:NO];
                [view setDrawsBackground:NO];
                [view setVerticallyResizable:NO];
                [view setHorizontallyResizable:NO];
                [view setTextContainerInset:NSMakeSize(LMSpace1, LMSpace2)];
                [detail addSubview:view];
            }
            [[view textContainer] setContainerSize:NSMakeSize(MAX(40, inner - 2 * LMSpace1), 1e7)];
            if (![[view textStorage] isEqualToAttributedString:text]) {
                NSRange selection = [view selectedRange];
                [[view textStorage] setAttributedString:text];
                selection.location = MIN(selection.location, [text length]);
                selection.length = MIN(selection.length, [text length] - selection.location);
                [view setSelectedRange:selection];
            }
            (void)[[view layoutManager] glyphRangeForTextContainer:[view textContainer]];
            CGFloat h = ceil(NSHeight([[view layoutManager] usedRectForTextContainer:[view textContainer]])) + 2 * LMSpace2;
            [view setFrame:NSMakeRect(LMSpace3, y, inner, h)];
            y += h;
        }
        y += LMSpace3;
    }
    NSInteger more = dictInt(checkpoint, @"files_changed") - (NSInteger)shown;
    if (more > 0) {
        [self addLabel:[NSString stringWithFormat:@"%@ more", assistantFileCount(more)] font:small hex:p.mutedStrong
                 frame:NSMakeRect(LMSpace3, y, inner, 18)];
        y += 18 + LMSpace3;
    }
    for (NSView *v in [oldDiffs allValues]) {
        if (v == focused) [[self window] makeFirstResponder:toggle];
        [v removeFromSuperview];
    }
    assistantSortViews(detail);
    [detail setFrame:NSMakeRect(0, AssistantCheckpointHeader, laidOutWidth, y)];
    if (focus != NSNotFound) {
        NSView *next = focus < [actions count] ? [actions objectAtIndex:focus] : nil;
        [[self window] makeFirstResponder:[(NSButton *)next isEnabled] ? next : toggle];
    }
    return y;
}
- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)progress {
    CGFloat before = NSMaxY([self frame]);
    CGFloat height = AssistantCheckpointHeader + [disclosure height];
    [detail setHidden:![toggle isExpanded] && ![disclosure isRunning]];
    CGFloat delta = height - NSHeight([self frame]);
    if (delta) {
        [self setFrameSize:NSMakeSize(laidOutWidth, height)];
        [self setNeedsDisplay:YES];
        if (!arranging) [owner checkpointCard:self moved:delta below:before];
    }
    if (!arranging && ![disclosure isRunning]) [owner checkpointCardSettled:self];
}
- (void)rebuildAnimated:(BOOL)animated {
    BOOL open = [toggle isExpanded] && (diffs || dictBool(checkpoint, @"expired"));
    CGFloat height = open ? [self buildDetail] : 0;
    [disclosure setHeight:height animated:animated];
}
- (void)appearanceChanged:(NSNotification *)note {
    NSDictionary *info = [[checkpoint retain] autorelease];
    [checkpoint release];
    checkpoint = nil;
    [self showCheckpoint:info at:[self frame].origin width:laidOutWidth scale:diffScale];
}
- (CGFloat)showCheckpoint:(NSDictionary *)info at:(NSPoint)origin width:(CGFloat)width scale:(CGFloat)scale {
    placed = YES;
    [self setFrameOrigin:origin];
    if ([checkpoint isEqual:info] && laidOutWidth == width && diffScale == scale) return NSHeight([self frame]);
    LMPalette p = LMPaletteCurrent();
    [checkpoint autorelease];
    checkpoint = [info retain];
    if (dictBool(info, @"expired")) { [previews release]; previews = nil; }
    laidOutWidth = width;
    diffScale = scale;
    NSInteger added = dictInt(info, @"added_lines"), removed = dictInt(info, @"removed_lines");
    NSString *count = assistantFileCount(dictInt(info, @"files_changed"));
    NSString *spoken;
    NSArray *parts;
    if (dictBool(info, @"reverted")) {
        NSString *text = [NSString stringWithFormat:@"Reverted · %@ restored", assistantFileCount(dictInt(info, @"files_restored"))];
        parts = [NSArray arrayWithObject:[NSArray arrayWithObjects:text, LMRawColor(p.mutedStrong), nil]];
        spoken = text;
    } else {
        parts = [assistantCountParts(added, removed, p) arrayByAddingObject:
            [NSArray arrayWithObjects:[NSString stringWithFormat:@" · %@ changed", count], LMRawColor(p.ink), nil]];
        spoken = [NSString stringWithFormat:@"%@ changed, %ld %@ added, %ld removed", count,
            (long)added, added == 1 ? @"line" : @"lines", (long)removed];
    }
    NSMutableAttributedString *label = [[NSMutableAttributedString new] autorelease];
    for (NSArray *part in parts)
        [label appendAttributedString:[[[NSAttributedString alloc] initWithString:[part objectAtIndex:0]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize, YES), NSFontAttributeName,
                [part objectAtIndex:1], NSForegroundColorAttributeName, nil]] autorelease]];
    [toggle setLabel:label suffix:nil trailing:nil];
    [toggle setSpoken:spoken help:spoken];
    [toggle setFrame:NSInsetRect(NSMakeRect(0, 0, width, AssistantCheckpointHeader), LMSpace1, LMSpace1)];
    arranging = YES;
    if (NSWidth([self frame]) != width)
        [self setFrameSize:NSMakeSize(width, MAX(NSHeight([self frame]), AssistantCheckpointHeader))];
    [self rebuildAnimated:NO];
    arranging = NO;
    [self setNeedsDisplay:YES];
    return NSHeight([self frame]);
}
- (void)showDiffs:(NSArray *)texts patch:(NSString *)whole {
    [diffs release];
    diffs = [texts copy];
    [patch release];
    patch = [whole copy];
    [self rebuildAnimated:YES];
}
- (void)toggleDetail:(id)sender {
    [toggle setExpanded:![toggle isExpanded]];
    revealing = [toggle isExpanded];
    if ([toggle isExpanded] && !diffs && !dictBool(checkpoint, @"expired")) {
        [owner checkpointCard:self perform:@"load" path:nil];
        return;
    }
    id focus = [[self window] firstResponder];
    if (![toggle isExpanded] && [focus isKindOfClass:[NSView class]] && [focus isDescendantOf:detail])
        [[self window] makeFirstResponder:toggle];
    [self rebuildAnimated:YES];
}
@end

// ============================================================================
// Document Window Subclass & Window Controller
// ============================================================================

@interface AssistantWindow : LMDocumentWindow
@end

@class AssistantZoomAnchor;

@interface AssistantWindowController : NSObject <NSWindowDelegate, LMTabSidebarDelegate, LMFormSheetValidator, AssistantComposerDelegate, AssistantSuggestionOwner> {
@public
    AssistantWindow *window;
    AssistantRootView *root;
    NSTextField *privacyLabel;
    BOOL awaitingState;
    BOOL restoreComposerFocus;
    LMTabSidebar *sidebar;
    AssistantFlippedView *pageView;
    AssistantBarView *scopeBar;
    LMScrollView *feedScroll;
    LMBarButton *readingZoomButton;
    AssistantZoomAnchor *readingZoomAnchor, *pinchZoomAnchor;
    CGFloat pinchStartScale;
    AssistantFeedView *feedDoc;
    LMLoadingIndicator *loadingIndicator;
    LMBarButton *jumpLatestBtn;
    AssistantBarView *composerArea;
    NSScrollView *composerScroll;
    AssistantComposerTextView *composerText;
    LMChoice *providerChoice;
    LMChoice *modelChoice;
    LMChoice *effortChoice;
    LMBarButton *attachBtn;
    NSTextField *noticeLabel;
    AssistantOverlayView *suggestionBox;
    LMScrollView *suggestionScroll;
    AssistantSuggestionList *suggestionList;
    LMBarButton *voiceBtn;
    LMBarButton *sendStopBtn;
    LMBarButton *mcpStatusBtn, *usageBtn, *gitButton;
    AgentUsageClock *usageClock;
    NSDictionary *usageOffer;  // the agent whose early reset is being confirmed, as the question showed it
    NSString *usageChip;       // the chip's words. A narrow window shows only its picture.
    LMBarButton *threadsButton;
    NSDictionary *organizing, *teamCatalog, *ciOffer, *scheduleReview;
    NSArray *teamArgs;
    NSString *scheduleThreadID, *queueThreadID, *teamThreadID;
    NSString *archiveQuery, *readReceipt;
    NSSet *actedOn;  // the unread outcomes there when the person last acted in this window
    NSSet *archiveHits;
    NSInteger archiveSearchRequest, teamRequest, worktreeRequest;
    BOOL copyBranchAfterInspection;
    LMFormSheet *agentSheet;
    NSString *worktreePath;
    NSDictionary *worktreeReview;
    NSString *changesReviewThreadID, *changesReviewScope;
    NSArray *changesReviewCheckpoints, *changesReviewFiles;
    LMFormSheet *changesReviewSheet;
    NSMutableArray *changesReviewAnnotations;
    NSArray *changesReviewLineAnchors;
    NSInteger gitRequest;
    LMReview *gitSheet;
    NSString *gitPath;
    LMBarButton *modeBtn;
    NSMutableArray *folderButtons;
    NSMutableArray *attachmentButtons;
    NSMutableArray *attachmentPreviewButtons;
    NSString *attachmentChipThread;
    NSArray *attachmentChipItems;
    BOOL attachmentChipsAreLocal;
    NSMutableArray *feedButtons;
    NSMutableArray *starterButtons;
    NSMutableArray *questionButtons;
    NSMutableArray *outcomeButtons;
    AssistantWork *work;  // the rows, opened actions and texts of the replies on show
    NSMutableArray *branchButtons;
    NSMutableArray *previewViews;
    NSMutableDictionary *outcomePictures;   // By file and version: an image, or NSNull while it is read or when it is none.
    LMBarButton *questionSkipBtn;
    NSArray *providerIDs;
    NSArray *modelIDs;
    NSArray *effortIDs;
    NSString *selectedThreadID;
    NSString *restoringThreadID, *deletingThreadID;
    NSDictionary *tabsByNumber;
    NSArray *tabsBeforeNew; // after New Tab, the conversations there were, until the new one arrives
    NSString *lastSyncedDraftThreadID;
    NSString *noticeText;
    NSInteger lastDraftRevision;
    BOOL stickToBottom;
    NSString *shownApprovalID; // the question the conversation was last scrolled to
    BOOL syncingUI;
    BOOL playbooksDismissed;
    // The `@` word under the insertion point, and the broker's answer for it.
    NSUInteger mentionStart;
    NSString *mentionQuery;
    NSArray *mentionItems;
    NSInteger mentionRequest;
    BOOL mentionWaiting;
    BOOL mentionDismissed;
    NSTimeInterval mentionTime;
    unichar mentionKey;  // Return, Tab or Send (as Enter), pressed before the answer arrived
    // A picked item that the broker is still reading.
    NSInteger pickRequest;
    NSString *pickReference;
    NSString *pickThreadID;
    NSTimeInterval pickTime;
    BOOL sendAfterPick;
    NSMutableDictionary *checkpointCards;  // by message ID
    NSString *revertMessageID;
    CGFloat feedContentHeight;
    BOOL buildingFeed, feedOutdated, feedWidened;  // asked again during a build, and because the scroller went away
}
- (id)initWithThreadID:(NSString *)tid;
- (CGFloat)headerInset;
- (void)showUsage:(id)sender;
- (NSString *)usageErrorOf:(NSDictionary *)m agent:(NSString *)name;
- (NSDictionary *)currentThread;
- (NSDictionary *)providerForID:(NSString *)pid;
- (void)noteProviders;
- (void)planUsage;
- (void)showUsageChip:(LMPalette)p;
- (void)layoutInterface;
- (void)scrollToFeedBottom;
- (void)updateSendButtonForThread:(NSDictionary *)t;
- (void)rebuildFeedFromThread:(NSDictionary *)t;
- (void)buildFeedFromThread:(NSDictionary *)t;
- (void)applyBrokerState:(NSDictionary *)state;
- (void)requestEnableFullAccess:(id)sender;
- (void)toggleSafetyMode:(id)sender;
- (void)attachFolderDialog:(id)sender;
- (void)attachFileDialog:(id)sender;
- (BOOL)acceptDroppedFolders:(NSArray *)paths;
- (void)branchConversation:(id)sender;
- (void)exportMarkdown:(id)sender;
- (BOOL)dismissSuggestions;
- (void)updateSuggestions;
- (void)layoutSuggestions;
- (void)brokerDidReply:(NSDictionary *)reply;
- (void)dictatePrompt:(id)sender;
- (BOOL)cancelVoice;
- (void)updateVoiceButton;
- (NSString *)voiceNotice;
- (NSDictionary *)voiceState;
- (BOOL)voiceIsActive;
- (void)organizeThread:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)resetSidebar:(id)sender;
- (void)showThreads:(id)sender;
- (void)showChangesReview:(id)sender;
- (void)showChangesReviewScope:(NSString *)scope;
- (void)changesReviewCheckpointLoaded:(AssistantCheckpointCard *)card;
- (void)finishChangesReviewWhenLoaded;
- (void)newThreadInWorktree:(id)sender;
- (void)sendThreadOp:(NSString *)op value:(id)value forKey:(NSString *)key;
- (void)followReader;
- (void)personActed;
- (void)readerMoved:(NSNotification *)note;
- (void)readCurrentChat:(NSDictionary *)state;
- (void)showAgents:(id)sender;
- (void)refreshAgents:(LMFormSheet *)sheet;
- (void)askTeam:(id)sender;
- (void)startCodingTeam:(id)sender;
- (void)mergeAssistantWorktree:(id)sender;
- (void)cleanupAssistantWorktree:(id)sender;
- (void)queueFollowUp:(id)sender;
- (void)scheduleDraft:(id)sender;
- (void)scheduleReviewReply:(NSDictionary *)reply;
- (void)showWaiting:(BOOL)waiting;
- (void)showHistoryReview:(id)sender;
- (void)archiveThread:(id)sender;
- (void)showGit:(id)sender;
- (void)inspectFolder:(id)sender;
- (void)deleteThread:(id)sender;
- (void)layoutVoiceButton;
- (void)removeReference:(NSString *)ref;
- (void)pickMention:(NSDictionary *)item;
- (void)pickPlaybook:(NSString *)slug;
- (void)setNotice:(NSString *)text;
- (void)sendOrStop:(id)sender;
- (void)previewContextAttachment:(AssistantPayloadButton *)sender;
- (void)openBeside:(id)sender;
- (void)feedClipBoundsChanged:(NSNotification *)note;
- (CGFloat)placeProvenance:(NSDictionary *)m at:(NSPoint)at width:(CGFloat)width;
@end

@interface AssistantWindowController (Checkpoints) <AssistantCheckpointOwner>
- (CGFloat)placeCheckpointForMessage:(NSDictionary *)m thread:(NSString *)tid at:(NSPoint)origin width:(CGFloat)width;
- (void)removeUnusedCheckpointCards;
- (AssistantCheckpointCard *)checkpointCardForMessage:(NSString *)mid;
- (void)sendCheckpointOp:(NSString *)op card:(AssistantCheckpointCard *)card key:(NSString *)key value:(id)value;
- (BOOL)checkpointReply:(NSDictionary *)reply;
- (void)presentRevertReview:(NSDictionary *)result;
- (NSDictionary *)checkpointContext;
- (BOOL)performCheckpointAction:(NSString *)verb;
@end

#import "AssistantWorkLog.inc"
#import "AssistantZoom.inc"

@implementation AssistantWindow
// Conversation buttons come and go with each update, so read their order when Tab needs it.
- (void)revealFocusedAction {
    AssistantWindowController *ctrl = (AssistantWindowController *)[self delegate];
    id focus = [self firstResponder];
    AssistantLogText *output = [focus isKindOfClass:[AssistantLogText class]] ? focus : nil;
    if (output) focus = [output enclosingScrollView];
    BOOL reveals = output || [focus isKindOfClass:[NSButton class]] || [focus isKindOfClass:[AssistantLinkView class]];
    if (ctrl && reveals && [focus isDescendantOf:ctrl->feedDoc])
        [focus scrollRectToVisible:NSInsetRect([focus bounds], 0, -LMSpace2)];
    [output isRead];
    if (ctrl) [ctrl->feedDoc->reading placeNote];
}
- (void)selectNextKeyView:(id)sender {
    if (![LMReview activeIn:self]) [self recalculateKeyViewLoop];
    [super selectNextKeyView:sender];
    [self revealFocusedAction];
}
- (void)selectPreviousKeyView:(id)sender {
    if (![LMReview activeIn:self]) [self recalculateKeyViewLoop];
    id focus = [self firstResponder];
    NSView *before = [focus isKindOfClass:[NSView class]] ? [focus previousValidKeyView] : nil, *first = before;
    // What scrolls the conversation, or an output in it, comes before it and only hands the keyboard back.
    while (before && before != focus && [focus isDescendantOf:before]) before = [before previousValidKeyView];
    if (before && before != first) [self makeFirstResponder:before];
    else [super selectPreviousKeyView:sender];
    [self revealFocusedAction];
}
- (NSString *)lumenDocumentTitle {
    AssistantWindowController *ctrl = (AssistantWindowController *)[self delegate];
    if (ctrl && ![ctrl->privacyLabel isHidden]) return @"Assistant";
    NSDictionary *t = ctrl ? [ctrl currentThread] : nil;
    NSString *title = dictStr(t, @"title");
    return [title length] ? title : @"Assistant";
}
- (BOOL)lumenDocumentTitleIsProse { return YES; }
- (NSMenu *)lumenDocumentMenu {
    if ([LMReview activeIn:self]) return nil;
    AssistantWindowController *ctrl = (AssistantWindowController *)[self delegate];
    if (!ctrl || ![ctrl->privacyLabel isHidden]) return nil;
    NSMenu *m = [[[NSMenu alloc] initWithTitle:@"Thread"] autorelease];
    [[m addItemWithTitle:@"New Thread" action:@selector(newTab:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Organize Thread…" action:@selector(organizeThread:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Attach File…" action:@selector(attachFileDialog:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Attach Folder…" action:@selector(attachFolderDialog:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Git & Worktrees…" action:@selector(showGit:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Dictate Prompt" action:@selector(dictatePrompt:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Open Beside" action:@selector(openBeside:) keyEquivalent:@""] setTarget:ctrl];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Branch Conversation" action:@selector(branchConversation:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Export Markdown…" action:@selector(exportMarkdown:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Archive Thread" action:@selector(archiveThread:) keyEquivalent:@""] setTarget:ctrl];
    [[m addItemWithTitle:@"Delete Thread…" action:@selector(deleteThread:) keyEquivalent:@""] setTarget:ctrl];
    [m addItem:[NSMenuItem separatorItem]];
    [[m addItemWithTitle:@"Actions & AI Settings…" action:@selector(openSettingsActions:) keyEquivalent:@""]
        setTarget:[NSApp delegate]];
    [[m addItemWithTitle:@"Usage…" action:@selector(showUsage:) keyEquivalent:@""] setTarget:ctrl];
    return m;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    AssistantWindowController *ctrl = (AssistantWindowController *)[self delegate];
    LMReview *sheet = [LMReview activeIn:self];
    if (sheet) {
        if ([[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"w"] &&
            ([event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask))) {
            [sheet cancel:self];
            return YES;
        }
        return [sheet performKeyEquivalent:event];
    }
    if (!ctrl) return [super performKeyEquivalent:event];
    NSString *s = [[event charactersIgnoringModifiers] lowercaseString];
    NSUInteger flags = [event modifierFlags];
    if ([s length] == 1 && [s characterAtIndex:0] == 27) {
        if ([ctrl->sidebar cancelResize]) return YES;
        if ([ctrl->sidebar isSearching]) {
            [ctrl->sidebar endSearch];
            return YES;
        }
        if ([ctrl->sidebar dismissOverlay]) return YES;
        if ([ctrl dismissSuggestions]) return YES;
        if ([ctrl cancelVoice]) return YES;
        NSDictionary *t = [ctrl currentThread];
        NSDictionary *pendingQ = dictSub(t, @"pending_question");
        if (pendingQ) {
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"answer_question", @"op",
                dictStr(t, @"id"), @"thread_id",
                dictStr(pendingQ, @"id"), @"question_id",
                [NSNumber numberWithBool:YES], @"cancel", nil]];
            return YES;
        }
        if (dictBool(t, @"running")) {
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"stop", @"op", dictStr(t, @"id"), @"thread_id", nil]];
            return YES;
        }
    }
    if (![ctrl->privacyLabel isHidden]) {
        if ((flags & (NSCommandKeyMask | NSControlKeyMask)) && [s isEqual:@"w"]) {
            [self performClose:nil];
            return YES;
        }
        return [super performKeyEquivalent:event];
    }
    NSInteger zoomKey = LMZoomKey(event);
    if (zoomKey >= -1 && zoomKey <= 1 && [ctrl canZoomReading]) {
        [ctrl stepReadingZoom:zoomKey];
        return YES;
    }
    if (flags & (NSCommandKeyMask | NSControlKeyMask)) {
        BOOL shift = (flags & NSShiftKeyMask) != 0;
        BOOL alt = (flags & NSAlternateKeyMask) != 0;
        if ([s isEqual:@"n"]) {
            if (alt || shift) [ctrl openBeside:nil];
            else [ctrl newTab:nil];
            return YES;
        }
        if ([s isEqual:@"o"]) {
            if (shift) [ctrl attachFolderDialog:nil];
            else [ctrl attachFileDialog:nil];
            return YES;
        }
        if ([s isEqual:@"b"] && !shift && !alt) {
            [ctrl toggleSidebar:nil];
            return YES;
        }
        if ([s isEqual:@"b"] && shift) {
            [ctrl branchConversation:nil];
            return YES;
        }
        if ([s isEqual:@"e"] && shift) {
            [ctrl exportMarkdown:nil];
            return YES;
        }
        if ([s isEqual:@"d"] && shift) {
            [ctrl dictatePrompt:nil];
            return YES;
        }
        if ([s isEqual:@"a"] && shift) {
            [ctrl->sidebar searchTabs:nil];
            return YES;
        }
        if ([s isEqual:@"i"] && shift) { [ctrl startCodingTeam:nil]; return YES; }
        if ([s isEqual:@"p"] && shift) { [ctrl scheduleDraft:nil]; return YES; }
        if ([s isEqual:@"t"] && shift) { [ctrl askTeam:nil]; return YES; }
        if ([s isEqual:@"r"] && shift) { [ctrl showHistoryReview:nil]; return YES; }
        if ([s isEqual:@"m"] && shift) { [ctrl showAgents:nil]; return YES; }
        if ([s isEqual:@"j"] && shift) { [ctrl organizeThread:nil]; return YES; }
        if ([s isEqual:@"k"] && shift) { [ctrl showThreads:nil]; return YES; }
        if ([s isEqual:@"g"] && shift) {
            [ctrl showGit:nil];
            return YES;
        }
        if ([s isEqual:@"y"] && shift) {
            [ctrl archiveThread:nil];
            return YES;
        }
        if ([s isEqual:@"w"]) {
            [self performClose:nil];
            return YES;
        }
        if ([s isEqual:@","]) {
            [(AssistantAppDelegate *)[NSApp delegate] openSettingsActions:nil];
            return YES;
        }
        if ([s isEqual:@"q"]) {
            [NSApp terminate:nil];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    AssistantWindowController *ctrl = (AssistantWindowController *)[self delegate];
    NSEventType type = [event type];
    // A finger that scrolls makes no press. A wheel, or a list still coasting, is nobody's touch.
    if (type == NSLeftMouseDown || type == NSRightMouseDown || type == NSOtherMouseDown || type == NSKeyDown ||
        (type == NSScrollWheel && [event respondsToSelector:@selector(lumenIsMouseWheel)] &&
         ![event lumenIsMouseWheel] && ![event lumenIsMomentum]))
        [ctrl personActed];
    if (ctrl && ctrl->sidebar && !LMWindowHasActiveSheet(self) &&
        (type == NSMouseMoved || type == NSLeftMouseDragged)) {
        [ctrl->sidebar trackPointer:event];
    }
    if (type == NSLeftMouseDown && ctrl && ![ctrl->sidebar isHidden] &&
        !LMWindowHasActiveSheet(self) && !NSPointInRect([ctrl->sidebar convertPoint:[event locationInWindow]
                                                                          fromView:nil], [ctrl->sidebar bounds]))
        [ctrl->sidebar dismissOverlay];
    if (type == NSKeyDown) {
        if (![LMReview activeIn:self] && ctrl && ![ctrl->sidebar isHidden] && [ctrl->sidebar handleSearchKey:event]) {
            return;
        }
        if ([LMReview activeIn:self] ||
            ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) ||
            [[event charactersIgnoringModifiers] isEqual:@"\033"]) {
            if ([self performKeyEquivalent:event]) return;
        }
    }
    [super sendEvent:event];
    if (type == NSMouseMoved && ctrl) [ctrl->feedDoc->reading trackPointer:event];
}
@end

@interface AssistantReviewSheet : LMFormSheet
- (NSTextView *)diffView;
@end
@implementation AssistantReviewSheet
- (NSTextView *)diffView { return reader; }
@end

@implementation AssistantWindowController
- (id)initWithThreadID:(NSString *)tid {
    if ((self = [super init])) {
        selectedThreadID = [tid copy];
        folderButtons = [NSMutableArray new];
        attachmentButtons = [NSMutableArray new];
        attachmentPreviewButtons = [NSMutableArray new];
        feedButtons = [NSMutableArray new];
        starterButtons = [NSMutableArray new];
        questionButtons = [NSMutableArray new];
        outcomeButtons = [NSMutableArray new];
        branchButtons = [NSMutableArray new];
        previewViews = [NSMutableArray new];
        stickToBottom = YES;

        NSUInteger mask = NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask;
        window = [[AssistantWindow alloc] initWithContentRect:NSMakeRect(120, 90, 880, 640)
                                                    styleMask:mask
                                                      backing:NSBackingStoreBuffered
                                                        defer:NO];
        [window setTitle:@"Assistant"];
        [window setMinSize:NSMakeSize(360, 460)];
        [window setAcceptsMouseMovedEvents:YES];
        [window setReleasedWhenClosed:NO];
        [window setDelegate:self];

        root = [[[AssistantRootView alloc] initWithFrame:[[window contentView] bounds]] autorelease];
        root->dropOwner = self;
        [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [root registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
        [window setContentView:root];

        if (LMHeaderClass()) {
            [LMHeaderClass() attachTo:root title:@"Assistant"];
        }

        pageView = [[[AssistantFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
        [root addSubview:pageView];

        [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObject:
            [NSNumber numberWithBool:YES] forKey:@"AssistantHideProjects"]];
        sidebar = [[[LMTabSidebar alloc] initWithOwner:self] autorelease];
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [sidebar restoreWidth:[defaults doubleForKey:@"ThreadSidebarWidth"]
                       pinned:![defaults boolForKey:@"ThreadSidebarCollapsed"]];
        [root addSubview:sidebar];

        privacyLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [privacyLabel setEditable:NO];
        [privacyLabel setSelectable:NO];
        [privacyLabel setBezeled:NO];
        [privacyLabel setDrawsBackground:NO];
        [privacyLabel setFont:LMFont(LMTypeLabelSize, NO)];
        [privacyLabel setAlignment:NSCenterTextAlignment];
        [[privacyLabel cell] setWraps:YES];
        [privacyLabel setStringValue:AssistantHiddenText];
        [privacyLabel setHidden:YES];
        [root addSubview:privacyLabel];

        scopeBar = [[[AssistantBarView alloc] initWithFrame:NSZeroRect] autorelease];
        scopeBar->drawsBottomRule = YES;
        [pageView addSubview:scopeBar];

        mcpStatusBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [mcpStatusBtn setTarget:self];
        [mcpStatusBtn setAction:@selector(mcpChipClicked:)];
        [scopeBar addSubview:mcpStatusBtn];

        usageBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [usageBtn setTarget:self];
        [usageBtn setAction:@selector(showUsage:)];
        [usageBtn setOutlined:YES];
        [usageBtn setHidden:YES];
        [scopeBar addSubview:usageBtn];
        readingZoomButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [readingZoomButton setTarget:self];
        [readingZoomButton setAction:@selector(resetReadingZoom:)];
        [readingZoomButton setHidden:YES];
        [scopeBar addSubview:readingZoomButton];

        usageClock = [[AgentUsageClock alloc] initWithOwner:self aged:@selector(usageAged) seen:@selector(usageSeen)];

        gitButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [gitButton setTarget:self];
        [gitButton setAction:@selector(showGit:)];
        [gitButton setOutlined:YES];
        [scopeBar addSubview:gitButton];
        threadsButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [threadsButton setTarget:self]; [threadsButton setAction:@selector(showThreads:)];
        [threadsButton setOutlined:YES]; [threadsButton setIcon:LMIconChevronDown];
        [scopeBar addSubview:threadsButton];

        modeBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [modeBtn setTarget:self];
        [modeBtn setAction:@selector(toggleSafetyMode:)];
        [scopeBar addSubview:modeBtn];

        [self work];
        feedScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [feedScroll setBorderType:NSNoBorder];
        [feedScroll setDrawsBackground:NO];
        [feedScroll setHasVerticalScroller:YES];
        [feedScroll setAutohidesScrollers:YES];
        [[feedScroll contentView] setPostsBoundsChangedNotifications:YES];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(feedClipBoundsChanged:)
                                                     name:NSViewBoundsDidChangeNotification
                                                   object:[feedScroll contentView]];
        feedDoc = [[[AssistantFeedView alloc] initWithFrame:NSMakeRect(0, 0, 600, 300)] autorelease];
        [feedScroll setDocumentView:feedDoc];
        [pageView addSubview:feedScroll];

        loadingIndicator = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
        [loadingIndicator setActive:NO];
        [feedDoc addSubview:loadingIndicator];

        jumpLatestBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [jumpLatestBtn setIcon:LMIconDown];
        [jumpLatestBtn setTonal:YES];
        [jumpLatestBtn setOutlined:YES];
        [jumpLatestBtn setTarget:self];
        [jumpLatestBtn setAction:@selector(jumpToLatest:)];
        [jumpLatestBtn setHidden:YES];
        [pageView addSubview:jumpLatestBtn];

        composerArea = [[[AssistantBarView alloc] initWithFrame:NSZeroRect] autorelease];
        composerArea->drawsTopRule = YES;
        [pageView addSubview:composerArea];

        composerScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [composerScroll setBorderType:NSLineBorder];
        [composerScroll setHasVerticalScroller:YES];
        [composerScroll setHasHorizontalScroller:NO];
        [composerScroll setAutohidesScrollers:YES];
        composerText = [[[AssistantComposerTextView alloc] initWithFrame:NSMakeRect(0, 0, 400, 56)] autorelease];
        composerText->composerDelegate = self;
        composerText->placeholder = [@"Ask your agent… / for playbooks, @ for context (Ctrl+Enter to send)" copy];
        [composerText setRichText:NO];
        [composerText setFont:LMFont(LMTypeLabelSize, NO)];
        [composerText setVerticallyResizable:YES];
        [composerText setHorizontallyResizable:NO];
        [composerText setAutoresizingMask:NSViewWidthSizable];
        [[composerText textContainer] setWidthTracksTextView:YES];
        [[composerText textContainer] setContainerSize:NSMakeSize(400, 1e6)];
        [composerText setTextContainerInset:NSMakeSize(6, 6)];
        [composerScroll setDocumentView:composerText];
        [composerArea addSubview:composerScroll];

        providerChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [providerChoice setAutoenablesItems:NO];
        [[providerChoice menu] setAutoenablesItems:NO];
        [providerChoice setShowsNotes:YES];  // Install, Sign in, or what is left of a limit
        [providerChoice setToolTip:@"Choose where to send this message"];
        [providerChoice setTarget:self];
        [providerChoice setAction:@selector(providerSelectionChanged:)];
        [composerArea addSubview:providerChoice];

        modelChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [modelChoice setAutoenablesItems:NO];
        [[modelChoice menu] setAutoenablesItems:NO];
        [modelChoice setToolTip:@"Choose model"];
        [modelChoice setTarget:self];
        [modelChoice setAction:@selector(modelSelectionChanged:)];
        [composerArea addSubview:modelChoice];

        effortChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        [effortChoice setToolTip:@"Choose reasoning effort"];
        [effortChoice setTarget:self];
        [effortChoice setAction:@selector(effortSelectionChanged:)];
        [composerArea addSubview:effortChoice];

        attachBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [attachBtn setIcon:LMIconPlus];
        [attachBtn setOutlined:YES];
        [attachBtn setTarget:self];
        [attachBtn setAction:@selector(showAttachMenu:)];
        [composerArea addSubview:attachBtn];

        voiceBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [voiceBtn setOutlined:YES];
        [voiceBtn setTarget:self];
        [voiceBtn setAction:@selector(dictatePrompt:)];
        [composerArea addSubview:voiceBtn];

        noticeLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [noticeLabel setEditable:NO];
        [noticeLabel setBezeled:NO];
        [noticeLabel setDrawsBackground:NO];
        [noticeLabel setFont:LMFont(LMTypeCaptionSize, NO)];
        [[noticeLabel cell] setWraps:YES];
        [noticeLabel setHidden:YES];
        [composerArea addSubview:noticeLabel];

        sendStopBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [sendStopBtn setPrimary:YES];
        [sendStopBtn setTarget:self];
        [sendStopBtn setAction:@selector(sendOrStop:)];
        [composerArea addSubview:sendStopBtn];

        // Last, so the list draws over the conversation without moving it.
        suggestionBox = [[[AssistantOverlayView alloc] initWithFrame:NSZeroRect] autorelease];
        [suggestionBox setHidden:YES];
        [pageView addSubview:suggestionBox];
        suggestionScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [suggestionScroll setBorderType:NSNoBorder];
        [suggestionScroll setDrawsBackground:NO];
        [suggestionScroll setHasVerticalScroller:YES];
        [suggestionScroll setAutohidesScrollers:YES];
        suggestionList = [[[AssistantSuggestionList alloc] initWithFrame:NSZeroRect] autorelease];
        suggestionList->owner = self;
        [suggestionScroll setDocumentView:suggestionList];
        [suggestionBox addSubview:suggestionScroll];
        mentionStart = NSNotFound;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(composerSelectionDidChange:)
                                                     name:NSTextViewDidChangeSelectionNotification
                                                   object:composerText];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(appearanceDidChange:)
                                                     name:LMAppearanceDidChangeNotification
                                                   object:nil];

        [[LMLifetime shared] openWindow:window];
        [self followReader];
        if ([AssistantBrokerClient shared]->state) {
            [self layoutInterface];
            [self applyBrokerState:[AssistantBrokerClient shared]->state];
        } else {
            [self showWaiting:YES];
            [self layoutInterface];
        }
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [usageClock stop]; [usageClock release]; [usageOffer release]; [usageChip release];
    [scheduleReview release]; [ciOffer release]; [organizing release]; [queueThreadID release]; [scheduleThreadID release];
    [archiveQuery release]; [archiveHits release]; [readReceipt release]; [actedOn release];
    [teamCatalog release]; [teamArgs release]; [teamThreadID release];
    [worktreePath release]; [worktreeReview release];
    [changesReviewThreadID release]; [changesReviewScope release];
    [changesReviewCheckpoints release]; [changesReviewFiles release];
    [changesReviewAnnotations release]; [changesReviewLineAnchors release];
    [folderButtons release];
    [attachmentButtons release];
    [attachmentPreviewButtons release];
    [attachmentChipThread release];
    [attachmentChipItems release];
    [feedButtons release];
    [starterButtons release];
    [questionButtons release];
    [outcomeButtons release];
    [work release];
    [readingZoomAnchor release];
    [pinchZoomAnchor release];
    [branchButtons release];
    [previewViews release];
    [outcomePictures release];
    for (AssistantCheckpointCard *card in [checkpointCards allValues]) card->owner = nil;
    [checkpointCards release];
    [revertMessageID release];
    [noticeText release];
    [mentionQuery release];
    [mentionItems release];
    [pickReference release];
    [pickThreadID release];
    [providerIDs release];
    [modelIDs release];
    [effortIDs release];
    [restoringThreadID release];
    [deletingThreadID release];
    [gitPath release];
    [tabsByNumber release];
    [selectedThreadID release];
    [tabsBeforeNew release];
    [lastSyncedDraftThreadID release];
    [shownApprovalID release];
    [window setDelegate:nil];
    [window release];
    [super dealloc];
}

- (CGFloat)headerInset {
    return LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
}

- (NSDictionary *)currentThread {
    NSDictionary *st = [AssistantBrokerClient shared]->state;
    NSArray *threads = dictArr(st, @"threads");
    if ([selectedThreadID length]) {
        for (NSDictionary *t in threads) {
            if (!dictBool(t, @"archived") && [dictStr(t, @"id") isEqualToString:selectedThreadID]) return t;
        }
    }
    NSString *activeID = dictStr(st, @"active_thread_id");
    if ([activeID length]) {
        for (NSDictionary *t in threads) {
            if (!dictBool(t, @"archived") && [dictStr(t, @"id") isEqualToString:activeID]) return t;
        }
    }
    for (NSDictionary *t in threads) if (!dictBool(t, @"archived")) return t;
    return nil;
}

- (NSDictionary *)providerForID:(NSString *)pid {
    NSDictionary *st = [AssistantBrokerClient shared]->state;
    NSArray *provs = dictArr(st, @"providers");
    for (NSDictionary *p in provs) {
        if ([dictStr(p, @"id") isEqualToString:pid]) return p;
    }
    return [provs count] ? [provs objectAtIndex:0] : nil;
}

- (void)appearanceDidChange:(NSNotification *)note {
    [self applyBrokerState:[AssistantBrokerClient shared]->state];
    [root setNeedsDisplay:YES];
}

// --- Window Delegate & Purposeful Lifetime ---

- (void)windowDidResize:(NSNotification *)note {
    [self layoutInterface];
    if ([AssistantBrokerClient shared]->state) {
        [self rebuildFeedFromThread:[self currentThread]];
    }
}

- (BOOL)windowShouldClose:(id)sender {
    if ([LMReview cancelActiveIn:window]) {
        return NO;
    }
    NSDictionary *t = [self currentThread];
    if (t && composerText) {
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"save_draft", @"op",
            dictStr(t, @"id"), @"thread_id",
            [composerText string] ?: @"", @"text", nil]];
    }
    return YES;
}

- (void)windowWillClose:(NSNotification *)note {
    // Closing the window that shows a recording ends it. The broker covers a crash.
    if ([dictStr([self voiceState], @"thread_id") isEqualToString:selectedThreadID ?: @"-"]) [self cancelVoice];
    [self leaveWork];
    [usageClock follow:nil];
    [(AssistantAppDelegate *)[NSApp delegate] controllerDidClose:self];
}

#include "AssistantStreams.inc"
#include "AssistantSidebar.inc"
#include "AssistantAgents.inc"
#include "AssistantUsage.inc"
#include "AssistantReview.inc"
#include "AssistantWorktrees.inc"

// The visible folder also owns Back and Forward over the conversation.
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (![privacyLabel isHidden] || [LMReview activeIn:window]) return nil;
    return [sidebar lumenNavigationTitle:direction at:point];
}
- (id)lumenNavigationIdentity { return [sidebar lumenNavigationIdentity]; }
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if ([self lumenNavigationTitle:direction at:point]) [sidebar lumenNavigate:direction at:point];
}

// --- LMTabSidebarDelegate ---

- (void)newTab:(id)sender {
    if ([LMReview activeIn:window]) return;
    [restoringThreadID release]; restoringThreadID = nil;
    [selectedThreadID release];
    selectedThreadID = nil;
    [tabsBeforeNew release];
    tabsBeforeNew = [[dictArr([AssistantBrokerClient shared]->state, @"threads") valueForKey:@"id"] copy];
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObject:@"new_thread" forKey:@"op"];
    NSString *group = [sidebar openGroup];
    if (group && ![group hasPrefix:@"project:"]) [request setObject:group forKey:@"group"];
    [[AssistantBrokerClient shared] sendOp:request];
}

- (void)selectTabID:(NSInteger)key {
    if ([LMReview activeIn:window]) return;
    NSArray *threads = dictArr([AssistantBrokerClient shared]->state, @"threads");
    for (NSDictionary *t in threads) {
        if (dictInt(t, @"numeric_id") == key) {
            NSString *tid = dictStr(t, @"id");
            [restoringThreadID release]; restoringThreadID = nil;
            if (dictBool(t, @"archived")) {
                restoringThreadID = [tid copy];
                [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                    @"set_archived", @"op", tid, @"thread_id", [NSNumber numberWithBool:NO], @"archived", nil]];
                return;
            }
            [selectedThreadID release];
            selectedThreadID = [tid copy];
            [tabsBeforeNew release]; tabsBeforeNew = nil;
            stickToBottom = YES;
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"select_thread", @"op", tid, @"thread_id", nil]];
            [self applyBrokerState:[AssistantBrokerClient shared]->state];
            return;
        }
    }
}

- (BOOL)isArchivedTabID:(NSInteger)key {
    return dictBool([tabsByNumber objectForKey:[NSNumber numberWithInteger:key]], @"archived");
}

- (BOOL)canArchiveTabID:(NSInteger)key {
    NSDictionary *t = [tabsByNumber objectForKey:[NSNumber numberWithInteger:key]];
    return t && !dictBool(t, @"archived") && !dictBool(t, @"busy") && !dictBool(t, @"running")
        && !dictSub(t, @"pending_approval") && !dictSub(t, @"pending_question")
        && !([self voiceIsActive] && [dictStr([self voiceState], @"thread_id") isEqual:dictStr(t, @"id")]);
}

- (void)closeTabID:(NSInteger)key {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden] || ![self canArchiveTabID:key]) return;
    NSDictionary *t = [tabsByNumber objectForKey:[NSNumber numberWithInteger:key]];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"set_archived", @"op", dictStr(t, @"id"), @"thread_id", [NSNumber numberWithBool:YES], @"archived", nil]];
}

- (void)archiveThread:(id)sender {
    [self closeTabID:dictInt([self currentThread], @"numeric_id")];
}

- (void)deleteThread:(id)sender {
    NSDictionary *t = [self currentThread];
    if ([LMReview activeIn:window] || ![privacyLabel isHidden] || ![self canArchiveTabID:dictInt(t, @"numeric_id")]) return;
    [deletingThreadID release]; deletingThreadID = [dictStr(t, @"id") copy];
    [LMReview presentIn:window header:[self headerInset] title:@"Delete this conversation?"
        explanation:@"This permanently removes the messages, draft, staged attachments and checkpoints. Archive the conversation instead to keep them."
        confirm:@"Delete" target:self action:@selector(finishDeleteThread:)];
}

- (void)finishDeleteThread:(LMReview *)sheet {
    NSDictionary *t = [self currentThread];
    if ([sheet confirmed] && [privacyLabel isHidden] && [deletingThreadID isEqual:dictStr(t, @"id")]
        && [self canArchiveTabID:dictInt(t, @"numeric_id")])
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"close_thread", @"op", deletingThreadID, @"thread_id", [NSNumber numberWithBool:YES], @"idle_only", nil]];
    [deletingThreadID release]; deletingThreadID = nil;
}

- (void)tabSidebarPreferencesChanged:(LMTabSidebar *)sb {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:[sb preferredWidth] forKey:@"ThreadSidebarWidth"];
    [defaults setBool:![sb isPinned] forKey:@"ThreadSidebarCollapsed"];
}

- (void)toggleSidebar:(id)sender {
    if (![privacyLabel isHidden] || LMWindowHasActiveSheet(window)) return;
    [sidebar togglePin:sender];
}

- (void)resetSidebar:(id)sender {
    if (![privacyLabel isHidden] || LMWindowHasActiveSheet(window)) return;
    [sidebar restoreWidth:LMLayoutNavigationInitial pinned:YES];
    [self tabSidebarPreferencesChanged:sidebar];
    [self tabSidebarLayoutChanged:sidebar];
}

- (void)tabSidebarLayoutChanged:(LMTabSidebar *)sb {
    CGFloat oldWidth = NSWidth([pageView frame]);
    [self layoutInterface];
    if (oldWidth != NSWidth([pageView frame]) && [AssistantBrokerClient shared]->state)
        [self rebuildFeedFromThread:[self currentThread]];
}

// --- Attachments ---

- (void)sendThreadOp:(NSString *)op value:(id)value forKey:(NSString *)key {
    NSString *tid = dictStr([self currentThread], @"id");
    if (![tid length]) return;
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:op, @"op", tid, @"thread_id", nil];
    if (value) [msg setObject:value forKey:key];
    [[AssistantBrokerClient shared] sendOp:msg];
}

// Folders widen the thread's scope. Files are copied privately and wait for Send.
- (BOOL)acceptDroppedPaths:(NSArray *)paths {
    if ([LMReview activeIn:window]) return NO;
    NSMutableArray *folders = [NSMutableArray array], *files = [NSMutableArray array];
    for (id path in paths) {
        if ([path isKindOfClass:[NSString class]]) [(assistantIsDirectory(path) ? folders : files) addObject:path];
    }
    if ([folders count]) [self acceptDroppedFolders:folders];
    if ([files count]) [self sendThreadOp:@"attach_files" value:files forKey:@"paths"];
    return [folders count] || [files count];
}

- (void)composerPasteImage {
    if (![LMReview activeIn:window]) [self sendThreadOp:@"paste_image" value:nil forKey:nil];
}

- (void)pasteImage:(id)sender {
    [window makeFirstResponder:composerText];
    [self composerPasteImage];
}

- (void)showAttachMenu:(id)sender {
    if ([LMReview activeIn:window]) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Attach"] autorelease];
    [[menu addItemWithTitle:@"Attach File…" action:@selector(attachFileDialog:) keyEquivalent:@"o"] setTarget:self];
    // On This Device reads folders with Safe Mode tools. A connected service never gets them.
    NSDictionary *prov = [self providerForID:dictStr([self currentThread], @"provider")];
    if (![dictStr(prov, @"protocol") isEqual:@"inference"] || (assistantIsLocal([self currentThread]) && !dictBool([self currentThread], @"local_pictures_only")))
        [[menu addItemWithTitle:@"Attach Folder…" action:@selector(attachFolderDialog:) keyEquivalent:@"O"] setTarget:self];
    [[menu addItemWithTitle:@"Paste Image" action:@selector(pasteImage:) keyEquivalent:@""] setTarget:self];
    [attachBtn showMenu:menu];
}

- (void)attachFileDialog:(id)sender {
    if ([LMReview activeIn:window]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Attach Files to Message"];
    [panel setPrompt:@"Attach"];
    [panel setDirectory:NSHomeDirectory()];
    [panel setCanChooseDirectories:NO];
    [panel setCanChooseFiles:YES];
    [panel setAllowsMultipleSelection:YES];
    [panel setAllowedFileTypes:assistantAttachmentTypes()];
    if ([panel runModal] == NSOKButton) {
        [self acceptDroppedPaths:[[panel URLs] valueForKey:@"path"]];
        [window makeFirstResponder:composerText];
    }
}

- (BOOL)acceptDroppedFolders:(NSArray *)paths {
    NSDictionary *t = [self currentThread];
    NSString *tid = dictStr(t, @"id");
    if (![paths count]) return NO;
    for (NSString *p in paths) {
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"attach_folder", @"op",
            tid, @"thread_id",
            p, @"path", nil]];
    }
    return YES;
}

- (void)attachFolderDialog:(id)sender {
    if ([LMReview activeIn:window]) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Attach Folder to Assistant Thread"];
    [panel setPrompt:@"Attach Folder"];
    [panel setDirectory:NSHomeDirectory()];
    [panel setAllowedFileTypes:nil]; // the panel is shared with Attach File
    [panel setCanChooseDirectories:YES];
    [panel setCanChooseFiles:NO];
    [panel setAllowsMultipleSelection:YES];
    if ([panel runModal] == NSOKButton) {
        NSMutableArray *paths = [NSMutableArray array];
        for (NSURL *url in [panel URLs]) {
            if ([url isFileURL] && [[url path] length]) {
                [paths addObject:[url path]];
            }
        }
        [self acceptDroppedFolders:paths];
    }
}

- (void)inspectFolder:(id)sender {
    NSString *path = [sender representedObject];
    NSDictionary *thread = [self currentThread];
    if (![dictArr(thread, @"attached_folders") containsObject:path] || ![privacyLabel isHidden]) return;
    static NSInteger serial;
    copyBranchAfterInspection = NO;
    gitRequest = ++serial;
    [gitPath release]; gitPath = [path copy];
    [self setNotice:@"Checking Git on this computer…"];
    [self layoutInterface];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"git_status", @"op", dictStr(thread, @"id"), @"thread_id", path, @"path",
        [NSNumber numberWithInteger:gitRequest], @"request", nil]];
}

- (void)showGit:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSArray *folders = dictArr([self currentThread], @"attached_folders");
    if (![folders count]) { [self setNotice:@"Attach a Git project folder first."]; [self layoutInterface]; return; }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Git & Worktrees"] autorelease];
    for (NSString *path in folders) {
        NSMenuItem *item = [menu addItemWithTitle:path action:@selector(inspectFolder:) keyEquivalent:@""];
        [item setRepresentedObject:path];
        [item setTarget:self];
    }
    if ([folders count] == 1) [self inspectFolder:[menu itemAtIndex:0]];
    else [([gitButton isHidden] ? attachBtn : gitButton) showMenu:menu];
}

- (void)gitDismissed:(LMReview *)sheet {
    gitSheet = nil;
    if ([sheet choseAlternative] && [privacyLabel isHidden]) {
        if (ciOffer) {
            NSMutableDictionary *request = [NSMutableDictionary dictionaryWithDictionary:ciOffer];
            [request setObject:@"watch_ci" forKey:@"op"];
            [request setObject:dictStr([self currentThread], @"id") forKey:@"thread_id"];
            [[AssistantBrokerClient shared] sendOp:request];
        } else [self showWorktreeChoices:gitPath];
        return;
    }
    if ([sheet confirmed] && [privacyLabel isHidden] &&
        [dictArr([self currentThread], @"attached_folders") containsObject:gitPath])
        [self sendThreadOp:@"open_worktrees" value:gitPath forKey:@"path"];
}

- (void)showGitReply:(NSDictionary *)reply {
    if (!gitRequest || gitRequest != dictInt(reply, @"request")) return;
    gitRequest = 0;
    NSDictionary *thread = [self currentThread];
    if (![privacyLabel isHidden] || ![dictStr(thread, @"id") isEqual:dictStr(reply, @"thread_id")]
        || ![gitPath isEqual:dictStr(reply, @"path")] || ![dictArr(thread, @"attached_folders") containsObject:gitPath]) return;
    BOOL copyBranch = copyBranchAfterInspection;
    copyBranchAfterInspection = NO;
    [self setNotice:dictBool(reply, @"ok") ? nil : dictStr(reply, @"error")];
    [self layoutInterface];
    if ([LMReview activeIn:window] || !dictBool(reply, @"ok")) return;
    NSString *branch = dictBool(reply, @"detached")
        ? [@"Detached at " stringByAppendingString:dictStr(reply, @"head")] : dictStr(reply, @"branch");
    if (copyBranch) {
        NSString *name = dictBool(reply, @"detached") ? dictStr(reply, @"head") : branch;
        LMCopyPlainText(name, gitButton, NSZeroRect);
        [self setNotice:@"Git reference copied."]; [self layoutInterface]; return;
    }
    NSMutableString *details = [NSMutableString stringWithFormat:@"%@   ·   %@", displayFolderLabel(gitPath), branch];
    NSDictionary *upstream = dictSub(reply, @"upstream");
    if (upstream) [details appendFormat:@"\n%ld ahead  ·  %ld behind the last fetched upstream",
        (long)dictInt(upstream, @"ahead"), (long)dictInt(upstream, @"behind")];
    NSDictionary *counts = dictSub(reply, @"changed");
    [details appendFormat:@"\n%ld staged  ·  %ld unstaged  ·  %ld untracked",
        (long)dictInt(counts, @"staged"), (long)dictInt(counts, @"modified"), (long)dictInt(counts, @"untracked")];
    if (dictInt(counts, @"conflicts"))
        [details appendFormat:@"\nFiles with conflicts: %ld", (long)dictInt(counts, @"conflicts")];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *tree in dictArr(reply, @"worktrees")) {
        NSString *name = dictStr(tree, @"branch");
        [rows addObject:[NSString stringWithFormat:@"%@%@%@", [name length] ? name : @"Detached HEAD",
            dictBool(tree, @"current") ? @"  ·  This folder" : @"", dictBool(tree, @"locked") ? @"  ·  Locked" : @""]];
    }
    gitSheet = [LMReview presentIn:window header:[self headerInset] title:@"Git & Worktrees"
        explanation:details confirm:@"Manage in Terminal" target:self action:@selector(gitDismissed:)];
    [gitSheet setConstructive:YES];
    [gitSheet setDismissTitle:@"Done"];
    [ciOffer release]; ciOffer = [dictSub(reply, @"ci_offer") copy];
    if (ciOffer) {
        [rows addObject:[NSString stringWithFormat:@"\nWatch CI asks GitHub for up to ten runs every two minutes for one hour or until complete. Only committed work is covered.\n%@\n%@",
            dictStr(ciOffer, @"repo"), dictStr(ciOffer, @"commit")]];
        [gitSheet offerAlternative:@"Watch CI"];
    } else [gitSheet offerAlternative:@"New Thread in Worktree…"];
    [gitSheet setDocument:[rows componentsJoinedByString:@"\n"]];
}

- (void)removeAttachedFolder:(LMBarButton *)sender {
    NSString *folderPath = [sender command];
    NSDictionary *t = [self currentThread];
    if (![folderPath length] || !t) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"remove_folder", @"op",
        dictStr(t, @"id"), @"thread_id",
        folderPath, @"path", nil]];
}

- (NSDictionary *)attachmentForButton:(AssistantPayloadButton *)button thread:(NSDictionary *)thread {
    if (![dictStr(button->payload, @"thread_id") isEqualToString:dictStr(thread, @"id")]) return nil;
    NSArray *attachments = dictArr(thread, @"attachments");
    NSString *aid = dictStr(button->payload, @"attachment_id");
    if ([aid length]) {
        for (NSDictionary *item in attachments)
            if ([aid isEqualToString:dictStr(item, @"id")]) return item;
        return nil;
    }
    NSInteger index = [button tag];
    return index >= 0 && (NSUInteger)index < [attachments count] ? [attachments objectAtIndex:(NSUInteger)index] : nil;
}

- (void)removeContextAttachment:(AssistantPayloadButton *)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSDictionary *t = [self currentThread];
    NSDictionary *attachment = [self attachmentForButton:sender thread:t];
    if (!attachment) return;
    [self removeReference:dictStr(attachment, @"mention_ref")];
    if (assistantIsLocal(t) && [window firstResponder] == sender) [window makeFirstResponder:composerText];
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"removeAttachment", @"op",
        dictStr(t, @"id"), @"thread_id",
        [NSNumber numberWithInteger:[sender tag]], @"index", nil];
    NSString *aid = dictStr(attachment, @"id");
    if ([aid length]) [op setObject:aid forKey:@"attachment_id"];
    [[AssistantBrokerClient shared] sendOp:op];
}

- (void)previewContextAttachment:(AssistantPayloadButton *)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSDictionary *thread = [self currentThread];
    NSDictionary *item = [self attachmentForButton:sender thread:thread];
    if (!assistantIsLocal(thread) || !item) return;

    BOOL image = [dictStr(item, @"kind") isEqualToString:@"image"];
    BOOL vision = dictBool(thread, @"local_vision");
    BOOL canUseOCR = image && [dictStr(item, @"id") length] && [dictStr(item, @"preview_text") length];
    NSString *model = dictStr(thread, @"model_label");
    if (![model length]) model = dictStr(thread, @"model");
    NSString *destination = [model length] ? [NSString stringWithFormat:@"On This Device · %@", model] : @"On This Device";
    NSString *scope = image ? (vision ? (dictBool(thread, @"local_pictures_only") ? @"Vision input. You can send one image per message."
            : @"Vision input. You can send one image per message. A message with an image uses no tools or folders.")
        : @"Only recognized text and codes go to this model. Choose a model that supports pictures to send the picture itself.") : @"Text input.";
    if (canUseOCR)
        scope = [scope stringByAppendingString:@" Use Recognized Text keeps only the OCR text."];
    NSString *title = dictStr(item, @"title");
    AssistantAttachmentReview *review = [AssistantAttachmentReview presentIn:window
        header:[self headerInset] title:[title length] ? title : @"Attachment preview"
        explanation:[NSString stringWithFormat:@"%@\n%@", destination, scope]
        confirm:canUseOCR ? @"Use Recognized Text" : nil target:self action:@selector(attachmentReviewFinished:)];
    if (canUseOCR) [review setConstructive:YES];
    [review showAttachment:item inThread:thread];
}

- (void)attachmentReviewFinished:(AssistantAttachmentReview *)review {
    NSDictionary *thread = [self currentThread];
    if (![review confirmed] || ![privacyLabel isHidden] || ![review matchesThread:thread]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"use_ocr", @"op", dictStr(thread, @"id"), @"thread_id",
        dictStr(review->attachment, @"id"), @"attachment_id", nil]];
}

// --- Full Access ("YOLO") Safety Review & Mode Toggle ---

- (void)requestEnableFullAccess:(id)sender {
    if ([LMReview activeIn:window]) return;
    if ([dictStr([self providerForID:dictStr([self currentThread], @"provider")], @"protocol") isEqual:@"inference"]) {
        [self setNotice:@"This model cannot use Full Access."];
        return;
    }
    // Consent that one click on Full Access · Lock takes back, so it is not red.
    [[LMReview presentIn:window
                 header:[self headerInset]
                  title:@"Enable Full Access for this thread?"
            explanation:@"Unsupervised Mode grants this agent full read and write access to your Home folder (~/) and allows terminal commands and actions in your apps (including sending mail and moving files) without confirmation prompts."
                confirm:@"Enable Full Access"
                 target:self
                 action:@selector(fullAccessReviewFinished:)] setConstructive:YES];
}

- (void)fullAccessReviewFinished:(LMReview *)sheet {
    if (![sheet confirmed]) return;
    NSDictionary *t = [self currentThread];
    if (!t) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"set_mode", @"op",
        dictStr(t, @"id"), @"thread_id",
        @"full_access", @"mode", nil]];
}

- (void)toggleSafetyMode:(id)sender {
    if ([LMReview activeIn:window]) return;
    NSDictionary *t = [self currentThread];
    if (!t) return;
    if ([dictStr(t, @"mode") isEqualToString:@"full_access"]) {
        // 1-click instant lock back to Safe Mode
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"set_mode", @"op",
            dictStr(t, @"id"), @"thread_id",
            @"safe", @"mode", nil]];
    } else {
        [self requestEnableFullAccess:sender];
    }
}

// Connected services, and On This Device before it has a model, only need the Models page.
- (BOOL)chipManagesModels:(NSDictionary *)prov {
    if (dictBool([self currentThread], @"local_pictures_only")) return YES;
    return [dictStr(prov, @"protocol") isEqual:@"inference"] &&
        !([dictStr(prov, @"id") isEqual:@"local"] && [dictStr(prov, @"authState") isEqual:@"signed_in"]);
}

- (void)enableMCP:(id)sender {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"enable_mcp" forKey:@"op"]];
}

- (void)manageModels:(id)sender {
    (void)sender;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"open_settings", @"op", @"models", @"tab", nil]];
}

- (void)mcpChipClicked:(id)sender {
    NSDictionary *prov = [self providerForID:dictStr([self currentThread], @"provider")];
    if ([self chipManagesModels:prov]) {
        [self manageModels:sender];
    } else if (dictBool([AssistantBrokerClient shared]->state, @"mcp_enabled")) {
        [(AssistantAppDelegate *)[NSApp delegate] openSettingsActions:sender];
    } else if ([dictStr(prov, @"id") isEqual:@"local"]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"On This Device"] autorelease];
        [[menu addItemWithTitle:@"Work with Open Apps & Windows" action:@selector(enableMCP:) keyEquivalent:@""] setTarget:self];
        [[menu addItemWithTitle:@"Manage Models…" action:@selector(manageModels:) keyEquivalent:@""] setTarget:self];
        [mcpStatusBtn showMenu:menu];
    } else {
        [self enableMCP:sender];
    }
}

// --- Provider, Composer, Approvals & Copy Actions ---

- (void)providerSelectionChanged:(id)sender {
    if (syncingUI || ![providerChoice isEnabled]) return;
    NSInteger idx = [providerChoice indexOfSelectedItem];
    if (idx < 0 || idx >= (NSInteger)[providerIDs count]) return;
    NSString *pid = [providerIDs objectAtIndex:(NSUInteger)idx];
    NSDictionary *t = [self currentThread];
    if (!t) return;
    if ([dictStr([self providerForID:pid], @"authState") isEqualToString:@"unavailable"]) {
        // It has no model to answer with. Set one up, and leave the conversation with the agent it has.
        NSUInteger current = [providerIDs indexOfObject:dictStr(t, @"provider")];
        if (current != NSNotFound) [providerChoice selectItemAtIndex:(NSInteger)current];
        [self manageModels:sender];
        return;
    }
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"set_provider", @"op",
        dictStr(t, @"id"), @"thread_id",
        pid, @"provider", nil]];
}

- (void)modelSelectionChanged:(id)sender {
    if (syncingUI || ![modelChoice isEnabled]) return;
    NSInteger idx = [modelChoice indexOfSelectedItem];
    if (idx < 0 || idx >= (NSInteger)[modelIDs count]) return;
    NSString *mid = [modelIDs objectAtIndex:(NSUInteger)idx];
    if (![mid length]) return;
    NSDictionary *t = [self currentThread];
    if (!t) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"set_model", @"op",
        dictStr(t, @"id"), @"thread_id",
        mid, @"model", nil]];
}

- (void)effortSelectionChanged:(id)sender {
    if (syncingUI || ![effortChoice isEnabled]) return;
    NSInteger idx = [effortChoice indexOfSelectedItem];
    if (idx < 0 || idx >= (NSInteger)[effortIDs count]) return;
    NSString *eff = [effortIDs objectAtIndex:(NSUInteger)idx];
    NSDictionary *t = [self currentThread];
    if (!t) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"set_effort", @"op",
        dictStr(t, @"id"), @"thread_id",
        eff, @"effort", nil]];
}

- (void)composerTextDidChange:(NSString *)text {
    if (syncingUI) return;
    NSDictionary *t = [self currentThread];
    if (!t) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"save_draft", @"op",
        dictStr(t, @"id"), @"thread_id",
        text ?: @"", @"text", nil]];
    [self updateSendButtonForThread:t];
    NSString *notice = [self voiceNotice] ?: assistantLocalImageNotice(t);
    if (![(notice ?: @"") isEqualToString:noticeText ?: @""]) {
        [self setNotice:notice];
        [self layoutInterface];
    }
    [self updateSuggestions];
}

- (void)setNotice:(NSString *)text {
    if ([text length] ? [text isEqualToString:noticeText ?: @""] : ![noticeText length]) return;
    [noticeText release];
    noticeText = [text copy];
    [noticeLabel setStringValue:text ?: @""];
    if ([text length])
        NSAccessibilityPostNotificationWithUserInfo(noticeLabel, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}

// --- Playbook and context suggestions ---

// `/slug` or `/slug topic`. Paths such as /home/me never match, because a slug has no slash.
- (NSString *)playbookQueryHasTopic:(BOOL *)hasTopic {
    NSString *text = [composerText string];
    if (![text hasPrefix:@"/"]) return nil;
    NSRange space = [text rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    *hasTopic = space.location != NSNotFound;
    return *hasTopic ? [text substringWithRange:NSMakeRange(1, space.location - 1)] : [text substringFromIndex:1];
}

- (NSArray *)matchingPlaybooks {
    BOOL hasTopic = NO;
    NSString *query = [self playbookQueryHasTopic:&hasTopic];
    NSMutableArray *leading = [NSMutableArray array], *inner = [NSMutableArray array];
    if (!query) return leading;
    NSString *part = [@"-" stringByAppendingString:query];
    for (NSDictionary *pb in dictArr([AssistantBrokerClient shared]->state, @"playbooks")) {
        NSString *slug = dictStr(pb, @"slug");
        if (hasTopic ? [slug isEqualToString:query] : (![query length] || [slug hasPrefix:query])) [leading addObject:pb];
        else if (!hasTopic && [slug rangeOfString:part].location != NSNotFound) [inner addObject:pb];
    }
    [leading addObjectsFromArray:inner];
    return leading;
}

// The `@word` holding the insertion point. A name that is already attached is not a search.
- (NSRange)mentionToken {
    NSRange none = NSMakeRange(NSNotFound, 0), sel = [composerText selectedRange];
    NSString *text = [composerText string];
    if (sel.length || sel.location > [text length]) return none;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger from = sel.location, to = sel.location;
    while (from > 0 && ![space characterIsMember:[text characterAtIndex:from - 1]]) from--;
    while (to < [text length] && ![space characterIsMember:[text characterAtIndex:to]]) to++;
    if (from == sel.location || [text characterAtIndex:from] != '@') return none;
    NSString *rest = [text substringFromIndex:from + 1];
    for (NSDictionary *att in dictArr([self currentThread], @"attachments")) {
        NSString *ref = dictStr(att, @"mention_ref");
        if ([ref length] && [rest hasPrefix:ref]) return none;
    }
    return NSMakeRange(from, to - from);
}

- (void)forgetMention {
    mentionStart = NSNotFound;
    mentionWaiting = NO;
    mentionKey = 0;
    [mentionQuery release];
    mentionQuery = nil;
    [mentionItems release];
    mentionItems = nil;
}

// The broker lists context. It reads local indexes only, and nothing is sent to an agent.
- (void)updateMention:(NSRange)token {
    if (token.location != mentionStart) {
        [self forgetMention];
        mentionStart = token.location;
        mentionDismissed = NO;
    }
    if (mentionDismissed) return;
    NSString *query = [[composerText string] substringWithRange:NSMakeRange(token.location + 1, token.length - 1)];
    if ([query isEqualToString:mentionQuery ?: @"@"]) return;
    [mentionQuery release];
    mentionQuery = [query copy];
    static NSInteger requests = 0;
    mentionRequest = ++requests;
    mentionWaiting = YES;
    mentionTime = [NSDate timeIntervalSinceReferenceDate];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"query_mentions", @"op", query, @"query", [NSNumber numberWithInteger:mentionRequest], @"request", nil]];
}

// A broker that restarted never answers, so a wait ends on its own.
- (BOOL)awaitingMention {
    return mentionWaiting && [NSDate timeIntervalSinceReferenceDate] - mentionTime < 2.0;
}

- (void)updateSuggestions {
    if (![[composerText string] hasPrefix:@"/"]) playbooksDismissed = NO;
    NSRange token = [self mentionToken];
    NSArray *matches = [NSArray array];
    BOOL mention = token.location != NSNotFound;
    if (mention) {
        [self updateMention:token];
        if (mentionItems) matches = mentionItems;
    } else {
        [self forgetMention];
        if (!playbooksDismissed) {
            NSMutableArray *rows = [NSMutableArray array];
            for (NSDictionary *pb in [self matchingPlaybooks]) {
                NSString *name = [@"/" stringByAppendingString:dictStr(pb, @"slug")], *about = dictStr(pb, @"description");
                [rows addObject:assistantSuggestion(dictStr(pb, @"slug"), name, about,
                    [NSString stringWithFormat:@"%@, %@, %@", name, dictStr(pb, @"title"), about])];
            }
            matches = rows;
        }
    }
    if (![matches count] && [suggestionBox isHidden]) return;
    [suggestionList showItems:matches label:mention ? @"Context" : @"Playbooks"];
    [self layoutSuggestions];
    [pageView setNeedsDisplay:YES];
}

- (void)composerSelectionDidChange:(NSNotification *)note {
    if (!syncingUI) [self updateSuggestions];
}

- (void)layoutSuggestions {
    if (!suggestionList) return;  // The header lays the page out before the composer exists.
    NSUInteger count = [suggestionList->items count];
    [suggestionBox setHidden:!count];
    if (!count) return;
    NSRect feed = [feedScroll frame];
    CGFloat w = MIN(560.0, NSWidth(feed) - 24.0);
    NSUInteger fits = (NSUInteger)MAX(1.0, floor((NSHeight(feed) - 24.0) / LMSizeRow));
    CGFloat h = MIN(MIN(count, 8u), fits) * (CGFloat)LMSizeRow;
    [suggestionBox setFrame:NSMakeRect(12.0, NSMaxY(feed) - h - 14.0, w, h + 8.0)];
    [suggestionScroll setFrame:NSMakeRect(1.0, 4.0, w - 2.0, h)];
    [suggestionList setFrame:NSMakeRect(0, 0, [suggestionScroll contentSize].width, count * (CGFloat)LMSizeRow)];
    [pageView setNeedsDisplay:YES];
}

- (BOOL)dismissSuggestions {
    if ([suggestionBox isHidden] && !mentionWaiting) return NO;
    if (mentionStart != NSNotFound) {
        NSUInteger start = mentionStart;
        [self forgetMention];
        mentionStart = start;  // stays closed until another word starts
        mentionDismissed = YES;
    } else {
        playbooksDismissed = YES;
    }
    [self updateSuggestions];
    return YES;
}

- (BOOL)composerHandlesKey:(unichar)key {
    BOOL pick = key == '\r' || key == '\n' || key == NSEnterCharacter || key == '\t';
    if (pick && [self awaitingMention]) {
        mentionKey = key == '\t' ? key : '\r';  // act on the list for what was typed, not the one before it
        return YES;
    }
    if ([suggestionBox isHidden]) return NO;
    if (key == NSUpArrowFunctionKey) [suggestionList moveBy:-1];
    else if (key == NSDownArrowFunctionKey) [suggestionList moveBy:1];
    else if (pick) [self pickSuggestion:[suggestionList selectedItem]];
    else return NO;
    return YES;
}

- (void)pickSuggestion:(NSDictionary *)item {
    if (!item) return;
    if ([dictStr(item, @"reference") length]) [self pickMention:item];
    else [self pickPlaybook:dictStr(item, @"key")];
}

// The broker expands the template and returns it as the draft. Nothing is sent.
- (void)pickPlaybook:(NSString *)slug {
    NSString *text = [composerText string];
    NSRange space = [text rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *topic = space.location == NSNotFound ? @"" : [text substringFromIndex:space.location];
    [self sendThreadOp:@"expand_playbook" value:[NSString stringWithFormat:@"/%@%@", slug, topic] forKey:@"text"];
    [self dismissSuggestions];
    [window makeFirstResponder:composerText];
}

- (void)replaceComposerRange:(NSRange)range with:(NSString *)text cursor:(NSUInteger)cursor {
    if (![composerText shouldChangeTextInRange:range replacementString:text]) return;
    [composerText replaceCharactersInRange:range withString:text];
    [composerText setSelectedRange:NSMakeRange(MIN(cursor, [[composerText string] length]), 0)];
    [composerText didChangeText];
}

// Writes `@Name` in place of the typed word, then asks the broker for a private copy. Nothing is sent.
- (void)pickMention:(NSDictionary *)item {
    NSRange token = [self mentionToken];
    if (token.location == NSNotFound) return;
    [[item retain] autorelease];  // replacing the word clears the list that owns it
    NSString *text = [composerText string], *ref = dictStr(item, @"reference");
    BOOL spaced = NSMaxRange(token) < [text length];
    [self replaceComposerRange:token with:[NSString stringWithFormat:@"@%@%@", ref, spaced ? @"" : @" "]
                        cursor:token.location + [ref length] + 2];
    static NSInteger picks = 0;
    pickRequest = ++picks;
    pickTime = [NSDate timeIntervalSinceReferenceDate];
    [pickReference release];
    pickReference = [ref copy];
    [pickThreadID release];
    pickThreadID = [dictStr([self currentThread], @"id") copy];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"pick_mention", @"op", pickThreadID, @"thread_id", dictStr(item, @"key"), @"mention_id",
        [NSNumber numberWithInteger:pickRequest], @"request", nil]];
    [window makeFirstResponder:composerText];
}

// Takes `@Name` back out of the prompt when its attachment is gone.
- (void)removeReference:(NSString *)ref {
    if (![ref length]) return;
    NSString *text = [composerText string], *mark = [@"@" stringByAppendingString:ref];
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSRange hit = [text rangeOfString:mark];
    while (hit.location != NSNotFound) {
        NSUInteger end = NSMaxRange(hit);
        BOOL opens = hit.location == 0 || [space characterIsMember:[text characterAtIndex:hit.location - 1]];
        BOOL closes = end == [text length] || ![[NSCharacterSet alphanumericCharacterSet] characterIsMember:[text characterAtIndex:end]];
        if (opens && closes) break;
        hit = [text rangeOfString:mark options:0 range:NSMakeRange(end, [text length] - end)];
    }
    if (hit.location == NSNotFound) return;
    if (NSMaxRange(hit) < [text length] && [text characterAtIndex:NSMaxRange(hit)] == ' ') hit.length++;
    NSUInteger cursor = [composerText selectedRange].location;
    if (cursor >= NSMaxRange(hit)) cursor -= hit.length;
    else if (cursor > hit.location) cursor = hit.location;
    syncingUI = YES;
    [self replaceComposerRange:hit with:@"" cursor:cursor];
    syncingUI = NO;
    NSDictionary *t = [self currentThread];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"save_draft", @"op", dictStr(t, @"id"), @"thread_id", [composerText string] ?: @"", @"text",
        [NSNumber numberWithBool:YES], @"keep_notice", nil]];
    [self updateSendButtonForThread:t];
    [self updateSuggestions];
}

- (void)brokerDidReply:(NSDictionary *)reply {
    NSString *operation = dictStr(reply, @"op");
    if ([operation isEqual:@"archive_matches"]) {
        if (archiveSearchRequest && dictInt(reply, @"request") == archiveSearchRequest && [sidebar isSearching] && [privacyLabel isHidden]) {
            [archiveHits release]; archiveHits = [[NSSet alloc] initWithArray:dictArr(reply, @"ids")];
            [self applyBrokerState:[AssistantBrokerClient shared]->state];
        }
        return;
    }
    if ([operation isEqual:@"schedule_review"]) { [self scheduleReviewReply:reply]; return; }
    if ([operation isEqual:@"team_result"]) { [self teamReply:reply]; return; }
    if ([operation isEqual:@"worktree_choices"]) { [self worktreeChoicesReply:reply]; return; }
    if ([operation isEqual:@"worktree_review"]) { [self worktreeReviewReply:reply]; return; }
    if ([operation isEqual:@"worktree_action_review"]) { [self worktreeActionReviewReply:reply]; return; }
    if ([operation isEqual:@"worktree_action_applied"]) { [self worktreeActionAppliedReply:reply]; return; }
    if ([operation isEqual:@"worktree_created"]) { [self worktreeCreatedReply:reply]; return; }
    if ([dictStr(reply, @"op") isEqual:@"git_status"]) { [self showGitReply:reply]; return; }
    if ([self checkpointReply:reply] || [self stepDetailReply:reply] || [feedDoc->reading reply:reply]) return;
    NSInteger request = dictInt(reply, @"request");
    if ([dictStr(reply, @"op") isEqualToString:@"mentions"]) {
        if (!mentionWaiting || request != mentionRequest) return;
        NSMutableArray *rows = [NSMutableArray array];
        for (NSDictionary *it in dictArr(reply, @"items")) {
            NSString *name = dictStr(it, @"title"), *detail = dictStr(it, @"detail");
            NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:assistantSuggestion(
                dictStr(it, @"id"), name, detail, [NSString stringWithFormat:@"%@, %@", name, detail])];
            [row setObject:dictStr(it, @"reference") forKey:@"reference"];
            [row setObject:dictStr(it, @"kind") forKey:@"kind"];
            [rows addObject:row];
        }
        unichar key = mentionKey;
        mentionKey = 0;
        mentionWaiting = NO;
        [mentionItems release];
        mentionItems = [rows copy];
        // The best match for the new word leads, wherever the last selection was.
        [suggestionList->selectedKey release];
        suggestionList->selectedKey = nil;
        [self updateSuggestions];
        if (key == NSEnterCharacter) [self sendOrStop:nil];
        else if (key && [rows count]) [self pickSuggestion:[suggestionList selectedItem]];
        else if (key && key != '\t') [composerText insertText:@"\n"];
    } else if ([dictStr(reply, @"op") isEqualToString:@"mention_staged"] && request == pickRequest) {
        BOOL send = sendAfterPick && dictBool(reply, @"ok");
        BOOL here = [pickThreadID isEqualToString:dictStr([self currentThread], @"id")];
        pickRequest = 0;
        sendAfterPick = NO;
        if (!dictBool(reply, @"ok") && here) [self removeReference:pickReference];
        else if (send && here) [self sendOrStop:nil];
    }
}

// --- Voice input ---

- (NSDictionary *)voiceState {
    return dictSub([AssistantBrokerClient shared]->state, @"voice");
}

- (BOOL)voiceIsActive {
    NSString *phase = dictStr([self voiceState], @"state");
    return [phase isEqualToString:@"recording"] || [phase isEqualToString:@"transcribing"];
}

- (BOOL)transcribingForThread:(NSDictionary *)thread {
    NSDictionary *voice = [self voiceState];
    return [dictStr(voice, @"state") isEqualToString:@"transcribing"] &&
        [dictStr(voice, @"thread_id") isEqualToString:dictStr(thread, @"id")];
}

// Starts a recording, or finishes the one in progress. Only the broker opens the microphone.
- (void)dictatePrompt:(id)sender {
    if ([LMReview activeIn:window]) return;
    [window makeFirstResponder:composerText];
    [self sendThreadOp:@"voice_toggle" value:nil forKey:nil];
}

- (BOOL)cancelVoice {
    if (![self voiceIsActive]) return NO;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"voice_cancel" forKey:@"op"]];
    return YES;
}

- (NSString *)voiceNotice {
    NSDictionary *voice = [self voiceState];
    if (![self voiceIsActive] || ![dictStr(voice, @"thread_id") isEqualToString:dictStr([self currentThread], @"id")]) return nil;
    return [dictStr(voice, @"state") isEqualToString:@"recording"]
        ? @"Listening. Your speech stays on this computer. Press Stop to add it to the prompt, or Esc to cancel."
        : @"Turning audio into text on this computer… Press Esc to cancel.";
}

// The microphone is shared, so every window shows a recording and can stop it.
- (void)updateVoiceButton {
    NSDictionary *voice = [self voiceState];
    NSString *phase = dictStr(voice, @"state");
    BOOL recording = [phase isEqualToString:@"recording"], busy = [phase isEqualToString:@"transcribing"];
    NSString *label = busy ? @"Transcribing…" : @"Mic", *name = @"Dictate a prompt (Ctrl+Shift+D)";
    if (recording) {
        NSInteger sec = (NSInteger)MAX(0.0, [NSDate timeIntervalSinceReferenceDate]
            - ((AssistantAppDelegate *)[NSApp delegate])->voiceStarted);
        label = [NSString stringWithFormat:@"Stop %ld:%02ld", (long)(sec / 60), (long)(sec % 60)];
        name = @"Stop and add your speech to the prompt (Ctrl+Shift+D)";
    } else if (busy) {
        name = @"Turning speech into text";
    } else if (!dictBool(voice, @"available")) {
        name = [@"Voice input unavailable. " stringByAppendingString:dictStr(voice, @"hint")];
    }
    [voiceBtn setIcon:recording ? LMIconStop : -1];
    [voiceBtn setEnabled:recording || (!busy && dictBool(voice, @"available"))];
    [voiceBtn configure:name label:label selected:recording palette:LMPaletteCurrent()];
    [self layoutVoiceButton];
}

// Sits beside Send and grows toward the middle, so no other control moves.
- (void)layoutVoiceButton {
    CGFloat w = MAX(56.0, ceil([voiceBtn fittingSize].width / 8.0) * 8.0);
    NSRect frame = NSMakeRect(NSMinX([sendStopBtn frame]) - 8.0 - w, NSMinY([sendStopBtn frame]), w, 32.0);
    if (!NSEqualRects(frame, [voiceBtn frame])) {
        [voiceBtn setFrame:frame];
        [composerArea setNeedsDisplay:YES];
    }
}

// --- Branch & Export ---

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = [item action];
    if (sel_isEqual(action, @selector(zoomReadingIn:)))
        return [self canZoomReading] && feedDoc->readingZoom < LMZoomTextMax;
    if (sel_isEqual(action, @selector(zoomReadingOut:)))
        return [self canZoomReading] && feedDoc->readingZoom > LMZoomTextMin;
    if (sel_isEqual(action, @selector(resetReadingZoom:)))
        return [self canZoomReading] && feedDoc->readingZoom != 1;
    if (![privacyLabel isHidden]) return NO;
    NSDictionary *t = [self currentThread];
    if (sel_isEqual([item action], @selector(copyWorktreePath:)) || sel_isEqual([item action], @selector(copyWorktreeBranch:)))
        return [dictArr(t, @"attached_folders") containsObject:dictStr(t, @"cwd")];
    if (sel_isEqual([item action], @selector(mergeAssistantWorktree:)) ||
        sel_isEqual([item action], @selector(cleanupAssistantWorktree:)))
        return [dictStr(t, @"worktree_origin_thread_id") length] && !dictBool(t, @"busy");
    if (sel_isEqual([item action], @selector(startCodingTeam:))) return [dictArr(t, @"attached_folders") count] > 0;
    if (sel_isEqual([item action], @selector(newThreadInWorktree:)) || sel_isEqual([item action], @selector(showGit:))) return [dictArr(t, @"attached_folders") count] > 0;
    if (sel_isEqual([item action], @selector(archiveThread:)) || sel_isEqual([item action], @selector(deleteThread:)))
        return [self canArchiveTabID:dictInt(t, @"numeric_id")];
    if (sel_isEqual([item action], @selector(branchConversation:)))
        return [dictArr(t, @"messages") count] > 0 && !dictBool(t, @"running");
    if (sel_isEqual([item action], @selector(exportMarkdown:))) return [dictArr(t, @"messages") count] > 0;
    if (sel_isEqual([item action], @selector(dictatePrompt:)))
        return [voiceBtn isEnabled];
    return YES;
}

- (void)branchConversation:(id)sender {
    if (![LMReview activeIn:window]) [self sendThreadOp:@"branch_thread" value:nil forKey:nil];
}

- (void)branchFromReply:(LMBarButton *)sender {
    if ([LMReview activeIn:window]) return;
    [self sendThreadOp:@"branch_thread" value:[NSNumber numberWithInteger:[sender tag]] forKey:@"message_index"];
}

- (void)exportMarkdown:(id)sender {
    if (![LMReview activeIn:window]) [self sendThreadOp:@"export_thread" value:nil forKey:nil];
}

- (BOOL)canSubmitCustomQuestionAnswer:(NSDictionary *)t {
    if (!t || !dictBool(t, @"running")) return NO;
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    if (!pendingQ || !dictBool(pendingQ, @"allow_custom")) return NO;
    NSString *trimmed = [[composerText string] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [trimmed length] > 0;
}

- (void)submitCustomQuestionAnswerForThread:(NSDictionary *)t {
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    if (!t || !pendingQ) return;
    NSString *trimmed = [[composerText string] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return;
    syncingUI = YES;
    [composerText setString:@""];
    syncingUI = NO;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"answer_question", @"op",
        dictStr(t, @"id"), @"thread_id",
        dictStr(pendingQ, @"id"), @"question_id",
        trimmed, @"custom_text", nil]];
    [self updateSendButtonForThread:t];
}

- (void)composerDidRequestSend {
    NSDictionary *t = [self currentThread];
    if (!t) return;
    if (dictBool(t, @"running")) {
        if ([self canSubmitCustomQuestionAnswer:t]) {
            [self submitCustomQuestionAnswerForThread:t];
        }
        return;
    }
    [self sendOrStop:nil];
}

- (void)sendOrStop:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSDictionary *t = [self currentThread];
    if (!t) return;
    NSString *tid = dictStr(t, @"id");
    if (dictBool(t, @"running")) {
        if ([self canSubmitCustomQuestionAnswer:t]) {
            [self submitCustomQuestionAnswerForThread:t];
            return;
        }
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"stop", @"op", tid, @"thread_id", nil]];
        return;
    }
    if ([self transcribingForThread:t] || assistantLocalImageNotice(t)) return;
    NSString *prompt = [[composerText string] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *atts = dictArr(t, @"attachments");
    if (![prompt length] && ![atts count]) return;
    // Wait for context that is still being listed or read, so it goes with the prompt.
    if ([self awaitingMention]) {
        mentionKey = NSEnterCharacter;
        return;
    }
    if (pickRequest && [NSDate timeIntervalSinceReferenceDate] - pickTime < 10.0) {
        sendAfterPick = YES;
        return;
    }
    // A name typed in full picks the selected row. When two files share the name, the list stays open for a choice.
    NSDictionary *chosen = mentionStart != NSNotFound && !mentionDismissed ? [suggestionList selectedItem] : nil;
    if (chosen && [dictStr(chosen, @"reference") caseInsensitiveCompare:mentionQuery ?: @""] == NSOrderedSame) {
        NSUInteger same = 0;
        for (NSDictionary *it in mentionItems)
            if ([dictStr(it, @"reference") isEqualToString:dictStr(chosen, @"reference")] &&
                [dictStr(it, @"kind") isEqualToString:dictStr(chosen, @"kind")]) same++;
        if (same == 1) {
            [self pickMention:chosen];
            sendAfterPick = YES;
        }
        return;
    }
    // A bare /playbook expands for review first. Provider CLIs would read it as their own command.
    BOOL hasTopic = NO;
    NSString *slug = [self playbookQueryHasTopic:&hasTopic];
    if ([slug length] && [[[self matchingPlaybooks] valueForKey:@"slug"] containsObject:slug]) {
        [self pickPlaybook:slug];
        return;
    }
    stickToBottom = YES;
    syncingUI = YES;
    [composerText setString:@""];
    syncingUI = NO;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"send", @"op",
        tid, @"thread_id",
        [NSArray arrayWithObjects:dictStr(t, @"provider"), dictStr(t, @"model"), nil], @"target",
        prompt ?: @"", @"text", nil]];
    [self updateSuggestions];
}

- (void)approvalButtonClicked:(LMBarButton *)sender {
    NSDictionary *t = [self currentThread];
    NSDictionary *pending = dictSub(t, @"pending_approval");
    if (!t || !pending) return;
    NSString *decision = [sender command];
    if (![decision length]) decision = @"deny";
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"approval", @"op",
        dictStr(t, @"id"), @"thread_id",
        dictStr(pending, @"id"), @"approval_id",
        decision, @"decision", nil]];
}

- (void)questionOptionClicked:(AssistantPayloadButton *)sender {
    NSDictionary *t = [self currentThread];
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    if (!t || !pendingQ || !sender) return;
    BOOL isCancel = dictBool(sender->payload, @"cancel");
    NSMutableDictionary *op = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"answer_question", @"op",
        dictStr(t, @"id"), @"thread_id",
        dictStr(pendingQ, @"id"), @"question_id",
        [NSNumber numberWithBool:isCancel], @"cancel", nil];
    if (!isCancel) {
        [op setObject:[NSNumber numberWithInteger:dictInt(sender->payload, @"option_index")]
               forKey:@"option_index"];
    }
    [[AssistantBrokerClient shared] sendOp:op];
}

- (void)outcomeChipClicked:(AssistantPayloadButton *)sender {
    NSDictionary *t = [self currentThread];
    if (!t || !sender || !sender->payload) return;
    [sender pulseSymbol];
    NSString *action = dictStr(sender->payload, @"action");
    if ([action isEqualToString:@"open_widget_studio"]) {
        NSString *mode = dictStr(sender->payload, @"mode");
        if (![mode length]) mode = @"create";
        NSString *wid = dictStr(sender->payload, @"widget_id");
        assistantSendWidgetBrokerOp([NSDictionary dictionaryWithObjectsAndKeys:
            @"studio_open", @"op",
            mode, @"mode",
            wid ? wid : @"", @"widget_id", nil], @"widgets");
        return;
    }
    if ([action isEqualToString:@"peek_widgets"]) {
        assistantSendWidgetBrokerOp([NSDictionary dictionaryWithObject:@"peek_toggle" forKey:@"op"],
                                    @"widgets-peek");
        return;
    }
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"open_outcome", @"op",
        dictStr(t, @"id"), @"thread_id",
        sender->payload, @"outcome", nil]];
}

- (void)signInProviderClicked:(LMBarButton *)sender {
    NSString *pid = [sender command];
    if (![pid length]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"login_provider", @"op", pid, @"provider", nil]];
}

- (void)installProviderClicked:(LMBarButton *)sender {
    NSString *pid = [sender command];
    if (![pid length]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"install_provider", @"op", pid, @"provider", nil]];
}

- (void)refreshProvidersClicked:(id)sender {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"refresh_providers" forKey:@"op"]];
}

- (void)copyTextButtonClicked:(LMBarButton *)sender {
    NSString *payload = [sender command];
    if ([payload length]) {
        LMCopyPlainText(payload, sender, [sender bounds]);
        [sender pulseSymbol];
    }
}

- (void)starterPromptClicked:(LMBarButton *)sender {
    NSString *prompt = [sender command];
    if (![prompt length]) return;
    [composerText setString:prompt];
    [window makeFirstResponder:composerText];
    [self composerTextDidChange:prompt];
}

- (void)openBeside:(id)sender {
    if ([LMReview activeIn:window]) return;
    [(AssistantAppDelegate *)[NSApp delegate] openWindowWithThreadID:nil beside:window];
}

// --- Scroll & Layout Geometry ---

- (void)feedClipBoundsChanged:(NSNotification *)note {
    if (buildingFeed) return;  // the layout decides where it ends up
    NSClipView *clip = [feedScroll contentView];
    NSRect vis = [clip documentVisibleRect];
    CGFloat docH = NSHeight([feedDoc frame]);
    BOOL atEnd = (docH <= NSHeight(vis) + 36.0) || (NSMaxY(vis) >= docH - 36.0);
    // Somebody who opened an action at the end is reading it, until they scroll to the end themselves.
    if (note && atEnd && NSMinY(vis) != work->scrolledTo) work->reading = NO;
    work->scrolledTo = NSMinY(vis);
    stickToBottom = atEnd && !work->reading;
    [jumpLatestBtn setHidden:stickToBottom || (atEnd && !dictBool([self currentThread], @"running"))];
    [feedDoc->reading scrolled];
}

- (void)jumpToLatest:(id)sender {
    stickToBottom = YES;
    work->reading = NO;
    [self scrollToFeedBottom];
    [jumpLatestBtn setHidden:YES];
}

- (void)scrollToFeedBottom {
    CGFloat docH = NSHeight([feedDoc frame]);
    CGFloat visH = NSHeight([[feedScroll contentView] bounds]);
    CGFloat targetY = MAX(0.0, docH - visH);
    [[feedScroll contentView] scrollToPoint:NSMakePoint(0.0, targetY)];
    [feedScroll reflectScrolledClipView:[feedScroll contentView]];
}

// Wrap chips below one another. Several long names share a row by shortening.
- (CGFloat)layoutAttachmentChips:(CGFloat)width {
    CGFloat lane = MAX(120.0, width - 24.0);
    CGFloat half = floor((lane - 6.0) / 2.0);
    CGFloat widest = [attachmentButtons count] > 4 ? half : lane;  // at most four rows
    BOOL local = [attachmentPreviewButtons count] > 0;
    CGFloat height = local ? LMSizeTarget : 28.0;
    CGFloat removeWidth = LMSizeTarget + LMSpace1;
    CGFloat x = 0.0, y = LMSpace2;
    for (NSUInteger i = 0; i < [attachmentButtons count]; i++) {
        LMBarButton *ab = [attachmentButtons objectAtIndex:i];
        LMBarButton *preview = local ? [attachmentPreviewButtons objectAtIndex:i] : nil;
        CGFloat w = MIN(preview ? [preview fittingSize].width + removeWidth : [ab fittingSize].width, widest);
        if (x > 0.0 && x + w > lane) {
            x = 0.0;
            y += height + 6.0;
        }
        if (preview) {
            [preview setFrame:NSMakeRect(LMSpace3 + x, y, w - removeWidth, height)];
            [ab setFrame:NSMakeRect(LMSpace3 + x + w - LMSizeTarget, y, LMSizeTarget, height)];
        } else {
            [ab setFrame:NSMakeRect(LMSpace3 + x, y, w, height)];
        }
        x += w + 6.0;
    }
    return y + height - 2.0;
}

- (void)layoutInterface {
    NSRect bounds = [root bounds];
    CGFloat headerH = [self headerInset];
    NSRect bodyArea = NSMakeRect(0, headerH, NSWidth(bounds), MAX(0.0, NSHeight(bounds) - headerH));
    BOOL hidden = ![privacyLabel isHidden];
    [privacyLabel setFrame:NSMakeRect(LMSpace4, NSMidY(bodyArea) - LMTypeLabelHeight,
                                      MAX(0, NSWidth(bounds) - 2 * LMSpace4), 2 * LMTypeLabelHeight)];
    NSRect pageRect = hidden ? bodyArea : [sidebar layoutIn:bodyArea minimumPage:300.0];
    [pageView setFrame:pageRect];

    CGFloat pw = NSWidth(pageRect);
    CGFloat ph = NSHeight(pageRect);
    CGFloat scopeH = 42.0;
    [scopeBar setFrame:NSMakeRect(0, 0, pw, scopeH)];

    NSDictionary *t = [self currentThread];
    NSArray *atts = dictArr(t, @"attachments");
    CGFloat attH = [atts count] ? [self layoutAttachmentChips:pw] : 0.0;
    BOOL twoRowBar = (pw < 690.0);
    CGFloat noticeH = 0.0;
    if ([noticeText length]) {
        NSRect fit = [[noticeLabel attributedStringValue]
            boundingRectWithSize:NSMakeSize(MAX(100.0, pw - 32.0), 1e4) options:NSStringDrawingUsesLineFragmentOrigin];
        noticeH = MIN(3.0, MAX(1.0, ceil(NSHeight(fit) / 16.0))) * 16.0 + 6.0;
    }
    CGFloat compH = (twoRowBar ? 150.0 : 114.0) + attH + noticeH;
    CGFloat feedH = MAX(40.0, ph - scopeH - compH);

    [feedScroll setFrame:NSMakeRect(0, scopeH, pw, feedH)];
    [composerArea setFrame:NSMakeRect(0, scopeH + feedH, pw, compH)];

    LMPalette p = LMPaletteCurrent();
    [jumpLatestBtn configure:@"Jump to latest message" label:@"Latest" selected:NO palette:p];
    CGFloat jw = MAX(88.0, [jumpLatestBtn fittingSize].width);
    [jumpLatestBtn setFrame:NSMakeRect(MAX(12.0, pw - jw - 20.0), scopeH + feedH - 42.0, jw, 32.0)];

    // Scope bar controls
    CGFloat rightX = pw - 12.0;
    CGFloat modeW = MIN(MAX(108.0, [modeBtn fittingSize].width), MAX(108.0, pw * 0.44));
    rightX -= modeW;
    [modeBtn setFrame:NSMakeRect(rightX, 5.0, modeW, 32.0)];
    rightX = [self placeReadingZoomButtonBefore:rightX palette:p];

    CGFloat leftX = 12.0;
    // What is left of a limit comes before the chips that hide. Where even its words do not fit, its picture stays.
    CGFloat mcpW = MAX(116.0, [mcpStatusBtn fittingSize].width), usageW = 0;
    if (![usageBtn isHidden]) {
        [usageBtn setTitle:usageChip];       // whole again before it is measured
        usageW = [usageBtn fittingSize].width;
        if (leftX + mcpW + 6.0 + usageW + LMSpace2 > rightX) { [usageBtn setTitle:@""]; usageW = LMSizeTarget; }
        usageW += 6.0;
    }
    mcpW = MIN(mcpW, MAX([readingZoomButton isHidden] ? 100.0 : LMSizeTarget, rightX - leftX - usageW - 8.0));
    [mcpStatusBtn setFrame:NSMakeRect(leftX, 5.0, mcpW, 32.0)];
    leftX += mcpW + 6.0;
    if (usageW > 0) {
        [usageBtn setFrame:NSMakeRect(leftX, 5.0, usageW - 6.0, LMSizeTarget)];
        leftX += usageW;
    }

    CGFloat gitWidth = [gitButton fittingSize].width;
    BOOL showGit = !hidden && [self hasProjectFolder:[self currentThread]] &&
        leftX + gitWidth + LMSpace2 <= rightX;
    [gitButton setHidden:!showGit];
    if (showGit) {
        [gitButton setFrame:NSMakeRect(leftX, 5.0, gitWidth, 32.0)];
        leftX += gitWidth + 6.0;
    }
    CGFloat threadsWidth = [threadsButton fittingSize].width;
    BOOL showThreads = !hidden && leftX + threadsWidth + LMSpace2 <= rightX;
    [threadsButton setHidden:!showThreads];
    if (showThreads) {
        [threadsButton setFrame:NSMakeRect(leftX, 5.0, threadsWidth, LMSizeTarget)];
        leftX += threadsWidth + LMSpace2;
    }
    for (LMBarButton *fb in folderButtons) {
        CGFloat fw = MIN(156.0, [fb fittingSize].width);
        if (hidden || leftX + fw > rightX - 8.0) {
            [fb setHidden:YES];
        } else {
            [fb setHidden:NO];
            [fb setFrame:NSMakeRect(leftX, 5.0, fw, 32.0)];
            leftX += fw + 6.0;
        }
    }

    // Composer area controls
    CGFloat cy = 8.0;
    cy += attH;
    [noticeLabel setHidden:noticeH <= 0.0];
    if (noticeH > 0.0) {
        [noticeLabel setTextColor:LMRawColor(p.mutedStrong)];
        [noticeLabel setFrame:NSMakeRect(12.0, cy, MAX(100.0, pw - 24.0), noticeH)];
        cy += noticeH;
    }

    [composerScroll setFrame:NSMakeRect(12.0, cy, MAX(120.0, pw - 24.0), 58.0)];
    CGFloat compContentW = [composerScroll contentSize].width;
    if (compContentW > 40.0) {
        [composerText setFrameSize:NSMakeSize(compContentW, MAX([composerScroll contentSize].height, NSHeight([composerText frame])))];
        [[composerText textContainer] setContainerSize:NSMakeSize(compContentW, 1e6)];
    }
    [composerText setBackgroundColor:LMRawColor(p.controlBg)];
    [composerText setTextColor:LMRawColor(p.ink)];
    if ([composerText respondsToSelector:@selector(setInsertionPointColor:)]) {
        [composerText setInsertionPointColor:LMRawColor(p.ink)];
    }

    CGFloat barY = cy + 64.0;
    CGFloat sendW = MAX(84.0, [sendStopBtn fittingSize].width);
    BOOL hasModels = (modelChoice && ![modelChoice isHidden] && [modelChoice numberOfItems] > 0);
    BOOL hasEfforts = (effortChoice && ![effortChoice isHidden] && [effortChoice numberOfItems] > 0);

    if (twoRowBar) {
        CGFloat avail = MAX(180.0, pw - 24.0);
        CGFloat gap = 6.0;
        if (hasModels && hasEfforts) {
            CGFloat effW = MIN(92.0, MAX(76.0, floor(avail * 0.23)));
            CGFloat rem = MAX(120.0, avail - effW - gap * 2.0);
            CGFloat provW = floor(rem * 0.50);
            CGFloat modW = rem - provW;
            [providerChoice setFrame:NSMakeRect(12.0, barY + 1.0, provW, 30.0)];
            [modelChoice setFrame:NSMakeRect(12.0 + provW + gap, barY + 1.0, modW, 30.0)];
            [effortChoice setFrame:NSMakeRect(12.0 + provW + gap + modW + gap, barY + 1.0, effW, 30.0)];
        } else if (hasModels) {
            CGFloat provW = floor((avail - gap) * 0.52);
            CGFloat modW = avail - gap - provW;
            [providerChoice setFrame:NSMakeRect(12.0, barY + 1.0, provW, 30.0)];
            [modelChoice setFrame:NSMakeRect(12.0 + provW + gap, barY + 1.0, modW, 30.0)];
        } else {
            [providerChoice setFrame:NSMakeRect(12.0, barY + 1.0, MIN(240.0, avail), 30.0)];
        }
        CGFloat barY2 = barY + 36.0;
        [attachBtn configure:@"Attach a file, folder, picture or WAV recording" label:@"Attach" selected:NO palette:p];
        CGFloat addW = MAX(88.0, [attachBtn fittingSize].width);
        [attachBtn setFrame:NSMakeRect(12.0, barY2, addW, 32.0)];
        [sendStopBtn setFrame:NSMakeRect(pw - 12.0 - sendW, barY2, sendW, 32.0)];
    } else {
        [sendStopBtn setFrame:NSMakeRect(pw - 12.0 - sendW, barY, sendW, 32.0)];
        [attachBtn configure:@"Attach a file, folder, picture or WAV recording" label:@"Attach" selected:NO palette:p];
        CGFloat addW = MAX(86.0, [attachBtn fittingSize].width);
        // Leaves room for the widest voice label.
        CGFloat leftAvail = MAX(220.0, pw - 24.0 - sendW - addW - 16.0 - 120.0);
        CGFloat cx = 12.0;
        CGFloat provW = MIN(164.0, floor(leftAvail * (hasModels ? 0.38 : 0.75)));
        [providerChoice setFrame:NSMakeRect(cx, barY + 1.0, provW, 30.0)];
        cx += provW + 6.0;
        if (hasModels) {
            CGFloat modW = MIN(156.0, floor(leftAvail * (hasEfforts ? 0.36 : 0.55)));
            [modelChoice setFrame:NSMakeRect(cx, barY + 1.0, modW, 30.0)];
            cx += modW + 6.0;
        }
        if (hasEfforts) {
            CGFloat effW = MIN(96.0, MAX(78.0, leftAvail - (cx - 12.0)));
            [effortChoice setFrame:NSMakeRect(cx, barY + 1.0, effW, 30.0)];
            cx += effW + 8.0;
        }
        [attachBtn setFrame:NSMakeRect(cx, barY, addW, 32.0)];
    }
    [self layoutVoiceButton];
    if (![suggestionBox isHidden]) [self layoutSuggestions];
}

- (void)updateSendButtonForThread:(NSDictionary *)t {
    LMPalette p = LMPaletteCurrent();
    BOOL running = dictBool(t, @"running");
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    NSString *wantPlaceholder = (running && pendingQ && dictBool(pendingQ, @"allow_custom"))
        ? @"Select an option above, or type a custom answer… (Ctrl+Enter to answer)"
        : assistantIsLocal(t) ? @"Ask on this device… (Ctrl+Enter to send)"
        : @"Ask your agent… / for playbooks, @ for context (Ctrl+Enter to send)";
    if (![wantPlaceholder isEqualToString:(composerText->placeholder ?: @"")]) {
        [composerText->placeholder release];
        composerText->placeholder = [wantPlaceholder copy];
        [composerText setNeedsDisplay:YES];
    }
    if (running) {
        if ([self canSubmitCustomQuestionAnswer:t]) {
            [sendStopBtn setOutlined:NO];
            [sendStopBtn setPrimary:YES];
            [sendStopBtn setIcon:-1];
            [sendStopBtn configure:@"Submit custom answer" label:@"Answer" selected:NO palette:p];
            [sendStopBtn setEnabled:YES];
        } else {
            [sendStopBtn setPrimary:NO];
            [sendStopBtn setOutlined:YES];
            [sendStopBtn setIcon:LMIconStop];
            [sendStopBtn configure:@"Stop generation" label:@"Stop" selected:NO palette:p];
            [sendStopBtn setEnabled:YES];
        }
    } else {
        NSString *txt = [[composerText string] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        BOOL hasPrompt = ([txt length] > 0) || ([dictArr(t, @"attachments") count] > 0);
        [sendStopBtn setOutlined:NO];
        [sendStopBtn setPrimary:YES];
        [sendStopBtn setIcon:-1];
        [sendStopBtn configure:assistantIsLocal(t) ? @"Send on this device" : @"Send message"
                         label:@"Send" selected:NO palette:p];
        [sendStopBtn setEnabled:hasPrompt && ![self transcribingForThread:t] && !assistantLocalImageNotice(t)];
    }
}

// A quiet line on how attachments were read. A text field, so assistive technology can read it.
- (CGFloat)placeProvenance:(NSDictionary *)message at:(NSPoint)origin width:(CGFloat)width {
    NSString *text = dictStr(message, @"provenance");
    if (![text length]) return 0.0;
    NSTextField *line = [[[NSTextField alloc] initWithFrame:NSMakeRect(origin.x, origin.y, width, 18.0)] autorelease];
    [line setEditable:NO];
    [line setSelectable:NO];
    [line setBezeled:NO];
    [line setDrawsBackground:NO];
    [line setFont:LMFont(LMTypeCaptionSize, NO)];
    [line setTextColor:LMRawColor(LMPaletteCurrent().mutedStrong)];
    [[line cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [line setStringValue:text];
    [line setToolTip:text];
    [feedDoc addSubview:line];
    [previewViews addObject:line];
    return 20.0;
}

// Removing a button hides GNUstep's shared tooltip window, and ordering a window out delivers any
// resize that is waiting. That resize asks for the feed again while it is half built, so it waits
// its turn: a build inside a build leaves its buttons behind.
- (void)rebuildFeedFromThread:(NSDictionary *)t {
    if (buildingFeed) { feedOutdated = YES; return; }
    buildingFeed = YES;
    @try {
        [self buildFeedFromThread:t];
        while (feedOutdated) {
            feedOutdated = NO;
            [self buildFeedFromThread:[self currentThread]];
        }
    } @catch (NSException *wrong) {  // the window's other parts, and the next update, do without this one
        NSLog(@"Assistant could not lay out a conversation: %@", wrong);
        [self endWork];
        [self keepPlace];
    } @finally {
        buildingFeed = feedOutdated = feedWidened = NO;
    }
    [self feedClipBoundsChanged:nil];
}

// The size of a picture an action made, from its header, so its place in the
// feed is right before the picture is there. Zero when it is no picture.
- (NSSize)outcomePictureSize:(NSString *)path {
    if (!assistantPictureKey(path)) return NSZeroSize;
    NSData *file = [NSData dataWithContentsOfMappedFile:path];
    LMPhotoFacts facts = LMPhotoLook(file);
    if (![file length] || facts.broken || LMPhotoTooLarge(facts)) return NSZeroSize;
    return NSMakeSize(facts.wide, facts.high);
}
// The picture itself is read and made smaller on a thread of its own. The feed
// is laid out again for every word of an answer, and each time asks for it.
- (NSImage *)outcomePicture:(NSString *)path {
    NSString *key = assistantPictureKey(path);
    if (!key) return nil;
    id made = [outcomePictures objectForKey:key];
    if (made) return [made isKindOfClass:[NSImage class]] ? made : nil;
    if (!outcomePictures) outcomePictures = [NSMutableDictionary new];
    if ([outcomePictures count] >= 32) [outcomePictures removeAllObjects];
    [outcomePictures setObject:[NSNull null] forKey:key];
    [NSThread detachNewThreadSelector:@selector(makeOutcomePicture:) toTarget:self
        withObject:[NSArray arrayWithObjects:path, key, nil]];
    return nil;
}
- (void)makeOutcomePicture:(NSArray *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // Twice the size it is shown at, for a dense display.
    NSImage *image = LMPhotoMake([NSData dataWithContentsOfFile:[request objectAtIndex:0]], 640, NULL);
    if (image) [self performSelectorOnMainThread:@selector(showOutcomePicture:)
        withObject:[NSArray arrayWithObjects:[request objectAtIndex:1], image, nil] waitUntilDone:NO];
    [pool drain];
}
- (void)showOutcomePicture:(NSArray *)made {
    [outcomePictures setObject:[made objectAtIndex:1] forKey:[made objectAtIndex:0]];
    for (id view in previewViews)
        if ([view isKindOfClass:[AssistantWidgetPreviewView class]]
            && [((AssistantWidgetPreviewView *)view)->pictureKey isEqual:[made objectAtIndex:0]])
            [view setImage:[made objectAtIndex:1]];
}

- (NSRect)coveredPartOf:(NSView *)feed {
    return [jumpLatestBtn isHiddenOrHasHiddenAncestor] ? NSZeroRect : [feed convertRect:[jumpLatestBtn bounds] fromView:jumpLatestBtn];
}
- (void)returnToComposer {
    [window makeFirstResponder:[composerArea isHidden] ? nil : composerText];
}

// One message, and all that belongs under it. Returns where the next one begins.
- (CGFloat)placeMessage:(NSDictionary *)m number:(NSUInteger)number of:(NSUInteger)count thread:(NSDictionary *)t lane:(NSRect)lane {
    LMPalette p = LMPaletteCurrent();
    CGFloat laneX = NSMinX(lane), laneW = NSWidth(lane), y = NSMinY(lane);
    NSString *curThreadID = dictStr(t, @"id");
    NSString *role = dictStr(m, @"role");
    NSString *txt = dictStr(m, @"text");
    if ([role isEqualToString:@"user"]) {
        CGFloat maxBubbleW = floor(laneW * 0.80);
        AssistantFeedCard *card = [[AssistantFeedCard new] autorelease];
        card->key = [assistantReplyKey(curThreadID, dictStr(m, @"id")) copy];
        card->messageID = [dictStr(m, @"id") copy];
        card->textScale = [feedDoc readingScale];
        card->isUser = YES;
        card->selectableBody = ([txt length] > 0);
        card->body = [txt copy];
        NSSize bodySz = [card layoutBody:txt width:(maxBubbleW - 28.0) markdown:YES caption:NO];
        NSInteger attCount = dictInt(m, @"attached_count");
        NSString *origin = dictStr(m, @"provenance");
        CGFloat badgeH = (attCount > 0 ? 18.0 : 0.0) + ([origin length] ? 20.0 : 0.0);
        if ([origin length]) bodySz.width = MAX(bodySz.width, MIN(maxBubbleW - 28.0, 260.0));
        CGFloat bw = MIN(maxBubbleW, MAX(120.0, bodySz.width + 28.0));
        if (bw < maxBubbleW && [txt length]) {
            bodySz = [card layoutBody:txt width:(bw - 28.0) markdown:YES caption:NO];
        }
        CGFloat topPad = card->bodyTopCodePad;
        CGFloat botPad = card->bodyBottomCodePad;
        CGFloat bh = MAX(38.0, bodySz.height + topPad + botPad + 20.0 + badgeH);
        if (attCount > 0) {
            card->badge = [[NSString stringWithFormat:@"Attached context (%ld)", (long)attCount] copy];
        }
        CGFloat bx = laneX + laneW - bw;
        card->frame = NSMakeRect(bx, y, bw, bh);
        card->bodyRect = NSMakeRect(bx + 14.0, y + 10.0 + badgeH + topPad, bw - 28.0, MAX(18.0, bodySz.height));
        [feedDoc->cards addObject:card];
        [self placeProvenance:m at:NSMakePoint(bx + 14.0, y + 8.0 + (attCount > 0 ? 18.0 : 0.0)) width:bw - 28.0];
        y += bh + 16.0;
    } else {
        y = [self placeReply:m number:number of:count thread:t lane:NSMakeRect(laneX, y, laneW, 0)];
        y += [self placeCheckpointForMessage:m thread:curThreadID at:NSMakePoint(laneX, y) width:laneW];

        NSArray *outcomes = dictArr(m, @"outcomes");
        if ([outcomes count] > 0) {
            NSString *previewPath = nil;
            for (NSDictionary *oc in outcomes) {
                NSString *cand = dictStr(oc, @"preview_image");
                if ([cand length] &&
                    [[[cand pathExtension] lowercaseString] isEqualToString:@"png"] &&
                    [self outcomePictureSize:cand].width > 0) {
                    previewPath = cand;
                    break;
                }
            }
            if ([previewPath length]) {
                NSSize isz = [self outcomePictureSize:previewPath];
                if (isz.width > 0.0 && isz.height > 0.0) {
                    CGFloat maxW = MIN(320.0, laneW);
                    CGFloat maxH = 180.0;
                    CGFloat scale = MIN(1.0, MIN(maxW / isz.width, maxH / isz.height));
                    CGFloat pw = MAX(64.0, floor(isz.width * scale));
                    CGFloat ph = MAX(48.0, floor(isz.height * scale));
                    y += 8.0;
                    AssistantWidgetPreviewView *pv = [[[AssistantWidgetPreviewView alloc]
                        initWithFrame:NSMakeRect(laneX, y, pw, ph)] autorelease];
                    pv->pictureKey = [assistantPictureKey(previewPath) copy];
                    [pv setImage:[self outcomePicture:previewPath]];
                    [pv setImageScaling:NSImageScaleProportionallyUpOrDown];
                    pv->bgColor = [LMRawColor(p.surfaceAltBg) retain];
                    pv->borderColor = [LMRawColor(p.border) retain];
                    [feedDoc addSubview:pv];
                    [previewViews addObject:pv];
                    y += ph;
                }
            }
            y += 8.0;
            CGFloat ox = laneX;
            CGFloat rowH = 32.0;
            for (NSDictionary *oc in outcomes) {
                NSString *oLabel = dictStr(oc, @"label");
                if (![oLabel length]) continue;
                AssistantPayloadButton *ob = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
                ob->payload = [oc retain];
                [ob setIcon:assistantOutcomeIcon(dictStr(oc, @"icon"))];
                [ob setTonal:YES];
                [ob setOutlined:YES];
                [ob setTarget:self];
                [ob setAction:@selector(outcomeChipClicked:)];
                [ob configure:oLabel label:oLabel selected:NO palette:p];
                CGFloat ow = MIN(laneW, MAX(108.0, [ob fittingSize].width + 4.0));
                if (ox > laneX && (ox + ow > laneX + laneW)) {
                    ox = laneX;
                    y += rowH + 8.0;
                }
                [ob setFrame:NSMakeRect(ox, y, ow, rowH)];
                [feedDoc addSubview:ob];
                [feedButtons addObject:ob];
                [outcomeButtons addObject:ob];
                ox += ow + 8.0;
            }
            y += rowH;
        }
        y += 16.0;
    }
    return y;
}
// Whatever one message holds, the others show.
- (CGFloat)placeAnyMessage:(NSDictionary *)m number:(NSUInteger)number of:(NSUInteger)count thread:(NSDictionary *)t lane:(NSRect)lane {
    NSUInteger cards = [feedDoc->cards count], buttons = [feedButtons count], pictures = [previewViews count];
    [work->replyKey release]; work->replyKey = nil;
    @try {
        return [self placeMessage:m number:number of:count thread:t lane:lane];
    } @catch (NSException *wrong) {
        NSLog(@"Assistant could not show a message: %@", wrong);
        [feedDoc->cards removeObjectsInRange:NSMakeRange(cards, [feedDoc->cards count] - cards)];
        while ([feedButtons count] > buttons) {
            NSButton *button = [feedButtons lastObject];
            [button removeFromSuperview];
            [outcomeButtons removeObjectIdenticalTo:button];
            [branchButtons removeObjectIdenticalTo:button];
            [feedButtons removeLastObject];
        }
        while ([previewViews count] > pictures) {
            [[previewViews lastObject] removeFromSuperview];
            [previewViews removeLastObject];
        }
        [self takeBackReply];
        AssistantFeedCard *card = [[AssistantFeedCard new] autorelease];
        card->errorText = [@"This message can’t be shown." copy];
        card->errorHeight = assistantTextHeight(card->errorText, LMFont(LMTypeCaptionSize, YES), NSWidth(lane));
        card->frame = NSMakeRect(NSMinX(lane), NSMinY(lane), NSWidth(lane), card->errorHeight + 12.0);
        [feedDoc->cards addObject:card];
        return NSMaxY(card->frame) + 16.0;
    }
}

- (void)buildFeedFromThread:(NSDictionary *)t {
    LMPalette p = LMPaletteCurrent();
    [feedDoc->reading beginThread:t];
    NSRange prevSelection = feedDoc->selRange;
    NSString *curThreadID = dictStr(t, @"id");
    [self beginWork];
    for (NSButton *b in feedButtons) [b removeFromSuperview];
    [feedButtons removeAllObjects];
    for (NSView *pv in previewViews) [pv removeFromSuperview];
    [previewViews removeAllObjects];
    [starterButtons removeAllObjects];
    [questionButtons removeAllObjects];
    [outcomeButtons removeAllObjects];
    [branchButtons removeAllObjects];
    questionSkipBtn = nil;
    [feedDoc->cards removeAllObjects];
    [feedDoc->emptyHeading release]; feedDoc->emptyHeading = nil;
    [feedDoc->emptySubtitle release]; feedDoc->emptySubtitle = nil;

    CGFloat viewW = MAX(260.0, [feedScroll contentSize].width);
    CGFloat laneW = assistantLaneWidth(viewW, [feedDoc readingScale]);
    CGFloat laneX = floor((viewW - laneW) * 0.5);
    CGFloat y = 18.0;

    NSArray *messages = dictArr(t, @"messages");
    NSDictionary *prov = [self providerForID:dictStr(t, @"provider")];
    NSString *provName = dictStr(prov, @"name");
    NSString *authState = dictStr(prov, @"authState");
    BOOL inference = [dictStr(prov, @"protocol") isEqual:@"inference"];
    BOOL offline = [dictStr(prov, @"id") isEqual:@"local"];
    BOOL isTestEnv = (getenv("LUMEN_ASSISTANT_TEST") != NULL);

    if (![messages count]) {
        NSArray *atts = dictArr(t, @"attachments");
        NSArray *folders = dictArr(t, @"attached_folders");
        NSString *who = [provName length] ? provName : @"Your assistant";
        // Say what it may do by itself and where the words go before the first message is sent.
        NSString *promise = [NSString stringWithFormat:@"%@ What you send, and what it looks up for you, goes to its online service.",
            [dictStr(t, @"mode") isEqual:@"full_access"] ? @"In Full Access it makes changes without asking."
                                                         : @"It asks before it makes a change."];
        BOOL notInst = !dictBool(prov, @"installed") || [authState isEqualToString:@"not_installed"] || [authState isEqualToString:@"missing"];
        BOOL unready = !inference && !isTestEnv && ([authState isEqualToString:@"needs_login"] || notInst);
        if (inference) {
            BOOL available = [authState isEqual:@"signed_in"];
            feedDoc->emptyHeading = [(available ? (offline ? @"Ask a question on this device" : @"Ask an external service")
                : (offline ? @"Set up a model on this device" : @"Reconnect this service")) copy];
            feedDoc->emptySubtitle = [(!available ? @"Choose Models to open System Settings → Actions & AI."
                : offline ? (dictBool(t, @"local_pictures_only")
                    ? @"Send text and one picture per message on this computer. This model cannot use folders or desktop tools."
                    : dictBool(t, @"local_vision")
                    ? @"Send text and one picture per message on this computer. Safe Mode tools run locally, except in a message with a picture."
                    : @"Pictures supply recognized text and codes only. Choose a model that supports pictures to ask about visual details. Safe Mode tools run locally.")
                : @"This service may send messages, attached text and recognized image text online. Desktop tools and folders are unavailable.") copy];
        } else if ([atts count] > 0) {
            NSDictionary *firstAtt = [atts objectAtIndex:0];
            NSString *attKind = dictStr(firstAtt, @"kind");
            NSString *attTitle = dictStr(firstAtt, @"title");
            if ([attKind isEqualToString:@"terminal_error"]) {
                feedDoc->emptyHeading = [@"Explain or fix the attached error" copy];
                feedDoc->emptySubtitle = [@"Pick a starter below to pre-fill the composer, or describe what happened before the error." copy];
            } else if ([attKind isEqualToString:@"image"]) {
                NSString *lbl = [attTitle length] ? attTitle : @"Screen Inspect";
                feedDoc->emptyHeading = [[NSString stringWithFormat:@"Inspect %@ with your agent", lbl] copy];
                feedDoc->emptySubtitle = [@"The image stays private on this device until you click Send." copy];
            } else if ([attKind isEqualToString:@"file"]) {
                feedDoc->emptyHeading = [[NSString stringWithFormat:@"Ask about %@", attTitle] copy];
                BOOL context = [[NSArray arrayWithObjects:@"window", @"event", @"recording", nil]
                    containsObject:dictStr(firstAtt, @"file_kind")];
                feedDoc->emptySubtitle = [(context ? @"This copy stays private on this device until you click Send."
                    : @"The file's text stays private on this device until you click Send.") copy];
            } else if ([attKind isEqualToString:@"ocr"]) {
                feedDoc->emptyHeading = [@"Inspect screen capture with your agent" copy];
                feedDoc->emptySubtitle = [@"The extracted screen text stays local on this device until you click Send." copy];
            } else {
                NSString *lbl = [attTitle length] ? attTitle : @"your selection";
                feedDoc->emptyHeading = [[NSString stringWithFormat:@"Ask about %@", lbl] copy];
                feedDoc->emptySubtitle = [@"Your selection is attached locally in the composer. Pick a starter or write your own instruction." copy];
            }
        } else if ([folders count] > 0) {
            NSString *fLabel = displayFolderLabel([[folders objectAtIndex:0] description]);
            feedDoc->emptyHeading = [[NSString stringWithFormat:@"Work in %@", fLabel] copy];
            feedDoc->emptySubtitle = [[NSString stringWithFormat:@"%@ can read the files in this folder. %@", who, promise] copy];
        } else {
            feedDoc->emptyHeading = [@"What would you like to do?" copy];
            feedDoc->emptySubtitle = [[NSString stringWithFormat:@"%@ works with your apps: Editor, Files, Calendar, Contacts and Mail. %@", who, promise] copy];
        }

        if (unready) {
            [feedDoc->emptyHeading release];
            [feedDoc->emptySubtitle release];
            feedDoc->emptyHeading = [@"Set up Assistant" copy];
            feedDoc->emptySubtitle = [@"Use an AI subscription you already have, or a free model that runs on this computer and works offline." copy];
        }
        y = 60.0 + MAX(36.0, assistantTextHeight(feedDoc->emptySubtitle, LMFont(LMTypeLabelSize, NO), laneW)) + 20.0;
        if (unready) {
            BOOL missing = notInst;
            AssistantFeedCard *card = [[AssistantFeedCard new] autorelease];
            card->isOnboarding = YES;
            card->selectableBody = YES;
            card->title = [[NSString stringWithFormat:(missing ? @"Install %@" : @"Sign in to %@"), who] copy];
            NSString *hint = dictStr(prov, @"installHint");
            NSString *installCmd = dictStr(prov, @"installCommand");
            card->body = [(!missing ? @"Terminal and your web browser open to sign in with the subscription you have. LumenStep never sees your password."
                : [installCmd length] ? [NSString stringWithFormat:@"Terminal opens and runs the maker’s own installer, for your account only:\n%@", installCmd]
                : [hint length] ? [NSString stringWithFormat:@"Run the maker’s own installer in Terminal:\n%@", hint]
                : @"Follow the maker’s instructions to install it. Assistant notices when it is there.") copy];
            NSSize bodySz = [card layoutBody:card->body width:(laneW - 28.0) markdown:NO caption:YES];
            CGFloat cardH = MAX(118.0, 38.0 + bodySz.height + 46.0);
            card->frame = NSMakeRect(laneX, y, laneW, cardH);
            card->bodyRect = NSMakeRect(laneX + 14.0, y + 36.0, laneW - 28.0, MAX(18.0, bodySz.height));
            [feedDoc->cards addObject:card];

            CGFloat bx = laneX + 14.0;
            CGFloat by = y + cardH - 40.0;
            if (missing) {
                if ([installCmd length]) {
                    LMBarButton *installBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
                    [installBtn setPrimary:YES];
                    [installBtn setTarget:self];
                    [installBtn setAction:@selector(installProviderClicked:)];
                    [installBtn configure:dictStr(prov, @"id") label:@"Install…" selected:NO palette:p];
                    [installBtn setToolTip:[NSString stringWithFormat:@"Install %@", who]];  // the command is for this file, not for people
                    CGFloat iw = [installBtn fittingSize].width;
                    [installBtn setFrame:NSMakeRect(bx, by, iw, 30.0)];
                    [feedDoc addSubview:installBtn];
                    [feedButtons addObject:installBtn];
                    bx += iw + 8.0;
                }
                if ([hint length] && ![installCmd length]) {
                    LMBarButton *copyCmd = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
                    [copyCmd setIcon:LMIconCopy];
                    [copyCmd setPrimary:YES];
                    [copyCmd setTarget:self];
                    [copyCmd setAction:@selector(copyTextButtonClicked:)];
                    [copyCmd configure:hint label:@"Copy Install Command" selected:NO palette:p];
                    [copyCmd setToolTip:@"Copy the install command"];
                    CGFloat cw = [copyCmd fittingSize].width;
                    [copyCmd setFrame:NSMakeRect(bx, by, cw, 30.0)];
                    [feedDoc addSubview:copyCmd];
                    [feedButtons addObject:copyCmd];
                    bx += cw + 8.0;
                }
            } else {
                LMBarButton *signBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
                [signBtn setPrimary:YES];
                [signBtn setTarget:self];
                [signBtn setAction:@selector(signInProviderClicked:)];
                [signBtn configure:dictStr(prov, @"id") label:@"Sign In…" selected:NO palette:p];
                [signBtn setToolTip:[NSString stringWithFormat:@"Sign in to %@", who]];
                CGFloat sw = [signBtn fittingSize].width;
                [signBtn setFrame:NSMakeRect(bx, by, sw, 30.0)];
                [feedDoc addSubview:signBtn];
                [feedButtons addObject:signBtn];
                bx += sw + 8.0;
            }
            LMBarButton *others = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [others setOutlined:YES];
            [others setTarget:[NSApp delegate]];
            [others setAction:@selector(openSettingsActions:)];
            [others configure:@"choices" label:@"Other Choices…" selected:NO palette:p];
            [others setToolTip:@"See every agent, and the models that run on this computer, in System Settings"];
            [others setFrame:NSMakeRect(bx, by, [others fittingSize].width, 30.0)];
            [feedDoc addSubview:others];
            [feedButtons addObject:others];
            y += cardH + 16.0;
        }

        // Suggestions wait until something can answer them.
        NSArray *starters = unready ? [NSArray array] : dictArr(t, @"starters");
        if (![starters count] && !unready) {
            starters = [NSArray arrayWithObjects:
                @"Summarize my open Editor notes",
                @"Check today's Calendar and unread Mail",
                @"Inspect open windows and tile Editor beside Assistant", nil];
        }
        for (id rawSp in starters) {
            NSString *sp = [rawSp isKindOfClass:[NSString class]] ? (NSString *)rawSp : [rawSp description];
            if (![sp length]) continue;
            LMBarButton *sb = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [sb setOutlined:YES];
            [sb setTonal:YES];
            [sb setTarget:self];
            [sb setAction:@selector(starterPromptClicked:)];
            [sb configure:sp label:sp selected:NO palette:p];
            CGFloat sw = MIN(laneW, [sb fittingSize].width + 8.0);
            [sb setFrame:NSMakeRect(laneX, y, sw, 32.0)];
            [feedDoc addSubview:sb];
            [feedButtons addObject:sb];
            [starterButtons addObject:sb];
            y += 38.0;
        }
    } else {
        for (NSUInteger mi = 0; mi < [messages count]; mi++) {
            NSDictionary *m = [messages objectAtIndex:mi];
            if ([m isKindOfClass:[NSDictionary class]])
                y = [self placeAnyMessage:m number:mi of:[messages count] thread:t lane:NSMakeRect(laneX, y, laneW, 0)];
        }
    }

    // Inline Tier-3 Permission Approval Card
    CGFloat approvalTop = 0.0, approvalHeight = 0.0;
    NSDictionary *pending = dictSub(t, @"pending_approval");
    if (pending) {
        NSString *pTitle = dictStr(pending, @"title");
        NSString *pDetail = dictStr(pending, @"detail");
        AssistantFeedCard *ac = [[AssistantFeedCard new] autorelease];
        ac->isApproval = YES;
        ac->selectableBody = ([pDetail length] > 0);
        ac->title = [([pTitle length] ? pTitle : @"Allow this?") copy];
        ac->body = [pDetail copy];
        // Shown whole. The buttons come after it, so there is no yes to something further down.
        NSSize detSz = [ac layoutRequest:pDetail width:(laneW - 28.0)];
        CGFloat detH = detSz.height > 0.0 ? detSz.height + 4.0 : 0.0;
        NSString *covers = dictStr(pending, @"tool_name");
        if ([covers length])
            ac->note = [([covers rangeOfString:@" "].location != NSNotFound
                ? @"Allow in Thread covers this same request again, until the reply ends."
                : @"Allow in Thread covers more requests of this kind, until the reply ends.") copy];
        CGFloat noteH = assistantTextHeight(ac->note, LMFont(LMTypeCaptionSize, NO), laneW - 28.0);
        CGFloat cardH = 36.0 + detH + (noteH > 0.0 ? noteH + 10.0 : 0.0) + 14.0 + 38.0;
        ac->frame = NSMakeRect(laneX, y, laneW, cardH);
        ac->bodyRect = NSMakeRect(laneX + 14.0, y + 36.0, laneW - 28.0, detH);
        [feedDoc->cards addObject:ac];
        approvalTop = y;
        approvalHeight = cardH;

        CGFloat by = y + cardH - 38.0;
        CGFloat bx = laneX + 14.0;
        NSMutableArray *specs = [NSMutableArray arrayWithObjects:
            [NSArray arrayWithObjects:@"Allow Once", @"allow_once", [NSNumber numberWithBool:YES], nil],
            [NSArray arrayWithObjects:@"Deny", @"deny", [NSNumber numberWithBool:NO], nil], nil];
        // With nothing to remember, the answer can count only once.
        if ([covers length])
            [specs insertObject:[NSArray arrayWithObjects:@"Allow in Thread", @"allow_thread", [NSNumber numberWithBool:NO], nil] atIndex:1];
        for (NSArray *sp in specs) {
            LMBarButton *ab = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            BOOL prim = [[sp objectAtIndex:2] boolValue];
            NSString *cmd = [sp objectAtIndex:1];
            [ab setPrimary:prim];
            if (!prim) [ab setOutlined:YES];
            [ab setTarget:self];
            [ab setAction:@selector(approvalButtonClicked:)];
            [ab configure:cmd label:[sp objectAtIndex:0] selected:NO palette:p];
            [ab setToolTip:[sp objectAtIndex:0]];
            CGFloat aw = [ab fittingSize].width;
            [ab setFrame:NSMakeRect(bx, by, aw, 28.0)];
            [feedDoc addSubview:ab];
            [feedButtons addObject:ab];
            bx += aw + 8.0;
        }
        y += cardH + 16.0;
    }

    // Inline Clarifying Question Card (`ask_question` MCP tool)
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    if (pendingQ) {
        NSString *qText = dictStr(pendingQ, @"question");
        NSArray *qOpts = dictArr(pendingQ, @"options");
        AssistantFeedCard *qc = [[AssistantFeedCard new] autorelease];
        qc->isQuestion = YES;
        qc->selectableBody = ([qText length] > 0);
        qc->title = [@"One question first" copy];
        qc->body = [qText copy];
        NSSize qSz = [qc layoutBody:qText width:(laneW - 28.0) markdown:NO caption:NO];
        CGFloat qTextH = [qText length] ? MAX(22.0, qSz.height + 4.0) : 22.0;
        NSUInteger optCount = [qOpts count];
        CGFloat optsBlockH = (CGFloat)optCount * 38.0 + 38.0;
        CGFloat cardH = 44.0 + qTextH + 10.0 + optsBlockH + 10.0;
        qc->frame = NSMakeRect(laneX, y, laneW, cardH);
        qc->bodyRect = NSMakeRect(laneX + 14.0, y + 36.0, laneW - 28.0, qTextH);
        [feedDoc->cards addObject:qc];

        CGFloat oy = y + 36.0 + qTextH + 10.0;
        CGFloat innerW = MAX(140.0, laneW - 28.0);
        for (NSUInteger oi = 0; oi < optCount; oi++) {
            NSString *optLbl = [[qOpts objectAtIndex:oi] description];
            BOOL isRec = [optLbl hasPrefix:@"(Recommended)"];
            AssistantPayloadButton *qb = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
            qb->payload = [[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithUnsignedInteger:oi], @"option_index",
                [NSNumber numberWithBool:NO], @"cancel", nil] retain];
            [qb setPrimary:isRec];
            if (!isRec) {
                [qb setTonal:YES];
                [qb setOutlined:YES];
            }
            [qb setTarget:self];
            [qb setAction:@selector(questionOptionClicked:)];
            [qb configure:optLbl label:optLbl selected:NO palette:p];
            CGFloat bw = MIN(innerW, MAX(180.0, [qb fittingSize].width + 12.0));
            [qb setFrame:NSMakeRect(laneX + 14.0, oy, bw, 32.0)];
            [feedDoc addSubview:qb];
            [feedButtons addObject:qb];
            [questionButtons addObject:qb];
            oy += 38.0;
        }

        AssistantPayloadButton *skipBtn = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
        skipBtn->payload = [[NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"cancel"] retain];
        [skipBtn setOutlined:YES];
        [skipBtn setTarget:self];
        [skipBtn setAction:@selector(questionOptionClicked:)];
        [skipBtn configure:@"Skip question" label:@"Skip" selected:NO palette:p];
        CGFloat sw = MAX(80.0, [skipBtn fittingSize].width);
        [skipBtn setFrame:NSMakeRect(laneX + 14.0, oy, sw, 32.0)];
        [feedDoc addSubview:skipBtn];
        [feedButtons addObject:skipBtn];
        questionSkipBtn = skipBtn;

        y += cardH + 16.0;
    }

    y = [self placeNowLine:t lane:NSMakeRect(laneX, y, laneW, 0)];
    [self endWork];
    [self removeUnusedCheckpointCards];
    feedContentHeight = y + 12.0;
    CGFloat minH = MAX(feedContentHeight, [feedScroll contentSize].height);
    [feedDoc setFrame:NSMakeRect(0, 0, viewW, minH)];
    // Fitting content can hide the scroller, which leaves more room than was measured above.
    NSSize room = [feedScroll contentSize];
    if (room.width > viewW || room.height > minH)
        [feedDoc setFrameSize:NSMakeSize(MAX(viewW, room.width), MAX(minH, room.height))];
    // The scroller has just appeared and took some of the width, or went away. Lay out once more beside it.
    if (room.width < viewW || (room.width > viewW && !feedWidened)) {
        feedWidened = feedWidened || room.width > viewW;
        feedOutdated = YES;
        return;
    }
    [feedDoc rebuildTranscriptAndRestoreThread:curThreadID previousRange:prevSelection];
    [self keepPlace];
    [feedDoc setNeedsDisplay:YES];
    NSString *approvalID = dictStr(pending, @"id");
    if ([approvalID length] && ![approvalID isEqualToString:shownApprovalID]) {
        CGFloat visible = NSHeight([[feedScroll contentView] bounds]);
        if (approvalHeight + 24.0 > visible) {
            // Taller than the window: start at the question, not at its buttons.
            stickToBottom = NO;
            [[feedScroll contentView] scrollToPoint:NSMakePoint(0.0, MAX(0.0, approvalTop - 12.0))];
            [feedScroll reflectScrolledClipView:[feedScroll contentView]];
            [jumpLatestBtn setHidden:NO];
        }
    }
    if (![approvalID isEqualToString:shownApprovalID ?: @""]) {
        [shownApprovalID release];
        shownApprovalID = [approvalID copy];
    }
    if (!readingZoomAnchor && stickToBottom && !feedDoc->trackingSelection && feedDoc->selRange.length == 0) {
        [self scrollToFeedBottom];
        [jumpLatestBtn setHidden:YES];
    }
    if (readingZoomAnchor) feedDoc->reading->inSight = NO;
    else [feedDoc->reading keepFocusInSight];
}

- (void)updateAttachmentChips:(NSDictionary *)thread palette:(LMPalette)palette {
    NSArray *items = dictArr(thread, @"attachments");
    NSString *tid = dictStr(thread, @"id");
    BOOL local = assistantIsLocal(thread);
    BOOL rebuild = ![tid isEqualToString:attachmentChipThread] || local != attachmentChipsAreLocal ||
        ![items isEqualToArray:attachmentChipItems];
    if (rebuild) {
        NSResponder *focus = [window firstResponder];
        if (attachmentChipsAreLocal && ([attachmentButtons containsObject:focus] ||
            [attachmentPreviewButtons containsObject:focus]))
            [window makeFirstResponder:[privacyLabel isHidden] ? composerText : nil];
        [attachmentChipThread release];
        attachmentChipThread = [tid copy];
        [attachmentChipItems release];
        attachmentChipItems = [items copy];
        attachmentChipsAreLocal = local;
        for (NSView *button in attachmentButtons) [button removeFromSuperview];
        for (NSView *button in attachmentPreviewButtons) [button removeFromSuperview];
        [attachmentButtons removeAllObjects];
        [attachmentPreviewButtons removeAllObjects];
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSDictionary *item = [items objectAtIndex:i];
        BOOL image = [dictStr(item, @"kind") isEqualToString:@"image"];
        NSString *title = dictStr(item, @"title");
        if (![title length]) title = image ? @"Screen Inspect" : @"Attached Context";
        NSString *label = dictStr(item, @"label");
        if (local) {
            NSString *source = [label length] && [dictStr(item, @"kind") isEqualToString:@"file"] &&
                ![dictStr(item, @"file_kind") isEqualToString:@"transcript"] ? label : title;
            NSString *type = image && !dictBool(thread, @"local_vision") ? @"OCR only" : assistantAttachmentType(item);
            label = [NSString stringWithFormat:@"%@ · %@", type, source];
        }
        else if (![label length]) label = image && ![title hasSuffix:@"PNG"]
            ? [NSString stringWithFormat:@"%@ · PNG", title] : title;

        AssistantPayloadButton *remove, *preview = nil;
        if (rebuild) {
            NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
                tid, @"thread_id", dictStr(item, @"id"), @"attachment_id", nil];
            remove = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
            remove->payload = [payload retain];
            [remove setTag:(NSInteger)i];
            [remove setIcon:LMIconClose];
            [remove setTonal:!local];
            [remove setOutlined:YES];
            [remove setTarget:self];
            [remove setAction:@selector(removeContextAttachment:)];
            if (local) {
                preview = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
                preview->payload = [payload retain];
                [preview setTag:(NSInteger)i];
                [preview setIcon:LMIconSearch];
                [preview setTonal:YES];
                [preview setOutlined:YES];
                [preview setTarget:self];
                [preview setAction:@selector(previewContextAttachment:)];
                [composerArea addSubview:preview];
                [attachmentPreviewButtons addObject:preview];
            }
            [composerArea addSubview:remove];
            [attachmentButtons addObject:remove];
        } else {
            remove = [attachmentButtons objectAtIndex:i];
            if (local) preview = [attachmentPreviewButtons objectAtIndex:i];
        }
        NSString *removeName = [@"Remove " stringByAppendingString:(local ? title : label)];
        [remove configure:removeName label:local ? @"" : label selected:NO palette:palette];
        [preview configure:[@"Preview " stringByAppendingString:label] label:label selected:NO palette:palette];
        if (local) {
            [remove setToolTip:removeName];
            [preview setToolTip:[preview command]];
        }
    }
}

// Before the first state there is no conversation to show and nothing to press.
- (void)showWaiting:(BOOL)waiting {
    [privacyLabel setStringValue:waiting ? @"Waiting for Assistant to start…" : AssistantHiddenText];
    [mcpStatusBtn setHidden:waiting];
    [modeBtn setHidden:waiting];
    awaitingState = waiting;
    if (!waiting) return;
    [privacyLabel setTextColor:LMRawColor(LMPaletteCurrent().mutedStrong)];
    [privacyLabel setHidden:NO];
    [sidebar setHidden:YES];
    [feedScroll setHidden:YES];
    [readingZoomButton setHidden:YES];
    [composerArea setHidden:YES];
    restoreComposerFocus = YES;
}

// What to do first with an agent, or what is left of its limits, after its name in the menu.
- (void)noteProviders {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    for (NSUInteger i = 0; i < [providerIDs count] && i < (NSUInteger)[providerChoice numberOfItems]; i++) {
        NSString *pid = [providerIDs objectAtIndex:i];
        NSDictionary *pr = [self providerForID:pid];
        NSString *auth = dictStr(pr, @"authState"), *note = nil;
        if ([auth isEqualToString:@"unavailable"]) note = @"Set Up…";
        else if ([auth isEqualToString:@"needs_login"]) note = @"Sign in";
        else if (!dictBool(pr, @"installed") || [auth isEqualToString:@"not_installed"]) note = @"Install";
        else note = usageMenuState(usageAgentNamed([self usage], pid), now);
        [[providerChoice itemAtIndex:(NSInteger)i] setRepresentedObject:note];
    }
    if ([providerChoice accessibilityExpanded]) [(NSView *)[window firstResponder] setNeedsDisplay:YES];
}

- (void)applyBrokerState:(NSDictionary *)state {
    if (!state) return;
    if (awaitingState) [self showWaiting:NO];
    syncingUI = YES;
    LMPalette p = LMPaletteCurrent();

    NSArray *threads = dictArr(state, @"threads");
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:[threads count]];
    NSMutableArray *titles = [NSMutableArray arrayWithCapacity:[threads count]];

    NSMutableDictionary *index = [NSMutableDictionary dictionaryWithCapacity:[threads count]];
    NSMutableArray *ordered = [NSMutableArray array], *archived = [NSMutableArray array];
    for (NSDictionary *t in threads) {
        [index setObject:t forKey:[NSNumber numberWithInteger:dictInt(t, @"numeric_id")]];
        [(dictBool(t, @"archived") ? archived : ordered) addObject:t];
        if ([restoringThreadID isEqual:dictStr(t, @"id")] && !dictBool(t, @"archived")) {
            [selectedThreadID release]; selectedThreadID = restoringThreadID; restoringThreadID = nil;
            stickToBottom = YES;
            restoreComposerFocus = YES;
        }
    }
    [tabsByNumber release]; tabsByNumber = [index retain];
    ordered = [NSMutableArray arrayWithArray:[self orderedTabs:ordered]];
    [ordered addObjectsFromArray:archived];
    NSDictionary *cur = [self currentThread];
    NSString *curID = dictStr(cur, @"id");
    // News from before New Tab was heard may still arrive. Settling on its conversation would hide the new one.
    if (tabsBeforeNew && [curID length] && ![tabsBeforeNew containsObject:curID]) {
        [tabsBeforeNew release]; tabsBeforeNew = nil;
    }
    if (!tabsBeforeNew && [curID length] && (!selectedThreadID || ![selectedThreadID isEqualToString:curID])) {
        [selectedThreadID release];
        selectedThreadID = [curID copy];
    }
    NSInteger selectedNum = cur ? dictInt(cur, @"numeric_id") : 0;

    for (NSDictionary *t in ordered) {
        NSInteger num = dictInt(t, @"numeric_id");
        NSString *baseTitle = dictStr(t, @"title");
        if (![baseTitle length]) baseTitle = @"New Thread";
        [ids addObject:[NSNumber numberWithInteger:num]];
        [titles addObject:dictBool(t, @"favorite") ? [@"★ " stringByAppendingString:baseTitle] : baseTitle];
    }
    if ([ids count]) {
        [sidebar setIDs:ids titles:titles selected:selectedNum];
    }

    // Hide the presentation, keeping the thread, draft and Safe Mode lock intact.
    BOOL hidden = dictBool(state, @"hide_conversations");
    [self readCurrentChat:state];
    if (hidden && [privacyLabel isHidden]) {
        [scheduleReview release]; scheduleReview = nil;
        worktreeRequest = 0;
        teamRequest = 0;
        [teamArgs release]; teamArgs = nil;
        [teamCatalog release]; teamCatalog = nil;
        LMReview *review = [LMReview activeIn:window];
        if ([review isKindOfClass:[AssistantAttachmentReview class]]) [review setHidden:YES];
        [LMReview cancelActiveIn:window];
        [self dismissSuggestions];
        if ([sidebar isSearching]) [sidebar endSearch];
        restoreComposerFocus = [window firstResponder] == composerText;
        [window makeFirstResponder:nil];
    }
    [privacyLabel setHidden:!hidden];
    [privacyLabel setTextColor:LMRawColor(p.mutedStrong)];
    [sidebar setHidden:hidden];
    [feedScroll setHidden:hidden];
    [composerArea setHidden:hidden];
    LMReview *activeReview = [LMReview activeIn:window];
    if ([activeReview isKindOfClass:[AssistantAttachmentReview class]] &&
        ![(AssistantAttachmentReview *)activeReview matchesThread:cur])
        [activeReview cancel:self];
    if (!hidden && restoreComposerFocus) {
        restoreComposerFocus = NO;
        [window makeFirstResponder:composerText];
    }
    NSString *winTitle = !hidden && cur ? dictStr(cur, @"title") : @"";
    [window setTitle:[winTitle length] ? [NSString stringWithFormat:@"%@ — Assistant", winTitle] : @"Assistant"];

    // Update Provider Selector
    NSArray *provs = dictArr(state, @"providers");
    NSMutableArray *pIDs = [NSMutableArray arrayWithCapacity:[provs count]];
    [providerChoice removeAllItems];
    NSString *curProv = dictStr(cur, @"provider");
    NSInteger selIdx = 0;
    for (NSUInteger i = 0; i < [provs count]; i++) {
        NSDictionary *pr = [provs objectAtIndex:i];
        NSString *pid = dictStr(pr, @"id");
        NSString *pname = dictStr(pr, @"name");
        [pIDs addObject:pid];
        [providerChoice addItemWithTitle:[pname length] ? pname : pid];
        if ([pid isEqualToString:curProv]) selIdx = (NSInteger)i;
    }
    [providerIDs release];
    providerIDs = [pIDs retain];
    [self noteProviders];
    if ([providerChoice numberOfItems] > 0) {
        [providerChoice selectItemAtIndex:selIdx];
    }

    // Update Model & Reasoning Effort Selectors for Selected Provider (grouped by family)
    NSDictionary *selProv = ([provs count] && selIdx >= 0 && (NSUInteger)selIdx < [provs count])
        ? [provs objectAtIndex:(NSUInteger)selIdx] : nil;
    NSArray *models = dictArr(selProv, @"models");
    NSMutableSet *distinctGroups = [NSMutableSet set];
    for (NSDictionary *mObj in models) {
        NSString *g = dictStr(mObj, @"group");
        if ([g length]) [distinctGroups addObject:g];
    }
    BOOL showGroupHeaders = ([distinctGroups count] > 1);

    NSMutableArray *mIDs = [NSMutableArray arrayWithCapacity:[models count] + [distinctGroups count]];
    [modelChoice setAutoenablesItems:NO];
    [modelChoice removeAllItems];
    [[modelChoice menu] setAutoenablesItems:NO];
    NSString *curModel = dictStr(cur, @"model");
    if (![curModel length]) curModel = dictStr(selProv, @"defaultModel");
    NSInteger selMenuIdx = -1;
    NSDictionary *selModelObj = nil;
    NSString *lastGroup = @"";

    for (NSUInteger mi = 0; mi < [models count]; mi++) {
        NSDictionary *mObj = [models objectAtIndex:mi];
        NSString *mid = dictStr(mObj, @"id");
        NSString *mlbl = dictStr(mObj, @"label");
        NSString *grp = dictStr(mObj, @"group");
        if (![mid length]) continue;

        if (showGroupHeaders && [grp length] && ![grp isEqualToString:lastGroup]) {
            NSMenuItem *hdr = [[[NSMenuItem alloc] initWithTitle:grp action:NULL keyEquivalent:@""] autorelease];
            [[modelChoice menu] addItem:hdr];
            [hdr setEnabled:NO];
            [mIDs addObject:@""];
            lastGroup = grp;
        }

        NSMenuItem *mItem = [[[NSMenuItem alloc] initWithTitle:([mlbl length] ? mlbl : mid)
                                                        action:NULL
                                                 keyEquivalent:@""] autorelease];
        [[modelChoice menu] addItem:mItem];
        [mIDs addObject:mid];
        if ([mid isEqualToString:curModel] || selMenuIdx < 0) {
            if ([mid isEqualToString:curModel] || !selModelObj) {
                selMenuIdx = (NSInteger)([mIDs count] - 1);
                selModelObj = mObj;
            }
        }
    }
    BOOL inference = [dictStr(selProv, @"protocol") isEqual:@"inference"];
    if (inference && [curModel length] && ![mIDs containsObject:curModel]) {
        [modelChoice addItemWithTitle:dictStr(cur, @"model_label")];
        selMenuIdx = [mIDs count];
        [mIDs addObject:@""];
    }
    BOOL canChoose = cur && !dictBool(cur, @"busy") && !dictBool(cur, @"running") && !dictSub(cur, @"pending_approval") && !dictSub(cur, @"pending_question");
    [providerChoice setEnabled:canChoose];
    [modelChoice setEnabled:canChoose];
    [effortChoice setEnabled:canChoose];
    [modelIDs release];
    modelIDs = [mIDs retain];
    if (selMenuIdx >= 0 && selMenuIdx < [modelChoice numberOfItems]) {
        [modelChoice setHidden:NO];
        [modelChoice selectItemAtIndex:selMenuIdx];
    } else {
        [modelChoice setHidden:YES];
    }
    for (NSUInteger idx = 0; idx < [mIDs count] && (NSInteger)idx < [modelChoice numberOfItems]; idx++) {
        if (![[mIDs objectAtIndex:idx] length]) {
            [[modelChoice itemAtIndex:(NSInteger)idx] setEnabled:NO];
        }
    }

    NSArray *efforts = dictArr(selModelObj, @"efforts");
    NSMutableArray *eIDs = [NSMutableArray arrayWithCapacity:[efforts count]];
    [effortChoice removeAllItems];
    NSString *curEffort = [dictStr(cur, @"effort") lowercaseString];
    if (![curEffort length]) curEffort = [dictStr(selModelObj, @"defaultEffort") lowercaseString];
    NSInteger selEffIdx = 0;
    for (NSUInteger ei = 0; ei < [efforts count]; ei++) {
        NSString *rawEff = [[efforts objectAtIndex:ei] description];
        NSString *lowEff = [rawEff lowercaseString];
        NSString *dispEff = [rawEff capitalizedString];
        if ([lowEff isEqualToString:@"xhigh"]) dispEff = @"XHigh";
        [eIDs addObject:lowEff];
        [effortChoice addItemWithTitle:dispEff];
        if ([lowEff isEqualToString:curEffort]) selEffIdx = (NSInteger)([eIDs count] - 1);
    }
    [effortIDs release];
    effortIDs = [eIDs retain];
    if ([effortIDs count] > 0) {
        [effortChoice setHidden:NO];
        [effortChoice selectItemAtIndex:selEffIdx];
    } else {
        [effortChoice setHidden:YES];
    }

    // What Assistant may do in open apps, in the words of its switch in System Settings, and the Safety Mode button
    BOOL mcpEnabled = dictBool(state, @"mcp_enabled");
    BOOL offline = [dictStr(selProv, @"id") isEqual:@"local"];
    BOOL modelsChip = [self chipManagesModels:selProv];
    [mcpStatusBtn setPrimary:!modelsChip && !mcpEnabled];
    [mcpStatusBtn setOutlined:modelsChip || mcpEnabled];
    [mcpStatusBtn setTonal:modelsChip || mcpEnabled];
    [mcpStatusBtn configure:modelsChip ? @"Manage models and services" : !mcpEnabled ? @"Let Assistant work with open apps & windows"
                                   : offline ? @"Open settings for apps, windows and models" : @"Open settings for working with apps & windows"
                      label:modelsChip ? @"Models…" : mcpEnabled ? @"Apps · On" : @"Apps · Turn On"
                   selected:NO
                    palette:p];

    BOOL fullAcc = [dictStr(cur, @"mode") isEqualToString:@"full_access"];
    [modeBtn setHidden:inference];
    [modeBtn setDestructive:fullAcc];
    [modeBtn setOutlined:YES];
    [modeBtn setTonal:!fullAcc];
    [modeBtn configure:fullAcc ? @"Return thread to Safe Mode" : @"Enable Full Access (Unsupervised Mode)…"
                 label:fullAcc ? @"Full Access · Lock" : @"Safe Mode"
              selected:fullAcc
               palette:p];

    [self updateUsage:p];
    [threadsButton configure:@"Thread actions" label:@"Threads" selected:NO palette:p];
    [gitButton configure:@"Git & Worktrees" label:@"Git" selected:NO palette:p];
    if (hidden || ![curID isEqual:lastSyncedDraftThreadID] || ![dictArr(cur, @"attached_folders") containsObject:gitPath ?: @""]) {
        gitRequest = 0;
        if (gitSheet && gitSheet == [LMReview activeIn:window]) [gitSheet cancel:self];
    }

    // Update Attached Folder Chips
    for (NSButton *b in folderButtons) [b removeFromSuperview];
    [folderButtons removeAllObjects];
    NSArray *folders = dictArr(cur, @"attached_folders");
    if (![folders count] && !fullAcc && (!inference || (offline && !dictBool(cur, @"local_pictures_only")))) {
        LMBarButton *scratchChip = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [scratchChip setIcon:LMIconFolder];
        [scratchChip setOutlined:YES];
        [scratchChip setTarget:self];
        [scratchChip setAction:@selector(attachFolderDialog:)];
        [scratchChip setToolTip:dictStr(cur, @"cwd")];
        [scratchChip configure:@"Isolated scratch folder (click to attach a project folder)"
                         label:@"Scratch"
                      selected:NO
                       palette:p];
        [scopeBar addSubview:scratchChip];
        [folderButtons addObject:scratchChip];
    } else {
        for (NSString *fp in folders) {
            LMBarButton *fb = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [fb setIcon:LMIconClose];
            [fb setOutlined:YES];
            [fb setTarget:self];
            [fb setAction:@selector(removeAttachedFolder:)];
            [fb setToolTip:fp];
            [fb configure:fp label:displayFolderLabel(fp) selected:NO palette:p];
            [scopeBar addSubview:fb];
            [folderButtons addObject:fb];
        }
    }

    if (agentSheet && agentSheet == [LMReview activeIn:window] && !hidden) [self refreshAgents:agentSheet];
    [self updateAttachmentChips:cur palette:p];

    // Sync Draft Text when switching threads or when broker injects a Super+/ prompt
    NSString *brokerDraft = dictStr(cur, @"draft_text");
    BOOL switchedThread = ![curID isEqualToString:(lastSyncedDraftThreadID ?: @"")];
    NSInteger draftRevision = dictInt(cur, @"draft_revision");
    BOOL expanded = !switchedThread && draftRevision != lastDraftRevision;
    lastDraftRevision = draftRevision;
    if (switchedThread || expanded || ([brokerDraft length] && ![[composerText string] length])) {
        [composerText setString:brokerDraft];
        [lastSyncedDraftThreadID release];
        lastSyncedDraftThreadID = [curID copy];
        NSRange topic = expanded ? [brokerDraft rangeOfString:@"[topic]"] : NSMakeRange(NSNotFound, 0);
        if (topic.location == NSNotFound) topic = NSMakeRange([brokerDraft length], 0);
        [composerText setSelectedRange:topic];
        [composerText scrollRangeToVisible:topic];
        [composerText setNeedsDisplay:YES];
        [self updateSuggestions];
    }
    // While a turn runs, its status appears in the conversation instead.
    [self setNotice:[self voiceNotice] ?: (dictBool(cur, @"running") ? nil
        : (assistantLocalImageNotice(cur) ?: dictStr(cur, @"status")))];
    if ([dictStr(cur, @"queued") length])
        [self setNotice:@"Follow-up queued. Choose Threads → Edit or Cancel Follow-up to return it to the draft."];
    else if (![noticeText length] && [dictStr(cur, @"ci_status") length]) [self setNotice:dictStr(cur, @"ci_status")];
    else if (![noticeText length] && [dictStr(cur, @"worktree_branch") length]) {
        for (NSDictionary *other in threads) {
            if (other != cur && ![curID isEqual:dictStr(other, @"id")] && !dictBool(other, @"archived")
                && [folders containsObject:dictStr(other, @"cwd")]) {
                [self setNotice:@"Another thread shares this folder. Use a worktree for independent edits."];
                break;
            }
        }
    }
    [self updateVoiceButton];

    [self updateSendButtonForThread:cur];
    syncingUI = NO;

    [self layoutInterface];
    [self rebuildFeedFromThread:cur];
    if (hidden) [jumpLatestBtn setHidden:YES];
    // State arrives between input events. Tell assistive technology that the controls changed.
    [window update];
}
@end

// Turn checkpoint cards outlive a feed rebuild, so focus, scrolling and an open diff survive it.
@implementation AssistantWindowController (Checkpoints)
- (AssistantCheckpointCard *)checkpointCardForMessage:(NSString *)mid {
    return [mid length] ? [checkpointCards objectForKey:mid] : nil;
}
- (CGFloat)placeCheckpointForMessage:(NSDictionary *)m thread:(NSString *)tid at:(NSPoint)origin width:(CGFloat)width {
    NSDictionary *info = dictSub(m, @"checkpoint");
    NSString *mid = dictStr(m, @"id");
    if (dictInt(info, @"files_changed") <= 0 || ![mid length]) return 0.0;
    AssistantCheckpointCard *card = [self checkpointCardForMessage:mid];
    if (!card) {
        if (!checkpointCards) checkpointCards = [NSMutableDictionary new];
        card = [[[AssistantCheckpointCard alloc] initWithOwner:self message:mid thread:tid] autorelease];
        [checkpointCards setObject:card forKey:mid];
        [feedDoc addSubview:card];
    }
    return [card showCheckpoint:info at:NSMakePoint(origin.x, origin.y + 8.0) width:width scale:[feedDoc readingScale]] + 8.0;
}
- (void)removeUnusedCheckpointCards {
    for (NSString *mid in [checkpointCards allKeys]) {
        AssistantCheckpointCard *card = [checkpointCards objectForKey:mid];
        if (!card->placed) {
            [card->disclosure invalidate];
            card->owner = nil;
            [card removeFromSuperview];
            [checkpointCards removeObjectForKey:mid];
        } else card->placed = NO;
    }
}
- (void)checkpointCard:(AssistantCheckpointCard *)card moved:(CGFloat)delta below:(CGFloat)bottom {
    for (AssistantFeedCard *c in feedDoc->cards) {
        if (NSMinY(c->frame) < bottom) continue;
        c->frame.origin.y += delta;
        c->bodyRect.origin.y += delta;
    }
    for (NSView *v in [feedDoc subviews])
        if (v != card && NSMinY([v frame]) >= bottom)
            [v setFrameOrigin:NSMakePoint(NSMinX([v frame]), NSMinY([v frame]) + delta)];
    feedContentHeight += delta;
    [feedDoc setFrameSize:NSMakeSize(NSWidth([feedDoc frame]), MAX(feedContentHeight, [feedScroll contentSize].height))];
    // The vertical scroller may have come or gone. The margin beside the lane covers its width.
    NSSize room = [feedScroll contentSize];
    if (room.width != NSWidth([feedDoc frame])) [feedDoc setFrameSize:NSMakeSize(room.width, MAX(feedContentHeight, room.height))];
    [feedDoc setNeedsDisplay:YES];
    [window invalidateCursorRectsForView:feedDoc];
    [self feedClipBoundsChanged:nil];  // reading a diff is not following the newest message
}
- (void)checkpointCardSettled:(AssistantCheckpointCard *)card {
    CGFloat lane = assistantLaneWidth([feedScroll contentSize].width, [feedDoc readingScale]);
    if (card->laidOutWidth != lane) [self rebuildFeedFromThread:[self currentThread]];
    if (!card->revealing) return;
    card->revealing = NO;  // bring the actions and the first file into view, once
    CGFloat visible = [feedScroll contentSize].height;
    if (![card->previews count]) visible = MIN(200.0, visible);
    [card scrollRectToVisible:NSMakeRect(0, 0, NSWidth([card frame]), MIN(NSHeight([card frame]), visible))];
}
- (void)sendCheckpointOp:(NSString *)op card:(AssistantCheckpointCard *)card key:(NSString *)key value:(id)value {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        op, @"op", card->threadID, @"thread_id", card->messageID, @"message_id", value, key, nil]];
}
- (void)checkpointCard:(AssistantCheckpointCard *)card perform:(NSString *)verb path:(NSString *)path {
    if ([LMReview activeIn:window]) return;
    if ([verb isEqual:@"load"]) [self sendCheckpointOp:@"get_checkpoint" card:card key:nil value:nil];
    else if ([verb isEqual:@"open"]) [self sendCheckpointOp:@"open_checkpoint_file" card:card key:@"path" value:path ?: @""];
    else if ([verb isEqual:@"revert"]) {
        [revertMessageID release];
        revertMessageID = [card->messageID copy];
        [self sendCheckpointOp:@"check_revert_turn" card:card key:nil value:nil];
    }
}
- (BOOL)checkpointReply:(NSDictionary *)reply {
    NSString *op = dictStr(reply, @"op");
    if (![[NSArray arrayWithObjects:@"get_checkpoint", @"open_checkpoint_file", @"check_revert_turn",
                                    @"revert_turn_changes", nil] containsObject:op]) return NO;
    NSString *mid = dictStr(reply, @"message_id");
    NSDictionary *result = dictSub(reply, @"result");
    AssistantCheckpointCard *card = [self checkpointCardForMessage:mid];
    if (!card) return YES;
    if ([op isEqual:@"get_checkpoint"]) {
        if (dictBool(result, @"ok")) {
            [card->previews release];
            card->previews = [dictSub(result, @"previews") copy];
            [card showDiffs:dictArr(result, @"diffs") patch:dictStr(result, @"patch")];
        }
        else if (!card->diffs && [card->toggle isExpanded]) [card toggleDetail:nil];
        [self changesReviewCheckpointLoaded:card];
    } else if ([op isEqual:@"check_revert_turn"] && [mid isEqual:revertMessageID]) {
        if (dictBool(result, @"ok")) [self presentRevertReview:result];
        else { [revertMessageID release]; revertMessageID = nil; }
    } else if ([op isEqual:@"revert_turn_changes"] && dictBool(result, @"ok")) {
        NSInteger n = dictInt(result, @"files_restored");
        LMAnnounce(card, [NSString stringWithFormat:@"%@ restored", assistantFileCount(n)]);
    }
    return YES;
}
- (void)presentRevertReview:(NSDictionary *)result {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSArray *edited = dictArr(result, @"external_edits"), *stuck = dictArr(result, @"unrevertable");
    if (!dictBool(result, @"can_revert")) {
        [self setNotice:@"These files can no longer be restored."];
        return;
    }
    NSInteger count = dictInt(result, @"files_changed") - (NSInteger)[stuck count];
    NSMutableString *why = [NSMutableString stringWithString:
        @"Any edits made during this turn will be discarded. This can’t be undone."];
    for (NSArray *group in [NSArray arrayWithObjects:edited, stuck, nil]) {
        if (![group count]) continue;
        NSUInteger named = MIN([group count], (NSUInteger)4);
        NSString *names = [[group subarrayWithRange:NSMakeRange(0, named)] componentsJoinedByString:@", "];
        if ([group count] > named) names = [names stringByAppendingFormat:@" and %lu more", (unsigned long)([group count] - named)];
        [why appendFormat:group == edited ? @"\n\nEdited after this turn: %@. Nothing is restored unless you choose to overwrite these edits too."
                                          : @"\n\nCan’t be restored and will stay as now: %@.", names];
    }
    LMReview *sheet = [LMReview presentIn:window header:[self headerInset]
        title:[NSString stringWithFormat:@"Restore %@ to %@ state before this turn?", assistantFileCount(count), count == 1 ? @"its" : @"their"]
        explanation:why confirm:@"Revert Changes" target:self action:@selector(revertReviewFinished:)];
    // The sheet's checkbox draws one line, so the explanation above says which edits.
    if ([edited count]) [sheet offerOption:@"Also overwrite later edits"];
}
- (void)revertReviewFinished:(LMReview *)sheet {
    AssistantCheckpointCard *card = [[[self checkpointCardForMessage:revertMessageID] retain] autorelease];
    [revertMessageID release];
    revertMessageID = nil;
    if ([sheet confirmed] && card)
        [self sendCheckpointOp:@"revert_turn_changes" card:card key:@"allow_overwrite_external"
                         value:[NSNumber numberWithBool:[sheet optionChecked]]];
}

// Test hooks over org.lumenstep.MCP, for the newest card.
- (AssistantCheckpointCard *)newestCheckpointCard {
    for (NSDictionary *m in [dictArr([self currentThread], @"messages") reverseObjectEnumerator]) {
        AssistantCheckpointCard *card = [self checkpointCardForMessage:dictStr(m, @"id")];
        if (card) return card;
    }
    return nil;
}
- (NSDictionary *)checkpointContext {
    AssistantCheckpointCard *card = [self newestCheckpointCard];
    if (!card) return [NSDictionary dictionary];
    NSMutableArray *labels = [NSMutableArray array];
    for (LMBarButton *b in card->actions)
        if ([b isEnabled] && ![b isHiddenOrHasHiddenAncestor]) [labels addObject:[b accessibilityLabel]];
    return [NSDictionary dictionaryWithObjectsAndKeys:[card->toggle accessibilityLabel], @"summary",
        [NSNumber numberWithBool:[card->toggle isExpanded]], @"expanded",
        [NSNumber numberWithBool:[card->disclosure isRunning]], @"moving",
        [NSNumber numberWithDouble:NSHeight([card frame])], @"height",
        [NSNumber numberWithDouble:NSMinY([[feedScroll contentView] bounds])], @"scroll",
        labels, @"actions", nil];
}
- (BOOL)performCheckpointAction:(NSString *)verb {
    AssistantCheckpointCard *card = [self newestCheckpointCard];
    NSButton *b = [verb isEqual:@"toggle"] ? card->toggle : [card actionNamed:verb];
    if (![b isEnabled] || [b isHiddenOrHasHiddenAncestor]) return NO;
    [b performClick:nil];
    return YES;
}
@end

// ============================================================================
// Application Delegate, Global Menus & Live MCP Introspection Bridge
// ============================================================================

@implementation AssistantAppDelegate
- (id)init {
    if ((self = [super init])) {
        controllers = [NSMutableArray new];
    }
    return self;
}
- (void)dealloc {
    [clock invalidate];
    [clock release];
    [controllers release];
    [super dealloc];
}

- (void)installMainMenu {
    // Match processName initially so GNUstep does not prepend a duplicate application menu.
    NSString *procName = [[NSProcessInfo processInfo] processName];
    NSMenu *bar = [[[NSMenu alloc] initWithTitle:procName] autorelease];

    NSMenu *appMenu = LMSubmenu(bar, procName);
    [[appMenu addItemWithTitle:@"Actions & AI Settings…" action:@selector(openSettingsActions:) keyEquivalent:@","]
        setTarget:self];
    [[appMenu addItemWithTitle:@"Usage…" action:@selector(openUsage:) keyEquivalent:@""] setTarget:self];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [[appMenu addItemWithTitle:@"Quit Assistant" action:@selector(terminate:) keyEquivalent:@"q"]
        setTarget:NSApp];

    NSMenu *fileMenu = LMSubmenu(bar, @"File");
    [fileMenu addItemWithTitle:@"New Thread" action:@selector(newTab:) keyEquivalent:@"n"];
    [fileMenu addItemWithTitle:@"Attach File…" action:@selector(attachFileDialog:) keyEquivalent:@"o"];
    [fileMenu addItemWithTitle:@"Attach Folder…" action:@selector(attachFolderDialog:) keyEquivalent:@"O"];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Export Markdown…" action:@selector(exportMarkdown:) keyEquivalent:@"E"];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *editMenu = LMSubmenu(bar, @"Edit");
    [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [editMenu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenu addItem:[NSMenuItem separatorItem]];
    [editMenu addItemWithTitle:@"Search Threads" action:@selector(searchThreadsMenu:) keyEquivalent:@"A"];

    NSMenu *viewMenu = LMSubmenu(bar, @"View");
    [viewMenu addItemWithTitle:@"Toggle Sidebar" action:@selector(toggleSidebar:) keyEquivalent:@"b"];
    [viewMenu addItemWithTitle:@"Reset Sidebar" action:@selector(resetSidebar:) keyEquivalent:@""];
    [viewMenu addItem:[NSMenuItem separatorItem]];
    [[viewMenu addItemWithTitle:@"Zoom In" action:@selector(zoomReadingIn:) keyEquivalent:@"="] setTarget:self];
    [[viewMenu addItemWithTitle:@"Zoom Out" action:@selector(zoomReadingOut:) keyEquivalent:@"-"] setTarget:self];
    [[viewMenu addItemWithTitle:@"Reset Zoom" action:@selector(resetReadingZoom:) keyEquivalent:@"0"] setTarget:self];

    NSMenu *threadMenu = LMSubmenu(bar, @"Thread");
    [threadMenu addItemWithTitle:@"Thread Actions…" action:@selector(showThreads:) keyEquivalent:@"K"];
    [threadMenu addItemWithTitle:@"Organize Thread…" action:@selector(organizeThread:) keyEquivalent:@"J"];
    [threadMenu addItemWithTitle:@"New Thread in Worktree…" action:@selector(newThreadInWorktree:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Merge Worktree…" action:@selector(mergeAssistantWorktree:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Remove Worktree…" action:@selector(cleanupAssistantWorktree:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Copy Worktree Branch" action:@selector(copyWorktreeBranch:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Copy Worktree Path" action:@selector(copyWorktreePath:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Review Last Turn…" action:@selector(showChangesReview:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Review Since Start…" action:@selector(showHistoryReview:) keyEquivalent:@"R"];
    [threadMenu addItemWithTitle:@"Start Coding Team…" action:@selector(startCodingTeam:) keyEquivalent:@"I"];
    [threadMenu addItemWithTitle:@"Schedule…" action:@selector(scheduleDraft:) keyEquivalent:@"P"];
    [threadMenu addItemWithTitle:@"Ask a Team…" action:@selector(askTeam:) keyEquivalent:@"T"];
    [threadMenu addItemWithTitle:@"Agents…" action:@selector(showAgents:) keyEquivalent:@"M"];
    [threadMenu addItemWithTitle:@"Send / Stop" action:@selector(sendOrStop:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Dictate Prompt" action:@selector(dictatePrompt:) keyEquivalent:@"D"];
    [threadMenu addItemWithTitle:@"Git & Worktrees…" action:@selector(showGit:) keyEquivalent:@"G"];
    [threadMenu addItemWithTitle:@"Archive Thread" action:@selector(archiveThread:) keyEquivalent:@"Y"];
    [threadMenu addItemWithTitle:@"Delete Thread…" action:@selector(deleteThread:) keyEquivalent:@""];
    [threadMenu addItemWithTitle:@"Branch Conversation" action:@selector(branchConversation:) keyEquivalent:@"B"];
    [threadMenu addItemWithTitle:@"Toggle Full Access…" action:@selector(toggleSafetyMode:) keyEquivalent:@""];

    NSMenu *winMenu = LMSubmenu(bar, @"Window");
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Open Beside" action:@selector(openBeside:) keyEquivalent:@""];

    [NSApp setMainMenu:bar];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Assistant"];
    [NSApp setWindowsMenu:winMenu];
}

- (void)applicationWillFinishLaunching:(NSNotification *)note {
    [[LMLifetime shared] handleTerminationOnMainThread];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self installMainMenu];
    AssistantBrokerClient *client = [AssistantBrokerClient shared];
    client->delegate = self;
    [client ensureConnected];
    [client pollIncoming];
    [self updateClock];
    // The broker answers at once with what the window shows. Without it, say so soon instead of showing nothing.
    awaitingState = YES;
    if (client->state || client->sockFD < 0) [self openFirstWindow];
    else [self performSelector:@selector(openFirstWindow) withObject:nil afterDelay:1];
}

- (void)openFirstWindow {
    if (!awaitingState) return;
    awaitingState = NO;
    if (![controllers count]) [self openWindowWithThreadID:nil beside:nil];
}

- (BOOL)isRecording {
    return [dictStr(dictSub([AssistantBrokerClient shared]->state, @"voice"), @"state") isEqualToString:@"recording"];
}

// The broker's messages wake the app. A clock is only needed to look for a broker that is not there, and to count
// the seconds of a recording.
- (void)updateClock {
    BOOL needed = [AssistantBrokerClient shared]->sockFD < 0 || [self isRecording];
    if (needed == (clock != nil)) return;
    if (needed) {
        clock = [[NSTimer scheduledTimerWithTimeInterval:0.2 target:self selector:@selector(clockTick:)
                                                userInfo:nil repeats:YES] retain];
        return;
    }
    [clock invalidate];
    [clock release];
    clock = nil;
}

- (void)clockTick:(NSTimer *)timer {
    [[AssistantBrokerClient shared] pollIncoming];
    if (![self isRecording]) return;
    NSInteger second = (NSInteger)([NSDate timeIntervalSinceReferenceDate] - voiceStarted);
    if (second == voiceSecond) return;
    voiceSecond = second;
    for (AssistantWindowController *c in controllers) [c updateVoiceButton];
}

- (void)brokerDidReply:(NSDictionary *)reply {
    for (AssistantWindowController *c in [[controllers copy] autorelease]) [c brokerDidReply:reply];
}

- (AssistantWindowController *)primaryController {
    NSWindow *keyWin = [NSApp keyWindow];
    for (AssistantWindowController *c in controllers) {
        if (c->window == keyWin) return c;
    }
    return [controllers count] ? [controllers objectAtIndex:0] : nil;
}

- (AssistantWindowController *)openWindowWithThreadID:(NSString *)threadID beside:(NSWindow *)sourceWin {
    AssistantWindowController *ctrl = [[[AssistantWindowController alloc] initWithThreadID:threadID] autorelease];
    [controllers addObject:ctrl];
    if (!sourceWin) {
        [ctrl->window center];
    }
    [ctrl->window makeKeyAndOrderFront:nil];
    if (sourceWin) {
        LMPlaceBeside(sourceWin, ctrl->window, [ctrl->root userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft);
    }
    [NSApp activateIgnoringOtherApps:YES];
    if ([ctrl->privacyLabel isHidden]) [ctrl->window makeFirstResponder:ctrl->composerText];
    return ctrl;
}

- (void)controllerDidClose:(AssistantWindowController *)ctrl {
    [ctrl retain];
    [controllers removeObjectIdenticalTo:ctrl];
    [ctrl autorelease];
    [self watchUsage];
}

- (void)openUsage:(id)sender { [[self primaryController] showUsage:sender]; }

// The broker reads the agents' limits now and then while a window of ours can be seen, and rests otherwise.
- (void)watchUsage {
    BOOL on = NO;
    for (AssistantWindowController *c in controllers) on |= [c->usageClock isSeen];
    if (on == usageWatched) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"usage_watch", @"op",
        [NSNumber numberWithBool:on], @"on", nil]];
    usageWatched = on;
}

- (void)brokerDidUpdateState:(NSDictionary *)newState raiseWindow:(BOOL)shouldRaise {
    voiceStarted = [NSDate timeIntervalSinceReferenceDate]
        - dictNum(dictSub(newState, @"voice"), @"elapsed");
    [self updateClock];
    [self openFirstWindow];
    if (![controllers count] && shouldRaise) {
        [self openWindowWithThreadID:dictStr(newState, @"active_thread_id") beside:nil];
    }
    for (AssistantWindowController *c in [[controllers copy] autorelease]) {
        [c applyBrokerState:newState];
    }
    if (shouldRaise) {
        AssistantWindowController *primary = [self primaryController];
        if (primary) {
            NSString *activeID = dictStr(newState, @"active_thread_id");
            if ([activeID length]) {
                [primary->selectedThreadID release];
                primary->selectedThreadID = [activeID copy];
                [primary->tabsBeforeNew release]; primary->tabsBeforeNew = nil;
                [primary applyBrokerState:newState];
            }
            [primary->window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
            if ([primary->privacyLabel isHidden])
                [primary->window makeFirstResponder:primary->composerText];
        }
    }
}

- (void)openSettingsActions:(id)sender {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"open_settings" forKey:@"op"]];
}

- (void)zoomReadingIn:(id)sender { [[self primaryController] zoomReadingIn:sender]; }
- (void)zoomReadingOut:(id)sender { [[self primaryController] zoomReadingOut:sender]; }
- (void)resetReadingZoom:(id)sender { [[self primaryController] resetReadingZoom:sender]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = [item action];
    if (sel_isEqual(action, @selector(zoomReadingIn:)) ||
        sel_isEqual(action, @selector(zoomReadingOut:)) ||
        sel_isEqual(action, @selector(resetReadingZoom:)))
        return [[self primaryController] validateMenuItem:item];
    return YES;
}

- (void)searchThreadsMenu:(id)sender {
    AssistantWindowController *c = [self primaryController];
    if (c && c->sidebar) [c->sidebar searchTabs:sender];
}

- (void)lumenActivateWithOptions:(NSDictionary *)opts {
    if (![controllers count]) {
        [self openWindowWithThreadID:nil beside:nil];
        return;
    }
    AssistantWindowController *c = [self primaryController];
    if (c) {
        [c->window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
}

- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)act options:(NSDictionary *)opts {
    [self lumenActivateWithOptions:opts];
    AssistantWindowController *c = [self primaryController];
    if (!c) return;
    NSMutableArray *paths = [NSMutableArray array];
    for (id item in urls) {
        NSString *path = [item isKindOfClass:[NSURL class]] ? [(NSURL *)item path] : item;
        if ([path isKindOfClass:[NSString class]] && [path length]) [paths addObject:path];
    }
    [c acceptDroppedPaths:paths];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (forceTerminate) return NSTerminateNow;
    NSArray *threads = dictArr([AssistantBrokerClient shared]->state, @"threads");
    NSUInteger runningCount = 0;
    for (NSDictionary *t in threads) {
        if (dictBool(t, @"running")) runningCount++;
    }
    if (runningCount == 0) {
        return NSTerminateNow;
    }
    AssistantWindowController *c = [self primaryController];
    // Purposeful Lifetime exits the UI after the last window closes. The broker keeps working.
    if (!c) return NSTerminateNow;
    if ([LMReview activeIn:c->window]) return NSTerminateCancel;
    [[LMReview presentIn:c->window
                 header:[c headerInset]
                  title:(runningCount == 1 ? @"Pause active Assistant turn and quit?"
                                           : [NSString stringWithFormat:@"Pause %lu active Assistant turns and quit?", (unsigned long)runningCount])
            explanation:@"Closing the window with Ctrl+W leaves active turns running in Live Activities. When you reopen Assistant, it resumes turns it can safely continue."
                confirm:@"Pause and Quit"
                 target:self
                 action:@selector(quitReviewFinished:)] setConstructive:YES];
    return NSTerminateCancel;
}

- (void)quitReviewFinished:(LMReview *)sheet {
    if (![sheet confirmed]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObject:@"pause_all_and_quit" forKey:@"op"]];
    forceTerminate = YES;
    [NSApp terminate:nil];
}

// --- Live D-Bus org.lumenstep.MCP Introspection & Test Hooks ---

- (NSDictionary *)lumenMCPContext {
    AssistantWindowController *c = [self primaryController];
    NSDictionary *t = c ? [c currentThread] : nil;
    LMReview *rev = c ? [LMReview activeIn:c->window] : nil;
    NSInteger disabledHeaders = 0;
    if (c && c->modelChoice) {
        for (NSInteger mi = 0; mi < [c->modelChoice numberOfItems]; mi++) {
            if (![[c->modelChoice itemAtIndex:mi] isEnabled]) disabledHeaders++;
        }
    }
    NSDictionary *pendingQ = dictSub(t, @"pending_question");
    NSMutableArray *outcomeLabels = [NSMutableArray array], *toolChips = [NSMutableArray array];
    NSArray *msgs = dictArr(t, @"messages");
    if ([msgs count] > 0) {
        NSDictionary *lastM = [msgs lastObject];
        for (NSDictionary *oc in dictArr(lastM, @"outcomes")) {
            NSString *ol = dictStr(oc, @"label");
            if ([ol length]) [outcomeLabels addObject:ol];
        }
        for (NSDictionary *tl in dictArr(lastM, @"tools")) [toolChips addObject:toolChipWords(dictStr(tl, @"label"))];
    }
    BOOL listing = c && ![c->suggestionBox isHidden];
    BOOL mentions = listing && c->mentionStart != NSNotFound;
    NSMutableArray *attachmentLabels = [NSMutableArray array];
    if (c) {
        NSArray *labels = [c->attachmentPreviewButtons count] ? c->attachmentPreviewButtons : c->attachmentButtons;
        for (NSButton *ab in labels) {
            NSString *al = [ab title];
            if ([al length]) [attachmentLabels addObject:al];
        }
    }
    AssistantAttachmentReview *attachmentReview = [rev isKindOfClass:[AssistantAttachmentReview class]]
        ? (AssistantAttachmentReview *)rev : nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"LumenAssistant", @"app",
        [NSNumber numberWithUnsignedInteger:[controllers count]], @"window_count",
        [NSNumber numberWithInteger:disabledHeaders], @"disabled_model_headers",
        dictStr(t, @"id"), @"active_thread_id",
        dictStr(t, @"title"), @"thread_title",
        dictStr(t, @"provider"), @"provider",
        dictStr(t, @"model"), @"model",
        dictStr(t, @"model_label"), @"model_label",
        dictStr(t, @"effort"), @"effort",
        [NSNumber numberWithBool:c && [c->effortChoice isEnabled]], @"effort_enabled",
        dictStr(t, @"mode"), @"mode",
        dictStr(t, @"status"), @"status_text",
        [NSNumber numberWithBool:dictBool(t, @"running")], @"running",
        [NSNumber numberWithUnsignedInteger:[msgs count]], @"message_count",
        [NSNumber numberWithUnsignedInteger:[dictArr(t, @"attachments") count]], @"attachment_count",
        attachmentLabels, @"attachment_labels",
        [NSNumber numberWithBool:dictBool(t, @"local_vision")], @"local_vision",
        [NSNumber numberWithBool:(c && [c->sendStopBtn isEnabled])], @"send_button_enabled",
        [NSNumber numberWithBool:(attachmentReview && attachmentReview->thumbnail)], @"attachment_preview_has_image",
        [NSNumber numberWithBool:(attachmentReview && attachmentReview->excerpt)], @"attachment_preview_has_text",
        (listing && !mentions ? [c->suggestionList->items valueForKey:@"key"] : [NSArray array]), @"playbook_suggestions",
        (listing && !mentions ? c->suggestionList->selectedKey : @""), @"playbook_selected",
        (mentions ? [c->suggestionList->items valueForKey:@"spoken"] : [NSArray array]), @"mention_suggestions",
        (mentions ? dictStr([c->suggestionList selectedItem], @"spoken") : @""), @"mention_selected",
        dictStr(dictSub([AssistantBrokerClient shared]->state, @"voice"), @"state"), @"voice_state",
        (c ? ([c->voiceBtn title] ?: @"") : @""), @"voice_button_label",
        (c ? ([c->voiceBtn command] ?: @"") : @""), @"voice_button_help",
        [NSNumber numberWithBool:(c && [c->voiceBtn isEnabled])], @"voice_button_enabled",
        [NSNumber numberWithBool:(c && [c->window firstResponder] == c->composerText)], @"composer_focused",
        (c && c->noticeText ? c->noticeText : @""), @"notice_text",
        [NSNumber numberWithBool:(dictSub(t, @"pending_approval") != nil)], @"has_pending_approval",
        [NSNumber numberWithBool:(pendingQ != nil)], @"has_pending_question",
        dictStr(pendingQ, @"question"), @"pending_question_text",
        dictArr(pendingQ, @"options"), @"pending_question_options",
        dictArr(t, @"starters"), @"starter_prompts",
        outcomeLabels, @"last_outcome_labels",
        dictStr([msgs lastObject], @"provenance"), @"last_provenance",
        (c ? [c checkpointContext] : [NSDictionary dictionary]), @"checkpoint",
        (c && c->sendStopBtn ? ([c->sendStopBtn title] ?: @"") : @""), @"send_button_label",
        (c && c->composerText ? ([c->composerText string] ?: @"") : @""), @"composer_text",
        (c && c->feedDoc && c->feedDoc->selection ? c->feedDoc->selection : @""), @"selected_text",
        (c && c->feedDoc && c->feedDoc->fullTranscript ? c->feedDoc->fullTranscript : @""), @"transcript_text",
        [NSNumber numberWithUnsignedInteger:(c && c->feedDoc ? [c->feedDoc totalCodeBlockCount] : 0)], @"code_block_count",
        [NSNumber numberWithBool:(rev != nil)], @"has_active_review",
        (rev ? ([rev accessibilityLabel] ?: @"") : @""), @"review_title",
        [NSNumber numberWithBool:dictBool([AssistantBrokerClient shared]->state, @"mcp_enabled")], @"mcp_enabled",
        (c && c->mcpStatusBtn ? ([c->mcpStatusBtn title] ?: @"") : @""), @"apps_control_label",
        (c && c->mcpStatusBtn ? ([c->mcpStatusBtn toolTip] ?: @"") : @""), @"apps_control_help",
        toolChips, @"last_tool_chips",
        (c && c->feedDoc && c->feedDoc->emptySubtitle ? c->feedDoc->emptySubtitle : @""), @"empty_subtitle",
        (rev ? ([[rev valueForKey:@"explanation"] stringValue] ?: @"") : @""), @"review_explanation",
        nil];
}

static NSButton *findConfirmButtonInView(NSView *v) {
    for (NSView *sub in [v subviews]) {
        if ([sub isKindOfClass:[LMReviewButton class]]) {  // not the sheet's checkbox
            NSString *t = [(NSButton *)sub title];
            if ([t length] && ![t isEqualToString:@"Cancel"] && ![t isEqualToString:@"Done"]) {
                return (NSButton *)sub;
            }
        }
        NSButton *found = findConfirmButtonInView(sub);
        if (found) return found;
    }
    return nil;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)action arguments:(NSDictionary *)args {
    AssistantWindowController *c = [self primaryController];
    if (!c) return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No window", @"error", nil];
    if ([action isEqualToString:@"request_full_access"]) {
        [c requestEnableFullAccess:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"toggle_mode"]) {
        [c toggleSafetyMode:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"click_tools_chip"]) {
        [c mcpChipClicked:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"set_composer"]) {
        NSString *txt = dictStr(args, @"text");
        [c->composerText setString:txt];
        [c->composerText setSelectedRange:NSMakeRange([txt length], 0)];
        [c composerTextDidChange:txt];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"set_provider"]) {
        NSDictionary *t = [c currentThread];
        NSString *pid = dictStr(args, @"provider");
        if (t && [pid length]) {
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"set_provider", @"op", dictStr(t, @"id"), @"thread_id", pid, @"provider", nil]];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"set_model"]) {
        NSDictionary *t = [c currentThread];
        NSString *mid = dictStr(args, @"model");
        if (t && [mid length]) {
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"set_model", @"op", dictStr(t, @"id"), @"thread_id", mid, @"model", nil]];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"set_effort"]) {
        NSDictionary *t = [c currentThread];
        NSString *eff = dictStr(args, @"effort");
        if (t && [eff length]) {
            [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
                @"set_effort", @"op", dictStr(t, @"id"), @"thread_id", eff, @"effort", nil]];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"send"]) {
        [c sendOrStop:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"toggle_voice"]) {
        [c dictatePrompt:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"new_thread"]) {
        [c newTab:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"attach_folder"]) {
        NSString *p = dictStr(args, @"path");
        BOOL ok = [p length] ? [c acceptDroppedFolders:[NSArray arrayWithObject:p]] : NO;
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"];
    }
    if ([action isEqualToString:@"attach_files"]) {
        BOOL ok = [c acceptDroppedPaths:dictArr(args, @"paths")];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"];
    }
    if ([action isEqualToString:@"click_branch"]) {
        NSInteger idx = dictInt(args, @"index");
        BOOL ok = idx >= 0 && (NSUInteger)idx < [c->branchButtons count];
        if (ok) [[c->branchButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"];
    }
    if ([action isEqualToString:@"preview_attachment"]) {
        NSInteger idx = dictInt(args, @"index");
        BOOL ok = ![LMReview activeIn:c->window] && idx >= 0 && (NSUInteger)idx < [c->attachmentPreviewButtons count];
        if (ok) {
            [[c->attachmentPreviewButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
            ok = [[LMReview activeIn:c->window] isKindOfClass:[AssistantAttachmentReview class]];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"];
    }
    if ([action isEqualToString:@"remove_attachment"]) {
        NSInteger idx = dictInt(args, @"index");
        if (idx >= 0 && (NSUInteger)idx < [c->attachmentButtons count]) {
            [[c->attachmentButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"click_starter"]) {
        NSInteger idx = dictInt(args, @"index");
        if (idx >= 0 && (NSUInteger)idx < [c->starterButtons count]) {
            [[c->starterButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"answer_question_option"]) {
        NSInteger idx = dictInt(args, @"index");
        if (idx >= 0 && (NSUInteger)idx < [c->questionButtons count]) {
            [[c->questionButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"skip_question"]) {
        if (c->questionSkipBtn) {
            [c->questionSkipBtn performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"click_outcome"]) {
        NSInteger idx = dictInt(args, @"index");
        if (idx >= 0 && (NSUInteger)idx < [c->outcomeButtons count]) {
            [[c->outcomeButtons objectAtIndex:(NSUInteger)idx] performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    if ([action isEqualToString:@"checkpoint"]) {
        BOOL ok = [c performCheckpointAction:dictStr(args, @"verb")];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:ok] forKey:@"ok"];
    }
    if ([action isEqualToString:@"open_beside"]) {
        [c openBeside:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"select_feed_range"]) {
        if (!c->feedDoc) return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
        [c->window makeFirstResponder:c->feedDoc];
        NSInteger loc = MAX(0, dictInt(args, @"location"));
        NSInteger len = MAX(0, dictInt(args, @"length"));
        [c->feedDoc setSelectionRange:NSMakeRange((NSUInteger)loc, (NSUInteger)len)];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (c->feedDoc->selection ?: @""), @"selected_text", nil];
    }
    if ([action isEqualToString:@"select_all_feed"]) {
        if (!c->feedDoc) return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
        [c->window makeFirstResponder:c->feedDoc];
        [c->feedDoc selectAll:nil];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (c->feedDoc->selection ?: @""), @"selected_text", nil];
    }
    if ([action isEqualToString:@"copy_feed_selection"]) {
        if (!c->feedDoc) return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
        [c->window makeFirstResponder:c->feedDoc];
        [c->feedDoc copy:nil];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    }
    if ([action isEqualToString:@"cancel_review"]) {
        BOOL had = [LMReview cancelActiveIn:c->window];
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:had] forKey:@"ok"];
    }
    if ([action isEqualToString:@"confirm_review"]) {
        LMReview *rev = [LMReview activeIn:c->window];
        if (!rev) return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"No active review", @"error", nil];
        NSButton *btn = findConfirmButtonInView(rev);
        if (btn) {
            [btn performClick:nil];
            return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
        }
        return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:@"ok"];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Unknown action", @"error", nil];
}
@end

int main(int argc, const char **argv) {
    signal(SIGPIPE, SIG_IGN);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [AssistantApplication sharedApplication];
    AssistantAppDelegate *del = [AssistantAppDelegate new];
    [NSApp setDelegate:del];
    [NSApp run];
    [del release];
    [pool drain];
    return 0;
}
