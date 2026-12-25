// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenConnect.h"
#import "LumenSetupStep.inc"

NSString *const LMConnectPageList = @"internet";
NSString *const LMConnectPagePassword = @"internet.password";
NSString *const LMConnectPageOffline = @"internet.none";

// How often the list page looks for a cable that was just plugged in.
static const NSTimeInterval LMConnectCablePoll = 4;
// What a Wi-Fi password may be: 8 to 63 characters, or 64 that spell out the key itself.
enum { LMConnectPasswordMinimum = 8, LMConnectPasswordMaximum = 64 };

@interface LMConnectStep ()
- (void)lmStatusFinished;
- (void)lmScanFinished;
- (void)lmJoinFinished:(BOOL)joined;
@end

@implementation LMConnectStep
+ (NSArray *)roles {
    return [NSArray arrayWithObjects:
        @"title", @"message", @"list", @"connect", @"skip", @"continue", @"back",
        @"looking", @"choose", @"cable", @"online", @"connecting", @"failed",
        @"strong", @"good", @"weak", @"open", @"secured", @"connected", @"unsupported", @"detail",
        @"passwordTitle", @"passwordMessage", @"passwordLabel", @"passwordHelp", @"passwordRemedy", @"passwordShort",
        @"offlineTitle", @"offlineMessage", @"offlineNext", @"offlineContinue", @"offlineRetry",
        @"offlineChecking", @"offlineStill", nil];
}
- (id)initWithFlow:(LMSetupFlow *)view owner:(id<LMConnectOwner>)delegate words:(NSDictionary *)table {
    if ((self = [super init])) {
        flow = view;
        owner = delegate;
        words = [table copy];
    }
    return self;
}
- (void)dealloc {
    [self stop];
    [words release]; [networks release]; [network release]; [rejected release]; [failure release];
    [listBody release]; [formPane release]; [form release]; [note release]; [noteAction release];
    [super dealloc];
}
- (NSString *)lmWord:(NSString *)role { return LMSetupWord(words, role); }
- (void)setWords:(NSDictionary *)table {
    [words autorelease];
    words = [table copy];
    // The list was made with the old words. Its choice was only a highlight.
    [listBody release]; listBody = nil;
    connectionShown = NO;
}
- (void)setOfflineAction:(NSString *)title target:(id)target selector:(SEL)selector {
    [noteAction autorelease];
    noteAction = [title copy];
    noteTarget = target;
    noteSelector = selector;
}
- (BOOL)isOnline { return online; }
- (BOOL)hasWifi { return wifi; }
- (BOOL)usesCable { return cable; }
- (BOOL)isChecking { return statusTask != nil; }

- (BOOL)lmShows:(NSString *)identifier {
    LMSetupPage *page = [flow page];
    return page && [page->identifier isEqual:identifier];
}
- (BOOL)owns:(LMSetupPage *)page {
    return page && ([page->identifier isEqual:LMConnectPageList] || [page->identifier isEqual:LMConnectPagePassword]
        || [page->identifier isEqual:LMConnectPageOffline]);
}
- (void)lmWatchForCable:(BOOL)wanted {
    if (wanted == (cableTimer != nil)) return;
    [cableTimer invalidate];
    cableTimer = wanted ? [NSTimer scheduledTimerWithTimeInterval:LMConnectCablePoll target:self
        selector:@selector(lmLookForCable:) userInfo:nil repeats:YES] : nil;
}
- (void)lmFinish:(LMSetupStepOutcome)outcome {
    [self lmWatchForCable:NO];
    [owner setupStep:self finished:outcome];
}
- (void)lmTell:(NSDictionary *)report {
    if ([owner respondsToSelector:@selector(setupStep:heard:)]) [owner setupStep:self heard:report];
}
- (LMHelper *)lmRun:(NSString *)action input:(NSData *)input {
    LMHelper *task = [[LMHelper alloc] initWithName:action delegate:self];
    if ([task launch:[owner connectStep:self commandFor:action] input:input]) return task;
    [task release];
    return nil;
}
- (void)lmEnd:(LMHelper **)task {
    [*task abandon:YES];
    [*task release];
    *task = nil;
}
- (void)stop {
    [self lmWatchForCable:NO];
    [self lmEnd:&statusTask];
    [self lmEnd:&scanTask];
    [self lmEnd:&joinTask];
    requested = retrying = NO;
}

// Pages

- (LMSetupPage *)lmListPage {
    if (!listBody) {
        listBody = [[LMSetupChooser alloc] initWithName:[self lmWord:@"list"] searchable:NO compact:NO];
        [[listBody picker] setTarget:self changed:@selector(lmNetworkChanged:)];
    }
    LMSetupPage *page = LMSetupStepPage(LMConnectPageList, [self lmWord:@"title"], [self lmWord:@"message"]);
    page->shape = 0;
    page->icon = LMIconWifi;
    page->body = [listBody retain];
    page->focus = [[[listBody picker] list] retain];
    page->primary = [[self lmWord:@"connect"] copy];
    page->secondary = [[self lmWord:@"skip"] copy];
    page->leading = [[self lmWord:@"back"] copy];
    return page;
}
- (LMSetupPage *)lmPasswordPage {
    [formPane release];
    [form release];
    form = [[LMForm alloc] initWithFrame:NSZeroRect title:@"" action:@"" resultExample:nil delegate:self];
    [form setHosted:YES];
    [form addSecureField:@"wifi" label:[self lmWord:@"passwordLabel"]
                    help:[self lmWord:@"passwordHelp"] remedy:[self lmWord:@"passwordRemedy"]];
    formPane = [[LMSetupFormPane alloc] initWithForm:form];
    LMSetupPage *page = LMSetupStepPage(LMConnectPagePassword, [self lmWord:@"passwordTitle"],
        [NSString stringWithFormat:[self lmWord:@"passwordMessage"], network]);
    page->shape = 4;
    page->icon = LMIconLock;
    page->body = [formPane retain];
    page->focus = [[form fieldForKey:@"wifi"] retain];
    page->primary = [[self lmWord:@"connect"] copy];
    page->leading = [[self lmWord:@"back"] copy];
    return page;
}
- (LMSetupPage *)lmOfflinePage {
    [note release];
    note = [[LMSetupNote alloc] initWithHeading:nil text:[self lmWord:@"offlineNext"]];
    if (noteAction) [note setAction:noteAction target:noteTarget selector:noteSelector];
    LMSetupPage *page = LMSetupStepPage(LMConnectPageOffline, [self lmWord:@"offlineTitle"],
        [self lmWord:@"offlineMessage"]);
    page->shape = 0;
    page->icon = LMIconWifi;
    page->body = [note retain];
    page->primary = [[self lmWord:@"offlineContinue"] copy];
    page->secondary = [[self lmWord:@"offlineRetry"] copy];
    page->leading = [[self lmWord:@"back"] copy];
    return page;
}

- (NSDictionary *)lmNetworkNamed:(NSString *)name {
    for (NSDictionary *found in networks) if ([[found objectForKey:@"ssid"] isEqual:name]) return found;
    return nil;
}

// The list also takes a connection for an answer: once there is one and no
// network is being asked for, the way forward is Continue, and the page says why.
- (void)lmShowConnection {
    if (![self lmShows:LMConnectPageList] || joinTask) return;
    LMSetupPage *page = [flow page];
    // The network already joined is an answer too, chosen or not.
    NSDictionary *chosen = [self lmNetworkNamed:[[listBody picker] selectedKey]];
    BOOL ready = online && (!chosen || [[chosen objectForKey:@"mode"] isEqual:@"connected"]);
    NSString *label = [self lmWord:ready ? @"continue" : @"connect"];
    if (![page->primary isEqual:label]) {
        [page->primary autorelease];
        page->primary = [label copy];
        // Once connected, going on skips nothing, so one way forward is enough.
        [page->secondary autorelease];
        page->secondary = ready ? nil : [[self lmWord:@"skip"] copy];
        [flow refreshActions];
    }
    if (ready) [listBody setCaption:[self lmWord:cable ? @"cable" : @"online"] attention:NO];
    else if (connectionShown) [listBody setCaption:nil attention:NO];
    connectionShown = ready;
}

- (void)lmScan {
    if (scanTask) return;
    if (![networks count]) [listBody setWaiting:[self lmWord:@"looking"]];
    scanTask = [self lmRun:@"scan" input:nil];
    if (!scanTask) [self lmScanFinished];
}

- (void)lmShowList:(BOOL)forward {
    [owner setupStep:self present:[self lmListPage] forward:forward];
    [self lmScan];
    [self lmShowConnection];
    [self lmWatchForCable:[self lmShows:LMConnectPageList]];
}
- (void)lmShowOffline:(BOOL)forward {
    [self lmWatchForCable:NO];
    [owner setupStep:self present:[self lmOfflinePage] forward:forward];
}

- (void)enter:(BOOL)forward {
    // Without Wi-Fi there is no network to pick, only the fact to state.
    if (wifi) [self lmShowList:forward];
    else [self lmShowOffline:forward];
}

// The connection

- (void)lmStatus {
    if (statusTask) return;
    statusTask = [self lmRun:@"status" input:nil];
    if (!statusTask) [self lmStatusFinished];
}
- (void)check {
    requested = YES;
    [self lmStatus];
}
- (void)lmLookForCable:(NSTimer *)timer {
    if (![self lmShows:LMConnectPageList]) { [self lmWatchForCable:NO]; return; }
    if (!joinTask) [self lmStatus];
}
- (void)lmStatusFinished {
    [statusTask release]; statusTask = nil;
    BOOL retried = retrying;
    requested = retrying = NO;
    if ([owner respondsToSelector:@selector(connectStepDidCheck:)]) [owner connectStepDidCheck:self];
    if (!retried) { [self lmShowConnection]; return; }
    [flow setBusy:NO];
    if (![self lmShows:LMConnectPageOffline]) return;
    if (online) [self lmFinish:LMSetupStepForward];
    else if (wifi) [self lmShowList:YES];
    else [note setStatus:[self lmWord:@"offlineStill"] attention:YES];
}

// Networks

- (NSString *)lmDescribe:(NSDictionary *)found {
    NSInteger bars = [[found objectForKey:@"bars"] integerValue];
    NSString *signal = [self lmWord:bars >= 4 ? @"strong" : bars >= 2 ? @"good" : @"weak"];
    NSString *mode = [found objectForKey:@"mode"];
    if ([mode isEqual:@"editor"]) return [self lmWord:@"unsupported"];
    NSString *access = [self lmWord:[mode isEqual:@"connected"] ? @"connected"
        : [mode isEqual:@"open"] ? @"open" : @"secured"];
    return [NSString stringWithFormat:[self lmWord:@"detail"], signal, access];
}
- (void)lmScanFinished {
    [scanTask release]; scanTask = nil;
    if (![self lmShows:LMConnectPageList] || joinTask) return;
    [listBody setWaiting:nil];
    if (![networks count]) {
        // Nothing in reach. A cable plugged in meanwhile settles it all the same.
        if (online) [self lmFinish:LMSetupStepForward];
        else [self lmShowOffline:YES];
        return;
    }
    NSMutableArray *options = [NSMutableArray array];
    NSString *chosen = [[listBody picker] selectedKey], *kept = nil;
    for (NSDictionary *found in networks) {
        NSString *name = [found objectForKey:@"ssid"];
        LMOption *option = [LMOption optionWithKey:name title:name detail:[self lmDescribe:found]];
        option->icon = LMIconWifi;
        option->disabled = [[found objectForKey:@"mode"] isEqual:@"editor"];
        [options addObject:option];
        if ([name isEqual:chosen] && !option->disabled) kept = name;
    }
    // The list was not there to take the focus when the page arrived. Its first
    // networks bring the keyboard to it, wherever the wait left it.
    BOOL arrived = ![[[[listBody picker] list] options] count];
    [listBody setOptions:options selected:kept];
    NSWindow *window = [flow window];
    [window recalculateKeyViewLoop];
    NSResponder *focus = [window firstResponder];
    if (arrived || focus == window || focus == [flow buttonFor:LMSetupActionPrimary])
        [window makeFirstResponder:[[listBody picker] list]];
    // What the chosen network is may have changed with the list.
    [self lmShowConnection];
}
- (void)lmNetworkChanged:(LMOptionPicker *)picker {
    [listBody setCaption:nil attention:NO];
    [self lmShowConnection];
}

// Joining

- (void)lmJoin:(NSString *)password {
    if (joinTask) return;
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObject:network forKey:@"ssid"];
    if (password) [request setObject:password forKey:@"password"];
    [failure release]; failure = nil;
    joinTask = [self lmRun:@"join" input:[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL]];
    if (!joinTask) { [self lmJoinFinished:NO]; return; }
    [flow setBusy:YES];
    NSString *reason = [NSString stringWithFormat:[self lmWord:@"connecting"], network];
    if (password) [formPane setWaiting:reason];
    else [listBody setCaption:reason attention:NO];
}
- (void)lmJoinFinished:(BOOL)joined {
    NSString *used = [[[form stringForKey:@"wifi"] retain] autorelease];
    BOOL typed = [self lmShows:LMConnectPagePassword];
    [joinTask release]; joinTask = nil;
    [flow setBusy:NO];
    [formPane setWaiting:nil];
    if (joined) {
        online = YES;
        [self lmFinish:LMSetupStepForward];
    } else if (typed && [failure isEqual:@"password"]) {
        // The form explains, and gives the field back for another try.
        [rejected autorelease];
        rejected = [used copy];
        [form submit:nil];
    } else {
        if (typed) [self lmShowList:NO];
        // Refused by the system's rules, where the app has words for that. No other network would do better.
        NSString *reason = [failure isEqual:@"refused"] ? [self lmWord:@"refused"] : @"";
        if (![reason length]) reason = [NSString stringWithFormat:[self lmWord:@"failed"], network];
        [listBody setCaption:reason attention:YES];
    }
}
- (void)lmConnect {
    NSDictionary *found = [self lmNetworkNamed:[[listBody picker] selectedKey]];
    // Already connected, by a cable or a network joined earlier, and no other one asked for.
    if (!found && online) { [self lmFinish:LMSetupStepForward]; return; }
    if (!found) { [listBody setCaption:[self lmWord:@"choose"] attention:YES]; return; }
    [network autorelease];
    network = [[found objectForKey:@"ssid"] copy];
    [rejected release]; rejected = nil;
    NSString *mode = [found objectForKey:@"mode"];
    if ([mode isEqual:@"connected"]) { online = YES; [self lmFinish:LMSetupStepForward]; }
    else if ([mode isEqual:@"open"]) [self lmJoin:nil];
    else {
        [self lmWatchForCable:NO];
        [owner setupStep:self present:[self lmPasswordPage] forward:YES];
    }
}

- (void)perform:(LMSetupAction)action {
    BOOL primary = action == LMSetupActionPrimary, leading = action == LMSetupActionLeading;
    if ([self lmShows:LMConnectPageList]) {
        if (leading) [self lmFinish:LMSetupStepBack];
        else if (primary) [self lmConnect];
        else [self lmFinish:LMSetupStepForward];
    } else if ([self lmShows:LMConnectPagePassword]) {
        if (primary) [form submit:nil];
        else [self lmShowList:NO];
    } else if ([self lmShows:LMConnectPageOffline]) {
        if (primary) [self lmFinish:LMSetupStepForward];
        else if (leading) [self lmFinish:LMSetupStepBack];
        else {
            retrying = YES;
            [flow setBusy:YES];
            [note setWaiting:[self lmWord:@"offlineChecking"]];
            [self lmStatus];
        }
    }
}

// The password form

- (BOOL)form:(LMForm *)sender acceptsValue:(NSString *)value forKey:(NSString *)key {
    return [value length] >= LMConnectPasswordMinimum && [value length] <= LMConnectPasswordMaximum
        && ![value isEqual:rejected]
        && [value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound;
}
// A password too short for the network was never tried, so it alone hears
// about the length. Every network that asks for one here takes the same kind:
// the helper's "password". The others are open, or disabled in the list.
- (NSString *)form:(LMForm *)sender remedyForKey:(NSString *)key value:(NSString *)value {
    return [value length] < LMConnectPasswordMinimum ? [self lmWord:@"passwordShort"] : nil;
}
- (void)submitForm:(LMForm *)sender {
    [self lmJoin:[sender stringForKey:@"wifi"]];
}

// The helper's reports

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    NSString *event = [report objectForKey:@"event"];
    if (![event isKindOfClass:[NSString class]]) return;
    if (task == statusTask) {
        if (![event isEqual:@"status"]) return;
        BOOL was = online;
        online = [[report objectForKey:@"online"] boolValue];
        wifi = [[report objectForKey:@"wifi"] boolValue];
        cable = [[report objectForKey:@"kind"] isEqual:@"ethernet"];
        // The list page asks every few seconds. Only a change is worth keeping.
        if (requested || retrying || was != online || !heard) [self lmTell:report];
        heard = YES;
    } else if (task == scanTask) {
        if (![event isEqual:@"networks"]) return;
        // Only what can be listed is kept: a network with a name.
        NSMutableArray *found = [NSMutableArray array];
        id reported = [report objectForKey:@"networks"];
        for (id entry in [reported isKindOfClass:[NSArray class]] ? reported : nil) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            NSString *name = [entry objectForKey:@"ssid"];
            if ([name isKindOfClass:[NSString class]] && [name length]) [found addObject:entry];
        }
        [networks autorelease];
        networks = [found retain];
    } else if (task == joinTask) {
        if ([event isEqual:@"failed"]) {
            NSString *code = [report objectForKey:@"code"];
            [failure autorelease];
            failure = [([code isKindOfClass:[NSString class]] ? code : @"failed") copy];
        } else if ([event isEqual:@"joined"]) {
            online = YES;
        }
        [self lmTell:report];
    }
}
- (void)task:(LMHelper *)task finished:(int)status {
    if (task == statusTask) [self lmStatusFinished];
    else if (task == scanTask) [self lmScanFinished];
    else if (task == joinTask) [self lmJoinFinished:status == 0 && online];
}
@end
