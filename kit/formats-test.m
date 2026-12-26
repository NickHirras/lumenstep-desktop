// SPDX-License-Identifier: LGPL-2.1-or-later
// What an app shows and reads under the formats of a place. Each place is the
// set of variables region-formats writes for that country (desktop/formats.tsv).
// No locale need be installed, and nothing outside this process is changed.
#import <LumenStep/LumenDate.inc>

#define CHECK(got, wanted) NSCAssert([(got) isEqual:(wanted)], @"%@: %@, not %@", place, (got), (wanted))

static NSString *place;
static NSString *config;

// time, numbers, paper and units as the table gives them to a country.
static void live(NSString *country, const char *time, const char *numbers, const char *regional) {
    place = country;
    unsetenv("LC_ALL");
    setenv("LANG", "en_US.UTF-8", 1);
    setenv("LC_TIME", time, 1);
    setenv("LC_NUMERIC", numbers, 1);
    setenv("LC_PAPER", regional, 1);
    setenv("LC_MEASUREMENT", regional, 1);
}

// The person's own choice of clock, as the shell saves it. It is read again as soon as it changes.
static void choose(NSString *clock) {
    NSString *path = [config stringByAppendingPathComponent:@"lumenstep-clock.json"];
    if (clock) [[NSString stringWithFormat:@"{\"clock_format\": \"%@\"}\n", clock] writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:NULL];
    else [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

// The country chosen under Formats in System Settings, as the shell keeps it for the account.
static void account(NSString *lines) {
    NSString *path = [config stringByAppendingPathComponent:@"lumenstep-formats.conf"];
    if (lines) [lines writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    else [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

// Every form a date is shown in is read back as the same day.
static void roundTrip(NSCalendarDate *day) {
    NSArray *shown = [NSArray arrayWithObjects:LMFormatCivilDay(day), LMFormatDate(day, nil, LMDateYear),
        LMFormatDate(day, nil, LMDateYear | LMDateLong), LMFormatDate(day, nil, LMDateYear | LMDateWeekday),
        LMFormatDate(day, nil, LMDateYear | LMDateWeekday | LMDateLong), nil];
    for (NSString *text in shown) NSCAssert([LMParseCivilDay(text) isEqual:day], @"%@: %@ read as %@", place, text, LMParseCivilDay(text));
    for (int hour = 0; hour < 24; hour++) {
        NSInteger h = -1, m = -1;
        NSString *text = LMFormatClock(hour, 5);
        NSCAssert(LMParseClock(text, &h, &m) && h == hour && m == 5, @"%@: %@ read as %ld:%ld", place, text, (long)h, (long)m);
    }
    double read = 0;
    NSString *number = LMFormatNumber(1234567.891, 2);
    NSCAssert(LMParseNumber(number, &read) && fabs(read - 1234567.89) < 1e-6, @"%@: %@ read as %f", place, number, read);
    NSCAssert(LMParseNumber(LMFormatInteger(-1234567), &read) && read == -1234567, @"%@: a whole number read as %f", place, read);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char made[] = "/tmp/lumen-formats-XXXXXX";
    NSCAssert(mkdtemp(made), @"a private folder");
    config = [NSString stringWithUTF8String:made];
    setenv("XDG_CONFIG_HOME", made, 1);
    // The computer's own locale is a file of this test, and there is none yet.
    NSString *computer = [config stringByAppendingPathComponent:@"locale.conf"];
    setenv("LUMEN_LOCALE_FILE", [computer UTF8String], 1);

    // Christmas Day 2026, a Friday, five past two in the afternoon in Chicago.
    NSTimeZone *zone = [NSTimeZone timeZoneWithName:@"America/Chicago"];
    NSCalendarDate *moment = [NSCalendarDate dateWithYear:2026 month:12 day:25 hour:14 minute:5 second:9 timeZone:zone];
    NSCalendarDate *day = LMCivilDay(2026, 12, 25), *early = LMCivilDay(2026, 3, 4);
    NSInteger h, m, year, month, date;
    double number;

    live(@"United States", "en_US.UTF-8", "en_US.UTF-8", "en_US.UTF-8");
    CHECK(LMFormatCivilDay(day), @"12/25/2026");
    CHECK(LMFormatCivilDay(early), @"03/04/2026");
    CHECK(LMFormatDate(moment, nil, 0), @"Dec 25");
    CHECK(LMFormatDate(moment, nil, LMDateYear), @"Dec 25, 2026");
    CHECK(LMFormatDate(moment, nil, LMDateWeekday), @"Fri, Dec 25");
    CHECK(LMFormatDate(moment, nil, LMDateLong), @"December 25");
    CHECK(LMFormatDate(moment, nil, LMDateWeekday | LMDateLong | LMDateYear), @"Friday, December 25, 2026");
    CHECK(LMFormatTime(moment, nil, NO), @"2:05 PM");
    CHECK(LMFormatTime(moment, nil, YES), @"2:05:09 PM");
    CHECK(LMFormatClock(0, 0), @"12:00 AM");
    CHECK(LMFormatClock(12, 30), @"12:30 PM");
    CHECK(LMFormatHour(9), @"9 AM");
    CHECK(LMFormatDateTime(moment, nil, LMDateYear), @"Dec 25, 2026, 2:05 PM");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures | LMDateSeconds), @"12/25/2026, 2:05:09 PM");
    // The same instant on another zone's calendar: it is already Boxing Day in Tokyo.
    CHECK(LMFormatDateTime(moment, [NSTimeZone timeZoneWithName:@"Asia/Tokyo"], LMDateYear), @"Dec 26, 2026, 5:05 AM");
    CHECK(LMFormatInteger(1234567), @"1,234,567");
    CHECK(LMFormatInteger(-999), @"-999");
    CHECK(LMFormatInteger(1000), @"1,000");
    CHECK(LMFormatNumber(1234567.891, 2), @"1,234,567.89");
    CHECK(LMFormatNumber(-0.001, 2), @"0.00");
    NSCAssert(LMWeekStart() == 0 && LMWeekColumn(0) == 0 && LMWeekColumn(6) == 6, @"a week starts on Sunday");
    NSCAssert(LMUnitsUS() && LMPaperLetter() && !LMClock24(), @"miles, Letter and a 12-hour clock");
    NSCAssert(LMParseDateParts(@"3/4/2026", &year, &month, &date) && month == 3 && date == 4, @"month first");
    NSCAssert(LMParseDateParts(@"3/4/26", &year, NULL, NULL) && year == 2026, @"a short year is this century's");
    roundTrip(day);
    roundTrip(early);

    live(@"Britain", "en_GB.UTF-8", "en_GB.UTF-8", "en_GB.UTF-8");
    CHECK(LMFormatCivilDay(day), @"25/12/2026");
    CHECK(LMFormatCivilDay(early), @"04/03/2026");
    CHECK(LMFormatDate(moment, nil, 0), @"25 Dec");
    CHECK(LMFormatDate(moment, nil, LMDateYear), @"25 Dec 2026");
    CHECK(LMFormatDate(moment, nil, LMDateWeekday), @"Fri 25 Dec");
    CHECK(LMFormatDate(moment, nil, LMDateWeekday | LMDateLong | LMDateYear), @"Friday, 25 December 2026");
    CHECK(LMFormatTime(moment, nil, NO), @"14:05");
    CHECK(LMFormatClock(9, 5), @"09:05");
    CHECK(LMFormatHour(9), @"09:00");
    CHECK(LMFormatDateTime(moment, nil, LMDateYear), @"25 Dec 2026, 14:05");
    CHECK(LMFormatNumber(1234567.891, 2), @"1,234,567.89");
    NSCAssert(LMWeekStart() == 1 && LMWeekColumn(1) == 0 && LMWeekColumn(0) == 6, @"a week starts on Monday");
    NSCAssert(!LMUnitsUS() && !LMPaperLetter() && LMClock24(), @"metric, A4 and a 24-hour clock");
    NSCAssert(LMParseDateParts(@"3/4/2026", &year, &month, &date) && month == 4 && date == 3, @"day first");
    NSCAssert(LMParseDateParts(@"4.3.26", NULL, &month, &date) && month == 3 && date == 4, @"any of the three marks");
    // Unmistakable anywhere: the year first in four figures, and a month by name.
    NSCAssert([LMParseCivilDay(@"2026-03-04") isEqual:early] && [LMParseCivilDay(@"2026/3/4") isEqual:early], @"year first");
    NSCAssert([LMParseCivilDay(@"4 March 2026") isEqual:early] && [LMParseCivilDay(@"mar 4, 2026") isEqual:early]
        && [LMParseCivilDay(@"Wednesday, 4 Mar 26") isEqual:early], @"the month by name");
    NSCAssert(!LMParseCivilDay(@"31/02/2026") && !LMParseCivilDay(@"25/13/2026") && !LMParseCivilDay(@"25/12")
        && !LMParseCivilDay(@"25/12/2026 x") && !LMParseCivilDay(@"") && !LMParseCivilDay(@"soon")
        && !LMParseCivilDay(@"1/2/3/4") && !LMParseCivilDay(@"25 Dec Jan 2026") && !LMParseCivilDay(@"25/12/202"), @"no date");
    roundTrip(day);
    roundTrip(early);

    // Germany: English words, Britain's order and clock, the decimal point, and Germany's own paper and units.
    live(@"Germany", "en_GB.UTF-8", "en_US.UTF-8", "de_DE.UTF-8");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 14:05");
    CHECK(LMFormatDate(moment, nil, LMDateLong | LMDateYear), @"25 December 2026");
    CHECK(LMFormatNumber(1234567.891, 2), @"1,234,567.89");
    NSCAssert(LMWeekStart() == 1 && !LMUnitsUS() && !LMPaperLetter() && LMClock24(), @"Monday, metric, A4, 24 hours");
    roundTrip(day);
    roundTrip(early);

    // Japan: the year first. The month still comes before the day in words.
    live(@"Japan", "en_DK.UTF-8", "en_US.UTF-8", "ja_JP.UTF-8");
    CHECK(LMFormatCivilDay(day), @"2026-12-25");
    CHECK(LMFormatCivilDay(early), @"2026-03-04");
    CHECK(LMFormatDate(moment, nil, LMDateWeekday), @"Fri, Dec 25");
    CHECK(LMFormatDate(moment, nil, LMDateYear), @"Dec 25, 2026");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"2026-12-25, 14:05");
    CHECK(LMFormatNumber(1234567.891, 2), @"1,234,567.89");
    NSCAssert(LMParseDateParts(@"26-3-4", &year, &month, &date) && year == 2026 && month == 3 && date == 4, @"year first");
    NSCAssert(LMWeekStart() == 1 && !LMUnitsUS() && !LMPaperLetter() && LMClock24(), @"Monday, metric, A4, 24 hours");
    roundTrip(day);
    roundTrip(early);

    // India groups digits in its own way and keeps a 12-hour clock. Mexico prints on Letter in centimetres.
    live(@"India", "en_IN.UTF-8", "en_IN.UTF-8", "en_IN.UTF-8");
    CHECK(LMFormatInteger(1234567), @"12,34,567");
    CHECK(LMFormatInteger(123456), @"1,23,456");
    CHECK(LMFormatNumber(1234567.891, 2), @"12,34,567.89");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 2:05 PM");
    NSCAssert(LMParseNumber(@"12,34,567.5", &number) && number == 1234567.5 && !LMParseNumber(@"1,234,567", &number), @"lakhs");
    NSCAssert(LMWeekStart() == 0 && !LMClock24(), @"Sunday, 12 hours");
    roundTrip(day);
    live(@"Mexico", "en_IN.UTF-8", "en_US.UTF-8", "es_MX.UTF-8");
    NSCAssert(LMPaperLetter() && !LMUnitsUS(), @"Letter, metric");
    // Australia speaks of the afternoon, whatever its glibc locale writes.
    live(@"Australia", "en_AU.UTF-8", "en_AU.UTF-8", "en_AU.UTF-8");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 2:05 PM");
    NSCAssert(LMWeekStart() == 1, @"Monday");

    // A locale someone chose by hand is written its own way. Nothing has to be installed for it.
    live(@"German by hand", "de_DE.UTF-8", "de_DE.UTF-8", "de_DE.UTF-8");
    CHECK(LMFormatCivilDay(day), @"25.12.2026");
    CHECK(LMFormatNumber(1234567.891, 2), @"1.234.567,89");
    NSCAssert(LMParseNumber(@"1.234.567,89", &number) && fabs(number - 1234567.89) < 1e-6 && LMParseNumber(@"0,5", &number), @"a comma");
    roundTrip(day);
    live(@"Swiss by hand", "de_CH.UTF-8", "de_CH.UTF-8", "de_CH.UTF-8");
    CHECK(LMFormatNumber(1234567.891, 2), @"1’234’567.89");
    roundTrip(day);

    // What is read, whatever the place.
    live(@"Britain", "en_GB.UTF-8", "en_GB.UTF-8", "en_GB.UTF-8");
    struct { NSString *typed; int hour, minute; } times[] = {
        {@"14:05", 14, 5}, {@"2:05 PM", 14, 5}, {@"2.05pm", 14, 5}, {@"2 pm", 14, 0}, {@"12 AM", 0, 0}, {@"12:30 p.m.", 12, 30},
        {@"0:00", 0, 0}, {@"9", 9, 0}, {@"1405", 14, 5}, {@" 7:45 a ", 7, 45}, {@"23:59", 23, 59}, {@"2:05", 2, 5}};
    for (size_t i = 0; i < sizeof times / sizeof *times; i++)
        NSCAssert(LMParseClock(times[i].typed, &h, &m) && h == times[i].hour && m == times[i].minute,
            @"%@ read as %ld:%ld", times[i].typed, (long)h, (long)m);
    for (NSString *typed in [NSArray arrayWithObjects:@"", @"24:00", @"13 PM", @"0 AM", @"2:5", @"2:60", @"noon", @"2:05 XM",
        @"14:05:09", @"12345", @"-1:00", nil])
        NSCAssert(!LMParseClock(typed, &h, &m), @"%@ is no time", typed);
    for (NSString *typed in [NSArray arrayWithObjects:@"", @"1,23", @"1,2345", @"12,34,567", @"1.2.3", @"abc", @"1e5", @"1,,234", @"-", nil])
        NSCAssert(!LMParseNumber(typed, &number), @"%@ is no number", typed);
    NSCAssert(LMParseNumber(@"1234567.5", &number) && number == 1234567.5 && LMParseNumber(@"-0.25", &number) && number == -0.25
        && LMParseNumber(@".5", &number) && number == 0.5 && LMParseNumber(@"7", &number) && number == 7, @"plain numbers");

    // The person's own clock wins over the place's, and an open app follows a change to it.
    choose(@"12h");
    CHECK(LMFormatTime(moment, nil, NO), @"2:05 PM");
    CHECK(LMFormatHour(14), @"2 PM");
    CHECK(LMFormatCivilDay(day), @"25/12/2026");
    choose(@"24h");
    live(@"United States", "en_US.UTF-8", "en_US.UTF-8", "en_US.UTF-8");
    CHECK(LMFormatTime(moment, nil, NO), @"14:05");
    choose(@"auto");
    CHECK(LMFormatTime(moment, nil, NO), @"2:05 PM");
    choose(nil);

    // No locale at all, the C locale and a name nobody has are the language's: the United States'.
    for (NSString *name in [NSArray arrayWithObjects:@"", @"C", @"C.UTF-8", @"POSIX", @"xx_XX.UTF-8", @"../../etc/passwd",
        @"en_GB_and_a_name_far_too_long_to_be_a_locale", nil]) {
        live(name, [name UTF8String], [name UTF8String], [name UTF8String]);
        setenv("LANG", [name UTF8String], 1);
        CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"12/25/2026, 2:05 PM");
        NSCAssert(LMWeekStart() == 0 && LMUnitsUS() && LMPaperLetter(), @"%@ is the United States", name);
    }
    // A session that was given no locale has the computer's, as the panel does.
    [@"# as region-formats writes it\nLANG=en_US.UTF-8\nLC_TIME=\"en_GB.UTF-8\"\nLC_PAPER = en_GB.UTF-8\n" writeToFile:computer
        atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [NSThread sleepForTimeInterval:2.1];
    for (const char *name = "LC_ALL\0LANG\0LC_TIME\0LC_NUMERIC\0LC_PAPER\0LC_MEASUREMENT\0"; *name; name += strlen(name) + 1) unsetenv(name);
    place = @"the computer's locale";
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 14:05");
    NSCAssert(LMWeekStart() == 1 && !LMPaperLetter() && LMUnitsUS(), @"each kind from its own line, and the rest from LANG");
    setenv("LANG", "en_US.UTF-8", 1);
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"12/25/2026, 2:05 PM");
    [[NSFileManager defaultManager] removeItemAtPath:computer error:NULL];

    // The country a person chose for their account comes before what the session was started with, so an app
    // that is open follows the choice the next time it writes. Here the session is the United States'.
    live(@"the account's choice", "en_US.UTF-8", "en_US.UTF-8", "en_US.UTF-8");
    account(@"COUNTRY=DE\nLC_TIME=en_GB.UTF-8\nLC_NUMERIC=en_US.UTF-8\nLC_PAPER=de_DE.UTF-8\nLC_MEASUREMENT=de_DE.UTF-8\n"
        "LC_MONETARY=de_DE.UTF-8\n");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 14:05");
    CHECK(LMFormatNumber(1234.56, 2), @"1,234.56");
    NSCAssert(LMWeekStart() == 1 && !LMPaperLetter() && !LMUnitsUS(), @"Germany's week, paper and units");
    account(@"COUNTRY=JP\nLC_TIME=en_DK.UTF-8\n");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"2026-12-25, 14:05");
    NSCAssert(LMPaperLetter() && LMUnitsUS(), @"a kind the choice does not name is the session's");
    // What a choice would look like, before it is made: the sheet's example, and the account's own again after it.
    LMFormatsPreview(@"en_IN.UTF-8", @"en_IN.UTF-8", @"en_IN.UTF-8", @"en_IN.UTF-8");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"25/12/2026, 2:05 PM");
    CHECK(LMFormatNumber(1234567.5, 1), @"12,34,567.5");
    NSCAssert(!LMPaperLetter() && !LMUnitsUS() && LMWeekStart() == 0, @"India's paper, units and week");
    LMFormatsEndPreview();
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"2026-12-25, 14:05");
    // LC_ALL is for whoever tests one program, and still comes first.
    setenv("LC_ALL", "en_US.UTF-8", 1);
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"12/25/2026, 2:05 PM");
    unsetenv("LC_ALL");
    // A damaged file and one that is gone leave the session's.
    account(@"COUNTRY\nLC_TIME\n=\n\x01\n");
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"12/25/2026, 2:05 PM");
    account(@"LC_TIME=en_GB.UTF-8\n");
    CHECK(LMFormatCivilDay(day), @"25/12/2026");
    account(nil);
    CHECK(LMFormatDateTime(moment, nil, LMDateFigures), @"12/25/2026, 2:05 PM");

    // LC_ALL comes before the category, and a modifier or a codeset is no part of the name.
    live(@"LC_ALL", "en_US.UTF-8", "en_US.UTF-8", "en_US.UTF-8");
    setenv("LC_ALL", "sr_RS@latin", 1);
    CHECK(LMFormatCivilDay(day), @"25.12.2026");
    setenv("LC_ALL", "en_GB.ISO-8859-15@euro", 1);
    CHECK(LMFormatCivilDay(day), @"25/12/2026");
    unsetenv("LC_ALL");

    // Every row of the table can be written and read back.
    for (size_t i = 0; i < sizeof LMFormatsLocales / sizeof *LMFormatsLocales; i++) {
        const char *name = LMFormatsLocales[i].name;
        NSCAssert(i == 0 || strcmp(LMFormatsLocales[i - 1].name, name) < 0, @"%s is out of order", name);
        NSCAssert(LMFormatsNamed(name) == &LMFormatsLocales[i], @"%s is not found", name);
        live([NSString stringWithUTF8String:name], name, name, name);
        NSCAssert([LMParseCivilDay(LMFormatCivilDay(early)) isEqual:early], @"%s: %@", name, LMFormatCivilDay(early));
        NSCAssert(LMParseNumber(LMFormatNumber(1234567.25, 2), &number) && number == 1234567.25, @"%s: %@", name, LMFormatNumber(1234567.25, 2));
    }
    [[NSFileManager defaultManager] removeItemAtPath:config error:NULL];
    [pool drain];
    printf("LumenKit formats of a place: written and read back passed\n");
    return 0;
}
