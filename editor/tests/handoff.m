// SPDX-License-Identifier: GPL-2.0-or-later
// A file that Assistant names, in an Editor that already runs. It is read without holding Editor up, however late the
// disk answers, and the line is kept. It is found again by Editor, so a link to a key that has taken its place is refused.
#import "LEEditor.h"
#include <assert.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

// In front of the C library's: a disk that takes a second and a half, and a file that is swapped at the last moment.
static const char *swapped, *secret;
static int opening(const char *path, int flags, mode_t mode) {
    if (path && strstr(path, "/late/")) usleep(1500000);
    if (path && swapped && !strcmp(path, swapped)) {
        swapped = NULL;
        assert(!unlink(path) && !symlink(secret, path));
    }
    return (int)syscall(SYS_openat, AT_FDCWD, path, flags, mode);
}
int open(const char *path, int flags, ...) {
    va_list rest;
    va_start(rest, flags);
    mode_t mode = flags & (O_CREAT | __O_TMPFILE) ? va_arg(rest, mode_t) : 0;
    va_end(rest);
    return opening(path, flags, mode);
}
int open64(const char *path, int flags, ...) {
    va_list rest;
    va_start(rest, flags);
    mode_t mode = flags & (O_CREAT | __O_TMPFILE) ? va_arg(rest, mode_t) : 0;
    va_end(rest);
    return opening(path, flags, mode);
}

@interface LEEditor (Handoff)
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args;
@end

static int failures;
#define CHECK(condition) do { if (!(condition)) { failures++; fprintf(stderr, "handoff.m:%d: %s\n", __LINE__, #condition); } } while (0)

static double now(void) { return [NSDate timeIntervalSinceReferenceDate]; }
static NSDictionary *ask(LEEditor *app, NSString *path, int line) {
    return [app lumenMCPPerform:@"open_file" arguments:[NSDictionary dictionaryWithObjectsAndKeys:path, @"path",
        [NSNumber numberWithInt:line], @"line", nil]];
}
static LETab *tabFor(LEEditor *app, NSString *path) {
    for (LETab *tab in app->tabs) if ([tab->doc->path isEqual:path]) return tab;
    return nil;
}
static NSUInteger lineOf(LETab *tab) { return tab ? [tab->doc->buffer lineAt:tab->selection.location] + 1 : 0; }

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"HOME"];
    NSString *dir = [home stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    LEEditor *app = [LEEditor new];
    app->session = [[LESession alloc] initAt:dir];
    app->writer = [NSOperationQueue new];
    app->versions = [[LMVersions alloc] initAt:[dir stringByAppendingPathComponent:@"Versions"]];
    app->windows = [[NSMutableArray alloc] initWithObjects:app, nil];
    app->front = app->root = app;
    [app build];
    NSMutableString *text = [NSMutableString string];
    for (int i = 1; i <= 90; i++) [text appendFormat:@"line %d\n", i];
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *folder in [NSArray arrayWithObjects:@"late", @"work", @".ssh", nil])
        assert([files createDirectoryAtPath:[dir stringByAppendingPathComponent:folder] withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *plain = [dir stringByAppendingPathComponent:@"work/plain.py"], *late = [dir stringByAppendingPathComponent:@"late/slow.py"],
        *turned = [dir stringByAppendingPathComponent:@"work/turned.py"], *last = [dir stringByAppendingPathComponent:@"work/last.py"],
        *key = [dir stringByAppendingPathComponent:@".ssh/id_ed25519"];
    for (NSString *path in [NSArray arrayWithObjects:plain, turned, last, nil])
        assert([text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"SECRET\n" writeToFile:key atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    int fd = (int)syscall(SYS_openat, AT_FDCWD, [late fileSystemRepresentation], O_CREAT | O_WRONLY, 0600);
    assert(fd >= 0 && write(fd, [text UTF8String], [text length]) == (ssize_t)[text length] && !close(fd));

    // At once, and again for another line.
    NSDictionary *said = ask(app, plain, 42);
    CHECK([[said objectForKey:@"ok"] boolValue] && [[said objectForKey:@"line"] intValue] == 42 && lineOf(tabFor(app, plain)) == 42);
    said = ask(app, plain, 7);
    CHECK([[said objectForKey:@"ok"] boolValue] && lineOf(tabFor(app, plain)) == 7 && [app->tabs count] == 1);

    // Swapped between Assistant's look and Editor's, and in the moment before Editor's reader comes to it.
    assert(!unlink([turned fileSystemRepresentation]) && !symlink([key fileSystemRepresentation], [turned fileSystemRepresentation]));
    secret = [key fileSystemRepresentation];
    NSUInteger tabs = [app->tabs count];
    for (NSString *path in [NSArray arrayWithObjects:turned, last, nil]) {
        if (path == last) swapped = [last fileSystemRepresentation];
        said = ask(app, path, 1);
        NSString *words = [NSString stringWithFormat:@"“%@” is kept with sign-ins and keys, so it is not opened from here.", [path lastPathComponent]];
        CHECK(![[said objectForKey:@"ok"] boolValue] && [[said objectForKey:@"error"] isEqual:words]);
        CHECK([app->tabs count] == tabs);
    }
    // Late: the answer does not wait, the loop goes on turning, and the line is not lost. This comes last, since
    // Editor stops waiting even a moment for a place that has been late.
    double start = now(), worst = 0;
    said = ask(app, late, 63);
    double asked = now() - start;
    CHECK([[said objectForKey:@"ok"] boolValue]);
    while (now() - start < 6 && !tabFor(app, late)) {
        double before = now();
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
        worst = MAX(worst, now() - before);
    }
    printf("A file on a slow disk: asked in %.0f ms, the loop stood still for %.0f ms at most\n", asked * 1000, worst * 1000);
    CHECK(asked < 0.25 && worst < 0.25);
    CHECK(lineOf(tabFor(app, late)) == 63);

    CHECK(!swapped);
    for (LETab *tab in app->tabs) CHECK([tab->doc->buffer rangeOfString:@"SECRET"].location == NSNotFound);
    if (!failures) puts("Editor: files that Assistant hands over passed");
    [pool drain];
    return failures != 0;
}
