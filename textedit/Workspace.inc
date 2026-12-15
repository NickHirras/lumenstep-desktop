// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled with the upstream DocumentWindowController. Keep its scroll view,
// field editor, layout manager and document undo stack intact.
#define LR NSMakeRect
#define LP NSMakePoint
static NSColor *tone(unsigned n) {
    return [NSColor colorWithCalibratedRed:(n>>16)/255. green:((n>>8)&255)/255. blue:(n&255)/255. alpha:1];
}
static NSFont *uiFont(CGFloat size,BOOL bold) {
    return [NSFont fontWithName:bold?@"Inter-SemiBold":@"Inter-Regular" size:size] ?: [NSFont systemFontOfSize:size];
}
static void paint(NSRect r, unsigned c, CGFloat radius) {
    [tone(c) set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
static void lineArt(const char *s, unsigned c) {
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p setLineWidth:1.65]; [p setLineJoinStyle:NSRoundLineJoinStyle]; [p setLineCapStyle:NSRoundLineCapStyle];
    BOOL move=YES;
    while(*s) {
        if(*s=='|') { move=YES; s++; continue; }
        char *end;
        double x=strtod(s,&end),y=strtod(end,&end);
        if (end==s) break;
        s=end;
        if(move) [p moveToPoint:LP(x,y)]; else [p lineToPoint:LP(x,y)];
        move=NO;
    }
    [tone(c) set]; [p stroke];
}
enum { NewDoc, OpenDoc, SaveDoc, UndoEdit, RedoEdit, BoldText, ItalicText, UnderlineText, LeftText, CenterText, RightText, FindText, FocusMode, Family, Size };
@interface LumenTool : NSButton @end
@implementation LumenTool
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    const char *icons[]={
        "4 3 13 3 17 7 17 17 4 17 4 3|10 7 10 13|7 10 13 10",
        "2 15 2 4 8 4 10 6 17 6 17 9|2 16 5 9 19 9 16 16 2 16",
        "3 2 14 2 17 5 17 18 3 18 3 2|7 2 7 7 13 7 13 2|7 18 7 12 13 12 13 18",
        "7 3 2 8 7 13|2 8 12 8 15 9 17 12 17 16",
        "13 3 18 8 13 13|18 8 8 8 5 9 3 12 3 16",
        "6 3 12 3 14 4 15 6 14 8 12 9 6 9 6 3|6 9 13 9 15 10 16 13 15 15 13 16 6 16 6 9",
        "9 3 16 3|12 3 8 17|4 17 11 17",
        "5 3 5 10 6 12 8 14 12 14 14 12 15 10 15 3|4 17 16 17",
        "3 4 17 4|3 8 12 8|3 12 17 12|3 16 11 16",
        "3 4 17 4|6 8 14 8|3 12 17 12|6 16 14 16",
        "3 4 17 4|8 8 17 8|3 12 17 12|9 16 17 16",
        "13 13 18 18",
        "3 8 3 3 8 3|12 3 17 3 17 8|3 12 3 17 8 17|12 17 17 17 17 12"
    };
    NSInteger i=[self tag]; BOOL pressed=[[self cell] isHighlighted] || [self state];
    if (pressed || i==NewDoc) paint([self bounds],i==NewDoc?0x415fe2:0xe4ebff,7);
    unsigned c=![self isEnabled]?0xa7b1c3:(i==NewDoc?0xffffff:(pressed?0x365bdc:0x35435a));
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t=[NSAffineTransform transform]; [t translateXBy:6 yBy:6]; [t concat];
    lineArt(icons[i],c);
    if(i==FindText) {
        NSBezierPath *circle=[NSBezierPath bezierPathWithOvalInRect:LR(2,2,13,13)];
        [circle setLineWidth:1.7]; [circle stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface LumenWorkspace : NSView {
    DocumentWindowController *owner;
    NSScrollView *scroll;
    NSPopUpButton *family,*sizes;
    LumenTool *tools[13];
    NSString *counts;
    BOOL focused, needsCount;
    NSInteger change; BOOL removeTrait;
}
+ (void)install:(DocumentWindowController *)controller scroll:(NSScrollView *)s;
- (void)refresh;
- (void)setup;
- (void)reloadDocument;
- (void)detach;
@end

@implementation LumenWorkspace
+ (void)install:(DocumentWindowController *)controller scroll:(NSScrollView *)s {
    NSWindow *w=[controller window];
    LumenWorkspace *v=[[[self alloc] initWithFrame:LR(0,0,960,710)] autorelease];
    v->owner=controller; v->scroll=s;
    [s retain]; [w setContentView:v]; [v addSubview:s]; [s release];
    [s setAutoresizingMask:NSViewNotSizable]; [s setBorderType:NSNoBorder]; [s setAutohidesScrollers:YES];
    [w setContentMinSize:NSMakeSize(810,405)];
    NSSize screen=[[w screen] visibleFrame].size;
    [w setContentSize:NSMakeSize(MIN(976,screen.width-48),MIN(752,screen.height-110))];
    [w center]; [w makeFirstResponder:[controller firstTextView]];
    v->needsCount=YES;
    [v setup];
}
- (NSPopUpButton *)menu:(NSString *)entries tag:(NSInteger)tag {
    NSPopUpButton *b=[[[NSPopUpButton alloc] initWithFrame:LR(0,0,120,32) pullsDown:NO] autorelease];
    [b setFont:uiFont(13,NO)]; [b addItemsWithTitles:[entries componentsSeparatedByString:@"|"]];
    [b setTarget:self]; [b setAction:@selector(act:)]; [b setTag:tag]; [self addSubview:b]; return b;
}
- (void)setup {
    NSArray *labels=[@"New document|Open…|Save|Undo|Redo|Bold|Italic|Underline|Align left|Center|Align right|Find…|Focus mode" componentsSeparatedByString:@"|"];
    for (int i=0;i<13;i++) {
        LumenTool *b=[[[LumenTool alloc] initWithFrame:LR(0,0,32,32)] autorelease];
        [b setTitle:[labels objectAtIndex:i]]; [b setToolTip:[b title]]; [b setBordered:NO];
        [b setTarget:self]; [b setAction:@selector(act:)]; [b setTag:i];
        [self addSubview:b]; tools[i]=b;
    }
    family=[self menu:@"Inter|Liberation Serif|Liberation Sans|Liberation Mono|DejaVu Sans|DejaVu Serif" tag:Family];
    sizes=[self menu:@"10|11|12|13|14|15|16|17|18|20|22|24|28|32|36|42|48|56|64|72" tag:Size];
    NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(windowClosing:) name:NSWindowWillCloseNotification object:[self window]];
    for (NSString *n in [NSArray arrayWithObjects:NSTextDidChangeNotification,NSTextViewDidChangeSelectionNotification,NSTextViewDidChangeTypingAttributesNotification,NSWindowDidBecomeKeyNotification,nil])
        [nc addObserver:self selector:@selector(changed:) name:n object:nil];
    [self resizeSubviewsWithOldSize:NSZeroSize]; [self refresh];
}
- (void)reloadDocument {
    needsCount=YES;
    [self resizeSubviewsWithOldSize:NSZeroSize];
    [self refresh];
}
// The controller can release its window before dealloc. Stop receiving global
// selection and focus notifications while the controller is still alive.
- (void)windowClosing:(NSNotification *)note { [self detach]; }
- (void)detach {
    owner=nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
}
- (void)dealloc {
    [self detach]; [counts release]; [super dealloc];
}
- (void)changed:(NSNotification *)n {
    if ([n object]==[owner firstTextView] || [n object]==[self window]) {
        if ([[n name] isEqual:NSTextDidChangeNotification]) needsCount=YES;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
        [self performSelector:@selector(refresh) withObject:nil afterDelay:.05];
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    CGFloat w=NSWidth([self bounds]),h=NSHeight([self bounds]);
    CGFloat x[]={18,56,93,147,183,464,500,536,590,626,662,w-94,w-52};
    for(int i=0;i<13;i++) {
        [tools[i] setFrameOrigin:LP(x[i],h-45)]; [tools[i] setHidden:focused && i!=FocusMode];
    }
    [family setHidden:focused]; [sizes setHidden:focused];
    [family setFrame:LR(236,h-45,143,32)]; [sizes setFrame:LR(387,h-45,60,32)];
    CGFloat margin=focused?0:MAX(30,floor((w-790)/2));
    [scroll setFrame:LR(margin,focused?0:32,w-2*margin,h-(focused?58:115))];
    NSTextView *t=[owner firstTextView];
    if ([scroll documentView]==t) [t setTextContainerInset:NSMakeSize(focused?MAX(40,(w-650)/2):62,45)];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]),h=NSHeight([self bounds]);
    paint([self bounds],focused?0xffffff:0xeff2f7,0);
    paint(LR(0,h-58,w,58),0xffffff,0);
    if (focused) {
        [[[owner document] displayName] drawAtPoint:LP(26,h-37) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:uiFont(14,YES),NSFontAttributeName,tone(0x556684),NSForegroundColorAttributeName,nil]];
        return;
    }
    paint(LR(0,h-58,w,1),0xd9e0eb,0);
    int sep[]={135,226,455,580};
    for(int i=0;i<4;i++) paint(LR(sep[i],h-40,1,22),0xdde3ed,0);
    paint(NSInsetRect([scroll frame],-1,-1),0xdde3ed,2);
    paint(LR(0,0,w,32),0xf9fafd,0); paint(LR(0,31,w,1),0xdce2ee,0);
    NSDictionary *a=[NSDictionary dictionaryWithObjectsAndKeys:uiFont(12,NO),NSFontAttributeName,tone(0x56667f),NSForegroundColorAttributeName,nil];
    [counts drawAtPoint:LP(21,8) withAttributes:a];
    NSString *type=[[owner firstTextView] isRichText]?@"Rich text":@"Plain text";
    [type drawAtPoint:LP(w-22-[type sizeWithAttributes:a].width,8) withAttributes:a];
}
- (void)choose:(NSString *)title in:(NSPopUpButton *)menu {
    if (![title length]) return;
    if ([menu indexOfItemWithTitle:title]<0) [menu addItemWithTitle:title];
    [menu selectItemWithTitle:title];
}
- (void)refresh {
    NSTextView *t=[owner firstTextView]; if (!t) return;
    NSRange r=[t selectedRange];
    NSDictionary *a=(r.length && r.location<[[t textStorage] length])?[[t textStorage] attributesAtIndex:r.location effectiveRange:NULL]:[t typingAttributes];
    NSFont *f=[a objectForKey:NSFontAttributeName] ?: [t font];
    [self choose:[f familyName] in:family]; [self choose:[NSString stringWithFormat:@"%g",[f pointSize]] in:sizes];
    NSFontTraitMask traits=[[NSFontManager sharedFontManager] traitsOfFont:f];
    [tools[BoldText] setState:(traits&NSBoldFontMask)!=0];
    [tools[ItalicText] setState:(traits&NSItalicFontMask)!=0];
    [tools[UnderlineText] setState:[[a objectForKey:NSUnderlineStyleAttributeName] integerValue]!=0];
    NSInteger align=[[a objectForKey:NSParagraphStyleAttributeName] alignment];
    BOOL rich=[t isRichText] && [t isEditable];
    [sizes setEnabled:rich]; [family setEnabled:rich];
    for(int i=BoldText;i<=RightText;i++) [tools[i] setEnabled:rich];
    for(int i=LeftText;i<=RightText;i++) [tools[i] setState:i==(align==NSCenterTextAlignment?CenterText:(align==NSRightTextAlignment?RightText:LeftText))];
    [tools[FocusMode] setState:focused];
    if (!needsCount) { [self setNeedsDisplay:YES]; return; }
    needsCount=NO;
    NSString *str=[t string]; NSUInteger len=[str length],words=0; BOOL inWord=NO;
    NSCharacterSet *space=[NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSUInteger i=0;i<len;i++) {
        BOOL next=![space characterIsMember:[str characterAtIndex:i]];
        if (next && !inWord) words++;
        inWord=next;
    }
    [counts release]; counts=[[NSString alloc] initWithFormat:@"%lu %@    ·    %lu characters",(unsigned long)words,words==1?@"word":@"words",(unsigned long)len];
    [self setNeedsDisplay:YES];
}
- (NSFont *)convertFont:(NSFont *)f {
    NSFontManager *fm=[NSFontManager sharedFontManager];
    if (change==Family) return [fm convertFont:f toFamily:[family titleOfSelectedItem]] ?: f;
    if (change==Size) return [fm convertFont:f toSize:[[sizes titleOfSelectedItem] doubleValue]];
    NSFontTraitMask mask=change==BoldText?NSBoldFontMask:NSItalicFontMask;
    return removeTrait?[fm convertFont:f toNotHaveTrait:mask]:[fm convertFont:f toHaveTrait:mask];
}
- (void)act:(NSControl *)sender {
    NSTextView *t=[owner firstTextView]; [[self window] makeFirstResponder:t];
    switch([sender tag]) {
        case NewDoc: [[NSDocumentController sharedDocumentController] newDocument:self]; return;
        case OpenDoc: [[NSDocumentController sharedDocumentController] openDocument:self]; return;
        case SaveDoc: [[owner document] saveDocument:self]; return;
        case UndoEdit: if ([[t undoManager] canUndo]) [[t undoManager] undo]; break;
        case RedoEdit: if ([[t undoManager] canRedo]) [[t undoManager] redo]; break;
        case UnderlineText: [t underline:self]; break;
        case LeftText: [t alignLeft:self]; break;
        case RightText: [t alignRight:self]; break;
        case CenterText: [t alignCenter:self]; break;
        case FindText: {
            NSMenuItem *item=[[[NSMenuItem alloc] initWithTitle:@"Find" action:NULL keyEquivalent:@""] autorelease];
            [item setTag:NSFindPanelActionShowFindPanel]; [t performFindPanelAction:item]; break;
        }
        case FocusMode: focused=!focused; [self resizeSubviewsWithOldSize:NSZeroSize]; break;
        default:
            change=[sender tag];
            NSRange sel=[t selectedRange];
            NSFont *current=sel.length?[[t textStorage] attribute:NSFontAttributeName atIndex:sel.location effectiveRange:NULL]:[[t typingAttributes] objectForKey:NSFontAttributeName];
            removeTrait=([[NSFontManager sharedFontManager] traitsOfFont:current] & (change==BoldText?NSBoldFontMask:NSItalicFontMask))!=0;
            [t changeFont:self]; break;
    }
    [self refresh];
}
@end
