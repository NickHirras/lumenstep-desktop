// SPDX-License-Identifier: GPL-2.0-or-later
// See KeptFiles.h. Part of SystemSensors.m.
#include <pthread.h>
#include <sys/resource.h>
#include <sys/syscall.h>

static pthread_mutex_t readingLock;
static pthread_once_t readingOnce = PTHREAD_ONCE_INIT;
static unsigned readingDepth, readingNumber;
static const int keptMost[LAKeptKinds] = LA_KEPT_MOST;
static int kept[LAKeptKinds], allowed[LAKeptKinds];
static int ceiling = INT_MAX;       // lower once the program ran out of files

enum { Buckets = 256, FreeFiles = 160 };
static LAText *texts[Buckets];
static LAFolder *folders[Buckets];
static char *scratch;
static size_t scratchRoom;

static void makeLock(void) {
    pthread_mutexattr_t how;
    pthread_mutexattr_init(&how);
    pthread_mutexattr_settype(&how,PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&readingLock,&how);
}

// The window, the menu and the services need files too, so FreeFiles of what the program may open stay free.
static void share(void) {
    struct rlimit limit = { 1024, 1024 };
    getrlimit(RLIMIT_NOFILE,&limit);
    int all = 0;
    for (int i=0; i<LAKeptKinds; i++) all += keptMost[i];
    long room = limit.rlim_cur == RLIM_INFINITY || limit.rlim_cur > 100000 ? 100000 : (long)limit.rlim_cur;
    room = MIN(MAX(0,room-FreeFiles),(long)ceiling);
    for (int i=0; i<LAKeptKinds; i++) allowed[i] = room >= all ? keptMost[i] : (int)(keptMost[i]*room/all);
}

void LABeginReading(void) {
    pthread_once(&readingOnce,makeLock);
    pthread_mutex_lock(&readingLock);
    if (readingDepth++) return;
    readingNumber++;
    share();
}
void LAEndReading(void) {
    readingDepth--;
    pthread_mutex_unlock(&readingLock);
}

unsigned LAThisReading(void) { return readingNumber; }

BOOL LAMayKeep(LAKeptKind kind) {
    if (kept[kind] >= allowed[kind]) return NO;
    kept[kind]++;
    return YES;
}
void LAGiveBack(LAKeptKind kind) { kept[kind]--; }
NSUInteger LAKeptFiles(void) {
    NSUInteger all = 0;
    for (int i=0; i<LAKeptKinds; i++) all += (NSUInteger)kept[i];
    return all;
}

static void letGo(int *file, LAKeptKind kind) {
    if (*file < 0) return;
    close(*file);
    *file = -1;
    LAGiveBack(kind);
}

static void closeSystemFiles(void) {
    for (int i=0; i<Buckets; i++) {
        for (LAText *text = texts[i]; text; text = text->next) letGo(&text->file,LASystemFile);
        for (LAFolder *folder = folders[i]; folder; folder = folder->next) letGo(&folder->file,LAFolderFile);
    }
}

int LAOpenFile(const char *path, int flags) {
    int file = open(path,flags|O_RDONLY|O_CLOEXEC);
    if (file >= 0 || (errno != EMFILE && errno != ENFILE)) return file;
    LABeginReading();
    if (LAKeptFiles()) {
        ceiling = (int)LAKeptFiles()/2;
        closeSystemFiles();
        LACloseProcessFiles();
        share();
    }
    LAEndReading();
    return open(path,flags|O_RDONLY|O_CLOEXEC);
}

static unsigned long long sumOf(const void *bytes, size_t length, unsigned long long sum) {
    const unsigned char *at = bytes;
    for (size_t i=0; i<length; i++) sum = (sum ^ at[i])*1099511628211ULL;
    return sum;
}
static const unsigned long long SumStart = 14695981039346656037ULL;

static void freeText(LAText *text) {
    letGo(&text->file,LASystemFile);
    [text->made release];
    free(text->text);
    free(text->path);
    free(text);
}
static void freeFolder(LAFolder *folder) {
    letGo(&folder->file,LAFolderFile);
    free(folder->names);
    free(folder->storage);
    free(folder->path);
    free(folder);
}

// Everything below a folder, or everything.
static void forgetBelow(const char *path) {
    size_t length = path ? strlen(path) : 0;
#define BELOW(item) (!path || (!strncmp((item)->path,path,length) && (item)->path[length] == '/'))
    for (int i=0; i<Buckets; i++) {
        for (LAText **at = &texts[i]; *at; ) {
            LAText *text = *at;
            if (BELOW(text)) { *at = text->next; freeText(text); } else at = &text->next;
        }
        for (LAFolder **at = &folders[i]; *at; ) {
            LAFolder *folder = *at;
            if (BELOW(folder)) { *at = folder->next; freeFolder(folder); } else at = &folder->next;
        }
    }
#undef BELOW
}
void LAForgetFiles(void) {
    LABeginReading();
    forgetBelow(NULL);
    free(scratch);
    scratch = NULL;
    scratchRoom = 0;
    ceiling = INT_MAX;
    LAEndReading();
}

LAText *LATextAt(const char *path) {
    unsigned long long hash = sumOf(path,strlen(path),SumStart);
    LAText **bucket = &texts[hash%Buckets];
    for (LAText *text = *bucket; text; text = text->next)
        if (text->hash == hash && !strcmp(text->path,path)) return text;
    LAText *text = calloc(1,sizeof(*text));
    text->path = strdup(path);
    text->hash = hash;
    text->file = -1;
    text->length = -1;
    text->next = *bucket;
    return *bucket = text;
}

static BOOL room(size_t needed) {
    if (needed <= scratchRoom) return YES;
    size_t size = MAX(needed,(size_t)20480);
    char *more = realloc(scratch,size);
    if (!more) return NO;
    scratch = more;
    scratchRoom = size;
    return YES;
}

static ssize_t readFrom(int file, int whole) {
    size_t have = 0;
    for (;;) {
        if (!room(have+16384)) return -1;
        ssize_t got = pread(file,scratch+have,scratchRoom-have-1,(off_t)have);
        if (got < 0 && errno == EINTR) continue;
        if (got < 0 && !have) return -1;
        if (got <= 0) break;
        have += (size_t)got;
        if (!whole) break;
    }
    return (ssize_t)have;
}

// Notes what a file says now. `change` goes up when it is not what it said before.
static void take(LAText *text, ssize_t length) {
    if (length == text->length && (length <= 0 || !memcmp(text->text,scratch,(size_t)length))) return;
    text->change++;
    text->length = length;
    text->line = NULL;
    if (length < 0) return;
    size_t size = (size_t)length, first = MIN(size,(size_t)511);
    if (size+first+2 > text->room) {
        free(text->text);
        text->room = size+first+34;
        text->text = malloc(text->room);
    }
    memcpy(text->text,scratch,size);
    text->text[size] = 0;
    char *start = text->text, *end = start+strnlen(start,first);
    char *newline = memchr(start,'\n',(size_t)(end-start));
    if (newline) end = newline;
    while (start < end && isspace((unsigned char)*start)) start++;
    while (end > start && isspace((unsigned char)end[-1])) end--;
    if (end == start) return;
    text->line = text->text+size+1;
    memcpy(text->line,start,(size_t)(end-start));
    text->line[end-start] = 0;
}

// The open file is not the one to ask again. A device that went answers ENODEV. Where a folder or a pipe took
// the place of a file, only a new look finds the file that comes back.
static BOOL isGone(ssize_t length) {
    return length < 0 && (errno == ENODEV || errno == ESRCH || errno == EISDIR || errno == ESPIPE);
}

LAText *LARead(const char *path, unsigned readings, int whole) {
    LAText *text = LATextAt(path);
    unsigned age = readingNumber-text->reading;
    // Names are first read all at once. After that each has its own turn.
    if (text->reading && (!age || (readings > 1 && age < readings &&
        (readingNumber+(unsigned)text->hash)%readings))) return text;
    text->reading = readingNumber;
    ssize_t length = -1;
    if (text->file >= 0) {
        length = readFrom(text->file,whole);
        // A file that was removed says nothing.
        if (!length || isGone(length)) letGo(&text->file,LASystemFile);
    }
    if (text->file < 0) {
        int file = LAOpenFile(path,0);
        length = file < 0 ? -1 : readFrom(file,whole);
        if (file >= 0 && readings == 1 && !isGone(length) && LAMayKeep(LASystemFile)) text->file = file;
        else if (file >= 0) close(file);
    }
    take(text,length);
    return text;
}

BOOL LAThere(const char *path) {
    return LATextAt(path)->file >= 0 || access(path,F_OK) == 0;
}

unsigned long long LAInode(const char *path) {
    LAText *text = LATextAt(path);
    struct stat info;
    if (!text->inode && stat(path,&info) == 0) text->inode = info.st_ino;
    return text->inode;
}

BOOL LADouble(const LAText *text, double *value) {
    if (!text->line) return NO;
    char *end = NULL;
    errno = 0;
    double number = strtod(text->line,&end);
    if (errno || end == text->line || *end || !isfinite(number)) return NO;
    *value = number;
    return YES;
}
BOOL LAInteger(const LAText *text, long long *value) {
    if (!text->line) return NO;
    char *end = NULL;
    errno = 0;
    long long number = strtoll(text->line,&end,10);
    if (errno || end == text->line || *end) return NO;
    *value = number;
    return YES;
}
BOOL LACounter(const LAText *text, unsigned long long *value) {
    if (!text->line || !isdigit((unsigned char)*text->line)) return NO;
    char *end = NULL;
    errno = 0;
    unsigned long long number = strtoull(text->line,&end,10);
    if (errno || *end) return NO;
    *value = number;
    return YES;
}

NSString *LALine(LAText *text) {
    if (!text->line) return nil;
    if (text->made && text->madeFrom == text->change) return text->made;
    [text->made release];
    text->made = [[NSString alloc] initWithUTF8String:text->line] ?:
        [[NSString alloc] initWithBytes:text->line length:strlen(text->line) encoding:NSISOLatin1StringEncoding];
    text->madeFrom = text->change;
    return text->made;
}

struct entry { unsigned long long inode; long long next; unsigned short length; unsigned char type; char name[]; };

// What the folder holds, into scratch.
static ssize_t entriesOf(int file) {
    size_t have = 0;
    if (lseek(file,0,SEEK_SET) < 0) return -1;
    for (;;) {
        if (!room(have+8192)) return -1;
        long got = syscall(SYS_getdents64,file,scratch+have,scratchRoom-have);
        if (got < 0) return -1;
        if (!got) return (ssize_t)have;
        have += (size_t)got;
    }
}
static int byName(const void *a, const void *b) { return strcmp(*(char *const *)a,*(char *const *)b); }

LAFolder *LAList(const char *path) {
    unsigned long long hash = sumOf(path,strlen(path),SumStart);
    LAFolder **bucket = &folders[hash%Buckets], *folder = *bucket;
    while (folder && (folder->hash != hash || strcmp(folder->path,path))) folder = folder->next;
    if (!folder) {
        folder = calloc(1,sizeof(*folder));
        folder->path = strdup(path);
        folder->hash = hash;
        folder->file = -1;
        folder->next = *bucket;
        *bucket = folder;
    }
    if (folder->reading == readingNumber) return folder;
    BOOL first = !folder->reading;
    folder->reading = readingNumber;
    ssize_t length = -1;
    if (folder->file >= 0) {
        length = entriesOf(folder->file);
        // One that was removed has not even itself in it.
        if (length <= 0) letGo(&folder->file,LAFolderFile);
    }
    if (folder->file < 0) {
        int file = LAOpenFile(path,O_DIRECTORY);
        length = file < 0 ? -1 : entriesOf(file);
        if (file >= 0 && LAMayKeep(LAFolderFile)) folder->file = file;
        else if (file >= 0) close(file);
    }
    if (length < 0) length = 0;
    unsigned long long sum = SumStart;
    NSUInteger count = 0;
    size_t bytes = 0;
    for (ssize_t at = 0; at < length; ) {
        struct entry *one = (struct entry *)(scratch+at);
        size_t size = strlen(one->name);
        sum = sumOf(&one->inode,sizeof(one->inode),sumOf(one->name,size+1,sum));
        if (strcmp(one->name,".") && strcmp(one->name,"..")) { count++; bytes += size+1; }
        at += one->length;
    }
    if (!first && sum == folder->sum) return folder;
    folder->sum = sum;
    free(folder->names);
    free(folder->storage);
    folder->names = calloc(count+1,sizeof(char *));
    folder->storage = malloc(bytes+1);
    folder->count = 0;
    char *to = folder->storage;
    for (ssize_t at = 0; at < length; ) {
        struct entry *one = (struct entry *)(scratch+at);
        if (strcmp(one->name,".") && strcmp(one->name,"..")) {
            folder->names[folder->count++] = to;
            to = stpcpy(to,one->name)+1;
        }
        at += one->length;
    }
    qsort(folder->names,folder->count,sizeof(char *),byName);
    // Another device may have a name again that one had before.
    if (!first) forgetBelow(path);
    return folder;
}

BOOL LAHas(const LAFolder *folder, const char *name) {
    return folder->count && bsearch(&name,folder->names,folder->count,sizeof(char *),byName) != NULL;
}

@implementation LAHistory
- (void)dealloc { free(values); [super dealloc]; }
@end

enum { HistoryRoom = 2*LA_HISTORY_MAX };

const double *LAColumn(LATrack track, NSUInteger column) {
    return track.from ? track.from+column*HistoryRoom : NULL;
}

LATrack LAExtend(LATrack old, NSUInteger width, NSUInteger count, BOOL append, const double *values) {
    LATrack now = { [old.held retain], old.from };
    // A second reading after the same snapshot, more figures or a full row: this one gets its own.
    if (!old.held || old.held->width != width || (append && (old.held->used == HistoryRoom ||
        old.from+count != old.held->values+old.held->used))) {
        [now.held release];
        now.held = [[LAHistory alloc] init];
        now.held->width = width;
        now.held->used = count;
        now.held->values = malloc(width*HistoryRoom*sizeof(double));
        for (NSUInteger i=0; i<width*HistoryRoom; i++) now.held->values[i] = NAN;
        now.from = now.held->values;
        for (NSUInteger i=0; old.held && i<MIN(width,old.held->width); i++)
            memcpy(now.held->values+i*HistoryRoom,LAColumn(old,i),count*sizeof(double));
    }
    if (!append) return now;
    for (NSUInteger i=0; i<width; i++) now.held->values[i*HistoryRoom+now.held->used] = values[i];
    now.held->used++;
    if (count == LA_HISTORY_MAX) now.from++;
    return now;
}
