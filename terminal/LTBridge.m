// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE // struct ucred
#import "LTBridge.h"
#include <errno.h>
#include <gio/gio.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

static const char *const kBusName = "org.lumenstep.terminal";
static const char *const kObjectPath = "/org/lumenstep/terminal";
static const char *const kInterface =
    "<node><interface name='org.lumenstep.MCP'>"
    "<method name='GetContext'><arg type='s' name='json' direction='out'/></method>"
    "<method name='Perform'><arg type='s' name='operation' direction='in'/>"
    "<arg type='s' name='args_json' direction='in'/>"
    "<arg type='s' name='json' direction='out'/></method>"
    "</interface></node>";

static GDBusConnection *bus;
static guint nameOwner, objectID;
static NSTimer *pump;
static id bridgeTarget; // the application delegate, which outlives the export

#define LT_SECRET_NAME @"(?:password|passwd|passphrase|secret|token|api[_-]?key|access[_-]?key|" \
    "private[_-]?key|credential|auth(?!or(?!i[sz])))[\\w.-]{0,64}"
#define LT_SECRET_VALUE @"(?:\"[^\"\\n]*\"?|'[^'\\n]*'?|(?:(?:basic|bearer|digest|token)[ \\t]+)?[^\\s\"']\\S*)"

static NSString *environment(const char *name) {
    const char *value = getenv(name);
    return (value ? [NSString stringWithUTF8String:value] : nil) ?: @"";
}

@implementation LTBridge

+ (NSDictionary *)failure:(NSString *)message {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok", message, @"error", nil];
}

+ (BOOL)isSessionLocked {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *run = environment("LUMEN_RUN"), *runtime = environment("XDG_RUNTIME_DIR");
    if ([run length] && [files fileExistsAtPath:[run stringByAppendingPathComponent:@"locked"]]) return YES;
    return [runtime length] &&
        ([files fileExistsAtPath:[runtime stringByAppendingPathComponent:@"locked"]] ||
         [files fileExistsAtPath:[runtime stringByAppendingPathComponent:@"lumen/locked"]]);
}

// ============================================================================
// Text leaving the terminal
// ============================================================================

// Work by line. Scrollback can begin or end inside a key.
static NSString *redactPrivateKeys(NSString *text) {
    if ([text rangeOfString:@"PRIVATE KEY"].location == NSNotFound) return text;
    static NSRegularExpression *body;
    if (!body) body = [[NSRegularExpression alloc] initWithPattern:@"[A-Za-z0-9+/=]{24,}" options:0 error:NULL];
    NSMutableArray *out = [NSMutableArray array];
    BOOL inside = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange begin = [line rangeOfString:@"-----BEGIN [^-]*PRIVATE KEY" options:NSRegularExpressionSearch];
        NSRange end = [line rangeOfString:@"-----END [^-]*PRIVATE KEY" options:NSRegularExpressionSearch];
        if (begin.location != NSNotFound) {
            if (!inside) [out addObject:[[line substringToIndex:begin.location]
                stringByAppendingString:@"[redacted private key]"]];
            inside = end.location == NSNotFound;
        } else if (end.location != NSNotFound) {
            if (!inside) {
                // The start scrolled away. The last line of a key can be short.
                BOOL last = YES;
                while ([out count]) {
                    NSString *above = [out lastObject];
                    BOOL key = [body firstMatchInString:above options:0 range:NSMakeRange(0, [above length])] != nil;
                    if (!key && !last) break;
                    [out removeLastObject];
                    last = NO;
                }
                [out addObject:@"[redacted private key]"];
            }
            inside = NO;
        } else if (!inside) {
            [out addObject:line];
        }
    }
    return [out componentsJoinedByString:@"\n"];
}

+ (NSString *)redact:(NSString *)text {
    if (![text length]) return @"";
    NSString *withheld = @"[Output withheld: it could not be checked for credentials.]";
    static NSArray *rules;
    if (!rules) {
        NSArray *patterns = [NSArray arrayWithObjects:
            @"\\b((?:proxy-)?authorization|(?:set-)?cookie|x-[\\w-]*(?:key|token|auth)[\\w-]*)([\"']?[ \\t]*:[ \\t]*)[^\\n]+", @"$1$2[redacted]",
            @"\\b(bearer)[ \\t]+[\\w.~+/=-]{6,}", @"$1 [redacted]",
            @"([a-z][a-z0-9+.-]{0,20}://)(?!git@)[^\\s/]+@", @"$1[redacted]@",
            @"([?&](?:key|sig|signature|code|sid|session)=)[^\\s&\"']+", @"$1[redacted]",
            @"(" LT_SECRET_NAME @"[\"']?[ \\t]*[:=][ \\t]*)(?!\\[redacted\\])" LT_SECRET_VALUE, @"$1[redacted]",
            @"(--?[\\w.-]{0,64}" LT_SECRET_NAME @"[ \\t]+)(?!-|\\[redacted)" LT_SECRET_VALUE, @"$1[redacted]",
            @"((?<=\\s)(?:-u|--user|-U|--proxy-user)(?:[ \\t]+|=)[\"']?[^\\s:\"']+:)[^\\s\"']+", @"$1[redacted]",
            @"(?<![A-Za-z0-9])(?:sk-[\\w-]{8,}|[srp]k_(?:live|test)_\\w{8,}|gh[pousr]_\\w{8,}|github_pat_\\w+|"
                "glpat-[\\w-]+|xox[a-z]-[\\w-]+|xapp-[\\w-]+|A(?:KIA|SIA)[0-9A-Z]{12,}|AIza[\\w-]{20,}|"
                "(?:hf|npm)_[A-Za-z0-9]{20,}|AGE-SECRET-KEY-1[0-9A-Z]+|eyJ[\\w-]+\\.[\\w-]+\\.[\\w-]*)", @"[redacted]",
            nil];
        NSMutableArray *built = [NSMutableArray array];
        for (NSUInteger i = 0; i < [patterns count]; i += 2) {
            // Token formats at the end are case-sensitive.
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:[patterns objectAtIndex:i]
                options:i + 2 == [patterns count] ? 0 : NSRegularExpressionCaseInsensitive error:NULL];
            if (!re) return withheld;
            [built addObject:[NSArray arrayWithObjects:re, [patterns objectAtIndex:i + 1], nil]];
        }
        rules = [built copy];
    }
    NSString *out = redactPrivateKeys(text);
    for (NSArray *rule in rules)
        out = [[rule objectAtIndex:0] stringByReplacingMatchesInString:out options:0
            range:NSMakeRange(0, [out length]) withTemplate:[rule objectAtIndex:1]];
    // GNUstep stops a slow match and returns nil. Never fall back to the original.
    return out ?: withheld;
}

+ (NSString *)boundedText:(NSString *)text lines:(NSUInteger)limit truncated:(BOOL *)truncated {
    // Bound the work first, far enough back that a secret cut here is dropped below.
    if ([text length] > 4 * LTBridgeMaxBytes)
        text = [text substringFromIndex:[text length] - 4 * LTBridgeMaxBytes];
    NSArray *lines = [[self redact:text] componentsSeparatedByString:@"\n"];
    NSUInteger first = [lines count], bytes = 0;
    while (first > 0 && [lines count] - first < limit) {
        NSUInteger size = [[lines objectAtIndex:first - 1] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
        if (bytes + size > LTBridgeMaxBytes + 1) break;
        bytes += size;
        first--;
    }
    if (truncated) *truncated = first > 0;
    if (first == [lines count] && first > 0) {
        // One enormous line. Keep its end, on a character boundary.
        NSData *data = [[lines lastObject] dataUsingEncoding:NSUTF8StringEncoding];
        const unsigned char *raw = [data bytes];
        NSUInteger start = [data length] - LTBridgeMaxBytes;
        while (start < [data length] && (raw[start] & 0xC0) == 0x80) start++;
        return [[[NSString alloc] initWithBytes:raw + start length:[data length] - start
            encoding:NSUTF8StringEncoding] autorelease] ?: @"";
    }
    return [[lines subarrayWithRange:NSMakeRange(first, [lines count] - first)] componentsJoinedByString:@"\n"];
}

+ (NSString *)validatedCommand:(id)raw error:(NSString **)error {
    static NSCharacterSet *forbidden;
    if (!forbidden) {
        // controlCharacterSet covers C0, C1, and the invisible format characters
        // that can reorder or hide text. Add separators and lone surrogates.
        NSMutableCharacterSet *set = [[[NSCharacterSet controlCharacterSet] mutableCopy] autorelease];
        [set addCharactersInRange:NSMakeRange(0, 0x20)];
        [set addCharactersInRange:NSMakeRange(0x7f, 0x21)];
        [set addCharactersInRange:NSMakeRange(0x200b, 5)];
        [set addCharactersInRange:NSMakeRange(0x2028, 7)];
        [set addCharactersInRange:NSMakeRange(0x2060, 16)];
        [set addCharactersInRange:NSMakeRange(0xfeff, 1)];
        forbidden = [set copy];
    }
    NSString *problem = nil, *command = [raw isKindOfClass:[NSString class]] ? raw : @"";
    NSCharacterSet *blank = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n"];
    NSUInteger length = [command length];
    while (length && [blank characterIsMember:[command characterAtIndex:length - 1]]) length--;
    command = [command substringToIndex:length];
    NSData *bytes = [command dataUsingEncoding:NSUTF8StringEncoding];
    if (![[command stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length])
        problem = @"A command is required.";
    else if (!bytes || [command rangeOfCharacterFromSet:forbidden].location != NSNotFound)
        problem = @"Staged commands must be a single printable line without control characters.";
    else if ([bytes length] > LTBridgeMaxCommandBytes)
        problem = @"Staged commands are limited to 1024 bytes.";
    if (error) *error = problem;
    return problem ? nil : command;
}

// ============================================================================
// Assistant handoff
// ============================================================================

+ (NSString *)promptForOutput:(NSString *)output directory:(NSString *)cwd {
    // Use a longer fence than any in the output, so it cannot end the block.
    NSMutableString *fence = [NSMutableString stringWithString:@"```"];
    while ([output rangeOfString:fence].location != NSNotFound) [fence appendString:@"`"];
    NSString *place = [cwd length] ? [NSString stringWithFormat:@" in %@", [self redact:cwd]] : @"";
    return [NSString stringWithFormat:
        @"Explain this recent output from Terminal%@ and suggest what to do next.\n\n%@text\n%@\n%@",
        place, fence, output, fence];
}

static BOOL sendLine(NSString *path, NSData *line) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    const char *raw = [path fileSystemRepresentation];
    if (!raw || !*raw || strlen(raw) >= sizeof(addr.sun_path)) return NO;
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, raw);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return NO;
    struct timeval wait = { .tv_sec = 0, .tv_usec = 400000 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof(wait));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
    struct ucred peer;
    socklen_t size = sizeof(peer);
    // The prompt holds terminal output. Only this account may receive it.
    BOOL ok = !connect(fd, (struct sockaddr *)&addr, sizeof(addr)) &&
        !getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &size) && peer.uid == getuid();
    const char *at = [line bytes];
    size_t left = [line length];
    while (ok && left) {
        ssize_t n = send(fd, at, left, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) ok = NO;
        else at += n, left -= (size_t)n;
    }
    if (ok) {
        // The broker greets every client with its state. Closing before it has
        // written that would make it drop this message, so read until it is done.
        shutdown(fd, SHUT_WR);
        char sink[8192];
        NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + 1.0;
        while ([NSDate timeIntervalSinceReferenceDate] < deadline && recv(fd, sink, sizeof(sink), 0) > 0) {}
    }
    close(fd);
    return ok;
}

+ (BOOL)stagePrompt:(NSString *)prompt {
    if (![prompt length] || [self isSessionLocked]) return NO;
    // The broker's staging operation. It never submits, whatever auto_send says.
    NSDictionary *message = [NSDictionary dictionaryWithObjectsAndKeys:
        @"stage_attachment", @"op", prompt, @"prompt",
        [NSNumber numberWithBool:YES], @"new_thread",
        [NSNumber numberWithBool:NO], @"auto_send", nil];
    NSMutableData *line = [[[NSJSONSerialization dataWithJSONObject:message options:0 error:NULL]
        mutableCopy] autorelease];
    if (!line) return NO;
    [line appendBytes:"\n" length:1];
    NSString *chosen = environment("LUMEN_ASSISTANT_SOCKET");
    if ([chosen length]) return sendLine(chosen, line);
    for (NSString *folder in [NSArray arrayWithObjects:environment("LUMEN_RUN"), environment("XDG_RUNTIME_DIR"), nil]) {
        if ([folder length] && sendLine([folder stringByAppendingPathComponent:@"lumen-assistant.sock"], line)) return YES;
    }
    return NO;
}

// ============================================================================
// org.lumenstep.MCP
// ============================================================================

static BOOL sameUser(GDBusConnection *connection, const gchar *sender) {
    if (!sender) return NO;
    GVariant *reply = g_dbus_connection_call_sync(connection, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "GetConnectionUnixUser", g_variant_new("(s)", sender),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    if (!reply) return NO;
    guint32 uid = (guint32)-1;
    g_variant_get(reply, "(u)", &uid);
    g_variant_unref(reply);
    return uid == (guint32)getuid();
}

static void handleCall(GDBusConnection *connection, const gchar *sender, const gchar *path,
                       const gchar *interface, const gchar *method, GVariant *args,
                       GDBusMethodInvocation *invocation, gpointer data) {
    (void)path; (void)interface; (void)data;
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSDictionary *reply;
    if ([LTBridge isSessionLocked]) reply = [LTBridge failure:@"Session is locked."];
    else if (!sameUser(connection, sender)) reply = [LTBridge failure:@"Unauthorized caller."];
    else if (!strcmp(method, "GetContext")) reply = [bridgeTarget lumenMCPContext];
    else {
        const gchar *operation, *json;
        g_variant_get(args, "(&s&s)", &operation, &json);
        id parsed = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)]
            options:0 error:NULL];
        reply = [bridgeTarget lumenMCPPerform:[NSString stringWithUTF8String:operation]
            arguments:[parsed isKindOfClass:[NSDictionary class]] ? parsed : [NSDictionary dictionary]];
    }
    NSData *out = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
    NSString *text = out ? [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease] : nil;
    g_dbus_method_invocation_return_value(invocation, g_variant_new("(s)",
        text ? [text UTF8String] : "{\"ok\":false,\"error\":\"Serialization failed.\"}"));
    [pool release];
}

+ (void)tickAfter:(NSTimeInterval)delay {
    pump = [NSTimer timerWithTimeInterval:delay target:self selector:@selector(tick:) userInfo:nil repeats:NO];
    for (NSString *mode in [NSArray arrayWithObjects:NSDefaultRunLoopMode, @"NSEventTrackingRunLoopMode",
                            @"NSModalPanelRunLoopMode", nil])
        [[NSRunLoop currentRunLoop] addTimer:pump forMode:mode];
}

// Assistant asks several things in a row. Look often while it does, and let the
// computer rest while nobody asks.
+ (void)tick:(NSTimer *)timer {
    (void)timer;
    static int quiet;
    int i;
    for (i = 0; i < 32 && g_main_context_iteration(NULL, FALSE); i++) {}
    quiet = i ? 0 : MIN(quiet + 1, 50);
    if (pump) [self tickAfter:quiet < 50 ? 0.04 : 0.25];
}

+ (void)startForTarget:(id)target {
    if (bus) return;
    bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return;
    const char *name = getenv("LUMEN_APP_ID");
    if (NSClassFromString(@"LumenMenus") && name && !strcmp(name, kBusName)) return;
    // Losing the session bus must not end the shells outside the desktop.
    g_dbus_connection_set_exit_on_close(bus, FALSE);
    static const GDBusInterfaceVTable calls = { .method_call = handleCall };
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(kInterface, NULL);
    bridgeTarget = target;
    objectID = g_dbus_connection_register_object(bus, kObjectPath, node->interfaces[0], &calls, NULL, NULL, NULL);
    g_dbus_node_info_unref(node);
    if (!objectID) return;
    // Wait in line, so another Terminal process takes over when the first quits.
    nameOwner = g_bus_own_name_on_connection(bus, kBusName, G_BUS_NAME_OWNER_FLAGS_NONE, NULL, NULL, NULL, NULL);
    [self tickAfter:0.04];
}

+ (void)stop {
    [pump invalidate];
    pump = nil;
    if (nameOwner) g_bus_unown_name(nameOwner);
    if (objectID) g_dbus_connection_unregister_object(bus, objectID);
    nameOwner = objectID = 0;
    if (bus) {
        g_dbus_connection_flush_sync(bus, NULL, NULL);
        g_object_unref(bus);
        bus = NULL;
    }
    bridgeTarget = nil;
}

+ (void)raiseApplication {
    if (bus) g_dbus_connection_call(bus, "org.lumenstep.Shell", "/org/lumenstep/Shell", "org.lumenstep.Shell",
        "FocusApp", g_variant_new("(su)", kBusName, (guint32)getpid()), NULL,
        G_DBUS_CALL_FLAGS_NO_AUTO_START, 1000, NULL, NULL, NULL);
}
@end
