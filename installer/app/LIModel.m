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

static BOOL LIFlag(NSDictionary *record, NSString *key) {
    id value = [record objectForKey:key];
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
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

@interface LIStop (Building)
+ (LIStop *)shareStop:(NSString *)identifier subject:(NSArray *)subject;
@end

@implementation LIDrive
- (void)dealloc {
    [path release]; [model release]; [name release]; [title release]; [contents release]; [systems release];
    [layout release]; [volumes release];
    [super dealloc];
}
- (id)initWithReport:(NSDictionary *)report required:(unsigned long long)needed {
    if (!(self = [super init])) return nil;
    required = needed;
    layout = [LIString([report objectForKey:@"layout"]) copy];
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
    // A virtual machine's own kind of drive has no maker or model, only a
    // hardware code and the system's name for it.
    if ([path hasPrefix:@"/dev/vd"]) label = LIText(@"drive.virtual");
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

    // Volumes in a form only Linux uses, and whether the drive starts a system
    // of its own: not Windows, and not only the program any drive may carry.
    NSSet *linuxKinds = [NSSet setWithObjects:@"btrfs", @"xfs", @"ext2", @"ext3", @"ext4", @"f2fs", @"linuxswap",
        @"luks", @"luks2", @"lvm2 pv", nil];
    NSSet *anyones = [NSSet setWithObjects:@"boot", @"microsoft", nil];
    BOOL linuxVolumes = NO, starts = NO;
    NSMutableArray *reported = [NSMutableArray array];
    id listedVolumes = [report objectForKey:@"volumes"];
    for (NSDictionary *volume in [listedVolumes isKindOfClass:[NSArray class]] ? listedVolumes : nil) {
        if (![volume isKindOfClass:[NSDictionary class]]) continue;
        [reported addObject:volume];
        hasVolumes = YES;
        NSString *kind = LIString([volume objectForKey:@"kind"]);
        if ([linuxKinds containsObject:[kind lowercaseString]]) linuxVolumes = YES;
        id starters = LIFlag(volume, @"startup") ? [volume objectForKey:@"starts"] : nil;
        for (id starter in [starters isKindOfClass:[NSArray class]] ? starters : nil) {
            if (![anyones containsObject:[LIString(starter) lowercaseString]]) starts = YES;
        }
        if ([[volume objectForKey:@"locked"] boolValue]) { locked = YES; continue; }
        // Space the computer keeps for itself is not somebody's files.
        if ([kind isEqual:@"linuxswap"] || [[volume objectForKey:@"startup"] boolValue]) continue;
        long long used = [volume objectForKey:@"used"] ? LINumber([volume objectForKey:@"used"]) : -1;
        if (used < 0) unreadable = YES;
        else files += used;
    }
    // A Linux that keeps itself where a look from outside cannot name it (in
    // a part of a Btrfs volume, or behind a password) is still a system that
    // erasing the drive would take: the drive starts something, and holds
    // volumes only Linux uses. It gets no name beyond that.
    if (![found count] && linuxVolumes && starts) [found addObject:@"Linux"];
    systems = [found copy];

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
    volumes = [reported copy];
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
    // A system that is asleep remembers every drive it had open, so one
    // sleeping anywhere counts for all of them.
    BOOL windows = NO, others = NO;
    for (LIDrive *drive in drives) {
        for (NSDictionary *volume in drive->volumes) {
            if (!LIFlag(volume, @"asleep")) continue;
            if ([LIString([volume objectForKey:@"kind"]) isEqual:@"ntfs"]) windows = YES;
            else others = YES;
        }
    }
    for (LIDrive *drive in drives) { drive->windowsAsleep = windows; drive->linuxAsleep = others; }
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
    [computer release]; [password release]; [drive release]; [share release];
    [super dealloc];
}
- (NSDictionary *)request {
    NSString *full = LIPlainName(name);
    if (!drive || ![full length] || ![login length] || !LIPasswordIsValid(password)
        || ![place length] || ![keyboard length]) return nil;
    NSString *layout, *variant;
    LIKeyboardParts(keyboard, &layout, &variant);
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"install", @"action",
        @"erase", @"mode",
        [drive identity], @"drive",
        [NSDictionary dictionaryWithObjectsAndKeys:full, @"name", login, @"login",
            [computer length] ? computer : LIComputerName(login, nil), @"computer", password, @"password", nil], @"user",
        place, @"timezone",
        [language length] ? language : @"en_US.UTF-8", @"language",
        [NSDictionary dictionaryWithObjectsAndKeys:layout, @"layout", variant, @"variant", nil], @"keyboard",
        nil];
    if (share) {
        // The engine checks the volume and the bounds again before it changes anything.
        if (![share->volume length] || share->keep < share->least || share->keep > share->most) return nil;
        [request setObject:@"beside" forKey:@"mode"];
        [request setObject:[NSDictionary dictionaryWithObjectsAndKeys:share->volume, @"volume",
            [NSNumber numberWithUnsignedLongLong:share->keep], @"keep", nil] forKey:@"beside"];
    }
    return request;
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
    stop->title = [[NSString alloc] initWithFormat:LIText([identifier stringByAppendingString:@".title"]), first];
    stop->message = [[NSString alloc] initWithFormat:format, first, second, third];
    stop->next = [[NSString alloc] initWithFormat:LIText([identifier stringByAppendingString:@".next"]), first];
    stop->primary = [primary copy];
    stop->retriesProbe = probe;
    return stop;
}
// The drive can still be used another way, so the page offers the way back
// beside checking again.
+ (LIStop *)shareStop:(NSString *)identifier subject:(NSArray *)subject {
    LIStop *stop = [self stop:identifier subject:subject primary:LIText(@"action.checkAgain") probe:YES];
    stop->choosesAgain = YES;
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
+ (LIStop *)stopForInstallFailure:(NSString *)code drive:(LIDrive *)drive share:(LIShare *)share
                            state:(NSString *)state {
    if (!share) return [self stopForInstallFailure:code drive:drive state:state];
    NSArray *system = [NSArray arrayWithObject:share->system];
    BOOL windows = [share->system hasPrefix:@"Windows"];
    if ([state isEqual:@"untouched"]) {
        // The engine's last look found what the first check did not.
        if ([code isEqual:@"asleep"])
            return [self shareStop:windows ? @"stop.asleepWindows" : @"stop.asleep" subject:system];
        if ([code isEqual:@"unclean"])
            return [self shareStop:windows ? @"stop.uncleanWindows" : @"stop.unclean" subject:system];
        if ([code isEqual:@"cannot-share"]) return [self shareStop:@"stop.layout" subject:system];
    }
    if ([state isEqual:@"changed"])
        return [self stop:@"stop.failedBeside"
                  subject:[NSArray arrayWithObjects:share->system, drive ? drive->name : LIText(@"drive.unnamed"), nil]
                  primary:LIText(@"action.tryAgain") probe:YES];
    return [self stopForInstallFailure:code drive:drive state:state];
}
@end

static const unsigned long long LIGigabyte = 1000000000ULL;
// The room one startup volume must still have for a second system.
static const long long LIStartupRoom = 32LL << 20;

@implementation LIShare
- (void)dealloc { [volume release]; [system release]; [super dealloc]; }
- (unsigned long long)room { return size - keep; }
// LumenStep's part of the space the other system is not using.
- (unsigned long long)keepFor:(NSString *)key {
    double part = [key isEqual:@"more"] ? 0.75 : [key isEqual:@"less"] ? 0.25 : 0.5;
    double wanted = (double)size - ((double)size - (double)used) * part;
    // Whole gigabytes read better, as long as they stay inside the bounds.
    unsigned long long whole = (unsigned long long)llround(wanted / LIGigabyte) * LIGigabyte;
    return MIN(most, MAX(least, whole));
}
- (NSArray *)choices {
    NSMutableArray *found = [NSMutableArray array], *kept = [NSMutableArray array];
    for (NSString *key in [NSArray arrayWithObjects:@"even", @"more", @"less", nil]) {
        unsigned long long bytes = [self keepFor:key];
        BOOL repeat = NO;
        for (NSNumber *other in kept) {
            unsigned long long value = [other unsignedLongLongValue];
            if ((value > bytes ? value - bytes : bytes - value) < 2 * LIGigabyte) repeat = YES;
        }
        if (repeat) continue;
        [kept addObject:[NSNumber numberWithUnsignedLongLong:bytes]];
        NSString *words = [key isEqual:@"more"] ? @"share.more" : [key isEqual:@"less"] ? @"share.less" : @"share.even";
        [found addObject:LIMakeChoice(key, LIFormat([words stringByAppendingString:@".title"], system),
            [self statementKeeping:bytes], nil)];
    }
    return found;
}
- (void)choose:(NSString *)key { keep = [self keepFor:key]; }
- (NSString *)chosen {
    for (LIChoice *choice in [self choices]) if ([self keepFor:choice->key] == keep) return choice->key;
    return @"even";
}
- (NSString *)statementKeeping:(unsigned long long)bytes {
    return LIFormat(@"share.detail", system, LISize(bytes), LISize(size - bytes));
}
@end

@implementation LIDrive (Sharing)
- (LIShare *)planShare:(LIStop **)stop {
    NSArray *all = [NSArray arrayWithObject:[systems count] ? LIJoin(systems) : LIText(@"drive.otherSystem")];
    NSMutableArray *homes = [NSMutableArray array], *startups = [NSMutableArray array];
    BOOL sealed = NO, bitlocker = NO, foreign = NO;
    for (NSDictionary *volume in volumes) {
        NSString *kind = [LIString([volume objectForKey:@"kind"]) lowercaseString];
        if (LIFlag(volume, @"locked")) {
            sealed = YES;
            if ([kind isEqual:@"bitlocker"]) bitlocker = YES;
            continue;
        }
        if (LIFlag(volume, @"startup")) { [startups addObject:volume]; continue; }
        BOOL windows = [kind isEqual:@"ntfs"] && LIFlag(volume, @"windows");
        BOOL other = !windows && [LIString([volume objectForKey:@"system"]) length];
        if (windows || (other && [kind isEqual:@"ext4"])) [homes addObject:volume];
        else if (other) foreign = YES;   // A system on a kind of volume LumenStep does not resize.
    }
    // The drive must be laid out the way every computer that starts like this one expects.
    if (![layout isEqual:@"gpt"]) { *stop = [LIStop shareStop:@"stop.layout" subject:all]; return nil; }
    if (![homes count]) {
        NSString *page = foreign || !sealed ? @"stop.layout" : bitlocker ? @"stop.locked" : @"stop.sealed";
        *stop = [LIStop shareStop:page subject:all];
        return nil;
    }
    if ([homes count] > 1 || foreign) { *stop = [LIStop shareStop:@"stop.several" subject:all]; return nil; }

    NSDictionary *home = [homes objectAtIndex:0];
    BOOL windows = LIFlag(home, @"windows");
    NSString *owner = windows ? @"Windows" : LISystemName(LIString([home objectForKey:@"system"]));
    for (NSString *found in systems) if (windows && [found hasPrefix:@"Windows"]) owner = found;
    NSArray *subject = [NSArray arrayWithObject:owner];
    if (LIFlag(home, @"unread")) { *stop = [LIStop shareStop:@"stop.layout" subject:subject]; return nil; }
    if (LIFlag(home, @"asleep") || (windows ? windowsAsleep : linuxAsleep)) {
        *stop = [LIStop shareStop:windows ? @"stop.asleepWindows" : @"stop.asleep" subject:subject];
        return nil;
    }
    if (LIFlag(home, @"unclean")) {
        *stop = [LIStop shareStop:windows ? @"stop.uncleanWindows" : @"stop.unclean" subject:subject];
        return nil;
    }

    long long total = LINumber([home objectForKey:@"size"]);
    long long inUse = [home objectForKey:@"used"] ? LINumber([home objectForKey:@"used"]) : -1;
    long long least = LINumber([home objectForKey:@"keepAtLeast"]), most = LINumber([home objectForKey:@"keepAtMost"]);
    if (!LIFlag(home, @"shrinks") || inUse < 0 || least <= 0 || least > most || most >= total) {
        // The engine wants this much unused: LumenStep's own need, a margin,
        // and a tenth more than the other system uses today.
        long long need = (long long)required + (26LL << 30) / 10 + inUse / 10;
        if (inUse >= 0 && total - inUse < need) {
            *stop = [LIStop shareStop:@"stop.room" subject:[NSArray arrayWithObjects:owner,
                LISize((unsigned long long)MAX(0, total - inUse)), LISize((unsigned long long)need), nil]];
        } else {
            *stop = [LIStop shareStop:@"stop.layout" subject:subject];
        }
        return nil;
    }

    // Both systems start from the one startup volume the drive already has.
    NSDictionary *startup = [startups count] == 1 ? [startups objectAtIndex:0] : nil;
    id starts = [startup objectForKey:@"starts"];
    if (!startup || LIFlag(startup, @"unread") || ![starts isKindOfClass:[NSArray class]]
        || ![startup objectForKey:@"free"] || LINumber([startup objectForKey:@"free"]) < LIStartupRoom) {
        *stop = [LIStop shareStop:@"stop.layout" subject:subject];
        return nil;
    }
    for (id entry in starts) {
        // LumenStep starts through Debian's signed programs, under Debian's name.
        if ([[LIString(entry) lowercaseString] isEqual:@"debian"]) {
            *stop = [LIStop shareStop:@"stop.sameStart" subject:subject];
            return nil;
        }
    }

    LIShare *share = [[LIShare new] autorelease];
    share->volume = [LIString([home objectForKey:@"path"]) copy];
    share->system = [owner copy];
    share->size = (unsigned long long)total;
    share->used = (unsigned long long)inUse;
    share->least = (unsigned long long)least;
    share->most = (unsigned long long)most;
    [share choose:@"even"];
    return share;
}
- (LIShare *)shareOrStop:(LIStop **)why {
    LIStop *stop = nil;
    LIShare *share = [self planShare:&stop];
    if (why) *why = share ? nil : stop;
    return share;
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
