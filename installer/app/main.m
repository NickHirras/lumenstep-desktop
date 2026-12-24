// SPDX-License-Identifier: GPL-2.0-or-later
// Install LumenStep. The app asks one question per page and changes nothing
// itself: the install engine, run through sudo, does the work, and only after
// the confirmation page. See docs/installer.md.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <fcntl.h>
#import <signal.h>
#import <sys/eventfd.h>
#import <sys/file.h>
#import <unistd.h>
#import "../../kit/LumenUtility.inc"
#import "../../kit/LumenForm.inc"
#import "../../kit/LumenProgress.inc"
#import "../../kit/LumenSetup.inc"
#import "../../kit/LumenHelper.inc"
#import "../../kit/LumenMenu.h"
#import "LIModel.h"
#import "LIUpdate.h"
#import "LIViews.inc"
#import "LIUpdater.inc"

// The pages people move through in order. Others branch off these.
static NSString *const LIWelcome = @"welcome", *const LILanguage = @"language", *const LIKeyboard = @"keyboard",
    *const LIInternet = @"internet", *const LIName = @"name", *const LIPassword = @"password",
    *const LIPlace = @"place", *const LIDriveStep = @"drive", *const LIHowStep = @"how",
    *const LIShareStep = @"share", *const LIConfirmStep = @"confirm";
static NSString *const LIChecking = @"checking", *const LIWifiPassword = @"internet.password",
    *const LIOffline = @"internet.none", *const LIInstalling = @"installing", *const LIDone = @"done";
// The time zone question when there is an estimate to confirm. LIPlace asks for a town.
static NSString *const LIPlaceGuess = @"place.guess";
// A list is for choosing from. More matches than this means the search needs another letter.
static const NSUInteger LIPlaceLimit = 40;
// How often the Wi-Fi page looks for a cable that was just plugged in.
static const NSTimeInterval LICablePoll = 4;
// Not a page: after the drives are checked again, ask once more whether the
// other system can make room.
static NSString *const LIKeeping = @"how.keep";

static NSString *LIEnvironment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}

// The engine runs as root through sudo. Tests point these at stand-ins.
static NSArray *LIEngineCommand(NSString *action) {
    return [LMHelper commandFromEnvironment:"LUMEN_INSTALLER_ENGINE" standard:[NSArray arrayWithObjects:
        @"/usr/bin/sudo", @"-n", @"/usr/lib/lumenstep/installer/engine", nil] action:action];
}
static NSArray *LINetworkCommand(NSString *action) {
    return [LMHelper commandFromEnvironment:"LUMEN_INSTALLER_NETWORK"
        standard:[NSArray arrayWithObject:@"/usr/lib/lumenstep/installer/network"] action:action];
}

static NSString *LIRead(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}
// For the system's own tables, which report no size and are read to their end.
static NSString *LIReadAll(NSString *path) {
    NSData *data = [[NSFileHandle fileHandleForReadingAtPath:path] readDataToEndOfFile];
    return [[[NSString alloc] initWithData:data ?: [NSData data] encoding:NSUTF8StringEncoding] autorelease] ?: @"";
}

// The window's content: the flow, below the header the session draws.
@interface LIRoot : NSView {
    NSView *flow;
    CGFloat header;
}
- (void)setFlow:(NSView *)view header:(CGFloat)height;
@end
@implementation LIRoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) setFill];
    NSRectFill(dirty);
}
- (void)setFlow:(NSView *)view header:(CGFloat)height {
    flow = view;
    header = height;
    [self addSubview:view];
    [self resizeSubviewsWithOldSize:NSZeroSize];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    NSRect b = [self bounds];
    [flow setFrame:NSMakeRect(0, header, NSWidth(b), MAX(1, NSHeight(b) - header))];
}
@end

// One instance. Opening the app again shows the window of the one that runs,
// which matters when its window was closed while it installs.
static int LIWakeFD = -1;
static void LIWake(int signal) {
    uint64_t one = 1;
    if (LIWakeFD >= 0 && write(LIWakeFD, &one, sizeof one) < 0) {}
}
static BOOL LIClaimInstance(void) {
    NSString *runtime = LIEnvironment("XDG_RUNTIME_DIR");
    if (!runtime) return YES;
    int fd = open([[runtime stringByAppendingPathComponent:@"lumenstep-installer.lock"] fileSystemRepresentation],
        O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (fd < 0) return YES;
    if (flock(fd, LOCK_EX | LOCK_NB) == 0) {
        char text[32];
        int length = snprintf(text, sizeof text, "%ld\n", (long)getpid());
        if (ftruncate(fd, 0) < 0 || pwrite(fd, text, length, 0) < 0) {}
        return YES;   // Held until exit.
    }
    char text[32] = {0};
    if (pread(fd, text, sizeof text - 1, 0) > 0 && atol(text) > 1) kill((pid_t)atol(text), SIGUSR1);
    close(fd);
    return NO;
}

@interface LIController : NSObject <LMSetupFlowDelegate, LMHelperDelegate, LMFormDelegate, RunLoopEvents,
                                    LIUpdaterOwner> {
    GSTheme *theme;
    LMUtilityWindow *window;
    LMSetupFlow *flow;
    LIAnswers *answers;
    NSArray *languages, *keyboards;
    LMPlaces *places;
    NSSet *taken;

    // The engine: what it found, and the installation.
    LMHelper *probeTask, *installTask;
    NSDictionary *probe;
    NSArray *drives;
    LIStop *stop;                // Why the flow cannot go on, or nil.
    NSString *afterProbe;        // The page to show once the drives are known.
    NSMutableArray *events;
    NSMutableDictionary *failures;   // The code each helper last failed with, by name.
    LMActivity *activity;
    double fraction;
    BOOL probed, started, installing, installed;
    NSString *driveState;   // What a failed installation knows about the drive.

    // The network.
    LMHelper *statusTask, *scanTask, *joinTask;
    NSArray *networks;
    NSString *network, *rejected, *statusPurpose;
    BOOL online, wifi, cable, connectionShown;
    NSTimer *cableTimer;

    // The time zone: an estimate from the connection, when there is one.
    LMHelper *zoneTask;
    NSString *guess;
    int zoneTries;
    NSTimer *clockTimer;
    LIClock *clockBody;
    BOOL placeChosen, placeSearching;

    // Page bodies live as long as the app, so answers survive Back.
    LMSetupChooser *languageBody, *keyboardBody, *internetBody, *placeBody, *driveBody, *howBody, *shareBody;
    LISplit *splitBody;
    NSString *how;   // "keep" or "replace" for a drive that holds another system, once chosen.
    LMForm *nameForm, *passwordForm, *wifiForm;
    LIFormPane *wifiPane;
    LIProgress *progressBody;
    LIConfirm *confirmBody;
    LMSetupNote *note;
    NSButton *changeLogin;
    NSTask *shuttingDown;

    // A newer installer: see LIUpdater.inc.
    LIUpdater *updater;
    BOOL awaitingUpdate;   // The flow is held for the check's answer.
    BOOL justUpdated;      // This app reopened after an update.
}
- (void)show:(NSString *)identifier forward:(BOOL)forward;
- (void)showWindow:(id)sender;
- (void)startProbe;
- (void)probeFinished;
- (void)checkStatus:(NSString *)purpose;
- (void)statusFinished;
- (void)showConnection;
- (NSDictionary *)networkNamed:(NSString *)name;
- (void)findZone;
- (LMHelper *)run:(NSString *)name command:(NSArray *)command input:(NSData *)input;
- (void)keep:(NSTimer **)timer every:(NSTimeInterval)seconds calling:(SEL)selector while:(BOOL)wanted;
- (void)startScan;
- (void)scanFinished;
- (void)connect;
- (void)join:(NSString *)password;
- (void)joinFinished:(BOOL)joined;
- (void)keepOther;
- (void)install;
- (void)shutDown;
- (void)shutDownWith:(NSArray *)command;
- (void)resumeWith:(NSDictionary *)kept;
- (NSString *)stepFrom:(NSString *)step by:(NSInteger)direction;
- (void)pastInternet;
@end

@implementation LIController

// Launch

- (void)loadTheme {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *beside = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme", @"/theme/Lumen.theme",
        [beside stringByAppendingPathComponent:@"Lumen.theme"], nil];
    for (NSString *path in candidates) {
        if (![path length] || ![files fileExistsAtPath:path]) continue;
        GSTheme *found = [GSTheme loadThemeNamed:path];
        if (!found || ![NSStringFromClass([found class]) isEqual:@"LumenTheme"]) continue;
        theme = [found retain];
        [GSTheme setTheme:theme];
        return;
    }
}

// Zones are named in the language being installed: "en_US" from "en_US.UTF-8".
- (NSString *)locale {
    return [[(answers->language ?: @"") componentsSeparatedByString:@"."] objectAtIndex:0];
}

// The installer brings its own table of towns: one that updated itself may be
// newer than the desktop on the USB drive, which may have none. A test names
// its own, and a build run in place uses the desktop's.
- (void)loadPlaces {
    NSString *own = @"/usr/lib/lumenstep/installer/places.tsv";
    BOOL carried = !LIEnvironment("LUMEN_PLACES") && [[NSFileManager defaultManager] isReadableFileAtPath:own];
    [places release];
    places = [[LMPlaces alloc] initWithTable:LIRead(carried ? own : LMPlacesTable()) locale:[self locale]];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self loadTheme];
    LISetDisc(LIStartedFromDisc(LIReadAll(LIEnvironment("LUMEN_INSTALLER_MOUNTS") ?: @"/proc/mounts")));
    answers = [LIAnswers new];
    events = [NSMutableArray new];
    failures = [NSMutableDictionary new];
    languages = [LILanguages() retain];
    if ([languages count]) answers->language = [((LIChoice *)[languages objectAtIndex:0])->group copy];
    keyboards = [LIKeyboards(LIRead(@"/usr/share/X11/xkb/rules/evdev.lst")) retain];
    [self loadPlaces];
    taken = [LILoginsTaken(LIRead(@"/etc/passwd"), LIRead(@"/etc/group")) retain];
    NSString *layout = LIEnvironment("XKB_DEFAULT_LAYOUT") ?: @"us", *variant = LIEnvironment("XKB_DEFAULT_VARIANT");
    // A session with two layouts names them together. The first is the one in use.
    layout = [[layout componentsSeparatedByString:@","] objectAtIndex:0];
    variant = [[(variant ?: @"") componentsSeparatedByString:@","] objectAtIndex:0];
    answers->keyboard = [([variant length] ? [NSString stringWithFormat:@"%@:%@", layout, variant] : layout) copy];
    updater = [[LIUpdater alloc] initWithOwner:self];
    // After an update the app reopens where it closed, with the answers so far.
    NSDictionary *kept = LIResumeAnswers(LIEnvironment("LUMEN_INSTALLER_RESUME"));
    unsetenv("LUMEN_INSTALLER_RESUME");
    if (kept) [self resumeWith:kept];

    // The standard menus are all this app has. It needs none of its own.
    NSMenu *own = LMUtilityMenu(LIText(@"app.name"), @"", YES);
    [[NSApp mainMenu] removeItemAtIndex:[[NSApp mainMenu] indexOfItemWithSubmenu:own]];
    CGFloat header = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect content = NSMakeRect(0, 0, LMLayoutSetupWidth, LMLayoutSetupHeight + header);
    window = [[LMUtilityWindow alloc] initWithContentRect:content
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:LIText(@"app.name")];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    LIRoot *root = [[[LIRoot alloc] initWithFrame:content] autorelease];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:root];
    [LMHeaderClass() attachTo:root title:LIText(@"app.name")];
    flow = [[LMSetupFlow alloc] initWithFrame:NSZeroRect delegate:self];
    [root setFlow:flow header:header];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutSetupMinHeight + header)];
    [window restoreUtilityGeometry:nil];
    [window center];

    [[LMLifetime shared] handleTerminationOnMainThread];
    struct sigaction wake = {0};
    wake.sa_handler = LIWake;
    wake.sa_flags = SA_RESTART;
    sigemptyset(&wake.sa_mask);
    LIWakeFD = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (LIWakeFD >= 0 && sigaction(SIGUSR1, &wake, NULL) == 0)
        [[NSRunLoop mainRunLoop] addEvent:(void *)(intptr_t)LIWakeFD type:ET_RDESC
                                  watcher:self forMode:NSDefaultRunLoopMode];

    if (justUpdated) afterProbe = [[self stepFrom:LIUpdateStep by:1] copy];
    [self show:justUpdated ? LIChecking : LIWelcome forward:YES];
    [window makeKeyAndOrderFront:nil];
    // Look at the drives while the welcome page is read. Nothing is changed.
    [self startProbe];
    [self checkStatus:nil];
}

- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    uint64_t count;
    if ((intptr_t)data == LIWakeFD && read(LIWakeFD, &count, sizeof count) > 0) [self showWindow:nil];
}

- (void)showWindow:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
}

// Quitting half way through would leave a drive that cannot start.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
    if (installing || [updater isUpdating]) {
        [self showWindow:nil];
        return NSTerminateCancel;
    }
    [updater stop];
    [probeTask abandon:YES];
    [statusTask abandon:YES];
    [scanTask abandon:YES];
    [joinTask abandon:YES];
    [zoneTask abandon:YES];
    return NSTerminateNow;
}
- (BOOL)lumenValidateSessionExit { return !installing && ![updater isUpdating]; }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return NO; }

- (void)trace:(NSString *)identifier {
    // Where the flow is, for the automated tests that drive it.
    NSString *runtime = LIEnvironment("XDG_RUNTIME_DIR");
    if (runtime) [[identifier stringByAppendingString:@"\n"]
        writeToFile:[runtime stringByAppendingPathComponent:@"lumenstep-installer.page"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// Order

- (BOOL)skips:(NSString *)step {
    if ([step isEqual:LILanguage]) return [languages count] < 2;
    if ([step isEqual:LIInternet]) return online;
    if ([step isEqual:LIUpdateStep]) return ![updater offers];
    // Only a drive that holds another system raises the question of keeping it,
    // and only more than one way to share raises the question of how.
    if ([step isEqual:LIHowStep]) return ![answers->drive->systems count];
    if ([step isEqual:LIShareStep]) return !answers->share || [[answers->share choices] count] < 2;
    return NO;
}

- (NSString *)stepFrom:(NSString *)step by:(NSInteger)direction {
    NSArray *steps = [NSArray arrayWithObjects:LIWelcome, LILanguage, LIKeyboard, LIInternet, LIUpdateStep, LIName,
        LIPassword, LIPlace, LIDriveStep, LIHowStep, LIShareStep, LIConfirmStep, nil];
    NSInteger at = (NSInteger)[steps indexOfObject:step];
    if (at == NSNotFound) return LIWelcome;
    for (at += direction; at >= 0 && at < (NSInteger)[steps count]; at += direction) {
        if (![self skips:[steps objectAtIndex:at]]) return [steps objectAtIndex:at];
    }
    return step;
}

- (void)advanceFrom:(NSString *)step { [self show:[self stepFrom:step by:1] forward:YES]; }
- (void)backFrom:(NSString *)step { [self show:[self stepFrom:step by:-1] forward:NO]; }

// Pages

- (LMSetupPage *)page:(NSString *)identifier text:(NSString *)prefix shape:(NSInteger)shape icon:(NSInteger)icon {
    NSString *messageKey = [prefix stringByAppendingString:@".message"], *message = LIText(messageKey);
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:identifier
        title:LIText([prefix stringByAppendingString:@".title"])
        message:[message isEqual:messageKey] ? nil : message];
    page->shape = shape;
    page->icon = icon;
    return page;
}

- (LMSetupPage *)question:(NSString *)identifier shape:(NSInteger)shape icon:(NSInteger)icon body:(NSView *)body {
    LMSetupPage *page = [self page:identifier text:identifier shape:shape icon:icon];
    page->body = [body retain];
    page->primary = [LIText(@"action.continue") copy];
    page->leading = [LIText(@"action.back") copy];
    return page;
}

- (LMOption *)optionFor:(LIChoice *)choice {
    LMOption *option = [LMOption optionWithKey:choice->key title:choice->title detail:nil];
    option->note = [choice->note copy];
    option->terms = [choice->terms copy];
    return option;
}

- (NSArray *)optionsFor:(NSArray *)choices {
    NSMutableArray *options = [NSMutableArray array];
    for (LIChoice *choice in choices) [options addObject:[self optionFor:choice]];
    return options;
}

- (LMForm *)newForm {
    LMForm *form = [[LMForm alloc] initWithFrame:NSZeroRect title:@"" action:@"" resultExample:nil delegate:self];
    [form setHosted:YES];
    return form;
}

- (LMSetupNote *)noteWithHeading:(NSString *)heading text:(NSString *)text details:(BOOL)details {
    [note release];
    note = [[LMSetupNote alloc] initWithHeading:heading text:text];
    if (details) [note setAction:LIText(@"action.saveDetails") target:self selector:@selector(saveDetails:)];
    return note;
}

- (LMSetupPage *)welcomePage {
    LMSetupPage *page = [self page:LIWelcome text:LIWelcome shape:5 icon:LMIconStar];
    page->body = [[LISteps alloc] initWithFrame:NSZeroRect];
    page->primary = [LIText(@"welcome.install") copy];
    page->secondary = [LIText(@"welcome.explore") copy];
    return page;
}

- (LMSetupPage *)checkingPage {
    // The first page of an app that reopened after an update says so, once.
    LMSetupPage *page = [self page:LIChecking text:justUpdated ? @"update.done" : LIChecking
                             shape:1 icon:LMIconComputer];
    justUpdated = NO;
    LMSetupWaiting *waiting = [[LMSetupWaiting alloc] initWithFrame:NSZeroRect];
    [waiting setReason:LIText(@"checking.working") working:YES];
    page->body = waiting;
    return page;
}

- (LMSetupPage *)languagePage {
    if (!languageBody) {
        languageBody = [[LMSetupChooser alloc] initWithName:LIText(@"language.list") searchable:NO compact:YES];
        [[languageBody picker] setTarget:self changed:@selector(languageChanged:)];
        NSString *current = ((LIChoice *)[languages objectAtIndex:0])->key;
        for (LIChoice *language in languages) if ([language->group isEqual:answers->language]) current = language->key;
        [languageBody setOptions:[self optionsFor:languages] selected:current];
    }
    LMSetupPage *page = [self question:LILanguage shape:6 icon:LMIconStar body:languageBody];
    page->focus = [[[languageBody picker] list] retain];
    return page;
}

- (void)languageChanged:(LMOptionPicker *)picker {
    for (LIChoice *language in languages) {
        if (![language->key isEqual:[picker selectedKey]]) continue;
        [answers->language autorelease];
        answers->language = [language->group copy];
        LIUseLanguage(language->key);
    }
    // Pages made so far speak the old language. Their answers were defaults.
    [keyboardBody release]; keyboardBody = nil;
    [placeBody release]; placeBody = nil;
    [clockBody release]; clockBody = nil;
    placeChosen = placeSearching = NO;
    [self loadPlaces];
    [driveBody release]; driveBody = nil;
    [howBody release]; howBody = nil;
    [shareBody release]; shareBody = nil; splitBody = nil;
    [internetBody release]; internetBody = nil;
    [nameForm release]; nameForm = nil; changeLogin = nil;
    [passwordForm release]; passwordForm = nil;
    LMSetupPage *page = [flow page];
    [page->primary autorelease]; page->primary = [LIText(@"action.continue") copy];
    [page->leading autorelease]; page->leading = [LIText(@"action.back") copy];
    [flow refreshActions];
    [window setTitle:LIText(@"app.name")];
}

- (LMSetupPage *)keyboardPage {
    if (!keyboardBody) {
        keyboardBody = [[LMSetupChooser alloc] initWithName:LIText(@"keyboard.list") searchable:YES compact:YES];
        LMOptionPicker *picker = [keyboardBody picker];
        [picker setPlaceholder:LIText(@"keyboard.search") empty:LIText(@"keyboard.empty")];
        [picker setTarget:self changed:@selector(keyboardChanged:)];
        [picker setOptions:[self optionsFor:keyboards] selected:answers->keyboard];
        if (![picker selectedOption]) {
            [answers->keyboard autorelease];
            answers->keyboard = @"us";
            [picker setOptions:[self optionsFor:keyboards] selected:answers->keyboard];
        }
        [keyboardBody setExtra:[[[LITryField alloc] initWithFrame:NSZeroRect] autorelease]];
    }
    LMSetupPage *page = [self question:LIKeyboard shape:2 icon:LMIconKeyboard body:keyboardBody];
    page->focus = [[[keyboardBody picker] searchField] retain];
    return page;
}

// The choice takes effect at once, so the field under the list tests it. The
// compositor reads the layout from its environment file when it is told to.
- (void)keyboardChanged:(LMOptionPicker *)picker {
    NSString *key = [picker selectedKey];
    if (!key || [key isEqual:answers->keyboard]) return;
    [answers->keyboard autorelease];
    answers->keyboard = [key copy];
    NSString *layout, *variant;
    LIKeyboardParts(key, &layout, &variant);
    NSString *base = LIEnvironment("LUMEN_CONFIG_ROOT") ?: LIEnvironment("XDG_RUNTIME_DIR");
    NSString *path = [base stringByAppendingPathComponent:@"input-config/environment"];
    pid_t compositor = (pid_t)[LIEnvironment("LABWC_PID") intValue];
    if (!base || compositor <= 1 || ![[NSFileManager defaultManager] fileExistsAtPath:path]) return;
    char target[PATH_MAX] = {0};
    if (readlink([[NSString stringWithFormat:@"/proc/%d/exe", (int)compositor] fileSystemRepresentation],
                 target, sizeof target - 1) <= 0) return;
    NSString *program = [[NSString stringWithUTF8String:target] lastPathComponent];
    if (![[NSSet setWithObjects:@"labwc-native", @"labwc-xwayland", @"labwc", nil] containsObject:program ?: @""]) return;
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [LIRead(path) componentsSeparatedByString:@"\n"]) {
        if ([line length] && ![line hasPrefix:@"XKB_DEFAULT_LAYOUT="] && ![line hasPrefix:@"XKB_DEFAULT_VARIANT="])
            [lines addObject:line];
    }
    [lines addObject:[@"XKB_DEFAULT_LAYOUT=" stringByAppendingString:layout]];
    [lines addObject:[@"XKB_DEFAULT_VARIANT=" stringByAppendingString:variant]];
    NSString *text = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    if ([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]) kill(compositor, SIGHUP);
}

- (LMSetupPage *)namePage {
    if (!nameForm) {
        nameForm = [self newForm];
        [nameForm addField:@"name" label:LIText(@"name.label") required:YES value:answers->name ?: @""
                      help:LIText(@"name.helpEmpty") remedy:LIText(@"name.remedy")];
        changeLogin = [nameForm addAction:LIText(@"name.change") target:self selector:@selector(changeLogin:)];
    }
    LMSetupPage *page = [self question:LIName shape:3 icon:LMIconPerson body:nameForm];
    page->focus = [[nameForm fieldForKey:@"name"] retain];
    return page;
}

- (NSString *)proposedLogin { return LILoginFromName([nameForm stringForKey:@"name"], taken); }

- (void)changeLogin:(id)sender {
    if ([nameForm fieldForKey:@"login"]) return;
    NSString *login = [LIPlainName([nameForm stringForKey:@"name"]) length] ? [self proposedLogin] : @"";
    NSTextField *field = [nameForm addField:@"login" label:LIText(@"login.label") required:YES value:login
                                       help:LIText(@"login.help") remedy:LIText(@"login.remedy")];
    [changeLogin setHidden:YES];
    [nameForm setHelp:LIText(@"name.helpEmpty") forKey:@"name"];
    [nameForm setHosted:YES];
    [window makeFirstResponder:field];
    [window recalculateKeyViewLoop];
}

- (LMSetupPage *)passwordPage {
    if (!passwordForm) {
        passwordForm = [self newForm];
        [passwordForm addSecureField:@"password" label:LIText(@"password.label")
                                help:LIText(@"password.help") remedy:LIText(@"password.remedy")];
        [passwordForm addSecureField:@"again" label:LIText(@"password.again")
                                help:LIText(@"password.againHelp") remedy:LIText(@"password.againRemedy")];
    }
    LMSetupPage *page = [self question:LIPassword shape:4 icon:LMIconLock body:passwordForm];
    page->focus = [[passwordForm fieldForKey:@"password"] retain];
    return page;
}

// Time zone

// Only a clock the network has set is worth showing as a check.
- (BOOL)clockIsSet {
    return [[NSFileManager defaultManager] fileExistsAtPath:
        LIEnvironment("LUMEN_INSTALLER_SYNCED") ?: @"/run/systemd/timesync/synchronized"];
}

// The country whose time zones are offered before anything is typed: the one
// the connection points to, or else the one the keyboard is named after.
- (NSString *)placeCountry {
    return (guess ? [places countryOfZone:guess] : nil) ?: LICountryForKeyboard(places, answers->keyboard);
}

- (LMOption *)optionForPlace:(LMPlaceChoice *)choice {
    LMOption *option = [LMOption optionWithKey:choice->key
        title:choice->wholeZone ? choice->zoneName : choice->town detail:nil];
    // A town in the country in question is known by its state. One anywhere
    // else needs its country too.
    BOOL near = [choice->code isEqual:[self placeCountry]];
    NSString *where = !choice->region ? choice->country
        : near ? choice->region : LIFormat(@"place.where", choice->region, choice->country);
    option->note = [(choice->wholeZone ? LIFormat(@"place.sameAs", choice->town)
                                       : LIFormat(@"place.town", where, choice->zoneName)) copy];
    // Kept for the line under the list, where the zone's name is never cut short.
    option->terms = [choice->zoneName copy];
    return option;
}

// What the list shows for what has been typed. Asked by the picker.
- (NSArray *)placesFor:(NSString *)typed {
    NSMutableArray *options = [NSMutableArray array];
    for (LMPlaceChoice *choice in [places choicesFor:typed near:[self placeCountry] limit:LIPlaceLimit])
        [options addObject:[self optionForPlace:choice]];
    // A town stays in sight after the search that found it is cleared.
    LMOption *chosen = [[placeBody picker] selectedOption];
    if (chosen && ![typed length]) {
        for (LMOption *option in options) if ([option->key isEqual:chosen->key]) return options;
        [options insertObject:chosen atIndex:0];
    }
    return options;
}

- (void)describePlace {
    // The zone a town keeps, in full, and the time there when it can be trusted.
    LMOption *chosen = [[placeBody picker] selectedOption];
    NSString *clock = chosen && [self clockIsSet] ? LMZoneClock(LMPlaceZone(chosen->key), nil, [self locale]) : nil;
    [placeBody setCaption:clock ? LIFormat(@"place.time", chosen->terms, clock)
                                : chosen ? LIFormat(@"place.zoneOnly", chosen->terms) : nil attention:NO];
}

- (void)tick:(NSTimer *)timer {
    NSString *at = [flow page]->identifier;
    if ([at isEqual:LIPlaceGuess]) {
        [clockBody setTime:[self clockIsSet] ? LMZoneClock(guess, nil, [self locale]) : nil
                      zone:LMZoneName(guess, [self locale])];
    } else if ([at isEqual:LIPlace] && [[placeBody picker] selectedKey]) {
        [self describePlace];
    }
}

- (LMSetupPage *)placePage {
    if (!placeBody) {
        placeBody = [[LMSetupChooser alloc] initWithName:LIText(@"place.list") searchable:YES compact:YES];
        LMOptionPicker *picker = [placeBody picker];
        [picker setPlaceholder:LIText(@"place.search") empty:LIText(@"place.empty")];
        [picker setTarget:self changed:@selector(placeChanged:)];
        [picker setSource:self options:@selector(placesFor:) hint:LIText(@"place.hint")];
    }
    LMOptionPicker *picker = [placeBody picker];
    // Until someone chooses, a country that keeps one time has one answer.
    // An estimate someone turned down is not offered again as the answer.
    if (!placeChosen) {
        NSArray *zones = guess ? nil : [places zonesInCountry:[self placeCountry]];
        LMPlaceChoice *only = [zones count] == 1 ? [places choiceForZone:[zones objectAtIndex:0]] : nil;
        if (only) [picker choose:[self optionForPlace:only]];
        else [picker setOptions:nil selected:nil];
    } else {
        [picker reload];
    }
    [self describePlace];
    LMSetupPage *page = [self question:LIPlace shape:6 icon:LMIconClock body:placeBody];
    page->focus = [[picker searchField] retain];
    return page;
}

- (void)placeChanged:(LMOptionPicker *)picker {
    placeChosen = YES;
    [self describePlace];
}

// An estimate to confirm. With the right time on show the question is one
// anyone can answer. Without it, the zone's name has to do.
- (LMSetupPage *)guessPage {
    if (!clockBody) clockBody = [[LIClock alloc] initWithFrame:NSZeroRect];
    BOOL timed = [self clockIsSet];
    [clockBody setTime:timed ? LMZoneClock(guess, nil, [self locale]) : nil zone:LMZoneName(guess, [self locale])];
    LMSetupPage *page = [self page:LIPlaceGuess text:timed ? @"place.guess" : @"place.zone" shape:6 icon:LMIconClock];
    page->body = [clockBody retain];
    page->primary = [LIText(@"action.continue") copy];
    page->leading = [LIText(@"action.back") copy];
    page->secondary = [LIText(@"place.guess.change") copy];
    return page;
}

- (void)findZone {
    if (zoneTask || guess || !online || zoneTries >= 2) return;
    zoneTries++;
    zoneTask = [self run:@"zone" command:LINetworkCommand(@"zone") input:nil];
}

- (LIDrive *)driveAt:(NSString *)path {
    for (LIDrive *drive in drives) if ([drive->path isEqual:path]) return drive;
    return nil;
}

// What was decided about a drive belongs to that drive as it was just seen.
- (void)chooseDrive:(LIDrive *)drive {
    BOOL same = drive && answers->drive && [[drive identity] isEqual:[answers->drive identity]];
    [answers->drive autorelease];
    answers->drive = [drive retain];
    [answers->share release]; answers->share = nil;
    if (!same) { [how release]; how = nil; }
    [howBody release]; howBody = nil;
    [shareBody release]; shareBody = nil; splitBody = nil;
    [driveBody setCaption:nil attention:NO];
}

- (void)listDrives {
    NSMutableArray *options = [NSMutableArray array];
    NSString *chosen = nil, *only = nil;
    NSUInteger usable = 0;
    for (LIDrive *drive in drives) {
        LMOption *option = [LMOption optionWithKey:drive->path title:drive->title detail:drive->contents];
        option->icon = LMIconDrive;
        option->disabled = drive->tooSmall;
        [options addObject:option];
        if (drive->tooSmall) continue;
        usable++;
        only = drive->path;
        // The same drive as before, if it is still what it was.
        if (answers->drive && [[drive identity] isEqual:[answers->drive identity]]) chosen = drive->path;
    }
    if (!chosen && usable == 1) chosen = only;
    [driveBody setOptions:options selected:chosen];
    [self chooseDrive:[self driveAt:chosen]];
}

- (LMSetupPage *)drivePage {
    if (!driveBody) {
        driveBody = [[LMSetupChooser alloc] initWithName:LIText(@"drive.list") searchable:NO compact:NO];
        [[driveBody picker] setTarget:self changed:@selector(driveChanged:)];
        [self listDrives];
    }
    LMSetupPage *page = [self question:LIDriveStep shape:2 icon:LMIconDrive body:driveBody];
    page->focus = [[[driveBody picker] list] retain];
    return page;
}

- (void)driveChanged:(LMOptionPicker *)picker {
    [self chooseDrive:[self driveAt:[picker selectedKey]]];
}

// A drive that already holds a system: keep it, or replace it.
- (LMSetupPage *)howPage {
    NSString *others = LIJoin(answers->drive->systems);
    if (!howBody) {
        howBody = [[LMSetupChooser alloc] initWithName:LIText(@"how.list") searchable:NO compact:NO];
        [[howBody picker] setTarget:self changed:@selector(howChanged:)];
        LMOption *keep = [LMOption optionWithKey:@"keep" title:LIFormat(@"how.keep.title", others)
                                          detail:LIText(@"how.keep.detail")];
        LMOption *replace = [LMOption optionWithKey:@"replace" title:LIFormat(@"how.replace.title", others)
                                             detail:LIFormat(@"how.replace.detail", others)];
        keep->icon = LMIconComputer;
        replace->icon = LMIconDrive;
        // Keeping what is there is the answer that loses nothing.
        [howBody setOptions:[NSArray arrayWithObjects:keep, replace, nil] selected:how ?: @"keep"];
    }
    LMSetupPage *page = [self question:LIHowStep shape:4 icon:LMIconComputer body:howBody];
    [page->title autorelease];
    page->title = [LIFormat(@"how.title", others) copy];
    page->focus = [[[howBody picker] list] retain];
    return page;
}

- (void)howChanged:(LMOptionPicker *)picker { [howBody setCaption:nil attention:NO]; }

// How the room the other system is not using is divided.
- (LMSetupPage *)sharePage {
    LIShare *share = answers->share;
    if (!shareBody) {
        shareBody = [[LMSetupChooser alloc] initWithName:LIText(@"share.list") searchable:NO compact:NO];
        [[shareBody picker] setTarget:self changed:@selector(shareChanged:)];
        NSMutableArray *options = [NSMutableArray array];
        for (LIChoice *choice in [share choices])
            [options addObject:[LMOption optionWithKey:choice->key title:choice->title detail:choice->note]];
        [shareBody setOptions:options selected:[share chosen]];
        splitBody = [[[LISplit alloc] initWithShare:share] autorelease];
        [shareBody setExtra:splitBody];
    }
    LMSetupPage *page = [self question:LIShareStep shape:6 icon:LMIconDrive body:shareBody];
    [page->title autorelease];
    page->title = [LIFormat(@"share.title", share->system) copy];
    [page->message autorelease];
    page->message = [LIFormat(@"share.message", share->system) copy];
    page->focus = [[[shareBody picker] list] retain];
    return page;
}

- (void)shareChanged:(LMOptionPicker *)picker {
    if ([picker selectedKey]) [answers->share choose:[picker selectedKey]];
    [splitBody follow];
    [shareBody setCaption:nil attention:NO];
}

// Ask the drive whether the system on it can make room. When it cannot say
// yes for certain, the flow stops and says why.
- (void)keepOther {
    LIStop *why = nil;
    LIShare *share = [answers->drive shareOrStop:&why];
    [answers->share release];
    answers->share = [share retain];
    [shareBody release]; shareBody = nil; splitBody = nil;
    [stop release];
    stop = [why retain];
    if (!answers->drive) [self show:LIDriveStep forward:NO];
    else if (stop) [self show:stop->identifier forward:YES];
    else [self advanceFrom:LIHowStep];
}

- (LMSetupPage *)confirmPage {
    LIShare *share = answers->share;
    LMSetupPage *page = [self page:LIConfirmStep text:share ? @"confirm.beside" : LIConfirmStep
                             shape:1 icon:share ? LMIconDrive : LMIconWarning];
    // Erasing is a loss and says so in red. Making room loses nothing, but it
    // is just as final once it starts, so it is guarded the same way.
    page->tone = share ? LMSetupToneCommit : LMSetupToneConsequence;
    [confirmBody release];
    confirmBody = [[LIConfirm alloc] initWithDrive:answers->drive share:share];
    page->body = [confirmBody retain];
    // Going back holds the focus and Return. The act takes a deliberate reach.
    page->primary = [LIText(share ? @"confirm.beside.install" : @"confirm.erase") copy];
    page->leading = [LIText(@"confirm.back") copy];
    return page;
}

- (LMSetupPage *)installingPage {
    LMSetupPage *page = [self page:LIInstalling text:LIInstalling shape:0 icon:LMIconComputer];
    if (!progressBody) progressBody = [[LIProgress alloc] initWithFrame:NSZeroRect];
    [progressBody setStage:LIText(@"installing.prepare") fraction:fraction];
    page->body = [progressBody retain];
    return page;
}

- (LMSetupPage *)donePage {
    LMSetupPage *page = [self page:LIDone text:LIDone shape:5 icon:LMIconCheck];
    page->tone = LMSetupToneDone;
    // The sign-in page already holds the new account's name. Only a second
    // system on the drive leaves something to say.
    NSString *text = @"";
    if (answers->share) {
        NSString *other = answers->share->system;
        text = LISentence(LIFormat(@"done.beside", other));
        if ([other hasPrefix:@"Windows"]) text = [NSString stringWithFormat:@"%@ %@", text, LIText(@"done.besideWindows")];
    }
    page->body = [[self noteWithHeading:nil text:text details:NO] retain];
    page->primary = [LIText(@"done.shutDown") copy];
    page->secondary = [LIText(@"done.later") copy];
    return page;
}

- (LMSetupPage *)stopPage {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:stop->identifier title:stop->title message:stop->message];
    page->tone = LMSetupToneStopped;
    page->shape = 3;
    page->icon = LMIconWarning;
    page->body = [[self noteWithHeading:LIText(@"stop.next") text:stop->next details:YES] retain];
    page->primary = [(stop->primary ?: LIText(@"stop.close")) copy];
    // The drive itself is fine, so the way back to another answer stays open.
    if (stop->choosesAgain) page->leading = [LIText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)internetPage {
    if (!internetBody) {
        internetBody = [[LMSetupChooser alloc] initWithName:LIText(@"internet.list") searchable:NO compact:NO];
        [[internetBody picker] setTarget:self changed:@selector(networkChanged:)];
    }
    LMSetupPage *page = [self question:LIInternet shape:0 icon:LMIconWifi body:internetBody];
    [page->primary autorelease];
    page->primary = [LIText(@"internet.connect") copy];
    page->secondary = [LIText(@"internet.skip") copy];
    page->focus = [[[internetBody picker] list] retain];
    return page;
}

- (LMSetupPage *)offlinePage {
    LMSetupPage *page = [self page:LIOffline text:LIOffline shape:0 icon:LMIconWifi];
    page->body = [[self noteWithHeading:nil text:LIText(@"internet.none.next") details:YES] retain];
    page->primary = [LIText(@"internet.none.offline") copy];
    page->secondary = [LIText(@"action.tryAgain") copy];
    page->leading = [LIText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)wifiPasswordPage {
    [wifiPane release];
    [wifiForm release];
    wifiForm = [self newForm];
    [wifiForm addSecureField:@"wifi" label:LIText(@"internet.password.label")
                        help:LIText(@"internet.password.help") remedy:LIText(@"internet.password.remedy")];
    wifiPane = [[LIFormPane alloc] initWithForm:wifiForm];
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:LIWifiPassword title:LIText(@"internet.password.title")
        message:LIFormat(@"internet.password.message", network)];
    page->shape = 4;
    page->icon = LMIconLock;
    page->body = [wifiPane retain];
    page->focus = [[wifiForm fieldForKey:@"wifi"] retain];
    page->primary = [LIText(@"internet.connect") copy];
    page->leading = [LIText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)pageNamed:(NSString *)identifier {
    if ([identifier isEqual:LIWelcome]) return [self welcomePage];
    if ([identifier isEqual:LIChecking]) return [self checkingPage];
    if ([identifier isEqual:LILanguage]) return [self languagePage];
    if ([identifier isEqual:LIKeyboard]) return [self keyboardPage];
    if ([identifier isEqual:LIInternet]) return [self internetPage];
    if ([identifier isEqual:LIOffline]) return [self offlinePage];
    if ([identifier isEqual:LIWifiPassword]) return [self wifiPasswordPage];
    if ([identifier isEqual:LIUpdateStep]) return [updater page];
    if ([identifier isEqual:LIName]) return [self namePage];
    if ([identifier isEqual:LIPassword]) return [self passwordPage];
    if ([identifier isEqual:LIPlace]) return [self placePage];
    if ([identifier isEqual:LIPlaceGuess]) return [self guessPage];
    if ([identifier isEqual:LIDriveStep]) return [self drivePage];
    if ([identifier isEqual:LIHowStep]) return [self howPage];
    if ([identifier isEqual:LIShareStep]) return [self sharePage];
    if ([identifier isEqual:LIConfirmStep]) return [self confirmPage];
    if ([identifier isEqual:LIInstalling]) return [self installingPage];
    if ([identifier isEqual:LIDone]) return [self donePage];
    return [self stopPage];
}

// The chosen drive travels between its row and the confirmation, so the
// thing being erased is visibly the thing that was picked.
- (void)carryDriveTo:(LMSetupPage *)page forward:(BOOL)forward {
    LIDrive *drive = answers->drive;
    LMOptionList *list = [[driveBody picker] list];
    NSRect row = [list rectForKey:drive->path];
    if (!drive || NSIsEmptyRect(row) || LMReducedMotion()) return;
    NSRect body = [flow bodyFrameForPage:page], from, to;
    if (forward) {
        from = [flow convertRect:row fromView:list];
        to = NSOffsetRect([confirmBody cardFrameForWidth:NSWidth(body)], NSMinX(body), NSMinY(body));
        // A row scrolled out of sight has nowhere to travel from.
        if (!NSIntersectsRect(from, [flow convertRect:[[list enclosingScrollView] bounds]
                                             fromView:[list enclosingScrollView]])) return;
    } else {
        from = [flow convertRect:[[confirmBody card] bounds] fromView:[confirmBody card]];
        CGFloat scrolled = NSMinY([[list enclosingScrollView] documentVisibleRect]);
        to = NSOffsetRect(row, NSMinX(body), NSMinY(body) - scrolled);
    }
    LIDriveCard *card = [[[LIDriveCard alloc] initWithDrive:drive] autorelease];
    [card setReturning:!forward];
    [card setBare:![list showsIcons]];
    if (forward) [[confirmBody card] setHidden:YES];
    [flow carry:card from:from to:to];
}

- (void)setupFlowDidSettle:(LMSetupFlow *)sender {
    [[confirmBody card] setHidden:NO];
}

- (void)show:(NSString *)identifier forward:(BOOL)forward {
    // Without Wi-Fi there is no network to pick, only the fact to state.
    if ([identifier isEqual:LIInternet] && !wifi) identifier = LIOffline;
    // These pages are about a chosen drive. Without one, choose first.
    NSArray *aboutDrive = [NSArray arrayWithObjects:LIHowStep, LIShareStep, LIConfirmStep, nil];
    if ([aboutDrive containsObject:identifier] && !answers->drive) identifier = LIDriveStep;
    if ([identifier isEqual:LIShareStep] && !answers->share) identifier = LIHowStep;
    if ([identifier isEqual:LIHowStep] && ![answers->drive->systems count]) identifier = LIDriveStep;
    // An estimate is confirmed, not searched for, until someone says it is wrong.
    if ([identifier isEqual:LIPlace] && guess && !placeSearching && !placeChosen) identifier = LIPlaceGuess;
    NSString *from = [flow page] ? [flow page]->identifier : nil;
    LMSetupPage *page = [self pageNamed:identifier];
    if ([identifier isEqual:LIConfirmStep] && [from isEqual:LIDriveStep]) [self carryDriveTo:page forward:YES];
    if ([identifier isEqual:LIDriveStep] && [from isEqual:LIConfirmStep]) [self carryDriveTo:page forward:NO];
    [flow setBusy:NO];
    [flow present:page forward:forward animated:from != nil];
    [self trace:page->identifier];
    if ([identifier isEqual:LIInternet]) { [self startScan]; [self showConnection]; }
    [self keep:&cableTimer every:LICablePoll calling:@selector(lookForCable:) while:[identifier isEqual:LIInternet]];
    [self keep:&clockTimer every:1 calling:@selector(tick:)
         while:[identifier isEqual:LIPlace] || [identifier isEqual:LIPlaceGuess]];
}

// A timer that runs only while its page is showing.
- (void)keep:(NSTimer **)timer every:(NSTimeInterval)seconds calling:(SEL)selector while:(BOOL)wanted {
    if (wanted == (*timer != nil)) return;
    [*timer invalidate];
    *timer = wanted ? [NSTimer scheduledTimerWithTimeInterval:seconds target:self selector:selector
                                                      userInfo:nil repeats:YES] : nil;
}

// Actions

- (void)close { [window performClose:nil]; }

// Everything past the welcome needs to know there is a drive to install on.
- (void)continueTo:(NSString *)identifier {
    if (!probed) {
        [afterProbe autorelease];
        afterProbe = [identifier copy];
        if (![[flow page]->identifier isEqual:LIChecking]) [self show:LIChecking forward:YES];
    } else if (stop) {
        [self show:stop->identifier forward:YES];
    } else if ([identifier isEqual:LIKeeping]) {
        [self keepOther];
    } else {
        [self show:identifier forward:YES];
    }
}

- (void)require:(LMSetupChooser *)chooser message:(NSString *)key {
    [chooser setCaption:LIText(key) attention:YES];
}

- (void)setupFlow:(LMSetupFlow *)sender perform:(LMSetupAction)action {
    NSString *at = [flow page]->identifier;
    BOOL primary = action == LMSetupActionPrimary, leading = action == LMSetupActionLeading;
    if ([at isEqual:LIWelcome]) {
        if (primary) [self continueTo:[self stepFrom:LIWelcome by:1]];
        else [self close];
    } else if ([at isEqual:LIConfirmStep]) {
        if (primary) [self install];
        else [self backFrom:at];
    } else if ([at isEqual:LIDone]) {
        if (primary) [self shutDown];
        else [self close];
    } else if ([flow page]->tone == LMSetupToneStopped) {
        if (stop->choosesAgain && !primary) {
            // Back to the question, where the drive can be used another way.
            [stop release]; stop = nil;
            [self show:LIHowStep forward:NO];
            return;
        }
        if (!stop->retriesProbe) { [self close]; return; }
        // After a failed installation the answers stand. Only the drive is in question.
        BOOL keeping = stop->choosesAgain;
        [self startProbe];
        [self continueTo:keeping ? LIKeeping : answers->password ? LIDriveStep : [self stepFrom:LIWelcome by:1]];
    } else if ([at isEqual:LIUpdateStep]) {
        if (leading) { [self backFrom:at]; return; }
        if (primary) {
            // Like an installation, an update is not interrupted once it starts.
            [flow setBusy:YES];
            [updater start];
            return;
        }
        [updater settle];
        [self advanceFrom:at];
    } else if ([at isEqual:LIOffline]) {
        if (primary) [self pastInternet];
        else if (leading) [self backFrom:LIInternet];
        else [self checkStatus:@"retry"];
    } else if ([at isEqual:LIWifiPassword]) {
        if (primary) [wifiForm submit:nil];
        else [self show:LIInternet forward:NO];
    } else if ([at isEqual:LIPlaceGuess]) {
        if (primary) {
            [answers->place autorelease];
            answers->place = [guess copy];
            [self advanceFrom:LIPlace];
        } else if (leading) {
            [self backFrom:LIPlace];
        } else {
            placeSearching = YES;
            [self show:LIPlace forward:YES];
        }
    } else if (leading && [at isEqual:LIPlace] && guess && placeSearching) {
        // Back to the estimate, which is the answer again unless it is turned down again.
        placeSearching = placeChosen = NO;
        [self show:LIPlace forward:NO];
    } else if (leading) {
        [self backFrom:at];
    } else if ([at isEqual:LIKeyboard]) {
        // A cable may have been plugged in since the app opened.
        [self checkStatus:@"advance"];
    } else if ([at isEqual:LIInternet]) {
        if (primary) [self connect];
        else [self pastInternet];
    } else if ([at isEqual:LIName]) {
        [nameForm submit:nil];
    } else if ([at isEqual:LIPassword]) {
        [passwordForm submit:nil];
    } else if ([at isEqual:LIPlace]) {
        NSString *place = LMPlaceZone([[placeBody picker] selectedKey]);
        if (!place) { [self require:placeBody message:@"place.choose"]; return; }
        [answers->place autorelease];
        answers->place = [place copy];
        [self advanceFrom:at];
    } else if ([at isEqual:LIDriveStep]) {
        if (!answers->drive) { [self require:driveBody message:@"drive.choose"]; return; }
        [self advanceFrom:at];
    } else if ([at isEqual:LIHowStep]) {
        NSString *chosen = [[howBody picker] selectedKey];
        if (!chosen) { [self require:howBody message:@"how.choose"]; return; }
        [how autorelease];
        how = [chosen copy];
        if ([how isEqual:@"keep"]) { [self keepOther]; return; }
        [answers->share release]; answers->share = nil;
        [self advanceFrom:at];
    } else if ([at isEqual:LIShareStep]) {
        if (![[shareBody picker] selectedKey]) { [self require:shareBody message:@"share.choose"]; return; }
        [self advanceFrom:at];
    } else {
        [self advanceFrom:at];
    }
}

// Forms

- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"name"]) return [LIPlainName(value) length] > 0;
    if ([key isEqual:@"login"]) return LILoginIsValid(value, taken);
    if ([key isEqual:@"password"]) return LIPasswordIsValid(value);
    if ([key isEqual:@"again"]) return [value isEqual:[form stringForKey:@"password"]];
    if ([key isEqual:@"wifi"]) return [value length] >= 8 && [value length] <= 64 && ![value isEqual:rejected]
        && [value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound;
    return YES;
}

- (void)form:(LMForm *)form didChangeValueForKey:(NSString *)key {
    if (form != nameForm || ![key isEqual:@"name"] || [form fieldForKey:@"login"]) return;
    BOOL named = [LIPlainName([form stringForKey:@"name"]) length] > 0;
    [form setHelp:named ? LIFormat(@"name.help", [self proposedLogin]) : LIText(@"name.helpEmpty") forKey:@"name"];
}

- (void)submitForm:(LMForm *)form {
    if (form == nameForm) {
        [answers->name autorelease];
        answers->name = [LIPlainName([form stringForKey:@"name"]) copy];
        [answers->login autorelease];
        answers->login = [([form fieldForKey:@"login"] ? [form stringForKey:@"login"] : [self proposedLogin]) copy];
        [answers->computer autorelease];
        answers->computer = [LIComputerName(answers->login, LIRead(@"/sys/class/dmi/id/chassis_type")) copy];
        [self advanceFrom:LIName];
    } else if (form == passwordForm) {
        [answers->password autorelease];
        answers->password = [[form stringForKey:@"password"] copy];
        [self advanceFrom:LIPassword];
    } else if (form == wifiForm) {
        [self join:[form stringForKey:@"wifi"]];
    }
}

// Helpers that answer in reports

- (LMHelper *)run:(NSString *)name command:(NSArray *)command input:(NSData *)input {
    LMHelper *task = [[LMHelper alloc] initWithName:name delegate:self];
    if ([task launch:command input:input]) return task;
    [task release];
    return nil;
}

- (void)startProbe {
    [probeTask abandon:YES];
    [probeTask release];
    [probe release]; probe = nil;
    [stop release]; stop = nil;
    [failures removeObjectForKey:@"probe"];
    probed = NO;
    probeTask = [self run:@"probe" command:LIEngineCommand(@"probe") input:nil];
    if (!probeTask) [self probeFinished];
}

- (void)probeFinished {
    [probeTask release]; probeTask = nil;
    probed = YES;
    [drives release];
    drives = [[LIDrive drivesFromProbe:probe] retain];
    unsigned long long required = [[probe objectForKey:@"requiredBytes"] unsignedLongLongValue];
    stop = [(probe ? [LIStop stopForDrives:drives required:required]
                   : [LIStop stopForProbeFailure:[failures objectForKey:@"probe"] ?: @"engine"]) retain];
    if (driveBody) [self listDrives];
    if ([[flow page]->identifier isEqual:LIChecking]) [self continueTo:afterProbe];
}

- (void)checkStatus:(NSString *)purpose {
    if (statusTask) return;
    [statusPurpose autorelease];
    statusPurpose = [purpose copy];
    if (purpose) [flow setBusy:YES];
    if ([purpose isEqual:@"retry"]) [note setWaiting:LIText(@"internet.none.checking")];
    statusTask = [self run:@"status" command:LINetworkCommand(@"status") input:nil];
    if (!statusTask) [self statusFinished];
}

- (void)statusFinished {
    [statusTask release]; statusTask = nil;
    NSString *purpose = [[statusPurpose retain] autorelease];
    [statusPurpose release]; statusPurpose = nil;
    // Both asked as soon as there is a connection, so the answers are usually
    // there before anyone reaches the pages that need them.
    if (online) [updater check];
    [self findZone];
    if (!purpose) { [self showConnection]; return; }
    [flow setBusy:NO];
    if ([purpose isEqual:@"advance"]) {
        if (online) [self pastInternet];
        else [self advanceFrom:LIKeyboard];
    } else if (online) {
        [self pastInternet];
    } else if (wifi) {
        [self show:LIInternet forward:YES];
    } else {
        [note setStatus:LIText(@"internet.none.still") attention:YES];
    }
}

// The Wi-Fi page also takes a cable for an answer: plugging one in turns the
// way forward into Continue, and says why.
- (void)lookForCable:(NSTimer *)timer {
    if (!statusTask && !joinTask && !awaitingUpdate) [self checkStatus:nil];
}

- (void)showConnection {
    LMSetupPage *page = [flow page];
    if (![page->identifier isEqual:LIInternet] || joinTask) return;
    BOOL ready = online && ![self networkNamed:[[internetBody picker] selectedKey]];
    NSString *label = LIText(ready ? @"action.continue" : @"internet.connect");
    if (![page->primary isEqual:label]) {
        [page->primary autorelease];
        page->primary = [label copy];
        // Once connected, going on skips nothing, so one way forward is enough.
        [page->secondary autorelease];
        page->secondary = ready ? nil : [LIText(@"internet.skip") copy];
        [flow refreshActions];
    }
    if (ready) [internetBody setCaption:LIText(cable ? @"internet.cable" : @"internet.online") attention:NO];
    else if (connectionShown) [internetBody setCaption:nil attention:NO];
    connectionShown = ready;
}

- (NSString *)describeNetwork:(NSDictionary *)found {
    NSInteger bars = [[found objectForKey:@"bars"] integerValue];
    NSString *signal = LIText(bars >= 4 ? @"internet.strong" : bars >= 2 ? @"internet.good" : @"internet.weak");
    NSString *mode = [found objectForKey:@"mode"];
    if ([mode isEqual:@"editor"]) return LIText(@"internet.unsupported");
    NSString *access = LIText([mode isEqual:@"connected"] ? @"internet.connected"
        : [mode isEqual:@"open"] ? @"internet.open" : @"internet.secured");
    return LIFormat(@"internet.detail", signal, access);
}

- (void)startScan {
    if (scanTask) return;
    if (![networks count]) [internetBody setWaiting:LIText(@"internet.looking")];
    scanTask = [self run:@"scan" command:LINetworkCommand(@"scan") input:nil];
    if (!scanTask) [self scanFinished];
}

- (void)scanFinished {
    [scanTask release]; scanTask = nil;
    if (![[flow page]->identifier isEqual:LIInternet] || joinTask) return;
    [internetBody setWaiting:nil];
    if (![networks count]) { [self show:online ? LIName : LIOffline forward:YES]; return; }
    NSMutableArray *options = [NSMutableArray array];
    NSString *chosen = [[internetBody picker] selectedKey], *kept = nil;
    for (NSDictionary *found in networks) {
        NSString *name = [found objectForKey:@"ssid"];
        if (![name isKindOfClass:[NSString class]] || ![name length]) continue;
        LMOption *option = [LMOption optionWithKey:name title:name detail:[self describeNetwork:found]];
        option->icon = LMIconWifi;
        option->disabled = [[found objectForKey:@"mode"] isEqual:@"editor"];
        [options addObject:option];
        if ([name isEqual:chosen] && !option->disabled) kept = name;
    }
    [internetBody setOptions:options selected:kept];
    [window recalculateKeyViewLoop];
    // The list was not there to take the focus when the page arrived.
    NSResponder *focus = [window firstResponder];
    if (focus == window || focus == [flow buttonFor:LMSetupActionPrimary])
        [window makeFirstResponder:[[internetBody picker] list]];
}

- (void)networkChanged:(LMOptionPicker *)picker {
    [internetBody setCaption:nil attention:NO];
    [self showConnection];
}

- (NSDictionary *)networkNamed:(NSString *)name {
    for (NSDictionary *found in networks) if ([[found objectForKey:@"ssid"] isEqual:name]) return found;
    return nil;
}

- (void)connect {
    NSDictionary *found = [self networkNamed:[[internetBody picker] selectedKey]];
    // Already connected, by a cable or a network joined earlier, and no other one asked for.
    if (!found && online) { [self pastInternet]; return; }
    if (!found) { [self require:internetBody message:@"internet.choose"]; return; }
    [network autorelease];
    network = [[found objectForKey:@"ssid"] copy];
    [rejected release]; rejected = nil;
    NSString *mode = [found objectForKey:@"mode"];
    if ([mode isEqual:@"connected"]) { online = YES; [self findZone]; [self pastInternet]; }
    else if ([mode isEqual:@"open"]) [self join:nil];
    else [self show:LIWifiPassword forward:YES];
}

- (void)join:(NSString *)password {
    if (joinTask) return;
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObject:network forKey:@"ssid"];
    if (password) [request setObject:password forKey:@"password"];
    [failures removeObjectForKey:@"join"];
    joinTask = [self run:@"join" command:LINetworkCommand(@"join")
                   input:[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL]];
    if (!joinTask) { [self joinFinished:NO]; return; }
    [flow setBusy:YES];
    NSString *reason = LIFormat(@"internet.connecting", network);
    if (password) [wifiPane setWaiting:reason];
    else [internetBody setCaption:reason attention:NO];
}

- (void)joinFinished:(BOOL)joined {
    NSString *used = [[[wifiForm stringForKey:@"wifi"] retain] autorelease];
    BOOL asked = [[flow page]->identifier isEqual:LIWifiPassword];
    [joinTask release]; joinTask = nil;
    [flow setBusy:NO];
    [wifiPane setWaiting:nil];
    if (joined) {
        online = YES;
        [self findZone];
        [self pastInternet];
    } else if (asked && [[failures objectForKey:@"join"] isEqual:@"password"]) {
        // The form explains, and gives the field back for another try.
        [rejected autorelease];
        rejected = [used copy];
        [wifiForm submit:nil];
    } else {
        if (asked) [self show:LIInternet forward:NO];
        [internetBody setCaption:LIFormat(@"internet.failed", network) attention:YES];
    }
}

- (void)install {
    NSDictionary *request = [answers request];
    NSData *input = request ? [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL] : nil;
    [probeTask abandon:YES];
    [probeTask release]; probeTask = nil;
    [failures removeObjectForKey:@"install"];
    started = installed = NO;
    [driveState release]; driveState = nil;
    fraction = 0;
    installTask = input ? [self run:@"install" command:LIEngineCommand(@"install") input:input] : nil;
    if (!installTask) {
        // The engine never ran, so nothing can have been written.
        [stop release];
        stop = [[LIStop stopForInstallFailure:@"engine" drive:answers->drive state:@"untouched"] retain];
        [self show:stop->identifier forward:YES];
        return;
    }
    installing = YES;
    // Shown with the session's other running work, and it holds the session open.
    activity = [[LMActivity begin:LIText(@"installing.activity") owner:self show:@selector(showWindow:) stop:NULL] retain];
    [activity setAppIdentifier:@"org.lumenstep.installer"];
    [activity setProgressCompleted:0 total:100];
    [self show:LIInstalling forward:YES];
}

- (void)installFinished {
    [installTask release]; installTask = nil;
    installing = NO;
    [stop release];
    // An engine that ended without a word leaves only what was heard before.
    NSString *state = driveState ?: (started ? @"changed" : @"unknown");
    stop = installed ? nil : [[LIStop stopForInstallFailure:[failures objectForKey:@"install"] ?: @"engine"
                                                      drive:answers->drive share:answers->share state:state] retain];
    [self show:installed ? LIDone : stop->identifier forward:YES];
    // The outcome is worth interrupting for. Show it before the activity
    // ends, or an app whose window was closed would have nothing left to do.
    [self showWindow:nil];
    [activity finish];
    [activity release]; activity = nil;
}

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    NSString *event = [report objectForKey:@"event"];
    if (![event isKindOfClass:[NSString class]]) return;
    NSString *code = [report objectForKey:@"code"];
    if ([event isEqual:@"failed"])
        [failures setObject:[code isKindOfClass:[NSString class]] ? code : @"engine" forKey:[task name]];
    if (task == probeTask) {
        if ([event isEqual:@"probe"]) { [probe autorelease]; probe = [report retain]; }
        else [events addObject:report];
    } else if (task == installTask) {
        if ([event isEqual:@"started"]) started = YES;
        else if ([event isEqual:@"done"]) installed = YES;
        else if ([event isEqual:@"failed"]) {
            NSString *state = [report objectForKey:@"drive"];
            [driveState release];
            driveState = [state isKindOfClass:[NSString class]] ? [state copy] : nil;
        }
        if (![event isEqual:@"progress"]) { [events addObject:report]; return; }
        fraction = MAX(fraction, MIN(1, [[report objectForKey:@"fraction"] doubleValue]));
        NSString *stage = [report objectForKey:@"stage"];
        NSSet *stages = [NSSet setWithObjects:@"prepare", @"copy", @"settings", @"startup", @"finish", nil];
        NSString *text = LIText([@"installing." stringByAppendingString:[stages containsObject:stage] ? stage : @"prepare"]);
        [progressBody setStage:text fraction:fraction];
        [activity setProgressCompleted:(NSInteger)floor(fraction * 100) total:100];
        [activity setStatusText:text];
    } else if (task == statusTask) {
        if (![event isEqual:@"status"]) return;
        BOOL was = online;
        online = [[report objectForKey:@"online"] boolValue];
        wifi = [[report objectForKey:@"wifi"] boolValue];
        cable = [[report objectForKey:@"kind"] isEqual:@"ethernet"];
        // The Wi-Fi page asks every few seconds. Only a change is worth keeping.
        if (statusPurpose || was != online || ![events count]) [events addObject:report];
    } else if (task == zoneTask) {
        NSString *zone = [report objectForKey:@"zone"];
        if (![event isEqual:@"zone"] || ![zone isKindOfClass:[NSString class]]) return;
        // Only a zone this system knows, and can name, is an estimate.
        if (LMZoneName(zone, [self locale])) { [guess autorelease]; guess = [zone copy]; }
        [events addObject:report];
    } else if (task == scanTask) {
        if (![event isEqual:@"networks"]) return;
        id found = [report objectForKey:@"networks"];
        [networks autorelease];
        networks = [([found isKindOfClass:[NSArray class]] ? found : nil) retain];
    } else if (task == joinTask) {
        if ([event isEqual:@"joined"]) online = YES;
        [events addObject:report];
    }
}

- (void)task:(LMHelper *)task finished:(int)status {
    if (task == probeTask) [self probeFinished];
    else if (task == installTask && installing) [self installFinished];
    else if (task == statusTask) [self statusFinished];
    else if (task == zoneTask) { [zoneTask release]; zoneTask = nil; }
    else if (task == scanTask) [self scanFinished];
    else if (task == joinTask) [self joinFinished:status == 0 && online];
}

// A newer installer

// The question of the network is settled. With a connection, the archive is
// asked for a newer installer, and the flow waits for that answer only as
// long as LIUpdateCheckLimit allows. Without one, nothing is asked.
- (void)pastInternet {
    if (online) [updater check];
    if ([updater isChecking]) {
        awaitingUpdate = YES;
        [flow setBusy:YES];
        return;
    }
    [self advanceFrom:LIInternet];
}

- (void)updaterAnswered:(LIUpdater *)sender {
    if (!awaitingUpdate) return;
    awaitingUpdate = NO;
    [flow setBusy:NO];
    [self advanceFrom:LIInternet];
}

- (void)updater:(LIUpdater *)sender heard:(NSDictionary *)report { [events addObject:report]; }

// The answers given before the update, checked against this app's own lists.
- (void)resumeWith:(NSDictionary *)kept {
    justUpdated = YES;
    // One update per visit. Whatever the archive holds now waits for the next.
    [updater settle];
    for (LIChoice *language in languages) {
        if (![language->key isEqual:[kept objectForKey:@"language"]]) continue;
        [answers->language autorelease];
        answers->language = [language->group copy];
        LIUseLanguage(language->key);
        [self loadPlaces];
    }
    for (LIChoice *keyboard in keyboards) {
        if (![keyboard->key isEqual:[kept objectForKey:@"keyboard"]]) continue;
        [answers->keyboard autorelease];
        answers->keyboard = [keyboard->key copy];
    }
}

// Become the newer installer: the same process starts the app again from the
// files that were just put in place, and tells it the answers so far. They
// hold no secret. Nothing else is left open for it to inherit.
- (void)reopen {
    NSString *language = nil;
    for (LIChoice *choice in languages) if ([choice->group isEqual:answers->language]) language = choice->key;
    NSMutableArray *command = [NSMutableArray arrayWithArray:[[NSProcessInfo processInfo] arguments]];
    [command replaceObjectAtIndex:0 withObject:[[NSBundle mainBundle] executablePath]];
    // The way the session opened it, when that is known: it may have changed too.
    NSString *start = LIEnvironment("LUMEN_INSTALLER_START");
    if (start && [[NSFileManager defaultManager] isExecutableFileAtPath:start]) command = [NSMutableArray arrayWithObject:start];
    const char *arguments[[command count] + 1];
    for (NSUInteger i = 0; i < [command count]; i++) arguments[i] = [[command objectAtIndex:i] fileSystemRepresentation];
    arguments[[command count]] = NULL;
    setenv("LUMEN_INSTALLER_RESUME", [LIResumeNote(language, answers->keyboard) UTF8String], 1);
    [window orderOut:nil];
    closefrom(3);
    execv(arguments[0], (char *const *)arguments);
    // Nothing to return to. Install LumenStep is still in the dock.
    _exit(1);
}

- (void)updater:(LIUpdater *)sender ended:(LIUpdateOutcome)outcome {
    if (outcome == LIUpdateDone) { [self reopen]; return; }
    [flow setBusy:NO];
    if (outcome == LIUpdateKept) {
        // The installer that was there is whole, and it carries on.
        [self advanceFrom:LIUpdateStep];
        return;
    }
    // Nothing shows the installer is whole, so it is not used.
    [stop release];
    stop = [LIStop new];
    stop->identifier = [@"stop.update" copy];
    stop->title = [LIText(@"stop.update.title") copy];
    stop->message = [LIText(@"stop.update.message") copy];
    stop->next = [LIText(@"stop.update.next") copy];
    [self show:stop->identifier forward:YES];
}

// Outcomes

// What turns the computer off, with sudo when the session's own request was
// refused. Off, not restarted: the USB drive can only come out safely once
// nothing runs from it, and a computer that is off waits for that, where a
// restart gives a moment to catch. It tells no one else: a broadcast would
// show as plain text on the screen for a moment as the desktop closes. A test
// names a stand-in for systemctl and is given the same words.
static NSArray *LIShutDownCommand(BOOL asking) {
    NSArray *command = [NSArray arrayWithObjects:LIEnvironment("LUMEN_INSTALLER_SHUTDOWN") ?: @"/usr/bin/systemctl",
                                                 @"poweroff", @"--no-wall", nil];
    return asking ? [[NSArray arrayWithObjects:@"/usr/bin/sudo", @"-n", nil] arrayByAddingObjectsFromArray:command]
                  : command;
}

- (void)shutDownEnded:(NSNotification *)notification {
    NSTask *task = [notification object];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:task];
    BOOL failed = [task terminationStatus] != 0;
    BOOL asked = [[task launchPath] hasSuffix:@"sudo"];
    [shuttingDown autorelease]; shuttingDown = nil;
    if (!failed) return;
    // The session may not be allowed to shut down on its own. The live account is.
    if (!asked) [self shutDownWith:LIShutDownCommand(YES)];
    else { [flow setBusy:NO]; [note setStatus:LIText(@"done.shutDownFailed") attention:YES]; }
}

- (void)shutDownWith:(NSArray *)command {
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
        [flow setBusy:NO];
        [note setStatus:LIText(@"done.shutDownFailed") attention:YES];
    }
}

- (void)shutDown {
    if (shuttingDown) return;
    [flow setBusy:YES];
    [self shutDownWith:LIShutDownCommand(NO)];
}

// The report someone can send for help. It is written only where they choose.
- (void)saveDetails:(id)sender {
    NSString *log = LIRead(LIEnvironment("LUMEN_INSTALLER_DETAILS") ?: @"/run/lumenstep-installer/details.log");
    NSString *text = LIDetails(probe, events, log);
    NSString *path = LIEnvironment("LUMEN_INSTALLER_SAVE_TO");
    if (!path) {
        NSSavePanel *panel = [NSSavePanel savePanel];
        [panel setTitle:LIText(@"action.saveDetails")];
        NSString *documents = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
        BOOL folder = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:documents isDirectory:&folder] || !folder)
            documents = NSHomeDirectory();
        if ([panel runModalForDirectory:documents file:LIText(@"stop.saveName")] != NSOKButton) return;
        path = [panel filename];
    }
    BOOL saved = [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [note setStatus:saved ? LIFormat(@"stop.saved", [path stringByAbbreviatingWithTildeInPath]) : LIText(@"stop.saveFailed")
          attention:!saved];
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // A helper that exits early must not take the app with it.
    signal(SIGPIPE, SIG_IGN);
    if (!LIClaimInstance()) return 0;
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LIController *controller = [LIController new];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 0;
}
