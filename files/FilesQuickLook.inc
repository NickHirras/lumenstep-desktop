// SPDX-License-Identifier: GPL-2.0-or-later
// Interactive Quick Look preview window for the Lumen Files viewer.

@interface NSObject (LumenQuickLookHost)
- (void)moveSelectionBy:(NSInteger)delta;
- (void)quickLookClose;
- (void)moveSelectionByRow:(NSInteger)direction;
- (void)quickLookActivateCurrent;
@end

@interface LumenQuickLookChrome : NSView
{
    FSNode *node;
    NSImage *image;
    NSArray *folderChildren;
    NSString *metaSummary;
    BOOL isTextMode;
}
- (void)configureWithNode:(FSNode *)aNode image:(NSImage *)anImage
           folderChildren:(NSArray *)children metaSummary:(NSString *)summary
               isTextMode:(BOOL)textMode;
@end

@implementation LumenQuickLookChrome

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)dealloc
{
    [node release];
    [image release];
    [folderChildren release];
    [metaSummary release];
    [super dealloc];
}

- (void)configureWithNode:(FSNode *)aNode image:(NSImage *)anImage
           folderChildren:(NSArray *)children metaSummary:(NSString *)summary
               isTextMode:(BOOL)textMode
{
    [aNode retain]; [node release]; node = aNode;
    [anImage retain]; [image release]; image = anImage;
    [children retain]; [folderChildren release]; folderChildren = children;
    [summary retain]; [metaSummary release]; metaSummary = summary;
    isTextMode = textMode;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    const CGFloat headerH = 42, footerH = 30;
    LMFill(bounds, 0xffffff, 0);

    // Header strip
    LMFill(NSMakeRect(0, 0, w, headerH), 0xf8fafd, 0);
    LMLine(0, headerH - 0.5, w, headerH - 0.5, Border, 1);
    if (node) {
        nodeIcon(node, 14, 9, 24);
        CGFloat metaW = [metaSummary length]
            ? [metaSummary sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, NO) forKey:NSFontAttributeName]].width + 8
            : 0;
        LMLabel([node name], 46, 12, MAX(80, w - 64 - metaW), 14, YES, Ink);
        if (metaW > 0) {
            LMLabel(metaSummary, w - 14 - metaW, 14, metaW, 11, NO, Muted);
        }
    }

    // Footer hint strip
    CGFloat fy = h - footerH;
    LMFill(NSMakeRect(0, fy, w, footerH), 0xf8fafd, 0);
    LMLine(0, fy + 0.5, w, fy + 0.5, Border, 1);
    LMLabel(@"Space or Esc to close", 16, fy + 8, 180, 11, NO, Muted);
    NSString *navHint = (node && [node isDirectory]) ? @"Return to open  ·  ← → Browse" : @"← → Browse items";
    CGFloat navW = [navHint sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, NO) forKey:NSFontAttributeName]].width + 6;
    LMLabel(navHint, w - 14 - navW, fy + 8, navW, 11, NO, Muted);

    if (isTextMode || !node) return;

    NSRect body = NSMakeRect(0, headerH, w, fy - headerH);
    if (image) {
        LMFill(body, 0xf2f5fa, 0);
        NSSize imageSize = [image size];
        if (imageSize.width > 0 && imageSize.height > 0) {
            CGFloat availW = NSWidth(body) - 44;
            CGFloat availH = NSHeight(body) - 44;
            CGFloat scale = MIN(availW / imageSize.width, availH / imageSize.height);
            NSRect dest = NSMakeRect(NSMidX(body) - imageSize.width * scale / 2,
                                     NSMidY(body) - imageSize.height * scale / 2,
                                     imageSize.width * scale, imageSize.height * scale);
            LMFill(NSInsetRect(dest, -4, -4), 0xffffff, 6);
            [NSGraphicsContext saveGraphicsState];
            if (imageSize.width <= 320 && imageSize.height <= 320) {
                [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationNone];
            }
            [image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        }
        return;
    }

    if ([node isDirectory]) {
        LMFill(body, 0xf9fbfd, 0);
        NSRect card = NSMakeRect(20, headerH + 16, w - 40, NSHeight(body) - 32);
        LMFill(card, 0xffffff, 10);
        [[LMColor(Border) colorWithAlphaComponent:1] setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:card xRadius:10 yRadius:10] stroke];

        nodeIcon(node, NSMinX(card) + 20, NSMinY(card) + 18, 48);
        LMLabel([node name], NSMinX(card) + 82, NSMinY(card) + 20, NSWidth(card) - 102, 16, YES, Ink);
        NSString *sub = [NSString stringWithFormat:@"Folder  ·  %lu %@  ·  Modified %@",
            (unsigned long)[folderChildren count],
            [folderChildren count] == 1 ? @"item" : @"items",
            formatDate(node, YES)];
        LMLabel(sub, NSMinX(card) + 82, NSMinY(card) + 44, NSWidth(card) - 102, 12, NO, Muted);
        LMLine(NSMinX(card) + 18, NSMinY(card) + 80, NSMaxX(card) - 18, NSMinY(card) + 80, Border, 1);

        CGFloat y = NSMinY(card) + 92;
        if (![folderChildren count]) {
            LMLabel(@"This folder is empty", NSMinX(card) + 22, y + 6, NSWidth(card) - 44, 13, NO, Muted);
        } else {
            NSUInteger shown = 0;
            for (FSNode *child in folderChildren) {
                if (y + 30 > NSMaxY(card) - 14) break;
                if (shown % 2 == 1) {
                    LMFill(NSMakeRect(NSMinX(card) + 14, y - 3, NSWidth(card) - 28, 28), 0xf7f9fc, 5);
                }
                nodeIcon(child, NSMinX(card) + 22, y + 1, 20);
                LMLabel([child name], NSMinX(card) + 50, y + 3, NSWidth(card) - 180, 12, NO, Ink);
                LMLabel(kind(child), NSMaxX(card) - 122, y + 4, 100, 11, NO, Muted);
                y += 30;
                shown++;
            }
            if ([folderChildren count] > shown) {
                NSString *more = [NSString stringWithFormat:@"+ %lu more items",
                    (unsigned long)([folderChildren count] - shown)];
                LMLabel(more, NSMinX(card) + 22, NSMaxY(card) - 26, NSWidth(card) - 44, 11, NO, Muted);
            }
        }
        return;
    }

    // Package / binary / non-text file summary card
    LMFill(body, 0xf5f8fc, 0);
    NSRect card = NSMakeRect(34, headerH + 26, w - 68, NSHeight(body) - 52);
    LMFill(card, 0xffffff, 12);
    [[LMColor(Border) colorWithAlphaComponent:1] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12] stroke];

    nodeIcon(node, NSMidX(card) - 34, NSMinY(card) + 24, 68);
    NSString *title = [node name];
    CGFloat tw = [title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(16, YES) forKey:NSFontAttributeName]].width + 6;
    LMLabel(title, MAX(NSMinX(card) + 18, NSMidX(card) - tw / 2), NSMinY(card) + 104, NSWidth(card) - 36, 16, YES, Ink);
    NSString *k = kind(node);
    CGFloat kw = [k sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12, NO) forKey:NSFontAttributeName]].width + 6;
    LMLabel(k, MAX(NSMinX(card) + 18, NSMidX(card) - kw / 2), NSMinY(card) + 128, NSWidth(card) - 36, 12, NO, Muted);
    LMLine(NSMinX(card) + 24, NSMinY(card) + 158, NSMaxX(card) - 24, NSMinY(card) + 158, Border, 1);

    CGFloat rowY = NSMinY(card) + 174;
    NSArray *labels = [NSArray arrayWithObjects:@"Size", @"Modified", @"Location", @"Permissions", nil];
    NSString *sizeTrim = [[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—";
    NSArray *values = [NSArray arrayWithObjects:
        sizeTrim,
        formatDate(node, YES),
        relativeDisplayPath([[node path] stringByDeletingLastPathComponent]),
        formatPermissions(node),
        nil];
    for (NSUInteger i = 0; i < [labels count]; i++) {
        LMLabel([labels objectAtIndex:i], NSMinX(card) + 28, rowY, 96, 12, NO, Muted);
        LMLabel([values objectAtIndex:i], NSMinX(card) + 132, rowY, NSWidth(card) - 160, 12, NO, Ink);
        rowY += 24;
    }
}

@end

@interface LumenQuickLookWindow : NSWindow
{
@public
    id filesOwner;
    LumenQuickLookChrome *chrome;
    NSScrollView *textScroll;
    NSTextView *textView;
    BOOL textMode;
}
- (id)initWithOwner:(id)owner;
- (void)displayNode:(FSNode *)node image:(NSImage *)image folderChildren:(NSArray *)children;
@end

@implementation LumenQuickLookWindow

- (id)initWithOwner:(id)owner
{
    NSRect r = NSMakeRect(0, 0, 520, 420);
    self = [super initWithContentRect:r
                            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (!self) return nil;
    filesOwner = owner;
    [self setReleasedWhenClosed:NO];
    [self setMinSize:NSMakeSize(380, 300)];

    NSView *content = [self contentView];
    chrome = [[LumenQuickLookChrome alloc] initWithFrame:[content bounds]];
    [chrome setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content addSubview:chrome];

    NSRect scrollRect = NSMakeRect(0, 42, NSWidth(r), NSHeight(r) - 72);
    textScroll = [[NSScrollView alloc] initWithFrame:scrollRect];
    [textScroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [textScroll setHasVerticalScroller:YES];
    [textScroll setBorderType:NSNoBorder];
    textView = [[NSTextView alloc] initWithFrame:[[textScroll contentView] bounds]];
    [textView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [textView setEditable:NO];
    [textView setSelectable:YES];
    [textView setTextContainerInset:NSMakeSize(20, 16)];
    [textScroll setDocumentView:textView];
    [textScroll setHidden:YES];
    [chrome addSubview:textScroll];

    return self;
}

- (void)dealloc
{
    [chrome release];
    [textScroll release];
    [textView release];
    [super dealloc];
}

- (void)displayNode:(FSNode *)node image:(NSImage *)image folderChildren:(NSArray *)children
{
    if (!node) return;
    [self setTitle:[node name]];

    NSString *ext = extension(node);
    NSString *sizeDesc = [[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"";
    NSString *meta = @"";
    textMode = NO;

    if (image) {
        NSSize sz = [image size];
        meta = [NSString stringWithFormat:@"%@  ·  %.0f × %.0f  ·  %@",
            kind(node), sz.width, sz.height, sizeDesc];
        [textScroll setHidden:YES];
    } else if ([node isDirectory]) {
        meta = [NSString stringWithFormat:@"%lu %@", (unsigned long)[children count],
            [children count] == 1 ? @"item" : @"items"];
        [textScroll setHidden:YES];
    } else {
        NSData *data = ([node fileSize] < 1024 * 1024) ? [NSData dataWithContentsOfFile:[node path]] : nil;
        if ([ext isEqual:@"rtf"] && data) {
            textMode = YES;
            [textView setString:@""];
            [textView setFont:LMFont(14, NO)];
            [textView replaceCharactersInRange:NSMakeRange(0, 0) withRTF:data];
            meta = [NSString stringWithFormat:@"Rich text  ·  %@", sizeDesc];
            [textScroll setHidden:NO];
        } else if (data && (isTextExtension(ext) || memchr([data bytes], '\0', [data length]) == NULL)) {
            NSString *plain = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
            if (plain) {
                textMode = YES;
                NSFont *font = isCodeExtension(ext)
                    ? ([NSFont userFixedPitchFontOfSize:12.5] ?: LMFont(13, NO))
                    : LMFont(14, NO);
                [textView setFont:font];
                [textView setString:plain];
                NSUInteger lines = [[plain componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] count];
                meta = [NSString stringWithFormat:@"%@  ·  %lu lines  ·  %@",
                    kind(node), (unsigned long)lines, sizeDesc];
                [textScroll setHidden:NO];
            } else {
                meta = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
                [textScroll setHidden:YES];
            }
        } else {
            meta = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
            [textScroll setHidden:YES];
        }
    }

    if (textMode) {
        [textView scrollRangeToVisible:NSMakeRange(0, 0)];
    }
    [chrome configureWithNode:node image:image folderChildren:children metaSummary:meta isTextMode:textMode];
}

- (void)sendEvent:(NSEvent *)event
{
    if ([event type] == NSKeyDown) {
        NSString *chars = [event charactersIgnoringModifiers];
        NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
        if ([chars length] && mods == 0) {
            unichar c = [chars characterAtIndex:0];
            if (c == ' ' || c == 0x1b) {
                [filesOwner quickLookClose];
                return;
            }
            if (c == NSLeftArrowFunctionKey) {
                [filesOwner moveSelectionBy:-1];
                return;
            }
            if (c == NSRightArrowFunctionKey) {
                [filesOwner moveSelectionBy:1];
                return;
            }
            if (c == NSUpArrowFunctionKey) {
                [filesOwner moveSelectionByRow:-1];
                return;
            }
            if (c == NSDownArrowFunctionKey) {
                [filesOwner moveSelectionByRow:1];
                return;
            }
            if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
                [filesOwner quickLookActivateCurrent];
                return;
            }
        }
    }
    [super sendEvent:event];
}

@end
