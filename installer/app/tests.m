// SPDX-License-Identifier: GPL-2.0-or-later
// The installer's decisions, checked without a display or a drive: how drives
// are named and ordered, when the flow must stop, what the account becomes and
// exactly what is sent to the engine. Run by installer/app/unit-test.
#import "LIModel.h"
#import <unistd.h>

static int failures;

#define CHECK(condition) do { \
    if (!(condition)) { failures++; fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); } \
} while (0)

#define SAME(actual, expected) do { \
    id a_ = (actual), e_ = (expected); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { \
        failures++; \
        fprintf(stderr, "%s:%d: %s is \"%s\", expected \"%s\"\n", __FILE__, __LINE__, #actual, \
            [[a_ description] UTF8String], [[e_ description] UTF8String]); \
    } \
} while (0)

// Sizes hold a no-break space. Expectations read better with a plain one.
static NSString *Plain(NSString *text) {
    return [text stringByReplacingOccurrencesOfString:@"\u00a0" withString:@" "];
}

static NSDictionary *Volume(NSString *kind, long long used, BOOL startup, BOOL locked) {
    return [NSDictionary dictionaryWithObjectsAndKeys:kind, @"kind",
        [NSNumber numberWithLongLong:used], @"used",
        [NSNumber numberWithBool:startup], @"startup", [NSNumber numberWithBool:locked], @"locked", nil];
}

static NSDictionary *Drive(NSString *path, NSString *vendor, NSString *model, unsigned long long size,
                           NSString *connection, NSArray *systems, NSArray *volumes) {
    return [NSDictionary dictionaryWithObjectsAndKeys:path, @"path", vendor, @"vendor", model, @"model",
        [NSNumber numberWithUnsignedLongLong:size], @"size", connection, @"connection",
        @"S4EWNX0R123456", @"serial", systems ?: [NSArray array], @"systems", volumes ?: [NSArray array], @"volumes", nil];
}

static NSDictionary *Probe(NSArray *drives) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"probe", @"event",
        [NSNumber numberWithUnsignedLongLong:24ULL << 30], @"requiredBytes", drives, @"drives", nil];
}

static LIDrive *Only(NSDictionary *report) {
    NSArray *drives = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObject:report])];
    return [drives count] == 1 ? [drives objectAtIndex:0] : nil;
}

static void TestSizes(void) {
    SAME(Plain(LISize(0)), @"0 MB");
    SAME(Plain(LISize(999)), @"1 MB");
    SAME(Plain(LISize(16000000000ULL)), @"16 GB");
    SAME(Plain(LISize(24ULL << 30)), @"26 GB");
    SAME(Plain(LISize(7980000000ULL)), @"8 GB");
    SAME(Plain(LISize(500107862016ULL)), @"500 GB");
    SAME(Plain(LISize(999600000000ULL)), @"1 TB");
    SAME(Plain(LISize(1500000000000ULL)), @"1.5 TB");
    SAME(Plain(LISize(2000398934016ULL)), @"2 TB");
    // The number never parts from its unit at the end of a line.
    CHECK([LISize(500107862016ULL) rangeOfString:@" "].location == NSNotFound);
}

static void TestDrives(void) {
    NSArray *windows = [NSArray arrayWithObjects:Volume(@"fat32", 30 << 20, YES, NO),
        Volume(@"ntfs", 212000000000LL, NO, NO), nil];
    LIDrive *drive = Only(Drive(@"/dev/nvme0n1", @"NVMe", @"Samsung SSD 980 PRO 500GB", 500107862016ULL, @"internal",
        [NSArray arrayWithObjects:@"Windows Boot Manager", @"Windows 11", nil], windows));
    SAME(drive->name, @"Samsung SSD 980 PRO");
    SAME(Plain(drive->title), @"Samsung SSD 980 PRO · 500 GB");
    // The size stays whole when a narrow window wraps the title.
    CHECK([drive->title hasSuffix:@"·\u00a0500\u00a0GB"]);
    SAME(drive->systems, [NSArray arrayWithObject:@"Windows 11"]);
    SAME(Plain(drive->contents), @"Has Windows 11 and about 212 GB of files.");
    SAME([drive eraseStatement],
        @"Everything on this drive will be permanently erased: Windows 11, apps, photos and documents.");
    SAME([drive identity], ([NSDictionary dictionaryWithObjectsAndKeys:@"/dev/nvme0n1", @"path",
        [NSNumber numberWithUnsignedLongLong:500107862016ULL], @"size", @"Samsung SSD 980 PRO 500GB", @"model", nil]));

    drive = Only(Drive(@"/dev/sda", @"ATA", @"WDC WD20EZAZ-00L9GB0", 2000398934016ULL, @"internal", nil,
        [NSArray arrayWithObjects:Volume(@"ext4", 804000000000LL, NO, NO), Volume(@"linuxswap", 8LL << 30, NO, NO), nil]));
    SAME(Plain(drive->title), @"WDC WD20EZAZ-00L9GB0 · 2 TB");
    SAME(Plain(drive->contents), @"Has about 804 GB of files.");
    SAME(Plain([drive eraseStatement]),
        @"Everything on this drive will be permanently erased, including about 804 GB of files.");

    drive = Only(Drive(@"/dev/sdb", @"SanDisk", @"Ultra", 64000000000ULL, @"usb", nil, nil));
    SAME(drive->name, @"SanDisk Ultra");
    SAME(drive->contents, @"This drive is empty. Connected by USB.");
    SAME([drive eraseStatement], @"This drive looks empty. Anything that is on it will be permanently erased.");

    drive = Only(Drive(@"/dev/sdc", @"", @"", 64000000000ULL, @"internal",
        [NSArray arrayWithObject:@"Debian GNU/Linux 13 (trixie)"], nil));
    SAME(drive->name, @"Drive");
    SAME(drive->contents, @"Has Debian GNU/Linux 13.");

    drive = Only(Drive(@"/dev/sdd", @"ATA", @"Samsung SSD 990 EVO 1TB", 1000204886016ULL, @"internal", nil,
        [NSArray arrayWithObject:Volume(@"luks", -1, NO, YES)]));
    SAME(drive->contents, @"This drive is locked with a password, so LumenStep can't tell what's on it.");
    CHECK([[drive eraseStatement] rangeOfString:@"check that it's the right one"].location != NSNotFound);

    drive = Only(Drive(@"/dev/sde", @"ATA", @"KINGSTON SNV2S1000G", 1000204886016ULL, @"internal", nil,
        [NSArray arrayWithObject:Volume(@"unknown", -1, NO, NO)]));
    SAME(drive->contents, @"LumenStep can't tell what's on this drive.");
    CHECK([[drive eraseStatement] rangeOfString:@"can't tell what's on it"].location != NSNotFound);

    drive = Only(Drive(@"/dev/sdf", @"SanDisk", @"SanDisk Ultra", 16000000000ULL, @"usb", nil, nil));
    CHECK(drive->tooSmall);
    SAME(drive->name, @"SanDisk Ultra");
    SAME(Plain(drive->contents), @"Too small. LumenStep needs 26 GB.");

    // Usable before too small, built-in before USB, larger before smaller.
    NSArray *order = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObjects:
        Drive(@"/dev/sdf", @"", @"Tiny", 16000000000ULL, @"internal", nil, nil),
        Drive(@"/dev/sdb", @"", @"Stick", 128000000000ULL, @"usb", nil, nil),
        Drive(@"/dev/sda", @"", @"Small", 250000000000ULL, @"internal", nil, nil),
        Drive(@"/dev/nvme0n1", @"", @"Large", 500000000000ULL, @"internal", nil, nil),
        Drive(@"", @"", @"Nameless", 500000000000ULL, @"internal", nil, nil),
        Drive(@"/dev/sdz", @"", @"Absent", 0, @"internal", nil, nil), nil])];
    NSMutableArray *paths = [NSMutableArray array];
    for (LIDrive *each in order) [paths addObject:each->path];
    SAME(paths, ([NSArray arrayWithObjects:@"/dev/nvme0n1", @"/dev/sda", @"/dev/sdb", @"/dev/sdf", nil]));
    SAME([LIDrive largestIn:order]->path, @"/dev/nvme0n1");
    CHECK([LIDrive anyUsableIn:order]);
    CHECK(![LIDrive drivesFromProbe:nil].count);
    CHECK(![LIDrive drivesFromProbe:[NSDictionary dictionaryWithObject:@"oops" forKey:@"drives"]].count);
}

static void Complete(LIStop *stop, NSString *identifier) {
    SAME(stop->identifier, identifier);
    CHECK([stop->title length] && ![stop->title hasPrefix:@"stop."]);
    CHECK([stop->message length] && ![stop->message hasPrefix:@"stop."]);
    CHECK([stop->next length] && ![stop->next hasPrefix:@"stop."]);
    CHECK([stop->message rangeOfString:@"%@"].location == NSNotFound);
}

static void TestStops(void) {
    unsigned long long required = 24ULL << 30;
    LIStop *stop = [LIStop stopForDrives:[NSArray array] required:required];
    Complete(stop, @"stop.none");
    CHECK(stop->retriesProbe && [stop->primary length]);

    NSArray *small = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObject:
        Drive(@"/dev/sdf", @"SanDisk", @"Ultra", 16000000000ULL, @"usb", nil, nil)])];
    stop = [LIStop stopForDrives:small required:required];
    Complete(stop, @"stop.small");
    SAME(Plain(stop->message), @"LumenStep needs 26 GB. The largest drive here is 16 GB (SanDisk Ultra).");

    NSArray *fine = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObject:
        Drive(@"/dev/sda", @"", @"Disk", 64000000000ULL, @"internal", nil, nil)])];
    CHECK([LIStop stopForDrives:fine required:required] == nil);

    stop = [LIStop stopForProbeFailure:@"not-live"];
    Complete(stop, @"stop.usb");
    // Nothing here can be retried from the installed system.
    CHECK(!stop->retriesProbe && stop->primary == nil);
    stop = [LIStop stopForProbeFailure:@"engine"];
    Complete(stop, @"stop.check");
    CHECK(stop->retriesProbe);
    Complete([LIStop stopForProbeFailure:nil], @"stop.check");
    // An earlier installation that is still running is never joined by a second.
    stop = [LIStop stopForProbeFailure:@"busy"];
    Complete(stop, @"stop.busy");
    CHECK(stop->retriesProbe);
    Complete([LIStop stopForInstallFailure:@"busy" drive:nil state:@"untouched"], @"stop.busy");

    LIDrive *drive = [fine objectAtIndex:0];
    stop = [LIStop stopForInstallFailure:@"drive-changed" drive:drive state:@"untouched"];
    Complete(stop, @"stop.changed");
    CHECK([stop->message hasPrefix:@"Disk isn't the same"]);
    stop = [LIStop stopForInstallFailure:@"bad-request" drive:drive state:@"untouched"];
    Complete(stop, @"stop.before");
    CHECK([stop->message rangeOfString:@"Nothing on your drive was changed"].location != NSNotFound);
    stop = [LIStop stopForInstallFailure:@"install-failed" drive:drive state:@"changed"];
    Complete(stop, @"stop.failed");
    // Once the drive is erased, the page must not claim otherwise.
    CHECK([stop->message rangeOfString:@"already been erased"].location != NSNotFound);
    CHECK([stop->message rangeOfString:@"Nothing"].location == NSNotFound);
    Complete([LIStop stopForInstallFailure:@"engine" drive:nil state:@"changed"], @"stop.failed");
    // "Nothing was changed" is a promise. Only the engine's own word earns it:
    // not a missing answer, not a new answer, and not a reassuring code.
    NSString *code, *state;
    NSEnumerator *codes = [[NSArray arrayWithObjects:@"engine", @"install-failed", @"drive-changed", @"busy", nil] objectEnumerator];
    while ((code = [codes nextObject])) {
        NSEnumerator *states = [[NSArray arrayWithObjects:@"unknown", @"", @"later", nil] objectEnumerator];
        while ((state = [states nextObject])) {
            stop = [LIStop stopForInstallFailure:code drive:drive state:state];
            Complete(stop, @"stop.unknown");
            CHECK([stop->message rangeOfString:@"Nothing"].location == NSNotFound);
            CHECK([stop->message rangeOfString:@"may already have been changed"].location != NSNotFound);
        }
        Complete([LIStop stopForInstallFailure:code drive:drive state:nil], @"stop.unknown");
    }
}

static void TestAccount(void) {
    NSSet *taken = LILoginsTaken(@"root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1::/:/usr/sbin/nologin\n",
                                 @"sudo:x:27:\nusers:x:100:\n");
    CHECK([taken containsObject:@"daemon"] && [taken containsObject:@"sudo"] && [taken containsObject:@"live"]);
    SAME(LILoginFromName(@"Maya Lin", taken), @"maya");
    SAME(LILoginFromName(@"  Zoë Müller ", taken), @"zoe");
    SAME(LILoginFromName(@"R2-D2", taken), @"r2d2");
    SAME(LILoginFromName(@"3PO", taken), @"po");
    SAME(LILoginFromName(@"李雷", taken), @"user");
    SAME(LILoginFromName(@"Root", taken), @"user");
    SAME(LILoginFromName(@"", taken), @"user");
    SAME(LILoginFromName(@"Users", [taken setByAddingObject:@"user"]), @"owner");
    CHECK(LILoginIsValid(@"maya", taken));
    CHECK(LILoginIsValid(@"a1", taken));
    CHECK(!LILoginIsValid(@"Maya", taken));
    CHECK(!LILoginIsValid(@"1abc", taken));
    CHECK(!LILoginIsValid(@"ma-ya", taken));
    CHECK(!LILoginIsValid(@"ma ya", taken));
    CHECK(!LILoginIsValid(@"", taken));
    CHECK(!LILoginIsValid(@"root", taken));
    CHECK(!LILoginIsValid(@"sudo", taken));
    CHECK(LILoginIsValid(@"abcdefghijklmnopqrstuvwxyz01234", taken));
    CHECK(!LILoginIsValid(@"abcdefghijklmnopqrstuvwxyz012345", taken));

    SAME(LIPlainName(@"  Lin,  Maya: the\tfirst\n"), @"Lin Maya the first");
    SAME(LIPlainName(nil), @"");
    SAME(LIComputerName(@"maya", @"10"), @"maya-laptop");
    SAME(LIComputerName(@"maya", @"3\n"), @"maya-desktop");
    SAME(LIComputerName(@"maya", @"1"), @"maya-computer");
    SAME(LIComputerName(@"", nil), @"lumenstep-computer");

    CHECK(LIPasswordIsValid(@"correct horse"));
    CHECK(!LIPasswordIsValid(@"short"));
    CHECK(!LIPasswordIsValid(@"line\nbreak here"));
    CHECK(!LIPasswordIsValid(nil));
}

static void TestChoices(void) {
    NSString *list = @"! model\n  pc105  Generic 105-key PC\n\n! layout\n  us  English (US)\n  de  German\n"
        @"  custom  A user-defined custom Layout\n\n! variant\n  dvorak  us: English (Dvorak)\n"
        @"  nodeadkeys  de: German (no dead keys)\n  broken  no colon here\n\n! option\n  grp  Switching\n";
    NSArray *keyboards = LIKeyboards(list);
    NSMutableArray *keys = [NSMutableArray array];
    for (LIChoice *choice in keyboards) [keys addObject:choice->key];
    SAME(keys, ([NSArray arrayWithObjects:@"us:dvorak", @"us", @"de", @"de:nodeadkeys", nil]));
    NSString *layout, *variant;
    LIKeyboardParts(@"us:dvorak", &layout, &variant);
    SAME(layout, @"us"); SAME(variant, @"dvorak");
    LIKeyboardParts(@"de", &layout, &variant);
    SAME(layout, @"de"); SAME(variant, @"");

    NSString *countries = @"# comment\nFR\tFrance\nDE\tGermany\nUS\tUnited States\n";
    NSString *zones = @"# comment\nFR\t+4852+00220\tEurope/Paris\nDE\t+5230+01322\tEurope/Berlin\tmost of Germany\n"
        @"DE\t+4742+00841\tEurope/Busingen\tBusingen\nUS\t+404251-0740023\tAmerica/New_York\tEastern (most areas)\n"
        @"US\t+415100-0873900\tAmerica/Chicago\tCentral (most areas)\n";
    NSArray *places = LIPlaces(zones, countries);
    CHECK([places count] == 5);
    LIChoice *first = [places objectAtIndex:0];
    SAME(first->title, @"Berlin"); SAME(first->note, @"Germany"); SAME(first->key, @"Europe/Berlin");
    LIChoice *york = nil;
    for (LIChoice *place in places) if ([place->key isEqual:@"America/New_York"]) york = place;
    SAME(york->title, @"New York");
    CHECK([york->terms rangeOfString:@"Eastern"].location != NSNotFound);
    // A guess is only offered where one country keeps one time.
    SAME(LIPlaceForKeyboard(places, @"fr"), @"Europe/Paris");
    SAME(LIPlaceForKeyboard(places, @"fr:azerty"), @"Europe/Paris");
    CHECK(LIPlaceForKeyboard(places, @"us") == nil);
    CHECK(LIPlaceForKeyboard(places, @"de") == nil);
    CHECK(LIPlaceForKeyboard(places, @"xx") == nil);
    CHECK(LIPlaceForKeyboard(places, nil) == nil);
}

static LIAnswers *Answers(void) {
    LIAnswers *answers = [[LIAnswers new] autorelease];
    answers->drive = [Only(Drive(@"/dev/nvme0n1", @"NVMe", @"Samsung SSD 980 PRO 500GB", 500107862016ULL,
        @"internal", nil, nil)) retain];
    answers->name = @"Maya: Lin";
    answers->login = @"maya";
    answers->password = @"correct horse";
    answers->place = @"America/Chicago";
    answers->keyboard = @"us:dvorak";
    return answers;
}

static void TestRequest(void) {
    LIAnswers *answers = Answers();
    NSDictionary *request = [answers request];
    SAME([request objectForKey:@"action"], @"install");
    SAME([request objectForKey:@"mode"], @"erase");
    SAME([[request objectForKey:@"drive"] objectForKey:@"path"], @"/dev/nvme0n1");
    SAME([[request objectForKey:@"drive"] objectForKey:@"model"], @"Samsung SSD 980 PRO 500GB");
    SAME([[request objectForKey:@"user"] objectForKey:@"name"], @"Maya Lin");
    SAME([[request objectForKey:@"user"] objectForKey:@"login"], @"maya");
    SAME([[request objectForKey:@"user"] objectForKey:@"computer"], @"maya-computer");
    SAME([[request objectForKey:@"user"] objectForKey:@"password"], @"correct horse");
    SAME([request objectForKey:@"timezone"], @"America/Chicago");
    SAME([request objectForKey:@"language"], @"en_US.UTF-8");
    SAME([request objectForKey:@"keyboard"],
        ([NSDictionary dictionaryWithObjectsAndKeys:@"us", @"layout", @"dvorak", @"variant", nil]));
    CHECK([NSJSONSerialization isValidJSONObject:request]);

    // An answer that is missing or unusable means nothing is sent at all.
    answers = Answers(); [answers->drive release]; answers->drive = nil; CHECK([answers request] == nil);
    answers = Answers(); answers->name = @" ,: "; CHECK([answers request] == nil);
    answers = Answers(); answers->login = @""; CHECK([answers request] == nil);
    answers = Answers(); answers->password = @"short"; CHECK([answers request] == nil);
    answers = Answers(); answers->place = nil; CHECK([answers request] == nil);
    answers = Answers(); answers->keyboard = nil; CHECK([answers request] == nil);
}

static void TestDetails(void) {
    NSDictionary *probe = Probe([NSArray arrayWithObject:
        Drive(@"/dev/sda", @"ATA", @"WDC WD20EZAZ-00L9GB0", 2000398934016ULL, @"internal", nil, nil)]);
    NSDictionary *event = [NSDictionary dictionaryWithObjectsAndKeys:@"failed", @"event", @"install-failed", @"code",
        [NSDictionary dictionaryWithObjectsAndKeys:@"maya", @"login", @"correct horse", @"password", nil], @"user", nil];
    NSString *details = LIDetails(probe, [NSArray arrayWithObject:event], @"unpackfs: stopped");
    CHECK([details rangeOfString:@"WDC WD20EZAZ-00L9GB0"].location != NSNotFound);
    CHECK([details rangeOfString:@"install-failed"].location != NSNotFound);
    CHECK([details rangeOfString:@"unpackfs: stopped"].location != NSNotFound);
    CHECK([details rangeOfString:@"S4EWNX0R123456"].location == NSNotFound);
    CHECK([details rangeOfString:@"serial\""].location == NSNotFound);
    CHECK([details rangeOfString:@"correct horse"].location == NSNotFound);
    CHECK([details rangeOfString:@"password\""].location == NSNotFound);
    CHECK([LIDetails(nil, nil, nil) length] > 0);
}

static void TestLanguages(NSString *english) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"li-languages-%d", (int)getpid()]];
    [files removeItemAtPath:root error:NULL];
    NSDictionary *tables = [NSDictionary dictionaryWithObjectsAndKeys:
        @"\"language.name\" = \"Deutsch\";\n\"language.locale\" = \"de_DE.UTF-8\";\n"
        @"\"action.continue\" = \"Weiter\";\n", @"Deutsch",
        @"\"action.continue\" = \"Nameless\";\n", @"Broken",
        @"\"language.name\" = \"Fran\\U00E7ais\";\n\"language.locale\" = \"fr_FR.UTF-8\";\n", @"Francais", nil];
    for (NSString *name in tables) {
        NSString *folder = [root stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"lproj"]];
        [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        [[tables objectForKey:name] writeToFile:[folder stringByAppendingPathComponent:@"Localizable.strings"]
            atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    [files copyItemAtPath:english toPath:[root stringByAppendingPathComponent:@"English.lproj"] error:NULL];
    LISetResources(root);

    NSArray *languages = LILanguages();
    NSMutableArray *names = [NSMutableArray array], *locales = [NSMutableArray array];
    for (LIChoice *language in languages) { [names addObject:language->title]; [locales addObject:language->group]; }
    // English first. A folder that does not name its language is not offered.
    SAME(names, ([NSArray arrayWithObjects:@"English", @"Deutsch", @"Fran\u00e7ais", nil]));
    SAME(locales, ([NSArray arrayWithObjects:@"en_US.UTF-8", @"de_DE.UTF-8", @"fr_FR.UTF-8", nil]));
    // The locale is for the engine, not for reading.
    for (LIChoice *language in languages) CHECK(language->note == nil);

    SAME(LIText(@"action.continue"), @"Continue");
    LIUseLanguage(@"Deutsch");
    SAME(LIText(@"action.continue"), @"Weiter");
    SAME(LIText(@"action.back"), @"Back");
    SAME(LIText(@"no.such.key"), @"no.such.key");
    LIUseLanguage(@"English");
    SAME(LIText(@"action.continue"), @"Continue");
    [files removeItemAtPath:root error:NULL];
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (argc != 2) { fprintf(stderr, "usage: tests RESOURCES\n"); return 2; }
    NSString *resources = [NSString stringWithUTF8String:argv[1]];
    LISetResources(resources);
    CHECK(![LIText(@"welcome.title") isEqual:@"welcome.title"]);
    TestSizes();
    TestDrives();
    TestStops();
    TestAccount();
    TestChoices();
    TestRequest();
    TestDetails();
    TestLanguages([resources stringByAppendingPathComponent:@"English.lproj"]);
    [pool release];
    if (failures) { fprintf(stderr, "%d installer model checks failed\n", failures); return 1; }
    printf("Installer model passed\n");
    return 0;
}
