// SPDX-License-Identifier: GPL-2.0-or-later
// A folder or a file that Assistant names is found again by Files. One that has become a link to where keys are kept
// since Assistant looked is refused, in the same words, and nothing of it is shown.
#define main filesMain
#import "FilesDemo.m"
#undef main
#include <assert.h>

static NSString *shown(void) { return [[[FilesDemo handleMCPContext] objectForKey:@"active_directory"] description]; }
static void turn(double seconds) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static NSDictionary *ask(LumenFilesAppDelegate *app, NSString *op, NSString *path)
{
    NSDictionary *said = [app lumenMCPPerform:op arguments:[NSDictionary dictionaryWithObject:path forKey:@"path"]];
    turn(0.3);
    return said;
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    NSString *home = [[[NSProcessInfo processInfo] environment] objectForKey:@"HOME"];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *work = [home stringByAppendingPathComponent:@"Work"], *keys = [home stringByAppendingPathComponent:@".ssh"];
    for (NSString *folder in [NSArray arrayWithObjects:[work stringByAppendingPathComponent:@"notes"], keys, nil])
        assert([files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([@"plain" writeToFile:[work stringByAppendingPathComponent:@"notes/a.bin"] atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert([@"key" writeToFile:[keys stringByAppendingPathComponent:@"a.bin"] atomically:NO encoding:NSUTF8StringEncoding error:NULL]);

    LumenFilesAppDelegate *app = [LumenFilesAppDelegate new];
    [NSApp setDelegate:app];
    [app applicationDidFinishLaunching:nil];
    turn(0.5);

    NSString *notes = [work stringByAppendingPathComponent:@"notes"], *file = [notes stringByAppendingPathComponent:@"a.bin"];
    assert([[ask(app, @"open_folder", notes) objectForKey:@"ok"] boolValue] && [shown() isEqual:notes]);
    assert([[ask(app, @"open_folder", work) objectForKey:@"ok"] boolValue] && [shown() isEqual:work]);
    assert([[ask(app, @"reveal", file) objectForKey:@"ok"] boolValue] && [shown() isEqual:notes]);
    assert([[ask(app, @"open_folder", work) objectForKey:@"ok"] boolValue]);

    // The folder is moved away and a link takes its place.
    assert([files moveItemAtPath:notes toPath:[work stringByAppendingPathComponent:@"old"] error:NULL]);
    assert([files createSymbolicLinkAtPath:notes withDestinationPath:keys error:NULL]);
    for (NSString *op in [NSArray arrayWithObjects:@"open_folder", @"open_directory", @"reveal", nil]) {
        NSDictionary *said = ask(app, op, [op isEqual:@"reveal"] ? file : notes);
        assert(![[said objectForKey:@"ok"] boolValue] && [[said objectForKey:@"error"] hasSuffix:@"is kept with sign-ins and keys, so it is not opened from here."]);
        assert([shown() isEqual:work]);
    }
    // As the desktop hands it to a Files that has only just started, and to one that runs.
    [FilesDemo handleOpenURLs:[NSArray arrayWithObject:[[NSURL fileURLWithPath:file] absoluteString]] action:@"select"
                      options:[NSDictionary dictionaryWithObject:@"yes" forKey:@"lumen-guarded"]];
    turn(0.3);
    assert([shown() isEqual:work]);
    // A person's own way there is not Assistant's, and stays open.
    [FilesDemo handleOpenURLs:[NSArray arrayWithObject:[[NSURL fileURLWithPath:keys] absoluteString]] action:nil options:nil];
    turn(0.3);
    assert([shown() isEqual:keys]);
    puts("Files: what Assistant hands over is looked at again, and stays out of where keys are");
    [pool drain];
    return 0;
}
