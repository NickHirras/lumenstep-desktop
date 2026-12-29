// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMailCore.h"
#import <GNUstepBase/GSMime.h>
#import "../kit/LumenFormats.h"
#import "../kit/LumenNames.h"
#import "../kit/LumenNotesReference.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>

static const NSUInteger LMailBodyLimit = 32000;
static const NSUInteger LMailFieldLimit = 512;
static const NSUInteger LMailRecipientLimit = 20;
static const NSTimeInterval LMailDiscardedAge = 30*24*3600;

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
        BOOL quoted = [trim(name) length] > 1 && [trim(name) hasPrefix:@"\""] && [trim(name) hasSuffix:@"\""];
        if (!quoted && ([name rangeOfString:@","].location != NSNotFound || [name rangeOfString:@";"].location != NSNotFound)) {
            if (problem) *problem = @"Check the recipient address.";
            return nil;
        }
    } else if ([s rangeOfString:@","].location != NSNotFound || [s rangeOfString:@";"].location != NSNotFound ||
               [s rangeOfString:@" "].location != NSNotFound) {
        if (problem) *problem = @"Put a comma between recipients.";
        return nil;
    }
    candidate = trim(candidate);
    if (!validAddress(candidate)) { if (problem) *problem = @"That doesn’t look like an email address."; return nil; }
    return candidate;
}

NSArray *LMailRecipients(NSString *field, NSString **problem) {
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSUInteger start = 0, n = [field length];
    BOOL quoted = NO;
    // A name can hold a comma: "Reed, Maya" <maya@example.invalid>.
    for (NSUInteger i = 0; i <= n; i++) {
        unichar c = i < n ? [field characterAtIndex:i] : ',';
        if (i < n && c == '"') quoted = !quoted;
        if ((c != ',' && c != ';' && c != '\n') || (quoted && i < n)) continue;
        NSString *part = trim([field substringWithRange:NSMakeRange(start, i - start)]);
        start = i + 1;
        if (![part length]) continue;
        NSString *address = LMailRecipient(part, problem);
        if (!address && !problem) continue;
        if (!address) return nil;
        if ([seen containsObject:[address lowercaseString]]) continue;
        [seen addObject:[address lowercaseString]];
        [found addObject:address];
    }
    return found;
}

static NSString *cleanText(NSString *text, BOOL multiline) {
    NSMutableString *out = [NSMutableString stringWithCapacity:[text length]];
    NSString *norm = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSUInteger i = 0; i < [norm length]; i++) {
        unichar c = [norm characterAtIndex:i];
        BOOL space = c == '\n' || c == '\t';
        if (space && !multiline) c = ' ';
        else if (!space && (c < 32 || c == 127)) continue;
        [out appendFormat:@"%C", c];
    }
    return out;
}

NSString *LMailPrepareSend(NSString *to, NSString *cc, NSString *bcc, NSString *subject, NSString *body,
                           NSDictionary **message) {
    NSString *problem = nil;
    NSArray *people = LMailRecipients(to ?: @"", &problem);
    NSArray *copies = people ? LMailRecipients(cc ?: @"", &problem) : nil;
    NSArray *blind = copies ? LMailRecipients(bcc ?: @"", &problem) : nil;
    if (!blind) return problem;
    if (![people count]) return @"Add a recipient.";
    if ([people count] + [copies count] + [blind count] > LMailRecipientLimit)
        return @"Send to 20 people or fewer at a time.";
    NSString *s = trim(cleanText(subject ?: @"", NO));
    if ([s length] > LMailFieldLimit) return @"The subject is too long.";
    NSString *b = cleanText(body ?: @"", YES);
    if (![trim(b) length]) return @"Write a message before sending.";
    if ([b length] > LMailBodyLimit) return @"The message is too long to send (limit 32,000 characters).";
    if (message) *message = [NSDictionary dictionaryWithObjectsAndKeys:[people componentsJoinedByString:@", "], @"to",
        [copies componentsJoinedByString:@", "], @"cc", [blind componentsJoinedByString:@", "], @"bcc",
        s, @"subject", b, @"body", nil];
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
            [out appendFormat:@"%C", c];
            space = NO;
        }
    }
    return trim(out);
}

static NSString *clipped(NSString *text, NSUInteger limit) {
    NSString *line = LMailCollapse(text);
    return [line length] > limit
        ? [line substringToIndex:[line rangeOfComposedCharacterSequenceAtIndex:limit].location] : line;
}

NSDictionary *LMailNotesReference(NSDictionary *row, BOOL local) {
    if (LMailBool([row objectForKey:@"restricted"])) return nil;
    // A position in an mbox can be reused after deletion. Only bind a link
    // when the message has its own ID, and never fall back to subject search.
    NSString *key = LMailString([row objectForKey:local ? @"flagKey" : @"id"]);
    if (![key length] || [key length] > 8192 || (local && [key hasPrefix:@"idx:"]) ||
        [key rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) return nil;
    // IMAP identifiers are unique only within their source folder.
    NSString *folder = LMailString([row objectForKey:@"source"]);
    if (!local && (![folder length] || [folder length] > 8192 || [folder containsString:@"|"] ||
        [folder rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length)) return nil;
    NSString *identifier = local ? [@"mbox-id:" stringByAppendingString:key] :
        [NSString stringWithFormat:@"online-id:%@|%@", folder, key];
    NSString *escaped = LMNotesEscape(identifier, NO);
    if (![escaped length]) return nil;
    return LMNotesReference(LMailCollapse(LMailString([row objectForKey:@"title"])), @"Mail",
        [@"lumen-mail://message/" stringByAppendingString:escaped]);
}

NSDictionary *LMailDesktopFields(NSDictionary *row, NSString *mailboxPath) {
    if (!row || LMailBool([row objectForKey:@"restricted"])) return nil;
    NSString *correspondent = LMailString([row objectForKey:@"subtitle"]);
    NSString *address = LMailRecipient(LMailString([row objectForKey:@"address"]), NULL);
    if (!address) address = LMailRecipient(correspondent, NULL);
    // A conversation outlives the row number that a mailbox reload can change.
    NSString *thread = LMailString([row objectForKey:@"thread"]);
    if (![thread length]) thread = LMailString([row objectForKey:@"flagKey"]);
    if (![thread length] || [thread hasPrefix:@"idx:"]) thread = LMailString([row objectForKey:@"id"]);
    NSString *body = LMailString([row objectForKey:@"detail"]);
    if (![LMailCollapse(body) length]) body = LMailString([row objectForKey:@"preview"]);
    return [NSDictionary dictionaryWithObjectsAndKeys:
        clipped(LMailString([row objectForKey:@"title"]), 200), @"subject",
        clipped(LMailDisplayName(correspondent), 120), @"sender",
        address ?: @"", @"sender_email", thread, @"thread_id",
        mailboxPath ?: @"", @"mailbox_path", clipped(body, 280), @"snippet", nil];
}

static BOOL endsInPair(NSString *s) {
    return [s length] > 1 && ([s characterAtIndex:[s length] - 1] & 0xfc00) == 0xdc00;
}

NSString *LMailSafeFilename(NSString *name) {
    NSString *base = LMailString(name);
    NSRange slash = [base rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]
                                          options:NSBackwardsSearch];
    if (slash.location != NSNotFound) base = [base substringFromIndex:slash.location + 1];
    if ([base length] > 1000) {
        base = [base substringFromIndex:[base length] - 1000];
        if (([base characterAtIndex:0] & 0xfc00) == 0xdc00) base = [base substringFromIndex:1];
    }
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [base length]; i++) {
        unichar c = [base characterAtIndex:i];
        if (LMNameMarkHides(c)) continue;
        if (c < 32 || (c >= 127 && c < 160) || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') c = '_';
        [out appendFormat:@"%C", c];
    }
    NSString *s = trim(out);
    while ([s hasPrefix:@"."]) s = [s substringFromIndex:1];
    // A name may take 255 bytes on disk, and a number is added when it is taken.
    NSString *ext = [s pathExtension];
    if ([ext length] > 12) ext = @"";
    NSString *stem = [ext length] ? [s stringByDeletingPathExtension] : s;
    NSUInteger tail = [ext length] ? [ext lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1 : 0, whole = [stem length];
    while ([stem length] + tail > 120 || [stem lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + tail > 220)
        stem = [stem substringToIndex:[stem length] - (endsInPair(stem) ? 2 : 1)];
    if ([stem length] < whole) s = [ext length] ? [stem stringByAppendingPathExtension:ext] : stem;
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
        [out appendFormat:@"%C", c];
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
            [cur appendFormat:@"%C", c];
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
        [cur appendFormat:@"%C", c];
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

- (BOOL)saveDraft:(NSDictionary *)draft { return [self saveDraft:draft entry:NULL]; }

- (BOOL)saveDraft:(NSDictionary *)draft entry:(NSDictionary **)saved {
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
    for (NSString *key in [NSArray arrayWithObjects:@"cc", @"bcc", @"inReplyTo", nil]) {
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
    if (saved) *saved = entry;
    return YES;
}

- (NSString *)discardedPathFor:(NSString *)identifier {
    return [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"discarded-%@.json", identifier]];
}

- (BOOL)discardDraftWithIdentifier:(NSString *)identifier {
    if (!validIdentifier(identifier)) return NO;
    const char *from = [[self pathFor:identifier] fileSystemRepresentation];
    const char *to = [[self discardedPathFor:identifier] fileSystemRepresentation];
    // Its age counts from now, not from the last time it was written in.
    if (utimensat(AT_FDCWD, from, NULL, AT_SYMLINK_NOFOLLOW) && errno == ENOENT) return YES;
    return !rename(from, to);
}

- (BOOL)restoreDraftWithIdentifier:(NSString *)identifier {
    if (!validIdentifier(identifier)) return NO;
    const char *from = [[self discardedPathFor:identifier] fileSystemRepresentation];
    const char *to = [[self pathFor:identifier] fileSystemRepresentation];
    return !link(from, to) && !unlink(from);
}

- (NSArray *)discardedIdentifiers {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL]) {
        if (![file hasPrefix:@"discarded-"] || ![file hasSuffix:@".json"]) continue;
        NSString *identifier = [[file substringFromIndex:10] stringByDeletingPathExtension];
        const char *path = [[directory stringByAppendingPathComponent:file] fileSystemRepresentation];
        struct stat info;
        if (!validIdentifier(identifier) || lstat(path, &info) || !S_ISREG(info.st_mode)) continue;
        if (time(NULL) - info.st_mtime > LMailDiscardedAge) { unlink(path); continue; }
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:identifier, @"id",
            [NSNumber numberWithDouble:info.st_mtim.tv_sec + info.st_mtim.tv_nsec/1e9], @"updated", nil]];
    }
    [found sortUsingFunction:newestFirst context:NULL];
    return [found valueForKey:@"id"];
}

- (BOOL)removeDraftWithIdentifier:(NSString *)identifier {
    if (!validIdentifier(identifier)) return NO;
    return !unlink([[self pathFor:identifier] fileSystemRepresentation]) || errno == ENOENT;
}

@end

NSString *LMailDraftURL(NSString *url) {
    if (![url isKindOfClass:[NSString class]] || ![url hasPrefix:@"lumen-draft:"]) return nil;
    NSString *identifier = [url substringFromIndex:12];
    return validIdentifier(identifier) ? identifier : nil;
}

// ---- Local mbox store ------------------------------------------------------

static NSString *const LMMboxSourcePrefix = @"mbox:";
static NSString *const LMMboxFlagsFile = @".lumen-flags.plist";

static NSStringEncoding encodingForCharset(NSString *charset) {
    NSString *c = [[trim(charset ?: @"") stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"\"'"]] lowercaseString];
    if (![c length] || [c isEqual:@"utf-8"] || [c isEqual:@"utf8"]) return NSUTF8StringEncoding;
    if ([c isEqual:@"us-ascii"] || [c isEqual:@"ascii"]) return NSASCIIStringEncoding;
    if ([c isEqual:@"iso-8859-1"] || [c isEqual:@"latin1"] || [c isEqual:@"iso_8859-1"]) return NSISOLatin1StringEncoding;
    if ([c isEqual:@"windows-1252"] || [c isEqual:@"cp1252"]) return NSWindowsCP1252StringEncoding;
    NSStringEncoding named = [GSMimeDocument encodingFromCharset:c];
    return named ? named : NSUTF8StringEncoding;
}

static NSString *stringFromDataCharset(NSData *data, NSString *charset) {
    if (!data || ![data length]) return @"";
    NSStringEncoding enc = encodingForCharset(charset);
    NSString *s = [[[NSString alloc] initWithData:data encoding:enc] autorelease];
    if (!s && enc != NSUTF8StringEncoding) {
        s = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    }
    if (!s) {
        s = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    }
    return s ?: @"";
}

static NSData *decodeQuotedPrintable(const unsigned char *bytes, NSUInteger len, BOOL underscoreIsSpace) {
    NSMutableData *out = [NSMutableData dataWithCapacity:len];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char c = bytes[i];
        if (underscoreIsSpace && c == '_') {
            unsigned char sp = ' ';
            [out appendBytes:&sp length:1];
            continue;
        }
        if (c == '=') {
            if (i + 1 < len && bytes[i + 1] == '\n') { i += 1; continue; }
            if (i + 2 < len && bytes[i + 1] == '\r' && bytes[i + 2] == '\n') { i += 2; continue; }
            if (i + 2 < len) {
                int hi = hexDigit(bytes[i + 1]), lo = hexDigit(bytes[i + 2]);
                if (hi >= 0 && lo >= 0) {
                    unsigned char decoded = (unsigned char)((hi << 4) | lo);
                    [out appendBytes:&decoded length:1];
                    i += 2;
                    continue;
                }
            }
        }
        [out appendBytes:&c length:1];
    }
    return out;
}

static NSString *decodeRFC2047(NSString *input) {
    if (![input length] || [input rangeOfString:@"=?"].location == NSNotFound) return input ?: @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[input length]];
    NSUInteger pos = 0, len = [input length];
    BOOL prevEncoded = NO;
    while (pos < len) {
        NSRange start = [input rangeOfString:@"=?" options:0 range:NSMakeRange(pos, len - pos)];
        if (start.location == NSNotFound) {
            [out appendString:[input substringFromIndex:pos]];
            break;
        }
        NSString *gap = [input substringWithRange:NSMakeRange(pos, start.location - pos)];
        BOOL onlySpace = ![[gap stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length];
        NSRange q1 = [input rangeOfString:@"?" options:0 range:NSMakeRange(NSMaxRange(start), len - NSMaxRange(start))];
        NSRange q2 = (q1.location != NSNotFound) ? [input rangeOfString:@"?" options:0 range:NSMakeRange(NSMaxRange(q1), len - NSMaxRange(q1))] : NSMakeRange(NSNotFound, 0);
        NSRange end = (q2.location != NSNotFound) ? [input rangeOfString:@"?=" options:0 range:NSMakeRange(NSMaxRange(q2), len - NSMaxRange(q2))] : NSMakeRange(NSNotFound, 0);
        if (q1.location == NSNotFound || q2.location == NSNotFound || end.location == NSNotFound) {
            [out appendString:[input substringFromIndex:pos]];
            break;
        }
        NSString *charset = [input substringWithRange:NSMakeRange(NSMaxRange(start), q1.location - NSMaxRange(start))];
        NSString *enc = [[input substringWithRange:NSMakeRange(NSMaxRange(q1), q2.location - NSMaxRange(q1))] uppercaseString];
        NSString *payload = [input substringWithRange:NSMakeRange(NSMaxRange(q2), end.location - NSMaxRange(q2))];
        NSData *decodedData = nil;
        if ([enc isEqual:@"B"]) {
            decodedData = LMailDecodeBase64(payload);
        } else if ([enc isEqual:@"Q"]) {
            NSData *raw = [payload dataUsingEncoding:NSISOLatin1StringEncoding];
            if (raw) decodedData = decodeQuotedPrintable((const unsigned char *)[raw bytes], [raw length], YES);
        }
        if (decodedData) {
            if (!(prevEncoded && onlySpace)) [out appendString:gap];
            [out appendString:stringFromDataCharset(decodedData, charset)];
            prevEncoded = YES;
        } else {
            [out appendString:[input substringWithRange:NSMakeRange(pos, NSMaxRange(end) - pos)]];
            prevEncoded = NO;
        }
        pos = NSMaxRange(end);
    }
    return out;
}

static NSString *headerParameter(NSString *headerValue, NSString *paramName) {
    if (![headerValue length] || ![paramName length]) return nil;
    NSString *target = [paramName lowercaseString];
    // A quoted value can hold the separator: filename="Budget; final.pdf".
    NSMutableArray *parts = [NSMutableArray array];
    NSUInteger from = 0, n = [headerValue length];
    BOOL quoted = NO;
    for (NSUInteger i = 0; i <= n; i++) {
        unichar c = i < n ? [headerValue characterAtIndex:i] : ';';
        if (c == '"') quoted = !quoted;
        if (i < n && (c != ';' || quoted)) continue;
        [parts addObject:[headerValue substringWithRange:NSMakeRange(from, i - from)]];
        from = i + 1;
    }
    for (NSUInteger i = 1; i < [parts count]; i++) {
        NSString *part = trim([parts objectAtIndex:i]);
        NSRange eq = [part rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *key = [trim([part substringToIndex:eq.location]) lowercaseString];
        if (![key isEqualToString:target]) continue;
        NSString *val = trim([part substringFromIndex:eq.location + 1]);
        if ([val length] >= 2 && (([val hasPrefix:@"\""] && [val hasSuffix:@"\""]) ||
                                   ([val hasPrefix:@"'"] && [val hasSuffix:@"'"]))) {
            val = [val substringWithRange:NSMakeRange(1, [val length] - 2)];
        }
        return val;
    }
    return nil;
}

static NSString *headerMediaType(NSString *headerValue) {
    if (![headerValue length]) return @"text/plain";
    NSRange semi = [headerValue rangeOfString:@";"];
    NSString *base = semi.location == NSNotFound ? headerValue : [headerValue substringToIndex:semi.location];
    base = [trim(base) lowercaseString];
    return [base length] ? base : @"text/plain";
}

static NSDate *parseMailDate(NSString *rawDate, NSString *envelopeLine) {
    static NSArray *formatters = nil;
    if (!formatters) {
        NSLocale *posix = [[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease];
        NSArray *patterns = [NSArray arrayWithObjects:
            @"EEE, d MMM yyyy HH:mm:ss Z",
            @"d MMM yyyy HH:mm:ss Z",
            @"EEE, d MMM yyyy HH:mm Z",
            @"d MMM yyyy HH:mm Z",
            @"EEE, d MMM yyyy HH:mm:ss zzz",
            @"d MMM yyyy HH:mm:ss zzz",
            @"EEE MMM d HH:mm:ss yyyy",
            @"EEE MMM d HH:mm:ss yyyy Z",
            nil];
        NSMutableArray *list = [[NSMutableArray alloc] initWithCapacity:[patterns count]];
        for (NSString *pat in patterns) {
            NSDateFormatter *df = [[[NSDateFormatter alloc] init] autorelease];
            [df setLocale:posix];
            [df setTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
            [df setDateFormat:pat];
            [list addObject:df];
        }
        formatters = list;
    }
    NSString *clean = trim(rawDate ?: @"");
    NSRange paren = [clean rangeOfString:@"("];
    if (paren.location != NSNotFound) clean = trim([clean substringToIndex:paren.location]);
    if ([clean length]) {
        for (NSDateFormatter *df in formatters) {
            NSDate *d = [df dateFromString:clean];
            if (d) return d;
        }
    }
    if ([envelopeLine hasPrefix:@"From "]) {
        NSString *rest = trim([envelopeLine substringFromIndex:5]);
        NSRange sp = [rest rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]];
        if (sp.location != NSNotFound) {
            NSString *datePart = trim([rest substringFromIndex:sp.location + 1]);
            for (NSDateFormatter *df in formatters) {
                NSDate *d = [df dateFromString:datePart];
                if (d) return d;
            }
        }
    }
    return nil;
}

static NSString *formatShortDate(NSDate *date) {
    if (!date) return @"";
    return LMFormatDate(date, nil, 0);
}

static NSString *extractEmailAddress(NSString *raw) {
    NSString *s = trim(raw ?: @"");
    NSRange lt = [s rangeOfString:@"<" options:NSBackwardsSearch];
    NSRange gt = [s rangeOfString:@">" options:NSBackwardsSearch];
    if (lt.location != NSNotFound && gt.location != NSNotFound && gt.location > lt.location) {
        return trim([s substringWithRange:NSMakeRange(lt.location + 1, gt.location - lt.location - 1)]);
    }
    NSRange sp = [s rangeOfCharacterFromSet:[NSCharacterSet whitespaceCharacterSet]];
    return sp.location == NSNotFound ? s : [s substringToIndex:sp.location];
}

static NSString *stripHTMLToPlainText(NSString *html) {
    if (![html length]) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:[html length]];
    BOOL inTag = NO, skipBody = NO;
    NSUInteger len = [html length];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [html characterAtIndex:i];
        if (c == '<') {
            inTag = YES;
            NSString *tail = [[html substringWithRange:NSMakeRange(i, MIN((NSUInteger)10, len - i))] lowercaseString];
            if ([tail hasPrefix:@"<style"] || [tail hasPrefix:@"<script"]) skipBody = YES;
            else if ([tail hasPrefix:@"</style"] || [tail hasPrefix:@"</script"]) skipBody = NO;
            else if ([tail hasPrefix:@"<br"] || [tail hasPrefix:@"<p"] || [tail hasPrefix:@"</p"] ||
                     [tail hasPrefix:@"<div"] || [tail hasPrefix:@"</div"] || [tail hasPrefix:@"<tr"]) {
                [out appendString:@"\n"];
            }
            continue;
        }
        if (c == '>') { inTag = NO; continue; }
        if (!inTag && !skipBody) [out appendFormat:@"%C", c];
    }
    NSString *s = [[[[[out stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "]
        stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"]
        stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"]
        stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"]
        stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    return [s stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
}

static BOOL isMboxFromLine(const unsigned char *line, NSUInteger len, BOOL firstLine) {
    if (len < 5 || memcmp(line, "From ", 5) != 0) return NO;
    if (firstLine) return YES;
    BOOL sawSpaceAfterAddr = NO, sawColon = NO;
    NSUInteger i = 5;
    while (i < len && (line[i] == ' ' || line[i] == '\t')) i++;
    if (i >= len) return NO;
    while (i < len && line[i] != ' ' && line[i] != '\t') i++;
    while (i < len && (line[i] == ' ' || line[i] == '\t')) { sawSpaceAfterAddr = YES; i++; }
    if (!sawSpaceAfterAddr || i >= len) return NO;
    for (; i < len; i++) {
        if (line[i] == ':') { sawColon = YES; break; }
    }
    return sawColon;
}

static NSDictionary *parseHeadersBlock(const unsigned char *bytes, NSUInteger len) {
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    NSMutableArray *lines = [NSMutableArray array];
    NSUInteger pos = 0;
    while (pos < len) {
        const unsigned char *nl = memchr(bytes + pos, '\n', len - pos);
        NSUInteger lineEnd = nl ? (NSUInteger)(nl - bytes) : len;
        NSUInteger cleanEnd = lineEnd;
        if (cleanEnd > pos && bytes[cleanEnd - 1] == '\r') cleanEnd--;
        NSData *ld = [NSData dataWithBytes:bytes + pos length:cleanEnd - pos];
        NSString *line = stringFromDataCharset(ld, @"utf-8");
        if (([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) && [lines count]) {
            NSString *prev = [lines lastObject];
            [lines replaceObjectAtIndex:[lines count] - 1
                             withObject:[NSString stringWithFormat:@"%@ %@", prev, trim(line)]];
        } else if ([line length]) {
            [lines addObject:line];
        }
        pos = nl ? lineEnd + 1 : len;
    }
    for (NSString *line in lines) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) continue;
        NSString *key = [trim([line substringToIndex:colon.location]) lowercaseString];
        NSString *val = trim([line substringFromIndex:colon.location + 1]);
        if (![headers objectForKey:key]) [headers setObject:val forKey:key];
    }
    return headers;
}

static void splitHeaderAndBody(const unsigned char *bytes, NSUInteger len,
                                 NSUInteger *outHeaderEnd, NSUInteger *outBodyStart) {
    NSUInteger pos = 0;
    while (pos < len) {
        const unsigned char *nl = memchr(bytes + pos, '\n', len - pos);
        NSUInteger lineEnd = nl ? (NSUInteger)(nl - bytes) : len;
        NSUInteger cleanEnd = lineEnd;
        if (cleanEnd > pos && bytes[cleanEnd - 1] == '\r') cleanEnd--;
        if (cleanEnd == pos) {
            *outHeaderEnd = pos;
            *outBodyStart = nl ? lineEnd + 1 : len;
            return;
        }
        pos = nl ? lineEnd + 1 : len;
    }
    *outHeaderEnd = len;
    *outBodyStart = len;
}

// Parts nobody can tell apart are shown as they came, never as an empty message.
static void showUndivided(const unsigned char *bytes, NSUInteger len, NSMutableString *plainOut) {
    if (![plainOut length])
        [plainOut setString:stringFromDataCharset([NSData dataWithBytes:bytes length:len], @"utf-8")];
}

static void collectMimeParts(const unsigned char *bytes, NSUInteger len,
                             NSDictionary *headers,
                             NSMutableString *plainOut, NSMutableString *htmlOut,
                             NSMutableDictionary *inlineOut, NSMutableArray *attachmentsOut,
                             NSMutableDictionary *attDataOut, int depth) {
    if (depth > 8) return;
    NSString *ctHeader = [headers objectForKey:@"content-type"] ?: @"text/plain; charset=utf-8";
    NSString *media = headerMediaType(ctHeader);
    NSString *cte = [[trim([headers objectForKey:@"content-transfer-encoding"] ?: @"") lowercaseString] copy];
    [cte autorelease];

    if ([media hasPrefix:@"multipart/"]) {
        NSString *boundary = headerParameter(ctHeader, @"boundary");
        if (![boundary length]) { showUndivided(bytes, len, plainOut); return; }
        NSData *markerData = [[@"--" stringByAppendingString:boundary] dataUsingEncoding:NSISOLatin1StringEncoding];
        const unsigned char *marker = (const unsigned char *)[markerData bytes];
        NSUInteger mLen = [markerData length];
        if (!mLen || len < mLen) { showUndivided(bytes, len, plainOut); return; }

        NSMutableArray *offsets = [NSMutableArray array];
        NSUInteger pos = 0;
        while (pos + mLen <= len) {
            const unsigned char *hit = memmem(bytes + pos, len - pos, marker, mLen);
            if (!hit) break;
            NSUInteger idx = (NSUInteger)(hit - bytes);
            BOOL atLineStart = (idx == 0) || (bytes[idx - 1] == '\n');
            if (atLineStart) {
                [offsets addObject:[NSNumber numberWithUnsignedInteger:idx]];
            }
            pos = idx + mLen;
        }
        if (![offsets count]) { showUndivided(bytes, len, plainOut); return; }
        // A message cut short has no closing line. Its last part runs to the end.
        [offsets addObject:[NSNumber numberWithUnsignedInteger:len]];
        for (NSUInteger i = 0; i + 1 < [offsets count]; i++) {
            NSUInteger bStart = [[offsets objectAtIndex:i] unsignedIntegerValue];
            NSUInteger after = bStart + mLen;
            if (after + 1 < len && bytes[after] == '-' && bytes[after + 1] == '-') break;
            while (after < len && bytes[after] != '\n') after++;
            if (after < len && bytes[after] == '\n') after++;
            NSUInteger nextStart = [[offsets objectAtIndex:i + 1] unsignedIntegerValue];
            if (nextStart > after && nextStart < len && bytes[nextStart - 1] == '\n') nextStart--;
            if (nextStart > after && bytes[nextStart - 1] == '\r') nextStart--;
            if (nextStart <= after) continue;
            NSUInteger hEnd = 0, bOff = 0;
            splitHeaderAndBody(bytes + after, nextStart - after, &hEnd, &bOff);
            NSDictionary *subHeaders = parseHeadersBlock(bytes + after, hEnd);
            collectMimeParts(bytes + after + bOff, (nextStart - after) - bOff, subHeaders,
                             plainOut, htmlOut, inlineOut, attachmentsOut, attDataOut, depth + 1);
        }
        return;
    }

    NSData *rawData = [NSData dataWithBytes:bytes length:len];
    NSData *decoded = rawData;
    if ([cte isEqual:@"quoted-printable"]) {
        decoded = decodeQuotedPrintable(bytes, len, NO);
    } else if ([cte isEqual:@"base64"]) {
        NSString *b64 = stringFromDataCharset(rawData, @"us-ascii");
        decoded = LMailDecodeBase64(b64) ?: [NSData data];
    }

    NSString *disp = [[headers objectForKey:@"content-disposition"] lowercaseString] ?: @"";
    NSString *filename = decodeRFC2047(headerParameter([headers objectForKey:@"content-disposition"], @"filename")
        ?: headerParameter(ctHeader, @"name") ?: @"");
    NSString *cid = trim([headers objectForKey:@"content-id"] ?: @"");
    if ([cid hasPrefix:@"<"] && [cid hasSuffix:@">"] && [cid length] >= 2) {
        cid = [cid substringWithRange:NSMakeRange(1, [cid length] - 2)];
    }

    BOOL isAttachment = [disp hasPrefix:@"attachment"] ||
        ([filename length] > 0 && ![media isEqual:@"text/plain"] && ![media isEqual:@"text/html"]);
    if ([cid length] && [media hasPrefix:@"image/"] && ![disp hasPrefix:@"attachment"]) {
        [inlineOut setObject:[decoded base64EncodedStringWithOptions:0] forKey:cid];
        return;
    }
    if (isAttachment || (![media isEqual:@"text/plain"] && ![media isEqual:@"text/html"])) {
        NSString *partId = [NSString stringWithFormat:@"p%lu", (unsigned long)[attachmentsOut count]];
        NSString *safeName = LMailSafeFilename([filename length] ? filename : @"attachment");
        [attachmentsOut addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            partId, @"id", safeName, @"name",
            [NSNumber numberWithUnsignedInteger:[decoded length]], @"size", nil]];
        [attDataOut setObject:decoded forKey:partId];
        return;
    }

    NSString *charset = headerParameter(ctHeader, @"charset") ?: @"utf-8";
    NSString *text = stringFromDataCharset(decoded, charset);
    if ([media isEqual:@"text/html"]) {
        if (![htmlOut length]) [htmlOut setString:text];
    } else {
        if (![plainOut length]) [plainOut setString:text];
    }
}

@implementation LMailMboxStore

+ (NSArray *)standardFolderNames {
    return [NSArray arrayWithObjects:@"Inbox", @"Drafts", @"Sent", @"Trash", @"Archive", @"Projects", @"Receipts", nil];
}

+ (BOOL)prepareDirectory:(NSString *)dir seedDirectory:(NSString *)seedDir {
    if (![dir length]) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        if ([seedDir length] && [fm fileExistsAtPath:seedDir]) {
            if (![fm copyItemAtPath:seedDir toPath:dir error:NULL]) {
                if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
                for (NSString *entry in [fm contentsOfDirectoryAtPath:seedDir error:NULL]) {
                    if ([entry hasPrefix:@"."]) continue;
                    [fm copyItemAtPath:[seedDir stringByAppendingPathComponent:entry]
                                toPath:[dir stringByAppendingPathComponent:entry] error:NULL];
                }
            }
        } else if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) {
            return NO;
        }
    }
    for (NSString *name in [self standardFolderNames]) {
        NSString *path = [dir stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:path]) {
            [[NSData data] writeToFile:path options:0 error:NULL];
        }
    }
    return YES;
}

- (id)initWithDirectory:(NSString *)path accountName:(NSString *)account {
    if (!(self = [super init])) return nil;
    directory = [path copy];
    accountName = [account length] ? [account copy] : [@"Local" copy];
    flagsByFolder = [[NSMutableDictionary alloc] init];
    folderCache = [[NSMutableDictionary alloc] init];
    partRanges = [[NSMutableDictionary alloc] init];
    [self reload];
    return self;
}

- (void)dealloc {
    [directory release];
    [accountName release];
    [flagsByFolder release];
    [folderCache release];
    [partRanges release];
    [super dealloc];
}

- (NSString *)directory { return directory; }
- (NSString *)accountName { return accountName; }

- (NSString *)flagsPath {
    return [directory stringByAppendingPathComponent:LMMboxFlagsFile];
}

- (void)loadFlags {
    [flagsByFolder removeAllObjects];
    NSData *data = [NSData dataWithContentsOfFile:[self flagsPath]];
    if (!data) return;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers
                                                          format:NULL error:NULL];
    if ([plist isKindOfClass:[NSDictionary class]]) {
        [flagsByFolder setDictionary:plist];
    }
}

- (void)saveFlags {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:flagsByFolder
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0 error:NULL];
    if (data) [data writeToFile:[self flagsPath] atomically:YES];
}

- (void)reload {
    [folderCache removeAllObjects];
    [partRanges removeAllObjects];
    [self loadFlags];
}

- (NSString *)kindForFolder:(NSString *)name {
    NSString *lower = [name lowercaseString];
    if ([lower isEqual:@"inbox"]) return @"inbox";
    if ([lower isEqual:@"drafts"]) return @"drafts";
    if ([lower isEqual:@"sent"]) return @"sent";
    if ([lower isEqual:@"trash"]) return @"trash";
    if ([lower isEqual:@"archive"]) return @"archive";
    return @"folder";
}

- (NSArray *)folderNames {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *names = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *std in [[self class] standardFolderNames]) {
        NSString *p = [directory stringByAppendingPathComponent:std];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:p isDirectory:&isDir] && !isDir) {
            [names addObject:std];
            [seen addObject:std];
        }
    }
    NSMutableArray *extra = [NSMutableArray array];
    for (NSString *entry in [fm contentsOfDirectoryAtPath:directory error:NULL]) {
        if ([entry hasPrefix:@"."] || [seen containsObject:entry]) continue;
        if ([entry hasSuffix:@".msf"] || [entry hasSuffix:@".lock"]) continue;
        NSString *p = [directory stringByAppendingPathComponent:entry];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:p isDirectory:&isDir] && !isDir) [extra addObject:entry];
    }
    [extra sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [names addObjectsFromArray:extra];
    if (![names count]) [names addObjectsFromArray:[[self class] standardFolderNames]];
    return names;
}

static NSInteger mboxNewestFirst(id a, id b, void *context) {
    (void)context;
    double ta = [[a objectForKey:@"timestamp"] doubleValue];
    double tb = [[b objectForKey:@"timestamp"] doubleValue];
    if (ta > tb) return NSOrderedAscending;
    if (ta < tb) return NSOrderedDescending;
    NSUInteger ia = [[a objectForKey:@"fileIndex"] unsignedIntegerValue];
    NSUInteger ib = [[b objectForKey:@"fileIndex"] unsignedIntegerValue];
    if (ia > ib) return NSOrderedAscending;
    if (ia < ib) return NSOrderedDescending;
    return NSOrderedSame;
}

- (NSArray *)parseFolderNamed:(NSString *)folderName {
    NSArray *cached = [folderCache objectForKey:folderName];
    if (cached) return cached;

    NSString *path = [directory stringByAppendingPathComponent:folderName];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || ![data length]) {
        NSArray *empty = [NSArray array];
        [folderCache setObject:empty forKey:folderName];
        return empty;
    }

    const unsigned char *bytes = (const unsigned char *)[data bytes];
    NSUInteger len = [data length];
    NSMutableArray *sepOffsets = [NSMutableArray array];

    NSUInteger pos = 0;
    BOOL sawAny = NO;
    while (pos < len) {
        const unsigned char *nl = memchr(bytes + pos, '\n', len - pos);
        NSUInteger lineEnd = nl ? (NSUInteger)(nl - bytes) : len;
        NSUInteger cleanEnd = lineEnd;
        if (cleanEnd > pos && bytes[cleanEnd - 1] == '\r') cleanEnd--;
        if (isMboxFromLine(bytes + pos, cleanEnd - pos, !sawAny)) {
            sawAny = YES;
            [sepOffsets addObject:[NSNumber numberWithUnsignedInteger:pos]];
        } else if (!sawAny && cleanEnd > pos) {
            sawAny = YES;
            [sepOffsets addObject:[NSNumber numberWithUnsignedInteger:0]];
        }
        pos = nl ? lineEnd + 1 : len;
    }

    NSMutableArray *parsed = [NSMutableArray array];
    NSString *kind = [self kindForFolder:folderName];
    BOOL sentLike = [kind isEqual:@"sent"] || [kind isEqual:@"drafts"];
    NSDictionary *folderFlags = [flagsByFolder objectForKey:folderName];
    NSString *sourceId = [LMMboxSourcePrefix stringByAppendingString:folderName];

    NSAutoreleasePool *pool = nil;
    for (NSUInteger idx = 0; idx < [sepOffsets count]; idx++) {
        [pool drain];
        pool = [NSAutoreleasePool new];
        NSUInteger sepStart = [[sepOffsets objectAtIndex:idx] unsignedIntegerValue];
        NSUInteger msgEnd = (idx + 1 < [sepOffsets count])
            ? [[sepOffsets objectAtIndex:idx + 1] unsignedIntegerValue] : len;
        if (msgEnd > sepStart && bytes[msgEnd - 1] == '\n') msgEnd--;

        const unsigned char *firstNl = memchr(bytes + sepStart, '\n', msgEnd - sepStart);
        NSUInteger sepLineEnd = firstNl ? (NSUInteger)(firstNl - bytes) : msgEnd;
        NSUInteger sepClean = sepLineEnd;
        if (sepClean > sepStart && bytes[sepClean - 1] == '\r') sepClean--;
        NSString *envLine = stringFromDataCharset(
            [NSData dataWithBytes:bytes + sepStart length:sepClean - sepStart], @"utf-8");

        NSUInteger msgStart = [envLine hasPrefix:@"From "] ? (firstNl ? sepLineEnd + 1 : msgEnd) : sepStart;
        if (msgStart >= msgEnd) continue;

        NSUInteger hEnd = 0, bOff = 0;
        splitHeaderAndBody(bytes + msgStart, msgEnd - msgStart, &hEnd, &bOff);
        NSDictionary *headers = parseHeadersBlock(bytes + msgStart, hEnd);

        NSString *from = decodeRFC2047([headers objectForKey:@"from"] ?: @"");
        NSString *to = decodeRFC2047([headers objectForKey:@"to"] ?: @"");
        NSString *subject = decodeRFC2047([headers objectForKey:@"subject"] ?: @"");
        NSString *messageId = trim([headers objectForKey:@"message-id"] ?: @"");
        NSDate *date = parseMailDate([headers objectForKey:@"date"], envLine);

        NSMutableString *plain = [NSMutableString string];
        NSMutableString *html = [NSMutableString string];
        NSMutableDictionary *inlines = [NSMutableDictionary dictionary];
        NSMutableArray *attachments = [NSMutableArray array];
        NSMutableDictionary *attBytes = [NSMutableDictionary dictionary];
        collectMimeParts(bytes + msgStart + bOff, (msgEnd - msgStart) - bOff, headers,
                         plain, html, inlines, attachments, attBytes, 0);
        if (![plain length] && [html length]) {
            [plain setString:stripHTMLToPlainText(html)];
        }

        NSString *statusHdr = [[headers objectForKey:@"status"] uppercaseString] ?: @"";
        NSString *xStatusHdr = [[headers objectForKey:@"x-status"] uppercaseString] ?: @"";
        BOOL seen = ([statusHdr rangeOfString:@"R"].location != NSNotFound ||
                     [statusHdr rangeOfString:@"O"].location != NSNotFound);
        BOOL flagged = ([statusHdr rangeOfString:@"F"].location != NSNotFound ||
                        [xStatusHdr rangeOfString:@"F"].location != NSNotFound);
        BOOL unread = !seen;
        BOOL star = flagged;

        NSString *flagKey = [messageId length] ? messageId : [NSString stringWithFormat:@"idx:%lu", (unsigned long)idx];
        NSDictionary *override = [folderFlags objectForKey:flagKey];
        if ([override isKindOfClass:[NSDictionary class]]) {
            if ([override objectForKey:@"unread"]) unread = LMailBool([override objectForKey:@"unread"]);
            if ([override objectForKey:@"star"]) star = LMailBool([override objectForKey:@"star"]);
        }

        NSString *rid = [NSString stringWithFormat:@"mbox:%@:%lu", folderName, (unsigned long)idx];
        // Files and pictures stay in the mailbox until somebody opens one.
        if ([attBytes count] || [inlines count])
            [partRanges setObject:[NSValue valueWithRange:NSMakeRange(msgStart, msgEnd - msgStart)] forKey:rid];

        NSString *who = sentLike && [to length] ? to : from;
        NSString *addr = extractEmailAddress(who);
        NSMutableDictionary *row = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            rid, @"id",
            flagKey, @"flagKey",
            sourceId, @"source",
            to, @"to",
            decodeRFC2047([headers objectForKey:@"cc"] ?: @""), @"cc",
            decodeRFC2047([headers objectForKey:@"reply-to"] ?: @""), @"replyTo",
            [subject length] ? subject : @"(No subject)", @"title",
            [who length] ? who : @"Unknown", @"subtitle",
            addr ?: @"", @"address",
            formatShortDate(date), @"date",
            [NSNumber numberWithDouble:date ? [date timeIntervalSince1970] : 0.0], @"timestamp",
            [NSNumber numberWithUnsignedInteger:idx], @"fileIndex",
            LMailCollapse(plain), @"preview",
            [[plain copy] autorelease], @"detail",
            [NSNumber numberWithBool:unread], @"unread",
            [NSNumber numberWithBool:star], @"star",
            [NSNumber numberWithBool:NO], @"restricted",
            [NSNumber numberWithBool:[html length] > 0], @"hasHTML",
            nil];
        if ([html length]) [row setObject:[[html copy] autorelease] forKey:@"markup"];
        if ([attachments count]) [row setObject:attachments forKey:@"attachments"];
        [parsed addObject:row];
    }
    [pool drain];

    [parsed sortUsingFunction:mboxNewestFirst context:NULL];

    [folderCache setObject:parsed forKey:folderName];
    return parsed;
}

- (NSArray *)sources {
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *name in [self folderNames]) {
        [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [LMMboxSourcePrefix stringByAppendingString:name], @"source",
            name, @"name",
            accountName, @"account",
            [self kindForFolder:name], @"kind",
            [NSNumber numberWithBool:NO], @"readonly",
            nil]];
    }
    return list;
}

- (NSString *)folderNameFromSource:(NSString *)sourceId {
    if ([sourceId hasPrefix:LMMboxSourcePrefix]) return [sourceId substringFromIndex:[LMMboxSourcePrefix length]];
    return sourceId;
}

- (NSDictionary *)listFolder:(NSString *)folderName query:(NSString *)q
                      offset:(NSUInteger)offset limit:(NSUInteger)limit {
    NSArray *all = [self parseFolderNamed:folderName ?: @"Inbox"];
    NSString *trimmedQuery = trim(q ?: @"");
    NSMutableArray *filtered = [NSMutableArray array];
    for (NSMutableDictionary *row in all) {
        if ([trimmedQuery length] && !LMailRowMatchesQuery(row, trimmedQuery)) continue;
        [filtered addObject:row];
    }
    NSUInteger total = [filtered count];
    NSUInteger start = MIN(offset, total);
    NSUInteger count = limit > 0 ? MIN(limit, total - start) : (total - start);
    NSArray *slice = [filtered subarrayWithRange:NSMakeRange(start, count)];
    return [NSDictionary dictionaryWithObjectsAndKeys:
        slice, @"rows",
        [NSNumber numberWithUnsignedInteger:total], @"total",
        [NSNumber numberWithBool:(start + count < total)], @"more",
        nil];
}

- (void)readPartsOf:(NSString *)msgId folder:(NSString *)folderName pictures:(NSMutableDictionary *)pictures
              files:(NSMutableDictionary *)files names:(NSMutableArray *)names {
    NSValue *place = [partRanges objectForKey:msgId];
    NSFileHandle *file = place ? [NSFileHandle fileHandleForReadingAtPath:[directory stringByAppendingPathComponent:folderName]] : nil;
    if (!file || [file seekToEndOfFile] < NSMaxRange([place rangeValue])) return;
    [file seekToFileOffset:[place rangeValue].location];
    NSData *message = [file readDataOfLength:[place rangeValue].length];
    const unsigned char *bytes = [message bytes];
    NSUInteger end = 0, start = 0;
    splitHeaderAndBody(bytes, [message length], &end, &start);
    collectMimeParts(bytes + start, [message length] - start, parseHeadersBlock(bytes, end), [NSMutableString string],
        [NSMutableString string], pictures ?: [NSMutableDictionary dictionary], names ?: [NSMutableArray array],
        files ?: [NSMutableDictionary dictionary], 0);
}

- (NSDictionary *)messageWithSource:(NSString *)sourceId id:(NSString *)msgId format:(NSString *)format {
    NSString *folderName = [self folderNameFromSource:sourceId];
    NSArray *all = [self parseFolderNamed:folderName];
    for (NSMutableDictionary *row in all) {
        if ([[row objectForKey:@"id"] isEqual:msgId]) {
            NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithDictionary:row];
            if ([format isEqual:@"text"]) [copy removeObjectForKey:@"markup"];
            else if ([copy objectForKey:@"markup"]) {
                NSMutableDictionary *pictures = [NSMutableDictionary dictionary];
                [self readPartsOf:msgId folder:folderName pictures:pictures files:nil names:nil];
                if ([pictures count]) [copy setObject:pictures forKey:@"inlineImages"];
            }
            return [NSDictionary dictionaryWithObject:copy forKey:@"row"];
        }
    }
    return [NSDictionary dictionaryWithObject:@"This message isn’t in the mailbox." forKey:@"error"];
}

- (NSDictionary *)rowMatchingID:(NSString *)identifier folder:(NSString *)folder subject:(NSString *)subject {
    NSString *position = nil;
    if ([identifier hasPrefix:@"mbox-id:"]) {
        identifier = [identifier substringFromIndex:[@"mbox-id:" length]];
        subject = nil;
    } else if ([identifier hasPrefix:LMMboxSourcePrefix]) {
        NSRange colon = [identifier rangeOfString:@":" options:NSBackwardsSearch];
        if (colon.location >= [LMMboxSourcePrefix length]) {
            position = [identifier substringFromIndex:NSMaxRange(colon)];
            folder = [identifier substringToIndex:colon.location];
        }
    }
    folder = [self folderNameFromSource:folder ?: @""];
    NSMutableArray *names = [NSMutableArray arrayWithArray:[self folderNames]];
    for (NSString *name in [self folderNames])
        if ([name isEqual:folder] || [[name stringByDeletingPathExtension] isEqual:folder]) {
            [names removeObject:name];
            [names insertObject:name atIndex:0];
        }
    BOOL named = [names count] && ([[names objectAtIndex:0] isEqual:folder] ||
        [[[names objectAtIndex:0] stringByDeletingPathExtension] isEqual:folder]);
    NSString *title = LMailCollapse(subject ?: @"");

    // A position with another subject means that mail was deleted or moved since.
    // It is the answer only when no message has the subject.
    NSDictionary *exact = nil, *moved = nil;
    if (position && named) {
        NSInteger wanted = [position integerValue];
        for (NSDictionary *row in [self parseFolderNamed:[names objectAtIndex:0]]) {
            NSInteger index = [[row objectForKey:@"fileIndex"] integerValue];
            BOOL same = [LMailCollapse([row objectForKey:@"title"]) caseInsensitiveCompare:title] == NSOrderedSame;
            if (index == wanted) { exact = row; if (same) return row; }
            else if (same && (!moved || labs(index - wanted) < labs([[moved objectForKey:@"fileIndex"] integerValue] - wanted))) moved = row;
        }
        if (moved) return moved;
        if (exact && ![title length]) return exact;
    }
    NSCharacterSet *angles = [NSCharacterSet characterSetWithCharactersInString:@"<> \t"];
    NSString *messageID = position ? @"" : [identifier ?: @"" stringByTrimmingCharactersInSet:angles];
    NSDictionary *whole = nil, *part = nil;
    for (NSString *name in names) {
        for (NSDictionary *row in [self parseFolderNamed:name]) {
            if ([messageID length] && [[[row objectForKey:@"flagKey"] stringByTrimmingCharactersInSet:angles] isEqual:messageID]) return row;
            if (![title length] || whole) continue;
            NSString *found = LMailCollapse([row objectForKey:@"title"]);
            if ([found caseInsensitiveCompare:title] == NSOrderedSame) whole = row;
            else if (!part && [found rangeOfString:title options:NSCaseInsensitiveSearch].location != NSNotFound) part = row;
        }
    }
    return whole ?: exact ?: part;
}

- (BOOL)setFlag:(NSString *)action forSource:(NSString *)sourceId id:(NSString *)msgId {
    NSString *folderName = [self folderNameFromSource:sourceId];
    NSArray *all = [self parseFolderNamed:folderName];
    NSMutableDictionary *target = nil;
    for (NSMutableDictionary *row in all) {
        if ([[row objectForKey:@"id"] isEqual:msgId]) { target = row; break; }
    }
    if (!target) return NO;
    if ([action isEqual:@"read"]) [target setObject:[NSNumber numberWithBool:NO] forKey:@"unread"];
    else if ([action isEqual:@"unread"]) [target setObject:[NSNumber numberWithBool:YES] forKey:@"unread"];
    else if ([action isEqual:@"star"]) [target setObject:[NSNumber numberWithBool:YES] forKey:@"star"];
    else if ([action isEqual:@"unstar"]) [target setObject:[NSNumber numberWithBool:NO] forKey:@"star"];
    else return NO;

    NSMutableDictionary *folderFlags = [flagsByFolder objectForKey:folderName];
    if (![folderFlags isKindOfClass:[NSMutableDictionary class]]) {
        folderFlags = folderFlags ? [NSMutableDictionary dictionaryWithDictionary:folderFlags] : [NSMutableDictionary dictionary];
        [flagsByFolder setObject:folderFlags forKey:folderName];
    }
    NSString *flagKey = LMailString([target objectForKey:@"flagKey"]);
    [folderFlags setObject:[NSDictionary dictionaryWithObjectsAndKeys:
        [target objectForKey:@"unread"], @"unread",
        [target objectForKey:@"star"], @"star", nil]
                    forKey:flagKey];
    [self saveFlags];
    return YES;
}

- (NSData *)attachmentDataForSource:(NSString *)sourceId id:(NSString *)msgId
                               part:(NSString *)partId name:(NSString **)outName {
    NSString *folderName = [self folderNameFromSource:sourceId];
    NSArray *all = [self parseFolderNamed:folderName];
    for (NSDictionary *row in all) {
        if (![[row objectForKey:@"id"] isEqual:msgId]) continue;
        if (outName) {
            for (NSDictionary *att in [row objectForKey:@"attachments"]) {
                if ([[att objectForKey:@"id"] isEqual:partId]) { *outName = [att objectForKey:@"name"]; break; }
            }
        }
        NSMutableDictionary *data = [NSMutableDictionary dictionary];
        NSMutableArray *names = [NSMutableArray array];
        [self readPartsOf:msgId folder:folderName pictures:nil files:data names:names];
        // Another program may have changed the mailbox since it was listed.
        return [names isEqual:[row objectForKey:@"attachments"]] ? [data objectForKey:partId] : nil;
    }
    return nil;
}

@end

// ============================================================================
// Smart Search & Date Helpers
// ============================================================================

static NSString *const kLMailMonthsFull[12] = {
    @"January", @"February", @"March", @"April", @"May", @"June",
    @"July", @"August", @"September", @"October", @"November", @"December"
};
static NSString *const kLMailMonthsShort[12] = {
    @"Jan", @"Feb", @"Mar", @"Apr", @"May", @"Jun",
    @"Jul", @"Aug", @"Sep", @"Oct", @"Nov", @"Dec"
};

static BOOL lmailMakeDay(int y, int m, int d, struct tm *out) {
    if (y < 1900 || y > 2199 || m < 1 || m > 12 || d < 1 || d > 31) return NO;
    struct tm t;
    memset(&t, 0, sizeof(t));
    t.tm_year = y - 1900;
    t.tm_mon = m - 1;
    t.tm_mday = d;
    t.tm_hour = 12;
    t.tm_isdst = -1;
    if (mktime(&t) == (time_t)-1) return NO;
    if (t.tm_year != y - 1900 || t.tm_mon != m - 1 || t.tm_mday != d) return NO;
    if (out) *out = t;
    return YES;
}

static void lmailAddDays(int y, int m, int d, int delta, int *oy, int *om, int *od) {
    struct tm t;
    memset(&t, 0, sizeof(t));
    t.tm_year = y - 1900;
    t.tm_mon = m - 1;
    t.tm_mday = d + delta;
    t.tm_hour = 12;
    t.tm_isdst = -1;
    mktime(&t);
    if (oy) *oy = t.tm_year + 1900;
    if (om) *om = t.tm_mon + 1;
    if (od) *od = t.tm_mday;
}

static NSString *lmailYMD(int y, int m, int d) {
    return [NSString stringWithFormat:@"%04d/%02d/%02d", y, m, d];
}

static NSString *lmailHumanDate(int y, int m, int d) {
    if (m < 1 || m > 12) return lmailYMD(y, m, d);
    return [NSString stringWithFormat:@"%@ %d, %04d", kLMailMonthsShort[m - 1], d, y];
}

static int lmailDayKey(int y, int m, int d) {
    return y * 10000 + m * 100 + d;
}

static BOOL lmailAllDigits(NSString *s) {
    if (![s length]) return NO;
    for (NSUInteger i = 0; i < [s length]; i++) {
        unichar c = [s characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}

static BOOL lmailParseStrictYMD(NSString *text, int *oy, int *om, int *od) {
    NSString *s = trim(text ?: @"");
    NSString *sep = [s rangeOfString:@"/"].location != NSNotFound ? @"/" :
                    ([s rangeOfString:@"-"].location != NSNotFound ? @"-" : nil);
    if (!sep) return NO;
    NSArray *parts = [s componentsSeparatedByString:sep];
    if ([parts count] != 3) return NO;
    NSString *a = [parts objectAtIndex:0], *b = [parts objectAtIndex:1], *c = [parts objectAtIndex:2];
    if ([a length] != 4 || !lmailAllDigits(a) || !lmailAllDigits(b) || !lmailAllDigits(c)) return NO;
    int y = [a intValue], m = [b intValue], d = [c intValue];
    if (!lmailMakeDay(y, m, d, NULL)) return NO;
    if (oy) *oy = y;
    if (om) *om = m;
    if (od) *od = d;
    return YES;
}

static int lmailMonthIndex(NSString *word) {
    NSString *low = [word lowercaseString];
    if ([low length] < 3 || [low length] > 9) return -1;
    for (NSUInteger i = 0; i < [low length]; i++) {
        unichar c = [low characterAtIndex:i];
        if (c < 'a' || c > 'z') return -1;
    }
    for (int i = 0; i < 12; i++) {
        if ([[kLMailMonthsFull[i] lowercaseString] hasPrefix:low]) return i + 1;
    }
    return -1;
}

static NSDictionary *lmailDateToken(NSString *label, NSString *detail, NSString *mode,
                                    int sy, int sm, int sd, int ey, int em, int ed, BOOL singleDay) {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        @"date", @"kind",
        label, @"value",
        detail, @"detail",
        mode, @"mode",
        lmailYMD(sy, sm, sd), @"start",
        lmailYMD(ey, em, ed), @"end",
        [NSNumber numberWithBool:singleDay], @"singleDay",
        nil];
}

static NSDictionary *lmailSingleDayToken(NSString *label, NSString *detail, NSString *mode, int y, int m, int d) {
    int ny = 0, nm = 0, nd = 0;
    lmailAddDays(y, m, d, 1, &ny, &nm, &nd);
    return lmailDateToken(label, detail ?: @"Sent on this day", mode ?: @"on", y, m, d, ny, nm, nd, YES);
}

static NSDictionary *lmailRangeToken(NSString *label, int sy, int sm, int sd, int ey, int em, int ed) {
    int ly = 0, lm = 0, ld = 0;
    lmailAddDays(ey, em, ed, -1, &ly, &lm, &ld);
    NSString *detail = [NSString stringWithFormat:@"%@ %d – %@ %d, %04d",
        kLMailMonthsShort[sm - 1], sd, kLMailMonthsShort[lm - 1], ld, ly];
    if (sy != ly) {
        detail = [NSString stringWithFormat:@"%@ – %@", lmailHumanDate(sy, sm, sd), lmailHumanDate(ly, lm, ld)];
    }
    return lmailDateToken(label, detail, @"range", sy, sm, sd, ey, em, ed, NO);
}

NSDictionary *LMailParseDatePhrase(NSString *text, NSDate *referenceDate) {
    NSString *raw = trim(text ?: @"");
    if (![raw length]) return nil;
    NSString *low = [raw lowercaseString];
    time_t now = (time_t)[(referenceDate ?: [NSDate date]) timeIntervalSince1970];
    struct tm rt;
    if (!localtime_r(&now, &rt)) return nil;
    int ry = rt.tm_year + 1900, rm = rt.tm_mon + 1, rd = rt.tm_mday;

    if ([low isEqual:@"today"])
        return lmailSingleDayToken(@"Today", lmailHumanDate(ry, rm, rd), @"on", ry, rm, rd);
    if ([low isEqual:@"yesterday"]) {
        int y = 0, m = 0, d = 0;
        lmailAddDays(ry, rm, rd, -1, &y, &m, &d);
        return lmailSingleDayToken(@"Yesterday", lmailHumanDate(y, m, d), @"on", y, m, d);
    }
    if ([low isEqual:@"tomorrow"]) {
        int y = 0, m = 0, d = 0;
        lmailAddDays(ry, rm, rd, 1, &y, &m, &d);
        return lmailSingleDayToken(@"Tomorrow", lmailHumanDate(y, m, d), @"on", y, m, d);
    }

    // Normalize internal whitespace and strip commas for multi-word phrases
    NSMutableArray *words = [NSMutableArray array];
    NSArray *rawParts = [low componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\r\n,"]];
    for (NSString *p in rawParts) if ([p length]) [words addObject:p];
    NSString *norm = [words componentsJoinedByString:@" "];

    if ([norm isEqual:@"last week"] || [norm isEqual:@"last 7 days"]) {
        int sy = 0, sm = 0, sd = 0, ey = 0, em = 0, ed = 0;
        lmailAddDays(ry, rm, rd, -7, &sy, &sm, &sd);
        lmailAddDays(ry, rm, rd, 1, &ey, &em, &ed);
        return lmailDateToken(@"Last 7 days",
            [NSString stringWithFormat:@"Since %@", lmailHumanDate(sy, sm, sd)],
            @"after", sy, sm, sd, ey, em, ed, NO);
    }
    if ([norm isEqual:@"last 30 days"]) {
        int sy = 0, sm = 0, sd = 0, ey = 0, em = 0, ed = 0;
        lmailAddDays(ry, rm, rd, -30, &sy, &sm, &sd);
        lmailAddDays(ry, rm, rd, 1, &ey, &em, &ed);
        return lmailDateToken(@"Last 30 days",
            [NSString stringWithFormat:@"Since %@", lmailHumanDate(sy, sm, sd)],
            @"after", sy, sm, sd, ey, em, ed, NO);
    }
    if ([norm isEqual:@"this month"]) {
        int ey = (rm == 12) ? ry + 1 : ry, em = (rm == 12) ? 1 : rm + 1;
        return lmailRangeToken([NSString stringWithFormat:@"%@ %04d", kLMailMonthsShort[rm - 1], ry],
                               ry, rm, 1, ey, em, 1);
    }
    if ([norm isEqual:@"last month"]) {
        int sy = (rm == 1) ? ry - 1 : ry, sm = (rm == 1) ? 12 : rm - 1;
        return lmailRangeToken(@"Last month", sy, sm, 1, ry, rm, 1);
    }
    if ([norm isEqual:@"this year"])
        return lmailRangeToken([NSString stringWithFormat:@"%04d", ry], ry, 1, 1, ry + 1, 1, 1);
    if ([norm isEqual:@"last year"])
        return lmailRangeToken([NSString stringWithFormat:@"%04d", ry - 1], ry - 1, 1, 1, ry, 1, 1);

    // 4-digit year 1990..2099
    if ([norm length] == 4 && lmailAllDigits(norm)) {
        int y = [norm intValue];
        if (y >= 1990 && y <= 2099)
            return lmailRangeToken([NSString stringWithFormat:@"%04d", y], y, 1, 1, y + 1, 1, 1);
        return nil;
    }

    // YYYY-MM-DD or YYYY/MM/DD
    int py = 0, pm = 0, pd = 0;
    if (lmailParseStrictYMD(norm, &py, &pm, &pd)) {
        return lmailSingleDayToken(lmailHumanDate(py, pm, pd), @"Sent on this day", @"on", py, pm, pd);
    }

    // M/D/YYYY or M/D/YY
    if ([words count] == 1 && [norm rangeOfString:@"/"].location != NSNotFound) {
        NSArray *parts = [norm componentsSeparatedByString:@"/"];
        if ([parts count] == 3 &&
            lmailAllDigits([parts objectAtIndex:0]) &&
            lmailAllDigits([parts objectAtIndex:1]) &&
            lmailAllDigits([parts objectAtIndex:2])) {
            NSString *ys = [parts objectAtIndex:2];
            if ([ys length] == 2 || [ys length] == 4) {
                int m = [[parts objectAtIndex:0] intValue];
                int d = [[parts objectAtIndex:1] intValue];
                int y = [ys intValue];
                if ([ys length] == 2) y += 2000;
                if (lmailMakeDay(y, m, d, NULL))
                    return lmailSingleDayToken(lmailHumanDate(y, m, d), @"Sent on this day", @"on", y, m, d);
            }
        }
        return nil;
    }

    // Month name [+ year] or Month + Day [+ year] or Day + Month [+ year]
    if ([words count] == 1) {
        int m = lmailMonthIndex([words objectAtIndex:0]);
        if (m > 0) {
            int ey = (m == 12) ? ry + 1 : ry, em = (m == 12) ? 1 : m + 1;
            return lmailRangeToken([NSString stringWithFormat:@"%@ %04d", kLMailMonthsFull[m - 1], ry],
                                   ry, m, 1, ey, em, 1);
        }
    } else if ([words count] == 2) {
        NSString *w0 = [words objectAtIndex:0], *w1 = [words objectAtIndex:1];
        int m0 = lmailMonthIndex(w0), m1 = lmailMonthIndex(w1);
        if (m0 > 0 && lmailAllDigits(w1)) {
            int v = [w1 intValue];
            if ([w1 length] == 4 && v >= 1990 && v <= 2099) {
                int ey = (m0 == 12) ? v + 1 : v, em = (m0 == 12) ? 1 : m0 + 1;
                return lmailRangeToken([NSString stringWithFormat:@"%@ %04d", kLMailMonthsFull[m0 - 1], v],
                                       v, m0, 1, ey, em, 1);
            }
            if ([w1 length] <= 2 && lmailMakeDay(ry, m0, v, NULL))
                return lmailSingleDayToken(lmailHumanDate(ry, m0, v), @"Sent on this day", @"on", ry, m0, v);
        } else if (lmailAllDigits(w0) && [w0 length] <= 2 && m1 > 0) {
            int d = [w0 intValue];
            if (lmailMakeDay(ry, m1, d, NULL))
                return lmailSingleDayToken(lmailHumanDate(ry, m1, d), @"Sent on this day", @"on", ry, m1, d);
        }
    } else if ([words count] == 3) {
        NSString *w0 = [words objectAtIndex:0], *w1 = [words objectAtIndex:1], *w2 = [words objectAtIndex:2];
        int m0 = lmailMonthIndex(w0), m1 = lmailMonthIndex(w1);
        if (lmailAllDigits(w2) && [w2 length] == 4) {
            int y = [w2 intValue];
            if (m0 > 0 && lmailAllDigits(w1) && [w1 length] <= 2) {
                int d = [w1 intValue];
                if (lmailMakeDay(y, m0, d, NULL))
                    return lmailSingleDayToken(lmailHumanDate(y, m0, d), @"Sent on this day", @"on", y, m0, d);
            } else if (lmailAllDigits(w0) && [w0 length] <= 2 && m1 > 0) {
                int d = [w0 intValue];
                if (lmailMakeDay(y, m1, d, NULL))
                    return lmailSingleDayToken(lmailHumanDate(y, m1, d), @"Sent on this day", @"on", y, m1, d);
            }
        }
    }

    return nil;
}

static NSString *lmailQuoteSearchValue(NSString *value) {
    NSString *v = value ?: @"";
    BOOL needsQuote = NO;
    for (NSUInteger i = 0; i < [v length]; i++) {
        unichar c = [v characterAtIndex:i];
        if (c == ' ' || c == '\t' || c == '"' || c == '\\') { needsQuote = YES; break; }
    }
    if (!needsQuote) return v;
    NSMutableString *out = [NSMutableString stringWithString:@"\""];
    for (NSUInteger i = 0; i < [v length]; i++) {
        unichar c = [v characterAtIndex:i];
        if (c == '"' || c == '\\') [out appendString:@"\\"];
        [out appendFormat:@"%C", c];
    }
    [out appendString:@"\""];
    return out;
}

NSString *LMailSerializeSearchQuery(NSArray *tokens, NSString *freeText) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSDictionary *tok in tokens) {
        if (![tok isKindOfClass:[NSDictionary class]]) continue;
        NSString *kind = [LMailString([tok objectForKey:@"kind"]) lowercaseString];
        if ([kind isEqual:@"date"]) {
            NSString *mode = [LMailString([tok objectForKey:@"mode"]) lowercaseString];
            NSString *start = LMailString([tok objectForKey:@"start"]);
            NSString *end = LMailString([tok objectForKey:@"end"]);
            if ([mode isEqual:@"on"] && [start length])
                [parts addObject:[NSString stringWithFormat:@"on:%@", start]];
            else if ([mode isEqual:@"after"] && [start length])
                [parts addObject:[NSString stringWithFormat:@"after:%@", start]];
            else if ([mode isEqual:@"before"] && [start length])
                [parts addObject:[NSString stringWithFormat:@"before:%@", start]];
            else if ([mode isEqual:@"range"] && [start length] && [end length]) {
                [parts addObject:[NSString stringWithFormat:@"after:%@", start]];
                [parts addObject:[NSString stringWithFormat:@"before:%@", end]];
            }
            continue;
        }
        NSString *val = trim(LMailString([tok objectForKey:@"value"]));
        if (![val length]) continue;
        if ([kind isEqual:@"from"] || [kind isEqual:@"to"] || [kind isEqual:@"subject"] ||
            [kind isEqual:@"is"] || [kind isEqual:@"has"]) {
            [parts addObject:[NSString stringWithFormat:@"%@:%@", kind, lmailQuoteSearchValue(val)]];
        }
    }
    NSString *tail = trim(freeText ?: @"");
    if ([tail length]) [parts addObject:tail];
    return [parts componentsJoinedByString:@" "];
}

static NSString *lmailUnquoteSearch(NSString *raw) {
    if (![raw hasPrefix:@"\""]) return raw;
    NSUInteger n = [raw length];
    NSUInteger end = (n >= 2 && [raw hasSuffix:@"\""]) ? n - 1 : n;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 1; i < end; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c == '\\' && i + 1 < end) [out appendFormat:@"%C", [raw characterAtIndex:++i]];
        else [out appendFormat:@"%C", c];
    }
    return out;
}

static NSArray *lmailScanSearchSpans(NSString *query) {
    NSMutableArray *spans = [NSMutableArray array];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger i = 0, n = [query length];
    while (i < n) {
        while (i < n && [ws characterIsMember:[query characterAtIndex:i]]) i++;
        if (i >= n) break;
        NSUInteger start = i;
        while (i < n && ![ws characterIsMember:[query characterAtIndex:i]]) {
            if ([query characterAtIndex:i] == '"') {
                i++;
                while (i < n) {
                    unichar c = [query characterAtIndex:i];
                    if (c == '\\' && i + 1 < n) i += 2;
                    else if (c == '"') { i++; break; }
                    else i++;
                }
            } else {
                i++;
            }
        }
        [spans addObject:[NSValue valueWithRange:NSMakeRange(start, i - start)]];
    }
    return spans;
}

static NSDictionary *lmailParseOperatorToken(NSString *raw) {
    NSRange colon = [raw rangeOfString:@":"];
    if (colon.location == NSNotFound || colon.location == 0) return nil;
    NSString *op = [[raw substringToIndex:colon.location] lowercaseString];
    NSString *val = lmailUnquoteSearch([raw substringFromIndex:colon.location + 1]);
    if ([op isEqual:@"from"] || [op isEqual:@"to"] || [op isEqual:@"subject"]) {
        if (![trim(val) length]) return nil;
        return [NSDictionary dictionaryWithObjectsAndKeys:op, @"kind", trim(val), @"value", nil];
    }
    if ([op isEqual:@"is"]) {
        NSString *low = [val lowercaseString];
        if ([low isEqual:@"unread"] || [low isEqual:@"read"] || [low isEqual:@"starred"])
            return [NSDictionary dictionaryWithObjectsAndKeys:@"is", @"kind", low, @"value", nil];
        return nil;
    }
    if ([op isEqual:@"has"]) {
        if ([[val lowercaseString] isEqual:@"attachment"])
            return [NSDictionary dictionaryWithObjectsAndKeys:@"has", @"kind", @"attachment", @"value", nil];
        return nil;
    }
    if ([op isEqual:@"after"] || [op isEqual:@"before"] || [op isEqual:@"on"]) {
        int y = 0, m = 0, d = 0;
        if (lmailParseStrictYMD(val, &y, &m, &d)) {
            NSString *detail = [op isEqual:@"after"] ? [NSString stringWithFormat:@"On or after %@", lmailHumanDate(y, m, d)] :
                               ([op isEqual:@"before"] ? [NSString stringWithFormat:@"Before %@", lmailHumanDate(y, m, d)] : @"Sent on this day");
            return lmailSingleDayToken(lmailHumanDate(y, m, d), detail, op, y, m, d);
        }
    }
    return nil;
}

NSDictionary *LMailAutoTokenFromInput(NSString *input, NSString **remainder) {
    if (!input || ![input length]) return nil;
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSArray *spans = lmailScanSearchSpans(input);
    if (![spans count]) return nil;
    NSRange r = [[spans objectAtIndex:0] rangeValue];
    NSUInteger after = NSMaxRange(r);
    if (after >= [input length] || ![ws characterIsMember:[input characterAtIndex:after]]) return nil;
    NSString *raw = [input substringWithRange:r];
    NSDictionary *tok = lmailParseOperatorToken(raw);
    if (!tok) return nil;
    if (remainder) {
        NSUInteger pos = after;
        while (pos < [input length] && [ws characterIsMember:[input characterAtIndex:pos]]) pos++;
        *remainder = [input substringFromIndex:pos];
    }
    return tok;
}

BOOL LMailRowMatchesQuery(NSDictionary *row, NSString *query) {
    NSString *q = trim(query ?: @"");
    if (![q length]) return YES;
    NSArray *spans = lmailScanSearchSpans(q);
    NSString *title = [LMailString([row objectForKey:@"title"]) lowercaseString];
    NSString *subtitle = [LMailString([row objectForKey:@"subtitle"]) lowercaseString];
    NSString *address = [LMailString([row objectForKey:@"address"]) lowercaseString];
    NSString *to = [LMailString([row objectForKey:@"to"]) lowercaseString];
    NSString *cc = [LMailString([row objectForKey:@"cc"]) lowercaseString];
    NSString *preview = [LMailString([row objectForKey:@"preview"]) lowercaseString];
    NSString *detail = [LMailString([row objectForKey:@"detail"]) lowercaseString];
    NSString *fromHay = [NSString stringWithFormat:@"%@ %@", subtitle, address];
    NSString *toHay = [NSString stringWithFormat:@"%@ %@ %@", to, cc, address];
    NSString *allHay = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@", title, subtitle, address, to, preview, detail];

    int rowDay = 0;
    BOOL haveDay = NO;
    double ts = [[row objectForKey:@"timestamp"] doubleValue];
    if (ts <= 0) ts = [[row objectForKey:@"time"] doubleValue];
    if (ts <= 0) ts = [[row objectForKey:@"updated"] doubleValue];
    if (ts > 0) {
        time_t tt = (time_t)ts;
        struct tm lt;
        if (localtime_r(&tt, &lt)) {
            rowDay = lmailDayKey(lt.tm_year + 1900, lt.tm_mon + 1, lt.tm_mday);
            haveDay = YES;
        }
    }

    for (NSValue *val in spans) {
        NSString *raw = [q substringWithRange:[val rangeValue]];
        NSDictionary *op = lmailParseOperatorToken(raw);
        if (op) {
            NSString *kind = [op objectForKey:@"kind"];
            if ([kind isEqual:@"from"]) {
                if ([fromHay rangeOfString:[[op objectForKey:@"value"] lowercaseString]].location == NSNotFound) return NO;
            } else if ([kind isEqual:@"to"]) {
                if ([toHay rangeOfString:[[op objectForKey:@"value"] lowercaseString]].location == NSNotFound) return NO;
            } else if ([kind isEqual:@"subject"]) {
                if ([title rangeOfString:[[op objectForKey:@"value"] lowercaseString]].location == NSNotFound) return NO;
            } else if ([kind isEqual:@"is"]) {
                NSString *state = [op objectForKey:@"value"];
                BOOL unread = LMailBool([row objectForKey:@"unread"]);
                BOOL star = LMailBool([row objectForKey:@"star"]);
                if ([state isEqual:@"unread"] && !unread) return NO;
                if ([state isEqual:@"read"] && unread) return NO;
                if ([state isEqual:@"starred"] && !star) return NO;
            } else if ([kind isEqual:@"has"]) {
                NSArray *atts = [row objectForKey:@"attachments"];
                if (![atts isKindOfClass:[NSArray class]] || ![atts count]) return NO;
            } else if ([kind isEqual:@"date"]) {
                if (!haveDay) return NO;
                int sy = 0, sm = 0, sd = 0;
                if (!lmailParseStrictYMD([op objectForKey:@"start"], &sy, &sm, &sd)) return NO;
                int targetDay = lmailDayKey(sy, sm, sd);
                NSString *mode = [op objectForKey:@"mode"];
                if ([mode isEqual:@"on"] && rowDay != targetDay) return NO;
                if ([mode isEqual:@"after"] && rowDay < targetDay) return NO;
                if ([mode isEqual:@"before"] && rowDay >= targetDay) return NO;
            }
            continue;
        }
        NSString *needle = [[raw hasPrefix:@"\""] ? lmailUnquoteSearch(raw) : raw lowercaseString];
        if ([needle length] && [allHay rangeOfString:needle].location == NSNotFound) return NO;
    }
    return YES;
}
