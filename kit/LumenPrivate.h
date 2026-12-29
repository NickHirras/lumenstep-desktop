// SPDX-License-Identifier: LGPL-2.1-or-later
// Where an account keeps its sign-ins and keys. What an agent names is never opened from there, and the
// app that opens a file for one checks it itself: between the moment someone else looked and the moment
// the app reads, a link can take the place of the file.
//
//     // On a reader thread, for a file that Assistant handed over:
//     NSString *real = nil;
//     int held = LMHoldPlace(path, &real);          // the place itself, whatever happens to its name now
//     if (held < 0) fail with errno
//     if (LMPlaceIsPrivate(path) || LMPlaceIsPrivate(real)) refuse with LMPrivateRefusal(path)
//     read LMHeldPath(held), show it as `real`, then close(held)
//
// The rule is the one of desktop/protected_paths.py, desktop/recall.py and desktop/assistant_checkpoints.py.
// desktop/test_private_places.py holds the lists together.
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef O_PATH
#define O_PATH 010000000
#endif

// In the home folder, with everything under them.
static const char *const LMPrivateInHome[] = {
    ".ssh", ".gnupg", ".aws", ".kube", ".docker", ".netrc", ".git-credentials", ".npmrc", ".pypirc", ".pgpass",
    ".password-store", ".pki", ".mozilla", ".thunderbird", ".config/BraveSoftware", ".config/chromium",
    ".config/evolution", ".config/gcloud", ".config/gh", ".config/git/credentials", ".config/goa-1.0",
    ".config/google-chrome", ".config/rclone", ".local/share/keyrings", ".local/share/gnupg",
    ".config/lumenstep-mcp.json", ".config/lumenstep-assistant.json", ".t3/userdata", ".claude", ".codex", ".grok",
    ".copilot", ".gemini", NULL };
// The name of any folder on the way, or of the file, wherever it is.
static const char *const LMPrivateParts[] = {
    ".ssh", ".gnupg", "keyrings", "password-store", ".password-store", ".aws", ".kube", ".docker", ".netrc", NULL };
// The name of the file, wherever it is.
static const char *const LMPrivateNames[] = {
    ".git-credentials", ".npmrc", ".pypirc", ".pgpass", ".xauthority", ".iceauthority", "antigravity-oauth-token", NULL };
// The same, whatever its ending.
static const char *const LMPrivateStems[] = { "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", NULL };

static inline BOOL lmPrivateListed(const char *const *list, NSString *name)
{
    for (; *list; list++) if ([name isEqual:[NSString stringWithUTF8String:*list]]) return YES;
    return NO;
}

// By its name alone. Ask for the name it was given and for the one it resolves to.
static inline BOOL LMPlaceIsPrivate(NSString *path)
{
    if (![path length]) return NO;
    if ([path isEqual:@"/etc/shadow"] || [path isEqual:@"/etc/gshadow"]) return YES;
    char real[PATH_MAX];
    NSString *home = NSHomeDirectory();
    const char *resolved = realpath([home fileSystemRepresentation], real);
    for (NSString *base in [NSArray arrayWithObjects:home, resolved ? [NSString stringWithUTF8String:resolved] : home, nil]) {
        NSString *under = [base stringByAppendingString:@"/"];
        if (![path hasPrefix:under]) continue;
        NSString *rest = [[path substringFromIndex:[under length]] stringByAppendingString:@"/"];
        for (const char *const *each = LMPrivateInHome; *each; each++)
            if ([rest hasPrefix:[NSString stringWithFormat:@"%s/", *each]]) return YES;
    }
    NSArray *parts = [[path lowercaseString] componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i < [parts count]; i++) {
        NSString *part = [parts objectAtIndex:i];
        if ([part hasPrefix:@".env"] || lmPrivateListed(LMPrivateParts, part)) return YES;
        if ([part isEqual:@"gcloud"] && i && [[parts objectAtIndex:i - 1] isEqual:@".config"]) return YES;
    }
    NSString *name = [parts lastObject];
    return lmPrivateListed(LMPrivateNames, name) || lmPrivateListed(LMPrivateStems, [name stringByDeletingPathExtension]);
}

static inline NSString *LMPrivateRefusal(NSString *path)
{
    return [NSString stringWithFormat:@"“%@” is kept with sign-ins and keys, so it is not opened from here.", [path lastPathComponent]];
}

// Takes hold of what is at a path without reading it, and says where it really is. -1 with errno when
// nothing is there. This touches the disk: never call it on the main thread.
static inline int LMHoldPlace(NSString *path, NSString **real)
{
    char held[PATH_MAX], itself[32];
    int fd = open([path fileSystemRepresentation], O_PATH | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat info;
    snprintf(itself, sizeof itself, "/proc/self/fd/%d", fd);
    ssize_t n = readlink(itself, held, sizeof held - 1);
    // A file that was deleted meanwhile has a name that leads nowhere.
    if (n <= 0 || fstat(fd, &info) || !info.st_nlink) {
        close(fd);
        errno = ENOENT;
        return -1;
    }
    held[n] = 0;
    if (real) *real = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:held length:n];
    return fd;
}

// A name for exactly what is held, to read it by.
static inline NSString *LMHeldPath(int fd) { return [NSString stringWithFormat:@"/proc/self/fd/%d", fd]; }
