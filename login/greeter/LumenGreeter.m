// SPDX-License-Identifier: GPL-2.0-or-later
#import "../../kit/LumenChoice.h"
#import "../../kit/LumenProgress.inc"
#import "GreetIPC.h"
#include <signal.h>

typedef enum { Choose, Creating, Prompt, Answering, Starting, Cancelling } Phase;

@interface LoginWindow : NSWindow
@end
@implementation LoginWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Return must confirm an open account, session or keyboard menu first.
    if ([[self firstResponder] isKindOfClass:[LMChoiceMenu class]]) return NO;
    return [super performKeyEquivalent:event];
}
@end

@interface LoginView : NSView <NSTextFieldDelegate> {
    NSFileHandle *channel;
    NSMutableData *incoming;
    Phase phase;
    NSImage *wallpaper, *portrait;
    LMChoice *accounts, *session, *layout;
    NSArray *layouts;
    NSTextField *user, *visible, *entry;
    NSSecureTextField *secret;
    NSButton *submit, *cancel, *restart, *shutdown;
    LMProgress *progressView;
    NSString *status, *prompt, *clockText, *pendingPower;
    NSTimeInterval deadline;
    CGFloat promptHeight, cardStartHeight;
    LMSpring cardSpring, bannerSpring, bannerAlpha, nudgeSpring;
    NSTimer *motionClock;
    BOOL caps, warning, checkingPower, shared, cardPresented;
    NSTask *powerTask;
    NSArray *indicators;
}
- (void)arrange;
- (void)reset:(NSString *)message;
- (void)cancel:(id)sender;
- (void)reply:(NSDictionary *)response;
- (void)readReply;
@end

@implementation LoginView
- (BOOL)isFlipped { return YES; }
- (CGFloat)targetCardHeight {
    return phase==Choose ? 396.0 : 288.0+MAX(24.0,promptHeight);
}
- (NSRect)cardForHeight:(CGFloat)height {
    return NSMakeRect(floor(NSMidX([self bounds]))-216,floor(NSMidY([self bounds])-height/2.0),432,height);
}
- (NSRect)targetCard {
    return [self cardForHeight:[self targetCardHeight]];
}
- (NSRect)layoutCard {
    CGFloat target=[self targetCardHeight];
    if (!cardPresented || !cardSpring.end) return [self cardForHeight:target];
    CGFloat lo=MIN(cardStartHeight,target), hi=MAX(cardStartHeight,target);
    return [self cardForHeight:MIN(hi,MAX(lo,round(cardSpring.value)))];
}
- (NSRect)card {
    CGFloat target=[self targetCardHeight];
    CGFloat height=cardPresented ? MAX(260.0,round(cardSpring.value)) : target;
    return [self cardForHeight:height];
}
- (void)stopMotion {
    [motionClock invalidate];
    motionClock=nil;
}
- (void)stepMotion:(NSTimer *)timer {
    NSTimeInterval now=LMMotionNow();
    if (LMReducedMotion()) {
        CGFloat target=[self targetCardHeight];
        LMSpringTargetSpatial(&cardSpring,target,now,LMSpringSpatialDefault,0.25,YES);
        LMSpringTargetSpatial(&bannerSpring,0.0,now,LMSpringSpatialDefault,0.002,YES);
        LMSpringTargetSpec(&bannerAlpha,[status length] ? 1.0 : 0.0,now,LMSpringEffectsFast,YES);
        nudgeSpring=(LMSpring){0};
        [self stopMotion];
        [self arrange];
        [self setNeedsDisplay:YES];
        return;
    }
    BOOL cardMoving=LMSpringAdvance(&cardSpring,now);
    BOOL bannerMoving=LMSpringAdvance(&bannerSpring,now);
    BOOL alphaMoving=LMSpringAdvance(&bannerAlpha,now);
    BOOL nudgeMoving=LMSpringAdvance(&nudgeSpring,now);
    [self arrange];
    [self setNeedsDisplay:YES];
    if (!cardMoving && !bannerMoving && !alphaMoving && !nudgeMoving) [self stopMotion];
}
- (void)startMotionIfNeeded {
    if (LMReducedMotion()) { [self stopMotion]; return; }
    if (!(cardSpring.end || bannerSpring.end || bannerAlpha.end || nudgeSpring.end)) return;
    if (motionClock) return;
    motionClock=[NSTimer scheduledTimerWithTimeInterval:1.0/60.0 target:self
        selector:@selector(stepMotion:) userInfo:nil repeats:YES];
    [[NSRunLoop currentRunLoop] addTimer:motionClock forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop currentRunLoop] addTimer:motionClock forMode:NSModalPanelRunLoopMode];
}
- (void)syncCardHeight:(BOOL)animated {
    CGFloat target=[self targetCardHeight];
    BOOL instant=!cardPresented || !animated || LMReducedMotion();
    cardStartHeight=cardPresented ? round(cardSpring.value) : target;
    cardPresented=YES;
    LMSpringTargetSpatial(&cardSpring,target,LMMotionNow(),LMSpringSpatialDefault,0.25,instant);
    [self startMotionIfNeeded];
}
- (void)syncProgress {
    BOOL active=(phase!=Choose && phase!=Prompt);
    if (active) {
        NSString *label=phase==Creating ? @"Preparing sign-in…" : phase==Starting ? @"Opening your desktop…" :
            phase==Cancelling ? @"Returning to sign-in…" : @"Checking your details…";
        [progressView setCompleted:0 total:0 label:label];
        [progressView setWorking:YES];
        [progressView setActive:YES];
    } else {
        [progressView setWorking:NO];
        [progressView setActive:NO];
    }
}
- (void)setStatusText:(NSString *)text isWarning:(BOOL)isWarn nudge:(BOOL)shouldNudge {
    BOOL same=(!text && !status) || (text && status && [text isEqualToString:status]);
    BOOL changed=!same || (warning!=isWarn);
    NSString *copy=[text copy];
    [status release];
    status=copy;
    warning=isWarn;
    NSTimeInterval now=LMMotionNow();
    BOOL reduced=LMReducedMotion();
    if ([status length]) {
        if (changed) {
            bannerSpring.value=reduced ? 0.0 : 1.0;
            bannerSpring.velocity=0.0;
            LMSpringTargetSpatial(&bannerSpring,0.0,now,LMSpringSpatialDefault,0.002,reduced);
            bannerAlpha.value=reduced ? 1.0 : 0.0;
            bannerAlpha.velocity=0.0;
            LMSpringTargetSpec(&bannerAlpha,1.0,now,LMSpringEffectsFast,reduced);
        }
        if (isWarn && shouldNudge) {
            if (reduced) {
                nudgeSpring=(LMSpring){0};
            } else {
                nudgeSpring.value=7.0;
                nudgeSpring.velocity=-240.0;
                LMSpringTargetSpatial(&nudgeSpring,0.0,now,LMSpringSpatialDefault,0.1,NO);
            }
        }
        [self startMotionIfNeeded];
    } else {
        bannerSpring=(LMSpring){0};
        bannerAlpha=(LMSpring){0};
        nudgeSpring=(LMSpring){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)message:(NSString *)text { [self setStatusText:text isWarning:NO nudge:NO]; }
- (void)warn:(NSString *)text { [self setStatusText:text isWarning:YES nudge:YES]; }
- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    CGFloat w=NSWidth(bounds), h=NSHeight(bounds);
    CGFloat scale=MAX(w/1920.,h/1200.);
    NSRect target=NSMakeRect((w-1920*scale)/2,(h-1200*scale)/2,1920*scale,1200*scale);
    LMFill(bounds,0x152b60,0);
    [wallpaper drawInRect:target fromRect:NSZeroRect operation:NSCompositeSourceOver
                 fraction:1 respectFlipped:YES hints:nil];
    LMLabel(@"LumenStep",24,16,205,18,YES,0xffffff);
    LMLabel(clockText,w-80,16,70,18,YES,0xffffff);
    NSRect card=NSOffsetRect([self card],LMReducedMotion() ? 0 : round(nudgeSpring.value*0.45),0);
    CGFloat x=NSMinX(card)+28, y=NSMinY(card);
    for (int i=1;i<=8;i++) {
        [[LMRawColor(0x101f43) colorWithAlphaComponent:.028] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(card,-i,-i),0,i)
            xRadius:23+i yRadius:23+i] fill];
    }
    LMFill(card,0xf7f9ff,23);
    NSString *name=[user stringValue];
    NSString *initial=[name length] ? [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString] : @"L";
    LMFill(NSMakeRect(x,y+24,52,52),0xdbe9ff,26);
    NSDictionary *monogram=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(23,YES),NSFontAttributeName,LMRawColor(0x175db7),NSForegroundColorAttributeName,nil];
    initial=LMFit(initial,40,monogram);
    NSSize size=[initial sizeWithAttributes:monogram];
    [initial drawAtPoint:NSMakePoint(x+26-floor(size.width/2),y+50-floor(size.height/2)) withAttributes:monogram];
    if (portrait && [accounts indexOfSelectedItem]>0) {
        NSRect photo=NSMakeRect(x,y+24,52,52);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithOvalInRect:photo] addClip];
        [portrait drawInRect:photo fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    }
    LMLabel(phase==Choose ? @"Sign in" : name,x+68,y+22,308,23,YES,0x142340);
    LMLabel(phase==Choose ? @"Choose an account or type your username." : [session titleOfSelectedItem],
        x+68,y+55,308,13,NO,0x536581);
    if (phase==Choose) {
        LMLabel(@"Account",x,y+104,96,14,YES,0x293b59);
        LMLabel(@"Username",x,y+151,96,14,YES,0x293b59);
        LMLabel(@"Session",x,y+198,96,14,YES,0x293b59);
        LMLabel(@"Keyboard",x,y+245,96,14,YES,0x293b59);
    } else if (phase==Prompt) {
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(15,YES),NSFontAttributeName,LMRawColor(0x293b59),NSForegroundColorAttributeName,nil];
        [prompt drawInRect:NSMakeRect(x,y+94,376,promptHeight) withAttributes:attrs];
        NSString *keyboard=[@"Keyboard   " stringByAppendingString:[layout titleOfSelectedItem]];
        LMLabel(keyboard,x,y+147+promptHeight,caps ? 235 : 376,13,NO,0x536581);
        if (caps) LMLabel(@"Caps Lock is on",x+264,y+147+promptHeight,112,13,YES,0x944600);
    } else {
        NSString *progress=phase==Creating ? @"Preparing sign-in…" : phase==Starting ? @"Opening your desktop…" :
            phase==Cancelling ? @"Returning to sign-in…" : @"Checking your details…";
        LMLabel(progress,x,y+133,376,17,YES,0x293b59);
    }
    if ([status length]) {
        CGFloat alpha=LMReducedMotion() ? 1.0 : MIN(1.0,MAX(0.0,bannerAlpha.value));
        if (alpha>0.001) {
            CGFloat slideY=LMReducedMotion() ? 0.0 : round(LMSpace2*bannerSpring.value);
            CGFloat nudgeX=LMReducedMotion() ? 0.0 : round(nudgeSpring.value);
            CGFloat top=NSMaxY(card)-116+slideY;
            NSRect bannerRect=NSMakeRect(NSMinX([self card])+28+nudgeX,top,376,40);
            NSBezierPath *bannerPath=[NSBezierPath bezierPathWithRoundedRect:bannerRect
                xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [[LMRawColor(warning ? 0xffe8e9 : 0xe4edff) colorWithAlphaComponent:alpha] setFill];
            [bannerPath fill];
            [[LMRawColor(warning ? 0xf1b5be : 0xc3d7fb) colorWithAlphaComponent:alpha] setStroke];
            [bannerPath setLineWidth:LMStrokeRule];
            [bannerPath stroke];
            NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(13,NO),NSFontAttributeName,
                [LMRawColor(warning ? 0x8d2139 : 0x224d84) colorWithAlphaComponent:alpha],NSForegroundColorAttributeName,nil];
            BOOL single=[status sizeWithAttributes:attrs].width<=356 && [status rangeOfString:@"\n"].location==NSNotFound;
            [status drawInRect:NSMakeRect(NSMinX(bannerRect)+10,top+(single ? 11 : 3),356,35) withAttributes:attrs];
        }
    } else if (phase==Prompt) {
        LMLabel(@"Enter to continue   ·   Esc to go back",x,y+184+promptHeight,376,13,NO,0x536581);
    }
}
- (id)place:(NSControl *)control rect:(NSRect)rect action:(SEL)action {
    [control setFrame:rect];
    [control setFont:LMFont(15,NO)];
    if (action) { [control setTarget:self]; [control setAction:action]; }
    [self addSubview:control];
    return [control autorelease];
}
- (NSButton *)button:(NSString *)title rect:(NSRect)rect action:(SEL)action {
    NSButton *b=[self place:[NSButton new] rect:rect action:action];
    [b setTitle:title]; return b;
}
- (void)arrange {
    NSRect card=[self layoutCard];
    NSRect visual=[self card];
    NSRect target=[self targetCard];
    CGFloat x=NSMinX(card)+28, y=NSMinY(card), bottom=NSMaxY(card)-68;
    [accounts setFrame:NSMakeRect(x+104,y+94,272,37)];
    [user setFrame:NSMakeRect(x+104,y+141,272,37)];
    [session setFrame:NSMakeRect(x+104,y+188,272,37)];
    [layout setFrame:NSMakeRect(x+104,y+235,272,37)];
    [secret setFrame:NSMakeRect(x,y+99+promptHeight,376,40)];
    [visible setFrame:[secret frame]];
    [submit setFrame:NSMakeRect(x+(phase==Choose ? 0 : 134),bottom,phase==Choose ? 376 : 242,44)];
    [cancel setFrame:NSMakeRect(x,bottom,122,44)];
    [progressView setFrame:NSMakeRect(NSMinX(visual)+28,NSMinY(visual)+170,376,LMSizeProgressHeight)];
    CGFloat powerY=NSHeight([self bounds])-MIN(48,MAX(36,NSMinY(target)-4));
    [restart setFrame:NSMakeRect(NSMinX(target)+28+57,powerY,124,32)];
    [shutdown setFrame:NSMakeRect(NSMinX(target)+28+195,powerY,124,32)];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [self syncCardHeight:NO];
    [self arrange];
    [self setNeedsDisplay:YES];
}
- (void)selectAccount:(id)sender {
    if ([session indexOfSelectedItem]==2) [session selectItemAtIndex:0];
    [user setStringValue:[accounts indexOfSelectedItem] ? [accounts titleOfSelectedItem] : @""];
    [portrait release]; portrait=nil;
    // Only consult the system cache for an account from the local chooser.
    // Never interpret typed usernames as paths or load arbitrary home files.
    if ([accounts indexOfSelectedItem]>0) {
        NSString *path=[@"/var/lib/AccountsService/icons" stringByAppendingPathComponent:[accounts titleOfSelectedItem]];
        NSData *data=[NSData dataWithContentsOfFile:path];
        const unsigned char pngHeader[]={137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82,0,0,1,0,0,0,1,0};
        // Lumen writes square 256px PNG files. Use initials for other formats.
        if ([data length]>=sizeof(pngHeader) && [data length]<=1048576 &&
            !memcmp([data bytes],pngHeader,sizeof(pngHeader)))
            portrait=[[NSImage alloc] initWithData:data];
    }
    [[self window] makeFirstResponder:user];
    pendingPower=nil; [self message:nil];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==user) {
        if ([session indexOfSelectedItem]==2) [session selectItemAtIndex:0];
        [accounts selectItemAtIndex:0];
        pendingPower=nil; [self message:nil];
    }
    if (phase==Prompt) deadline=[NSDate timeIntervalSinceReferenceDate]+90;
}
- (void)changeLayout:(id)sender {
    pendingPower=nil;
    NSInteger i=[layout indexOfSelectedItem];
    if (i<0 || i>=[layouts count]) return;
    NSString *path=[NSString stringWithFormat:@"%s/environment",getenv("LUMEN_GREETER_DIR")];
    NSString *data=[NSString stringWithFormat:@"XKB_DEFAULT_LAYOUT=%@\nXKB_DEFAULT_VARIANT=%s\n",
        [layouts objectAtIndex:i], i==0 ? (getenv("LUMEN_SYSTEM_VARIANT") ?: "") : ""];
    int pid=atoi(getenv("LABWC_PID") ?: "0");
    if (pid<=1 || ![data writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]
        || kill(pid,SIGHUP)) [self warn:@"Unable to change the keyboard layout."];
    else [self message:@"Keyboard changed for sign-in only."];
}
- (void)enableForm:(BOOL)enabled {
    for (NSControl *control in [NSArray arrayWithObjects:accounts,user,session,layout,submit,restart,shutdown,nil])
        [control setEnabled:enabled];
}
- (void)power:(id)sender {
    if (phase!=Choose || powerTask) return;
    NSString *action=sender==restart ? @"Reboot" : @"PowerOff";
    checkingPower=![action isEqual:pendingPower] || deadline<=[NSDate timeIntervalSinceReferenceDate];
    pendingPower=action;
    deadline=0;
    [self enableForm:NO];
    [self message:checkingPower ? @"Checking active sessions…" : @"Waiting for approval…"];
    @try {
        powerTask=[[NSTask launchedTaskWithLaunchPath:@"/usr/bin/python3"
            arguments:[NSArray arrayWithObjects:@"-IB",@"/usr/lib/lumenstep/greeter/power.py",
                action,checkingPower ? @"check" : (shared ? @"shared" : @"alone"),nil]] retain];
    } @catch (NSException *exception) {
        pendingPower=nil;
        [self enableForm:YES];
        [self warn:@"Unable to contact the system. Sign in and try again."];
    }
}
- (void)finishPower {
    int result=[powerTask terminationStatus];
    [powerTask release]; powerTask=nil;
    [self enableForm:YES];
    BOOL reboot=[pendingPower isEqual:@"Reboot"];
    if (result==10 || (checkingPower && result==0)) {
        shared=result==10;
        deadline=[NSDate timeIntervalSinceReferenceDate]+12;
        if (shared) [self warn:reboot ?
            @"Other users are signed in. Restart anyway?\nUnsaved work may be lost." :
            @"Other users are signed in. Shut down anyway?\nUnsaved work may be lost."];
        else [self message:reboot ? @"Click Restart again to confirm." : @"Click Shut Down again to confirm."];
    } else {
        pendingPower=nil;
        if (result) [self warn:@"Request denied, blocked or canceled. Sign in to check permissions and active sessions."];
        else [self message:reboot ? @"Restarting…" : @"Shutting down…"];
    }
}
- (void)tick:(NSTimer *)timer {
    if (powerTask && ![powerTask isRunning]) [self finishPower];
    if (phase!=Choose && phase!=Prompt) [self readReply];
    NSString *now=[[NSDate date] descriptionWithCalendarFormat:@"%H:%M" timeZone:nil locale:nil];
    BOOL locked=([NSEvent modifierFlags]&NSAlphaShiftKeyMask)!=0;
    for (NSString *path in indicators) {
        if ([[NSString stringWithContentsOfFile:path encoding:NSASCIIStringEncoding error:NULL] intValue]) locked=YES;
    }
    if (![clockText isEqual:now] || caps!=locked) {
        caps=locked; [clockText release]; clockText=[now copy]; [self setNeedsDisplay:YES];
    }
    if (deadline && [NSDate timeIntervalSinceReferenceDate]>deadline) {
        if (phase==Prompt) [self cancel:nil];
        else if (phase!=Choose) _exit(1);
        else if (pendingPower) { pendingPower=nil; [self message:nil]; }
    }
}
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    channel=connectDaemon();
    if (!channel) _exit(1);
    incoming=[NSMutableData new];
    wallpaper=[[NSImage alloc] initWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"Dusk" ofType:@"png"]];
    accounts=[self place:[LMChoice new] rect:NSZeroRect action:@selector(selectAccount:)];
    [accounts addItemWithTitle:@"Other account"];
    // Local accounts only. Never read profile files from untrusted home directories.
    NSString *passwd=[NSString stringWithContentsOfFile:@"/etc/passwd" encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [passwd componentsSeparatedByString:@"\n"]) {
        NSArray *fields=[line componentsSeparatedByString:@":"];
        if ([fields count]!=7) continue;
        int uid=[[fields objectAtIndex:2] intValue];
        NSString *shell=[fields lastObject];
        if (uid>=1000 && uid<65534 && ![shell hasSuffix:@"nologin"] && ![shell hasSuffix:@"/false"])
            [accounts addItemWithTitle:[fields objectAtIndex:0]];
    }
    user=[self place:[NSTextField new] rect:NSZeroRect action:@selector(next:)];
    [user setDelegate:self]; [[user cell] setPlaceholderString:@"Username"];
    session=[self place:[LMChoice new] rect:NSZeroRect action:NULL];
    [session addItemWithTitle:@"LumenStep"]; [session addItemWithTitle:@"LumenStep (Preview)"];
    [session addItemWithTitle:@"Start fresh this time"];
    layout=[self place:[LMChoice new] rect:NSZeroRect action:@selector(changeLayout:)];
    NSString *system=[NSString stringWithUTF8String:getenv("XKB_DEFAULT_LAYOUT") ?: "us"];
    layouts=[[NSArray alloc] initWithObjects:system,@"us",@"gb",@"de",@"fr",@"es",@"it",@"pt",@"br",@"ca",@"se",@"ch",@"nl",@"pl",nil];
    [layout addItemWithTitle:[NSString stringWithFormat:@"System (%@)",system]];
    for (NSString *name in [@"English (US)|English (UK)|German|French|Spanish|Italian|Portuguese|Brazilian|Canadian|Swedish|Swiss|Dutch|Polish" componentsSeparatedByString:@"|"])
        [layout addItemWithTitle:name];
    secret=[self place:[NSSecureTextField new] rect:NSZeroRect action:@selector(next:)];
    visible=[self place:[NSTextField new] rect:NSZeroRect action:@selector(next:)];
    [secret setFont:LMFont(18,NO)];
    [visible setFont:LMFont(16,NO)];
    [secret setDelegate:self]; [visible setDelegate:self];
    submit=[self button:@"Continue" rect:NSZeroRect action:@selector(next:)];
    [submit setKeyEquivalent:@"\r"];
    [submit setImagePosition:NSNoImage];
    [submit setFont:LMFont(15,YES)];
    cancel=[self button:@"Back" rect:NSZeroRect action:@selector(cancel:)];
    [cancel setKeyEquivalent:@"\033"];
    [cancel setImagePosition:NSNoImage];
    restart=[self button:@"Restart" rect:NSZeroRect action:@selector(power:)];
    shutdown=[self button:@"Shut Down" rect:NSZeroRect action:@selector(power:)];
    progressView=[[[LMProgress alloc] initWithFrame:NSMakeRect(0,0,376,LMSizeProgressHeight)] autorelease];
    [progressView setWavy:YES];
    [progressView setActive:NO];
    [self addSubview:progressView];
    [self reset:nil];
    NSMutableArray *leds=[NSMutableArray array];
    for (NSString *device in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/sys/class/leds" error:NULL])
        if ([device hasSuffix:@"::capslock"])
            [leds addObject:[NSString stringWithFormat:@"/sys/class/leds/%@/brightness",device]];
    indicators=[leds copy];
    [self tick:nil];
    [NSTimer scheduledTimerWithTimeInterval:0.1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    return self;
}
- (void)reset:(NSString *)message {
    if ([session indexOfSelectedItem]==2) [session selectItemAtIndex:0];
    phase=Choose; entry=nil; deadline=0; pendingPower=nil; promptHeight=24;
    [prompt release]; prompt=nil;
    [secret setStringValue:@""]; [visible setStringValue:@""];
    [secret setHidden:YES]; [visible setHidden:YES]; [cancel setHidden:YES];
    for (NSControl *c in [NSArray arrayWithObjects:accounts,user,layout,session,restart,shutdown,nil]) [c setHidden:NO];
    [submit setHidden:NO]; [submit setEnabled:YES]; [submit setTitle:@"Continue"];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    if ([message length]) {
        BOOL alreadyShown=warning && status && [message isEqualToString:status];
        [self setStatusText:message isWarning:YES nudge:!alreadyShown];
    } else [self message:nil];
    [[self window] makeFirstResponder:user];
}
- (void)focusUser { [[self window] makeFirstResponder:user]; }
- (void)request:(NSDictionary *)request phase:(Phase)next {
    phase=next; pendingPower=nil;
    deadline=[NSDate timeIntervalSinceReferenceDate]+90;
    [submit setHidden:YES]; [cancel setHidden:YES];
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    [self setNeedsDisplay:YES];
    [submit setEnabled:NO]; [cancel setEnabled:NO];
    if (!sendRequest(channel,request)) _exit(1);
}
- (void)cancel:(id)sender {
    if (phase!=Prompt) return;
    [[self window] makeFirstResponder:nil];
    [entry setStringValue:@""]; [entry setHidden:YES];
    if (sender) [self message:nil]; else [self warn:@"Sign-in timed out. Please try again."];
    [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
}
- (void)next:(id)sender {
    if (powerTask) return;
    if (phase==Choose) {
        NSString *name=[user stringValue];
        if (![[name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] || [name length]>256) {
            pendingPower=nil;
            [self warn:[name length]>256 ? @"Username is too long." : @"Enter a username to continue."];
            [self focusUser]; return;
        }
        [[self window] makeFirstResponder:nil];
        for (NSControl *c in [NSArray arrayWithObjects:accounts,user,session,layout,restart,shutdown,nil]) [c setHidden:YES];
        [self message:nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"create_session",@"type",name,@"username",nil] phase:Creating];
        [self arrange];
    } else if (phase==Prompt) {
        [[self window] makeFirstResponder:nil];
        [self message:nil];
        NSString *answer=[[entry stringValue] copy];
        [entry setStringValue:@""]; [entry setHidden:YES];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"post_auth_message_response",@"type",answer,@"response",nil] phase:Answering];
        [answer release];
    }
}
- (void)readReply {
    unsigned char bytes[4096];
    ssize_t n=recv([channel fileDescriptor], bytes, sizeof bytes, MSG_DONTWAIT);
    if (n<0 && (errno==EAGAIN || errno==EINTR)) return;
    if (n<=0) _exit(1);
    [incoming appendBytes:bytes length:n];
    id response=decodeReply(incoming);
    if (!response) return;
    if (response==[NSNull null]) _exit(1);
    [incoming setLength:0]; [self reply:response];
}
- (void)reply:(NSDictionary *)response {
    NSString *type=[response objectForKey:@"type"];
    if (phase==Cancelling) {
        // A failed PAM worker may already have removed the session.
        if (![type isEqual:@"success"] && ![type isEqual:@"error"]) _exit(1);
        [self reset:status]; return;
    }
    if ([type isEqual:@"error"]) {
        [self warn:phase==Starting ? @"Couldn’t open the desktop. Try signing in again." :
            @"Sign-in failed. Check your username and keyboard layout, then try again."];
        [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
        return;
    }
    if ([type isEqual:@"success"]) {
        if (phase==Starting) _exit(0);
        if (phase!=Creating && phase!=Answering) _exit(1);
        NSArray *cmd=[session indexOfSelectedItem]==1 ?
            [NSArray arrayWithObjects:@"/usr/bin/lumenstep-session",@"--preview",nil] :
            [session indexOfSelectedItem]==2 ?
            [NSArray arrayWithObjects:@"/usr/bin/lumenstep-session",@"--start-fresh",nil] :
            [NSArray arrayWithObject:@"/usr/bin/lumenstep-session"];
        NSArray *env=[NSArray arrayWithObjects:@"XDG_SESSION_TYPE=wayland",@"XDG_CURRENT_DESKTOP=LumenStep",nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"start_session",@"type",cmd,@"cmd",env,@"env",nil] phase:Starting];
        return;
    }
    if (![type isEqual:@"auth_message"] || (phase!=Creating && phase!=Answering)) _exit(1);
    NSString *kind=[response objectForKey:@"auth_message_type"];
    NSString *text=[response objectForKey:@"auth_message"];
    if (![text isKindOfClass:[NSString class]]) _exit(1);
    if ([kind isEqual:@"info"] || [kind isEqual:@"error"]) {
        if ([kind isEqual:@"error"]) [self warn:text]; else [self message:text];
        [self request:[NSDictionary dictionaryWithObject:@"post_auth_message_response" forKey:@"type"] phase:Answering];
        return;
    }
    if (![kind isEqual:@"secret"] && ![kind isEqual:@"visible"]) _exit(1);
    phase=Prompt;
    [prompt release]; prompt=[[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] copy];
    if (![prompt length]) { [prompt release]; prompt=[kind isEqual:@"secret"] ? @"Password" : @"Response"; }
    NSDictionary *attrs=[NSDictionary dictionaryWithObject:LMFont(15,YES) forKey:NSFontAttributeName];
    NSRect measured=[prompt boundingRectWithSize:NSMakeSize(376,140) options:NSStringDrawingUsesLineFragmentOrigin attributes:attrs];
    promptHeight=MIN(140,MAX(24,ceil(measured.size.height)+3));
    [self syncProgress];
    [self syncCardHeight:YES];
    [self arrange];
    entry=[kind isEqual:@"secret"] ? secret : visible;
    [entry setStringValue:@""]; [entry setHidden:NO];
    [submit setHidden:NO]; [submit setTitle:@"Sign in"]; [submit setEnabled:YES];
    [cancel setHidden:NO]; [cancel setEnabled:YES];
    [[self window] makeFirstResponder:entry]; [self setNeedsDisplay:YES];
    [[self window] display];
}
@end

@interface Greeter : NSObject
@end
@implementation Greeter
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect frame=[[NSScreen mainScreen] frame];
    LoginWindow *win=[[LoginWindow alloc] initWithContentRect:frame styleMask:NSBorderlessWindowMask backing:NSBackingStoreBuffered defer:NO];
    [win setTitle:@"LumenStep"];
    LoginView *view=[[LoginView alloc] initWithFrame:frame];
    [win setContentView:view]; [win makeKeyAndOrderFront:nil]; [view focusUser];
}
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[Greeter new]]; [NSApp run];
    [pool drain]; return 0;
}
