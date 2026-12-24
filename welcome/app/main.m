// SPDX-License-Identifier: GPL-2.0-or-later
// Welcome. Opens once, the first time an account signs in, and offers a few
// optional things: a picture, online accounts, the assistant and, when
// LumenStep has somewhere to send it, a hardware report. Every step can be
// skipped and done later in System Settings, and the last page says where.
// The app changes nothing itself: welcome/helper does, through the same
// services System Settings uses. See docs/welcome.md.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <signal.h>
#import "../../kit/LumenUtility.inc"
#import "../../kit/LumenProgress.inc"
#import "../../kit/LumenSetup.inc"
#import "../../kit/LumenHelper.inc"
#import "../../kit/LumenMenu.h"
#import "LWModel.h"

static NSString *LWHelperPath = @"/usr/lib/lumenstep/welcome/helper";
// The pictures in the app, in the order they are shown.
static NSString *const LWPictures[] = { @"cat", @"dog", @"fox", @"owl", @"houseplant", @"sunflower",
    @"mountain", @"sailboat", @"bicycle", @"guitar", @"coffee", @"paper-plane" };
static NSString *const LWInitialTile = @"initial", *const LWCurrentTile = @"current", *const LWChosenTile = @"chosen";
// How long the first page waits to learn who is signed in before it greets them without a name.
static const NSTimeInterval LWStateWait = 5.0;

static NSString *LWEnvironment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}

static NSString *LWText(NSString *key) {
    return [[NSBundle mainBundle] localizedStringForKey:key value:key table:nil];
}

static NSString *LWFormat(NSString *key, ...) {
    va_list arguments;
    va_start(arguments, key);
    NSString *text = [[[NSString alloc] initWithFormat:LWText(key) arguments:arguments] autorelease];
    va_end(arguments);
    return text;
}

static NSString *LWSentence(LWLine *line) {
    if (line->argument) return LWFormat(line->key, line->argument);
    return line->count ? LWFormat(line->key, (int)line->count) : LWText(line->key);
}

// The window's content: the flow, below the header the session draws.
@interface LWRoot : NSView {
    NSView *flow;
    CGFloat header;
}
- (void)setFlow:(NSView *)view header:(CGFloat)height;
@end
@implementation LWRoot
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

// The last page: what was set up, then where each step left for later lives.
@interface LWSummary : LMSetupPane {
    NSTextField *did, *later;
}
- (id)initWithDid:(NSString *)first later:(NSString *)second;
@end
@implementation LWSummary
- (id)initWithDid:(NSString *)first later:(NSString *)second {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    did = [self label:first font:LMFont(LMTypeBodySize, NO) role:LMSetupRoleInk];
    later = [self label:second font:LMFont(LMTypeBodySize, NO) role:LMSetupRoleMuted];
    [did setHidden:![first length]];
    [later setHidden:![second length]];
    return self;
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = 0;
    if (![did isHidden]) y = [self place:did x:0 y:y width:width minimum:LMTypeBodyHeight] + LMSpace5;
    if (![later isHidden]) [self place:later x:0 y:y width:width minimum:LMTypeBodyHeight];
}
@end

@interface LWController : NSObject <LMSetupFlowDelegate, LMHelperDelegate> {
    GSTheme *theme;
    LMUtilityWindow *window;
    LMSetupFlow *flow;
    LWModel *model;
    NSTimer *stateTimer;
    BOOL shown;

    LMHelper *stateTask, *seenTask, *pictureTask, *onlineTask, *accountsTask, *addTask, *reportTask,
        *sendTask, *settingsTask;
    // What each running request has said so far.
    BOOL pictureSaved, settingsOpened, reportWanted;
    NSString *pictureProblem;

    LMSetupGallery *gallery;
    NSString *pictureNow;        // The tile that is the account's picture as it stands.
    NSString *chosenFile;        // A file the person picked, offered as a tile of its own.
    NSImage *chosenImage;
    BOOL showCurrent;            // The picture the account arrived with is still offered.

    LMSetupNote *accountsNote;
    LMBarButton *addButton;
    BOOL online;
    NSString *accountsStatus;    // The last thing that happened on the accounts page.
    BOOL accountsAttention;

    LMSetupChooser *assistantBody;
    LMSetupDocument *reportBody;
}
- (void)show:(NSString *)identifier forward:(BOOL)forward;
- (void)begin;
- (LMHelper *)run:(NSString *)action arguments:(NSArray *)arguments input:(NSData *)input;
- (void)savePicture;
- (void)pictureFinished;
- (void)showAccounts;
- (void)continueFromAssistant;
- (void)settingsFinished;
- (void)continueFromReport;
@end

@implementation LWController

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

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self loadTheme];
    model = [LWModel new];
    online = YES;
    [[LMLifetime shared] handleTerminationOnMainThread];
    // The first page greets the person by name, so it waits a moment to learn it.
    stateTask = [self run:@"state" arguments:nil input:nil];
    if (!stateTask) { [self begin]; return; }
    stateTimer = [[NSTimer scheduledTimerWithTimeInterval:LWStateWait target:self selector:@selector(stateLate:)
                                                 userInfo:nil repeats:NO] retain];
}

- (void)stateLate:(NSTimer *)timer {
    [stateTask abandon:YES];
    [stateTask release]; stateTask = nil;
    [self begin];
}

- (void)begin {
    if (shown) return;
    shown = YES;
    [stateTimer invalidate];
    [stateTimer release]; stateTimer = nil;
    showCurrent = model->hasPicture;
    pictureNow = [(showCurrent ? LWCurrentTile : LWInitialTile) copy];

    CGFloat header = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect content = NSMakeRect(0, 0, LMLayoutSetupWidth, LMLayoutSetupHeight + header);
    NSMenu *own = LMUtilityMenu(LWText(@"app.name"), @"", NO);
    [[NSApp mainMenu] removeItemAtIndex:[[NSApp mainMenu] indexOfItemWithSubmenu:own]];
    window = [[LMUtilityWindow alloc] initWithContentRect:content
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:LWText(@"app.name")];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    LWRoot *root = [[[LWRoot alloc] initWithFrame:content] autorelease];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:root];
    if (header > 0) [LMHeaderClass() attachTo:root title:LWText(@"app.name")];
    flow = [[LMSetupFlow alloc] initWithFrame:NSZeroRect delegate:self];
    [root setFlow:flow header:header];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin, LMLayoutSetupMinHeight + header)];
    [window restoreUtilityGeometry:nil];
    [window center];

    [self show:LWWelcome forward:YES];
    [window makeKeyAndOrderFront:nil];
    // It has appeared, so this account is never greeted on its own again.
    seenTask = [self run:@"seen" arguments:nil input:nil];
    // The report is put together now, so its page has it the moment it opens.
    if ([model offers:LWReport]) reportTask = [self run:@"report" arguments:nil input:nil];
    if (![model offers:LWReport] || !reportTask) [model withdraw:LWReport];
}

- (void)showWindow:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
    // Looking is ended. A change the person asked for is left to finish.
    [stateTask abandon:YES]; [onlineTask abandon:YES]; [accountsTask abandon:YES];
    [addTask abandon:YES]; [reportTask abandon:YES];
    [seenTask abandon:NO]; [pictureTask abandon:NO]; [sendTask abandon:NO]; [settingsTask abandon:NO];
    return NSTerminateNow;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return YES; }

- (void)trace:(NSString *)identifier {
    // Where the flow is, for the automated tests that drive it.
    NSString *runtime = LWEnvironment("XDG_RUNTIME_DIR");
    if (runtime) [[identifier stringByAppendingString:@"\n"]
        writeToFile:[runtime stringByAppendingPathComponent:@"lumenstep-welcome.page"]
         atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// Pages

- (LMSetupPage *)page:(NSString *)identifier shape:(NSInteger)shape icon:(NSInteger)icon {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:identifier
        title:LWText([identifier stringByAppendingString:@".title"])
        message:LWText([identifier stringByAppendingString:@".message"])];
    page->shape = shape;
    page->icon = icon;
    return page;
}

- (void)setPrimary:(NSString *)label {
    LMSetupPage *page = [flow page];
    if ([page->primary isEqual:label]) return;
    [page->primary release];
    page->primary = [label copy];
    [flow refreshActions];
}

- (LMSetupPage *)welcomePage {
    BOOL steps = [model->steps count] > 0;
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:LWWelcome
        title:model->name ? LWFormat(@"welcome.title.named", model->name) : LWText(@"welcome.title")
        message:LWText(steps ? @"welcome.message" : @"welcome.ready.message")];
    page->shape = 1;
    page->icon = LMIconHome;
    page->primary = [LWText(steps ? @"welcome.start" : @"action.done") copy];
    if (steps) page->secondary = [LWText(@"welcome.later") copy];
    return page;
}

- (NSString *)picturePath:(NSString *)name {
    return [[NSBundle mainBundle] pathForResource:name ofType:@"png" inDirectory:@"Pictures"];
}

- (void)listPictures:(NSString *)selected {
    NSMutableArray *options = [NSMutableArray array];
    if (chosenImage) {
        LMOption *option = [LMOption optionWithKey:LWChosenTile title:LWText(@"picture.name.chosen") detail:nil];
        option->image = [chosenImage retain];
        [options addObject:option];
    }
    if (showCurrent) {
        LMOption *option = [LMOption optionWithKey:LWCurrentTile title:LWText(@"picture.name.current") detail:nil];
        option->image = [[NSImage alloc] initWithData:model->photo];
        [options addObject:option];
    }
    // The initial on a color is what the sign-in screen draws for an account with no picture.
    LMOption *plain = [LMOption optionWithKey:LWInitialTile
        title:LWFormat(@"picture.name.initial", model->initial ?: @"") detail:nil];
    plain->note = [(model->initial ?: @"") copy];
    [options addObject:plain];
    for (NSUInteger i = 0; i < sizeof LWPictures / sizeof *LWPictures; i++) {
        NSString *path = [self picturePath:LWPictures[i]];
        NSImage *image = path ? [[NSImage alloc] initWithContentsOfFile:path] : nil;
        if (!image) continue;
        LMOption *option = [LMOption optionWithKey:LWPictures[i]
            title:LWText([@"picture.name." stringByAppendingString:LWPictures[i]]) detail:nil];
        option->image = image;
        [options addObject:option];
    }
    [gallery setOptions:options selected:selected];
}

- (LMSetupPage *)picturePage {
    if (!gallery) {
        gallery = [[LMSetupGallery alloc] initWithName:LWText(@"picture.list")];
        [[gallery grid] setTarget:self changed:@selector(pictureChanged:) activated:@selector(pictureActivated:)];
        [gallery setAction:LWText(@"picture.file") target:self selector:@selector(chooseFile:)];
        [self listPictures:pictureNow];
    }
    LMSetupPage *page = [self page:LWPicture shape:2 icon:LMIconImage];
    page->body = [gallery retain];
    page->focus = [[gallery grid] retain];
    page->primary = [LWText(@"action.continue") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)accountsPage {
    [accountsNote release];
    accountsNote = [[LMSetupNote alloc] initWithHeading:nil text:nil];
    addButton = [accountsNote setAction:LWText(@"accounts.add") target:self selector:@selector(addAccount:)];
    LMSetupPage *page = [self page:LWAccounts shape:4 icon:LMIconPerson];
    page->body = [accountsNote retain];
    // Skipping is the expected answer, so it is the one Return gives.
    page->primary = [LWText([model->accounts count] ? @"action.continue" : @"action.skip") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)assistantPage {
    if (!assistantBody) {
        assistantBody = [[LMSetupChooser alloc] initWithName:LWText(@"assistant.list") searchable:NO compact:NO];
        [assistantBody setOptions:[NSArray arrayWithObjects:
            [LMOption optionWithKey:@"no" title:LWText(@"assistant.no") detail:nil],
            [LMOption optionWithKey:@"yes" title:LWText(@"assistant.yes") detail:LWText(@"assistant.yes.detail")], nil]
            selected:@"no"];
    }
    LMSetupPage *page = [self page:LWAssistant shape:6 icon:LMIconStar];
    page->body = [assistantBody retain];
    page->focus = [[[assistantBody picker] list] retain];
    page->primary = [LWText(@"action.continue") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)reportPage {
    if (!reportBody) {
        reportBody = [[LMSetupDocument alloc] initWithName:LWText(@"report.list") text:model->report];
        [reportBody setOptions:[NSArray arrayWithObjects:
            [LMOption optionWithKey:@"no" title:LWText(@"report.no") detail:nil],
            [LMOption optionWithKey:@"yes" title:LWText(@"report.yes") detail:nil], nil] selected:@"no"];
    }
    LMSetupPage *page = [self page:LWReport shape:3 icon:LMIconComputer];
    page->body = [reportBody retain];
    page->focus = [[reportBody list] retain];
    page->primary = [LWText(@"action.continue") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

- (LMSetupPage *)donePage {
    NSMutableArray *did = [NSMutableArray array], *later = [NSMutableArray array];
    for (LWLine *line in [model did]) [did addObject:LWSentence(line)];
    for (LWLine *line in [model later]) [later addObject:LWSentence(line)];
    LMSetupPage *page = [self page:LWDone shape:5 icon:LMIconCheck];
    page->tone = LMSetupToneDone;
    page->body = [[LWSummary alloc] initWithDid:[did componentsJoinedByString:@"\n"]
                                          later:[later componentsJoinedByString:@"\n"]];
    page->primary = [LWText(@"action.done") copy];
    return page;
}

- (void)show:(NSString *)identifier forward:(BOOL)forward {
    // A report that is still being put together holds its page for a moment.
    if ([identifier isEqual:LWReport] && !model->report) {
        reportWanted = YES;
        [flow setBusy:YES];
        return;
    }
    NSString *leaving = [flow page] ? [flow page]->identifier : nil;
    if ([leaving isEqual:LWAccounts] && ![identifier isEqual:LWAccounts]) {
        [onlineTask abandon:YES];
        [onlineTask release]; onlineTask = nil;
    }
    LMSetupPage *page = [identifier isEqual:LWWelcome] ? [self welcomePage]
        : [identifier isEqual:LWPicture] ? [self picturePage]
        : [identifier isEqual:LWAccounts] ? [self accountsPage]
        : [identifier isEqual:LWAssistant] ? [self assistantPage]
        : [identifier isEqual:LWReport] ? [self reportPage] : [self donePage];
    BOOL first = [flow page] == nil;
    [flow setBusy:NO];
    [flow present:page forward:forward animated:!first];
    if ([identifier isEqual:LWAccounts]) {
        [self showAccounts];
        if (!onlineTask) onlineTask = [self run:@"online" arguments:nil input:nil];
        if (!accountsTask && !addTask) accountsTask = [self run:@"accounts" arguments:nil input:nil];
    }
    [self trace:identifier];
}

- (void)advance {
    NSString *next = [model pageAfter:[flow page]->identifier];
    if (next) [self show:next forward:YES];
    else [window performClose:nil];
}

// Actions

- (void)setupFlow:(LMSetupFlow *)sender perform:(LMSetupAction)action {
    NSString *at = [flow page]->identifier;
    if (action == LMSetupActionLeading) {
        NSString *before = [model pageBefore:at];
        if (before) [self show:before forward:NO];
    } else if (action == LMSetupActionSecondary) {
        // Not now: Welcome closes, and everything it offered stays in System Settings.
        [window performClose:nil];
    } else if ([at isEqual:LWPicture]) {
        [self savePicture];
    } else if ([at isEqual:LWAssistant]) {
        [self continueFromAssistant];
    } else if ([at isEqual:LWReport]) {
        [self continueFromReport];
    } else {
        [self advance];
    }
}

// The picture

- (void)pictureChanged:(id)sender { [gallery setCaption:nil attention:NO]; }
- (void)pictureActivated:(id)sender { if (![flow isBusy]) [self savePicture]; }

- (void)chooseFile:(id)sender {
    NSString *path = LWEnvironment("LUMEN_WELCOME_PICK");
    if (!path) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        [panel setTitle:LWText(@"picture.panel")];
        [panel setPrompt:LWText(@"picture.panel.choose")];
        [panel setCanChooseDirectories:NO];
        [panel setAllowsMultipleSelection:NO];
        [panel setAllowedFileTypes:[NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", nil]];
        NSString *pictures = [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"];
        BOOL folder = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:pictures isDirectory:&folder] || !folder)
            pictures = NSHomeDirectory();
        if ([panel runModalForDirectory:pictures file:nil] != NSOKButton) return;
        path = [[panel filenames] firstObject];
    }
    NSImage *image = path ? [[[NSImage alloc] initWithContentsOfFile:path] autorelease] : nil;
    BOOL usable = image && [image size].width >= 1 && [image size].height >= 1;
    if (usable) {
        [chosenFile autorelease]; chosenFile = [path copy];
        [chosenImage autorelease]; chosenImage = [image retain];
        [self listPictures:LWChosenTile];
    }
    [gallery setCaption:usable ? nil : LWText(@"picture.problem.unreadable") attention:!usable];
    // Either way the pictures have the keyboard again, so Return is Continue.
    [[flow window] makeFirstResponder:[gallery grid]];
}

- (void)savePicture {
    NSString *key = [[gallery grid] selectedKey];
    if (!key || [key isEqual:pictureNow] || pictureTask) { if (!pictureTask) [self advance]; return; }
    NSString *argument = [key isEqual:LWInitialTile] ? @"--remove"
        : [key isEqual:LWChosenTile] ? chosenFile : [self picturePath:key];
    pictureSaved = NO;
    [pictureProblem release]; pictureProblem = nil;
    pictureTask = argument ? [self run:@"picture" arguments:[NSArray arrayWithObject:argument] input:nil] : nil;
    if (!pictureTask) { [self pictureFinished]; return; }
    [flow setBusy:YES];
    [gallery setCaption:LWText(@"picture.saving") attention:NO];
}

- (void)pictureFinished {
    [pictureTask release]; pictureTask = nil;
    NSString *key = [[gallery grid] selectedKey];
    [flow setBusy:NO];
    if (pictureSaved) {
        [pictureNow autorelease]; pictureNow = [key copy];
        model->pictureSet = ![key isEqual:LWInitialTile];
        model->hasPicture = NO;
        // The picture the account arrived with is gone, so its tile goes too.
        if (showCurrent) { showCurrent = NO; [self listPictures:key]; }
        [gallery setCaption:nil attention:NO];
        if ([[flow page]->identifier isEqual:LWPicture]) [self advance];
        return;
    }
    // Nothing changed. Go back to the picture that is set, so Continue moves on.
    BOOL unreadable = [pictureProblem isEqual:@"unreadable"];
    if (unreadable && [key isEqual:LWChosenTile]) {
        [chosenFile release]; chosenFile = nil;
        [chosenImage release]; chosenImage = nil;
    }
    [self listPictures:pictureNow];
    [gallery setCaption:LWText(unreadable ? @"picture.problem.unreadable" : @"picture.problem.refused") attention:YES];
}

// Accounts

- (void)showAccounts {
    if (!accountsNote) return;
    BOOL any = [model->accounts count] > 0;
    [accountsNote setHeading:any ? LWText(@"accounts.connected") : nil
                        text:any ? [model->accounts componentsJoinedByString:@"\n"] : nil];
    [accountsNote setAction:LWText(any ? @"accounts.another" : @"accounts.add") target:self selector:@selector(addAccount:)];
    [addButton setEnabled:online && !addTask];
    if (addTask) [accountsNote setWaiting:LWText(@"accounts.waiting")];
    else if (!online) [accountsNote setStatus:LWText(@"accounts.offline") attention:NO];
    else [accountsNote setStatus:accountsStatus attention:accountsAttention];
    if ([[flow page]->identifier isEqual:LWAccounts]) [self setPrimary:LWText(any ? @"action.continue" : @"action.skip")];
}

- (void)accountsSay:(NSString *)status attention:(BOOL)attention {
    [accountsStatus autorelease];
    accountsStatus = [status copy];
    accountsAttention = attention;
}

- (void)addAccount:(id)sender {
    if (addTask || !online) return;
    [accountsTask abandon:YES];
    [accountsTask release]; accountsTask = nil;
    addTask = [self run:@"add-account" arguments:nil input:nil];
    if (addTask) [self accountsSay:nil attention:NO];
    else [self accountsSay:LWText(@"accounts.problem") attention:YES];
    [self showAccounts];
    // The button is spent until the window closes. Return goes back to the way forward.
    [[flow window] makeFirstResponder:[flow buttonFor:LMSetupActionPrimary]];
}

// The assistant

- (void)continueFromAssistant {
    BOOL wanted = [[[assistantBody picker] selectedKey] isEqual:@"yes"];
    if (!wanted || model->assistantOpened || settingsTask) { if (!settingsTask) [self advance]; return; }
    settingsOpened = NO;
    settingsTask = [self run:@"settings" arguments:[NSArray arrayWithObject:@"ai"] input:nil];
    if (!settingsTask) { [self settingsFinished]; return; }
    [flow setBusy:YES];
}

- (void)settingsFinished {
    [settingsTask release]; settingsTask = nil;
    [flow setBusy:NO];
    if (settingsOpened) {
        model->assistantOpened = YES;
        [assistantBody setCaption:nil attention:NO];
        if ([[flow page]->identifier isEqual:LWAssistant]) [self advance];
        return;
    }
    // Back to the answer that needs nothing, so Continue moves on.
    [[assistantBody picker] choose:[[[[assistantBody picker] list] options] objectAtIndex:0]];
    [assistantBody setCaption:LWText(@"assistant.problem") attention:YES];
}

// The report

- (void)continueFromReport {
    BOOL wanted = [[[reportBody list] selectedKey] isEqual:@"yes"];
    if (!wanted || model->reportSent || sendTask) { if (!sendTask) [self advance]; return; }
    // Exactly the words on the page are what is sent.
    sendTask = [self run:@"send" arguments:nil input:[[reportBody text] dataUsingEncoding:NSUTF8StringEncoding]];
    if (!sendTask) { [self advance]; return; }
    [flow setBusy:YES];
    [reportBody setCaption:LWText(@"report.sending") attention:NO];
}

// The helper

- (LMHelper *)run:(NSString *)action arguments:(NSArray *)arguments input:(NSData *)input {
    NSArray *command = [LMHelper commandFromEnvironment:"LUMEN_WELCOME_HELPER"
                                               standard:[NSArray arrayWithObject:LWHelperPath] action:action];
    if (arguments) command = [command arrayByAddingObjectsFromArray:arguments];
    LMHelper *task = [[LMHelper alloc] initWithName:action delegate:self];
    if ([task launch:command input:input]) return task;
    [task release];
    return nil;
}

- (void)task:(LMHelper *)task report:(NSDictionary *)answer {
    NSString *event = [answer objectForKey:@"event"];
    if (![event isKindOfClass:[NSString class]]) return;
    if (task == stateTask) {
        [model takeState:answer];
    } else if (task == pictureTask) {
        if ([event isEqual:@"picture"]) pictureSaved = YES;
        else if ([event isEqual:@"problem"] && [[answer objectForKey:@"code"] isKindOfClass:[NSString class]]) {
            [pictureProblem autorelease];
            pictureProblem = [[answer objectForKey:@"code"] copy];
        }
    } else if (task == onlineTask) {
        id state = [answer objectForKey:@"online"];
        if (![event isEqual:@"online"] || ![state isKindOfClass:[NSNumber class]]) return;
        online = [state boolValue];
        [self showAccounts];
    } else if (task == accountsTask || task == addTask) {
        NSArray *fresh = [model takeAccounts:answer];
        if (task != addTask) return;
        // The window never opened, or it closed and the list could not be read.
        if (!fresh) [self accountsSay:LWText([[answer objectForKey:@"code"] isEqual:@"consent"]
            ? @"accounts.problem" : @"accounts.unknown") attention:YES];
        else if ([fresh count]) [self accountsSay:LWFormat(@"accounts.added", [fresh componentsJoinedByString:@", "]) attention:NO];
        else [self accountsSay:LWText(@"accounts.none") attention:NO];
    } else if (task == reportTask) {
        id text = [answer objectForKey:@"text"];
        if ([event isEqual:@"report"] && [text isKindOfClass:[NSString class]] && [text length]) {
            [model->report autorelease];
            model->report = [text copy];
        }
    } else if (task == sendTask) {
        if ([event isEqual:@"sent"]) model->reportSent = YES;
    } else if (task == settingsTask) {
        if ([event isEqual:@"opened"]) settingsOpened = YES;
    }
}

- (void)task:(LMHelper *)task finished:(int)status {
    if (task == stateTask) {
        [stateTask release]; stateTask = nil;
        [self begin];
    } else if (task == seenTask) {
        [seenTask release]; seenTask = nil;
    } else if (task == pictureTask) {
        [self pictureFinished];
    } else if (task == onlineTask) {
        [onlineTask release]; onlineTask = nil;
    } else if (task == accountsTask) {
        [accountsTask release]; accountsTask = nil;
        [self showAccounts];
    } else if (task == addTask) {
        [addTask release]; addTask = nil;
        [self showAccounts];
        // The sign-in window had the screen. Welcome is where the person was.
        [self showWindow:nil];
    } else if (task == reportTask) {
        [reportTask release]; reportTask = nil;
        // A report that could not be put together is not offered.
        if (!model->report) [model withdraw:LWReport];
        if (reportWanted) {
            reportWanted = NO;
            [flow setBusy:NO];
            if (model->report) [self show:LWReport forward:YES];
            else [self advance];
        }
    } else if (task == sendTask) {
        [sendTask release]; sendTask = nil;
        // Sent or not, the answer is the same: on to the next page, with nothing to fix.
        [flow setBusy:NO];
        [reportBody setCaption:nil attention:NO];
        if ([[flow page]->identifier isEqual:LWReport]) [self advance];
    } else if (task == settingsTask) {
        [self settingsFinished];
    }
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    // A helper that exits early must not take the app with it.
    signal(SIGPIPE, SIG_IGN);
    [[NSUserDefaults standardUserDefaults] registerDefaults:
        [NSDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"]];
    [NSApplication sharedApplication];
    LWController *controller = [LWController new];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 0;
}
