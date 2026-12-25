// SPDX-License-Identifier: GPL-2.0-or-later
#import "LWModel.h"

NSString *const LWWelcome = @"welcome", *const LWInternet = @"internet", *const LWPicture = @"picture",
    *const LWAccounts = @"accounts", *const LWAssistant = @"assistant", *const LWReport = @"report", *const LWWay = @"way", *const LWDone = @"done",
    *const LWPhoto = @"photo", *const LWTaken = @"taken";

@implementation LWLine
+ (LWLine *)line:(NSString *)key argument:(NSString *)argument count:(NSInteger)count {
    LWLine *line = [[self new] autorelease];
    line->key = [key copy];
    line->argument = [argument copy];
    line->count = count;
    return line;
}
- (void)dealloc { [key release]; [argument release]; [super dealloc]; }
- (NSString *)description {
    return argument ? [NSString stringWithFormat:@"%@(%@)", key, argument]
        : count ? [NSString stringWithFormat:@"%@(%ld)", key, (long)count] : key;
}
@end

@implementation LWModel
- (id)init {
    if ((self = [super init])) {
        steps = [NSArray new];
        accounts = [NSArray new];
    }
    return self;
}
- (void)dealloc {
    [name release]; [initial release]; [photo release]; [camera release]; [report release];
    [steps release]; [accounts release]; [accountsBefore release];
    [super dealloc];
}

static NSString *LWString(id value) {
    return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
}

- (BOOL)takeState:(NSDictionary *)answer {
    if (![[answer objectForKey:@"event"] isEqual:@"state"]) return NO;
    id pages = [answer objectForKey:@"pages"];
    if (![pages isKindOfClass:[NSArray class]]) return NO;
    [name autorelease]; name = [LWString([answer objectForKey:@"name"]) copy];
    [initial autorelease]; initial = [LWString([answer objectForKey:@"initial"]) copy];
    NSString *encoded = LWString([answer objectForKey:@"photo"]);
    [photo autorelease];
    photo = encoded ? [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
    hasPicture = [[answer objectForKey:@"picture"] isKindOfClass:[NSNumber class]]
        && [[answer objectForKey:@"picture"] boolValue] && [photo length];
    // The order is Welcome's, whatever order the helper names them in. Unknown steps are ignored.
    NSMutableArray *offered = [NSMutableArray array];
    // A network comes first, where there is one to join: the steps after it are better online.
    for (NSString *step in [NSArray arrayWithObjects:LWInternet, LWPicture, LWAccounts, LWAssistant, LWReport, nil])
        if ([pages containsObject:step]) [offered addObject:step];
    [steps autorelease];
    steps = [offered copy];
    // A camera matters only to the picture, so without that step there is none.
    [camera autorelease];
    camera = [offered containsObject:LWPicture] ? [LWString([answer objectForKey:@"camera"]) copy] : nil;
    return YES;
}

- (NSArray *)takeAccounts:(NSDictionary *)answer {
    id listed = [answer objectForKey:@"accounts"];
    if (![[answer objectForKey:@"event"] isEqual:@"accounts"] || ![listed isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *addresses = [NSMutableArray array];
    driveOff = NO;
    for (id entry in listed) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        if ([[entry objectForKey:@"drive"] isEqual:@"off"]) driveOff = YES;
        // An account without an address is still an account. Its service names it.
        NSString *shown = LWString([entry objectForKey:@"email"]) ?: LWString([entry objectForKey:@"provider"]);
        if (shown && ![addresses containsObject:shown]) [addresses addObject:shown];
    }
    NSMutableArray *fresh = [NSMutableArray array];
    for (NSString *address in addresses) if (![accounts containsObject:address]) [fresh addObject:address];
    if (!accountsBefore) {
        accountsBefore = [[NSSet alloc] initWithArray:addresses];
        [fresh removeAllObjects];
    }
    [accounts autorelease];
    accounts = [addresses copy];
    return fresh;
}

- (void)withdraw:(NSString *)step {
    NSMutableArray *left = [NSMutableArray arrayWithArray:steps];
    [left removeObject:step];
    [steps autorelease];
    steps = [left copy];
}

- (BOOL)offers:(NSString *)step { return [steps containsObject:step]; }

- (NSArray *)order {
    NSMutableArray *order = [NSMutableArray arrayWithObject:LWWelcome];
    [order addObjectsFromArray:steps];
    // With nothing to set up, the first page is also the last. Otherwise the
    // way around the desktop comes after the steps, whichever of them there are.
    if ([steps count]) [order addObjectsFromArray:[NSArray arrayWithObjects:LWWay, LWDone, nil]];
    return order;
}

- (NSString *)pageAfter:(NSString *)identifier {
    // Taking a photo leads to the photo, and using it leads back to the pictures.
    if ([identifier isEqual:LWPhoto]) return LWTaken;
    if ([identifier isEqual:LWTaken]) return LWPicture;
    NSArray *order = [self order];
    NSUInteger at = [order indexOfObject:identifier];
    return at == NSNotFound || at + 1 >= [order count] ? nil : [order objectAtIndex:at + 1];
}

- (NSString *)pageBefore:(NSString *)identifier {
    // Back from the camera or from the photo gives the photo up.
    if ([identifier isEqual:LWPhoto] || [identifier isEqual:LWTaken]) return LWPicture;
    NSArray *order = [self order];
    NSUInteger at = [order indexOfObject:identifier];
    return at == NSNotFound || at == 0 ? nil : [order objectAtIndex:at - 1];
}

- (NSArray *)accountsAdded {
    NSMutableArray *added = [NSMutableArray array];
    for (NSString *address in accounts) if (![accountsBefore containsObject:address]) [added addObject:address];
    return added;
}

- (NSArray *)did {
    NSMutableArray *lines = [NSMutableArray array];
    if ([self offers:LWInternet] && internetOn) [lines addObject:[LWLine line:@"done.did.internet" argument:nil count:0]];
    if (pictureSet) [lines addObject:[LWLine line:@"done.did.picture" argument:nil count:0]];
    NSArray *added = [self accountsAdded];
    if ([added count] == 1) [lines addObject:[LWLine line:@"done.did.account" argument:[added objectAtIndex:0] count:0]];
    else if ([added count]) [lines addObject:[LWLine line:@"done.did.accounts" argument:nil count:[added count]]];
    if (assistantOpened) [lines addObject:[LWLine line:@"done.did.assistant" argument:nil count:0]];
    if (reportSent) [lines addObject:[LWLine line:@"done.did.report" argument:nil count:0]];
    return lines;
}

- (NSArray *)later {
    NSMutableArray *lines = [NSMutableArray array];
    if ([self offers:LWInternet] && !internetOn)
        [lines addObject:[LWLine line:@"done.later.internet" argument:nil count:0]];
    // A picture or an account from before Welcome is not something left for later.
    if ([self offers:LWPicture] && !pictureSet && !hasPicture)
        [lines addObject:[LWLine line:@"done.later.picture" argument:nil count:0]];
    if ([self offers:LWAccounts] && ![accounts count])
        [lines addObject:[LWLine line:@"done.later.accounts" argument:nil count:0]];
    // Not a step of Welcome's: a switch on a Google account, whenever that account was connected.
    if (driveOff) [lines addObject:[LWLine line:@"done.later.drive" argument:nil count:0]];
    if ([self offers:LWAssistant] && !assistantOpened)
        [lines addObject:[LWLine line:@"done.later.assistant" argument:nil count:0]];
    // Declined or not delivered, the report reads the same: it is still on offer.
    if ([self offers:LWReport] && !reportSent)
        [lines addObject:[LWLine line:@"done.later.report" argument:nil count:0]];
    return lines;
}
@end
