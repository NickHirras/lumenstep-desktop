// SPDX-License-Identifier: LGPL-2.1-or-later
// LTTerminalView implementation: Ptyxis-inspired modern dark GNUstep AppKit
// terminal view with ANSI/256/TrueColor rendering, Unicode, selection,
// clipboard, scrollback, search, and interactive keyboard/mouse handling.
#import "LTTerminalView.h"
#import "LTSession.h"
#import "LTSessionStore.h"
#import "LTContainers.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenScroll.h"
#import <GNUstepGUI/GSTheme.h>
#import <GNUstepGUI/GSDisplayServer.h>

@interface NSWindow (LTScrolling)
- (void)trackTerminal:(NSView *)view at:(NSPoint)point;
- (NSString *)paneDescription:(NSView *)view;
- (void)terminalSetZoom:(CGFloat)scale;
@end

@interface NSView (LTPaneFocusNotify)
- (void)syncPaneFocusAnimated:(BOOL)animated;
@end

#include <ctype.h>
#include <math.h>
#include <pwd.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

NSString *const LTTerminalTitleDidChange = @"LTTerminalTitleDidChange";
NSString *const LTTerminalDidExit = @"LTTerminalDidExit";
NSString *const LTTerminalElevatedDidChange = @"LTTerminalElevatedDidChange";
NSString *const LTTerminalContainerDidChange = @"LTTerminalContainerDidChange";
NSString *const LTTerminalRemoteDidChange = @"LTTerminalRemoteDidChange";
NSString *const LTConfirmMultilinePasteKey = @"LTConfirmMultilinePaste";

static const NSUInteger LTDefaultMaxScrollback = 10000;
#import "LTFontSettings.h"
static const NSTimeInterval LTStagedReturnDelay = 0.7;
static const CGFloat LTMinFontSize = 6.0;
static const CGFloat LTMaxFontSize = 72.0;


// Weak timer target to avoid NSTimer retain cycles with LTTerminalView.
@interface LTViewTimerTarget : NSObject {
    LTTerminalView *view; // unretained
    SEL action;
}
- (id)initWithView:(LTTerminalView *)v action:(SEL)sel;
- (void)invalidateTarget;
- (void)fire:(NSTimer *)timer;
@end

@implementation LTViewTimerTarget
- (id)initWithView:(LTTerminalView *)v action:(SEL)sel {
    self = [super init];
    if (self) {
        view = v;
        action = sel;
    }
    return self;
}
- (void)invalidateTarget {
    view = nil;
}
- (void)fire:(NSTimer *)timer {
    (void)timer;
    if (view && action) {
        [view performSelector:action];
    }
}
@end

static inline NSColor *lt_color_rgb(uint8_t r, uint8_t g, uint8_t b) {
    return [NSColor colorWithCalibratedRed:(r / 255.0)
                                     green:(g / 255.0)
                                      blue:(b / 255.0)
                                     alpha:1.0];
}

static inline NSColor *lt_color_rgba(uint8_t r, uint8_t g, uint8_t b, CGFloat a) {
    return [NSColor colorWithCalibratedRed:(r / 255.0)
                                     green:(g / 255.0)
                                      blue:(b / 255.0)
                                     alpha:a];
}

static void lt_append_cp(NSMutableString *out, uint32_t cp) {
    if (cp == 0) return;
    if (cp <= 0xFFFF) {
        unichar ch = (unichar)cp;
        [out appendString:[NSString stringWithCharacters:&ch length:1]];
    } else if (cp <= 0x10FFFF) {
        uint32_t v = cp - 0x10000;
        unichar pair[2];
        pair[0] = (unichar)(0xD800 + (v >> 10));
        pair[1] = (unichar)(0xDC00 + (v & 0x3FF));
        [out appendString:[NSString stringWithCharacters:pair length:2]];
    }
}

static BOOL lt_is_word_codepoint(uint32_t cp) {
    if (cp == 0 || cp == ' ' || cp == '\t') return NO;
    if (cp < 128) {
        if (isalnum((int)cp)) return YES;
        switch (cp) {
            case '_': case '-': case '.': case '/': case '~':
            case ':': case '@': case '%': case '+':
                return YES;
            default:
                return NO;
        }
    }
    return YES;
}

@interface LTContextMenuView : NSView {
    LTTerminalView *target; // unretained
    NSRect box;
    NSInteger hoverIndex;
    BOOL canCopy;
    BOOL canPaste;
    BOOL canClear;
    BOOL closing;
}
+ (LTContextMenuView *)activeInWindow:(NSWindow *)win;
+ (void)dismissInWindow:(NSWindow *)win;
+ (void)openForTerminalView:(LTTerminalView *)tv
              atWindowPoint:(NSPoint)winPt
                    canCopy:(BOOL)allowCopy
                   canPaste:(BOOL)allowPaste
                   canClear:(BOOL)allowClear;
- (void)dismiss;
@end

@implementation LTContextMenuView

+ (LTContextMenuView *)activeInWindow:(NSWindow *)win {
    if (!win) return nil;
    NSView *root = [win contentView];
    if (!root) return nil;
    NSArray *subs = [root subviews];
    NSUInteger i;
    for (i = [subs count]; i > 0; i--) {
        NSView *v = [subs objectAtIndex:(i - 1)];
        if ([v isKindOfClass:[LTContextMenuView class]]) {
            return (LTContextMenuView *)v;
        }
    }
    return nil;
}

+ (void)dismissInWindow:(NSWindow *)win {
    LTContextMenuView *menu = [self activeInWindow:win];
    if (menu) {
        [menu dismiss];
    }
}

+ (void)openForTerminalView:(LTTerminalView *)tv
              atWindowPoint:(NSPoint)winPt
                    canCopy:(BOOL)allowCopy
                   canPaste:(BOOL)allowPaste
                   canClear:(BOOL)allowClear {
    if (!tv) return;
    NSWindow *win = [tv window];
    if (!win) return;
    [self dismissInWindow:win];

    NSView *root = [win contentView];
    if (!root) return;

    LTContextMenuView *menu = [[[LTContextMenuView alloc] initWithFrame:[root bounds]] autorelease];
    menu->target = tv;
    menu->canCopy = allowCopy;
    menu->canPaste = allowPaste;
    menu->canClear = allowClear;
    menu->hoverIndex = -1;
    menu->closing = NO;
    [menu setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [root addSubview:menu];

    NSPoint pt = [menu convertPoint:winPt fromView:nil];
    NSRect b = [menu bounds];
    CGFloat w = 228.0;
    CGFloat h = 100.0;
    CGFloat minX = NSMinX(b) + 8.0;
    CGFloat maxX = MAX(minX, NSMaxX(b) - 8.0 - w);
    CGFloat minY = NSMinY(b) + 8.0;
    CGFloat maxY = MAX(minY, NSMaxY(b) - 8.0 - h);
    CGFloat x = pt.x;
    CGFloat y = pt.y;
    if (x > maxX) x = maxX;
    if (x < minX) x = minX;
    if (y > maxY) y = maxY;
    if (y < minY) y = minY;
    menu->box = NSMakeRect(floor(x), floor(y), w, h);

    [win makeFirstResponder:menu];
    [menu setNeedsDisplay:YES];
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (BOOL)_isItemEnabled:(NSInteger)idx {
    if (idx == 0) return canCopy;
    if (idx == 1) return canPaste;
    if (idx == 2) return canClear;
    return NO;
}

- (NSRect)_rectForItem:(NSInteger)idx {
    CGFloat yOffset = (idx == 0) ? 4.0 : ((idx == 1) ? 32.0 : 68.0);
    return NSMakeRect(box.origin.x + 4.0, box.origin.y + yOffset, box.size.width - 8.0, 28.0);
}

- (NSInteger)_itemIndexAtPoint:(NSPoint)pt {
    NSInteger i;
    for (i = 0; i < 3; i++) {
        if (NSPointInRect(pt, [self _rectForItem:i])) {
            return i;
        }
    }
    return -1;
}

- (void)dismiss {
    if (closing) return;
    closing = YES;
    [[self retain] autorelease];
    NSWindow *win = [self window];
    LTTerminalView *tv = target;
    target = nil;
    BOOL restoreFocus = (win && tv && [tv window] == win && [win firstResponder] == self);
    [self removeFromSuperview];
    if (restoreFocus) {
        [win makeFirstResponder:tv];
    }
}

- (BOOL)resignFirstResponder {
    if (!closing) {
        closing = YES;
        target = nil;
        [[self retain] autorelease];
        [self removeFromSuperview];
    }
    return YES;
}

- (void)_activateItem:(NSInteger)idx {
    if (![self _isItemEnabled:idx]) return;
    LTTerminalView *tv = target;
    [[tv retain] autorelease];
    [self dismiss];
    if (!tv) return;
    if (idx == 0) {
        [tv copy:tv];
    } else if (idx == 1) {
        [tv paste:tv];
    } else if (idx == 2) {
        [tv clearScrollback:tv];
    }
}

- (void)_moveSelection:(NSInteger)delta {
    NSInteger start = hoverIndex;
    NSInteger step;
    for (step = 1; step <= 3; step++) {
        NSInteger cand = (start < 0)
            ? ((delta > 0) ? (step - 1) : (3 - step))
            : ((start + delta * step + 6) % 3);
        if ([self _isItemEnabled:cand]) {
            if (hoverIndex != cand) {
                hoverIndex = cand;
                [self setNeedsDisplay:YES];
            }
            return;
        }
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();

    [[NSColor colorWithCalibratedWhite:0.0 alpha:(p.dark ? 0.40 : 0.16)] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(box, 0.0, 2.0)
                                     xRadius:LMRadiusOverlay
                                     yRadius:LMRadiusOverlay] fill];

    [LMRawColor(p.borderStrong) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, -1.0, -1.0)
                                     xRadius:LMRadiusOverlay
                                     yRadius:LMRadiusOverlay] fill];

    [LMRawColor(p.controlBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box
                                     xRadius:LMRadiusOverlay - 1.0
                                     yRadius:LMRadiusOverlay - 1.0] fill];

    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(box.origin.x + 10.0, box.origin.y + 63.5, box.size.width - 20.0, 1.0));

    NSString *titles[3] = { @"Copy", @"Paste", @"Clear Earlier Output" };
    NSString *hints[3]  = { @"Ctrl+Shift+C", @"Ctrl+Shift+V", @"Ctrl+Shift+K" };
    NSFont *labelFont = LMFont(13.0, NO);
    NSFont *hintFont = LMFont(11.5, NO);

    NSInteger i;
    for (i = 0; i < 3; i++) {
        NSRect itemRect = [self _rectForItem:i];
        BOOL enabled = [self _isItemEnabled:i];
        BOOL hovered = (enabled && i == hoverIndex);

        if (hovered) {
            [LMRawColor(p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:itemRect
                                             xRadius:LMRadiusSelection
                                             yRadius:LMRadiusSelection] fill];
        }

        NSColor *fg = hovered
            ? LMRawColor(p.accentText)
            : (enabled ? LMRawColor(p.ink) : LMRawColor(p.disabledText));
        NSColor *hintFg = hovered
            ? LMRawColor(p.accentText)
            : (enabled ? LMRawColor(p.mutedStrong) : LMRawColor(p.disabledText));

        NSDictionary *labelAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            hovered ? LMFont(13.0, YES) : labelFont, NSFontAttributeName,
            fg, NSForegroundColorAttributeName,
            nil];
        NSDictionary *hintAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            hintFont, NSFontAttributeName,
            hintFg, NSForegroundColorAttributeName,
            nil];

        NSSize ls = [titles[i] sizeWithAttributes:labelAttrs];
        NSSize hs = [hints[i] sizeWithAttributes:hintAttrs];
        CGFloat ly = floor(itemRect.origin.y + (itemRect.size.height - ls.height) * 0.5) - 0.5;
        CGFloat hy = floor(itemRect.origin.y + (itemRect.size.height - hs.height) * 0.5) - 0.5;
        [titles[i] drawAtPoint:NSMakePoint(itemRect.origin.x + 10.0, ly) withAttributes:labelAttrs];
        [hints[i] drawAtPoint:NSMakePoint(NSMaxX(itemRect) - hs.width - 10.0, hy)
               withAttributes:hintAttrs];
    }
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = [self _itemIndexAtPoint:pt];
    NSInteger nextHover = [self _isItemEnabled:idx] ? idx : -1;
    if (nextHover != hoverIndex) {
        hoverIndex = nextHover;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    [self mouseMoved:event];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(pt, box)) {
        [self dismiss];
        return;
    }
    NSInteger idx = [self _itemIndexAtPoint:pt];
    if ([self _isItemEnabled:idx]) {
        [self _activateItem:idx];
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(pt, box)) {
        [self mouseDown:event];
        return;
    }
    LTTerminalView *tv = target;
    [[tv retain] autorelease];
    [self dismiss];
    if (tv && [tv window]) {
        NSPoint tvPt = [tv convertPoint:[event locationInWindow] fromView:nil];
        if (NSMouseInRect(tvPt, [tv visibleRect], [tv isFlipped])) {
            [tv rightMouseDown:event];
        }
    }
}

- (void)otherMouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(pt, box)) [self dismiss];
}

- (void)scrollWheel:(NSEvent *)event { (void)event; }

- (void)keyDown:(NSEvent *)event {
    NSString *unmod = [event charactersIgnoringModifiers];
    unichar ch = ([unmod length] > 0) ? [unmod characterAtIndex:0] : 0;
    if (ch == 27) {
        [self dismiss];
        return;
    }
    if (ch == '\r' || ch == '\n' || ch == ' ') {
        if ([self _isItemEnabled:hoverIndex]) {
            [self _activateItem:hoverIndex];
        }
        return;
    }
    if (ch == NSUpArrowFunctionKey) {
        [self _moveSelection:-1];
        return;
    }
    if (ch == NSDownArrowFunctionKey) {
        [self _moveSelection:1];
        return;
    }
}

@end

@interface LTTerminalView (Internal) <LTSessionDelegate>
- (BOOL)paneUsesMouseReporting;
- (void)_reloadFontsForSize:(CGFloat)size;
- (void)_updateGridSizeForBounds:(NSRect)bounds;
- (void)_stopBlinkTimer;
- (void)_updateBlinkTimer;
- (void)_blinkTick;
- (void)_stopBellTimer;
- (void)_bellClear;
- (void)_startCopyFlash;
- (void)_stopCopyFlash;
- (void)_copyFlashTick;
- (void)_windowDidBecomeKey:(NSNotification *)note;
- (void)_windowDidResignKey:(NSNotification *)note;
- (void)_keyboardMoved:(NSNotification *)note;
- (void)_syncFocusSpringsAnimated:(BOOL)animated;
- (NSUInteger)_topVisibleVirtualRow;
- (void)_clampScrollOffset;
- (void)_pointToGrid:(NSPoint)pt outRow:(int *)outVisRow outCol:(int *)outCol;
- (void)_dismissSelection;
- (BOOL)_normalizedSelectionStartRow:(NSUInteger *)sRow
                            startCol:(int *)sCol
                              endRow:(NSUInteger *)eRow
                              endCol:(int *)eCol;
- (BOOL)_isCellSelectedAtVirtualRow:(NSUInteger)vrow col:(int)col;
- (BOOL)_isCellFindMatchAtVirtualRow:(NSUInteger)vrow col:(int)col;
- (NSRect)_scrollbarTrackRect;
- (NSRect)_scrollbarThumbRect;
- (void)_scrollFromScrollbarPoint:(NSPoint)pt;
- (NSFont *)_fontForAttrs:(VTermScreenCellAttrs)attrs;
- (void)_drawTextString:(NSString *)str
                 atRect:(NSRect)rect
                   font:(NSFont *)font
                  color:(NSColor *)fgColor;
@end

@implementation LTTerminalView

- (CGFloat)lumenZoomScale {
    return [[self window] respondsToSelector:@selector(terminalSetZoom:)] ? fontSize / LTBaseSize() : 0;
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    (void)point;
    if (phase == LMZoomBegin) { zoomStart = [self lumenZoomScale]; return; }
    if (phase == LMZoomEnd) return;
    if (phase == LMZoomCancel) scale = zoomStart;
    if (isfinite(scale) && scale > 0)
        [(id)[self window] terminalSetZoom:scale];
}

- (id)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
        fontSize = LTBaseSize();
        padX = 12.0;
        padY = 10.0;
        scrollbarWidth = 10.0;

        scrollOffset = 0;
        draggingScrollbar = NO;

        selecting = NO;
        keyboardSelection = hasSelection = NO;
        selAnchorRow = 0;
        selAnchorCol = 0;
        selEndRow = 0;
        selEndCol = 0;
        lastMouseRow = -1;
        lastMouseCol = -1;
        mouseDownForwarded = NO;

        lastFindText = nil;
        hasFindMatch = NO;
        findMatchRow = 0;
        findMatchStartCol = 0;
        findMatchEndCol = 0;

        viewFocused = NO;
        windowKey = YES;
        cursorBlinkPhaseOn = YES;
        blinkTimer = nil;
        blinkTimerTarget = nil;
        visualBellActive = NO;
        bellTimer = nil;
        bellTimerTarget = nil;

        [self _reloadFontsForSize:fontSize];

        int initRows = 24;
        int initCols = 80;
        CGFloat availW = frame.size.width - (padX * 2.0) - scrollbarWidth;
        CGFloat availH = frame.size.height - (padY * 2.0);
        if (cellWidth > 0.0 && availW > cellWidth * 2.0) {
            initCols = (int)floor(availW / cellWidth);
        }
        if (cellHeight > 0.0 && availH > cellHeight) {
            initRows = (int)floor(availH / cellHeight);
        }
        if (initRows < 1) initRows = 1;
        if (initCols < 2) initCols = 2;

        session = [[LTSession alloc] initWithRows:initRows
                                             cols:initCols
                                    maxScrollback:LTDefaultMaxScrollback];
        [session setDelegate:self];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(_appearanceDidChange:)
                   name:LMAppearanceDidChangeNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(_appearanceDidChange:)
                   name:GSThemeDidActivateNotification
                 object:nil];

        [self setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    }
    return self;
}

- (void)dealloc {
    [pendingPaste release]; [pressedURL release];
    [LTContextMenuView dismissInWindow:[self window]];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self _stopBlinkTimer];
    [self _stopBellTimer];
    [self _stopCopyFlash];
    if (session) {
        [session setDelegate:nil];
        [session stopAndNotify:NO];
        [session release];
        session = nil;
    }
    [paneID release];
    [sessionID release];
    [sessionHost release];
    [customName release];
    [defaultTitle release];
    [initialDirectory release];
    [startedContainer release];
    [lastRemoteOscTitle release];
    [staleRemoteOscTitle release];
    [regularFont release];
    [boldFont release];
    [italicFont release];
    [boldItalicFont release];
    [lastFindText release];
    [super dealloc];
}

// --- Public Fixed Interface ---

static BOOL persistentSessions;

+ (void)enablePersistentSessions { persistentSessions = YES; }

- (NSString *)sessionID { return sessionID; }
- (NSString *)sessionHost { return sessionHost; }

- (NSString *)workingDirectory {
    if ([sessionHost length]) return nil;
    if (panePid > 0) {
        NSString *path = [NSString stringWithFormat:@"/proc/%d/cwd", panePid];
        NSString *cwd = [[NSFileManager defaultManager] pathContentOfSymbolicLinkAtPath:path];
        if ([cwd isAbsolutePath]) return cwd;
    }
    return initialDirectory ?: NSHomeDirectory();
}

- (NSString *)terminalPath { return [session terminalPath]; }

- (NSString *)paneIdentifier {
    if (sessionID) return sessionID;
    if (!paneID) paneID = [[[NSUUID UUID] UUIDString] copy];
    return paneID;
}

- (LTInputState)inputState {
    // Until the session server names the shell, or when the shell is on
    // another computer, there is no local PTY that shows whether echo is off.
    if (!session || (sessionID && !panePid)) return LTInputHidden;
    return [session inputState];
}

- (BOOL)isInputHidden {
    return [session isRunning] && [self inputState] == LTInputHidden;
}

// Voice Dictation asks for this and types nothing while a password is read.
- (BOOL)lumenHidesInput {
    return [session isReadingPassword];
}

- (NSDictionary *)paneState {
    BOOL alive = [session isRunning];
    LTInputState input = [self inputState];
    // The foreground program can sit in another folder than the shell. A
    // reader has to be allowed to see both. Leave them empty when unknown.
    NSString *shell = @"", *front = nil;
    if (alive && ![sessionHost length]) {
        front = [LTSession directoryOfProcess:[session foregroundGroup]];
        // startCommand's direct child only reports the exit status.
        shell = defaultTitle ? front : [LTSession directoryOfProcess:panePid ?: [session childPid]];
        shell = shell ?: [self workingDirectory];
    }
    int status = [session exitStatus];
    // A session client's own status says nothing about the shell it displayed.
    BOOL known = !sessionID && [session isExitStatusKnown];
    id code = !known ? (id)[NSNull null] : [NSNumber numberWithInt:
        WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status)];
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [self paneIdentifier], @"session_id",
        [self terminalTitle] ?: @"Terminal", @"title",
        front ?: shell, @"cwd",
        shell, @"shell_cwd",
        sessionHost ?: @"", @"host",
        [NSNumber numberWithInt:[session rows]], @"rows",
        [NSNumber numberWithInt:[session cols]], @"cols",
        [NSNumber numberWithBool:alive], @"running",
        [self foregroundCommandName] ?: @"", @"foreground_command",
        [NSNumber numberWithBool:[self isElevated]], @"elevated",
        [NSNumber numberWithBool:alive && input == LTInputHidden], @"password_prompt_active",
        [NSNumber numberWithBool:alive && input == LTInputPrompt], @"at_prompt",
        code, @"last_exit_code", nil];
    if ([self containerID]) {
        [state setObject:[self containerID] forKey:@"container"];
        [state setObject:[self containerName] forKey:@"container_name"];
    }
    NSString *remoteName = [self remoteName];
    if ([remoteName length]) {
        [state setObject:[self remoteHost] forKey:@"remote_host"];
        [state setObject:remoteName forKey:@"remote_name"];
    }
    return state;
}

- (NSString *)recentTextWithLineLimit:(NSUInteger)limit {
    return [self isInputHidden] ? @"" : [session recentTextWithLineLimit:limit];
}

- (BOOL)stageLine:(NSString *)line error:(NSString **)error {
    NSString *problem = nil;
    LTInputState input = [self inputState];
    if (![session isRunning]) problem = @"Terminal pane has no running shell.";
    else if (input == LTInputHidden) problem = @"Terminal pane is awaiting secret input (echo disabled).";
    // Text sent to a running program could answer a single-key question.
    else if (input != LTInputPrompt)
        problem = @"Terminal pane is running a program. Stage the command once its shell prompt is back.";
    if (problem) {
        if (error) *error = problem;
        return NO;
    }
    inputRevision++;
    scrollOffset = 0;
    [self _dismissSelection];
    BOOL visible = [session typeVisibly:line];
    stagedAt = [NSDate timeIntervalSinceReferenceDate];
    [self setNeedsDisplay:YES];
    if (!visible && error) *error = @"The shell is not showing typed text, so nothing was staged.";
    return visible;
}

- (BOOL)needsSessionInfo {
    return sessionID && ![sessionHost length] && !panePid && [session isRunning];
}

- (void)updateSessionInfo:(NSDictionary *)info {
    if ([info objectForKey:@"pid"]) {
        panePid = [[info objectForKey:@"pid"] intValue];
        [session setPaneShellPid:panePid];
    }
    NSString *name = [info objectForKey:@"customName"];
    if (!(name == customName || [name isEqual:customName])) {
        [customName release];
        customName = [name copy];
        [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalTitleDidChange object:self];
    }
}

- (void)startShell {
    [self startSession:nil host:nil directory:nil];
}

- (void)startSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd {
    if (!session || [session isRunning]) return;
    [self _updateGridSizeForBounds:[self bounds]];
    scrollOffset = 0;
    keyboardSelection = hasSelection = NO;
    hasFindMatch = NO;
    if (!persistentSessions) {
        [session startDefaultShell];
    } else {
        sessionID = [(sid ?: [[NSUUID UUID] UUIDString]) copy];
        sessionHost = [host copy];
        initialDirectory = [cwd copy];
        NSArray *args = startedContainer
            ? [LTSessionStore launchArgumentsForSession:sessionID program:LTContainerShellCommand(startedContainer)
                                                   name:customName directory:cwd]
            : [LTSessionStore launchArgumentsForSession:sessionID host:host directory:cwd create:!sid];
        if ([args count]) {
            if (sid && ![host length]) {
                // Only restore plain text from history. Never interpret old escape sequences.
                NSString *text = [LTSessionStore historyForSession:sid host:nil];
                if ([text length]) {
                    NSCharacterSet *controls = [NSCharacterSet controlCharacterSet];
                    NSMutableString *history = [NSMutableString string];
                    NSArray *lines = [text componentsSeparatedByString:@"\n"];
                    for (NSUInteger i = 0; i + 1 < [lines count]; i++) {
                        NSString *line = [lines objectAtIndex:i];
                        NSString *safe = [[line componentsSeparatedByCharactersInSet:controls]
                            componentsJoinedByString:@""];
                        [history appendString:safe];
                        [history appendString:@"\r\n"];
                    }
                    // The attach redraw overwrites the visible grid. Push the
                    // entire saved history above it before that first repaint.
                    for (int row = 1; row < [session rows]; row++) [history appendString:@"\r\n"];
                    NSData *data = [history dataUsingEncoding:NSUTF8StringEncoding];
                    [session feedOutputBytes:[data bytes] length:[data length]];
                }
            }
            [session startWithShell:[args objectAtIndex:0]
                          arguments:[args subarrayWithRange:NSMakeRange(1, [args count]-1)]
                   workingDirectory:[host length] ? nil : cwd];
        }
        if (![session isRunning]) {
            [sessionID release];
            sessionID = nil;
            NSBeep();
        }
    }
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
}

- (void)startContainer:(NSString *)container name:(NSString *)name directory:(NSString *)cwd {
    NSArray *command = LTContainerShellCommand(container);
    if (!session || [session isRunning] || !command) return;
    name = LTContainerDisplayName(name, container);
    if (!persistentSessions) {
        [self startCommand:[command firstObject] arguments:[command subarrayWithRange:NSMakeRange(1, [command count] - 1)]
                 directory:cwd title:name hold:YES];
        return;
    }
    [startedContainer release];
    startedContainer = [container copy];
    // The program there rarely says what it is, and the tab's own title would only name Podman.
    [customName release];
    customName = [name copy];
    [self startSession:nil host:nil directory:cwd];
}

- (NSString *)startedContainer { return startedContainer; }

- (void)startCommand:(NSString *)program
           arguments:(NSArray *)args
           directory:(NSString *)cwd
               title:(NSString *)title
                hold:(BOOL)hold {
    if (!session || [session isRunning] || ![program length]) return;
    [self _updateGridSizeForBounds:[self bounds]];
    scrollOffset = 0;
    keyboardSelection = hasSelection = NO;
    hasFindMatch = NO;
    [initialDirectory release];
    initialDirectory = [cwd length] ? [cwd copy] : nil;
    [customName release];
    customName = [title length] ? [title copy] : nil;
    [defaultTitle release];
    defaultTitle = [[program lastPathComponent] copy];
    autoCloseOnCleanExit = !hold;
    [session startCommand:program arguments:args workingDirectory:initialDirectory];
    if (![session isRunning]) {
        autoCloseOnCleanExit = NO;
        NSBeep();
    }
    [self _updateBlinkTimer];
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalTitleDidChange object:self];
    [self setNeedsDisplay:YES];
}

- (BOOL)shouldAutoCloseOnExit {
    if (!autoCloseOnCleanExit || !session || ![session hasExited]) return NO;
    int st = [session exitStatus];
    return WIFEXITED(st) && WEXITSTATUS(st) == 0;
}

- (void)setJobFinished:(BOOL)finished {
    if (jobFinished == finished) return;
    jobFinished = finished;
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalTitleDidChange object:self];
}

- (NSString *)foregroundCommandName {
    if (![session isRunning] || !sessionID || [sessionHost length] || panePid <= 0) return nil;
    pid_t group = [LTSession foregroundGroupForShell:panePid];
    if (group <= 0 || group == panePid) return nil;
    return [LTSession commandNameForProcess:group];
}

- (void)checkForegroundJob {
    if (!panePid || ![session isRunning]) return;
    pid_t group = [LTSession foregroundGroupForShell:panePid];
    if (group <= 0) return;
    if (group != panePid) {
        if (group != jobGroup) {
            jobStart = [NSDate timeIntervalSinceReferenceDate];
            jobGroup = group;
        }
    } else if (jobGroup) {
        jobGroup = 0;
        if ((!viewFocused || !windowKey) && [NSDate timeIntervalSinceReferenceDate] - jobStart >= 10) {
            [self setJobFinished:YES];
            if (!access("/usr/bin/notify-send", X_OK))
                [NSTask launchedTaskWithLaunchPath:@"/usr/bin/notify-send" arguments:
                    [NSArray arrayWithObjects:@"-a", @"Terminal", @"-h", @"string:desktop-entry:org.lumenstep.terminal", @"Background command finished",
                        @"Return to Terminal to see the output.", nil]];
        }
    }
}

- (void)detachShell {
    // After the window closes, a lightweight watcher can still announce
    // completion of a foreground job in the detached local shell.
    [self checkForegroundJob];
    if (jobGroup && [session isRunning] && sessionID) {
        NSString *watch = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"watch-job"];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:watch])
            [NSTask launchedTaskWithLaunchPath:watch arguments:[NSArray arrayWithObjects:
                [NSString stringWithFormat:@"%d", panePid], [NSString stringWithFormat:@"%d", jobGroup],
                sessionID, [NSString stringWithFormat:@"%.0f", [NSDate timeIntervalSinceReferenceDate] - jobStart], nil]];
    }
    [sessionID release];
    sessionID = nil;
    [self stopShell];
}

- (void)stopShell {
    inputRevision++;
    [pendingPaste release]; pendingPaste = nil;
    [pressedURL release]; pressedURL = nil;
    if ([session isRunning] && sessionID && ![sessionHost length])
        [LTSessionStore endSession:sessionID host:nil];
    [sessionID release];
    sessionID = nil;
    [LTContextMenuView dismissInWindow:[self window]];
    [self _stopBlinkTimer];
    [self _stopBellTimer];
    [self _stopCopyFlash];
    if (session) {
        [session stopAndNotify:NO];
    }
    [self setNeedsDisplay:YES];
}

static NSString *ltLocalUserName(void) {
    struct passwd *pw = getpwuid(getuid());
    if (pw && pw->pw_name && pw->pw_name[0] != '\0') {
        return [NSString stringWithUTF8String:pw->pw_name];
    }
    const char *envUser = getenv("USER");
    if (envUser && envUser[0] != '\0') {
        return [NSString stringWithUTF8String:envUser];
    }
    return nil;
}

static NSString *ltLocalHostName(void) {
    char buf[256];
    if (gethostname(buf, sizeof(buf) - 1) != 0) return nil;
    buf[sizeof(buf) - 1] = '\0';
    NSString *host = [NSString stringWithUTF8String:buf];
    return [host length] ? [host lowercaseString] : nil;
}

static BOOL ltHostsMatch(NSString *a, NSString *b) {
    if (![a length] || ![b length]) return NO;
    NSString *la = [a lowercaseString];
    NSString *lb = [b lowercaseString];
    return [la isEqualToString:lb] ||
           [la hasPrefix:[lb stringByAppendingString:@"."]] ||
           [lb hasPrefix:[la stringByAppendingString:@"."]];
}

static BOOL ltIsLocalShellTitle(NSString *raw, NSString *localCwd) {
    NSRange sep = [raw rangeOfString:@" — "];
    if (sep.location == NSNotFound || sep.location == 0 || NSMaxRange(sep) >= [raw length]) return NO;
    NSString *cmd = [raw substringToIndex:sep.location];
    NSString *path = [raw substringFromIndex:NSMaxRange(sep)];
    static NSArray *shells = nil;
    if (!shells) {
        shells = [[NSArray arrayWithObjects:@"bash", @"zsh", @"fish", @"sh", @"dash", @"ksh", nil] retain];
    }
    if (![shells containsObject:cmd]) return NO;
    return [localCwd length] && [path isEqualToString:localCwd];
}

static NSString *ltStripRedundantRemotePrefix(NSString *raw, NSString *remote, NSString *localUser) {
    NSRange sep = [raw rangeOfString:@": "];
    BOOL requirePath = NO;
    if (sep.location == NSNotFound) {
        sep = [raw rangeOfString:@":"];
        requirePath = YES;
    }
    if (sep.location == NSNotFound || sep.location == 0 || NSMaxRange(sep) >= [raw length]) {
        return raw;
    }
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *prefix = [[raw substringToIndex:sep.location] stringByTrimmingCharactersInSet:ws];
    NSString *rest = [[raw substringFromIndex:NSMaxRange(sep)] stringByTrimmingCharactersInSet:ws];
    if (![prefix length] || ![rest length]) return raw;
    if (requirePath) {
        if ([prefix rangeOfCharacterFromSet:ws].location != NSNotFound) return raw;
        if (![rest hasPrefix:@"~"] && ![rest hasPrefix:@"/"]) return raw;
    }
    NSString *prefixName = [LTSession remoteDisplayNameForTarget:prefix localUser:localUser];
    if (![prefixName length]) return raw;
    BOOL same = ([prefixName caseInsensitiveCompare:remote] == NSOrderedSame) ||
        ([prefixName rangeOfString:@"@"].location == NSNotFound &&
         [remote rangeOfString:@"@"].location == NSNotFound &&
         ltHostsMatch(prefixName, remote));
    return same ? rest : raw;
}

- (NSString *)terminalTitle {
    NSString *raw = [session terminalTitle] ?: @"Terminal";
    NSString *title = raw;
    NSString *remoteTarget = [sessionHost length] ? sessionHost : [session remoteHost];
    NSString *localUser = ltLocalUserName();
    NSString *remote = [remoteTarget length]
        ? [LTSession remoteDisplayNameForTarget:remoteTarget localUser:localUser]
        : nil;
    if ([customName length]) {
        title = customName;
    } else if ([remote length]) {
        NSString *targetHost = [LTSession remoteHostOnlyForTarget:remoteTarget];
        if ([raw length] >= 7 &&
            [[raw substringToIndex:7] caseInsensitiveCompare:@"file://"] == NSOrderedSame) {
            NSString *oscHost = nil;
            NSString *oscDir = nil;
            if ([LTSession parseOsc7URL:raw outHost:&oscHost outDirectory:&oscDir]) {
                BOOL stale = staleRemoteOscTitle &&
                    [raw isEqualToString:staleRemoteOscTitle] &&
                    [oscHost length] && [targetHost length] &&
                    !ltHostsMatch(oscHost, targetHost);
                title = (!stale && [oscDir length]) ? oscDir : remote;
            } else {
                title = remote;
            }
        } else if ([raw isEqualToString:@"Terminal"] || [raw isEqualToString:@"ssh"] ||
                   (![sessionHost length] && ([raw hasPrefix:@"ssh — "] ||
                                              ltIsLocalShellTitle(raw, [self workingDirectory])))) {
            NSString *oscHost = [session osc7Host];
            NSString *oscDir = [session osc7Directory];
            NSString *localHost = ltLocalHostName();
            if ([oscDir length] && [oscHost length] && !ltHostsMatch(oscHost, localHost)) {
                title = oscDir;
            } else {
                title = remote;
            }
        } else {
            title = ltStripRedundantRemotePrefix(raw, remote, localUser);
        }
    } else if ([defaultTitle length] && [raw isEqualToString:@"Terminal"]) {
        title = defaultTitle;
    }
    return jobFinished ? [@"Finished · " stringByAppendingString:title] : title;
}

- (BOOL)hasExited {
    return session ? [session hasExited] : NO;
}

- (BOOL)isElevated {
    return session ? [session isElevated] : NO;
}

- (NSString *)containerID { return [session containerID]; }
- (NSString *)containerName {
    NSString *container = [session containerID];
    return container ? LTContainerDisplayName([session containerName], container) : nil;
}

- (NSString *)remoteHost {
    if ([self hasExited]) return nil;
    if ([sessionHost length]) return sessionHost;
    return [session remoteHost];
}

- (NSString *)remoteName {
    NSString *target = [self remoteHost];
    if (![target length]) return nil;
    return [LTSession remoteDisplayNameForTarget:target localUser:ltLocalUserName()];
}

- (void)showProblem:(NSString *)message title:(NSString *)title {
    NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
    [[LMReview presentIn:[self window] header:LMSizeHeader title:title
        explanation:message confirm:@"OK" target:self action:@selector(dismissProblem:)] setConstructive:YES];
}
- (void)showProblem:(NSString *)message {
    [self showProblem:message title:@"Clipboard unavailable"];
}
- (void)dismissProblem:(id)sender { (void)sender; }
- (NSString *)accessibilityLabel { return [self terminalTitle]; }
- (NSString *)accessibilityRole { return NSAccessibilityTextAreaRole; }
- (NSDictionary *)lumenConsoleSelection {
    if ([sessionHost length] || [self isElevated] || [self inputState] == LTInputHidden || !hasSelection) return nil;
    NSDictionary *state = [self paneState];
    NSString *text = [self accessibilitySelectedText];
    if (![text length] || [text length] > 12000) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:text, @"text", [self paneIdentifier], @"pane",
        [state objectForKey:@"cwd"], @"cwd", [state objectForKey:@"shell_cwd"], @"shell_cwd",
        [NSNumber numberWithUnsignedInteger:inputRevision], @"input",
        [NSString stringWithFormat:@"%ld,%d-%ld,%d", (long)selAnchorRow, (int)selAnchorCol,
            (long)selEndRow, (int)selEndCol], @"range", nil];
}
- (NSString *)accessibilitySelectedText {
    NSUInteger a, b;
    int x, y;
    if (![self _normalizedSelectionStartRow:&a startCol:&x endRow:&b endCol:&y]) return @"";
    return [session textFromVirtualRow:a col:x toVirtualRow:b col:y] ?: @"";
}

- (NSRect)lumenContextMenuAnchor {
    NSInteger i = keyboardSelection ? keyboardCaret : (NSInteger)selEndRow * [session cols] + selEndCol;
    NSInteger row = i / [session cols] - (NSInteger)[self _topVisibleVirtualRow];
    return NSMakeRect(padX + (i % [session cols]) * cellWidth,
        padY + MAX(0, MIN([session rows]-1, row)) * cellHeight, cellWidth, cellHeight);
}

- (void)copy:(id)sender {
    (void)sender;
    [LTContextMenuView dismissInWindow:[self window]];
    NSString *selected = [self accessibilitySelectedText];
    if (![selected length]) return;
    if (LMCopyPlainText(selected, nil, NSZeroRect)) {
        [self _startCopyFlash];
        NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:@"Copied" forKey:NSAccessibilityAnnouncementKey]);
    } else {
        [self _stopCopyFlash];
        [self showProblem:@"Copy failed. Check the clipboard and try again."];
    }
}

- (void)deliverPaste:(NSString *)text {
    if (![session isRunning] || !text || pasteProcess != [session childPid] ||
        pasteRevision != inputRevision || [self isHiddenOrHasHiddenAncestor] ||
        [[self window] firstResponder] != self ||
        (panePid && pasteGroup != [LTSession foregroundGroupForShell:panePid])) {
        if ([self window]) [self showProblem:@"The destination changed. Check the pane and paste again."];
        return;
    }
    scrollOffset = 0;
    [self _dismissSelection];
    [session pasteText:text];
    [self setNeedsDisplay:YES];
}

- (BOOL)hasPendingPaste {
    return pendingPaste != nil;
}

- (void)reviewPaste:(LMReview *)sheet {
    NSString *text = [pendingPaste autorelease];
    pendingPaste = nil;
    [self _syncFocusSpringsAnimated:YES];
    if ([sheet confirmed]) {
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:LTConfirmMultilinePasteKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self deliverPaste:text];
    } else if ([sheet choseSave]) {
        [self deliverPaste:text];
    }
}

// A PTY carries no image data. Programs that accept images, including Claude
// Code and Antigravity, read the clipboard themselves when they get Ctrl+V.
- (void)pasteImage {
    if ([sessionHost length]) {
        [self showProblem:@"Images can’t be pasted into a remote session. Copy the file to that computer, then enter its path."
                   title:@"Can’t paste image"];
        return;
    }
    // Shells treat Ctrl+V as a prefix that changes the next key.
    pid_t shell = panePid ?: [session childPid];
    pid_t group = panePid ? pasteGroup : tcgetpgrp([session masterFd]);
    if (group <= 0 || group == shell) {
        [self showProblem:@"The clipboard contains an image. Start a program that accepts images, then paste again."
                   title:@"Can’t paste image"];
        return;
    }
    scrollOffset = 0;
    [self _dismissSelection];
    [session sendUnichar:'v' modifiers:VTERM_MOD_CTRL];
    [self setNeedsDisplay:YES];
}

// A drop carries a single local path through the same PTY paste boundary.
// Never open the file here or synthesize a Return in the destination pane.
- (NSString *)droppedPath:(id<NSDraggingInfo>)sender {
    if ([sessionHost length] || ![session isRunning] || pendingPaste ||
        [LMReview activeIn:[self window]] || [self isHiddenOrHasHiddenAncestor]) return nil;
    id paths = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (![paths isKindOfClass:[NSArray class]] || [paths count] != 1) return nil;
    id path = [paths objectAtIndex:0];
    if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"] ||
        [path rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound ||
        [path rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) return nil;
    return [NSString stringWithFormat:@"'%@'", [path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [self droppedPath:sender] ? NSDragOperationCopy : NSDragOperationNone;
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSString *text = [self droppedPath:sender];
    if (!text || ![[self window] makeFirstResponder:self]) return NO;
    pasteRevision = inputRevision;
    pasteProcess = [session childPid];
    pasteGroup = panePid ? [LTSession foregroundGroupForShell:panePid] : 0;
    [self deliverPaste:text];
    return YES;
}

- (void)paste:(id)sender {
    (void)sender;
    [LTContextMenuView dismissInWindow:[self window]];
    if (![session isRunning] || pendingPaste || [LMReview activeIn:[self window]]) return;
    if (![[self window] makeFirstResponder:self]) return;
    pasteRevision = inputRevision;
    pasteProcess = [session childPid];
    pasteGroup = panePid ? [LTSession foregroundGroupForShell:panePid] : 0;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSInteger change = [pb changeCount];
    NSString *text = nil;
    @try { text = [[[pb stringForType:NSStringPboardType] copy] autorelease]; }
    @catch (NSException *exception) { text = nil; }
    if ([pb changeCount] != change || pasteRevision != inputRevision ||
        [[self window] firstResponder] != self) return;
    if (![text length]) {
        // The list can be a proxy into the pasteboard server, which does not
        // support fast enumeration.
        NSArray *types = [pb types];
        for (NSUInteger i = 0; i < [types count]; i++) {
            if (![[types objectAtIndex:i] hasPrefix:@"image/"]) continue;
            [self pasteImage];
            return;
        }
        return;
    }
    NSUInteger breaks = 0;
    for (NSUInteger i = 0; i < [text length]; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\r' || c == '\n') {
            if (c != '\n' || !i || [text characterAtIndex:i-1] != '\r') breaks++;
        } else if (c == '\t') {
            continue;
        } else if (c < 32 || (c >= 127 && c <= 159)) {
            [self showProblem:@"Not pasted. The text has hidden characters that could run commands."];
            return;
        }
    }
    if (!breaks || ![[NSUserDefaults standardUserDefaults] boolForKey:LTConfirmMultilinePasteKey]) {
        [self deliverPaste:text];
        return;
    }
    // Do not display clipboard contents, even in the password-change PTY.
    // Describe the line breaks and identify the destination independently of
    // any OSC window title supplied by a running program.
    NSWindow *owner = [self window];
    NSString *destination = [owner respondsToSelector:@selector(paneDescription:)]
        ? [owner paneDescription:self] : nil;
    NSString *countLabel = breaks == 1 ? @"1 line break"
        : [NSString stringWithFormat:@"%lu lines", (unsigned long)breaks];
    NSString *heading = [destination length]
        ? [NSString stringWithFormat:@"Paste %@ into %@?", countLabel, destination]
        : [NSString stringWithFormat:@"Paste %@?", countLabel];
    BOOL trailing = [text hasSuffix:@"\n"] || [text hasSuffix:@"\r"];
    NSString *message = [NSString stringWithFormat:
        @"This text contains %lu line break%@%@. A line break can run the line before it as a command. To stop this question, turn off Confirm Multiline Paste in the Edit menu.",
        (unsigned long)breaks, breaks == 1 ? @"" : @"s",
        trailing ? @" (including a final Return)" : @""];
    pendingPaste = [text copy];
    LMReview *sheet = [LMReview presentIn:owner header:LMSizeHeader
        title:heading explanation:message
        confirm:@"Always Paste" target:self action:@selector(reviewPaste:)];
    if (!sheet) {
        [pendingPaste release];
        pendingPaste = nil;
        [self _syncFocusSpringsAnimated:NO];
        return;
    }
    [sheet offerSafeDefault:@"Paste"];
    [sheet setConstructive:YES];
    if ([[self superview] isKindOfClass:[NSSplitView class]]) {
        [sheet setHighlightView:self];
    }
    [sheet setTextScale:MAX(1,MIN(2,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]))
        touch:NO rightToLeft:[self userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft];
}

- (void)clearScrollback:(id)sender {
    (void)sender;
    [LTContextMenuView dismissInWindow:[self window]];
    scrollOffset = 0;
    keyboardSelection = hasSelection = NO;
    hasFindMatch = NO;
    if (sessionID && ![sessionHost length]) [LTSessionStore clearHistoryForSession:sessionID host:nil];
    if (session) {
        [session clearScrollback];
    }
    [self setNeedsDisplay:YES];
}

- (void)setFontSize:(CGFloat)size {
    if (size < LTMinFontSize) size = LTMinFontSize;
    if (size > LTMaxFontSize) size = LTMaxFontSize;
    if (fabs(size - fontSize) < 0.05) {
        return;
    }
    fontSize = size;
    [self _reloadFontsForSize:fontSize];
    [self _updateGridSizeForBounds:[self bounds]];
    [self setNeedsDisplay:YES];
}

- (NSRange)findPosition { return findPosition; }

- (NSUInteger)scrollbackOffset { return scrollOffset; }

- (void)setScrollbackOffset:(NSUInteger)offset {
    if (!session || [session isAltScreen]) {
        scrollOffset = 0;
        return;
    }
    NSUInteger sb = [session scrollbackCount];
    scrollOffset = MIN(offset, sb);
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
}

- (void)setGridResizeSuspended:(BOOL)suspended {
    if (gridResizeSuspended == suspended) return;
    gridResizeSuspended = suspended;
    if (!gridResizeSuspended) {
        [self _updateGridSizeForBounds:[self bounds]];
        [self setNeedsDisplay:YES];
    }
}

- (double)activePaneFocusAlpha {
    LMSpringAdvance(&focusAlphaSpring, LMMotionNow());
    return lmClamp01(focusAlphaSpring.value);
}

- (double)activePaneFocusSpan {
    LMSpringAdvance(&focusSpanSpring, LMMotionNow());
    return MAX(0.0, focusSpanSpring.value);
}

- (BOOL)isFocusTransitionAnimating {
    NSTimeInterval now = LMMotionNow();
    BOOL moving = LMSpringAdvance(&focusAlphaSpring, now);
    moving |= LMSpringAdvance(&focusSpanSpring, now);
    return moving || focusAlphaSpring.end != 0 || focusSpanSpring.end != 0;
}

- (void)_syncFocusSpringsAnimated:(BOOL)animated {
    BOOL split = [[self superview] isKindOfClass:[NSSplitView class]];
    BOOL activeTarget = (viewFocused && windowKey) || pendingPaste != nil;
    double target = (split && activeTarget) ? 1.0 : 0.0;
    NSTimeInterval now = LMMotionNow();
    BOOL instant = !animated || !focusSpringInitialized || !split || LMReducedMotion();
    LMSpringTargetSpec(&focusAlphaSpring, target, now, LMSpringEffectsFast, instant);
    LMSpringTargetSpec(&focusSpanSpring, target, now, LMSpringSpatialFast, instant);
    focusSpringInitialized = YES;
    for (NSView *anc = [self superview]; anc; anc = [anc superview]) {
        if ([anc respondsToSelector:@selector(syncPaneFocusAnimated:)]) {
            [anc syncPaneFocusAnimated:animated];
        }
    }
}

- (void)_appearanceDidChange:(NSNotification *)note {
    (void)note;
    LMAppearanceRefresh();
    [self setNeedsDisplay:YES];
}

- (void)findText:(NSString *)text backwards:(BOOL)backwards {
    findPosition = NSMakeRange(0, 0);
    if (!session) return;

    if (!text || [text length] == 0) {
        if (lastFindText) scrollOffset = MIN(preFindOffset, [session scrollbackCount]);
        [lastFindText release];
        lastFindText = nil;
        hasFindMatch = NO;
        [self setNeedsDisplay:YES];
        return;
    }

    NSUInteger total = [session totalVirtualRows];
    if (total == 0) {
        hasFindMatch = NO;
        [self setNeedsDisplay:YES];
        return;
    }

    if (!lastFindText) preFindOffset = scrollOffset;
    BOOL sameQuery = (lastFindText && [lastFindText caseInsensitiveCompare:text] == NSOrderedSame);
    NSUInteger startRow = 0;
    int startCol = 0;

    if (sameQuery && hasFindMatch && findMatchRow < total) {
        if (backwards) {
            if (findMatchStartCol > 0) {
                startRow = findMatchRow;
                startCol = findMatchStartCol - 1;
            } else {
                startRow = (findMatchRow == 0) ? (total - 1) : (findMatchRow - 1);
                startCol = [session cols] - 1;
            }
        } else {
            int maxCols = [session cols];
            if (findMatchEndCol + 1 < maxCols) {
                startRow = findMatchRow;
                startCol = findMatchEndCol + 1;
            } else {
                startRow = (findMatchRow + 1) % total;
                startCol = 0;
            }
        }
    } else {
        if (backwards) {
            startRow = total - 1;
            startCol = [session cols] - 1;
        } else {
            startRow = 0;
            startCol = 0;
        }
    }

    [lastFindText release];
    lastFindText = [text copy];

    NSUInteger matchRow = 0;
    int mStart = 0;
    int mEnd = 0;
    if ([session findText:text
                backwards:backwards
           fromVirtualRow:startRow
                      col:startCol
                 matchRow:&matchRow
                 startCol:&mStart
                   endCol:&mEnd position:&findPosition]) {
        hasFindMatch = YES;
        findMatchRow = matchRow;
        findMatchStartCol = mStart;
        findMatchEndCol = mEnd;

        // Scroll viewport so matched row is comfortably visible
        if (![session isAltScreen]) {
            NSUInteger sb = [session scrollbackCount];
            int visRows = [session rows];
            NSUInteger targetTop = 0;
            if (matchRow > (NSUInteger)(visRows / 2)) {
                targetTop = matchRow - (NSUInteger)(visRows / 2);
            }
            if (targetTop >= sb) {
                scrollOffset = 0;
            } else {
                scrollOffset = sb - targetTop;
            }
            [self _clampScrollOffset];
        }
    } else {
        hasFindMatch = NO;
    }

    [self setNeedsDisplay:YES];
}

// --- Fonts & Grid Geometry ---

- (void)_reloadFontsForSize:(CGFloat)size {
    id choice = [LTFontSettings() objectForKey:@"face"];
    NSFont *base = [choice isKindOfClass:[NSString class]] ? [NSFont fontWithName:choice size:size] : nil;
    if (!base) base = [NSFont fontWithName:@"GeistMonoNFM" size:size];
    NSFont *b = nil;
    NSFont *it = nil;
    NSFont *bi = nil;

    if ([[base fontName] isEqual:@"GeistMonoNFM"]) {
        b = [NSFont fontWithName:@"GeistMonoNFM-Bold" size:size];
        it = [NSFont fontWithName:@"GeistMonoNFM-Italic" size:size];
        bi = [NSFont fontWithName:@"GeistMonoNFM-BoldItalic" size:size];
    } else if (!base && (base = [NSFont fontWithName:@"DejaVuSansMono" size:size])) {
        b = [NSFont fontWithName:@"DejaVuSansMono-Bold" size:size];
        it = [NSFont fontWithName:@"DejaVuSansMono-Oblique" size:size];
        bi = [NSFont fontWithName:@"DejaVuSansMono-BoldOblique" size:size];
    } else if (!base) {
        base = [NSFont fontWithName:@"LiberationMono" size:size];
        if (base) {
            b = [NSFont fontWithName:@"LiberationMono-Bold" size:size];
            it = [NSFont fontWithName:@"LiberationMono-Italic" size:size];
            bi = [NSFont fontWithName:@"LiberationMono-BoldItalic" size:size];
        }
    }
    if (!base) {
        base = [NSFont fontWithName:@"FreeMono" size:size];
    }
    if (!base) {
        base = [NSFont userFixedPitchFontOfSize:size];
    }
    if (!base) {
        base = [NSFont systemFontOfSize:size];
    }

    NSFontManager *fm = [NSFontManager sharedFontManager];
    if (!b) b = [fm convertFont:base toHaveTrait:NSBoldFontMask];
    if (!it) it = [fm convertFont:base toHaveTrait:NSItalicFontMask];
    if (!bi) bi = [fm convertFont:(b ? b : base) toHaveTrait:NSItalicFontMask];

    if (!b) b = base;
    if (!it) it = base;
    if (!bi) bi = b;

    [regularFont release];
    [boldFont release];
    [italicFont release];
    [boldItalicFont release];

    regularFont = [base retain];
    boldFont = [b retain];
    italicFont = [it retain];
    boldItalicFont = [bi retain];

    NSDictionary *attrs = [NSDictionary dictionaryWithObject:regularFont
                                                      forKey:NSFontAttributeName];
    NSSize sampleSize = [@"MMMMMMMMMM" sizeWithAttributes:attrs];
    CGFloat measuredW = sampleSize.width / 10.0;
    if (measuredW < 4.0) {
        measuredW = [regularFont maximumAdvancement].width;
    }
    if (measuredW < 4.0) {
        measuredW = ceil(size * 0.6);
    }
    cellWidth = ceil(measuredW);

    CGFloat asc = [regularFont ascender];
    CGFloat desc = fabs([regularFont descender]);
    CGFloat naturalH = ceil(asc + desc);
    if (naturalH < sampleSize.height) {
        naturalH = ceil(sampleSize.height);
    }
    if (naturalH < size) {
        naturalH = ceil(size * 1.25);
    }
    fontAscent = asc;
    cellHeight = naturalH + 2.0;
}

- (void)_updateGridSizeForBounds:(NSRect)bounds {
    if (gridResizeSuspended || !session || cellWidth <= 0.0 || cellHeight <= 0.0) return;

    CGFloat availW = bounds.size.width - (padX * 2.0) - scrollbarWidth;
    CGFloat availH = bounds.size.height - (padY * 2.0);
    int newCols = (availW > cellWidth * 2.0) ? (int)floor(availW / cellWidth) : 2;
    int newRows = (availH > cellHeight) ? (int)floor(availH / cellHeight) : 1;
    if (newCols < 2) newCols = 2;
    if (newRows < 1) newRows = 1;

    if (newRows != [session rows] || newCols != [session cols]) {
        int oldCols = [session cols];
        BOOL wasScrolled = (![session isAltScreen] && scrollOffset > 0);
        NSUInteger oldSb = [session scrollbackCount];
        NSUInteger anchoredTopVRow = wasScrolled ? [self _topVisibleVirtualRow] : 0;
        BOOL hadPreFindAnchor = (![session isAltScreen] && lastFindText != nil && preFindOffset > 0);
        NSUInteger anchoredPreFindTopVRow = (hadPreFindAnchor && preFindOffset <= oldSb)
            ? (oldSb - preFindOffset) : 0;

        scrollRemainder = 0;
        [session resizeToRows:newRows
                         cols:newCols
                   pixelWidth:(int)(newCols * cellWidth)
                  pixelHeight:(int)(newRows * cellHeight)];

        NSUInteger newSb = [session scrollbackCount];
        if (wasScrolled) {
            scrollOffset = (newSb > anchoredTopVRow) ? (newSb - anchoredTopVRow) : 0;
        }
        if (hadPreFindAnchor) {
            preFindOffset = (newSb > anchoredPreFindTopVRow) ? (newSb - anchoredPreFindTopVRow) : 0;
        }
        [self _clampScrollOffset];
        // libvterm keeps virtual row identities. Remap both insertion boundaries
        // to the new stride, preserving a trailing edge on the previous row.
        if (hasSelection || keyboardSelection) {
            if (MAX(selAnchorRow,selEndRow) >= [session totalVirtualRows] ||
                MAX(selAnchorCol,selEndCol) >= newCols) [self _dismissSelection];
            else if (keyboardSelection) {
                NSInteger a = keyboardAnchor, b = keyboardCaret;
                keyboardAnchor = (a/oldCols)*newCols + a%oldCols;
                keyboardCaret = (b/oldCols)*newCols + b%oldCols;
                if (a > b && a%oldCols == 0) keyboardAnchor += oldCols - newCols;
                if (b > a && b%oldCols == 0) keyboardCaret += oldCols - newCols;
            }
        }
        if (findMatchEndCol >= newCols || findMatchRow >= [session totalVirtualRows]) hasFindMatch = NO;
    }
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self _updateGridSizeForBounds:[self bounds]];
    [self setNeedsDisplay:YES];
}

- (void)resizeWithOldSuperviewSize:(NSSize)oldSize {
    [super resizeWithOldSuperviewSize:oldSize];
    [self _updateGridSizeForBounds:[self bounds]];
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isOpaque {
    return YES;
}

// --- Focus & Window Key Notifications ---

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    NSWindow *oldWin = [self window];
    if (oldWin) {
        inputRevision++;
        [LTContextMenuView dismissInWindow:oldWin];
        [[NSNotificationCenter defaultCenter] removeObserver:self
                                                        name:NSWindowDidBecomeKeyNotification
                                                      object:oldWin];
        [[NSNotificationCenter defaultCenter] removeObserver:self
                                                        name:NSWindowDidResignKeyNotification
                                                      object:oldWin];
        [[NSNotificationCenter defaultCenter] removeObserver:self name:@"LumenKeyboardFocus" object:nil];
    }
    [super viewWillMoveToWindow:newWindow];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSWindow *win = [self window];
    if (win) {
        windowKey = [win isKeyWindow];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(_windowDidBecomeKey:)
                                                     name:NSWindowDidBecomeKeyNotification
                                                   object:win];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(_windowDidResignKey:)
                                                     name:NSWindowDidResignKeyNotification
                                                   object:win];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(_keyboardMoved:)
                                                     name:@"LumenKeyboardFocus"
                                                   object:nil];
    }
    [self _updateGridSizeForBounds:[self bounds]];
    [self _syncFocusSpringsAnimated:NO];
    [self setNeedsDisplay:YES];
}

- (void)_windowDidBecomeKey:(NSNotification *)note {
    (void)note;
    windowKey = YES;
    if (viewFocused) [self setJobFinished:NO];
    cursorBlinkPhaseOn = YES;
    if (viewFocused && session) {
        [session setFocus:YES];
    }
    [self _syncFocusSpringsAnimated:[[self window] isVisible]];
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
}

- (void)_windowDidResignKey:(NSNotification *)note {
    (void)note;
    [LTContextMenuView dismissInWindow:[self window]];
    windowKey = NO;
    cursorBlinkPhaseOn = YES;
    if (viewFocused && session) {
        [session setFocus:NO];
    }
    [self _syncFocusSpringsAnimated:[[self window] isVisible]];
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
}

// The theme says which window has the keyboard, 0 for none of ours. AppKit keeps its key window when a person
// goes to another app or minimizes this one, so the cursor went on blinking and no command counted as in the background.
- (void)_keyboardMoved:(NSNotification *)note {
    NSInteger number = [[note object] integerValue];
    if (!number && windowKey) [self _windowDidResignKey:note];
    else if (number && !windowKey && [[self window] isKeyWindow]) [self _windowDidBecomeKey:note];
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (int)lumenTextInputPurpose {
    // ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_TERMINAL (13) tells the OSK to show
    // the Linux modifier row (Esc, Tab, Ctrl, Alt, Super, arrows) and turn
    // off prose auto-correction.
    return 13;
}

- (void)lumenInsertCommittedText:(NSString *)text {
    if ([text length]) {
        [self insertText:text];
    }
}

- (BOOL)becomeFirstResponder {
    viewFocused = YES;
    [self setJobFinished:NO];
    cursorBlinkPhaseOn = YES;
    if (session) {
        [session setFocus:YES];
    }
    [self _syncFocusSpringsAnimated:[self window] != nil && [[self window] isVisible]];
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
    id server = GSCurrentServer();
    if ([server respondsToSelector:@selector(lumenSyncTextInput)]) {
        [server performSelector:@selector(lumenSyncTextInput) withObject:nil afterDelay:0.0];
    }
    return YES;
}

- (BOOL)resignFirstResponder {
    viewFocused = NO;
    cursorBlinkPhaseOn = YES;
    if (session) {
        [session setFocus:NO];
    }
    [self _syncFocusSpringsAnimated:[self window] != nil && [[self window] isVisible]];
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
    id server = GSCurrentServer();
    if ([server respondsToSelector:@selector(lumenSyncTextInput)]) {
        [server performSelector:@selector(lumenSyncTextInput) withObject:nil afterDelay:0.0];
    }
    return YES;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    if (sel_isEqual(act, @selector(copy:))) {
        return hasSelection;
    }
    if (sel_isEqual(act, @selector(paste:))) {
        return (session && [session isRunning]);
    }
    if (sel_isEqual(act, @selector(selectAll:))) {
        return [self lumenTouchTextEnabled];
    }
    if (sel_isEqual(act, @selector(clearScrollback:))) {
        return (session && [session scrollbackCount] > 0);
    }
    return YES;
}

- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    if ([event type] == NSRightMouseDown) {
        if (!([event modifierFlags] & NSShiftKeyMask) && [self paneUsesMouseReporting]) {
            [self rightMouseDown:event];
            return nil;
        }
        int row, col;
        [self _pointToGrid:[self convertPoint:[event locationInWindow] fromView:nil] outRow:&row outCol:&col];
        if (![self _isCellSelectedAtVirtualRow:[self _topVisibleVirtualRow]+row col:col]) [self _dismissSelection];
    }
    return [self menuForEvent:event];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    (void)event;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Terminal"] autorelease];

    NSMenuItem *copyItem = [[[NSMenuItem alloc] initWithTitle:@"Copy"
                                                       action:@selector(copy:)
                                                keyEquivalent:@""] autorelease];
    [copyItem setTarget:self];
    [copyItem setEnabled:hasSelection];
    [menu addItem:copyItem];

    NSMenuItem *pasteItem = [[[NSMenuItem alloc] initWithTitle:@"Paste"
                                                        action:@selector(paste:)
                                                 keyEquivalent:@""] autorelease];
    [pasteItem setTarget:self];
    [pasteItem setEnabled:[session isRunning]];
    [menu addItem:pasteItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *clearItem = [[[NSMenuItem alloc] initWithTitle:@"Clear Earlier Output"
                                                        action:@selector(clearScrollback:)
                                                 keyEquivalent:@""] autorelease];
    [clearItem setTarget:self];
    [clearItem setEnabled:[session scrollbackCount] > 0];
    [menu addItem:clearItem];

    return menu;
}

// --- Timers (Cursor Blink & Subtle Visual Bell) ---

- (void)_stopBlinkTimer {
    if (blinkTimerTarget) {
        [(LTViewTimerTarget *)blinkTimerTarget invalidateTarget];
        [blinkTimerTarget release];
        blinkTimerTarget = nil;
    }
    if (blinkTimer) {
        [blinkTimer invalidate];
        [blinkTimer release];
        blinkTimer = nil;
    }
    cursorBlinkPhaseOn = YES;
}

- (void)_updateBlinkTimer {
    BOOL shouldBlink = (session && [session isRunning] && [session isCursorBlink] &&
                        viewFocused && windowKey && scrollOffset == 0);
    if (shouldBlink && !blinkTimer) {
        LTViewTimerTarget *t = [[LTViewTimerTarget alloc] initWithView:self
                                                                action:@selector(_blinkTick)];
        blinkTimerTarget = t;
        blinkTimer = [[NSTimer scheduledTimerWithTimeInterval:0.55
                                                       target:t
                                                     selector:@selector(fire:)
                                                     userInfo:nil
                                                      repeats:YES] retain];
    } else if (!shouldBlink && blinkTimer) {
        [self _stopBlinkTimer];
    }
}

- (void)_blinkTick {
    cursorBlinkPhaseOn = !cursorBlinkPhaseOn;
    [self setNeedsDisplay:YES];
}

- (void)_stopBellTimer {
    if (bellTimerTarget) {
        [(LTViewTimerTarget *)bellTimerTarget invalidateTarget];
        [bellTimerTarget release];
        bellTimerTarget = nil;
    }
    if (bellTimer) {
        [bellTimer invalidate];
        [bellTimer release];
        bellTimer = nil;
    }
    visualBellActive = NO;
}

- (void)_bellClear {
    [self _stopBellTimer];
    [self setNeedsDisplay:YES];
}

// Copying keeps the selection, so pulse its highlight to acknowledge the copy.
- (void)_startCopyFlash {
    [self _stopCopyFlash];
    copyCheck = LMReducedMotion();
    copyFlash = copyCheck ? 0 : 1.0;
    copyFlashStart = LMMotionNow();
    copyFlashTimerTarget = [[LTViewTimerTarget alloc] initWithView:self
                                                            action:@selector(_copyFlashTick)];
    copyFlashTimer = [[NSTimer scheduledTimerWithTimeInterval:copyCheck ? LMTimeCopyCheck/1000.0 : 1.0 / 60.0
                                                       target:copyFlashTimerTarget
                                                     selector:@selector(fire:)
                                                     userInfo:nil
                                                      repeats:YES] retain];
    [self setNeedsDisplay:YES];
}

- (void)_stopCopyFlash {
    [(LTViewTimerTarget *)copyFlashTimerTarget invalidateTarget];
    [copyFlashTimerTarget release];
    copyFlashTimerTarget = nil;
    [copyFlashTimer invalidate];
    [copyFlashTimer release];
    copyFlashTimer = nil;
    copyFlash = 0.0;
    copyCheck = NO;
}

- (void)_copyFlashTick {
    NSTimeInterval elapsed = LMMotionNow() - copyFlashStart;
    if (copyCheck || elapsed >= LMMotionCopyPulse.milliseconds/1000) [self _stopCopyFlash];
    else copyFlash = 1.0 - LMMotionProgress(LMMotionCopyPulse, elapsed * 1000 / LMMotionCopyPulse.milliseconds);
    [self setNeedsDisplay:YES];
}

// --- LTSessionDelegate ---

- (void)terminalSessionDidUpdate:(LTSession *)s {
    (void)s;
    [self _clampScrollOffset];
    [self _updateBlinkTimer];
    [self setNeedsDisplay:YES];
}

- (void)terminalSession:(LTSession *)s didScrollbackPushLines:(NSUInteger)count {
    // Once the scrollback ring fills, virtual row zero advances.
    NSUInteger dropped = [s evictedLines] - evictedLinesSeen;
    evictedLinesSeen = [s evictedLines];
    if (lastFindText && preFindOffset) preFindOffset += count;
    if (dropped > findMatchRow) hasFindMatch = NO;
    else findMatchRow -= dropped;
    if (dropped > 0 && (hasSelection || keyboardSelection || selecting)) {
        if (dropped > MIN(selAnchorRow, selEndRow)) {
            selecting = NO;
            [self _dismissSelection];
        } else {
            selAnchorRow -= dropped;
            selEndRow -= dropped;
            if (keyboardSelection) {
                keyboardAnchor -= dropped * [s cols];
                keyboardCaret -= dropped * [s cols];
            }
        }
    }
    if (scrollOffset > 0) {
        scrollOffset += count;
        [self _clampScrollOffset];
    }
}

- (void)terminalSessionDidClearScrollback:(LTSession *)s {
    (void)s;
    scrollOffset = 0;
    keyboardSelection = hasSelection = NO;
    hasFindMatch = NO;
    [self setNeedsDisplay:YES];
}

- (void)terminalSession:(LTSession *)s didChangeTitle:(NSString *)title {
    if (title && [title length] >= 7 &&
        [[title substringToIndex:7] caseInsensitiveCompare:@"file://"] == NSOrderedSame) {
        if ([s remoteHost] || [sessionHost length]) {
            [lastRemoteOscTitle release];
            lastRemoteOscTitle = [title copy];
        }
        if (staleRemoteOscTitle && ![title isEqualToString:staleRemoteOscTitle]) {
            [staleRemoteOscTitle release];
            staleRemoteOscTitle = nil;
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalTitleDidChange
                                                        object:self];
}

- (void)terminalSessionDidBell:(LTSession *)s {
    (void)s;
    [self _stopBellTimer];
    visualBellActive = YES;
    LTViewTimerTarget *t = [[LTViewTimerTarget alloc] initWithView:self
                                                            action:@selector(_bellClear)];
    bellTimerTarget = t;
    bellTimer = [[NSTimer scheduledTimerWithTimeInterval:0.11
                                                  target:t
                                                selector:@selector(fire:)
                                                userInfo:nil
                                                 repeats:NO] retain];
    [self setNeedsDisplay:YES];
}

- (void)terminalSessionDidExit:(LTSession *)s status:(int)status {
    (void)s;
    (void)status;
    [self _stopBlinkTimer];
    [self setNeedsDisplay:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalDidExit
                                                        object:self];
}

- (void)terminalSession:(LTSession *)s didChangeElevated:(BOOL)isElevated {
    (void)s;
    (void)isElevated;
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalElevatedDidChange
                                                        object:self];
}

- (void)terminalSessionDidChangeContainer:(LTSession *)s {
    (void)s;
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalContainerDidChange
                                                        object:self];
}

- (void)terminalSessionDidChangeRemote:(LTSession *)s {
    if (![s remoteHost]) {
        NSString *current = [s terminalTitle];
        NSString *stale = (current && [current length] >= 7 &&
            [[current substringToIndex:7] caseInsensitiveCompare:@"file://"] == NSOrderedSame)
            ? current : lastRemoteOscTitle;
        if (stale != staleRemoteOscTitle && ![stale isEqual:staleRemoteOscTitle]) {
            [staleRemoteOscTitle release];
            staleRemoteOscTitle = [stale copy];
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LTTerminalRemoteDidChange
                                                        object:self];
}

- (void)terminalSession:(LTSession *)s didChangeAltScreen:(BOOL)alt {
    (void)s;
    if (alt) {
        scrollOffset = 0;
        keyboardSelection = hasSelection = NO;
        hasFindMatch = NO;
    }
    [self setNeedsDisplay:YES];
}

// --- Coordinates, Scrollback & Selection Helpers ---

- (NSUInteger)_topVisibleVirtualRow {
    if (!session || [session isAltScreen]) return 0;
    NSUInteger sb = [session scrollbackCount];
    if (scrollOffset >= sb) return 0;
    return sb - scrollOffset;
}

- (void)_clampScrollOffset {
    if (!session || [session isAltScreen]) {
        scrollOffset = 0;
        return;
    }
    NSUInteger sb = [session scrollbackCount];
    if (scrollOffset > sb) {
        scrollOffset = sb;
    }
}

- (void)_pointToGrid:(NSPoint)pt outRow:(int *)outVisRow outCol:(int *)outCol {
    int maxRows = session ? [session rows] : 1;
    int maxCols = session ? [session cols] : 1;
    int r = (int)floor((pt.y - padY) / cellHeight);
    int c = (int)floor((pt.x - padX) / cellWidth);
    if (r < 0) r = 0;
    if (r >= maxRows) r = maxRows - 1;
    if (c < 0) c = 0;
    if (c >= maxCols) c = maxCols - 1;
    if (outVisRow) *outVisRow = r;
    if (outCol) *outCol = c;
}

- (BOOL)_normalizedSelectionStartRow:(NSUInteger *)sRow
                            startCol:(int *)sCol
                              endRow:(NSUInteger *)eRow
                              endCol:(int *)eCol {
    if (!hasSelection) return NO;
    NSUInteger r0 = selAnchorRow, r1 = selEndRow;
    int c0 = selAnchorCol, c1 = selEndCol;
    if (r0 > r1 || (r0 == r1 && c0 > c1)) {
        NSUInteger tr = r0; r0 = r1; r1 = tr;
        int tc = c0; c0 = c1; c1 = tc;
    }
    if (sRow) *sRow = r0;
    if (sCol) *sCol = c0;
    if (eRow) *eRow = r1;
    if (eCol) *eCol = c1;
    return YES;
}

- (BOOL)_isCellSelectedAtVirtualRow:(NSUInteger)vrow col:(int)col {
    NSUInteger r0 = 0, r1 = 0;
    int c0 = 0, c1 = 0;
    if (![self _normalizedSelectionStartRow:&r0 startCol:&c0 endRow:&r1 endCol:&c1]) {
        return NO;
    }
    if (vrow < r0 || vrow > r1) return NO;
    if (r0 == r1) return (col >= c0 && col <= c1);
    if (vrow == r0) return (col >= c0);
    if (vrow == r1) return (col <= c1);
    return YES;
}

- (BOOL)_isCellFindMatchAtVirtualRow:(NSUInteger)vrow col:(int)col {
    return (hasFindMatch && vrow == findMatchRow &&
            col >= findMatchStartCol && col <= findMatchEndCol);
}

- (NSRect)_scrollbarTrackRect {
    NSRect b = [self bounds];
    return NSMakeRect(b.size.width - scrollbarWidth - 2.0,
                      padY,
                      scrollbarWidth,
                      b.size.height - (padY * 2.0));
}

- (NSRect)_scrollbarThumbRect {
    if (!session || [session isAltScreen]) return NSZeroRect;
    NSUInteger sb = [session scrollbackCount];
    if (sb == 0) return NSZeroRect;

    NSRect track = [self _scrollbarTrackRect];
    if (track.size.height < 20.0) return NSZeroRect;

    NSUInteger visRows = (NSUInteger)[session rows];
    NSUInteger total = sb + visRows;
    CGFloat thumbH = track.size.height * ((CGFloat)visRows / (CGFloat)total);
    if (thumbH < 24.0) thumbH = 24.0;
    if (thumbH > track.size.height) thumbH = track.size.height;

    // scrollOffset == sb -> top (ratio 0.0); scrollOffset == 0 -> bottom (ratio 1.0)
    CGFloat ratio = (CGFloat)(sb - scrollOffset) / (CGFloat)sb;
    CGFloat y = track.origin.y + ratio * (track.size.height - thumbH);
    CGFloat pillW = 5.0;
    CGFloat x = track.origin.x + (track.size.width - pillW) * 0.5;
    return NSMakeRect(x, y, pillW, thumbH);
}

- (void)_scrollFromScrollbarPoint:(NSPoint)pt {
    if (!session || [session isAltScreen]) return;
    NSUInteger sb = [session scrollbackCount];
    if (sb == 0) return;

    NSRect track = [self _scrollbarTrackRect];
    if (track.size.height <= 1.0) return;

    scrollRemainder = 0;
    CGFloat ratio = (pt.y - track.origin.y) / track.size.height;
    if (ratio < 0.0) ratio = 0.0;
    if (ratio > 1.0) ratio = 1.0;

    NSUInteger newOffset = (NSUInteger)llround((1.0 - ratio) * (double)sb);
    if (newOffset > sb) newOffset = sb;
    if (newOffset != scrollOffset) {
        scrollOffset = newOffset;
        [self setNeedsDisplay:YES];
    }
}

// --- Keyboard & Text Input ---

- (void)insertText:(id)string {
    if (!session || ![session isRunning]) return;
    inputRevision++;
    NSString *str = [string isKindOfClass:[NSAttributedString class]]
        ? [(NSAttributedString *)string string]
        : (NSString *)string;
    if (!str || [str length] == 0) return;

    if (scrollOffset > 0) {
        scrollOffset = 0;
        [self setNeedsDisplay:YES];
    }

    NSUInteger i = 0;
    NSUInteger len = [str length];
    while (i < len) {
        unichar u1 = [str characterAtIndex:i++];
        uint32_t cp = u1;
        if (u1 >= 0xD800 && u1 <= 0xDBFF && i < len) {
            unichar u2 = [str characterAtIndex:i];
            if (u2 >= 0xDC00 && u2 <= 0xDFFF) {
                i++;
                cp = 0x10000 + (((uint32_t)(u1 - 0xD800) << 10) | (uint32_t)(u2 - 0xDC00));
            }
        }
        [session sendUnichar:cp modifiers:VTERM_MOD_NONE];
    }
}

// The shell owns its cursor. Move a local selection boundary instead, then
// translate the half-open range to the inclusive cells used for mouse copying.
- (void)selectionChanged {
    inputRevision++;
    [self _stopCopyFlash];
    NSAccessibilityPostNotification(self, NSAccessibilitySelectedTextChangedNotification);
}

- (BOOL)wordAtOffset:(NSInteger)offset {
    VTermScreenCell cell;
    int cols = [session cols];
    [session getCellAtVirtualRow:offset/cols col:offset%cols outCell:&cell];
    if (offset%cols && (cell.width == 0 || cell.chars[0] == 0xFFFFFFFF))
        [session getCellAtVirtualRow:offset/cols col:offset%cols-1 outCell:&cell];
    return lt_is_word_codepoint(cell.chars[0]);
}

// Touch positions are virtual cell boundaries. A wide glyph occupies both
// cells, and a combining sequence belongs to the same cell as its base.
- (int)_leadingCellAtRow:(NSUInteger)row column:(int)col {
    if (col <= 0 || col >= [session cols]) return col;
    VTermScreenCell cell;
    [session getCellAtVirtualRow:row col:col outCell:&cell];
    return (cell.width == 0 || cell.chars[0] == 0xFFFFFFFF) ? col - 1 : col;
}

- (NSRange)_wordRangeAtRow:(NSUInteger)row column:(int)col {
    NSUInteger cols = [session cols], base = row * cols;
    BOOL word = [self wordAtOffset:base + col];
    int first = col, end = col + 1;
    while (first > 0 && [self wordAtOffset:base + first - 1] == word) first--;
    while (end < (int)cols && [self wordAtOffset:base + end] == word) end++;
    return NSMakeRange(base + first, end - first);
}

- (BOOL)lumenTouchTextEnabled {
    return [session cols] > 0 && [session totalVirtualRows] > 0 && ![self lumenHidesInput];
}

- (NSUInteger)lumenTouchScrollAxes {
    return session ? 1 : 0;
}

- (NSRange)lumenTouchTextRange {
    NSUInteger firstRow, lastRow;
    int firstCol, lastCol;
    if (![self lumenTouchTextEnabled] ||
        ![self _normalizedSelectionStartRow:&firstRow startCol:&firstCol endRow:&lastRow endCol:&lastCol])
        return NSMakeRange(NSNotFound, 0);
    NSUInteger cols = [session cols], start = firstRow * cols + firstCol;
    return NSMakeRange(start, lastRow * cols + lastCol + 1 - start);
}

// The trailing edge of a full selected line belongs on that line, even
// though its linear index is also the next line's leading edge.
- (BOOL)_touchTextPosition:(NSUInteger)index row:(NSUInteger *)row column:(int *)col {
    if (![self lumenTouchTextEnabled]) return NO;
    NSUInteger cols = [session cols], limit = [session totalVirtualRows] * cols;
    if (index > limit) return NO;
    *row = index / cols;
    *col = index % cols;
    NSRange range = [self lumenTouchTextRange];
    if (index && !*col && (index == limit ||
        (range.location != NSNotFound && index == NSMaxRange(range)))) {
        (*row)--;
        *col = cols;
    }
    return YES;
}

- (NSRect)lumenTouchTextCaret:(NSUInteger)index {
    NSUInteger row;
    int col;
    if (![self _touchTextPosition:index row:&row column:&col]) return NSZeroRect;
    NSInteger visibleRow = (NSInteger)row - (NSInteger)[self _topVisibleVirtualRow];
    return NSMakeRect(padX + col * cellWidth, padY + visibleRow * cellHeight, 1, cellHeight);
}

- (NSUInteger)lumenTouchTextIndex:(NSPoint)local {
    if (![self lumenTouchTextEnabled] || !isfinite(local.x) || !isfinite(local.y)) return NSNotFound;
    int visibleRow, col;
    [self _pointToGrid:local outRow:&visibleRow outCol:&col];
    NSUInteger row = [self _topVisibleVirtualRow] + visibleRow;
    col = [self _leadingCellAtRow:row column:col];
    VTermScreenCell cell;
    [session getCellAtVirtualRow:row col:col outCell:&cell];
    int end = MIN([session cols], col + MAX(1, cell.width));
    int edge = local.x < padX + (col + end) * cellWidth / 2 ? col : end;
    return row * [session cols] + edge;
}

- (void)_selectCellRange:(NSRange)range {
    NSUInteger cols = [session cols], limit = [session totalVirtualRows] * cols;
    selecting = NO;
    if (!range.length || range.location >= limit) {
        [self _dismissSelection];
        return;
    }
    NSUInteger last = range.location + MIN(range.length, limit - range.location) - 1;
    selAnchorRow = range.location / cols;
    selAnchorCol = [self _leadingCellAtRow:selAnchorRow column:range.location % cols];
    selEndRow = last / cols;
    int leading = [self _leadingCellAtRow:selEndRow column:last % cols];
    VTermScreenCell cell;
    [session getCellAtVirtualRow:selEndRow col:leading outCell:&cell];
    selEndCol = MIN((int)cols - 1, leading + MAX(1, cell.width) - 1);
    keyboardSelection = NO;
    hasSelection = YES;
    [self selectionChanged];
    [self setNeedsDisplay:YES];
}

- (void)lumenTouchTextSelect:(NSRange)range {
    if ([self lumenTouchTextEnabled]) [self _selectCellRange:range];
}

- (void)lumenTouchTextTap:(NSPoint)local count:(NSInteger)count {
    [LTContextMenuView dismissInWindow:[self window]];
    [[self window] makeFirstResponder:self];
    if (![self lumenTouchTextEnabled]) return;
    if (count < 2 || !isfinite(local.x) || !isfinite(local.y)) {
        [self _selectCellRange:NSMakeRange(NSNotFound, 0)];
        return;
    }

    int visibleRow, col;
    [self _pointToGrid:local outRow:&visibleRow outCol:&col];
    NSUInteger row = [self _topVisibleVirtualRow] + visibleRow;
    int cols = [session cols];
    col = [self _leadingCellAtRow:row column:col];
    VTermScreenCell cell;
    [session getCellAtVirtualRow:row col:col outCell:&cell];
    if (count == 2 && (!cell.chars[0] || cell.chars[0] == ' ')) {
        [self _selectCellRange:NSMakeRange(NSNotFound, 0)];
        return;
    }
    [self _selectCellRange:count >= 3 ? NSMakeRange(row * cols, cols)
                                      : [self _wordRangeAtRow:row column:col]];
}

- (NSString *)lumenTouchTextSample:(NSUInteger)index caret:(NSUInteger *)offset {
    if (offset) *offset = 0;
    NSUInteger row;
    int col;
    if (![self _touchTextPosition:index row:&row column:&col]) return nil;
    col = [self _leadingCellAtRow:row column:col];
    int first = [self _leadingCellAtRow:row column:MAX(0, col - 8)];
    if (offset) *offset = [[session textInVirtualRow:row startCol:first endCol:col - 1 trimTrailing:NO] length];
    return [session textInVirtualRow:row startCol:first endCol:col + 7 trimTrailing:NO];
}

- (void)lumenTouchTextScroll:(NSInteger)direction {
    if (!direction || ![self lumenTouchTextEnabled] || [session isAltScreen]) return;
    NSInteger next = (NSInteger)scrollOffset + (direction < 0 ? 1 : -1);
    if (next >= 0 && (NSUInteger)next <= [session scrollbackCount])
        [self setScrollbackOffset:next];
}

- (void)selectAll:(id)sender {
    (void)sender;
    [self lumenTouchTextSelect:NSMakeRange(0, [session totalVirtualRows] * [session cols])];
}

- (void)_extendSelection:(unichar)arrow byWord:(BOOL)word {
    NSInteger cols = [session cols], rows = [session totalVirtualRows];
    if ((!hasSelection && !keyboardSelection) || cols <= 0 || rows <= 0 || selecting) return;
    NSInteger limit = cols * rows;
    if (!keyboardSelection) {
        // Mouse endpoints include both cells. Keep the last moved edge active.
        NSInteger anchor = selAnchorRow * cols + selAnchorCol;
        NSInteger end = selEndRow * cols + selEndCol;
        keyboardAnchor = anchor + (anchor > end);
        keyboardCaret = end + (end >= anchor);
    }
    NSInteger delta = arrow == NSLeftArrowFunctionKey ? -1 : arrow == NSRightArrowFunctionKey ? 1 :
                      arrow == NSUpArrowFunctionKey ? -cols : cols;
    NSInteger next = keyboardCaret + delta;
    if (next < 0 || next > limit) return;
    if (word) {
        BOOL initial = [self wordAtOffset:MIN(next,keyboardCaret)];
        while (next > 0 && next < limit && (next%cols || [session isVirtualRowContinuation:next/cols]) &&
               [self wordAtOffset:next - (delta < 0)] == initial) next += delta;
    }
    if (next < limit && next % cols) {
        VTermScreenCell cell;
        [session getCellAtVirtualRow:next / cols col:next % cols outCell:&cell];
        if (cell.width == 0 || cell.chars[0] == 0xFFFFFFFF)
            next += delta == 1 ? 1 : -1;
    }
    keyboardCaret = next;
    keyboardSelection = YES;
    hasSelection = next != keyboardAnchor;
    if (hasSelection) {
        NSInteger start = MIN(next, keyboardAnchor), end = MAX(next, keyboardAnchor) - 1;
        selAnchorRow = start / cols;
        selAnchorCol = start % cols;
        selEndRow = end / cols;
        selEndCol = end % cols;
    }
    if (!hasSelection) {
        selAnchorRow = selEndRow = MIN(next / cols, rows-1);
        selAnchorCol = selEndCol = next % cols;
    }
    [self selectionChanged];
    NSInteger row = MIN(next / cols, rows - 1);
    NSInteger top = [self _topVisibleVirtualRow];
    if (row < top) scrollOffset += top - row;
    else if (row >= top + [session rows]) scrollOffset = rows - 1 - row;
    [self setNeedsDisplay:YES];
}

- (void)_dismissSelection {
    if (!hasSelection && !keyboardSelection) return;
    keyboardSelection = hasSelection = NO;
    [self selectionChanged];
    [self setNeedsDisplay:YES];
}

// The outer client stays on the primary screen for native scrollback. Ask
// the local server about the inner program only for ambiguous input, caching
// across key repeats and wheel events. Never block input on an SSH request.
- (void)_refreshPaneMode {
    if (!sessionID || [sessionHost length] || ![session isRunning]) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - modeCheckedAt <= 0.35) return;
    modeCheckedAt = now;
    for (NSDictionary *info in [LTSessionStore sessionsForHost:nil error:NULL]) {
        if (![[info objectForKey:@"id"] isEqual:sessionID]) continue;
        paneAlternate = [[info objectForKey:@"alternate"] boolValue];
        paneMouse = [[info objectForKey:@"mouse"] boolValue];
        break;
    }
}

- (BOOL)paneUsesAlternateScreen {
    if ([session isAltScreen]) return YES;
    if (!sessionID || [sessionHost length] || ![session isRunning]) return NO;
    [self _refreshPaneMode];
    return paneAlternate;
}

- (BOOL)lumenWantsFunctionKeys { return YES; }

- (BOOL)paneUsesMouseReporting {
    if (!session || ![session isRunning] || [session mouseMode] == VTERM_PROP_MOUSE_NONE) return NO;
    if (!sessionID) return YES;
    if ([sessionHost length]) return NO;
    [self _refreshPaneMode];
    return paneMouse;
}

- (void)keyDown:(NSEvent *)event {
    if (!session) return;
    // Staging brings this window forward. A Return already on its way to
    // another app must not run a command that nobody has read yet.
    if (stagedAt && [NSDate timeIntervalSinceReferenceDate] - stagedAt < LTStagedReturnDelay) {
        NSString *typed = [event charactersIgnoringModifiers];
        unichar key = [typed length] ? [typed characterAtIndex:0] : 0;
        if (key == '\r' || key == '\n' || key == NSEnterCharacter) return;
    }
    inputRevision++;
    scrollRemainder = 0;

    NSEventModifierFlags mods = [event modifierFlags];
    BOOL shift = (mods & NSShiftKeyMask) != 0;
    // libgnustep-wayland maps the physical Control key to NSCommandKeyMask.
    BOOL ctrl  = (mods & (NSControlKeyMask | NSCommandKeyMask)) != 0;
    BOOL alt   = (mods & NSAlternateKeyMask) != 0;
    BOOL numpad = (mods & NSNumericPadKeyMask) != 0;

    NSString *chars = [event characters];
    NSString *unmod = [event charactersIgnoringModifiers];
    unichar ch = (chars && [chars length] > 0) ? [chars characterAtIndex:0] : 0;
    unichar uch = (unmod && [unmod length] > 0) ? [unmod characterAtIndex:0] : ch;

    // Local clipboard shortcuts (Ctrl+Shift+C/V and Ctrl+Insert / Shift+Insert)
    if (ctrl && shift && !alt) {
        if (uch == 'c' || uch == 'C') {
            [self copy:self];
            return;
        }
        if (uch == 'v' || uch == 'V') {
            [self paste:self];
            return;
        }
    }
    if (uch == NSInsertFunctionKey && !alt) {
        if (shift && !ctrl) {
            [self paste:self];
            return;
        }
        if (ctrl && !shift) {
            [self copy:self];
            return;
        }
    }

    BOOL arrow = uch == NSLeftArrowFunctionKey || uch == NSRightArrowFunctionKey ||
                 uch == NSUpArrowFunctionKey || uch == NSDownArrowFunctionKey;
    BOOL pageKey = uch == NSPageUpFunctionKey || uch == NSPageDownFunctionKey ||
                   uch == NSHomeFunctionKey || uch == NSEndFunctionKey;
    if (shift && !alt && arrow && (!ctrl || uch == NSLeftArrowFunctionKey || uch == NSRightArrowFunctionKey) &&
        (hasSelection || keyboardSelection) &&
        ![self paneUsesAlternateScreen]) {
        [self _extendSelection:uch byWord:ctrl];
        return;
    }
    if (shift && !ctrl && !alt && pageKey && ![self paneUsesAlternateScreen]) {
        NSUInteger page = (NSUInteger)([session rows] > 2 ? [session rows] - 1 : 1);
        if (uch == NSPageUpFunctionKey) {
            scrollOffset += page;
            [self _clampScrollOffset];
            [self setNeedsDisplay:YES];
            return;
        }
        if (uch == NSPageDownFunctionKey) {
            scrollOffset = (scrollOffset > page) ? (scrollOffset - page) : 0;
            [self setNeedsDisplay:YES];
            return;
        }
        if (uch == NSHomeFunctionKey) {
            scrollOffset = [session scrollbackCount];
            [self setNeedsDisplay:YES];
            return;
        }
        if (uch == NSEndFunctionKey) {
            scrollOffset = 0;
            [self setNeedsDisplay:YES];
            return;
        }
    }

    // Any other key dismisses a mouse or keyboard selection. Escape stops here.
    if (hasSelection || keyboardSelection) {
        [self _dismissSelection];
        if (!ctrl && !alt && uch == 27) return;
    }

    if (![session isRunning]) {
        return;
    }

    // Snap back to live output when typing into active shell
    if (scrollOffset > 0) {
        scrollOffset = 0;
        [self setNeedsDisplay:YES];
    }

    // Reset blink phase so cursor stays visible while actively typing
    cursorBlinkPhaseOn = YES;

    VTermModifier vmod = VTERM_MOD_NONE;
    if (shift) vmod = (VTermModifier)(vmod | VTERM_MOD_SHIFT);
    if (alt)   vmod = (VTermModifier)(vmod | VTERM_MOD_ALT);
    if (ctrl)  vmod = (VTermModifier)(vmod | VTERM_MOD_CTRL);

    // Special function keys
    VTermKey specialKey = VTERM_KEY_NONE;
    switch (uch) {
        case NSUpArrowFunctionKey:     specialKey = VTERM_KEY_UP; break;
        case NSDownArrowFunctionKey:   specialKey = VTERM_KEY_DOWN; break;
        case NSLeftArrowFunctionKey:   specialKey = VTERM_KEY_LEFT; break;
        case NSRightArrowFunctionKey:  specialKey = VTERM_KEY_RIGHT; break;
        case NSInsertFunctionKey:      specialKey = VTERM_KEY_INS; break;
        case NSDeleteFunctionKey:      specialKey = VTERM_KEY_DEL; break;
        case NSHomeFunctionKey:        specialKey = VTERM_KEY_HOME; break;
        case NSEndFunctionKey:         specialKey = VTERM_KEY_END; break;
        case NSPageUpFunctionKey:      specialKey = VTERM_KEY_PAGEUP; break;
        case NSPageDownFunctionKey:    specialKey = VTERM_KEY_PAGEDOWN; break;
        case 0x0019: // Backtab (Shift+Tab)
            specialKey = VTERM_KEY_TAB;
            vmod = (VTermModifier)(vmod | VTERM_MOD_SHIFT);
            break;
        default:
            if (uch >= NSF1FunctionKey && uch <= NSF12FunctionKey) {
                specialKey = VTERM_KEY_FUNCTION((int)(uch - NSF1FunctionKey + 1));
            }
            break;
    }

    if (specialKey != VTERM_KEY_NONE) {
        [session sendKey:specialKey modifiers:vmod];
        return;
    }

    // Control key chords (Ctrl+A..Z, Ctrl+Space, Ctrl+[, Ctrl+\, Ctrl+], Ctrl+^, Ctrl+_)
    if (ctrl) {
        if (uch == 0x7F || uch == 0x08 || ch == 0x7F || ch == 0x08) {
            [session sendKey:VTERM_KEY_BACKSPACE modifiers:vmod];
            return;
        }
        if (uch == '\r' || uch == '\n') {
            [session sendKey:VTERM_KEY_ENTER modifiers:vmod];
            return;
        }
        if (uch == '\t') {
            [session sendKey:VTERM_KEY_TAB modifiers:vmod];
            return;
        }
        if (uch == 0x1B) {
            [session sendKey:VTERM_KEY_ESCAPE modifiers:vmod];
            return;
        }
        if ((uch >= 'a' && uch <= 'z') || (uch >= 'A' && uch <= 'Z')) {
            VTermModifier cmod = (VTermModifier)(VTERM_MOD_CTRL | (alt ? VTERM_MOD_ALT : 0));
            [session sendUnichar:(uint32_t)tolower((int)uch) modifiers:cmod];
            return;
        }
        int ctrlByte = -1;
        if (uch == ' ' || uch == '@' || uch == '2') ctrlByte = 0x00;
        else if (uch == '[' || uch == '3')          ctrlByte = 0x1B;
        else if (uch == '\\' || uch == '4')         ctrlByte = 0x1C;
        else if (uch == ']' || uch == '5')          ctrlByte = 0x1D;
        else if (uch == '^' || uch == '6')          ctrlByte = 0x1E;
        else if (uch == '_' || uch == '7' || uch == '/') ctrlByte = 0x1F;
        else if (ch > 0 && ch < 0x20)               ctrlByte = (int)ch;

        if (ctrlByte >= 0) {
            char b = (char)ctrlByte;
            if (alt) {
                char seq[2] = { 0x1B, b };
                [session writeBytes:seq length:2];
            } else {
                [session writeBytes:&b length:1];
            }
            return;
        }
    }

    // Standard non-Ctrl control characters (Enter, Tab, Backspace, Escape)
    if (ch == '\r' || ch == '\n' || (ch == 0x03 && numpad)) {
        if (shift && !alt && sessionID && ![sessionHost length]) {
            // The local session server translates this back to plain Return
            // unless the foreground application requested modified keys.
            static const char shiftedReturn[] = "\033[27;2;13~";
            [session writeBytes:shiftedReturn length:sizeof(shiftedReturn) - 1];
            return;
        }
        [session sendKey:VTERM_KEY_ENTER modifiers:(VTermModifier)(vmod & ~VTERM_MOD_SHIFT)];
        return;
    }
    if (ch == '\t') {
        [session sendKey:VTERM_KEY_TAB modifiers:vmod];
        return;
    }
    if (ch == 0x7F || ch == 0x08) {
        [session sendKey:VTERM_KEY_BACKSPACE modifiers:vmod];
        return;
    }
    if (ch == 0x1B) {
        [session sendKey:VTERM_KEY_ESCAPE modifiers:vmod];
        return;
    }

    // Printable & Unicode input (including Alt/Meta prefixes and surrogate pairs)
    if (chars && [chars length] > 0) {
        BOOL sendAltMod = (alt && unmod && [chars isEqualToString:unmod]);
        VTermModifier textMod = sendAltMod ? VTERM_MOD_ALT : VTERM_MOD_NONE;
        NSUInteger i = 0;
        NSUInteger len = [chars length];
        while (i < len) {
            unichar u1 = [chars characterAtIndex:i++];
            uint32_t cp = u1;
            if (u1 >= 0xD800 && u1 <= 0xDBFF && i < len) {
                unichar u2 = [chars characterAtIndex:i];
                if (u2 >= 0xDC00 && u2 <= 0xDFFF) {
                    i++;
                    cp = 0x10000 + (((uint32_t)(u1 - 0xD800) << 10) | (uint32_t)(u2 - 0xDC00));
                }
            }
            [session sendUnichar:cp modifiers:textMod];
        }
    }
}

// --- Mouse Handling (Selection, Scrolling, Mouse Reporting) ---

- (VTermModifier)_vtermModsFromEvent:(NSEvent *)event {
    NSEventModifierFlags mods = [event modifierFlags];
    VTermModifier vmod = VTERM_MOD_NONE;
    if (mods & NSShiftKeyMask)     vmod = (VTermModifier)(vmod | VTERM_MOD_SHIFT);
    if (mods & NSAlternateKeyMask) vmod = (VTermModifier)(vmod | VTERM_MOD_ALT);
    if (mods & (NSControlKeyMask | NSCommandKeyMask)) vmod = (VTermModifier)(vmod | VTERM_MOD_CTRL);
    return vmod;
}

- (void)mouseDown:(NSEvent *)event {
    [LTContextMenuView dismissInWindow:[self window]];
    if ([self window]) {
        [[self window] makeFirstResponder:self];
    }
    if (!session) return;

    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

    // Check scrollbar hit first
    if (![session isAltScreen] && [session scrollbackCount] > 0) {
        NSRect track = [self _scrollbarTrackRect];
        if (NSPointInRect(pt, NSInsetRect(track, -3.0, 0.0))) {
            draggingScrollbar = YES;
            [self _scrollFromScrollbarPoint:pt];
            return;
        }
    }

    int visRow = 0, col = 0;
    [self _pointToGrid:pt outRow:&visRow outCol:&col];
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

    if ([self paneUsesMouseReporting] && !shift) {
        mouseDownForwarded = YES;
        lastMouseRow = visRow;
        lastMouseCol = col;
        VTermModifier vmod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:visRow col:col modifiers:vmod];
        [session sendMouseButton:1 pressed:YES modifiers:vmod];
        return;
    }

    mouseDownForwarded = NO;
    [pressedURL release]; pressedURL = nil;
    if (shift || [event clickCount] < 2) [self selectionChanged];
    NSUInteger vrow = [self _topVisibleVirtualRow] + (NSUInteger)visRow;
    NSUInteger total = [session totalVirtualRows];
    if (total == 0) return;
    if (vrow >= total) vrow = total - 1;

    // Wayland maps physical Control to Command. Respect application mouse capture above.
    if (!shift && [event clickCount] == 1 && ([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        NSPointInRect(pt, NSMakeRect(padX, padY, cellWidth * [session cols], cellHeight * [session rows]))) {
        pressedURL = [[session webURLAtVirtualRow:vrow col:col] copy];
    }

    if (col > 0) {
        VTermScreenCell hit;
        [session getCellAtVirtualRow:vrow col:col outCell:&hit];
        if (hit.width == 0 || hit.chars[0] == 0xFFFFFFFF) col--;
    }
    if (shift && (hasSelection || keyboardSelection)) {
        [pressedURL release]; pressedURL = nil;
        NSInteger cols = [session cols];
        if (keyboardSelection) {
            NSInteger target = vrow * cols + col;
            NSInteger fixed = keyboardAnchor - (target < keyboardAnchor);
            selAnchorRow = fixed / cols;
            selAnchorCol = fixed % cols;
        }
        selEndRow = vrow;
        selEndCol = col;
        keyboardSelection = NO;
        hasSelection = selecting = YES;
        [self setNeedsDisplay:YES];
        return;
    }

    keyboardSelection = NO;
    NSInteger clicks = [event clickCount];
    if (clicks >= 2) {
        int cols = [session cols];
        [self _selectCellRange:clicks >= 3 ? NSMakeRange(vrow * cols, cols)
                                           : [self _wordRangeAtRow:vrow column:col]];
        return;
    }

    // Single click: begin drag selection
    selecting = YES;
    keyboardSelection = hasSelection = NO;
    selAnchorRow = vrow;
    selAnchorCol = col;
    selEndRow = vrow;
    selEndCol = col;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    if (!session) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];

    if (draggingScrollbar) {
        [self _scrollFromScrollbarPoint:pt];
        return;
    }

    int visRow = 0, col = 0;
    [self _pointToGrid:pt outRow:&visRow outCol:&col];

    if (mouseDownForwarded) {
        if (visRow != lastMouseRow || col != lastMouseCol) {
            lastMouseRow = visRow;
            lastMouseCol = col;
            [session sendMouseMoveRow:visRow col:col modifiers:[self _vtermModsFromEvent:event]];
        }
        return;
    }

    if (!selecting) return;

    [pressedURL release]; pressedURL = nil;
    // Gentle auto-scroll when dragging past top or bottom edge
    if (![session isAltScreen]) {
        if (pt.y < padY && scrollOffset < [session scrollbackCount]) {
            scrollOffset++;
        } else if (pt.y > [self bounds].size.height - padY && scrollOffset > 0) {
            scrollOffset--;
        }
    }

    NSUInteger vrow = [self _topVisibleVirtualRow] + (NSUInteger)visRow;
    NSUInteger total = [session totalVirtualRows];
    if (total > 0 && vrow >= total) vrow = total - 1;

    VTermScreenCell hit;
    [session getCellAtVirtualRow:vrow col:col outCell:&hit];
    BOOL backwards = vrow < selAnchorRow || (vrow == selAnchorRow && col < selAnchorCol);
    if (backwards && col && (hit.width == 0 || hit.chars[0] == 0xFFFFFFFF)) col--;
    if (!backwards && hit.width == 2 && col+1 < [session cols]) col++;
    selEndRow = vrow;
    selEndCol = col;
    hasSelection = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (draggingScrollbar) {
        draggingScrollbar = NO;
        [self setNeedsDisplay:YES];
        return;
    }

    if (mouseDownForwarded) {
        mouseDownForwarded = NO;
        if (session && [session isRunning]) {
            NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
            int visRow = 0, col = 0;
            [self _pointToGrid:pt outRow:&visRow outCol:&col];
            VTermModifier vmod = [self _vtermModsFromEvent:event];
            [session sendMouseMoveRow:visRow col:col modifiers:vmod];
            [session sendMouseButton:1 pressed:NO modifiers:vmod];
        }
        return;
    }

    if (selecting && pressedURL) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        int row, col;
        [self _pointToGrid:pt outRow:&row outCol:&col];
        if ([pressedURL isEqual:[session webURLAtVirtualRow:[self _topVisibleVirtualRow]+row col:col]]) {
            @try {
                [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gio"
                    arguments:[NSArray arrayWithObjects:@"open", @"--", pressedURL, nil]];
            } @catch (NSException *exception) { NSBeep(); }
        }
    }
    [pressedURL release]; pressedURL = nil;
    selecting = NO;
    if (hasSelection) [self selectionChanged];
}

- (void)otherMouseDown:(NSEvent *)event {
    [LTContextMenuView dismissInWindow:[self window]];
    if (!session || ![session isRunning]) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    int visRow = 0, col = 0;
    [self _pointToGrid:pt outRow:&visRow outCol:&col];
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;

    if ([self paneUsesMouseReporting] && !shift) {
        VTermModifier vmod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:visRow col:col modifiers:vmod];
        [session sendMouseButton:2 pressed:YES modifiers:vmod];
        return;
    }
    // No PRIMARY transport on this seat. Never substitute the regular clipboard.
}

- (void)otherMouseUp:(NSEvent *)event {
    if (!session || ![session isRunning]) return;
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
    if ([self paneUsesMouseReporting] && !shift) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        int visRow = 0, col = 0;
        [self _pointToGrid:pt outRow:&visRow outCol:&col];
        VTermModifier vmod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:visRow col:col modifiers:vmod];
        [session sendMouseButton:2 pressed:NO modifiers:vmod];
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    if ([self window]) {
        [[self window] makeFirstResponder:self];
    }
    if (!session) return;

    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
    if ([self paneUsesMouseReporting] && !shift) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        int visRow = 0, col = 0;
        [self _pointToGrid:pt outRow:&visRow outCol:&col];
        VTermModifier vmod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:visRow col:col modifiers:vmod];
        [session sendMouseButton:3 pressed:YES modifiers:vmod];
        return;
    }

    int row, col;
    [self _pointToGrid:[self convertPoint:[event locationInWindow] fromView:nil] outRow:&row outCol:&col];
    if (![self _isCellSelectedAtVirtualRow:[self _topVisibleVirtualRow]+row col:col]) [self _dismissSelection];
    [LTContextMenuView openForTerminalView:self
                             atWindowPoint:[event locationInWindow]
                                   canCopy:hasSelection
                                  canPaste:[session isRunning]
                                  canClear:([session scrollbackCount] > 0)];
}

- (void)rightMouseUp:(NSEvent *)event {
    if (!session || ![session isRunning]) return;
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
    if ([self paneUsesMouseReporting] && !shift) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        int visRow = 0, col = 0;
        [self _pointToGrid:pt outRow:&visRow outCol:&col];
        VTermModifier vmod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:visRow col:col modifiers:vmod];
        [session sendMouseButton:3 pressed:NO modifiers:vmod];
    }
}

- (BOOL)canCoast {
    return !LMReducedMotion() && ![self paneUsesMouseReporting] && ![self paneUsesAlternateScreen];
}

- (void)scrollWheel:(NSEvent *)event {
    if (!session) return;
    BOOL precise = [event respondsToSelector:@selector(lumenScrollSource)];
    BOOL momentum = precise && [event lumenIsMomentum];
    BOOL wheel = !precise || [event lumenIsMouseWheel];
    BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
    BOOL report = [self paneUsesMouseReporting] && !shift;
    BOOL alternate = !report && [self paneUsesAlternateScreen];
    if (momentum && (report || alternate || LMReducedMotion())) return;
    CGFloat scale = MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    CGFloat step = MIN(LMScrollWheelStep * scale, NSHeight([self bounds]) * LMScrollWheelViewportCap);
    CGFloat dy = precise ? (wheel ? [event lumenDetentsY] * step : [event lumenSurfaceDeltaY])
                         : [event deltaY] * step;
    if (!dy || !isfinite(dy)) return;
    NSInteger mode = report ? (wheel ? 1 : 3) : alternate ? 2 : 0;
    if (mode != scrollMode) { scrollRemainder = 0; scrollMode = mode; }
    if (!mode && !momentum && precise && [event lumenScrollSource] == 2 &&
        !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask)) &&
        [[self window] respondsToSelector:@selector(trackTerminal:at:)])
        [[self window] trackTerminal:self at:[event locationInWindow]];
    // Accumulate signed surface units until the destination can consume one
    // event. A reporting client gets one mouse button per wheel detent.
    CGFloat unit = report && wheel ? step : cellHeight;
    if (unit <= 0) return;
    CGFloat amount = scrollRemainder + dy;
    if (!mode) amount = MAX(-(CGFloat)scrollOffset * unit,
        MIN(((CGFloat)[session scrollbackCount] - scrollOffset) * unit, amount));
    NSInteger lines = trunc(amount / unit);
    scrollRemainder = amount - lines * unit;
    if (!lines) return;
    if (report) {
        NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
        int row, col;
        [self _pointToGrid:pt outRow:&row outCol:&col];
        VTermModifier mod = [self _vtermModsFromEvent:event];
        [session sendMouseMoveRow:row col:col modifiers:mod];
        int button = lines > 0 ? 4 : 5;
        for (NSInteger i = 0; i < MIN(labs(lines), 64); i++) {
            [session sendMouseButton:button pressed:YES modifiers:mod];
            [session sendMouseButton:button pressed:NO modifiers:mod];
        }
    } else if (alternate) {
        for (NSInteger i = 0; i < MIN(labs(lines), 64); i++)
            [session sendKey:lines > 0 ? VTERM_KEY_UP : VTERM_KEY_DOWN modifiers:VTERM_MOD_NONE];
    } else {
        scrollOffset = (NSInteger)scrollOffset + lines;
        [self setNeedsDisplay:YES];
    }
}

// A text glyph stops at the font's line box. TUI rules must span the
// entire grid cell, including leading. Only replace solid box strokes,
// leaving dashed rules, decorative glyphs and ordinary punctuation alone.
static BOOL lt_draw_box(uint32_t cp, NSRect cell, NSColor *ink) {
    enum { L = 1, R = 2, U = 4, D = 8 };
    int arms;
    BOOL heavy = NO, rounded = NO;
    switch (cp) {
        case 0x2500: case 0x2501: arms = L|R; heavy = cp == 0x2501; break;
        case 0x2502: case 0x2503: arms = U|D; heavy = cp == 0x2503; break;
        case 0x250c: case 0x250f: arms = R|D; heavy = cp == 0x250f; break;
        case 0x2510: case 0x2513: arms = L|D; heavy = cp == 0x2513; break;
        case 0x2514: case 0x2517: arms = R|U; heavy = cp == 0x2517; break;
        case 0x2518: case 0x251b: arms = L|U; heavy = cp == 0x251b; break;
        case 0x251c: case 0x2523: arms = R|U|D; heavy = cp == 0x2523; break;
        case 0x2524: case 0x252b: arms = L|U|D; heavy = cp == 0x252b; break;
        case 0x252c: case 0x2533: arms = L|R|D; heavy = cp == 0x2533; break;
        case 0x2534: case 0x253b: arms = L|R|U; heavy = cp == 0x253b; break;
        case 0x253c: case 0x254b: arms = L|R|U|D; heavy = cp == 0x254b; break;
        case 0x256d: arms = R|D; rounded = YES; break;
        case 0x256e: arms = L|D; rounded = YES; break;
        case 0x256f: arms = L|U; rounded = YES; break;
        case 0x2570: arms = R|U; rounded = YES; break;
        case 0x2574: case 0x2578: arms = L; heavy = cp == 0x2578; break;
        case 0x2575: case 0x2579: arms = U; heavy = cp == 0x2579; break;
        case 0x2576: case 0x257a: arms = R; heavy = cp == 0x257a; break;
        case 0x2577: case 0x257b: arms = D; heavy = cp == 0x257b; break;
        default: return NO;
    }
    CGFloat w = MAX(1, round(NSWidth(cell) / 10)) * (heavy ? 2 : 1);
    CGFloat x = floor(NSMidX(cell) - w / 2), y = floor(NSMidY(cell) - w / 2);
    if (rounded) {
        CGFloat cx = x + w / 2, cy = y + w / 2;
        CGFloat edge = (arms & R) ? NSMaxX(cell) : NSMinX(cell);
        CGFloat dy = ((arms & D) ? 1 : -1) * fabs(edge - cx);
        NSBezierPath *path = [NSBezierPath bezierPath];
        [path moveToPoint:NSMakePoint(edge, cy)];
        [path curveToPoint:NSMakePoint(cx, cy + dy)
             controlPoint1:NSMakePoint(cx + (edge - cx) * .448, cy)
             controlPoint2:NSMakePoint(cx, cy + dy * .448)];
        [path lineToPoint:NSMakePoint(cx, (arms & D) ? NSMaxY(cell) : NSMinY(cell))];
        [path setLineWidth:w];
        [ink setStroke];
        [path stroke];
    } else {
        [ink setFill];
        if (arms & (L|R)) {
            CGFloat start = (arms & L) ? NSMinX(cell) : x;
            NSRectFill(NSMakeRect(start, y, ((arms & R) ? NSMaxX(cell) : x + w) - start, w));
        }
        if (arms & (U|D)) {
            CGFloat start = (arms & U) ? NSMinY(cell) : y;
            NSRectFill(NSMakeRect(x, start, w, ((arms & D) ? NSMaxY(cell) : y + w) - start));
        }
    }
    return YES;
}

// Block elements are parts of a cell, not letters: halves, eighths, quadrants
// and shades. A font's own leave seams and stray lines where cells meet.
// Edges are in eighths of the cell, rounded alike for every shape, so that they meet.
static void lt_fill_part(NSRect cell, int left, int top, int right, int bottom) {
    CGFloat x = round(NSWidth(cell) * left / 8), y = round(NSHeight(cell) * top / 8);
    NSRectFill(NSMakeRect(NSMinX(cell) + x, NSMinY(cell) + y, round(NSWidth(cell) * right / 8) - x,
                          round(NSHeight(cell) * bottom / 8) - y));
}

static BOOL lt_draw_block(uint32_t cp, NSRect cell, NSColor *ink) {
    if (cp < 0x2580 || cp > 0x259f) return NO;
    [ink setFill];
    if (cp == 0x2580) lt_fill_part(cell, 0, 0, 8, 4);
    else if (cp <= 0x2588) lt_fill_part(cell, 0, 0x2588 - cp, 8, 8);
    else if (cp <= 0x258f) lt_fill_part(cell, 0, 0, 0x2590 - cp, 8);
    else if (cp == 0x2590) lt_fill_part(cell, 4, 0, 8, 8);
    else if (cp <= 0x2593) {
        [[ink colorWithAlphaComponent:(cp - 0x2590) * .25] setFill];
        NSRectFillUsingOperation(cell, NSCompositeSourceOver);
    }
    else if (cp == 0x2594) lt_fill_part(cell, 0, 0, 8, 1);
    else if (cp == 0x2595) lt_fill_part(cell, 7, 0, 8, 8);
    else {
        // Upper left, upper right, lower left, lower right.
        static const uint8_t quadrants[] = {4, 8, 1, 13, 9, 7, 11, 2, 6, 14};
        for (int i = 0; i < 4; i++)
            if (quadrants[cp - 0x2596] >> i & 1) lt_fill_part(cell, i % 2 * 4, i / 2 * 4, i % 2 * 4 + 4, i / 2 * 4 + 4);
    }
    return YES;
}

// --- Rendering ---

- (NSFont *)_fontForAttrs:(VTermScreenCellAttrs)attrs {
    if (attrs.bold && attrs.italic) return boldItalicFont;
    if (attrs.bold) return boldFont;
    if (attrs.italic) return italicFont;
    return regularFont;
}

- (NSFont *)_font:(NSFont *)font forCharacter:(unichar)ch {
    // Some backends draw '?' for missing symbols instead of consulting
    // fontconfig. Keep the terminal grid even when a meter uses e.g. ■.
    if (ch >= 0x2000 && ch < 0x2c00 && ![[font coveredCharacterSet] characterIsMember:ch]) {
        NSFont *fallback = [NSFont fontWithName:@"DejaVuSansMono" size:[font pointSize]];
        if ([[fallback coveredCharacterSet] characterIsMember:ch]) font = fallback;
    }
    return font;
}

- (void)_drawTextString:(NSString *)str
                 atRect:(NSRect)rect
                   font:(NSFont *)font
                  color:(NSColor *)fgColor {
    if (!str || [str length] == 0) return;
    font = [self _font:font forCharacter:[str characterAtIndex:0]];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        fgColor, NSForegroundColorAttributeName,
        nil];
    // Position vertically centered in the cell with slight top breathing room
    NSPoint pt = NSMakePoint(rect.origin.x, rect.origin.y + 1.0);
    [str drawAtPoint:pt withAttributes:attrs];
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect bounds = [self bounds];

    uint8_t defFgR = 0xE6, defFgG = 0xE9, defFgB = 0xEF;
    uint8_t defBgR = 0x14, defBgG = 0x18, defBgB = 0x20;
    if (session) {
        [session defaultForegroundRed:&defFgR green:&defFgG blue:&defFgB];
        [session defaultBackgroundRed:&defBgR green:&defBgG blue:&defBgB];
    }

    BOOL globalReverse = (session && [session isScreenReversed]);
    NSColor *canvasColor = globalReverse
        ? lt_color_rgb(defFgR, defFgG, defFgB)
        : lt_color_rgb(defBgR, defBgG, defBgB);
    [canvasColor setFill];
    NSRectFill(dirtyRect);

    if (!session) return;

    int visRows = [session rows];
    int visCols = [session cols];
    NSUInteger topVRow = [self _topVisibleVirtualRow];
    NSUInteger totalVRows = [session totalVirtualRows];

    BOOL drawCursor = (![session hasExited] &&
                       [session isCursorVisible] &&
                       scrollOffset == 0 &&
                       cursorBlinkPhaseOn);
    VTermPos cpos = [session cursorPos];
    BOOL activeFocus = (viewFocused && windowKey);
    int cshape = [session cursorShape];

    NSColor *selectionColor = lt_color_rgba(0x62, 0x9E, 0xFF, (activeFocus ? 0.34 : LMAccentSelectionDark) + LMClipboardPulseAlphaIncrement * copyFlash);
    NSColor *matchBgColor = lt_color_rgb(0xE5, 0xA5, 0x0A);
    NSColor *matchFgColor = lt_color_rgb(0x14, 0x16, 0x1A);
    NSColor *cursorColor = lt_color_rgb(0x78, 0xAE, 0xFF);
    NSColor *cursorTextColor = lt_color_rgb(0x14, 0x16, 0x1A);

    int firstRow = (int)floor((dirtyRect.origin.y - padY) / cellHeight);
    int lastRow = (int)ceil((NSMaxY(dirtyRect) - padY) / cellHeight);
    if (firstRow < 0) firstRow = 0;
    if (lastRow >= visRows) lastRow = visRows - 1;

    VTermScreenCell *rowCells = (VTermScreenCell *)calloc((size_t)(visCols + 1),
                                                          sizeof(VTermScreenCell));
    if (!rowCells) return;

    int r;
    for (r = firstRow; r <= lastRow; r++) {
        NSUInteger vrow = topVRow + (NSUInteger)r;
        if (vrow >= totalVRows) break;

        CGFloat y = padY + (CGFloat)r * cellHeight;
        int c;
        for (c = 0; c < visCols; c++) {
            [session getCellAtVirtualRow:vrow col:c outCell:&rowCells[c]];
        }

        // Pass 1: Coalesced cell backgrounds, selection, and find match highlights
        c = 0;
        while (c < visCols) {
            VTermScreenCell *cell = &rowCells[c];
            int w = (cell->width > 0) ? cell->width : 1;

            BOOL isRev = (cell->attrs.reverse != 0) ^ globalReverse;
            uint8_t bgR, bgG, bgB;
            if (isRev) {
                [session resolveColor:cell->fg isForeground:YES outRed:&bgR green:&bgG blue:&bgB];
            } else {
                [session resolveColor:cell->bg isForeground:NO outRed:&bgR green:&bgG blue:&bgB];
            }

            BOOL isMatch = [self _isCellFindMatchAtVirtualRow:vrow col:c];
            BOOL isSel = [self _isCellSelectedAtVirtualRow:vrow col:c];
            BOOL isDefaultBg = (!isRev && !isMatch &&
                                bgR == defBgR && bgG == defBgG && bgB == defBgB);

            if (isMatch) {
                int runEnd = c + w;
                while (runEnd < visCols && [self _isCellFindMatchAtVirtualRow:vrow col:runEnd]) {
                    int nw = (rowCells[runEnd].width > 0) ? rowCells[runEnd].width : 1;
                    runEnd += nw;
                }
                [matchBgColor setFill];
                NSRectFill(NSMakeRect(padX + (CGFloat)c * cellWidth,
                                      y,
                                      (CGFloat)(runEnd - c) * cellWidth,
                                      cellHeight));
                c = runEnd;
                continue;
            }

            if (!isDefaultBg) {
                int runEnd = c + w;
                while (runEnd < visCols) {
                    if ([self _isCellFindMatchAtVirtualRow:vrow col:runEnd]) break;
                    VTermScreenCell *nc = &rowCells[runEnd];
                    BOOL nRev = (nc->attrs.reverse != 0) ^ globalReverse;
                    uint8_t nbR, nbG, nbB;
                    if (nRev) {
                        [session resolveColor:nc->fg isForeground:YES outRed:&nbR green:&nbG blue:&nbB];
                    } else {
                        [session resolveColor:nc->bg isForeground:NO outRed:&nbR green:&nbG blue:&nbB];
                    }
                    if (nbR != bgR || nbG != bgG || nbB != bgB) break;
                    int nw = (nc->width > 0) ? nc->width : 1;
                    runEnd += nw;
                }
                [lt_color_rgb(bgR, bgG, bgB) setFill];
                NSRectFill(NSMakeRect(padX + (CGFloat)c * cellWidth,
                                      y,
                                      (CGFloat)(runEnd - c) * cellWidth,
                                      cellHeight));
                // Overlay selection on top of colored cells if needed
                int sc;
                for (sc = c; sc < runEnd; sc++) {
                    if ([self _isCellSelectedAtVirtualRow:vrow col:sc]) {
                        [selectionColor setFill];
                        NSRectFillUsingOperation(
                            NSMakeRect(padX + (CGFloat)sc * cellWidth, y, cellWidth, cellHeight),
                            NSCompositeSourceOver);
                    }
                }
                c = runEnd;
                continue;
            }

            if (isSel) {
                int runEnd = c + w;
                while (runEnd < visCols &&
                       [self _isCellSelectedAtVirtualRow:vrow col:runEnd] &&
                       ![self _isCellFindMatchAtVirtualRow:vrow col:runEnd]) {
                    VTermScreenCell *nc = &rowCells[runEnd];
                    BOOL nRev = (nc->attrs.reverse != 0) ^ globalReverse;
                    uint8_t nbR, nbG, nbB;
                    if (nRev) {
                        [session resolveColor:nc->fg isForeground:YES outRed:&nbR green:&nbG blue:&nbB];
                    } else {
                        [session resolveColor:nc->bg isForeground:NO outRed:&nbR green:&nbG blue:&nbB];
                    }
                    if (nRev || nbR != defBgR || nbG != defBgG || nbB != defBgB) break;
                    int nw = (nc->width > 0) ? nc->width : 1;
                    runEnd += nw;
                }
                [selectionColor setFill];
                NSRectFillUsingOperation(
                    NSMakeRect(padX + (CGFloat)c * cellWidth,
                               y,
                               (CGFloat)(runEnd - c) * cellWidth,
                               cellHeight),
                    NSCompositeSourceOver);
                c = runEnd;
                continue;
            }

            c += w;
        }

        // Draw filled block cursor background before glyph so glyph renders crisply on top
        BOOL cursorOnThisRow = (drawCursor && r == cpos.row && cpos.col >= 0 && cpos.col < visCols);
        if (cursorOnThisRow && activeFocus && cshape == VTERM_PROP_CURSORSHAPE_BLOCK) {
            int cw = (rowCells[cpos.col].width > 0) ? rowCells[cpos.col].width : 1;
            [cursorColor setFill];
            NSRectFill(NSMakeRect(padX + (CGFloat)cpos.col * cellWidth,
                                  y,
                                  (CGFloat)cw * cellWidth,
                                  cellHeight));
        }

        // Pass 2: Glyphs (coalesce plain ASCII runs; anchor wide/Unicode/combining per cell)
        c = 0;
        while (c < visCols) {
            VTermScreenCell *cell = &rowCells[c];
            if (cell->width == 0 || cell->chars[0] == 0xFFFFFFFF) {
                c++;
                continue;
            }
            int cw = (cell->width > 0) ? cell->width : 1;

            BOOL isMatch = [self _isCellFindMatchAtVirtualRow:vrow col:c];
            BOOL isBlockCursorCell = (cursorOnThisRow && activeFocus &&
                                      cshape == VTERM_PROP_CURSORSHAPE_BLOCK &&
                                      c == cpos.col);
            BOOL isRev = (cell->attrs.reverse != 0) ^ globalReverse;

            uint8_t fgR, fgG, fgB;
            if (isRev) {
                [session resolveColor:cell->bg isForeground:NO outRed:&fgR green:&fgG blue:&fgB];
            } else {
                [session resolveColor:cell->fg isForeground:YES outRed:&fgR green:&fgG blue:&fgB];
            }

            NSColor *fgColor;
            if (isBlockCursorCell) {
                fgColor = cursorTextColor;
            } else if (isMatch) {
                fgColor = matchFgColor;
            } else {
                fgColor = lt_color_rgb(fgR, fgG, fgB);
            }

            // Draw decorations (underline / strikethrough) even on spaces
            if (cell->attrs.underline != VTERM_UNDERLINE_OFF) {
                [fgColor setFill];
                CGFloat ux = padX + (CGFloat)c * cellWidth;
                CGFloat uw = (CGFloat)cw * cellWidth;
                CGFloat uy = y + cellHeight - 2.0;
                NSRectFill(NSMakeRect(ux, uy, uw, 1.0));
                if (cell->attrs.underline == VTERM_UNDERLINE_DOUBLE) {
                    NSRectFill(NSMakeRect(ux, uy - 2.0, uw, 1.0));
                }
            }
            if (cell->attrs.strike) {
                [fgColor setFill];
                NSRectFill(NSMakeRect(padX + (CGFloat)c * cellWidth,
                                      y + floor(cellHeight * 0.52),
                                      (CGFloat)cw * cellWidth,
                                      1.0));
            }

            if (cell->attrs.conceal || cell->chars[0] == 0 ||
                (cell->chars[0] == ' ' && cell->chars[1] == 0)) {
                c += cw;
                continue;
            }

            if (cw == 1 && cell->chars[0] >= 0x2500 && cell->chars[0] <= 0x259f && !cell->chars[1]) {
                NSRect frame = NSMakeRect(padX + c * cellWidth, y, cellWidth, cellHeight);
                if (lt_draw_box(cell->chars[0], frame, fgColor) || lt_draw_block(cell->chars[0], frame, fgColor)) {
                    c++;
                    continue;
                }
            }
            NSFont *font = [self _fontForAttrs:cell->attrs];
            BOOL isSimpleAscii = (cw == 1 &&
                                  cell->chars[0] >= 0x21 && cell->chars[0] <= 0x7E &&
                                  cell->chars[1] == 0 &&
                                  !isBlockCursorCell);

            if (isSimpleAscii) {
                // Coalesce consecutive simple ASCII cells with identical style & color
                char runBuf[512];
                int runLen = 0;
                int runStart = c;
                while (c < visCols && runLen < (int)(sizeof(runBuf) - 1)) {
                    VTermScreenCell *nc = &rowCells[c];
                    if (nc->width != 1 || nc->attrs.conceal) break;
                    if (nc->chars[0] < 0x20 || nc->chars[0] > 0x7E || nc->chars[1] != 0) break;
                    if (cursorOnThisRow && activeFocus &&
                        cshape == VTERM_PROP_CURSORSHAPE_BLOCK && c == cpos.col) break;
                    if (nc->attrs.bold != cell->attrs.bold ||
                        nc->attrs.italic != cell->attrs.italic ||
                        nc->attrs.underline != VTERM_UNDERLINE_OFF ||
                        nc->attrs.strike != 0) {
                        if (c != runStart) break;
                    }
                    BOOL nMatch = [self _isCellFindMatchAtVirtualRow:vrow col:c];
                    if (nMatch != isMatch) break;
                    BOOL nRev = (nc->attrs.reverse != 0) ^ globalReverse;
                    uint8_t nFgR, nFgG, nFgB;
                    if (nRev) {
                        [session resolveColor:nc->bg isForeground:NO outRed:&nFgR green:&nFgG blue:&nFgB];
                    } else {
                        [session resolveColor:nc->fg isForeground:YES outRed:&nFgR green:&nFgG blue:&nFgB];
                    }
                    if (!isMatch && (nFgR != fgR || nFgG != fgG || nFgB != fgB)) break;

                    runBuf[runLen++] = (char)nc->chars[0];
                    c++;
                    // Stop right after a decorated start cell so next cells re-check decorations
                    if (c == runStart + 1 &&
                        (cell->attrs.underline != VTERM_UNDERLINE_OFF || cell->attrs.strike)) {
                        break;
                    }
                }
                runBuf[runLen] = '\0';
                NSString *runStr = [[NSString alloc] initWithBytes:runBuf
                                                            length:(NSUInteger)runLen
                                                          encoding:NSASCIIStringEncoding];
                if (runStr) {
                    [self _drawTextString:runStr
                                   atRect:NSMakeRect(padX + (CGFloat)runStart * cellWidth,
                                                     y,
                                                     (CGFloat)runLen * cellWidth,
                                                     cellHeight)
                                     font:font
                                    color:fgColor];
                    [runStr release];
                }
                continue;
            }

            // Per-cell anchored rendering for Unicode, wide chars, combining marks, or cursor cell
            NSMutableString *glyph = [[NSMutableString alloc] initWithCapacity:6];
            int k;
            for (k = 0; k < VTERM_MAX_CHARS_PER_CELL && cell->chars[k] != 0; k++) {
                lt_append_cp(glyph, cell->chars[k]);
            }
            [self _drawTextString:glyph
                           atRect:NSMakeRect(padX + (CGFloat)c * cellWidth,
                                             y,
                                             (CGFloat)cw * cellWidth,
                                             cellHeight)
                             font:font
                            color:fgColor];
            [glyph release];
            c += cw;
        }

        // Draw non-filled cursors (bar, underline, or unfocused hollow block) on top
        if (cursorOnThisRow) {
            int cw = (rowCells[cpos.col].width > 0) ? rowCells[cpos.col].width : 1;
            NSRect crect = NSMakeRect(padX + (CGFloat)cpos.col * cellWidth,
                                      y,
                                      (CGFloat)cw * cellWidth,
                                      cellHeight);
            if (!activeFocus) {
                [cursorColor setStroke];
                NSBezierPath *outline = [NSBezierPath bezierPathWithRect:NSInsetRect(crect, 0.75, 0.75)];
                [outline setLineWidth:1.5];
                [outline stroke];
            } else if (cshape == VTERM_PROP_CURSORSHAPE_BAR_LEFT) {
                [cursorColor setFill];
                NSRectFill(NSMakeRect(crect.origin.x, crect.origin.y, 2.0, crect.size.height));
            } else if (cshape == VTERM_PROP_CURSORSHAPE_UNDERLINE) {
                [cursorColor setFill];
                NSRectFill(NSMakeRect(crect.origin.x,
                                      NSMaxY(crect) - 2.0,
                                      crect.size.width,
                                      2.0));
            }
        }
    }

    free(rowCells);

    // Sleek Ptyxis-style overlay scrollbar pill when scrollback exists
    NSRect thumb = [self _scrollbarThumbRect];
    if (!NSIsEmptyRect(thumb)) {
        CGFloat alpha = draggingScrollbar ? 0.50 : 0.26;
        [lt_color_rgba(0xD8, 0xE2, 0xF4, alpha) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:thumb xRadius:2.5 yRadius:2.5] fill];
    }

    if ([[self superview] isKindOfClass:[NSSplitView class]]) {
        if (!focusSpringInitialized) [self _syncFocusSpringsAnimated:NO];
        NSTimeInterval now = LMMotionNow();
        BOOL moving = LMSpringAdvance(&focusAlphaSpring, now);
        moving |= LMSpringAdvance(&focusSpanSpring, now);
        if (moving) LMRequestFrame(self, &focusFrameRequested);

        double alpha = lmClamp01(focusAlphaSpring.value);
        if (alpha > 0.005) {
            LMPalette pal = LMPaletteCurrent();
            unsigned seed = (pal.accent == LMAccentSeed) ? LMPaletteDarkAccentText : pal.accent;
            unsigned paneAccent = LMEnsureContrast(seed, LMPaletteDarkCanvas, YES, 4.5);
            NSColor *accentColor = LMRawColor(paneAccent);

            // Subtle top ambient wash inside padY margin (zero cell shift)
            [[accentColor colorWithAlphaComponent:(0.09 * alpha)] setFill];
            NSRectFillUsingOperation(NSMakeRect(0, 0, NSWidth(bounds), MIN(6.0, padY)),
                                     NSCompositeSourceOver);

            // Crisp inner focus border
            [[accentColor colorWithAlphaComponent:(0.72 * alpha)] setStroke];
            NSBezierPath *ringPath = [NSBezierPath bezierPathWithRect:NSInsetRect(bounds, 0.75, 0.75)];
            [ringPath setLineWidth:1.5];
            [ringPath stroke];

            // Spatial-spring active pane accent bar along top margin
            double spanFrac = MAX(0.0, MIN(1.0, focusSpanSpring.value));
            CGFloat maxBarW = MAX(0.0, NSWidth(bounds) - 2.0 * padX);
            CGFloat barW = round(maxBarW * spanFrac);
            if (barW >= 4.0) {
                CGFloat barX = round(NSMidX(bounds) - barW * 0.5);
                NSRect barRect = NSMakeRect(barX, 1.0, barW, 2.5);
                [[accentColor colorWithAlphaComponent:alpha] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:barRect xRadius:1.25 yRadius:1.25] fill];
            }
        }
    }
    if (copyCheck && hasSelection) {
        NSRect anchor = [self lumenContextMenuAnchor];
        CGFloat x = MIN(NSWidth(bounds)-LMSizeIcon, NSMaxX(anchor));
        [LMRawColor(LMPaletteDarkRaised) set];
        NSRectFill(NSMakeRect(x, NSMinY(anchor), LMSizeIcon, LMSizeIcon));
        LMDrawIcon(LMIconCheck, NSMakeRect(x, NSMinY(anchor), LMSizeIcon, LMSizeIcon), LMRawColor(LMPaletteDarkSuccess), NO);
    }
    // Subtle visual bell feedback
    if (visualBellActive) {
        [lt_color_rgba(0x78, 0xAE, 0xFF, 0.10) setFill];
        NSRectFillUsingOperation(bounds, NSCompositeSourceOver);
    }
}

@end
