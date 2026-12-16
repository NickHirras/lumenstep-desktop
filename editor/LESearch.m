// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"

// The worker reads a snapshot sharing immutable pieces with the document.
// Only the main thread ever touches controls, tabs or undo registration.
@interface LESearch : NSOperation {
@public
    LEEditor *owner;
    LEBuffer *snapshot;
    NSString *pattern, *substitution, *problem, *value;
    NSRange selection, result;
    NSUInteger options, revision;
    BOOL all, advance, previous;
}
@end

@implementation LESearch
- (void)dealloc
{
    [owner release];
    [snapshot release];
    [pattern release];
    [substitution release];
    [problem release];
    [value release];
    [super dealloc];
}

- (void)deliver
{
    owner->busy = NO;
    [owner->find setNeedsDisplay:YES];
    if (owner->quitting || revision != owner->revision || options != owner->flags ||
        !NSEqualRanges(selection, owner->tab->selection) ||
        ![pattern isEqual:[owner->query stringValue]] ||
        (substitution && ![substitution isEqual:[owner->replacement stringValue]])) return;

    if (problem || result.location == NSNotFound) {
        [owner message:problem ?: @"No matches"];
        return;
    }
    if (value) {
        [owner->tab edit:result with:value];
        [owner modified];
        [owner message:all ? @"Replaced all" : @"Replaced"];
    } else {
        owner->tab->selection = result;
        owner->pending = YES;
        [owner message:result.length ? nil : @"Zero-length match"];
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
        if (!value && !error && !all) {
            NSUInteger flags = options | (previous ? LEPrevious : 0) | (advance ? LEAdvance : 0);
            result = LEFind(snapshot, selection, pattern, flags, &error);
        } else if (!value) result = NSMakeRange(NSNotFound, 0);
        problem = [error copy];
    } @catch (NSException *exception) {
        problem = [[exception reason] copy] ?: [@"Search failed" copy];
    }
    [self performSelectorOnMainThread:@selector(deliver) withObject:nil waitUntilDone:NO];
    [pool drain];
}
@end

@implementation LEEditor (Search)
- (void)search:(NSString *)name
{
    if (busy || !tab) return;
    if (![[query stringValue] length]) {
        [self message:@"Enter text to find"];
        [window makeFirstResponder:query];
        return;
    }
    LESearch *job = [LESearch new];
    job->owner = [self retain];
    job->snapshot = [tab->buffer mutableCopy];
    job->selection = tab->selection;
    job->pattern = [[query stringValue] copy];
    job->options = flags;
    job->revision = revision;
    job->all = [name isEqual:@"Replace All"];
    job->previous = [name isEqual:@"Previous"];
    job->advance = zeroRevision == revision && zeroFlags == flags &&
                   zeroLocation == tab->selection.location && [zeroQuery isEqual:job->pattern];
    if (job->all || [name isEqual:@"Replace"])
        job->substitution = [[replacement stringValue] copy];
    busy = YES;
    [self message:nil];
    [queue addOperation:job];
    [job release];
}
@end
