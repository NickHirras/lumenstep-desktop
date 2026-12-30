// SPDX-License-Identifier: GPL-2.0-or-later
// The made-up computer that the readings are taken of. Part of sturdy.m.
//
// It keeps to what activity/same/README.md promises: a file is rewritten in place, and one of a process that
// ended is emptied before it is removed. Tests break that on purpose, one file at a time.

#define TREE "/tmp/sturdy-proc"
static const char *const roots[] = { TREE, "/tmp/sim-sys", "/tmp/sim-proc" };

typedef struct {
    int pid, parent, uid;
    unsigned long long start, ticks, ran, switches, readBytes, written, card;
    char state, name[24];
    BOOL there, small;      // small: only what a list needs, for thousands of them
} Made;

enum { MostMade = 40000, MostFiles = 256 };
static Made *made;
static int madeCount;
static double steadyClock = 1000, wallClock = 1700000000;
static unsigned long long spentTicks = 100000, turn, seed, dice;

static unsigned roll(unsigned below) {
    dice ^= dice << 13; dice ^= dice >> 7; dice ^= dice << 17;
    return (unsigned)(dice%below);
}

static void put(const char *path, const void *bytes, size_t length) {
    int file = open(path,O_WRONLY|O_CREAT|O_CLOEXEC,0644);
    if (file < 0) return;
    for (size_t at=0; at<length; ) {
        ssize_t wrote = write(file,(const char *)bytes+at,length-at);
        if (wrote <= 0) break;
        at += (size_t)wrote;
    }
    if (ftruncate(file,(off_t)length)) abort();
    close(file);
}

static size_t textOf(const Made *p, const char *name, char *out, size_t size) {
    int length = 0;
    if (!strcmp(name,"stat")) length = snprintf(out,size,
        "%d (%s) %c %d %d %d 0 -1 4194304 100 0 0 0 %llu %llu 0 0 20 0 3 0 %llu 40000000 2000 18446744073709551615 1 1 0 0 0\n",
        p->pid,p->name,p->state,p->parent,p->pid,p->pid,p->ticks-p->ticks/3,p->ticks/3,p->start);
    else if (!strcmp(name,"clock")) length = snprintf(out,size,"%llu\n",p->ran);
    else if (!strcmp(name,"status")) length = snprintf(out,size,
        "Name:\t%s\nUmask:\t0022\nState:\t%c\nPid:\t%d\nUid:\t%d\t%d\t%d\t%d\nGid:\t1000\t1000\t1000\t1000\nVmRSS:\t8000 kB\n"
        "VmSwap:\t%d kB\nThreads:\t3\nvoluntary_ctxt_switches:\t%llu\nnonvoluntary_ctxt_switches:\t%llu\n",
        p->name,p->state,p->pid,p->uid,p->uid,p->uid,p->uid,p->pid%7*100,p->switches,p->switches/7);
    else if (!strcmp(name,"io")) length = snprintf(out,size,"rchar: 1\nwchar: 1\nsyscr: 1\nsyscw: 1\nread_bytes: %llu\n"
        "write_bytes: %llu\ncancelled_write_bytes: 0\n",p->readBytes,p->written);
    else if (!strcmp(name,"cmdline")) {
        length = snprintf(out,size,"/usr/bin/%s%c--made-up%c",p->name,0,0);
    } else if (!strcmp(name,"cgroup")) length = snprintf(out,size,
        "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-gnome-org.example.%s-%d.scope\n",p->name,p->pid);
    else if (!strcmp(name,"fdinfo/5")) length = snprintf(out,size,"pos:\t0\ndrm-driver:\tamdgpu\ndrm-client-id:\t%d\n"
        "drm-engine-gfx:\t%llu ns\ndrm-engine-capacity-gfx:\t2\ndrm-memory-vram:\t4096 KiB\n",p->pid,p->card);
    return (size_t)length;
}
static const char *const parts[] = { "stat", "clock", "status", "io", "cmdline", "cgroup", "fdinfo/5" };
enum { Parts = 7, SmallParts = 3 };

static void writeProcess(const Made *p, const char *except) {
    char path[200], text[2048];
    for (int i=0; i<(p->small ? SmallParts : Parts); i++) {
        snprintf(path,sizeof(path),TREE "/%d/%s",p->pid,parts[i]);
        if (except && !strcmp(path,except)) continue;
        put(path,text,textOf(p,parts[i],text,sizeof(text)));
    }
}
static void begin(Made *p) {
    char path[200];
    snprintf(path,sizeof(path),TREE "/%d",p->pid);
    mkdir(path,0755);
    if (!p->small) {
        snprintf(path,sizeof(path),TREE "/%d/fd",p->pid);
        mkdir(path,0755);
        snprintf(path,sizeof(path),TREE "/%d/fdinfo",p->pid);
        mkdir(path,0755);
        snprintf(path,sizeof(path),TREE "/%d/fd/5",p->pid);
        (void)!symlink("/dev/dri/card0",path);
        snprintf(path,sizeof(path),TREE "/%d/exe",p->pid);
        (void)!symlink("/usr/bin/true",path);
    }
    p->there = YES;
    writeProcess(p,NULL);
}
// Whatever is at a path, with all in it.
static void removeAll(const char *path) {
    struct stat info;
    if (lstat(path,&info)) return;
    if (S_ISDIR(info.st_mode)) {
        chmod(path,0755);
        DIR *folder = opendir(path);
        struct dirent *item;
        while (folder && (item = readdir(folder))) {
            if (!strcmp(item->d_name,".") || !strcmp(item->d_name,"..")) continue;
            char below[PATH_MAX];
            snprintf(below,sizeof(below),"%s/%s",path,item->d_name);
            removeAll(below);
        }
        if (folder) closedir(folder);
        rmdir(path);
        return;
    }
    if (S_ISREG(info.st_mode)) {
        chmod(path,0644);
        (void)!truncate(path,0);
    }
    unlink(path);
}
static void end(Made *p) {
    char path[200];
    snprintf(path,sizeof(path),TREE "/%d",p->pid);
    removeAll(path);
    p->there = NO;
}
static Made *add(int pid, int parent, int uid, const char *name, BOOL small) {
    Made *p = &made[madeCount++];
    memset(p,0,sizeof(*p));
    p->pid = pid; p->parent = parent; p->uid = uid; p->small = small;
    p->start = 5000+(unsigned long long)pid; p->ran = 1000; p->switches = 100; p->state = 'S';
    snprintf(p->name,sizeof(p->name),"%s",name);
    begin(p);
    return p;
}

static void writeSystem(const char *except) {
    char text[2048];
#define WRITE(path,...) do { if (!except || strcmp(path,except)) \
        put(path,text,(size_t)snprintf(text,sizeof(text),__VA_ARGS__)); } while (0)
    unsigned long long t = spentTicks;
    WRITE(TREE "/reading","clock %.3f\nwall %.3f\ntick 100\npage 4096\nuser 0 root\nuser 1000 lumen\nuser 1001 guest\n",
        steadyClock,wallClock);
    WRITE(TREE "/stat","cpu  %llu 5 %llu %llu %llu 1 2 0 0 0\ncpu0 %llu 5 %llu %llu %llu 1 2 0 0 0\n"
        "cpu1 %llu 0 %llu %llu %llu 0 0 0 0 0\nintr 1 2 3\nctxt 9\nbtime 1700000000\n",
        t/4,t/8,t/2,t/20,t/8,t/16,t/4,t/40,t/8,t/16,t/4,t/40);
    WRITE(TREE "/meminfo","MemTotal:       16000000 kB\nMemFree:         5000000 kB\nMemAvailable:    9000000 kB\n"
        "Buffers:          120000 kB\nCached:          2400000 kB\nShmem:             90000 kB\n"
        "SReclaimable:     300000 kB\nSwapTotal:       8000000 kB\nSwapFree:        7000000 kB\n");
    WRITE(TREE "/loadavg","0.52 0.31 0.07 2/400 200100\n");
    WRITE(TREE "/uptime","%.2f 1000.00\n",steadyClock);
    WRITE(TREE "/cpuinfo","processor\t: 0\nmodel name\t: Made-up Processor 9000\n");
    WRITE("/tmp/sim-proc/diskstats","259 0 nvme0n1 1000 0 %llu 100 500 0 %llu 80 0 %llu 180\n259 1 nvme0n1p1 1 0 1 1 1 0 1 1 0 1 1\n",
        t,t/2,t/10);
    WRITE("/tmp/sim-proc/net/dev","Inter-| Receive | Transmit\n face |bytes packets errs drop fifo frame compressed "
        "multicast|bytes packets errs drop fifo colls carrier compressed\n    lo: 5 1 0 0 0 0 0 0 5 1 0 0 0 0 0 0\n"
        " wlan0: %llu 4000 0 0 0 0 0 0 %llu 1200 0 0 0 0 0 0\n",t*100,t*7);
#undef WRITE
}

// A second passes, or `seconds`. One file may be kept as a test left it.
static void pass(double seconds, const char *except) {
    turn++;
    steadyClock += seconds;
    wallClock += seconds;
    spentTicks += (unsigned long long)(seconds*200);
    writeSystem(except);
    for (int i=0; i<madeCount; i++) {
        Made *p = &made[i];
        if (!p->there || (p->small && i%50 != (int)(turn%50))) continue;
        p->ran += 70000000; p->ticks += 7; p->switches += 40; p->readBytes += 4096; p->written += 8192; p->card += 10000000;
        writeProcess(p,except);
    }
}

// Every file of it, and what it says now.
typedef struct { char path[PATH_MAX/8]; Made *of; char *good; size_t length; } File;
static File files[MostFiles];
static int fileCount;
static void collect(const char *folder) {
    struct dirent **found = NULL;
    int count = scandir(folder,&found,NULL,alphasort);
    for (int i=0; i<count; i++) {
        char path[PATH_MAX/8];
        struct stat info;
        BOOL dots = !strcmp(found[i]->d_name,".") || !strcmp(found[i]->d_name,"..");
        if (snprintf(path,sizeof(path),"%s/%s",folder,found[i]->d_name) >= (int)sizeof(path)) abort();
        free(found[i]);
        if (dots || stat(path,&info)) continue;
        if (S_ISDIR(info.st_mode)) collect(path);
        else if (S_ISREG(info.st_mode) && !strstr(path,"/exe")) {
            assert(fileCount < MostFiles);
            File *file = &files[fileCount++];
            memset(file,0,sizeof(*file));
            snprintf(file->path,sizeof(file->path),"%s",path);
            int pid = 0;
            if (sscanf(path,TREE "/%d/",&pid) == 1)
                for (int m=0; m<madeCount; m++) if (made[m].pid == pid) file->of = &made[m];
        }
    }
    free(found);
}
static void learn(File *file) {
    free(file->good);
    file->good = NULL;
    file->length = 0;
    FILE *in = fopen(file->path,"r");
    if (!in) return;
    file->good = calloc(1,65536);
    file->length = fread(file->good,1,65535,in);
    fclose(in);
}
// As it was before a test broke it.
static void mend(const File *file) {
    struct stat info;
    if (lstat(file->path,&info) || !S_ISREG(info.st_mode)) removeAll(file->path);
    else chmod(file->path,0644);
    put(file->path,file->good,file->length);
}

static void emptyWorld(void) {
    for (int i=0; i<madeCount; i++) if (made[i].there) end(&made[i]);
    madeCount = 0;
}
// A few processes with everything a process can have.
static void smallWorld(void) {
    emptyWorld();
    mkdir(TREE,0755);
    writeSystem(NULL);
    add(100001,1,1000,"painter",NO)->state = 'R';
    add(100002,100001,1000,"a name (x) y",NO);
    add(100003,100001,0,"of-another",NO);
    for (int i=0; i<fileCount; i++) free(files[i].good);
    fileCount = 0;
    for (int i=0; i<3; i++) collect(roots[i]);
    for (int i=0; i<fileCount; i++) learn(&files[i]);
}
