// SPDX-License-Identifier: GPL-2.0-or-later
// Copy, compare and remove a file or a whole folder. Everything is reached
// from an open folder by name (openat and friends) and a link is never
// followed, so nothing outside the item is read, changed or removed, whatever
// happens to the folders meanwhile. Runs on the worker only.
#include <dirent.h>
#include <pthread.h>
#include <sys/file.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/vfs.h>
#include <sys/xattr.h>
#ifdef __linux__
#include <sys/ioctl.h>
#ifndef FICLONE
#define FICLONE 0x40049409
#endif
#endif

enum { FilesTreeChanged = -1, FilesTreeStopped = -2, FilesTreeLink = -3 };

typedef struct {
    GCancellable *cancel;
    void (*moved)(void *context);       // more was done: bytes or items
    void *context;
    unsigned long long bytes, items;    // found by treeMeasure
    unsigned long long done;            // bytes copied, or items removed
    struct timespec newest;             // the latest change treeMeasure saw
    NSMutableSet *unlinked;             // files removed that had other names
    BOOL left;                          // treeRemove kept something back
    int code;                           // errno, or one of the above
    BOOL reading;                       // it was the original that refused
    char name[NAME_MAX + 1];            // what it was about
} FilesTree;

static BOOL treeFail(FilesTree *t, int code, BOOL reading, const char *name)
{
    if (t->code) return NO;
    t->code = code ?: EIO;
    t->reading = reading;
    snprintf(t->name,sizeof t->name,"%s",name);
    return NO;
}

static BOOL treeStopped(FilesTree *t)
{
    if (!t->cancel || !g_cancellable_is_cancelled(t->cancel)) return NO;
    treeFail(t,FilesTreeStopped,NO,"");
    return YES;
}

static BOOL laterThan(struct timespec a, struct timespec b)
{
    return a.tv_sec != b.tv_sec ? a.tv_sec > b.tv_sec : a.tv_nsec > b.tv_nsec;
}

// The names in an open folder, read before any of them is touched. The bytes
// are kept as the disk has them: a name need not be readable text.
static char **treeNames(int fd, size_t *count)
{
    *count = 0;
    int own = openat(fd,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    DIR *dir = own < 0 ? NULL : fdopendir(own);
    if (!dir) { if (own >= 0) close(own); return NULL; }
    size_t room = 64;
    char **names = malloc(room * sizeof *names);
    struct dirent *entry;
    errno = 0;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        if (*count == room) names = realloc(names,(room *= 2) * sizeof *names);
        names[(*count)++] = strdup(entry->d_name);
        errno = 0;
    }
    int refused = errno;
    closedir(dir);
    if (!refused) return names;
    while (*count) free(names[--*count]);
    free(names);
    errno = refused;
    return NULL;
}

static void treeForget(char **names, size_t count)
{
    while (count) free(names[--count]);
    free(names);
}

static int treeOpenFolder(int dir, const char *name)
{
    return openat(dir,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
}

// A socket, a pipe or a device holds nothing of its own to copy.
static BOOL treeHolds(mode_t mode) { return S_ISREG(mode) || S_ISDIR(mode) || S_ISLNK(mode); }

static BOOL treeMeasure(int dir, const char *name, FilesTree *t)
{
    struct stat st;
    if (treeStopped(t)) return NO;
    if (fstatat(dir,name,&st,AT_SYMLINK_NOFOLLOW)) return treeFail(t,errno,YES,name);
    t->items++;
    if (S_ISREG(st.st_mode)) t->bytes += (unsigned long long)st.st_size;
    if (laterThan(st.st_ctim,t->newest)) t->newest = st.st_ctim;
    if (!S_ISDIR(st.st_mode)) return YES;
    int fd = treeOpenFolder(dir,name);
    if (fd < 0) return treeFail(t,errno,YES,name);
    size_t count;
    char **names = treeNames(fd,&count);
    if (!names) { treeFail(t,errno,YES,name); close(fd); return NO; }
    BOOL ok = YES;
    for (size_t i = 0; ok && i < count; i++) ok = treeMeasure(fd,names[i],t);
    treeForget(names,count);
    close(fd);
    return ok;
}

static BOOL treeWrite(int out, const char *from, size_t length)
{
    while (length) {
        ssize_t put = write(out,from,length);
        if (put < 0 && errno == EINTR) continue;
        if (put <= 0) { if (!put) errno = ENOSPC; return NO; }
        from += put;
        length -= (size_t)put;
    }
    return YES;
}

static BOOL treePour(int in, int out, const char *name, off_t size, FilesTree *t)
{
    enum { Piece = 1 << 20 };
    if (treeStopped(t)) return NO;
#ifdef __linux__
    if (size > 0) {
        if (ioctl(out, FICLONE, in) == 0) {
            t->done += (unsigned long long)size;
            if (t->moved) t->moved(t->context);
            return YES;
        }
        if (errno == ENOSPC || errno == EDQUOT || errno == EFBIG) return treeFail(t, errno, NO, name);
    }
#endif
    off_t done = 0;
    // The kernel copies by itself where it can, at once within some disks.
    while (done < size) {
        if (treeStopped(t)) return NO;
        ssize_t n = copy_file_range(in,NULL,out,NULL,8 * Piece,0);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == ENOSPC || errno == EDQUOT || errno == EFBIG)) return treeFail(t,errno,NO,name);
        if (n <= 0) break;
        done += n;
        t->done += (unsigned long long)n;
        if (t->moved) t->moved(t->context);
    }
    char *buffer = malloc(Piece);
    BOOL ok = YES;
    for (;;) {
        if (treeStopped(t)) { ok = NO; break; }
        ssize_t n = read(in,buffer,Piece);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { ok = treeFail(t,errno,YES,name); break; }
        if (!n) break;
        if (!treeWrite(out,buffer,(size_t)n)) { ok = treeFail(t,errno,NO,name); break; }
        t->done += (unsigned long long)n;
        if (t->moved) t->moved(t->context);
    }
    free(buffer);
    return ok;
}

// The person's own marks on a file. A drive that cannot keep them goes without.
static void treeCopyMarks(int in, int out)
{
    char names[4096], value[4096];
    ssize_t length = flistxattr(in,names,sizeof names);
    for (ssize_t at = 0; at < length; at += (ssize_t)strlen(names + at) + 1) {
        if (strncmp(names + at,"user.",5)) continue;
        ssize_t size = fgetxattr(in,names + at,value,sizeof value);
        if (size >= 0) fsetxattr(out,names + at,value,(size_t)size,0);
    }
}

static BOOL treeCopyFile(int from, const char *name, int to, const char *as, FilesTree *t)
{
    int in = openat(from,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);
    struct stat st, after;
    if (in < 0) return treeFail(t,errno,YES,name);
    if (fstat(in,&st) || !S_ISREG(st.st_mode)) { close(in); return treeFail(t,FilesTreeChanged,YES,name); }
    int out = openat(to,as,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if (out < 0) { treeFail(t,errno,NO,name); close(in); return NO; }
    BOOL ok = treePour(in,out,name,st.st_size,t);
    if (ok && (fstat(in,&after) || after.st_size != st.st_size || laterThan(after.st_mtim,st.st_mtim)))
        ok = treeFail(t,FilesTreeChanged,YES,name);
    if (ok) {
        treeCopyMarks(in,out);
        // Never the bits that lend the owner's rights to whoever runs it.
        fchmod(out,st.st_mode & 0777);
        futimens(out,(struct timespec[]){ st.st_atim, st.st_mtim });
    }
    // Some drives only say here that they are full.
    if (close(out) && ok) ok = treeFail(t,errno,NO,name);
    close(in);
    return ok;
}

// Copies one item into the open folder `to` under the name `as`, which must
// be free. The permissions and date of a folder come last, once it is filled.
static BOOL treeCopy(int from, const char *name, int to, const char *as, FilesTree *t)
{
    struct stat st;
    if (treeStopped(t)) return NO;
    if (fstatat(from,name,&st,AT_SYMLINK_NOFOLLOW)) return treeFail(t,errno,YES,name);
    if (S_ISREG(st.st_mode)) return treeCopyFile(from,name,to,as,t);
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t length = readlinkat(from,name,target,sizeof target - 1);
        if (length < 0) return treeFail(t,errno,YES,name);
        target[length] = 0;
        if (symlinkat(target,to,as))
            return treeFail(t,errno == EPERM || errno == EOPNOTSUPP || errno == ENOSYS ? FilesTreeLink : errno,NO,name);
        utimensat(to,as,(struct timespec[]){ st.st_atim, st.st_mtim },AT_SYMLINK_NOFOLLOW);
        return YES;
    }
    if (!S_ISDIR(st.st_mode)) return YES;
    int in = treeOpenFolder(from,name);
    if (in < 0) return treeFail(t,errno,YES,name);
    int out = -1;
    if (mkdirat(to,as,0700) || (out = treeOpenFolder(to,as)) < 0) { treeFail(t,errno,NO,name); close(in); return NO; }
    size_t count;
    char **names = treeNames(in,&count);
    BOOL ok = names || treeFail(t,errno,YES,name);
    for (size_t i = 0; ok && i < count; i++) ok = treeCopy(in,names[i],out,names[i],t);
    if (names) treeForget(names,count);
    if (ok) {
        fchmod(out,st.st_mode & 0777);
        futimens(out,(struct timespec[]){ st.st_atim, st.st_mtim });
    }
    close(out);
    close(in);
    return ok;
}

// Everything `from` holds is in `to` as well, byte for byte.
static BOOL treeSame(int from, const char *name, int to, const char *as, FilesTree *t)
{
    struct stat a, b;
    if (treeStopped(t)) return NO;
    if (fstatat(from,name,&a,AT_SYMLINK_NOFOLLOW)) return treeFail(t,errno,YES,name);
    if (!treeHolds(a.st_mode)) return YES;
    if (fstatat(to,as,&b,AT_SYMLINK_NOFOLLOW)) return treeFail(t,errno,NO,name);
    if ((a.st_mode & S_IFMT) != (b.st_mode & S_IFMT)) return treeFail(t,FilesTreeChanged,YES,name);
    if (S_ISLNK(a.st_mode)) {
        char x[PATH_MAX], y[PATH_MAX];
        ssize_t n = readlinkat(from,name,x,sizeof x), m = readlinkat(to,as,y,sizeof y);
        return (n >= 0 && n == m && !memcmp(x,y,(size_t)n)) || treeFail(t,FilesTreeChanged,YES,name);
    }
    BOOL folder = S_ISDIR(a.st_mode), ok = YES;
    int flags = O_RDONLY|O_NOFOLLOW|O_CLOEXEC|(folder ? O_DIRECTORY : O_NONBLOCK);
    int in = openat(from,name,flags), out = openat(to,as,flags);
    if (in < 0 || out < 0) ok = treeFail(t,errno,in < 0,name);
    else if (folder) {
        size_t count;
        char **names = treeNames(in,&count);
        ok = names || treeFail(t,errno,YES,name);
        for (size_t i = 0; ok && i < count; i++) ok = treeSame(in,names[i],out,names[i],t);
        if (names) treeForget(names,count);
    } else {
        enum { Piece = 1 << 18 };
        char *x = malloc(2 * Piece), *y = x + Piece;
        for (off_t at = 0; ok; ) {
            if (treeStopped(t)) { ok = NO; break; }
            ssize_t n = pread(in,x,Piece,at);
            if (n < 0) { ok = treeFail(t,errno,YES,name); break; }
            if (!n) { ok = at == b.st_size || treeFail(t,FilesTreeChanged,YES,name); break; }
            for (ssize_t got = 0; ok && got < n; ) {
                ssize_t m = pread(out,y + got,(size_t)(n - got),at + got);
                if (m <= 0) ok = treeFail(t,m ? errno : FilesTreeChanged,NO,name);
                else got += m;
            }
            if (ok && memcmp(x,y,(size_t)n)) ok = treeFail(t,FilesTreeChanged,YES,name);
            at += n;
        }
        free(x);
    }
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    return ok;
}

// Removes one item and everything in it. Whatever changed after `newest`, was
// put there since or is on another drive mounted inside stays, and so do the
// folders that hold it: `left` says so. With a copy (`to` is not -1), only what
// the copy has too is removed.
static BOOL treeRemove(int from, const char *name, int to, const char *as, dev_t device, FilesTree *t)
{
    struct stat st, copy;
    if (treeStopped(t)) return NO;
    if (fstatat(from,name,&st,AT_SYMLINK_NOFOLLOW)) return errno == ENOENT || treeFail(t,errno,NO,name);
    BOOL folder = S_ISDIR(st.st_mode);
    BOOL counted = to < 0 || !treeHolds(st.st_mode) ||
        (!fstatat(to,as,&copy,AT_SYMLINK_NOFOLLOW) && (copy.st_mode & S_IFMT) == (st.st_mode & S_IFMT) &&
         (!S_ISREG(st.st_mode) || copy.st_size == st.st_size));
    if (st.st_dev != device || !counted) { t->left = YES; return YES; }
    NSNumber *file = [NSNumber numberWithUnsignedLongLong:st.st_ino];
    // Removing one name of a file counts as a change to its others.
    if (!folder && laterThan(st.st_ctim,t->newest) && ![t->unlinked containsObject:file]) {
        t->left = YES;
        return YES;
    }
    if (folder) {
        if (laterThan(st.st_ctim,t->newest) && to < 0) { t->left = YES; return YES; }
        int fd = treeOpenFolder(from,name), beside = to < 0 ? -1 : treeOpenFolder(to,as);
        // One the person owns but closed to themselves still goes when they say so.
        if (fd >= 0 && (st.st_mode & 0300) != 0300) fchmod(fd,(st.st_mode & 0777) | 0700);
        if (fd < 0 && errno == EACCES && st.st_uid == geteuid() && !fchmodat(from,name,0700,0)) fd = treeOpenFolder(from,name);
        if (fd < 0 || (to >= 0 && beside < 0)) {
            treeFail(t,errno,NO,name);
            if (fd >= 0) close(fd);
            if (beside >= 0) close(beside);
            return NO;
        }
        size_t count;
        char **names = treeNames(fd,&count);
        BOOL ok = names || treeFail(t,errno,NO,name), before = t->left;
        t->left = NO;
        for (size_t i = 0; ok && i < count; i++) ok = treeRemove(fd,names[i],beside,names[i],device,t);
        BOOL kept = t->left;
        t->left = before || kept;
        if (names) treeForget(names,count);
        close(fd);
        if (beside >= 0) close(beside);
        if (!ok || kept) return ok;
    }
    if (unlinkat(from,name,folder ? AT_REMOVEDIR : 0)) {
        if (folder && (errno == ENOTEMPTY || errno == EEXIST)) { t->left = YES; return YES; }
        return errno == ENOENT || treeFail(t,errno,NO,name);
    }
    if (!folder && st.st_nlink > 1) [t->unlinked addObject:file];
    t->done++;
    if (t->moved) t->moved(t->context);
    return YES;
}

// ---- One item by its path ------------------------------------------------------

static int treeFolderOf(NSString *path)
{
    return open([[path stringByDeletingLastPathComponent] fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
}
static const char *treeLeaf(NSString *path) { return [[path lastPathComponent] fileSystemRepresentation]; }

// The working copy beside a destination, whatever permissions it already has.
static void treeDiscard(NSString *folder)
{
    int parent = treeFolderOf(folder);
    struct stat st;
    if (parent < 0) return;
    if (!fstatat(parent,treeLeaf(folder),&st,AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode)) {
        FilesTree t = { .newest = { LONG_MAX, 0 }, .unlinked = [NSMutableSet set] };
        treeRemove(parent,treeLeaf(folder),-1,NULL,st.st_dev,&t);
    }
    close(parent);
}

// ---- The working folder --------------------------------------------------------

// What is copied is put together in a hidden folder beside its destination. The
// folder is locked for as long as that takes, and "held" inside says that it was.
static int treeStage(NSString *folder)
{
    if (mkdir([folder fileSystemRepresentation],0700)) return -1;
    int fd = treeOpenFolder(AT_FDCWD,[folder fileSystemRepresentation]);
    if (fd >= 0 && !flock(fd,LOCK_EX|LOCK_NB)) {
        int mark = openat(fd,"held",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if (mark >= 0) close(mark);
    }
    return fd;
}

// Whether another computer may be writing here, whose locks do not show.
static BOOL treeShared(int fd)
{
    static const unsigned int kinds[] = { 0x6969, 0x517b, 0xff534d42, 0xfe534d42, 0x65735546, 0x01021997, 0x00c36400 };
    struct statfs fs;
    if (fstatfs(fd,&fs)) return YES;
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) if ((unsigned int)fs.f_type == kinds[i]) return YES;
    return NO;
}

// A drive that is pulled out, or a session that ends, leaves the working folder
// behind, hidden and as large as the copy was. Removes the ones in an open
// folder that nobody works on any more: held once and not locked now, or, where
// that cannot be told, unchanged for a day. An original is only removed once its
// copy has left the working folder, so what is in there was never the only one.
static void treeSweep(int parent, GCancellable *cancel)
{
    static const char prefix[] = ".lumen-transfer-";
    size_t count;
    char **names = treeNames(parent,&count);
    struct stat home, st;
    if (names && !fstat(parent,&home)) for (size_t i = 0; i < count; i++) {
        const char *name = names[i];
        const char *made = name + sizeof prefix - 1;     // an identifier of 36 letters, as treeStage gets it
        if (strncmp(name,prefix,sizeof prefix - 1) || strlen(made) != 36 || strspn(made,"0123456789ABCDEFabcdef-") != 36) continue;
        int fd = treeOpenFolder(parent,name);
        if (fd < 0) continue;
        BOOL dead = !fstat(fd,&st) && st.st_uid == geteuid() && st.st_dev == home.st_dev && !flock(fd,LOCK_EX|LOCK_NB), held = NO;
        size_t inside = 0;
        char **parts = dead ? treeNames(fd,&inside) : NULL;
        dead = dead && parts;
        for (size_t j = 0; dead && j < inside; j++) {
            held |= !strcmp(parts[j],"held");
            dead = !strcmp(parts[j],"held") || !strcmp(parts[j],"data");
        }
        if (parts) treeForget(parts,inside);
        if (dead && (!held || treeShared(fd))) {
            FilesTree age = { .cancel = cancel };
            dead = treeMeasure(parent,name,&age) && age.newest.tv_sec < time(NULL) - 24 * 60 * 60;
        }
        if (dead) {
            FilesTree t = { .cancel = cancel, .newest = { LONG_MAX, 0 }, .unlinked = [NSMutableSet set] };
            treeRemove(parent,name,-1,NULL,home.st_dev,&t);
        }
        close(fd);
    }
    if (names) treeForget(names,count);
}

// Before something is written to a folder. Once is enough until a copy fails.
static NSString *treeSwept;
static pthread_mutex_t treeSweeping = PTHREAD_MUTEX_INITIALIZER;
static void treeSweepFolder(NSString *folder, NSString *identity, GCancellable *cancel)
{
    pthread_mutex_lock(&treeSweeping);
    BOOL known = identity && [identity isEqual:treeSwept];
    if (!known) { [treeSwept release]; treeSwept = [identity copy]; }
    pthread_mutex_unlock(&treeSweeping);
    int fd = known ? -1 : treeOpenFolder(AT_FDCWD,[folder fileSystemRepresentation]);
    if (fd < 0) return;
    treeSweep(fd,cancel);
    close(fd);
}
static void treeSweepAgain(void)
{
    pthread_mutex_lock(&treeSweeping);
    [treeSwept release];
    treeSwept = nil;
    pthread_mutex_unlock(&treeSweeping);
}

// ---- In plain words --------------------------------------------------------------

// What went wrong and what to do about it. `name` is the item it was about,
// `place` the folder or drive that was being written to.
static NSString *filesTrouble(int code, BOOL reading, NSString *name, NSString *place)
{
    if ([name length] > 48)
        name = [NSString stringWithFormat:@"%@…%@",
            [name substringToIndex:[name rangeOfComposedCharacterSequenceAtIndex:32].location],
            [name substringFromIndex:[name rangeOfComposedCharacterSequenceAtIndex:[name length] - 12].location]];
    NSString *item = [name length] ? [NSString stringWithFormat:@"“%@”",name] : @"This item";
    NSString *there = [place length] ? [NSString stringWithFormat:@"“%@”",place] : @"that folder";
    if (code == FilesTreeStopped) return @"Canceled";
    if (code == FilesTreeChanged)
        return [NSString stringWithFormat:@"%@ changed while it was being copied. Try again when nothing is using it.",item];
    if (code == FilesTreeLink)
        return [NSString stringWithFormat:@"%@ is a shortcut, which this drive can’t hold. Compress the folder first and copy the .zip file instead.",item];
    switch (code) {
    case ENOSPC: case EDQUOT:
        return [NSString stringWithFormat:@"There isn’t enough room in %@. Free some space there, then try again.",there];
    case EFBIG:
        return [NSString stringWithFormat:@"%@ is too big for this drive, which only takes files up to 4 GB.",item];
    case EROFS:
        return @"This drive can only be read. Nothing on it can be added, changed or removed.";
    case EACCES: case EPERM:
        return reading ? [NSString stringWithFormat:@"You don’t have permission to open %@.",item]
            : [NSString stringWithFormat:@"You don’t have permission to change %@. Choose another folder.",there];
    case ENOENT:
        return reading ? [NSString stringWithFormat:@"%@ is no longer there.",item]
            : [NSString stringWithFormat:@"%@ is no longer there. Choose another folder.",
                [place length] ? there : @"That folder"];
    case ENAMETOOLONG:
        return [NSString stringWithFormat:@"The name of %@ is too long here. Rename it, then try again.",[name length] ? item : @"this item"];
    case EINVAL: case EILSEQ:
        if (!reading)
            return [NSString stringWithFormat:@"This drive can’t hold a file named %@. Rename it without : ? * \" < > or |, then try again.",item];
        break;
    case EBUSY: case ETXTBSY:
        return [NSString stringWithFormat:@"%@ is in use. Close it, then try again.",item];
    case EIO: case ENXIO: case ENODEV: case ENOTCONN: case ECONNABORTED: case ESTALE: case ENOMEDIUM: case ETIMEDOUT:
        return @"The drive stopped answering. Check that it is connected, then try again.";
    }
    return [NSString stringWithFormat:@"%@ could not be %@. Try again.",item,reading ? @"read" : @"written"];
}

static NSString *treeTrouble(FilesTree *t, NSString *place)
{
    NSString *name = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:t->name length:strlen(t->name)];
    return filesTrouble(t->code,t->reading,name,place);
}
