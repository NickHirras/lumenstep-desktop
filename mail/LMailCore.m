// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMailCore.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>

static const NSUInteger LMailBodyLimit = 32000;
static const NSUInteger LMailFieldLimit = 512;

NSString *LMailString(id value) {
    if ([value isKindOfClass:[NSString class]]) return value;
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    return @"";
}

BOOL LMailBool(id value) {
    if ([value respondsToSelector:@selector(boolValue)] && ![value isKindOfClass:[NSNull class]]) return [value boolValue];
    return NO;
}

long long LMailNumber(id value) {
    if ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) return [value longLongValue];
    return 0;
}

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *LMailDisplayName(NSString *sender) {
    NSString *s = trim(sender);
    NSRange lt = [s rangeOfString:@"<" options:NSBackwardsSearch];
    if (lt.location != NSNotFound && [s hasSuffix:@">"]) {
        NSString *name = trim([s substringToIndex:lt.location]);
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"'"]];
        if ([name length]) return name;
        return [s substringWithRange:NSMakeRange(lt.location + 1, [s length] - lt.location - 2)];
    }
    return s;
}

static BOOL validAddress(NSString *a) {
    NSUInteger n = [a length];
    NSRange at = [a rangeOfString:@"@" options:NSBackwardsSearch];
    if (n > 254 || at.location == NSNotFound || at.location == 0 || at.location + 1 >= n) return NO;
    NSCharacterSet *local = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._%+'-"];
    NSCharacterSet *domainSet = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    NSString *l = [a substringToIndex:at.location], *d = [a substringFromIndex:at.location + 1];
    if ([[l stringByTrimmingCharactersInSet:local] length] || [[d stringByTrimmingCharactersInSet:domainSet] length]) return NO;
    NSRange dot = [d rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location == NSNotFound || dot.location == 0) return NO;
    NSString *tld = [d substringFromIndex:dot.location + 1];
    NSCharacterSet *alpha = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"];
    return [tld length] >= 2 && ![[tld stringByTrimmingCharactersInSet:alpha] length];
}

NSString *LMailRecipient(NSString *field, NSString **problem) {
    NSString *s = trim(field);
    if (![s length]) { if (problem) *problem = @"Add a recipient."; return nil; }
    NSString *candidate = s;
    NSRange lt = [s rangeOfString:@"<" options:NSBackwardsSearch];
    if (lt.location != NSNotFound) {
        if (![s hasSuffix:@">"]) { if (problem) *problem = @"Check the recipient address."; return nil; }
        candidate = [s substringWithRange:NSMakeRange(lt.location + 1, [s length] - lt.location - 2)];
        NSString *name = [s substringToIndex:lt.location];
        if ([name rangeOfString:@","].location != NSNotFound || [name rangeOfString:@";"].location != NSNotFound) {
            if (problem) *problem = @"Send to one recipient at a time.";
            return nil;
        }
    } else if ([s rangeOfString:@","].location != NSNotFound || [s rangeOfString:@";"].location != NSNotFound ||
               [s rangeOfString:@" "].location != NSNotFound) {
        if (problem) *problem = @"Send to one recipient at a time.";
        return nil;
    }
    candidate = trim(candidate);
    if (!validAddress(candidate)) { if (problem) *problem = @"That doesn’t look like an email address."; return nil; }
    return candidate;
}

static NSString *cleanText(NSString *text, BOOL multiline) {
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    NSString *norm = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSUInteger i = 0; i < [norm length]; i++) {
        unichar c = [norm characterAtIndex:i];
        if (c == '\n' || c == '\t') [out appendString:multiline ? [NSString stringWithCharacters:&c length:1] : @" "];
        else if (c < 32 || c == 127) continue;
        else [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return out;
}

NSString *LMailPrepareSend(NSString *to, NSString *subject, NSString *body,
                           NSString **address, NSString **cleanSubject, NSString **cleanBody) {
    NSString *problem = nil;
    NSString *a = LMailRecipient(to, &problem);
    if (!a) return problem;
    NSString *s = trim(cleanText(subject ?: @"", NO));
    if ([s length] > LMailFieldLimit) return @"The subject is too long.";
    NSString *b = cleanText(body ?: @"", YES);
    if (![trim(b) length]) return @"Write a message before sending.";
    if ([b length] > LMailBodyLimit) return @"The message is too long to send (limit 32,000 characters).";
    if (address) *address = a;
    if (cleanSubject) *cleanSubject = s;
    if (cleanBody) *cleanBody = b;
    return nil;
}

NSString *LMailSize(long long bytes) {
    if (bytes < 1000) return [NSString stringWithFormat:@"%lld B", bytes < 0 ? 0 : bytes];
    if (bytes < 1000000) return [NSString stringWithFormat:@"%.0f KB", bytes / 1000.0];
    if (bytes < 1000000000) return [NSString stringWithFormat:@"%.1f MB", bytes / 1000000.0];
    return [NSString stringWithFormat:@"%.1f GB", bytes / 1000000000.0];
}

static NSString *prefixed(NSString *subject, NSString *prefix) {
    NSString *s = trim(subject);
    if (![s length]) return prefix;
    NSString *lower = [s lowercaseString];
    if ([lower hasPrefix:[prefix lowercaseString]]) return s;
    return [prefix stringByAppendingString:s];
}

NSString *LMailReplySubject(NSString *subject) { return prefixed(subject, @"Re: "); }
NSString *LMailForwardSubject(NSString *subject) { return prefixed(subject, @"Fwd: "); }

NSString *LMailQuote(NSString *body, NSString *sender, NSString *date) {
    NSMutableString *out = [NSMutableString stringWithString:@"\n\n"];
    NSString *who = LMailDisplayName(sender);
    // Relative labels such as "Yesterday" don't read well after "On".
    BOOL absolute = [date rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound;
    if (absolute) [out appendFormat:@"On %@, %@ wrote:\n", date, [who length] ? who : @"they"];
    else [out appendFormat:@"%@ wrote:\n", [who length] ? who : @"They"];
    NSString *norm = [body stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    NSArray *lines = [norm componentsSeparatedByString:@"\n"];
    NSUInteger shown = 0;
    for (NSString *line in lines) {
        if (shown++ >= 200) { [out appendString:@"> […]\n"]; break; }
        [out appendString:[line length] ? [@"> " stringByAppendingString:line] : @">"];
        [out appendString:@"\n"];
    }
    return out;
}

NSString *LMailForwardBody(NSString *body, NSString *sender, NSString *subject, NSString *date) {
    NSMutableString *out = [NSMutableString stringWithString:@"\n\n---------- Forwarded message ----------\n"];
    [out appendFormat:@"From: %@\n", sender ?: @""];
    if ([date length]) [out appendFormat:@"Date: %@\n", date];
    [out appendFormat:@"Subject: %@\n\n%@\n", subject ?: @"", body ?: @""];
    return out;
}

NSString *LMailCollapse(NSString *text) {
    NSMutableString *out = [NSMutableString string];
    BOOL space = YES;
    NSUInteger limit = MIN([text length], 600);
    for (NSUInteger i = 0; i < limit; i++) {
        unichar c = [text characterAtIndex:i];
        if (c <= ' ' || c == 0x00a0) {
            if (!space) [out appendString:@" "];
            space = YES;
        } else {
            [out appendString:[NSString stringWithCharacters:&c length:1]];
            space = NO;
        }
    }
    return trim(out);
}

NSString *LMailSafeFilename(NSString *name) {
    NSString *base = LMailString(name);
    NSRange slash = [base rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]
                                          options:NSBackwardsSearch];
    if (slash.location != NSNotFound) base = [base substringFromIndex:slash.location + 1];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [base length]; i++) {
        unichar c = [base characterAtIndex:i];
        if (c < 32 || c == 127 || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') c = '_';
        [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    NSString *s = trim(out);
    while ([s hasPrefix:@"."]) s = [s substringFromIndex:1];
    if ([s length] > 120) {
        NSString *ext = [s pathExtension];
        if ([ext length] > 12) ext = @"";
        NSString *stem = [[s stringByDeletingPathExtension] substringToIndex:MIN(100, [[s stringByDeletingPathExtension] length])];
        s = [ext length] ? [stem stringByAppendingPathExtension:ext] : stem;
    }
    return [s length] ? s : @"attachment";
}

NSDictionary *LMailImportFile(NSString *path, NSUInteger remaining) {
    NSString *name = LMailSafeFilename(path);
    NSDictionary *failed = [NSDictionary dictionaryWithObject:name forKey:@"name"];
    if (![path isAbsolutePath]) return failed;
    int fd = open([path fileSystemRepresentation], O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if (fd < 0) return failed;
    struct stat info;
    BOOL valid = !fstat(fd,&info) && S_ISREG(info.st_mode) && info.st_size >= 0 &&
                 info.st_size <= MIN(remaining, 5U << 20);
    NSMutableData *data = [NSMutableData data];
    while (valid) {
        char chunk[32768];
        ssize_t n = read(fd,chunk,sizeof(chunk));
        if (n < 0 && errno == EINTR) continue;
        if (!n) break;
        if (n < 0 || [data length]+n > info.st_size) { valid = NO; break; }
        [data appendBytes:chunk length:n];
    }
    close(fd);
    if (!valid || [data length] != info.st_size) return failed;
    return [NSDictionary dictionaryWithObjectsAndKeys:name,@"name",
        [data base64EncodedStringWithOptions:0],@"data",[NSNumber numberWithUnsignedInteger:[data length]],@"size",nil];
}

static BOOL writeAndClose(int fd, NSData *data) {
    const unsigned char *bytes = [data bytes];
    NSUInteger left = [data length];
    while (left) {
        ssize_t n = write(fd,bytes,left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        bytes += n;
        left -= n;
    }
    BOOL ok = !left && fsync(fd) == 0;
    return close(fd) == 0 && ok;
}

NSString *LMailSaveAttachment(NSString *directory, NSString *name, NSData *data) {
    if (!data) return nil;
    NSString *safe = LMailSafeFilename(name), *stem = [safe stringByDeletingPathExtension], *ext = [safe pathExtension];
    for (int n = 1; n < 1000; n++) {
        NSString *file = safe;
        if (n > 1) {
            file = [NSString stringWithFormat:@"%@ (%d)", stem, n];
            if ([ext length]) file = [file stringByAppendingPathExtension:ext];
        }
        NSString *path = [directory stringByAppendingPathComponent:file];
        int fd = open([path fileSystemRepresentation],O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC,0600);
        if (fd < 0) {
            if (errno == EEXIST) continue;
            return nil;
        }
        if (writeAndClose(fd,data)) return path;
        unlink([path fileSystemRepresentation]);
        return nil;
    }
    return nil;
}

NSData *LMailDecodeBase64(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return nil;
    static signed char table[256];
    static BOOL ready;
    if (!ready) {
        memset(table, -1, sizeof table);
        const char *chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        for (int i = 0; i < 64; i++) table[(unsigned char)chars[i]] = (signed char)i;
        table[(unsigned char)'-'] = 62;
        table[(unsigned char)'_'] = 63;
        ready = YES;
    }
    const char *in = [text UTF8String];
    size_t len = in ? strlen(in) : 0;
    NSMutableData *out = [NSMutableData dataWithCapacity:len / 4 * 3 + 3];
    unsigned int acc = 0;
    int bits = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == '=' ) break;
        if (c == '\n' || c == '\r' || c == ' ' || c == '\t') continue;
        if (table[c] < 0) return nil;
        acc = (acc << 6) | (unsigned int)table[c];
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            unsigned char byte = (unsigned char)((acc >> bits) & 0xff);
            [out appendBytes:&byte length:1];
        }
    }
    return out;
}

NSString *LMailHome(void) {
    const char *home = getenv("HOME");
    if (home && home[0] == '/') return [NSString stringWithUTF8String:home];
    return NSHomeDirectory();
}

BOOL LMailStatusFailed(NSString *status) {
    NSString *s = [status lowercaseString];
    for (NSString *word in [NSArray arrayWithObjects:@"conflict", @"rejected", @"discarded", @"invalid",
                            @"failed", @"error", @"denied", @"offline", @"unknown", @"declined", nil]) {
        if ([s isEqual:word] || [s hasPrefix:[word stringByAppendingString:@" "]]) return YES;
    }
    return NO;
}

static int hexDigit(unsigned char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static NSString *percentDecodeUTF8(NSString *text) {
    if (![text length]) return @"";
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return @"";
    const unsigned char *bytes = (const unsigned char *)[utf8 bytes];
    NSUInteger len = [utf8 length];
    NSMutableData *out = [NSMutableData dataWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char b = bytes[i];
        if (b == '%' && i + 2 < len) {
            int hi = hexDigit(bytes[i + 1]), lo = hexDigit(bytes[i + 2]);
            if (hi >= 0 && lo >= 0) {
                unsigned char decoded = (unsigned char)((hi << 4) | lo);
                i += 2;
                if (decoded != 0) [out appendBytes:&decoded length:1];
                continue;
            }
        }
        if (b != 0) [out appendBytes:&b length:1];
    }
    NSString *res = [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] autorelease];
    if (!res) res = [[[NSString alloc] initWithData:out encoding:NSISOLatin1StringEncoding] autorelease];
    return res ?: @"";
}

static NSString *stripHeaderControls(NSString *text) {
    if (![text length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    for (NSUInteger i = 0; i < [text length]; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 32 || c == 127) continue;
        [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return out;
}

static NSString *cleanMailtoBody(NSString *text) {
    if (![text length]) return @"";
    return cleanText(text, YES);
}

static void appendMailtoRecipients(NSMutableArray *list, NSString *decoded) {
    if (![decoded length]) return;
    NSMutableString *cur = [NSMutableString string];
    BOOL inQuotes = NO, escaped = NO;
    for (NSUInteger i = 0; i < [decoded length]; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (escaped) {
            [cur appendString:[NSString stringWithCharacters:&c length:1]];
            escaped = NO;
            continue;
        }
        if (c == '\\' && inQuotes) {
            [cur appendString:@"\\"];
            escaped = YES;
            continue;
        }
        if (c == '"') {
            inQuotes = !inQuotes;
            [cur appendString:@"\""];
            continue;
        }
        if (c == ',' && !inQuotes) {
            NSString *item = trim(stripHeaderControls(cur));
            if ([item length]) [list addObject:item];
            [cur setString:@""];
            continue;
        }
        [cur appendString:[NSString stringWithCharacters:&c length:1]];
    }
    NSString *last = trim(stripHeaderControls(cur));
    if ([last length]) [list addObject:last];
}

NSDictionary *LMParsedMailtoURL(NSString *rawURL) {
    if (![rawURL isKindOfClass:[NSString class]]) return nil;
    NSString *s = trim(rawURL);
    if ([s length] < 7 || [[s substringToIndex:7] caseInsensitiveCompare:@"mailto:"] != NSOrderedSame) return nil;
    NSString *rest = [s substringFromIndex:7];
    NSRange q = [rest rangeOfString:@"?"];
    NSString *pathPart = (q.location == NSNotFound) ? rest : [rest substringToIndex:q.location];
    NSString *queryPart = (q.location == NSNotFound) ? @"" : [rest substringFromIndex:q.location + 1];

    NSMutableArray *toList = [NSMutableArray array];
    NSMutableArray *ccList = [NSMutableArray array];
    NSMutableArray *bccList = [NSMutableArray array];
    NSMutableArray *bodyParts = [NSMutableArray array];
    NSString *subject = @"";

    if ([pathPart length]) appendMailtoRecipients(toList, percentDecodeUTF8(pathPart));

    if ([queryPart length]) {
        for (NSString *pair in [queryPart componentsSeparatedByString:@"&"]) {
            if (![pair length]) continue;
            NSRange eq = [pair rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *key = [trim(stripHeaderControls(percentDecodeUTF8([pair substringToIndex:eq.location]))) lowercaseString];
            NSString *val = percentDecodeUTF8([pair substringFromIndex:eq.location + 1]);
            if ([key isEqualToString:@"to"]) {
                appendMailtoRecipients(toList, val);
            } else if ([key isEqualToString:@"cc"]) {
                appendMailtoRecipients(ccList, val);
            } else if ([key isEqualToString:@"bcc"]) {
                appendMailtoRecipients(bccList, val);
            } else if ([key isEqualToString:@"subject"]) {
                subject = trim(stripHeaderControls(val));
            } else if ([key isEqualToString:@"body"]) {
                [bodyParts addObject:cleanMailtoBody(val)];
            }
            // Strictly ignore attach, attachment, from, and all other headers.
        }
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [toList componentsJoinedByString:@", "], @"to",
        [ccList componentsJoinedByString:@", "], @"cc",
        [bccList componentsJoinedByString:@", "], @"bcc",
        subject ?: @"", @"subject",
        [bodyParts componentsJoinedByString:@"\n"], @"body",
        nil];
}

// ---- Draft store -----------------------------------------------------------

@implementation LMailDraftStore

+ (NSString *)defaultDirectory {
    const char *override = getenv("LUMEN_MAIL_DATA_DIR");
    NSString *base;
    if (override && override[0] == '/') base = [NSString stringWithUTF8String:override];
    else {
        const char *state = getenv("XDG_STATE_HOME");
        NSString *root = (state && state[0] == '/') ? [NSString stringWithUTF8String:state]
            : [LMailHome() stringByAppendingPathComponent:@".local/state"];
        base = [root stringByAppendingPathComponent:@"lumenstep/mail"];
    }
    return [base stringByAppendingPathComponent:@"drafts"];
}

+ (NSString *)newIdentifier {
    return [[[NSUUID UUID] UUIDString] lowercaseString];
}

static BOOL validIdentifier(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || ![s length] || [s length] > 64) return NO;
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef-"];
    return ![[s stringByTrimmingCharactersInSet:ok] length];
}

- (id)initWithDirectory:(NSString *)path {
    if (!(self = [super init])) return nil;
    directory = [path copy];
    return self;
}

- (void)dealloc { [directory release]; [super dealloc]; }
- (NSString *)directory { return directory; }

- (NSString *)pathFor:(NSString *)identifier {
    return [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"draft-%@.json", identifier]];
}

static NSInteger newestFirst(id a, id b, void *context) {
    return [[b objectForKey:@"updated"] compare:[a objectForKey:@"updated"]];
}

- (NSArray *)allDrafts {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *drafts = [NSMutableArray array];
    for (NSString *file in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![file hasPrefix:@"draft-"] || ![file hasSuffix:@".json"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:file];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        if ([[attrs objectForKey:NSFileSize] unsignedLongLongValue] > 8 * 1024 * 1024) continue;
        NSData *data = [NSData dataWithContentsOfFile:path];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![parsed isKindOfClass:[NSDictionary class]] || !validIdentifier([parsed objectForKey:@"id"])) continue;
        if (![[self pathFor:[parsed objectForKey:@"id"]] isEqual:path] ||
            ![[parsed objectForKey:@"updated"] isKindOfClass:[NSNumber class]]) continue;
        [drafts addObject:parsed];
    }
    [drafts sortUsingFunction:newestFirst context:NULL];
    return drafts;
}

- (BOOL)saveDraft:(NSDictionary *)draft {
    NSString *identifier = [draft objectForKey:@"id"];
    if (!validIdentifier(identifier)) return NO;
    NSArray *files = [draft objectForKey:@"files"];
    BOOL empty = ![files count];
    for (NSString *key in [NSArray arrayWithObjects:@"to", @"cc", @"bcc", @"subject", @"body", nil]) {
        if ([trim(LMailString([draft objectForKey:key])) length]) empty = NO;
    }
    if (empty) return [self removeDraftWithIdentifier:identifier];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *private = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
    if (![fm fileExistsAtPath:directory] &&
        ![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:private error:NULL]) return NO;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects:@"id", @"source", @"from", @"to", @"subject", @"body", @"delivery", @"reason", nil]) {
        NSString *v = LMailString([draft objectForKey:key]);
        [entry setObject:v forKey:key];
    }
    for (NSString *key in [NSArray arrayWithObjects:@"cc", @"bcc", nil]) {
        NSString *v = LMailString([draft objectForKey:key]);
        if ([v length]) [entry setObject:v forKey:key];
    }
    if ([files count]) [entry setObject:files forKey:@"files"];
    [entry setObject:[NSNumber numberWithLongLong:MAX(0,LMailNumber([draft objectForKey:@"caret"]))] forKey:@"caret"];
    [entry setObject:[NSNumber numberWithDouble:[[NSDate date] timeIntervalSince1970]] forKey:@"updated"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:entry options:0 error:NULL];
    if (!data || [data length] > 8 * 1024 * 1024) return NO;
    NSString *path = [self pathFor:identifier];
    NSString *temp = [path stringByAppendingFormat:@".%@",[LMailDraftStore newIdentifier]];
    int fd = open([temp fileSystemRepresentation], O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC,0600);
    if (fd < 0) return NO;
    if (!writeAndClose(fd,data) || rename([temp fileSystemRepresentation],[path fileSystemRepresentation])) {
        unlink([temp fileSystemRepresentation]);
        return NO;
    }
    return YES;
}

- (BOOL)removeDraftWithIdentifier:(NSString *)identifier {
    if (!validIdentifier(identifier)) return NO;
    return !unlink([[self pathFor:identifier] fileSystemRepresentation]) || errno == ENOENT;
}

@end
