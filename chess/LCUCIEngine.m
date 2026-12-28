// SPDX-License-Identifier: GPL-2.0-or-later
#import "LCUCIEngine.h"
#import "LCChessEngine.h"
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <sys/select.h>

@implementation LCUCIEngine

+ (NSString *)discoverEnginePath {
    const char *envPath = getenv("LUMEN_CHESS_ENGINE");
    if (envPath) {
        if (envPath[0] == '\0' || strcmp(envPath, "none") == 0 || strcmp(envPath, "builtin") == 0) {
            return nil; // explicitly disabled for fallback testing
        }
        if (access(envPath, X_OK) == 0) {
            return [NSString stringWithUTF8String:envPath];
        }
    }

    static NSString *const candidates[] = {
        @"/usr/games/stockfish",
        @"/usr/bin/stockfish",
        @"/usr/local/bin/stockfish",
        @"/usr/games/gnuchess",
        nil
    };
    for (int i = 0; candidates[i] != nil; i++) {
        if (access([candidates[i] UTF8String], X_OK) == 0) {
            return candidates[i];
        }
    }

    const char *pathEnv = getenv("PATH");
    if (pathEnv) {
        NSArray *dirs = [[NSString stringWithUTF8String:pathEnv] componentsSeparatedByString:@":"];
        for (NSString *dir in dirs) {
            if ([dir length] == 0) continue;
            NSString *cand = [dir stringByAppendingPathComponent:@"stockfish"];
            if (access([cand UTF8String], X_OK) == 0) return cand;
        }
    }
    return nil;
}

+ (NSString *)displayNameForDifficulty:(LCDifficulty)diff {
    switch (diff) {
        case LCDifficultyBeginner: return @"Beginner (1320)";
        case LCDifficultyCasual:   return @"Casual (1550)";
        case LCDifficultyClub:     return @"Club (1900)";
        case LCDifficultyStrong:   return @"Strong (2300)";
        case LCDifficultyMaster:   return @"Master (Max)";
    }
    return @"Club (1900)";
}

+ (int)fallbackDepthForDifficulty:(LCDifficulty)diff {
    switch (diff) {
        case LCDifficultyBeginner: return 1;
        case LCDifficultyCasual:   return 2;
        case LCDifficultyClub:     return 3;
        case LCDifficultyStrong:   return 3;
        case LCDifficultyMaster:   return 4;
    }
    return 2;
}

static int movetimeForDifficulty(LCDifficulty diff) {
    switch (diff) {
        case LCDifficultyBeginner: return 140;
        case LCDifficultyCasual:   return 200;
        case LCDifficultyClub:     return 300;
        case LCDifficultyStrong:   return 450;
        case LCDifficultyMaster:   return 650;
    }
    return 250;
}

- (id)initWithDelegate:(id<LCUCIEngineDelegate>)aDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = aDelegate;
    childPid = -1;
    toEngineFd = -1;
    fromEngineFd = -1;
    difficulty = LCDifficultyClub;
    nextTag = 1;
    readBuffer = [[NSMutableString alloc] init];
    enginePath = [[LCUCIEngine discoverEnginePath] copy];
    engineName = [@"Computer" copy];
    return self;
}

- (void)dealloc {
    [self stopEngine];
    [readBuffer release];
    [enginePath release];
    [engineName release];
    [queuedCommand release];
    [super dealloc];
}

- (BOOL)writeLine:(NSString *)line {
    if (toEngineFd < 0 || !running) return NO;
    NSString *full = [line stringByAppendingString:@"\n"];
    const char *bytes = [full UTF8String];
    size_t len = strlen(bytes);
    size_t written = 0;
    while (written < len) {
        ssize_t n = write(toEngineFd, bytes + written, len - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        written += (size_t)n;
    }
    return YES;
}

- (void)applyDifficultyOptions {
    if (!running) return;
    [self writeLine:@"setoption name Threads value 1"];
    [self writeLine:@"setoption name Hash value 32"];
    switch (difficulty) {
        case LCDifficultyBeginner:
            [self writeLine:@"setoption name Skill Level value 1"];
            [self writeLine:@"setoption name UCI_LimitStrength value true"];
            [self writeLine:@"setoption name UCI_Elo value 1320"];
            break;
        case LCDifficultyCasual:
            [self writeLine:@"setoption name Skill Level value 5"];
            [self writeLine:@"setoption name UCI_LimitStrength value true"];
            [self writeLine:@"setoption name UCI_Elo value 1550"];
            break;
        case LCDifficultyClub:
            [self writeLine:@"setoption name Skill Level value 10"];
            [self writeLine:@"setoption name UCI_LimitStrength value true"];
            [self writeLine:@"setoption name UCI_Elo value 1900"];
            break;
        case LCDifficultyStrong:
            [self writeLine:@"setoption name Skill Level value 15"];
            [self writeLine:@"setoption name UCI_LimitStrength value true"];
            [self writeLine:@"setoption name UCI_Elo value 2300"];
            break;
        case LCDifficultyMaster:
            [self writeLine:@"setoption name UCI_LimitStrength value false"];
            [self writeLine:@"setoption name Skill Level value 20"];
            break;
    }
}

// The engine speaks only when it was asked something, so an idle game does not
// wake the computer.
- (void)listen {
    if (!pollTimer)
        pollTimer = [NSTimer scheduledTimerWithTimeInterval:0.015 target:self
            selector:@selector(pollEngine:) userInfo:nil repeats:YES];
}

- (BOOL)start {
    if (running) return YES;
    if (!enginePath || [enginePath length] == 0) return NO;

    signal(SIGPIPE, SIG_IGN);

    int inPipe[2], outPipe[2];
    if (pipe(inPipe) != 0) return NO;
    if (pipe(outPipe) != 0) {
        close(inPipe[0]); close(inPipe[1]);
        return NO;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(inPipe[0]); close(inPipe[1]);
        close(outPipe[0]); close(outPipe[1]);
        return NO;
    }

    if (pid == 0) {
        // Child process
        dup2(inPipe[0], STDIN_FILENO);
        dup2(outPipe[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        close(inPipe[0]); close(inPipe[1]);
        close(outPipe[0]); close(outPipe[1]);

        const char *path = [enginePath UTF8String];
        char *argv[3];
        argv[0] = (char *)path;
        // If gnuchess is somehow chosen as fallback, pass --uci
        if (strstr(path, "gnuchess") != NULL) {
            argv[1] = (char *)"--uci";
            argv[2] = NULL;
        } else {
            argv[1] = NULL;
            argv[2] = NULL;
        }
        execv(path, argv);
        _exit(127);
    }

    // Parent process
    close(inPipe[0]);
    close(outPipe[1]);

    int flags = fcntl(outPipe[0], F_GETFL, 0);
    if (flags >= 0) fcntl(outPipe[0], F_SETFL, flags | O_NONBLOCK);
    fcntl(inPipe[1], F_SETFD, FD_CLOEXEC);
    fcntl(outPipe[0], F_SETFD, FD_CLOEXEC);

    childPid = pid;
    toEngineFd = inPipe[1];
    fromEngineFd = outPipe[0];
    fcntl(toEngineFd, F_SETFL, O_NONBLOCK);
    searchStartTime = [NSDate timeIntervalSinceReferenceDate];
    running = YES;
    uciReady = NO;
    searching = NO;
    [readBuffer setString:@""];

    [self writeLine:@"uci"];
    [self listen];
    return YES;
}

- (void)stopEngine {
    if (pollTimer) {
        [pollTimer invalidate];
        pollTimer = nil;
    }
    if (running && toEngineFd >= 0) {
        [self writeLine:@"quit"];
    }
    if (toEngineFd >= 0) { close(toEngineFd); toEngineFd = -1; }
    if (fromEngineFd >= 0) { close(fromEngineFd); fromEngineFd = -1; }
    if (childPid > 0) {
        int status = 0;
        pid_t w = waitpid(childPid, &status, WNOHANG);
        if (w == 0) {
            usleep(40000);
            w = waitpid(childPid, &status, WNOHANG);
        }
        if (w == 0) {
            kill(childPid, SIGTERM);
            usleep(40000);
            w = waitpid(childPid, &status, WNOHANG);
            if (w == 0) {
                kill(childPid, SIGKILL);
                waitpid(childPid, &status, 0);
            }
        }
        childPid = -1;
    }
    activeTag = 0;
    stopping = NO;
    running = NO;
    uciReady = NO;
    searching = NO;
    [queuedCommand release];
    queuedCommand = nil;
}

- (BOOL)isAvailable {
    return running && childPid > 0;
}

- (BOOL)isSearching {
    return searching;
}

- (NSString *)engineName {
    return engineName ?: @"Computer";
}

- (NSString *)enginePath {
    return enginePath;
}

- (LCDifficulty)difficulty {
    return difficulty;
}

- (void)setDifficulty:(LCDifficulty)diff {
    difficulty = diff;
    if (running && uciReady && !searching && !stopping) {
        [self applyDifficultyOptions];
    }
}

- (void)sendQueuedSearch {
    if (!uciReady || stopping || !queuedCommand) return;
    [self applyDifficultyOptions];
    [self writeLine:queuedCommand];
    [queuedCommand release];
    queuedCommand = nil;
    searching = YES;
    searchStartTime = [NSDate timeIntervalSinceReferenceDate];
    [self listen];
}

- (void)handleLine:(NSString *)line {
    if ([line hasPrefix:@"id name "]) {
        NSString *name = [[line substringFromIndex:8]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([name length] > 0) {
            [engineName autorelease];
            engineName = [name copy];
        }
    } else if ([line isEqualToString:@"uciok"]) {
        [self applyDifficultyOptions];
        [self writeLine:@"isready"];
    } else if ([line isEqualToString:@"readyok"]) {
        BOOL wasReady = uciReady;
        uciReady = YES;
        if (!wasReady && [delegate respondsToSelector:@selector(uciEngine:didBecomeReadyWithName:)]) {
            [delegate uciEngine:self didBecomeReadyWithName:engineName];
        }
        [self sendQueuedSearch];
    } else if ([line hasPrefix:@"bestmove "]) {
        // UCI replies have no request ID. Drain the stopped search's final
        // bestmove before sending another go, even across repeated cancels.
        if (stopping) {
            stopping = NO;
            [self sendQueuedSearch];
            return;
        }
        if (!searching) return;
        NSArray *parts = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSString *mv = ([parts count] >= 2) ? [parts objectAtIndex:1] : nil;
        NSInteger tag = activeTag;
        BOOL wasHint = currentSearchIsHint;
        searching = NO;
        activeTag = 0;

        if (tag > 0) {
            if ([delegate respondsToSelector:@selector(uciEngine:didReceiveBestMove:forTag:isHint:)]) {
                [delegate uciEngine:self didReceiveBestMove:mv forTag:tag isHint:wasHint];
            }
        }
    }
}

- (void)drainAvailableOutput {
    if (fromEngineFd < 0) return;
    char buf[4096];
    for (;;) {
        ssize_t n = read(fromEngineFd, buf, sizeof(buf) - 1);
        if (n > 0) {
            buf[n] = '\0';
            NSString *chunk = [NSString stringWithUTF8String:buf];
            if (chunk) [readBuffer appendString:chunk];
        } else if (n == 0) {
            // EOF — engine exited unexpectedly
            [self stopEngine];
            if ([delegate respondsToSelector:@selector(uciEngineDidFail:reason:)]) {
                [delegate uciEngineDidFail:self reason:@"UCI engine process exited."];
            }
            return;
        } else {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            break;
        }
    }

    for (;;) {
        NSRange nl = [readBuffer rangeOfString:@"\n"];
        if (nl.location == NSNotFound) break;
        NSString *line = [[readBuffer substringToIndex:nl.location]
            stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r"]];
        [readBuffer deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
        [self handleLine:line];
    }
}

- (void)pollEngine:(NSTimer *)timer {
    if (!running) return;
    [self drainAvailableOutput];
    if (running && (searching || stopping || !uciReady) &&
        [NSDate timeIntervalSinceReferenceDate] - searchStartTime > 5) {
        [self stopEngine];
        if ([delegate respondsToSelector:@selector(uciEngineDidFail:reason:)])
            [delegate uciEngineDidFail:self reason:@"Engine timed out."];
    }
    if (running && uciReady && !searching && !stopping) {
        [pollTimer invalidate];
        pollTimer = nil;
    }
}

- (NSInteger)requestMoveForInitialFEN:(NSString *)initialFEN
                             uciMoves:(NSString *)uciMoves
                               isHint:(BOOL)isHint {
    if (!running) {
        if (![self start]) return 0;
    }

    if (searching) {
        [self cancelSearch];
    }

    NSInteger tag = nextTag++;
    activeTag = tag;
    currentSearchIsHint = isHint;

    NSMutableString *posCmd = [NSMutableString string];
    if (!initialFEN || [initialFEN isEqualToString:[LCChessGame startFEN]]) {
        [posCmd appendString:@"position startpos"];
    } else {
        [posCmd appendFormat:@"position fen %@", initialFEN];
    }
    if (uciMoves && [uciMoves length] > 0) {
        [posCmd appendFormat:@" moves %@", uciMoves];
    }

    int mt = isHint ? 350 : movetimeForDifficulty(difficulty);
    NSString *goCmd = [NSString stringWithFormat:@"go movetime %d", mt];

    [queuedCommand release];
    queuedCommand = [[NSString stringWithFormat:@"%@\n%@", posCmd, goCmd] copy];
    [self sendQueuedSearch];
    return tag;
}

- (void)cancelSearch {
    activeTag = 0;
    [queuedCommand release];
    queuedCommand = nil;
    if (searching && running) {
        stopping = YES;
        [self writeLine:@"stop"];
        searching = NO;
    }
}

- (NSString *)synchronousBestMoveForFEN:(NSString *)fen movetimeMs:(int)ms timeoutSeconds:(double)timeout {
    if (!running && ![self start]) return nil;

    // Wait for uciReady
    NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + timeout;
    while (!uciReady && running && [NSDate timeIntervalSinceReferenceDate] < deadline) {
        fd_set rfds;
        FD_ZERO(&rfds);
        if (fromEngineFd < 0) break;
        FD_SET(fromEngineFd, &rfds);
        struct timeval tv = { 0, 20000 };
        select(fromEngineFd + 1, &rfds, NULL, NULL, &tv);
        [self drainAvailableOutput];
    }
    if (!uciReady) return nil;

    NSString *posCmd = (!fen || [fen isEqualToString:[LCChessGame startFEN]])
        ? @"position startpos"
        : [NSString stringWithFormat:@"position fen %@", fen];
    [self writeLine:posCmd];
    [self writeLine:[NSString stringWithFormat:@"go movetime %d", ms]];

    NSString *foundMove = nil;
    NSMutableString *buf = [NSMutableString string];
    char raw[4096];

    while (!foundMove && running && [NSDate timeIntervalSinceReferenceDate] < deadline) {
        fd_set rfds;
        FD_ZERO(&rfds);
        if (fromEngineFd < 0) break;
        FD_SET(fromEngineFd, &rfds);
        struct timeval tv = { 0, 20000 };
        int sel = select(fromEngineFd + 1, &rfds, NULL, NULL, &tv);
        if (sel > 0 && FD_ISSET(fromEngineFd, &rfds)) {
            ssize_t n = read(fromEngineFd, raw, sizeof(raw) - 1);
            if (n > 0) {
                raw[n] = '\0';
                NSString *chunk = [NSString stringWithUTF8String:raw];
                if (chunk) [buf appendString:chunk];
                for (;;) {
                    NSRange nl = [buf rangeOfString:@"\n"];
                    if (nl.location == NSNotFound) break;
                    NSString *line = [[buf substringToIndex:nl.location]
                        stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r"]];
                    [buf deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
                    if ([line hasPrefix:@"bestmove "]) {
                        NSArray *parts = [line componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if ([parts count] >= 2) foundMove = [parts objectAtIndex:1];
                        break;
                    }
                }
            } else if (n == 0) {
                break;
            }
        }
    }
    return foundMove;
}

@end
