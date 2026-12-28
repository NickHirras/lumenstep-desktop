// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LEBuffer.h"
#include <errno.h>
#include <fcntl.h>
#include <iconv.h>
#include <stdint.h>
#include <sys/file.h>
#include <sys/xattr.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

enum { PieceSize = 16384 };
NSString *const LEChangedOnDisk = @"Another app changed this file. Save a copy to keep both.";
NSString *const LEMissingOnDisk = @"This file was moved or deleted. Save a copy to keep your text.";
typedef struct { NSUInteger chars, breaks; } Prefix;

@interface LEPiece : NSObject
{
@public
    uint8_t *compact;
    unichar *wide;
    uint16_t *ends;
    NSUInteger length, breaks;
}
- (id)initWithText:(const unichar *)s length:(NSUInteger)n;
@end

@implementation LEPiece
- (id)initWithText:(const unichar *)s length:(NSUInteger)n
{
    if ((self = [super init])) {
        length = n;
        // One byte per code unit for ASCII and Latin-1 pieces. Offsets
        // are 16-bit local to a piece even for multi-gigabyte documents.
        unichar mask = 0;
        for (NSUInteger i = 0; i < n; i++) {
            breaks += s[i] == '\n';
            mask |= s[i];
        }
        size_t size = n * (mask > UINT8_MAX ? sizeof(unichar) : 1);
        ends = NSZoneMalloc(NSDefaultMallocZone(), breaks * sizeof(uint16_t) + size);
        if (mask > UINT8_MAX) {
            wide = (unichar *)(ends + breaks);
            memcpy(wide, s, size);
        } else {
            compact = (uint8_t *)(ends + breaks);
            for (NSUInteger i = 0; i < n; i++) compact[i] = s[i];
        }
        for (NSUInteger i = 0, j = 0; i < n; i++)
            if (s[i] == '\n') ends[j++] = i + 1;
    }
    return self;
}
- (void)dealloc
{
    NSZoneFree(NSDefaultMallocZone(), ends);
    [super dealloc];
}
@end

static void Append(NSMutableArray *pieces, const unichar *s, NSUInteger n)
{
    if (!n) return;
    LEPiece *piece = [[LEPiece alloc] initWithText:s length:n];
    [pieces addObject:piece];
    [piece release];
}

// Find the last prefix no greater than the requested offset. A final sentinel
// contains the document totals. Several pieces may start on the same line.
static NSUInteger Locate(const Prefix *index, NSUInteger count, NSUInteger offset, BOOL lines)
{
    NSUInteger low = 0, high = count;
    while (low < high) {
        NSUInteger mid = low + (high - low + 1) / 2;
        if ((lines ? index[mid].breaks : index[mid].chars) <= offset) low = mid;
        else high = mid - 1;
    }
    return low;
}

// A share or an online account names a file anew after each upload: its number
// and the fraction of its second change without anyone touching the text.
// There, the size and the second are what can be relied on.
static BOOL IsRemote(int fd)
{
    struct statfs fs;
    if (fstatfs(fd, &fs)) return NO;
    switch ((unsigned)fs.f_type) {
    case 0x65735546: // FUSE: rclone, sshfs, GVfs
    case 0x6969:     // NFS
    case 0xFF534D42: // CIFS
    case 0xFE534D42: // SMB 2 and 3
        return YES;
    }
    return NO;
}

// `fd` is the file, or the folder it is in.
static NSString *Fingerprint(int fd, struct stat st)
{
    if (IsRemote(fd))
        return [NSString stringWithFormat:@"remote-%lld-%lld", (long long)st.st_size, (long long)st.st_mtim.tv_sec];
    return [NSString stringWithFormat:@"%llu-%llu-%lld-%lld.%ld-%lld.%ld",
        (unsigned long long)st.st_dev, (unsigned long long)st.st_ino,
        (long long)st.st_size, (long long)st.st_mtim.tv_sec, st.st_mtim.tv_nsec,
        (long long)st.st_ctim.tv_sec, st.st_ctim.tv_nsec];
}

static BOOL Fail(NSString **error, NSString *message)
{
    if (error) *error = message;
    return NO;
}

static NSString *SystemError(void)
{
    return [NSString stringWithUTF8String:strerror(errno)];
}

// Why the text could not be written, and what to do about it.
static NSString *SaveError(int code)
{
    switch (code) {
    case ENOSPC: case EDQUOT:
        return @"There is no space left here. Free some space, then try again.";
    case EACCES: case EPERM: case EROFS:
        return @"This file or folder can’t be changed. Save a copy somewhere else.";
    case ENOENT: case ENOTDIR:
        return @"The folder is no longer there. Save a copy somewhere else.";
    case EEXIST:
        return @"A file with this name appeared meanwhile. Choose another name.";
    case ENAMETOOLONG:
        return @"This name is too long. Choose a shorter one.";
    case EFBIG:
        return @"The document is too large for this drive. Save a copy somewhere else.";
    case EIO: case ENODEV: case ENXIO: case ENOTCONN: case ETIMEDOUT: case EHOSTDOWN: case ESTALE:
        return @"The drive is not answering. Check that it is connected, then try again.";
    }
    return [NSString stringWithFormat:@"The file could not be saved (%s). Save a copy somewhere else.", strerror(code)];
}

static const char *Codec(NSString *name)
{
    if ([name isEqual:@"UTF-8 BOM"]) return "UTF-8";
    if ([name isEqual:@"UTF-16 LE"]) return "UTF-16LE";
    if ([name isEqual:@"UTF-16 BE"]) return "UTF-16BE";
    return [name UTF8String];
}

static const char *BOM(NSString *name)
{
    if ([name isEqual:@"UTF-8 BOM"]) return "\xef\xbb\xbf";
    if ([name isEqual:@"UTF-16 LE"]) return "\xff\xfe";
    if ([name isEqual:@"UTF-16 BE"]) return "\xfe\xff";
    return "";
}

@implementation LEBuffer
@synthesize encoding = _encoding, eol = _eol, fingerprint = _fingerprint;

+ (NSArray *)encodings
{
    return [NSArray arrayWithObjects:@"UTF-8", @"UTF-8 BOM", @"UTF-16 LE",
            @"UTF-16 BE", @"ISO-8859-1", @"Windows-1252", @"ASCII", nil];
}

- (id)init
{
    if ((self = [super init])) {
        _pieces = [NSMutableArray new];
        _index = [[NSMutableData alloc] initWithLength:sizeof(Prefix)];
        self.encoding = @"UTF-8";
        self.eol = @"LF";
    }
    return self;
}

- (id)initWithString:(NSString *)s
{
    if ((self = [self init])) [self replaceCharactersInRange:NSMakeRange(0, 0) withString:s];
    return self;
}

- (void)dealloc
{
    [_pieces release];
    [_index release];
    [_encoding release];
    [_eol release];
    [_fingerprint release];
    [super dealloc];
}

- (id)mutableCopyWithZone:(NSZone *)zone
{
    LEBuffer *copy = [[LEBuffer allocWithZone:zone] init];
    [copy->_pieces addObjectsFromArray:_pieces];
    [copy->_index setData:_index];
    copy.encoding = _encoding;
    copy.eol = _eol;
    copy.fingerprint = _fingerprint;
    return copy;
}

- (void)indexFrom:(NSUInteger)first
{
    NSUInteger count = [_pieces count];
    [_index setLength:(count + 1) * sizeof(Prefix)];
    Prefix *index = [_index mutableBytes];
    for (NSUInteger i = first; i < count; i++) {
        LEPiece *p = [_pieces objectAtIndex:i];
        index[i + 1] = (Prefix){index[i].chars + p->length, index[i].breaks + p->breaks};
    }
}

- (NSUInteger)length
{
    return ((const Prefix *)[_index bytes])[[_pieces count]].chars;
}

- (NSUInteger)lineCount
{
    return ((const Prefix *)[_index bytes])[[_pieces count]].breaks + 1;
}

- (NSUInteger)lineAt:(NSUInteger)offset
{
    const Prefix *index = [_index bytes];
    NSUInteger i = Locate(index, [_pieces count], offset, NO);
    if (i == [_pieces count]) return index[i].breaks;
    LEPiece *p = [_pieces objectAtIndex:i];
    NSUInteger low = 0, high = p->breaks;
    while (low < high) {
        NSUInteger mid = low + (high - low) / 2;
        if (p->ends[mid] <= offset - index[i].chars) low = mid + 1;
        else high = mid;
    }
    return index[i].breaks + low;
}

- (NSUInteger)startOfLine:(NSUInteger)line
{
    if (!line) return 0;
    const Prefix *index = [_index bytes];
    NSUInteger i = Locate(index, [_pieces count], line - 1, YES);
    if (i == [_pieces count]) return index[i].chars;
    LEPiece *p = [_pieces objectAtIndex:i];
    return index[i].chars + p->ends[line - index[i].breaks - 1];
}

- (unichar)characterAtIndex:(NSUInteger)offset
{
    const Prefix *index = [_index bytes];
    NSUInteger i = Locate(index, [_pieces count], offset, NO);
    LEPiece *p = [_pieces objectAtIndex:i];
    offset -= index[i].chars;
    return p->wide ? p->wide[offset] : p->compact[offset];
}

- (void)getCharacters:(unichar *)dest range:(NSRange)range
{
    const Prefix *index = [_index bytes];
    NSUInteger i = Locate(index, [_pieces count], range.location, NO);
    while (range.length) {
        LEPiece *p = [_pieces objectAtIndex:i];
        NSUInteger start = range.location - index[i++].chars;
        NSUInteger n = MIN(p->length - start, range.length);
        if (p->wide) memcpy(dest, p->wide + start, n * sizeof(unichar));
        else for (NSUInteger j = 0; j < n; j++) dest[j] = p->compact[start + j];
        dest += n;
        range.location += n;
        range.length -= n;
    }
}

// GNUstep consumes an initial U+FEFF when creating an NSString from
// UTF-16. Inside an edit or page this is content, not a byte-order mark.
- (NSString *)substringWithRange:(NSRange)range
{
    unichar first = range.length ? [self characterAtIndex:range.location] : 0;
    if (first != 0xfeff && first != 0xfffe)
        return [super substringWithRange:range];
    if (range.length > [self length] - range.location)
        [NSException raise:NSRangeException format:@"Invalid range %@", NSStringFromRange(range)];
    unichar *chars = NSZoneMalloc(NSDefaultMallocZone(), (range.length + 1) * sizeof(unichar));
    chars[0] = ' ';
    [self getCharacters:chars + 1 range:range];
    NSString *s = [[NSString alloc] initWithCharactersNoCopy:chars length:range.length + 1 freeWhenDone:YES];
    return [[s autorelease] substringFromIndex:1];
}

- (void)replaceCharactersInRange:(NSRange)range withString:(NSString *)s
{
    if (range.location > [self length] || range.length > [self length] - range.location)
        [NSException raise:NSRangeException format:@"Invalid edit range %@", NSStringFromRange(range)];
    const Prefix *index = [_index bytes];
    NSUInteger count = [_pieces count], end = NSMaxRange(range);
    // Include the piece to the left of a boundary so consecutive appends coalesce.
    NSUInteger first = Locate(index, count, range.location ? range.location - 1 : 0, NO);
    NSUInteger last = Locate(index, count, end, NO);
    if (last < count) last++;
    NSUInteger head = range.location - index[first].chars;
    NSUInteger tail = index[last].chars - end;
    NSUInteger added = [s length];
    NSUInteger total = head + added + tail;
    NSMutableArray *replacement = [NSMutableArray new];
    unichar data[PieceSize];
    for (NSUInteger pos = 0; pos < total; ) {
        // Split a full piece evenly when typing inside it. Otherwise a
        // one-character insertion could create one tiny piece per keystroke.
        NSUInteger size = MIN(total - pos, PieceSize);
        if (total - pos > PieceSize && total - pos < 2 * PieceSize)
            size = (total - pos) / 2;
        NSUInteger n = 0;
        if (pos < head) {
            n = MIN(head - pos, size);
            [self getCharacters:data range:NSMakeRange(index[first].chars + pos, n)];
            pos += n;
        }
        if (pos >= head && pos < head + added && n < size) {
            NSUInteger m = MIN(size - n, head + added - pos);
            [s getCharacters:data + n range:NSMakeRange(pos - head, m)];
            n += m;
            pos += m;
        }
        if (n < size) {
            [self getCharacters:data + n range:NSMakeRange(end + pos - head - added, size - n)];
            pos += size - n;
        }
        Append(replacement, data, size);
    }
    [_pieces replaceObjectsInRange:NSMakeRange(first, last - first) withObjectsFromArray:replacement];
    [replacement release];
    [self indexFrom:first];
}

// iconv leaves incomplete byte sequences unconsumed. Carry them, and a
// possible CR, into the next read. Never map a live file into the editor.
- (BOOL)readFD:(int)fd encoding:(NSString *)name skip:(NSUInteger)skip allowNUL:(BOOL)allowNUL
{
    if (lseek(fd, skip, SEEK_SET) < 0) return NO;
    iconv_t converter = iconv_open("UTF-16LE", Codec(name));
    if (converter == (iconv_t)-1) return NO;
    char bytes[65536];
    unichar text[PieceSize];
    size_t held = 0;
    NSString *ending = nil;
    BOOL cr = NO, ok = YES;
    for (;;) {
        ssize_t n = read(fd, bytes + held, sizeof(bytes) - held);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            if (n < 0 || held) {
                if (held && n == 0) errno = EILSEQ;
                ok = NO;
            }
            break;
        }
        char *input = bytes;
        held += n;
        while (held) {
            size_t space = sizeof(text);
            char *out = (char *)text;
            size_t result = iconv(converter, &input, &held, &out, &space);
            int reason = errno;
            NSUInteger used = 0;
            for (NSUInteger i = 0; i < (sizeof(text) - space) / sizeof(unichar); i++) {
                unichar c = text[i];
                if (!allowNUL && c == 0) { errno = EBADMSG; ok = NO; break; }
                if (cr) {
                    cr = NO;
                    if (!ending) ending = c == '\n' ? @"CRLF" : @"CR";
                    if (c == '\n') continue;
                }
                if (c == '\r') cr = YES;
                if (!ending && c == '\n') ending = @"LF";
                text[used++] = cr ? '\n' : c;
            }
            if (!ok) break;
            Append(_pieces, text, used);
            if (result != (size_t)-1 || reason == E2BIG) continue;
            if (reason == EINVAL) {
                memmove(bytes, input, held);
                break;
            }
            errno = reason;
            ok = NO;
            break;
        }
        if (!ok) break;
    }
    int reason = errno;
    iconv_close(converter);
    if (ok) {
        self.encoding = name;
        self.eol = ending ?: (cr ? @"CR" : @"LF");
        [self indexFrom:0];
    }
    errno = reason;
    return ok;
}

+ (instancetype)openPath:(NSString *)path error:(NSString **)error
{
    return [self openPath:path encoding:nil error:error];
}

+ (instancetype)openPath:(NSString *)path encoding:(NSString *)name error:(NSString **)error
{
    if (name && ![[self encodings] containsObject:name]) {
        Fail(error, @"Editor can’t read this kind of text.");
        return nil;
    }
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        Fail(error, fd < 0 ? SystemError() : @"This is not a text file.");
        if (fd >= 0) close(fd);
        return nil;
    }
    NSString *before = Fingerprint(fd, st);
    char prefix[3];
    ssize_t n;
    do n = pread(fd, prefix, sizeof(prefix), 0); while (n < 0 && errno == EINTR);
    if (n < 0) {
        Fail(error, SystemError());
        close(fd);
        return nil;
    }
    NSString *detected = nil;
    for (NSString *candidate in [self encodings]) {
        size_t size = strlen(BOM(candidate));
        if (size && n >= (ssize_t)size && !memcmp(prefix, BOM(candidate), size))
            detected = candidate;
    }
    LEBuffer *buffer = [[self alloc] init];
    NSString *codec = name ?: detected ?: @"UTF-8";
    NSUInteger skip = [codec isEqual:detected] ? strlen(BOM(codec)) : 0;
    // An explicitly chosen codec (including our own recovery format)
    // can legitimately contain NUL. Autodetection rejects likely binaries.
    BOOL success = [buffer readFD:fd encoding:codec skip:skip allowNUL:name != nil];
    if (!success && !name && !detected && errno == EILSEQ) {
        // Older text is nearly always from Windows, with curly quotes and dashes
        // where Latin-1 has nothing to show. Latin-1 takes the bytes Windows left out.
        for (NSString *older in [NSArray arrayWithObjects:@"Windows-1252", @"ISO-8859-1", nil]) {
            [buffer->_pieces removeAllObjects];
            success = [buffer readFD:fd encoding:older skip:0 allowNUL:NO];
            if (success || errno != EILSEQ) break;
        }
    }
    if (!success) {
        Fail(error, errno == EBADMSG ? @"This file is not text, so Editor can’t show it."
                                    : SystemError());
    } else if (fstat(fd, &st) || ![before isEqual:Fingerprint(fd, st)]) {
        success = Fail(error, @"The file changed while being read. Try opening it again.");
    }
    close(fd);
    if (!success) {
        [buffer release];
        return nil;
    }
    buffer.fingerprint = before;
    return [buffer autorelease];
}

+ (NSString *)fingerprintOfPath:(NSString *)path
{
    int fd = open([path fileSystemRepresentation], O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    NSString *stamp = fd >= 0 && !fstat(fd, &st) ? Fingerprint(fd, st) : nil;
    int reason = errno;
    if (fd >= 0) close(fd);
    errno = reason;
    return stamp;
}

static BOOL WriteBytes(int fd, const char *bytes, size_t n)
{
    if (fd < 0) return YES; // validation only
    while (n) {
        ssize_t written = write(fd, bytes, n);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return NO;
        n -= written;
        bytes += written;
    }
    return YES;
}

- (BOOL)writeFD:(int)fd encoding:(NSString *)name ending:(NSString *)ending error:(NSString **)error
{
    if (![[LEBuffer encodings] containsObject:name]) return Fail(error, @"Editor can’t write this kind of text.");
    iconv_t converter = iconv_open(Codec(name), "UTF-16LE");
    if (converter == (iconv_t)-1) return Fail(error, SaveError(errno));
    BOOL crlf = [ending isEqual:@"CRLF"], cr = [ending isEqual:@"CR"];
    BOOL ok = WriteBytes(fd, BOM(name), strlen(BOM(name)));
    unichar text[PieceSize * 2];
    char bytes[PieceSize * 4];
    for (NSUInteger pos = 0, total = [self length]; ok && pos < total; ) {
        NSUInteger n = MIN(total - pos, PieceSize);
        [self getCharacters:text range:NSMakeRange(pos, n)];
        if (pos + n < total && text[n - 1] >= 0xd800 && text[n - 1] <= 0xdbff) n--;
        pos += n;
        if (cr || crlf) {
            NSUInteger size = n;
            if (crlf) for (NSUInteger i = 0; i < n; i++) size += text[i] == '\n';
            for (NSUInteger i = n, j = size; i; ) {
                unichar c = text[--i];
                if (crlf && c == '\n') text[--j] = '\n';
                text[--j] = c == '\n' ? '\r' : c;
            }
            n = size;
        }
        size_t left = n * sizeof(unichar), room = sizeof(bytes);
        char *input = (char *)text, *output = bytes;
        if (iconv(converter, &input, &left, &output, &room) != 0 || left) {
            iconv_close(converter);
            return Fail(error, [NSString stringWithFormat:
                @"%@ has no place for some of these characters. Choose UTF-8 below.", name]);
        }
        ok = WriteBytes(fd, bytes, sizeof(bytes) - room);
    }
    if (!ok) Fail(error, SaveError(errno));
    iconv_close(converter);
    return ok;
}

- (BOOL)canEncode:(NSString *)name
{
    return [self writeFD:-1 encoding:name ending:@"LF" error:NULL];
}

// Resolve the directory once. Publish only a complete, synced sibling.
// An atomic replacement creates a new inode. Keep the original user
// metadata and ACL, without inheriting a directory's more permissive ACL.
// Never transfer security capabilities to newly edited contents.
static BOOL PreserveAttributes(int source, int stage, struct stat st)
{
    // An account or a share that keeps no groups, permissions or attributes
    // has none to lose.
    BOOL remote = IsRemote(stage);
    #define KEEPS_NONE (remote && (errno == ENOSYS || errno == ENOTSUP || errno == EPERM || errno == EINVAL))
    if (fchown(stage, -1, st.st_gid) && !KEEPS_NONE) return NO;
    const char *acl = "system.posix_acl_access";
    if (fremovexattr(stage, acl) && errno != ENODATA && errno != ENOTSUP && !KEEPS_NONE) return NO;
    char names[65536], value[65536];
    ssize_t size = flistxattr(source, names, sizeof(names));
    // rclone answers this one with an input/output error.
    if (size < 0 && errno != ENOTSUP && !remote) return NO;
    for (char *key = names; key < names + size; key += strlen(key) + 1) {
        if (strncmp(key, "user.", 5) && strcmp(key, acl)) continue;
        ssize_t length = fgetxattr(source, key, value, sizeof(value));
        if (length < 0 || (fsetxattr(stage, key, value, length, 0) && !KEEPS_NONE)) return NO;
    }
    return !fchmod(stage, st.st_mode & 0777) || KEEPS_NONE;
}

// Put a new file in place without replacing one that appeared meanwhile. NFS,
// rclone and sshfs cannot do that in one step and answer EINVAL.
static int RenameNew(int dir, const char *stage, const char *dest)
{
    if (!renameat2(dir, stage, dir, dest, RENAME_NOREPLACE)) return 0;
    if (errno != EINVAL && errno != ENOSYS && errno != ENOTSUP) return -1;
    struct stat st;
    if (!fstatat(dir, dest, &st, AT_SYMLINK_NOFOLLOW)) { errno = EEXIST; return -1; }
    if (errno != ENOENT) return -1;
    return renameat(dir, stage, dir, dest);
}

// Compare the destination again after the potentially long encoding pass.
- (BOOL)publish:(NSString *)path draft:(BOOL)draft error:(NSString **)error
{
    NSString *folder = [path stringByDeletingLastPathComponent];
    if (![folder length]) folder = @".";
    int dir = open([folder fileSystemRepresentation], O_DIRECTORY | O_RDONLY | O_CLOEXEC);
    if (dir < 0) return Fail(error, SaveError(errno));
    const char *dest = [[path lastPathComponent] fileSystemRepresentation];
    NSString *temp = [@".lumen-" stringByAppendingString:[[NSUUID UUID] UUIDString]];
    const char *stage = [temp fileSystemRepresentation];
    struct stat st;
    int fd = -1, original = -1;
    BOOL published = NO, ok = NO;
    BOOL exists = fstatat(dir, dest, &st, AT_SYMLINK_NOFOLLOW) == 0;
    if (!exists && errno != ENOENT) goto ioError;
    NSString *before = exists ? Fingerprint(dir, st) : nil;
    if (!draft && _fingerprint && ![_fingerprint isEqual:(before ?: @"")]) goto changed;
    if (exists) {
        if (!S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_uid != geteuid()) {
            Fail(error, @"This file is shared with another name or person. Save a copy somewhere else.");
            goto done;
        }
        if (faccessat(dir, dest, W_OK, 0)) goto ioError;
    }
    fd = openat(dir, stage, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) goto ioError;
    if (![self writeFD:fd encoding:draft ? @"UTF-8" : _encoding
                      ending:draft ? @"LF" : _eol error:error]) goto done;
    if (exists && !draft) {
        original = openat(dir, dest, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
        if (original < 0 || !PreserveAttributes(original, fd, st)) goto ioError;
    }
    if (fsync(fd)) goto ioError;
    if (exists) {
        if (fstatat(dir, dest, &st, AT_SYMLINK_NOFOLLOW) ||
            ![before isEqual:Fingerprint(dir, st)]) goto changed;
        if (renameat(dir, stage, dir, dest)) goto ioError;
    } else if (RenameNew(dir, stage, dest)) goto ioError;
    published = YES;
    if (fstat(fd, &st) || fsync(dir)) goto ioError;
    if (!draft) self.fingerprint = Fingerprint(fd, st);
    ok = YES;
    goto done;
changed:
    Fail(error, exists ? LEChangedOnDisk : LEMissingOnDisk);
    goto done;
ioError:
    Fail(error, SaveError(errno));
done:
    if (original >= 0) close(original);
    if (fd >= 0) {
        close(fd);
        if (!published) unlinkat(dir, stage, 0);
    }
    close(dir);
    return ok;
}

- (BOOL)savePath:(NSString *)path error:(NSString **)error
{
    return [self publish:path draft:NO error:error];
}

- (BOOL)writeDraft:(NSString *)path error:(NSString **)error
{
    return [self publish:path draft:YES error:error];
}
@end
