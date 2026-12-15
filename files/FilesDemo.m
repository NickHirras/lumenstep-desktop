// SPDX-License-Identifier: GPL-2.0-or-later
// Presentation for the Debian GWorkspace viewer in the Lumen demo.
#import "../kit/LumenKit.h"
#import <FSNode.h>
#import <objc/runtime.h>

@interface NSObject (WorkspaceViewer)
- (id)viewerForNode:(FSNode *)node showType:(int)type showSelection:(BOOL)restore
           forceNew:(BOOL)newWindow withKey:(NSString *)key;
- (NSWindow *)win;
- (id)nodeView;
- (FSNode *)shownNode;
- (void)showContentsOfNode:(FSNode *)node;
- (void)selectRepsOfSubnodes:(NSArray *)nodes;
- (void)unselectAllReps;
@end

static NSString *documentsRoot(void)
{
    return getenv("LUMEN_PERSONAL") ? @"/home/lumen/Documents" : @"/tmp/Studio";
}
static const CGFloat Rail = 192, Preview = 266, Toolbar = 63, Footer = 32;
static const int Ink = 0x242c39, Muted = 0x697488, Blue = 0x1272ce, Border = 0xe2e7ee;

typedef enum { Back, Forward, Up, Home, Folder, Image, Document, Archive, List, Grid, Search, Chevron } Glyph;

static void stroke(NSBezierPath *path, int color, CGFloat width)
{
    [path setLineWidth:width];
    [path setLineCapStyle:NSRoundLineCapStyle];
    [path setLineJoinStyle:NSRoundLineJoinStyle];
    [LMColor(color) setStroke];
    [path stroke];
}

static void glyph(Glyph kind, CGFloat x, CGFloat y, int color)
{
    NSBezierPath *p = [NSBezierPath bezierPath];
#define M(a,b) [p moveToPoint:NSMakePoint(x+(a), y+(b))]
#define L(a,b) [p lineToPoint:NSMakePoint(x+(a), y+(b))]
    switch (kind) {
        case Back: M(10,3); L(5,8); L(10,13); break;
        case Forward: case Chevron: M(6,3); L(11,8); L(6,13); break;
        case Up: M(3,9); L(8,4); L(13,9); M(8,4); L(8,14); break;
        case Home: M(1,8); L(8,2); L(15,8); M(3,7); L(3,14); L(13,14); L(13,7); break;
        case Folder: M(1,13); L(1,3); L(6,3); L(8,5); L(15,5); L(15,13); [p closePath]; break;
        case Image: [p appendBezierPathWithRoundedRect:NSMakeRect(x+1,y+2,14,12) xRadius:2 yRadius:2];
            M(2,12); L(6,8); L(9,11); L(11,9); L(14,12);
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+10,y+5,2,2)]; break;
        case Document: M(3,1); L(9,1); L(13,5); L(13,15); L(3,15); [p closePath];
            M(9,1); L(9,5); L(13,5); M(5.5,8); L(10.5,8); M(5.5,11); L(10.5,11); break;
        case Archive: M(2,6); L(2,14); L(14,14); L(14,6); M(6,9); L(10,9);
            [p appendBezierPathWithRect:NSMakeRect(x+1,y+2,14,4)]; break;
        case List:
            for (int i=0; i<3; i++) { M(2,4+i*4); L(3,4+i*4); M(6,4+i*4); L(14,4+i*4); }
            break;
        case Grid:
            for (int i=0; i<4; i++) [p appendBezierPathWithRoundedRect:NSMakeRect(x+2+(i%2)*7,y+2+(i/2)*7,5,5) xRadius:1 yRadius:1];
            break;
        case Search:
            [p appendBezierPathWithOvalInRect:NSMakeRect(x+2,y+2,8,8)]; M(9,9); L(14,14); break;
    }
#undef M
#undef L
    stroke(p,color,1.45);
}

static NSString *extension(FSNode *node)
{
    return [[[node path] pathExtension] lowercaseString];
}

static NSString *kind(FSNode *node)
{
    if ([node isDirectory]) return @"Folder";
    NSDictionary *types = [NSDictionary dictionaryWithObjectsAndKeys:@"PNG image",@"png",
        @"Vector image",@"svg",@"Rich text",@"rtf",@"Plain text",@"txt",@"Markdown",@"md",nil];
    return [types objectForKey:extension(node)] ?: @"Document";
}

static Glyph nodeGlyph(FSNode *node)
{
    if ([node isDirectory]) return Folder;
    if ([extension(node) isEqual:@"png"] || [extension(node) isEqual:@"svg"]) return Image;
    return Document;
}

static void nodeIcon(FSNode *node, CGFloat x, CGFloat y, CGFloat size)
{
    Glyph g = nodeGlyph(node);
    int fill = g==Folder ? 0xe1efff : (g==Image ? 0xeee9ff : 0xeaf0f6);
    int ink = g==Folder ? Blue : (g==Image ? 0x6f50bf : 0x52708b);
    LMFill(NSMakeRect(x,y,size,size),fill,size>40?12:6);
    CGFloat factor = size>40 ? 2.0 : 1.0;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *transform=[NSAffineTransform transform];
    [transform translateXBy:x+(size-16*factor)/2 yBy:y+(size-16*factor)/2];
    [transform scaleBy:factor];
    [transform concat];
    glyph(g,0,0,ink);
    [NSGraphicsContext restoreGraphicsState];
}

static NSString *formatDate(FSNode *node, BOOL full)
{
    NSDateFormatter *formatter=[[[NSDateFormatter alloc] init] autorelease];
    [formatter setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US"] autorelease]];
    [formatter setDateFormat:full ? @"MMMM d, yyyy" : @"MMM d, yyyy"];
    return [formatter stringFromDate:[node modificationDate]];
}

static NSInteger compareNodes(id left, id right, void *context)
{
    if ([left isDirectory] != [right isDirectory]) return [left isDirectory] ? NSOrderedAscending : NSOrderedDescending;
    return [[left name] localizedCaseInsensitiveCompare:[right name]];
}

static NSArray *favorites(void)
{
    return [NSArray arrayWithObjects:[documentsRoot() lastPathComponent], @"Projects", @"Assets", @"Notes", @"Archive",nil];
}

static NSString *favoritePath(NSString *name)
{
    return [name isEqual:[documentsRoot() lastPathComponent]] ? documentsRoot() : [documentsRoot() stringByAppendingPathComponent:name];
}

static CGFloat favoriteY(NSUInteger index)
{
    return (LMHeaderClass()?46:0) + (index==4 ? 237 : 51+index*34);
}

@interface FilesDemo : NSView
{
    id viewer;
    NSMutableArray *history;
    NSInteger historyIndex;
    NSArray *items;
    FSNode *selection;
    NSImage *thumbnail;
    NSWindow *previewWindow;
    NSTextField *searchField;
    CGFloat offset;
    BOOL gridView, dragArmed;
    NSPoint dragStart;
}
- (id)initWithFrame:(NSRect)frame viewer:(id)controller;
- (void)refresh;
- (void)select:(FSNode *)node;
@end

@implementation FilesDemo


- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (NSString *)currentPath { return [[[viewer nodeView] shownNode] path]; }

- (id)initWithFrame:(NSRect)frame viewer:(id)controller
{
    self=[super initWithFrame:frame];
    if (!self) return nil;
    viewer=controller;
    history=[[NSMutableArray alloc] initWithObjects:documentsRoot(),nil];
    searchField=[[NSTextField alloc] initWithFrame:NSMakeRect(NSWidth(frame)-172,22,145,21)];
    [searchField setAutoresizingMask:NSViewMinXMargin|NSViewMaxYMargin];
    [searchField setBezeled:NO];
    [searchField setBordered:NO];
    [searchField setDrawsBackground:NO];
    [searchField setFont:LMFont(12,NO)];
    [searchField setTextColor:LMColor(Ink)];
    [[searchField cell] setFocusRingType:NSFocusRingTypeNone];
    [[searchField cell] setPlaceholderString:@"Search this folder"];
    [searchField setTarget:self];
    [searchField setAction:@selector(finishSearch:)];
    [self addSubview:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(contentsChanged:)
        name:NSControlTextDidChangeNotification object:searchField];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(filesChanged:)
        name:@"GWFileWatcherFileDidChangeNotification" object:nil];
    [self refresh];
    for (FSNode *node in items) {
        if ([[node name] isEqual:@"Afterglow.png"]) { [self select:node]; break; }
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [history release]; [selection release]; [items release]; [thumbnail release];
    [previewWindow close]; [previewWindow release]; [searchField release];
    [super dealloc];
}

- (void)refresh
{
    NSMutableArray *visible=[NSMutableArray array];
    NSString *query=[searchField stringValue];
    for (FSNode *node in [[[viewer nodeView] shownNode] subNodes]) {
        NSString *path=[node path];
        if ([node isLink] || [[node name] hasPrefix:@"."] ||
            ![[path stringByResolvingSymlinksInPath] hasPrefix:[documentsRoot() stringByAppendingString:@"/"]]) continue;
        if (![query length] || [[node name] rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound)
            [visible addObject:node];
    }
    [items release];
    items=[[visible sortedArrayUsingFunction:compareNodes context:NULL] retain];
    if (selection && ![items containsObject:selection]) [self select:nil];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"Files: %@, %lu items, query <%@>",
        [[self currentPath] lastPathComponent], (unsigned long)[items count], query);
    [self setNeedsDisplay:YES];
}

- (void)contentsChanged:(NSNotification *)note { offset=0; [self refresh]; }
- (void)filesChanged:(NSNotification *)note { [self refresh]; }
- (void)finishSearch:(id)sender { [[self window] makeFirstResponder:self]; }

- (void)select:(FSNode *)node
{
    [node retain]; [selection release]; selection=node;
    [thumbnail release]; thumbnail=nil;
    if (node) {
        [[viewer nodeView] selectRepsOfSubnodes:[NSArray arrayWithObject:node]];
        if ([extension(node) isEqual:@"png"])
            thumbnail=[[NSImage alloc] initWithContentsOfFile:[node path]];
    } else [viewer unselectAllReps];
    [self setNeedsDisplay:YES];
}

- (void)navigate:(NSString *)path record:(BOOL)record
{
    NSString *real=[path stringByResolvingSymlinksInPath];
    if (!([real isEqual:documentsRoot()] || [real hasPrefix:[documentsRoot() stringByAppendingString:@"/"]])) return;
    FSNode *node=[NSClassFromString(@"FSNode") nodeWithPath:real];
    if (![node isValid] || ![node isDirectory]) return;
    if (record && ![path isEqual:[self currentPath]]) {
        NSUInteger removeAt=historyIndex+1;
        [history removeObjectsInRange:NSMakeRange(removeAt,[history count]-removeAt)];
        [history addObject:real];
        historyIndex=[history count]-1;
    }
    [[viewer nodeView] showContentsOfNode:node];
    [searchField setStringValue:@""];
    offset=0;
    [self select:nil];
    [self refresh];
}

- (void)step:(NSInteger)delta
{
    NSInteger next=historyIndex+delta;
    if (next<0 || next>=[history count]) return;
    historyIndex=next;
    [self navigate:[history objectAtIndex:next] record:NO];
}

- (void)openSelected:(id)sender
{
    if (!selection) return;
    if ([selection isDirectory]) { [self navigate:[selection path] record:YES]; return; }
    NSString *path=[selection path];
    if ([selection isLink] || ![[path stringByResolvingSymlinksInPath] hasPrefix:[documentsRoot() stringByAppendingString:@"/"]]) return;
    NSString *ext=[[path pathExtension] lowercaseString];
    NSString *editor=@"/work/build/editor/TextEdit.app/TextEdit";
    if (getenv("LUMEN_PERSONAL") && sender != nil &&
        ([[NSArray arrayWithObjects:@"rtf",@"txt",@"md",nil] containsObject:ext]) &&
        [[NSFileManager defaultManager] isExecutableFileAtPath:editor]) {
        [NSTask launchedTaskWithLaunchPath:editor arguments:[NSArray arrayWithObjects:
            @"-GSTheme",@"/work/build/Lumen.theme",@"-GSBackend",@"libgnustep-wayland",
            @"-GSSuppressAppIcon",@"YES",@"-NSInterfaceStyleDefault",@"NSWindows95InterfaceStyle",
            @"-GSFilePath",path,nil]];
        return;
    }
    [previewWindow close]; [previewWindow release];
    NSRect r=NSMakeRect(0,0,490,390);
    previewWindow=[[NSWindow alloc] initWithContentRect:r styleMask:NSTitledWindowMask|NSClosableWindowMask
                                               backing:NSBackingStoreBuffered defer:NO];
    [previewWindow setReleasedWhenClosed:NO];
    [previewWindow setTitle:[selection name]];
    if (thumbnail) {
        NSImageView *image=[[[NSImageView alloc] initWithFrame:NSInsetRect(r,20,20)] autorelease];
        [image setImageScaling:NSImageScaleProportionallyUpOrDown];
        [image setImage:thumbnail];
        [[previewWindow contentView] addSubview:image];
    } else {
        NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:NSInsetRect(r,12,12)] autorelease];
        [scroll setHasVerticalScroller:YES];
        NSTextView *text=[[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
        [text setEditable:NO];
        [text setFont:LMFont(15,NO)];
        [text setTextContainerInset:NSMakeSize(18,18)];
        NSData *data=[selection fileSize]<1024*1024 ? [NSData dataWithContentsOfFile:path] : nil;
        if ([extension(selection) isEqual:@"rtf"] && data)
            [text replaceCharactersInRange:NSMakeRange(0,0) withRTF:data];
        else {
            NSString *plain=data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
            [text setString:plain ?: @"No text preview is available for this file."];
        }
        [scroll setDocumentView:text];
        [[previewWindow contentView] addSubview:scroll];
    }
    [previewWindow center];
    [previewWindow makeKeyAndOrderFront:self];
}

- (void)drawSidebar:(CGFloat)height
{
    LMFill(NSMakeRect(0,0,Rail,height),0xeef2f7,0);
    LMFill(NSMakeRect(Rail-1,0,1,height),Border,0);
    LMLabel(@"Favorites",20,LMHeaderClass()?73:27,140,11,YES,Muted);
    LMLabel(@"Locations",20,LMHeaderClass()?259:213,140,11,YES,Muted);
    NSArray *names=favorites();
    const Glyph icons[]={Home, Folder, Image, Document, Archive};
    for (NSUInteger i=0; i<[names count]; i++) {
        NSString *name=[names objectAtIndex:i];
        NSString *path=favoritePath(name);
        CGFloat y=favoriteY(i);
        BOOL active=[[self currentPath] isEqual:path];
        if (active) LMFill(NSMakeRect(11,y,Rail-23,31),0xdceafd,7);
        glyph(icons[i],21,y+7,active?Blue:0x55718d);
        LMLabel(name,47,y+6,Rail-56,13,active,active?0x175da4:Ink);
    }
}

- (void)drawToolbar:(CGFloat)width
{
    LMFill(NSMakeRect(Rail,0,width-Rail,Toolbar),0xf9fbfd,0);
    LMFill(NSMakeRect(Rail,Toolbar-1,width-Rail,1),Border,0);
    CGFloat x=Rail+16;
    glyph(Back,x+6,23,historyIndex>0?Ink:0xaab5c4);
    glyph(Forward,x+37,23,historyIndex+1<[history count]?Ink:0xaab5c4);
    glyph(Up,x+68,23,[[self currentPath] isEqual:documentsRoot()]?0xaab5c4:Ink);
    LMLine(x+96,19,x+96,43,Border,1);
    LMLabel([[self currentPath] lastPathComponent],x+112,17,width-x-378,21,YES,Ink);
    LMFill(NSMakeRect(width-271,15,59,33),0xeaf0f7,8);
    LMFill(NSMakeRect(width-(gridView?241:269),17,27,29),0xffffff,6);
    glyph(List,width-263,23,gridView?Muted:Blue);
    glyph(Grid,width-235,23,gridView?Blue:Muted);
    LMFill(NSMakeRect(width-198,15,182,33),0xffffff,8);
    [[LMColor(Border) colorWithAlphaComponent:1] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(width-197.5,15.5,181,32) xRadius:8 yRadius:8] stroke];
    glyph(Search,width-188,23,Muted);
}

- (CGFloat)bodyWidth { return NSWidth([self bounds])-Rail-Preview; }
- (NSUInteger)columns { return MAX(2,(NSUInteger)(([self bodyWidth]-24)/120)); }

- (NSRect)itemRect:(NSUInteger)i
{
    CGFloat w=[self bodyWidth];
    if (!gridView) return NSMakeRect(Rail+10,Toolbar+37+i*43-offset,w-20,41);
    NSUInteger columns=[self columns];
    CGFloat cell=(w-22)/columns;
    return NSMakeRect(Rail+11+(i%columns)*cell,Toolbar+15+(i/columns)*124-offset,cell-5,116);
}

- (void)drawItems:(CGFloat)height
{
    CGFloat w=[self bodyWidth];
    CGFloat kindX=Rail+w*.53, dateX=Rail+w*.77;
    if (!gridView) {
        LMLabel(@"Name",Rail+24,Toolbar+10,w*.40,11,YES,Muted);
        LMLabel(@"Kind",kindX,Toolbar+10,w*.22,11,YES,Muted);
        LMLabel(@"Date modified",dateX,Toolbar+10,w*.23-9,11,YES,Muted);
        LMLine(Rail+14,Toolbar+32,Rail+w-14,Toolbar+32,Border,1);
    }
    CGFloat top=Toolbar+(gridView?1:34);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(Rail,top,w,height-top-Footer));
    if (![items count]) LMLabel([searchField.stringValue length]?@"No matching items":@"This folder is empty",
                               Rail+24,top+26,w-40,14,NO,Muted);
    for (NSUInteger i=0; i<[items count]; i++) {
        FSNode *node=[items objectAtIndex:i];
        NSRect r=[self itemRect:i];
        if (NSMaxY(r)<=top || NSMinY(r)>=height-Footer) continue;
        BOOL active=[selection isEqual:node];
        if (active || (!gridView && i%2==1)) LMFill(r,active?0xe0edff:0xf7f9fc,7);
        if (gridView) {
            nodeIcon(node,NSMidX(r)-28,NSMinY(r)+11,56);
            LMLabel([node name],NSMinX(r)+8,NSMinY(r)+77,NSWidth(r)-16,12,active,Ink);
            LMLabel(kind(node),NSMinX(r)+8,NSMinY(r)+94,NSWidth(r)-16,10,NO,Muted);
        } else {
            nodeIcon(node,Rail+23,NSMinY(r)+7,27);
            LMLabel([node name],Rail+61,NSMinY(r)+11,kindX-Rail-71,13,active,Ink);
            LMLabel(kind(node),kindX,NSMinY(r)+12,dateX-kindX-6,12,NO,Muted);
            LMLabel(formatDate(node,NO),dateX,NSMinY(r)+12,Rail+w-dateX-12,12,NO,Muted);
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawInspector:(CGFloat)width height:(CGFloat)height
{
    CGFloat x=width-Preview, inset=17;
    LMFill(NSMakeRect(x,Toolbar,Preview,height-Toolbar-Footer),0xf8fafd,0);
    LMFill(NSMakeRect(x,Toolbar,1,height-Toolbar-Footer),Border,0);
    LMLabel(@"Preview",x+inset,Toolbar+13,Preview-34,11,YES,Muted);
    NSRect card=NSMakeRect(x+inset,Toolbar+39,Preview-2*inset,205);
    LMFill(card,0xeaf0f8,10);
    if (thumbnail) {
        NSSize imageSize=[thumbnail size];
        CGFloat scale=MIN((NSWidth(card)-26)/imageSize.width,(NSHeight(card)-25)/imageSize.height);
        NSRect dest=NSMakeRect(NSMidX(card)-imageSize.width*scale/2,NSMidY(card)-imageSize.height*scale/2,
                              imageSize.width*scale,imageSize.height*scale);
        LMFill(NSOffsetRect(NSInsetRect(dest,-3,-3),0,1),0xffffff,4);
        [NSGraphicsContext saveGraphicsState];
        [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationNone];
        [thumbnail drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else if (selection) {
        nodeIcon(selection,NSMidX(card)-30,NSMidY(card)-30,60);
    } else {
        glyph(Document,NSMidX(card)-8,NSMidY(card)-8,0x8b9ab0);
    }
    CGFloat y=NSMaxY(card)+15;
    if (!selection) {
        LMLabel(@"Select an item to preview",x+inset,y,Preview-2*inset,13,NO,Muted);
        return;
    }
    LMLabel([selection name],x+inset,y,Preview-2*inset,17,YES,Ink);
    LMLabel(kind(selection),x+inset,y+26,Preview-2*inset,12,NO,Muted);
    LMLine(x+inset,y+53,width-inset,y+53,Border,1);
    LMLabel(@"Information",x+inset,y+67,Preview-2*inset,12,YES,Ink);
    LMLabel(@"Modified",x+inset,y+95,80,12,NO,Muted);
    LMLabel(formatDate(selection,YES),x+104,y+95,Preview-116,12,NO,Ink);
    LMLabel(@"Size",x+inset,y+120,80,12,NO,Muted);
    NSString *size=[selection isDirectory]?
        [NSString stringWithFormat:@"%lu items",(unsigned long)[[selection subNodes] count]]:[selection sizeDescription];
    LMLabel(size,x+104,y+120,Preview-116,12,NO,Ink);
}

- (void)drawFooter:(CGFloat)width height:(CGFloat)height
{
    CGFloat y=height-Footer;
    LMFill(NSMakeRect(Rail,y,width-Rail,Footer),0xf8fafd,0);
    LMLine(Rail,y,width,y,Border,1);
    glyph(Folder,Rail+17,y+8,Blue);
    CGFloat x=Rail+40;
    NSArray *components=[[[self currentPath] substringFromIndex:[[documentsRoot() stringByDeletingLastPathComponent] length]+1] pathComponents];
    for (NSString *part in components) {
        CGFloat partWidth=[part sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width+5;
        if (x+partWidth>width-170) break;
        LMLabel(part,x,y+7,partWidth,11,YES,Ink);
        x+=partWidth+7;
        if (part!=[components lastObject]) { glyph(Chevron,x,y+8,Muted); x+=21; }
    }
    NSString *countText=[NSString stringWithFormat:@"%lu %@",(unsigned long)[items count],[items count]==1?@"item":@"items"];
    if (selection) countText=[countText stringByAppendingString:@"  ·  1 selected"];
    CGFloat countWidth=[countText sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,NO) forKey:NSFontAttributeName]].width+4;
    LMLabel(countText,width-15-countWidth,y+7,countWidth,11,NO,Muted);
}

- (void)drawRect:(NSRect)dirty
{
    NSRect bounds=[self bounds];
    CGFloat w=NSWidth(bounds), h=NSHeight(bounds);
    LMFill(bounds,0xffffff,0);
    [self drawSidebar:h];
    [self drawToolbar:w];
    [self drawItems:h];
    [self drawInspector:w height:h];
    [self drawFooter:w height:h];
}

- (BOOL)ownsHeaderPoint:(NSPoint)p
{
    return p.y>=12 && p.y<=51 && ((p.x>=Rail && p.x<Rail+113) || p.x>=NSWidth([self bounds])-271);
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    dragArmed=NO;
    [[self window] makeFirstResponder:self];
    if (p.x<Rail) {
        NSArray *names=favorites();
        for (NSUInteger i=0; i<[names count]; i++) {
            CGFloat y=favoriteY(i);
            if (p.y>=y && p.y<y+31) {
                [self navigate:favoritePath([names objectAtIndex:i]) record:YES];
                return;
            }
        }
    } else if (p.y<Toolbar && p.y>=12 && p.y<=51) {
        if (p.x<Rail+47) [self step:-1];
        else if (p.x<Rail+79) [self step:1];
        else if (p.x<Rail+113) [self navigate:[[self currentPath] stringByDeletingLastPathComponent] record:YES];
        else if (p.x>=w-271 && p.x<w-212) { gridView=p.x>=w-241; offset=0; [self setNeedsDisplay:YES]; }
        else if (p.x>=w-198) [[self window] makeFirstResponder:searchField];
    } else if (p.y>=Toolbar+(gridView?1:34) && p.y<h-Footer && p.x<w-Preview) {
        for (NSUInteger i=0; i<[items count]; i++) {
            if (NSPointInRect(p,[self itemRect:i])) {
                [self select:[items objectAtIndex:i]];
                if ([event clickCount]>1) [self openSelected:self];
                else { dragStart=p; dragArmed=YES; }
                return;
            }
        }
        [self select:nil];
    } else if (p.y>=h-Footer && p.x<w-155) {
        NSArray *parts=[[[self currentPath] substringFromIndex:[[documentsRoot() stringByDeletingLastPathComponent] length]+1] pathComponents];
        NSString *path=[documentsRoot() stringByDeletingLastPathComponent];
        CGFloat x=Rail+40;
        for (NSString *part in parts) {
            path=[path stringByAppendingPathComponent:part];
            CGFloat width=[part sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width+12;
            if (p.x>=x-4 && p.x<x+width) { [self navigate:path record:YES]; return; }
            x+=width+21;
        }
    } else if (p.x>=w-Preview && [event clickCount]>1) [self openSelected:self];
}

- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)local { return NSDragOperationCopy; }

- (void)mouseDragged:(NSEvent *)event
{
    if (!dragArmed || !selection) return;
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (hypot(p.x-dragStart.x,p.y-dragStart.y)<5) return;
    dragArmed=NO;
    NSPasteboard *board=[NSPasteboard pasteboardWithName:NSDragPboard];
    [board declareTypes:[NSArray arrayWithObject:NSFilenamesPboardType] owner:nil];
    [board setPropertyList:[NSArray arrayWithObject:[selection path]] forType:NSFilenamesPboardType];
    [self dragImage:[NSImage imageNamed:NSImageNameMultipleDocuments] at:p offset:NSZeroSize
              event:event pasteboard:board source:self slideBack:YES];
}

- (void)scrollWheel:(NSEvent *)event
{
    NSUInteger cols=[self columns];
    CGFloat content=gridView?(([items count]+cols-1)/cols)*124+19:[items count]*43+37;
    CGFloat limit=MAX(0,content-NSHeight([self bounds])+Toolbar+Footer);
    offset=MAX(0,MIN(limit,offset-[event deltaY]*24));
    [self setNeedsDisplay:YES];
}

- (void)setLayout:(id)sender {
    gridView=[sender tag]==1;
    offset=0;
    [self setNeedsDisplay:YES];
}
- (void)searchFolder:(id)sender { [[self window] makeFirstResponder:searchField]; }
- (void)goBack:(id)sender { [self step:-1]; }
- (void)goForward:(id)sender { [self step:1]; }
- (void)goHome:(id)sender { [self navigate:documentsRoot() record:YES]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action=[item action];
    if (sel_isEqual(action,@selector(goBack:))) return historyIndex>0;
    if (sel_isEqual(action,@selector(goForward:))) return historyIndex+1<[history count];
    if (sel_isEqual(action,@selector(openSelected:))) return selection!=nil;
    if (sel_isEqual(action,@selector(setLayout:))) [item setState:[item tag]==gridView];
    return YES;
}
- (void)installCommands {
    NSMenu *main=[[[NSMenu alloc] initWithTitle:@"GWorkspace"] autorelease];
    for (NSString *name in [NSArray arrayWithObjects:@"GWorkspace",@"File",@"View",@"Go",nil]) {
        NSMenu *menu=[[[NSMenu alloc] initWithTitle:name] autorelease];
        [[main addItemWithTitle:name action:NULL keyEquivalent:@""] setSubmenu:menu];
        if ([name isEqual:@"GWorkspace"]) {
            [menu addItemWithTitle:@"Quit Files" action:@selector(terminate:) keyEquivalent:@"q"];
        } else if ([name isEqual:@"File"]) {
            [menu addItemWithTitle:@"Open Selection" action:@selector(openSelected:) keyEquivalent:@"o"];
            [menu addItemWithTitle:@"Search This Folder" action:@selector(searchFolder:) keyEquivalent:@"f"];
        } else if ([name isEqual:@"View"]) {
            [menu addItemWithTitle:@"As List" action:@selector(setLayout:) keyEquivalent:@"1"];
            [[menu addItemWithTitle:@"As Grid" action:@selector(setLayout:) keyEquivalent:@"2"] setTag:1];
        } else {
            [menu addItemWithTitle:@"Back" action:@selector(goBack:) keyEquivalent:@"["];
            [menu addItemWithTitle:@"Forward" action:@selector(goForward:) keyEquivalent:@"]"];
            [menu addItemWithTitle:[documentsRoot() lastPathComponent] action:@selector(goHome:) keyEquivalent:@""];
        }
        if (![name isEqual:@"GWorkspace"]) for (NSMenuItem *item in [menu itemArray]) [item setTarget:self];
    }
    [NSApp setMainMenu:main];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    if (getenv("LUMEN_DESKTOP") && ([event modifierFlags] & NSCommandKeyMask)
        && [[event charactersIgnoringModifiers] isEqual:@"q"]) {
        [NSApp terminate:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event
{
    NSString *chars=[event charactersIgnoringModifiers];
    if (![chars length]) return;
    unichar c=[chars characterAtIndex:0];
    if (c==NSLeftArrowFunctionKey) { [self step:-1]; return; }
    if (c==NSRightArrowFunctionKey) { [self step:1]; return; }
    if (c==NSDeleteCharacter || c==NSBackspaceCharacter) {
        [self navigate:[[self currentPath] stringByDeletingLastPathComponent] record:YES]; return;
    }
    if (c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey) {
        if (![items count]) return;
        NSUInteger i=selection?[items indexOfObject:selection]:NSNotFound;
        if (i==NSNotFound) i=0;
        else if (c==NSUpArrowFunctionKey && i>0) i--;
        else if (c==NSDownArrowFunctionKey && i+1<[items count]) i++;
        [self select:[items objectAtIndex:i]];
        NSRect r=[self itemRect:i];
        offset+=MAX(0,NSMaxY(r)-NSHeight([self bounds])+Footer);
        offset-=MAX(0,Toolbar+(gridView?1:34)-NSMinY(r));
        offset=MAX(0,offset);
        return;
    }
    if (c==NSCarriageReturnCharacter || c==NSEnterCharacter || c==' ') { [self openSelected:c==' '?nil:self]; return; }
    if (c=='f' && ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask))) {
        [[self window] makeFirstResponder:searchField]; return;
    }
    [super keyDown:event];
}

@end

static id noDesktop(id self, SEL command) { return nil; }
static void skip(id self, SEL command) {}
static void resizeViewer(id self, SEL command, NSNotification *note)
{
    NSView *content = [[note object] contentView];
    for (NSView *child in [content subviews]) {
        if ([child isKindOfClass:[FilesDemo class]]) {
            [child setFrame:[content bounds]];
            [child setNeedsDisplay:YES];
        }
    }
}
static BOOL quitAfterLastWindow(id self, SEL command, NSApplication *app) { return YES; }

static void installMenu(id self, SEL command)
{
    // The desktop installs the full menu after creating the viewer.
    if (getenv("LUMEN_DESKTOP")) return;
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"GWorkspace"] autorelease];
    [menu addItemWithTitle:@"Quit GWorkspace" action:@selector(terminate:) keyEquivalent:@"q"];
    [NSApp setMainMenu:menu];
}

static void showStudio(id manager, SEL command)
{
    FSNode *root=[NSClassFromString(@"FSNode") nodeWithPath:documentsRoot()];
    id viewer=[manager viewerForNode:root showType:3 showSelection:NO forceNew:NO withKey:nil];
    NSWindow *win=[viewer win];
    // GWorkspace maps the stock viewer before our layout is ready. Create the
    // native toplevel again with the final size and unified title.
    if (getenv("LUMEN_NATIVE")) [win orderOut:nil];
    NSView *content=[win contentView];
    // Keep the native node view in its scroll hierarchy so the viewer can
    // handle file notifications and sync its selection and folder state.
    for (NSView *subview in [content subviews]) [subview setHidden:YES];
    [win setMinSize:NSMakeSize(890,575)];
    [win setResizeIncrements:NSMakeSize(1,1)];
    [win setContentSize:NSMakeSize(1110,645)];
    [win setTitle:getenv("LUMEN_DESKTOP") ? @"Files" : @"GWorkspace"];
    FilesDemo *view=[[[FilesDemo alloc] initWithFrame:[content bounds] viewer:viewer] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [content addSubview:view];
    if (LMHeaderClass()) [view installCommands];
    [LMHeaderClass() attachTo:view title:@"Files" menuX:166];
    [win setInitialFirstResponder:view];
    [win makeFirstResponder:view];
    [win center];
    [win makeKeyAndOrderFront:nil];
}

static void hook(Class c, SEL action, IMP impl)
{
    Method method=class_getInstanceMethod(c,action);
    if (method) method_setImplementation(method,impl);
    else NSLog(@"GWorkspace demo could not find %@",NSStringFromSelector(action));
}

@implementation FilesDemo (Plugin)
+ (void)load
{
    Class app=NSClassFromString(@"GWorkspace");
    if (!app) return;
    hook(app,@selector(createMenu),(IMP)installMenu);
    hook(app,@selector(initializeWorkspace),(IMP)skip);
    class_addMethod(app,@selector(applicationShouldTerminateAfterLastWindowClosed:),(IMP)quitAfterLastWindow,
                    @encode(BOOL)[0]=='C' ? "C@:@" : "c@:@");
    hook(object_getClass(NSClassFromString(@"GWDesktopManager")),@selector(desktopManager),(IMP)noDesktop);
    hook(NSClassFromString(@"GWViewersManager"),@selector(showViewers),(IMP)showStudio);
    hook(NSClassFromString(@"GWViewer"),@selector(windowDidResize:),(IMP)resizeViewer);
}
@end
