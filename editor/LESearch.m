// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"

// The worker reads a snapshot sharing immutable pieces with the document.
// Only the main thread ever touches controls, tabs or undo registration.
@interface LESearch : NSOperation {
@public
    LEEditor *owner;
    LEBuffer *snapshot;
    NSString *pattern, *substitution, *problem, *value, *label;
    NSRange selection, result, page;
    NSMutableData *matches;
    NSUInteger options, revision, generation;
    BOOL all, advance, previous, countOnly, initial;
}
@end

@interface LEEditor (Matches)
- (void)checkMatchPage;
@end

static BOOL LEIsTransientSearchNotice(NSString *s) {
    if (!s) return NO;
    if ([s isEqual:@"No results"] || [s isEqual:@"Enter text to find"]) return YES;
    return ![s hasPrefix:@"Replaced"] && [s rangeOfString:@" of "].location == NSNotFound;
}

@implementation LESearch
- (void)dealloc
{
    [owner release];
    [snapshot release];
    [pattern release];
    [substitution release];
    [problem release];
    [value release];
    [label release];
    [matches release];
    [super dealloc];
}

- (void)deliver
{
    if (!countOnly) owner->busy = NO;
    if (owner->closing || owner->comparison) return;
    BOOL latest = (generation == owner->searchGeneration);
    if (latest) [owner clearSearchActivity];
    [owner->find setNeedsDisplay:YES];
    if (!latest || owner->closingTabs || owner->quitting || revision != owner->revision ||
        options != owner->flags || ![pattern isEqual:[owner->query stringValue]]) return;
    // Highlights depend on the text and page, not on where the caret is now.
    if (matches && !problem && owner->showFind && !owner->jumping) {
        [owner->matches release];
        owner->matches = [matches retain];
        owner->matchBase = page.location;
        [owner->text setNeedsDisplay:YES];
        [owner checkMatchPage];
    }
    if (!NSEqualRanges(selection, owner->tab->selection) ||
        (substitution && ![substitution isEqual:[owner->replacement stringValue]])) return;

    if (countOnly && (!owner->showFind || owner->jumping)) return;
    if (countOnly && (!initial || owner->busy || problem || result.location == NSNotFound)) {
        if (!owner->busy) [owner message:problem ?: label];
        return;
    }
    if (problem || result.location == NSNotFound) {
        [owner message:problem ?: (label ?: @"No results")];
        return;
    }
    if (value) {
        if (all && ![owner preserveWorkingCopy:@"Before Replace All"]) return;
        [owner->tab edit:result with:value];
        [owner modified];
        [owner message:all ? @"Replaced all" : @"Replaced"];
    } else {
        owner->tab->selection = result;
        owner->pending = YES;
        [owner message:label];
    }
    [owner->zeroQuery release];
    owner->zeroQuery = result.length ? nil : [pattern copy];
    owner->zeroRevision = owner->revision;
    owner->zeroLocation = owner->tab->selection.location;
    owner->zeroFlags = options;
    [owner showSelection];
}

- (void)main
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *error = nil;
    @try {
        result = selection;
        if (substitution)
            value = [LEReplace(snapshot, &result, pattern, substitution, options, all, &error) retain];
        if (!countOnly && !value && !error && !all) {
            NSUInteger flags = options | (previous ? LEPrevious : 0) | (advance ? LEAdvance : 0);
            result = LEFind(snapshot, selection, pattern, flags, &error);
        } else if (!countOnly && !value) result = NSMakeRange(NSNotFound, 0);
        if (!error && !value) {
            matches = [NSMutableData new];
            label = [LEMatchLabel(snapshot, result, pattern, options, page, matches,
                                  initial ? &result : NULL, &error) copy];
        }
        problem = [error copy];
    } @catch (NSException *exception) {
        problem = [[exception reason] copy] ?: [@"Search failed" copy];
    }
    [self performSelectorOnMainThread:@selector(deliver) withObject:nil waitUntilDone:NO];
    [pool drain];
}
@end

@implementation LEEditor (Search)
- (void)cancelCounts
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(search:) object:@"Count"];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(search:) object:@"Initial"];
}

// Matches are kept for the loaded page only. Search again after it moves.
- (void)checkMatchPage
{
    if (!matches || matchBase == tab->base) return;
    [self cancelCounts];
    [self performSelector:@selector(search:) withObject:@"Count" afterDelay:0.05];
}

- (void)updateMatchCount:(id)sender
{
    if (matches) {
        [matches release];
        matches = nil;
        [text setNeedsDisplay:YES];
    }
    [self cancelCounts];
    if (!showFind || jumping) {
        [self clearSearchActivity];
        return;
    }
    searchGeneration++;
    NSString *q = [query stringValue];
    if (![q length]) {
        [self clearSearchActivity];
        [self message:nil];
        return;
    }
    if (LEIsTransientSearchNotice(notice)) [self message:nil];
    searchPending = YES;
    if (!showSearchProgress && window) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealSearchProgress) object:nil];
        [self performSelector:@selector(revealSearchProgress) withObject:nil
                   afterDelay:LMTimeActivityDelay / 1000.0];
    }
    // Recount after edits without moving the insertion point.
    [self performSelector:@selector(search:) withObject:sender == text ? @"Count" : @"Initial" afterDelay:0.18];
}

- (void)search:(NSString *)name
{
    BOOL initial = [name isEqual:@"Initial"];
    BOOL countOnly = initial || [name isEqual:@"Count"];
    if ((!countOnly && busy) || !tab) return;
    [self cancelCounts];
    if (![[query stringValue] length]) {
        [self clearSearchActivity];
        [self message:@"Enter text to find"];
        [window makeFirstResponder:query];
        return;
    }
    LESearch *job = [LESearch new];
    job->countOnly = countOnly;
    job->initial = initial;
    job->generation = ++searchGeneration;
    job->owner = [self retain];
    job->snapshot = [tab->doc->buffer mutableCopy];
    job->selection = tab->selection;
    job->page = NSMakeRange(tab->base, pageLength);
    job->pattern = [[query stringValue] copy];
    job->options = flags;
    job->revision = revision;
    job->all = [name isEqual:@"Replace All"];
    job->previous = [name isEqual:@"Previous"];
    job->advance = zeroRevision == revision && zeroFlags == flags &&
                   zeroLocation == tab->selection.location && [zeroQuery isEqual:job->pattern];
    if (job->all || [name isEqual:@"Replace"])
        job->substitution = [[replacement stringValue] copy];
    if (!countOnly) busy = YES;
    searchPending = YES;
    if (LEIsTransientSearchNotice(notice)) [self message:nil];
    if (!showSearchProgress && window) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealSearchProgress) object:nil];
        [self performSelector:@selector(revealSearchProgress) withObject:nil
                   afterDelay:LMTimeActivityDelay / 1000.0];
    }
    [queue addOperation:job];
    [job release];
}
@end
