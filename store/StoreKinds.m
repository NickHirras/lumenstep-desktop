// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreKinds.h"

NSString *StoreText(NSString *key) {
    return [[NSBundle mainBundle] localizedStringForKey:key value:key table:nil];
}

static NSString *environment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}

static NSString *firstExecutable(NSArray *paths) {
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *path in paths)
        if ([path length] && [files isExecutableFileAtPath:path]) return path;
    return nil;
}

// A type as the system writes it: two plain parts around one slash.
static BOOL isType(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || ![text length] || [text length] > 127) return NO;
    NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-"] invertedSet];
    NSArray *parts = [text componentsSeparatedByString:@"/"];
    if ([parts count] != 2) return NO;
    for (NSString *part in parts)
        if (![part length] || [part rangeOfCharacterFromSet:other].location != NSNotFound) return NO;
    return YES;
}

// One line of everyday words, whoever sent them.
static NSString *oneLine(id text, NSUInteger limit) {
    if (![text isKindOfClass:[NSString class]]) return @"";
    NSString *line = [[text componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]]
        componentsJoinedByString:@" "];
    line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    return [line length] > limit ? [line substringToIndex:limit] : line;
}

@implementation StoreKindApp
- (void)dealloc {
    [package release]; [name release]; [summary release]; [desktop release]; [icon release];
    [super dealloc];
}
@end

@implementation StoreKinds
- (id)initWithType:(NSString *)kind name:(NSString *)words file:(NSString *)path delegate:(id)owner {
    if (!(self = [super init])) return nil;
    if (!isType(kind)) { [self release]; return nil; }
    type = [kind copy];
    name = [oneLine(words, 80) copy];
    BOOL folder = NO;
    if ([path isKindOfClass:[NSString class]] && [path isAbsolutePath] &&
        [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&folder] && !folder)
        file = [[path stringByStandardizingPath] copy];
    delegate = owner;
    return self;
}

- (void)dealloc {
    [self cancel];
    [type release]; [name release]; [file release]; [installing release]; [apps release];
    [super dealloc];
}

- (NSString *)type { return type; }
- (NSString *)name { return name; }
- (NSString *)file { return file; }
- (NSString *)fileName { return [file lastPathComponent]; }
- (NSArray *)apps { return apps; }
- (BOOL)isLoading { return loading; }
- (BOOL)isComplete { return complete; }
- (NSString *)installing { return installing; }
- (void)setInstalling:(NSString *)package {
    [installing autorelease];
    installing = [package copy];
}

- (StoreKindApp *)appForPackage:(NSString *)package {
    for (StoreKindApp *app in apps) if ([app->package isEqual:package]) return app;
    return nil;
}

- (void)cancel {
    delegate = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([task isRunning]) [task terminate];
    [task release]; task = nil;
    [reader release]; reader = nil;
    loading = NO;
}

// The answer, or none: either way the page stops waiting.
- (void)finish:(NSDictionary *)answer {
    loading = NO;
    complete = [[answer objectForKey:@"catalog"] boolValue];
    NSMutableArray *found = [NSMutableArray array];
    id listed = [answer objectForKey:@"apps"];
    if ([listed isKindOfClass:[NSArray class]]) for (NSDictionary *entry in listed) {
        if (![entry isKindOfClass:[NSDictionary class]]) continue;
        NSString *package = oneLine([entry objectForKey:@"package"], 127);
        NSString *title = oneLine([entry objectForKey:@"name"], 80);
        if (![package length] || ![title length]) continue;
        StoreKindApp *app = [[StoreKindApp new] autorelease];
        app->package = [package copy];
        app->name = [title copy];
        app->summary = [oneLine([entry objectForKey:@"summary"], 160) copy];
        app->desktop = [oneLine([entry objectForKey:@"desktop"], 255) copy];
        NSString *picture = [entry objectForKey:@"icon"];
        if ([picture isKindOfClass:[NSString class]] && [picture isAbsolutePath])
            app->icon = [[NSImage alloc] initWithContentsOfFile:picture];
        [found addObject:app];
    }
    [apps release];
    apps = [found copy];
    [delegate kindsDidLoad:self];
}

- (void)load {
    if (loading) return;
    NSString *script = environment("LUMEN_STORE_APP_KINDS") ?:
        [[NSBundle mainBundle] pathForResource:@"app_kinds" ofType:@"py"];
    NSString *python = firstExecutable([NSArray arrayWithObjects:@"/usr/bin/python3", nil]);
    if (!script || !python) { [self finish:nil]; return; }
    NSPipe *pipe = [NSPipe pipe];
    task = [NSTask new];
    [task setLaunchPath:python];
    [task setArguments:[NSArray arrayWithObjects:@"-I", script, @"--type", type, nil]];
    [task setStandardOutput:pipe];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    reader = [[pipe fileHandleForReading] retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(answered:)
        name:NSFileHandleReadToEndOfFileCompletionNotification object:reader];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        [[NSNotificationCenter defaultCenter] removeObserver:self];
        [task release]; task = nil;
        [reader release]; reader = nil;
        [self finish:nil];
        return;
    }
    loading = YES;
    [reader readToEndOfFileInBackgroundAndNotify];
}

- (void)answered:(NSNotification *)note {
    NSData *data = [[note userInfo] objectForKey:NSFileHandleNotificationDataItem];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [task release]; task = nil;
    [reader release]; reader = nil;
    id answer = [data length] ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    [self finish:[answer isKindOfClass:[NSDictionary class]] ? answer : nil];
}

- (BOOL)openWith:(StoreKindApp *)app {
    NSString *opener = firstExecutable([NSArray arrayWithObjects:environment("LUMEN_OPEN") ?: @"",
        @"/usr/lib/lumenstep/bin/lumen-open", @"/work/open/start", nil]);
    if (!opener || !file || ![app->desktop length]) return NO;
    @try {
        [NSTask launchedTaskWithLaunchPath:opener arguments:
            [NSArray arrayWithObjects:@"--with", app->desktop, @"--", file, nil]];
    } @catch (NSException *exception) {
        return NO;
    }
    return YES;
}
@end
