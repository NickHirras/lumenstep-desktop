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
@implementation MailDemo
- (id)init {
    if ((self=[super init])) [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(started:) name:NSApplicationDidFinishLaunchingNotification object:nil];
    return self;
}
- (void)started:(NSNotification *)n {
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
