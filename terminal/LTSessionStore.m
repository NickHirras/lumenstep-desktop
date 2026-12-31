// SPDX-License-Identifier: LGPL-2.1-or-later
#import "LTSessionStore.h"
#import "../kit/LumenTask.h"
#include <stdlib.h>
#include <unistd.h>

// A separate socket and no user tmux configuration. Each pane in the native
// UI owns one session. The UUID never changes, even if the user renames it.
static BOOL validID(NSString *sid) {
    if (![sid isKindOfClass:[NSString class]] || [sid length] != 36) return NO;
    NSUUID *uuid = [[[NSUUID alloc] initWithUUIDString:sid] autorelease];
    return uuid && [[uuid UUIDString] caseInsensitiveCompare:sid] == NSOrderedSame;
}

static NSString *quoted(NSString *word) {
    return [NSString stringWithFormat:@"'%@'",
        [word stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static NSArray *command(NSArray *args, NSString *host, BOOL interactive, NSString *cwd) {
    if (![LTSessionStore isValidHost:host]) return nil;
    NSMutableArray *cmd = [NSMutableArray arrayWithObjects:@"/usr/bin/tmux",
        @"-L", @"lumenstep-terminal", @"-u", @"-f", @"/dev/null", nil];
    if (!interactive) [cmd addObject:@"-N"];
    [cmd addObjectsFromArray:args];
    if (!host) return cmd;

    // OpenSSH passes a single command line to the remote login shell. Quote
    // every word, including tmux's own command separators and format strings.
    NSMutableString *remote = [NSMutableString string];
    if ([cwd length]) [remote appendFormat:@"cd %@ && ", quoted(cwd)];
    [remote appendString:@"exec tmux"];
    for (NSUInteger i = 1; i < [cmd count]; ++i)
        [remote appendFormat:@" %@", quoted([cmd objectAtIndex:i])];
    return [NSArray arrayWithObjects:@"/usr/bin/ssh", interactive ? @"-tt" : @"-T",
        @"-o", @"ConnectTimeout=7", @"-o", @"ClearAllForwardings=yes",
        @"-o", interactive ? @"BatchMode=no" : @"BatchMode=yes",
        @"--", host, remote, nil];
}

// Queries never require a terminal. Bound both wall time and output, including
// when a remote host stops responding or returns an unexpected amount of data.
static NSString *query(NSArray *args, NSString *host, NSString **error) {
    NSArray *cmd = command(args, host, NO, nil);
    if (!cmd) {
        if (error) *error = @"Enter an SSH host or user@host.";
        return nil;
    }
    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *pipe = [NSPipe pipe];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:pipe];
    [task setStandardError:pipe];
    [task setLaunchPath:@"/usr/bin/timeout"];
    [task setArguments:[[NSArray arrayWithObjects:@"-k", @"1", host ? @"10" : @"2", nil]
                        arrayByAddingObjectsFromArray:cmd]];
    @try {
        [task launch];
        NSData *bytes = [[pipe fileHandleForReading] readDataOfLength:8 * 1024 * 1024];
        [[pipe fileHandleForReading] closeFile];
        BOOL ended = LMTaskEnded(task);
        if (!ended && ([[NSArray arrayWithObjects:@"list-sessions", @"capture-pane", nil] containsObject:[args objectAtIndex:0]] ||
            [[args lastObject] hasPrefix:@"capture-pane"])) return query(args, host, error);
        // A change is not repeated. tmux says what went wrong, and nothing when it is done.
        BOOL done = ended ? ![task terminationStatus] : ![bytes length];
        NSString *output = [[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease];
        if (done && [bytes length] < 8 * 1024 * 1024 && output) return output;
        if (error) {
            *error = [output length] ? [output stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"The session server did not respond.";
        }
    } @catch (NSException *exception) {
        if (error) *error = [exception reason];
    }
    return nil;
}

// How a session keeps the name a person sees, or nil for one that is none.
static NSString *encodedName(NSString *name) {
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![name length] || [name length] > 80 ||
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) return nil;
    return [[name dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
}

@interface LTSessionStore (Private)
+ (NSArray *)launchArgumentsForSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd
                                create:(BOOL)create program:(NSArray *)program name:(NSString *)name;
@end

@implementation LTSessionStore

+ (BOOL)isValidHost:(NSString *)host {
    if (!host) return YES;
    if (![host isKindOfClass:[NSString class]] || ![host length] || [host length] > 255) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.:"];
    NSArray *parts = [host componentsSeparatedByString:@"@"];
    if ([parts count] > 2) return NO;
    for (NSString *part in parts) {
        if (![part length] || [part hasPrefix:@"-"] ||
            [part rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) return NO;
    }
    return YES;
}

+ (NSArray *)launchArgumentsForSession:(NSString *)sid host:(NSString *)host
                             directory:(NSString *)cwd create:(BOOL)create {
    return [self launchArgumentsForSession:sid host:host directory:cwd create:create program:nil name:nil];
}

+ (NSArray *)launchArgumentsForSession:(NSString *)sid program:(NSArray *)program name:(NSString *)name
                             directory:(NSString *)cwd {
    // tmux reads a word that ends in a semicolon as the end of its own command.
    for (NSString *word in program) if ([word hasSuffix:@";"]) return nil;
    if (![program count] || !encodedName(name)) return nil;
    return [self launchArgumentsForSession:sid host:nil directory:cwd create:YES program:program name:name];
}

+ (NSArray *)launchArgumentsForSession:(NSString *)sid host:(NSString *)host directory:(NSString *)cwd
                                create:(BOOL)create program:(NSArray *)program name:(NSString *)name {
    if (!validID(sid) || ([cwd length] && ![cwd isAbsolutePath])) return nil;
    // tmux's timing heuristic can forward the tail of a key burst as raw
    // paste, bypassing the pane's cursor mode. Real pastes use brackets.
    NSArray *keys = [NSArray arrayWithObjects:@"set", @"-g", @"assume-paste-time", @"0", nil];
    if (!create) {
        NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-N", @"-T", @"RGB", nil];
        [args addObjectsFromArray:keys];
        [args addObject:@";"];
        if (!host) [args addObjectsFromArray:[NSArray arrayWithObjects:@"set", @"-s", @"extended-keys", @"on", @";", nil]];
        [args addObjectsFromArray:[NSArray arrayWithObjects:@"attach-session", @"-d", @"-t", [@"=" stringByAppendingString:sid], nil]];
        return command(args, host, YES, nil);
    }
    // Set options before the first client opens its terminal. The outer PTY
    // must remain on the primary screen for native selection and scrollback.
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-T", @"RGB", @"start-server",
        @";", @"set-environment", @"-gu", @"LD_PRELOAD",
        @";", @"set", @"-s", @"terminal-overrides", @"*:smcup@:rmcup@",
        @";", @"set", @"-s", @"focus-events", @"on",
        @";", @"set", @"-g", @"status", @"off",
        @";", @"set", @"-g", @"prefix", @"None",
        @";", @"set", @"-g", @"mouse", @"on",
        @";", @"bind-key", @"-T", @"root", @"MouseDown1Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"MouseDrag1Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"MouseDown2Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"MouseDown3Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"WheelUpPane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"WheelDownPane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"DoubleClick1Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"bind-key", @"-T", @"root", @"TripleClick1Pane", @"if-shell", @"-F", @"#{mouse_any_flag}", @"send-keys -M", @"",
        @";", @"unbind-key", @"-T", @"root", @"M-MouseDown3Pane",
        @";", @"set", @"-g", @"history-limit", @"10000",
        @";", @"set", @"-g", @"set-titles", @"on",
        @";", @"set", @"-g", @"set-titles-string",
            @"#{?#{!=:#{pane_title},#{host}},#{pane_title},#{?#{&&:#{==:#{pane_current_command},ssh},#{m:file*,#{pane_path}}},#{pane_path},#{pane_current_command} — #{pane_current_path}}}",
        @";", @"set", @"-g", @"update-environment",
            @"DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR SSH_AUTH_SOCK SSH_AGENT_PID "
            "SSH_CONNECTION XAUTHORITY XDG_CURRENT_DESKTOP XDG_CONFIG_HOME XDG_DATA_DIRS XDG_SESSION_TYPE "
            "XDG_SESSION_ID DESKTOP_SESSION COLORTERM LANG LC_ALL LC_CTYPE PATH",
        // session_activity records keystrokes, not detach order. By the time
        // this runs, tmux may have forgotten which session the client showed and
        // name another one, so note every session that nobody shows any more. Use
        // the server's internal session ID here, never a user-provided name.
        @";", @"set-hook", @"-g", @"client-attached", @"set-option -u @lumen-detached ; set-option -u @lumen-finished",
        @";", @"set-hook", @"-g", @"client-detached",
            @"run-shell 'for s in $(tmux -L lumenstep-terminal -N list-sessions -F "
            "\"##{?session_attached,,##{?@lumen-detached,,##{session_id}}}\"); do "
            "tmux -L lumenstep-terminal -N set-option -t \"$s\" @lumen-detached \"$(date +%s.%N)\"; done'",
        nil];
    [args addObject:@";"];
    [args addObjectsFromArray:keys];
    // Only clients that request modified keys will receive Shift+Return.
    if (!host) [args addObjectsFromArray:[NSArray arrayWithObjects:@";", @"set", @"-s", @"extended-keys", @"on", nil]];
    // A new tmux server resolves the login shell itself. Refresh it on
    // subsequent launches if the local user has selected a different shell.
    const char *shell = getenv("SHELL");
    if (!host && shell && shell[0] == '/' && !access(shell, X_OK)) {
        NSString *path = [NSString stringWithUTF8String:shell];
        if (path && ![path hasSuffix:@";"])
            [args addObjectsFromArray:[NSArray arrayWithObjects:@";", @"set", @"-g", @"default-shell", path, nil]];
    }
    [args addObjectsFromArray:[NSArray arrayWithObjects:@";", @"new-session", @"-s", sid, nil]];
    // Several words run as they are, with no shell of tmux's between.
    if (program) {
        [args addObjectsFromArray:program];
        [args addObjectsFromArray:[NSArray arrayWithObjects:@";", @"set-option", @"-t", sid, @"@lumen-name",
            encodedName(name), nil]];
    }
    // LTSession sets the local cwd directly. Never pass a filesystem path
    // through tmux's format expansion (which can run shell commands).
    NSArray *cmd = command(args, host, YES, cwd);
    if (!host && [[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepAfterLogout"]) {
        return [[NSArray arrayWithObjects:@"/usr/bin/systemd-run", @"--user", @"--scope",
                 @"--quiet", @"--", nil] arrayByAddingObjectsFromArray:cmd];
    }
    return cmd;
}

// tmux substitutes underscores for control characters in format strings.
// Percent-escape the two reserved bytes inside each arbitrary text field.
static NSString *decodedField(NSString *text) {
    return [[text stringByReplacingOccurrencesOfString:@"%7C" withString:@"|"]
                  stringByReplacingOccurrencesOfString:@"%25" withString:@"%"];
}

+ (NSArray *)sessionsForHost:(NSString *)host error:(NSString **)error {
    if (error) *error = nil;
    NSString *format = @"#{session_name}|#{session_attached}|#{session_created}|#{session_activity}|"
        "#{pane_pid}|#{pane_tty}|#{@lumen-detached}|#{@lumen-name}|"
        "#{s/%/%25/;s/[|]/%7C/:pane_current_command}|#{s/%/%25/;s/[|]/%7C/:pane_current_path}|"
        "#{alternate_on}|#{@lumen-finished}|#{mouse_any_flag}";
    NSString *failure = nil;
    NSString *output = query([NSArray arrayWithObjects:@"list-sessions", @"-F", format, nil], host, &failure);
    if (!output) {
        if ([failure hasPrefix:@"no server running on "] || [failure hasPrefix:@"no sessions"] ||
            ([failure hasPrefix:@"error connecting to "] && [failure hasSuffix:@"(No such file or directory)"]))
            return [NSArray array];
        if (error) *error = failure;
        return nil;
    }
    NSMutableArray *sessions = [NSMutableArray array];
    for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
        NSArray *fields = [line componentsSeparatedByString:@"|"];
        if ([fields count] != 13 || !validID([fields firstObject])) continue;
        NSData *data = [[[NSData alloc] initWithBase64EncodedString:[fields objectAtIndex:7] options:0] autorelease];
        NSString *custom = data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;
        NSString *cmd = decodedField([fields objectAtIndex:8]);
        NSString *cwd = decodedField([fields objectAtIndex:9]);
        BOOL shell = [[NSArray arrayWithObjects:@"bash", @"zsh", @"fish", @"sh", @"dash", @"ksh", nil] containsObject:cmd];
        BOOL finished = [[fields objectAtIndex:11] boolValue] && ![[fields objectAtIndex:1] intValue];
        NSString *name = [custom length] ? custom : [cwd lastPathComponent];
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [fields firstObject], @"id", [name length] ? name : cmd, @"name",
            [NSNumber numberWithBool:[[fields objectAtIndex:1] intValue] != 0], @"attached",
            [NSNumber numberWithLongLong:[[fields objectAtIndex:2] longLongValue]], @"created",
            [NSNumber numberWithLongLong:[[fields objectAtIndex:3] longLongValue]], @"activity",
            [NSNumber numberWithInt:[[fields objectAtIndex:4] intValue]], @"pid",
            [fields objectAtIndex:5], @"tty",
            [NSNumber numberWithDouble:[[fields objectAtIndex:6] doubleValue]], @"detached",
            [NSNumber numberWithBool:[[fields objectAtIndex:10] intValue] != 0], @"alternate",
            [NSNumber numberWithBool:[[fields objectAtIndex:12] intValue] != 0], @"mouse",
            cmd, @"command", cwd, @"cwd", finished ? @"Finished" : shell ? @"Shell idle" : @"Running", @"status", nil];
        if ([custom length]) [info setObject:custom forKey:@"customName"];
        [sessions addObject:info];
    }
    // Offer the most recently detached work first in Running Sessions.
    return [sessions sortedArrayUsingDescriptors:[NSArray arrayWithObjects:
        [NSSortDescriptor sortDescriptorWithKey:@"attached" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"detached" ascending:NO],
        [NSSortDescriptor sortDescriptorWithKey:@"created" ascending:NO], nil]];
}

+ (BOOL)endSession:(NSString *)sid host:(NSString *)host {
    if (!validID(sid)) return NO;
    return query([NSArray arrayWithObjects:@"kill-session", @"-t", [@"=" stringByAppendingString:sid], nil],
                 host, NULL) != nil;
}

+ (BOOL)endDetachedSession:(NSString *)sid host:(NSString *)host {
    if (!validID(sid)) return NO;
    NSString *reply = query([NSArray arrayWithObjects:@"if-shell", @"-F", @"-t",
        [sid stringByAppendingString:@":"], @"#{session_attached}", @"display-message -p attached",
        [@"kill-session -t =" stringByAppendingString:sid], nil], host, NULL);
    return reply && ![reply length];
}

+ (BOOL)renameSession:(NSString *)sid host:(NSString *)host name:(NSString *)name {
    NSString *encoded = encodedName(name);
    if (!validID(sid) || !encoded) return NO;
    return query([NSArray arrayWithObjects:@"set-option", @"-t", sid, @"@lumen-name", encoded, nil],
                 host, NULL) != nil;
}

+ (NSString *)previewSession:(NSString *)sid host:(NSString *)host {
    if (!validID(sid)) return nil;
    return query([NSArray arrayWithObjects:@"capture-pane", @"-p", @"-t",
                 [sid stringByAppendingString:@":"], nil], host, NULL);
}

+ (NSString *)historyForSession:(NSString *)sid host:(NSString *)host {
    if (!validID(sid)) return nil;
    // capture-pane -E -1 includes row zero when there is no history.
    return query([NSArray arrayWithObjects:@"if-shell", @"-F", @"-t",
        [sid stringByAppendingString:@":"], @"#{history_size}",
        [NSString stringWithFormat:@"capture-pane -p -S - -E -1 -t %@:", sid], nil], host, NULL);
}

+ (BOOL)clearHistoryForSession:(NSString *)sid host:(NSString *)host {
    if (!validID(sid)) return NO;
    return query([NSArray arrayWithObjects:@"clear-history", @"-t", [sid stringByAppendingString:@":"], nil],
                 host, NULL) != nil;
}
@end
