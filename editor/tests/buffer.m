// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEBuffer.h"
#include <assert.h>
#include <unistd.h>
#include <sys/xattr.h>

static void CheckIndex(LEBuffer *b, NSString *reference)
{
    assert([b isEqualToString:reference]);
    NSUInteger line = 0, start = 0;
    for (NSUInteger i = 0; i < [reference length]; i++) {
        if (i % 37 == 0 || [reference characterAtIndex:i] == '\n') {
            assert([b lineAt:i] == line);
            assert([b startOfLine:line] == start);
        }
        if ([reference characterAtIndex:i] == '\n') {
            line++;
            start = i + 1;
        }
    }
    assert([b lineCount] == line + 1);
    assert([b lineAt:[b length]] == line);
    assert([b startOfLine:line] == start);
    assert([b startOfLine:line + 1] == [reference length]);
}

static void CheckEdits(void)
{
    NSString *rows = [@"" stringByPaddingToLength:200000 withString:@"0123456789\n" startingAtIndex:0];
    LEBuffer *b = [[LEBuffer alloc] initWithString:rows];
    LEBuffer *snapshot = [b mutableCopy];
    NSMutableString *reference = [rows mutableCopy];
    CheckIndex(b, reference);
    for (NSUInteger i = 0; i < 1000; i++) {
        NSUInteger pos = random() % ([b length] + 1);
        if (i % 8 == 0) pos = 0;
        if (i % 8 == 1) pos = [b length];
        NSRange r = NSMakeRange(pos, MIN(123U, [b length] - pos));
        NSString *insert = i % 2 ? @"\nnew\n" : @"";
        [reference replaceCharactersInRange:r withString:insert];
        [b replaceCharactersInRange:r withString:insert];
        if (i % 100 == 0) CheckIndex(b, reference);
    }
    CheckIndex(b, reference);
    [b setString:@""];
    CheckIndex(b, @"");
    [b appendString:@"\n"];
    CheckIndex(b, @"\n");
    CheckIndex(snapshot, rows);
    [snapshot release];
    [reference release];
    [b release];
}

static void CheckFiles(NSString *path)
{
    NSString *error = nil;
    LEBuffer *b = [[LEBuffer alloc] initWithString:@"é\nñ\n"];
    for (NSString *encoding in [LEBuffer encodings]) {
        b.encoding = encoding;
        if ([encoding isEqual:@"ASCII"]) {
            assert(![b canEncode:encoding]);
            continue;
        }
        for (NSString *ending in [NSArray arrayWithObjects:@"LF", @"CR", @"CRLF", nil]) {
            b.eol = ending;
            assert([b savePath:path error:&error]);
            LEBuffer *read = [LEBuffer openPath:path error:&error];
            assert([read isEqualToString:b]);
            assert([read.eol isEqual:ending]);
            if (![encoding isEqual:@"Windows-1252"]) assert([read.encoding isEqual:encoding]);
            assert([read.fingerprint isEqual:b.fingerprint]);
        }
    }
    NSData *saved = [NSData dataWithContentsOfFile:path];
    [b appendString:@"🙂"];
    assert(![b savePath:path error:&error]);
    assert([[NSData dataWithContentsOfFile:path] isEqual:saved]);
    b.encoding = @"UTF-8";
    assert([@"other" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    assert(![b savePath:path error:&error]);
    assert([error isEqual:@"File changed on disk"]);
    assert([[LEBuffer openPath:path error:&error] isEqual:@"other"]);
    const char *file = [path fileSystemRepresentation];
    BOOL supportsAttributes = setxattr(file, "user.editor", "ok", 2, 0) == 0;
    b.fingerprint = nil;
    assert([b savePath:path error:&error]);
    if (supportsAttributes) {
        char value[2];
        assert(getxattr(file, "user.editor", value, sizeof(value)) == 2);
        assert(!memcmp(value, "ok", 2));
    }
    assert(unlink([path fileSystemRepresentation]) == 0);
    assert(![b savePath:path error:&error]);
    [b release];
}

static void CheckBoundaries(NSString *path)
{
    NSMutableString *s = [NSMutableString string];
    [s appendString:[@"" stringByPaddingToLength:16383 withString:@"a" startingAtIndex:0]];
    [s appendString:@"🙂"];
    [s appendString:[@"" stringByPaddingToLength:49148 withString:@"b" startingAtIndex:0]];
    [s appendString:@"🙂\n"]; // four-byte sequence straddles 64 KiB read boundary
    [s appendString:[@"" stringByPaddingToLength:2000000 withString:@"line\n" startingAtIndex:0]];
    LEBuffer *b = [[LEBuffer alloc] initWithString:s];
    b.eol = @"CRLF";
    assert([b savePath:path error:NULL]);
    LEBuffer *read = [LEBuffer openPath:path error:NULL];
    CheckIndex(read, s);
    assert([read.eol isEqual:@"CRLF"]);
    NSString *stamp = b.fingerprint;
    NSString *draft = [path stringByAppendingPathExtension:@"draft"];
    [b insertString:@"\uFEFF" atIndex:0];
    assert([b writeDraft:draft error:NULL]);
    assert([stamp isEqual:b.fingerprint]);
    assert([[LEBuffer openPath:draft encoding:@"UTF-8" error:NULL] isEqual:b]);
    [b setString:@"x\0y"];
    assert([b writeDraft:draft error:NULL]);
    assert(![LEBuffer openPath:draft error:NULL]);
    assert([[LEBuffer openPath:draft encoding:@"UTF-8" error:NULL] isEqual:b]);
    assert(!unlink([draft fileSystemRepresentation]));
    assert(!unlink([path fileSystemRepresentation]));
    [b release];
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    CheckEdits();
    CheckFiles(path);
    CheckBoundaries(path);
    [pool drain];
    return 0;
}
