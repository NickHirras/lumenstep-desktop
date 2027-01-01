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

// What partition.conf asks for.
static const unsigned long long Required = 19971597926ULL;
static NSDictionary *Probe(NSArray *drives) {
    return [NSDictionary dictionaryWithObjectsAndKeys:@"probe", @"event",
        [NSNumber numberWithUnsignedLongLong:Required], @"requiredBytes", drives, @"drives", nil];
}

static LIDrive *Only(NSDictionary *report) {
    NSArray *drives = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObject:report])];
    return [drives count] == 1 ? [drives objectAtIndex:0] : nil;
}

static void TestSizes(void) {
    SAME(Plain(LISize(0)), @"0 MB");
    SAME(Plain(LISize(999)), @"1 MB");
    SAME(Plain(LISize(16000000000ULL)), @"16 GB");
    SAME(Plain(LISize(Required)), @"20 GB");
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
        @"Everything on this drive will be permanently erased, including Windows 11 and all apps, photos and documents.");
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
    SAME(drive->contents, @"This drive looks empty. Connected by USB.");
    SAME([drive eraseStatement], @"This drive looks empty. Anything that is on it will be permanently erased.");

    drive = Only(Drive(@"/dev/sdc", @"", @"", 64000000000ULL, @"internal",
        [NSArray arrayWithObject:@"Debian GNU/Linux 13 (trixie)"], nil));
    SAME(drive->name, @"Drive");
    SAME(drive->contents, @"Has Debian GNU/Linux 13.");

    drive = Only(Drive(@"/dev/sdd", @"ATA", @"Samsung SSD 990 EVO 1TB", 1000204886016ULL, @"internal", nil,
        [NSArray arrayWithObject:Volume(@"luks", -1, NO, YES)]));
    SAME(drive->contents, @"This drive is locked, so LumenStep can't see what's on it.");
    CHECK([[drive eraseStatement] rangeOfString:@"make sure this is the right drive"].location != NSNotFound);

    drive = Only(Drive(@"/dev/sde", @"ATA", @"KINGSTON SNV2S1000G", 1000204886016ULL, @"internal", nil,
        [NSArray arrayWithObject:Volume(@"unknown", -1, NO, NO)]));
    SAME(drive->contents, @"LumenStep can't tell what's on this drive.");
    CHECK([[drive eraseStatement] rangeOfString:@"can't see what's on it"].location != NSNotFound);

    drive = Only(Drive(@"/dev/sdf", @"SanDisk", @"SanDisk Ultra", 16000000000ULL, @"usb", nil, nil));
    CHECK(drive->tooSmall);
    SAME(drive->name, @"SanDisk Ultra");
    SAME(Plain(drive->contents), @"Too small. LumenStep needs at least 20 GB.");

    // The drive a virtual machine app creates when nobody changes its size.
    drive = Only(Drive(@"/dev/vda", @"0x1af4", @"vda", 20ULL << 30, @"internal", nil, nil));
    CHECK(!drive->tooSmall);
    SAME(Plain(drive->title), @"Virtual drive · 21 GB");
    SAME(drive->model, @"vda");
    // Sold as 20 GB is enough, and nothing smaller is.
    CHECK(!Only(Drive(@"/dev/sda", @"", @"Disk", 20 * 1000000000ULL, @"internal", nil, nil))->tooSmall);
    CHECK(Only(Drive(@"/dev/sda", @"", @"Disk", 19 * 1000000000ULL, @"internal", nil, nil))->tooSmall);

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
    unsigned long long required = Required;
    LIStop *stop = [LIStop stopForDrives:[NSArray array] required:required];
    Complete(stop, @"stop.none");
    CHECK(stop->retriesProbe && [stop->primary length]);

    NSArray *small = [LIDrive drivesFromProbe:Probe([NSArray arrayWithObject:
        Drive(@"/dev/sdf", @"SanDisk", @"Ultra", 16000000000ULL, @"usb", nil, nil)])];
    stop = [LIStop stopForDrives:small required:required];
    Complete(stop, @"stop.small");
    SAME(Plain(stop->message), @"LumenStep needs a drive of at least 20 GB. The largest one here is 16 GB (SanDisk Ultra). Nothing was changed.");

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

    stop = [LIStop stopForProbeFailure:@"apple-silicon"];
    Complete(stop, @"stop.appleSilicon");
    CHECK(!stop->primary && !stop->retriesProbe && !stop->choosesAgain);
    Complete([LIStop stopForInstallFailure:@"apple-silicon" drive:nil state:@"untouched"], @"stop.appleSilicon");
    Complete([LIStop stopForInstallFailure:@"apple-silicon" drive:nil state:@"unknown"], @"stop.unknown");
    Complete([LIStop stopForProbeFailure:@"platform-unreadable"], @"stop.platform");
    Complete([LIStop stopForInstallFailure:@"platform-unreadable" drive:nil state:@"untouched"], @"stop.platform");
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
    CHECK([stop->message rangeOfString:@"Nothing on Disk was changed"].location != NSNotFound);
    // A drive with no name of its own is still named in a sentence.
    stop = [LIStop stopForInstallFailure:@"bad-request" drive:nil state:@"untouched"];
    CHECK([stop->message rangeOfString:@"Nothing on the drive you chose was changed"].location != NSNotFound);
    stop = [LIStop stopForInstallFailure:@"drive-changed" drive:nil state:@"untouched"];
    CHECK([stop->message hasPrefix:@"The drive you chose isn't the same"]);
    stop = [LIStop stopForInstallFailure:@"install-failed" drive:drive state:@"changed"];
    Complete(stop, @"stop.failed");
    // Once erasing has begun, the page must not claim otherwise, and must
    // not claim it finished either: the engine only knows that it started.
    CHECK([stop->message rangeOfString:@"had already started erasing that drive"].location != NSNotFound);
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
            CHECK([stop->message rangeOfString:@"may have been changed"].location != NSNotFound);
        }
        Complete([LIStop stopForInstallFailure:code drive:drive state:nil], @"stop.unknown");
    }
}

static void TestAccount(void) {
    NSSet *taken = LILoginsTaken(@"root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1::/:/usr/sbin/nologin\n",
                                 @"sudo:x:27:\nusers:x:100:\n");
    CHECK([taken containsObject:@"daemon"] && [taken containsObject:@"sudo"] && [taken containsObject:@"live"]);
    SAME(LMAccountLoginFromName(@"Maya Lin", taken), @"maya");
    SAME(LMAccountLoginFromName(@"  Zoë Müller ", taken), @"zoe");
    SAME(LMAccountLoginFromName(@"R2-D2", taken), @"r2d2");
    SAME(LMAccountLoginFromName(@"3PO", taken), @"po");
    SAME(LMAccountLoginFromName(@"李雷", taken), @"user");
    SAME(LMAccountLoginFromName(@"Root", taken), @"user");
    SAME(LMAccountLoginFromName(@"", taken), @"user");
    SAME(LMAccountLoginFromName(@"Users", [taken setByAddingObject:@"user"]), @"owner");
    CHECK(LMAccountLoginIsValid(@"maya", taken));
    CHECK(LMAccountLoginIsValid(@"a1", taken));
    CHECK(!LMAccountLoginIsValid(@"Maya", taken));
    CHECK(!LMAccountLoginIsValid(@"1abc", taken));
    CHECK(!LMAccountLoginIsValid(@"ma-ya", taken));
    CHECK(!LMAccountLoginIsValid(@"ma ya", taken));
    CHECK(!LMAccountLoginIsValid(@"", taken));
    CHECK(!LMAccountLoginIsValid(@"root", taken));
    CHECK(!LMAccountLoginIsValid(@"sudo", taken));
    CHECK(LMAccountLoginIsValid(@"abcdefghijklmnopqrstuvwxyz01234", taken));
    CHECK(!LMAccountLoginIsValid(@"abcdefghijklmnopqrstuvwxyz012345", taken));

    SAME(LMAccountPlainName(@"  Lin,  Maya: the\tfirst\n"), @"Lin Maya the first");
    SAME(LMAccountPlainName(nil), @"");
    SAME(LMAccountComputerName(@"maya", @"10"), @"maya-laptop");
    SAME(LMAccountComputerName(@"maya", @"3\n"), @"maya-desktop");
    SAME(LMAccountComputerName(@"maya", @"1"), @"maya-computer");
    SAME(LMAccountComputerName(@"", nil), @"lumenstep-computer");
    // A computer nobody is named for yet, as when it is set up for someone else.
    SAME(LMAccountComputerName(nil, @"10"), @"lumenstep-laptop");
    SAME(LMAccountComputerName(nil, @"3"), @"lumenstep-desktop");

    CHECK(LMAccountPasswordIsValid(@"correct horse"));
    CHECK(!LMAccountPasswordIsValid(@"short"));
    CHECK(!LMAccountPasswordIsValid(@"line\nbreak here"));
    CHECK(!LMAccountPasswordIsValid(nil));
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

    // The keyboard says which country's time zones to offer, when the table knows it.
    NSString *table = @"# a comment\nParis\t\tFrance\tFR\tEurope/Paris\nChicago\tIllinois\tUnited States\tUS\tAmerica/Chicago\n";
    LMPlaces *places = [[[LMPlaces alloc] initWithTable:table locale:@"en_US"] autorelease];
    SAME(LICountryForKeyboard(places, @"fr"), @"FR");
    SAME(LICountryForKeyboard(places, @"fr:azerty"), @"FR");
    SAME(LICountryForKeyboard(places, @"us"), @"US");
    CHECK(LICountryForKeyboard(places, @"latam") == nil);
    CHECK(LICountryForKeyboard(places, @"xx") == nil);
    CHECK(LICountryForKeyboard(places, nil) == nil);
}

// Words that tell someone to handle what LumenStep started from name a USB
// drive or a disc, whichever it was.
static void TestMedium(void) {
    NSString *usb = @"sysfs /sys sysfs rw 0 0\n/dev/sdb1 /run/live/medium iso9660 ro,noatime 0 0\n"
        @"/dev/loop0 /run/live/rootfs/filesystem.squashfs squashfs ro 0 0\n";
    NSString *disc = @"/dev/sr0 /run/live/medium iso9660 ro,noatime 0 0\n/dev/sdb1 /media/live/stick vfat rw 0 0\n";
    CHECK(!LIStartedFromDisc(usb));
    CHECK(LIStartedFromDisc(disc));
    CHECK(!LIStartedFromDisc(@""));
    CHECK(!LIStartedFromDisc(@"/dev/sr0 /media/live/disc iso9660 ro 0 0\n"));
    SAME(LIText(@"done.message"), @"Shut down, then remove the USB drive. The next time you turn this computer on, it starts LumenStep.");
    LISetDisc(YES);
    SAME(LIText(@"done.message"), @"Shut down, then remove the disc. The next time you turn this computer on, it starts LumenStep.");
    CHECK([[LIStop stopForProbeFailure:@"engine"]->next rangeOfString:@"restart from the disc"].location != NSNotFound);
    // Words that never mention it are the same either way.
    SAME(LIText(@"done.title"), @"LumenStep is installed");
    LISetDisc(NO);
    CHECK([[LIStop stopForProbeFailure:@"engine"]->next rangeOfString:@"restart from the USB drive"].location != NSNotFound);
    SAME(LISentence(@"another system is here"), @"Another system is here");
    SAME(LISentence(@""), @"");
}

// The town table, and what a search of it offers. Zone names come from this
// system's own data, in English here.
static void TestPlaces(void) {
    NSString *table = @"# town\tstate\tcountry\tcode\tzone\n"
        @"Chicago\tIllinois\tUnited States\tUS\tAmerica/Chicago\n"
        @"Destin\tFlorida\tUnited States\tUS\tAmerica/Chicago\n"
        @"Knox\t\tUnited States\tUS\tAmerica/Indiana/Knox\n"
        @"Miami\tFlorida\tUnited States\tUS\tAmerica/New_York\n"
        @"Munich\tBavaria\tGermany\tDE\tEurope/Berlin\n"
        @"Busingen\t\tGermany\tDE\tEurope/Busingen\n"
        @"New York\tNew York\tUnited States\tUS\tAmerica/New_York\n"
        @"Paris\t\tFrance\tFR\tEurope/Paris\n"
        @"Paris\tTexas\tUnited States\tUS\tAmerica/Chicago\n"
        @"Pensacola\tFlorida\tUnited States\tUS\tAmerica/Chicago\n"
        @"São Paulo\tSão Paulo\tBrazil\tBR\tAmerica/Sao_Paulo\n"
        @"Zürich\t\tSwitzerland\tCH\tEurope/Zurich\n"
        @"Nowhere\t\tNoland\tXX\tMars/Olympus_Mons\n"
        @"Escape\t\tNoland\tXX\t../../etc/passwd\n"
        @"too\tfew\tfields\n";
    LMPlaces *places = [[[LMPlaces alloc] initWithTable:table locale:@"en_US"] autorelease];
    // A line that does not parse, or names no zone of this system, is left out.
    CHECK([places count] == 12);
    CHECK([places knowsCountry:@"US"] && ![places knowsCountry:@"XX"] && ![places knowsCountry:nil]);
    SAME([places countryOfZone:@"America/Chicago"], @"US");
    CHECK([places countryOfZone:@"Asia/Tokyo"] == nil);

    SAME(LMZoneName(@"America/Chicago", @"en_US"), @"Central Time");
    SAME(LMZoneName(@"America/Chicago", @"C"), @"Central Time");
    SAME(LMZoneName(@"America/Chicago", nil), @"Central Time");
    SAME(LMZoneName(@"Europe/Berlin", @"en_US"), @"Central European Time");
    CHECK(LMZoneName(@"Mars/Olympus_Mons", @"en_US") == nil);
    CHECK(LMZoneName(@"../../etc/passwd", @"en_US") == nil);
    CHECK(LMZoneName(@"/etc/passwd", @"en_US") == nil);
    CHECK(LMZoneName(@"", @"en_US") == nil && LMZoneName(nil, @"en_US") == nil);
    SAME(LMZoneTown(@"America/New_York"), @"New York");
    SAME(LMZoneTown(@"America/Indiana/Knox"), @"Knox");
    // Noon in winter in Greenwich is six in the morning in Chicago.
    NSDate *noon = [NSDate dateWithTimeIntervalSince1970:1767268800];   // 2026-01-01 12:00 UTC
    SAME(Plain([LMZoneClock(@"America/Chicago", noon, @"en_US") stringByReplacingOccurrencesOfString:@"\u202f" withString:@" "]),
         @"6:00 AM");
    CHECK(LMZoneClock(@"Mars/Olympus_Mons", noon, @"en_US") == nil);
    SAME(LMPlaceFold(@"Zürich São"), @"zurich sao");
    SAME(LMPlaceZone(@"America/Chicago\tPensacola\tFlorida, United States"), @"America/Chicago");
    SAME(LMPlaceZone(@"America/Chicago"), @"America/Chicago");

    // A country's zones, from east to west, each name once. Knox keeps
    // Central Time too, so it adds nothing to choose.
    NSArray *zones = [places zonesInCountry:@"US"];
    SAME(zones, ([NSArray arrayWithObjects:@"America/New_York", @"America/Chicago", nil]));
    SAME([places zonesInCountry:@"DE"], [NSArray arrayWithObject:@"Europe/Berlin"]);
    CHECK([[places zonesInCountry:@"XX"] count] == 0 && [[places zonesInCountry:nil] count] == 0);

    // Nothing typed: the country's zones, under their own names.
    NSArray *found = [places choicesFor:@"" near:@"US" limit:40];
    CHECK([found count] == 2);
    LMPlaceChoice *first = [found count] ? [found objectAtIndex:0] : nil;
    CHECK(first->wholeZone);
    SAME(first->key, @"America/New_York"); SAME(first->zoneName, @"Eastern Time");
    SAME(first->town, @"New York"); SAME(first->country, @"United States"); SAME(first->code, @"US");
    CHECK(first->region == nil);
    CHECK([[places choicesFor:@"   " near:@"US" limit:40] count] == 2);
    CHECK([[places choicesFor:@"" near:nil limit:40] count] == 0);
    CHECK([[places choicesFor:nil near:@"ZZ" limit:40] count] == 0);

    // A town gives its state, its country and the zone it keeps.
    found = [places choicesFor:@"pensa" near:@"US" limit:40];
    CHECK([found count] == 1);
    LMPlaceChoice *town = [found count] ? [found objectAtIndex:0] : nil;
    CHECK(!town->wholeZone);
    SAME(town->town, @"Pensacola"); SAME(town->region, @"Florida"); SAME(town->country, @"United States");
    SAME(town->code, @"US");
    SAME(town->zone, @"America/Chicago"); SAME(town->zoneName, @"Central Time");
    SAME(LMPlaceZone(town->key), @"America/Chicago");
    // Florida keeps two times. The town decides, not the state.
    found = [places choicesFor:@"miami" near:@"US" limit:40];
    SAME(((LMPlaceChoice *)[found objectAtIndex:0])->zoneName, @"Eastern Time");
    // Accents and case are not needed, in either direction.
    CHECK([[places choicesFor:@"zurich" near:nil limit:40] count] == 1);
    CHECK([[places choicesFor:@"SAO PAULO" near:nil limit:40] count] == 1);
    CHECK([[places choicesFor:@"São" near:nil limit:40] count] == 1);
    // Every word must match, in the town, its state or its country.
    found = [places choicesFor:@"paris tex" near:nil limit:40];
    CHECK([found count] == 1);
    SAME(((LMPlaceChoice *)[found objectAtIndex:0])->region, @"Texas");
    // The same name in two countries: the one in question comes first.
    found = [places choicesFor:@"paris" near:@"FR" limit:40];
    SAME(((LMPlaceChoice *)[found objectAtIndex:0])->country, @"France");
    CHECK(((LMPlaceChoice *)[found objectAtIndex:0])->region == nil);
    found = [places choicesFor:@"paris" near:@"US" limit:40];
    SAME(((LMPlaceChoice *)[found objectAtIndex:0])->region, @"Texas");
    CHECK([found count] == 2);
    // A country or a state lists its towns: the way in when a town is missing.
    found = [places choicesFor:@"florida" near:@"US" limit:40];
    CHECK([found count] == 3);
    found = [places choicesFor:@"germany" near:@"US" limit:40];
    CHECK([found count] == 2);
    // A zone can be asked for by its name or its town, ahead of the towns.
    found = [places choicesFor:@"central" near:@"US" limit:40];
    CHECK([found count] == 1 && ((LMPlaceChoice *)[found objectAtIndex:0])->wholeZone);
    found = [places choicesFor:@"new york" near:@"US" limit:40];
    CHECK([found count] == 2 && ((LMPlaceChoice *)[found objectAtIndex:0])->wholeZone);
    SAME(((LMPlaceChoice *)[found objectAtIndex:1])->town, @"New York");
    // Never more than was asked for, and nothing for no match.
    CHECK([[places choicesFor:@"united states" near:@"US" limit:3] count] == 3);
    CHECK([[places choicesFor:@"atlantis" near:@"US" limit:40] count] == 0);
    LMPlaceChoice *whole = [places choiceForZone:@"Europe/Zurich"];
    SAME(whole->country, @"Switzerland"); SAME(whole->town, @"Zurich");
    CHECK([places choiceForZone:@"Mars/Olympus_Mons"] == nil);

    // The table the desktop ships: every town has a zone this system can
    // name, and the town this was built for is found with the right time.
    NSString *shipped = [NSString stringWithContentsOfFile:@"desktop/places.tsv" encoding:NSUTF8StringEncoding error:NULL];
    LMPlaces *all = [[[LMPlaces alloc] initWithTable:shipped locale:@"en_US"] autorelease];
    NSUInteger lines = 0;
    for (NSString *line in [shipped componentsSeparatedByString:@"\n"]) if ([line length] && ![line hasPrefix:@"#"]) lines++;
    CHECK(lines > 4000 && [all count] == lines);
    found = [all choicesFor:@"pensacola" near:@"US" limit:40];
    CHECK([found count] == 1);
    SAME(((LMPlaceChoice *)[found lastObject])->zoneName, @"Central Time");
    SAME(((LMPlaceChoice *)[found lastObject])->region, @"Florida");
    // The zones most of the country keeps, as a map shows them, and no long tail.
    found = [all choicesFor:@"" near:@"US" limit:40];
    NSMutableArray *offered = [NSMutableArray array];
    for (LMPlaceChoice *choice in found) [offered addObject:choice->town];
    SAME(offered, ([NSArray arrayWithObjects:@"New York", @"Chicago", @"Denver", @"Phoenix", @"Los Angeles",
        @"Anchorage", @"Honolulu", nil]));
    CHECK([[all choicesFor:@"a" near:@"US" limit:40] count] == 40);
    SAME([all countryOfZone:@"Europe/London"], @"GB");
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

// A computer set up for someone else: no account is asked for, and nothing
// typed for one before that was chosen is sent.
static void TestSomeoneElse(void) {
    LIAnswers *answers = Answers();
    answers->someoneElse = YES;
    NSDictionary *request = [answers request];
    SAME([request objectForKey:@"account"], @"first-start");
    SAME([request objectForKey:@"user"], [NSDictionary dictionaryWithObject:@"lumenstep-computer" forKey:@"computer"]);
    SAME([request objectForKey:@"mode"], @"erase");
    SAME([request objectForKey:@"timezone"], @"America/Chicago");
    SAME([request objectForKey:@"keyboard"],
        ([NSDictionary dictionaryWithObjectsAndKeys:@"us", @"layout", @"dvorak", @"variant", nil]));
    NSData *sent = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    NSString *text = [[[NSString alloc] initWithData:sent encoding:NSUTF8StringEncoding] autorelease];
    CHECK([text rangeOfString:@"correct horse"].location == NSNotFound);
    CHECK([text rangeOfString:@"Maya"].location == NSNotFound && [text rangeOfString:@"maya"].location == NSNotFound);

    // Nothing about a person is needed, and the name the page gave the computer is used.
    answers = [[LIAnswers new] autorelease];
    answers->drive = [Answers()->drive retain];
    answers->place = @"Europe/Berlin";
    answers->keyboard = @"de";
    CHECK([answers request] == nil);
    answers->someoneElse = YES;
    answers->computer = @"lumenstep-laptop";
    request = [answers request];
    SAME([request objectForKey:@"user"], [NSDictionary dictionaryWithObject:@"lumenstep-laptop" forKey:@"computer"]);
    CHECK([request objectForKey:@"account"] != nil);
    // The other answers are still required.
    answers->place = nil; CHECK([answers request] == nil);

    // An ordinary request says nothing about when the account is made.
    CHECK([[Answers() request] objectForKey:@"account"] == nil);
}

// Sharing a drive with the system already on it.

static NSNumber *Number(long long value) { return [NSNumber numberWithLongLong:value]; }
static NSNumber *Yes(void) { return [NSNumber numberWithBool:YES]; }
static const long long GB = 1000000000LL;
// The engine's own bounds: a tenth more than is used, and room for LumenStep.
static long long Least(long long used) { return used + used / 10; }
static long long Most(long long size) { return size - (long long)Required - (21LL << 30) / 10; }

// One volume as the engine reports it. more holds what a case is about.
static NSDictionary *Part(NSString *path, NSString *kind, long long size, long long used, NSDictionary *more) {
    NSMutableDictionary *volume = [NSMutableDictionary dictionaryWithObjectsAndKeys:path, @"path", kind, @"kind",
        Number(size), @"size", Number(used), @"used", nil];
    [volume addEntriesFromDictionary:more];
    return volume;
}
static NSDictionary *Startup(NSDictionary *changes) {
    NSMutableDictionary *more = [NSMutableDictionary dictionaryWithObjectsAndKeys:Yes(), @"startup",
        [NSArray arrayWithObjects:@"Microsoft", @"Boot", nil], @"starts", Number(70LL << 20), @"free", nil];
    [more addEntriesFromDictionary:changes];
    for (NSString *key in changes) if ([changes objectForKey:key] == [NSNull null]) [more removeObjectForKey:key];
    return Part(@"/dev/nvme0n1p1", @"fat32", 100LL << 20, 30LL << 20, more);
}
// A volume its system can give room from.
static NSDictionary *Home(NSString *path, NSString *kind, long long size, long long used, NSDictionary *changes) {
    NSMutableDictionary *more = [NSMutableDictionary dictionaryWithObjectsAndKeys:Yes(), @"shrinks",
        Number(Least(used)), @"keepAtLeast", Number(Most(size)), @"keepAtMost", nil];
    [more setObject:[kind isEqual:@"ntfs"] ? (id)Yes() : (id)@"Debian GNU/Linux 13 (trixie)"
             forKey:[kind isEqual:@"ntfs"] ? @"windows" : @"system"];
    [more addEntriesFromDictionary:changes];
    return Part(path, kind, size, used, more);
}
static LIDrive *Laid(NSString *layout, NSArray *systems, NSArray *volumes) {
    NSMutableDictionary *report = [NSMutableDictionary dictionaryWithDictionary:
        Drive(@"/dev/nvme0n1", @"Samsung", @"Samsung SSD 980 PRO 500GB", 500 * GB, @"internal", systems, volumes)];
    [report setObject:layout forKey:@"layout"];
    return Only(report);
}
// One of two drives in a computer, and the one at /dev/sda among those found.
static NSDictionary *Report(NSString *path, NSArray *systems, NSArray *volumes) {
    NSMutableDictionary *report = [NSMutableDictionary dictionaryWithDictionary:
        Drive(path, @"", [path lastPathComponent], 250 * GB, @"internal", systems, volumes)];
    [report setObject:@"gpt" forKey:@"layout"];
    return report;
}
static LIDrive *Second(NSArray *drives) {
    for (LIDrive *drive in drives) if ([drive->path isEqual:@"/dev/sda"]) return drive;
    return nil;
}
// A PC as it is sold: a startup volume, Windows and its recovery tools.
static LIDrive *WindowsPC(NSDictionary *homeChanges, NSDictionary *startupChanges) {
    return Laid(@"gpt", [NSArray arrayWithObjects:@"Windows Boot Manager", @"Windows 11", nil],
        [NSArray arrayWithObjects:Startup(startupChanges),
            Home(@"/dev/nvme0n1p3", @"ntfs", 498 * GB, 212 * GB, homeChanges),
            Part(@"/dev/nvme0n1p4", @"ntfs", GB, GB / 2, nil), nil]);
}
static LIDrive *DebianPC(NSDictionary *homeChanges, NSArray *others) {
    NSMutableArray *volumes = [NSMutableArray arrayWithObjects:
        Startup([NSDictionary dictionaryWithObject:[NSArray arrayWithObjects:@"debian", @"BOOT", nil] forKey:@"starts"]),
        Home(@"/dev/nvme0n1p2", @"ext4", 250 * GB, 40 * GB, homeChanges), nil];
    [volumes addObjectsFromArray:others];
    return Laid(@"gpt", [NSArray arrayWithObject:@"Debian GNU/Linux 13 (trixie)"], volumes);
}
static NSDictionary *With(NSString *key, id value) { return [NSDictionary dictionaryWithObject:value forKey:key]; }

// The drive is refused, for the reason named, and nothing else is promised.
static LIStop *Refused(LIDrive *drive, NSString *identifier) {
    LIStop *stop = nil;
    CHECK([drive shareOrStop:&stop] == nil);
    CHECK(stop != nil);
    if (!stop) return nil;
    Complete(stop, identifier);
    // The drive itself is fine: the page offers the way back and another look.
    CHECK(stop->choosesAgain && stop->retriesProbe);
    SAME(stop->primary, @"Check Again");
    CHECK([stop->message hasSuffix:@"Nothing was changed."]);
    CHECK([stop->title rangeOfString:@"%@"].location == NSNotFound);
    CHECK([stop->next rangeOfString:@"%@"].location == NSNotFound);
    return stop;
}

static void TestSharing(void) {
    LIStop *stop = (LIStop *)@"unset";
    LIDrive *drive = WindowsPC(nil, nil);
    LIShare *share = [drive shareOrStop:&stop];
    CHECK(share != nil && stop == nil);
    if (!share) return;
    CHECK([drive shareOrStop:NULL] != nil);
    SAME(share->volume, @"/dev/nvme0n1p3");
    SAME(share->system, @"Windows 11");
    CHECK(share->size == 498 * GB && share->used == 212 * GB);
    // Half of what Windows is not using, in whole gigabytes.
    CHECK(share->keep == 355 * GB && [share room] == 143 * GB);
    SAME([share chosen], @"even");
    NSArray *choices = [share choices];
    CHECK([choices count] == 3);
    if ([choices count] == 3) {
        LIChoice *even = [choices objectAtIndex:0], *more = [choices objectAtIndex:1], *less = [choices objectAtIndex:2];
        SAME(even->key, @"even"); SAME(more->key, @"more"); SAME(less->key, @"less");
        SAME(even->title, @"Share the free space evenly");
        SAME(more->title, @"More space for LumenStep");
        SAME(less->title, @"More space for Windows 11");
        SAME(Plain(even->note), @"Windows 11 keeps 355 GB. LumenStep gets 143 GB.");
        SAME(Plain(more->note), @"Windows 11 keeps 284 GB. LumenStep gets 214 GB.");
        SAME(Plain(less->note), @"Windows 11 keeps 427 GB. LumenStep gets 71 GB.");
    }
    [share choose:@"more"];
    CHECK(share->keep == 284 * GB);
    SAME([share chosen], @"more");

    // The request names the volume and exactly what it keeps.
    LIAnswers *answers = Answers();
    [answers->drive release];
    answers->drive = [drive retain];
    answers->share = [share retain];
    NSDictionary *request = [answers request];
    SAME([request objectForKey:@"mode"], @"beside");
    SAME([[request objectForKey:@"beside"] objectForKey:@"volume"], @"/dev/nvme0n1p3");
    SAME([[request objectForKey:@"beside"] objectForKey:@"keep"], Number(284 * GB));
    SAME([[request objectForKey:@"drive"] objectForKey:@"path"], @"/dev/nvme0n1");
    CHECK([NSJSONSerialization isValidJSONObject:request]);
    // A shared drive can be for someone else as well.
    answers->someoneElse = YES;
    request = [answers request];
    SAME([request objectForKey:@"mode"], @"beside");
    SAME([request objectForKey:@"account"], @"first-start");
    CHECK([[request objectForKey:@"user"] count] == 1);
    answers->someoneElse = NO;
    // A size outside what the engine allowed is never sent.
    share->keep = share->least - 1; CHECK([answers request] == nil);
    share->keep = share->most + 1; CHECK([answers request] == nil);
    share->keep = share->least; CHECK([answers request] != nil);
    [share->volume release]; share->volume = @""; CHECK([answers request] == nil);

    // Without the startup entry's name, Windows is still Windows.
    drive = Laid(@"gpt", [NSArray arrayWithObject:@"Windows Boot Manager"], [NSArray arrayWithObjects:
        Startup(nil), Home(@"/dev/sda3", @"ntfs", 498 * GB, 212 * GB, nil), nil]);
    share = [drive shareOrStop:NULL];
    CHECK(share != nil);
    if (!share) return;
    SAME(share->system, @"Windows");

    // A nearly full drive leaves one way to share it, inside the engine's bounds.
    drive = Laid(@"gpt", [NSArray arrayWithObject:@"Windows 11"], [NSArray arrayWithObjects:
        Startup(nil), Home(@"/dev/sda3", @"ntfs", 120 * GB, 88 * GB, nil), nil]);
    share = [drive shareOrStop:&stop];
    CHECK(share != nil && [[share choices] count] == 1);
    if (!share) return;
    CHECK(share->keep >= share->least && share->keep <= share->most);
    CHECK(share->keep == (unsigned long long)Most(120 * GB));

    // Linux on the kind of volume LumenStep can make room on.
    drive = DebianPC(nil, nil);
    share = [drive shareOrStop:&stop];
    CHECK(share != nil && stop == nil);
    if (!share) return;
    SAME(share->volume, @"/dev/nvme0n1p2");
    SAME(share->system, @"Debian GNU/Linux 13");
    CHECK(share->keep == 145 * GB);
    SAME(Plain([share statementKeeping:share->keep]), @"Debian GNU/Linux 13 keeps 145 GB. LumenStep gets 105 GB.");

    // Everything that makes sharing unsafe stops it, each for its own reason.
    Refused(Laid(@"msdos", [NSArray arrayWithObject:@"Windows 10"], [NSArray arrayWithObject:
        Home(@"/dev/sda2", @"ntfs", 498 * GB, 212 * GB, nil)]), @"stop.layout");
    Refused(Laid(@"", [NSArray arrayWithObject:@"Windows 10"], nil), @"stop.layout");
    NSDictionary *locked = [NSDictionary dictionaryWithObjectsAndKeys:Yes(), @"locked", nil];
    stop = Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Windows Boot Manager"], [NSArray arrayWithObjects:
        Startup(nil), Part(@"/dev/sda3", @"BitLocker", 498 * GB, -1, locked), nil]), @"stop.locked");
    SAME(stop->title, @"Windows is locked with BitLocker");
    stop = Refused(Laid(@"gpt", nil, [NSArray arrayWithObjects:
        Startup(nil), Part(@"/dev/sda2", @"luks", 498 * GB, -1, locked), nil]), @"stop.sealed");
    CHECK([stop->message rangeOfString:@"beside another system"].location != NSNotFound);
    // A drive of files alone has no system to keep.
    Refused(Laid(@"gpt", nil, [NSArray arrayWithObject:Part(@"/dev/sda1", @"ext4", 498 * GB, 9 * GB, nil)]),
        @"stop.layout");
    // Two systems: which one makes room is not LumenStep's to pick.
    stop = Refused(Laid(@"gpt", [NSArray arrayWithObjects:@"Windows 11", @"Ubuntu 24.04.1 LTS (24.04)", nil],
        [NSArray arrayWithObjects:Startup(nil), Home(@"/dev/sda3", @"ntfs", 250 * GB, 90 * GB, nil),
            Home(@"/dev/sda5", @"ext4", 200 * GB, 40 * GB, nil), nil]), @"stop.several");
    CHECK([stop->message hasPrefix:@"This drive has Windows 11 and Ubuntu 24.04.1 LTS."]);
    // A system on a kind of volume LumenStep does not resize.
    NSDictionary *fedora = Part(@"/dev/sda3", @"btrfs", 300 * GB, 40 * GB, With(@"system", @"Fedora Linux 41"));
    Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Fedora Linux 41"],
        [NSArray arrayWithObjects:Startup(nil), fedora, nil]), @"stop.layout");
    Refused(Laid(@"gpt", [NSArray arrayWithObjects:@"Windows 11", @"Fedora Linux 41", nil], [NSArray arrayWithObjects:
        Startup(nil), Home(@"/dev/sda2", @"ntfs", 150 * GB, 60 * GB, nil), fedora, nil]), @"stop.several");

    // A Linux nothing could name, in a part of a Btrfs volume or behind a
    // password, is still a system: the drive starts something that is not
    // Windows and holds volumes only Linux uses.
    NSDictionary *starter = With(@"starts", [NSArray arrayWithObjects:@"BOOT", @"fedora", nil]);
    NSDictionary *inside = Part(@"/dev/sda3", @"btrfs", 990 * GB, 310 * GB, nil);
    drive = Laid(@"gpt", nil, [NSArray arrayWithObjects:Startup(starter),
        Part(@"/dev/sda2", @"ext4", GB, GB / 3, nil), inside, nil]);
    SAME(Plain(drive->contents), @"Has Linux and about 310 GB of files.");
    SAME([drive eraseStatement],
        @"Everything on this drive will be permanently erased, including Linux and all apps, photos and documents.");
    stop = Refused(drive, @"stop.layout");
    CHECK([stop->message rangeOfString:@"while keeping Linux"].location != NSNotFound);
    stop = Refused(Laid(@"gpt", nil, [NSArray arrayWithObjects:
        Startup(starter), Part(@"/dev/sda2", @"luks", 498 * GB, -1, locked), nil]), @"stop.sealed");
    CHECK([stop->message rangeOfString:@"beside Linux"].location != NSNotFound);
    // Not without both signs: the program any drive may carry and Windows'
    // own start no Linux, and a starter beside Windows' files is not one either.
    drive = Laid(@"gpt", nil, [NSArray arrayWithObjects:
        Startup(With(@"starts", [NSArray arrayWithObjects:@"BOOT", @"Microsoft", nil])), inside, nil]);
    SAME(Plain(drive->contents), @"Has about 310 GB of files.");
    drive = Laid(@"gpt", nil, [NSArray arrayWithObjects:Startup(With(@"starts", [NSNull null])), inside, nil]);
    SAME(Plain(drive->contents), @"Has about 310 GB of files.");
    drive = Laid(@"gpt", nil, [NSArray arrayWithObjects:
        Startup(starter), Part(@"/dev/sda3", @"ntfs", 990 * GB, 310 * GB, nil), nil]);
    SAME(Plain(drive->contents), @"Has about 310 GB of files.");
    // A name the look did find is the one used.
    drive = Laid(@"gpt", [NSArray arrayWithObject:@"Fedora Linux 41"], [NSArray arrayWithObjects:
        Startup(starter), inside, nil]);
    SAME(Plain(drive->contents), @"Has Fedora Linux 41 and about 310 GB of files.");

    Refused(WindowsPC(With(@"unread", Yes()), nil), @"stop.layout");
    stop = Refused(WindowsPC(With(@"asleep", Yes()), nil), @"stop.asleepWindows");
    CHECK([stop->next rangeOfString:@"choose Restart (not Shut down)"].location != NSNotFound);
    Refused(WindowsPC(With(@"unclean", Yes()), nil), @"stop.uncleanWindows");
    // Asleep outranks unclean: a sleeping system is expected to look unclean.
    Refused(WindowsPC([NSDictionary dictionaryWithObjectsAndKeys:Yes(), @"asleep", Yes(), @"unclean", nil], nil),
        @"stop.asleepWindows");
    stop = Refused(DebianPC(With(@"unclean", Yes()), nil), @"stop.unclean");
    SAME(stop->title, @"Debian GNU/Linux 13 didn't shut down properly");
    // Linux sleeps in its own volume, which may even be on another drive.
    stop = Refused(DebianPC(nil, [NSArray arrayWithObject:
        Part(@"/dev/nvme0n1p3", @"swap", 8 * GB, -1, With(@"asleep", Yes()))]), @"stop.asleep");
    SAME(stop->title, @"Debian GNU/Linux 13 isn't fully shut down");
    NSDictionary *asleepElsewhere = Report(@"/dev/sdb", nil, [NSArray arrayWithObject:
        Part(@"/dev/sdb1", @"swap", 8 * GB, -1, With(@"asleep", Yes()))]);
    Refused(Second([LIDrive drivesFromProbe:Probe([NSArray arrayWithObjects:asleepElsewhere,
        Report(@"/dev/sda", [NSArray arrayWithObject:@"Debian GNU/Linux 13 (trixie)"], [NSArray arrayWithObjects:
            Startup(With(@"starts", [NSArray arrayWithObject:@"debian"])),
            Home(@"/dev/sda2", @"ext4", 249 * GB, 40 * GB, nil), nil]), nil])]), @"stop.asleep");
    // Windows keeps its own sleep in its own volume, so it is not held back by that.
    CHECK([Second([LIDrive drivesFromProbe:Probe([NSArray arrayWithObjects:asleepElsewhere,
        Report(@"/dev/sda", [NSArray arrayWithObject:@"Windows 11"], [NSArray arrayWithObjects:
            Startup(nil), Home(@"/dev/sda3", @"ntfs", 249 * GB, 90 * GB, nil), nil]), nil])]) shareOrStop:NULL] != nil);

    // Too full: say how much is free and how much it takes.
    NSDictionary *full = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"shrinks",
        Number(0), @"keepAtLeast", Number(0), @"keepAtMost", nil];
    stop = Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Windows 11"], [NSArray arrayWithObjects:
        Startup(nil), Home(@"/dev/sda3", @"ntfs", 64 * GB, 50 * GB, full), nil]), @"stop.room");
    SAME(stop->title, @"Not enough free space beside Windows 11");
    SAME(Plain(stop->message), @"Windows 11 has 14 GB free on this drive. To make room for LumenStep, "
        @"about 28 GB needs to be free. Nothing was changed.");
    // Room enough, and the engine still cannot shrink it: not a question of space.
    Refused(WindowsPC(full, nil), @"stop.layout");
    Refused(WindowsPC(With(@"keepAtMost", Number(498 * GB)), nil), @"stop.layout");
    Refused(WindowsPC(With(@"keepAtLeast", Number(480 * GB)), nil), @"stop.layout");
    Refused(WindowsPC(With(@"used", Number(-1)), nil), @"stop.layout");

    // Both systems start from the one startup volume the drive already has.
    Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Windows 11"], [NSArray arrayWithObject:
        Home(@"/dev/sda3", @"ntfs", 498 * GB, 212 * GB, nil)]), @"stop.layout");
    Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Windows 11"], [NSArray arrayWithObjects:Startup(nil), Startup(nil),
        Home(@"/dev/sda3", @"ntfs", 498 * GB, 212 * GB, nil), nil]), @"stop.layout");
    Refused(WindowsPC(nil, With(@"unread", Yes())), @"stop.layout");
    Refused(WindowsPC(nil, With(@"starts", [NSNull null])), @"stop.layout");
    Refused(WindowsPC(nil, With(@"free", [NSNull null])), @"stop.layout");
    Refused(WindowsPC(nil, With(@"free", Number((32LL << 20) - 1))), @"stop.layout");
    CHECK([WindowsPC(nil, With(@"free", Number(32LL << 20))) shareOrStop:NULL] != nil);
    // Another system that starts under Ubuntu's name would fight LumenStep for it.
    stop = Refused(Laid(@"gpt", [NSArray arrayWithObject:@"Ubuntu 24.04.1 LTS (24.04)"], [NSArray arrayWithObjects:
        Startup(With(@"starts", [NSArray arrayWithObjects:@"BOOT", @"Ubuntu", nil])),
        Home(@"/dev/sda2", @"ext4", 250 * GB, 40 * GB, With(@"system", @"Ubuntu 24.04.1 LTS (24.04)")), nil]),
        @"stop.sameStart");
    SAME(stop->title, @"LumenStep can't share this drive with Ubuntu 24.04.1 LTS");

    // What the engine finds at the last moment is explained the same way.
    drive = WindowsPC(nil, nil);
    share = [drive shareOrStop:NULL];
    LIShare *debian = [DebianPC(nil, nil) shareOrStop:NULL];
    CHECK(share != nil && debian != nil);
    if (!share || !debian) return;
    stop = [LIStop stopForInstallFailure:@"asleep" drive:drive share:share state:@"untouched"];
    Complete(stop, @"stop.asleepWindows");
    CHECK(stop->choosesAgain);
    Complete([LIStop stopForInstallFailure:@"unclean" drive:drive share:share state:@"untouched"], @"stop.uncleanWindows");
    Complete([LIStop stopForInstallFailure:@"cannot-share" drive:drive share:share state:@"untouched"], @"stop.layout");
    Complete([LIStop stopForInstallFailure:@"drive-changed" drive:drive share:share state:@"untouched"], @"stop.changed");
    Complete([LIStop stopForInstallFailure:@"bad-request" drive:drive share:share state:@"untouched"], @"stop.before");
    Complete([LIStop stopForInstallFailure:@"asleep" drive:drive share:debian state:@"untouched"], @"stop.asleep");
    Complete([LIStop stopForInstallFailure:@"unclean" drive:drive share:debian state:@"untouched"], @"stop.unclean");
    // Once the drive has been changed, nothing was erased and nothing is promised.
    stop = [LIStop stopForInstallFailure:@"install-failed" drive:drive share:share state:@"changed"];
    Complete(stop, @"stop.failedBeside");
    CHECK(!stop->choosesAgain);
    CHECK([stop->message rangeOfString:@"beside Windows 11 on Samsung SSD 980 PRO"].location != NSNotFound);
    CHECK([stop->message rangeOfString:@"Nothing"].location == NSNotFound);
    CHECK([stop->message rangeOfString:@"erased"].location == NSNotFound);
    // A reassuring code never outranks what the engine says about the drive.
    Complete([LIStop stopForInstallFailure:@"asleep" drive:drive share:share state:@"changed"], @"stop.failedBeside");
    Complete([LIStop stopForInstallFailure:@"asleep" drive:drive share:share state:@"unknown"], @"stop.unknown");
    Complete([LIStop stopForInstallFailure:@"asleep" drive:drive share:share state:nil], @"stop.unknown");
    // Without a share, a whole-drive failure reads as before.
    Complete([LIStop stopForInstallFailure:@"install-failed" drive:drive share:nil state:@"changed"], @"stop.failed");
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
    TestMedium();
    TestPlaces();
    TestRequest();
    TestSomeoneElse();
    TestSharing();
    TestDetails();
    TestLanguages([resources stringByAppendingPathComponent:@"English.lproj"]);
    [pool release];
    if (failures) { fprintf(stderr, "%d installer model checks failed\n", failures); return 1; }
    printf("Installer model passed\n");
    return 0;
}
