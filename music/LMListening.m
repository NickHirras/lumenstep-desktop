// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMListening.h"

@implementation LMListening
- (id)initWithDirectory:(NSString *)dir {
    if (!(self=[super init])) return nil;
    directory=[dir copy];
    catalog=[NSMutableDictionary new]; positions=[NSMutableDictionary new];
    subscriptions=[NSMutableArray new]; favorites=[NSMutableArray new];
    automatic=[NSMutableArray new]; recent=[NSMutableArray new];
    speed=1;
    return self;
}
- (void)dealloc {
    [directory release]; [catalog release]; [positions release]; [subscriptions release];
    [favorites release]; [recent release]; [shows release]; [stations release]; [show release];
    [automatic release]; [super dealloc];
}
- (NSArray *)accept:(NSArray *)records {
    NSMutableArray *ids=[NSMutableArray array];
    for (NSDictionary *record in records) {
        LMTrack *t=[LMTrack source:record directory:directory];
        if (!t) continue;
        [catalog setObject:t forKey:[t path]];
        [ids addObject:[t path]];
    }
    return ids;
}
- (void)restore:(NSDictionary *)state {
    if (![state isKindOfClass:[NSDictionary class]]) return;
    if ([[state objectForKey:@"catalog"] isKindOfClass:[NSArray class]]) [self accept:[state objectForKey:@"catalog"]];
    for (NSString *key in [NSArray arrayWithObjects:@"subscriptions",@"favorites",@"recent",@"automatic",nil]) {
        NSArray *values=[state objectForKey:key];
        if (![values isKindOfClass:[NSArray class]]) continue;
        for (id value in values) if ([value isKindOfClass:[NSString class]]) [[self valueForKey:key] addObject:value];
    }
    id progress=[state objectForKey:@"positions"];
    if ([progress isKindOfClass:[NSDictionary class]]) [positions addEntriesFromDictionary:progress];
    double rate=[state objectForKey:@"speed"]?[[state objectForKey:@"speed"] doubleValue]:1;
    if (rate>=.5 && rate<=3) speed=rate;
    removeFinished=[[state objectForKey:@"cleanup"] boolValue];
}
- (NSDictionary *)snapshotIncluding:(NSArray *)queue {
    NSMutableSet *keep=[NSMutableSet setWithArray:subscriptions];
    [keep addObjectsFromArray:favorites]; [keep addObjectsFromArray:recent];
    [keep addObjectsFromArray:[queue valueForKey:@"path"]];
    NSMutableArray *saved=[NSMutableArray array];
    for (LMTrack *t in [catalog allValues]) {
        if ([keep containsObject:[t path]] || [t downloaded] ||
            ([t isEpisode] && [subscriptions containsObject:[[t source] objectForKey:@"show"]]))
            [saved addObject:[t source]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:saved,@"catalog",
        [NSArray arrayWithArray:subscriptions],@"subscriptions",[NSArray arrayWithArray:favorites],@"favorites",
        [NSArray arrayWithArray:recent],@"recent",[NSDictionary dictionaryWithDictionary:positions],@"positions",
        [NSArray arrayWithArray:automatic],@"automatic",[NSNumber numberWithDouble:speed],@"speed",
        [NSNumber numberWithBool:removeFinished],@"cleanup",nil];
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
        if (i<[episodes count]) [rows addObject:[episodes objectAtIndex:i]];
        if (i<[radio count]) [rows addObject:[radio objectAtIndex:i]];
        if (i<[music count]) [rows addObject:[music objectAtIndex:i]];
    }
    return [rows array];
}
- (NSString *)detail:(LMTrack *)t {
    if ([t isShow]) return [subscriptions containsObject:[t path]]?@"Subscribed":@"Podcast";
    if ([t isStation]) return [favorites containsObject:[t path]]?@"Favorite radio":@"Radio";
    if (![t isEpisode]) return [recent containsObject:[t path]]?@"Recently played":@"Music";
    NSNumber *value=[positions objectForKey:[t path]];
    NSString *progress=value && [value doubleValue]<0?@"Played":value && [value doubleValue]>0?
        [@"Resume " stringByAppendingString:LMFormatDuration([value doubleValue])]:
        [t duration]>0?[t formattedDuration]:@"Episode";
    return [t downloaded]?[progress stringByAppendingString:@" · Offline"]:progress;
}
@end
