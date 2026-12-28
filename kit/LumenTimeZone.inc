// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTimeZone.h"
#import "LumenSetupStep.inc"
#import "LumenPlaceOptions.inc"

NSString *const LMTimeZonePageGuess = @"place.guess";
NSString *const LMTimeZonePageSearch = @"place";

// One slow or failed lookup is tried once more and then given up.
enum { LMTimeZoneLookups = 2 };

@implementation LMTimeZoneStep
+ (NSArray *)roles {
    return [NSArray arrayWithObjects:
        @"title", @"message", @"list", @"search", @"empty", @"hint", @"choose",
        @"sameAs", @"town", @"where", @"time", @"zoneOnly",
        @"guessTitle", @"guessMessage", @"zoneTitle", @"zoneMessage", @"change",
        @"continue", @"back", nil];
}
- (id)initWithFlow:(LMSetupFlow *)view owner:(id<LMSetupStepOwner>)delegate {
    if ((self = [super init])) {
        flow = view;
        owner = delegate;
        clockMark = [@"/run/systemd/timesync/synchronized" copy];
    }
    return self;
}
- (void)lmForgetPages {
    // The list asks its rows for every search, so they go together.
    [[searchBody picker] setSource:nil options:NULL hint:nil];
    [searchBody release]; searchBody = nil;
    [rows release]; rows = nil;
    [clockBody release]; clockBody = nil;
}
- (void)dealloc {
    [self stop];
    [self lmForgetPages];
    [words release]; [places release]; [locale release]; [country release]; [estimate release];
    [zone release]; [clockMark release];
    [super dealloc];
}
- (NSString *)lmWord:(NSString *)role { return LMSetupWord(words, role); }
- (void)setPlaces:(LMPlaces *)table locale:(NSString *)identifier words:(NSDictionary *)text {
    [table retain]; [places release]; places = table;
    [locale autorelease]; locale = [identifier copy];
    [words autorelease]; words = [text copy];
    // Pages made so far speak the old language. Their answers were defaults.
    [self lmForgetPages];
    chosen = searching = NO;
}
// The country whose time zones are offered before anything is typed: the one
// the connection points to, or else the one the app named.
- (NSString *)lmCountry {
    return (estimate ? [places countryOfZone:estimate] : nil) ?: country;
}
- (void)setCountry:(NSString *)code {
    [country autorelease];
    country = [code copy];
    [rows setNear:[self lmCountry]];
}
- (void)setClockMark:(NSString *)path {
    [clockMark autorelease];
    clockMark = [path copy];
}
- (NSString *)estimate { return estimate; }
- (NSString *)zone { return zone; }
- (BOOL)offerEstimate:(NSString *)name {
    // Only a zone this system knows, and can name, is an estimate.
    if (![name isKindOfClass:[NSString class]] || !LMZoneName(name, locale)) return NO;
    [estimate autorelease];
    estimate = [name copy];
    [rows setNear:[self lmCountry]];
    return YES;
}
- (BOOL)lookUp:(NSArray *)command {
    if (lookup || estimate || tries >= LMTimeZoneLookups) return NO;
    tries++;
    lookup = [[LMHelper alloc] initWithName:@"zone" delegate:self];
    if ([lookup launch:command input:nil]) return YES;
    [lookup release]; lookup = nil;
    return NO;
}
- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    NSString *name = [report objectForKey:@"zone"];
    if (![[report objectForKey:@"event"] isEqual:@"zone"] || ![name isKindOfClass:[NSString class]]) return;
    [self offerEstimate:name];
    if ([owner respondsToSelector:@selector(setupStep:heard:)]) [owner setupStep:self heard:report];
}
- (void)task:(LMHelper *)task finished:(int)status {
    if (task != lookup) return;
    [lookup release]; lookup = nil;
}

- (BOOL)lmShows:(NSString *)identifier {
    LMSetupPage *page = [flow page];
    return page && [page->identifier isEqual:identifier];
}
- (BOOL)owns:(LMSetupPage *)page {
    return page && ([page->identifier isEqual:LMTimeZonePageGuess] || [page->identifier isEqual:LMTimeZonePageSearch]);
}
// Only a clock the network has set is worth showing as a check.
- (BOOL)lmClockIsSet {
    return [clockMark length] && [[NSFileManager defaultManager] fileExistsAtPath:clockMark];
}
- (void)lmDescribe {
    // The zone a town keeps, in full, and the time there when it can be trusted.
    // Without a time, a zone's own row has already said all of it.
    LMOption *option = [[searchBody picker] selectedOption];
    NSString *clock = option && [self lmClockIsSet] ? LMZoneClock(LMPlaceZone(option->key), nil, locale) : nil;
    [searchBody setCaption:clock ? [NSString stringWithFormat:[self lmWord:@"time"], option->terms, clock]
        : option && ![option->terms isEqual:option->title]
            ? [NSString stringWithFormat:[self lmWord:@"zoneOnly"], option->terms] : nil attention:NO];
}
- (void)lmShowEstimate {
    [clockBody setTime:[self lmClockIsSet] ? LMZoneClock(estimate, nil, locale) : nil
                  zone:LMZoneName(estimate, locale)];
}
// The pages follow the clock while they are shown.
- (void)lmKeepTime:(BOOL)wanted {
    if (wanted == (clockTimer != nil)) return;
    [clockTimer invalidate];
    clockTimer = wanted ? [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(lmTick:)
                                                         userInfo:nil repeats:YES] : nil;
}
- (void)lmTick:(NSTimer *)timer {
    if ([self lmShows:LMTimeZonePageGuess]) [self lmShowEstimate];
    else if (![self lmShows:LMTimeZonePageSearch]) [self lmKeepTime:NO];
    else if ([[searchBody picker] selectedKey]) [self lmDescribe];
}
- (void)lmPlaceChanged:(LMOptionPicker *)picker {
    chosen = YES;
    [self lmDescribe];
}
- (void)stop {
    [self lmKeepTime:NO];
    [lookup abandon:YES];
    [lookup release]; lookup = nil;
}

// An estimate to confirm. With the right time on show the question is one
// anyone can answer. Without it, the zone's name has to do.
- (LMSetupPage *)lmGuessPage {
    if (!clockBody) clockBody = [[LMSetupClock alloc] initWithFrame:NSZeroRect];
    BOOL timed = [self lmClockIsSet];
    [self lmShowEstimate];
    LMSetupPage *page = LMSetupStepPage(LMTimeZonePageGuess, [self lmWord:timed ? @"guessTitle" : @"zoneTitle"],
        [self lmWord:timed ? @"guessMessage" : @"zoneMessage"]);
    page->shape = 6;
    page->icon = LMIconClock;
    page->body = [clockBody retain];
    page->primary = [[self lmWord:@"continue"] copy];
    page->leading = [[self lmWord:@"back"] copy];
    page->secondary = [[self lmWord:@"change"] copy];
    return page;
}
- (LMSetupPage *)lmSearchPage {
    if (!searchBody) {
        searchBody = [[LMSetupChooser alloc] initWithName:[self lmWord:@"list"] searchable:YES compact:YES];
        LMOptionPicker *list = [searchBody picker];
        [list setPlaceholder:[self lmWord:@"search"] empty:[self lmWord:@"empty"]];
        [list setTarget:self changed:@selector(lmPlaceChanged:)];
        rows = [[LMPlaceOptions alloc] initWithPlaces:places near:[self lmCountry]];
        [rows setSameAs:[self lmWord:@"sameAs"] town:[self lmWord:@"town"] where:[self lmWord:@"where"]];
        [rows supply:list hint:[self lmWord:@"hint"]];
    }
    LMOptionPicker *picker = [searchBody picker];
    // Until someone chooses, a country that keeps one time has one answer.
    // An estimate someone turned down is not offered again as the answer.
    if (!chosen) {
        NSArray *zones = estimate ? nil : [places zonesInCountry:[self lmCountry]];
        LMPlaceChoice *only = [zones count] == 1 ? [places choiceForZone:[zones objectAtIndex:0]] : nil;
        if (only) [picker choose:[rows optionForChoice:only]];
        else [picker setOptions:nil selected:nil];
    } else {
        [picker reload];
    }
    [self lmDescribe];
    LMSetupPage *page = LMSetupStepPage(LMTimeZonePageSearch, [self lmWord:@"title"], [self lmWord:@"message"]);
    page->shape = 6;
    page->icon = LMIconClock;
    page->body = [searchBody retain];
    page->focus = [[picker searchField] retain];
    page->primary = [[self lmWord:@"continue"] copy];
    page->leading = [[self lmWord:@"back"] copy];
    return page;
}

- (void)enter:(BOOL)forward {
    // An estimate is confirmed, not searched for, until someone says it is wrong.
    BOOL confirm = estimate && !searching && !chosen;
    [owner setupStep:self present:confirm ? [self lmGuessPage] : [self lmSearchPage] forward:forward];
    [self lmKeepTime:[self owns:[flow page]]];
}
- (void)lmFinish:(LMSetupStepOutcome)outcome with:(NSString *)answer {
    if (answer) { [zone autorelease]; zone = [answer copy]; }
    [self lmKeepTime:NO];
    [owner setupStep:self finished:outcome];
}
- (void)perform:(LMSetupAction)action {
    BOOL primary = action == LMSetupActionPrimary, leading = action == LMSetupActionLeading;
    if ([self lmShows:LMTimeZonePageGuess]) {
        if (primary) [self lmFinish:LMSetupStepForward with:estimate];
        else if (leading) [self lmFinish:LMSetupStepBack with:nil];
        else {
            searching = YES;
            [self enter:YES];
        }
    } else if ([self lmShows:LMTimeZonePageSearch]) {
        if (leading && estimate && searching) {
            // Back to the estimate, which is the answer again unless it is turned down again.
            searching = chosen = NO;
            [self enter:NO];
        } else if (leading) {
            [self lmFinish:LMSetupStepBack with:nil];
        } else if (primary) {
            NSString *place = LMPlaceZone([[searchBody picker] selectedKey]);
            if (place) [self lmFinish:LMSetupStepForward with:place];
            else [searchBody setCaption:[self lmWord:@"choose"] attention:YES];
        }
    }
}
@end
