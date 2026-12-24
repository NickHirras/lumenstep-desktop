// SPDX-License-Identifier: GPL-2.0-or-later
// A newer installer: the check, the page that offers it and the update.
// Included once, by main.m, after the LumenKit implementations. LIUpdate
// holds the decisions. The helper, installer/app/update, does the work.

static NSString *const LIUpdateStep = @"update";

// Looking needs no privileges. Replacing the installer does. Tests point
// this at a stand-in.
static NSArray *LIUpdateCommand(NSString *action) {
    NSString *helper = @"/usr/lib/lumenstep/installer/update";
    NSArray *standard = [action isEqual:@"apply"]
        ? [NSArray arrayWithObjects:@"/usr/bin/sudo", @"-n", helper, nil] : [NSArray arrayWithObject:helper];
    return [LMHelper commandFromEnvironment:"LUMEN_INSTALLER_UPDATE" standard:standard action:action];
}

@class LIUpdater;
@protocol LIUpdaterOwner
// The check has its answer: an offer, or nothing.
- (void)updaterAnswered:(LIUpdater *)updater;
- (void)updater:(LIUpdater *)updater ended:(LIUpdateOutcome)outcome;
// Every report, for the details someone may save.
- (void)updater:(LIUpdater *)updater heard:(NSDictionary *)report;
@end

@interface LIUpdater : NSObject <LMHelperDelegate> {
    id<LIUpdaterOwner> owner;
    LIUpdate *update;
    LMHelper *checkTask, *applyTask;
    NSTimer *limit;
    LMSetupNote *note;
}
- (id)initWithOwner:(id<LIUpdaterOwner>)controller;
// Ask the archive, once per run. The answer arrives within LIUpdateCheckLimit
// or the question is dropped.
- (void)check;
- (BOOL)isChecking;
- (BOOL)offers;
- (BOOL)isUpdating;
- (LMSetupPage *)page;
// Not Now, and the app that reopened after an update: nothing more is offered.
- (void)settle;
- (void)start;
- (void)stop;
@end

@implementation LIUpdater
- (id)initWithOwner:(id<LIUpdaterOwner>)controller {
    if ((self = [super init])) {
        owner = controller;
        update = [LIUpdate new];
    }
    return self;
}
- (void)dealloc {
    [self stop];
    [applyTask abandon:NO];
    [applyTask release]; [update release]; [note release];
    [super dealloc];
}
- (BOOL)isChecking { return [update state] == LIUpdateChecking; }
- (BOOL)offers { return [update state] == LIUpdateOffered; }
- (BOOL)isUpdating { return [update state] == LIUpdateApplying; }
- (void)settle { [update settle]; }

- (void)answered {
    [limit invalidate];
    limit = nil;
    [checkTask release]; checkTask = nil;
    [update checkEnded];
    [owner updaterAnswered:self];
}

- (void)check {
    if (![update begin]) return;
    checkTask = [[LMHelper alloc] initWithName:@"update" delegate:self];
    if (![checkTask launch:LIUpdateCommand(@"check") input:nil]) { [self answered]; return; }
    // An archive that is slow to answer never holds up an installation.
    limit = [NSTimer scheduledTimerWithTimeInterval:LIUpdateCheckLimit target:self selector:@selector(giveUp:)
                                           userInfo:nil repeats:NO];
}

- (void)giveUp:(NSTimer *)timer {
    limit = nil;
    [checkTask abandon:YES];
    [self answered];
}

- (void)stop {
    [limit invalidate];
    limit = nil;
    [checkTask abandon:YES];
    [checkTask release]; checkTask = nil;
}

- (LMSetupPage *)page {
    LMSetupPage *page = [LMSetupPage pageWithIdentifier:LIUpdateStep title:LIText(@"update.title")
                                                message:LIText(@"update.message")];
    page->shape = 2;
    page->icon = LMIconRefresh;
    [note release];
    note = [[LMSetupNote alloc] initWithHeading:nil text:LIText(@"update.note")];
    page->body = [note retain];
    page->primary = [LIText(@"update.install") copy];
    page->secondary = [LIText(@"update.later") copy];
    page->leading = [LIText(@"action.back") copy];
    return page;
}

- (void)start {
    NSDictionary *request = [update request];
    if (!request) return;
    [note setWaiting:LIText(@"update.getting")];
    applyTask = [[LMHelper alloc] initWithName:@"update" delegate:self];
    if ([applyTask launch:LIUpdateCommand(@"apply")
                    input:[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL]]) return;
    // A helper that never ran changed nothing.
    [update applyReported:[NSDictionary dictionaryWithObjectsAndKeys:@"failed", @"event", @"intact", @"installer", nil]];
    [self task:applyTask finished:1];
}

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    [owner updater:self heard:report];
    if (task == checkTask) { [update checkReported:report]; return; }
    if (task != applyTask) return;
    [update applyReported:report];
    if ([[report objectForKey:@"event"] isEqual:@"progress"] && [[report objectForKey:@"stage"] isEqual:@"install"])
        [note setWaiting:LIText(@"update.working")];
}

- (void)task:(LMHelper *)task finished:(int)status {
    if (task == checkTask) { [self answered]; return; }
    if (task != applyTask) return;
    [applyTask autorelease]; applyTask = nil;
    [note setWaiting:nil];
    [owner updater:self ended:[update applyEnded:status]];
}
@end
