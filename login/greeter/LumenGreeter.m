// SPDX-License-Identifier: GPL-2.0-or-later
#import "../../kit/LumenChoice.h"
#import "GreetIPC.h"
#include <signal.h>

typedef enum { Choose, Creating, Prompt, Answering, Starting, Cancelling } Phase;

@interface LoginWindow : NSWindow
@end
@implementation LoginWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface LoginView : NSView <NSTextFieldDelegate> {
    NSFileHandle *channel;
    NSMutableData *incoming;
    Phase phase;
    NSImage *wallpaper;
    LMChoice *accounts, *session, *layout;
    NSArray *layouts;
    NSTextField *user, *visible, *entry;
    NSSecureTextField *secret;
    NSButton *submit, *cancel, *restart, *shutdown;
    NSString *status, *prompt, *clockText, *pendingPower;
    NSTimeInterval deadline;
    BOOL caps;
    NSArray *indicators;
}
- (void)reset:(NSString *)message;
- (void)cancel:(id)sender;
- (void)reply:(NSDictionary *)response;
- (void)readReply;
@end

@implementation LoginView
- (BOOL)isFlipped { return YES; }
- (void)message:(NSString *)text {
    NSString *copy=[text copy]; [status release]; status=copy; [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect bounds=[self bounds];
    CGFloat w=NSWidth(bounds), h=NSHeight(bounds);
    CGFloat scale=MAX(w/1920.,h/1200.);
    NSRect target=NSMakeRect((w-1920*scale)/2,(h-1200*scale)/2,1920*scale,1200*scale);
    LMFill(bounds,0x152b60,0);
    [wallpaper drawInRect:target fromRect:NSZeroRect operation:NSCompositeSourceOver
                 fraction:1 respectFlipped:YES hints:nil];
    CGFloat x=floor(w/2)-198, y=floor(h/2)-191;
    LMLabel(@"LumenStep",24,20,205,18,YES,0xffffff);
    LMLabel(clockText,w-92,20,84,18,YES,0xffffff);
    LMFill(NSMakeRect(x,y,396,382),0xf7f9ff,23);
    NSString *name=[user stringValue];
    NSString *initial=[name length] ? [[name substringWithRange:[name rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString] : @"L";
    LMFill(NSMakeRect(x+26,y+23,46,46),0xdbe9ff,23);
    LMLabel(initial,x+40,y+32,27,21,YES,0x175db7);
    LMLabel(phase==Choose ? @"Sign in" : name,x+85,y+28,275,23,YES,0x142340);
    if (phase==Choose) {
        LMLabel(@"Session",x+27,y+185,90,14,YES,0x293b59);
        LMLabel(@"Keyboard",x+27,y+230,90,14,YES,0x293b59);
    } else {
        LMLabel(prompt,x+27,y+105,340,15,YES,0x293b59);
        if (caps) LMLabel(@"Caps Lock is on",x+27,y+190,340,14,YES,0x944600);
    }
    if ([status length]) {
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(13,NO),NSFontAttributeName,
            LMRawColor(0x873545),NSForegroundColorAttributeName,nil];
        [status drawInRect:NSMakeRect(x+27,y+263,342,48) withAttributes:attrs];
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
    CGFloat x=floor(NSWidth([self bounds])/2)-171, y=floor(NSHeight([self bounds])/2)-191;
    [accounts setFrame:NSMakeRect(x,y+82,342,35)];
    [user setFrame:NSMakeRect(x,y+126,342,36)];
    [session setFrame:NSMakeRect(x+96,y+176,246,35)];
    [layout setFrame:NSMakeRect(x+96,y+221,246,35)];
    [secret setFrame:NSMakeRect(x,y+140,342,38)];
    [visible setFrame:[secret frame]];
    [submit setFrame:NSMakeRect(x+(phase==Choose ? 0 : 123),y+311,phase==Choose ? 342 : 219,44)];
    [cancel setFrame:NSMakeRect(x,y+311,114,44)];
    [restart setFrame:NSMakeRect(x+40,NSHeight([self bounds])-51,124,35)];
    [shutdown setFrame:NSMakeRect(x+177,NSHeight([self bounds])-51,124,35)];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old { [self arrange]; [self setNeedsDisplay:YES]; }
- (void)selectAccount:(id)sender {
    [user setStringValue:[accounts indexOfSelectedItem] ? [accounts titleOfSelectedItem] : @""];
    [[self window] makeFirstResponder:user];
    [self setNeedsDisplay:YES];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==user) {
        [accounts selectItemAtIndex:0];
        [self setNeedsDisplay:YES];
    }
    if (phase==Prompt) deadline=[NSDate timeIntervalSinceReferenceDate]+90;
}
- (void)changeLayout:(id)sender {
    NSInteger i=[layout indexOfSelectedItem];
    if (i<0 || i>=[layouts count]) return;
    NSString *path=[NSString stringWithFormat:@"%s/environment",getenv("LUMEN_GREETER_DIR")];
    NSString *data=[NSString stringWithFormat:@"XKB_DEFAULT_LAYOUT=%@\nXKB_DEFAULT_VARIANT=%s\n",
        [layouts objectAtIndex:i], i==0 ? (getenv("LUMEN_SYSTEM_VARIANT") ?: "") : ""];
    int pid=atoi(getenv("LABWC_PID") ?: "0");
    if (pid<=1 || ![data writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]
        || kill(pid,SIGHUP)) [self message:@"Unable to change the keyboard layout."];
    else [self message:@"Keyboard changed for sign-in only."];
}
- (void)power:(id)sender {
    NSString *action=sender==restart ? @"reboot" : @"poweroff";
    if (phase!=Choose) return;
    if ([action isEqual:pendingPower] && deadline>[NSDate timeIntervalSinceReferenceDate]) {
        pendingPower=nil;
        [self message:@"Request sent to the system."];
        [NSTask launchedTaskWithLaunchPath:@"/usr/bin/systemctl" arguments:[NSArray arrayWithObjects:@"--no-ask-password",action,nil]];
    } else {
        pendingPower=action;
        deadline=[NSDate timeIntervalSinceReferenceDate]+6;
        [self message:sender==restart ? @"Click Restart again to confirm." : @"Click Shut Down again to confirm."];
    }
}
- (void)tick:(NSTimer *)timer {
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
    [accounts addItemWithTitle:@"Enter a username"];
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
    layout=[self place:[LMChoice new] rect:NSZeroRect action:@selector(changeLayout:)];
    NSString *system=[NSString stringWithUTF8String:getenv("XKB_DEFAULT_LAYOUT") ?: "us"];
    layouts=[[NSArray alloc] initWithObjects:system,@"us",@"gb",@"de",@"fr",@"es",@"it",@"pt",@"br",@"ca",@"se",@"ch",@"nl",@"pl",nil];
    [layout addItemWithTitle:[NSString stringWithFormat:@"System (%@)",system]];
    for (NSString *name in [@"English (US)|English (UK)|German|French|Spanish|Italian|Portuguese|Brazilian|Canadian|Swedish|Swiss|Dutch|Polish" componentsSeparatedByString:@"|"])
        [layout addItemWithTitle:name];
    secret=[self place:[NSSecureTextField new] rect:NSZeroRect action:@selector(next:)];
    visible=[self place:[NSTextField new] rect:NSZeroRect action:@selector(next:)];
    [secret setDelegate:self]; [visible setDelegate:self];
    submit=[self button:@"Continue" rect:NSZeroRect action:@selector(next:)];
    cancel=[self button:@"Back" rect:NSZeroRect action:@selector(cancel:)];
    restart=[self button:@"Restart" rect:NSZeroRect action:@selector(power:)];
    shutdown=[self button:@"Shut Down" rect:NSZeroRect action:@selector(power:)];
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
    phase=Choose; entry=nil; deadline=0; pendingPower=nil;
    [prompt release]; prompt=nil;
    [secret setStringValue:@""]; [visible setStringValue:@""];
    [secret setHidden:YES]; [visible setHidden:YES]; [cancel setHidden:YES];
    for (NSControl *c in [NSArray arrayWithObjects:accounts,user,layout,session,restart,shutdown,nil]) [c setHidden:NO];
    [submit setEnabled:YES]; [submit setTitle:@"Continue"];
    [self arrange]; [self message:message]; [[self window] makeFirstResponder:user];
}
- (void)focusUser { [[self window] makeFirstResponder:user]; }
- (void)request:(NSDictionary *)request phase:(Phase)next {
    phase=next; pendingPower=nil;
    deadline=[NSDate timeIntervalSinceReferenceDate]+90;
    [submit setEnabled:NO]; [cancel setEnabled:NO];
    if (!sendRequest(channel,request)) _exit(1);
}
- (void)cancel:(id)sender {
    if (phase!=Prompt) return;
    [[self window] makeFirstResponder:nil];
    [entry setStringValue:@""];
    [self message:nil];
    [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
}
- (void)next:(id)sender {
    if (phase==Choose) {
        NSString *name=[user stringValue];
        if (![name length] || [name length]>256) { [self message:@"Enter your username."]; return; }
        [[self window] makeFirstResponder:nil];
        for (NSControl *c in [NSArray arrayWithObjects:accounts,user,session,layout,restart,shutdown,nil]) [c setHidden:YES];
        [self message:nil];
        [self request:[NSDictionary dictionaryWithObjectsAndKeys:@"create_session",@"type",name,@"username",nil] phase:Creating];
        [self arrange];
    } else if (phase==Prompt) {
        [[self window] makeFirstResponder:nil];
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
        [self message:@"Sign-in failed. Check your details and try again."];
        [self request:[NSDictionary dictionaryWithObject:@"cancel_session" forKey:@"type"] phase:Cancelling];
        return;
    }
    if ([type isEqual:@"success"]) {
        if (phase==Starting) _exit(0);
        if (phase!=Creating && phase!=Answering) _exit(1);
        NSArray *cmd=[session indexOfSelectedItem]==1 ?
            [NSArray arrayWithObjects:@"/usr/bin/lumenstep-session",@"--preview",nil] :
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
        [self message:text];
        [self request:[NSDictionary dictionaryWithObject:@"post_auth_message_response" forKey:@"type"] phase:Answering];
        return;
    }
    if (![kind isEqual:@"secret"] && ![kind isEqual:@"visible"]) _exit(1);
    phase=Prompt;
    [prompt release]; prompt=[text copy];
    entry=[kind isEqual:@"secret"] ? secret : visible;
    [entry setStringValue:@""]; [entry setHidden:NO];
    [submit setTitle:@"Sign in"]; [submit setEnabled:YES];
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
