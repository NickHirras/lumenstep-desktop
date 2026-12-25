// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#import "FilesAssociations.inc"
#include <assert.h>
#include <unistd.h>

static void writeFixture(NSString *path, NSString *contents)
{
    assert([contents writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}

static void writePlayer(NSString *applications, NSString *desktopID, NSString *runner, NSString *fieldCode)
{
    NSString *entry = [NSString stringWithFormat:@"[Desktop Entry]\nType=Application\nName=Fixture Player\n"
        "Exec=/bin/sh \"%@\" %@\nMimeType=audio/mpeg;audio/vnd.wave;\n", runner, fieldCode];
    writeFixture([applications stringByAppendingPathComponent:desktopID], entry);
}

int main(void)
{
    char base[] = "/tmp/lumen-files-associations-XXXXXX";
    assert(mkdtemp(base));
    assert(setenv("HOME", base, 1) == 0);
    assert(unsetenv("LUMEN_TRASH") == 0);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *root = [NSString stringWithUTF8String:base];
    NSString *data = [root stringByAppendingPathComponent:@"data"];
    NSString *config = [root stringByAppendingPathComponent:@"config"];
    NSString *applications = [data stringByAppendingPathComponent:@"applications"];
    NSString *output = [root stringByAppendingPathComponent:@"launched"];
    NSString *runner = [root stringByAppendingPathComponent:@"player"];
    assert(setenv("XDG_DATA_HOME", [data fileSystemRepresentation], 1) == 0);
    assert(setenv("XDG_CONFIG_HOME", [config fileSystemRepresentation], 1) == 0);
    assert(setenv("XDG_CONFIG_DIRS", [config fileSystemRepresentation], 1) == 0);
    assert(setenv("LUMEN_ASSOCIATIONS_TEST_OUTPUT", [output fileSystemRepresentation], 1) == 0);

    NSFileManager *fm = [NSFileManager defaultManager];
    assert([fm createDirectoryAtPath:applications withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([fm createDirectoryAtPath:config withIntermediateDirectories:YES attributes:nil error:NULL]);
    writeFixture(runner, @"printf '%s\\n' launch \"$@\" >>\"$LUMEN_ASSOCIATIONS_TEST_OUTPUT\"\n");
    NSString *player = @"lumen-files-fixture.desktop";
    NSString *other = @"lumen-files-other.desktop";
    NSString *single = @"lumen-files-single.desktop";
    writePlayer(applications, player, runner, @"%F");
    writePlayer(applications, other, runner, @"%U");
    writePlayer(applications, single, runner, @"%f");
    // lumen-open's own entry takes any number of files and is still not an app to choose.
    NSString *opener = @LMOpenerDesktopID;
    writePlayer(applications, opener, runner, @"%F");
    writeFixture([config stringByAppendingPathComponent:@"mimeapps.list"], [NSString stringWithFormat:
        @"[Default Applications]\naudio/mpeg=%@;\naudio/vnd.wave=%@;\n", player, player]);

    NSString *first = [root stringByAppendingPathComponent:@"B spaced % name.mp3"];
    NSString *second = [root stringByAppendingPathComponent:@"A unicode é.wav"];
    NSString *playlist = [root stringByAppendingPathComponent:@"Other.m3u"];
    NSString *book = [root stringByAppendingPathComponent:@"Other.m4a"];
    for (NSString *path in [NSArray arrayWithObjects:first, second, playlist, book, nil]) {
        writeFixture(path, @"Placeholder");
    }
    FSNode *mp3 = [LMFSNode nodeWithPath:first];
    FSNode *wav = [LMFSNode nodeWithPath:second];
    NSArray *nodes = [NSArray arrayWithObjects:mp3, wav, nil];
    assert(unsetenv("LUMEN_INSTALLED") == 0);
    assert(!filesAreBatchAudioNodes(nodes));
    assert(setenv("LUMEN_INSTALLED", "1", 1) == 0);
    assert(filesAreBatchAudioNodes(nodes));
    assert(!filesAreBatchAudioNodes([NSArray arrayWithObject:mp3]));
    assert(!filesAreBatchAudioNodes([NSArray arrayWithObjects:mp3, [LMFSNode nodeWithPath:playlist], nil]));
    assert(!filesAreBatchAudioNodes([NSArray arrayWithObjects:mp3, [LMFSNode nodeWithPath:book], nil]));
    NSArray *types = filesAudioBatchTypes(nodes);
    NSArray *expectedTypes = [NSArray arrayWithObjects:@"audio/mpeg", @"audio/vnd.wave", nil];
    assert([types isEqual:expectedTypes]);
    NSString *defaultID = nil;
    NSArray *choices = [filesCommonBatchHandlers(types, &defaultID) valueForKey:@"id"];
    assert([defaultID isEqual:player] && [choices containsObject:player] && [choices containsObject:other]);
    assert(![choices containsObject:single] && ![choices containsObject:opener]);
    assert(filesSetDefaultDesktopIDForType(other, @"audio/vnd.wave"));
    choices = [filesCommonBatchHandlers(types, &defaultID) valueForKey:@"id"];
    assert(!defaultID && [choices containsObject:player] && [choices containsObject:other]);
    assert(filesSetDefaultDesktopIDForType(single, @"audio/mpeg"));
    assert(filesSetDefaultDesktopIDForType(single, @"audio/vnd.wave"));
    choices = [filesCommonBatchHandlers(types, &defaultID) valueForKey:@"id"];
    assert(!defaultID && ![choices containsObject:single]);

    NSArray *paths = [nodes valueForKey:@"path"];
    assert(!filesLaunchPathsWithDesktopID(paths, single));
    assert(![fm fileExistsAtPath:output]);
    assert(filesLaunchPathsWithDesktopID(paths, player));
    for (int attempt = 0; attempt < 100 && ![fm fileExistsAtPath:output]; attempt++) usleep(20000);
    usleep(100000);
    NSString *launched = [NSString stringWithContentsOfFile:output encoding:NSUTF8StringEncoding error:NULL];
    NSString *expectedLaunch = [NSString stringWithFormat:@"launch\n%@\n%@\n", first, second];
    assert([launched isEqual:expectedLaunch]);

    assert([fm removeItemAtPath:second error:NULL]);
    assert(symlink([first fileSystemRepresentation], [second fileSystemRepresentation]) == 0);
    assert(!filesAudioBatchTypes(nodes));
    assert([fm removeItemAtPath:root error:NULL]);
    [pool drain];
    puts("Files media associations passed");
    return 0;
}
