// SPDX-License-Identifier: LGPL-2.1-or-later
#import <AppKit/AppKit.h>
#import <LumenStep/LumenKit.h>
#include <errno.h>
#include <pthread.h>

#define CHECK(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "widget-pin-test:%d: %s\n", __LINE__, #condition); \
        exit(1); \
    } \
} while (0)

static char directory[256];

static NSString *inside(NSString *name) {
    return [[NSString stringWithUTF8String:directory] stringByAppendingPathComponent:name];
}
static NSString *contents(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}
static id decoded(NSString *line) {
    return [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
        options:0 error:NULL];
}

// Stands in for the broker: one client, a greeting that spans several reads,
// one request and one result.
typedef struct {
    int listener;
    char request[8192];
    BOOL answered;
} Broker;

static int listenAt(NSString *path) {
    struct sockaddr_un address;
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    CHECK(strlen([path fileSystemRepresentation]) < sizeof address.sun_path);
    strcpy(address.sun_path, [path fileSystemRepresentation]);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(fd >= 0);
    CHECK(bind(fd, (struct sockaddr *)&address, sizeof address) == 0);
    CHECK(listen(fd, 1) == 0);
    return fd;
}

static void *serve(void *argument) {
    Broker *broker = argument;
    int fd = accept(broker->listener, NULL, NULL);
    if (fd < 0) return NULL;
    char greeting[10000];
    memset(greeting, ' ', sizeof greeting);
    greeting[0] = '{';
    greeting[sizeof greeting - 2] = '}';
    greeting[sizeof greeting - 1] = '\n';
    if (send(fd, greeting, sizeof greeting, MSG_NOSIGNAL) == (ssize_t)sizeof greeting) {
        size_t used = 0;
        ssize_t got;
        while (used < sizeof broker->request - 1 &&
               (got = recv(fd, broker->request + used, sizeof broker->request - 1 - used, 0)) > 0) {
            used += (size_t)got;
            if (memchr(broker->request, '\n', used)) break;
        }
        // The client must still be connected to receive its result.
        static const char result[] = "{\"ok\":true}\n";
        broker->answered = send(fd, result, sizeof result - 1, MSG_NOSIGNAL) == (ssize_t)sizeof result - 1;
    }
    close(fd);
    return NULL;
}

static NSDictionary *delivered(NSString *socketPath, int (*send)(void)) {
    Broker broker;
    memset(&broker, 0, sizeof broker);
    broker.listener = listenAt(socketPath);
    pthread_t thread;
    CHECK(pthread_create(&thread, NULL, serve, &broker) == 0);
    int result = send();
    shutdown(broker.listener, SHUT_RDWR);
    pthread_join(thread, NULL);
    close(broker.listener);
    unlink([socketPath fileSystemRepresentation]);
    CHECK(result == LMWidgetSendDelivered);
    CHECK(broker.answered);
    NSString *request = [NSString stringWithUTF8String:broker.request];
    CHECK([request hasSuffix:@"\n"]);
    CHECK([[request componentsSeparatedByString:@"\n"] count] == 2);
    return decoded(request);
}

static int pinFeed(void) {
    return LMWidgetPinObject(@"feed", [NSDictionary dictionaryWithObjectsAndKeys:
        @"Søknad \"daily\"\nnews", @"title", [NSNumber numberWithInt:3], @"unread_count",
        @"not-an-op", @"op", nil]);
}
static int bindNotes(void) { return LMWidgetBindPath(@"/data/Notes.md"); }
static int previewClock(void) { return LMWidgetImportBundlePreview(@"/data/Clock.lumenwidget"); }

static NSString *launched(void) {
    NSString *path = inside(@"launched");
    for (int i = 0; i < 100; i++) {
        NSString *text = contents(path);
        if ([text hasSuffix:@"\n"]) {
            unlink([path fileSystemRepresentation]);
            return text;
        }
        usleep(20000);
    }
    return nil;
}

static void live(void) {
    NSString *path = inside(@"lumen-widgets.sock");
    NSDictionary *pin = delivered(path, pinFeed);
    CHECK([[pin objectForKey:@"op"] isEqual:@"pin_object"]);
    CHECK([[pin objectForKey:@"kind"] isEqual:@"feed"]);
    CHECK([[pin objectForKey:@"title"] isEqual:@"Søknad \"daily\"\nnews"]);
    CHECK([[pin objectForKey:@"unread_count"] intValue] == 3);
    NSDictionary *bound = delivered(path, bindNotes);
    CHECK([[bound objectForKey:@"op"] isEqual:@"drop_bind"]);
    CHECK([[bound objectForKey:@"paths"] isEqual:[NSArray arrayWithObject:@"/data/Notes.md"]]);
    CHECK([[bound objectForKey:@"place"] boolValue]);
    NSDictionary *preview = delivered(path, previewClock);
    CHECK([[preview objectForKey:@"op"] isEqual:@"widget_import_preview"]);
    CHECK([[preview objectForKey:@"path"] isEqual:@"/data/Clock.lumenwidget"]);
    CHECK([[preview objectForKey:@"raise_studio"] boolValue]);

    NSString *other = inside(@"other.sock");
    setenv("LUMEN_WIDGETS_SOCKET", [other fileSystemRepresentation], 1);
    CHECK([[delivered(other, pinFeed) objectForKey:@"kind"] isEqual:@"feed"]);
    unsetenv("LUMEN_WIDGETS_SOCKET");
    CHECK(access([inside(@"lumen-widgets-pending.jsonl") fileSystemRepresentation], F_OK) != 0);
}

static void offline(void) {
    NSString *queue = inside(@"lumen-widgets-pending.jsonl");
    // A socket left by a stopped broker refuses the connection.
    close(listenAt(inside(@"lumen-widgets.sock")));
    umask(0);
    CHECK(pinFeed() == LMWidgetSendQueued);
    struct stat info;
    CHECK(lstat([queue fileSystemRepresentation], &info) == 0);
    CHECK(S_ISREG(info.st_mode) && (info.st_mode & 07777) == 0600);
    CHECK([launched() isEqual:@"widgets --background-drain\n"]);
    CHECK(chmod([queue fileSystemRepresentation], 0644) == 0);
    CHECK(bindNotes() == LMWidgetSendQueued);
    CHECK([launched() isEqual:@"widgets --background-drain\n"]);
    CHECK(lstat([queue fileSystemRepresentation], &info) == 0 && (info.st_mode & 07777) == 0600);
    NSArray *lines = [contents(queue) componentsSeparatedByString:@"\n"];
    CHECK([lines count] == 3 && [[lines lastObject] length] == 0);
    CHECK([[decoded([lines objectAtIndex:0]) objectForKey:@"kind"] isEqual:@"feed"]);
    CHECK([[decoded([lines objectAtIndex:1]) objectForKey:@"op"] isEqual:@"drop_bind"]);

    // A preview starts Widgets with the bundle and leaves the queue alone.
    CHECK(previewClock() == LMWidgetSendQueued);
    CHECK([launched() isEqual:@"widgets /data/Clock.lumenwidget\n"]);
    CHECK([[contents(queue) componentsSeparatedByString:@"\n"] count] == 3);
    setenv("LUMEN_WIDGETS_LAUNCHER", "/nonexistent/launcher", 1);
    CHECK(previewClock() == LMWidgetSendFailed);
    CHECK(pinFeed() == LMWidgetSendQueued);
    setenv("LUMEN_WIDGETS_LAUNCHER", [inside(@"launcher") fileSystemRepresentation], 1);
    unlink([queue fileSystemRepresentation]);
}

static void refused(void) {
    NSString *queue = inside(@"lumen-widgets-pending.jsonl"), *victim = inside(@"victim");
    CHECK([@"untouched" writeToFile:victim atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    CHECK(chmod([victim fileSystemRepresentation], 0644) == 0);
    CHECK(symlink([victim fileSystemRepresentation], [queue fileSystemRepresentation]) == 0);
    CHECK(pinFeed() == LMWidgetSendFailed);
    CHECK([contents(victim) isEqual:@"untouched"]);
    struct stat info;
    CHECK(stat([victim fileSystemRepresentation], &info) == 0 && (info.st_mode & 07777) == 0644);
    usleep(200000);
    CHECK(access([inside(@"launched") fileSystemRepresentation], F_OK) != 0);
    unlink([queue fileSystemRepresentation]);

    CHECK(LMWidgetPinObject(@"", [NSDictionary dictionary]) == LMWidgetSendFailed);
    CHECK(LMWidgetBindPath(nil) == LMWidgetSendFailed);
    CHECK(access([queue fileSystemRepresentation], F_OK) != 0);
}

static void runtime(void) {
    CHECK([LMWidgetRuntimeDir() isEqual:[NSString stringWithUTF8String:directory]]);
    setenv("XDG_RUNTIME_DIR", "/fallback", 1);
    unsetenv("LUMEN_RUN");
    CHECK([LMWidgetRuntimeDir() isEqual:@"/fallback"]);
    unsetenv("XDG_RUNTIME_DIR");
    CHECK(LMWidgetRuntimeDir() == nil);
    CHECK(pinFeed() == LMWidgetSendFailed);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    strcpy(directory, "/tmp/lumen-widget-pin.XXXXXX");
    CHECK(mkdtemp(directory));
    setenv("LUMEN_RUN", directory, 1);
    NSString *launcher = inside(@"launcher");
    NSString *script = [NSString stringWithFormat:@"#!/bin/sh\necho \"$*\" >'%s/launched'\n", directory];
    CHECK([script writeToFile:launcher atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    CHECK(chmod([launcher fileSystemRepresentation], 0700) == 0);
    setenv("LUMEN_WIDGETS_LAUNCHER", [launcher fileSystemRepresentation], 1);
    live();
    offline();
    refused();
    runtime();
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:directory] error:NULL];
    puts("LumenKit Keep on Desktop delivery, private queue and link refusal passed");
    [pool release];
    return 0;
}
