// SPDX-License-Identifier: GPL-2.0-or-later
// The first start of a computer that was set up for someone else: its new
// owner connects it, checks the clock, gives a name and a password, and is
// signed in. It runs before any account exists, alone on the screen, as the
// first-start account, and reaches the rest of the system only through
// first-start/ask. See first-start/README.md and docs/welcome.md.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <signal.h>
#import <sys/stat.h>
#import <unistd.h>
#import "../../kit/LumenUtility.inc"
#import "../../kit/LumenForm.inc"
#import "../../kit/LumenProgress.inc"
#import "../../kit/LumenSetup.inc"
#import "../../kit/LumenHelper.inc"
#import "../../kit/LumenConnect.inc"
#import "../../kit/LumenTimeZone.inc"
#import "LFModel.h"

// The session's compositor gives a window of this name the whole screen and
// no frame, as it does for the sign-in screen (login/greeter/rc.xml).
static NSString *const LFWindowTitle = @"LumenStep";
static NSString *const LFStopUnavailable = @"stop.unavailable";

static NSString *LFText(NSString *key) {
    return [[NSBundle mainBundle] localizedStringForKey:key value:key table:nil];
}
static NSString *LFFormat(NSString *key, ...) {
    va_list arguments;
    va_start(arguments, key);
    NSString *text = [[[NSString alloc] initWithFormat:LFText(key) arguments:arguments] autorelease];
    va_end(arguments);
    return text;
}
static NSString *LFEnvironment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}
// For the system's own tables, which report no size and are read to their end.
static NSString *LFReadAll(NSString *path) {
    NSData *data = [[NSFileHandle fileHandleForReadingAtPath:path] readDataToEndOfFile];
    return [[[NSString alloc] initWithData:data ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease] ?: @"";
}
static NSTimeInterval LFSeconds(const char *name, NSTimeInterval standard) {
    NSString *given = LFEnvironment(name);
    return given && [given doubleValue] > 0 ? [given doubleValue] : standard;
}

// The one way to the rest of the system. Tests name a stand-in.
static NSArray *LFAsk(NSString *about, NSString *action) {
    NSArray *command = [LMHelper commandFromEnvironment:"LUMEN_FIRST_START_ASK"
        standard:[NSArray arrayWithObject:@"/usr/lib/lumenstep/first-start/ask"] action:about];
    return action ? [command arrayByAddingObject:action] : command;
}

// The network and time zone steps are LumenKit's, shared with the installer
// and Welcome. They speak this app's words, role by role.
static NSDictionary *LFConnectWords(void) {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LFText(@"internet.title"), @"title", LFText(@"internet.message"), @"message",
        LFText(@"internet.list"), @"list", LFText(@"internet.connect"), @"connect", LFText(@"internet.skip"), @"skip",
        LFText(@"action.continue"), @"continue", LFText(@"action.back"), @"back",
        LFText(@"internet.looking"), @"looking", LFText(@"internet.choose"), @"choose",
        LFText(@"internet.cable"), @"cable", LFText(@"internet.online"), @"online",
        LFText(@"internet.connecting"), @"connecting", LFText(@"internet.failed"), @"failed",
        LFText(@"internet.strong"), @"strong", LFText(@"internet.good"), @"good", LFText(@"internet.weak"), @"weak",
        LFText(@"internet.open"), @"open", LFText(@"internet.secured"), @"secured",
        LFText(@"internet.connected"), @"connected", LFText(@"internet.unsupported"), @"unsupported",
        LFText(@"internet.detail"), @"detail",
        LFText(@"internet.password.title"), @"passwordTitle", LFText(@"internet.password.message"), @"passwordMessage",
        LFText(@"internet.password.label"), @"passwordLabel", LFText(@"internet.password.help"), @"passwordHelp",
        LFText(@"internet.password.remedy"), @"passwordRemedy", LFText(@"internet.password.short"), @"passwordShort",
        LFText(@"internet.none.title"), @"offlineTitle", LFText(@"internet.none.message"), @"offlineMessage",
        LFText(@"internet.none.next"), @"offlineNext", LFText(@"internet.none.offline"), @"offlineContinue",
        LFText(@"action.tryAgain"), @"offlineRetry", LFText(@"internet.none.checking"), @"offlineChecking",
        LFText(@"internet.none.still"), @"offlineStill", nil];
}
// kept: the zone on offer is the one the computer already has, not an
// estimate from the connection, and the page says which.
static NSDictionary *LFTimeZoneWords(BOOL kept) {
    NSString *guess = kept ? LFText(@"place.kept.message") : LFText(@"place.guess.message");
    NSString *zone = kept ? LFText(@"place.kept.message") : LFText(@"place.zone.message");
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LFText(@"place.title"), @"title", LFText(@"place.message"), @"message", LFText(@"place.list"), @"list",
        LFText(@"place.search"), @"search", LFText(@"place.empty"), @"empty", LFText(@"place.hint"), @"hint",
        LFText(@"place.choose"), @"choose", LFText(@"place.sameAs"), @"sameAs", LFText(@"place.town"), @"town",
        LFText(@"place.where"), @"where", LFText(@"place.time"), @"time", LFText(@"place.zoneOnly"), @"zoneOnly",
        LFText(@"place.guess.title"), @"guessTitle", guess, @"guessMessage",
        LFText(@"place.zone.title"), @"zoneTitle", zone, @"zoneMessage",
        LFText(@"place.guess.change"), @"change",
        LFText(@"action.continue"), @"continue", LFText(@"action.back"), @"back", nil];
}

static CGFloat LFPowerHeight(void) { return MAX(LMSizeControl, LMSetupLine(LMTypeActionHeight) + LMSpace3); }
// The strip along the top of a small screen.
static CGFloat LFStripHeight(void) { return MAX(LMSizeHeader, LFPowerHeight() + 2 * LMSpace1); }

// The way to turn the computer off, which is all there is beside the
// questions: one quiet button, and a line for what pressing it once says.
@interface LFPower : LMSetupPane {
    LMBarButton *button;
    NSTextField *hint;
    BOOL floating;
}
- (LMBarButton *)button;
- (void)setHint:(NSString *)text attention:(BOOL)attention;
// On the picture behind the page the button gets a plate of its own. In a
// strip along the top of a small screen it needs none.
- (void)setFloating:(BOOL)flag;
- (CGFloat)widthWithin:(CGFloat)limit;
@end
@implementation LFPower
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    hint = [self label:@"" font:LMSetupFont(LMTypeCaptionSize, NO) role:LMSetupRoleMuted];
    button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button setFont:LMSetupFont(LMTypeActionSize, YES)];
    [button configure:LFText(@"power.shutDown") label:LFText(@"power.shutDown") selected:NO palette:LMPaletteCurrent()];
    [self addSubview:button];
    return self;
}
- (LMBarButton *)button { return button; }
- (void)recolor:(NSNotification *)note {
    [super recolor:note];
    [button configure:[button title] label:[button title] selected:NO palette:LMPaletteCurrent()];
    [self setNeedsDisplay:YES];
}
- (void)setFloating:(BOOL)flag {
    floating = flag;
    [self setNeedsDisplay:YES];
}
- (void)setHint:(NSString *)text attention:(BOOL)attention {
    [hint setStringValue:text ?: @""];
    [self setRole:attention ? LMSetupRoleAttention : LMSetupRoleMuted forLabel:hint];
    [[self superview] resizeSubviewsWithOldSize:NSZeroSize];
    [[self superview] setNeedsDisplay:YES];
    LMSetupAnnounce(hint, text);
}
- (CGFloat)buttonWidth { return ceil([button fittingSize].width) + 2 * LMSpace2; }
- (CGFloat)widthWithin:(CGFloat)limit {
    CGFloat width = [self buttonWidth] + 2 * LMSpace1;
    if (![[hint stringValue] length]) return MIN(limit, width);
    NSDictionary *style = [NSDictionary dictionaryWithObject:[hint font] forKey:NSFontAttributeName];
    return MIN(limit, width + LMSpace3 + ceil([[hint stringValue] sizeWithAttributes:style].width) + LMSpace3);
}
- (void)arrange {
    NSRect b = [self bounds];
    CGFloat width = [self buttonWidth], edge = floating ? LMSpace1 : LMLayoutCompactInset;
    NSRect face = NSMakeRect(NSWidth(b) - edge - width, round((NSHeight(b) - LFPowerHeight()) / 2.0), width, LFPowerHeight());
    [button setFrame:LMLogicalRect(b, face, LMViewIsRTL(self))];
    CGFloat lead = floating ? LMSpace3 : LMLayoutCompactInset, room = MAX(1, NSMinX(face) - LMSpace3 - lead);
    CGFloat height = MIN(NSHeight(b), LMSetupTextHeight([hint stringValue], [hint font], room));
    [hint setFrame:LMLogicalRect(b, NSMakeRect(lead, round((NSHeight(b) - height) / 2.0), room, height), LMViewIsRTL(self))];
    [hint setAlignment:floating ? NSRightTextAlignment : NSNaturalTextAlignment];
}
- (void)drawRect:(NSRect)dirty {
    if (!floating) return;
    NSRect plate = NSInsetRect([self bounds], LMStrokeRule / 2.0, LMStrokeRule / 2.0);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:plate
        xRadius:LMRadiusControl + LMSpace1 yRadius:LMRadiusControl + LMSpace1];
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    [path fill];
    [LMColorBorder() setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];
}
@end

// Everything on the screen. A screen with room shows the page as a card on
// the sign-in screen's picture, at the size a setup flow's window opens. A
// small one gives the page all of itself.
@interface LFRoot : NSView {
    NSView *flow;
    LFPower *power;
    NSImage *picture;
}
- (void)setFlow:(NSView *)view power:(LFPower *)pane picture:(NSImage *)image;
@end
@implementation LFRoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [picture release];
    [super dealloc];
}
- (void)recolor:(NSNotification *)note { [self setNeedsDisplay:YES]; }
- (void)setFlow:(NSView *)view power:(LFPower *)pane picture:(NSImage *)image {
    flow = view;
    power = pane;
    picture = [image retain];
    [self addSubview:flow];
    // Last, so that Tab reaches it after the page's own actions.
    [self addSubview:power];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(recolor:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}
// Room for the page at its smallest in two panes, with the button under it.
- (BOOL)floats {
    NSRect b = [self bounds];
    CGFloat text = LMSetupTextScale();
    return NSWidth(b) >= LMLayoutSetupTwoPaneMin * text + 2 * LMSpace8
        && NSHeight(b) >= LMLayoutSetupMinHeight * text + 2 * (LFStripHeight() + LMSpace4);
}
- (NSRect)page {
    NSRect b = [self bounds];
    if (![self floats]) return NSMakeRect(0, LFStripHeight(), NSWidth(b), MAX(1, NSHeight(b) - LFStripHeight()));
    // Large text gets a larger card, as far as the screen has room for one.
    CGFloat text = LMSetupTextScale();
    CGFloat width = MIN(ceil(LMLayoutSetupWidth * text), NSWidth(b) - 2 * LMSpace8);
    CGFloat height = MIN(ceil(LMLayoutSetupHeight * text), NSHeight(b) - 2 * (LFStripHeight() + LMSpace4));
    return NSMakeRect(floor((NSWidth(b) - width) / 2.0), floor((NSHeight(b) - height) / 2.0), width, height);
}
// The page is square, so the card's round corners need this much around it.
- (NSRect)card { return NSInsetRect([self page], -LMSpace2, -LMSpace2); }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSRect b = [self bounds];
    BOOL floats = [self floats];
    [flow setFrame:[self page]];
    [power setFloating:floats];
    if (floats) {
        NSRect card = [self card];
        CGFloat width = [power widthWithin:NSWidth(card)], height = LFPowerHeight() + 2 * LMSpace1;
        NSRect under = NSMakeRect(NSMaxX(card) - width, NSMaxY(card) + LMSpace3, width, height);
        [power setFrame:LMLogicalRect(b, under, LMViewIsRTL(self))];
    } else {
        [power setFrame:NSMakeRect(0, 0, NSWidth(b), LFStripHeight())];
    }
    [power arrange];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    LMPalette palette = LMPaletteCurrent();
    if (![self floats]) {
        [LMRawColor(palette.canvas) setFill];
        NSRectFill(dirty);
        return;
    }
    // The sign-in screen's picture, filling the screen as it does there.
    [LMRawColor(0x152b60) setFill];
    NSRectFill(dirty);
    NSSize size = picture ? [picture size] : NSZeroSize;
    if (size.width > 0 && size.height > 0) {
        CGFloat scale = MAX(NSWidth(b) / size.width, NSHeight(b) / size.height);
        NSRect target = NSMakeRect((NSWidth(b) - size.width * scale) / 2.0, (NSHeight(b) - size.height * scale) / 2.0,
                                   size.width * scale, size.height * scale);
        [picture drawInRect:target fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0
             respectFlipped:YES hints:nil];
    }
    NSRect card = [self card];
    for (int i = 1; i <= LMSpace2; i++) {
        [[LMRawColor(0x091530) colorWithAlphaComponent:0.03] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(card, -i, -i), 0, i / 2.0 + 1)
                                         xRadius:LMRadiusWindow + i yRadius:LMRadiusWindow + i] fill];
    }
    [LMRawColor(palette.canvas) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusWindow yRadius:LMRadiusWindow] fill];
}
@end

// The only window. It has no frame, and a window without one takes the
// keyboard only when it says it can.
@interface LFWindow : LMUtilityWindow
@end
@implementation LFWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
// There are no menus to carry the editing keys, so they are answered here.
// What is typed into a password field is never copied out of it.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger held = [event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask | NSShiftKeyMask);
    NSString *keys = [[event charactersIgnoringModifiers] lowercaseString];
    if ((held == NSControlKeyMask || held == NSCommandKeyMask) && [keys length] == 1) {
        id focus = [self firstResponder], field = [focus isKindOfClass:[NSText class]] ? [focus delegate] : nil;
        BOOL secret = [field isKindOfClass:[NSControl class]]
            && [[(NSControl *)field cell] isKindOfClass:[NSSecureTextFieldCell class]];
        SEL action = NULL;
        switch ([keys characterAtIndex:0]) {
            case 'a': action = @selector(selectAll:); break;
            case 'v': action = @selector(paste:); break;
            case 'c': action = secret ? NULL : @selector(copy:); break;
            case 'x': action = secret ? NULL : @selector(cut:); break;
        }
        if (action && [focus respondsToSelector:action]) {
            [focus performSelector:action withObject:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

// What an answer to "ask status" is for.
typedef enum { LFAskedAtLaunch, LFAskedAfterFailure, LFAskedToTryAgain } LFAsked;

@interface LFController : NSObject <LMSetupFlowDelegate, LMHelperDelegate, LMFormDelegate, LMConnectOwner> {
    GSTheme *theme;
    LFWindow *window;
    LFPower *power;
    LMSetupFlow *flow;
    LMConnectStep *connect;
    LMTimeZoneStep *zoneStep;
    LMPlaces *places;
    NSString *locale;
    NSMutableSet *taken;
    NSMutableArray *events;
    NSDate *launched;

    LMForm *nameForm, *passwordForm;
    LMSetupFormPane *namePane, *passwordPane;
    NSButton *changeLogin;
    LMSetupNote *note;
    NSString *stop;        // The words of the stopped page on show, such as "stop.account".
    NSString *stopStep;    // The question its way forward leads to, if it has one.

    NSString *name, *login, *zone;
    LMHelper *statusTask, *finishTask;
    NSMutableArray *statusReports, *finishReports;
    LFAsked asked;
    NSString *failed;
    LMSetupFormPane *said;   // The form that shows a sentence about its last answer.
    BOOL refusedLogin;       // The name page opens in the sign-in name it has to change.
    NSTimer *limitTimer, *slowTimer, *statusTimer, *advanceTimer, *confirmTimer;
    NSTask *shuttingDown;
    NSString *traced;
    BOOL advancing, zoneOffered, finishing, leaving, keyed;
}
- (void)show:(NSString *)identifier forward:(BOOL)forward;
- (void)present:(LMSetupPage *)page forward:(BOOL)forward;
- (void)askStatus:(LFAsked)purpose;
- (void)finish;
- (void)showFailure:(LFFailure *)failure;
- (void)leave:(NSString *)how;
- (void)saveDetails:(id)sender;
@end

@implementation LFController

// Launch

- (void)loadTheme {
    NSFileManager *files = [NSFileManager defaultManager];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/usr/lib/lumenstep/work/build/Lumen.theme", @"/work/build/Lumen.theme", nil];
    for (NSString *path in candidates) {
        if (![path length] || ![files fileExistsAtPath:path]) continue;
        GSTheme *found = [GSTheme loadThemeNamed:path];
        if (!found || ![NSStringFromClass([found class]) isEqual:@"LumenTheme"]) continue;
        theme = [found retain];
        [GSTheme setTheme:theme];
        return;
    }
}

- (void)note:(NSDictionary *)event {
    NSMutableDictionary *kept = [NSMutableDictionary dictionaryWithDictionary:event];
    [kept setObject:[NSNumber numberWithInt:(int)-[launched timeIntervalSinceNow]] forKey:@"at"];
    [events addObject:kept];
}

// Where the flow is, for the automated tests that drive it, and for the
// details. Nothing is said before the window has the keyboard: what a test
// typed earlier would go nowhere.
- (void)trace:(NSString *)state {
    if (state) {
        [self note:[NSDictionary dictionaryWithObjectsAndKeys:@"page", @"event", state, @"page", nil]];
        [traced autorelease];
        traced = [state copy];
    }
    NSString *runtime = LFEnvironment("XDG_RUNTIME_DIR");
    if (runtime && traced && (keyed || leaving)) [[traced stringByAppendingString:@"\n"]
        writeToFile:[runtime stringByAppendingPathComponent:@"lumenstep-first-start.page"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
- (void)windowDidBecomeKey:(NSNotification *)notification {
    if (keyed) return;
    keyed = YES;
    [self trace:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    // AppKit turns the system's word to end into a request to quit, which this
    // app declines from everyone. At shutdown it has to go.
    signal(SIGTERM, SIG_DFL);
    [self loadTheme];
    launched = [NSDate new];
    events = [NSMutableArray new];
    statusReports = [NSMutableArray new];
    finishReports = [NSMutableArray new];
    // Zones are named in the system's language: "en_US" from "en_US.UTF-8".
    NSString *language = [[(LFEnvironment("LANG") ?: @"") componentsSeparatedByString:@"."] objectAtIndex:0];
    locale = [([language rangeOfString:@"_"].location == NSNotFound ? @"en_US" : language) copy];
    places = [[LMPlaces alloc] initWithTable:LFReadAll(LMPlacesTable()) locale:locale];
    taken = [LMAccountLoginsTaken(LFReadAll(@"/etc/passwd"), LFReadAll(@"/etc/group")) mutableCopy];

    NSRect screen = [[NSScreen mainScreen] frame];
    NSRect content = NSMakeRect(0, 0, MAX(LMLayoutCompactMin, NSWidth(screen)), MAX(LMLayoutSetupMinHeight, NSHeight(screen)));
    window = [[LFWindow alloc] initWithContentRect:content styleMask:NSBorderlessWindowMask
                                           backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:LFWindowTitle];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [window setDelegate:(id)self];
    LFRoot *root = [[[LFRoot alloc] initWithFrame:content] autorelease];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:root];
    flow = [[LMSetupFlow alloc] initWithFrame:NSZeroRect delegate:self];
    power = [[LFPower alloc] initWithFrame:NSZeroRect];
    [[power button] setTarget:self];
    [[power button] setAction:@selector(shutDown:)];
    NSString *picture = LFEnvironment("LUMEN_GREETER_BACKGROUND")
        ?: @"/usr/lib/lumenstep/opt/LumenGreeter.app/Resources/Dusk.png";
    [root setFlow:flow power:power picture:[[[NSImage alloc] initWithContentsOfFile:picture] autorelease]];

    connect = [[LMConnectStep alloc] initWithFlow:flow owner:self words:LFConnectWords()];
    [connect setOfflineAction:LFText(@"action.saveDetails") target:self selector:@selector(saveDetails:)];
    zoneStep = [[LMTimeZoneStep alloc] initWithFlow:flow owner:self];
    // A test says for itself whether the network has set the clock.
    if (LFEnvironment("LUMEN_FIRST_START_SYNCED")) [zoneStep setClockMark:LFEnvironment("LUMEN_FIRST_START_SYNCED")];
    [zoneStep setPlaces:places locale:locale words:LFTimeZoneWords(NO)];

    [self show:LFHello forward:YES];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    // Both while the first page is read: whether this is still a computer
    // without an account, and whether it is online already.
    [self askStatus:LFAskedAtLaunch];
    [connect check];
}

// There is nothing behind this window, so it never closes and the app never
// quits on request. It ends when the owner is signed in, or when the system
// tells it to at shutdown.
- (BOOL)windowShouldClose:(id)sender { return NO; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
    return leaving ? NSTerminateNow : NSTerminateCancel;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return NO; }

- (void)leave:(NSString *)how {
    if (leaving) return;
    leaving = YES;
    [self trace:how];
    [limitTimer invalidate]; [slowTimer invalidate]; [statusTimer invalidate];
    [advanceTimer invalidate]; [confirmTimer invalidate];
    limitTimer = slowTimer = statusTimer = advanceTimer = confirmTimer = nil;
    [statusTask abandon:YES];
    // The sign-in service starts the desktop once this app has gone. What it
    // was asked is done, so the asker is left to end by itself.
    [finishTask abandon:NO];
    [connect stop];
    [zoneStep stop];
    [NSApp terminate:nil];
}

// Pages

- (LMSetupPage *)page:(NSString *)identifier text:(NSString *)prefix shape:(NSInteger)shape icon:(NSInteger)icon {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:identifier
        title:LFText([prefix stringByAppendingString:@".title"])
        message:LFText([prefix stringByAppendingString:@".message"])];
    page->shape = shape;
    page->icon = icon;
    return page;
}

- (LMSetupPage *)helloPage {
    // A statement. The window cannot be closed, so there is no way round it either.
    LMSetupPage *page = [self page:LFHello text:LFHello shape:5 icon:LMIconComputer];
    page->primary = [LFText(@"hello.start") copy];
    return page;
}

- (LMForm *)newForm {
    LMForm *form = [[LMForm alloc] initWithFrame:NSZeroRect title:@"" action:@"" resultExample:nil delegate:self];
    [form setHosted:YES];
    return form;
}

- (LMSetupPage *)namePage {
    if (!nameForm) {
        nameForm = [self newForm];
        [nameForm addField:@"name" label:LFText(@"name.label") required:YES value:@""
                      help:LFText(@"name.helpEmpty") remedy:LFText(@"name.remedy")];
        changeLogin = [nameForm addAction:LFText(@"name.change") target:self selector:@selector(changeLogin:)];
        namePane = [[LMSetupFormPane alloc] initWithForm:nameForm];
    }
    LMSetupPage *page = [self page:LFName text:LFName shape:3 icon:LMIconPerson];
    page->body = [namePane retain];
    // A sign-in name that was turned down is the answer to change.
    page->focus = [[nameForm fieldForKey:refusedLogin ? @"login" : @"name"] retain];
    refusedLogin = NO;
    page->primary = [LFText(@"action.continue") copy];
    page->leading = [LFText(@"action.back") copy];
    return page;
}

- (NSString *)proposedLogin { return LMAccountLoginFromName([nameForm stringForKey:@"name"], taken); }

- (NSTextField *)loginField {
    NSTextField *field = [nameForm fieldForKey:@"login"];
    if (field) return field;
    NSString *proposed = [LMAccountPlainName([nameForm stringForKey:@"name"]) length] ? [self proposedLogin] : @"";
    field = [nameForm addField:@"login" label:LFText(@"signIn.label") required:YES value:proposed
                          help:LFText(@"signIn.help") remedy:LFText(@"signIn.remedy")];
    [changeLogin setHidden:YES];
    [nameForm setHelp:LFText(@"name.helpEmpty") forKey:@"name"];
    [nameForm setHosted:YES];
    return field;
}

- (void)changeLogin:(id)sender {
    [window makeFirstResponder:[self loginField]];
    [window recalculateKeyViewLoop];
}

- (LMSetupPage *)passwordPage {
    if (!passwordForm) {
        passwordForm = [self newForm];
        [passwordForm addSecureField:@"password" label:LFText(@"password.label")
                                help:LFText(@"password.help") remedy:LFText(@"password.remedy")];
        [passwordForm addSecureField:@"again" label:LFText(@"password.again")
                                help:LFText(@"password.againHelp") remedy:LFText(@"password.againRemedy")];
        passwordPane = [[LMSetupFormPane alloc] initWithForm:passwordForm];
    }
    // The last question. Its way forward says what it does: it makes the
    // account, and nothing was made before it.
    LMSetupPage *page = [self page:LFPassword text:LFPassword shape:4 icon:LMIconLock];
    page->body = [passwordPane retain];
    page->focus = [[passwordForm fieldForKey:@"password"] retain];
    page->primary = [LFText(@"password.create") copy];
    page->leading = [LFText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)stopPage {
    LMSetupPage *page = [self page:stop text:stop shape:3 icon:LMIconWarning];
    page->tone = LMSetupToneStopped;
    [note release];
    note = [[LMSetupNote alloc] initWithHeading:LFText(@"stop.next")
                                           text:LFText([stop stringByAppendingString:@".next"])];
    [note setAction:LFText(@"action.saveDetails") target:self selector:@selector(saveDetails:)];
    page->body = [note retain];
    page->primary = [LFText(stopStep ? @"stop.zone.choose" : @"action.tryAgain") copy];
    return page;
}

- (void)stopWith:(NSString *)words step:(NSString *)step {
    [stop autorelease]; stop = [words copy];
    [stopStep autorelease]; stopStep = [step copy];
    [self present:[self stopPage] forward:YES];
}

// The time zone the computer was set up with.
- (NSString *)keptZone {
    NSString *link = LFEnvironment("LUMEN_FIRST_START_LOCALTIME") ?: @"/etc/localtime";
    return LFZoneFromLink([[NSFileManager defaultManager] pathContentOfSymbolicLinkAtPath:link]);
}

// The time zone to ask about. An estimate from the connection comes first.
// Without one, and the flow never waits for one, the zone the computer was
// set up with is offered in its place, and the page says that is what it is.
- (void)offerZone {
    [zoneStep setCountry:LFCountryForLayout(places, LFEnvironment("XKB_DEFAULT_LAYOUT"))];
    if (zoneOffered) return;
    zoneOffered = YES;
    if ([zoneStep estimate]) return;
    NSString *kept = [self keptZone];
    // A zone that belongs to no country, such as UTC, was nobody's choice.
    if (!kept || ![places countryOfZone:kept]) return;
    // An answer that arrives from now on would change the page under the person.
    [zoneStep stop];
    [zoneStep setPlaces:places locale:locale words:LFTimeZoneWords(YES)];
    [zoneStep offerEstimate:kept];
}

- (void)show:(NSString *)identifier forward:(BOOL)forward {
    // The shared steps decide which of their pages to show, and show it through present:forward:.
    if ([identifier isEqual:LFInternet]) { [connect enter:forward]; return; }
    if ([identifier isEqual:LFPlace]) {
        if (![places count]) {
            // Without the table of places there is nothing to choose from, and
            // no way past the page. The computer keeps its time zone.
            [zone autorelease];
            zone = [([self keptZone] ?: @"Etc/UTC") copy];
            [self show:LFStepFrom(LFPlace, forward ? 1 : -1, [connect isOnline]) forward:forward];
            return;
        }
        [self offerZone];
        [zoneStep enter:forward];
        return;
    }
    [self present:[identifier isEqual:LFHello] ? [self helloPage]
        : [identifier isEqual:LFName] ? [self namePage] : [self passwordPage] forward:forward];
}

- (void)present:(LMSetupPage *)page forward:(BOOL)forward {
    BOOL first = [flow page] == nil;
    [flow setBusy:NO];
    [flow present:page forward:forward animated:!first];
    [self trace:page->identifier];
}

- (void)advanceFrom:(NSString *)step { [self show:LFStepFrom(step, 1, [connect isOnline]) forward:YES]; }
- (void)backFrom:(NSString *)step { [self show:LFStepFrom(step, -1, [connect isOnline]) forward:NO]; }

// Actions

- (void)stopAdvancing {
    [advanceTimer invalidate]; advanceTimer = nil;
    if (!advancing) return;
    advancing = NO;
    [flow setBusy:NO];
    [self advanceFrom:LFHello];
}
- (void)advanceTimedOut:(NSTimer *)timer {
    advanceTimer = nil;
    [self stopAdvancing];
}

- (void)setupFlow:(LMSetupFlow *)sender perform:(LMSetupAction)action {
    if (finishing || leaving) return;
    NSString *at = [flow page]->identifier;
    BOOL leading = action == LMSetupActionLeading;
    if ([connect owns:[flow page]]) {
        [connect perform:action];
    } else if ([zoneStep owns:[flow page]]) {
        [zoneStep perform:action];
    } else if ([flow page]->tone == LMSetupToneStopped) {
        if (stopStep) {
            [self show:stopStep forward:NO];
        } else if ([stop isEqual:LFStopUnavailable]) {
            [flow setBusy:YES];
            [note setWaiting:LFText(@"stop.checking")];
            [self askStatus:LFAskedToTryAgain];
        } else {
            // The answers stand. Only making the account is tried again.
            [self finish];
        }
    } else if (leading) {
        [self backFrom:at];
    } else if ([at isEqual:LFHello]) {
        // A cable may have been plugged in since the app opened. The answer
        // is worth a moment, and no more than that.
        advancing = YES;
        [flow setBusy:YES];
        [connect check];
        advanceTimer = [NSTimer scheduledTimerWithTimeInterval:LFSeconds("LUMEN_FIRST_START_CHECK_LIMIT", 4)
            target:self selector:@selector(advanceTimedOut:) userInfo:nil repeats:NO];
    } else if ([at isEqual:LFName]) {
        [nameForm submit:nil];
    } else if ([at isEqual:LFPassword]) {
        [passwordForm submit:nil];
    }
}

// Forms

- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"name"]) return [LMAccountPlainName(value) length] > 0;
    if ([key isEqual:@"login"]) return LMAccountLoginIsValid(value, taken);
    if ([key isEqual:@"password"]) return LMAccountPasswordIsValid(value);
    if ([key isEqual:@"again"]) return [value isEqual:[form stringForKey:@"password"]];
    return YES;
}

- (void)form:(LMForm *)form didChangeValueForKey:(NSString *)key {
    // What was said about the last answer no longer applies to this one.
    [said setStatus:nil attention:NO];
    said = nil;
    if (form != nameForm || ![key isEqual:@"name"] || [form fieldForKey:@"login"]) return;
    BOOL named = [LMAccountPlainName([form stringForKey:@"name"]) length] > 0;
    [form setHelp:named ? LFFormat(@"name.help", [self proposedLogin]) : LFText(@"name.helpEmpty") forKey:@"name"];
}

- (void)submitForm:(LMForm *)form {
    if (form == nameForm) {
        [name autorelease];
        name = [LMAccountPlainName([form stringForKey:@"name"]) copy];
        [login autorelease];
        login = [([form fieldForKey:@"login"] ? [form stringForKey:@"login"] : [self proposedLogin]) copy];
        [self advanceFrom:LFName];
    } else if (form == passwordForm) {
        [self finish];
    }
}

// The shared steps

- (NSArray *)connectStep:(LMConnectStep *)step commandFor:(NSString *)action {
    // The helper saves a network joined here for everyone who will use the computer.
    return LFAsk(@"network", action);
}

- (void)findZone {
    if ([connect isOnline] && !zoneOffered) [zoneStep lookUp:LFAsk(@"zone", nil)];
}

- (void)connectStepDidCheck:(LMConnectStep *)step {
    // Asked as soon as there is a connection, so the answer is usually there
    // before anyone reaches the page it is for.
    [self findZone];
    if (advancing) [self stopAdvancing];
}

- (void)setupStep:(id)step present:(LMSetupPage *)page forward:(BOOL)forward {
    [self present:page forward:forward];
}

- (void)setupStep:(id)step finished:(LMSetupStepOutcome)outcome {
    NSString *at = step == connect ? LFInternet : LFPlace;
    if (outcome == LMSetupStepBack) {
        [self backFrom:at];
        return;
    }
    if (step == connect) {
        [self findZone];
    } else {
        [zone autorelease];
        zone = [[zoneStep zone] copy];
    }
    [self advanceFrom:at];
}

- (void)setupStep:(id)step heard:(NSDictionary *)report { [self note:report]; }

// Whether first start is still due

- (LMHelper *)run:(NSString *)label command:(NSArray *)command input:(NSData *)input {
    LMHelper *task = [[LMHelper alloc] initWithName:label delegate:self];
    if ([task launch:command input:input]) return task;
    [task release];
    return nil;
}

- (void)statusEnded {
    [statusTimer invalidate]; statusTimer = nil;
    [statusTask abandon:YES];
    [statusTask release]; statusTask = nil;
    LFStatus status = LFStatusFrom(statusReports);
    if (asked == LFAskedAfterFailure) {
        [self showFailure:[LFFailure failureForCode:failed status:status]];
    } else if (status == LFStatusDone) {
        // Somebody has an account. The sign-in screen is what this computer needs.
        [self leave:@"left"];
    } else if (status == LFStatusUnknown) {
        if (finishing) return;
        if ([stop isEqual:LFStopUnavailable] && [flow page]->tone == LMSetupToneStopped) {
            [flow setBusy:NO];
            [note setStatus:LFText(@"stop.still") attention:YES];
        } else {
            [self stopWith:LFStopUnavailable step:nil];
        }
    } else if (asked == LFAskedToTryAgain) {
        [self show:LFHello forward:NO];
    }
}
- (void)statusTimedOut:(NSTimer *)timer {
    statusTimer = nil;
    [statusReports removeAllObjects];
    [self statusEnded];
}

- (void)askStatus:(LFAsked)purpose {
    // An answer still on its way was to an earlier question, and may be older
    // than what has happened since.
    [statusTimer invalidate]; statusTimer = nil;
    [statusTask abandon:YES];
    [statusTask release]; statusTask = nil;
    asked = purpose;
    [statusReports removeAllObjects];
    statusTask = [self run:@"status" command:LFAsk(@"status", nil) input:nil];
    if (!statusTask) { [self statusEnded]; return; }
    // The asker gives up after half a minute by itself. This is for one that cannot.
    statusTimer = [NSTimer scheduledTimerWithTimeInterval:LFSeconds("LUMEN_FIRST_START_STATUS_LIMIT", 40)
        target:self selector:@selector(statusTimedOut:) userInfo:nil repeats:NO];
}

// Making the account

// The line under the answer, on whichever page asked for the account.
- (void)wait:(NSString *)reason {
    if ([flow page]->tone == LMSetupToneStopped) [note setWaiting:reason];
    else [passwordPane setWaiting:reason];
}

- (void)finish {
    if (finishing || leaving) return;
    NSData *request = LFFinishRequest(name, login, [passwordForm stringForKey:@"password"], zone);
    finishing = YES;
    [flow setBusy:YES];
    [[power button] setEnabled:NO];
    [power setHint:nil attention:NO];
    [self wait:LFText(@"finish.making")];
    [self trace:[[flow page]->identifier stringByAppendingString:@" working"]];
    [finishReports removeAllObjects];
    [failed release]; failed = nil;
    finishTask = request ? [self run:@"finish" command:LFAsk(@"finish", nil) input:request] : nil;
    if (!finishTask) {
        failed = [(request ? @"unavailable" : @"bad-request") copy];
        [self askStatus:LFAskedAfterFailure];
        return;
    }
    NSTimeInterval limit = LFSeconds("LUMEN_FIRST_START_LIMIT", 180);
    limitTimer = [NSTimer scheduledTimerWithTimeInterval:limit target:self selector:@selector(finishTimedOut:)
                                                userInfo:nil repeats:NO];
    slowTimer = [NSTimer scheduledTimerWithTimeInterval:MIN(10, limit / 2) target:self selector:@selector(finishIsSlow:)
                                               userInfo:nil repeats:NO];
}

- (void)finishIsSlow:(NSTimer *)timer {
    slowTimer = nil;
    BOOL made = NO;
    for (NSDictionary *report in finishReports) made = made || [[report objectForKey:@"event"] isEqual:@"finished"];
    if (!made) [self wait:LFText(@"finish.slow")];
}

- (void)finishEnded:(NSString *)code {
    [limitTimer invalidate]; limitTimer = nil;
    [slowTimer invalidate]; slowTimer = nil;
    [finishTask abandon:[code isEqual:LFCodeSlow]];
    [finishTask release]; finishTask = nil;
    if (!code) { [self leave:@"signed-in"]; return; }
    [failed autorelease];
    failed = [code copy];
    [self note:[NSDictionary dictionaryWithObjectsAndKeys:@"failed", @"event", code, @"code", @"finish", @"asked", nil]];
    if (!LFFinishNeedsStatus(code)) [self leave:@"left"];
    else [self askStatus:LFAskedAfterFailure];
}
- (void)finishTimedOut:(NSTimer *)timer {
    limitTimer = nil;
    [self finishEnded:LFCodeSlow];
}

- (void)showFailure:(LFFailure *)failure {
    if (failure->exits) { [self leave:@"left"]; return; }
    finishing = NO;
    [flow setBusy:NO];
    [[power button] setEnabled:YES];
    [passwordPane setWaiting:nil];
    [note setWaiting:nil];
    if (failure->stop) {
        BOOL again = [stop isEqual:failure->stop] && [flow page]->tone == LMSetupToneStopped;
        if (again) [note setStatus:LFText(@"stop.still") attention:YES];
        else [self stopWith:failure->stop step:failure->step];
        [self trace:[NSString stringWithFormat:@"%@ failed %@", failure->stop, failure->code]];
        return;
    }
    BOOL aboutName = [failure->step isEqual:LFName];
    if (failure->signInName) {
        // The name that was turned down is shown, and not offered or accepted again.
        if (login) [taken addObject:login];
        [[self loginField] setStringValue:login ?: @""];
        refusedLogin = YES;
    }
    if (![[flow page]->identifier isEqual:failure->step]) [self show:failure->step forward:NO];
    // A password that was turned down is chosen again from its first field.
    else if (!aboutName) [window makeFirstResponder:[passwordForm fieldForKey:@"password"]];
    said = aboutName ? namePane : passwordPane;
    [said setStatus:LFText(failure->sentence) attention:YES];
    [self trace:[NSString stringWithFormat:@"%@ failed %@", failure->step, failure->code]];
}

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    NSString *event = [report objectForKey:@"event"];
    if (![event isKindOfClass:[NSString class]]) return;
    if (task == statusTask) {
        [statusReports addObject:report];
        [self note:report];
    } else if (task == finishTask) {
        [finishReports addObject:report];
        [self note:report];
        if ([event isEqual:@"finished"]) [self wait:LFText(@"finish.signingIn")];
        // The desktop starts once this app has gone, so it goes at once.
        else if ([event isEqual:@"signed-in"]) [self finishEnded:nil];
    }
}

- (void)task:(LMHelper *)task finished:(int)status {
    if (task == statusTask) [self statusEnded];
    else if (task == finishTask) [self finishEnded:LFFinishCode(finishReports)];
}

// Turning the computer off. The sign-in screen asks for a second press, and
// so does this: nothing is lost by it but the answers so far.

static NSArray *LFShutDownCommand(void) {
    // Asked of the system as the sign-in screen asks: nothing is told to
    // other sessions, because there are none. A test names a stand-in.
    return [NSArray arrayWithObjects:LFEnvironment("LUMEN_FIRST_START_SHUTDOWN") ?: @"/usr/bin/systemctl",
                                     @"poweroff", @"--no-wall", @"--no-ask-password", nil];
}

- (void)confirmExpired:(NSTimer *)timer {
    confirmTimer = nil;
    [power setHint:nil attention:NO];
}

- (void)shutDownFailed {
    [flow setBusy:NO];
    [[power button] setEnabled:YES];
    [power setHint:LFText(@"power.failed") attention:YES];
}

- (void)shutDownEnded:(NSNotification *)notification {
    NSTask *task = [notification object];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:task];
    BOOL refused = [task terminationStatus] != 0;
    [shuttingDown autorelease]; shuttingDown = nil;
    // Once it is agreed to, the page stays as it is until the screen goes dark.
    if (refused) [self shutDownFailed];
}

- (void)shutDown:(id)sender {
    if (finishing || leaving || shuttingDown) return;
    if (!confirmTimer) {
        [power setHint:LFText(@"power.confirm") attention:NO];
        confirmTimer = [NSTimer scheduledTimerWithTimeInterval:LMTimePowerConfirm / 1000.0 target:self
            selector:@selector(confirmExpired:) userInfo:nil repeats:NO];
        return;
    }
    [confirmTimer invalidate]; confirmTimer = nil;
    [power setHint:nil attention:NO];
    [flow setBusy:YES];
    [[power button] setEnabled:NO];
    NSArray *command = LFShutDownCommand();
    shuttingDown = [NSTask new];
    [shuttingDown setLaunchPath:[command objectAtIndex:0]];
    [shuttingDown setArguments:[command subarrayWithRange:NSMakeRange(1, [command count] - 1)]];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(shutDownEnded:)
        name:NSTaskDidTerminateNotification object:shuttingDown];
    @try {
        [shuttingDown launch];
    } @catch (NSException *problem) {
        [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:shuttingDown];
        [shuttingDown release]; shuttingDown = nil;
        [self shutDownFailed];
    }
}

// The report someone can pass on. Nobody has a home folder yet and no drive
// can be reached, so there is nowhere to choose: it is kept on the computer,
// where the next start and whoever helps can find it.
- (void)saveDetails:(id)sender {
    NSString *folder = LFEnvironment("LUMEN_FIRST_START_DETAILS") ?: @"/var/tmp";
    NSString *path = [folder stringByAppendingPathComponent:LFText(@"stop.saveName")];
    BOOL saved = [LFDetails(events) writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    // Whoever helps reads it from an account of their own. It holds nothing typed here.
    if (saved) chmod([path fileSystemRepresentation], 0644);
    // The page that offered it says what became of it. That page may be the shared step's.
    LMSetupNote *offered = [[sender superview] isKindOfClass:[LMSetupNote class]] ? (LMSetupNote *)[sender superview] : note;
    [offered setStatus:saved ? LFFormat(@"stop.saved", path) : LFText(@"stop.saveFailed") attention:!saved];
}
@end

// The shared steps need every one of their roles. Asked by the tests: it
// needs no display, and says which words are missing.
static int LFCheckWords(void) {
    NSArray *missing = [LMSetupWordsMissing(LFConnectWords(), [LMConnectStep roles]) arrayByAddingObjectsFromArray:
        [LMSetupWordsMissing(LFTimeZoneWords(NO), [LMTimeZoneStep roles]) arrayByAddingObjectsFromArray:
            LMSetupWordsMissing(LFTimeZoneWords(YES), [LMTimeZoneStep roles])]];
    for (NSString *role in missing) fprintf(stderr, "No words for %s\n", [role UTF8String]);
    if (![missing count]) printf("First start gives every shared step its words\n");
    return [missing count] ? 1 : 0;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // A helper that exits early must not take the app with it.
    signal(SIGPIPE, SIG_IGN);
    if (argc > 1 && !strcmp(argv[1], "--check-words")) return LFCheckWords();
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LFController *controller = [LFController new];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 0;
}
