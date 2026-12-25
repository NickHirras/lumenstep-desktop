// SPDX-License-Identifier: GPL-2.0-or-later
// Opens a file in its app. When nothing on the computer opens that kind of
// file, says so and leads to apps that do. Every way of opening a file comes
// here: Files and Mail through kit/LumenOpen.h, the Dock and other programs
// through xdg-open. See open/README.md.
//
//   lumen-open FILE               open it, or ask in a small window
//   lumen-open --probe FILE       open it, or print what to ask as JSON
//   lumen-open --find-apps FILE   show apps for its kind in the Store
//   lumen-open --alternative FILE open it in the app the question offered
//   lumen-open --with ID FILE     open it in one app, and remember that app
//                                 for the kind when nothing else claims it
//   lumen-open --claims FOLDER    write the hidden entry that brings programs
//                                 which ask the system for a default app here
//
// The file is only read to tell its kind. It is never changed, moved or sent
// anywhere.
#import <AppKit/AppKit.h>
#import <GNUstepGUI/GSTheme.h>
#import <gio/gio.h>
#import <gio/gdesktopappinfo.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenOpen.h"

typedef enum { LOOpens, LOAsks, LOProgram, LOUnknown, LOMissing } LOVerdict;

static NSString *LOText(NSString *key) {
    return [[NSBundle mainBundle] localizedStringForKey:key value:key table:nil];
}

static NSString *LOEnvironment(const char *name) {
    const char *value = getenv(name);
    return value && *value ? [NSString stringWithUTF8String:value] : nil;
}

// The kinds that deserve a well-known app, shared with the Store.
static NSDictionary *LOTable(void) {
    static NSDictionary *table;
    if (table) return table;
    NSString *path = LOEnvironment("LUMEN_OPEN_KINDS")
        ?: [[NSBundle mainBundle] pathForResource:@"kinds" ofType:@"json"];
    NSData *data = path ? [NSData dataWithContentsOfFile:path] : nil;
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    table = [([parsed isKindOfClass:[NSDictionary class]] ? parsed : [NSDictionary dictionary]) retain];
    return table;
}

static BOOL LOListed(NSArray *types, const char *type) {
    for (NSString *listed in types)
        if ([listed isKindOfClass:[NSString class]] && g_content_type_equals(type, [listed UTF8String])) return YES;
    return NO;
}

static NSString *LOKind(const char *type) {
    NSArray *kinds = [LOTable() objectForKey:@"kinds"];
    for (NSDictionary *kind in kinds) {
        if (LOListed([kind objectForKey:@"types"], type)) return [kind objectForKey:@"id"];
        for (NSString *parent in [kind objectForKey:@"parents"])
            if (g_content_type_is_a(type, [parent UTF8String])) return [kind objectForKey:@"id"];
    }
    for (NSDictionary *kind in kinds) {
        NSString *prefix = [kind objectForKey:@"prefix"];
        if ([prefix length] && g_str_has_prefix(type, [prefix UTF8String])) return [kind objectForKey:@"id"];
    }
    return nil;
}

static NSString *LOProgramFamily(const char *type) {
    NSDictionary *programs = [LOTable() objectForKey:@"programs"];
    for (NSString *family in [NSArray arrayWithObjects:@"windows", @"mac", @"android", @"other", nil])
        if (LOListed([programs objectForKey:family], type)) return family;
    return nil;
}

// Text an editor shows as it was written: anything named text, and the
// few kinds filed elsewhere that people still read and write as text.
static BOOL LOReadsAsText(const char *type) {
    if (!g_content_type_is_a(type, "text/plain") && !g_content_type_equals(type, "application/x-zerosize")) return NO;
    return g_str_has_prefix(type, "text/") || LOListed([LOTable() objectForKey:@"text"], type);
}

@interface LOFile : NSObject {
@public
    NSString *path, *name, *type, *words, *kind, *family;
    LOVerdict verdict;
    GAppInfo *app;          // Opens the file.
    GAppInfo *alternative;  // Shows it, though it was not made for the kind.
}
+ (LOFile *)fileAt:(NSString *)path;
- (BOOL)launch:(GAppInfo *)with error:(NSString **)problem;
- (NSDictionary *)question;
- (BOOL)showApps;
@end

@implementation LOFile
- (void)dealloc {
    if (app) g_object_unref(app);
    if (alternative) g_object_unref(alternative);
    [path release]; [name release]; [type release]; [words release]; [kind release]; [family release];
    [super dealloc];
}

// This app's own hidden entry (see LOWriteClaims). It stands in where no app
// opens a kind, so it never counts as an app that does.
static const char *const LOEntry = LMOpenerDesktopID;

static BOOL LOIsOwn(GAppInfo *info) {
    const char *identifier = info ? g_app_info_get_id(info) : NULL;
    return identifier && !strcmp(identifier, LOEntry);
}

// An app that names this kind itself, not one that reaches it through what
// the file is underneath. A Word document is a zip archive underneath, and
// that makes Files no way to read it.
static GAppInfo *LOAppFor(const char *type) {
    GList *named = g_app_info_get_recommended_for_type(type);
    GAppInfo *chosen = g_app_info_get_default_for_type(type, FALSE), *app = NULL;
    for (GList *item = named; item; item = item->next) {
        if (LOIsOwn(item->data)) continue;
        if (!app) app = item->data;
        if (chosen && g_app_info_equal(item->data, chosen)) { app = item->data; break; }
    }
    if (app) g_object_ref(app);
    if (chosen) g_object_unref(chosen);
    g_list_free_full(named, g_object_unref);
    return app;
}

// The app that shows a file as text.
static GAppInfo *LOTextApp(const char *type) {
    GAppInfo *app = g_app_info_get_default_for_type(type, FALSE);
    if (!LOIsOwn(app)) return app;
    g_object_unref(app);
    return g_app_info_get_default_for_type("text/plain", FALSE);
}

+ (LOFile *)fileAt:(NSString *)location {
    LOFile *file = [[self new] autorelease];
    if ([location hasPrefix:@"file:"]) {
        gchar *local = g_filename_from_uri([location UTF8String], NULL, NULL);
        location = local ? [NSString stringWithUTF8String:local] : location;
        g_free(local);
    }
    if (![location isAbsolutePath])
        location = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:location];
    file->path = [[location stringByStandardizingPath] copy];
    file->name = [[file->path lastPathComponent] copy];
    file->verdict = LOMissing;

    GFile *target = g_file_new_for_path([file->path fileSystemRepresentation]);
    GFileInfo *info = g_file_query_info(target,
        G_FILE_ATTRIBUTE_STANDARD_CONTENT_TYPE "," G_FILE_ATTRIBUTE_STANDARD_DISPLAY_NAME,
        G_FILE_QUERY_INFO_NONE, NULL, NULL);
    g_object_unref(target);
    if (!info) return file;
    const char *type = g_file_info_get_content_type(info);
    const char *shown = g_file_info_get_display_name(info);
    if (shown && *shown) { [file->name release]; file->name = [[NSString alloc] initWithUTF8String:shown]; }
    file->type = [[NSString alloc] initWithUTF8String:type ?: "application/octet-stream"];
    g_object_unref(info);
    type = [file->type UTF8String];

    gchar *description = g_content_type_get_description(type);
    file->words = [[NSString alloc] initWithUTF8String:description ?: ""];
    g_free(description);
    file->kind = [LOKind(type) copy];

    file->app = LOAppFor(type);
    // An empty file has no kind of its own yet. It opens as text, the way a
    // new note would.
    BOOL empty = g_content_type_equals(type, "application/x-zerosize");
    if (!file->app && LOReadsAsText(type) && !file->kind)
        file->app = LOTextApp(empty ? "text/plain" : type);
    if (file->app) { file->verdict = LOOpens; return file; }
    file->family = [LOProgramFamily(type) copy];
    if (file->family) { file->verdict = LOProgram; return file; }
    if (g_content_type_is_unknown(type)) { file->verdict = LOUnknown; return file; }
    file->verdict = LOAsks;
    // Text underneath opens in the editor, though seldom as its author
    // meant it to look.
    if (g_content_type_is_a(type, "text/plain")) file->alternative = LOTextApp(type);
    return file;
}

- (BOOL)launch:(GAppInfo *)with error:(NSString **)problem {
    if (!with) return NO;
    gchar *uri = g_filename_to_uri([path fileSystemRepresentation], NULL, NULL);
    GList *uris = g_list_prepend(NULL, uri);
    GError *error = NULL;
    gboolean started = uri && g_app_info_launch_uris(with, uris, NULL, &error);
    if (!started && problem) *problem = [NSString stringWithUTF8String:g_app_info_get_display_name(with)];
    g_clear_error(&error);
    g_list_free(uris);
    g_free(uri);
    return started ? YES : NO;
}

- (NSString *)one {
    return kind ? LOText([NSString stringWithFormat:@"kind.%@.one", kind]) : nil;
}
// What follows "Apps that open" in the Store.
- (NSString *)many {
    if (kind) return LOText([NSString stringWithFormat:@"kind.%@.many", kind]);
    return [words length] ? [NSString stringWithFormat:LOText(@"kind.other.many"), words] : LOText(@"kind.unnamed.many");
}

// The words of the sheet or window: title, message, and the actions that
// apply. Without "find" there is nothing useful to offer, only to say why.
- (NSDictionary *)question {
    NSMutableDictionary *ask = [NSMutableDictionary dictionary];
    NSString *title = @"ask.title", *message = nil;
    switch (verdict) {
    case LOMissing: title = @"missing.title"; message = LOText(@"missing.message"); break;
    case LOUnknown: title = @"unknown.title"; message = LOText(@"unknown.message"); break;
    case LOProgram:
        title = @"program.title";
        message = LOText([@"program." stringByAppendingString:family]);
        break;
    default:
        if (kind) message = [NSString stringWithFormat:LOText(@"ask.message.kind"), [self one], [self many]];
        else if ([words length]) message = [NSString stringWithFormat:LOText(@"ask.message.other"), words];
        else message = LOText(@"ask.message.unnamed");
        [ask setObject:LOText(@"ask.find") forKey:@"find"];
        if (alternative)
            [ask setObject:[NSString stringWithFormat:LOText(@"ask.alternative"),
                [NSString stringWithUTF8String:g_app_info_get_display_name(alternative)]] forKey:@"alternative"];
    }
    [ask setObject:[NSString stringWithFormat:LOText(title), name] forKey:@"title"];
    [ask setObject:message forKey:@"message"];
    return ask;
}

// The Store, on apps for this kind of file. It is told the file so it can
// offer to open it once an app is there.
- (BOOL)showApps {
    NSString *store = LOEnvironment("LUMEN_OPEN_STORE") ?: @"/usr/lib/lumenstep/launch/store";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:store]) return NO;
    @try {
        [NSTask launchedTaskWithLaunchPath:store arguments:[NSArray arrayWithObjects:
            @"-OpensKind", type, @"-KindName", [self many], @"-ForFile", path, nil]];
    } @catch (NSException *exception) {
        return NO;
    }
    return YES;
}
@end

// ---- The small window, when no app's window is there to ask in ---------------

@interface LORoot : NSView
@end
@implementation LORoot
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().windowBg) set];
    NSRectFill([self bounds]);
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    LMReview *review = [LMReview activeIn:[self window]];
    return review ? [review performKeyEquivalent:event] : [super performKeyEquivalent:event];
}
@end

@interface LOController : NSObject {
    LOFile *file;
    NSDictionary *question;
    GSTheme *theme;
    LMUtilityWindow *window;
    BOOL failed;
}
- (id)initWithFile:(LOFile *)opened question:(NSDictionary *)words;
@end

@implementation LOController
- (id)initWithFile:(LOFile *)opened question:(NSDictionary *)words {
    if ((self = [super init])) {
        file = [opened retain];
        question = [words copy];
    }
    return self;
}
- (void)dealloc { [file release]; [question release]; [theme release]; [window release]; [super dealloc]; }

- (void)loadTheme {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *beside = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme", @"/theme/Lumen.theme",
        [beside stringByAppendingPathComponent:@"Lumen.theme"], nil];
    for (NSString *path in candidates) {
        if (![path length] || ![files fileExistsAtPath:path]) continue;
        GSTheme *found = [GSTheme loadThemeNamed:path];
        if (!found || ![NSStringFromClass([found class]) isEqual:@"LumenTheme"]) continue;
        theme = [found retain];
        [GSTheme setTheme:theme];
        return;
    }
}

- (void)ask:(NSDictionary *)words {
    LMReview *review = [LMReview presentIn:window header:0 title:[words objectForKey:@"title"]
        explanation:[words objectForKey:@"message"] confirm:[words objectForKey:@"find"]
        target:self action:@selector(answered:)];
    [review setConstructive:YES];
    if ([words objectForKey:@"alternative"]) [review offerAlternative:[words objectForKey:@"alternative"]];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self loadTheme];
    NSMenu *own = LMUtilityMenu(LOText(@"app.name"), @"", NO);
    [[NSApp mainMenu] removeItemAtIndex:[[NSApp mainMenu] indexOfItemWithSubmenu:own]];
    CGFloat header = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect content = NSMakeRect(0, 0, LMSizeSheet + 2 * LMSpace4, 216 + header);
    window = [[LMUtilityWindow alloc] initWithContentRect:content
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:LOText(@"app.name")];
    [window setReleasedWhenClosed:NO];
    LORoot *root = [[[LORoot alloc] initWithFrame:content] autorelease];
    [root setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [window setContentView:root];
    if (header > 0) [LMHeaderClass() attachTo:root title:LOText(@"app.name")];
    [window center];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
    [self ask:question];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closed:)
        name:NSWindowWillCloseNotification object:window];
}

- (void)closed:(NSNotification *)notification { [NSApp terminate:nil]; }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application { return YES; }

- (void)answered:(LMReview *)review {
    NSString *app = nil;
    if (failed) { [NSApp terminate:nil]; return; }
    if ([review choseAlternative]) {
        if ([file launch:file->alternative error:&app]) { [NSApp terminate:nil]; return; }
    } else if ([review confirmed]) {
        if ([file showApps]) { [NSApp terminate:nil]; return; }
    } else { [NSApp terminate:nil]; return; }
    // Say what went wrong where the question was, then leave.
    failed = YES;
    NSString *message = app ? [NSString stringWithFormat:LOText(@"failed.message"), app] : LOText(@"store.message");
    [self performSelector:@selector(ask:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSString stringWithFormat:LOText(app ? @"failed.title" : @"store.title"), file->name], @"title",
        message, @"message", nil] afterDelay:0];
}
@end

// ---- Command line -----------------------------------------------------------

static void LOPrint(NSDictionary *answer) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:answer options:0 error:NULL];
    fwrite([data bytes], 1, [data length], stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

// ---- The hidden entry ---------------------------------------------------------

// The well-known kinds, and programs made for another system, that no app on
// this computer names. Those are the files this app has something to say about.
static NSArray *LOUnclaimedTypes(void) {
    NSMutableArray *listed = [NSMutableArray array], *types = [NSMutableArray array];
    for (NSDictionary *kind in [LOTable() objectForKey:@"kinds"]) {
        NSArray *named = [kind objectForKey:@"types"];
        if ([named isKindOfClass:[NSArray class]]) [listed addObjectsFromArray:named];
    }
    NSDictionary *programs = [LOTable() objectForKey:@"programs"];
    for (NSString *family in [NSArray arrayWithObjects:@"windows", @"mac", @"android", nil]) {
        NSArray *named = [programs objectForKey:family];
        if ([named isKindOfClass:[NSArray class]]) [listed addObjectsFromArray:named];
    }
    NSCharacterSet *odd = [[NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.+-_/"] invertedSet];
    for (NSString *type in listed) {
        if (![type isKindOfClass:[NSString class]] || [types containsObject:type]) continue;
        if ([type rangeOfCharacterFromSet:odd].location != NSNotFound ||
            [[type componentsSeparatedByString:@"/"] count] != 2) continue;
        GAppInfo *app = LOAppFor([type UTF8String]);
        if (app) g_object_unref(app);
        else [types addObject:type];
    }
    return types;
}

static BOOL LOWriteIfChanged(NSString *path, NSString *text) {
    NSString *written = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if ([written isEqual:text]) return YES;
    return [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// A program's path as one word of a desktop entry's Exec line.
static NSString *LOExecWord(NSString *path) {
    NSMutableString *word = [NSMutableString stringWithString:path];
    for (NSString *mark in [NSArray arrayWithObjects:@"\\", @"\"", @"`", @"$", nil])
        [word replaceOccurrencesOfString:mark withString:[@"\\" stringByAppendingString:mark]
            options:NSLiteralSearch range:NSMakeRange(0, [word length])];
    [word replaceOccurrencesOfString:@"%" withString:@"%%" options:NSLiteralSearch range:NSMakeRange(0, [word length])];
    return [NSString stringWithFormat:@"\"%@\"", word];
}

// Firefox, GTK and Qt apps do not come here by themselves: they ask the system
// which app opens a kind of file and start that. So this app has a desktop
// entry of its own that names the kinds nothing here opens. The session lists
// FOLDER last among its data folders, which keeps the entry behind every real
// app, and the shell rewrites it when the apps on the computer change, so a
// kind leaves the entry as soon as an app for it is installed. It is hidden:
// All Apps, search and the Dock never show it.
static int LOWriteClaims(NSString *folder) {
    NSString *apps = [folder stringByAppendingPathComponent:@"applications"];
    if (![folder isAbsolutePath] || ![[NSFileManager defaultManager] createDirectoryAtPath:apps
            withIntermediateDirectories:YES attributes:nil error:NULL]) {
        fputs("lumen-open: --claims needs a folder it can write\n", stderr);
        return 1;
    }
    NSArray *types = LOUnclaimedTypes();
    NSString *program = LOEnvironment("LUMEN_OPEN") ?: @"/usr/lib/lumenstep/bin/lumen-open";
    NSMutableString *entry = [NSMutableString stringWithFormat:
        @"[Desktop Entry]\nType=Application\nName=%@\nComment=%@\nExec=%@ -- %%f\nIcon=org.lumenstep.store\n"
        @"NoDisplay=true\nStartupNotify=false\n",
        LOText(@"claim.name"), LOText(@"claim.comment"), LOExecWord(program)];
    NSMutableString *index = [NSMutableString stringWithString:@"[MIME Cache]\n"];
    if ([types count]) [entry appendFormat:@"MimeType=%@;\n", [types componentsJoinedByString:@";"]];
    for (NSString *type in types) [index appendFormat:@"%@=%s;\n", type, LOEntry];
    BOOL written = LOWriteIfChanged([apps stringByAppendingPathComponent:
            [NSString stringWithUTF8String:LOEntry]], entry)
        && LOWriteIfChanged([apps stringByAppendingPathComponent:@"mimeinfo.cache"], index);
    printf("%lu\n", (unsigned long)[types count]);
    return written ? 0 : 1;
}

static int LOUsage(void) {
    fputs("usage: lumen-open [--probe | --find-apps | --alternative | --with ID] FILE\n"
          "       lumen-open --claims FOLDER\n", stderr);
    return 2;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *mode = nil, *with = nil, *target = nil;
    BOOL literal = NO;
    for (int i = 1; i < argc; i++) {
        NSString *argument = [NSString stringWithUTF8String:argv[i]];
        if (!literal && [argument isEqual:@"--"]) literal = YES;
        else if (!literal && ([argument isEqual:@"--with"] || [argument isEqual:@"--claims"]) && i + 1 < argc) {
            mode = argument;
            with = [NSString stringWithUTF8String:argv[++i]];
        } else if (!literal && ([argument isEqual:@"--probe"] || [argument isEqual:@"--find-apps"]
            || [argument isEqual:@"--alternative"])) mode = argument;
        // GNUstep's own options come in pairs.
        else if (!literal && ([argument hasPrefix:@"-GS"] || [argument hasPrefix:@"-NS"])) i++;
        else if (!literal && [argument hasPrefix:@"-"] && [argument length] > 1) return LOUsage();
        else if (!target) target = argument;
    }
    if ([mode isEqual:@"--claims"]) return LOWriteClaims(with);
    if (![target length]) return LOUsage();

    LOFile *file = [LOFile fileAt:target];
    NSString *problem = nil;
    NSMutableDictionary *question = nil;
    // The two answers to a question an app asked in its own window. When one
    // cannot be carried out, the small window says so.
    if ([mode isEqual:@"--find-apps"]) {
        if (file->verdict == LOAsks && [file showApps]) return 0;
        question = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSString stringWithFormat:LOText(@"store.title"), file->name], @"title",
            LOText(@"store.message"), @"message", nil];
    } else if ([mode isEqual:@"--alternative"]) {
        if ([file launch:file->alternative error:&problem]) return 0;
    }
    if ([mode isEqual:@"--with"] && file->verdict != LOMissing) {
        GDesktopAppInfo *chosen = g_desktop_app_info_new([with UTF8String]);
        if (chosen && [file launch:G_APP_INFO(chosen) error:NULL]) {
            // Chosen for this file when nothing claimed its kind: the same
            // app opens the next one. An app that claims it needs no note.
            if (file->verdict == LOAsks)
                g_app_info_set_as_default_for_type(G_APP_INFO(chosen), [file->type UTF8String], NULL);
            return 0;
        }
        // The app is not there after all. Open the file the usual way.
        if (chosen) g_object_unref(chosen);
        mode = nil;
    }
    if (!question && !problem && file->verdict == LOOpens && [file launch:file->app error:&problem]) {
        if ([mode isEqual:@"--probe"])
            LOPrint([NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"opened",
                file->type, @"type", nil]);
        return 0;
    }
    if (!question) question = [NSMutableDictionary dictionaryWithDictionary:[file question]];
    if (problem) {
        [question removeAllObjects];
        [question setObject:[NSString stringWithFormat:LOText(@"failed.title"), file->name] forKey:@"title"];
        [question setObject:[NSString stringWithFormat:LOText(@"failed.message"), problem] forKey:@"message"];
    }
    if ([mode isEqual:@"--probe"]) {
        [question setObject:[NSNumber numberWithBool:NO] forKey:@"opened"];
        if (file->type) [question setObject:file->type forKey:@"type"];
        LOPrint(question);
        return 3;
    }
    if (!LOEnvironment("DISPLAY") && !LOEnvironment("WAYLAND_DISPLAY")) {
        fprintf(stderr, "lumen-open: %s\n", [[question objectForKey:@"title"] UTF8String]);
        return 3;
    }
    [NSApplication sharedApplication];
    LOController *controller = [[LOController alloc] initWithFile:file question:question];
    [NSApp setDelegate:controller];
    [NSApp run];
    [controller release];
    [pool drain];
    return 3;
}
