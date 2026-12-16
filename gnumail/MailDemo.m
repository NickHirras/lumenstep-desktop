// SPDX-License-Identifier: GPL-2.0-or-later
// App-specific presentation for the offline Debian GNUMail 1.4 demo.
#import "../kit/LumenKit.h"
#import "../kit/GoogleView.h"
#import <objc/runtime.h>
#import <Pantomime/CWMessage.h>
#import <Pantomime/CWFlags.h>
#import <Pantomime/CWFolder.h>
#import <Pantomime/CWInternetAddress.h>

@interface NSObject (GNUMailDemoAPI)
+ (NSArray *)allMailWindows;
- (void)updateDataView;
- (NSTableView *)dataView;
- (NSTextView *)textView;
- (CWFolder *)folder;
- (NSArray *)allMessages;
- (CWMessage *)selectedMessage;
- (id)mailHeaderCell;
@end

// Match the dock artwork in desktop/art.py using AppKit's bottom-up coordinates.
// Uses NSCustomImageRep so it renders cleanly in any graphics context (including
// NSAlert/GSAlertPanel on Wayland before any window has locked focus).
@interface MailIconDrawer : NSObject
+ (void)drawMailIcon:(id)rep;
@end
@implementation MailIconDrawer
+ (void)drawMailIcon:(id)rep {
    (void)rep;
    NSBezierPath *tile = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1, 1, 50, 50)
                                                      xRadius:12 yRadius:12];
    NSGradient *blue = [[[NSGradient alloc] initWithStartingColor:LMRawColor(0x145de2)
                                                    endingColor:LMRawColor(0x56c6ff)] autorelease];
    [blue drawInBezierPath:tile angle:90];
    NSBezierPath *envelope = [NSBezierPath bezierPathWithRect:NSMakeRect(9, 14, 34, 23)];
    [envelope moveToPoint:NSMakePoint(9, 37)];
    [envelope lineToPoint:NSMakePoint(26, 23)];
    [envelope lineToPoint:NSMakePoint(43, 37)];
    [envelope setLineWidth:3];
    [envelope setLineJoinStyle:NSRoundLineJoinStyle];
    [[NSColor whiteColor] setStroke];
    [envelope stroke];
}
@end

static NSImage *mailIcon(void) {
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(52, 52)] autorelease];
    [image setCacheMode:NSImageCacheNever];
    NSCustomImageRep *rep = [[[NSCustomImageRep alloc]
        initWithDrawSelector:@selector(drawMailIcon:) delegate:[MailIconDrawer class]] autorelease];
    [rep setSize:NSMakeSize(52, 52)];
    [image addRepresentation:rep];
    return image;
}

@interface NSPanel (GNUMailAlertAPI)
- (void)sizePanelToFit;
@end

static NSInteger (*origAlertRunModal)(id, SEL) = NULL;

// EditWindowController's windowShouldClose: acts on the return code:
// Default = keep editing, Alternate = save to Drafts and close, Other = close.
// GSAlertPanel returns the clicked button's tag, so each button keeps its tag
// and only its place, title and key change. NSRunAlertPanel also reuses one
// shared panel without resetting the default key, so undo that afterwards.
static NSInteger lmAlertRunModal(id self, SEL _cmd) {
    NSButton *cancel = nil, *save = nil, *discard = nil;
    NSTextField *title = nil;
    if ([NSThread isMainThread]) {
        for (NSView *v in [[self contentView] subviews]) {
            if ([v isKindOfClass:[NSButton class]]) {
                NSButton *b = (NSButton *)v;
                if ([b tag] == NSAlertDefaultReturn && [[b title] isEqualToString:@"Cancel"]) cancel = b;
                else if ([b tag] == NSAlertAlternateReturn && [[b title] isEqualToString:@"Save in Drafts"]) save = b;
                else if ([b tag] == NSAlertOtherReturn && [[b title] isEqualToString:@"No"]) discard = b;
            } else if ([v isKindOfClass:[NSTextField class]] &&
                       [[(NSTextField *)v stringValue] isEqualToString:@"Closing..."]) {
                title = (NSTextField *)v;
            }
        }
    }
    if (!cancel || !save || !discard || !title) return origAlertRunModal(self, _cmd);

    [title setStringValue:@"Save this draft?"];
    [title sizeToFit];
    [save setTitle:@"Save Draft"];
    [save sizeToFit];
    [discard setTitle:@"Discard"];
    [discard sizeToFit];
    [cancel sizeToFit];
    // Size now so runModal does not lay the buttons out again.
    [self sizePanelToFit];
    NSRect right = [cancel frame];
    [cancel setFrame:[save frame]];
    [save setFrame:right];

    NSCellImagePosition imagePosition = [cancel imagePosition];
    [cancel setImagePosition:NSNoImage];
    [cancel setKeyEquivalent:@"\033"];
    [cancel setKeyEquivalentModifierMask:0];
    [save setKeyEquivalent:@"\r"];
    [save setKeyEquivalentModifierMask:0];
    [save setImagePosition:NSNoImage]; // GNUstep adds a return arrow with the key
    [save setNextKeyView:discard];
    [discard setNextKeyView:cancel];
    [cancel setNextKeyView:save];
    [self makeFirstResponder:save];

    NSInteger result;
    @try {
        result = origAlertRunModal(self, _cmd);
    } @finally {
        [save setKeyEquivalent:@""];
        [cancel setKeyEquivalent:@"\r"];
        [cancel setImagePosition:imagePosition];
    }
    return result;
}

static void installAlertHook(void) {
    Method m = class_getInstanceMethod(NSClassFromString(@"GSAlertPanel"), @selector(runModal));
    if (!m || origAlertRunModal) return;
    origAlertRunModal = (NSInteger (*)(id, SEL))method_getImplementation(m);
    method_setImplementation(m, (IMP)lmAlertRunModal);
}

static NSString *senderName(CWMessage *m) {
    CWInternetAddress *a=[m from];
    return [a personal] ?: [a address] ?: @"Unknown";
}
static NSString *stamp(CWMessage *m, NSString *format) {
    return [[m receivedDate] descriptionWithCalendarFormat:format timeZone:[NSTimeZone localTimeZone] locale:nil];
}

// The demo seed consists of small UTF-8, 8-bit plain text messages.
static NSString *preview(CWMessage *m) {
    NSData *data=[m rawSource];
    if (![data length] || [data length]>65536) return nil;
    NSString *raw=[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    raw=[raw stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    NSRange split=[raw rangeOfString:@"\n\n"];
    if (!raw || split.location==NSNotFound) return nil;
    NSString *body=[raw substringFromIndex:NSMaxRange(split)];
    return [[body componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
}

@interface ConversationCell : NSTextFieldCell @end
@implementation ConversationCell
- (void)drawWithFrame:(NSRect)r inView:(NSView *)v {
    NSTableView *t=(NSTableView *)v;
    NSInteger row=[t rowAtPoint:NSMakePoint(NSMidX(r),NSMidY(r))];
    NSArray *messages=[[t dataSource] allMessages];
    if (row<0 || row>=[messages count]) return;
    CWMessage *m=[messages objectAtIndex:row];
    BOOL selected=[t isRowSelected:row];
    CGFloat y=NSMinY(r), w=NSWidth(r);
    int ink=selected?0xffffff:0x1e2026, muted=selected?0xe6f2ff:0x747780;
    LMFill(r,0xffffff,0);
    if (selected) LMFill(NSInsetRect(r,6,3),0x087af5,9);
    else LMFill(NSMakeRect(28,y+NSHeight(r)-1,w-40,1),0xe6e7eb,0);
    if (![[m flags] contain:PantomimeSeen]) LMFill(NSMakeRect(14,y+19,9,9),selected?0xffffff:0x0885ff,4.5);
    if ([[m flags] contain:PantomimeFlagged]) LMFill(NSMakeRect(14,y+40,9,9),0xff922c,2);
    LMLabel(senderName(m),29,y+11,w-110,15,YES,ink);
    LMLabel(stamp(m,@"%b %d"),w-63,y+13,59,12,NO,muted);
    LMLabel([m subject],29,y+32,w-48,13,YES,ink);
    NSString *line=preview(m);
    NSDictionary *attrs=[NSDictionary dictionaryWithObject:[NSFont systemFontOfSize:13] forKey:NSFontAttributeName];
    NSUInteger n=0, space=0;
    while (n<[line length] && n<100 && [[line substringToIndex:n+1] sizeWithAttributes:attrs].width<w-56) {
        if ([line characterAtIndex:n]==' ') space=n;
        n++;
    }
    if (n<[line length] && space) n=space;
    LMLabel([line substringToIndex:n],29,y+51,w-48,13,NO,muted);
    if (n<[line length]) LMLabel([line substringFromIndex:n+1],29,y+68,w-48,13,NO,muted);
}
@end

// Specialize only this window's attachment. GNUMail still builds and owns the
// message text, including its original header for copying and forwarding.
static NSSize headerSize(id cell, SEL cmd) {
    id c=[cell valueForKey:@"controller"];
    return NSMakeSize(MAX(100,NSWidth([[c textView] bounds])-60),112);
}
static void drawHeader(id cell, SEL cmd, NSRect r, NSView *view) {
    CWMessage *m=[[cell valueForKey:@"controller"] selectedMessage];
    if (!m) return;
    CGFloat x=r.origin.x, y=r.origin.y+6, w=NSWidth(r);
    NSString *name=senderName(m);
    NSMutableString *initials=[NSMutableString string];
    for (NSString *word in [name componentsSeparatedByString:@" "])
        if ([word length] && [initials length]<2) [initials appendString:[word substringToIndex:1]];
    int palette[]={0x6486c5,0x976cca,0x399e98,0xd98164,0x5b75b2};
    LMFill(NSMakeRect(x,y+1,46,46),palette[[name hash]%5],23);
    LMLabel(initials,x+9,y+13,38,16,YES,0xffffff);
    LMLabel(name,x+59,y,w-202,16,YES,0x191b20);
    LMLabel(stamp(m,@"%b %d, %Y  %H:%M"),x+w-137,y+2,142,12,NO,0x787a83);
    CWInternetAddress *to=[[m recipients] firstObject];
    LMLabel([NSString stringWithFormat:@"To:  %@",[to personal] ?: [to address] ?: @"—"],x+59,y+24,w-60,13,NO,0x71747e);
    LMLabel([m subject],x,y+59,w,20,YES,0x191b20);
    LMFill(NSMakeRect(x,y+94,w,1),0xe2e4e9,0);
}
static void customizeHeader(id cell) {
    Class base=object_getClass(cell);
    Class cls=objc_allocateClassPair(base,"LumenMessageHeader",0);
    SEL size=@selector(cellSize), draw=@selector(drawWithFrame:inView:);
    class_addMethod(cls,size,(IMP)headerSize,method_getTypeEncoding(class_getInstanceMethod(base,size)));
    class_addMethod(cls,draw,(IMP)drawHeader,method_getTypeEncoding(class_getInstanceMethod(base,draw)));
    objc_registerClassPair(cls);
    object_setClass(cell,cls);
}

// Line icons on a 20-point grid. Each pair is a vertex, -1 starts a new stroke.
enum {Inbox, Drafts, Sent, Trash, Archive, Projects, Receipts, Compose, Reply, Forward, Flag, Unread, Settings};
static void glyph(int which, CGFloat x, CGFloat y, int color) {
    static const int paths[][48]={
        {2,11,5,4,15,4,18,11,18,16,2,16,2,11,7,11,8,13,12,13,13,11,18,11,-2},
        {5,2,12,2,16,6,16,18,5,18,5,2,-1,12,2,12,6,16,6,-1,8,10,13,10,-1,8,13,12,13,-2},
        {2,8,18,2,12,18,9,11,2,8,-1,9,11,18,2,-2},
        {3,5,17,5,-1,8,3,12,3,-1,5,5,6,18,14,18,15,5,-1,9,8,9,15,-1,11,8,11,15,-2},
        {2,3,18,3,18,7,2,7,2,3,-1,4,7,4,17,16,17,16,7,-1,8,10,12,10,-2},
        {2,5,8,5,10,7,18,7,18,17,2,17,2,5,-2},
        {2,5,8,5,10,7,18,7,18,17,2,17,2,5,-2},
        {10,4,3,4,3,17,16,17,16,10,-1,8,12,9,9,16,2,18,4,11,11,8,12,-2},
        {8,4,2,10,8,16,-1,2,10,12,10,15,11,17,13,18,16,-2},
        {12,4,18,10,12,16,-1,18,10,8,10,5,11,3,13,2,16,-2},
        {4,18,4,3,8,2,13,4,17,3,17,12,13,13,8,11,4,12,-2},
        {2,5,18,5,18,16,2,16,2,5,10,11,18,5,-2},
        {2,6,6,6,-1,10,6,18,6,-1,6,4,10,4,10,8,6,8,6,4,-1,2,14,11,14,-1,15,14,18,14,-1,11,12,15,12,15,16,11,16,11,12,-2}
    };
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p setLineWidth:1.6]; [p setLineJoinStyle:NSRoundLineJoinStyle]; [p setLineCapStyle:NSRoundLineCapStyle];
    BOOL move=YES;
    for (const int *a=paths[which]; *a!=-2;) {
        if (*a==-1) { move=YES; a++; continue; }
        NSPoint q=NSMakePoint(x+a[0],y+a[1]); a+=2;
        if (move) [p moveToPoint:q]; else [p lineToPoint:q];
        move=NO;
    }
    [LMColor(color) setStroke]; [p stroke];
}

@interface MailButton : NSButton {
@public int symbol; BOOL active; NSUInteger badge;
}
@end
@implementation MailButton
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r {
    BOOL side=NSWidth([self bounds])>100;
    if (active || [[self cell] isHighlighted]) LMFill([self bounds],active?0xd6e4f8:0xdfe3eb,7);
    glyph(symbol,side?10:7,7,side?0x087bf5:0x484d56);
    if (side && badge) {
        LMFill(NSMakeRect(153,8,23,18),0xc3d2e8,9);
        LMLabel([NSString stringWithFormat:@"%lu",(unsigned long)badge],161,9,16,11,YES,0x445978);
    }
    if (side) LMLabel([self title],39,8,125,14,active,0x252932);
}
@end

@interface MailSurface : NSView {
    id controller;
    NSOutlineView *outline;
    NSScrollView *list, *reader;
    NSSearchField *search;
    NSMutableArray *folders;
    NSString *folderName;
}
- (void)install:(id)c;
@end
@implementation MailSurface
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [folders release]; [folderName release]; [super dealloc];
}
- (MailButton *)button:(int)symbol title:(NSString *)title x:(int)x y:(int)y target:(id)target action:(SEL)action {
    MailButton *b=[[[MailButton alloc] initWithFrame:NSMakeRect(x,y,sel_isEqual(action,@selector(openFolder:))?185:34,34)] autorelease];
    b->symbol=symbol;
    [b setBordered:NO]; [b setTitle:title]; [b setToolTip:title]; [b setTarget:target]; [b setAction:action];
    [self addSubview:b];
    return b;
}
- (void)refresh {
    NSString *name=[[[controller folder] name] lastPathComponent];
    if (name && ![name isEqual:folderName]) {
        [folderName release]; folderName=[name copy];
    }
    for (MailButton *b in folders) {
        b->active=[[b title] isEqual:folderName];
        if (b->active) b->badge=[[controller folder] numberOfUnreadMessages];
        [b setNeedsDisplay:YES];
    }
    [list setHidden:![[controller allMessages] count]];
    [self setNeedsDisplay:YES];
    [[controller dataView] setNeedsDisplay:YES];
}
- (void)changed:(NSNotification *)n {
    [self performSelector:@selector(refresh) withObject:nil afterDelay:.05];
}
- (void)toggle:(MailButton *)sender {
    BOOL flag=sender->symbol==Flag;
    CWFlags *flags=[[controller selectedMessage] flags];
    if (!flags) return;
    // GNUMail 1.4 Constants.h uses 1 for setting and 2 for clearing both flags.
    [sender setTag:[flags contain:flag?PantomimeFlagged:PantomimeSeen]?2:1];
    [controller performSelector:flag?@selector(markMessageAsFlaggedOrUnflagged:):@selector(markMessageAsReadOrUnread:) withObject:sender];
    [self refresh];
    if (flag) NSLog(@"Flagged: %d",[[[controller selectedMessage] flags] contain:PantomimeFlagged]);
}
- (void)selectFirst {
    NSTableView *t=[controller dataView];
    if ([t numberOfRows]>0 && [t selectedRow]<0) {
        [t selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    }
    if ([t selectedRow]==0) {
        [t scrollPoint:NSZeroPoint];
    }
    [self refresh];
    NSLog(@"Mail view: %@, %ld visible",folderName,(long)[t numberOfRows]);
}
- (void)filter:(id)sender {
    [controller performSelector:@selector(doFind:) withObject:sender];
    [self selectFirst];
}
- (void)openFolder:(NSButton *)sender {
    for (NSInteger i=0;i<[outline numberOfRows];i++) {
        if ([[[outline itemAtRow:i] name] isEqual:[sender title]]) {
            [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            [self performSelector:@selector(selectFirst) withObject:nil afterDelay:.35];
            break;
        }
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    if (LMHeaderClass()) [super resizeSubviewsWithOldSize:old];
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    [list setFrame:NSMakeRect(206,60,337,h-60)];
    [reader setFrame:NSMakeRect(544,60,w-544,h-60)];
    [search setFrame:NSMakeRect(w-196,15,177,30)];
    [[[controller dataView] tableColumnWithIdentifier:@"Subject"] setWidth:[list contentSize].width];
}
- (void)install:(id)c {
    controller=c;
    outline=[c valueForKey:@"outlineView"];
    [outline reloadData]; [outline expandItem:nil expandChildren:YES];
    folders=[[NSMutableArray alloc] init];
    NSArray *names=[NSArray arrayWithObjects:@"Inbox",@"Drafts",@"Sent",@"Trash",@"Archive",@"Projects",@"Receipts",nil];
    for (int i=0;i<[names count];i++) {
        [folders addObject:[self button:i title:[names objectAtIndex:i] x:10 y:100+i*36+(i>=5?46:0) target:self action:@selector(openFolder:)]];
    }
    [self button:Settings title:@"Preferences" x:(LMHeaderClass()?159:14) y:13 target:[NSApp delegate] action:@selector(showPreferencesWindow:)];
    [self button:Compose title:@"New Message" x:486 y:13 target:[NSApp delegate] action:@selector(composeMessage:)];
    [self button:Trash title:@"Delete" x:560 y:13 target:c action:@selector(deleteMessage:)];
    [[self button:Reply title:@"Reply" x:614 y:13 target:c action:@selector(replyToMessage:)] setTag:PantomimeNormalReplyMode];
    [[self button:Forward title:@"Forward" x:652 y:13 target:[NSApp delegate] action:@selector(forwardMessage:)] setTag:PantomimeInlineForwardMode];
    [self button:Flag title:@"Toggle Flag" x:710 y:13 target:self action:@selector(toggle:)];
    [self button:Unread title:@"Toggle Read" x:748 y:13 target:self action:@selector(toggle:)];
    search=[c valueForKey:@"searchField"];
    [[search cell] setPlaceholderString:@"Search"];
    [search setTarget:self]; [search setAction:@selector(filter:)];
    [self addSubview:search];
    list=[c valueForKey:@"tableScrollView"]; reader=[c valueForKey:@"textScrollView"];
    for (NSScrollView *v in [NSArray arrayWithObjects:list,reader,nil]) {
        [v retain]; [v removeFromSuperview]; [self addSubview:v]; [v release];
        [v setBorderType:NSNoBorder]; [v setHasHorizontalScroller:NO];
        [v setBackgroundColor:[NSColor whiteColor]];
    }
    NSTableView *t=[c dataView];
    [t setHeaderView:nil]; [t setCornerView:nil]; [t setRowHeight:96]; [t setIntercellSpacing:NSZeroSize];
    [t setDrawsGrid:NO];
    [[t tableColumnWithIdentifier:@"Subject"] setDataCell:[[[ConversationCell alloc] initTextCell:@""] autorelease]];
    [[c textView] setTextContainerInset:NSMakeSize(20,16)];
    customizeHeader([c mailHeaderCell]);
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:) name:NSTableViewSelectionDidChangeNotification object:t];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:) name:NSControlTextDidChangeNotification object:search];
    // A focused window may lose its initial folder when the outline reloads.
    if (![c folder]) [self openFolder:[folders firstObject]];
    [c updateDataView]; [self refresh];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat h=NSHeight([self bounds]), w=NSWidth([self bounds]);
    LMFill([self bounds],0xffffff,0);
    LMFill(NSMakeRect(0,0,205,h),0xeff2f7,0);
    LMFill(NSMakeRect(206,0,w-206,59),0xfafafb,0);
    LMFill(NSMakeRect(205,0,1,h),0xd9dce2,0);
    LMFill(NSMakeRect(543,0,1,h),0xd9dce2,0);
    LMFill(NSMakeRect(206,59,w-206,1),0xd9dce2,0);
    LMFill(NSMakeRect(604,19,1,22),0xdfe1e5,0);
    LMFill(NSMakeRect(699,19,1,22),0xdfe1e5,0);
    if (!LMHeaderClass()) {
        LMLabel(@"Mail",55,17,100,18,YES,0x262c35);
    }
    LMLabel(@"Favorites",20,75,155,12,YES,0x797f8a);
    LMLabel(@"On My Computer",20,300,170,12,YES,0x797f8a);
    LMLabel(folderName,225,8,240,19,YES,0x202228);
    NSUInteger count=[[controller allMessages] count], unread=[[controller folder] numberOfUnreadMessages];
    LMLabel([NSString stringWithFormat:@"%lu %@  ·  %lu unread",(unsigned long)count,count==1?@"message":@"messages",(unsigned long)unread],225,33,240,12,NO,0x737983);
    if (!count) LMLabel([search stringValue].length?@"No results":@"No messages",308,160,200,16,YES,0x989da6);
}
@end

@interface MailDemo : NSObject { NSInteger attempts; } @end

// ---- Modernized Light/Dark Lumen Compose window for GNUMail EditWindowController ----

@interface NSObject (GNUMailComposeAPI)
- (BOOL)showCc;
- (BOOL)showBcc;
- (void)showCc:(id)sender;
- (void)showBcc:(id)sender;
- (void)sendMessage:(id)sender;
- (void)insertFile:(id)sender;
- (void)showAddressBook:(id)sender;
- (void)saveInDrafts:(id)sender;
- (void)_adjustWidgetsPosition;
- (void)_updateSizeLabel;
- (void)_loadAccessoryViews;
@end

enum {
    ComposeGlyphSend = 0,
    ComposeGlyphAttach,
    ComposeGlyphAddresses,
    ComposeGlyphDraft,
    ComposeGlyphLock,
    ComposeGlyphSign,
    ComposeGlyphNone = -1
};

static void drawComposeGlyph(int which, CGFloat x, CGFloat y, unsigned int colorHex) {
    if (which == ComposeGlyphNone) return;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.5];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p setLineCapStyle:NSRoundLineCapStyle];
#define CMOVE(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define CLINE(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
    switch (which) {
        case ComposeGlyphSend:
            CMOVE(1.5, 7.0); CLINE(15.5, 1.5); CLINE(10.0, 15.5); CLINE(7.5, 9.5); CLINE(1.5, 7.0);
            CMOVE(7.5, 9.5); CLINE(15.5, 1.5);
            break;
        case ComposeGlyphAttach:
            CMOVE(11.5, 4.5); CLINE(5.5, 10.5);
            [p curveToPoint:NSMakePoint(x+8.3, y+13.3) controlPoint1:NSMakePoint(x+4.2, y+11.8) controlPoint2:NSMakePoint(x+7.0, y+14.6)];
            CLINE(14.0, 7.6);
            [p curveToPoint:NSMakePoint(x+9.2, y+2.8) controlPoint1:NSMakePoint(x+16.0, y+5.6) controlPoint2:NSMakePoint(x+11.2, y+0.8)];
            CLINE(3.5, 8.5);
            [p curveToPoint:NSMakePoint(x+9.8, y+14.8) controlPoint1:NSMakePoint(x+1.0, y+11.0) controlPoint2:NSMakePoint(x+7.3, y+17.3)];
            break;
        case ComposeGlyphAddresses:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+2.5, y+1.5, 11.5, 13.5) xRadius:2 yRadius:2];
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+6.2, y+4.2, 4.0, 4.0)];
            CMOVE(5.0, 12.5); CLINE(5.5, 10.6); CLINE(11.0, 10.6); CLINE(11.5, 12.5);
            CMOVE(1.2, 5.0); CLINE(3.2, 5.0);
            CMOVE(1.2, 11.5); CLINE(3.2, 11.5);
            break;
        case ComposeGlyphDraft:
            CMOVE(3.5, 1.5); CLINE(10.5, 1.5); CLINE(13.5, 4.5); CLINE(13.5, 15.0); CLINE(3.5, 15.0); CLINE(3.5, 1.5);
            CMOVE(10.0, 1.5); CLINE(10.0, 5.0); CLINE(13.5, 5.0);
            CMOVE(6.0, 8.5); CLINE(11.0, 8.5);
            CMOVE(6.0, 11.5); CLINE(10.0, 11.5);
            break;
        case ComposeGlyphLock:
            [p appendBezierPathWithRoundedRect:NSMakeRect(x+3.0, y+7.5, 10.0, 7.5) xRadius:2 yRadius:2];
            CMOVE(5.2, 7.5); CLINE(5.2, 5.2);
            [p curveToPoint:NSMakePoint(x+10.8, y+5.2) controlPoint1:NSMakePoint(x+5.2, y+2.0) controlPoint2:NSMakePoint(x+10.8, y+2.0)];
            CLINE(10.8, 7.5);
            break;
        case ComposeGlyphSign:
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+2.0, y+2.0, 12.0, 12.0)];
            CMOVE(5.2, 8.2); CLINE(7.3, 10.4); CLINE(11.2, 5.8);
            break;
    }
#undef CMOVE
#undef CLINE
    [LMRawColor(colorHex) setStroke];
    [p stroke];
}

@interface ComposeToolbarButton : NSButton {
@public
    int glyphId;
    BOOL primary;
    BOOL toggled;
    BOOL iconOnly;
}
@end

@implementation ComposeToolbarButton
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    BOOL down = [[self cell] isHighlighted];
    BOOL enabled = [self isEnabled];
    unsigned int borderHex = 0;
    unsigned int fillHex = p.controlBg;
    unsigned int fgHex = p.ink;
    if (!enabled) {
        fillHex = p.disabledButtonBg;
        borderHex = p.disabledButtonBorder;
        fgHex = p.disabledText;
    } else if (primary) {
        fillHex = down ? p.accentPressed : p.accentFill;
        borderHex = 0;
        fgHex = p.onAccent;
    } else if (toggled) {
        fillHex = down ? LMMixHex(p.accentSoft, p.accentFill, 0.25) : p.accentSoft;
        borderHex = p.accentBorder;
        fgHex = p.dark ? p.onAccent : p.accentText;
    } else {
        fillHex = down ? p.surfaceAltBg : p.controlBg;
        borderHex = p.border;
        fgHex = p.ink;
    }
    if (borderHex != 0) {
        [LMRawColor(borderHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:b xRadius:7 yRadius:7] fill];
        [LMRawColor(fillHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1) xRadius:6 yRadius:6] fill];
    } else {
        [LMRawColor(fillHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:b xRadius:7 yRadius:7] fill];
    }
    if (iconOnly) {
        drawComposeGlyph(glyphId, floor((NSWidth(b) - 16) / 2.0), floor((NSHeight(b) - 16) / 2.0), fgHex);
        return;
    }
    NSString *title = [self title] ?: @"";
    NSFont *font = LMFont(12.5, primary || toggled);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(fgHex), NSForegroundColorAttributeName, nil];
    NSSize sz = [title sizeWithAttributes:attrs];
    CGFloat contentW = (glyphId != ComposeGlyphNone ? 21.0 : 0.0) + sz.width;
    CGFloat startX = MAX(8.0, floor((NSWidth(b) - contentW) / 2.0));
    if (glyphId != ComposeGlyphNone) {
        drawComposeGlyph(glyphId, startX, floor((NSHeight(b) - 16) / 2.0), fgHex);
        startX += 21.0;
    }
    CGFloat textY = floor((NSHeight(b) - [font defaultLineHeightForFont]) / 2.0) - 0.5;
    [title drawInRect:NSMakeRect(startX, textY, MAX(0, NSWidth(b) - startX - 6), [font defaultLineHeightForFont] + 2) withAttributes:attrs];
}
@end

@interface ComposeBackdropView : NSView {
@public
    CGFloat toolbarHeight;
    CGFloat statusTopY;
    CGFloat statusBottomY;
}
@end

@implementation ComposeBackdropView
- (BOOL)isFlipped { return NO; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), h = NSHeight(b);
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);
    // Top toolbar bar
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(NSMakeRect(0, h - toolbarHeight, w, toolbarHeight));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0, h - toolbarHeight, w, 1));
    // Subtle status bar strip right above the message body
    if (statusTopY > statusBottomY && statusBottomY >= 0) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0, statusBottomY, w, statusTopY - statusBottomY));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0, statusTopY - 1, w, 1));
        NSRectFill(NSMakeRect(0, statusBottomY, w, 1));
    }
}
@end

static NSMutableDictionary *composeChromeMap(void) {
    static NSMutableDictionary *map = nil;
    if (!map) map = [[NSMutableDictionary alloc] init];
    return map;
}

@interface ComposeChrome : NSObject {
    id controller;
    NSWindow *window;
    ComposeBackdropView *backdrop;
    ComposeToolbarButton *sendBtn, *attachBtn, *ccBtn, *bccBtn, *addrBtn, *draftBtn;
    ComposeToolbarButton *pgpEncryptBtn, *pgpSignBtn;
    NSButton *origPgpEncrypt, *origPgpSign;
    NSTextField *fromLabel;
    BOOL pgpEncryptOn, pgpSignOn;
    BOOL relayoutGuard;
}
- (id)initWithController:(id)ewc;
- (void)syncAndHideStockToolbar;
- (void)relayout;
- (void)applyTheme;
- (void)refreshSizeLabelStyle;
@end

@implementation ComposeChrome
- (ComposeToolbarButton *)makeButton:(NSString *)title glyph:(int)g primary:(BOOL)prim iconOnly:(BOOL)ico
                             tooltip:(NSString *)tip target:(id)t action:(SEL)act {
    ComposeToolbarButton *b = [[[ComposeToolbarButton alloc] initWithFrame:NSZeroRect] autorelease];
    b->glyphId = g;
    b->primary = prim;
    b->iconOnly = ico;
    [b setBordered:NO];
    [b setTitle:title];
    [b setToolTip:tip ?: title];
    [b setTarget:t];
    [b setAction:act];
    [backdrop addSubview:b];
    return b;
}

- (id)initWithController:(id)ewc {
    if ((self = [super init])) {
        controller = ewc;
        window = [ewc window];
        if (!window) { [self release]; return nil; }

        NSRect screen = [[window screen] visibleFrame];
        CGFloat targetW = MIN(680.0, MAX(600.0, NSWidth(screen) - 80.0));
        CGFloat targetH = MIN(500.0, MAX(420.0, NSHeight(screen) - 120.0));
        [window setMinSize:NSMakeSize(606, 380)];
        [window setContentSize:NSMakeSize(targetW, targetH)];

        NSView *content = [window contentView];
        for (NSView *sub in [content subviews]) {
            if ([sub isKindOfClass:[NSBox class]]) {
                [sub setHidden:YES];
            } else if ([sub isKindOfClass:[NSTextField class]]) {
                NSTextField *tf = (NSTextField *)sub;
                if (![tf isEditable] && [[tf stringValue] hasPrefix:@"From"]) {
                    fromLabel = tf;
                }
            }
        }

        backdrop = [[[ComposeBackdropView alloc] initWithFrame:[content bounds]] autorelease];
        backdrop->toolbarHeight = 52.0;
        [backdrop setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [content addSubview:backdrop positioned:NSWindowBelow relativeTo:nil];

        id appDel = [NSApp delegate];
        sendBtn = [self makeButton:@"Send" glyph:ComposeGlyphSend primary:YES iconOnly:NO
                           tooltip:@"Send message" target:controller action:@selector(sendMessage:)];
        attachBtn = [self makeButton:@"Attach" glyph:ComposeGlyphAttach primary:NO iconOnly:NO
                             tooltip:@"Attach file" target:controller action:@selector(insertFile:)];
        ccBtn = [self makeButton:@"Cc" glyph:ComposeGlyphNone primary:NO iconOnly:NO
                         tooltip:@"Toggle Cc field" target:controller action:@selector(showCc:)];
        bccBtn = [self makeButton:@"Bcc" glyph:ComposeGlyphNone primary:NO iconOnly:NO
                          tooltip:@"Toggle Bcc field" target:controller action:@selector(showBcc:)];
        addrBtn = [self makeButton:@"Addresses" glyph:ComposeGlyphAddresses primary:NO iconOnly:YES
                           tooltip:@"Open Address Book" target:appDel action:@selector(showAddressBook:)];
        draftBtn = [self makeButton:@"Draft" glyph:ComposeGlyphDraft primary:NO iconOnly:NO
                            tooltip:@"Save in Drafts" target:appDel action:@selector(saveInDrafts:)];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(windowDidResize:) name:NSWindowDidResizeNotification object:window];
        [nc addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:window];
        [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];

        [self syncAndHideStockToolbar];
        [self relayout];
        [self applyTheme];
        [self performSelector:@selector(syncAndHideStockToolbar) withObject:nil afterDelay:0.0];
    }
    return self;
}

- (void)syncAndHideStockToolbar {
    if (!window) return;
    NSToolbar *tb = [window toolbar];
    if (tb) {
        BOOL addedPgp = NO;
        for (NSToolbarItem *ti in [tb items]) {
            if ([[ti itemIdentifier] isEqualToString:@"PGP"] && [ti view]) {
                for (NSView *sub in [[ti view] subviews]) {
                    if (![sub isKindOfClass:[NSButton class]]) continue;
                    NSButton *b = (NSButton *)sub;
                    if (!origPgpEncrypt && sel_isEqual([b action], @selector(encryptClicked:))) {
                        origPgpEncrypt = [b retain];
                        pgpEncryptOn = ([origPgpEncrypt state] == NSOnState);
                        pgpEncryptBtn = [self makeButton:@"Encrypt" glyph:ComposeGlyphLock primary:NO iconOnly:NO
                                                 tooltip:@"Toggle PGP encryption" target:self action:@selector(toggleEncrypt:)];
                        pgpEncryptBtn->toggled = pgpEncryptOn;
                        addedPgp = YES;
                    } else if (!origPgpSign && sel_isEqual([b action], @selector(signClicked:))) {
                        origPgpSign = [b retain];
                        pgpSignOn = ([origPgpSign state] == NSOnState);
                        pgpSignBtn = [self makeButton:@"Sign" glyph:ComposeGlyphSign primary:NO iconOnly:NO
                                              tooltip:@"Toggle PGP signature" target:self action:@selector(toggleSign:)];
                        pgpSignBtn->toggled = pgpSignOn;
                        addedPgp = YES;
                    }
                }
            }
        }
        if ([tb isVisible]) {
            [tb setVisible:NO];
            addedPgp = YES;
        }
        if (addedPgp) {
            [self relayout];
        }
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [origPgpEncrypt release];
    [origPgpSign release];
    [super dealloc];
}

- (void)windowWillClose:(NSNotification *)note {
    [[self retain] autorelease];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (window) [composeChromeMap() removeObjectForKey:[NSValue valueWithPointer:window]];
}

- (void)windowDidResize:(NSNotification *)note {
    [self relayout];
}

- (void)appearanceChanged:(NSNotification *)note {
    [self applyTheme];
}

- (void)toggleEncrypt:(id)sender {
    if (!origPgpEncrypt) return;
    [origPgpEncrypt setNextState];
    if ([origPgpEncrypt target] && [origPgpEncrypt action]) {
        [[origPgpEncrypt target] performSelector:[origPgpEncrypt action] withObject:origPgpEncrypt];
    }
    pgpEncryptOn = !pgpEncryptOn;
    pgpEncryptBtn->toggled = pgpEncryptOn;
    [pgpEncryptBtn setNeedsDisplay:YES];
}

- (void)toggleSign:(id)sender {
    if (!origPgpSign) return;
    [origPgpSign setNextState];
    if ([origPgpSign target] && [origPgpSign action]) {
        [[origPgpSign target] performSelector:[origPgpSign action] withObject:origPgpSign];
    }
    pgpSignOn = !pgpSignOn;
    pgpSignBtn->toggled = pgpSignOn;
    [pgpSignBtn setNeedsDisplay:YES];
}

- (void)refreshSizeLabelStyle {
    NSTextField *sizeLabel = [controller valueForKey:@"sizeLabel"];
    if (!sizeLabel) return;
    [sizeLabel setFont:LMFont(11.5, NO)];
    [sizeLabel setTextColor:LMColorMuted()];
    [sizeLabel setDrawsBackground:NO];
    [sizeLabel setNeedsDisplay:YES];
}

- (void)relayout {
    if (relayoutGuard || !window) return;
    relayoutGuard = YES;
    NSView *content = [window contentView];
    NSRect bounds = [content bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    [backdrop setFrame:bounds];

    // Toolbar buttons (backdrop is unflipped: y = h - 42, height = 32)
    CGFloat tbY = h - 42.0;
    CGFloat lx = 12.0;
    [sendBtn setFrame:NSMakeRect(lx, tbY, 84, 32)]; lx += 92.0;
    [attachBtn setFrame:NSMakeRect(lx, tbY, 82, 32)]; lx += 88.0;
    [ccBtn setFrame:NSMakeRect(lx, tbY, 44, 32)]; lx += 50.0;
    [bccBtn setFrame:NSMakeRect(lx, tbY, 50, 32)]; lx += 56.0;
    [addrBtn setFrame:NSMakeRect(lx, tbY, 34, 32)]; lx += 40.0;
    [draftBtn setFrame:NSMakeRect(lx, tbY, 72, 32)];

    CGFloat rx = w - 12.0;
    if (pgpSignBtn) {
        rx -= 70.0;
        [pgpSignBtn setFrame:NSMakeRect(rx, tbY, 70, 32)];
        rx -= 6.0;
    }
    if (pgpEncryptBtn) {
        rx -= 92.0;
        [pgpEncryptBtn setFrame:NSMakeRect(rx, tbY, 92, 32)];
    }

    BOOL showCc = [controller showCc];
    BOOL showBcc = [controller showBcc];
    ccBtn->toggled = showCc;
    bccBtn->toggled = showBcc;
    [ccBtn setNeedsDisplay:YES];
    [bccBtn setNeedsDisplay:YES];

    NSPopUpButton *acct = [controller valueForKey:@"accountPopUpButton"];
    NSTextField *toLabel = [controller valueForKey:@"toLabel"];
    NSTextField *toText = [controller valueForKey:@"toText"];
    NSTextField *ccLabel = [controller valueForKey:@"ccLabel"];
    NSTextField *ccText = [controller valueForKey:@"ccText"];
    NSTextField *bccLabel = [controller valueForKey:@"bccLabel"];
    NSTextField *bccText = [controller valueForKey:@"bccText"];
    NSTextField *subjLabel = [controller valueForKey:@"subjectLabel"];
    NSTextField *subjText = [controller valueForKey:@"subjectText"];
    NSTextField *sizeLabel = [controller valueForKey:@"sizeLabel"];
    NSScrollView *scrollView = [controller valueForKey:@"scrollView"];

    CGFloat labelX = 12.0, labelW = 62.0, fieldX = 82.0, fieldW = MAX(120.0, w - fieldX - 14.0);
    CGFloat rowH = 26.0, rowGap = 8.0;
    CGFloat y = h - backdrop->toolbarHeight - 10.0 - rowH;

    if (fromLabel) [fromLabel setFrame:NSMakeRect(labelX, y + 3, labelW, 20)];
    if (acct) [acct setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
    y -= (rowH + rowGap);

    if (toLabel) [toLabel setFrame:NSMakeRect(labelX, y + 3, labelW, 20)];
    if (toText) [toText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
    y -= (rowH + rowGap);

    if (showCc) {
        if (ccLabel) [ccLabel setFrame:NSMakeRect(labelX, y + 3, labelW, 20)];
        if (ccText) [ccText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
        y -= (rowH + rowGap);
    }
    if (showBcc) {
        if (bccLabel) [bccLabel setFrame:NSMakeRect(labelX, y + 3, labelW, 20)];
        if (bccText) [bccText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];
        y -= (rowH + rowGap);
    }

    if (subjLabel) [subjLabel setFrame:NSMakeRect(labelX, y + 3, labelW, 20)];
    if (subjText) [subjText setFrame:NSMakeRect(fieldX, y, fieldW, rowH)];

    CGFloat statusH = 26.0;
    CGFloat statusTop = y - 10.0;
    CGFloat statusBottom = MAX(80.0, statusTop - statusH);
    backdrop->statusTopY = statusBottom + statusH;
    backdrop->statusBottomY = statusBottom;

    if (sizeLabel) {
        [sizeLabel setFrame:NSMakeRect(16, statusBottom + 4, MAX(120.0, w - 32.0), 18)];
    }
    if (scrollView) {
        [scrollView setFrame:NSMakeRect(0, 0, w, statusBottom)];
    }

    [backdrop setNeedsDisplay:YES];
    relayoutGuard = NO;
}

- (void)applyTheme {
    if (!window) return;
    NSColor *winBg = LMColorWindowBg();
    NSColor *surfaceBg = LMColorSurfaceBg();
    NSColor *inkColor = LMColorInk();
    NSColor *mutedColor = LMColorMuted();
    [window setBackgroundColor:winBg];

    NSArray *labels = [NSArray arrayWithObjects:
        fromLabel ?: (id)[NSNull null],
        [controller valueForKey:@"toLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"ccLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"bccLabel"] ?: (id)[NSNull null],
        [controller valueForKey:@"subjectLabel"] ?: (id)[NSNull null], nil];
    for (id obj in labels) {
        if (![obj isKindOfClass:[NSTextField class]]) continue;
        NSTextField *lbl = (NSTextField *)obj;
        [lbl setFont:LMFont(12.5, YES)];
        [lbl setAlignment:NSRightTextAlignment];
        [lbl setDrawsBackground:NO];
        [lbl setTextColor:mutedColor];
        [lbl setNeedsDisplay:YES];
    }

    NSPopUpButton *acct = [controller valueForKey:@"accountPopUpButton"];
    if (acct) {
        [acct setFont:LMFont(12.5, NO)];
        [acct setNeedsDisplay:YES];
    }

    NSArray *fields = [NSArray arrayWithObjects:
        [controller valueForKey:@"toText"] ?: (id)[NSNull null],
        [controller valueForKey:@"ccText"] ?: (id)[NSNull null],
        [controller valueForKey:@"bccText"] ?: (id)[NSNull null],
        [controller valueForKey:@"subjectText"] ?: (id)[NSNull null], nil];
    for (id obj in fields) {
        if (![obj isKindOfClass:[NSTextField class]]) continue;
        NSTextField *tf = (NSTextField *)obj;
        [tf setFont:LMFont(13, NO)];
        [tf setDrawsBackground:YES];
        [tf setBackgroundColor:surfaceBg];
        [tf setTextColor:inkColor];
        NSText *ed = [tf currentEditor];
        if ([ed isKindOfClass:[NSTextView class]]) {
            NSTextView *etv = (NSTextView *)ed;
            [etv setBackgroundColor:surfaceBg];
            [etv setTextColor:inkColor];
            [etv setInsertionPointColor:inkColor];
        }
        [tf setNeedsDisplay:YES];
    }

    [self refreshSizeLabelStyle];

    NSScrollView *sv = [controller valueForKey:@"scrollView"];
    if (sv) {
        [sv setBorderType:NSNoBorder];
        [sv setDrawsBackground:YES];
        [sv setBackgroundColor:surfaceBg];
        NSClipView *clip = [sv contentView];
        if ([clip isKindOfClass:[NSClipView class]]) {
            [clip setDrawsBackground:YES];
            [clip setBackgroundColor:surfaceBg];
        }
        [sv setNeedsDisplay:YES];
    }

    NSTextView *tv = [controller valueForKey:@"textView"];
    if ([tv isKindOfClass:[NSTextView class]]) {
        NSFont *bodyFont = LMFont(14, NO);
        [tv setDrawsBackground:YES];
        [tv setBackgroundColor:surfaceBg];
        [tv setTextColor:inkColor];
        [tv setInsertionPointColor:inkColor];
        [tv setTextContainerInset:NSMakeSize(16, 12)];
        NSMutableDictionary *typing = [NSMutableDictionary dictionaryWithDictionary:[tv typingAttributes] ?: [NSDictionary dictionary]];
        [typing setObject:inkColor forKey:NSForegroundColorAttributeName];
        if (![typing objectForKey:NSFontAttributeName]) [typing setObject:bodyFont forKey:NSFontAttributeName];
        [tv setTypingAttributes:typing];
        NSTextStorage *storage = [tv textStorage];
        if (storage && [storage length] > 0) {
            [storage addAttribute:NSForegroundColorAttributeName value:inkColor range:NSMakeRange(0, [storage length])];
        }
        [tv setNeedsDisplay:YES];
    }

    for (NSView *sub in [backdrop subviews]) [sub setNeedsDisplay:YES];
    [backdrop setNeedsDisplay:YES];
}
@end

static void (*origEditWindowDidLoad)(id, SEL);
static void (*origEditAdjustWidgets)(id, SEL);
static void (*origEditUpdateSizeLabel)(id, SEL);
static void (*origEditLoadAccessoryViews)(id, SEL);

static ComposeChrome *ensureComposeChrome(id ewc) {
    NSWindow *w = [ewc window];
    if (!w) return nil;
    NSValue *key = [NSValue valueWithPointer:w];
    NSMutableDictionary *map = composeChromeMap();
    ComposeChrome *chrome = [map objectForKey:key];
    if (!chrome) {
        chrome = [[[ComposeChrome alloc] initWithController:ewc] autorelease];
        if (chrome) [map setObject:chrome forKey:key];
    }
    return chrome;
}

static void lmEditWindowDidLoad(id self, SEL _cmd) {
    origEditWindowDidLoad(self, _cmd);
    ensureComposeChrome(self);
}

static void lmEditAdjustWidgets(id self, SEL _cmd) {
    origEditAdjustWidgets(self, _cmd);
    NSWindow *w = [self window];
    ComposeChrome *chrome = w ? [composeChromeMap() objectForKey:[NSValue valueWithPointer:w]] : nil;
    if (chrome) {
        [chrome relayout];
        [chrome applyTheme];
    }
}

static void lmEditUpdateSizeLabel(id self, SEL _cmd) {
    origEditUpdateSizeLabel(self, _cmd);
    NSWindow *w = [self window];
    ComposeChrome *chrome = w ? [composeChromeMap() objectForKey:[NSValue valueWithPointer:w]] : nil;
    if (chrome) [chrome refreshSizeLabelStyle];
}

static void lmEditLoadAccessoryViews(id self, SEL _cmd) {
    origEditLoadAccessoryViews(self, _cmd);
    ComposeChrome *chrome = ensureComposeChrome(self);
    if (chrome) [chrome syncAndHideStockToolbar];
}

static void installComposeHooks(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = NSClassFromString(@"EditWindowController");
    if (!cls) return;
    installed = YES;
    Method mLoad = class_getInstanceMethod(cls, @selector(windowDidLoad));
    if (mLoad) {
        origEditWindowDidLoad = (void (*)(id, SEL))method_getImplementation(mLoad);
        method_setImplementation(mLoad, (IMP)lmEditWindowDidLoad);
    }
    Method mAdj = class_getInstanceMethod(cls, @selector(_adjustWidgetsPosition));
    if (mAdj) {
        origEditAdjustWidgets = (void (*)(id, SEL))method_getImplementation(mAdj);
        method_setImplementation(mAdj, (IMP)lmEditAdjustWidgets);
    }
    Method mSize = class_getInstanceMethod(cls, @selector(_updateSizeLabel));
    if (mSize) {
        origEditUpdateSizeLabel = (void (*)(id, SEL))method_getImplementation(mSize);
        method_setImplementation(mSize, (IMP)lmEditUpdateSizeLabel);
    }
    Method mAcc = class_getInstanceMethod(cls, @selector(_loadAccessoryViews));
    if (mAcc) {
        origEditLoadAccessoryViews = (void (*)(id, SEL))method_getImplementation(mAcc);
        method_setImplementation(mAcc, (IMP)lmEditLoadAccessoryViews);
    }
}

@implementation MailDemo
- (id)init {
    if ((self=[super init])) {
        NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(started:) name:NSApplicationDidFinishLaunchingNotification object:nil];
        [nc addObserver:self selector:@selector(windowDidBecomeKey:) name:NSWindowDidBecomeKeyNotification object:nil];
        installComposeHooks();
        installAlertHook();
    }
    return self;
}
- (void)windowDidBecomeKey:(NSNotification *)n {
    NSWindow *w=[n object];
    id wc=[w windowController];
    if (wc && [wc isKindOfClass:NSClassFromString(@"EditWindowController")]) {
        ComposeChrome *chrome=ensureComposeChrome(wc);
        [chrome syncAndHideStockToolbar];
        [chrome applyTheme];
    }
}
- (void)started:(NSNotification *)n {
    [NSApp setApplicationIconImage:mailIcon()];
    installComposeHooks();
    [self performSelector:@selector(loadInbox) withObject:nil afterDelay:.25];
}
- (void)loadInbox {
    NSWindow *w=[[NSClassFromString(@"GNUMail") allMailWindows] firstObject];
    id c=[w windowController];
    if ((![c folder] || (!getenv("LUMEN_PERSONAL") && ![[c folder] countVisible])) && attempts++<40) {
        [self performSelector:@selector(loadInbox) withObject:nil afterDelay:.15]; return;
    }
    if (!w) return;
    BOOL native=getenv("LUMEN_NATIVE")!=NULL;
    NSRect screen=[[w screen] visibleFrame];
    // The stock viewer maps before the folder title and layout are ready.
    // Map the finished native toplevel so labwc can match its title rule.
    if (native) [w orderOut:nil];
    [[w toolbar] setVisible:NO];
    [w setMinSize:NSMakeSize(1000,540)];
    [w setFrame:NSMakeRect(0,0,MIN(1290,NSWidth(screen)-40),MIN(844,NSHeight(screen)-100)) display:NO];
    [w center];
    NSView *root=[w contentView];
    for (NSView *v in [root subviews]) [v setHidden:YES];
    MailSurface *surface=[[[MailSurface alloc] initWithFrame:[root bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:surface]; [surface install:c];
    [LMGoogleView install:@"mail" title:@"Gmail Inbox"];
    [LMHeaderClass() attachTo:surface title:@"Mail" menuX:145];
    if (native) {
        [w setInitialFirstResponder:[c dataView]];
        [w makeKeyAndOrderFront:nil];
    }
    [w makeFirstResponder:[c dataView]];
    NSLog(@"Demo: %ld rows, %ld selected",(long)[[c dataView] numberOfRows],(long)[[c dataView] selectedRow]);
}
@end
