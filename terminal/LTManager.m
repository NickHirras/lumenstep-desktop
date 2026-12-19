// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTManager.h"
#import "LTSessionStore.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenLayout.h"
#import <GNUstepGUI/GSTheme.h>

static CGFloat ltManagerScale(void) {
    return MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}

static CGFloat ltManagerControlHeight(void) {
    return MAX(LMSizeTarget, ceil(LMTypeActionHeight * ltManagerScale()) + LMSpace2);
}

@interface LTSessionsSurface : NSView {
@public
    LTManager *owner;
    CGFloat barDividerY;
    NSRect listFrame;
    NSRect outputFrame;
}
@end

@implementation LTSessionsSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)ownsHeaderPoint:(NSPoint)point {
    return !LMHeaderClass() || point.y >= LMSizeHeader;
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    if (!NSEqualSizes(oldSize, [self bounds].size)) {
        [owner layoutControls];
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirtyRect);

    if (barDividerY > 0) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0, 0, NSWidth(b), barDividerY));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, barDividerY - LMStrokeRule, NSWidth(b), LMStrokeRule));
    }
    if (!NSIsEmptyRect(listFrame)) {
        NSRect borderRect = NSInsetRect(listFrame, -LMStrokeRule, -LMStrokeRule);
        [LMRawColor(p.canvas) setFill];
        NSRectFill(borderRect);
        [LMRawColor(p.border) setFill];
        NSFrameRectWithWidth(borderRect, LMStrokeRule);
    }
    if (!NSIsEmptyRect(outputFrame)) {
        NSRect borderRect = NSInsetRect(outputFrame, -LMStrokeRule, -LMStrokeRule);
        [LMRawColor(LMPaletteDarkCanvas) setFill];
        NSRectFill(borderRect);
        [LMRawColor(p.border) setFill];
        NSFrameRectWithWidth(borderRect, LMStrokeRule);
    }
}
@end

static NSTextField *ltStaticLabel(NSView *parent, NSString *text, BOOL bold) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setFont:LMFont(LMTypeLabelSize, bold)];
    [field setEditable:NO];
    [field setSelectable:NO];
    [field setBordered:NO];
    [field setBezeled:NO];
    [field setDrawsBackground:NO];
    [field setStringValue:text ?: @""];
    [[field cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    [parent addSubview:field];
    return field;
}

static LMBarField *ltInputField(NSView *parent, NSString *placeholder, NSString *tip, id target, SEL action) {
    LMBarField *field = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setFont:LMFont(LMTypeLabelSize, NO)];
    [field setToolTip:tip];
    [[field cell] setPlaceholderString:placeholder];
    [field setTarget:target];
    [field setAction:action];
    [parent addSubview:field];
    return field;
}

@interface LTSessionActionButton : LMBarButton {
@public
    BOOL outlined;
    BOOL destructive;
}
@end

@implementation LTSessionActionButton
- (void)drawRect:(NSRect)dirtyRect {
    if (!outlined) {
        [super drawRect:dirtyRect];
        return;
    }
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], marked);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];

    unsigned fillHex = !enabled ? palette.disabledButtonBg : (marked ? palette.accentSoft : palette.controlBg);
    unsigned edgeHex = !enabled ? palette.disabledButtonBorder : (marked ? palette.accentBorder : palette.borderStrong);
    [LMRawColor(fillHex) setFill];
    [path fill];

    if (enabled && motion.wash.value > 0.0) {
        unsigned washHex = destructive ? palette.critical : palette.ink;
        [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] setFill];
        [path fill];
    }

    [LMRawColor(edgeHex) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];

    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1.0, 1.0)
                                                             xRadius:radius + 1.0
                                                             yRadius:radius + 1.0];
        [LMRawColor(palette.accentText) setStroke];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    unsigned ink = !enabled
        ? palette.disabledText
        : (destructive ? palette.critical : (marked ? palette.accentText : palette.ink));
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        LMRawColor(ink), NSForegroundColorAttributeName, nil];
    NSString *s = LMFit([self title], MAX(0.0, NSWidth(face) - 2 * LMSpace2), attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    [s drawAtPoint:NSMakePoint(round(NSMidX(face) - size.width * 0.5),
                               round(NSMidY(face) - size.height * 0.5))
    withAttributes:attrs];
}
@end

static LMBarButton *ltActionBarButton(NSView *parent, NSString *title, BOOL outlined, BOOL destructive, id target, SEL action) {
    LTSessionActionButton *button = [[[LTSessionActionButton alloc] initWithFrame:NSZeroRect] autorelease];
    button->outlined = outlined;
    button->destructive = destructive;
    [button configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [button setTarget:target];
    [button setAction:action];
    [parent addSubview:button];
    return button;
}

static NSScrollView *ltFramedScroll(NSView *parent) {
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [parent addSubview:scroll];
    return scroll;
}

@interface LTManager (Private)
- (NSDictionary *)selection;
- (void)tableViewSelectionDidChange:(NSNotification *)note;
- (void)refreshPalette;
@end

@implementation LTManager

- (id)initWithDelegate:(id)appDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = appDelegate;
    queries = [[NSOperationQueue alloc] init];
    [queries setMaxConcurrentOperationCount:2];

    NSRect frame = NSMakeRect(0, 0, 760, 548);
    window = [[LMUtilityWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
          backing:NSBackingStoreBuffered
            defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(560, 440)];
    [window setTitle:@"Running Sessions"];
    [window setAcceptsMouseMovedEvents:YES];
    [window setDelegate:(id)self];
    [window center];

    LTSessionsSurface *root = [[[LTSessionsSurface alloc] initWithFrame:frame] autorelease];
    root->owner = self;
    surface = root;
    [window setContentView:surface];

    localButton = ltActionBarButton(surface, @"This Computer", YES, NO, self, @selector(local:));
    sshLabel = ltStaticLabel(surface, @"SSH", NO);
    hostField = ltInputField(surface, @"user@host or SSH alias", @"SSH host or alias", self, @selector(connect:));
    [hostField setDelegate:(id)self];
    connectButton = ltActionBarButton(surface, @"Connect", YES, NO, self, @selector(connect:));
    refreshButton = ltActionBarButton(surface, @"Refresh", YES, NO, self, @selector(refresh:));

    status = ltStaticLabel(surface, @"", YES);
    progressBar = [[[LMProgress alloc] initWithFrame:NSMakeRect(0, 0, 132, LMSizeProgressHeight)] autorelease];
    [progressBar setWavy:YES];
    [progressBar setCompleted:0 total:0 label:@"Loading sessions"];
    [progressBar setWorking:NO];
    [progressBar setActive:NO];
    [surface addSubview:progressBar];

    listScroll = ltFramedScroll(surface);
    table = [[[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 720, 164)] autorelease];
    [table setRowHeight:LMSizeRow];
    [table setAllowsMultipleSelection:NO];
    [table setGridStyleMask:NSTableViewGridNone];
    NSString *keys[] = {@"name", @"command", @"status", @"created"};
    NSString *titles[] = {@"Session", @"Command", @"State", @"Age"};
    CGFloat widths[] = {216, 162, 226, 92};
    for (int i = 0; i < 4; i++) {
        NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:keys[i]] autorelease];
        [[column headerCell] setStringValue:titles[i]];
        [[column dataCell] setFont:LMFont(LMTypeLabelSize, i == 0)];
        [[column dataCell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [column setWidth:widths[i]];
        [column setEditable:NO];
        [table addTableColumn:column];
    }
    [listScroll setDocumentView:table];
    [table setDataSource:(id)self];
    [table setDelegate:(id)self];
    [table setTarget:self];
    [table setDoubleAction:@selector(resume:)];

    detail = ltStaticLabel(surface, @"", NO);
    outputScroll = ltFramedScroll(surface);
    preview = [[[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 720, 136)] autorelease];
    [preview setEditable:NO];
    [preview setRichText:NO];
    [preview setFont:[NSFont userFixedPitchFontOfSize:12]];
    [preview setBackgroundColor:LMRawColor(LMPaletteDarkCanvas)];
    [preview setTextColor:LMRawColor(0xdfe6f0)];
    [preview setTextContainerInset:NSMakeSize(LMSpace2, 6)];
    [preview setAutoresizingMask:NSViewWidthSizable];
    [outputScroll setDocumentView:preview];

    nameLabel = ltStaticLabel(surface, @"Name", NO);
    nameField = ltInputField(surface, @"Session name", @"Session name", self, @selector(rename:));
    renameButton = ltActionBarButton(surface, @"Rename", YES, NO, self, @selector(rename:));
    endButton = ltActionBarButton(surface, @"End Session…", YES, YES, self, @selector(end:));

    keepButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [keepButton setButtonType:NSSwitchButton];
    [keepButton setTitle:@"Always keep sessions running when closing"];
    [keepButton setFont:LMFont(LMTypeLabelSize, NO)];
    [keepButton setTarget:self];
    [keepButton setAction:@selector(changeKeep:)];
    [surface addSubview:keepButton];

    newButton = ltActionBarButton(surface, @"New Session", YES, NO, self, @selector(create:));
    openButton = ltActionBarButton(surface, @"Resume", NO, NO, self, @selector(resume:));
    [openButton setPrimary:YES];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:)
               name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:)
               name:GSThemeDidActivateNotification object:nil];

    [self layoutControls];
    [self tableViewSelectionDidChange:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [queries cancelAllOperations];
    [queries release];
    [hostField setDelegate:nil];
    [table setDelegate:nil];
    [table setDataSource:nil];
    [window setDelegate:nil];
    [window release];
    [sessions release];
    [host release];
    [pendingEndID release];
    [super dealloc];
}

- (NSWindow *)window { return window; }
- (BOOL)isLoading { return loading; }
- (LMProgress *)progressBar { return progressBar; }
- (NSString *)statusText { return [status stringValue] ?: @""; }

- (void)appearanceChanged:(NSNotification *)note {
    (void)note;
    LMAppearanceRefresh();
    [self layoutControls];
}

- (void)refreshPalette {
    LMPalette p = LMPaletteCurrent();
    CGFloat scale = ltManagerScale();
    [window setBackgroundColor:LMRawColor(p.windowBg)];

    [sshLabel setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [sshLabel setTextColor:LMRawColor(p.mutedStrong)];
    [nameLabel setFont:LMFont(LMTypeLabelSize * scale, NO)];
    [nameLabel setTextColor:LMRawColor(p.mutedStrong)];
    [detail setFont:LMFont(LMTypeCaptionSize * scale, NO)];
    [detail setTextColor:LMRawColor(p.mutedStrong)];
    [status setFont:LMFont(LMTypeActionSize * scale, YES)];
    [status setTextColor:LMRawColor(p.ink)];

    for (LMBarField *field in [NSArray arrayWithObjects:hostField, nameField, nil]) {
        [field setFont:LMFont(LMTypeLabelSize * scale, NO)];
        [field setTextColor:LMRawColor(p.ink)];
        [field setBackgroundColor:LMRawColor(p.canvas)];
        NSText *editor = [field currentEditor];
        if (editor) {
            [editor setTextColor:LMRawColor(p.ink)];
            [editor setBackgroundColor:LMRawColor(p.canvas)];
            if ([editor isKindOfClass:[NSTextView class]]) {
                [(NSTextView *)editor setInsertionPointColor:LMRawColor(p.accentText)];
            }
        }
    }

    [table setBackgroundColor:LMRawColor(p.canvas)];
    [table setRowHeight:ceil(LMSizeRow * scale)];
    NSArray *cols = [table tableColumns];
    for (NSUInteger i = 0; i < [cols count]; i++) {
        NSTableColumn *col = [cols objectAtIndex:i];
        [[col dataCell] setFont:LMFont(LMTypeLabelSize * scale, i == 0)];
    }
    [listScroll setBackgroundColor:LMRawColor(p.canvas)];
    [outputScroll setBackgroundColor:LMRawColor(LMPaletteDarkCanvas)];
    [preview setBackgroundColor:LMRawColor(LMPaletteDarkCanvas)];
    [preview setTextColor:LMRawColor(0xdfe6f0)];

    [keepButton setFont:LMFont(LMTypeLabelSize * scale, NO)];

    BOOL isLocalSelected = (host == nil && !editingHost);
    [localButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [localButton configure:@"This Computer" label:@"This Computer" selected:isLocalSelected palette:p];
    [connectButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [connectButton configure:@"Connect" label:@"Connect" selected:(host != nil && !editingHost) palette:p];
    [refreshButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [refreshButton configure:@"Refresh" label:@"Refresh" selected:NO palette:p];
    [renameButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [renameButton configure:@"Rename" label:@"Rename" selected:NO palette:p];
    [endButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [endButton configure:@"End Session…" label:@"End Session…" selected:NO palette:p];

    NSString *newTitle = host ? @"New SSH Session" : @"New Session";
    [newButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [newButton configure:newTitle label:newTitle selected:NO palette:p];

    NSDictionary *row = [self selection];
    BOOL attached = [[row objectForKey:@"attached"] boolValue];
    NSString *openTitle = attached ? @"Bring Here" : @"Resume";
    [openButton setFont:LMFont(LMTypeActionSize * scale, NO)];
    [openButton setPrimary:YES];
    [openButton configure:openTitle label:openTitle selected:NO palette:p];
    [openButton setToolTip:attached ? @"Focus this session or transfer it from its current terminal." : @"Resume selected session"];
}

- (void)layoutControls {
    if (!surface) return;
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    BOOL rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat inset = LMLayoutCompactInset;
    CGFloat gap = LMSpace2;
    CGFloat ctrlH = ltManagerControlHeight();
    CGFloat barY = LMSpace3;
    CGFloat localW = 136.0;
    CGFloat sshW = 36.0;
    CGFloat connectW = 96.0;
    CGFloat refreshW = 96.0;
    CGFloat hostX = inset + localW + LMSpace3 + sshW + gap;
    CGFloat hostW = MAX(100.0, w - inset - refreshW - gap - connectW - gap - hostX);

    [localButton setFrame:LMLogicalRect(b, NSMakeRect(inset, barY, localW, ctrlH), rtl)];
    [sshLabel setAlignment:rtl ? NSLeftTextAlignment : NSRightTextAlignment];
    [sshLabel setFrame:LMLogicalRect(b, NSMakeRect(inset + localW + LMSpace2, barY + round((ctrlH - 20.0) * 0.5), sshW, 20.0), rtl)];
    [hostField setFrame:LMLogicalRect(b, NSMakeRect(hostX, barY + 1.0, hostW, ctrlH - 2.0), rtl)];
    [connectButton setFrame:LMLogicalRect(b, NSMakeRect(hostX + hostW + gap, barY, connectW, ctrlH), rtl)];
    [refreshButton setFrame:LMLogicalRect(b, NSMakeRect(w - inset - refreshW, barY, refreshW, ctrlH), rtl)];

    LTSessionsSurface *surf = (LTSessionsSurface *)surface;
    surf->barDividerY = barY + ctrlH + gap;

    // Status heading + reserved wavy LMProgress slot (zero layout jump)
    CGFloat statusY = surf->barDividerY + LMSpace3;
    CGFloat progW = 132.0;
    [status setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [status setFrame:LMLogicalRect(b, NSMakeRect(inset, statusY, MAX(120.0, w - 2 * inset - progW - LMSpace3), 22.0), rtl)];
    [progressBar setFrame:LMLogicalRect(b, NSMakeRect(w - inset - progW, statusY + 5.0, progW, LMSizeProgressHeight), rtl)];

    // Bottom footer & rename row anchored from bottom edge
    CGFloat footerH = ctrlH + 4.0;
    CGFloat footerY = h - inset - footerH;
    CGFloat openW = 128.0;
    CGFloat newW = 152.0;
    [openButton setFrame:LMLogicalRect(b, NSMakeRect(w - inset - openW, footerY, openW, footerH), rtl)];
    [newButton setFrame:LMLogicalRect(b, NSMakeRect(w - inset - openW - gap - newW, footerY, newW, footerH), rtl)];
    [keepButton setFrame:LMLogicalRect(b, NSMakeRect(inset, footerY + 2.0, MAX(180.0, w - 2 * inset - openW - newW - 3 * gap), ctrlH), rtl)];

    CGFloat renameY = footerY - LMSpace3 - ctrlH;
    CGFloat nameLabelW = 48.0;
    CGFloat renameW = 98.0;
    CGFloat endW = 132.0;
    CGFloat nameFieldW = MIN(256.0, MAX(120.0, w - 2 * inset - nameLabelW - renameW - endW - 4 * gap));
    [nameLabel setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [nameLabel setFrame:LMLogicalRect(b, NSMakeRect(inset, renameY + round((ctrlH - 20.0) * 0.5), nameLabelW, 20.0), rtl)];
    [nameField setFrame:LMLogicalRect(b, NSMakeRect(inset + nameLabelW + gap, renameY + 1.0, nameFieldW, ctrlH - 2.0), rtl)];
    [renameButton setFrame:LMLogicalRect(b, NSMakeRect(inset + nameLabelW + gap + nameFieldW + gap, renameY, renameW, ctrlH), rtl)];
    [endButton setFrame:LMLogicalRect(b, NSMakeRect(w - inset - endW, renameY, endW, ctrlH), rtl)];

    // Split remaining vertical space between session table and terminal preview
    CGFloat listTop = statusY + 22.0 + gap;
    CGFloat contentBottom = renameY - LMSpace3;
    CGFloat detailH = 20.0;
    CGFloat availSplit = MAX(160.0, contentBottom - listTop - detailH - 2 * gap);
    CGFloat listH = round(availSplit * 0.55);
    CGFloat outH = MAX(72.0, availSplit - listH);

    NSRect lRect = NSMakeRect(inset, listTop, MAX(120.0, w - 2 * inset), listH);
    [listScroll setFrame:lRect];
    surf->listFrame = lRect;

    NSArray *cols = [table tableColumns];
    if ([cols count] == 4) {
        CGFloat tableW = MAX(320.0, [listScroll contentSize].width);
        CGFloat ageW = 84.0;
        CGFloat cmdW = round(tableW * 0.24);
        CGFloat stateW = round(tableW * 0.33);
        CGFloat nameColW = MAX(120.0, tableW - ageW - cmdW - stateW - 8.0);
        [[cols objectAtIndex:0] setWidth:nameColW];
        [[cols objectAtIndex:1] setWidth:cmdW];
        [[cols objectAtIndex:2] setWidth:stateW];
        [[cols objectAtIndex:3] setWidth:ageW];
    }

    CGFloat detailY = NSMaxY(lRect) + gap;
    [detail setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [detail setFrame:LMLogicalRect(b, NSMakeRect(inset, detailY, MAX(120.0, w - 2 * inset), detailH), rtl)];

    NSRect oRect = NSMakeRect(inset, detailY + detailH + 4.0, MAX(120.0, w - 2 * inset), outH);
    [outputScroll setFrame:oRect];
    surf->outputFrame = oRect;
    [preview setFrame:NSMakeRect(0, 0, [outputScroll contentSize].width, MAX(outH, [preview frame].size.height))];

    [self refreshPalette];
    [surface setNeedsDisplay:YES];
}

- (void)setLoadingState:(BOOL)inFlight label:(NSString *)operation {
    loading = inFlight;
    if (inFlight) {
        [progressBar setCompleted:0 total:0 label:operation ?: @"Loading sessions"];
        [progressBar setActive:YES];
        [progressBar setWorking:YES];
    } else {
        [progressBar setWorking:NO];
        [progressBar setActive:NO];
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender {
    (void)sender;
    return (NSInteger)[sessions count];
}

- (id)tableView:(NSTableView *)sender objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)sender;
    if (row < 0 || (NSUInteger)row >= [sessions count]) return nil;
    NSDictionary *session = [sessions objectAtIndex:(NSUInteger)row];
    NSString *key = [column identifier];
    id value = [session objectForKey:key];
    if ([key isEqual:@"status"]) {
        NSString *state = [[session objectForKey:@"attached"] boolValue] ? @"Open" : @"Background";
        return [NSString stringWithFormat:@"%@ · %@", state, value];
    }
    if ([key isEqual:@"created"]) {
        NSInteger seconds = MAX(0, (NSInteger)([[NSDate date] timeIntervalSince1970] - [value doubleValue]));
        if (seconds < 60) return @"< 1 min";
        if (seconds < 3600) return [NSString stringWithFormat:@"%ld min", (long)(seconds / 60)];
        return [NSString stringWithFormat:@"%ldh %ldm", (long)(seconds / 3600), (long)(seconds % 3600 / 60)];
    }
    return value;
}

- (NSDictionary *)selection {
    NSInteger row = [table selectedRow];
    if (row < 0 || (NSUInteger)row >= [sessions count]) return nil;
    return [sessions objectAtIndex:(NSUInteger)row];
}

// SSH and local session commands run off the event thread. Never apply a
// delayed response to a different host or a different selection.
- (void)performQuery:(NSMutableDictionary *)request {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *action = [request objectForKey:@"action"];
    NSString *sid = [request objectForKey:@"id"];
    NSString *server = [request objectForKey:@"host"];
    NSString *error = nil;
    if ([action isEqual:@"preview"]) {
        NSString *text = [LTSessionStore previewSession:sid host:server];
        // capture-pane includes all unused rows below the shell prompt.
        text = [text stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        if ([text length] > 8192) text = [text substringFromIndex:[text length] - 8192];
        [request setObject:text ?: @"Preview unavailable" forKey:@"preview"];
    } else {
        if ([action isEqual:@"rename"] &&
            ![LTSessionStore renameSession:sid host:server name:[request objectForKey:@"name"]])
            error = @"Could not rename the session. Check the name and try again.";
        if ([action isEqual:@"end"] && ![LTSessionStore endDetachedSession:sid host:server])
            error = @"Could not end the session. It may have been resumed elsewhere.";
        if (!error) {
            NSArray *rows = [LTSessionStore sessionsForHost:server error:&error];
            if (rows) [request setObject:rows forKey:@"rows"];
        }
        if (error) [request setObject:error forKey:@"error"];
    }
    [self performSelectorOnMainThread:@selector(finishQuery:) withObject:request waitUntilDone:NO];
    [pool drain];
}

- (void)clearList {
    [sessions release];
    sessions = nil;
    [table deselectAll:nil];
    [table reloadData];
    [self tableViewSelectionDidChange:nil];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] != hostField) return;
    // Never leave actions for a previous machine beside a newly typed host.
    generation++;
    editingHost = YES;
    [self setLoadingState:NO label:nil];
    [self clearList];
    [newButton setEnabled:NO];
    [status setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    [status setStringValue:@"Choose Connect to list sessions on this SSH host, or choose This Computer."];
    [self refreshPalette];
}

- (void)query:(NSString *)action {
    NSMutableDictionary *request = [NSMutableDictionary dictionary];
    [request setObject:action forKey:@"action"];
    [request setObject:[NSNumber numberWithUnsignedInteger:++generation] forKey:@"generation"];
    if (host) [request setObject:host forKey:@"host"];
    NSString *sid = [[self selection] objectForKey:@"id"];
    if (sid) [request setObject:sid forKey:@"id"];
    if ([action isEqual:@"rename"]) [request setObject:[nameField stringValue] forKey:@"name"];
    if (![action isEqual:@"preview"]) {
        [self clearList];
        NSString *msg = host
            ? [NSString stringWithFormat:@"Connecting to %@…", host]
            : @"Loading sessions…";
        [status setTextColor:LMRawColor(LMPaletteCurrent().ink)];
        [status setStringValue:msg];
        [self setLoadingState:YES label:msg];
    }
    NSInvocationOperation *op = [[[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(performQuery:) object:request] autorelease];
    [queries addOperation:op];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    (void)note;
    NSDictionary *row = [self selection];
    [nameField setStringValue:[row objectForKey:@"name"] ?: @""];
    [detail setStringValue:[row objectForKey:@"cwd"] ?: @""];
    [nameField setEnabled:row != nil];
    [renameButton setEnabled:row != nil];
    [openButton setEnabled:row != nil];
    BOOL attached = [[row objectForKey:@"attached"] boolValue];
    [endButton setEnabled:row != nil && !attached];
    [self refreshPalette];
    [preview setString:row ? @"Loading preview…" : @""];
    if (row) [self query:@"preview"];
}

- (void)applyLoadedSessions:(NSArray *)rows error:(NSString *)error {
    LMPalette p = LMPaletteCurrent();
    [self setLoadingState:NO label:nil];
    if (error) {
        [status setTextColor:LMRawColor(p.critical)];
        [status setStringValue:error];
        [detail setStringValue:host ? @"Session lookup requires a trusted SSH host and key-based login." : @"Try refreshing the list."];
        return;
    }
    [sessions release];
    sessions = [rows copy];
    [status setTextColor:LMRawColor(p.ink)];
    [status setStringValue:[NSString stringWithFormat:@"%@  ·  %@", host ?: @"This Computer",
        [sessions count] ? @"Select a session to preview its output" : @"No running sessions"]];
    [table reloadData];
    if ([sessions count]) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        [table scrollRowToVisible:0];
    } else {
        [self tableViewSelectionDidChange:nil];
    }
}

- (void)finishQuery:(NSDictionary *)request {
    if ([[request objectForKey:@"generation"] unsignedIntegerValue] != generation) return;
    NSString *text = [request objectForKey:@"preview"];
    if (text) {
        if (![[[self selection] objectForKey:@"id"] isEqual:[request objectForKey:@"id"]]) return;
        [preview setString:text];
        [preview scrollRangeToVisible:NSMakeRange([text length], 0)];
        return;
    }
    [self setLoadingState:NO label:nil];
    LMPalette p = LMPaletteCurrent();
    NSString *error = [request objectForKey:@"error"];
    if (error) {
        [status setTextColor:LMRawColor(p.critical)];
        [status setStringValue:error];
        [detail setStringValue:host ? @"Session lookup requires a trusted SSH host and key-based login." : @"Try refreshing the list."];
        return;
    }
    NSString *sid = [request objectForKey:@"id"];
    if ([request objectForKey:@"name"] && [delegate respondsToSelector:@selector(session:host:didRename:)])
        [delegate session:sid host:host didRename:[request objectForKey:@"name"]];
    [sessions release];
    sessions = [[request objectForKey:@"rows"] copy];
    [status setTextColor:LMRawColor(p.ink)];
    [status setStringValue:[NSString stringWithFormat:@"%@  ·  %@", host ?: @"This Computer",
        [sessions count] ? @"Select a session to preview its output" : @"No running sessions"]];
    [table reloadData];
    if ([sessions count]) {
        NSUInteger row = [[sessions valueForKey:@"id"] indexOfObject:sid ?: @""];
        if (row == NSNotFound) row = 0;
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [table scrollRowToVisible:(NSInteger)row];
    } else {
        [self tableViewSelectionDidChange:nil];
    }
}

- (void)refresh:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    editingHost = NO;
    [hostField setStringValue:host ?: @""];
    [newButton setEnabled:YES];
    [self refreshPalette];
    [self query:@"list"];
}

- (void)local:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    [host release];
    host = nil;
    editingHost = NO;
    [self refresh:nil];
}

- (void)connect:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    NSString *input = [[hostField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![input length] || ![LTSessionStore isValidHost:input]) {
        [self setLoadingState:NO label:nil];
        [status setTextColor:LMRawColor(LMPaletteCurrent().critical)];
        [status setStringValue:@"Enter a valid SSH host or alias."];
        return;
    }
    [host release];
    host = [input copy];
    editingHost = NO;
    [self refresh:nil];
}

- (void)changeKeep:(id)sender {
    (void)sender;
    [[NSUserDefaults standardUserDefaults] setBool:([keepButton state] == NSOnState) forKey:@"LTKeepOnClose"];
}

- (void)show:(id)sender {
    (void)sender;
    [keepButton setState:[[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"] ? NSOnState : NSOffState];
    [self layoutControls];
    [window makeKeyAndOrderFront:nil];
    [self local:nil];
}

- (BOOL)windowShouldClose:(id)sender {
    if ([LMReview activeIn:window]) {
        [[LMReview activeIn:window] cancel:sender];
        return NO;
    }
    return YES;
}

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    generation++;
    [pendingEndID release];
    pendingEndID = nil;
    [self setLoadingState:NO label:nil];
    [preview setString:@""];
}

- (void)create:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    [delegate openSession:nil host:host directory:nil];
    [window close];
}

- (void)resume:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    NSString *sid = [[self selection] objectForKey:@"id"];
    if (!sid) return;
    [delegate openSession:sid host:host directory:nil];
    [window close];
}

- (void)rename:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window] || ![self selection]) return;
    NSString *value = [[nameField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![value length] || [value length] > 80 || [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) {
        [status setTextColor:LMRawColor(LMPaletteCurrent().critical)];
        [status setStringValue:@"Enter a name with 1 to 80 printable characters."];
        return;
    }
    [nameField setStringValue:value];
    [self query:@"rename"];
}

- (void)end:(id)sender {
    (void)sender;
    if ([LMReview activeIn:window]) return;
    NSDictionary *row = [self selection];
    if (!row || [[row objectForKey:@"attached"] boolValue]) return;
    [pendingEndID release];
    pendingEndID = [[row objectForKey:@"id"] copy];
    NSString *sessionName = [row objectForKey:@"name"] ?: @"this session";
    NSString *heading = [NSString stringWithFormat:@"End “%@”?", sessionName];
    LMReview *review = [LMReview presentIn:window
                                    header:0
                                     title:heading
                               explanation:@"Ending a background session stops its running programs and discards its output."
                                   confirm:@"End Session"
                                    target:self
                                    action:@selector(endReviewed:)];
    BOOL rtl = [surface userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
    [review setTextScale:ltManagerScale() touch:NO rightToLeft:rtl];
}

- (void)endReviewed:(LMReview *)review {
    NSString *targetID = [pendingEndID autorelease];
    pendingEndID = nil;
    if (![review confirmed] || !targetID) return;
    NSDictionary *current = [self selection];
    if (![[current objectForKey:@"id"] isEqual:targetID] || [[current objectForKey:@"attached"] boolValue]) return;
    [self query:@"end"];
}

@end
