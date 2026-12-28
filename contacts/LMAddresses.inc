// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMAddresses.h"
#include <sys/stat.h>
#include <unistd.h>

NSString *const ADDatabaseChangedNotification = @"ADDatabaseChangedNotification";

NSString *const ADUIDProperty = @"UID";
NSString *const ADCreationDateProperty = @"Creation";
NSString *const ADModificationDateProperty = @"Modification";

NSString *const ADFirstNameProperty = @"FirstName";
NSString *const ADLastNameProperty = @"LastName";
NSString *const ADMiddleNameProperty = @"MiddleName";
NSString *const ADOrganizationProperty = @"Organization";
NSString *const ADJobTitleProperty = @"JobTitle";
NSString *const ADEmailProperty = @"Email";
NSString *const ADPhoneProperty = @"Phone";
NSString *const ADAddressProperty = @"Address";
NSString *const ADNoteProperty = @"Note";
NSString *const ADImageProperty = @"Image";
NSString *const ADImageTypeProperty = @"ImageType";

NSString *const ADGroupNameProperty = @"GroupName";

NSString *const ADAddressStreetKey = @"Street";
NSString *const ADAddressCityKey = @"City";
NSString *const ADAddressStateKey = @"State";
NSString *const ADAddressZIPKey = @"ZIP";
NSString *const ADAddressCountryKey = @"Country";

NSString *const ADEmailWorkLabel = @"Work";
NSString *const ADEmailHomeLabel = @"Home";
NSString *const ADPhoneWorkLabel = @"Work";
NSString *const ADPhoneHomeLabel = @"Home";
NSString *const ADPhoneMobileLabel = @"Mobile";
NSString *const ADAddressWorkLabel = @"Work";
NSString *const ADAddressHomeLabel = @"Home";

@interface ADMultiValue (LMInternal)
- (NSArray *)serializedEntries;
@end

@interface ADRecord (LMInternal)
- (void)setOwnerBook:(ADAddressBook *)book;
- (void)setUniqueId:(NSString *)uid;
- (void)loadContentDictionary:(NSDictionary *)dict;
@end

@interface ADGroup (LMInternal)
- (NSArray *)memberUIDs;
- (void)setMemberUIDs:(NSArray *)uids;
- (void)removeMemberUID:(NSString *)uid;
@end

@interface ADAddressBook (LMInternal)
- (void)markDirty;
@end

static NSString *LMAdNewUID(void) {
    return [[NSUUID UUID] UUIDString];
}

static NSString *LMAdHomeDirectory(void) {
    const char *home = getenv("HOME");
    if (home && home[0] == '/') {
        return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:home length:strlen(home)];
    }
    return NSHomeDirectory();
}

// ============================================================================
// ADMultiValue & ADMutableMultiValue
// ============================================================================

@implementation ADMultiValue
- (id)init {
    return [self initWithType:ADMultiStringProperty];
}

- (id)initWithType:(ADPropertyType)aType {
    if ((self = [super init])) {
        type = aType | ADMultiValueMask;
        entries = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [entries release];
    [primaryId release];
    [super dealloc];
}

- (ADPropertyType)propertyType {
    return type;
}

- (NSUInteger)count {
    return [entries count];
}

- (id)valueAtIndex:(NSUInteger)index {
    if (index >= [entries count]) return nil;
    return [[entries objectAtIndex:index] objectForKey:@"Value"];
}

- (NSString *)labelAtIndex:(NSUInteger)index {
    if (index >= [entries count]) return nil;
    return [[entries objectAtIndex:index] objectForKey:@"Label"];
}

- (NSString *)identifierAtIndex:(NSUInteger)index {
    if (index >= [entries count]) return nil;
    return [[entries objectAtIndex:index] objectForKey:@"ID"];
}

- (NSUInteger)indexForIdentifier:(NSString *)identifier {
    if (![identifier length]) return NSNotFound;
    for (NSUInteger i = 0; i < [entries count]; i++) {
        if ([[[entries objectAtIndex:i] objectForKey:@"ID"] isEqualToString:identifier]) {
            return i;
        }
    }
    return NSNotFound;
}

- (NSString *)primaryIdentifier {
    if (primaryId && [self indexForIdentifier:primaryId] != NSNotFound) {
        return primaryId;
    }
    return [entries count] ? [[entries objectAtIndex:0] objectForKey:@"ID"] : nil;
}

- (NSArray *)serializedEntries {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[entries count]];
    for (NSDictionary *entry in entries) {
        [out addObject:[NSDictionary dictionaryWithDictionary:entry]];
    }
    return out;
}

- (id)copyWithZone:(NSZone *)zone {
    ADMultiValue *copy = [[[self class] allocWithZone:zone] initWithType:type];
    if (![copy isMemberOfClass:[ADMultiValue class]]) {
        [copy release];
        copy = [[ADMultiValue allocWithZone:zone] initWithType:type];
    }
    for (NSDictionary *entry in entries) {
        NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:entry];
        [copy->entries addObject:d];
    }
    copy->primaryId = [primaryId copy];
    return copy;
}

- (id)mutableCopyWithZone:(NSZone *)zone {
    ADMutableMultiValue *copy = [[ADMutableMultiValue allocWithZone:zone] initWithType:type];
    ADMultiValue *base = copy;
    for (NSDictionary *entry in entries) {
        [base->entries addObject:[NSMutableDictionary dictionaryWithDictionary:entry]];
    }
    base->primaryId = [primaryId copy];
    return copy;
}

- (BOOL)isEqual:(id)other {
    if (other == self) return YES;
    if (![other isKindOfClass:[ADMultiValue class]]) return NO;
    ADMultiValue *o = (ADMultiValue *)other;
    return type == o->type && [entries isEqualToArray:o->entries];
}
@end

@implementation ADMutableMultiValue
- (NSString *)addValue:(id)value withLabel:(NSString *)label {
    return [self addValue:value withLabel:label identifier:nil];
}

- (NSString *)addValue:(id)value withLabel:(NSString *)label identifier:(NSString *)identifier {
    if (!value) return nil;
    NSString *uid = ([identifier isKindOfClass:[NSString class]] && [identifier length])
        ? identifier : LMAdNewUID();
    NSString *lbl = [label isKindOfClass:[NSString class]] ? label : @"";
    id stored = [value conformsToProtocol:@protocol(NSCopying)] ? [[value copy] autorelease] : value;
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        stored, @"Value",
        lbl, @"Label",
        uid, @"ID",
        nil];
    [entries addObject:entry];
    if (!primaryId) primaryId = [uid copy];
    return uid;
}

- (BOOL)insertValue:(id)value withLabel:(NSString *)label atIndex:(NSUInteger)index {
    if (!value || index > [entries count]) return NO;
    NSString *uid = LMAdNewUID();
    NSString *lbl = [label isKindOfClass:[NSString class]] ? label : @"";
    id stored = [value conformsToProtocol:@protocol(NSCopying)] ? [[value copy] autorelease] : value;
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        stored, @"Value",
        lbl, @"Label",
        uid, @"ID",
        nil];
    [entries insertObject:entry atIndex:index];
    if (!primaryId) primaryId = [uid copy];
    return YES;
}

- (BOOL)removeValueAndLabelAtIndex:(NSUInteger)index {
    if (index >= [entries count]) return NO;
    NSString *removedId = [[entries objectAtIndex:index] objectForKey:@"ID"];
    [entries removeObjectAtIndex:index];
    if ([removedId isEqualToString:primaryId]) {
        [primaryId release];
        primaryId = [entries count] ? [[[entries objectAtIndex:0] objectForKey:@"ID"] copy] : nil;
    }
    return YES;
}

- (BOOL)replaceValueAtIndex:(NSUInteger)index withValue:(id)value {
    if (index >= [entries count]) return NO;
    if (!value) return [self removeValueAndLabelAtIndex:index];
    id stored = [value conformsToProtocol:@protocol(NSCopying)] ? [[value copy] autorelease] : value;
    [[entries objectAtIndex:index] setObject:stored forKey:@"Value"];
    return YES;
}

- (BOOL)replaceLabelAtIndex:(NSUInteger)index withLabel:(NSString *)label {
    if (index >= [entries count]) return NO;
    [[entries objectAtIndex:index] setObject:[label isKindOfClass:[NSString class]] ? label : @"" forKey:@"Label"];
    return YES;
}

- (BOOL)setPrimaryIdentifier:(NSString *)identifier {
    if ([self indexForIdentifier:identifier] == NSNotFound) return NO;
    [primaryId release];
    primaryId = [identifier copy];
    return YES;
}
@end

// ============================================================================
// ADRecord, ADPerson, ADGroup
// ============================================================================

@implementation ADRecord
+ (NSArray *)properties {
    return [NSArray arrayWithObjects:ADUIDProperty, ADCreationDateProperty, ADModificationDateProperty, nil];
}

+ (ADPropertyType)typeOfProperty:(NSString *)property {
    if ([property isEqualToString:ADCreationDateProperty] ||
        [property isEqualToString:ADModificationDateProperty]) {
        return ADDateProperty;
    }
    return ADStringProperty;
}

- (id)init {
    if ((self = [super init])) {
        values = [[NSMutableDictionary alloc] init];
        NSDate *now = [NSDate date];
        [values setObject:LMAdNewUID() forKey:ADUIDProperty];
        [values setObject:now forKey:ADCreationDateProperty];
        [values setObject:now forKey:ADModificationDateProperty];
    }
    return self;
}

- (void)dealloc {
    [values release];
    [super dealloc];
}

- (NSString *)uniqueId {
    return [values objectForKey:ADUIDProperty];
}

- (BOOL)readOnly {
    return readOnlyFlag;
}

- (void)setOwnerBook:(ADAddressBook *)book {
    ownerBook = book;
}

- (void)setUniqueId:(NSString *)uid {
    if ([uid length]) [values setObject:[[uid copy] autorelease] forKey:ADUIDProperty];
}

- (id)valueForProperty:(NSString *)property {
    if (![property length]) return nil;
    id val = [values objectForKey:property];
    if ([val isKindOfClass:[ADMultiValue class]]) {
        return [[val copy] autorelease];
    }
    return val;
}

- (BOOL)setValue:(id)value forProperty:(NSString *)property {
    if (readOnlyFlag || ![property length]) return NO;
    if (!value) return [self removeValueForProperty:property];
    id stored = nil;
    if ([value isKindOfClass:[ADMultiValue class]]) {
        if (![(ADMultiValue *)value count]) return [self removeValueForProperty:property];
        stored = [[value copy] autorelease];
    } else if ([value conformsToProtocol:@protocol(NSCopying)]) {
        stored = [[value copy] autorelease];
    } else {
        stored = value;
    }
    [values setObject:stored forKey:property];
    if (![property isEqualToString:ADModificationDateProperty] &&
        ![property isEqualToString:ADCreationDateProperty] &&
        ![property isEqualToString:ADUIDProperty]) {
        [values setObject:[NSDate date] forKey:ADModificationDateProperty];
    }
    [ownerBook markDirty];
    return YES;
}

- (BOOL)removeValueForProperty:(NSString *)property {
    if (readOnlyFlag || ![property length]) return NO;
    if (![values objectForKey:property]) return YES;
    [values removeObjectForKey:property];
    if (![property isEqualToString:ADModificationDateProperty]) {
        [values setObject:[NSDate date] forKey:ADModificationDateProperty];
    }
    [ownerBook markDirty];
    return YES;
}

- (NSDictionary *)contentDictionary {
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:[values count]];
    for (NSString *key in values) {
        id val = [values objectForKey:key];
        if ([val isKindOfClass:[ADMultiValue class]]) {
            NSArray *entries = [(ADMultiValue *)val serializedEntries];
            if ([entries count]) [out setObject:entries forKey:key];
        } else {
            [out setObject:val forKey:key];
        }
    }
    return out;
}

- (void)loadContentDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return;
    [values removeAllObjects];
    for (NSString *key in dict) {
        id raw = [dict objectForKey:key];
        ADPropertyType ptype = [[self class] typeOfProperty:key];
        if ((ptype & ADMultiValueMask) && [raw isKindOfClass:[NSArray class]]) {
            ADMutableMultiValue *mv = [[[ADMutableMultiValue alloc] initWithType:ptype] autorelease];
            for (id item in raw) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                id v = [item objectForKey:@"Value"];
                NSString *lbl = [item objectForKey:@"Label"];
                NSString *uid = [item objectForKey:@"ID"];
                if (v) [mv addValue:v withLabel:lbl identifier:uid];
            }
            if ([mv count]) [values setObject:[[mv copy] autorelease] forKey:key];
        } else if (raw && raw != [NSNull null]) {
            [values setObject:raw forKey:key];
        }
    }
    if (![[values objectForKey:ADUIDProperty] isKindOfClass:[NSString class]] ||
        ![[values objectForKey:ADUIDProperty] length]) {
        [values setObject:LMAdNewUID() forKey:ADUIDProperty];
    }
}
@end

@implementation ADPerson
+ (NSArray *)properties {
    return [NSArray arrayWithObjects:
        ADUIDProperty,
        ADCreationDateProperty,
        ADModificationDateProperty,
        ADFirstNameProperty,
        ADLastNameProperty,
        ADMiddleNameProperty,
        ADOrganizationProperty,
        ADJobTitleProperty,
        ADEmailProperty,
        ADPhoneProperty,
        ADAddressProperty,
        ADNoteProperty,
        ADImageProperty,
        ADImageTypeProperty,
        nil];
}

+ (ADPropertyType)typeOfProperty:(NSString *)property {
    if ([property isEqualToString:ADCreationDateProperty] ||
        [property isEqualToString:ADModificationDateProperty]) {
        return ADDateProperty;
    }
    if ([property isEqualToString:ADEmailProperty] ||
        [property isEqualToString:ADPhoneProperty]) {
        return ADMultiStringProperty;
    }
    if ([property isEqualToString:ADAddressProperty]) {
        return ADMultiDictionaryProperty;
    }
    if ([property isEqualToString:ADImageProperty]) {
        return ADDataProperty;
    }
    return ADStringProperty;
}

- (NSData *)imageData {
    id val = [self valueForProperty:ADImageProperty];
    return [val isKindOfClass:[NSData class]] ? val : nil;
}

- (BOOL)setImageData:(NSData *)data {
    if ([data isKindOfClass:[NSData class]] && [data length]) {
        return [self setValue:data forProperty:ADImageProperty];
    }
    return [self removeValueForProperty:ADImageProperty];
}

- (NSString *)imageDataFile {
    return nil;
}
@end

@implementation ADGroup
+ (NSArray *)properties {
    return [NSArray arrayWithObjects:
        ADUIDProperty,
        ADCreationDateProperty,
        ADModificationDateProperty,
        ADGroupNameProperty,
        nil];
}

+ (ADPropertyType)typeOfProperty:(NSString *)property {
    if ([property isEqualToString:ADCreationDateProperty] ||
        [property isEqualToString:ADModificationDateProperty]) {
        return ADDateProperty;
    }
    return ADStringProperty;
}

- (id)init {
    if ((self = [super init])) {
        memberUIDs = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    [memberUIDs release];
    [super dealloc];
}

- (NSArray *)memberUIDs {
    return [[memberUIDs copy] autorelease];
}

- (void)setMemberUIDs:(NSArray *)uids {
    [memberUIDs removeAllObjects];
    for (id item in uids) {
        if ([item isKindOfClass:[NSString class]] && [item length] && ![memberUIDs containsObject:item]) {
            [memberUIDs addObject:item];
        }
    }
}

- (void)removeMemberUID:(NSString *)uid {
    if ([uid length]) [memberUIDs removeObject:uid];
}

- (NSArray *)members {
    if (!ownerBook) return [NSArray array];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:[memberUIDs count]];
    for (NSString *uid in memberUIDs) {
        ADRecord *rec = [ownerBook recordForUniqueId:uid];
        if ([rec isKindOfClass:[ADPerson class]]) [out addObject:rec];
    }
    return out;
}

- (BOOL)addMember:(ADPerson *)person {
    if (readOnlyFlag || ![person isKindOfClass:[ADPerson class]]) return NO;
    NSString *uid = [person uniqueId];
    if (![uid length]) return NO;
    if (![memberUIDs containsObject:uid]) {
        [memberUIDs addObject:uid];
        [ownerBook markDirty];
    }
    return YES;
}

- (BOOL)removeMember:(ADPerson *)person {
    if (readOnlyFlag || ![person isKindOfClass:[ADPerson class]]) return NO;
    NSString *uid = [person uniqueId];
    if ([uid length] && [memberUIDs containsObject:uid]) {
        [memberUIDs removeObject:uid];
        [ownerBook markDirty];
    }
    return YES;
}

- (NSArray *)subgroups {
    return [NSArray array];
}
@end

// ============================================================================
// ADVCFConverter (vCard 2.1 / 3.0 / 4.0)
// ============================================================================

static NSString *LMVCardEscape(NSString *value) {
    if (![value length]) return @"";
    NSMutableString *s = [NSMutableString stringWithString:value];
    [s replaceOccurrencesOfString:@"\\" withString:@"\\\\" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\r\n" withString:@"\\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\n" withString:@"\\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"\r" withString:@"\\n" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@";" withString:@"\\;" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"," withString:@"\\," options:0 range:NSMakeRange(0, [s length])];
    return s;
}

static NSString *LMVCardUnescape(NSString *value) {
    if (![value length]) return @"";
    NSUInteger len = [value length];
    NSMutableString *out = [NSMutableString stringWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [value characterAtIndex:i];
        if (c == '\\' && i + 1 < len) {
            unichar n = [value characterAtIndex:i + 1];
            if (n == 'n' || n == 'N') {
                [out appendString:@"\n"];
                i++;
                continue;
            }
            if (n == '\\' || n == ';' || n == ',' || n == ':') {
                [out appendFormat:@"%C", n];
                i++;
                continue;
            }
        }
        [out appendFormat:@"%C", c];
    }
    return out;
}

static NSArray *LMVCardSplitSemicolons(NSString *value) {
    NSMutableArray *parts = [NSMutableArray array];
    NSMutableString *cur = [NSMutableString string];
    NSUInteger len = [value length];
    BOOL escaped = NO;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [value characterAtIndex:i];
        if (escaped) {
            [cur appendFormat:@"\\%C", c];
            escaped = NO;
            continue;
        }
        if (c == '\\') {
            escaped = YES;
            continue;
        }
        if (c == ';') {
            [parts addObject:LMVCardUnescape(cur)];
            [cur setString:@""];
            continue;
        }
        [cur appendFormat:@"%C", c];
    }
    if (escaped) [cur appendString:@"\\"];
    [parts addObject:LMVCardUnescape(cur)];
    return parts;
}

static int LMVCardHexVal(unichar c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static NSString *LMVCardDecodeQuotedPrintable(NSString *raw, NSStringEncoding encoding) {
    NSData *utf8 = [raw dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return raw;
    const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
    NSUInteger len = [utf8 length];
    NSMutableData *out = [NSMutableData dataWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char b = bytes[i];
        if (b == '=' && i + 2 < len) {
            int hi = LMVCardHexVal(bytes[i + 1]);
            int lo = LMVCardHexVal(bytes[i + 2]);
            if (hi >= 0 && lo >= 0) {
                unsigned char decoded = (unsigned char)((hi << 4) | lo);
                [out appendBytes:&decoded length:1];
                i += 2;
                continue;
            }
        }
        [out appendBytes:&b length:1];
    }
    NSString *res = [[[NSString alloc] initWithData:out encoding:encoding] autorelease];
    if (!res && encoding != NSISOLatin1StringEncoding) {
        res = [[[NSString alloc] initWithData:out encoding:NSISOLatin1StringEncoding] autorelease];
    }
    return res ?: raw;
}

static NSArray *LMVCardUnfoldLines(NSString *text) {
    if (![text length]) return [NSArray array];
    NSMutableString *norm = [NSMutableString stringWithString:text];
    [norm replaceOccurrencesOfString:@"\r\n" withString:@"\n" options:0 range:NSMakeRange(0, [norm length])];
    [norm replaceOccurrencesOfString:@"\r" withString:@"\n" options:0 range:NSMakeRange(0, [norm length])];
    NSArray *rawLines = [norm componentsSeparatedByString:@"\n"];
    NSMutableArray *unfolded = [NSMutableArray arrayWithCapacity:[rawLines count]];
    BOOL prevQP = NO;
    for (NSString *raw in rawLines) {
        if ([raw length] && ([raw characterAtIndex:0] == ' ' || [raw characterAtIndex:0] == '\t') && [unfolded count]) {
            NSMutableString *prev = [unfolded lastObject];
            [prev appendString:[raw substringFromIndex:1]];
            continue;
        }
        if (prevQP && [unfolded count]) {
            NSMutableString *prev = [unfolded lastObject];
            if ([prev hasSuffix:@"="]) {
                [prev deleteCharactersInRange:NSMakeRange([prev length] - 1, 1)];
                [prev appendString:raw];
                prevQP = [raw hasSuffix:@"="];
                continue;
            }
        }
        NSMutableString *line = [NSMutableString stringWithString:raw];
        [unfolded addObject:line];
        NSRange colon = [raw rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            NSString *hdr = [[raw substringToIndex:colon.location] uppercaseString];
            prevQP = ([hdr rangeOfString:@"QUOTED-PRINTABLE"].location != NSNotFound) && [raw hasSuffix:@"="];
        } else {
            prevQP = NO;
        }
    }
    return unfolded;
}

static BOOL LMVCardParseLine(NSString *line, NSString **outName, NSArray **outParams, NSString **outValue) {
    BOOL inQuotes = NO;
    NSUInteger len = [line length];
    NSUInteger colonIndex = NSNotFound;
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [line characterAtIndex:i];
        if (c == '"') inQuotes = !inQuotes;
        else if (c == ':' && !inQuotes) { colonIndex = i; break; }
    }
    if (colonIndex == NSNotFound) return NO;
    NSString *left = [line substringToIndex:colonIndex];
    NSString *val = [line substringFromIndex:colonIndex + 1];

    NSMutableArray *segments = [NSMutableArray array];
    NSMutableString *cur = [NSMutableString string];
    inQuotes = NO;
    for (NSUInteger i = 0; i < [left length]; i++) {
        unichar c = [left characterAtIndex:i];
        if (c == '"') inQuotes = !inQuotes;
        if (c == ';' && !inQuotes) {
            [segments addObject:[[cur copy] autorelease]];
            [cur setString:@""];
        } else {
            [cur appendFormat:@"%C", c];
        }
    }
    [segments addObject:[[cur copy] autorelease]];

    NSString *propName = [[segments objectAtIndex:0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSRange dot = [propName rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location != NSNotFound) propName = [propName substringFromIndex:dot.location + 1];
    *outName = [propName uppercaseString];
    *outParams = [segments count] > 1 ? [segments subarrayWithRange:NSMakeRange(1, [segments count] - 1)] : [NSArray array];
    *outValue = val;
    return [*outName length] > 0;
}

static NSSet *LMVCardTypeTokens(NSArray *params, BOOL *outQP, NSStringEncoding *outCharset, NSString **outImageType) {
    NSMutableSet *tokens = [NSMutableSet set];
    *outQP = NO;
    *outCharset = NSUTF8StringEncoding;
    for (NSString *rawParam in params) {
        NSString *p = [rawParam stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSRange eq = [p rangeOfString:@"="];
        NSString *k = eq.location == NSNotFound ? @"" : [[p substringToIndex:eq.location] uppercaseString];
        NSString *v = eq.location == NSNotFound ? p : [p substringFromIndex:eq.location + 1];
        v = [v stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\" "]];
        if ([k isEqualToString:@"ENCODING"]) {
            NSString *uv = [v uppercaseString];
            if ([uv isEqualToString:@"QUOTED-PRINTABLE"]) *outQP = YES;
            continue;
        }
        if ([k isEqualToString:@"CHARSET"]) {
            NSString *uv = [v uppercaseString];
            if ([uv isEqualToString:@"ISO-8859-1"] || [uv isEqualToString:@"LATIN1"]) {
                *outCharset = NSISOLatin1StringEncoding;
            }
            continue;
        }
        if ([k isEqualToString:@"VALUE"] || [k isEqualToString:@"PREF"] || [k isEqualToString:@"LANGUAGE"]) {
            continue;
        }
        for (NSString *sub in [v componentsSeparatedByString:@","]) {
            NSString *tok = [[sub stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] uppercaseString];
            if (![tok length]) continue;
            if ([tok isEqualToString:@"QUOTED-PRINTABLE"]) { *outQP = YES; continue; }
            if (outImageType && ([tok isEqualToString:@"PNG"] || [tok isEqualToString:@"JPEG"] ||
                                 [tok isEqualToString:@"JPG"] || [tok isEqualToString:@"GIF"] ||
                                 [tok isEqualToString:@"TIFF"] || [tok isEqualToString:@"TIF"])) {
                *outImageType = [tok isEqualToString:@"JPG"] ? @"jpeg" : [tok lowercaseString];
            }
            [tokens addObject:tok];
        }
    }
    return tokens;
}

static NSString *LMVCardDetectImageType(NSData *data, NSString *hint) {
    if ([hint length]) return [hint lowercaseString];
    if ([data length] >= 8) {
        const unsigned char *b = (const unsigned char *)[data bytes];
        if (b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G') return @"png";
        if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return @"jpeg";
        if (b[0] == 'G' && b[1] == 'I' && b[2] == 'F') return @"gif";
        if ((b[0] == 'I' && b[1] == 'I') || (b[0] == 'M' && b[1] == 'M')) return @"tiff";
    }
    return @"png";
}

@implementation ADVCFConverter
- (id)initForInput {
    if ((self = [super init])) {
        outputMode = NO;
    }
    return self;
}

- (id)initForOutput {
    if ((self = [super init])) {
        outputMode = YES;
        outputBuffer = [[NSMutableString alloc] init];
    }
    return self;
}

- (void)dealloc {
    [outputBuffer release];
    [lines release];
    [super dealloc];
}

- (BOOL)useString:(NSString *)string {
    if (outputMode || ![string isKindOfClass:[NSString class]]) return NO;
    [lines release];
    lines = [LMVCardUnfoldLines(string) retain];
    cursor = 0;
    return YES;
}

- (ADRecord *)nextRecord {
    if (outputMode || !lines) return nil;
    NSUInteger count = [lines count];
    while (cursor < count) {
        NSString *line = [[lines objectAtIndex:cursor++] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([[line uppercaseString] isEqualToString:@"BEGIN:VCARD"]) {
            ADPerson *person = [[[ADPerson alloc] init] autorelease];
            ADMutableMultiValue *emails = [[[ADMutableMultiValue alloc] initWithType:ADMultiStringProperty] autorelease];
            ADMutableMultiValue *phones = [[[ADMutableMultiValue alloc] initWithType:ADMultiStringProperty] autorelease];
            ADMutableMultiValue *addresses = [[[ADMutableMultiValue alloc] initWithType:ADMultiDictionaryProperty] autorelease];
            NSString *fnValue = nil;
            BOOL sawN = NO;

            while (cursor < count) {
                NSString *cur = [lines objectAtIndex:cursor++];
                NSString *trimmed = [cur stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (![trimmed length]) continue;
                if ([[trimmed uppercaseString] isEqualToString:@"END:VCARD"]) break;

                NSString *propName = nil, *rawValue = nil;
                NSArray *params = nil;
                if (!LMVCardParseLine(cur, &propName, &params, &rawValue)) continue;

                BOOL isQP = NO;
                NSStringEncoding charset = NSUTF8StringEncoding;
                NSString *imgHint = nil;
                NSSet *types = LMVCardTypeTokens(params, &isQP, &charset, &imgHint);
                NSString *decoded = isQP ? LMVCardDecodeQuotedPrintable(rawValue, charset) : rawValue;

                if ([propName isEqualToString:@"N"]) {
                    NSArray *parts = LMVCardSplitSemicolons(decoded);
                    NSString *last = [parts count] > 0 ? [parts objectAtIndex:0] : @"";
                    NSString *first = [parts count] > 1 ? [parts objectAtIndex:1] : @"";
                    NSString *middle = [parts count] > 2 ? [parts objectAtIndex:2] : @"";
                    if ([last length]) [person setValue:last forProperty:ADLastNameProperty];
                    if ([first length]) [person setValue:first forProperty:ADFirstNameProperty];
                    if ([middle length]) [person setValue:middle forProperty:ADMiddleNameProperty];
                    if ([last length] || [first length] || [middle length]) sawN = YES;
                } else if ([propName isEqualToString:@"FN"]) {
                    fnValue = [LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                } else if ([propName isEqualToString:@"ORG"]) {
                    NSArray *parts = LMVCardSplitSemicolons(decoded);
                    for (NSString *part in parts) {
                        NSString *t = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                        if ([t length]) {
                            [person setValue:t forProperty:ADOrganizationProperty];
                            break;
                        }
                    }
                } else if ([propName isEqualToString:@"TITLE"]) {
                    NSString *t = [LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if ([t length]) [person setValue:t forProperty:ADJobTitleProperty];
                } else if ([propName isEqualToString:@"NOTE"]) {
                    NSString *t = LMVCardUnescape(decoded);
                    if ([t length]) [person setValue:t forProperty:ADNoteProperty];
                } else if ([propName isEqualToString:@"UID"]) {
                    NSString *uid = [LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if ([uid length]) [person setUniqueId:uid];
                } else if ([propName isEqualToString:@"X-LUMEN-FAVORITE"]) {
                    NSString *u = [[LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
                    if ([u isEqualToString:@"YES"] || [u isEqualToString:@"1"] || [u isEqualToString:@"TRUE"]) {
                        [person setValue:@"YES" forProperty:@"LumenFavorite"];
                    }
                } else if ([propName isEqualToString:@"EMAIL"]) {
                    NSString *email = [LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if ([email length]) {
                        NSString *lbl = [types containsObject:@"HOME"] ? ADEmailHomeLabel : ADEmailWorkLabel;
                        [emails addValue:email withLabel:lbl];
                    }
                } else if ([propName isEqualToString:@"TEL"]) {
                    NSString *phone = [LMVCardUnescape(decoded) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if ([phone length]) {
                        NSString *lbl = ([types containsObject:@"CELL"] || [types containsObject:@"MOBILE"] || [types containsObject:@"IPHONE"])
                            ? ADPhoneMobileLabel : ([types containsObject:@"HOME"] ? ADPhoneHomeLabel : ADPhoneWorkLabel);
                        [phones addValue:phone withLabel:lbl];
                    }
                } else if ([propName isEqualToString:@"ADR"]) {
                    NSArray *parts = LMVCardSplitSemicolons(decoded);
                    NSMutableDictionary *addr = [NSMutableDictionary dictionary];
                    NSString *street = [parts count] > 2 ? [parts objectAtIndex:2] : @"";
                    NSString *city = [parts count] > 3 ? [parts objectAtIndex:3] : @"";
                    NSString *state = [parts count] > 4 ? [parts objectAtIndex:4] : @"";
                    NSString *zip = [parts count] > 5 ? [parts objectAtIndex:5] : @"";
                    NSString *country = [parts count] > 6 ? [parts objectAtIndex:6] : @"";
                    if ([street length]) [addr setObject:street forKey:ADAddressStreetKey];
                    if ([city length]) [addr setObject:city forKey:ADAddressCityKey];
                    if ([state length]) [addr setObject:state forKey:ADAddressStateKey];
                    if ([zip length]) [addr setObject:zip forKey:ADAddressZIPKey];
                    if ([country length]) [addr setObject:country forKey:ADAddressCountryKey];
                    if ([addr count]) {
                        NSString *lbl = [types containsObject:@"HOME"] ? ADAddressHomeLabel : ADAddressWorkLabel;
                        [addresses addValue:addr withLabel:lbl];
                    }
                } else if ([propName isEqualToString:@"PHOTO"]) {
                    NSString *b64 = [decoded stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if ([[b64 lowercaseString] hasPrefix:@"data:"]) {
                        NSRange comma = [b64 rangeOfString:@","];
                        if (comma.location != NSNotFound) {
                            NSString *meta = [[b64 substringToIndex:comma.location] lowercaseString];
                            if ([meta rangeOfString:@"image/jpeg"].location != NSNotFound) imgHint = @"jpeg";
                            else if ([meta rangeOfString:@"image/png"].location != NSNotFound) imgHint = @"png";
                            else if ([meta rangeOfString:@"image/gif"].location != NSNotFound) imgHint = @"gif";
                            b64 = [b64 substringFromIndex:comma.location + 1];
                        }
                    }
                    if ([b64 length]) {
                        NSData *imgData = [[[NSData alloc] initWithBase64EncodedString:b64
                            options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease];
                        if ([imgData length]) {
                            [person setImageData:imgData];
                            [person setValue:LMVCardDetectImageType(imgData, imgHint) forProperty:ADImageTypeProperty];
                        }
                    }
                }
            }

            if (!sawN && [fnValue length]) {
                NSString *org = [person valueForProperty:ADOrganizationProperty];
                if (![fnValue isEqualToString:org]) {
                    NSRange sp = [fnValue rangeOfString:@" " options:NSBackwardsSearch];
                    if (sp.location != NSNotFound && sp.location > 0 && sp.location + 1 < [fnValue length]) {
                        [person setValue:[fnValue substringToIndex:sp.location] forProperty:ADFirstNameProperty];
                        [person setValue:[fnValue substringFromIndex:sp.location + 1] forProperty:ADLastNameProperty];
                    } else {
                        [person setValue:fnValue forProperty:ADFirstNameProperty];
                    }
                }
            }
            if ([emails count]) [person setValue:emails forProperty:ADEmailProperty];
            if ([phones count]) [person setValue:phones forProperty:ADPhoneProperty];
            if ([addresses count]) [person setValue:addresses forProperty:ADAddressProperty];
            return person;
        }
    }
    return nil;
}

- (BOOL)storeRecord:(ADRecord *)record {
    if (!outputMode || ![record isKindOfClass:[ADPerson class]]) return NO;
    ADPerson *person = (ADPerson *)record;
    NSString *first = [person valueForProperty:ADFirstNameProperty] ?: @"";
    NSString *last = [person valueForProperty:ADLastNameProperty] ?: @"";
    NSString *middle = [person valueForProperty:ADMiddleNameProperty] ?: @"";
    NSString *org = [person valueForProperty:ADOrganizationProperty] ?: @"";
    NSString *job = [person valueForProperty:ADJobTitleProperty] ?: @"";
    NSString *note = [person valueForProperty:ADNoteProperty] ?: @"";

    NSString *fn = [[NSString stringWithFormat:@"%@ %@", first, last]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![fn length]) fn = org;
    if (![fn length]) fn = @"Unnamed contact";

    [outputBuffer appendString:@"BEGIN:VCARD\r\nVERSION:3.0\r\n"];
    [outputBuffer appendFormat:@"N:%@;%@;%@;;\r\n", LMVCardEscape(last), LMVCardEscape(first), LMVCardEscape(middle)];
    [outputBuffer appendFormat:@"FN:%@\r\n", LMVCardEscape(fn)];
    if ([org length]) [outputBuffer appendFormat:@"ORG:%@\r\n", LMVCardEscape(org)];
    if ([job length]) [outputBuffer appendFormat:@"TITLE:%@\r\n", LMVCardEscape(job)];

    ADMultiValue *emails = [person valueForProperty:ADEmailProperty];
    for (NSUInteger i = 0; i < [emails count]; i++) {
        NSString *val = [emails valueAtIndex:i];
        if (![val isKindOfClass:[NSString class]] || ![val length]) continue;
        NSString *lbl = [[emails labelAtIndex:i] ?: @"" uppercaseString];
        NSString *typeAttr = [lbl rangeOfString:@"HOME"].location != NSNotFound ? @"INTERNET,HOME" : @"INTERNET,WORK";
        [outputBuffer appendFormat:@"EMAIL;TYPE=%@%s:%@\r\n", typeAttr, i == 0 ? ",PREF" : "", LMVCardEscape(val)];
    }

    ADMultiValue *phones = [person valueForProperty:ADPhoneProperty];
    for (NSUInteger i = 0; i < [phones count]; i++) {
        NSString *val = [phones valueAtIndex:i];
        if (![val isKindOfClass:[NSString class]] || ![val length]) continue;
        NSString *lbl = [[phones labelAtIndex:i] ?: @"" uppercaseString];
        NSString *typeAttr = [lbl rangeOfString:@"HOME"].location != NSNotFound ? @"HOME,VOICE"
            : ([lbl rangeOfString:@"WORK"].location != NSNotFound ? @"WORK,VOICE" : @"CELL");
        [outputBuffer appendFormat:@"TEL;TYPE=%@%s:%@\r\n", typeAttr, i == 0 ? ",PREF" : "", LMVCardEscape(val)];
    }

    ADMultiValue *addrs = [person valueForProperty:ADAddressProperty];
    for (NSUInteger i = 0; i < [addrs count]; i++) {
        NSDictionary *a = [addrs valueAtIndex:i];
        if (![a isKindOfClass:[NSDictionary class]]) continue;
        NSString *lbl = [[addrs labelAtIndex:i] ?: @"" uppercaseString];
        NSString *typeAttr = [lbl rangeOfString:@"HOME"].location != NSNotFound ? @"HOME" : @"WORK";
        [outputBuffer appendFormat:@"ADR;TYPE=%@:;;%@;%@;%@;%@;%@\r\n",
            typeAttr,
            LMVCardEscape([a objectForKey:ADAddressStreetKey] ?: @""),
            LMVCardEscape([a objectForKey:ADAddressCityKey] ?: @""),
            LMVCardEscape([a objectForKey:ADAddressStateKey] ?: @""),
            LMVCardEscape([a objectForKey:ADAddressZIPKey] ?: @""),
            LMVCardEscape([a objectForKey:ADAddressCountryKey] ?: @"")];
    }

    if ([note length]) [outputBuffer appendFormat:@"NOTE:%@\r\n", LMVCardEscape(note)];
    NSData *photo = [person imageData];
    if ([photo length]) {
        NSString *imgType = [person valueForProperty:ADImageTypeProperty];
        NSString *vcfType = [LMVCardDetectImageType(photo, imgType) uppercaseString];
        NSString *b64 = [photo base64EncodedStringWithOptions:0];
        if ([b64 length]) {
            [outputBuffer appendFormat:@"PHOTO;ENCODING=b;TYPE=%@:%@\r\n", vcfType, b64];
        }
    }
    if ([[person uniqueId] length]) {
        [outputBuffer appendFormat:@"UID:%@\r\n", LMVCardEscape([person uniqueId])];
    }
    [outputBuffer appendString:@"END:VCARD\r\n"];
    return YES;
}

- (NSString *)string {
    return outputMode ? [[outputBuffer copy] autorelease] : nil;
}
@end

// ============================================================================
// ADAddressBook
// ============================================================================

@implementation ADAddressBook
+ (ADAddressBook *)sharedAddressBook {
    static ADAddressBook *shared = nil;
    if (!shared) shared = [[self alloc] init];
    return shared;
}

- (void)importLegacyAddressesFrom:(NSString *)legacyDir {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:legacyDir isDirectory:&isDir] || !isDir) return;

    NSMutableArray *candidateFiles = [NSMutableArray array];
    NSArray *top = [fm contentsOfDirectoryAtPath:legacyDir error:NULL];
    for (NSString *entry in top) {
        NSString *full = [legacyDir stringByAppendingPathComponent:entry];
        BOOL subDir = NO;
        if ([fm fileExistsAtPath:full isDirectory:&subDir]) {
            if (subDir) {
                for (NSString *child in [fm contentsOfDirectoryAtPath:full error:NULL]) {
                    [candidateFiles addObject:[full stringByAppendingPathComponent:child]];
                }
            } else {
                [candidateFiles addObject:full];
            }
        }
    }

    NSMutableArray *groupDicts = [NSMutableArray array];
    for (NSString *path in candidateFiles) {
        NSString *ext = [[path pathExtension] lowercaseString];
        if ([ext isEqualToString:@"vcf"] || [ext isEqualToString:@"vcard"] || [ext isEqualToString:@"vlp"]) {
            NSData *raw = [NSData dataWithContentsOfFile:path];
            if (![raw length]) continue;
            NSString *content = [[[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding] autorelease]
                ?: [[[NSString alloc] initWithData:raw encoding:NSISOLatin1StringEncoding] autorelease];
            if (![content length]) continue;
            ADVCFConverter *conv = [[[ADVCFConverter alloc] initForInput] autorelease];
            [conv useString:content];
            ADRecord *rec = nil;
            NSUInteger countInFile = 0;
            while ((rec = [conv nextRecord])) {
                if (![rec isKindOfClass:[ADPerson class]]) continue;
                ADPerson *p = (ADPerson *)rec;
                if (countInFile == 0 && ![[path lastPathComponent] isEqualToString:@"AddressBook.vcf"]) {
                    NSString *stem = [[path lastPathComponent] stringByDeletingPathExtension];
                    if ([stem length] && ![recordsByUID objectForKey:stem] &&
                        [[p valueForProperty:ADUIDProperty] isEqualToString:[p uniqueId]]) {
                        // Preserve filename stem UID if vCard lacked explicit UID
                        // (ADVCFConverter only keeps UID when present, otherwise generated UUID;
                        // check if content had UID: line).
                        if ([content rangeOfString:@"\nUID:" options:NSCaseInsensitiveSearch].location == NSNotFound &&
                            ![[content uppercaseString] hasPrefix:@"UID:"]) {
                            [p setUniqueId:stem];
                        }
                    }
                }
                if (![p imageData]) {
                    NSString *base = [path stringByDeletingPathExtension];
                    for (NSString *imgExt in [NSArray arrayWithObjects:@"png", @"jpg", @"jpeg", @"tiff", @"gif", nil]) {
                        NSString *imgPath = [base stringByAppendingPathExtension:imgExt];
                        NSData *imgData = [NSData dataWithContentsOfFile:imgPath];
                        if ([imgData length]) {
                            [p setImageData:imgData];
                            [p setValue:[imgExt isEqualToString:@"jpg"] ? @"jpeg" : imgExt forProperty:ADImageTypeProperty];
                            break;
                        }
                    }
                }
                if (![recordsByUID objectForKey:[p uniqueId]]) {
                    [self addRecord:p];
                }
                countInFile++;
            }
        } else if ([ext isEqualToString:@"plist"] || [ext isEqualToString:@"vlg"] || [ext isEqualToString:@"group"] ||
                   [[path lastPathComponent] isEqualToString:@"Groups"]) {
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (![data length]) continue;
            id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
            if ([plist isKindOfClass:[NSDictionary class]]) {
                if ([plist objectForKey:ADGroupNameProperty] || [plist objectForKey:@"Name"]) {
                    [groupDicts addObject:[NSDictionary dictionaryWithObjectsAndKeys:plist, @"dict", path, @"path", nil]];
                } else {
                    for (NSString *key in plist) {
                        id val = [plist objectForKey:key];
                        if ([val isKindOfClass:[NSDictionary class]]) {
                            [groupDicts addObject:[NSDictionary dictionaryWithObjectsAndKeys:val, @"dict", key, @"fallbackName", nil]];
                        } else if ([val isKindOfClass:[NSArray class]]) {
                            [groupDicts addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                                [NSDictionary dictionaryWithObjectsAndKeys:key, ADGroupNameProperty, val, @"Members", nil],
                                @"dict", nil]];
                        }
                    }
                }
            }
        }
    }

    for (NSDictionary *entry in groupDicts) {
        NSDictionary *d = [entry objectForKey:@"dict"];
        NSString *gName = [d objectForKey:ADGroupNameProperty] ?: [d objectForKey:@"Name"] ?: [entry objectForKey:@"fallbackName"];
        if (![gName isKindOfClass:[NSString class]] || ![gName length]) continue;
        ADGroup *g = [[[ADGroup alloc] init] autorelease];
        [g setValue:gName forProperty:ADGroupNameProperty];
        NSString *guid = [d objectForKey:ADUIDProperty];
        if ([guid isKindOfClass:[NSString class]] && [guid length] && ![recordsByUID objectForKey:guid]) {
            [g setUniqueId:guid];
        }
        NSArray *members = [d objectForKey:@"Members"] ?: [d objectForKey:@"members"];
        if ([members isKindOfClass:[NSArray class]]) {
            [g setMemberUIDs:members];
        }
        [self addRecord:g];
    }

    if ([peopleList count] || [groupsList count]) {
        [self save];
    }
}

// The file is there and is not an address book that can be read.
- (BOOL)unreadable {
    return unreadable;
}

- (void)loadFromDisk {
    unreadable = NO;
    [peopleList removeAllObjects];
    [groupsList removeAllObjects];
    [recordsByUID removeAllObjects];

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:storagePath]) {
        NSString *legacyDir = [LMAdHomeDirectory() stringByAppendingPathComponent:@"GNUstep/Library/Addresses"];
        [self importLegacyAddressesFrom:legacyDir];
        dirty = NO;
        return;
    }

    NSData *data = [NSData dataWithContentsOfFile:storagePath];
    if (data && ![data length]) {
        dirty = NO;
        return;
    }
    id root = !data ? nil : [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) {
        unreadable = YES;
        dirty = NO;
        return;
    }

    id rawPeople = [root objectForKey:@"people"];
    if ([rawPeople isKindOfClass:[NSArray class]]) {
        for (id item in rawPeople) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            ADPerson *p = [[[ADPerson alloc] init] autorelease];
            [p loadContentDictionary:item];
            [p setOwnerBook:self];
            [peopleList addObject:p];
            [recordsByUID setObject:p forKey:[p uniqueId]];
        }
    }

    id rawGroups = [root objectForKey:@"groups"];
    if ([rawGroups isKindOfClass:[NSArray class]]) {
        for (id item in rawGroups) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *rec = [item objectForKey:@"record"];
            if (![rec isKindOfClass:[NSDictionary class]]) continue;
            ADGroup *g = [[[ADGroup alloc] init] autorelease];
            [g loadContentDictionary:rec];
            id mems = [item objectForKey:@"members"];
            if ([mems isKindOfClass:[NSArray class]]) [g setMemberUIDs:mems];
            [g setOwnerBook:self];
            [groupsList addObject:g];
            [recordsByUID setObject:g forKey:[g uniqueId]];
        }
    }
    dirty = NO;
}

- (id)init {
    if ((self = [super init])) {
        peopleList = [[NSMutableArray alloc] init];
        groupsList = [[NSMutableArray alloc] init];
        recordsByUID = [[NSMutableDictionary alloc] init];
        storagePath = [[LMAdHomeDirectory() stringByAppendingPathComponent:
            @"GNUstep/Library/LumenContacts/AddressBook.plist"] copy];
        [self loadFromDisk];
    }
    return self;
}

- (void)dealloc {
    [peopleList release];
    [groupsList release];
    [recordsByUID release];
    [storagePath release];
    [super dealloc];
}

- (void)markDirty {
    dirty = YES;
}

- (NSArray *)people {
    return [[peopleList copy] autorelease];
}

- (NSArray *)groups {
    return [[groupsList copy] autorelease];
}

- (ADRecord *)recordForUniqueId:(NSString *)uniqueId {
    if (![uniqueId length]) return nil;
    return [recordsByUID objectForKey:uniqueId];
}

- (BOOL)addRecord:(ADRecord *)record {
    if (!record) return NO;
    if (![record isKindOfClass:[ADPerson class]] && ![record isKindOfClass:[ADGroup class]]) return NO;
    NSString *uid = [record uniqueId];
    if ([uid length] && [recordsByUID objectForKey:uid] == record) return YES;
    if (![uid length] || [recordsByUID objectForKey:uid] != nil) {
        [record setUniqueId:LMAdNewUID()];
        uid = [record uniqueId];
    }
    [record setOwnerBook:self];
    [recordsByUID setObject:record forKey:uid];
    if ([record isKindOfClass:[ADPerson class]]) {
        [peopleList addObject:record];
    } else {
        [groupsList addObject:record];
    }
    dirty = YES;
    return YES;
}

- (BOOL)removeRecord:(ADRecord *)record {
    if (!record) return NO;
    NSString *uid = [record uniqueId];
    if (![uid length] || [recordsByUID objectForKey:uid] != record) return NO;
    if ([record isKindOfClass:[ADPerson class]]) {
        for (ADGroup *g in groupsList) {
            [g removeMemberUID:uid];
        }
        [peopleList removeObjectIdenticalTo:record];
    } else if ([record isKindOfClass:[ADGroup class]]) {
        [groupsList removeObjectIdenticalTo:record];
    }
    [recordsByUID removeObjectForKey:uid];
    [record setOwnerBook:nil];
    dirty = YES;
    return YES;
}

- (NSArray *)membersForGroup:(ADGroup *)group {
    return [group isKindOfClass:[ADGroup class]] ? [group members] : [NSArray array];
}

- (BOOL)addMember:(ADPerson *)person forGroup:(ADGroup *)group {
    return [group isKindOfClass:[ADGroup class]] ? [group addMember:person] : NO;
}

- (BOOL)removeMember:(ADPerson *)person forGroup:(ADGroup *)group {
    return [group isKindOfClass:[ADGroup class]] ? [group removeMember:person] : NO;
}

- (BOOL)hasUnsavedChanges {
    return dirty;
}

- (BOOL)save {
    NSString *dir = [storagePath stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *dirAttrs = [NSDictionary dictionaryWithObject:[NSNumber numberWithUnsignedShort:0700]
                                                         forKey:NSFilePosixPermissions];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:dirAttrs error:NULL]) {
        return NO;
    }
    NSMutableArray *serializedPeople = [NSMutableArray arrayWithCapacity:[peopleList count]];
    for (ADPerson *p in peopleList) {
        [serializedPeople addObject:[p contentDictionary]];
    }
    NSMutableArray *serializedGroups = [NSMutableArray arrayWithCapacity:[groupsList count]];
    for (ADGroup *g in groupsList) {
        [serializedGroups addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [g contentDictionary], @"record",
            [g memberUIDs], @"members",
            nil]];
    }
    NSDictionary *root = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:1], @"version",
        serializedPeople, @"people",
        serializedGroups, @"groups",
        nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (![data length]) return NO;
    // What could not be read may still be somebody's contacts. It is never written over.
    if (unreadable) {
        NSString *aside = [NSString stringWithFormat:@"%@/AddressBook.unreadable-%@.plist", dir, [[NSUUID UUID] UUIDString]];
        if (rename([storagePath fileSystemRepresentation], [aside fileSystemRepresentation]) != 0) return NO;
        unreadable = NO;
        NSLog(@"Contacts kept an unreadable address book at %@", aside);
    }
    if (![data writeToFile:storagePath atomically:YES]) return NO;
    chmod([storagePath fileSystemRepresentation], 0600);
    dirty = NO;
    [[NSNotificationCenter defaultCenter] postNotificationName:ADDatabaseChangedNotification object:self];
    return YES;
}

- (void)revert {
    [self loadFromDisk];
}
@end
