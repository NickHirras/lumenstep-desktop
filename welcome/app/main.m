// SPDX-License-Identifier: GPL-2.0-or-later
// Welcome. Opens once, the first time an account signs in, and offers a few
// optional things: a network to join where the computer is offline and has
// Wi-Fi, a picture, online accounts, the assistant and a hardware report to
// send, shown whole first. Every step can be skipped and done later. A page
// then shows the way around the desktop, and the last page says where each
// step lives.
// The app changes nothing itself: welcome/helper does, through the same
// services System Settings uses. The one thing the app does itself is open
// the camera for a photo, so that the privacy indicator names Welcome and
// the camera closes with it. See docs/welcome.md.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <signal.h>
#import "../../kit/LumenUtility.inc"
#import "../../kit/LumenProgress.inc"
#import "../../kit/LumenSetup.inc"
#import "../../kit/LumenHelper.inc"
#import "../../kit/LumenCamera.inc"
#import "../../kit/LumenConnect.inc"
#import "../../kit/LumenMenu.h"
#import "LWModel.h"

static NSString *LWHelperPath = @"/usr/lib/lumenstep/welcome/helper";
// The pictures in the app, in the order they are shown.
static NSString *const LWPictures[] = { @"lantern", @"moth", @"cat", @"fox", @"owl", @"hare",
    @"heron", @"koi", @"firefly", @"beetle", @"fern", @"lighthouse", @"moon", @"sun", @"tea" };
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

// The network step is LumenKit's, shared with the installer. It speaks
// Welcome's words, role by role. "refused" is for an account that the
// system's rules do not let join.
static NSDictionary *LWConnectWords(void) {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LWText(@"internet.title"), @"title", LWText(@"internet.message"), @"message",
        LWText(@"internet.list"), @"list", LWText(@"internet.connect"), @"connect", LWText(@"action.skip"), @"skip",
        LWText(@"action.continue"), @"continue", LWText(@"action.back"), @"back",
        LWText(@"internet.looking"), @"looking", LWText(@"internet.choose"), @"choose",
        LWText(@"internet.cable"), @"cable", LWText(@"internet.online"), @"online",
        LWText(@"internet.connecting"), @"connecting", LWText(@"internet.failed"), @"failed",
        LWText(@"internet.refused"), @"refused",
        LWText(@"internet.strong"), @"strong", LWText(@"internet.good"), @"good", LWText(@"internet.weak"), @"weak",
        LWText(@"internet.open"), @"open", LWText(@"internet.secured"), @"secured",
        LWText(@"internet.connected"), @"connected", LWText(@"internet.unsupported"), @"unsupported",
        LWText(@"internet.detail"), @"detail",
        LWText(@"internet.password.title"), @"passwordTitle", LWText(@"internet.password.message"), @"passwordMessage",
        LWText(@"internet.password.label"), @"passwordLabel", LWText(@"internet.password.help"), @"passwordHelp",
        LWText(@"internet.password.remedy"), @"passwordRemedy", LWText(@"internet.password.short"), @"passwordShort",
        LWText(@"internet.none.title"), @"offlineTitle", LWText(@"internet.none.message"), @"offlineMessage",
        LWText(@"internet.none.next"), @"offlineNext", LWText(@"action.skip"), @"offlineContinue",
        LWText(@"action.tryAgain"), @"offlineRetry", LWText(@"internet.none.checking"), @"offlineChecking",
        LWText(@"internet.none.still"), @"offlineStill", nil];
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
    did = [self label:first font:LMSetupFont(LMTypeBodySize, NO) role:LMSetupRoleInk];
    later = [self label:second font:LMSetupFont(LMTypeBodySize, NO) role:LMSetupRoleMuted];
    [did setHidden:![first length]];
    [later setHidden:![second length]];
    return self;
}
- (CGFloat)heightForWidth:(CGFloat)width {
    CGFloat first = [did isHidden] ? 0 : LMSetupTextHeight([did stringValue], [did font], width) + LMSpace5;
    return MAX(1, first + ([later isHidden] ? 0 : LMSetupTextHeight([later stringValue], [later font], width)));
}
- (void)arrange {
    CGFloat width = NSWidth([self bounds]), y = 0;
    if (![did isHidden]) y = [self place:did x:0 y:y width:width minimum:LMSetupLine(LMTypeBodyHeight)] + LMSpace5;
    if (![later isHidden]) [self place:later x:0 y:y width:width minimum:LMSetupLine(LMTypeBodyHeight)];
}
@end

// Finding your way: a few things that are always in the same place, each
// beside the symbol it has on the screen. Nothing here is a choice.
typedef enum { LWSymbolApps, LWSymbolSettings, LWSymbolMenus, LWSymbolStar } LWSymbol;

// Drawn as the dock and the panel draw theirs, on the kit's 20-unit grid:
// nine dots for All Apps, crossed tools for System Settings, a screen with
// the panel across its top, and the star, filled. ground is what is behind.
static void LWDrawSymbol(LWSymbol symbol, NSRect rect, NSColor *ink, NSColor *ground) {
    NSAffineTransform *place = [NSAffineTransform transform];
    [place translateXBy:NSMinX(rect) yBy:NSMinY(rect)];
    [place scaleXBy:NSWidth(rect) / LMSizeIcon yBy:NSHeight(rect) / LMSizeIcon];
    [NSGraphicsContext saveGraphicsState];
    [place concat];
    [ink set];
    if (symbol == LWSymbolApps) {
        NSBezierPath *dots = [NSBezierPath bezierPath];
        for (int i = 0; i < 9; i++)
            [dots appendBezierPathWithOvalInRect:NSMakeRect(3.6 + 5 * (i % 3), 3.6 + 5 * (i / 3), 2.8, 2.8)];
        [dots fill];
    } else if (symbol == LWSymbolSettings) {
        // A wrench with an open jaw at each end, and a screwdriver lying across it.
        NSBezierPath *wrench = [NSBezierPath bezierPath], *jaws = [NSBezierPath bezierPath];
        [wrench appendBezierPathWithOvalInRect:NSMakeRect(1.2, 1.2, 8.2, 8.2)];
        [wrench appendBezierPathWithOvalInRect:NSMakeRect(10.6, 10.6, 8.2, 8.2)];
        [wrench fill];
        [wrench removeAllPoints];
        [wrench moveToPoint:NSMakePoint(5.3, 5.3)];
        [wrench lineToPoint:NSMakePoint(14.7, 14.7)];
        [wrench setLineWidth:2.4];
        [wrench stroke];
        [jaws moveToPoint:NSMakePoint(4.8, 4.8)];
        [jaws lineToPoint:NSMakePoint(0.4, 0.4)];
        [jaws moveToPoint:NSMakePoint(15.2, 15.2)];
        [jaws lineToPoint:NSMakePoint(19.6, 19.6)];
        NSBezierPath *blade = [NSBezierPath bezierPath], *handle = [NSBezierPath bezierPath];
        [blade moveToPoint:NSMakePoint(17.2, 2.8)];
        [blade lineToPoint:NSMakePoint(9.4, 10.6)];
        [handle moveToPoint:NSMakePoint(8.8, 11.2)];
        [handle lineToPoint:NSMakePoint(4, 16)];
        [handle setLineCapStyle:NSRoundLineCapStyle];
        // The jaws are cut out, and the screwdriver has a sliver of the plate around it.
        [ground set];
        [jaws setLineWidth:3]; [jaws stroke];
        [blade setLineWidth:3.6]; [blade stroke];
        [handle setLineWidth:5.8]; [handle stroke];
        [ink set];
        [blade setLineWidth:1.7]; [blade stroke];
        [handle setLineWidth:3.8]; [handle stroke];
    } else if (symbol == LWSymbolMenus) {
        // A screen on its stand, with the bar the menus are in across its top.
        NSRect glass = NSMakeRect(2.5, 3, 15, 10.5);
        NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:glass xRadius:1.8 yRadius:1.8];
        [NSGraphicsContext saveGraphicsState];
        [screen addClip];
        NSRectFill(NSMakeRect(NSMinX(glass), NSMinY(glass), NSWidth(glass), 3.6));
        [NSGraphicsContext restoreGraphicsState];
        [screen moveToPoint:NSMakePoint(10, 13.5)];
        [screen lineToPoint:NSMakePoint(10, 16.8)];
        [screen moveToPoint:NSMakePoint(6.5, 16.8)];
        [screen lineToPoint:NSMakePoint(13.5, 16.8)];
        [screen setLineWidth:LMStrokeIcon];
        [screen setLineCapStyle:NSRoundLineCapStyle];
        [screen setLineJoinStyle:NSRoundLineJoinStyle];
        [screen stroke];
    } else {
        [LMIconPath(LMIconStar, NSMakeRect(0, 0, LMSizeIcon, LMSizeIcon), NO) fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

@interface LWGuide : LMSetupPane {
    NSMutableArray *symbols, *titles, *sentences;
}
- (void)addSymbol:(LWSymbol)symbol title:(NSString *)title sentence:(NSString *)sentence;
@end
@implementation LWGuide
- (id)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    symbols = [NSMutableArray new];
    titles = [NSMutableArray new];
    sentences = [NSMutableArray new];
    return self;
}
- (void)dealloc { [symbols release]; [titles release]; [sentences release]; [super dealloc]; }
- (void)addSymbol:(LWSymbol)symbol title:(NSString *)title sentence:(NSString *)sentence {
    [symbols addObject:[NSNumber numberWithInt:symbol]];
    [titles addObject:[self label:title font:LMSetupFont(LMTypeBodySize, YES) role:LMSetupRoleInk]];
    [sentences addObject:[self label:sentence font:LMSetupFont(LMTypeLabelSize, NO) role:LMSetupRoleMuted]];
}
// Rows down the pane, the symbol's tile before the words. With place set the
// labels move. Returns the height the rows take with that much between them.
- (CGFloat)rowsAtWidth:(CGFloat)width gap:(CGFloat)gap place:(BOOL)place {
    CGFloat start = LMSpace8 + LMSpace3, room = MAX(1, width - start), y = 0;
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = 0; i < [titles count]; i++) {
        NSTextField *title = [titles objectAtIndex:i], *sentence = [sentences objectAtIndex:i];
        CGFloat top = y;
        CGFloat middle = y + MAX(LMSetupLine(LMTypeBodyHeight), LMSetupTextHeight([title stringValue], [title font], room));
        y = middle + MAX(LMSetupLine(LMTypeLabelHeight), LMSetupTextHeight([sentence stringValue], [sentence font], room));
        if (place) {
            NSRect b = NSMakeRect(0, 0, width, y);
            [title setFrame:LMLogicalRect(b, NSMakeRect(start, top, room, middle - top), rtl)];
            [sentence setFrame:LMLogicalRect(b, NSMakeRect(start, middle, room, y - middle), rtl)];
        }
        y = MAX(y, top + LMSpace8) + (i + 1 < [titles count] ? gap : 0);
    }
    return y;
}
// In one column the page's symbol gives way before the rows are cut short.
- (CGFloat)heightForWidth:(CGFloat)width { return [self rowsAtWidth:width gap:LMSpace2 place:NO]; }
- (void)arrange {
    NSRect b = [self bounds];
    // As much air between the rows as the window has to give.
    CGFloat gap = LMSpace5;
    if ([self rowsAtWidth:NSWidth(b) gap:gap place:NO] > NSHeight(b)) gap = LMSpace3;
    if ([self rowsAtWidth:NSWidth(b) gap:gap place:NO] > NSHeight(b)) gap = LMSpace2;
    [self rowsAtWidth:NSWidth(b) gap:gap place:YES];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSColor *plate = LMRawColor(p.surfaceAltBg);
    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = 0; i < [titles count]; i++) {
        NSRect tile = LMLogicalRect([self bounds],
            NSMakeRect(0, NSMinY([[titles objectAtIndex:i] frame]), LMSpace8, LMSpace8), rtl);
        [plate setFill];
        [[NSBezierPath bezierPathWithRoundedRect:tile xRadius:LMRadiusControlSelected yRadius:LMRadiusControlSelected] fill];
        LWDrawSymbol([[symbols objectAtIndex:i] intValue], NSInsetRect(tile, LMSpace2, LMSpace2), LMRawColor(p.ink), plate);
    }
}
@end

@interface LWController : NSObject <LMSetupFlowDelegate, LMHelperDelegate, LMConnectOwner> {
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

    LMConnectStep *connect;      // The network to join, where one is offered.
    BOOL internetShown;          // Its page has been reached, so it stays in the flow.
    BOOL internetWanted;         // Get Started is waiting to hear about the connection.

    LMSetupGallery *gallery;
    NSString *pictureNow;        // The tile that is the account's picture as it stands.
    NSString *chosenFile;        // A file the person picked or a photo they took, offered as a tile of its own.
    NSImage *chosenImage;
    BOOL chosenPhoto;            // That tile is a photo from the camera.
    NSString *keptFile;          // The tile's picture as it was last saved to the account, to go back to.
    NSImage *keptImage;
    BOOL keptPhoto;
    BOOL showCurrent;            // The picture the account arrived with is still offered.
    LMSetupPhoto *photoBody, *takenBody;
    NSImage *takenPhoto;         // The photo on show, until it is used or given up.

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
- (void)showInternet:(BOOL)forward;
- (LMHelper *)run:(NSString *)action arguments:(NSArray *)arguments input:(NSData *)input;
- (void)savePicture;
- (void)pictureFinished;
- (void)offerPicture:(NSString *)path image:(NSImage *)image photo:(BOOL)photo;
- (void)takePhoto;
- (void)usePhoto;
- (void)syncCamera;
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
    NSRect content = (NSRect){ NSZeroPoint, LMSetupWindowSize(header) };
    content.size.height += header;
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

    // The network step looks at the connection for itself, so its list is of now.
    connect = [[LMConnectStep alloc] initWithFlow:flow owner:self words:LWConnectWords()];
    if ([model offers:LWInternet]) [connect check];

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
    [connect stop];
    [stateTask abandon:YES]; [onlineTask abandon:YES]; [accountsTask abandon:YES];
    [addTask abandon:YES]; [reportTask abandon:YES];
    [seenTask abandon:NO]; [pictureTask abandon:NO]; [sendTask abandon:NO]; [settingsTask abandon:NO];
    [[photoBody cameraView] stop];
    // A photo that is being saved to the account right now is still being read.
    if (!pictureTask) LMCameraForgetPhotos();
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
        LMOption *option = [LMOption optionWithKey:LWChosenTile
            title:LWText(chosenPhoto ? @"picture.name.photo" : @"picture.name.chosen") detail:nil];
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
        // A new account has no files of its own yet. With a camera, a photo is the way to one's own face.
        if (model->camera) [gallery setSecondAction:LWText(@"picture.camera") target:self selector:@selector(openCamera:)];
        [self listPictures:pictureNow];
    }
    LMSetupPage *page = [self page:LWPicture shape:2 icon:LMIconImage];
    page->body = [gallery retain];
    page->focus = [[gallery grid] retain];
    page->primary = [LWText(@"action.continue") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

- (LMSetupPhoto *)cameraBody {
    LMSetupPhoto *body = [[[LMSetupPhoto alloc] initWithFrame:NSZeroRect] autorelease];
    [[body cameraView] setName:LWText(@"photo.camera") starting:LWText(@"photo.starting") live:LWText(@"photo.live")
        silent:LWText(@"photo.silent") still:LWText(@"photo.still")];
    [[body cameraView] setPausedSentence:LWText(@"photo.paused")];
    return body;
}

// The live picture. The camera is opened when this page is shown and closed when it is left.
// It also closes by itself when nobody can see the picture, and then the page's button opens it.
- (LMSetupPage *)photoPage {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:LMCameraDidPauseNotification object:nil];
    [photoBody release];
    photoBody = [[self cameraBody] retain];
    [center addObserver:self selector:@selector(cameraPaused:) name:LMCameraDidPauseNotification
        object:[photoBody cameraView]];
    LMSetupPage *page = [self page:LWPhoto shape:4 icon:LMIconPerson];
    page->body = [photoBody retain];
    page->primary = [LWText(@"photo.take") copy];
    page->leading = [LWText(@"action.back") copy];
    return page;
}

// The photo, with the camera closed.
- (LMSetupPage *)takenPage {
    [takenBody release];
    takenBody = [[self cameraBody] retain];
    [[takenBody cameraView] showPhoto:takenPhoto];
    LMSetupPage *page = [self page:LWTaken shape:2 icon:LMIconImage];
    page->body = [takenBody retain];
    page->primary = [LWText(@"taken.use") copy];
    page->secondary = [LWText(@"taken.retake") copy];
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

- (LMSetupPage *)wayPage {
    LWGuide *guide = [[LWGuide alloc] initWithFrame:NSZeroRect];
    [guide addSymbol:LWSymbolApps title:LWText(@"way.apps") sentence:LWText(@"way.apps.detail")];
    [guide addSymbol:LWSymbolSettings title:LWText(@"way.settings") sentence:LWText(@"way.settings.detail")];
    [guide addSymbol:LWSymbolMenus title:LWText(@"way.menus") sentence:LWText(@"way.menus.detail")];
    [guide addSymbol:LWSymbolStar title:LWText(@"way.star") sentence:LWText(@"way.star.detail")];
    LMSetupPage *page = [self page:LWWay shape:0 icon:LMIconInfo];
    page->body = guide;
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
    // The camera is open only while its page is on show.
    if (![identifier isEqual:LWPhoto]) [[photoBody cameraView] stop];
    if ([identifier isEqual:LWInternet]) { [self showInternet:forward]; return; }
    LMSetupPage *page = [identifier isEqual:LWWelcome] ? [self welcomePage]
        : [identifier isEqual:LWPicture] ? [self picturePage]
        : [identifier isEqual:LWPhoto] ? [self photoPage]
        : [identifier isEqual:LWTaken] ? [self takenPage]
        : [identifier isEqual:LWAccounts] ? [self accountsPage]
        : [identifier isEqual:LWAssistant] ? [self assistantPage]
        : [identifier isEqual:LWReport] ? [self reportPage]
        : [identifier isEqual:LWWay] ? [self wayPage] : [self donePage];
    BOOL first = [flow page] == nil;
    [flow setBusy:NO];
    [flow present:page forward:forward animated:!first];
    if ([identifier isEqual:LWPhoto]) {
        [[photoBody cameraView] startWithDevice:model->camera];
        [self syncCamera];
    }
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

// The network

// The step's pages are shown only to a computer that is offline and has Wi-Fi.
// The helper said so when Welcome opened. If the step's own look says otherwise
// by the time its page is reached, there is nothing to ask and it is left out.
- (void)showInternet:(BOOL)forward {
    if (!internetShown && [connect isChecking]) {
        internetWanted = YES;
        [flow setBusy:YES];
        [self performSelector:@selector(internetLate) withObject:nil afterDelay:LWStateWait];
        return;
    }
    if (internetShown || (![connect isOnline] && [connect hasWifi])) {
        internetShown = YES;
        [connect enter:forward];
        return;
    }
    [model withdraw:LWInternet];
    // It may have been the only step. Then the first page is the last, and says so.
    if ([model->steps count]) [self advance];
    else [self show:LWWelcome forward:YES];
}

- (void)internetLate {
    // No word about the connection: the flow is not held for it.
    [connect stop];
    [self connectStepDidCheck:connect];
}

- (void)connectStepDidCheck:(LMConnectStep *)step {
    if (!internetWanted) return;
    internetWanted = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(internetLate) object:nil];
    [flow setBusy:NO];
    [self showInternet:YES];
}

- (NSArray *)connectStep:(LMConnectStep *)step commandFor:(NSString *)action {
    // Welcome's helper passes these on to the shell's own, joining as the person signed in.
    return [[LMHelper commandFromEnvironment:"LUMEN_WELCOME_HELPER"
        standard:[NSArray arrayWithObject:LWHelperPath] action:@"network"] arrayByAddingObject:action];
}

- (void)setupStep:(id)step present:(LMSetupPage *)page forward:(BOOL)forward {
    [flow setBusy:NO];
    [flow present:page forward:forward animated:YES];
    [self trace:page->identifier];
}

- (void)setupStep:(id)step finished:(LMSetupStepOutcome)outcome {
    BOOL back = outcome == LMSetupStepBack;
    model->internetOn = [connect isOnline];
    NSString *next = back ? [model pageBefore:LWInternet] : [model pageAfter:LWInternet];
    if (next) [self show:next forward:!back];
}

// Actions

- (void)setupFlow:(LMSetupFlow *)sender perform:(LMSetupAction)action {
    if ([connect owns:[flow page]]) { [connect perform:action]; return; }
    NSString *at = [flow page]->identifier;
    if (action == LMSetupActionLeading) {
        NSString *before = [model pageBefore:at];
        if (before) [self show:before forward:NO];
    } else if (action == LMSetupActionSecondary) {
        // Retake opens the camera again.
        if ([at isEqual:LWTaken]) { [self show:LWPhoto forward:NO]; return; }
        // Not now: Welcome closes, and everything it offered stays in System Settings.
        [window performClose:nil];
    } else if ([at isEqual:LWPicture]) {
        [self savePicture];
    } else if ([at isEqual:LWPhoto]) {
        [self takePhoto];
    } else if ([at isEqual:LWTaken]) {
        [self usePhoto];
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
    [self offerPicture:path image:path ? [[[NSImage alloc] initWithContentsOfFile:path] autorelease] : nil photo:NO];
    // Either way the pictures have the keyboard again, so Return is Continue.
    [[flow window] makeFirstResponder:[gallery grid]];
}

// A picture of the person's own, from a file or from the camera, becomes a
// tile and the choice. Nothing is saved until Continue.
- (void)offerPicture:(NSString *)path image:(NSImage *)image photo:(BOOL)photo {
    BOOL usable = image && [image size].width >= 1 && [image size].height >= 1;
    if (usable) {
        [chosenFile autorelease]; chosenFile = [path copy];
        [chosenImage autorelease]; chosenImage = [image retain];
        chosenPhoto = photo;
        [self listPictures:LWChosenTile];
    }
    [gallery setCaption:usable ? nil : LWText(@"picture.problem.unreadable") attention:!usable];
}

// The camera

- (void)openCamera:(id)sender {
    if (![flow isBusy] && model->camera) [self show:LWPhoto forward:YES];
}

// The page's button takes the photo. Once the camera has closed by itself, it turns the camera on.
- (void)syncCamera {
    LMSetupPage *page = [flow page];
    if (![page->identifier isEqual:LWPhoto]) return;
    NSString *verb = LWText([[photoBody cameraView] state] == LMCameraPaused ? @"photo.on" : @"photo.take");
    if ([page->primary isEqual:verb]) return;
    [page->primary release];
    page->primary = [verb copy];
    [flow refreshActions];
}
- (void)cameraPaused:(NSNotification *)note { [self syncCamera]; }

- (void)takePhoto {
    LMCameraView *view = [photoBody cameraView];
    if ([view state] == LMCameraPaused) {
        // The person asks for the camera again.
        [view startWithDevice:model->camera];
        [self syncCamera];
        return;
    }
    // Until a picture arrives there is nothing to take, and its place on the page says why.
    NSImage *photo = [[photoBody cameraView] takePhoto];
    if (!photo) return;
    [takenPhoto autorelease]; takenPhoto = [photo retain];
    [self show:LWTaken forward:YES];
}

- (void)usePhoto {
    // From here the photo is a file like any other the person might have chosen.
    NSString *path = LMCameraSavePhoto(takenPhoto);
    if (!path) { [takenBody setCaption:LWText(@"taken.problem") attention:YES]; return; }
    [self offerPicture:path image:takenPhoto photo:YES];
    [takenPhoto release]; takenPhoto = nil;
    [self show:LWPicture forward:NO];
}

- (void)savePicture {
    NSString *key = [[gallery grid] selectedKey];
    // The tile for a picture of one's own is in use only while it shows the picture that was saved.
    BOOL inUse = [key isEqual:pictureNow] && (![key isEqual:LWChosenTile] || [chosenFile isEqual:keptFile]);
    if (!key || inUse || pictureTask) { if (!pictureTask) [self advance]; return; }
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
        if ([key isEqual:LWChosenTile]) {
            [keptFile autorelease]; keptFile = [chosenFile copy];
            [keptImage autorelease]; keptImage = [chosenImage retain];
            keptPhoto = chosenPhoto;
        }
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
    if ([key isEqual:LWChosenTile] && (unreadable || keptImage)) {
        // The tile goes back to the picture that was last saved from it, or goes.
        [chosenFile autorelease]; chosenFile = [keptFile copy];
        [chosenImage autorelease]; chosenImage = [keptImage retain];
        chosenPhoto = keptPhoto;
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
        // A cable plugged in since the network was skipped: nothing is left for later.
        if (online) model->internetOn = YES;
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
