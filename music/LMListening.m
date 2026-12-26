// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMListening.h"
#import "../kit/LumenFormats.h"
#include <math.h>

// A damaged timeline or note must not prevent recovery of unrelated books.
static BOOL validPoint(NSDictionary *point) {
    if (![point isKindOfClass:[NSDictionary class]]) return NO;
    NSNumber *time=[point objectForKey:@"start"];
    return [[point objectForKey:@"id"] isKindOfClass:[NSString class]] &&
        [[point objectForKey:@"title"] isKindOfClass:[NSString class]] &&
        [time isKindOfClass:[NSNumber class]] && isfinite([time doubleValue]) && [time doubleValue]>=0;
}
static BOOL validBook(NSDictionary *record) {
    NSArray *rows=[record objectForKey:@"chapters"], *parts=[record objectForKey:@"parts"];
    if (![rows isKindOfClass:[NSArray class]] || ![rows count] ||
        ![parts isKindOfClass:[NSArray class]] || ![parts count] ||
        ![[record objectForKey:@"narrator"] isKindOfClass:[NSString class]]) return NO;
    double end=0;
    for (NSDictionary *row in rows) {
        if (!validPoint(row) || fabs([[row objectForKey:@"start"] doubleValue]-end)>.0001) return NO;
        NSNumber *next=[row objectForKey:@"end"];
        if (![next isKindOfClass:[NSNumber class]] || !isfinite([next doubleValue]) || [next doubleValue]<=end) return NO;
        end=[next doubleValue];
    }
    NSNumber *length=[record objectForKey:@"duration"];
    return [length isKindOfClass:[NSNumber class]] && fabs(end-[length doubleValue])<.0001;
}

@implementation LMListening
- (id)initWithDirectory:(NSString *)dir {
    if (!(self=[super init])) return nil;
    directory=[dir copy];
    catalog=[NSMutableDictionary new]; positions=[NSMutableDictionary new];
    subscriptions=[NSMutableArray new]; favorites=[NSMutableArray new];
    following=[NSMutableArray new]; automatic=[NSMutableArray new]; recent=[NSMutableArray new];
    books=[NSMutableArray new]; marks=[NSMutableDictionary new];
    bookmarkHistories=[NSMutableDictionary new];
    speed=bookSpeed=1;
    return self;
}
- (void)dealloc {
    [bookmarkHistories release]; [books release]; [marks release]; [directory release]; [catalog release]; [positions release]; [subscriptions release];
    [favorites release]; [recent release]; [shows release]; [stations release]; [show release];
    [following release]; [automatic release]; [super dealloc];
}
- (NSArray *)accept:(NSArray *)records {
    NSMutableArray *ids=[NSMutableArray array];
    for (NSDictionary *record in records) {
        if (![record isKindOfClass:[NSDictionary class]]) continue;
        if ([[record objectForKey:@"kind"] isEqual:@"book"] && !validBook(record)) continue;
        LMTrack *t=[LMTrack source:record directory:directory];
        if (!t) continue;
        if ([t isBook] && ![books containsObject:[t path]]) [books addObject:[t path]];
        [catalog setObject:t forKey:[t path]];
        [ids addObject:[t path]];
    }
    return ids;
}
- (void)restore:(NSDictionary *)state {
    if (![state isKindOfClass:[NSDictionary class]]) return;
    if ([[state objectForKey:@"catalog"] isKindOfClass:[NSArray class]]) [self accept:[state objectForKey:@"catalog"]];
    NSArray *shelf=[state objectForKey:@"books"];
    if ([shelf isKindOfClass:[NSArray class]]) {
        [books removeAllObjects];
        for (NSString *key in shelf)
            if ([key isKindOfClass:[NSString class]] && [[catalog objectForKey:key] isBook] && ![books containsObject:key])
                [books addObject:key];
    }
    for (NSString *key in [NSArray arrayWithObjects:@"subscriptions",@"favorites",@"recent",@"automatic",@"following",nil]) {
        NSArray *values=[state objectForKey:key];
        if (![values isKindOfClass:[NSArray class]]) continue;
        for (id value in values) if ([value isKindOfClass:[NSString class]]) [[self valueForKey:key] addObject:value];
    }
    id savedMarks=[state objectForKey:@"bookmarks"];
    if ([savedMarks isKindOfClass:[NSDictionary class]]) for (NSString *key in savedMarks) {
        NSArray *saved=[savedMarks objectForKey:key];
        if (![saved isKindOfClass:[NSArray class]]) continue;
        NSMutableArray *points=[NSMutableArray array];
        for (NSDictionary *point in saved) if (validPoint(point)) [points addObject:point];
        [marks setObject:[NSArray arrayWithArray:points] forKey:key];
    }
    NSNumber *bookRate=[state objectForKey:@"bookSpeed"];
    if ([bookRate isKindOfClass:[NSNumber class]] && [bookRate doubleValue]>=.5 && [bookRate doubleValue]<=3) bookSpeed=[bookRate doubleValue];
    id progress=[state objectForKey:@"positions"];
    if ([progress isKindOfClass:[NSDictionary class]]) for (NSString *key in progress) {
        NSNumber *time=[progress objectForKey:key];
        if ([time isKindOfClass:[NSNumber class]] && isfinite([time doubleValue])) [positions setObject:time forKey:key];
    }
    double rate=[state objectForKey:@"speed"]?[[state objectForKey:@"speed"] doubleValue]:1;
    if (rate>=.5 && rate<=3) speed=rate;
    removeFinished=[[state objectForKey:@"cleanup"] boolValue];
}
- (NSDictionary *)snapshotIncluding:(NSArray *)queue {
    NSMutableSet *keep=[NSMutableSet setWithArray:subscriptions];
    [keep addObjectsFromArray:favorites]; [keep addObjectsFromArray:recent];
    [keep addObjectsFromArray:[queue valueForKey:@"path"]];
    NSMutableArray *saved=[NSMutableArray array];
    for (NSString *key in books) [saved addObject:[[catalog objectForKey:key] source]];
    for (LMTrack *t in [catalog allValues]) {
        if ([t isBook] && [books containsObject:[t path]]) continue;
        if ([keep containsObject:[t path]] || [t downloaded] ||
            ([t isEpisode] && [subscriptions containsObject:[[t source] objectForKey:@"show"]]))
            [saved addObject:[t source]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:saved,@"catalog",[NSArray arrayWithArray:following],@"following",[NSArray arrayWithArray:books],@"books",
        [NSArray arrayWithArray:subscriptions],@"subscriptions",[NSArray arrayWithArray:favorites],@"favorites",
        [NSArray arrayWithArray:recent],@"recent",[NSDictionary dictionaryWithDictionary:positions],@"positions",
        [NSArray arrayWithArray:automatic],@"automatic",[NSNumber numberWithDouble:speed],@"speed",
        [NSDictionary dictionaryWithDictionary:marks],@"bookmarks",[NSNumber numberWithDouble:bookSpeed],@"bookSpeed",
        [NSNumber numberWithBool:removeFinished],@"cleanup",nil];
}
- (NSUndoManager *)historyForBook:(NSString *)key {
    if (!key) return nil;
    NSUndoManager *manager=[bookmarkHistories objectForKey:key];
    if (!manager) {
        manager=[[[NSUndoManager alloc] init] autorelease];
        [manager setLevelsOfUndo:50]; [manager setGroupsByEvent:NO];
        [bookmarkHistories setObject:manager forKey:key];
    }
    return manager;
}
- (void)setBookmarks:(NSArray *)points forBook:(NSString *)key {
    // Each revision is immutable for both undo and background checkpointing.
    NSArray *prior=[marks objectForKey:key]?:[NSArray array];
    NSUndoManager *manager=[self historyForBook:key];
    BOOL grouping=![manager isUndoing] && ![manager isRedoing];
    if (grouping) [manager beginUndoGrouping];
    [[manager prepareWithInvocationTarget:self] setBookmarks:prior forBook:key];
    if (grouping) [manager endUndoGrouping];
    [marks setObject:[NSArray arrayWithArray:points] forKey:key];
}
- (NSArray *)episodes:(NSString *)identifier {
    NSMutableArray *result=[NSMutableArray array];
    for (LMTrack *t in [catalog allValues]) {
        NSString *parent=[[t source] objectForKey:@"show"];
        if ([t isEpisode] && (identifier?[parent isEqual:identifier]:[subscriptions containsObject:parent]))
            [result addObject:t];
    }
    [result sortUsingDescriptors:[NSArray arrayWithObject:[NSSortDescriptor
        sortDescriptorWithKey:@"source.date" ascending:NO]]];
    return result;
}
- (NSArray *)ordered:(NSArray *)preferred results:(NSArray *)results {
    NSMutableArray *list=[NSMutableArray array];
    for (NSString *key in preferred) if ([catalog objectForKey:key]) [list addObject:[catalog objectForKey:key]];
    for (NSString *key in results)
        if (![preferred containsObject:key] && [catalog objectForKey:key]) [list addObject:[catalog objectForKey:key]];
    return list;
}
- (void)played:(LMTrack *)track {
    if (!track) return;
    [recent removeObject:[track path]];
    [recent insertObject:[track path] atIndex:0];
    if ([recent count]>24) [recent removeLastObject];
}
- (NSArray *)home:(LMLibraryStore *)library {
    NSMutableOrderedSet *rows=[NSMutableOrderedSet orderedSet];
    for (NSString *key in recent) {
        LMTrack *track=[catalog objectForKey:key]?:[library trackForPath:key];
        if (track) [rows addObject:track];
        if ([rows count]>=3) break;
    }
    NSArray *radio=[self ordered:favorites results:nil], *episodes=[self episodes:nil];
    NSMutableSet *albums=[NSMutableSet set];
    NSMutableArray *music=[NSMutableArray array];
    for (LMTrack *track in [library allTracks]) {
        if ([albums containsObject:[track album]]) continue;
        [albums addObject:[track album]]; [music addObject:track];
        if ([music count]>=6) break;
    }
    for (NSUInteger i=0;i<6;i++) {
        if (i<[books count]) [rows addObject:[catalog objectForKey:[books objectAtIndex:i]]];
        if (i<[episodes count]) [rows addObject:[episodes objectAtIndex:i]];
        if (i<[radio count]) [rows addObject:[radio objectAtIndex:i]];
        if (i<[music count]) [rows addObject:[music objectAtIndex:i]];
    }
    return [rows array];
}
- (NSString *)detail:(LMTrack *)t {
    if ([t isProgram]) {
        BOOL live=[t isLiveProgram];
        NSString *field=live?@"end":@"start";
        NSDate *date=[NSDate dateWithTimeIntervalSince1970:[[[t source] objectForKey:field] doubleValue]];
        NSString *time=LMFormatTime(date,nil,NO);
        return live?[@"Live until " stringByAppendingString:time]:
            [NSString stringWithFormat:@"%@ · %@",LMFormatDate(date,nil,LMDateWeekday),time];
    }
    if ([t isNavigation]) return [[t source] objectForKey:@"detail"]?:([[[t source] objectForKey:@"kind"] isEqual:@"shelf"]?@"Browse":@"Chapters");
    if ([[[t source] objectForKey:@"kind"] isEqual:@"song"]) return [t formattedDuration];
    if ([t isShow]) return [subscriptions containsObject:[t path]]?@"Subscribed":@"Podcast";
    if ([t isStation]) return [favorites containsObject:[t path]]?@"Favorite radio":@"Radio";
    NSNumber *value=[positions objectForKey:[t path]];
    if ([t isBook]) {
        double time=value?[value doubleValue]:0;
        if (time<0 || time>=[t duration]) return @"Finished";
        return [NSString stringWithFormat:@"%@ left at %g×",LMFormatDuration(([t duration]-time)/bookSpeed),bookSpeed];
    }
    if (![t isEpisode]) return [recent containsObject:[t path]]?@"Recently played":@"Music";
    NSString *progress=value && [value doubleValue]<0?@"Played":value && [value doubleValue]>0?
        [@"Resume " stringByAppendingString:LMFormatDuration([value doubleValue])]:
        [t duration]>0?[t formattedDuration]:@"Episode";
    return [t downloaded]?[progress stringByAppendingString:@" · Offline"]:progress;
}
@end
