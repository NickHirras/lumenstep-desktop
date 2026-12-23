// SPDX-License-Identifier: GPL-2.0-or-later
#import "LIModel.h"

static NSString *LIResources;
static NSDictionary *LITable, *LIEnglish;

static NSString *LIResourceDirectory(void) {
    return LIResources ?: [[NSBundle mainBundle] resourcePath];
}

static NSDictionary *LIStrings(NSString *language) {
    NSString *path = [NSString stringWithFormat:@"%@/%@.lproj/Localizable.strings", LIResourceDirectory(), language];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    id table = nil;
    @try {
        table = [text propertyListFromStringsFileFormat];
    } @catch (NSException *problem) {
        NSLog(@"Could not read %@: %@", path, [problem reason]);
    }
    return [table isKindOfClass:[NSDictionary class]] ? table : nil;
}

void LISetResources(NSString *directory) {
    [LIResources autorelease]; LIResources = [directory copy];
    [LIEnglish release]; LIEnglish = nil;
    [LITable release]; LITable = nil;
}

void LIUseLanguage(NSString *name) {
    [LITable autorelease];
    LITable = [name isEqual:@"English"] ? nil : [LIStrings(name) retain];
}

NSString *LIText(NSString *key) {
    if (!LIEnglish) LIEnglish = [LIStrings(@"English") ?: [NSDictionary dictionary] retain];
    return [LITable objectForKey:key] ?: [LIEnglish objectForKey:key] ?: key;
}

NSString *LIFormat(NSString *key, ...) {
    va_list arguments;
    va_start(arguments, key);
    NSString *text = [[[NSString alloc] initWithFormat:LIText(key) arguments:arguments] autorelease];
    va_end(arguments);
    return text;
}

NSString *LISize(unsigned long long bytes) {
    static NSString *const units[] = { @"MB", @"GB", @"TB" };
    double value = bytes / 1e6;
    int unit = 0;
    while (value >= 999.5 && unit < 2) { value /= 1000; unit++; }
    if (bytes < 1000000) return bytes ? @"1\u00a0MB" : @"0\u00a0MB";
    // "1.5 TB" and "8 GB", never "1.0 TB" or "7.98 GB". A no-break space keeps
    // the number with its unit when a line wraps.
    if (value < 9.95 && fabs(value - round(value)) >= 0.05)
        return [NSString stringWithFormat:@"%.1f\u00a0%@", value, units[unit]];
    return [NSString stringWithFormat:@"%.0f\u00a0%@", value, units[unit]];
}

NSString *LIJoin(NSArray *names) {
    if (![names count]) return @"";
    if ([names count] == 1) return [names objectAtIndex:0];
    NSArray *head = [names subarrayWithRange:NSMakeRange(0, [names count] - 1)];
    return LIFormat(@"drive.and", [head componentsJoinedByString:@", "], [names lastObject]);
}

static NSString *LITrim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *LIString(id value) {
    return [value isKindOfClass:[NSString class]] ? LITrim(value) : @"";
}

static long long LINumber(id value) {
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}

// "Debian GNU/Linux 13 (trixie)" reads better as "Debian GNU/Linux 13", and
// Windows is found through its startup entry, whose name helps nobody.
static NSString *LISystemName(NSString *found) {
    NSString *name = LITrim(found);
    NSRange bracket = [name rangeOfString:@" ("];
    if (bracket.location != NSNotFound && [name hasSuffix:@")"]) name = [name substringToIndex:bracket.location];
    if ([name rangeOfString:@"Windows Boot Manager" options:NSCaseInsensitiveSearch].location != NSNotFound)
        return @"Windows";
    return [name length] ? name : LIText(@"drive.otherSystem");
}

// Many drives end their model name with their size, which the title gives anyway:
// "Samsung SSD 980 PRO 500GB" reads better as "Samsung SSD 980 PRO".
static NSString *LIWithoutCapacity(NSString *model) {
    NSRange gap = [model rangeOfString:@" " options:NSBackwardsSearch];
    if (gap.location == NSNotFound) return model;
    NSString *last = [[model substringFromIndex:NSMaxRange(gap)] uppercaseString];
    NSScanner *scanner = [NSScanner scannerWithString:last];
    double amount;
    NSString *unit = nil;
    if (![scanner scanDouble:&amount] || ![scanner scanCharactersFromSet:[NSCharacterSet letterCharacterSet] intoString:&unit]
        || ![scanner isAtEnd] || ![[NSSet setWithObjects:@"GB", @"TB", @"G", @"T", nil] containsObject:unit]) return model;
    return LITrim([model substringToIndex:gap.location]);
}

@implementation LIDrive
- (void)dealloc {
    [path release]; [model release]; [name release]; [title release]; [contents release]; [systems release];
    [super dealloc];
}
- (id)initWithReport:(NSDictionary *)report required:(unsigned long long)required {
    if (!(self = [super init])) return nil;
    path = [LIString([report objectForKey:@"path"]) copy];
    model = [[report objectForKey:@"model"] isKindOfClass:[NSString class]]
        ? [[report objectForKey:@"model"] copy] : @"";
    size = (unsigned long long)MAX(0, LINumber([report objectForKey:@"size"]));
    usb = [LIString([report objectForKey:@"connection"]) isEqual:@"usb"];
    tooSmall = size < required;

    NSString *maker = LIString([report objectForKey:@"vendor"]), *label = LIWithoutCapacity(LITrim(model));
    // Bus names sit where a maker's name would be on many drives.
    NSSet *noise = [NSSet setWithObjects:@"ATA", @"NVMe", @"USB", @"Generic", @"Linux", nil];
    if ([maker length] && ![noise containsObject:maker]
        && [label rangeOfString:maker options:NSCaseInsensitiveSearch].location == NSNotFound)
        label = [LITrim([NSString stringWithFormat:@"%@ %@", maker, label]) copy];
    name = [([label length] ? label : LIText(@"drive.unnamed")) copy];
    title = [LIFormat(@"drive.name", name, LISize(size)) copy];

    NSMutableArray *found = [NSMutableArray array];
    id listed = [report objectForKey:@"systems"];
    for (id system in [listed isKindOfClass:[NSArray class]] ? listed : nil) {
        NSString *pretty = LISystemName(LIString(system));
        if (![found containsObject:pretty]) [found addObject:pretty];
    }
    // Windows found twice, once by its startup entry, is one Windows.
    if ([found count] > 1) {
        for (NSString *other in [NSArray arrayWithArray:found]) {
            if (![other isEqual:@"Windows"] && [other hasPrefix:@"Windows"]) { [found removeObject:@"Windows"]; break; }
        }
    }
    systems = [found copy];

    id volumes = [report objectForKey:@"volumes"];
    for (NSDictionary *volume in [volumes isKindOfClass:[NSArray class]] ? volumes : nil) {
        if (![volume isKindOfClass:[NSDictionary class]]) continue;
        hasVolumes = YES;
        NSString *kind = LIString([volume objectForKey:@"kind"]);
        if ([[volume objectForKey:@"locked"] boolValue]) { locked = YES; continue; }
        // Space the computer keeps for itself is not somebody's files.
        if ([kind isEqual:@"linuxswap"] || [[volume objectForKey:@"startup"] boolValue]) continue;
        long long used = [volume objectForKey:@"used"] ? LINumber([volume objectForKey:@"used"]) : -1;
        if (used < 0) unreadable = YES;
        else files += used;
    }
    NSString *text;
    if (tooSmall) text = LIFormat(@"drive.tooSmall", LISize(required));
    else if ([systems count] && files) text = LIFormat(@"drive.systemAndFiles", LIJoin(systems), LISize(files));
    else if ([systems count]) text = LIFormat(@"drive.system", LIJoin(systems));
    else if (locked) text = LIText(@"drive.locked");
    else if (files) text = LIFormat(@"drive.files", LISize(files));
    else if (unreadable) text = LIText(@"drive.unknown");
    else text = LIText(@"drive.empty");
    if (usb && !tooSmall) text = [NSString stringWithFormat:@"%@ %@", text, LIText(@"drive.usb")];
    contents = [text copy];
    return self;
}
+ (NSArray *)drivesFromProbe:(NSDictionary *)probe {
    unsigned long long required = (unsigned long long)MAX(0, LINumber([probe objectForKey:@"requiredBytes"]));
    NSMutableArray *drives = [NSMutableArray array];
    id reports = [probe objectForKey:@"drives"];
    for (NSDictionary *report in [reports isKindOfClass:[NSArray class]] ? reports : nil) {
        if (![report isKindOfClass:[NSDictionary class]]) continue;
        LIDrive *drive = [[[LIDrive alloc] initWithReport:report required:required] autorelease];
        if ([drive->path length] && drive->size) [drives addObject:drive];
    }
    [drives sortUsingSelector:@selector(compareForList:)];
    return drives;
}
- (NSComparisonResult)compareForList:(LIDrive *)other {
    if (tooSmall != other->tooSmall) return tooSmall ? NSOrderedDescending : NSOrderedAscending;
    if (usb != other->usb) return usb ? NSOrderedDescending : NSOrderedAscending;
    if (size != other->size) return size > other->size ? NSOrderedAscending : NSOrderedDescending;
    return [path compare:other->path];
}
+ (LIDrive *)largestIn:(NSArray *)drives {
    LIDrive *largest = nil;
    for (LIDrive *drive in drives) if (!largest || drive->size > largest->size) largest = drive;
    return largest;
}
+ (BOOL)anyUsableIn:(NSArray *)drives {
    for (LIDrive *drive in drives) if (!drive->tooSmall) return YES;
    return NO;
}
- (NSString *)eraseStatement {
    if ([systems count]) return LIFormat(@"confirm.eraseSystem", LIJoin(systems));
    if (locked || unreadable) return LIText(@"confirm.eraseUnknown");
    if (files) return LIFormat(@"confirm.eraseFiles", LISize(files));
    return LIText(@"confirm.eraseEmpty");
}
- (NSDictionary *)identity {
    return [NSDictionary dictionaryWithObjectsAndKeys:path, @"path",
        [NSNumber numberWithUnsignedLongLong:size], @"size", model, @"model", nil];
}
@end

NSString *LIPlainName(NSString *name) {
    // The name becomes one field of a record that colons and commas divide.
    NSArray *words = [(name ?: @"") componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@":,\n\r\t "]];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *word in words) if ([word length]) [kept addObject:word];
    return [kept componentsJoinedByString:@" "];
}

BOOL LILoginIsValid(NSString *login, NSSet *taken) {
    NSUInteger length = [login length];
    if (!length || length > 31 || [taken containsObject:login]) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [login characterAtIndex:i];
        BOOL letter = c >= 'a' && c <= 'z', digit = c >= '0' && c <= '9';
        if (!(letter || (i && digit))) return NO;
    }
    return YES;
}

NSString *LILoginFromName(NSString *name, NSSet *taken) {
    // The first name, in plain letters: "Zoë Müller" signs in as "zoe".
    NSString *first = [[LITrim(name) componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]] objectAtIndex:0];
    NSString *plain = [[first decomposedStringWithCanonicalMapping] lowercaseString];
    NSMutableString *login = [NSMutableString string];
    for (NSUInteger i = 0; i < [plain length] && [login length] < 24; i++) {
        unichar c = [plain characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || ([login length] && c >= '0' && c <= '9'))
            [login appendFormat:@"%c", (char)c];
    }
    if (LILoginIsValid(login, taken)) return login;
    // A name in another script, or one the system already uses.
    return LILoginIsValid(@"user", taken) ? @"user" : @"owner";
}

NSSet *LILoginsTaken(NSString *passwd, NSString *group) {
    NSMutableSet *taken = [NSMutableSet setWithObjects:@"root", @"live", nil];
    for (NSString *table in [NSArray arrayWithObjects:passwd ?: @"", group ?: @"", nil]) {
        for (NSString *line in [table componentsSeparatedByString:@"\n"]) {
            NSString *entry = [[line componentsSeparatedByString:@":"] objectAtIndex:0];
            if ([entry length]) [taken addObject:entry];
        }
    }
    return taken;
}

NSString *LIComputerName(NSString *login, NSString *chassis) {
    // SMBIOS chassis types: portables are 8-10, 14, 30-32. Desktops are 3-7, 13, 15, 35.
    NSInteger type = [chassis integerValue];
    NSString *kind = @"computer";
    if ((type >= 8 && type <= 10) || type == 14 || (type >= 30 && type <= 32)) kind = @"laptop";
    else if ((type >= 3 && type <= 7) || type == 13 || type == 15 || type == 35) kind = @"desktop";
    return [NSString stringWithFormat:@"%@-%@", [login length] ? login : @"lumenstep", kind];
}

BOOL LIPasswordIsValid(NSString *password) {
    return [password length] >= 8 && [password rangeOfString:@"\n"].location == NSNotFound
        && [password rangeOfString:@"\r"].location == NSNotFound;
}

@implementation LIChoice
- (void)dealloc { [key release]; [title release]; [note release]; [terms release]; [group release]; [super dealloc]; }
- (NSComparisonResult)compareForList:(LIChoice *)other {
    NSComparisonResult order = [title localizedCaseInsensitiveCompare:other->title];
    return order ? order : [key compare:other->key];
}
@end

static LIChoice *LIMakeChoice(NSString *key, NSString *title, NSString *note, NSString *terms) {
    LIChoice *choice = [[LIChoice new] autorelease];
    choice->key = [key copy]; choice->title = [title copy];
    choice->note = [note copy]; choice->terms = [terms copy];
    return choice;
}

NSArray *LILanguages(void) {
    NSMutableArray *found = [NSMutableArray array];
    NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:LIResourceDirectory() error:NULL];
    for (NSString *entry in [entries sortedArrayUsingSelector:@selector(compare:)]) {
        if (![[entry pathExtension] isEqual:@"lproj"]) continue;
        NSString *name = [entry stringByDeletingPathExtension];
        NSDictionary *table = LIStrings(name);
        NSString *title = [table objectForKey:@"language.name"], *locale = [table objectForKey:@"language.locale"];
        if (![title length] || ![locale length]) continue;
        LIChoice *choice = LIMakeChoice(name, title, nil, name);
        choice->group = [locale copy];
        if ([name isEqual:@"English"]) [found insertObject:choice atIndex:0];
        else [found addObject:choice];
    }
    return found;
}

NSArray *LIKeyboards(NSString *list) {
    NSMutableArray *found = [NSMutableArray array];
    NSString *section = nil;
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    for (NSString *raw in [list componentsSeparatedByString:@"\n"]) {
        NSString *line = LITrim(raw);
        if (![line length]) continue;
        if ([line hasPrefix:@"!"]) { section = LITrim([line substringFromIndex:1]); continue; }
        NSRange gap = [line rangeOfCharacterFromSet:space];
        if (gap.location == NSNotFound) continue;
        NSString *code = [line substringToIndex:gap.location];
        NSString *rest = LITrim([line substringFromIndex:gap.location]);
        if ([section isEqual:@"layout"]) {
            // "custom" is a placeholder for a layout someone writes themselves.
            if (![code isEqual:@"custom"]) [found addObject:LIMakeChoice(code, rest, nil, code)];
        } else if ([section isEqual:@"variant"]) {
            NSRange colon = [rest rangeOfString:@":"];
            if (colon.location == NSNotFound) continue;
            NSString *layout = LITrim([rest substringToIndex:colon.location]);
            NSString *title = LITrim([rest substringFromIndex:NSMaxRange(colon)]);
            if ([layout isEqual:@"custom"] || ![title length]) continue;
            [found addObject:LIMakeChoice([NSString stringWithFormat:@"%@:%@", layout, code], title, nil, layout)];
        }
    }
    [found sortUsingSelector:@selector(compareForList:)];
    return found;
}

void LIKeyboardParts(NSString *key, NSString **layout, NSString **variant) {
    NSRange colon = [key rangeOfString:@":"];
    *layout = colon.location == NSNotFound ? key : [key substringToIndex:colon.location];
    *variant = colon.location == NSNotFound ? @"" : [key substringFromIndex:NSMaxRange(colon)];
}

NSArray *LIPlaces(NSString *zones, NSString *countries) {
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (NSString *line in [countries componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"#"]) continue;
        NSArray *fields = [line componentsSeparatedByString:@"\t"];
        if ([fields count] >= 2) [names setObject:[fields objectAtIndex:1] forKey:[fields objectAtIndex:0]];
    }
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *line in [zones componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"#"]) continue;
        NSArray *fields = [line componentsSeparatedByString:@"\t"];
        if ([fields count] < 3) continue;
        NSString *zone = LITrim([fields objectAtIndex:2]);
        NSString *code = [fields objectAtIndex:0];
        NSString *country = [names objectForKey:code] ?: @"";
        NSString *city = [[[zone componentsSeparatedByString:@"/"] lastObject]
            stringByReplacingOccurrencesOfString:@"_" withString:@" "];
        NSString *comment = [fields count] > 3 ? [fields objectAtIndex:3] : @"";
        if (![zone length] || ![city length]) continue;
        LIChoice *place = LIMakeChoice(zone, city, country,
            [NSString stringWithFormat:@"%@ %@", comment, [zone stringByReplacingOccurrencesOfString:@"_" withString:@" "]]);
        place->group = [code copy];
        [found addObject:place];
    }
    [found sortUsingSelector:@selector(compareForList:)];
    return found;
}

NSString *LIPlaceForKeyboard(NSArray *places, NSString *keyboard) {
    NSString *layout, *variant;
    LIKeyboardParts(keyboard ?: @"", &layout, &variant);
    NSString *code = [layout uppercaseString], *only = nil;
    for (LIChoice *place in places) {
        if (![place->group isEqual:code]) continue;
        if (only) return nil;
        only = place->key;
    }
    return only;
}

@implementation LIAnswers
- (void)dealloc {
    [language release]; [keyboard release]; [place release]; [name release]; [login release];
    [computer release]; [password release]; [drive release];
    [super dealloc];
}
- (NSDictionary *)request {
    NSString *full = LIPlainName(name);
    if (!drive || ![full length] || ![login length] || !LIPasswordIsValid(password)
        || ![place length] || ![keyboard length]) return nil;
    NSString *layout, *variant;
    LIKeyboardParts(keyboard, &layout, &variant);
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"install", @"action",
        @"erase", @"mode",
        [drive identity], @"drive",
        [NSDictionary dictionaryWithObjectsAndKeys:full, @"name", login, @"login",
            [computer length] ? computer : LIComputerName(login, nil), @"computer", password, @"password", nil], @"user",
        place, @"timezone",
        [language length] ? language : @"en_US.UTF-8", @"language",
        [NSDictionary dictionaryWithObjectsAndKeys:layout, @"layout", variant, @"variant", nil], @"keyboard",
        nil];
}
@end

@implementation LIStop
- (void)dealloc {
    [title release]; [message release]; [next release]; [primary release]; [identifier release];
    [super dealloc];
}
// Copy for a stop lives under its identifier: title, message and next.
+ (LIStop *)stop:(NSString *)identifier subject:(NSArray *)subject primary:(NSString *)primary probe:(BOOL)probe {
    LIStop *stop = [[LIStop new] autorelease];
    NSString *format = LIText([identifier stringByAppendingString:@".message"]);
    id first = [subject count] > 0 ? [subject objectAtIndex:0] : @"";
    id second = [subject count] > 1 ? [subject objectAtIndex:1] : @"";
    id third = [subject count] > 2 ? [subject objectAtIndex:2] : @"";
    stop->identifier = [identifier copy];
    stop->title = [LIText([identifier stringByAppendingString:@".title"]) copy];
    stop->message = [[NSString alloc] initWithFormat:format, first, second, third];
    stop->next = [LIText([identifier stringByAppendingString:@".next"]) copy];
    stop->primary = [primary copy];
    stop->retriesProbe = probe;
    return stop;
}
+ (LIStop *)stopForProbeFailure:(NSString *)code {
    if ([code isEqual:@"not-live"]) return [self stop:@"stop.usb" subject:nil primary:nil probe:NO];
    if ([code isEqual:@"busy"]) return [self stop:@"stop.busy" subject:nil primary:LIText(@"action.checkAgain") probe:YES];
    return [self stop:@"stop.check" subject:nil primary:LIText(@"action.tryAgain") probe:YES];
}
+ (LIStop *)stopForDrives:(NSArray *)drives required:(unsigned long long)bytes {
    if ([LIDrive anyUsableIn:drives]) return nil;
    LIDrive *largest = [LIDrive largestIn:drives];
    if (!largest) return [self stop:@"stop.none" subject:nil primary:LIText(@"action.checkAgain") probe:YES];
    return [self stop:@"stop.small"
              subject:[NSArray arrayWithObjects:LISize(bytes), LISize(largest->size), largest->name, nil]
              primary:LIText(@"action.checkAgain") probe:YES];
}
+ (LIStop *)stopForInstallFailure:(NSString *)code drive:(LIDrive *)drive state:(NSString *)state {
    NSArray *subject = [NSArray arrayWithObject:drive ? drive->name : LIText(@"drive.unnamed")];
    BOOL untouched = [state isEqual:@"untouched"];
    if (untouched && [code isEqual:@"drive-changed"])
        return [self stop:@"stop.changed" subject:subject primary:LIText(@"stop.changed.choose") probe:YES];
    // The engine refused because an earlier installation still holds the drives.
    if (untouched && [code isEqual:@"busy"]) return [self stopForProbeFailure:code];
    // Never promise more than the engine knows.
    NSString *page = untouched ? @"stop.before" : [state isEqual:@"changed"] ? @"stop.failed" : @"stop.unknown";
    return [self stop:page subject:subject primary:LIText(@"action.tryAgain") probe:YES];
}
@end

static id LIScrub(id value) {
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for (NSString *key in value) {
            if ([key isEqual:@"serial"] || [key isEqual:@"password"]) continue;
            [copy setObject:LIScrub([value objectForKey:key]) forKey:key];
        }
        return copy;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *copy = [NSMutableArray array];
        for (id item in value) [copy addObject:LIScrub(item)];
        return copy;
    }
    return value;
}

NSString *LIDetails(NSDictionary *probe, NSArray *events, NSString *engineLog) {
    NSMutableString *text = [NSMutableString stringWithString:@"LumenStep install details\n\n"];
    [text appendString:@"This report has no passwords and no drive serial numbers.\n\n"];
    [text appendString:@"What the installer saw\n"];
    for (id event in events) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:LIScrub(event) options:0 error:NULL];
        if (data) [text appendFormat:@"%@\n",
            [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]];
    }
    if (probe) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:LIScrub(probe)
                                                      options:NSJSONWritingPrettyPrinted error:NULL];
        if (data) [text appendFormat:@"\nDrives\n%@\n",
            [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]];
    }
    if ([engineLog length]) [text appendFormat:@"\nEngine log\n%@\n", engineLog];
    return text;
}
