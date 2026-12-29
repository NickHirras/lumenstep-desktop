// SPDX-License-Identifier: LGPL-2.1-or-later
// What is never opened for an agent, by name and by where a name leads now.
#import <LumenStep/LumenPrivate.h>
#include <assert.h>
#include <stdio.h>

static NSString *in(NSString *folder, NSString *name) { return [folder stringByAppendingPathComponent:name]; }

static void private(NSString *path, BOOL expected)
{
    if (LMPlaceIsPrivate(path) == expected) return;
    fprintf(stderr, "%s: expected %s\n", [path UTF8String], expected ? "private" : "open");
    exit(1);
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *home = NSHomeDirectory();
    for (NSString *name in [NSArray arrayWithObjects:@".ssh", @".ssh/config", @".aws/credentials", @".config/gh/hosts.yml",
            @".claude/.credentials.json", @".codex/auth.json", @".local/share/keyrings/login.keyring", @".mozilla/x", @".config/gcloud", nil])
        private(in(home, name), YES);
    for (NSString *name in [NSArray arrayWithObjects:@"/etc/shadow", @"/srv/app/.env", @"/srv/app/.env.local", @"/srv/id_rsa",
            @"/srv/ID_RSA.pub", @"/srv/.SSH/x", @"/srv/keyrings/a", @"/srv/.npmrc", @"/srv/.config/gcloud/x", nil]) private(name, YES);
    for (NSString *name in [NSArray arrayWithObjects:@"", @"/", @"/etc/passwd", @"/srv/ssh/x", @"/srv/environment", @"/srv/gcloud/x",
            @"/srv/.mozilla/x", @"/srv/my_id_rsa_notes.md", nil]) private(name, NO);
    private(in(home, @".sshd"), NO);
    private(in(home, @"Projects/.config/ghx"), NO);

    // A link that takes a file's place is seen, and what is held stays what it was.
    NSString *folder = in(NSTemporaryDirectory(), [[NSProcessInfo processInfo] globallyUniqueString]);
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *key = in(folder, @".ssh/key"), *notes = in(folder, @"notes.txt"), *real = nil;
    assert([files createDirectoryAtPath:in(folder, @".ssh") withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([@"secret" writeToFile:key atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"words" writeToFile:notes atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    int held = LMHoldPlace(notes, &real);
    assert(held >= 0 && [real isEqual:[notes stringByResolvingSymlinksInPath]] && !LMPlaceIsPrivate(real));
    assert([files moveItemAtPath:notes toPath:in(folder, @"moved.txt") error:NULL]);
    assert(!symlink([key fileSystemRepresentation], [notes fileSystemRepresentation]));
    assert([[NSString stringWithContentsOfFile:LMHeldPath(held) encoding:NSUTF8StringEncoding error:NULL] isEqual:@"words"]);
    close(held);
    held = LMHoldPlace(notes, &real);
    assert(held >= 0 && !LMPlaceIsPrivate(notes) && LMPlaceIsPrivate(real));
    close(held);
    assert(LMHoldPlace(in(folder, @"none"), &real) < 0 && errno == ENOENT);
    assert([files removeItemAtPath:folder error:NULL]);
    puts("Private places: names, endings and links that lead there passed");
    [pool drain];
    return 0;
}
