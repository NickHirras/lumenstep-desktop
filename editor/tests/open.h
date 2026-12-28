// SPDX-License-Identifier: GPL-2.0-or-later
// Editor opens a file at once when the disk answers at once, and otherwise as soon as it
// does. A test that goes on with the document waits for it, however busy the computer is.
static void openFile(LEEditor *app, NSString *path) {
    NSString *file = [path stringByResolvingSymlinksInPath];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:20];
    [app open:path];
    while (![app->tab->doc->path isEqual:file] && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert([app->tab->doc->path isEqual:file]);
}
