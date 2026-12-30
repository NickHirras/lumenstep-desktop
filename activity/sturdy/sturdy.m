// SPDX-License-Identifier: GPL-2.0-or-later
// Tries to knock the sampler over: activity/sturdy-test builds this with the live sampler and the address and
// undefined-behaviour sanitizers. World.inc is the made-up computer, Check.inc what must hold of every reading.
//   sturdy SEED PART...      with STURDY_LONG=1 for the long run and STURDY_SECONDS for the length of `random`
//   sturdy SEED churn        only plays the made-up computer, for soak.py
#include <stdio.h>
#include <stdlib.h>
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>

// The image has the sanitizers' libraries and not their headers.
size_t __sanitizer_get_current_allocated_bytes(void);
int __lsan_do_recoverable_leak_check(void);

// Every figure a person can see, as activity/same-test prints them, into memory.
static FILE *said;
static char *saidText;
enum { SaidRoom = 64 << 20 };
#undef stdout
#define stdout said
#define main sameMain
#include "../same/SameFigures.m"
#undef main
#undef stdout
#define stdout stdout
#import "KeptFiles.h"

#include "World.inc"
#include "Check.inc"

// ---------------------------------------------------------------------------
// What the sampler asks the kernel for comes through here, so that the tree can change, or the kernel refuse,
// at any one moment of a reading.
static BOOL counting;
static pthread_t reader;
static int calls, strikeAt = -1;
static void (*strike)(void);
static int refusal, refusals;       // the error the next calls answer with, and how many of them
static BOOL oneByte;

static BOOL refused(void) {
    if (!counting || !pthread_equal(pthread_self(),reader)) return NO;
    if (calls++ == strikeAt && strike) {
        counting = NO;
        strike();
        counting = YES;
    }
    if (refusals <= 0) return NO;
    refusals--;
    errno = refusal;
    return YES;
}
int __real_open(const char *, int, ...);
int __wrap_open(const char *path, int flags, ...) {
    va_list more;
    va_start(more,flags);
    mode_t mode = flags & O_CREAT ? (mode_t)va_arg(more,int) : 0;
    va_end(more);
    return refused() ? -1 : __real_open(path,flags,mode);
}
ssize_t __real_pread(int, void *, size_t, off_t);
ssize_t __wrap_pread(int file, void *to, size_t size, off_t at) {
    if (refused()) return -1;
    return __real_pread(file,to,counting && oneByte ? MIN(size,(size_t)1) : size,at);
}
ssize_t __real_read(int, void *, size_t);
ssize_t __wrap_read(int file, void *to, size_t size) {
    if (refused()) return -1;
    return __real_read(file,to,counting && oneByte ? MIN(size,(size_t)1) : size);
}
int __real_access(const char *, int);
int __wrap_access(const char *path, int mode) { return refused() ? -1 : __real_access(path,mode); }
int __real_stat(const char *, struct stat *);
int __wrap_stat(const char *path, struct stat *info) { return refused() ? -1 : __real_stat(path,info); }
ssize_t __real_readlink(const char *, char *, size_t);
ssize_t __wrap_readlink(const char *path, char *to, size_t size) { return refused() ? -1 : __real_readlink(path,to,size); }
off_t __real_lseek(int, off_t, int);
off_t __wrap_lseek(int file, off_t to, int from) { return refused() ? -1 : __real_lseek(file,to,from); }
FILE *__real_fopen(const char *, const char *);
FILE *__wrap_fopen(const char *path, const char *how) { return refused() ? NULL : __real_fopen(path,how); }
long __real_syscall(long, ...);
long __wrap_syscall(long number, long a, long b, long c, long d, long e, long f) {
    return refused() ? -1 : __real_syscall(number,a,b,c,d,e,f);
}

// ---------------------------------------------------------------------------
static LAProcSampler *sample;       // the last of the series
static double longest;
static BOOL quiet;                  // the figures are checked, and not the words

// A reading that never ends says nothing by itself. Under the address sanitizer an abort shows where it is.
enum { NeverEnds = 60 };
static void neverEnds(int signal) {
    (void)signal;
    static char said[700];
    int length = snprintf(said,sizeof(said),"FAIL %s, %s: a reading goes on for more than %d seconds\n",part,doing,NeverEnds);
    (void)!write(STDOUT_FILENO,said,(size_t)MAX(0,length));
    abort();
}

static LAProcSampler *take(LAProcSampler *previous, LANeeds needs, BOOL gap) {
    double began = seconds();
    reader = pthread_self();
    calls = 0;
    alarm(NeverEnds);
    counting = YES;
    LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:previous needs:needs afterGap:gap];
    counting = NO;
    alarm(0);
    double took = seconds()-began;
    longest = MAX(longest,took);
    if (took > 20) fail("a reading took %.0f seconds",took);
    readings++;
    return next;
}
static void readWith(LANeeds needs, BOOL gap) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LAProcSampler *next = take(sample,needs,gap);
    checkRates(sample,next);
    [sample release];
    sample = next;
    checkNumbers(sample);
    if (!quiet) checkText(sample,readings%16 == 0);
    checkFiles();
    [pool drain];
}
static void readOne(void) { readWith(LANeedEverything,NO); }
static void startOver(void) {
    [sample release];
    sample = nil;
    [LAProcSampler stopReading];
}
static LAProcessEntry *entryOf(int pid) {
    for (LAProcessEntry *e in [sample processes]) if ([e pid] == pid) return e;
    return nil;
}
// After trouble a series must say what a program that starts now would. Which files of a process are a graphics
// card's is looked for at every eighth reading only.
static void recovered(void) {
    for (int i=0; i<10 && (i < 3 || [entryOf(100001) gpuPercent] <= 0); i++) { pass(1,NULL); readOne(); }
    if (![sample available] || [sample totalProcesses] != 3) fail("%lu processes afterwards",(unsigned long)[sample totalProcesses]);
    LAProcessEntry *e = entryOf(100001);
    if (![[e name] isEqual:@"painter"] || [e uid] != 1000 || [e rssBytes] != 2000*4096 || ![e hasIORate] ||
        fabs([e ioReadBytesPerSec]-4096) > .01 || fabs([e wakeupsPerSec]-46) > 1 || fabs([e gpuPercent]-1) > .01 ||
        fabs([e cpuPercent]-3.784) > .01) fail("the first process is wrong afterwards: %s, owner %u, "
        "memory %llu, reads %g, wakeups %g, graphics %g, cpu %g",[[e name] UTF8String],[e uid],[e rssBytes],[e ioReadBytesPerSec],
        [e wakeupsPerSec],[e gpuPercent],[e cpuPercent]);
    if (fabs([sample memUsedPercent]-43.75) > .01 || ![[[sample telemetry] disk] available] ||
        [[[sample telemetry] temperatures] count] != 4 || [[sample gpus] count] != 2 ||
        fabs([[[sample telemetry] power] batteryPercent]-74) > .01) fail("the computer is wrong afterwards: memory %g, disk %d, %lu temperatures, "
        "%lu cards, battery %g",[sample memUsedPercent],[[[sample telemetry] disk] available],
        (unsigned long)[[[sample telemetry] temperatures] count],(unsigned long)[[sample gpus] count],
        [[[sample telemetry] power] batteryPercent]);
}

// What the next reading asks for again only when the process is new, or at its thirtieth reading.
static BOOL readSeldom(const char *path) {
    return strstr(path,"/cmdline") || strstr(path,"/cgroup") || strstr(path,"_label") || strstr(path,"_max") ||
        strstr(path,"_crit") || strstr(path,"/name") || strstr(path,"product_name") || strstr(path,"cpuinfo");
}
static BOOL holdsWords(const char *path) {
    return strstr(path,"/cmdline") || strstr(path,"/cgroup") || strstr(path,"_label") || strstr(path,"/name") ||
        strstr(path,"product_name") || strstr(path,"cpuinfo") || strstr(path,"/status") || strstr(path,"/type") ||
        strstr(path,"governor") || strstr(path,"profile") || strstr(path,"fdinfo") || strstr(path,"/reading");
}
// One reading with a file as it was left, and one with it mended, when every count jumps back.
static void readBrokenAndMended(File *file) {
    // A long series is for the other parts. Its charts take most of the time to read.
    broken++;
    if (readSeldom(file->path) || broken%8 == 0) startOver();
    // Twice, as what a broken file gave is then compared with the same again.
    for (int i=0; i<2; i++) {
        pass(1,file->path);
        readOne();
    }
    pass(1,NULL);
    mend(file);
    readOne();
}

static void cut(void) {
    smallWorld();
    for (int f=0; f<fileCount; f++) {
        File *file = &files[f];
        for (size_t length=0; length<file->length; length++) {
            now_doing("%s cut at %zu",file->path,length);
            learn(file);
            put(file->path,file->good,length);
            readBrokenAndMended(file);
        }
        now_doing("%s mended",file->path);
        recovered();
    }
}

static const char *const numbers[] = { "", "-1", "-5.5", "0", "1", "2147483647", "2147483648", "4294967295", "4294967296",
    "-2147483649", "9223372036854775807", "9223372036854775808", "-9223372036854775808", "18446744073709551615",
    "18446744073709551616", "99999999999999999999999999999999", "0x7fffffffffffffff", "+7", "7seven", " ", "\n",
    "\xD9\xA3", "1e-320", "1e18", "1e308", "-1e308", "1e999", "nan", "-nan", "inf" };
enum { Numbers = sizeof(numbers)/sizeof(*numbers), WordNumbers = Numbers-3 };

static void nonsenseNumbers(BOOL all) {
    smallWorld();
    char *text = malloc(70000);
    for (int f=0; f<fileCount; f++) {
        File *file = &files[f];
        learn(file);
        int tokens = 0;
        for (size_t at=0; at<file->length; tokens++) {
            while (at < file->length && !isdigit((unsigned char)file->good[at])) at++;
            if (at == file->length) break;
            size_t after = at;
            while (after < file->length && (isdigit((unsigned char)file->good[after]) || file->good[after] == '.')) after++;
            // "wlan0" is a name, and a card may be called "wlan-nan".
            BOOL name = at && isalpha((unsigned char)file->good[at-1]) && strstr(file->path,"/net/dev");
            int most = name ? 0 : holdsWords(file->path) ? WordNumbers : Numbers;
            for (int n=0; n<(all ? most : MIN(most,5)); n++) {
                const char *number = numbers[all ? n : (int)roll((unsigned)most)];
                size_t length = (size_t)snprintf(text,70000,"%.*s%s",(int)at,file->good,number);
                memcpy(text+length,file->good+after,file->length-after);
                now_doing("%s, number %d is %s",file->path,tokens,number);
                put(file->path,text,length+file->length-after);
                readBrokenAndMended(file);
            }
            at = after;
        }
        now_doing("%s mended",file->path);
        recovered();
    }
    free(text);
}

static size_t nonsense(int kind, const File *file, char *to, size_t size) {
    size_t length = 0;
    switch (kind) {
        case 0: return 0;
        case 1: memset(to,'A',4 << 20); return 4 << 20;
        case 2: memset(to,0,3000); return 3000;
        case 3: memset(to,'\n',3000); return 3000;
        case 4: memset(to,' ',3000); return 3000;
        case 5: for (; length<5000; length++) {
            // No digits, signs or percents, so that what the words are checked for cannot arise by chance.
            unsigned char byte = (unsigned char)roll(256);
            to[length] = (char)(isdigit(byte) || byte == '%' || byte == '-' || byte == 'n' ? 0xFF : byte);
        } return length;
        case 6: while (file->length && length+file->length < MIN(size,(size_t)4 << 20)) {
            memcpy(to+length,file->good,file->length);
            length += file->length;
        } return length;
        case 7: return (size_t)snprintf(to,size,"\xFF\xFE\xC3");
        case 8: memcpy(to,"\n",1); memcpy(to+1,file->good,file->length); return file->length+1;
        case 9: memcpy(to,file->good,file->length); return file->length+(size_t)sprintf(to+file->length,"some more words:\t5 kB\n: : :\n");
        case 10: for (; length<file->length; length++) to[length] = file->good[file->length-1-length]; return length;
        default: memset(to,')',4000); return 4000;
    }
}
enum { Nonsenses = 12 };

static const char *const odd[] = { "", ")", "(", "()", ") R 1 (", "a) S 1 1", "a b  c", "a\nb", "\n", "\t", "\xFF\xC3",
    "caf\xE9", "%s%n%@%d", "\xF0\x9F\x92\xA3", "\xE2\x80\xAE" "gnp", "\x1B[31m", "\x7F", "..", "/", "[kworker/u8:0]" };
static const char *const units[] = { "", ":", "::", ":::::", "0::", "0::/", "0::\n", "0::/a.service/../b.scope", "0::/.service",
    "0::/.scope", "0::/app-.scope", "0::/app-.service", "0::/app-@.service", "0::/@.service", "0::/app-gnome-.scope",
    "0::/app-gnome-org.mozilla..scope", "0::/app-\\x2d.scope", "0::/app-\\x2d\\x2d-12345678.scope", "0::/app--1.scope",
    "0::/app-org.a.b@1.service", "0::/user@1000.service", "0::////////", "0::/\xFF\xFF.service", "0::/x.service//// \r\n",
    "1:name=systemd:/y.service\n0::/\n", "9:cpu", "0::/app-\xC4\xB0.scope" };

static void nonsenseWords(void) {
    smallWorld();
    // What is no number of a process is no process.
    static const char *const nobody[] = { "0", "07", "0100001", "4294967297", "99999999999999999999", "-5", "12a", "\xFF" };
    for (int i=0; i<8; i++) {
        char path[200], line[2048];
        now_doing("a folder with the name %s",nobody[i]);
        snprintf(path,sizeof(path),TREE "/%s",nobody[i]);
        mkdir(path,0755);
        snprintf(path,sizeof(path),TREE "/%s/stat",nobody[i]);
        put(path,line,textOf(&made[0],"stat",line,sizeof(line)));
        pass(1,NULL);
        readOne();
        broken++;
        if ([sample totalProcesses] != 3) fail("%lu processes",(unsigned long)[sample totalProcesses]);
        snprintf(path,sizeof(path),TREE "/%s",nobody[i]);
        removeAll(path);
    }
    char *text = malloc(8 << 20), whole[4200];
    for (int f=0; f<fileCount; f++) {
        File *file = &files[f];
        learn(file);
        for (int kind=0; kind<Nonsenses; kind++) {
            now_doing("%s holds nonsense %d",file->path,kind);
            put(file->path,text,nonsense(kind,file,text,8 << 20));
            readBrokenAndMended(file);
        }
        // Each line left out, and each twice.
        for (int twice=0; twice<2; twice++)
            for (size_t at=0, line=0; at<file->length; line++) {
                char *newline = memchr(file->good+at,'\n',file->length-at);
                size_t after = newline ? (size_t)(newline-file->good)+1 : file->length;
                size_t upTo = twice ? after : at;
                memcpy(text,file->good,upTo);
                memcpy(text+upTo,file->good+(twice ? at : after),file->length-(twice ? at : after));
                now_doing("%s %s line %zu",file->path,twice ? "twice has" : "lacks",line);
                put(file->path,text,upTo+file->length-(twice ? at : after));
                readBrokenAndMended(file);
                at = after;
            }
        now_doing("%s mended",file->path);
        recovered();
    }
    // Names a program may give itself, in each file that has them.
    memset(whole,'x',4000);
    whole[4000] = 0;
    for (int f=0; f<fileCount; f++) {
        File *file = &files[f];
        BOOL stat = file->of && strstr(file->path,"/stat") && !strstr(file->path,"/status");
        BOOL unit = strstr(file->path,"/cgroup") != NULL;
        if (!stat && !holdsWords(file->path)) continue;
        int count = unit ? (int)(sizeof(units)/sizeof(*units)) : (int)(sizeof(odd)/sizeof(*odd))+1;
        for (int n=0; n<count; n++) {
            const char *name = unit ? units[n] : n < count-1 ? odd[n] : whole;
            learn(file);
            size_t length = strlen(name);
            memcpy(text,name,length);
            if (stat) length = (size_t)sprintf(text,"%d (%s%s",file->of->pid,name,strrchr(file->good,')'));
            now_doing("%s says %.40s",file->path,name);
            put(file->path,text,length);
            readBrokenAndMended(file);
        }
        recovered();
    }
    free(text);
}

// ---------------------------------------------------------------------------
enum { Removed, Closed, Folder, Circle, Dangling, Holding, Ways };
static const char *const wayNames[] = { "removed", "closed to us", "a folder", "a link to itself", "a link to nothing",
    "a folder with something in it" };
static void lose(const char *path, int way) {
    if (way == Closed) { chmod(path,0); return; }
    removeAll(path);
    if (way == Folder || way == Holding) mkdir(path,0755);
    if (way == Circle) (void)!symlink(path,path);
    if (way == Dangling) (void)!symlink("/nowhere",path);
    if (way == Holding) {
        char below[PATH_MAX/4];
        snprintf(below,sizeof(below),"%s/temp1_input",path);
        put(below,"50000\n",6);
    }
}
static void gone(void) {
    smallWorld();
    for (int f=0; f<fileCount; f++)
        for (int way=0; way<Ways; way++) {
            now_doing("%s is %s",files[f].path,wayNames[way]);
            learn(&files[f]);
            if (readSeldom(files[f].path)) startOver();
            broken++;
            lose(files[f].path,way);
            pass(1,files[f].path);
            readOne();
            pass(1,files[f].path);
            readOne();
            mend(&files[f]);
            recovered();
        }
    // Whole folders, which come back as others.
    static const char *const folders[] = { TREE "/100001/fd", TREE "/100001/fdinfo", "/tmp/sim-sys/class/hwmon",
        "/tmp/sim-sys/class/hwmon/hwmon0", "/tmp/sim-sys/class/power_supply", "/tmp/sim-sys/class/power_supply/BAT0",
        "/tmp/drm/card0", "/tmp/drm/card0/device/hwmon", "/tmp/sim-sys/devices/system/cpu", "/tmp/sim-proc/pressure",
        "/tmp/sim-proc/net", TREE, "/tmp/sim-sys" };
    for (size_t f=0; f<sizeof(folders)/sizeof(*folders); f++)
        for (int way=0; way<Ways; way++) {
            now_doing("the folder %s is %s",folders[f],wayNames[way]);
            broken++;
            char away[] = "/tmp/sturdy-away";
            if (way == Closed) chmod(folders[f],0);
            else {
                assert(!rename(folders[f],away));
                lose(folders[f],way);
            }
            // The players go on where they still can.
            for (int i=0; i<2; i++) {
                steadyClock++;
                if (strcmp(folders[f],TREE)) pass(1,NULL);
                readOne();
            }
            if (way == Closed) chmod(folders[f],0755);
            else {
                removeAll(folders[f]);
                assert(!rename(away,folders[f]));
            }
            // What a file said when its folder went is old by now.
            pass(1,NULL);
            recovered();
        }
}

// ---------------------------------------------------------------------------
// One thing happens in the middle of a reading.
static File *struck;
static int struckBy;
static char strikeText[8 << 20];
static void happen(void) {
    File *file = struck;
    Made *p = file->of ? file->of : &made[0];
    switch (struckBy) {
        case 0: put(file->path,strikeText,nonsense((int)roll(Nonsenses),file,strikeText,sizeof(strikeText))); break;
        case 1: case 2: case 3: case 4: case 5: case 6: lose(file->path,struckBy-1); break;
        case 7: if (p->there) end(p); break;
        case 8: if (p->there) end(p); p->start += 9; p->ticks = 0; begin(p); break;     // the number has another process
        case 9: if (p->there) end(p); begin(p); break;                                  // that started in the same tick
        case 10: put(file->path,file->good,file->length/2); break;
        case 11: refusal = EMFILE; refusals = 1; break;
        case 12: refusal = EMFILE; refusals = 1000000; break;
        case 13: refusal = ENFILE; refusals = 3; break;
        case 14: refusal = EIO; refusals = 1; break;
        case 15: refusal = EINTR; refusals = 1; break;
        case 16: refusal = ENOMEM; refusals = 1000000; break;
        case 17: refusal = ESRCH; refusals = 2; break;
        case 18: refusal = ENODEV; refusals = 1; break;
        case 19: refusal = EACCES; refusals = 1; break;
        case 20: oneByte = YES; break;
    }
}
enum { Happenings = 21 };
static void calm(void) {
    strikeAt = -1;
    strike = NULL;
    refusals = 0;
    oneByte = NO;
    for (int i=0; i<fileCount; i++) mend(&files[i]);
    for (int i=0; i<3; i++) if (!made[i].there) begin(&made[i]);
}
static void during(BOOL all) {
    smallWorld();
    pass(1,NULL);
    startOver();
    readOne();
    int first = calls;
    for (int by=0; by<Happenings; by++)
        for (int at=0; at<first; at += all ? 1 : 1+(int)roll(24)) {
            struck = &files[roll((unsigned)fileCount)];
            struckBy = by;
            now_doing("at call %d of a reading, %d happens to %s",at,by,struck->path);
            broken++;
            if (roll(2)) startOver();
            pass(1,NULL);
            strike = happen;
            strikeAt = at;
            readOne();
            strikeAt = -1;
            pass(1,struck->path);
            readOne();
            calm();
            pass(1,NULL);
            if (roll(4) == 0) recovered();
        }
    calm();
    recovered();
}

// ---------------------------------------------------------------------------
static void reused(void) {
    smallWorld();
    Made *p = &made[0];
    for (int i=0; i<400; i++) {
        now_doing("number used again, %d",i);
        pass(1,NULL);
        readOne();
        BOOL sameTick = i%2, sleeps = i%4 > 1, other = i%8 > 3;
        if (i%3 == 0) startOver();
        end(p);
        if (i%5 == 0) readOne();        // seen while it is gone
        if (!sameTick) p->start += 3;
        snprintf(p->name,sizeof(p->name),"other-%d",i);
        p->uid = other ? 1001 : 1000;
        if (!sleeps) { p->ticks = i%16 > 7 ? 0 : p->ticks+300; p->ran = 5; }
        p->readBytes = i%16 > 7 ? 0 : p->readBytes*3;
        begin(p);
        steadyClock++;
        spentTicks += 200;
        writeSystem(NULL);
        readOne();
        broken++;
        LAProcessEntry *e = entryOf(p->pid);
        if (![[e name] isEqual:[NSString stringWithUTF8String:p->name]]) fail("it has the name %s",[[e name] UTF8String]);
        if (!sleeps && [e uid] != (unsigned)p->uid) fail("it has the owner %u",[e uid]);
        if ([e startTimeTicks] != p->start) fail("it has another start");
        if (!sameTick && ([e cpuPercent] > 0 || [e hasPower] || [e hasIORate])) fail("it has the rates of the one before");
    }
}

static void clocks(void) {
    smallWorld();
    static const double steps[] = { 0, -1, -900, 1e-9, .001, .009, .011, 1e9, -1e9, 1e15, -1e15, 2 };
    for (int round=0; round<20; round++)
        for (int i=0; i<12; i++) {
            now_doing("the clock moves by %g",steps[i]);
            broken++;
            pass(1,NULL);
            steadyClock += steps[i];
            wallClock += roll(2) ? 1e9 : -1e9;
            // Every count goes down, and so does the time of day.
            spentTicks = i%3 ? spentTicks : spentTicks/2;
            for (int m=0; m<3; m++) if (i%2) {
                made[m].ticks /= 2; made[m].switches /= 2; made[m].readBytes /= 3; made[m].card /= 2;
                made[m].ran = round%2 ? made[m].ran/2 : made[m].ran+5;
            }
            pass(0,NULL);
            readOne();
            if (i%4 == 0) { [sample exportTextReportFahrenheit:YES]; }
            steadyClock = 1000+(double)turn;
            wallClock = 1700000000;
        }
    static const char *const odd[] = { "", "clock\n", "clock nan\ntick 0\npage 0\n", "clock inf\nwall inf\ntick -5\npage -1\n",
        "clock -5\nwall nan\ntick 1e9\n", "clock 1e308\nwall 1e308\n", "tick 9999999999999999999999\npage 99999999999999999999999\n" };
    for (int i=0; i<7; i++) {
        now_doing("the made-up clock says %s",odd[i]);
        broken++;
        pass(1,NULL);
        put(TREE "/reading",odd[i],strlen(odd[i]));
        readOne();
        readOne();
    }
    pass(1,NULL);
    recovered();
}

// ---------------------------------------------------------------------------
typedef struct { int files; NSUInteger kept; size_t bytes; } Held;
static Held held(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    Held now = { openFiles(), [LAProcSampler filesKeptOpen], __sanitizer_get_current_allocated_bytes() };
    [pool drain];
    return now;
}
static void compareHeld(const char *what, Held before, Held after, long most) {
    long more = (long)after.bytes-(long)before.bytes;
    printf("  %s: files open %d, then %d. Kept %lu, then %lu. Memory %zu KiB, then %zu KiB (%+ld bytes).\n",what,
        before.files,after.files,(unsigned long)before.kept,(unsigned long)after.kept,before.bytes/1024,after.bytes/1024,more);
    if (after.files != before.files || after.kept) fail("%s: files stay open",what);
    if (more > most) fail("%s: %ld bytes more are held",what,more);
}
static void crowd(int count, int from) {
    char name[24];
    for (int i=0; i<count; i++) {
        snprintf(name,sizeof(name),"app-%d",i%40);
        add(from+i,1,1000,name,YES);
    }
}
static void turnOver(int count, int how) {
    // Another process has the same number, a number of its own, or either by turns.
    static int next = 1000000;
    for (int i=0; i<count; i++) {
        Made *p = &made[i];
        end(p);
        if (how == 1 || (how == 2 && i%2)) p->pid = next++;
        p->start += 50;
        p->ticks = turn%7;
        begin(p);
    }
    if (next > 3000000) next = 1000000;
}
static void sizes(BOOL all) {
    startOver();
    emptyWorld();
    mkdir(TREE,0755);
    // Once with few, for what the program and the toolkit keep for good.
    for (int round=0; round<3; round++) {
        Held before = held();
        emptyWorld();
        for (int i=0; i<3; i++) { now_doing("no processes"); pass(1,NULL); readOne(); }
        if ([sample totalProcesses]) fail("processes in an empty tree");
        crowd(1,200000);
        for (int i=0; i<3; i++) { now_doing("one process"); pass(1,NULL); readOne(); }
        if ([sample totalProcesses] != 1) fail("one process is %lu",(unsigned long)[sample totalProcesses]);
        emptyWorld();
        quiet = YES;
        int many = round ? 10000 : 10;
        crowd(many,200000);
        for (int i=0; i<(all ? 60 : 8); i++) { now_doing("10,000 processes, reading %d",i); pass(1,NULL); readOne(); }
        if ([sample totalProcesses] != (NSUInteger)many) fail("10,000 processes are %lu",(unsigned long)[sample totalProcesses]);
        // From 10,000 to none and back.
        emptyWorld();
        pass(1,NULL);
        readOne();
        quiet = NO;
        startOver();
        // The toolkit's pools stay as big as they once were, by some 500 KB. After that nothing may stay.
        if (round) compareHeld("10,000 processes",before,held(),round == 1 ? 700000 : 4096);
    }
    int many = all ? 300 : 24;
    for (int round=0; round<2; round++) {
        Held before = held();
        crowd(5000,200000);
        quiet = YES;
        for (int i=0; i<(round ? many : 6); i++) {
            now_doing("5,000 processes that are all replaced, reading %d",i);
            pass(1,NULL);
            turnOver(5000,i%3);
            readOne();
            if ([sample totalProcesses] != 5000) fail("5,000 processes are %lu",(unsigned long)[sample totalProcesses]);
        }
        quiet = NO;
        emptyWorld();
        startOver();
        if (round) compareHeld("5,000 processes, all replaced each reading",before,held(),4096);
    }
    // Sixty snapshots are kept by the window, so the records of old ones are shared and must go with the last.
    for (int round=0; round<2; round++) {
        Held before = held();
        crowd(300,200000);
        NSMutableArray *recorder = [NSMutableArray new];
        quiet = YES;
        for (int i=0; i<(all ? 2000 : 200); i++) {
            now_doing("sixty kept snapshots, reading %d",i);
            pass(1,NULL);
            if (i%3 == 0) for (int n=0; n<5; n++) {
                Made *p = &made[roll(300)];
                end(p); p->start += 9; begin(p);
            }
            readOne();
            [recorder addObject:sample];
            if ([recorder count] > 60) [recorder removeObjectAtIndex:roll(3) ? 0 : roll(60)];
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            if (i%20 == 0) checkNumbers([recorder objectAtIndex:roll((unsigned)[recorder count])]);
            [pool drain];
        }
        quiet = NO;
        [recorder release];
        emptyWorld();
        startOver();
        if (round) compareHeld("sixty kept snapshots of 300 processes",before,held(),4096);
    }
    // Network cards that come and go, as a computer with containers has them, while readings go on.
    smallWorld();
    startOver();
    size_t then = 0;
    for (int i=0; i<(all ? 3000 : 400); i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        now_doing("other network cards each time, reading %d",i);
        char text[8192];
        size_t length = (size_t)sprintf(text,"heading\nheading\n");
        for (int n=0; n<40; n++) length += (size_t)sprintf(text+length," veth%x: %d 0 0 0 0 0 0 0 %d 0 0 0 0 0 0 0\n",i*40+n,n%3,n%3);
        pass(1,"/tmp/sim-proc/net/dev");
        put("/tmp/sim-proc/net/dev",text,length);
        quiet = YES;
        readOne();
        quiet = NO;
        [pool drain];
        // The charts are full after sixty.
        if (i == 100) then = __sanitizer_get_current_allocated_bytes();
    }
    long more = (long)__sanitizer_get_current_allocated_bytes()-(long)then;
    printf("  other network cards each time: %+ld bytes from reading 100 to the last\n",more);
    if (more > 50000) fail("%ld bytes more are held",more);
    startOver();
    emptyWorld();

    // Each the child of the one before, as deep as there are processes.
    int deep = all ? 30000 : 10000;
    crowd(deep,200000);
    for (int i=0; i<deep; i++) { made[i].parent = i ? 200000+i-1 : 1; writeProcess(&made[i],NULL); }
    now_doing("%d processes, each the child of the one before",deep);
    quiet = YES;
    pass(1,NULL);
    readOne();
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *tree = [sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU ascending:NO
        displayMode:LAProcessListTree];
    if ([tree count] != (NSUInteger)deep) fail("the tree has %lu rows",(unsigned long)[tree count]);
    // And in a circle.
    made[0].parent = 200000+deep-1;
    writeProcess(&made[0],NULL);
    readOne();
    tree = [sample filteredProcessesWithScope:LAFilterAll query:@"" sortBy:LASortByCPU ascending:NO displayMode:LAProcessListTree];
    if ([tree count] != (NSUInteger)deep) fail("the circle has %lu rows",(unsigned long)[tree count]);
    [pool drain];
    quiet = NO;
    startOver();
    emptyWorld();
}

// ---------------------------------------------------------------------------
static int taken[70000], takenCount;
static void takeAllLeft(void) {
    int file;
    while (takenCount < 70000 && (file = __real_open("/dev/null",O_RDONLY|O_CLOEXEC)) >= 0) taken[takenCount++] = file;
}
static void giveBack(void) { while (takenCount) close(taken[--takenCount]); }
static void limits(void) {
    startOver();
    emptyWorld();
    mkdir(TREE,0755);
    crowd(3000,200000);
    struct rlimit usual, few;
    getrlimit(RLIMIT_NOFILE,&usual);
    static const rlim_t each[] = { 1024, 64, 24, 300 };
    quiet = YES;
    for (int i=0; i<4; i++) {
        // Lowered while more are open than it allows, and from the start.
        for (int fresh=0; fresh<2; fresh++) {
            if (fresh) startOver();
            now_doing("no more than %lu files",(unsigned long)each[i]);
            few = usual;
            few.rlim_cur = each[i];
            setrlimit(RLIMIT_NOFILE,&few);
            for (int n=0; n<3; n++) {
                pass(1,NULL);
                readOne();
                if ([sample totalProcesses] != 3000 || ![sample available]) fail("%lu processes of 3,000",(unsigned long)[sample totalProcesses]);
            }
            // The program takes all that are left, between readings and in the middle of one.
            for (int n=0; n<6; n++) {
                now_doing("no more than %lu files, and all taken at call %d",(unsigned long)each[i],n*400);
                broken++;
                pass(1,NULL);
                strike = takeAllLeft;
                strikeAt = n ? n*400 : -1;
                if (!n) takeAllLeft();
                [LAProcSampler filesKeptOpen];
                counting = NO;
                NSAutoreleasePool *pool = [NSAutoreleasePool new];
                LAProcSampler *next = take(sample,LANeedEverything,NO);
                // With so few that none stays open, there is none to give back.
                if (n && each[i] > 200 && [next totalProcesses] != 3000) fail("%lu processes of 3,000",(unsigned long)[next totalProcesses]);
                strikeAt = -1;
                giveBack();
                checkNumbers(next);
                checkFiles();
                [sample release];
                sample = next;
                [pool drain];
            }
            pass(1,NULL);
            readOne();
            if ([sample totalProcesses] != 3000) fail("%lu processes of 3,000 afterwards",(unsigned long)[sample totalProcesses]);
            setrlimit(RLIMIT_NOFILE,&usual);
        }
    }
    quiet = NO;
    startOver();
    emptyWorld();
    checkFiles();
}

// Every combination of what a reading may be asked for, and changes from each to others.
static void needs(BOOL all) {
    smallWorld();
    startOver();
    LANeeds before = 0;
    for (unsigned i=0; i<(all ? 20000 : 1536); i++) {
        LANeeds now = i < 512 ? (LANeeds)((i*197)%512) : (LANeeds)roll(512);
        BOOL gap = roll(5) == 0;
        now_doing("asked for %d after %d%s",now,before,gap ? ", with a gap" : "");
        broken++;
        if (roll(9) == 0) [LAProcSampler stopReading];
        if (roll(40) == 0) startOver();
        if (roll(7) == 0) { Made *p = &made[roll(3)]; end(p); p->start += 9; begin(p); }
        pass(1,NULL);
        readWith(now,gap);
        if ([sample totalProcesses] != (now & LANeedProcesses ? 3 : 0)) fail("%lu processes",(unsigned long)[sample totalProcesses]);
        if (now & LANeedCommands && now & LANeedProcesses && ![[entryOf(100001) commandLine] isEqual:@"/usr/bin/painter --made-up"])
            fail("another command");
        if (now & LANeedActivity && now & LANeedProcesses && [entryOf(100003) uid] != 0) fail("another owner");
        before = now;
    }
    pass(1,NULL);
    recovered();
}

// ---------------------------------------------------------------------------
static BOOL stopThreads;
static LAProcSampler *shared;
static pthread_mutex_t sharedLock = PTHREAD_MUTEX_INITIALIZER;
static void *stopper(void *unused) {
    unsigned n = 0;
    while (!__atomic_load_n(&stopThreads,__ATOMIC_ACQUIRE)) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        if (n++%3 == 0) [LAProcSampler stopReading];
        else [LAProcSampler filesKeptOpen];
        usleep(700);
        [pool drain];
    }
    return unused;
}
// What the window does with a snapshot while the next is taken.
static void *looker(void *unused) {
    while (!__atomic_load_n(&stopThreads,__ATOMIC_ACQUIRE)) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        pthread_mutex_lock(&sharedLock);
        LAProcSampler *mine = [shared retain];
        pthread_mutex_unlock(&sharedLock);
        for (LAProcessEntry *e in [mine filteredProcessesWithScope:LAFilterAll query:@"a" sortBy:LASortByPower
            ascending:NO displayMode:LAProcessListGrouped]) LARowLabel(e,LAProcessListGrouped);
        LAStatsLabel(mine,NO,YES);
        [mine inspectDetailForPID:100001];
        [mine release];
        [pool drain];
    }
    return unused;
}
static void *secondReader(void *unused) {
    LAProcSampler *own = nil;
    while (!__atomic_load_n(&stopThreads,__ATOMIC_ACQUIRE)) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        LAProcSampler *next = [[LAProcSampler alloc] initWithPrevious:own needs:LANeedEverything afterGap:NO];
        [own release];
        own = next;
        usleep(300);
        [pool drain];
    }
    [own release];
    return unused;
}
static void threads(double length) {
    smallWorld();
    startOver();
    now_doing("readings, stops and looks at once");
    pthread_t each[4];
    stopThreads = NO;
    readOne();
    shared = [sample retain];
    pthread_create(&each[0],NULL,stopper,NULL);
    pthread_create(&each[1],NULL,looker,NULL);
    pthread_create(&each[2],NULL,looker,NULL);
    pthread_create(&each[3],NULL,secondReader,NULL);
    double until = seconds()+length;
    while (seconds() < until) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        pass(1,NULL);
        LAProcSampler *next = take(sample,LANeedEverything,NO);
        [sample release];
        sample = next;
        checkNumbers(sample);
        pthread_mutex_lock(&sharedLock);
        [shared release];
        shared = [sample retain];
        pthread_mutex_unlock(&sharedLock);
        [pool drain];
    }
    __atomic_store_n(&stopThreads,YES,__ATOMIC_RELEASE);
    for (int i=0; i<4; i++) pthread_join(each[i],NULL);
    [shared release];
    shared = nil;
    startOver();
    checkFiles();
}

// A sensor that does not answer: a pipe nobody writes to.
static BOOL slowDone;
static LAProcSampler *slowTaken;
static void *slowReader(void *previous) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    slowTaken = [[LAProcSampler alloc] initWithPrevious:previous needs:LANeedEverything afterGap:NO];
    __atomic_store_n(&slowDone,YES,__ATOMIC_RELEASE);
    [pool drain];
    return NULL;
}
static void slow(void) {
    static const char *const each[] = { "/tmp/sim-sys/class/hwmon/hwmon0/temp1_input", "/tmp/sim-proc/diskstats", TREE "/100001/io" };
    for (int i=0; i<3; i++) {
        smallWorld();
        pass(1,NULL);
        readOne();
        now_doing("%s does not answer",each[i]);
        broken++;
        startOver();
        readOne();
        pass(1,NULL);
        removeAll(each[i]);
        assert(!mkfifo(each[i],0644));
        // The file kept open is the old one, and it says nothing now.
        slowDone = NO;
        pthread_t worker;
        pthread_create(&worker,NULL,slowReader,sample);
        double began = seconds(), slowest = 0;
        int looks = 0;
        while (seconds() < began+1.5) {
            NSAutoreleasePool *pool = [NSAutoreleasePool new];
            double one = seconds();
            for (LAProcessEntry *e in [sample processes]) LARowLabel(e,LAProcessListFlat);
            LAStatsLabel(sample,NO,YES);
            slowest = MAX(slowest,seconds()-one);
            looks++;
            usleep(1000);
            [pool drain];
        }
        if (__atomic_load_n(&slowDone,__ATOMIC_ACQUIRE)) fail("the reading did not wait, so this tested nothing");
        if (slowest > .5) fail("a look at the last snapshot took %.2f s",slowest);
        int answer = __real_open(each[i],O_WRONLY|O_CLOEXEC);
        close(answer);
        pthread_join(worker,NULL);
        printf("  %s: the reading waited %.1f s and then ended. Meanwhile the last snapshot was looked at %d times, "
            "the slowest in %.0f ms.\n",each[i],seconds()-began,looks,slowest*1000);
        removeAll(each[i]);         // or the details of the process would wait for it too
        readings++;
        checkNumbers(slowTaken);
        checkText(slowTaken,YES);
        checkFiles();
        [slowTaken release];
        for (int f=0; f<fileCount; f++) if (!strcmp(files[f].path,each[i])) mend(&files[f]);
        pass(1,NULL);
        recovered();
    }
}

// Anything after anything.
static void anything(double length) {
    smallWorld();
    double until = seconds()+length;
    while (seconds() < until && failures < 40) {
        struck = &files[roll((unsigned)fileCount)];
        struckBy = (int)roll(Happenings);
        int at = (int)roll(260);
        LANeeds now = roll(3) ? LANeedEverything : (LANeeds)roll(512);
        BOOL gap = roll(12) == 0;
        now_doing("turn %llu, %d happens to %s at call %d of a reading for %d%s",turn,struckBy,struck->path,at,now,gap ? " after a gap" : "");
        broken++;
        if (roll(10) == 0) startOver();
        else if (roll(10) == 0) [LAProcSampler stopReading];
        if (roll(6) == 0) steadyClock = MAX(1,steadyClock+(double)roll(2000)-1000);
        if (roll(6) == 0) spentTicks = spentTicks/2+roll(100000);
        pass((double)roll(300)/100,struck->path);
        if (roll(2)) happen();
        strike = happen;
        strikeAt = at;
        readWith(now,gap);
        strikeAt = -1;
        refusals = 0;
        oneByte = NO;
        if (roll(3) == 0) {
            calm();
            if (roll(8) == 0) { steadyClock = 1000+(double)turn; recovered(); }
        }
    }
    calm();
    recovered();
}

// Four times a second, for the real window: 300 processes of which some end and others begin, some with the
// number of one that ended. Every two seconds something happens to a file, and the next moment it is as it was.
static void churn(double length) {
    smallWorld();
    crowd(300,200001);
    double until = seconds()+length;
    printf("ready\n");
    fflush(stdout);
    for (int i=0; seconds() < until; i++) {
        pass(.25,NULL);
        for (int n=0; n<8; n++) {
            Made *p = &made[3+roll(300)];
            end(p);
            if (roll(2)) p->pid = 300001+(int)roll(3000000);
            p->start += 50;
            p->ticks = 0;
            begin(p);
        }
        if (i%8 == 6) {
            struck = &files[roll((unsigned)fileCount)];
            struckBy = (int)roll(11);
            happen();
            broken++;
        } else if (i%8 == 7) calm();
        usleep(250000);
    }
    printf("%llu moments, %llu inputs\n",turn,broken);
}

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    saidText = malloc(SaidRoom);
    said = fmemopen(saidText,SaidRoom,"w");
    made = calloc(MostMade,sizeof(*made));
    seed = argc > 1 ? strtoull(argv[1],NULL,10) : 1;
    BOOL all = getenv("STURDY_LONG") && atoi(getenv("STURDY_LONG"));
    double length = getenv("STURDY_SECONDS") ? atof(getenv("STURDY_SECONDS")) : 30;
    setenv("LUMEN_ACTIVITY_PROCESS_ROOT",TREE,1);
    if (argc > 2 && !strcmp(argv[2],"churn")) {
        dice = seed*0x9E3779B97F4A7C15ULL+99;
        churn(length);
        return 0;
    }
    setvbuf(stdout,NULL,_IOLBF,0);
    signal(SIGALRM,neverEnds);
    printf("Seed %llu%s\n",seed,all ? ", the long run" : "");
    openAtRest = openFiles();
    static const char *const names[] = { "cut", "numbers", "words", "gone", "during", "reused", "clocks", "sizes", "limits",
        "needs", "threads", "slow", "random" };
    for (int i=0; i<13; i++) {
        BOOL wanted = argc < 3;
        for (int a=2; a<argc; a++) wanted |= !strcmp(argv[a],names[i]);
        if (!wanted) continue;
        part = names[i];
        dice = seed*0x9E3779B97F4A7C15ULL+(unsigned)i+1;
        unsigned long long readingsThen = readings, brokenThen = broken, linesThen = linesRead;
        double began = seconds();
        size_t heldThen = __sanitizer_get_current_allocated_bytes();
        longest = 0;
        NSAutoreleasePool *inner = [NSAutoreleasePool new];
        startOver();
        switch (i) {
            case 0: cut(); break;
            case 1: nonsenseNumbers(all); break;
            case 2: nonsenseWords(); break;
            case 3: gone(); break;
            case 4: during(all); break;
            case 5: reused(); break;
            case 6: clocks(); break;
            case 7: sizes(all); break;
            case 8: limits(); break;
            case 9: needs(all); break;
            case 10: threads(all ? 60 : 3); break;
            case 11: slow(); break;
            case 12: anything(length); break;
        }
        startOver();
        [inner drain];
        checkFiles();
        if ([LAProcSampler filesKeptOpen]) fail("files are kept after stopping");
        printf("%s: %llu inputs, %llu readings, %llu lines of text read, longest reading %.0f ms, %.1f s, %+ld KiB held at the end\n",
            part,broken-brokenThen,readings-readingsThen,linesRead-linesThen,longest*1000,seconds()-began,
            ((long)__sanitizer_get_current_allocated_bytes()-(long)heldThen)/1024);
        fflush(stdout);
    }
    emptyWorld();
    for (int i=0; i<fileCount; i++) free(files[i].good);
    fileCount = 0;
    [pool drain];
    printf("%llu inputs, %llu readings, %llu failures\n",broken,readings,failures);
    fflush(stdout);
    if (__lsan_do_recoverable_leak_check()) { printf("Memory that nobody holds is listed above\n"); failures++; }
    return failures ? 1 : 0;
}
