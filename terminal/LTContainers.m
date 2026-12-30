// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LTContainers.h"
#import "../kit/LumenContainerLink.h"
#import "../kit/LumenTask.h"
#include <poll.h>
#include <signal.h>

static NSString *const itemTitle = @"New Tab in Container";
static const NSUInteger longestName = 48, mostRows = 100;
// A menu that stays open is asked for once a second.
static const NSTimeInterval askAgain = 5;

static NSString *podman(void) {
    // Tests name a stand-in here.
    NSString *other = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_TERMINAL_PODMAN"];
    return [other isAbsolutePath] ? other : @"/usr/bin/podman";
}

BOOL LTIsContainerID(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || [text length] != 64) return NO;
    NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
    return [text rangeOfCharacterFromSet:others].location == NSNotFound;
}

NSString *LTContainerDisplayName(NSString *name, NSString *container) {
    static NSCharacterSet *hidden;
    if (!hidden) {
        // Control and format characters, which can hide or turn around what is beside them, and line ends.
        NSMutableCharacterSet *set = [[NSCharacterSet controlCharacterSet] mutableCopy];
        [set formUnionWithCharacterSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [set formUnionWithCharacterSet:[NSCharacterSet illegalCharacterSet]];
        [set addCharactersInRange:NSMakeRange(0x200b, 5)];
        [set addCharactersInRange:NSMakeRange(0x2028, 7)];
        [set addCharactersInRange:NSMakeRange(0x2060, 16)];
        hidden = set;
    }
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *word in [name componentsSeparatedByCharactersInSet:hidden]) if ([word length]) [words addObject:word];
    NSString *shown = [words componentsJoinedByString:@" "];
    if (![shown length]) return [container length] > 12 ? [container substringToIndex:12] : container;
    if ([shown length] <= longestName) return shown;
    // Both ends tell names apart. Never cut inside a letter.
    NSUInteger head = [shown rangeOfComposedCharacterSequenceAtIndex:longestName / 2].location;
    NSUInteger tail = NSMaxRange([shown rangeOfComposedCharacterSequenceAtIndex:[shown length] - longestName / 2]);
    return [NSString stringWithFormat:@"%@…%@", [shown substringToIndex:MIN(head, longestName)],
        [shown substringFromIndex:MAX(tail, [shown length] - longestName)]];
}

NSArray *LTContainerShellCommand(NSString *container) {
    if (!LTIsContainerID(container)) return nil;
    // Podman's own errors come apart from what the shell shows. Without this the tab would end before anyone
    // could read why. Ending a shell, however it ends, says nothing.
    NSString *script = @"said=$(\"$@\" 2>&1 >/dev/tty); code=$?\n"
        "if [ \"$code\" -ge 125 ] && [ -n \"$said\" ]; then\n"
        "  stty sane\n"
        "  printf '%s\\n' 'This container could not be opened.' \\\n"
        "    'It may have been stopped or removed, or it may have no shell.' ''\n"
        "  printf '%s\\n' \"$said\" | head -c 600 | tr -d '\\000-\\010\\013-\\037\\177'\n"
        "  printf '\\n%s' 'Press Return to end this session. '\n"
        "  read -r answer\n"
        "fi\n"
        "exit \"$code\"";
    return [NSArray arrayWithObjects:@"/bin/sh", @"-c", script, @"sh", podman(), @"exec", @"-it", container,
        @"sh", @"-c", @LMContainerShellScript, nil];
}

NSArray *LTContainersInList(NSString *list) {
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *ids = [NSMutableSet set], *names = [NSMutableSet set];
    for (NSString *line in [list componentsSeparatedByString:@"\n"]) {
        if ([line length] < 64) continue;
        NSString *container = [line substringToIndex:64];
        if (!LTIsContainerID(container) || [ids containsObject:container]) continue;
        if ([line length] > 64 && [line characterAtIndex:64] != '\t') continue;
        NSString *name = LTContainerDisplayName([line length] > 65 ? [line substringFromIndex:65] : nil, container);
        // Names that look the same, once they are safe to show, are told apart.
        if ([names containsObject:name]) name = [NSString stringWithFormat:@"%@ (%@)", name, [container substringToIndex:12]];
        [ids addObject:container];
        [names addObject:name];
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:container, @"id", name, @"name", nil]];
    }
    NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES
                                                              selector:@selector(caseInsensitiveCompare:)];
    return [found sortedArrayUsingDescriptors:[NSArray arrayWithObject:byName]];
}

// The theme draws a context menu from the rows it had when it opened.
@interface NSView (LTOpenMenu)
- (void)expand:(NSView *)pane keyboard:(BOOL)keyboard;
- (NSArray *)accessibilityChildren;
@end

@implementation LTContainers

- (id)initWithTarget:(id)aTarget action:(SEL)anAction {
    if (!(self = [super init])) return nil;
    target = aTarget;
    action = anAction;
    lasting = [[NSMenu alloc] initWithTitle:itemTitle];
    [lasting setDelegate:(id)self];
    return self;
}

- (void)dealloc {
    [home setDelegate:nil];
    [menuBar setDelegate:nil];
    [home release];
    [menuBar release];
    [lasting setDelegate:nil];
    [passing setDelegate:nil];
    [lasting release];
    [passing release];
    [containers release];
    [problem release];
    [super dealloc];
}

// The rows of a menu as they should be now: one for each container, or one that says why there is none.
- (void)fill:(NSMenu *)menu {
    NSMutableArray *titles = [NSMutableArray array];
    NSUInteger count = MIN([containers count], mostRows);
    for (NSUInteger i = 0; i < count; i++) [titles addObject:[[containers objectAtIndex:i] objectForKey:@"name"]];
    if (problem) [titles addObject:problem];
    else if (!containers) [titles addObject:@"Looking for containers…"];
    else if (!count) [titles addObject:@"No containers are running"];
    else if (count < [containers count])
        [titles addObject:[NSString stringWithFormat:@"%lu more are running", (unsigned long)([containers count] - count)]];

    // The menu bar asks again and again. Items that would be the same stay, so a menu that is open does too.
    BOOL same = [titles count] == (NSUInteger)[menu numberOfItems];
    for (NSUInteger i = 0; same && i < [titles count]; i++) {
        NSMenuItem *item = [menu itemAtIndex:i];
        id wanted = i < count ? [containers objectAtIndex:i] : nil, has = [item representedObject];
        same = [[item title] isEqual:[titles objectAtIndex:i]] && (has == wanted || [has isEqual:wanted]);
    }
    if (same) return;
    while ([menu numberOfItems]) [menu removeItemAtIndex:[menu numberOfItems] - 1];
    for (NSUInteger i = 0; i < [titles count]; i++) {
        NSMenuItem *item = [menu addItemWithTitle:[titles objectAtIndex:i] action:i < count ? action : NULL keyEquivalent:@""];
        if (i < count) {
            [item setTarget:target];
            [item setRepresentedObject:[containers objectAtIndex:i]];
        } else [item setEnabled:NO];
    }
}

- (void)reopen:(NSMenu *)menu without:(NSArray *)old {
    if ([[menu itemArray] isEqual:old]) return;
    for (NSWindow *window in [NSApp windows])
        for (NSView *popup in [[[[window contentView] subviews] copy] autorelease]) {
            if (![popup respondsToSelector:@selector(expand:keyboard:)]) continue;
            NSArray *panes = [[[popup subviews] copy] autorelease];
            for (NSUInteger i = 1; i < [panes count]; i++) {
                id first = [[[panes objectAtIndex:i] accessibilityChildren] firstObject];
                if (!first || [old indexOfObjectIdenticalTo:first] == NSNotFound) continue;
                [popup expand:[panes objectAtIndex:i - 1] keyboard:[[NSApp currentEvent] type] == NSKeyDown];
                break;
            }
        }
}

// --- Asking Podman ---

static NSDictionary *look(int triesLeft) {
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:pipe];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    [task setLaunchPath:@"/usr/bin/timeout"];
    [task setArguments:[NSArray arrayWithObjects:@"-k", @"1", @"4", podman(), @"ps", @"--no-trunc", @"--format",
        @"{{.ID}}\t{{.Names}}", nil]];
    NSString *trouble = @"Containers could not be listed", *silent = @"Podman is not answering";
    @try {
        [task launch];
        const NSUInteger most = 1024 * 1024;
        // What Podman started can outlive it with the pipe in its hands, so the end is not waited for either.
        NSMutableData *bytes = [NSMutableData data];
        struct pollfd wait = {[[pipe fileHandleForReading] fileDescriptor], POLLIN, 0};
        NSTimeInterval end = [NSDate timeIntervalSinceReferenceDate] + 6, left;
        char part[16384];
        ssize_t size = -1;
        while ([bytes length] < most && (left = end - [NSDate timeIntervalSinceReferenceDate]) > 0) {
            int ready = poll(&wait, 1, (int)(left * 1000) + 1);
            if (ready < 0 && errno == EINTR) continue;
            if (ready <= 0 || (size = read(wait.fd, part, sizeof(part))) <= 0) break;
            [bytes appendBytes:part length:(NSUInteger)size];
            size = -1;
        }
        [[pipe fileHandleForReading] closeFile];
        if (size) return [NSDictionary dictionaryWithObject:[bytes length] < most ? silent : trouble forKey:@"problem"];
        if (!LMTaskEnded(task)) return triesLeft ? look(triesLeft - 1) : [NSDictionary dictionaryWithObject:trouble forKey:@"problem"];
        int status = [task terminationStatus];
        // `timeout` ends itself as well when it has to be hard.
        if (status == 124 || status == 137 || status == SIGKILL) trouble = silent;
        else if (!status) {
            NSString *text = [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease]
                // A name that is no text must not hide the other containers.
                ?: [[[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding] autorelease];
            return [NSDictionary dictionaryWithObject:LTContainersInList(text) forKey:@"containers"];
        }
    } @catch (NSException *exception) { (void)exception; }
    return [NSDictionary dictionaryWithObject:trouble forKey:@"problem"];
}

- (void)look:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [self performSelectorOnMainThread:@selector(found:) withObject:look(1) waitUntilDone:NO];
    [pool drain];
}

- (void)found:(NSDictionary *)answer {
    asking = NO;
    answered = [NSDate timeIntervalSinceReferenceDate];
    [containers release];
    containers = [[answer objectForKey:@"containers"] retain];
    [problem release];
    problem = [[answer objectForKey:@"problem"] copy];
    [self fill:lasting];
    if (!passing) return;
    NSArray *old = [[[passing itemArray] copy] autorelease];
    [self fill:passing];
    [self reopen:passing without:old];
}

- (void)ask {
    if (asking || [NSDate timeIntervalSinceReferenceDate] - answered < askAgain) return;
    asking = YES;
    [NSThread detachNewThreadSelector:@selector(look:) toTarget:self withObject:nil];
}

// --- Menus ---

static BOOL hasPodman(void) { return access([podman() fileSystemRepresentation], X_OK) == 0; }

- (void)menuNeedsUpdate:(NSMenu *)menu {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (menu == menuBar) {
        everything = now;
        return;
    }
    if (menu == home) {
        NSMenuItem *item = nil;
        for (NSMenuItem *each in [home itemArray]) if ([each submenu] == lasting) item = each;
        if (hasPodman() == (item != nil)) return;
        if (item) {
            [item setSubmenu:nil];
            [home removeItem:item];
        } else {
            item = [home insertItemWithTitle:itemTitle action:NULL keyEquivalent:@"" atIndex:place];
            [home setSubmenu:lasting forItem:item];
        }
        return;
    }
    if (menu != lasting && menu != passing) return;
    if (![menu numberOfItems]) [self fill:menu];
    // After an event, and before a shortcut is looked for, the whole menu bar is brought up to date, from its top.
    // That is no look at a menu: someone who opens one updates only that, and again each second while it is open.
    if (menu == passing || fabs(now - everything) > 0.1) [self ask];
}

- (void)keepItemIn:(NSMenu *)menu atIndex:(NSInteger)index {
    // Kept: with menus in another style, GNUstep takes this one apart and puts its items in the menu bar.
    home = [menu retain];
    menuBar = [[menu supermenu] retain];
    place = index;
    [home setDelegate:(id)self];
    [menuBar setDelegate:(id)self];
    [self menuNeedsUpdate:home];
}

- (void)addItemToContextMenu:(NSMenu *)menu {
    if (!hasPodman()) return;
    [passing setDelegate:nil];
    [passing release];
    passing = [[NSMenu alloc] initWithTitle:itemTitle];
    [passing setDelegate:(id)self];
    [self fill:passing];
    [self ask];
    [menu setSubmenu:passing forItem:[menu addItemWithTitle:itemTitle action:NULL keyEquivalent:@""]];
}

@end
