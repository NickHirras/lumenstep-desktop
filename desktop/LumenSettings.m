// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenChoice.h"
#import "../kit/LumenViewport.h"
#include <sys/socket.h>
#include <errno.h>

static NSArray *words(NSString *s) { return [s componentsSeparatedByString:@"|"]; }
static id field(NSDictionary *d, NSString *key) {
    id value=[d objectForKey:key];
    return value==[NSNull null] ? nil : value;
}
static int number(NSDictionary *d, NSString *key) { return [field(d,key) intValue]; }
static NSString *text(NSDictionary *d, NSString *key) { return field(d,key) ?: @""; }
static NSString *pct(int value) { return [NSString stringWithFormat:@"%d%%",value]; }

// Display order is independent of the page IDs used by settings.py and shell shortcuts.
typedef enum { Hardware, Personalization, System, Accounts } SettingsGroup;
typedef struct {
    int page;
    SettingsGroup group;
    NSString *title, *hint, *keywords;
} SettingsPage;

static const SettingsPage settingsPages[] = {
    {0, Hardware, @"Network", @"Connections and internet access",
     @"wireless wifi wi-fi enable scan for nearby saved networks manage connections join forget ipv4 address gateway internet ethernet"},
    {1, Hardware, @"Sound", @"Choose default audio and webcam devices and adjust levels",
     @"audio media volume mute unmute speakers input output device level microphone mic headphones webcam camera video"},
    {3, Hardware, @"Displays", @"Arrange your monitors and apply changes to preview them",
     @"monitors resolution and refresh rate scale scaling rotation rotate orientation arrangement layout identify screen portrait landscape move selected enable apply changes reset"},
    {10, Hardware, @"Input Devices", @"Set keyboard and pointer preferences for supported devices",
     @""},

    {4, Personalization, @"Theme & Colors", @"Choose your colors and schedule light and dark modes",
     @"appearance light dark mode automatic schedule set start times accent custom hex colours apply tint window surfaces restore defaults"},
    {5, Personalization, @"Fonts & Text Size", @"Fonts and sizes for the desktop and Terminal",
     @"typography typeface family desktop system terminal monospace nerd larger smaller bigger restore defaults"},
    {7, Personalization, @"Desktop & Dock", @"Choose a wallpaper and customize your dock",
     @"wallpaper backgrounds pictures browse collection gallery add folder icons size small medium large visibility hide auto-hide autohide dodge windows always visible fullscreen startup open at login restore previous session reopen windows crash recovery"},
    {8, Personalization, @"Default Apps", @"Choose which applications open files and links",
     @"applications associations open with plain text pdf jpeg jpg png web links email browser files"},

    {6, System, @"Power", @"Battery, display brightness and sleep",
     @"battery suspend brightness lid sleep backlight energy"},
    {2, System, @"Lock Screen", @"Protect your session when you step away",
     @"security password idle automatic delay timeout lock after now never"},

    {9, Accounts, @"Online Accounts", @"Connect accounts and choose which apps can use them",
     @"google gmail contacts calendar drive disconnect imap pop email webdav caldav carddav files sign in sync add remove incoming outgoing server protocol"},
    {11, Accounts, @"Users", @"Manage your local account on this computer",
     @"profile choose picture photo avatar full name email change password local account login administrator"}
};

// Keep tab-specific terms together so a search can open the matching controls.
static NSString *const inputTerms[] = {
    @"keyboard primary second switch layouts compose key repeat rate delay typing",
    @"mouse pointer speed acceleration primary button scroll direction natural traditional left right handed",
    @"touchpad trackpad pointer speed primary button scroll direction natural traditional left right handed "
     "method two fingers edge secondary click tap to disable while typing when a mouse is connected",
    @"pointing stick trackpoint pointer speed acceleration"
};

static BOOL matchesSearch(NSArray *terms, NSString *title, NSString *keywords) {
    NSString *index=keywords ? [NSString stringWithFormat:@"%@ %@",title,keywords] : title;
    for (NSString *word in terms) {
        if ([word length] && [index rangeOfString:word options:NSCaseInsensitiveSearch].location==NSNotFound) return NO;
    }
    return YES;
}

enum { SidebarRowHeight=37, SidebarGap=12, PageCount=sizeof(settingsPages)/sizeof(settingsPages[0]) };
typedef struct {
    const SettingsPage *item;
    int top;
    BOOL divider;
} SidebarRow;

// Small outline symbols share the sidebar label color in both appearances.
static void drawCategory(int page, CGFloat x, CGFloat y, int color) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:x yBy:y]; [offset concat];
    [LMColor(color) setStroke];
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path setLineWidth:1.6]; [path setLineCapStyle:NSRoundLineCapStyle];
    switch (page) {
        case 0:
            for (int r=4;r<=12;r+=4) {
                [path appendBezierPathWithArcWithCenter:NSMakePoint(10,16) radius:r startAngle:228 endAngle:312];
                [path stroke]; [path removeAllPoints];
            }
            LMFill(NSMakeRect(8.5,14.5,3,3),color,1.5);
            break;
        case 1: {
            NSPoint points[]={{2,7},{6,7},{11,3},{11,17},{6,13},{2,13}};
            [path appendBezierPathWithPoints:points count:6]; [path closePath];
            [path moveToPoint:NSMakePoint(15,6)];
            [path curveToPoint:NSMakePoint(15,14) controlPoint1:NSMakePoint(18,8) controlPoint2:NSMakePoint(18,12)];
            break;
        }
        case 2:
            [path appendBezierPathWithRoundedRect:NSMakeRect(3,8,14,10) xRadius:2 yRadius:2];
            [path moveToPoint:NSMakePoint(6,8)];
            [path curveToPoint:NSMakePoint(14,8) controlPoint1:NSMakePoint(6,0) controlPoint2:NSMakePoint(14,0)];
            LMLine(10,12,10,14,color,1.6); break;
        case 3:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,3,18,12) xRadius:2 yRadius:2];
            LMLine(10,15,10,18,color,1.6); LMLine(6,18,14,18,color,1.6); break;
        case 4:
            [path appendBezierPathWithOvalInRect:NSMakeRect(2,2,16,16)];
            [NSGraphicsContext saveGraphicsState]; [path addClip];
            LMFill(NSMakeRect(2,2,8,16),color,0); [NSGraphicsContext restoreGraphicsState]; break;
        case 5: LMLabel(@"Aa",0,1,21,15,YES,color); break;
        case 6:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,5,16,10) xRadius:2 yRadius:2];
            LMLine(19,9,19,11,color,1.6); LMFill(NSMakeRect(4,8,8,4),color,1); break;
        case 7:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,3,18,14) xRadius:2 yRadius:2];
            LMLine(5,13,15,13,color,2.5); break;
        case 8:
            for (int i=0;i<4;i++) [path appendBezierPathWithRoundedRect:NSMakeRect(2+9*(i%2),2+9*(i/2),7,7) xRadius:2 yRadius:2];
            break;
        case 11:
        case 9:
            [path appendBezierPathWithOvalInRect:NSMakeRect(6,2,8,8)];
            [path moveToPoint:NSMakePoint(2,18)];
            [path curveToPoint:NSMakePoint(18,18) controlPoint1:NSMakePoint(3,10) controlPoint2:NSMakePoint(17,10)];
            break;
        case 10:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,4,18,12) xRadius:2 yRadius:2];
            for (int i=4;i<18;i+=4) LMLine(i,8,i,8.5,color,1.6);
            LMLine(6,12,14,12,color,1.6); break;
    }
    [path stroke]; [NSGraphicsContext restoreGraphicsState];
}

@interface SettingsPane : NSView
@end

@class SettingsView;
// GNUstep draws a divider beside the vertical scroller even with NSNoBorder.
// The clip view and scroller draw their own contents.
@interface GalleryScrollView : NSScrollView
@end
@implementation GalleryScrollView
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill];
    NSRectFill(dirty);
}
@end

@interface WallpaperGrid : NSView {
    SettingsView *owner;
    NSMutableDictionary *tiles;
    int columns, total, generation;
    CGFloat tileWidth, rowHeight;
    BOOL waiting;
}
- (void)configure:(NSDictionary *)gallery owner:(SettingsView *)view;
- (void)receive:(NSDictionary *)batch;
- (void)fit;
@end

// Numbers match the order of the Monitor choice. The shell owns the geometry.
// A drag uses one fixed transform and commits a connector and logical origin on release.
@interface DisplayArrangement : NSView {
    SettingsView *owner;
    NSArray *positions, *names;
    int selected, dragging;
    NSRect landing;
    NSPoint dragOrigin;
    BOOL editable;
}
- (void)configure:(NSDictionary *)screens owner:(SettingsView *)view;
@end

@class DisplaySheet;
@interface SettingsView : NSView <NSTextFieldDelegate> {
    NSDictionary *state;
    NSArray *colors;
    SidebarRow visible[PageCount];
    int visibleCount, sidebarHeight;
    NSMutableArray *actions, *rows, *accountItems, *formFields;
    NSMutableDictionary *draft;
    NSString *formError;
    int formProtocol, lastAdded;
    BOOL adding;
    NSMutableData *pending;
    NSTextField *profileName, *profileEmail, *search, *custom, *light, *dark, *password;
    NSPopUpButton *networks, *saved;
    NSScrollView *sidebar, *content;
    int page, y, tab, lastPage, lastTab, messageY;
    CGFloat pageHeight;
    BOOL browsing, lastBrowsing, waitingForMenu;
    NSScrollView *galleryScroll;
    WallpaperGrid *grid;
    DisplayArrangement *arrangement;
    DisplaySheet *sheet;
    NSPopUpButton *collection;
}
- (NSString *)message;
- (void)send:(NSString *)key value:(id)value;
- (NSString *)wallpaper;
- (void)drawPane:(NSView *)pane;
- (void)clickPane:(NSView *)pane point:(NSPoint)p;
- (void)applyUpdates;
- (DisplaySheet *)displaySheet;
- (void)search;
- (BOOL)handleSearchKey:(NSEvent *)event;
- (void)render;
- (void)submitAccount;
- (void)accountAction:(NSString *)key sender:(NSControl *)sender;
@end

@implementation WallpaperGrid
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [tiles release]; [super dealloc]; }
- (NSRect)tile:(int)i {
    return NSMakeRect(floor((i%columns)*(tileWidth+10)),(i/columns)*rowHeight,
                      floor(tileWidth),rowHeight-10);
}
- (void)fit {
    NSScrollView *scroll=[self enclosingScrollView];
    if (!scroll) return;
    CGFloat width=MAX(1,[scroll contentSize].width);
    int anchor=columns ? floor(NSMinY([self visibleRect])/rowHeight)*columns : 0;
    // Auto-hiding the scroller changes the available tile width.
    for (int pass=0;pass<2;pass++) {
        columns=MAX(1,floor((width+10)/178));
        tileWidth=(width+10)/columns-10;
        rowHeight=round((tileWidth-6)*9/16)+42;
        [self setFrameSize:NSMakeSize(width,MAX([scroll contentSize].height,
            ((total+columns-1)/columns)*rowHeight))];
        [scroll tile];
        if (width==[scroll contentSize].width) break;
        width=MAX(1,[scroll contentSize].width);
    }
    [self scrollPoint:NSMakePoint(0,NSMinY([self tile:anchor]))];
    [self setNeedsDisplay:YES];
}
- (void)configure:(NSDictionary *)gallery owner:(SettingsView *)view {
    owner=view;
    if (!tiles) tiles=[NSMutableDictionary new];
    if (generation==number(gallery,@"generation")) return;
    generation=number(gallery,@"generation");
    total=number(gallery,@"total");
    waiting=NO; [tiles removeAllObjects];
    [self fit];
    int selected=MAX(0,number(gallery,@"selected"));
    [self scrollPoint:NSZeroPoint];
    if (selected<total) [self scrollRectToVisible:[self tile:selected]];
}
- (void)receive:(NSDictionary *)batch {
    if (number(batch,@"generation")!=generation) return;
    waiting=NO;
    int i=number(batch,@"start");
    for (NSDictionary *item in field(batch,@"items")) {
        NSData *data=[[[NSData alloc] initWithBase64EncodedString:text(item,@"preview") options:0] autorelease];
        NSImage *image=[data length] ? [[[NSImage alloc] initWithData:data] autorelease] : nil;
        [tiles setObject:[NSArray arrayWithObjects:text(item,@"name"),image,nil]
                  forKey:[NSNumber numberWithInt:i++]];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill(dirty);
    if (!total || !columns) return;
    NSRect viewport=[self visibleRect];
    int start=MAX(0,(int)floor(NSMinY(viewport)/rowHeight)*columns);
    int end=MIN(total,((int)ceil(NSMaxY(viewport)/rowHeight)+1)*columns);
    // Keep one screen on either side. Request only one batch at a time,
    // so a drag to the end of a large collection skips intervening images.
    int span=end-start;
    for (NSNumber *key in [tiles allKeys])
        if ([key intValue]<start-span || [key intValue]>=end+span)
            [tiles removeObjectForKey:key];
    for (int i=start;i<end;i++) {
        NSArray *item=[tiles objectForKey:[NSNumber numberWithInt:i]];
        if (!item && !waiting) {
            waiting=YES;
            [owner send:@"gallery.previews" value:[NSArray arrayWithObjects:
                [NSNumber numberWithInt:generation],[NSNumber numberWithInt:i],nil]];
        }
        NSRect cell=[self tile:i];
        if (!NSIntersectsRect(cell,dirty)) continue;
        NSString *name=[item firstObject];
        BOOL selected=[name isEqual:[owner wallpaper]];
        [(selected ? LMColorAccent() : LMColorSurfaceBg()) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:cell xRadius:8 yRadius:8] fill];
        NSRect r=NSMakeRect(cell.origin.x+3,cell.origin.y+3,cell.size.width-6,cell.size.height-32);
        if ([item count]>1) {
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] addClip];
            [(NSImage *)[item objectAtIndex:1] drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver
                fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            [LMRawColor(LMPaletteCurrent().surfaceAltBg) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] fill];
        }
        LMLabel(item ? ([item count]>1 ? [name lastPathComponent] : @"Unavailable") : @"Loading…",
                cell.origin.x+9,NSMaxY(cell)-25,cell.size.width-18,12,selected,selected ? LMPaletteCurrent().onAccent : LMPaletteCurrent().ink);
    }
}
- (void)mouseDown:(NSEvent *)event {
    if (!columns) return;
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    int i=floor(p.y/rowHeight)*columns+floor(p.x/(tileWidth+10));
    NSArray *item=[tiles objectForKey:[NSNumber numberWithInt:i]];
    if ([item count]>1 && NSPointInRect(p,[self tile:i]))
        [owner send:@"gallery.pick" value:[item firstObject]];
}
@end

@implementation DisplayArrangement
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return editable; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)dealloc { [positions release]; [names release]; [super dealloc]; }
- (void)configure:(NSDictionary *)screens owner:(SettingsView *)view {
    owner=view;
    [positions release]; positions=[field(screens,@"positions") retain];
    [names release]; names=[field(screens,@"names") retain];
    selected=number(screens,@"selected");
    editable=!number(screens,@"seconds");
    dragging=-1;
    [self setNeedsDisplay:YES];
}
// The bridge includes the menu index even when a disabled output has no tile.
- (int)output:(int)i {
    return [[[positions objectAtIndex:i] objectAtIndex:5] intValue];
}
- (NSRect)monitor:(int)i {
    NSArray *o=[positions objectAtIndex:i];
    return NSMakeRect([[o objectAtIndex:1] intValue],[[o objectAtIndex:2] intValue],
                      [[o objectAtIndex:3] intValue],[[o objectAtIndex:4] intValue]);
}
- (NSRect)boundsExcept:(int)skip {
    NSRect all=NSZeroRect;
    for (int i=0;i<(int)[positions count];i++)
        if (i!=skip) all=NSUnionRect(all,[self monitor:i]);
    return all;
}
- (NSRect)place:(NSRect)r in:(NSRect)all {
    CGFloat scale=MIN((NSWidth([self bounds])-36)/MAX(1,NSWidth(all)),(NSHeight([self bounds])-46)/MAX(1,NSHeight(all)));
    return NSMakeRect(NSMidX([self bounds])+(NSMinX(r)-NSMidX(all))*scale,
                      (NSHeight([self bounds])-24)/2+(NSMinY(r)-NSMidY(all))*scale,
                      NSWidth(r)*scale,NSHeight(r)*scale);
}
// Snap to the closest exposed edge, preserving offsets along that edge.
- (NSRect)landingNear:(NSPoint)point {
    NSRect moving=[self monitor:dragging], best=moving;
    CGFloat distance=CGFLOAT_MAX, w=NSWidth(moving), h=NSHeight(moving);
    for (int i=0;i<(int)[positions count];i++) {
        if (i==dragging) continue;
        NSRect other=[self monitor:i];
        CGFloat dx=MIN(64,MIN(w,NSWidth(other))), dy=MIN(64,MIN(h,NSHeight(other)));
        CGFloat x=MAX(NSMinX(other)-w+dx,MIN(point.x,NSMaxX(other)-dx));
        CGFloat y=MAX(NSMinY(other)-h+dy,MIN(point.y,NSMaxY(other)-dy));
        CGFloat xs[]={NSMinX(other),NSMidX(other)-w/2,NSMaxX(other)-w};
        CGFloat ys[]={NSMinY(other),NSMidY(other)-h/2,NSMaxY(other)-h};
        for (int k=0;k<3;k++) {
            if (fabs(xs[k]-x)<MIN(w,NSWidth(other))*0.08) x=xs[k];
            if (fabs(ys[k]-y)<MIN(h,NSHeight(other))*0.08) y=ys[k];
        }
        NSPoint edges[]={{NSMaxX(other),y},{NSMinX(other)-w,y},{x,NSMaxY(other)},{x,NSMinY(other)-h}};
        for (int k=0;k<4;k++) {
            moving.origin=edges[k];
            CGFloat d=hypot(point.x-moving.origin.x,point.y-moving.origin.y);
            if (d>=distance) continue;
            BOOL clear=YES;
            for (int j=0;j<(int)[positions count];j++)
                if (j!=dragging && NSIntersectsRect(moving,[self monitor:j])) { clear=NO; break; }
            if (clear) { distance=d; best=moving; }
        }
    }
    return best;
}
- (void)center:(NSString *)s in:(NSRect)r top:(CGFloat)top size:(CGFloat)size bold:(BOOL)bold color:(int)color {
    CGFloat width=[s sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size,bold)
        forKey:NSFontAttributeName]].width+3;
    width=MIN(width,MAX(1,NSWidth(r)-6));
    LMLabel(s,NSMidX(r)-width/2,top,width,size,bold,color);
}
- (void)drawMonitor:(int)i in:(NSRect)r {
    LMPalette p=LMPaletteCurrent();
    int output=[self output:i];
    BOOL on=dragging>=0 ? i==dragging : output==selected;
    int color=on ? p.onAccent : p.ink;
    if (NSWidth(r)<6 || NSHeight(r)<6) return;
    r=NSInsetRect(r,2,2);
    NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
    [LMRawColor(on ? p.accentFill : p.surfaceAltBg) setFill]; [shape fill];
    [LMRawColor(on ? p.accentFill : p.borderStrong) setStroke]; [shape setLineWidth:1]; [shape stroke];
    NSString *name=[[positions objectAtIndex:i] objectAtIndex:0];
    NSString *title=output<0 ? name : [names objectAtIndex:output];
    NSString *suffix=[NSString stringWithFormat:@" (%@)",name];
    if ([title hasSuffix:suffix]) title=[title substringToIndex:[title length]-[suffix length]];
    NSString *label=output<0 ? @"–" : [NSString stringWithFormat:@"%d",output+1];
    BOOL roomy=NSHeight(r)>=64 && NSWidth(r)>=70;
    CGFloat size=roomy ? 25 : MAX(9,MIN(18,NSHeight(r)-10));
    BOOL connector=roomy && NSHeight(r)>=80 && ![title isEqual:name];
    CGFloat height=size+6+(roomy ? 17 : 0)+(connector ? 16 : 0);
    CGFloat top=NSMidY(r)-height/2;
    [self center:label in:r top:top size:size bold:YES color:color];
    if (roomy) [self center:title in:r top:top+size+7 size:11 bold:YES color:color];
    if (connector) [self center:name in:r top:top+size+23 size:10 bold:NO color:color];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMColorWindowBg() set]; NSRectFill([self bounds]);
    BOOL focused=[[self window] firstResponder]==self;
    NSBezierPath *canvas=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],1,1) xRadius:10 yRadius:10];
    [LMColorSurfaceBg() setFill]; [canvas fill];
    [(focused ? LMColorAccentText() : LMColorBorder()) setStroke];
    [canvas setLineWidth:focused ? 2 : 1]; [canvas stroke];
    [NSGraphicsContext saveGraphicsState]; [canvas addClip];
    NSRect all=[self boundsExcept:-1];
    for (int i=0;i<(int)[positions count];i++)
        if (i!=dragging) [self drawMonitor:i in:[self place:[self monitor:i] in:all]];
    if (dragging>=0) {
        NSRect target=NSInsetRect([self place:landing in:all],3,3);
        NSBezierPath *ghost=[NSBezierPath bezierPathWithRoundedRect:target xRadius:7 yRadius:7];
        CGFloat dash[]={5,4};
        [LMColorAccentSoft() setFill]; [ghost fill];
        [ghost setLineDash:dash count:2 phase:0]; [ghost setLineWidth:2];
        [LMColorAccentText() setStroke]; [ghost stroke];
        NSRect moving=[self place:[self monitor:dragging] in:[self boundsExcept:-1]];
        moving.origin=dragOrigin;
        [self drawMonitor:dragging in:moving];
    }
    [NSGraphicsContext restoreGraphicsState];
    [self center:dragging>=0 ? @"Release to place the display. Press Esc to cancel." :
        @"Drag a display to arrange it, or select one and use the arrow keys."
        in:[self bounds] top:NSHeight([self bounds])-25 size:11 bold:NO color:p.muted];
}
- (void)mouseDown:(NSEvent *)event {
    if (!editable) return;
    [[self window] makeFirstResponder:self];
    NSPoint start=[self convertPoint:[event locationInWindow] fromView:nil];
    NSRect all=[self boundsExcept:-1], from=NSZeroRect;
    int hit=-1;
    for (int i=0;i<(int)[positions count] && hit<0;i++) {
        from=[self place:[self monitor:i] in:all];
        if (NSPointInRect(start,from)) hit=i;
    }
    int output=hit<0 ? -1 : [self output:hit];
    if (output<0) return;
    NSRect original=[self monitor:hit];
    CGFloat scale=NSWidth(from)/MAX(1,NSWidth(original));
    BOOL canceled=NO;
    // The event-tracking mode leaves socket updates queued until the drop,
    // so a refresh can't rebuild the page under the pointer.
    while (YES) {
        event=[[self window] nextEventMatchingMask:NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSKeyDownMask
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!event) { canceled=YES; break; }
        if ([event type]==NSKeyDown) {
            if ([[event characters] isEqual:@"\033"]) { canceled=YES; break; }
            continue;
        }
        NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
        CGFloat dx=p.x-start.x, dy=p.y-start.y;
        if (dragging>=0 || (hypot(dx,dy)>=5 && [positions count]>1)) {
            dragging=hit;
            dragOrigin=NSMakePoint(
                MAX(2,MIN(NSWidth([self bounds])-NSWidth(from)-2,NSMinX(from)+dx)),
                MAX(2,MIN(NSHeight([self bounds])-NSHeight(from)-2,NSMinY(from)+dy)));
            landing=[self landingNear:NSMakePoint(NSMinX(original)+dx/scale,NSMinY(original)+dy/scale)];
        }
        if ([event type]==NSLeftMouseUp) break;
        [self display]; [[self window] flushWindow];
    }
    BOOL move=!canceled && dragging>=0 && !NSEqualRects(landing,original);
    dragging=-1;
    [self setNeedsDisplay:YES];
    if (canceled) return;
    if (move) [owner send:@"display.place" value:[NSArray arrayWithObjects:
        [[positions objectAtIndex:hit] objectAtIndex:0],
        [NSNumber numberWithInt:round(NSMinX(landing))], [NSNumber numberWithInt:round(NSMinY(landing))],nil]];
    else if (output!=selected) [owner send:@"display.select" value:[NSNumber numberWithInt:output]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys=[event charactersIgnoringModifiers];
    unichar key=[keys length] ? [keys characterAtIndex:0] : 0;
    if (key=='\t' && !([event modifierFlags] & NSShiftKeyMask)) { [[self window] selectNextKeyView:self]; return; }
    if (key=='\t' || key==NSBackTabCharacter) { [[self window] selectPreviousKeyView:self]; return; }
    NSString *direction=key==NSLeftArrowFunctionKey ? @"left" : key==NSRightArrowFunctionKey ? @"right" :
        key==NSUpArrowFunctionKey ? @"above" : key==NSDownArrowFunctionKey ? @"below" : nil;
    if (editable && direction) { [owner send:@"display.move" value:direction]; return; }
    if (editable && key>='1' && key<='9' && key-'1'<(int)[names count]) {
        [owner send:@"display.select" value:[NSNumber numberWithInt:key-'1']]; return;
    }
    [super keyDown:event];
}
@end

@implementation SettingsPane
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [(SettingsView *)[[self enclosingScrollView] superview] drawPane:self];
}
- (void)mouseDown:(NSEvent *)event {
    [(SettingsView *)[[self enclosingScrollView] superview] clickPane:self
        point:[self convertPoint:[event locationInWindow] fromView:nil]];
}
@end

// Keep the confirmation on the owning Wayland surface even during a modeset.
// The service owns the deadline. The animation only changes presentation.
@interface DisplaySheet : NSView {
    SettingsView *owner;
    NSButton *revert, *keep;
    int seconds;
    CGFloat offset;
    NSTimeInterval start;
    BOOL resolved, keyboard, keepSelected;
}
- (void)present:(SettingsView *)view seconds:(int)value;
- (void)update:(int)value;
@end

@implementation DisplaySheet
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)layoutButtons {
    CGFloat x=floor(NSMidX([self bounds]));
    [revert setFrame:NSMakeRect(x-138,91+offset,116,34)];
    [keep setFrame:NSMakeRect(x-12,91+offset,150,34)];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old { [self layoutButtons]; }
- (void)slide {
    if (![self superview]) return;
    CGFloat t=MAX(0,1-([NSDate timeIntervalSinceReferenceDate]-start)/0.18);
    offset=-148*t*t*t;
    [self layoutButtons];
    if (t>0) [self performSelector:@selector(slide) withObject:nil afterDelay:0.016];
}
- (void)present:(SettingsView *)view seconds:(int)value {
    owner=view; seconds=value;
    NSView *root=[[view window] contentView];
    [self setFrame:[root bounds]];
    [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:self];
    revert=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    keep=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [revert setTitle:@"Revert"]; [revert setKeyEquivalent:@"\r"];
    [keep setTitle:@"Keep Changes"];
    for (NSButton *b in [NSArray arrayWithObjects:revert,keep,nil]) {
        [b setTarget:self]; [b setAction:@selector(resolve:)];
        [self addSubview:b];
    }
    [[self window] makeFirstResponder:self];
    start=[NSDate timeIntervalSinceReferenceDate];
    [self slide];
}
- (void)update:(int)value {
    if (seconds!=value) { seconds=value; [self setNeedsDisplay:YES]; }
}
- (void)resolve:(id)sender {
    if (resolved) return;
    resolved=YES;
    [owner send:sender==keep ? @"display.keep" : @"display.revert" value:nil];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key=[event charactersIgnoringModifiers];
    if ([key isEqual:@"\033"]) [self resolve:revert];
    else if ([key isEqual:@"\t"] || [key isEqual:@"\031"])
    {
        keepSelected=keyboard && !keepSelected; keyboard=YES;
        [self setNeedsDisplay:YES];
    }
    else if ([key isEqual:@" "] || [key isEqual:@"\r"])
        [self resolve:keepSelected ? keep : revert];
}
- (void)scrollWheel:(NSEvent *)event {}
- (void)mouseDown:(NSEvent *)event {}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithCalibratedWhite:0 alpha:0.24] setFill];
    NSRectFillUsingOperation([self bounds],NSCompositeSourceOver);
    CGFloat x=floor(NSMidX([self bounds]))-200;
    NSRect box=NSMakeRect(x,offset-16,400,162);
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow=[[[NSShadow alloc] init] autorelease];
    [shadow setShadowOffset:NSMakeSize(0,-4)]; [shadow setShadowBlurRadius:12]; [shadow set];
    [LMColorSurfaceBg() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:14 yRadius:14] fill];
    [NSGraphicsContext restoreGraphicsState];
    LMPalette p=LMPaletteCurrent();
    if (keyboard) {
        [LMColorAccent() setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:
            NSInsetRect([(keepSelected ? keep : revert) frame],-2,-2) xRadius:9 yRadius:9];
        [ring setLineWidth:2]; [ring stroke];
    }
    drawCategory(3,x+23,offset+20,p.accentText);
    LMLabel(@"Keep these display settings?",x+56,offset+17,335,18,YES,p.ink);
    NSString *line=[NSString stringWithFormat:@"Previous settings return in %d second%@.",seconds,seconds==1 ? @"" : @"s"];
    LMLabel(line,x+56,offset+46,335,13,NO,p.muted);
    LMFill(NSMakeRect(x+24,offset+73,352,4),p.border,2);
    LMFill(NSMakeRect(x+24,offset+73,352*MIN(1,seconds/15.0),4),p.accentFill,2);
}
@end

@interface SettingsWindow : NSWindow
@end
@implementation SettingsWindow
- (void)sendEvent:(NSEvent *)event {
    DisplaySheet *sheet=[(SettingsView *)[(LMViewport *)[self contentView] surface] displaySheet];
    if (sheet && [event type]==NSKeyDown) { [sheet keyDown:event]; return; }
    if ([event type]==NSKeyDown && ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask))) {
        NSString *key=[[event charactersIgnoringModifiers] lowercaseString];
        if ([key isEqual:@"f"]) { [(SettingsView *)[(LMViewport *)[self contentView] surface] search]; return; }
        if ([key isEqual:@"a"] && [[self firstResponder] isKindOfClass:[NSText class]]) {
            [(NSText *)[self firstResponder] selectAll:nil]; return;
        }
    }
    if ([event type]==NSKeyDown && [(SettingsView *)[(LMViewport *)[self contentView] surface] handleSearchKey:event]) return;
    [super sendEvent:event];
}
@end

@implementation SettingsView
- (DisplaySheet *)displaySheet { return sheet; }
- (NSString *)wallpaper { return text(state,@"wallpaper"); }
- (BOOL)isFlipped { return YES; }
- (id)add:(NSView *)view x:(int)x y:(int)top w:(int)width h:(int)height {
    [view setFrame:NSMakeRect(x-218,top,width,height)];
    [[content documentView] addSubview:view];
    return [view autorelease];
}
- (NSScrollView *)pane {
    NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setVerticalLineScroll:32];
    [scroll setDocumentView:[[[SettingsPane alloc] initWithFrame:NSZeroRect] autorelease]];
    [self addSubview:scroll];
    return scroll;
}
- (void)layoutPanes {
    if (!sidebar || !content) return;
    CGFloat h=NSHeight([self bounds]);
    [sidebar setFrame:NSMakeRect(0,65,218,MAX(1,h-65))];
    CGFloat available=MAX(1,NSWidth([self bounds])-218);
    CGFloat width=browsing ? available : MIN(607,available);
    [content setFrame:NSMakeRect(218+floor((available-width)/2),0,width,h)];
    for (NSScrollView *scroll in [NSArray arrayWithObjects:sidebar,content,nil]) {
        CGFloat height=scroll==sidebar ? sidebarHeight : pageHeight;
        NSView *doc=[scroll documentView];
        [doc setFrameSize:NSMakeSize([scroll contentSize].width, MAX(height,NSHeight([scroll bounds])))];
        [scroll tile];
        [doc setFrameSize:NSMakeSize([scroll contentSize].width, NSHeight([doc frame]))];
        [doc setNeedsDisplay:YES];
    }
    if (browsing && collection) {
        CGFloat width=[content contentSize].width;
        NSRect frame=[collection frame];
        frame.size.width=MAX(100,width-NSMinX(frame)-45);
        [collection setFrame:frame];
        if ([galleryScroll superview]) {
            CGFloat top=NSMaxY(frame)+14;
            messageY=h-30;
            NSRect area=NSMakeRect(32,top,width-48,MAX(1,h-top-8-([[self message] length]?26:0)));
            if (!NSEqualRects(area,[galleryScroll frame])) {
                [galleryScroll setFrame:area];
                [grid fit];
            }
            [grid configure:field(state,@"gallery") owner:self];
            [grid setNeedsDisplay:YES];
        }
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutPanes];
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    colors=[words(@"1766D8|4F46E5|0D9488|16A34A|D97706|E11D48|7C3AED|475569") retain];
    galleryScroll=[[GalleryScrollView alloc] initWithFrame:frame];
    [galleryScroll setBorderType:NSNoBorder];
    [galleryScroll setHasVerticalScroller:YES];
    [galleryScroll setDrawsBackground:NO];
    [galleryScroll setAutohidesScrollers:YES];
    [galleryScroll setVerticalLineScroll:42];
    grid=[WallpaperGrid new];
    [galleryScroll setDocumentView:grid];
    arrangement=[DisplayArrangement new];
    actions=[NSMutableArray new]; rows=[NSMutableArray new];
    accountItems=[NSMutableArray new]; draft=[NSMutableDictionary new];
    sidebar=[self pane]; content=[self pane];
    search=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,26,186,31)] autorelease];
    [self addSubview:search];
    [self layoutPanes];
    [search setFont:LMFont(13,NO)];
    [search setDelegate:self];
    [search setToolTip:@"Search settings (Ctrl+F). Use ↑ and ↓ to browse results."];
    pending=[NSMutableData new];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(received:)
        name:NSFileHandleReadCompletionNotification object:[NSFileHandle fileHandleWithStandardInput]];
    [[NSFileHandle fileHandleWithStandardInput] readInBackgroundAndNotify];
    // The service reconciles accounts itself. The page only reloads what it shows.
    [NSTimer scheduledTimerWithTimeInterval:6 target:self selector:@selector(pollAccounts:) userInfo:nil repeats:YES];
    return self;
}
- (void)pollAccounts:(NSTimer *)timer {
    if (page==9 && number(state,@"accounts") && [[self window] isVisible] && ![[self window] isMiniaturized])
        [self send:@"accounts.refresh" value:nil];
}
- (void)search { [[self window] makeFirstResponder:search]; [search selectText:nil]; }
- (int)selectedRow {
    for (int i=0;i<visibleCount;i++) if (visible[i].item->page==page) return i;
    return -1;
}
- (void)revealSelection {
    int i=[self selectedRow];
    if (i>=0) [[sidebar documentView] scrollRectToVisible:NSMakeRect(0,visible[i].top,1,SidebarRowHeight)];
}
- (void)filterForSearchChange:(BOOL)searchChanged {
    visibleCount=0;
    sidebarHeight=2;
    NSString *query=[[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray *terms=[query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    int titleMatch=-1;
    for (int i=0;i<PageCount;i++) {
        const SettingsPage *item=&settingsPages[i];
        if (item->page==9 && !number(state,@"accounts")) continue;
        if (item->page==10 && ![field(state,@"inputs") count]) continue;
        if ([query length] && item->page==10) {
            int match=-1;
            for (int t=0;t<4;t++) {
                if (matchesSearch(terms,item->title,inputTerms[t])) { match=t; break; }
            }
            if (match<0) continue;
            if (searchChanged) tab=match;
        } else if ([query length] && !matchesSearch(terms,item->title,item->keywords)) continue;
        // Prefer a page name over a keyword hit, e.g. "default" over "Restore defaults".
        if (searchChanged && [query length] && titleMatch<0 && matchesSearch(terms,item->title,nil))
            titleMatch=item->page;
        // Search is one compact list, even when matches span several groups.
        BOOL divider=![query length] && visibleCount && visible[visibleCount-1].item->group!=item->group;
        if (divider) sidebarHeight+=SidebarGap;
        visible[visibleCount++]=(SidebarRow){item,sidebarHeight,divider};
        sidebarHeight+=SidebarRowHeight;
    }
    sidebarHeight+=2;
    if (titleMatch>=0) page=titleMatch;
    else if (visibleCount && [self selectedRow]<0) page=visible[0].item->page;
    [self render];
    if (searchChanged) [self revealSelection];
}
- (void)clearSearch:(id)sender {
    [[self window] makeFirstResponder:nil];
    [search setStringValue:@""];
    [self filterForSearchChange:YES];
    [self search];
}
- (BOOL)handleSearchKey:(NSEvent *)event {
    if (![search currentEditor] || [search currentEditor]!=[[self window] firstResponder]) return NO;
    NSString *keys=[event charactersIgnoringModifiers];
    if (![keys length]) return NO;
    unichar key=[keys characterAtIndex:0];
    if (key==27) { [self clearSearch:nil]; return YES; }
    if (key!=NSUpArrowFunctionKey && key!=NSDownArrowFunctionKey) return NO;
    int index=[self selectedRow];
    if (index<0) return YES;
    index+=key==NSUpArrowFunctionKey ? -1 : 1;
    if (index>=0 && index<visibleCount) {
        browsing=NO; page=visible[index].item->page; [self render];
    }
    return YES;
}
- (NSArray *)formKeys { return words(@"email|username|host|port|smtp_host|smtp_port|password"); }
- (void)controlTextDidChange:(NSNotification *)note {
    NSTextField *edited=[note object];
    if ([edited isKindOfClass:[NSTextField class]] && [edited tag]>=1000 && [edited tag]<1007) {
        [draft setObject:[edited stringValue] forKey:[[self formKeys] objectAtIndex:[edited tag]-1000]];
        return;
    }
    if ([note object]==search) [self filterForSearchChange:YES];
}
- (void)received:(NSNotification *)note {
    NSData *data=[[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    if (![data length]) { [NSApp terminate:nil]; return; }
    [pending appendData:data];
    [[note object] readInBackgroundAndNotify];
    if (!waitingForMenu) [self applyUpdates];
}
- (void)applyUpdates {
    // Don't replace the choice's target or action while its menu is open.
    // Keep draining the socket while the menu owns the keyboard.
    if ([[[self window] firstResponder] isKindOfClass:[LMChoiceMenu class]]) {
        waitingForMenu=YES;
        [self performSelector:@selector(applyUpdates) withObject:nil afterDelay:0.1];
        return;
    }
    waitingForMenu=NO;
    while ([pending length]) {
        const char *p=[pending bytes], *end=memchr(p,'\n',[pending length]);
        if (!end) break;
        NSUInteger n=end-p;
        NSDictionary *next=[NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(0,n)] options:0 error:NULL];
        [pending replaceBytesInRange:NSMakeRange(0,n+1) withBytes:NULL length:0];
        if (![next isKindOfClass:[NSDictionary class]]) continue;
        if (field(next,@"previews")) { [grid receive:field(next,@"previews")]; continue; }
        int seconds=number(field(next,@"screens"),@"seconds");
        if (seconds) {
            if (!sheet) {
                sheet=[[[DisplaySheet alloc] initWithFrame:NSZeroRect] autorelease];
                [sheet present:self seconds:seconds];
            } else [sheet update:seconds];
            continue;
        }
        if (sheet) {
            [[self window] makeFirstResponder:nil];
            [sheet removeFromSuperview]; sheet=nil;
        }
        BOOL select=field(next,@"page")!=nil;
        if (select) { browsing=NO; page=number(next,@"page"); [search setStringValue:@""]; }
        NSDictionary *oldProfile=field(state,@"profile"), *newProfile=field(next,@"profile");
        BOOL unchanged=!select && ((page==11 && [oldProfile isEqual:newProfile]) ||
            (page==9 && number(state,@"accounts")==number(next,@"accounts") &&
             [field(state,@"online") isEqual:field(next,@"online")]));
        // A photo change or saving one field must not discard the other draft.
        NSString *draftName=nil, *draftEmail=nil;
        if (!unchanged && page==11 && lastPage==11 && profileName) {
            if ([text(oldProfile,@"name") isEqual:text(newProfile,@"name")])
                draftName=[[[profileName stringValue] copy] autorelease];
            if ([text(oldProfile,@"email") isEqual:text(newProfile,@"email")])
                draftEmail=[[[profileEmail stringValue] copy] autorelease];
        }
        [state release]; state=[next retain];
        // A new account closes the form. A failed attempt leaves it open for another try.
        int added=number(field(state,@"online"),@"added");
        if (added!=lastAdded) { lastAdded=added; adding=NO; [draft removeAllObjects]; [formError release]; formError=nil; }
        if (unchanged) continue;
        [self filterForSearchChange:select];
        if (draftName) [profileName setStringValue:draftName];
        if (draftEmail) [profileEmail setStringValue:draftEmail];
        if (select) [[self window] makeKeyAndOrderFront:nil];
    }
}
- (void)send:(NSString *)key value:(id)value {
    NSMutableData *data=[NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:
        [NSArray arrayWithObjects:key,value ?: @"",nil] options:0 error:NULL]];
    [data appendBytes:"\n" length:1];
    NSUInteger offset=0;
    while (offset<[data length]) {
        ssize_t n=send(0,(const char *)[data bytes]+offset,[data length]-offset,MSG_NOSIGNAL);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) { [NSApp terminate:nil]; return; }
        offset+=n;
    }
}
- (void)action:(NSControl *)sender {
    NSString *key=[actions objectAtIndex:[sender tag]];
    if ([key hasPrefix:@"accounts."]) { [self accountAction:key sender:sender]; return; }
    if ([key isEqual:@"browse"] || [key isEqual:@"back"]) {
        browsing=[key isEqual:@"browse"];
        if (browsing) [self send:@"gallery.open" value:@""];
        [self render];
        return;
    }
    if ([key isEqual:@"user.name"] || [key isEqual:@"user.email"]) {
        NSTextField *editor=[key isEqual:@"user.name"] ? profileName : profileEmail;
        [self send:key value:[editor stringValue]];
        return;
    }
    if ([key hasPrefix:@"display.move."]) {
        // Keep keyboard focus nearby when the next state rebuilds the buttons.
        [[self window] makeFirstResponder:arrangement];
        [self send:@"display.move" value:[key pathExtension]];
        return;
    }
    BOOL photo=[key isEqual:@"user.photo"];
    if (photo || [key isEqual:@"addFiles"] || [key isEqual:@"addFolder"]) {
        BOOL folder=[key isEqual:@"addFolder"];
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        [panel setTitle:photo ? @"Choose Profile Picture" : folder ? @"Add a Background Folder" : @"Add Backgrounds"];
        [panel setCanChooseDirectories:folder];
        [panel setCanChooseFiles:!folder];
        [panel setAllowsMultipleSelection:!folder && !photo];
        NSString *pictures=[NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"];
        [panel setDirectory:[[NSFileManager defaultManager] fileExistsAtPath:pictures] ? pictures : NSHomeDirectory()];
        [panel setNameFieldStringValue:@""];
        // GNUstep's setPrompt: changes the filename label.
        [panel setNameFieldLabel:@"Name:"];
        [(NSButton *)[[panel contentView] viewWithTag:NSFileHandlingPanelOKButton]
            setTitle:photo ? @"Choose" : folder ? @"Add Folder" : @"Add"];
        [panel setAllowedFileTypes:photo ? words(@"jpg|jpeg|png") : folder ? nil : words(@"jpg|jpeg|png|webp|bmp|tiff|tif|svg|jxl|avif")];
        if ([panel runModal]==NSOKButton && [[panel filenames] count])
            [self send:photo ? key : @"gallery.add" value:photo ? [[panel filenames] firstObject] : [panel filenames]];
        return;
    }
    if ([key hasPrefix:@"tab"]) { tab=[[key substringFromIndex:3] intValue]; [self render]; return; }
    id value=@"";
    if ([key isEqual:@"join"]) {
        if ([networks indexOfSelectedItem]<0) return;
        value=[NSArray arrayWithObjects:[NSNumber numberWithInteger:[networks indexOfSelectedItem]],
            [password stringValue],nil];
        [password setStringValue:@""];
    } else if ([key isEqual:@"connect"] || [key isEqual:@"forget"]) {
        if ([saved indexOfSelectedItem]<0) return;
        if ([key isEqual:@"forget"] && NSRunAlertPanel(@"Forget network?",@"Remove the saved connection %@?",
            @"Cancel",@"Forget",nil,[saved titleOfSelectedItem])!=NSAlertAlternateReturn) return;
        value=[NSNumber numberWithInteger:[saved indexOfSelectedItem]];
    } else if ([key isEqual:@"suspend"]) {
        if (NSRunAlertPanel(@"Suspend this computer?",@"Save your work before suspending.",
            @"Cancel",@"Suspend",nil)!=NSAlertAlternateReturn) return;
    } else if ([key isEqual:@"accent"]) value=[custom stringValue];
    else if ([key isEqual:@"schedule"]) value=[NSArray arrayWithObjects:[light stringValue],[dark stringValue],nil];
    else if ([sender isKindOfClass:[NSPopUpButton class]]) {
        NSInteger i=[(NSPopUpButton *)sender indexOfSelectedItem];
        if (i<0) return;
        if (page==8) {
            NSDictionary *entry=field(field(state,@"defaults"),key);
            if (i>=(NSInteger)[field(entry,@"names") count]) return;
        }
        if ([key hasSuffix:@".device"]) {
            NSDictionary *group=field(state,[[key componentsSeparatedByString:@"."] objectAtIndex:0]);
            value=field([field(group,@"devices") objectAtIndex:i],@"id");
        } else value=[NSNumber numberWithInteger:i];
    } else if ([sender isKindOfClass:[NSSlider class]]) value=[NSNumber numberWithInt:[sender intValue]];
    else if ([sender isKindOfClass:[NSButton class]]) value=[NSNumber numberWithInteger:[(NSButton *)sender state]];
    [self send:key value:value];
}
- (void)bind:(NSControl *)control key:(NSString *)key {
    if (!key) return;
    [control setTag:[actions count]]; [actions addObject:key];
    [control setTarget:self]; [control setAction:@selector(action:)];
}
- (void)row:(NSString *)name detail:(NSString *)detail {
    [rows addObject:[NSArray arrayWithObjects:name,detail ?: @"",[NSNumber numberWithInt:y],nil]];
    y+=page==3 ? 45 : (page==10 ? 46 : 48);
}
- (NSButton *)button:(NSString *)name key:(NSString *)key x:(int)x w:(int)width {
    NSButton *b=[self add:[NSButton new] x:x y:y+4 w:width h:34];
    [b setTitle:name]; [self bind:b key:key]; return b;
}
- (void)check:(NSString *)name key:(NSString *)key on:(BOOL)on {
    NSButton *b=[self button:name key:key x:266 w:500];
    [b setButtonType:NSSwitchButton]; [b setState:on ? NSOnState : NSOffState];
    [self row:@"" detail:nil];
}
- (NSPopUpButton *)choice:(NSString *)name key:(NSString *)key items:(NSArray *)items index:(int)index {
    NSPopUpButton *b=[self add:[LMChoice new] x:455 y:y+5 w:324 h:32];
    for (NSString *item in items) {
        NSString *title=item;
        int i=2;
        while ([b indexOfItemWithTitle:title]>=0) title=[NSString stringWithFormat:@"%@ (%d)",item,i++];
        [b addItemWithTitle:title];
    }
    [b selectItemAtIndex:index]; [b setEnabled:[items count]>0];
    [self bind:b key:key]; [self row:name detail:nil]; return b;
}
- (void)slider:(NSString *)name key:(NSString *)key min:(int)min max:(int)max value:(int)value {
    NSSlider *s=[self add:[NSSlider new] x:454 y:y+6 w:260 h:30];
    [s setMinValue:min]; [s setMaxValue:max]; [s setIntValue:value]; [s setContinuous:NO];
    [self bind:s key:key]; [self row:name detail:max==100 ? pct(value) : [NSString stringWithFormat:max==28 ? @"%d pt" : max==60 ? @"%d/s" : max==1200 ? @"%d ms" : @"%d px",value]];
}
- (NSTextField *)input:(NSString *)value x:(int)x width:(int)w {
    NSTextField *t=[self add:[NSTextField new] x:x y:y+6 w:w h:30];
    [t setStringValue:value]; return t;
}
- (void)users {
    NSDictionary *p=field(state,@"profile");
    BOOL enabled=!number(p,@"busy");
    if (![text(p,@"login") length]) {
        if ([p count]) [[self button:@"Reload profile" key:@"user.read" x:250 w:165] setEnabled:enabled];
        return;
    }
    y+=100;
    [[self button:@"Choose Picture…" key:@"user.photo" x:371 w:172] setEnabled:enabled];
    [[self button:@"Remove" key:@"user.remove" x:551 w:120] setEnabled:enabled && number(p,@"removable")];
    y+=56;
    [self row:number(p,@"admin") ? @"Administrator" : @"Standard user" detail:text(p,@"login")];
    profileName=[self input:text(p,@"name") x:384 width:304];
    [[self button:@"Save" key:@"user.name" x:697 w:83] setEnabled:enabled];
    [self row:@"Full name" detail:nil];
    profileEmail=[self input:text(p,@"email") x:384 width:304];
    [[self button:@"Save" key:@"user.email" x:697 w:83] setEnabled:enabled];
    [self row:@"Email" detail:nil];
    [[self button:@"Change in Terminal…" key:@"user.password" x:555 w:225] setEnabled:enabled];
    [self row:@"Password" detail:nil];
}
- (void)drawProfile {
    NSDictionary *p=field(state,@"profile");
    NSString *login=text(p,@"login");
    if (![login length]) return;
    NSRect rect=NSMakeRect(477,94,88,88);
    LMFill(rect,0xdceafd,44);
    NSData *data=[[[NSData alloc] initWithBase64EncodedString:text(p,@"photo") options:0] autorelease];
    NSImage *image=[data length] ? [[[NSImage alloc] initWithData:data] autorelease] : nil;
    if (image) {
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithOvalInRect:rect] addClip];
        [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else {
        NSString *initial=[[login substringWithRange:[login rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString];
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(34,YES),NSFontAttributeName,LMColor(0x175da4),NSForegroundColorAttributeName,nil];
        NSSize size=[initial sizeWithAttributes:attrs];
        [initial drawAtPoint:NSMakePoint(521-floor(size.width/2),138-floor(size.height/2)) withAttributes:attrs];
    }
}
- (void)inputDevices {
    NSDictionary *d=field(state,@"inputs");
    NSArray *tabs=words(@"Keyboard|Mouse|Touchpad|Pointing Stick");
    for (int i=0;i<4;i++) {
        NSButton *b=[self button:[tabs objectAtIndex:i] key:[NSString stringWithFormat:@"tab%d",i] x:250+i*136 w:134];
        [b setEnabled:i!=tab];
    }
    y+=40;
    if (!tab) {
        [self choice:@"Primary layout" key:@"input.layout" items:field(d,@"layoutNames") index:number(d,@"layout")];
        [self choice:@"Second layout" key:@"input.second" items:field(d,@"secondNames") index:number(d,@"second")];
        [self choice:@"Compose key" key:@"input.compose" items:field(d,@"composeNames") index:number(d,@"compose")];
        [self slider:@"Repeat rate" key:@"input.repeatRate" min:1 max:60 value:number(d,@"repeatRate")];
        [self slider:@"Repeat delay" key:@"input.repeatDelay" min:200 max:1200 value:number(d,@"repeatDelay")];
        [self row:@"Switch layouts" detail:@"Super + Space after signing in again"];
        [self input:@"" x:455 width:324];
        [self row:@"Try typing here" detail:nil];
        return;
    }
    NSString *prefix=[words(@"|mouse.|pad.|stick.") objectAtIndex:tab];
    NSString *speed=[prefix stringByAppendingString:@"speed"];
    NSString *accel=[prefix stringByAppendingString:@"accelProfile"];
    [self slider:@"Pointer speed" key:[@"input." stringByAppendingString:speed] min:0 max:100 value:number(d,speed)];
    if (tab!=2)
        [self check:@"Pointer acceleration" key:[@"input." stringByAppendingString:accel] on:number(d,accel)];
    if (tab==3) {
        [self row:@"TrackPoint" detail:@"Applies to Linux pointing-stick devices"];
        return;
    }
    NSString *left=[prefix stringByAppendingString:@"leftHanded"];
    NSString *scroll=[prefix stringByAppendingString:@"naturalScroll"];
    [self choice:@"Primary button" key:[@"input." stringByAppendingString:left] items:words(@"Left|Right") index:number(d,left)];
    [self choice:@"Scroll direction" key:[@"input." stringByAppendingString:scroll] items:words(@"Traditional|Natural") index:number(d,scroll)];
    if (tab==2) {
        [self choice:@"Scroll method" key:@"input.pad.scrollMethod" items:words(@"Two fingers|Edge") index:number(d,@"pad.scrollMethod")];
        [self choice:@"Secondary click" key:@"input.pad.clickMethod" items:words(@"Two fingers|Corner") index:number(d,@"pad.clickMethod")];
        [self check:@"Tap to click" key:@"input.pad.tap" on:number(d,@"pad.tap")];
        [self check:@"Disable while typing" key:@"input.pad.disableWhileTyping" on:number(d,@"pad.disableWhileTyping")];
        [self check:@"Disable when a mouse is connected" key:@"input.pad.sendEventsMode" on:number(d,@"pad.sendEventsMode")];
    }
}
- (void)network {
    [self row:@"Connection" detail:[text(state,@"connection") length] ? text(state,@"connection") :
        ([text(state,@"device") length] ? text(state,@"device") : @"Offline")];
    [self row:@"IPv4 address" detail:[text(state,@"ip") length] ? text(state,@"ip") : @"—"];
    [self row:@"Gateway" detail:[text(state,@"gateway") length] ? text(state,@"gateway") : @"—"];
    [self row:@"Internet" detail:text(state,@"internet")];
    if (!number(state,@"manager")) return;
    if (field(state,@"wireless")) [self check:@"Enable Wi-Fi" key:@"wireless" on:number(state,@"wireless")];
    [self button:@"Scan for Wi-Fi" key:@"scan" x:250 w:164];
    [self button:@"Saved networks" key:@"saved" x:422 w:160];
    [self button:@"Manage connections…" key:@"editor" x:590 w:200]; y+=page==10 ? 46 : 48;
    if ([field(state,@"networks") count]) {
        networks=[self choice:@"Nearby networks" key:nil items:field(state,@"networks") index:0];
        password=[self add:[NSSecureTextField new] x:265 y:y+6 w:365 h:30];
        [[password cell] setPlaceholderString:@"Password for secured networks"];
        [self button:@"Join" key:@"join" x:642 w:138]; y+=page==10 ? 46 : 48;
    } else if ([field(state,@"saved") count]) {
        saved=[self choice:@"Saved networks" key:nil items:field(state,@"saved") index:0];
        [self button:@"Connect" key:@"connect" x:456 w:152];
        [self button:@"Forget…" key:@"forget" x:620 w:157]; y+=page==10 ? 46 : 48;
    }
}
- (void)audio:(NSString *)kind {
    BOOL input=[kind isEqual:@"source"];
    NSDictionary *group=field(state,kind), *current=field(group,@"selected");
    NSMutableArray *names=[NSMutableArray array];
    int index=-1;
    for (NSDictionary *device in field(group,@"devices")) {
        if ([field(device,@"id") isEqual:field(current,@"id")]) index=[names count];
        [names addObject:text(device,@"label")];
    }
    NSString *title=input ? @"Input device" : @"Output device";
    if (![names count]) {
        [self row:title detail:input ? @"No microphone available" : @"No output available"];
        return;
    }
    [self choice:title key:[kind stringByAppendingString:@".device"] items:names index:index];
    if (!current) { [self row:@"Default device" detail:@"Select a device above"]; return; }
    [self slider:input ? @"Input level" : @"Volume" key:[kind stringByAppendingString:@".volume"]
        min:0 max:100 value:number(current,@"volume")];
    [self check:input ? @"Mute microphone" : @"Mute sound" key:[kind stringByAppendingString:@".mute"]
        on:number(current,@"mute")];
}
- (void)webcam {
    NSDictionary *group=field(state,@"webcam"), *current=field(group,@"selected");
    NSMutableArray *names=[NSMutableArray array];
    int index=-1;
    for (NSDictionary *device in field(group,@"devices")) {
        if ([field(device,@"id") isEqual:field(current,@"id")]) index=[names count];
        [names addObject:text(device,@"label")];
    }
    if (![names count]) {
        [self row:@"Webcam" detail:@"No webcam detected"];
        return;
    }
    [self choice:@"Webcam" key:@"webcam.device" items:names index:index];
}
- (void)displays {
    NSDictionary *d=field(state,@"screens");
    if (!field(d,@"names")) { [self row:@"Displays" detail:@"No outputs available"]; return; }
    BOOL several=[field(d,@"names") count]>1;
    y=13;
    if (several) [self button:@"Identify" key:@"display.identify" x:435 w:90];
    [[self button:@"Reset" key:@"display.reset" x:535 w:88] setEnabled:number(d,@"dirty")];
    [[self button:@"Apply Changes" key:@"display.apply" x:633 w:159] setEnabled:number(d,@"dirty")];
    y=80;
    if ([field(d,@"positions") count]>1) {
        [arrangement configure:d owner:self];
        [arrangement setFrame:NSMakeRect(250-218,y,542,138)];
        [[content documentView] addSubview:arrangement];
        y+=144;
        NSView *previous=arrangement;
        for (int i=0;i<4;i++) {
            NSString *side=[words(@"left|right|above|below") objectAtIndex:i];
            NSButton *b=[self button:[side capitalizedString] key:[@"display.move." stringByAppendingString:side]
                x:455+82*i w:78];
            [b setEnabled:number(d,@"enabled") && !number(d,@"seconds")];
            [b setToolTip:[NSString stringWithFormat:i<2 ? @"Move the selected display to the %@ of the others" :
                @"Move the selected display %@ the others",side]];
            [previous setNextKeyView:b]; previous=b;
        }
        [self row:@"Move selected display" detail:nil];
    }
    NSMutableArray *monitors=[NSMutableArray array];
    for (NSString *name in field(d,@"names"))
        [monitors addObject:several ? [NSString stringWithFormat:@"%d · %@",(int)[monitors count]+1,name] : name];
    [self choice:@"Monitor" key:@"display.select" items:monitors index:number(d,@"selected")];
    [self check:@"Enable display" key:@"display.enable" on:number(d,@"enabled")];
    if (number(d,@"enabled")) {
        [self choice:@"Resolution and rate" key:@"display.mode" items:field(d,@"modes") index:number(d,@"mode")];
        NSArray *scales=field(d,@"scale_labels");
        if (!scales) {
            NSMutableArray *fallback=[NSMutableArray array];
            for (NSNumber *v in field(d,@"scales")) [fallback addObject:pct(round([v doubleValue]*100))];
            scales=fallback;
        }
        [self choice:@"Scale" key:@"display.scale" items:scales index:number(d,@"scale")];
        [self choice:@"Orientation" key:@"display.transform" items:field(d,@"transforms") index:number(d,@"transform")];
    }
}
- (void)backgrounds {
    NSDictionary *gallery=field(state,@"gallery");
    [self button:@"‹ Desktop & Dock" key:@"back" x:250 w:158];
    [self button:@"Add Files…" key:@"addFiles" x:416 w:117];
    [self button:@"Add Folder…" key:@"addFolder" x:541 w:127];
    [self button:@"Refresh" key:@"gallery.refresh" x:676 w:116];
    y+=48;
    if (![gallery count]) { [self row:@"Loading backgrounds…" detail:nil]; return; }
    int index=number(gallery,@"index");
    if (index>=3) {
        NSButton *remove=[self button:@"Remove source" key:@"gallery.remove" x:260 w:162];
        [remove setToolTip:@"Remove from the gallery. Original files stay on disk."];
    }
    collection=[self choice:index>=3 ? @"" : @"Collection" key:@"gallery.filter" items:field(gallery,@"sources") index:index];
    if (number(gallery,@"total")) [[content documentView] addSubview:galleryScroll];
    else [self row:@"No backgrounds" detail:@"Try another collection or add images."];
}
// Online Accounts. The shell owns every credential and service call. This page
// draws the list it publishes and sends small requests back over the private socket.
// The form's fields persist across page rebuilds. Replacing a field while it is
// being edited ends the edit, and GNUstep then stops delivering the socket's
// read notifications to this window.
- (NSTextField *)formField:(int)i placeholder:(NSString *)placeholder x:(int)x width:(int)w secure:(BOOL)secure {
    if (!formFields) formFields=[NSMutableArray new];
    while ((int)[formFields count]<=i) {
        NSTextField *created=(int)[formFields count]==6 ? [NSSecureTextField new] : [NSTextField new];
        [created setTag:1000+(int)[formFields count]]; [created setDelegate:self];
        // Return in the last field adds the account.
        if ([created tag]==1006) { [created setTarget:self]; [created setAction:@selector(submitAccount)]; }
        [formFields addObject:created]; [created release];
    }
    NSTextField *t=[formFields objectAtIndex:i];
    NSString *value=[draft objectForKey:[[self formKeys] objectAtIndex:i]] ?: @"";
    if (![[t stringValue] isEqual:value]) [t setStringValue:value];
    [[t cell] setPlaceholderString:placeholder];
    [t setFrame:NSMakeRect(x-218,y+6,w,30)];
    if (![t superview]) [[content documentView] addSubview:t];
    return t;
}
- (void)mailForm {
    BOOL busy=number(field(state,@"online"),@"busy");
    NSString *portHint=formProtocol ? @"995" : @"993";
    [self formField:0 placeholder:@"name@example.com" x:455 width:324 secure:NO];
    [self row:@"Email address" detail:nil];
    [self formField:1 placeholder:@"Same as email address" x:455 width:324 secure:NO];
    [self row:@"User name" detail:nil];
    [self choice:@"Protocol" key:@"accounts.protocol" items:words(@"IMAP|POP") index:formProtocol];
    [self formField:2 placeholder:formProtocol ? @"pop.example.com" : @"imap.example.com" x:455 width:226 secure:NO];
    [self formField:3 placeholder:portHint x:689 width:90 secure:NO];
    [self row:@"Incoming server" detail:nil];
    [self formField:4 placeholder:@"smtp.example.com" x:455 width:226 secure:NO];
    [self formField:5 placeholder:@"587" x:689 width:90 secure:NO];
    [self row:@"Outgoing server" detail:nil];
    [self formField:6 placeholder:@"Account password" x:455 width:324 secure:YES];
    [self row:@"Password" detail:nil];
    // Tab walks the fields in reading order and wraps around.
    NSView *first=nil, *previous=nil;
    for (int i=0;i<7;i++) {
        NSView *next=[[content documentView] viewWithTag:1000+i];
        if (!first) first=next;
        [previous setNextKeyView:next]; previous=next;
    }
    [previous setNextKeyView:first];
    [self button:@"Cancel" key:@"accounts.cancel" x:520 w:120];
    [[self button:busy ? @"Adding…" : @"Add Account" key:@"accounts.submit" x:648 w:144] setEnabled:!busy];
    y+=48;
    [accountItems addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"text",@"kind",[NSNumber numberWithInt:y],@"y",
        @"The password goes straight to the account service. Settings doesn't keep it.",@"text",nil]];
    y+=34;
}
- (void)onlineAccounts {
    NSDictionary *online=field(state,@"online");
    NSArray *list=field(online,@"accounts");
    BOOL busy=number(online,@"busy"), consent=number(online,@"consent");
    NSString *error=[formError length] ? formError : text(online,@"error");
    if ([error length]) {
        // One line of 12-point text fits 500 points. Longer messages wrap to a second line.
        CGFloat width=[error sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,NO) forKey:NSFontAttributeName]].width;
        int height=width>490 ? 56 : 40;
        [accountItems addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"error",@"kind",[NSNumber numberWithInt:y],@"y",
            [NSNumber numberWithInt:height],@"h",error,@"text",nil]];
        y+=height+8;
    }
    if (adding) [self mailForm];
    if (!number(online,@"loaded")) [self row:@"Accounts" detail:@"Loading…"];
    else if (![list count] && !adding) [self row:@"No accounts" detail:@"Add one below"];
    NSArray *services=words(@"mail|calendar|contacts|files"), *names=words(@"Mail|Calendar|Contacts|Drive");
    for (int i=0;i<(int)[list count];i++) {
        NSDictionary *account=[list objectAtIndex:i];
        NSArray *enabled=field(account,@"enabled"), *available=field(account,@"available");
        [accountItems addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"card",@"kind",[NSNumber numberWithInt:y],@"y",
            [NSNumber numberWithInt:i],@"index",nil]];
        NSButton *remove=[self add:[NSButton new] x:664 y:y+10 w:116 h:30];
        [remove setTitle:@"Disconnect…"]; [remove setEnabled:!busy];
        [remove setToolTip:@"Stop using this account in LumenStep. The account itself is not deleted."];
        [self bind:remove key:[NSString stringWithFormat:@"accounts.remove.%d",i]];
        for (int j=0;j<4;j++) {
            NSString *service=[services objectAtIndex:j];
            NSButton *b=[self add:[NSButton new] x:266+j*128 y:y+58 w:122 h:30];
            [b setButtonType:NSSwitchButton]; [b setTitle:[names objectAtIndex:j]];
            BOOL offered=[available containsObject:service];
            [b setState:offered && [enabled containsObject:service] ? NSOnState : NSOffState];
            [b setEnabled:offered && !busy];
            if (offered && [service isEqual:@"files"])
                [b setToolTip:@"Connect Google Drive to Files using rclone. Sign in separately in your browser."];
            if (!offered) [b setToolTip:@"This account doesn't offer this service."];
            [self bind:b key:[NSString stringWithFormat:@"accounts.toggle.%d.%@",i,service]];
        }
        y+=108;
    }
    if (adding) return;
    y+=8;
    [accountItems addObject:[NSDictionary dictionaryWithObjectsAndKeys:@"heading",@"kind",[NSNumber numberWithInt:y],@"y",
        @"Add an account",@"text",consent ? @"Finish in the sign-in window. This page updates when you're done." :
        @"Google and CalDAV or CardDAV accounts open a secure sign-in window in your browser.",@"detail",nil]];
    y+=48;
    [[self button:@"Add Google, CalDAV or CardDAV…" key:@"accounts.consent" x:250 w:300] setEnabled:!consent && !busy];
    [[self button:@"Add Mail Account…" key:@"accounts.mail" x:558 w:234] setEnabled:!busy];
    y+=48;
}
- (void)submitAccount {
    NSString *email=[[draft objectForKey:@"email"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([email rangeOfString:@"@"].location==NSNotFound || ![[draft objectForKey:@"host"] length] ||
        ![[draft objectForKey:@"smtp_host"] length] || ![[draft objectForKey:@"password"] length]) {
        [formError release]; formError=[@"Enter your email address, both server names and your password." retain];
        [self render];
        return;
    }
    [formError release]; formError=nil;
    NSMutableDictionary *form=[NSMutableDictionary dictionaryWithDictionary:draft];
    [form setObject:formProtocol ? @"pop" : @"imap" forKey:@"protocol"];
    [self send:@"accounts.add" value:form];
    // Don't keep the password after handing it over.
    [draft removeObjectForKey:@"password"];
    [form removeAllObjects];
    [self render];
}
- (void)accountAction:(NSString *)key sender:(NSControl *)sender {
    NSArray *list=field(field(state,@"online"),@"accounts");
    NSArray *parts=[key componentsSeparatedByString:@"."];
    NSString *op=[parts count]>1 ? [parts objectAtIndex:1] : @"";
    NSDictionary *account=nil;
    int index=[parts count]>2 ? [[parts objectAtIndex:2] intValue] : -1;
    if (index>=0 && index<(int)[list count]) account=[list objectAtIndex:index];
    if ([op isEqual:@"toggle"] && account && [parts count]>3) {
        [self send:@"accounts.toggle" value:[NSArray arrayWithObjects:field(account,@"id"),[parts objectAtIndex:3],
            [NSNumber numberWithBool:[(NSButton *)sender state]==NSOnState],nil]];
    } else if ([op isEqual:@"remove"] && account) {
        if (NSRunAlertPanel(@"Disconnect this account?",
            @"%@ will no longer appear in LumenStep apps. The account and its data stay with the provider and in other apps.",
            @"Cancel",@"Disconnect",nil,text(account,@"email"))!=NSAlertAlternateReturn) return;
        [self send:@"accounts.remove" value:field(account,@"id")];
    } else if ([op isEqual:@"consent"]) [self send:@"accounts.consent" value:nil];
    else if ([op isEqual:@"mail"]) {
        adding=YES; [formError release]; formError=nil;
        [self render];
        [[content documentView] scrollPoint:NSZeroPoint];
    } else if ([op isEqual:@"cancel"]) {
        adding=NO; [draft removeAllObjects]; [formError release]; formError=nil;
        [self render];
    } else if ([op isEqual:@"protocol"]) {
        formProtocol=(int)[(NSPopUpButton *)sender indexOfSelectedItem];
        [self render];
    } else if ([op isEqual:@"submit"]) [self submitAccount];
}
- (void)drawAccounts:(LMPalette)palette {
    NSArray *list=field(field(state,@"online"),@"accounts");
    for (NSDictionary *item in accountItems) {
        NSString *kind=text(item,@"kind");
        int top=number(item,@"y");
        if ([kind isEqual:@"error"]) {
            NSRect box=NSMakeRect(250,top,542,number(item,@"h"));
            [LMRawColor(LMMixHex(palette.controlBg,palette.warning,0.16)) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:box xRadius:8 yRadius:8] fill];
            [text(item,@"text") drawInRect:NSMakeRect(266,top+10,510,number(item,@"h")-14) withAttributes:[NSDictionary
                dictionaryWithObjectsAndKeys:LMFont(12,NO),NSFontAttributeName,LMColorInk(),NSForegroundColorAttributeName,nil]];
        } else if ([kind isEqual:@"heading"]) {
            LMLabel(text(item,@"text"),252,top,520,13,YES,palette.ink);
            LMLabel(text(item,@"detail"),252,top+22,540,12,NO,palette.muted);
        } else if ([kind isEqual:@"text"]) {
            LMLabel(text(item,@"text"),252,top,540,12,NO,palette.muted);
        } else if ([kind isEqual:@"card"]) {
            int index=number(item,@"index");
            if (index>=(int)[list count]) continue;
            NSDictionary *account=[list objectAtIndex:index];
            NSString *provider=text(account,@"provider"), *status=text(account,@"status");
            BOOL attention=number(account,@"attention");
            LMFill(NSMakeRect(250,top,542,100),0xffffff,8);
            // Brand colors stay fixed so a provider is recognizable in both appearances.
            unsigned int tint=[provider isEqual:@"Google"] ? 0x1766D8 : [provider isEqual:@"IMAP"] ? 0x0D9488 :
                [provider isEqual:@"POP"] ? 0xB45309 : 0x7C3AED;
            NSRect badge=NSMakeRect(266,top+11,30,30);
            [LMRawColor(tint) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
            NSString *letter=[provider length] ? [[provider substringToIndex:1] uppercaseString] : @"?";
            NSDictionary *white=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(14,YES),NSFontAttributeName,
                [NSColor whiteColor],NSForegroundColorAttributeName,nil];
            NSSize size=[letter sizeWithAttributes:white];
            [letter drawAtPoint:NSMakePoint(NSMidX(badge)-floor(size.width/2),NSMidY(badge)-floor(size.height/2)) withAttributes:white];
            LMLabel(text(account,@"email"),308,top+10,346,13,YES,palette.ink);
            NSString *line=[status length] ? [NSString stringWithFormat:@"%@  ·  %@",provider,status] : provider;
            CGFloat left=308;
            if (attention) {
                [LMRawColor(palette.warning) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(308,top+31,8,8)] fill];
                left=322;
            }
            LMLabel(line,left,top+27,664-left,12,NO,attention ? palette.warning : palette.muted);
            LMLine(266,top+50,776,top+50,0xe2e8f2,1);
        }
    }
}
- (void)render {
    if (!state) return;
    // A choice menu lives above both scroll views. Drop its responder and
    // any focused editor before replacing the controls and action table.
    NSResponder *focus=[[self window] firstResponder];
    BOOL arranging=focus==arrangement;
    // The add-account form keeps its fields, and the caret, through a refresh.
    BOOL keepForm=page==9 && adding;
    BOOL editingForm=keepForm && [focus isKindOfClass:[NSText class]] && [formFields containsObject:[(NSText *)focus delegate]];
    if ([focus isKindOfClass:[LMChoiceMenu class]] ||
        (!editingForm && [focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:[content documentView]]))
        [[self window] makeFirstResponder:nil];
    for (NSView *overlay in [[[[[self window] contentView] subviews] copy] autorelease])
        if ([overlay isKindOfClass:[LMChoiceMenu class]]) [overlay removeFromSuperview];
    NSArray *old=[[[content documentView] subviews] copy];
    for (NSView *v in old) if (!keepForm || ![formFields containsObject:v]) [v removeFromSuperview];
    // Don't keep a typed password in a hidden field or in the draft.
    if (!keepForm) {
        for (NSTextField *f in formFields) if ([[f stringValue] length]) [f setStringValue:@""];
        [draft removeObjectForKey:@"password"];
    }
    profileName=profileEmail=nil;
    collection=nil; [old release]; [rows removeAllObjects]; [actions removeAllObjects]; [accountItems removeAllObjects];
    if (page!=7 || !visibleCount) browsing=NO;
    y=91; [self setNeedsDisplay:YES];
    if (getenv("LUMEN_SESSION_TEST")) {
        NSString *path=[NSString stringWithFormat:@"%s/settings-page",getenv("LUMEN_OUT") ?: "/out"];
        NSString *title=visibleCount ? visible[[self selectedRow]].item->title : @"";
        [title writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    if (!visibleCount) {
        NSButton *clear=[self add:[NSButton new] x:252 y:105 w:145 h:34];
        [clear setTitle:@"Clear search"]; [clear setTarget:self]; [clear setAction:@selector(clearSearch:)];
        pageHeight=155; [self layoutPanes];
        [[content documentView] scrollPoint:NSZeroPoint];
        return;
    }
    BOOL personal=number(state,@"personal"), seat=number(state,@"seat");
    switch (page) {
        case 0: [self network]; break;
        case 1:
            [self audio:@"sink"]; y+=24; [self audio:@"source"]; y+=24; [self webcam]; break;
        case 2:
            if (personal && seat) [self choice:@"Lock after" key:@"idle" items:words(@"1 minute|5 minutes|10 minutes|15 minutes|30 minutes|Never") index:number(state,@"idle")];
            if (personal && number(state,@"idle")==5) [self row:@"Idle lock is off" detail:@"Lock manually or before sleep."];
            if (seat) { [self button:@"Lock now" key:@"lock" x:618 w:160]; [self row:@"Super + L" detail:nil]; }
            else [self row:@"Nested desktop" detail:@"Lock the host computer to secure this session."];
            if (number(state,@"idleFailed")) [self row:@"Automatic lock" detail:@"Unavailable"];
            break;
        case 3: [self displays]; break;
        case 4:
            y+=112;
            light=[self input:text(state,@"light_time") x:418 width:80];
            dark=[self input:text(state,@"dark_time") x:558 width:80];
            [self button:@"Set times" key:@"schedule" x:648 w:130];
            [self row:@"Start times" detail:nil];
            y+=65;
            custom=[self input:text(state,@"accent") x:456 width:145];
            [self button:@"Apply color" key:@"accent" x:610 w:168]; [self row:@"Custom hex color" detail:nil];
            [self check:@"Tint window surfaces" key:@"tint" on:number(state,@"tinted")];
            [self button:@"Restore defaults" key:@"resetTheme" x:596 w:185]; break;
        case 5:
            [self choice:@"Font family" key:@"family" items:field(state,@"fonts") index:[field(state,@"fonts") indexOfObject:text(state,@"font_family")]];
            [self slider:@"Text size" key:@"fontSize" min:10 max:22 value:number(state,@"font_size")];
            y+=70;
            [self choice:@"Terminal font" key:@"terminalFont" items:field(state,@"terminalFonts") index:number(state,@"terminalIndex")];
            [self slider:@"Terminal size" key:@"terminalSize" min:9 max:28 value:number(state,@"terminalSize")];
            y+=76; [self button:@"Restore defaults" key:@"resetFont" x:595 w:185]; break;
        case 6:
            [self row:@"Battery" detail:text(state,@"battery")]; [self row:@"Lid" detail:text(state,@"lid")];
            if (field(state,@"brightness") && seat && personal)
                [self slider:@"Brightness" key:@"brightness" min:1 max:100 value:number(state,@"brightness")];
            else [self row:@"Brightness" detail:field(state,@"brightness") ? pct(number(state,@"brightness")) : @"Unavailable"];
            if (seat && personal) [self button:@"Suspend…" key:@"suspend" x:612 w:168]; break;
        case 7:
            if (browsing) { [self backgrounds]; break; }
            [self button:@"Browse…" key:@"browse" x:648 w:132];
            [self row:@"Wallpaper" detail:nil];
            [self choice:@"Dock icons" key:@"size" items:words(@"Small|Medium|Large") index:number(state,@"size")];
            if (field(state,@"dodge"))
                [self choice:@"Dock visibility" key:@"dodge" items:words(@"Always visible|Dodge windows") index:number(state,@"dodge")];
            if (personal) [self choice:@"When I log in" key:@"startup" items:field(state,@"startups") index:number(state,@"startup")];
            if (personal && number(state,@"checkpointSeconds"))
                [self row:@"Crash recovery" detail:[NSString stringWithFormat:@"Saves open apps every %ld seconds", (long)number(state,@"checkpointSeconds")]];
            break;
        case 8:
            for (NSString *key in words(@"Plain text|PDF|JPEG|PNG|Web links|Email")) {
                NSDictionary *d=field(field(state,@"defaults"),key);
                if (!d) continue;
                NSMutableArray *names=[NSMutableArray array];
                for (id name in field(d,@"names"))
                    [names addObject:[name isKindOfClass:[NSString class]] && [name length] ? name : @"Not set"];
                NSInteger index=number(d,@"index");
                if (index<0 || index>=(NSInteger)[names count]) {
                    // Append the placeholder so application indices stay unchanged.
                    index=[names count];
                    [names addObject:@"Not set"];
                }
                [self choice:key key:key items:names index:index];
            }
            if (![rows count]) [self row:@"File associations" detail:@"No registered applications"];
            break;
        case 11: [self users]; break;
        case 10: [self inputDevices]; break;
        case 9: [self onlineAccounts]; break;
    }
    CGFloat bottom=y;
    for (NSView *v in [[content documentView] subviews]) if (v!=galleryScroll) bottom=MAX(bottom,NSMaxY([v frame]));
    messageY=bottom+12;
    pageHeight=messageY+([self message].length ? 34 : 0);
    [self layoutPanes];
    if (page!=lastPage || tab!=lastTab || browsing!=lastBrowsing) {
        [[content documentView] scrollPoint:NSZeroPoint];
        [self revealSelection];
    }
    if (arranging && [arrangement superview]) [[self window] makeFirstResponder:arrangement];
    if (page==9 && lastPage!=9 && number(state,@"accounts")) [self send:@"accounts.refresh" value:nil];
    lastPage=page; lastTab=tab; lastBrowsing=browsing;
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill([self bounds]);
    [LMColorSidebarBg() set]; NSRectFill(NSMakeRect(0,0,218,NSHeight([self bounds])));
    LMLabel(@"Search settings",17,6,130,12,YES,0x344765);
    LMLabel(@"Ctrl+F",162,6,45,12,NO,0x566682);
}
- (void)drawPane:(NSView *)pane {
    BOOL nav=pane==[sidebar documentView];
    [(nav ? LMColorSidebarBg() : LMColorWindowBg()) set]; NSRectFill([pane bounds]);
    if (!state) return;
    LMPalette palette=LMPaletteCurrent();
    if (nav) {
        CGFloat width=NSWidth([pane bounds]);
        for (int i=0;i<visibleCount;i++) {
            SidebarRow row=visible[i];
            if (row.divider) {
                [LMColorBorder() setFill];
                NSRectFill(NSMakeRect(20,row.top-SidebarGap/2,width-40,1));
            }
            BOOL selected=row.item->page==page;
            if (selected) LMFill(NSMakeRect(11,row.top+2,width-22,SidebarRowHeight-4),0xdceafd,8);
            int highlight=LMIsDark() ? palette.onAccent : palette.accentText;
            drawCategory(row.item->page,21,row.top+9,selected ? highlight : palette.muted);
            LMLabel(row.item->title,49,row.top+9,width-60,14,selected,selected ? highlight : palette.ink);
        }
        return;
    }
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:-218 yBy:0]; [offset concat];
    int i;
    if (!visibleCount) {
        LMLabel(@"No matching settings",252,30,500,21,YES,palette.ink);
        LMLabel(@"Try a shorter search, or press Esc to show all settings.",252,66,525,14,NO,0x566682);
        return;
    }
    const SettingsPage *item=visible[[self selectedRow]].item;
    LMLabel(browsing ? @"Wallpaper" : item->title,251,19,520,24,YES,palette.ink);
    LMLabel(browsing ? [@"Current background  ·  " stringByAppendingString:[text(state,@"wallpaper") lastPathComponent]] : item->hint,252,54,540,13,NO,0x566682);
    if (page==11) [self drawProfile];
    for (NSArray *row in rows) {
        int top=[[row objectAtIndex:2] intValue];
        LMFill(NSMakeRect(250,top,browsing ? NSWidth([pane bounds])-64 : 542,42),0xffffff,8);
        LMLabel([row objectAtIndex:0],266,top+12,184,13,YES,palette.ink);
        NSString *value=[row objectAtIndex:1];
        CGFloat width=MIN(335,[value sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(13,NO)
            forKey:NSFontAttributeName]].width+3);
        LMLabel(value,778-width,top+12,width,13,NO,0x54637b);
    }
    if (page==9) [self drawAccounts:palette];
    if (page==7 && !browsing) {
        LMLabel([text(state,@"wallpaper") lastPathComponent],395,103,238,13,NO,0x54637b);
    } else if (page==4) {
        for (i=0;i<3;i++) {
            int x=250+184*i;
            BOOL on=[text(state,@"mode") isEqual:[words(@"light|dark|auto") objectAtIndex:i]];
            LMFill(NSMakeRect(x,91,173,96),on ? 0xdceafd : 0xffffff,10);
            if (on) {
                NSBezierPath *border=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x+1,92,171,94)
                    xRadius:9 yRadius:9];
                [LMColorAccentText() setStroke]; [border setLineWidth:2]; [border stroke];
            }
            for (int j=0;j<2;j++) {
                BOOL night=(i==1 || (i==2 && j));
                [LMRawColor(night ? 0x263451 : 0xa4cefa) set];
                NSRectFill(NSMakeRect(x+14+j*72,101,72,53));
                [LMRawColor(night ? 0x131d2d : 0xfafcff) set];
                NSRectFill(NSMakeRect(x+36+j*50,115,50,39));
            }
            LMLabel([words(@"Light|Dark|Automatic") objectAtIndex:i],x+15,159,148,13,on,palette.ink);
        }
        LMLabel(@"Light",374,215,42,13,NO,palette.ink);
        LMLabel(@"Dark",514,215,42,13,NO,palette.ink);
        LMLabel(@"Accent color",266,272,130,13,YES,palette.ink);
        for (i=0;i<8;i++) {
            NSString *hex=[colors objectAtIndex:i];
            NSRect r=NSMakeRect(421+46*i,266,30,30);
            if ([hex isEqual:text(state,@"accent")]) {
                [LMColorInk() set]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r,-4,-4)] stroke];
            }
            [LMRawColor(strtol([hex UTF8String],NULL,16)) set]; [[NSBezierPath bezierPathWithOvalInRect:r] fill];
        }
    } else if (page==5) {
        NSFont *font=[NSFont fontWithName:text(state,@"font_family") size:number(state,@"font_size")];
        [@"The quick brown fox jumps over the lazy dog." drawInRect:NSMakeRect(266,215,510,70)
            withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:font ?: LMFont(number(state,@"font_size"),NO),
            NSFontAttributeName,LMColorInk(),NSForegroundColorAttributeName,nil]];
        NSFont *mono=[NSFont fontWithName:text(state,@"terminalFace") size:number(state,@"terminalSize")];
        [@"~/src  git:main  $  0O 1il  {} []" drawInRect:NSMakeRect(266,368,514,60)
            withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:mono ?: [NSFont userFixedPitchFontOfSize:13],
            NSFontAttributeName,LMColorInk(),NSForegroundColorAttributeName,nil]];
    }
    LMLabel([self message],252,messageY,540,13,NO,0x596a86);
}
- (NSString *)message {
    NSString *message=text(state,@"note");
    if (page==9) return text(field(state,@"online"),@"note");
    if (page==11) return [field(state,@"profile") count] ? text(field(state,@"profile"),@"status") :
        @"Sign in to the installed desktop to manage your local profile.";
    if (browsing) return message;
    if (![message length] && page==7 && number(state,@"dodge")) message=@"Move the pointer to the bottom edge to reveal the dock.";
    if (![message length] && page==3) message=text(field(state,@"screens"),@"message");
    if (![message length] && !number(state,@"personal")) message=@"Preview changes last for this session.";
    return message;
}
- (void)clickPane:(NSView *)pane point:(NSPoint)p {
    if (pane==[sidebar documentView]) {
        for (int i=0;i<visibleCount;i++) {
            if (p.y<visible[i].top || p.y>=visible[i].top+SidebarRowHeight) continue;
            browsing=NO; page=visible[i].item->page; [self render];
            break;
        }
        return;
    }
    if (!visibleCount) return;
    p.x+=218;
    if (browsing) return;
    if (page==4) {
        if (NSPointInRect(p,NSMakeRect(250,91,542,96))) [self send:@"mode" value:[NSNumber numberWithInt:(p.x-250)/184]];
        if (NSPointInRect(p,NSMakeRect(414,260,368,42))) [self send:@"accent" value:[colors objectAtIndex:(int)(p.x-414)/46]];
    }
}
@end

@interface SettingsApp : NSObject
@end
@implementation SettingsApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect r=NSMakeRect(0,0,825,550);
    NSWindow *window=[[SettingsWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:NSMakeSize(825,300)];
    [window setTitle:@"System Settings"];
    SettingsView *settings=[[[SettingsView alloc] initWithFrame:r] autorelease];
    [window setContentView:[[[LMViewport alloc] initWithSurface:settings
        minimum:NSMakeSize(825,300) limit:0] autorelease]];
    [window center]; [window makeKeyAndOrderFront:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    SettingsApp *delegate=[SettingsApp new];
    [NSApp setDelegate:delegate]; [NSApp run];
    [delegate release]; [pool drain]; return 0;
}
