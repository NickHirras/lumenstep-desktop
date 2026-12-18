// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenMenu.h"
#include <sys/socket.h>

@interface NowPlaying : NSObject {
    LMUtilityWindow *window;
    NSPopUpButton *players;
    NSImageView *cover;
    NSTextField *title, *detail, *clockLabel;
    LMTransportButton *back, *play, *next;
    LMPlaybackTime *time;
    NSButton *privacy;
    NSDictionary *state;
}
@end

@implementation NowPlaying
- (id)add:(Class)type rect:(NSRect)r action:(SEL)action {
    id view=[[[type alloc] initWithFrame:r] autorelease];
    [[window contentView] addSubview:view];
    if (action) { [view setTarget:self]; [view setAction:action]; }
    return view;
}
- (NSTextField *)label:(NSRect)rect size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *field=[self add:[NSTextField class] rect:rect action:NULL];
    [field setEditable:NO]; [field setBezeled:NO]; [field setDrawsBackground:NO];
    [field setFont:LMFont(size,bold)]; [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    return field;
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
    NSString *message=[info objectForKey:@"message"];
    [detail setStringValue:[message length]?message:!owner?@"Start audio in a compatible player":
        [artist length]?[NSString stringWithFormat:@"%@  ·  %@",artist,name]:[info objectForKey:@"status"]];
    [detail setToolTip:[detail stringValue]];
    NSString *art=[info objectForKey:@"art"];
    if (![art isEqual:[state objectForKey:@"art"]]) {
        NSData *bytes=[art length]?[[NSData alloc] initWithBase64EncodedString:art options:0]:nil;
        [cover setImage:bytes?[[[NSImage alloc] initWithData:bytes] autorelease]:nil];
        [bytes release];
    }
    BOOL hasArt=[cover image]!=nil;
    [title setFrame:NSMakeRect(hasArt?96:16,197,hasArt?296:376,29)];
    [detail setFrame:NSMakeRect(hasArt?96:16,171,hasArt?296:376,24)];
    [back setEnabled:[[info objectForKey:@"previous"] boolValue]];
    [next setEnabled:[[info objectForKey:@"next"] boolValue]];
    [play setEnabled:[[info objectForKey:@"toggle"] boolValue]];
    BOOL playing=[[info objectForKey:@"status"] isEqual:@"Playing"];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause":@"Play"];
    double length=[[info objectForKey:@"duration"] doubleValue], seconds=[[info objectForKey:@"position"] doubleValue];
    [time displaySeconds:seconds duration:length identity:[track length]?[NSArray arrayWithObjects:owner,track,nil]:nil];
    [clockLabel setStringValue:length?[NSString stringWithFormat:@"%@ / %@",LMPlaybackClock(seconds),LMPlaybackClock(length)]:
        [info objectForKey:@"status"]?:@""];
    [privacy setState:[[info objectForKey:@"allowLocked"] boolValue]];
    [state release]; state=[info retain];
}
- (void)poll:(NSTimer *)timer {
    static char buffer[220000];
    ssize_t n=recv(0,buffer,sizeof(buffer),MSG_DONTWAIT);
    if (n<0 && (errno==EAGAIN || errno==EINTR)) return;
    if (n<=0) { [NSApp terminate:nil]; return; }
    NSDictionary *info=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:n] options:0 error:NULL];
    if ([info objectForKey:@"raise"]) [window makeKeyAndOrderFront:nil];
    else if (info) [self update:info];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    window=[[LMUtilityWindow alloc] initWithContentRect:NSMakeRect(0,0,408,288+(LMHeaderClass()?LMSizeHeader:0))
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Now Playing"]; [window setLevel:NSFloatingWindowLevel];
    NSMenu *menu=LMUtilityMenu(@"Now Playing",@"Playback",NO);
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Now Playing"];
    [[menu addItemWithTitle:@"Play or Pause" action:@selector(toggle:) keyEquivalent:@"p"] setTarget:self];
    players=[self add:[NSPopUpButton class] rect:NSMakeRect(16,241,246,32) action:@selector(activate:)];
    [players setToolTip:@"Control this player with the window and media keys"];
    LMBarButton *output=[self add:[LMBarButton class] rect:NSMakeRect(272,241,120,32) action:@selector(activate:)];
    [output configure:@"Choose audio output" label:@"Output…" selected:NO palette:LMPaletteCurrent()];
    cover=[self add:[NSImageView class] rect:NSMakeRect(16,166,64,64) action:NULL];
    [cover setImageScaling:NSImageScaleProportionallyUpOrDown];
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
    if (LMHeaderClass()) [LMHeaderClass() attachTo:[window contentView] title:@"Now Playing" menuX:0];
    [window recalculateKeyViewLoop]; [window center]; [window makeKeyAndOrderFront:nil];
    [NSTimer scheduledTimerWithTimeInterval:.1 target:self selector:@selector(poll:) userInfo:nil repeats:YES];
}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[NowPlaying new]];
    [NSApp run]; [pool drain]; return 0;
}
