// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenIcons.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenPhoto.h"
#include <sys/socket.h>

@interface GSDisplayServer (LumenNowPlayingPip)
- (void)moveToplevel:(int)win;
- (void)showWindowMenu:(int)win atPoint:(NSPoint)point;
@end

@class NowPlaying, NowPlayingArtwork;
@interface NowPlayingSurface : NSView {
    NowPlaying *owner;
    NSPoint dragStart;
    BOOL draggingWindow;
}
- (void)setOwner:(NowPlaying *)next;
@end
@interface NowPlaying : NSObject <RunLoopEvents> {
    LMUtilityWindow *window;
    NSPopUpButton *players;
    LMBarButton *output;
    NowPlayingArtwork *cover;
    NSTextField *title, *detail, *clockLabel;
    LMTransportButton *back, *play, *next;
    LMPlaybackTime *time;
    NSButton *privacy;
    NSDictionary *state;
}
- (void)layoutControls;
- (void)refreshAppearance:(NSNotification *)note;
@end
@implementation NowPlayingSurface
- (void)setOwner:(NowPlaying *)next { owner=next; }
- (void)mouseDown:(NSEvent *)event {
    dragStart = [event locationInWindow];
    draggingWindow = NO;
}
- (void)mouseDragged:(NSEvent *)event {
    if (draggingWindow) return;
    NSPoint p = [event locationInWindow];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) >= LMDragThreshold) {
        draggingWindow = YES;
        GSDisplayServer *server = GSCurrentServer();
        if ([server respondsToSelector:@selector(moveToplevel:)]) {
            [server moveToplevel:(int)[[self window] windowNumber]];
        }
    }
}
- (void)mouseUp:(NSEvent *)event {
    (void)event;
    draggingWindow = NO;
}
- (void)rightMouseDown:(NSEvent *)event {
    GSDisplayServer *server = GSCurrentServer();
    if ([server respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        [server showWindowMenu:(int)[[self window] windowNumber] atPoint:[event locationInWindow]];
    } else {
        [super rightMouseDown:event];
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [owner layoutControls];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    CGFloat headerH=LMHeaderClass()?LMSizeHeader:0;
    CGFloat ox=MAX(0,floor((NSWidth([self bounds])-408.0)/2.0));
    CGFloat oy=MAX(0,floor((NSHeight([self bounds])-headerH-288.0)/2.0));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(ox+LMSpace4,oy+53,408.0-2*LMSpace4,LMStrokeRule));
}
@end

@interface NowPlayingArtwork : NSView {
    NSImage *image;
    BOOL hasOwner;
}
- (NSImage *)image;
- (void)setImage:(NSImage *)next;
- (void)setActive:(BOOL)active;
@end
@implementation NowPlayingArtwork
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [image release]; [super dealloc]; }
- (NSImage *)image { return image; }
- (void)setImage:(NSImage *)next {
    if (image==next) return;
    [next retain]; [image release]; image=next;
    [self setNeedsDisplay:YES];
}
- (void)setActive:(BOOL)active {
    if (hasOwner==active) return;
    hasOwner=active;
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSBezierPath *clip=[NSBezierPath bezierPathWithRoundedRect:b
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.surfaceAltBg) setFill];
    [clip fill];
    if (image && [image size].width>0 && [image size].height>0) {
        NSSize sz=[image size];
        CGFloat scale=MIN(NSWidth(b)/sz.width,NSHeight(b)/sz.height);
        NSRect dest=NSMakeRect(round(NSMidX(b)-sz.width*scale/2.0),
            round(NSMidY(b)-sz.height*scale/2.0),
            MAX(1,round(sz.width*scale)),MAX(1,round(sz.height*scale)));
        [NSGraphicsContext saveGraphicsState];
        [clip addClip];
        [image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
            fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else {
        CGFloat side=26.0;
        NSRect iconBox=NSMakeRect(round(NSMidX(b)-side/2.0),round(NSMidY(b)-side/2.0),side,side);
        LMDrawIcon(LMIconAudio,iconBox,LMRawColor(hasOwner ? p.accentText : p.muted),LMViewIsRTL(self));
    }
    NSBezierPath *edge=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.border) setStroke];
    [edge setLineWidth:LMStrokeRule];
    [edge stroke];
}
@end

@implementation NowPlaying
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [state release];
    [super dealloc];
}
- (void)layoutControls {
    if (!privacy) return;
    NSRect b=[[window contentView] bounds];
    CGFloat headerH=LMHeaderClass()?LMSizeHeader:0;
    CGFloat ox=MAX(0,floor((NSWidth(b)-408.0)/2.0));
    CGFloat oy=MAX(0,floor((NSHeight(b)-headerH-288.0)/2.0));
    [players setFrame:NSMakeRect(ox+16,oy+241,246,32)];
    [output setFrame:NSMakeRect(ox+272,oy+241,120,32)];
    [cover setFrame:NSMakeRect(ox+16,oy+166,64,64)];
    [title setFrame:NSMakeRect(ox+96,oy+197,296,29)];
    [detail setFrame:NSMakeRect(ox+96,oy+171,296,24)];
    [time setFrame:NSMakeRect(ox+16,oy+125,242,32)];
    [clockLabel setFrame:NSMakeRect(ox+258,oy+129,134,22)];
    [back setFrame:NSMakeRect(ox+116,oy+64,48,48)];
    [play setFrame:NSMakeRect(ox+176,oy+60,56,56)];
    [next setFrame:NSMakeRect(ox+244,oy+64,48,48)];
    [privacy setFrame:NSMakeRect(ox+16,oy+12,376,34)];
    [[window contentView] setNeedsDisplay:YES];
}
- (id)add:(Class)type rect:(NSRect)r action:(SEL)action {
    id view=[[[type alloc] initWithFrame:r] autorelease];
    [[window contentView] addSubview:view];
    if (action) { [view setTarget:self]; [view setAction:action]; }
    return view;
}
- (NSTextField *)label:(NSRect)rect size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *field=[self add:[NSTextField class] rect:rect action:NULL];
    [field setEditable:NO]; [field setSelectable:NO]; [field setBezeled:NO]; [field setDrawsBackground:NO];
    [field setFont:LMFont(size,bold)]; [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    return field;
}
- (void)refreshAppearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p=LMPaletteCurrent();
    if (window) [window setBackgroundColor:LMRawColor(p.windowBg)];
    [title setTextColor:LMRawColor(p.ink)];
    BOOL hasMessage=[[state objectForKey:@"message"] length]>0;
    [detail setTextColor:LMRawColor(hasMessage ? p.warning : p.muted)];
    [clockLabel setTextColor:LMRawColor(p.muted)];
    if (output) [output configure:@"Choose audio output" label:@"Output…" selected:NO palette:p];
    BOOL playing=[[state objectForKey:@"status"] isEqual:@"Playing"];
    if (back) [back setSymbol:LMTransportPrevious name:@"Previous"];
    if (play) [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause":@"Play"];
    if (next) [next setSymbol:LMTransportNext name:@"Next"];
    [players setNeedsDisplay:YES];
    [cover setNeedsDisplay:YES];
    [time setNeedsDisplay:YES];
    [privacy setNeedsDisplay:YES];
    [[window contentView] setNeedsDisplay:YES];
}
- (void)command:(NSString *)action owner:(NSString *)owner value:(NSNumber *)value {
    NSDictionary *event=[NSDictionary dictionaryWithObjectsAndKeys:action,@"action",owner?:@"",@"owner",
        [state objectForKey:@"track"]?:@"",@"track",value,@"value",nil];
    NSData *data=[NSJSONSerialization dataWithJSONObject:event options:0 error:NULL];
    if (send(0,[data bytes],[data length],MSG_NOSIGNAL|MSG_DONTWAIT)<0) NSBeep();
}
- (void)activate:(id)sender {
    NSString *owner=[state objectForKey:@"owner"], *action=nil;
    NSNumber *value=nil;
    if (sender==players) {
        owner=[[players selectedItem] representedObject];
        action=owner?@"select":@"auto";
    } else if (sender==time) {
        action=@"seek"; value=[NSNumber numberWithDouble:[time doubleValue]];
    } else if (sender==privacy) {
        action=@"privacy"; value=[NSNumber numberWithBool:[privacy state]];
    } else action=sender==back?@"previous":sender==play?@"toggle":sender==next?@"next":@"output";
    [self command:action owner:owner value:value];
}
- (void)toggle:(id)sender { if ([play isEnabled]) [self activate:play]; }
- (void)update:(NSDictionary *)info {
    LMPalette p=LMPaletteCurrent();
    NSArray *list=[info objectForKey:@"players"];
    if (![list isEqual:[state objectForKey:@"players"]]) {
        [players removeAllItems];
        [players addItemWithTitle:@"Automatic"];
        for (NSDictionary *player in list) {
            NSString *name=[player objectForKey:@"name"];
            NSString *unique=name;
            for (int i=2;[players itemWithTitle:unique];i++) unique=[NSString stringWithFormat:@"%@ (%d)",name,i];
            [players addItemWithTitle:unique];
            [[players lastItem] setRepresentedObject:[player objectForKey:@"owner"]];
        }
    }
    BOOL automatic=[[info objectForKey:@"automatic"] boolValue];
    NSString *owner=[info objectForKey:@"owner"], *track=[info objectForKey:@"track"];
    [players selectItemAtIndex:automatic||!owner?0:MAX(0,[players indexOfItemWithRepresentedObject:owner])];
    NSString *name=[info objectForKey:@"name"], *song=[info objectForKey:@"title"], *artist=[info objectForKey:@"artist"];
    [title setStringValue:[song length]?song:name?:@"Nothing playing"];
    [title setToolTip:[title stringValue]];
    [title setTextColor:LMRawColor(p.ink)];
    NSString *message=[info objectForKey:@"message"];
    [detail setStringValue:[message length]?message:!owner?@"Start audio in a compatible player":
        [artist length]?[NSString stringWithFormat:@"%@  ·  %@",artist,name]:[info objectForKey:@"status"]];
    [detail setToolTip:[detail stringValue]];
    [detail setTextColor:LMRawColor([message length]?p.warning:p.muted)];
    NSString *art=[info objectForKey:@"art"];
    if (![art isEqual:[state objectForKey:@"art"]]) {
        NSData *bytes=[art length]?[[NSData alloc] initWithBase64EncodedString:art options:0]:nil;
        [cover setImage:bytes?LMPhotoMake(bytes,192,NULL):nil];
        [bytes release];
    }
    [cover setActive:[owner length]>0];
    [self layoutControls];
    [back setEnabled:[[info objectForKey:@"previous"] boolValue]];
    [next setEnabled:[[info objectForKey:@"next"] boolValue]];
    [play setEnabled:[[info objectForKey:@"toggle"] boolValue]];
    BOOL playing=[[info objectForKey:@"status"] isEqual:@"Playing"];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause":@"Play"];
    double length=[[info objectForKey:@"duration"] doubleValue], seconds=[[info objectForKey:@"position"] doubleValue];
    [time displaySeconds:seconds duration:length identity:[track length]?[NSArray arrayWithObjects:owner,track,nil]:nil];
    [clockLabel setStringValue:length?[NSString stringWithFormat:@"%@ / %@",LMPlaybackClock(seconds),LMPlaybackClock(length)]:
        [info objectForKey:@"status"]?:@""];
    [clockLabel setTextColor:LMRawColor(p.muted)];
    [privacy setState:[[info objectForKey:@"allowLocked"] boolValue]];
    [state release]; state=[info retain];
}
// The shell sends each change down the socket, and closes it to end the window.
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    static char buffer[220000];
    ssize_t n=recv(0,buffer,sizeof(buffer),MSG_DONTWAIT);
    if (n<0 && (errno==EAGAIN || errno==EINTR)) return;
    if (n<=0) { [NSApp terminate:nil]; return; }
    NSDictionary *info=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:n] options:0 error:NULL];
    if ([info objectForKey:@"raise"]) [window makeKeyAndOrderFront:nil];
    else if (info) [self update:info];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSRect r=NSMakeRect(0,0,408,288+(LMHeaderClass()?LMSizeHeader:0));
    window=[[LMUtilityWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:r.size];
    [window setContentMaxSize:r.size];
    [window setTitle:@"Now Playing"]; [window setLevel:NSFloatingWindowLevel];
    [window setAcceptsMouseMovedEvents:YES];
    NowPlayingSurface *surface=[[[NowPlayingSurface alloc] initWithFrame:r] autorelease];
    [surface setOwner:self];
    [window setContentView:surface];
    NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(refreshAppearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(refreshAppearance:)
        name:GSThemeDidActivateNotification object:nil];
    NSMenu *menu=LMUtilityMenu(@"Now Playing",@"Playback",NO);
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Now Playing"];
    [[menu addItemWithTitle:@"Play or Pause" action:@selector(toggle:) keyEquivalent:@"p"] setTarget:self];
    players=[self add:[LMChoice class] rect:NSMakeRect(16,241,246,32) action:@selector(activate:)];
    [players setToolTip:@"Control this player with the window and media keys"];
    output=[self add:[LMBarButton class] rect:NSMakeRect(272,241,120,32) action:@selector(activate:)];
    [output setOutlined:YES];
    [output configure:@"Choose audio output" label:@"Output…" selected:NO palette:LMPaletteCurrent()];
    cover=[self add:[NowPlayingArtwork class] rect:NSMakeRect(16,166,64,64) action:NULL];
    title=[self label:NSZeroRect size:19 bold:YES];
    detail=[self label:NSZeroRect size:LMTypeActionSize bold:NO];
    time=[self add:[LMPlaybackTime class] rect:NSMakeRect(16,125,242,32) action:@selector(activate:)];
    [time setToggleAction:@selector(toggle:)];
    clockLabel=[self label:NSMakeRect(258,129,134,22) size:LMTypeActionSize bold:NO];
    [clockLabel setAlignment:NSRightTextAlignment];
    back=[self add:[LMTransportButton class] rect:NSMakeRect(116,64,48,48) action:@selector(activate:)];
    [back setSymbol:LMTransportPrevious name:@"Previous"];
    play=[self add:[LMTransportButton class] rect:NSMakeRect(176,60,56,56) action:@selector(activate:)];
    next=[self add:[LMTransportButton class] rect:NSMakeRect(244,64,48,48) action:@selector(activate:)];
    [next setSymbol:LMTransportNext name:@"Next"];
    privacy=[self add:[NSButton class] rect:NSMakeRect(16,12,376,34) action:@selector(activate:)];
    [privacy setButtonType:NSSwitchButton]; [privacy setTitle:@"Allow playback keys while locked"];
    [self update:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray array],@"players",nil]];
    [self refreshAppearance:nil];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:[window contentView] title:@"Now Playing"];
    [window recalculateKeyViewLoop]; [window center]; [window makeKeyAndOrderFront:nil];
    [[NSRunLoop mainRunLoop] addEvent:(void *)0 type:ET_RDESC watcher:self forMode:NSDefaultRunLoopMode];
}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[NowPlaying new]];
    [NSApp run]; [pool drain]; return 0;
}
